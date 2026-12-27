import AppKit
import CoreGraphics
import Foundation
import GestureCore
import MouseContract
import Testing
@testable import MouseService

@Test func tbWheelDirectionAndProfiles() {
    var steps = TBAccumulator()
    let delivered = [1,1,-1,-1,-1,1,1,1].map { steps.feed($0, units: 3) }
    #expect(delivered == [false,false,false,false,true,false,false,true])
    var settings = TBSettings()
    #expect(settings.profile(nil).action(.upperLeft) == .middle)
    #expect(settings.profile(nil).modifier == .upperRight)
    settings.add("example.gallery")
    var photo = settings.profile("example.gallery")
    photo.ring = TBWheel(mode: .steps, units: 3)
    settings.edit(photo, app: "example.gallery")
    #expect(settings.profile("example.gallery").ring.units == 3)
    #expect(settings.profile(nil).ring.mode == .native)
    settings.base.fine = 0.7
    #expect(settings.profile("example.gallery").fine == 0.7)
    settings.pin("ring", app: "example.gallery", enabled: false)
    #expect(settings.profile("example.gallery").ring.mode == .native)
    settings.base.buttons[.small2] = .paste
    #expect(TBSettings.decode(settings.encoded) == settings)
    settings.base.ring.units = 0
    #expect(TBSettings.decode(settings.encoded) == nil)
}

@Test func rateCountsIntervalsAndExcludesIdleGaps() {
    var rate = TBRate()
    for hz in [250, 500, 750, 1000] {
        let start = UInt64(hz) * 1_000_000_000
        let samples = (0...hz).compactMap { rate.sample(ns: start + UInt64($0 * 1000 / hz) * 1_000_000) }
        #expect(samples == [hz])
    }
}

@Test @MainActor func tbReceiverHardwareCheck() {
    guard ProcessInfo.processInfo.environment["TB900_HARDWARE_CHECK"] == "1" else { return }
    let owner = TBInput(status: TBStatus())
    let receivers = TBReceiver.connect(owner)
    defer { receivers.forEach { $0.close() } }
    #expect(receivers.count == 2)
    #expect(receivers.last?.senderIDs.isEmpty == false)
}

@Test @MainActor func tbModifierSeparatesTapSwipeAndWheel() throws {
    let input = TBInput(status: TBStatus())
    var actions: [TBAction] = []
    var gesture: [SideButtonGesture.Output] = []
    input.actionSink = { actions.append($0) }
    input.output = { gesture += $0 }
    input.press(.upperRight)
    input.press(.upperRight)
    input.release(.upperRight)
    input.release(.upperRight)
    #expect(actions == [.back])

    let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: 12, wheel2: 0, wheel3: 0))
    input.press(.upperRight)
    #expect(input.handleMouse(.scrollWheel, scroll))
    input.release(.upperRight)
    #expect(actions == [.back, .zoomIn])

    let motion = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .center))
    motion.setIntegerValueField(.mouseEventDeltaX, value: 20)
    #expect(motion.getDoubleValueField(.mouseEventDeltaX) == 20)
    input.press(.upperRight)
    #expect(input.handleMouse(.mouseMoved, motion))
    #expect(input.handleMouse(.scrollWheel, scroll))
    input.release(.upperRight)
    #expect(gesture.first == .freezePointer(true))
    #expect(gesture.last == .freezePointer(false))
    #expect(actions == [.back, .zoomIn])
    #expect(!input.handleMouse(.mouseMoved, motion))
    #expect(!input.handleMouse(.scrollWheel, scroll))
}

