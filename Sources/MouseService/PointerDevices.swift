import AppKit
import IOKit
import IOKit.hidsystem
import os
import PointerCore

/// The scroll rule of each device by its service's registry ID (the sender ID of its events): written on the main
/// thread when the rules, the devices or the frontmost app change, read by `ScrollTap` for every scroll event.
final class ScrollRules: Sendable {
    private let rules = OSAllocatedUnfairLock(initialState: [UInt64: ScrollRule]())

    func rule(for sender: UInt64) -> ScrollRule? { rules.withLock { $0[sender] } }
    func set(_ new: [UInt64: ScrollRule]) { rules.withLock { $0 = new } }
    var isEmpty: Bool { rules.withLock { $0.isEmpty } }
}

/// LinearMouse's part (pointer and wheel spec): the rules of `~/.config/mouseservice/config.yaml` applied to every
/// mouse and trackpad. Pointer speed and acceleration are the devices' own HID properties, written when a device
/// appears, the rules change or (with app rules) another app comes in front, and only when they differ from what was
/// written; the values a device had when first seen go back when no rule covers it any more and at quit. The scroll
/// rules go to `scrollRules` for the tap. Nothing runs at rest: IOKit says when a device comes or goes, the file
/// source when the config changes.
@MainActor final class PointerDevices {
    let scrollRules = ScrollRules()
    var masterSenderIDs: Set<UInt64> {
        let ids = devices.values.filter {
            let identity = $0.identity
            return identity.category == .mouse && identity.vendorID == 0x046d &&
                (identity.productID == 0xc548 || identity.productName?.contains("MX Master 4") == true)
        }.map(\.id)
        return ids.count == 1 ? Set(ids) : []
    }
    var onSettingsChange: (() -> Void)?
    var connectedDevices: [DeviceIdentity] { devices.values.map(\.identity).sorted {
        ($0.productName ?? "") < ($1.productName ?? "")
    } }
    /// For the menu: how many schemes and devices, or what is wrong with the file.
    var summary: String {
        if let rulesError { return "config.yaml: \(rulesError)" }
        let mice = devices.values.filter { $0.identity.category == .mouse }
        let set = mice.filter { $0.applied != nil || scrollRules.rule(for: $0.id) != nil }.count
        return "Connected mice: \(set) of \(mice.count) set"
    }

    static let configURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/mouseservice/config.yaml")
    /// What the config was before 2026-10-28: LinearMouse's schemes; migrated once into `config.yaml`.
    private static let legacyURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/mouseservice/devices.json")
    private static let linearMouseURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/linearmouse/linearmouse.json")
    private static let log = Logger(subsystem: "local.mouseservice", category: "Pointer")

    private struct Device {
        let id: UInt64
        var service: any PointerDeviceService
        var identity: DeviceIdentity
        /// The property the acceleration goes to (`HIDPointerAccelerationType`).
        var accelerationKey: String
        /// The values before MouseService wrote any (nil: the device did not report one, nothing to give back).
        var original: (resolution: CFTypeRef?, acceleration: CFTypeRef?, linear: CFTypeRef?, curve: NSArray)
        /// What MouseService last wrote; nil: nothing, the device has its own values.
        var applied: PointerSettings?
        var tuning: TBProfile?
        /// A failed write must be retried even when the requested settings have not changed.
        var needsApply = false
        var curveNeedsRestore = false
    }

    private let services: () -> [any PointerDeviceService]?
    private let rulesURL: URL
    private var devices: [UInt64: Device] = [:]
    /// Preserve original properties across gaps in HID enumeration until the last settling scan.
    private var detached: [UInt64: Device] = [:]
    private var rules = DeviceRules.empty
    /// What is wrong with config.yaml; the rules read before stay in force.
    private var rulesError: String?
    private var loadGeneration = 0
    private var frontmost: String?
    var trackball = TBSettings()
    var updateTrackball: ((UInt64?, TBProfile?, String?) -> Void)?
    func refreshTrackball() { reapply(force: false) }
    private var appObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var fileSource: DispatchSourceFileSystemObject?
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var settling: Task<Void, Never>?
    private var pendingChange: DispatchWorkItem?

    init(configURL: URL = PointerDevices.configURL, services: (() -> [any PointerDeviceService]?)? = nil) {
        rulesURL = configURL
        if let services {
            self.services = services
            return
        }
        self.services = SystemPointerDeviceService.enumerate
    }

