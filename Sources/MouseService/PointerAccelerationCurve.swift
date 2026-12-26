import Foundation
import PointerCore

/// An IOHID user curve: a polynomial up to the knee, then its tangent line.
/// IOHID normalizes the speed by pointer resolution, so sensitivity remains adjustable for every curve.
struct PointerAccelerationCurve {
    static let property = "UserPointerAccelCurvesKey"
    static let index: Double = 1

    let lowSpeedGain: Double
    let highSpeedGain: Double
    let knee: Double
    let precisionStart: Bool

    init(trackball: TBProfile) {
        precisionStart = trackball.precisionStart == true
        lowSpeedGain = trackball.fine
        highSpeedGain = trackball.maximum
        knee = trackball.knee
    }

    init?(_ profile: PointerProfile?) {
        precisionStart = false
        switch profile {
        case .linear:
            (lowSpeedGain, highSpeedGain, knee) = (1, 1, 1)
        case .windowsEPP:
            (lowSpeedGain, highSpeedGain, knee) = (0.43, 2.4, 5)
        case .libinputAdaptive:
            (lowSpeedGain, highSpeedGain, knee) = (0.30, 2.2, 10)
        case .macOS, nil:
            return nil
        }
    }

    var hidValue: NSArray {
        func fixed(_ value: Double) -> Int { Int((value * 65536).rounded()) }
        // IOHID raises each coefficient times speed to the corresponding power.
        // Matching the tangent slope and intercept of the ordinary curve requires
        // a cubic knee at 3/4 of the quadratic knee. No extra input buffering.
        if precisionStart {
            let transition = 0.75 * knee
            let cubic = cbrt((highSpeedGain - lowSpeedGain) / (3 * transition * transition))
            return [[
                "HIDAccelIndex": fixed(Self.index),
                "HIDAccelGainLinear": fixed(lowSpeedGain),
                "HIDAccelGainParabolic": 0,
                "HIDAccelGainCubic": fixed(cubic),
                "HIDAccelTangentSpeedLinear": fixed(transition),
            ]] as NSArray
        }
        let parabolic = ((highSpeedGain - lowSpeedGain) / (2 * knee)).squareRoot()
        return [[
            "HIDAccelIndex": fixed(Self.index),
            "HIDAccelGainLinear": fixed(lowSpeedGain),
            "HIDAccelGainParabolic": fixed(parabolic),
            "HIDAccelTangentSpeedLinear": fixed(knee),
        ]] as NSArray
    }
}
