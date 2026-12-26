import Foundation
import Testing
import PointerCore
@testable import MouseService

/// Only the IOKit boundary is replaced: rules, device bookkeeping and property writes run normally.
@MainActor private final class HIDService: PointerDeviceService {
    let id: UInt64
    var identity = DeviceIdentity(vendorID: 0x1234, productID: 0x5678, category: .mouse)
    let accelerationKey = "HIDMouseAcceleration"
    var acceptsWrites = true
    var hidesUserCurve = false
    var properties: [String: CFTypeRef] = [
        "HIDPointerResolution": NSNumber(value: 400 * 65536),
        "HIDMouseAcceleration": NSNumber(value: 65536),
        "HIDUseLinearScalingMouseAcceleration": NSNumber(value: 1),
    ]
    var writes = 0

    init(_ id: UInt64) { self.id = id }
    func property(_ key: String) -> CFTypeRef? {
        if hidesUserCurve && key == "UserPointerAccelCurvesKey" { return nil }
        return properties[key]
    }
    func setProperty(_ key: String, _ value: CFTypeRef) -> Bool {
        writes += 1
        guard acceptsWrites else { return false }
        properties[key] = value
        return true
    }
}

private func writePointerConfig(to url: URL) throws {
    try """
    devices:
      Mouse:
        id: 1234:5678
        speed: 0.5
        acceleration: 0.25
        reverse-scroll: vertical
    """.write(to: url, atomically: true, encoding: .utf8)
}

@Test @MainActor func changingProfilesAppliesAndClearsHIDCurves() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yaml")
    defer { try? FileManager.default.removeItem(at: url) }
    let service = HIDService(1)
    let pointer = PointerDevices(configURL: url, services: { [service] })
    func select(_ profile: String) throws {
        try """
        devices:
          Mouse: { id: '1234:5678', pointer-profile: \(profile) }
        """.write(to: url, atomically: true, encoding: .utf8)
        pointer.reload()
    }

    try select("windows-epp")
    pointer.rescan()
    let windows = service.properties["UserPointerAccelCurvesKey"] as? [[String: Int]]
    #expect(windows?.first?["HIDAccelGainParabolic"] ?? 0 > 0)
    #expect((service.properties["HIDUseLinearScalingMouseAcceleration"] as? NSNumber)?.intValue == 0)
    try select("linear")
    #expect((service.properties["UserPointerAccelCurvesKey"] as? [[String: Int]])?.first?["HIDAccelGainParabolic"] == 0)
    try select("macos")
    #expect((service.properties["UserPointerAccelCurvesKey"] as? NSArray)?.count == 0)
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 14745)
}

@MainActor private func configuredPointer(_ services: @escaping () -> [any PointerDeviceService]?) throws -> PointerDevices {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yaml")
    try writePointerConfig(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let pointer = PointerDevices(configURL: url, services: services)
    pointer.reload()
    pointer.rescan()
    return pointer
}

@Test @MainActor func startupInMacOSProfileClearsUnreadableUserCurve() throws {
    let service = HIDService(1)
    // The system filter can keep a curve from an earlier process without exposing it to property readers.
    service.hidesUserCurve = true
    service.properties["UserPointerAccelCurvesKey"] = [["HIDAccelIndex": 65536, "HIDAccelGainLinear": 28180]] as NSArray

    _ = try configuredPointer { [service] }

    #expect((service.properties["UserPointerAccelCurvesKey"] as? NSArray)?.count == 0)
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
}

@Test @MainActor func startupFindsScrollDevicePublishedAfterFirstScan() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yaml")
    try writePointerConfig(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let service = HIDService(20)
    var current: [any PointerDeviceService] = []
    let pointer = PointerDevices(configURL: url, services: { current })
    pointer.start()
    defer { pointer.stop() }
    #expect(pointer.scrollRules.isEmpty)

    current = [service]
    try await Task.sleep(for: .milliseconds(1250))
    #expect(pointer.scrollRules.rule(for: 20)?.decide(deltaX: 0, deltaY: 3, flags: [])
        == .negate(x: false, y: true))
}

@Test @MainActor func wakeRefreshesScrollSenderAndPointerService() throws {
    let before = HIDService(10)
    let after = HIDService(20)
    var current: [any PointerDeviceService] = [before]
    let pointer = try configuredPointer { current }
    #expect(pointer.scrollRules.rule(for: 10)?.reverseVertical == true)

    before.acceptsWrites = false
    current = [after]
    pointer.systemDidWake()

    #expect(pointer.scrollRules.rule(for: 10) == nil)
    #expect(pointer.scrollRules.rule(for: 20)?.decide(deltaX: 0, deltaY: 3, flags: [])
        == .negate(x: false, y: true))
    #expect((after.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
}

