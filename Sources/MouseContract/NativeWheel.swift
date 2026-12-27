import CoreGraphics

/// Metadata attached to native wheel events. The original Core Graphics event remains available to AppKit.
public enum NativeWheel {
    private static let legacyTag: Int64 = 0x544239303052494E
    private static let prefix: Int64 = 0x4D4F555345570000
    private static let mask: Int64 = -65536

    public static func marker(reportsPerStep: Int) -> Int64 {
        prefix | Int64(min(16, max(1, reportsPerStep)))
    }

    /// Bit 8 is outside the step size. Older clients still see the raw report and its stride.
    public static func navigationMarker(reportsPerStep: Int, complete: Bool) -> Int64 {
        marker(reportsPerStep: reportsPerStep) | (complete ? 0 : 0x100)
    }

    public static func isTimed(_ event: CGEvent?) -> Bool {
        guard let value = event?.getIntegerValueField(.eventSourceUserData) else { return false }
        return value == legacyTag || (value & mask == prefix && (1...16).contains(value & 0xFF))
    }

    /// Legacy producers did not carry their configured step size.
    public static func reportsPerStep(_ event: CGEvent?, legacy: Int = 1) -> Int? {
        guard isTimed(event), let value = event?.getIntegerValueField(.eventSourceUserData) else { return nil }
        return value == legacyTag ? legacy : Int(value & 0xFF)
    }

    public static var legacyMarker: Int64 { legacyTag }

    public static func commandTimestamp(_ parameter: String) -> Double? {
        guard parameter.hasPrefix("ring@"), let time = Double(parameter.dropFirst(5)), time.isFinite else { return nil }
        return time
    }

    /// Precision scroll currently delivers six reports for an ordinary notch. Hardware adaptation is kept here.
    public static func reportsPerNotch(highResolution: Bool) -> Int { highResolution ? 6 : 1 }
}

/// Counts logical reports with signed reversal. The physical wheel is never modified.
public struct RelativeStepAccumulator: Sendable {
    private var pendingReports = 0
    private var stepSize = 0
    private var direction = 0

    public init() {}

    public mutating func accepts(delta: Double, reportsPerStep: Int) -> Bool {
        guard delta.isFinite && delta != 0, (1...16).contains(reportsPerStep) else { return false }
        let sign = delta > 0 ? 1 : -1
        if direction != sign || stepSize != reportsPerStep {
            pendingReports = 0
            direction = sign
            stepSize = reportsPerStep
        }
        pendingReports += 1
        if pendingReports >= reportsPerStep {
            reset()
            return true
        }
        return false
    }

    public mutating func reset() { pendingReports = 0; stepSize = 0; direction = 0 }
}
