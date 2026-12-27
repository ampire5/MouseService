import Foundation
import MouseContract
import PointerCore

extension DeviceIdentity {
    var isTB900: Bool { category == .mouse && vendorID == 0x047d && productID == 0x823c }
}

enum TBButton: String, Codable, CaseIterable, Sendable {
    case upperLeft, upperRight, lowerLeft, lowerRight, small1, small2, small3, small4
    var title: String {
        switch self {
        case .upperLeft: "Upper left"
        case .upperRight: "Upper right"
        case .lowerLeft: "Lower left"
        case .lowerRight: "Lower right"
        case .small1: "Top row · 1"
        case .small2: "Top row · 2"
        case .small3: "Top row · 3"
        case .small4: "Top row · 4"
        }
    }
    var standard: TBAction {
        switch self {
        case .upperLeft: .middle
        case .upperRight: .back
        case .lowerLeft: .primary
        case .lowerRight: .secondary
        case .small1: .forward
        case .small2: .play
        case .small3: .quieter
        case .small4: .louder
        }
    }
}

/// Plain names keep v1 settings readable. Each binding can also carry its own recorded key
/// or a named command from the application's pointing port.
struct TBAction: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    static let shortcut1 = Self(rawValue: "Shortcut 1")
    static let shortcut2 = Self(rawValue: "Shortcut 2")
    static let primary = Self(rawValue: "Left click")
    static let secondary = Self(rawValue: "Right click")
    static let middle = Self(rawValue: "Middle click")
    static let back = Self(rawValue: "Back")
    static let forward = Self(rawValue: "Forward")
    static let zoomIn = Self(rawValue: "Zoom in")
    static let zoomOut = Self(rawValue: "Zoom out")
    static let play = Self(rawValue: "Play / pause")
    static let quieter = Self(rawValue: "Volume down")
    static let louder = Self(rawValue: "Volume up")
    static let mute = Self(rawValue: "Mute")
    static let previous = Self(rawValue: "Left arrow")
    static let next = Self(rawValue: "Right arrow")
    static let up = Self(rawValue: "Up arrow")
    static let down = Self(rawValue: "Down arrow")
    static let frameBack = Self(rawValue: "Previous frame (,)")
    static let frameNext = Self(rawValue: "Next frame (.)")
    static let space = Self(rawValue: "Space")
    static let enter = Self(rawValue: "Return")
    static let escape = Self(rawValue: "Escape")
    static let overview = Self(rawValue: "Mission Control")
    static let expose = Self(rawValue: "App Exposé")
    static let copy = Self(rawValue: "Copy")
    static let paste = Self(rawValue: "Paste")
    static let undo = Self(rawValue: "Undo")
    static let redo = Self(rawValue: "Redo")
    static let none = Self(rawValue: "Disabled")
    static let allCases: [Self] = [
        .shortcut1, .shortcut2, .primary, .secondary, .middle, .back, .forward, .zoomIn, .zoomOut,
        .play, .quieter, .louder, .mute, .previous, .next, .up, .down, .frameBack, .frameNext,
        .space, .enter, .escape, .overview, .expose, .copy, .paste, .undo, .redo, .none
    ]
    static func key(_ shortcut: TBShortcut) -> Self {
        Self(rawValue: "key:\(shortcut.code):\(shortcut.flags):\(shortcut.title)")
    }
    var key: TBShortcut? {
        guard rawValue.hasPrefix("key:") else { return nil }
        let parts = rawValue.split(separator: ":", maxSplits: 3)
        guard parts.count == 4, let code = UInt16(parts[1]), let flags = UInt64(parts[2]),
              code < 128, flags & ~0x1e0000 == 0, parts[3].count < 100 else { return nil }
        return TBShortcut(code: code, flags: flags, title: String(parts[3]))
    }
    var motion: Bool { rawValue.hasPrefix("motion:") }
    var continuous: Bool { rawValue.hasPrefix("hold:") }
    var percentage: Bool { rawValue.hasPrefix("step:") }
    var command: String? {
        guard motion || continuous || percentage || rawValue.hasPrefix("app:") else { return nil }
        let name = rawValue.dropFirst(motion ? 7 : (continuous || percentage ? 5 : 4))
        guard !name.isEmpty, name.utf8.count <= 64,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return String(name)
    }
    var valid: Bool { Self.allCases.contains(self) || key != nil || command != nil }
}

struct TBWheel: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case native = "Native", steps = "Discrete", pixels = "Pixel scroll", horizontal = "Horizontal"
        case smooth = "Smooth", precision = "Precision · 1 line"
        case vertical = "Vertical", custom = "Actions", off = "Disabled"
    }
    var mode: Mode = .native
    var units = 1
    var amount = 1
    var reversed = false
    var positive: TBAction = .zoomIn
    var negative: TBAction = .zoomOut
    var holdsModifier: Bool?
    var valid: Bool { (1...16).contains(units) && (1...60).contains(amount) && positive.valid && negative.valid }
}