@Test @MainActor func tbWheelCountsEventsNotAcceleratedLines() throws {
    let input = TBInput(status: TBStatus())
    var actions: [TBAction] = []
    input.actionSink = { actions.append($0) }
    var p = TBProfile()
    p.ring = TBWheel(mode: .custom, units: 3, positive: .next, negative: .previous)
    let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: 12, wheel2: 0, wheel3: 0))
    input.update(p, app: "first")
    for _ in 0..<2 { #expect(input.handleMouse(.scrollWheel, scroll)) }
    input.update(p, app: "second")
    for _ in 0..<2 { #expect(input.handleMouse(.scrollWheel, scroll)) }
    #expect(actions.isEmpty)
    #expect(input.handleMouse(.scrollWheel, scroll))
    #expect(actions == [.next])
    input.roller(-1)
    #expect(actions == [.next, .zoomOut])
}

@Test @MainActor func tbMediaMappingCheck() throws {
    guard ProcessInfo.processInfo.environment["TB900_MEDIA_CHECK"] == "1" else { return }
    let owner = TBInput(status: TBStatus())
    let receivers = TBReceiver.connect(owner)
    defer { receivers.forEach { $0.close() } }
    let aux = try #require(receivers.last)
    let keys = try #require(TBMediaKeys(ids: aux.senderIDs))
    defer { keys.restore() }
    #expect(keys.apply([.small3]))
    // A replacement process starts before the old one got to restore its keys.
    let replacement = try #require(TBMediaKeys(ids: aux.senderIDs))
    defer { replacement.restore() }
    #expect(replacement.apply([.small2, .small3, .small4]))
    #expect(replacement.mapped == [.small2, .small3, .small4])
    let global = try #require(TBMediaKeys(ids: aux.senderIDs))
    #expect(global.apply([]))
    #expect(global.apply([.small3]))
    global.restore()
}

@Test @MainActor func tbAuxiliaryEventsAreScopedAndRepeatsDoNotRetrigger() throws {
    let input = TBInput(status: TBStatus())
    var actions: [TBAction] = []
    input.actionSink = { actions.append($0) }
    func key(_ code: CGKeyCode, _ down: Bool) throws -> CGEvent {
        try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
    }
    let press = try key(33, true)
    #expect(!input.consume(.keyDown, press))
    #expect(input.handleShortcut(.keyDown, press))
    press.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    #expect(input.handleShortcut(.keyDown, press))
    #expect(input.handleShortcut(.keyUp, try key(33, false)))
    #expect(input.handleShortcut(.keyDown, try key(69, true)))
    #expect(input.handleShortcut(.keyDown, try key(78, true)))
    #expect(!input.handleShortcut(.keyDown, try key(12, true)))
    #expect(actions == [.back, .zoomIn, .zoomOut])
}

@Test @MainActor func tbSettingsSurviveRestartAndTransfer() throws {
    let name = "TB900-Test." + UUID().uuidString
    let storage = try #require(UserDefaults(suiteName: name))
    defer { storage.removePersistentDomain(forName: name) }
    let store = ServiceSettings(defaults: storage)
    var custom = TBSettings()
    custom.enabled = true
    custom.base.longPress[.small1] = .copy
    custom.base.buttons[.small2] = .shortcut1
    custom.base.shortcuts[.shortcut1] = TBShortcut(code: 8, flags: 0x100000, title: "⌘C")
    custom.apps["example.App"] = TBProfile(modifier: nil)
    try store.setValue(custom.encoded, forKey: TBSettings.key)
    #expect(ServiceSettings(defaults: storage).trackball == custom)
    let file = try SettingsTransfer.encode(config: "devices: {}", preferences: store.exportedValues)
    try store.removeValues(forKeys: [TBSettings.key])
    #expect(!store.trackball.enabled)
    store.applyImportedValues(try SettingsTransfer.decode(file).preferences)
    #expect(store.trackball == custom)
}

private func exampleProfiles() -> TBSettings {
    var settings = TBSettings()
    settings.add("example.viewer")
    var local = settings.profile("example.viewer")
    local.buttons[.upperRight] = TBAction(rawValue: "motion:toggleScrub")
    local.buttons[.small1] = TBAction(rawValue: "app:normalSpeed")
    local.buttons[.small4] = .key(TBShortcut(code: 8, flags: 0, title: "C"))
    local.longPress[.small4] = .key(TBShortcut(code: 9, flags: 0, title: "V"))
    local.left = TBWheel(mode: .custom, positive: TBAction(rawValue: "app:seekForward"),
                         negative: TBAction(rawValue: "app:seekBackward"))
    local.chords = [
        "upperRight.left": TBWheel(mode: .custom, positive: TBAction(rawValue: "app:faster"),
                                   negative: TBAction(rawValue: "app:slower")),
        "small4.ring": TBWheel(mode: .custom, positive: .copy, negative: .paste),
        "small4.right": TBWheel(mode: .custom, positive: .next, negative: .previous)
    ]
    settings.edit(local, app: "example.viewer")
    return settings
}

@Test @MainActor func tbCombinationsSuppressReleaseAndRespectScope() throws {
    let input = TBInput(status: TBStatus())
    var sent = [String]()
    var actions = [TBAction]()
    input.commandSink = { sent.append($0) }
    input.actionSink = { actions.append($0) }
    let settings = exampleProfiles()
    input.update(settings.profile("example.viewer"), app: "example.viewer")
    input.press(.upperRight)
    input.release(.upperRight)
    #expect(sent == ["modifierDown", "toggleScrub", "modifierUp"])
    input.press(.small4)
    #expect(input.turn(.ring, 1, flags: []))
    input.roller(-1)
    input.release(.small4)
    #expect(actions == [.copy, .previous])
    input.press(.small4)
    input.release(.small4)
    #expect(actions.last?.key?.code == 8)
    input.update(settings.profile(nil), app: nil)
    input.press(.small4)
    input.release(.small4)
    #expect(actions.last == .louder)
}

@Test @MainActor func tbGestureGainChangesProgressButNotThreshold() throws {
    let motion = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                      mouseCursorPosition: .zero, mouseButton: .center))
    for field in [CGEventField.mouseEventDeltaX, .mouseEventDeltaY] {
        func progress(_ gain: Double, extra: Int64 = 0) -> Double {
            let input = TBInput(status: TBStatus())
            var p = TBProfile()
            p.threshold = 8
            p.gestureSensitivity = gain
            input.update(p, app: nil)
            var offset = 0.0
            input.output = { for case let .dockSwipe(swipe) in $0 { offset = swipe.progress } }
            input.press(.upperRight)
            motion.setIntegerValueField(field, value: 4)
            _ = input.handleMouse(.mouseMoved, motion)
            #expect(offset == 0)
            _ = input.handleMouse(.mouseMoved, motion)
            if extra != 0 {
                motion.setIntegerValueField(field, value: extra)
                _ = input.handleMouse(.mouseMoved, motion)
            }
            motion.setIntegerValueField(field, value: 0)
            return offset
        }
        let normal = progress(1)
        #expect(normal != 0)
        #expect(progress(4) == normal)
        let fullStep = progress(4, extra: 24) - progress(4, extra: 16)
        #expect(abs(fullStep - normal * 4) < 1e-9)
    }
}

