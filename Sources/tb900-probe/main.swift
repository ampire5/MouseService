import CoreGraphics
import Foundation
import IOKit.hid

// Shared access only. Use hardware timestamps so run-loop batching doesn't change the measured rate.
let manager = IOHIDManagerCreate(nil, 0)
IOHIDManagerSetDeviceMatching(manager, ["VendorID": 0x047d, "ProductID": 0x823c] as CFDictionary)
let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
func property(_ device: IOHIDDevice, _ key: String) -> Int {
    (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
}
guard devices.filter({ property($0, "PrimaryUsagePage") == 1 && property($0, "PrimaryUsage") == 2 }).count == 1,
      Set(devices.map { property($0, "LocationID") }).count == 1 else {
    print("Connect exactly one TB900 2.4 GHz receiver.")
    exit(1)
}

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let scale = Double(timebase.numer) / Double(timebase.denom)
// Scroll senders can be services below the physical device (e.g. the Kensington driver).
func serviceIDs(_ device: IOHIDDevice) -> Set<UInt64> {
    var iterator: io_iterator_t = 0
    guard IORegistryEntryCreateIterator(IOHIDDeviceGetService(device), kIOServicePlane,
        IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(iterator) }
    var ids = Set<UInt64>()
    while case let entry = IOIteratorNext(iterator), entry != 0 {
        defer { IOObjectRelease(entry) }
        var id: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS { ids.insert(id) }
    }
    return ids
}

var matchedIDs = Set<UInt64>()
for device in devices {
    var registryID: UInt64 = 0
    IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &registryID)
    let page = property(device, "PrimaryUsagePage"), usage = property(device, "PrimaryUsage")
    if registryID != 0 { matchedIDs.insert(registryID) }
    matchedIDs.formUnion(serviceIDs(device))
    print("# HID", page, usage, registryID, "interval-us", property(device, "ReportInterval"))
}

let receiverIDs = matchedIDs
IOHIDManagerRegisterInputReportWithTimeStampCallback(manager, { _, status, sender, type, id, data, count, ticks in
    guard status == kIOReturnSuccess, type == kIOHIDReportTypeInput, let sender else { return }
    let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
    let bytes = UnsafeBufferPointer(start: data, count: count)
    let page = property(device, "PrimaryUsagePage"), usage = property(device, "PrimaryUsage")
    let ns = UInt64(Double(ticks) * scale)
    if page == 1, usage == 2, let r = MouseReport(bytes, id: id) {
        print(ns, "mouse", r.buttons, r.x, r.y, r.wheel, r.pan)
        if r.wheel != 0 || r.pan != 0 { fflush(nil) }
    } else if page == 1, usage == 6 {
        // Only the receiver's auxiliary controls, never the Mac's keyboard.
        print(ns, "aux", id, bytes.map { String(format: "%02x", $0) }.joined())
        fflush(nil)
    } else {
        print(ns, "other", page, usage, id, count)
    }
}, nil)
IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, _ in
    print("# Receiver disconnected")
    CFRunLoopStop(CFRunLoopGetCurrent())
}, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
let status = IOHIDManagerOpen(manager, 0)
guard status == kIOReturnSuccess else {
    print("HID open failed", String(UInt32(bitPattern: status), radix: 16))
    exit(1)
}

// Match the same IOHID sender as MouseService's ScrollTap. Never suppress or change an event.
func observeScroll() -> CFMachPort? {
    guard !receiverIDs.isEmpty, copyHID != nil, senderID != nil else { return nil }
    let eventMask = [CGEventType.keyDown, .keyUp, .flagsChanged, .scrollWheel]
        .reduce(CGEventMask(1 << 14)) { $0 | (1 << $1.rawValue) }
    return CGEvent.tapCreate(tap: .cghidEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: eventMask, callback: { _, type, event, _ in
            if let hid = copyHID?(event)?.takeRetainedValue(), let id = senderID?(hid), receiverIDs.contains(id) {
                if type != .scrollWheel {
                    print(event.timestamp, "control", type.rawValue, id, event.flags.rawValue)
                    fflush(nil)
                    return Unmanaged.passUnretained(event)
                }
                print(event.timestamp, "scroll", event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
                      event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
                      event.getIntegerValueField(.scrollWheelEventIsContinuous), event.flags.rawValue, id)
                fflush(nil)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: nil)
}
typealias CopyHID = @convention(c) (CGEvent) -> Unmanaged<AnyObject>?
typealias SenderID = @convention(c) (AnyObject) -> UInt64
let symbols = dlopen(nil, RTLD_NOW)
let copyHID = dlsym(symbols, "CGEventCopyIOHIDEvent").map { unsafeBitCast($0, to: CopyHID.self) }
let senderID = dlsym(symbols, "IOHIDEventGetSenderID").map { unsafeBitCast($0, to: SenderID.self) }
let tap = observeScroll()
if let tap {
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .defaultMode)
}
print("# ready, scroll observer", tap != nil, "mouse: buttons x y wheel pan")
fflush(nil)
CFRunLoopRunInMode(.defaultMode, 600, false)
IOHIDManagerClose(manager, 0)
