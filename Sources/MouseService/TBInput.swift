import AppKit
import Foundation
import GestureCore
import MouseContract

/// Owned by SideButtonTap. HID callbacks, gesture state and CG events all use its run loop.
final class TBInput: @unchecked Sendable {
    private let status: TBStatus
    var calibration: TBMotionMeter { status.calibration }
    private var receiver: [TBReceiver] = []
    private var id: UInt64?
    private var mediaKeys: TBMediaKeys?
    private var shortcutTap: CFMachPort?
    private var shortcutIDs = Set<UInt64>()
    private var app: String?
    private var profile = TBProfile()
    private let pointing = PointingControls()
    var sourceName: String?
    var frontmost: () -> pid_t? = { nil }
    var commandSink: ((String) -> Void)?
    private var chordUsed: Set<TBButton> = []
    private var chordOwner: [Wheel: TBButton] = [:]
    // Release through the same endpoint even when the foreground app has changed.
    private var endHolds: [TBButton: () -> Void] = [:]
    private func releaseHolds() {
        for end in endHolds.values { end() }
        endHolds.removeAll()
    }
    private var modifierTarget: (pid_t, String)?
    private func send(_ command: String, motion: Bool = false) {
        if let commandSink { commandSink(command); return }
        guard let app, let pid = frontmost(), !motion || sourceName != nil else { return }
        pointing.send(command, to: pid, endpoint: profile.endpoint ?? app, source: motion ? sourceName : nil, status: status)
    }
    private var identifying: [TBButton] = []
    private var masterCaptured = Set<Int64>()
    private var lastHit: DiagramHit?
    private var lastHitTime = 0.0
    var diagramScope = DiagramInput.scope
    private var previewDevice: DiagramDevice?
    var diagramSink: ((DiagramHit, DiagramDevice) -> Void)?
    private var pressed = Set<TBButton>()
    private var started: [TBButton: Double] = [:]
    private var gesture = SideButtonGesture()
    private var gestureTravel = TBGestureTravel()
    private var focusChangedDuringHold = false
    private var heldWheel = false
    private var counters: [Wheel: TBAccumulator] = [:]
    private var smoothing: [Wheel: TBSmoothing] = [:]
    private var lastLabel = ""
    private var previousRate: Int?
    var output: ([SideButtonGesture.Output]) -> Void = { _ in }
    private typealias CopyHID = @convention(c) (CGEvent) -> Unmanaged<AnyObject>?
    private typealias Sender = @convention(c) (AnyObject) -> UInt64
    private let copyHID: CopyHID?
    private let sender: Sender?

    init(status: TBStatus) {
        self.status = status
        let symbols = dlopen(nil, RTLD_NOW)
        copyHID = dlsym(symbols, "CGEventCopyIOHIDEvent").map { unsafeBitCast($0, to: CopyHID.self) }
        sender = dlsym(symbols, "IOHIDEventGetSenderID").map { unsafeBitCast($0, to: Sender.self) }
    }

    func configure(id: UInt64?, profile: TBProfile?, app: String?) {
        let preview = diagramScope.withLock { $0.device }
        if previewDevice != preview {
            identifying.removeAll()
            masterCaptured.removeAll()
            lastHit = nil
            previewDevice = preview
        }
        guard let profile, let id, copyHID != nil, sender != nil else {
            stop()
            return
        }
        if id != self.id || receiver.isEmpty {
            stop()
            self.id = id
            receiver = TBReceiver.connect(self)
            if receiver.count == 2, let aux = receiver.last {
                shortcutIDs = aux.senderIDs
                if !startShortcutTap() { receiver.removeLast().close() }
            }
            let message = switch receiver.count {
            case 2: "Connected · 2.4 GHz"
            case 1: "Auxiliary buttons unavailable. Check Input Monitoring."
            default: "HID unavailable. Check Input Monitoring and reconnect."
            }
            Task { @MainActor [status] in status.message = message }
        }
        update(profile, app: app)
        if receiver.count == 2 {
            var requested = TBMediaKeys.requested(self.profile)
            if diagramScope.withLock({ $0.device == .trackball }) {
                requested.formUnion([.small2, .small3, .small4])
            }
            if mediaKeys == nil { mediaKeys = TBMediaKeys(ids: shortcutIDs) }
            let active = mediaKeys?.apply(requested) ?? requested.isEmpty
            Task { @MainActor [status] in
                status.message = active ? "Connected · 2.4 GHz" : "Media remapping unavailable. Factory media keys remain active."
            }
        }
    }

