import Foundation

/// Settings for a relative motion input. Application state, FPS and frame rounding remain outside this profile.
public struct PointingMotionCalibration: Codable, Equatable, Sendable {
    public var strokeUnits: Double
    public var secondsPerStroke: Double
    public var accelerates: Bool
    public var accelerationThreshold: Double
    public var maximumGain: Double

    public init(strokeUnits: Double = 0, secondsPerStroke: Double = 1, accelerates: Bool = false,
                accelerationThreshold: Double = 12_000, maximumGain: Double = 2.5) {
        self.strokeUnits = strokeUnits
        self.secondsPerStroke = secondsPerStroke
        self.accelerates = accelerates
        self.accelerationThreshold = accelerationThreshold
        self.maximumGain = maximumGain
    }

    public var sensitivity: Double? {
        guard strokeUnits > 0, secondsPerStroke > 0 else { return nil }
        return 240 * secondsPerStroke / strokeUnits
    }

    public var isValid: Bool {
        (strokeUnits == 0 || (240...24_000).contains(strokeUnits)) &&
        (secondsPerStroke == 0 || (0.1...10).contains(secondsPerStroke)) &&
        (100...200_000).contains(accelerationThreshold) && (1...2.5).contains(maximumGain)
    }
}

/// Snapshot delivered on connection or profile changes, never on individual motion reports.
public struct PointingProfile: Codable, Equatable, Sendable {
    public struct Source: Codable, Equatable, Sendable {
        fileprivate let identifier: String
        fileprivate let calibration: PointingMotionCalibration

        public init(identifier: String, calibration: PointingMotionCalibration) {
            self.identifier = identifier
            self.calibration = calibration
        }

        fileprivate var valid: Bool { !identifier.isEmpty && identifier.utf8.count <= 256 && calibration.isValid }
        fileprivate func matches(_ name: String) -> Bool { identifier == name }
    }

    private let sources: [Source]
    /// Unique source assigned to a motion button, even without a calibration.
    public let motionSource: String?
    public let accelerateTimedWheel: Bool?

    public init(sources: [Source] = [], accelerateTimedWheel: Bool? = nil, motionSource: String? = nil) {
        self.motionSource = motionSource
        self.sources = sources
        self.accelerateTimedWheel = accelerateTimedWheel
    }

    public static let empty = PointingProfile()
    public var isValid: Bool {
        if let motionSource, motionSource.isEmpty || motionSource.utf8.count > 256 { return false }
        return sources.count <= 16 && sources.allSatisfy(\.valid) && Set(sources.map(\.identifier)).count == sources.count
    }

    public func calibration(for source: String?) -> PointingMotionCalibration? {
        guard let source else { return nil }
        return sources.first(where: { $0.matches(source) })?.calibration
    }
}
