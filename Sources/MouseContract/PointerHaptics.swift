import Foundation

/// Semantic haptic patterns and their stable legacy wire numbers. Device drivers implement these patterns.
public struct PointerHapticPattern: Hashable, Sendable {
    public let rawValue: UInt8
    /// The pattern name, lower case: "sharp state change".
    public let name: String

    public static let sharpStateChange = PointerHapticPattern(0x00, "sharp state change")
    public static let dampStateChange = PointerHapticPattern(0x01, "damp state change")
    public static let sharpCollision = PointerHapticPattern(0x02, "sharp collision")
    public static let dampCollision = PointerHapticPattern(0x03, "damp collision")
    public static let subtleCollision = PointerHapticPattern(0x04, "subtle collision")
    public static let happyAlert = PointerHapticPattern(0x05, "happy alert")
    public static let angryAlert = PointerHapticPattern(0x06, "angry alert")
    public static let completed = PointerHapticPattern(0x07, "completed")
    public static let square = PointerHapticPattern(0x08, "square")
    public static let wave = PointerHapticPattern(0x09, "wave")
    public static let firework = PointerHapticPattern(0x0A, "firework")
    public static let mad = PointerHapticPattern(0x0B, "mad")
    public static let knock = PointerHapticPattern(0x0C, "knock")
    public static let jingle = PointerHapticPattern(0x0D, "jingle")
    public static let ringing = PointerHapticPattern(0x0E, "ringing")
    public static let whisperCollision = PointerHapticPattern(0x1B, "whisper collision")

    /// Every pattern, in number order.
    public static let all: [PointerHapticPattern] = [
        .sharpStateChange, .dampStateChange, .sharpCollision, .dampCollision, .subtleCollision, .happyAlert,
        .angryAlert, .completed, .square, .wave, .firework, .mad, .knock, .jingle, .ringing, .whisperCollision,
    ]

    private init(_ raw: UInt8, _ name: String) {
        rawValue = raw
        self.name = name
    }

    /// The pattern with this number; nil for a number the mouse doesn't know.
    public init?(_ raw: UInt8) {
        guard let p = Self.all.first(where: { $0.rawValue == raw }) else { return nil }
        self = p
    }

    /// The pattern with this name (any case, spaces, hyphens or underscores: "Whisper-Collision").
    public init?(named text: String) {
        let key = text.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        guard let p = Self.all.first(where: { $0.name == key }) else { return nil }
        self = p
    }
}

extension PointerHapticPattern {
    /// The name as config files spell it: hyphenated, "whisper-collision".
    public var configName: String {
        name.replacingOccurrences(of: " ", with: "-")
    }
}

/// A `haptic-*` config value: the pattern to play and whether it plays at the app's strong strength rather than the
/// mouse's normal one. Shared by the apps that read such values (Loupe, FrameScrub).
public struct PointerHapticChoice: Equatable, Sendable {
    public let pattern: PointerHapticPattern
    /// Played at the strong strength (the value ends in ` strong`).
    public let strong: Bool

    public init(pattern: PointerHapticPattern, strong: Bool = false) {
        self.pattern = pattern
        self.strong = strong
    }

    /// A config value: a name (any case, `-` `_` or space), the decimal or `0x` number of a known pattern, or `none`,
    /// optionally followed by ` strong` (any case, after spaces or tabs). `.some(nil)` is `none`; nil is anything that
    /// is not a pattern (`strong` alone, `none strong`, an unknown number, a signed number).
    public static func parse(_ text: String) -> PointerHapticChoice?? {
        let t = text.trimmingCharacters(in: .whitespaces)
        var strong = false
        var head = Substring(t)
        if let gap = t.lastIndex(where: { $0 == " " || $0 == "\t" }),
           t[t.index(after: gap)...].lowercased() == "strong" {
            strong = true
            head = t[..<gap]
        }
        let key = head.trimmingCharacters(in: .whitespaces).lowercased()
        if key == "none" { return strong ? nil : .some(nil) }
        let pattern: PointerHapticPattern?
        if let number = number(key) {
            pattern = UInt8(exactly: number).flatMap { PointerHapticPattern($0) }
        } else {
            pattern = PointerHapticPattern(named: key)
        }
        guard let pattern else { return nil }
        return .some(PointerHapticChoice(pattern: pattern, strong: strong))
    }

    /// The value as a config file spells it: the hyphenated lower-case name, with ` strong` when it plays strong, or
    /// `none` for nil.
    public static func text(_ choice: PointerHapticChoice?) -> String {
        guard let choice else { return "none" }
        return choice.pattern.configName + (choice.strong ? " strong" : "")
    }

    /// `[0-9]+` or `0x[0-9a-f]+` (lower case), nothing else: no sign, no separators.
    private static func number(_ key: String) -> Int? {
        if key.hasPrefix("0x") {
            let digits = key.dropFirst(2)
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit) else { return nil }
            return Int(digits, radix: 16)
        }
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(key)
    }
}