@Test func tbPresetsAndPreviousBuildSettings() throws {
    let original = TBSettings()
    var json = try #require(JSONSerialization.jsonObject(with: Data(original.encoded.utf8)) as? [String: Any])
    var base = try #require(json["base"] as? [String: Any])
    base["sensitivity"] = 1.3
    json["base"] = base
    let data = try JSONSerialization.data(withJSONObject: json)
    var settings = try #require(TBSettings.decode(String(decoding: data, as: UTF8.self)))
    #expect(settings.base.gestureSensitivity == 4)
    settings.presets = ["First": settings.base]
    settings.base.sensitivity = 2.0
    #expect(TBSettings.decode(settings.encoded)?.presets?["First"]?.sensitivity == 1.3)
}

@Test @MainActor func tbDeliversOrderedPlayerCommandsWithoutReplies() async throws {
    final class Inbox {
        var messages = [String]()
    }
    let inbox = Inbox()
    var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(inbox).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
    let pid = getpid()
    let port = try #require(CFMessagePortCreateLocal(nil, "example.viewer.pointing.v1.\(pid)" as CFString,
        { _, _, data, context in
            if let data, let context {
                let box = Unmanaged<Inbox>.fromOpaque(context).takeUnretainedValue()
                box.messages.append(String(decoding: data as Data, as: UTF8.self))
            }
            return nil
        }, &context, nil))
    defer { CFMessagePortInvalidate(port) }
    CFMessagePortSetDispatchQueue(port, .main)
    let player = PointingControls()
    let status = TBStatus()
    for command in ["toggleScrub", "volumeDown", "faster"] {
        player.send(command, to: pid, endpoint: "example.viewer", source: command == "toggleScrub" ? "Trackball" : nil, status: status)
    }
    for _ in 0..<20 { player.send("volumeUp", to: pid, endpoint: "example.viewer", source: nil, status: status) }
    for _ in 0..<250 where inbox.messages.count < 23 {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(inbox.messages == ["toggleScrub:Trackball", "volumeDown", "faster"] + Array(repeating: "volumeUp", count: 20))
}