@Test @MainActor func wakeRefreshesHandleWithSameRegistryIDAndKeepsOriginalValues() throws {
    let before = HIDService(10)
    let after = HIDService(10)
    after.properties["HIDPointerResolution"] = NSNumber(value: 999)
    var current: [any PointerDeviceService] = [before]
    let pointer = try configuredPointer { current }
    before.acceptsWrites = false
    current = [after]
    pointer.systemDidWake()

    #expect((after.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    pointer.restoreAll()
    #expect((after.properties["HIDPointerResolution"] as? NSNumber)?.intValue == 26214400)
}

@Test @MainActor func wakeReappliesAfterHIDFinishesResuming() async throws {
    let service = HIDService(10)
    let pointer = try configuredPointer { [service] }
    service.acceptsWrites = false
    pointer.systemDidWake()
    service.properties["HIDMouseAcceleration"] = NSNumber(value: 65536)
    service.acceptsWrites = true
    try await Task.sleep(for: .milliseconds(1200))
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    withExtendedLifetime(pointer) {}
}

@Test @MainActor func failedPropertyWriteIsRetriedOnNextScan() throws {
    let service = HIDService(10)
    service.acceptsWrites = false
    let pointer = try configuredPointer { [service] }
    service.acceptsWrites = true
    pointer.rescan()
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
}

@Test @MainActor func hotplugDuringWakeKeepsTheForcedDelayedApply() async throws {
    let service = HIDService(10)
    let pointer = try configuredPointer { [service] }
    pointer.systemDidWake()
    pointer.deviceListChanged()
    // macOS can reset properties after the initial successful wake write.
    service.properties["HIDMouseAcceleration"] = NSNumber(value: 65536)
    try await Task.sleep(for: .milliseconds(1200))
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    withExtendedLifetime(pointer) {}
}

@Test @MainActor func delayedWakeScanFindsAServiceUnavailableAtWake() async throws {
    let before = HIDService(10)
    let after = HIDService(20)
    var current: [any PointerDeviceService]? = [before]
    let pointer = try configuredPointer { current }
    current = nil
    pointer.systemDidWake()
    current = [after]
    try await Task.sleep(for: .milliseconds(1200))
    #expect(pointer.scrollRules.rule(for: 10) == nil)
    #expect(pointer.scrollRules.rule(for: 20)?.reverseVertical == true)
    #expect((after.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
}

@Test @MainActor func emptyWakeEnumerationDoesNotReplaceOriginalProperties() async throws {
    let before = HIDService(10)
    let after = HIDService(10)
    var current: [any PointerDeviceService] = [before]
    let pointer = try configuredPointer { current }
    after.properties = before.properties
    current = []
    pointer.systemDidWake()
    #expect(pointer.scrollRules.isEmpty)
    current = [after]
    try await Task.sleep(for: .milliseconds(1200))
    #expect(pointer.scrollRules.rule(for: 10)?.reverseVertical == true)
    pointer.restoreAll()
    #expect((after.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 65536)
    #expect((after.properties["HIDPointerResolution"] as? NSNumber)?.intValue == 26214400)
}

