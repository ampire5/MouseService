import Foundation
import IOKit.hidsystem

/// Media events can lose their sender before CGEvent delivery. Translate just the requested
/// consumer usages on this receiver to F15–F17, then handle those keys by HID sender.
final class TBMediaKeys {
    private let client: IOHIDEventSystemClient
    private let service: IOHIDServiceClient
    private let key = "UserKeyMapping" as CFString
    private var installed: NSArray?
    private var original = NSArray()
    private(set) var mapped: Set<TBButton> = []

    private let ownerKey = "tb900-media-owner"
    private let registryID: String

    init?(ids: Set<UInt64>) {
        guard let client = SystemPointerDeviceService.makeEventClient(),
              let services = IOHIDEventSystemClientCopyServices(client) as? [AnyObject],
              let service = services.map({ unsafeDowncast($0, to: IOHIDServiceClient.self) }).first(where: {
                  guard let id = (IOHIDServiceClientGetRegistryID($0) as? NSNumber)?.uint64Value else { return false }
                  return ids.contains(id) && IOHIDServiceClientConformsTo($0, 1, 6) != 0
              }) else { return nil }
        guard let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
        registryID = id.stringValue
        self.client = client
        self.service = service
        // launchd may replace us without running restore(). Only reclaim the exact
        // mapping we recorded on this receiver, including the user's original prefix.
        guard let record = UserDefaults.standard.dictionary(forKey: ownerKey),
              record["id"] as? String == registryID,
              let map = record["map"] as? NSArray, map == current,
              let names = record["buttons"] as? [String] else { return }
        let buttons = Set(names.compactMap(TBButton.init(rawValue:)))
        let suffix = Self.assignments(buttons)
        guard !suffix.isEmpty, suffix.count == buttons.count, map.count >= suffix.count,
              map.subarray(with: NSRange(location: map.count - suffix.count, length: suffix.count)) as NSArray == suffix as NSArray else { return }
        original = map.subarray(with: NSRange(location: 0, length: map.count - suffix.count)) as NSArray
        installed = map
        mapped = buttons
    }

    static let codes: [(TBButton, UInt64, UInt64)] = [
        (.small2, 0xCD, 0x6A), (.small3, 0xEA, 0x6B), (.small4, 0xE9, 0x6C)
    ]
    static func requested(_ profile: TBProfile) -> Set<TBButton> {
        Set(codes.map { $0.0 }.filter {
            profile.action($0) != $0.standard || profile.modifier == $0 || profile.longPress[$0] != nil || profile.hasChord($0)
        })
    }

    private var current: NSArray {
        IOHIDServiceClientCopyProperty(service, key) as? NSArray ?? []
    }

    private static func assignments(_ requested: Set<TBButton>) -> [[String: UInt64]] {
        codes.filter { requested.contains($0.0) }.map { _, usage, target in
            ["HIDKeyboardModifierMappingSrc": (0xC << 32) | usage,
             "HIDKeyboardModifierMappingDst": (0x7 << 32) | target]
        }
    }

    func apply(_ requested: Set<TBButton>) -> Bool {
        if mapped == requested && (installed == nil || current == installed) { return true }
        restore()
        guard !requested.isEmpty else { return true }
        original = current
        // Do not displace another mapper's assignments.
        guard let existing = original as? [[String: NSNumber]] else { return false }
        let additions = Self.assignments(requested)
        let reserved = Set(additions.flatMap { $0.values })
        guard !existing.contains(where: { $0.values.contains { reserved.contains($0.uint64Value) } }) else { return false }
        let map = original.addingObjects(from: additions) as NSArray
        guard IOHIDServiceClientSetProperty(service, key, map) else { return false }
        guard current == map else {
            _ = IOHIDServiceClientSetProperty(service, key, original)
            return false
        }
        UserDefaults.standard.set(["id": registryID, "map": map, "buttons": requested.map(\.rawValue)] as [String: Any], forKey: ownerKey)
        installed = map
        mapped = requested
        return true
    }

    func restore() {
        if let installed, current == installed {
            if IOHIDServiceClientSetProperty(service, key, original), current == original {
                UserDefaults.standard.removeObject(forKey: ownerKey)
            }
        }
        installed = nil
        mapped = []
    }
}
