import Foundation
import Testing
@testable import MouseService

@Test func tbMotionMeterIsScopedAndUsesHardwareTime() throws {
    let meter = TBMotionMeter()
    meter.record(x: 50, y: 10, ns: 0)
    #expect(meter.finish() == nil)
    meter.begin()
    meter.record(x: -8, y: 0, ns: 1)
    meter.record(x: -6, y: 1, ns: 39_000_000)
    meter.record(x: 5, y: 0, ns: 40_000_001)
    let sample = try #require(meter.finish())
    #expect(sample.peak == 14)
    #expect(meter.finish() == nil)
    var trial = TBAim.Trial(direction: .left, far: false)
    let missing = trial.accept(nil, elapsed: 1)
    #expect(!missing)
    let accepted = trial.accept(sample, elapsed: 0.5)
    #expect(accepted)
    #expect(trial.ms == 500)
    let offset = CGPoint(x: -10, y: 0)
    trial.observe(offset: offset, radius: 9, click: false)
    #expect(trial.over && !trial.missed)
    trial.observe(offset: CGPoint(x: 12, y: 0), radius: 9, click: true)
    #expect(trial.short && trial.missed)
}

@Test func tbCalibrationSeparatesAxesAndKeepsFineGain() throws {
    var settings = TBSettings()
    settings.presets = ["Before calibration": TBProfile()]
    settings.add("example.player")
    let base = settings.base
    var rows = TBAim.sequence
    for direction in TBAim.Direction.allCases {
        let axis = rows.filter { $0.direction == direction }
        #expect(axis.count == 6 && axis.filter(\.far).count == 3)
    }
    for i in rows.indices {
        rows[i].peak = rows[i].far ? 200 : 40
        rows[i].over = !rows[i].direction.horizontal
    }
    #expect(TBAim.suggestion(rows, base: base).knee == base.knee)
    for i in rows.indices { rows[i].over = rows[i].far }
    let result = TBAim.suggestion(rows, base: base)
    #expect(result.knee == 4.10)
    let saved = settings.applyCalibration(knee: result.knee)
    #expect(saved != "Before calibration")
    #expect(settings.presets?[saved] == base)
    #expect(settings.profile("example.player").knee == 4.10)
    settings.base.knee = base.knee
    #expect(settings.base == base)
    for i in rows.indices {
        rows[i].over = false
        rows[i].short = rows[i].far
    }
    #expect(TBAim.suggestion(rows, base: base).knee == 3.50)
    rows[0].peak = 0
    #expect(TBAim.suggestion(rows, base: base).knee == base.knee)
}

@Test func tbReachKeepsSignedTravelAndSavesPartialRun() throws {
    let bounds = CGRect(x: -200, y: 100, width: 1000, height: 500)
    let stroke = try #require(TBReach(direction: .up, from: CGPoint(x: 0, y: 110),
        to: CGPoint(x: 0, y: 599), bounds: bounds, sample: .init(x: 0, y: -800, peak: 150)))
    #expect(stroke.clipped && stroke.percent == 98 && stroke.counts == 800)
    #expect(TBReach(direction: .right, from: CGPoint(x: 0, y: 110),
        to: CGPoint(x: 500, y: 112), bounds: bounds, sample: .init(x: 800, y: 0, peak: 200)) == nil)
    let suite = "tb-calibration-tests-" + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    var record = TBCalibrationRecord(size: bounds.size, trials: TBAim.sequence, reach: [],
        fine: 0.2, sensitivity: 1, maximum: 3.2, knee: 4.1, recommendation: 4.1, precisionStart: true)
    #expect(record.save(prefs))
    record.reach.append(stroke)
    #expect(record.save(prefs))
    let history = TBCalibrationRecord.history(prefs)
    #expect(history.count == 1 && history.first?.reach.first?.points == 489)
    #expect(history.first?.trials.count == 24)
}

@Test @MainActor func tbOnlyTimedRingProfileAddsTiming() {
    let input = TBInput(status: TBStatus())
    var commands: [String] = []
    input.commandSink = { commands.append($0) }
    var profile = TBProfile()
    profile.ring = TBWheel(mode: .custom, positive: TBAction(rawValue: "app:forward"))
    profile.left = profile.ring
    input.update(profile, app: "example")
    _ = input.turn(.ring, 1, flags: [], timestamp: 1)
    profile.timedRing = true
    input.update(profile, app: "example")
    _ = input.turn(.ring, 1, flags: [], timestamp: 2)
    _ = input.turn(.left, 1, flags: [], timestamp: 3)
    #expect(commands == ["forward","forward:ring@2.0","forward"])
}
