import Foundation

/// Smoothstep avoids a jump at the start of acceleration and caps fast throws.
public struct PointingRate {
    private var last = 0.0
    private var velocity = 0.0
    private var direction = 0
    private var ticks = 0
    private var fraction = 0.0
    public init() {}

    private func ramp(_ value: Double, from: Double, to: Double) -> Double {
        let t = min(1, max(0, (value - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    private var brakingVelocity = 0.0

    // Rise only after sustained travel. The shorter estimate sheds gain quickly
    // when fingers brake the ball. Neither estimate generates movement by itself.
    public mutating func travel(_ x: Double, at time: Double, threshold: Double = 12000,
                                maximum: Double = 2.5) -> Double {
        guard x.isFinite, x != 0, time.isFinite else { return 0 }
        let dt = time - last
        last = time
        let sign = x > 0 ? 1 : -1
        if direction != sign || dt < 0 || dt >= 0.05 {
            direction = sign
            velocity = 0
            brakingVelocity = 0
        }
        let elapsed = max(0, dt)
        velocity = velocity * exp(-elapsed / 0.055) + abs(x) / 0.055
        brakingVelocity = brakingVelocity * exp(-elapsed / 0.010) + abs(x) / 0.010
        let speed = min(velocity, brakingVelocity)
        let start = max(1, threshold)
        let gain = 1 + (min(2.5, max(1, maximum)) - 1) * ramp(speed, from: start, to: 3 * start)
        return x * gain
    }

    // Independent instance for the ring. About 52 reports/turn, 42/s on a free spin.
    public mutating func ring(forward: Bool, at time: Double, fps: Double) -> Int {
        let sign = forward ? 1 : -1
        guard time.isFinite else { return sign }
        let dt = time - last
        last = time
        if sign != direction || dt <= 0 || dt >= 0.10 {
            ticks = 0
            fraction = 0
            velocity = 0
            direction = sign
        }
        ticks = min(6, ticks + 1)
        guard ticks > 1 else { return sign }
        let rate = min(52, 1 / dt)
        velocity = ticks == 2 ? rate : velocity + 0.45 * (rate - velocity)
        let gain = ramp(velocity, from: 10, to: 42) * ramp(Double(ticks), from: 2, to: 6)
        // One detached tick is always one frame. Once the ring is turning,
        // interpolate in seconds, including the middle of the curve.
        let rateFPS = fps.isFinite && fps > 0 && fps < 10000 ? fps : 30
        let seconds = (1 - gain) / 30 + gain * 8 / 52
        fraction += seconds * rateFPS
        let frames = fraction.rounded()
        fraction -= frames
        return sign * Int(frames)
    }
}