    func update(_ profile: TBProfile, app: String?) {
        if self.app != app || self.profile != profile {
            // Activation of the previous Space can arrive during the next press, before axis lock.
            // Keep the original press and its travel, but never deliver a click to a different app.
            if gesture.isTrackingMovement, let modifier = profile.modifier, modifier == self.profile.modifier {
                if self.app != app { focusChangedDuringHold = true }
                releaseHolds()
                pressed = [modifier]
                chordUsed = chordUsed.intersection(pressed)
                started = started.filter { $0.key == modifier }
                clearWheels()
            } else { cancel() }
            self.app = app
            self.profile = profile
        }
    }

    func stop() {
        cancel()
        id = nil
        mediaKeys?.restore()
        mediaKeys = nil
        if let shortcutTap { CFMachPortInvalidate(shortcutTap) }
        shortcutTap = nil
        shortcutIDs.removeAll()
        identifying.removeAll()
        masterCaptured.removeAll()
        receiver.forEach { $0.close() }
        receiver.removeAll()
        previousRate = nil
        lastLabel = ""
        Task { @MainActor [status] in
            status.message = "Waiting for a single TB900 receiver."
            status.rate = nil
            status.lastInput = ""
        }
    }

    // Match only the receiver’s auxiliary HID sender. Never match on timing or key alone.
    private func startShortcutTap() -> Bool {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(1 << 14)) {
            $0 | (1 << $1.rawValue)
        }
        guard !shortcutIDs.isEmpty,
              let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                    let input = Unmanaged<TBInput>.fromOpaque(context!).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        input.cancel()
                        if let tap = input.shortcutTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    } else if input.shortcut(type, event) { return nil }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        shortcutTap = tap
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func shortcut(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard id != nil, let hid = copyHID?(event)?.takeRetainedValue(), let source = sender?(hid),
              shortcutIDs.contains(source) else { return false }
        return handleShortcut(type, event)
    }

    func handleShortcut(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let button: TBButton
        let down: Bool
        if type.rawValue == 14 {
            guard let media = NSEvent(cgEvent: event), media.subtype.rawValue == 8 else { return false }
            switch media.data1 >> 16 {
            case 16: button = .small2
            case 1: button = .small3
            case 0: button = .small4
            default: return false
            }
            if !diagramScope.withLock({ $0.device == .trackball }) && !identifying.contains(button)
                && profile.action(button) == button.standard && profile.modifier != button
                && profile.longPress[button] == nil && !profile.hasChord(button) { return false }
            down = (media.data1 & 0xff00) == 0xa00
        } else {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if type == .flagsChanged { return code == 55 }
            down = type == .keyDown
            switch code {
            case 113 where mediaKeys?.mapped.contains(.small2) == true: button = .small2
            case 106 where mediaKeys?.mapped.contains(.small3) == true: button = .small3
            case 64 where mediaKeys?.mapped.contains(.small4) == true: button = .small4
            case 33: button = .upperRight
            case 30: button = .small1
            case 69, 78:
                if down && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { roller(code == 69 ? 1 : -1) }
                return true
            default: return false
            }
        }
        if identify(button, down: down) { return true }
        if down {
            if type != .keyDown || event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { press(button) }
        } else { release(button) }
        return true
    }

    func removed() {
        cancel()
        id = nil
        Task { @MainActor [status] in status.message = "Disconnected"; status.rate = nil }
    }

    func measured(_ hz: Int) {
        guard hz != previousRate else { return }
        previousRate = hz
        Task { @MainActor [status] in status.rate = hz }
    }

    func cancel() {
        releaseHolds()
        let holding = profile.modifier.map { pressed.contains($0) } == true
        output(gesture.cancel())
        if holding { finishModifier() }
        pressed.removeAll()
        chordUsed.removeAll()
        started.removeAll()
        heldWheel = false
        clearWheels()
    }

    private func finishModifier() {
        output([.freezePointer(false)])
        if let (pid, endpoint) = modifierTarget {
            pointing.send("modifierUp", to: pid, endpoint: endpoint, source: nil, status: status)
            modifierTarget = nil
        } else if profile.usesMotion { commandSink?("modifierUp") }
    }

    private func clearWheels() {
        counters.removeAll()
        chordOwner.removeAll()
        smoothing.values.forEach { $0.stop() }
        smoothing.removeAll()
    }

    private func label(_ name: String) {
        guard lastLabel != name else { return }
        lastLabel = name
        Task { @MainActor [status] in status.lastInput = name }
    }

    var actionSink: ((TBAction) -> Void)?
    private func perform(_ action: TBAction) {
        if let command = action.command { send(command, motion: action.motion) }
        else if let actionSink { actionSink(action) }
        else { TBOutput.perform(action, shortcuts: profile.shortcuts) }
    }

    private func beginHold(_ name: String, for button: TBButton) {
        guard endHolds[button] == nil else { return }
        if let commandSink {
            commandSink(name + "Down")
            endHolds[button] = { commandSink(name + "Up") }
        } else if let pid = frontmost(), let app {
            let endpoint = profile.endpoint ?? app
            pointing.send(name + "Down", to: pid, endpoint: endpoint, source: nil, status: status)
            endHolds[button] = { [pointing, status] in
                pointing.send(name + "Up", to: pid, endpoint: endpoint, source: nil, status: status)
            }
        }
    }

    func press(_ button: TBButton, at time: Double = ProcessInfo.processInfo.systemUptime) {
        guard pressed.insert(button).inserted else { return }
        label(button.title)
        started[button] = time
        if profile.modifier == button {
            heldWheel = false
            let bounds = CGDisplayBounds(CGMainDisplayID())
            focusChangedDuringHold = false
            gestureTravel = TBGestureTravel(threshold: profile.threshold, gain: profile.gestureSensitivity)
            gesture.settings.threshold = profile.threshold
            gesture.settings.horizontalScale = 1 / (bounds.width + 63)
            gesture.settings.verticalScale = 1 / max(bounds.height, 1)
            output([.freezePointer(true)])
            if profile.usesMotion {
                if let commandSink { commandSink("modifierDown") }
                else if let pid = frontmost(), let app {
                    let endpoint = profile.endpoint ?? app
                    modifierTarget = (pid, endpoint)
                    pointing.send("modifierDown", to: pid, endpoint: endpoint, source: nil, status: status)
                }
            }
            output(gesture.press(.back, at: time))
        } else if profile.action(button).continuous, let name = profile.action(button).command {
            beginHold(name, for: button)
        } else if profile.longPress[button] == nil && !profile.hasChord(button) {
            perform(profile.action(button))
        }
    }

    func release(_ button: TBButton, at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard pressed.remove(button) != nil, let start = started.removeValue(forKey: button) else { return }
        let used = chordUsed.remove(button) != nil
        for wheel in chordOwner.filter({ $0.value == button }).keys {
            counters[wheel] = nil
            chordOwner[wheel] = nil
            smoothing[wheel]?.stop()
        }
        guard profile.modifier == button else {
            if let end = endHolds.removeValue(forKey: button) { end(); return }
            if used || (button == .lowerLeft && profile.passesPrimary) { return }
            if let long = profile.longPress[button] {
                perform(now - start > gesture.settings.clickDuration ? long : profile.action(button))
            } else if profile.hasChord(button) { perform(profile.action(button)) }
            return
        }
        defer { finishModifier() }
        let end = gesture.release(.back, at: now)
        if end.isEmpty, !heldWheel, !focusChangedDuringHold, let action = profile.longPress[button] { perform(action) }
        if case .pageSwipe? = end.first {
            if !heldWheel && !focusChangedDuringHold { perform(profile.action(button)) }
        } else { output(end) }
        heldWheel = false
        counters[.held] = nil
    }

    private func report(_ part: DiagramPart, device: DiagramDevice = .trackball, held: TBButton? = nil) {
        let hit = DiagramHit(part: part, held: held)
        let now = ProcessInfo.processInfo.systemUptime
        if hit == lastHit && now - lastHitTime < 0.06 { return }
        lastHit = hit
        lastHitTime = now
        if let diagramSink { diagramSink(hit, device); return }
        Task { @MainActor in DiagramInput.shared.receive(hit, device: device) }
    }

    private func identify(_ key: TBButton, down: Bool) -> Bool {
        if identifying.contains(key) {
            if !down { identifying.removeAll { $0 == key } }
            return true
        }
        guard down, diagramScope.withLock({ $0.device == .trackball &&
            (key != .lowerLeft || $0.overTestPad) }) else { return false }
        identifying.append(key)
        report(.key(key))
        return true
    }

    func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .mouseMoved && !(profile.modifier.map { pressed.contains($0) } ?? false) { return false }
        guard let hid = copyHID?(event)?.takeRetainedValue(), let source = sender?(hid) else { return false }
        if source == id { return handleMouse(type, event) }
        let scope = diagramScope.withLock { $0 }
        guard scope.device == .master, scope.masterIDs.contains(source) else { return false }
        return handleMaster(type, event, scope: scope)
    }

    func handleMaster(_ type: CGEventType, _ event: CGEvent, scope: DiagramScope) -> Bool {
        if type == .scrollWheel {
            let x = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let y = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            guard x != 0 || y != 0 else { return false }
            report(abs(x) > abs(y) ? .thumb : .scroll, device: .master)
            return scope.overDrawing || scope.overTestPad
        }
        let code = event.getIntegerValueField(.mouseEventButtonNumber)
        switch type {
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: return masterCaptured.remove(code) != nil
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return masterCaptured.contains(code)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let parts: [DiagramPart] = [.primary, .secondary, .scroll, .back, .forward]
            guard code >= 0, code < parts.count, code != 0 || scope.overTestPad else { return false }
            masterCaptured.insert(code)
            report(parts[Int(code)], device: .master)
            return true
        default: return false
        }
    }

    func handleMouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let holding = profile.modifier.map { pressed.contains($0) } ?? false
        switch type {
        case .scrollWheel:
            let vertical = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let horizontal = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            guard vertical != 0 || horizontal != 0 else { return false }
            let scope = diagramScope.withLock { $0 }
            if scope.device == .trackball && !holding {
                report(.wheel(vertical == 0 ? .left : .ring), held: identifying.last)
                return scope.overDrawing || scope.overTestPad || !identifying.isEmpty
            }
            if holding && vertical != 0 {
                guard !gesture.isSwiping else { return true }
                heldWheel = true
            }
            // One delivered event per raw unit in both ratchet modes (docs/tb900.md).
            // ScrollTap already applied the user's axis reversal. Never count accelerated magnitude.
            let consumed = turn(vertical == 0 ? .left : .ring,
                        (vertical == 0 ? horizontal : vertical) > 0 ? 1 : -1, flags: event.flags,
                        timestamp: Double(event.timestamp) / 1e9)
            // Preserve native hit testing, deltas, flags and timing. A cooperating
            // video surface can recognize the ring without consuming scrolls elsewhere.
            if !consumed, vertical != 0, !holding, chordOwner[.ring] == nil, profile.timedRing == true,
               profile.ring.mode == .native, event.getIntegerValueField(.eventSourceUserData) == 0 {
                // Preserve v1 for existing single-report profiles; configurable steps use the generic marker.
                let legacy = profile.ring.units == 1 && profile.accelerateTimedWheel == nil
                let complete = counters[.ring, default: TBAccumulator()].feed(
                    vertical > 0 ? 1 : -1, units: profile.ring.units, at: Double(event.timestamp) / 1e9)
                let marker = legacy && complete ? NativeWheel.legacyMarker :
                    NativeWheel.navigationMarker(reportsPerStep: profile.ring.units, complete: complete)
                event.setIntegerValueField(.eventSourceUserData, value: marker)
            }
            return consumed
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            let button: TBButton
            switch event.getIntegerValueField(.mouseEventButtonNumber) {
            case 0: button = .lowerLeft
            case 1: button = .lowerRight
            case 2: button = .upperLeft
            default: return false
            }
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            if identify(button, down: down) { return true }
            guard profile.modifier == button || profile.longPress[button] != nil || profile.hasChord(button) || profile.action(button) != button.standard else { return false }
            if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown { press(button) }
            else { release(button) }
            return button != .lowerLeft || !profile.passesPrimary
        case .mouseMoved, .otherMouseDragged, .leftMouseDragged, .rightMouseDragged:
            if type == .leftMouseDragged && identifying.contains(.lowerLeft) ||
               type == .rightMouseDragged && identifying.contains(.lowerRight) ||
               type == .otherMouseDragged && identifying.contains(.upperLeft) { return true }
            guard holding else {
                if type == .leftMouseDragged && profile.passesPrimary { return false }
                return type != .mouseMoved && !pressed.isDisjoint(with: [.lowerLeft, .lowerRight, .upperLeft])
            }
            if !heldWheel {
                let delta = gestureTravel.add(dx: event.getDoubleValueField(.mouseEventDeltaX),
                                              dy: event.getDoubleValueField(.mouseEventDeltaY))
                output(gesture.drag(dx: delta.x, dy: delta.y))
            }
            return true
        default: return false
        }
    }

    enum Wheel: String {
        case ring = "Ring", left = "Left roller", right = "Right roller", held = "Modified ring"
        var id: String {
            switch self {
            case .ring: "ring"
            case .left: "left"
            case .right: "right"
            case .held: "held"
            }
        }
    }

    func roller(_ direction: Int) {
        if diagramScope.withLock({ $0.device == .trackball }) {
            report(.wheel(.right), held: identifying.last)
            return
        }
        if !turn(.right, direction, flags: []) { perform(direction > 0 ? .zoomIn : .zoomOut) }
    }

    func turn(_ wheel: Wheel, _ direction: Int, flags: CGEventFlags, timestamp: Double? = nil) -> Bool {
        let owner = pressed.filter {
            profile.chords?[TBProfile.chord($0, wheel.id)] != nil
        }.max { (started[$0] ?? 0) < (started[$1] ?? 0) }
        let rule: TBWheel
        if let owner, let chord = profile.chords?[TBProfile.chord(owner, wheel.id)] {
            if owner == profile.modifier {
                guard !gesture.isSwiping else { return true }
                heldWheel = true
            }
            chordUsed.insert(owner)
            rule = chord
        } else if wheel == .ring, let modifier = profile.modifier, pressed.contains(modifier) {
            return turn(.held, direction, flags: flags)
        } else {
            switch wheel {
            case .ring: rule = profile.ring
            case .left: rule = profile.left
            case .right: rule = profile.right
            case .held: rule = profile.held
            }
        }
        if chordOwner[wheel] != owner {
            counters[wheel] = nil
            smoothing[wheel]?.stop()
            chordOwner[wheel] = owner
        }
        label(wheel.rawValue + (direction > 0 ? " +" : " −"))
        // Mark complete steps in handleMouse. Native scrolling and zoom still need every report.
        if wheel == .ring, owner == nil, profile.timedRing == true, rule.mode == .native, !rule.reversed {
            return false
        }
        // Keep system zoom and application shortcuts on the original wheel event.
        if wheel == .ring, owner == nil, rule.mode == .smooth, !rule.reversed,
           !flags.intersection([.maskControl, .maskCommand]).isEmpty {
            smoothing[wheel]?.stop()
            counters[wheel] = nil
            return false
        }
        let step = rule.reversed ? -direction : direction
        let time = wheel == .right && owner == nil ? ProcessInfo.processInfo.systemUptime : nil
        guard counters[wheel, default: TBAccumulator()].feed(step, units: rule.units, at: time) else { return true }
        switch rule.mode {
        case .off: break
        case .precision: TBOutput.scroll(step, horizontal: wheel == .left, pixels: false, flags: flags)
        case .smooth:
            if smoothing[wheel] == nil { smoothing[wheel] = TBSmoothing() }
            smoothing[wheel]?.add(step * rule.amount, horizontal: wheel == .left, flags: flags)
        case .native where !rule.reversed: return false
        case .native where wheel == .right: perform(step > 0 ? .zoomIn : .zoomOut)
        case .custom:
            // Some commands need a release even on a chord with the native primary button.
            // Start only on the first accepted turn, leaving ordinary clicks and drags alone.
            if let owner, owner != profile.modifier, rule.holdsModifier == true {
                beginHold("modifier", for: owner)
            }
            let action = step > 0 ? rule.positive : rule.negative
            if action.percentage, let command = action.command {
                send(command + ":" + String(rule.amount))
                return true
            }
            // Only endpoints opting into timed ring commands receive this suffix.
            if wheel == .ring, owner == nil, profile.timedRing == true,
               let timestamp, let command = action.command, !action.motion {
                send(command + ":ring@" + String(timestamp))
            } else { perform(action) }
        default:
            let horizontal = rule.mode == .horizontal || (wheel == .left && rule.mode != .vertical)
            TBOutput.scroll(step * rule.amount, horizontal: horizontal, pixels: rule.mode == .pixels, flags: flags)
        }
        return true
    }
}

/// Map total displacement so a reversal retraces the same path and event coalescing
/// does not change travel. At the threshold use the same gain as the MX gesture.
/// Over the next two threshold lengths the slope rises linearly to the chosen gain.
struct TBGestureTravel {
    let threshold: Double
    let gain: Double
    private var x = 0.0, y = 0.0

    init(threshold: Double = 6, gain: Double = 1) {
        self.threshold = threshold
        self.gain = gain
    }

    private func position(_ value: Double) -> Double {
        guard gain != 1, abs(value) > threshold else { return value }
        let extra = abs(value) - threshold
        let ramp = 2 * threshold
        let area = extra < ramp ? extra * extra / (2 * ramp) : extra - ramp / 2
        return value + (value < 0 ? -area : area) * (gain - 1)
    }

    mutating func add(dx: Double, dy: Double) -> (x: Double, y: Double) {
        let step = (position(x + dx) - position(x), position(y + dy) - position(y))
        x += dx
        y += dy
        return step
    }
}