@Test @MainActor func tbFreezesBeforeThresholdAndReleasesOnCancel() throws {
    let input = TBInput(status: TBStatus())
    var frozen = false
    input.output = { for case let .freezePointer(value) in $0 { frozen = value } }
    input.press(.upperRight)
    #expect(frozen)
    input.cancel()
    #expect(!frozen)
    input.press(.upperRight)
    #expect(frozen)
    input.release(.upperRight)
    #expect(!frozen)
    input.press(.upperRight)
    var changed = TBProfile()
    changed.modifier = .upperLeft
    input.update(changed, app: "another")
    #expect(!frozen)
}

@Test @MainActor func tbPlayerBindingsRoundTripAndRollerCountsEachPulse() throws {
    var settings = exampleProfiles()
    let decoded = try #require(TBSettings.decode(settings.encoded))
    let input = TBInput(status: TBStatus())
    var sent: [String] = []
    var actions: [TBAction] = []
    input.actionSink = { actions.append($0) }
    input.commandSink = { sent.append($0) }
    input.update(decoded.profile("example.viewer"), app: "example.viewer")
    for button in [TBButton.small1, .small3] {
        input.press(button)
        input.release(button)
    }
    for _ in 0..<3 { #expect(input.turn(.left, -1, flags: [])) }
    input.press(.upperRight)
    let pan = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                  wheel1: 0, wheel2: -10, wheel3: 0))
    #expect(input.handleMouse(.scrollWheel, pan))
    input.release(.upperRight)
    #expect(sent == ["normalSpeed", "seekBackward", "seekBackward", "seekBackward", "modifierDown", "slower", "modifierUp"])
    #expect(actions == [.quieter])
    settings.apps.removeAll()
    input.update(settings.profile("example.viewer"), app: "example.viewer")
    #expect(!input.turn(.left, 1, flags: []))
}

@Test @MainActor func tbRepeatSurvivesLateActivationAndKeepsOneAxisUntilRelease() throws {
    let input = TBInput(status: TBStatus())
    let settings = TBSettings()
    var swipes: [SideButtonGesture.DockSwipe] = []
    var frozen = false
    var clicks = [TBAction]()
    input.actionSink = { clicks.append($0) }
    input.output = {
        for event in $0 {
            if case let .dockSwipe(s) = event { swipes.append(s) }
            if case let .freezePointer(f) = event { frozen = f }
        }
    }
    let move = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                    mouseCursorPosition: .zero, mouseButton: .center))
    func drag(_ x: Int64, _ y: Int64) {
        move.setIntegerValueField(.mouseEventDeltaX, value: x)
        move.setIntegerValueField(.mouseEventDeltaY, value: y)
        _ = input.handleMouse(.mouseMoved, move)
    }
    input.update(settings.profile(nil), app: nil)
    input.press(.upperRight)
    drag(12, 0)
    input.release(.upperRight)
    input.press(.upperRight)
    drag(3, 0)
    input.update(settings.profile("example.viewer"), app: "example.viewer")
    #expect(frozen)
    drag(4, 0)
    input.update(settings.profile("other"), app: "other")
    drag(0, -200)
    input.press(.upperRight)
    drag(3, 120)
    input.release(.upperRight)
    #expect(!frozen)
    #expect(swipes.map(\.phase) == [.began, .ended, .began, .changed, .ended])
    #expect(swipes.allSatisfy { $0.axis == .horizontal })
    input.press(.upperRight)
    drag(0, 10)
    drag(-200, 0)
    input.release(.upperRight)
    #expect(swipes.suffix(2).allSatisfy { $0.axis == .vertical })
    #expect(clicks.isEmpty)
}

