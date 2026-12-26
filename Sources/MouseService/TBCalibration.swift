import Foundation
import os

/// One aggregate per outward movement. No trace, clock synchronization or UI work on the HID thread.
final class TBMotionMeter: Sendable {
    struct Sample: Sendable {
        var x = 0, y = 0, peak = 0
        var start: UInt64?
        var distance = 0
    }
    private let state = OSAllocatedUnfairLock<Sample?>(initialState: nil)
    func begin() { state.withLock { $0 = Sample() } }
    func record(x: Int, y: Int, ns: UInt64) {
        state.withLock { value in
            guard var s = value else { return }
            if s.start == nil || ns &- (s.start ?? ns) >= 40_000_000 {
                s.start = ns
                s.distance = 0
            }
            s.x += x
            s.y += y
            s.distance += max(abs(x), abs(y))
            s.peak = max(s.peak, s.distance)
            value = s
        }
    }
    func finish() -> Sample? {
        state.withLock { value in
            defer { value = nil }
            return value
        }
    }
}

struct TBAim {
    enum Direction: String, CaseIterable, Codable {
        case right = "Right", down = "Down", left = "Left", up = "Up"
        var horizontal: Bool { self == .right || self == .left }
        var sign: Int { self == .right || self == .down ? 1 : -1 }
        func along(_ p: CGPoint) -> CGFloat { CGFloat(sign) * (horizontal ? p.x : p.y) }
    }

    struct Trial: Codable {
        let direction: Direction
        let far: Bool
        var over = false
        var missed = false
        var short = false
        var peak = 0
        var ms = 0
        mutating func observe(offset: CGPoint, radius: CGFloat, click: Bool) {
            let projection = direction.along(offset)
            if projection > radius { over = true }
            if click && !missed && hypot(offset.x, offset.y) > radius {
                missed = true
                short = projection < -radius
            }
        }
        mutating func accept(_ sample: TBMotionMeter.Sample?, elapsed: Double) -> Bool {
            guard let sample, (direction.horizontal ? sample.x : sample.y) * direction.sign > 0,
                  sample.peak > 0 else { return false }
            peak = sample.peak
            ms = Int(elapsed * 1000)
            return true
        }
    }

    static let sequence: [Trial] = (0..<6).flatMap { round in
        Direction.allCases.indices.map { i in
            let index = (i + round) % 4
            return Trial(direction: Direction.allCases[index], far: (index + round) % 2 == 0)
        }
    }

    static func median(_ numbers: [Int]) -> Int {
        guard !numbers.isEmpty else { return 0 }
        let values = numbers.sorted()
        return (values[(values.count-1)/2] + values[values.count/2]) / 2
    }

    /// A conservative single step. Do not train a global curve on a one-axis problem.
    static func suggestion(_ rows: [Trial], base: TBProfile) -> (knee: Double, reason: String) {
        let keep = (base.knee, "No consistent error across both axes. Keep this curve.")
        guard rows.count == sequence.count, rows.allSatisfy({ $0.peak > 0 }) else { return keep }
        let typical = median(rows.map(\.peak))
        let subset = rows.filter { $0.peak >= typical }
        func consistent(_ matches: (Trial) -> Bool) -> Bool {
            let hits = subset.filter(matches)
            return hits.count * 3 >= subset.count &&
                hits.filter { $0.direction.horizontal }.count >= 2 &&
                hits.filter { !$0.direction.horizontal }.count >= 2
        }
        let over = consistent { $0.over && !$0.short }
        let short = consistent { $0.short && !$0.over }
        guard over != short else { return keep }
        let knee = min(30, max(1, (base.knee * (over ? 108 : 92)).rounded() / 100))
        guard knee != base.knee else { return keep }
        return (knee, over ? "Faster movements passed the target on both axes. Try gentler acceleration."
                           : "Faster movements landed short on both axes. Try earlier acceleration.")
    }
}

extension TBSettings {
    mutating func applyCalibration(knee: Double) -> String {
        var saved = presets ?? [:]
        var name = "Before calibration"
        var i = 1
        while saved[name] != nil {
            i += 1
            name = "Before calibration \(i)"
        }
        saved[name] = base
        presets = saved
        base.knee = knee
        return name
    }
}

struct TBReach: Codable {
    static let sequence = TBAim.Direction.allCases + TBAim.Direction.allCases
    var direction: TBAim.Direction
    var points: Int
    var percent: Int
    var counts: Int
    var peak: Int
    var clipped: Bool

    // AppKit screen coordinates grow upward, HID y grows downward.
    static func progress(_ point: CGPoint, in bounds: CGRect, toward d: TBAim.Direction) -> Double {
        switch d {
        case .right: (point.x - bounds.minX) / bounds.width
        case .left: (bounds.maxX - point.x) / bounds.width
        case .up: (point.y - bounds.minY) / bounds.height
        case .down: (bounds.maxY - point.y) / bounds.height
        }
    }

    init?(direction d: TBAim.Direction, from: CGPoint, to: CGPoint, bounds: CGRect, sample: TBMotionMeter.Sample?) {
        let start = Self.progress(from, in: bounds, toward: d)
        let end = Self.progress(to, in: bounds, toward: d)
        guard let sample, start >= 0, start <= 0.15, end > start, end <= 1 else { return nil }
        let count = d.sign * (d.horizontal ? sample.x : sample.y)
        guard count > 0 else { return nil }
        direction = d
        let span = d.horizontal ? bounds.width : bounds.height
        points = Int(((end-start)*span).rounded())
        percent = Int(((end-start)*100).rounded())
        counts = count
        peak = sample.peak
        clipped = (1-end)*span <= 2
    }
}

/// Store only calibration metrics, never application mappings, absolute locations or raw event streams.
struct TBCalibrationRecord: Codable, Identifiable {
    static let key = "tb900-calibration-history-v1"
    var id = UUID()
    var date = Date()
    var size: CGSize
    var trials: [TBAim.Trial]
    var reach: [TBReach]
    var fine, sensitivity, maximum, knee, recommendation: Double
    var precisionStart: Bool
    var applied: Double?

    static func history(_ store: UserDefaults = .standard) -> [Self] {
        guard let data = store.string(forKey: key)?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    func save(_ store: UserDefaults = .standard) -> Bool {
        let entries = [self] + Self.history(store).filter { $0.id != id }.prefix(29)
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        store.set(String(decoding: data, as: UTF8.self), forKey: Self.key)
        return true
    }
}