    func start() {
        if rulesURL == Self.configURL { migrateIfNeeded() }
        Self.ensureConfigFile(at: rulesURL)
        loadRules()
        watchConfig()
        watchDevices()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
        frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { self?.activated(app) }
        }
        // At login the event system can still be publishing services from devices already in the registry.
        deviceListChanged()
    }

    func systemDidWake() {
        Self.log.notice("System woke: refreshing pointer services and settings")
        deviceListChanged()
    }

    func stop() {
        loadGeneration += 1
        pendingChange?.cancel()
        pendingChange = nil
        settling?.cancel()
        settling = nil
        detached.removeAll()
        let center = NSWorkspace.shared.notificationCenter
        if let wakeObserver { center.removeObserver(wakeObserver) }
        if let appObserver { center.removeObserver(appObserver) }
        wakeObserver = nil
        appObserver = nil
        fileSource?.cancel()
        fileSource = nil
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators.removeAll()
        restoreAll()
    }

    private func activated(_ app: String?) {
        guard app != frontmost else { return }
        frontmost = app
        if rules.dependsOnApp || trackball.enabled { reapply(force: false) }
    }

    /// Reads the file again and writes every device's settings anew (another program may have changed them).
    func reload() {
        loadGeneration += 1
        loadRules()
        reapply(force: true)
        onSettingsChange?()
    }

    /// The interactive/file-watcher path parses away from the main actor, then applies only the newest result.
    func reloadFromDisk() async {
        loadGeneration += 1
        let request = loadGeneration
        let url = rulesURL
        do {
            let parsed = try await Task.detached(priority: .utility) {
                let data = try Data(contentsOf: url)
                return try DeviceRules(yaml: String(decoding: data, as: UTF8.self))
            }.value
            guard request == loadGeneration else { return }
            rules = parsed
            rulesError = nil
            reapply(force: true)
            onSettingsChange?()
        } catch {
            guard request == loadGeneration else { return }
            rulesError = error.localizedDescription
            onSettingsChange?()
        }
    }

    /// Gives every device the values it had before MouseService: at quit.
    func restoreAll() {
        for id in devices.keys { restore(id) }
    }

    // MARK: Rules

    /// The first start without `config.yaml`: the old `devices.json` (kept as `devices.json.bak`), else LinearMouse's own
    /// file, written as YAML (`DevicesMigration`).
    private func migrateIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: Self.configURL.path) else { return }
        let (source, name): (URL, String) = fm.fileExists(atPath: Self.legacyURL.path)
            ? (Self.legacyURL, "devices.json") : (Self.linearMouseURL, "LinearMouse's configuration")
        guard let data = try? Data(contentsOf: source) else { return }
        do {
            let yaml = DevicesMigration.yaml(from: try LegacyDeviceRules(json: data), source: name)
            try fm.createDirectory(at: Self.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try yaml.write(to: Self.configURL, atomically: true, encoding: .utf8)
            if source == Self.legacyURL {
                try fm.moveItem(at: source, to: source.appendingPathExtension("bak"))
            }
            Self.log.notice("Migrated \(name, privacy: .public) into config.yaml")
        } catch {
            Self.log.error("Migration to config.yaml failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The file `Edit Devices Config…` opens: made with a short example when there is none.
    static func ensureConfigFile(at configURL: URL = PointerDevices.configURL) {
        guard !FileManager.default.fileExists(atPath: configURL.path) else { return }
        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.template.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private static let template = """
    # MouseService: pointer and wheel per device. Saved changes are read at once.
    # A device is named once; its id is vendor:product in hex (the menu's device list or System Information shows them).
    #
    # devices:
    #   MX Master 4:
    #     id: 46d:c548
    #     category: mouse              # show in the device picker when disconnected
    #     speed: 0.125                  # 0…1
    #     acceleration: 0.225           # 0…40
    #     disable-acceleration: false
    #     pointer-profile: macos      # macos | linear | windows-epp | libinput-adaptive
    #     reverse-scroll: vertical      # none | vertical | horizontal | both
    #     ignore-horizontal-scroll-with: [command, control]   # also ignore-vertical-scroll-with; shift, option
    #     apps:
    #       com.example.App: { speed: 0.066 }    # the frontmost app's bundle ID; the same fields
    #   Some trackpad:
    #     id: 4c:265
    #     serial: "AA:BB:CC:DD:EE:FF"    # optional: only that unit

    devices:

    """

    /// A broken file keeps the rules in force and says so in the menu.
    private func loadRules() {
        guard let data = try? Data(contentsOf: rulesURL) else {
            rules = .empty
            rulesError = "missing"
            return
        }
        do {
            rules = try DeviceRules(yaml: String(decoding: data, as: UTF8.self))
            if !rules.ignoredFields.isEmpty {
                Self.log.notice("config.yaml: ignored \(self.rules.ignoredFields.joined(separator: ", "), privacy: .public)")
            }
            rulesError = nil
        } catch {
            rulesError = "\(error)"
            Self.log.error("config.yaml: \(String(describing: error), privacy: .public)")
        }
    }

    /// The file is watched itself; an editor that saves by replacing it ends the watch, which is then set up anew.
    private func watchConfig() {
        fileSource?.cancel()
        fileSource = nil
        let fd = open(rulesURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            let replaced = !source.data.isDisjoint(with: [.delete, .rename])
            MainActor.assumeIsolated {
                guard let self else { return }
                if replaced { self.watchConfig() }
                Task { await self.reloadFromDisk() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileSource = source
    }

    // MARK: Devices

    /// Physical devices and their event services can appear and disappear at different times.
    private func watchDevices() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { info, iterator in
            while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
            let devices = Unmanaged<PointerDevices>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { devices.scheduleDeviceChange() }
        }
        for name in ["IOHIDDevice", "IOHIDEventService"] {
            for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                let result = IOServiceAddMatchingNotification(port, type, IOServiceMatching(name),
                                                              callback, me, &iterator)
                guard result == KERN_SUCCESS else {
                    Self.log.error("Could not watch \(name): \(result)")
                    continue
                }
                while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
                iterators.append(iterator)
            }
        }
    }

    // A single physical connection can publish several collections and event services together.
    private func scheduleDeviceChange() {
        guard pendingChange == nil else { return }
        let change = DispatchWorkItem { [weak self] in
            self?.pendingChange = nil
            self?.deviceListChanged()
        }
        pendingChange = change
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: change)
    }

    func deviceListChanged() {
        settling?.cancel()
        // HID can publish late or reset properties after accepting a write, even with the same ID.
        settling = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
                self?.rescan(force: true)
                try await Task.sleep(for: .seconds(3))
                self?.rescan(force: true)
                self?.detached.removeAll()
                self?.settling = nil
            } catch { return }
        }
        rescan(force: true)
    }

    func rescan(force: Bool = false) {
        guard let list = services() else {
            Self.log.error("Could not enumerate HID services, keeping the last device list")
            return
        }
        let previous = connectedDevices
        var seen = Set<UInt64>()
        for service in list {
            let id = service.id
            seen.insert(id)
            if var device = devices[id] ?? detached.removeValue(forKey: id) {
                // A resumed service may have the same registry ID but a new client handle. Keep the original
                // properties: reading them again here could capture our own previously applied settings.
                if device.accelerationKey != service.accelerationKey {
                    device.accelerationKey = service.accelerationKey
                    device.original.acceleration = service.property(service.accelerationKey)
                    device.needsApply = true
                }
                device.identity = service.identity
                device.service = service
                devices[id] = device
                continue
            }
            let identity = service.identity
            let accelerationKey = service.accelerationKey
            devices[id] = Device(id: id, service: service, identity: identity, accelerationKey: accelerationKey,
                                 original: (service.property("HIDPointerResolution"), service.property(accelerationKey),
                                            service.property("HIDUseLinearScalingMouseAcceleration"),
                                            service.property(PointerAccelerationCurve.property) as? NSArray ?? []),
                                 applied: nil)
            Self.log.info("Device \(identity.productName ?? "?", privacy: .public) \(String(format: "%04x:%04x", identity.vendorID, identity.productID), privacy: .public) \(identity.category.rawValue, privacy: .public)")
        }
        for id in devices.keys where !seen.contains(id) {
            if settling != nil { detached[id] = devices[id] }
            devices[id] = nil
        }
        reapply(force: force)
        if previous != connectedDevices { onSettingsChange?() }
    }

    /// Every device's pointer settings and the scroll snapshot from the rules and the frontmost app.
    private func reapply(force: Bool) {
        let receivers = devices.values.filter { $0.identity.isTB900 }
        let receiver = receivers.count == 1 ? receivers.first?.id : nil
        let profile = trackball.enabled ? trackball.profile(frontmost) : nil
        updateTrackball?(receiver, profile, frontmost)
        var scroll: [UInt64: ScrollRule] = [:]
        for id in devices.keys {
            guard let device = devices[id] else { continue }
            let resolved = rules.resolve(device.identity, app: frontmost)
            if resolved.scroll != .none { scroll[id] = resolved.scroll }
            let tuning = receiver == id && profile?.adaptive == true ? profile : nil
            if resolved.pointer.isEmpty && tuning == nil {
                if device.applied != nil { restore(id) }
            } else if force || device.needsApply || resolved.pointer != device.applied || tuning != device.tuning {
                write(resolved.pointer, to: id, tuning: tuning)
            }
        }
        scrollRules.set(scroll)
    }

    private func write(_ settings: PointerSettings, to id: UInt64, tuning: TBProfile? = nil) {
        guard var device = devices[id] else { return }
        let s = device.service
        var succeeded = true
        @discardableResult func set(_ key: String, _ value: CFTypeRef?) -> Bool {
            guard let value else { return true }
            if !s.setProperty(key, value) {
                succeeded = false
                Self.log.error("Could not set \(key, privacy: .public) on \(device.identity.productName ?? "?", privacy: .public)")
                return false
            }
            return true
        }
        // Truncated, as LinearMouse writes it: the same numbers in the device.
        func fixed(_ v: Double) -> CFTypeRef { NSNumber(value: Int32(clamping: Int(v * 65536))) }
        // Written whenever a rule covers the device, as LinearMouse does: the system's default is 1 (linear scaling),
        // and with it LinearMouse's accelerations make the pointer far slower (seen 2026-10-27).
        let curve = tuning.map(PointerAccelerationCurve.init(trackball:)) ?? PointerAccelerationCurve(settings.profile)
        let linear = curve == nil && settings.disableAcceleration == true
        if device.original.linear != nil {
            set("HIDUseLinearScalingMouseAcceleration", NSNumber(value: linear ? 1 : 0))
        }
        if let tuning {
            // Anchor 1× to the measured macOS TB900 resolution, independent of hardware DPI.
            set("HIDPointerResolution", fixed(400 / tuning.sensitivity))
        } else if let speed = settings.speed {
            set("HIDPointerResolution", fixed(min(max(PointerMath.resolution(speed: speed), 10), 1995)))
        } else {
            set("HIDPointerResolution", device.original.resolution)
        }
        var curveApplied = false
        if let curve {
            curveApplied = set(PointerAccelerationCurve.property, curve.hidValue)
            device.curveNeedsRestore = device.curveNeedsRestore || curveApplied
        } else if device.identity.category == .mouse {
            // The HID filter can retain an override after a restart without exposing it to property readers.
            // Clear it explicitly so the macOS profile uses the device's native curves.
            if set(PointerAccelerationCurve.property, NSArray()) {
                device.curveNeedsRestore = device.original.curve.count > 0
            }
        } else if device.curveNeedsRestore {
            device.curveNeedsRestore = !set(PointerAccelerationCurve.property, device.original.curve)
        }
        // The resolution takes effect once the acceleration is written after it (LinearMouse's PointerKit).
        if curveApplied {
            set(device.accelerationKey, fixed(PointerAccelerationCurve.index))
        } else if linear && device.original.linear == nil {
            set(device.accelerationKey, fixed(-1))
        } else if let acceleration = settings.acceleration {
            set(device.accelerationKey, fixed(acceleration))
        } else {
            set(device.accelerationKey, device.original.acceleration)
        }
        device.tuning = tuning
        device.applied = settings
        device.needsApply = !succeeded
        devices[id] = device
        Self.log.info("\(device.identity.productName ?? "?", privacy: .public): speed \(settings.speed ?? -1) acceleration \(settings.acceleration ?? -1)")
    }

    private func restore(_ id: UInt64) {
        guard var device = devices[id], device.applied != nil else { return }
        let s = device.service
        if let v = device.original.linear { _ = s.setProperty("HIDUseLinearScalingMouseAcceleration", v) }
        if let v = device.original.resolution { _ = s.setProperty("HIDPointerResolution", v) }
        if device.curveNeedsRestore {
            device.curveNeedsRestore = !s.setProperty(PointerAccelerationCurve.property, device.original.curve)
        }
        if let v = device.original.acceleration { _ = s.setProperty(device.accelerationKey, v) }
        if !device.curveNeedsRestore { device.applied = nil }
        device.needsApply = device.curveNeedsRestore
        devices[id] = device
    }
}
