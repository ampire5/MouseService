import AppKit

enum TBOutput {
    static func perform(_ action: TBAction, shortcuts: [TBAction: TBShortcut]) {
        switch action {
        case .shortcut1, .shortcut2:
            if let shortcut = shortcuts[action] { key(shortcut.code, CGEventFlags(rawValue: shortcut.flags)) }
        case .primary: click(.left, .leftMouseDown, .leftMouseUp)
        case .secondary: click(.right, .rightMouseDown, .rightMouseUp)
        case .middle: click(.center, .otherMouseDown, .otherMouseUp)
        case .back: key(33, .maskCommand)
        case .forward: key(30, .maskCommand)
        case .zoomIn: key(69, .maskCommand)
        case .zoomOut: key(78, .maskCommand)
        case .play: media(16)
        case .quieter: media(1)
        case .louder: media(0)
        case .mute: media(7)
        case .previous: key(123)
        case .next: key(124)
        case .up: key(126)
        case .down: key(125)
        case .frameBack: key(43)
        case .frameNext: key(47)
        case .space: key(49)
        case .enter: key(36)
        case .escape: key(53)
        case .overview: key(126, .maskControl)
        case .expose: key(125, .maskControl)
        case .copy: key(8, .maskCommand)
        case .paste: key(9, .maskCommand)
        case .undo: key(6, .maskCommand)
        case .redo: key(6, [.maskCommand, .maskShift])
        default:
            if let shortcut = action.key { key(shortcut.code, CGEventFlags(rawValue: shortcut.flags)) }
        }
    }

    private static func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private static func media(_ code: Int) {
        for state in [0xA00, 0xB00] {
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state)),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                subtype: 8, data1: (code << 16) | state, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private static func click(_ button: CGMouseButton, _ down: CGEventType, _ up: CGEventType) {
        guard let point = CGEvent(source: nil)?.location else { return }
        for type in [down, up] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                    mouseButton: button)?.post(tap: .cghidEventTap)
        }
    }

    static func scroll(_ amount: Int, horizontal: Bool, pixels: Bool, flags: CGEventFlags) {
        let value = Int32(clamping: amount)
        let event = CGEvent(scrollWheelEvent2Source: nil, units: pixels ? .pixel : .line, wheelCount: 2,
                            wheel1: horizontal ? 0 : value, wheel2: horizontal ? value : 0, wheel3: 0)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }
}

/// A single finite pixel tail per wheel. Direction changes discard the previous tail.
final class TBSmoothing: @unchecked Sendable {
    private var timer: Timer?
    private var pending = 0
    private var flags: CGEventFlags = []
    func add(_ amount: Int, horizontal: Bool, flags: CGEventFlags) {
        if self.flags != flags || pending * amount < 0 { stop() }
        self.flags = flags
        pending += amount
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let delta = (self.pending > 0 ? 1 : -1) * max(1, abs(self.pending) / 4)
            self.pending -= delta
            TBOutput.scroll(delta, horizontal: horizontal, pixels: true, flags: self.flags)
            if self.pending == 0 { self.stop() }
        }
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        pending = 0
    }
}
