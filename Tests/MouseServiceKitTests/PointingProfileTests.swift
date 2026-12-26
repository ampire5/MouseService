import MouseClient
import MouseContract
import Testing

@Test @MainActor func pointingProfileFollowsConnectionAndChanges() async {
    let rig = Rig()
    defer { rig.shutDown() }
    let first = PointingProfile(sources: [.init(identifier: "relative", calibration: .init(strokeUnits: 1200, secondsPerStroke: 2))], accelerateTimedWheel: false)
    let second = PointingProfile(sources: [.init(identifier: "relative", calibration: .init(strokeUnits: 2400, secondsPerStroke: 1))], accelerateTimedWheel: true, motionSource: "relative")
    var current = first
    rig.service.pointingProfile = { bundleID in bundleID == "test.pointing" ? current : .empty }
    let client = MouseClient(bundleID: "test.pointing", endpointProvider: { rig.listener.endpoint })
    var received: [PointingProfile] = []
    client.onPointingProfile = { received.append($0) }
    client.start()
    await eventually("initial profile") { client.pointingProfile == first }
    current = second
    rig.service.refreshPointingProfiles()
    await eventually("updated profile") { client.pointingProfile == second }
    rig.service.refreshPointingProfiles()
    client.stop()
    #expect(received == [first, second, .empty])
}

@Test func configuredMotionSupersedesLegacyCalibrationAndPreservesFineControl() {
    let fallback = PointingMotionCalibration(strokeUnits: 2400, secondsPerStroke: 1)
    let calibrated = PointingMotionCalibration(strokeUnits: 1200, secondsPerStroke: 2)
    var rate = PointingRate()
    let sample = PointingMotionSample(x: 120, y: 0, time: 1, calibration: calibrated, usesLegacyCalibration: true)
    let normal = sample.scaled(fallback: fallback, defaultSensitivity: 0.25, rate: &rate)
    #expect(normal.travel == 120 && normal.sensitivity == 0.4)
    let fine = sample.scaled(fallback: fallback, defaultSensitivity: 0.25, fine: true, rate: &rate)
    #expect(fine.travel == 30 && fine.sensitivity == 0.4)
    let unconfigured = PointingMotionSample(x: 120, y: 0, time: 1)
    let ordinary = unconfigured.scaled(fallback: fallback, defaultSensitivity: 0.25, rate: &rate)
    #expect(ordinary.travel == 120 && ordinary.sensitivity == 0.25)
    let legacy = PointingMotionSample(x: 120, y: 0, time: 1, usesLegacyCalibration: true)
    let preserved = legacy.scaled(fallback: fallback, defaultSensitivity: 0.25, rate: &rate)
    #expect(preserved.travel == 120 && preserved.sensitivity == 0.1)
}
