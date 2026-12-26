import CoreGraphics
import Foundation
import Testing
import XPC
@testable import MouseContract

private let device = DeviceInfo(present: true,
                                controls: [ControlInfo(cid: 0x53, divertable: true, watchable: true),
                                           ControlInfo(cid: 0xC3, divertable: true, watchable: false)],
                                thumbWheelStepsPerRevolution: 18, haptics: true)
private let wish = WheelWish(window: 7, rects: [CGRect(x: 1, y: 2, width: 3, height: 4)], highResolution: true,
                             mode: .freeSpin)

@Test func roundTripsEveryMessage() {
    let clients: [ClientMessage] = [
        .hello(version: ContractVersion(major: 1, minor: 3), bundleID: "local.framescrub"),
        .hello(version: .current, bundleID: "test.swipe", swipeLifecycle: true),
        .want(Want(divert: [0xC3, 0x53], watch: [0x56], thumbWheel: true, wheel: [wish])),
        .want(Want(divert: [], watch: [], thumbWheel: false,
                   wheel: [WheelWish(window: 9, rects: nil, highResolution: nil, mode: nil)])),
        .want(.none),
        .play(pattern: 5, strength: 80),
        .play(pattern: 0, strength: nil),
        .d100hDetentsMuted(true), .d100hDetentsMuted(false),
        .d100hInputRequested(true), .d100hInputRequested(false),
    ]
    for m in clients { #expect(ClientMessage(xpc: m.xpc()) == m) }
    let services: [ServiceMessage] = [
        .welcome(serviceVersion: "0.2", device: device),
        .welcome(serviceVersion: "0.2", device: .absent),
        .welcome(serviceVersion: "0.3", device: .absent, swipeLifecycle: true),
        .refused(reason: "no"),
        .owner(true), .owner(false),
        .watching([0x53, 0x56]), .watching([]),
        .button(cid: 0xC3, pressed: true, time: 12.5),
        .thumbWheel(delta: -3, touching: true, phase: .changed, time: 1),
        .swipe(phase: .began, time: 12),
        .swipe(phase: .ended, time: 13),
        .swipe(phase: .cancelled, time: 14),
        .d100hInput(.button(.topMiddle, pressed: false), time: 20),
        .d100hInput(.turn(.left, knobPressed: true), time: 21),
        .d100hInput(.cancelled, time: 22),
        .wheel(highResolution: true, mode: .ratchet, byButton: true),
        .wheel(highResolution: false, mode: nil, byButton: false),
        .device(DeviceInfo(present: true, controls: [], thumbWheelStepsPerRevolution: nil, haptics: false)),
    ]
    for m in services { #expect(ServiceMessage(xpc: m.xpc()) == m) }
}

@Test func ignoresUnknownFields() throws {
    let want = Want(divert: [0xC3], watch: [], thumbWheel: false, wheel: [wish])
    let object = ClientMessage.want(want).xpc()
    xpc_dictionary_set_int64(object, "future", 1)
    #expect(ClientMessage(xpc: object) == .want(want))
}

@Test func dialHelperUsesTheCaptureSessionOnEveryEvent() {
    let messages: [D100HHelperMessage] = [
        .connect, .hello, .managedHello, .recover, .suspend, .capture(45), .capture(nil),
        .release(restored: true), .release(restored: false),
        .captured(session: 45, open: true), .captured(session: 45, open: false),
        .input(session: 45, event: .turn(.right, knobPressed: false), time: 1.5),
        .input(session: 45, event: .cancelled, time: 1.6),
    ]
    for message in messages { #expect(D100HHelperMessage(xpc: message.xpc()) == message) }
}

@Test func unknownTypeIsNil() {
    let teleport = xpc_dictionary_create_empty()
    xpc_dictionary_set_string(teleport, "type", "teleport")
    #expect(ClientMessage(xpc: teleport) == nil)
    #expect(ServiceMessage(xpc: teleport) == nil)
    #expect(ServiceMessage(xpc: xpc_dictionary_create_empty()) == nil)
}

@Test func swipeRejectsUnknownPhase() {
    let swipe = xpc_dictionary_create_empty()
    xpc_dictionary_set_string(swipe, "type", "swipe")
    xpc_dictionary_set_double(swipe, "time", 10)
    xpc_dictionary_set_string(swipe, "phase", "changed")
    #expect(ServiceMessage(xpc: swipe) == nil)
}

@Test func missingRequiredFieldIsNil() {
    let button = xpc_dictionary_create_empty()
    xpc_dictionary_set_string(button, "type", "button")
    xpc_dictionary_set_bool(button, "pressed", true)
    xpc_dictionary_set_double(button, "time", 1)
    #expect(ServiceMessage(xpc: button) == nil)
}

@Test func versionOrderAndText() {
    let v10 = ContractVersion(major: 1, minor: 0), v11 = ContractVersion(major: 1, minor: 1)
    #expect(v10 < v11)
    #expect(v11 < ContractVersion(major: 2, minor: 0))
    #expect(ContractVersion("1.2") == ContractVersion(major: 1, minor: 2))
    #expect(ContractVersion("x") == nil)
    #expect(ContractVersion.current.text == "1.4")
}

@Test func pointingProfilesRoundTripWithoutChangingLegacyMessages() {
    let profile = PointingProfile(sources: [.init(identifier: "relative controller", calibration: .init(strokeUnits: 1200, secondsPerStroke: 2, accelerates: true))], accelerateTimedWheel: false)
    let message = ServiceMessage.pointingProfile(profile)
    #expect(ServiceMessage(xpc: message.xpc()) == message)
    #expect(profile.calibration(for: "relative controller")?.sensitivity == 0.4)
    #expect(profile.calibration(for: "another controller") == nil)
}