@Test func tbTravelIsReversibleAndIndependentOfPacketSize() {
    var split = TBGestureTravel(threshold: 10, gain: 7)
    var single = split
    var sum = 0.0
    var previous = 0.0
    for i in 1...40 {
        let step = split.add(dx: 1, dy: -1)
        if i <= 10 { #expect(step.x == 1) }
        #expect(step.x >= previous)
        #expect(step.x == -step.y)
        previous = step.x
        sum += step.x
    }
    #expect(sum == single.add(dx: 40, dy: 0).x)
    #expect(split.add(dx: -40, dy: 40).x == -sum)
}

@Test @MainActor func tbLateActivationNeverForwardsTapToNewApp() {
    let input = TBInput(status: TBStatus())
    var actions = [TBAction]()
    input.actionSink = { actions.append($0) }
    input.press(.upperRight)
    input.update(TBProfile(), app: "other")
    input.release(.upperRight)
    #expect(actions.isEmpty)
    input.press(.upperRight)
    input.release(.upperRight)
    #expect(actions == [.back])
}

@Test @MainActor func tbKeyHoldAndChordPrecedence() throws {
    let input = TBInput(status: TBStatus())
    var actions = [TBAction]()
    input.actionSink = { actions.append($0) }
    let s = try #require(TBSettings.decode(exampleProfiles().encoded))
    input.update(s.profile("example.viewer"), app: "example.viewer")
    input.press(.small4, at: 1)
    input.release(.small4, at: 1.5)
    #expect(actions.map { $0.key?.code } == [9])
    input.press(.small4, at: 2)
    input.roller(1)
    input.release(.small4, at: 3)
    #expect(actions.count == 2)
    #expect(actions.last == .next)
    input.press(.small4, at: 4)
    input.update(s.base, app: "other")
    input.release(.small4, at: 5)
    #expect(actions.count == 2)
}

@Test func tbSelectiveInheritanceSurvivesChangesAndRestoresLinks() throws {
    var s = exampleProfiles()
    let app = "example.viewer"
    s.base.buttons[.small2] = .paste
    s.base.longPress[.small1] = .copy
    s.base.chords = ["small4.left": TBWheel(mode: .precision)]
    #expect(s.profile(app).action(.small2) == .paste)
    #expect(s.profile(app).longPress[.small1] == .copy)
    #expect(s.profile(app).chords?["small4.left"]?.mode == .precision)
    s.pin("small2", app: app, enabled: true)
    s.base.buttons[.small2] = .enter
    #expect(s.profile(app).action(.small2) == .paste)
    s.pin("small2", app: app, enabled: false)
    #expect(s.profile(app).action(.small2) == .enter)
    var p = s.profile(app)
    p.chords?["small4.left"] = nil
    s.edit(p, app: app)
    #expect(s.profile(app).chords?["small4.left"] == nil)
    s.pin("chord.small4.left", app: app, enabled: false)
    #expect(s.profile(app).chords?["small4.left"]?.mode == .precision)
    #expect(s.profile(app).buttons[.small4]?.key?.code == 8)
    #expect(s.profile(app).left.mode == .custom)
}

@Test func tbValidateLocalProfileTransfer() throws {
    guard let file = ProcessInfo.processInfo.environment["TB900_PROFILE_CHECK"] else { return }
    let settings = try #require(TBSettings.decode(try String(contentsOfFile: file, encoding: .utf8)))
    #expect(!settings.apps.isEmpty)
    #expect(TBSettings.decode(settings.encoded) == settings)
    for app in settings.apps.keys {
        let p = settings.profile(app)
        #expect(p.valid)
        #expect(p.sensitivity == settings.base.sensitivity)
        #expect(p.threshold == settings.base.threshold)
        for action in p.buttons.values where action.command != nil {
            #expect(p.commands?[action.rawValue] != nil)
        }
    }
}

@Test func tbPrecisionStartRetainsFastTangentAndFlattensSlowGain() throws {
    var p = TBProfile()
    p.fine = 0.25
    p.maximum = 4.2
    p.knee = 5
    func travel(_ p: TBProfile, _ x: Double) throws -> Double {
        let c = try #require((PointerAccelerationCurve(trackball: p).hidValue as? [[String: Int]])?.first)
        func f(_ key: String) -> Double { Double(c[key] ?? 0) / 65536 }
        let t = min(x, f("HIDAccelTangentSpeedLinear"))
        let l = f("HIDAccelGainLinear")
        let q = pow(f("HIDAccelGainParabolic"), 2)
        let cubic = pow(f("HIDAccelGainCubic"), 3)
        let slope = l + 2 * q * t + 3 * cubic * t * t
        return l*t + q*t*t + cubic*t*t*t + (x-t)*slope
    }
    var precise = p
    precise.precisionStart = true
    for x in [5.0, 8, 15, 30] {
        let difference = try travel(p, x) - travel(precise, x)
        #expect(abs(difference) < 0.01)
    }
    let slow = try travel(precise, 0.1) / 0.1
    #expect(abs(slow - 0.25) < 0.002)
    #expect(try travel(precise, 1) < travel(p, 1))
    var settings = TBSettings()
    settings.add("example.app")
    settings.base = precise
    #expect(TBSettings.decode(settings.encoded)?.profile("example.app").precisionStart == true)
}

@Test func tbSliderStepsMatchDisplayedHundredths() {
    #expect(TBSlider.value(0.995201, in: 0.1...4) == 1)
    #expect(TBSlider.value(0.994, in: 0.1...4, ticks: 1) == 1)
    #expect(TBSlider.value(1.009, in: 0.1...4, ticks: -1) == 1)
    #expect(TBSlider.value(4, in: 0.1...4, ticks: 1) == 4)
    #expect(TBSlider.value(0.1, in: 0.1...4, ticks: -1) == 0.1)
}

@Test func tbSensitivityGivesEachHundredthRoomNearUnity() {
    let span = TBSlider.position(4) - TBSlider.position(0.1)
    for tick in 10...400 {
        let n = Double(tick) / 100
        let pos = TBSlider.position(n)
        #expect(TBSlider.value(TBSlider.sensitivity(pos), in: 0.1...4) == n)
        let width = (TBSlider.position(n + 0.01) - pos) / span
        #expect(width > 0)
        if (95...104).contains(tick) { #expect(width * 200 > 2.5) }
    }
}

@Test func tbBuiltInCurveMatchesSmoothGlide() {
    let p = TBSettings().base
    #expect(p.adaptive && p.precisionStart == true)
    #expect(p.sensitivity == 1 && p.fine == 0.2)
    #expect(p.maximum == 3.2 && p.knee == 3.8)
}

@Test @MainActor func tbTimedNativeRingPassesThroughAppKitWithoutCommands() throws {
    let input = TBInput(status: TBStatus())
    var profile = TBProfile()
    profile.timedRing = true
    profile.chords = ["small4.ring": TBWheel(mode: .custom, positive: .copy, negative: .paste)]
    input.update(profile, app: "example.viewer")
    var commands: [String] = []
    var actions: [TBAction] = []
    input.commandSink = { commands.append($0) }
    input.actionSink = { actions.append($0) }
    let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: 12, wheel2: 0, wheel3: 0))
    let time = scroll.timestamp
    let delta = scroll.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
    #expect(!input.handleMouse(.scrollWheel, scroll))
    let event = try #require(NSEvent(cgEvent: scroll)?.cgEvent)
    #expect(event.getIntegerValueField(.eventSourceUserData) == 0x544239303052494E)
    #expect(event.timestamp == time)
    #expect(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == delta)
    #expect(commands.isEmpty && actions.isEmpty)
    input.press(.small4)
    #expect(input.handleMouse(.scrollWheel, scroll))
    input.release(.small4)
    #expect(actions == [.copy])
    let tagged = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: 1, wheel2: 0, wheel3: 0))
    tagged.setIntegerValueField(.eventSourceUserData, value: 42)
    #expect(!input.handleMouse(.scrollWheel, tagged))
    #expect(tagged.getIntegerValueField(.eventSourceUserData) == 42)
}