@Test @MainActor func freshInstallCreatesConfigAndAppliesSavedOverrides() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let url = directory.appendingPathComponent("config.yaml")
    defer { try? FileManager.default.removeItem(at: directory) }
    let mouse = HIDService(100)
    let pointer = PointerDevices(configURL: url, services: { [mouse] })
    pointer.start()
    defer { pointer.stop() }
    try #require(FileManager.default.fileExists(atPath: url.path))
    #expect((mouse.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 14745)
    try """
    devices:
      Mouse: { id: "1234:5678", speed: 0.5, acceleration: 0.25 }
    """.write(to: url, atomically: true, encoding: .utf8)
    for _ in 0..<100 {
        if (mouse.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384 { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect((mouse.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    #expect((mouse.properties["HIDPointerResolution"] as? NSNumber)?.intValue == 5073754)
}

@Test @MainActor func asynchronousReloadAppliesNewRulesAndKeepsLastValidRulesOnError() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.yaml")
    let mouse = HIDService(200)
    let pointer = PointerDevices(configURL: url, services: { [mouse] })
    pointer.rescan()
    defer { pointer.restoreAll() }
    try "devices:\n  Mouse: { id: '1234:5678', acceleration: 0.25 }\n"
        .write(to: url, atomically: true, encoding: .utf8)
    await pointer.reloadFromDisk()
    #expect((mouse.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    try "devices: [".write(to: url, atomically: true, encoding: .utf8)
    await pointer.reloadFromDisk()
    #expect((mouse.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    #expect(pointer.summary.hasPrefix("config.yaml:"))
}

@Test @MainActor func reconnectWithSameIDReappliesAndPreservesOriginalsAcrossEmptyScan() throws {
    let first = HIDService(10)
    var current = [first]
    let pointer = try configuredPointer { current }
    defer { pointer.stop() }
    current = []
    pointer.deviceListChanged()
    #expect(pointer.connectedDevices.isEmpty)
    #expect(pointer.scrollRules.isEmpty)

    let second = HIDService(10)
    second.properties = first.properties
    second.properties["HIDMouseAcceleration"] = NSNumber(value: 65536)
    current = [second]
    pointer.deviceListChanged()
    #expect((second.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    #expect(pointer.scrollRules.rule(for: 10)?.reverseVertical == true)
    pointer.restoreAll()
    #expect((second.properties["HIDPointerResolution"] as? NSNumber)?.intValue == 26214400)
}

@Test @MainActor func hotplugRefreshesIdentityAndReappliesAfterSystemReset() async throws {
    let service = HIDService(10)
    let complete = service.identity
    service.identity = DeviceIdentity(vendorID: 0, productID: 0, category: .mouse)
    let pointer = try configuredPointer { [service] }
    defer { pointer.stop() }
    service.identity = complete
    pointer.deviceListChanged()
    #expect(pointer.connectedDevices == [complete])
    #expect(pointer.scrollRules.rule(for: 10)?.reverseVertical == true)
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    service.properties["HIDMouseAcceleration"] = NSNumber(value: 65536)
    try await Task.sleep(for: .milliseconds(1250))
    #expect((service.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
}

@Test @MainActor func firstMousePublishedAfterOneSecondUpdatesPickerAndAppliesRules() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try writePointerConfig(to: url)
    var current: [HIDService] = []
    let pointer = PointerDevices(configURL: url, services: { current })
    pointer.reload()
    defer { pointer.stop() }
    let name = "MouseServiceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = DeviceSettingsController(file: DevicePreferencesFile(url: url),
                                         preferences: ServiceSettings(defaults: defaults))
    model.connectedDevices = { pointer.connectedDevices }
    pointer.onSettingsChange = { Task { await model.refresh() } }
    defer { pointer.onSettingsChange = nil }
    pointer.deviceListChanged()
    try await Task.sleep(for: .milliseconds(1250))
    #expect(model.devices.isEmpty)
    let mouse = HIDService(20)
    current = [mouse]
    for _ in 0..<80 {
        if model.selection?.connected == true { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(model.selectedDevice == mouse.identity)
    #expect(model.selection?.connected == true)
    #expect(pointer.scrollRules.rule(for: 20)?.reverseVertical == true)
    #expect((mouse.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
}

@Test @MainActor func reconnectWithoutEmptyScanWritesToNewHandleAndStopCancelsRetries() async throws {
    let first = HIDService(10)
    let replacement = HIDService(10)
    var current = [first]
    let pointer = try configuredPointer { current }
    current = [replacement]
    pointer.deviceListChanged()
    #expect((replacement.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 16384)
    pointer.stop()
    let writes = replacement.writes
    try await Task.sleep(for: .milliseconds(1250))
    #expect(replacement.writes == writes)
    #expect((replacement.properties["HIDMouseAcceleration"] as? NSNumber)?.intValue == 65536)
}

@Test @MainActor func trackballTuningOnlyTouchesReceiverAndRestoresOnDisable() {
    let trackball = HIDService(1), other = HIDService(2)
    trackball.identity = DeviceIdentity(vendorID: 0x047d, productID: 0x823c, category: .mouse)
    let pointer = PointerDevices(services: { [trackball, other] })
    pointer.rescan()
    let baseline = (trackball.properties["HIDPointerResolution"] as? NSNumber)?.intValue
    let otherWrites = other.writes
    pointer.trackball.enabled = true
    pointer.trackball.base.adaptive = true
    pointer.trackball.base.sensitivity = 2
    pointer.rescan()
    #expect((trackball.properties["HIDPointerResolution"] as? NSNumber)?.intValue == 200 * 65536)
    #expect(other.writes == otherWrites)
    pointer.trackball.enabled = false
    pointer.refreshTrackball()
    #expect((trackball.properties["HIDPointerResolution"] as? NSNumber)?.intValue == baseline)
    #expect(other.writes == otherWrites)
}
