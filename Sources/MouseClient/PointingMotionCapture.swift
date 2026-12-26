import AppKit
import GameController
import MouseContract

/// A direct motion report. Device identity and raw source matching stay in the shared client.
public struct PointingMotionSample: Sendable {
    public let x: Double
    public let y: Double
    public let time: Double
    public let calibration: PointingMotionCalibration?
    private let usesLegacyCalibration: Bool

    public init(x: Double, y: Double, time: Double, calibration: PointingMotionCalibration? = nil,
                usesLegacyCalibration: Bool = false) {
        self.x = x
        self.y = y
        self.time = time
        self.calibration = calibration
        self.usesLegacyCalibration = usesLegacyCalibration
    }

    /// Converts the report using the configured source profile; an old application's saved calibration is a fallback.
    public func scaled(fallback: PointingMotionCalibration? = nil, defaultSensitivity: Double,
                       fine: Bool = false, rate: inout PointingRate) -> (travel: Double, sensitivity: Double) {
        let tuning = calibration ?? (usesLegacyCalibration ? fallback : nil)
        let delta: Double
        if let tuning, tuning.accelerates, !fine {
            delta = rate.travel(x, at: time, threshold: tuning.accelerationThreshold, maximum: tuning.maximumGain)
        } else {
            rate = PointingRate()
            delta = x
        }
        return (fine ? delta / 4 : delta, tuning?.sensitivity ?? defaultSensitivity)
    }
}

/// Parks and hides the cursor while Game Controller delivers unaccelerated mouse movement.
@MainActor
public final class PointingMotionCapture {
    private var sourceName: String?
    public var profile = PointingProfile.empty
    public static func prepare() { _ = GCMouse.mice() }
    public static func canCapture(source: String) -> Bool { !available(source).isEmpty }
    private static func usesLegacyCalibration(source: String?) -> Bool {
        guard let source else { return false }
        return source.contains("TB900")
    }
    public func calibration(for source: String?, fallback: PointingMotionCalibration? = nil) -> PointingMotionCalibration? {
        profile.calibration(for: source) ?? (Self.usesLegacyCalibration(source: source) ? fallback : nil)
    }
    public init() {
        // Device enumeration starts asynchronously on first access.
        _ = GCMouse.mice()
    }

    private static func available(_ name: String?) -> [GCMouseInput] {
        let mice = GCMouse.mice().filter { name == nil || $0.vendorName == name }
        guard name == nil || mice.count == 1 else { return [] }
        return mice.compactMap(\.mouseInput)
    }

    private var inputs: [GCMouseInput] = []
    private var observers: [NSObjectProtocol] = []
    private var generation = 0
    private var onMove: (@MainActor (PointingMotionSample) -> Void)?
    private var onDisconnect: (@MainActor () -> Void)?

    /// Cursor association is global. Let a viewer yield to another mouse on its first movement.
    public var onOtherMouse: (@MainActor () -> Void)?
    private var otherInputs: [GCMouseInput] = []

    public var isActive: Bool { onMove != nil }

    public func start(sourceName: String? = nil, onMove: @escaping @MainActor (PointingMotionSample) -> Void, onDisconnect: @escaping @MainActor () -> Void) -> Bool {
        guard !isActive else { return false }
        let mice = Self.available(sourceName)
        guard !mice.isEmpty, CGAssociateMouseAndMouseCursorPosition(0) == .success else { return false }
        NSCursor.hide()
        self.sourceName = sourceName
        self.onMove = onMove
        self.onDisconnect = onDisconnect
        updateInputs(mice)
        let center = NotificationCenter.default
        for name in [Notification.Name.GCMouseDidConnect, .GCMouseDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.devicesChanged() }
            })
        }
        return true
    }

    public func stop() {
        guard isActive else { return }
        sourceName = nil
        onMove = nil
        onDisconnect = nil
        updateInputs([])
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
    }

    private func devicesChanged() {
        let mice = Self.available(sourceName)
        if mice.isEmpty {
            let notify = onDisconnect
            stop()
            notify?()
        } else {
            updateInputs(mice)
        }
    }

    private func updateInputs(_ mice: [GCMouseInput]) {
        generation += 1
        let generation = generation
        for input in inputs { input.mouseMovedHandler = nil }
        for input in otherInputs { input.mouseMovedHandler = nil }
        otherInputs = []
        if onOtherMouse != nil, sourceName != nil, !mice.isEmpty {
            otherInputs = GCMouse.mice().compactMap(\.mouseInput).filter { candidate in
                candidate.mouseMovedHandler == nil && !mice.contains { $0 === candidate }
            }
            for input in otherInputs {
                input.mouseMovedHandler = { [weak self] _, dx, dy in
                    guard dx != 0 || dy != 0 else { return }
                    MainActor.assumeIsolated {
                        guard let self, self.generation == generation else { return }
                        self.onOtherMouse?()
                    }
                }
            }
        }
        inputs = mice
        for input in inputs {
            let identifier = GCMouse.mice().first { $0.mouseInput === input }?.vendorName
            let usesLegacyCalibration = Self.usesLegacyCalibration(source: identifier)
            input.mouseMovedHandler = { [weak self] _, dx, dy in
                guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
                let time = ProcessInfo.processInfo.systemUptime
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.onMove?(PointingMotionSample(x: Double(dx), y: Double(dy), time: time,
                                                      calibration: self.profile.calibration(for: identifier),
                                                      usesLegacyCalibration: usesLegacyCalibration))
                }
            }
        }
    }
}