@Test @MainActor func liveDiagramIdentifiesChordsWithoutStealingOrdinaryClicks() throws {
    let input = TBInput(status: TBStatus())
    input.diagramScope = .init(initialState: DiagramScope(device: .trackball))
    var hits: [DiagramHit] = []
    input.diagramSink = { hit, _ in hits.append(hit) }
    input.actionSink = { _ in Issue.record("Unexpected shortcut") }
    let click = try #require(CGEvent(source: nil))
    click.setIntegerValueField(.mouseEventButtonNumber, value: 0)
    #expect(!input.handleMouse(.leftMouseDown, click))
    #expect(hits.isEmpty)
    input.diagramScope.withLock { $0.overTestPad = true }
    #expect(input.handleMouse(.leftMouseDown, click))
    #expect(input.handleMouse(.leftMouseDragged, click))
    #expect(input.handleMouse(.leftMouseUp, click))
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 30, keyDown: true))
    #expect(input.handleShortcut(.keyDown, key))
    input.roller(1)
    #expect(input.handleShortcut(.keyUp, key))
    let ring = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                    wheel1: 1, wheel2: 0, wheel3: 0))
    #expect(input.handleMouse(.scrollWheel, ring))
    #expect(hits == [.init(part: .key(.lowerLeft)), .init(part: .key(.small1)),
                     .init(part: .wheel(.right), held: .small1), .init(part: .wheel(.ring))])
    input.diagramScope.withLock { $0 = DiagramScope() }
    #expect(!input.handleMouse(.scrollWheel, ring))
    #expect(hits.count == 4)
}

