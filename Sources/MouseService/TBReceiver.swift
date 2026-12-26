import Foundation
import IOKit.hid

/// Confined to the side-button run loop. Never seize the pointer or a general keyboard.
final class TBReceiver {
    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private weak var owner: TBInput?
    private let auxiliary: Bool
    private var rate = TBRate()
    private let scale: Double
    private var open = false

    init?(device: IOHIDDevice, auxiliary: Bool, owner: TBInput) {
        self.owner = owner
        self.device = device
        self.auxiliary = auxiliary
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        scale = Double(tb.numer) / Double(tb.denom)
        // Only enumerate the auxiliary service. Its scoped event tap receives the controls.
        guard !auxiliary else { return }
        guard IOHIDDeviceOpen(device, 0) == kIOReturnSuccess else { return nil }
        open = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, buffer, 64, { context, result, _, type, id, data, n, ticks in
            guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput, let context else { return }
            let reader = Unmanaged<TBReceiver>.fromOpaque(context).takeUnretainedValue()
            reader.receive(id, UnsafeBufferPointer(start: data, count: n), ticks)
        }, context)
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            Unmanaged<TBReceiver>.fromOpaque(context).takeUnretainedValue().owner?.removed()
        }, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.commonModes.rawValue)
    }

    private func receive(_ id: UInt32, _ bytes: UnsafeBufferPointer<UInt8>, _ ticks: UInt64) {
        guard id == 1, bytes.count == 9 || bytes.count == 8 else { return }
        let offset = bytes.count - 8
        // Some firmware emits idle zero reports. Only measure while moving.
        guard bytes[offset+2] | bytes[offset+3] | bytes[offset+4] | bytes[offset+5] != 0 else { return }
        let ns = UInt64(Double(ticks) * scale)
        func delta(_ i: Int) -> Int {
            Int(Int16(bitPattern: UInt16(bytes[offset+i]) | UInt16(bytes[offset+i+1]) << 8))
        }
        owner?.calibration.record(x: delta(2), y: delta(4), ns: ns)
        if let hz = rate.sample(ns: ns) { owner?.measured(hz) }
    }

    func close() {
        guard open else { return }
        open = false
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceRegisterRemovalCallback(device, nil, nil)
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, buffer, 64, nil, nil)
        IOHIDDeviceClose(device, 0)
    }

    deinit { close(); buffer.deallocate() }

    var senderIDs: Set<UInt64> {
        guard auxiliary else { return [] }
        let service = IOHIDDeviceGetService(device)
        var result = Set<UInt64>()
        func append(_ entry: io_registry_entry_t) {
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS && id != 0 { result.insert(id) }
        }
        append(service)
        var iterator: io_iterator_t = 0
        if IORegistryEntryCreateIterator(service, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                         &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                append(entry)
                IOObjectRelease(entry)
            }
        }
        return result
    }

    static func connect(_ owner: TBInput) -> [TBReceiver] {
        let manager = IOHIDManagerCreate(nil, 0)
        IOHIDManagerSetDeviceMatching(manager, ["VendorID": 0x047d, "ProductID": 0x823c,
                                               "PrimaryUsagePage": 1] as CFDictionary)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        func property(_ d: IOHIDDevice, _ name: String) -> Int? {
            IOHIDDeviceGetProperty(d, name as CFString) as? Int
        }
        guard Set(devices.compactMap { property($0, "LocationID") }).count == 1,
              let mouse = devices.first(where: { property($0, "PrimaryUsage") == 2 }),
              let reader = TBReceiver(device: mouse, auxiliary: false, owner: owner) else { return [] }
        guard let keyboard = devices.first(where: { property($0, "PrimaryUsage") == 6 }),
              let aux = TBReceiver(device: keyboard, auxiliary: true, owner: owner) else { return [reader] }
        return [reader, aux]
    }
}