struct TBShortcut: Codable, Equatable, Sendable {
    var code: UInt16
    var flags: UInt64
    var title: String
}

struct TBProfile: Codable, Equatable, Sendable {
    var shortcuts: [TBAction: TBShortcut] = [:]
    var adaptive = false
    var sensitivity = 1.0
    var fine = 0.45
    var precisionStart: Bool?
    var maximum = 2.4
    var knee = 8.0
    var threshold = 6.0
    // Optional additions preserve v1 profiles and backups.
    var gestureGain: Double?
    var gestureSensitivity: Double {
        get { gestureGain ?? 4 }
        set { gestureGain = newValue }
    }
    // A missing mask means a legacy independent copy. An empty mask inherits everything.
    var overrides: Set<String>?
    var chords: [String: TBWheel]?
    var commands: [String: String]?
    var endpoint: String?
    var timedRing: Bool?
    var motionCalibration: PointingMotionCalibration?
    var accelerateTimedWheel: Bool?
    var modifier: TBButton? = .upperRight
    var buttons: [TBButton: TBAction] = [:]
    var longPress: [TBButton: TBAction] = [:]
    var ring = TBWheel()
    var left = TBWheel()
    var right = TBWheel()
    var held = TBWheel(mode: .custom)
    func action(_ button: TBButton) -> TBAction { buttons[button] ?? button.standard }
    static func chord(_ button: TBButton, _ wheel: String) -> String { button.rawValue + "." + wheel }
    func hasChord(_ button: TBButton) -> Bool {
        chords?.keys.contains { $0.hasPrefix(button.rawValue + ".") } == true
    }
    var passesPrimary: Bool {
        action(.lowerLeft) == .primary && longPress[.lowerLeft] == nil && modifier != .lowerLeft
    }
    var usesMotion: Bool { buttons.values.contains(where: \.motion) || longPress.values.contains(where: \.motion) }

    func resolving(over base: Self) -> Self {
        guard let overrides else { return self }
        var p = self
        if !overrides.contains("ball") {
            p.adaptive = base.adaptive
            p.fine = base.fine
            p.precisionStart = base.precisionStart
            p.sensitivity = base.sensitivity
            p.maximum = base.maximum
            p.knee = base.knee
        }
        if !overrides.contains("gesture") {
            p.modifier = base.modifier
            p.gestureGain = base.gestureGain
            p.threshold = base.threshold
        }
        if !overrides.contains("ring") { p.ring = base.ring }
        if !overrides.contains("motionCalibration") { p.motionCalibration = base.motionCalibration }
        if !overrides.contains("timelineWheel") { p.accelerateTimedWheel = base.accelerateTimedWheel }
        if !overrides.contains("left") { p.left = base.left }
        if !overrides.contains("right") { p.right = base.right }
        if !overrides.contains("held") { p.held = base.held }
        for button in TBButton.allCases {
            if !overrides.contains(button.rawValue) { p.buttons[button] = base.buttons[button] }
            if !overrides.contains("hold." + button.rawValue) { p.longPress[button] = base.longPress[button] }
        }
        for action in [TBAction.shortcut1, .shortcut2] where !overrides.contains(action.rawValue) {
            p.shortcuts[action] = base.shortcuts[action]
        }
        var merged = base.chords ?? [:]
        for name in overrides where name.hasPrefix("chord.") {
            let key = String(name.dropFirst(6))
            merged[key] = chords?[key]
        }
        p.chords = merged.isEmpty ? nil : merged
        return p
    }
    var valid: Bool {
        (0.1...4).contains(sensitivity) && (0.1...1).contains(fine) && (1...5).contains(maximum)
        && (1...30).contains(knee) && (1...30).contains(threshold) && (0.5...12).contains(gestureSensitivity)
        && shortcuts.values.allSatisfy { $0.code < 128 && $0.title.count < 100 && $0.flags & ~0x1e0000 == 0 }
        && buttons.values.allSatisfy(\.valid) && longPress.values.allSatisfy(\.valid)
        && (chords ?? [:]).values.allSatisfy(\.valid)
        && (commands ?? [:]).allSatisfy { TBAction(rawValue: $0.key).command != nil && $0.value.count <= 100 }
        && [ring, left, right, held].allSatisfy(\.valid)
        && (motionCalibration?.isValid ?? true)
    }
}

struct TBSettings: Codable, Equatable, Sendable {
    static let key = "tb900-v1"
    var enabled = false
    static let smoothGlide = TBProfile(adaptive: true, fine: 0.2, precisionStart: true, maximum: 3.2, knee: 3.8)
    var base = Self.smoothGlide
    var presets: [String: TBProfile]?
    var apps: [String: TBProfile] = [:]