@Test @MainActor func masterDiagramSeparatesWheelsAndSideButtons() throws {
    let input = TBInput(status: TBStatus())
    let scope = DiagramScope(device: .master, overDrawing: true)
    var parts: [DiagramPart] = []
    input.diagramSink = { hit, device in
        #expect(device == .master)
        parts.append(hit.part)
    }
    for (y, x) in [(Int32(1), Int32(0)), (0, -1)] {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                         wheel1: y, wheel2: x, wheel3: 0))
        #expect(input.handleMaster(.scrollWheel, event, scope: scope))
    }
    let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center))
    for code in [Int64(3), 4, 1] {
        click.setIntegerValueField(.mouseEventButtonNumber, value: code)
        #expect(input.handleMaster(.otherMouseDown, click, scope: scope))
        #expect(input.handleMaster(.otherMouseUp, click, scope: scope))
    }
    #expect(parts == [.scroll, .thumb, .back, .forward, .secondary])
    #expect(DiagramInput.masterPart(.hapticPanel) == .panel)
    #expect(DiagramInput.masterPart(.smartShift) == .shift)
}

@Test @MainActor func tbProfilePairsHoldsAndPassesPrimaryThroughWheelChord() throws {
    let input = TBInput(status: TBStatus())
    var sent: [String] = []
    input.commandSink = { sent.append($0) }
    input.actionSink = { _ in Issue.record("Unexpected synthetic click") }
    var p = TBProfile()
    p.buttons[.upperLeft] = TBAction(rawValue: "hold:boost")
    p.chords = ["lowerLeft.ring": TBWheel(mode: .custom, amount: 5,
        positive: TBAction(rawValue: "step:increase"), negative: TBAction(rawValue: "step:decrease"))]
    p.right = TBWheel(mode: .custom, amount: 2, positive: TBAction(rawValue: "step:volumeUp"))
    #expect(p.valid)
    input.update(p, app: "example.player")
    input.press(.upperLeft)
    input.release(.upperLeft)
    input.press(.upperLeft)
    input.update(p, app: "example.other")
    input.release(.upperLeft)
    #expect(sent == ["boostDown", "boostUp", "boostDown", "boostUp"])
    let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                    mouseCursorPosition: .zero, mouseButton: .left))
    #expect(!input.handleMouse(.leftMouseDown, click))
    #expect(!input.handleMouse(.leftMouseDragged, click))
    #expect(input.turn(.ring, -1, flags: []))
    #expect(!input.handleMouse(.leftMouseUp, click))
    #expect(!input.turn(.ring, -1, flags: []))
    #expect(input.turn(.right, 1, flags: []))
    #expect(sent.suffix(2) == ["decrease:5", "volumeUp:2"])
}

@Test @MainActor func nativeWheelStepPolicyKeepsEveryReportAndOriginalDelta() throws {
    let input = TBInput(status: TBStatus())
    var profile = TBProfile()
    profile.timedRing = true
    profile.ring.units = 3
    input.update(profile, app: "example.viewer")
    for value: Int32 in [1, 4, 12, -3] {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: value, wheel2: 0, wheel3: 0))
        let delta = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        #expect(!input.handleMouse(.scrollWheel, event))
        #expect(NativeWheel.reportsPerStep(event) == 3)
        #expect(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == delta)
    }
}

@Test @MainActor func ringModifierFollowsChordAndReleasesOnFocusLoss() {
    let input = TBInput(status: TBStatus())
    var sent: [String] = []
    input.commandSink = { sent.append($0) }
    var p = TBProfile()
    p.buttons[.upperRight] = TBAction(rawValue: "motion:toggleScrub")
    p.chords = [
        "lowerLeft.ring": TBWheel(mode: .custom, positive: TBAction(rawValue: "app:shuttleEarlier"),
                                  negative: TBAction(rawValue: "app:shuttleLater"), holdsModifier: true),
        "upperRight.ring": TBWheel(mode: .custom, amount: 5, positive: TBAction(rawValue: "step:correctionDown"),
                                   negative: TBAction(rawValue: "step:correctionUp"))
    ]
    input.update(p, app: "player")
    #expect(p.passesPrimary)
    input.press(.lowerLeft)
    #expect(sent.isEmpty)
    #expect(input.turn(.ring, 1, flags: []))
    #expect(input.turn(.ring, -1, flags: []))
    input.release(.lowerLeft)
    #expect(sent == ["modifierDown", "shuttleEarlier", "shuttleLater", "modifierUp"])
    input.press(.upperRight)
    #expect(input.turn(.ring, -1, flags: []))
    input.release(.upperRight)
    #expect(sent.suffix(3) == ["modifierDown", "correctionUp:5", "modifierUp"])
    input.press(.lowerLeft)
    #expect(input.turn(.ring, 1, flags: []))
    input.update(p, app: "other")
    input.release(.lowerLeft)
    #expect(sent.suffix(3) == ["modifierDown", "shuttleEarlier", "modifierUp"])
}

@Test func smoothTravelPreservesDistanceAcrossIrregularTicks() {
    for pixels in [-24, -1, 1, 24] {
        var travel = TBSmoothTravel()
        var distance = 0
        for i in 0..<80 {
            let time = Double(i) / 200
            travel.add(pixels, at: time)
            if i % 3 == 0 || i % 7 == 0 {
                let delta = travel.sample(at: time)
                #expect(delta * pixels >= 0)
                distance += delta
            }
        }
        distance += travel.sample(at: 0.5)
        #expect(distance == pixels * 80)
        #expect(travel.isEmpty)
        #expect(travel.sample(at: 1) == 0)
    }
}

@Test func smoothTravelRampsAndCancelsOnReversal() {
    var travel = TBSmoothTravel()
    travel.add(24, at: 0)
    let start = travel.sample(at: 0.012)
    let middle = travel.sample(at: 0.024)
    #expect(start > 0 && start < middle)
    travel.add(-24, at: 0.025)
    #expect(travel.sample(at: 0.073) == -12)
    #expect(travel.sample(at: 0.122) == -12)
    #expect(travel.isEmpty)
}

@Test @MainActor func smoothRingKeepsZoomShortcutsNative() {
    let input = TBInput(status: TBStatus())
    var profile = TBProfile()
    profile.ring.mode = .smooth
    profile.ring.units = 2
    input.update(profile, app: "example.browser")
    #expect(input.turn(.ring, 1, flags: []))
    #expect(!input.turn(.ring, 1, flags: .maskCommand))
    #expect(!input.turn(.ring, 1, flags: .maskControl))
    #expect(input.turn(.ring, 1, flags: []))
}

@Test @MainActor func nativeNavigationMarksExactlyOneStepPerGroup() throws {
    let input = TBInput(status: TBStatus())
    var profile = TBProfile()
    profile.timedRing = true
    for stride in 1...16 {
        profile.ring.units = stride
        input.update(profile, app: "example.viewer")
        var time: UInt64 = 1_000_000_000
        func report(_ sign: Int32) throws -> Bool {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                             wheel1: sign, wheel2: 0, wheel3: 0))
            event.timestamp = time
            #expect(!input.handleMouse(.scrollWheel, event))
            #expect(NativeWheel.reportsPerStep(event) == stride)
            let tag = event.getIntegerValueField(.eventSourceUserData)
            return tag == NativeWheel.legacyMarker || tag & 0x100 == 0
        }
        for sign: Int32 in [1, -1, 1] {
            for i in 1...stride * 3 {
                time += 1_000_000
                #expect(try report(sign) == (i % stride == 0))
                #expect(try report(sign) == false)
            }
            for _ in 1..<stride {
                time += 1_000_000
                #expect(try report(sign) == false)
            }
        }
        time += 1_000_000_000
        #expect(try report(1) == (stride == 1))
        input.update(profile, app: "example.other")
        time += 1_000_000
        #expect(try report(1) == (stride == 1))
    }
}