    func profile(_ app: String?) -> TBProfile {
        guard let app, let local = apps[app] else { return base }
        return local.resolving(over: base)
    }

    mutating func add(_ app: String) {
        guard apps[app] == nil else { return }
        apps[app] = TBProfile(overrides: [])
    }

    var encoded: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
    static func decode(_ string: String?) -> Self? {
        guard let string, let value = try? JSONDecoder().decode(Self.self, from: Data(string.utf8)),
              value.base.valid,
              value.apps.values.allSatisfy(\.valid), (value.presets ?? [:]).values.allSatisfy(\.valid) else { return nil }
        return value
    }
}

struct TBAccumulator {
    private var pending = 0
    private var last: TimeInterval?

    mutating func feed(_ direction: Int, units: Int, at time: TimeInterval? = nil) -> Bool {
        if let time, time > 0 {
            if let last {
                guard time > last else { return false }
                if time - last >= 1 { pending = 0 }
            }
            last = time
        }
        if pending * direction < 0 { pending = 0 }
        pending += direction
        guard abs(pending) >= units else { return false }
        pending = 0
        return true
    }
}

struct TBRate {
    private var start: UInt64?
    private var last: UInt64 = 0
    private var intervals = 0
    mutating func sample(ns: UInt64) -> Int? {
        defer { last = ns }
        // Don't average across stops. One second captured all four plateaus in docs/tb900.md.
        guard let start, ns >= last, ns - last < 50_000_000 else {
            start = ns
            intervals = 0
            return nil
        }
        intervals += 1
        guard ns - start >= 1_000_000_000 else { return nil }
        let rate = Int((Double(intervals) * 1e9 / Double(ns - start)).rounded())
        self.start = ns
        intervals = 0
        return rate
    }
}

@MainActor @Observable final class TBStatus {
    var message = "Enable controls to measure the report rate."
    var rate: Int?
    nonisolated let calibration = TBMotionMeter()
    var lastInput = ""
}

extension TBProfile {
    static var fields: Set<String> {
        var fields: Set<String> = ["ball", "gesture", "ring", "left", "right", "held", "motionCalibration", "timelineWheel",
                                   TBAction.shortcut1.rawValue, TBAction.shortcut2.rawValue]
        for b in TBButton.allCases {
            fields.insert(b.rawValue)
            fields.insert("hold." + b.rawValue)
            for wheel in ["ring", "left", "right"] {
                fields.insert("chord." + chord(b, wheel))
            }
        }
        return fields
    }

    func changedFields(from old: Self) -> Set<String> {
        var changed = Set<String>()
        if adaptive != old.adaptive || precisionStart != old.precisionStart || fine != old.fine || sensitivity != old.sensitivity ||
            knee != old.knee || maximum != old.maximum { changed.insert("ball") }
        if modifier != old.modifier || threshold != old.threshold || gestureGain != old.gestureGain {
            changed.insert("gesture")
        }
        if ring != old.ring { changed.insert("ring") }
        if motionCalibration != old.motionCalibration { changed.insert("motionCalibration") }
        if accelerateTimedWheel != old.accelerateTimedWheel || timedRing != old.timedRing { changed.insert("timelineWheel") }
        if left != old.left { changed.insert("left") }
        if right != old.right { changed.insert("right") }
        if held != old.held { changed.insert("held") }
        for b in TBButton.allCases {
            if buttons[b] != old.buttons[b] { changed.insert(b.rawValue) }
            if longPress[b] != old.longPress[b] { changed.insert("hold." + b.rawValue) }
        }
        for key in Set((chords ?? [:]).keys).union((old.chords ?? [:]).keys) where chords?[key] != old.chords?[key] {
            changed.insert("chord." + key)
        }
        for key in [TBAction.shortcut1, .shortcut2] where shortcuts[key] != old.shortcuts[key] {
            changed.insert(key.rawValue)
        }
        return changed
    }
}

extension TBSettings {
    mutating func edit(_ value: TBProfile, app: String?) {
        var next = value
        guard let app, let existing = apps[app] else {
            next.overrides = nil
            next.commands = nil
            next.endpoint = nil
            base = next
            return
        }
        let old = profile(app)
        next.overrides = (existing.overrides ?? TBProfile.fields).union(next.changedFields(from: old))
        next.commands = existing.commands
        next.endpoint = existing.endpoint
        apps[app] = next
    }

    mutating func pin(_ field: String, app: String, enabled: Bool) {
        guard apps[app] != nil else { return }
        var next = profile(app)
        var mask = next.overrides ?? TBProfile.fields
        if enabled { mask.insert(field) } else { mask.remove(field) }
        next.overrides = mask
        apps[app] = next
    }
}
