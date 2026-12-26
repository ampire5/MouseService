/// Logical controls used by application bindings. Their legacy transport codes belong to the shared adapter.
public enum PointerControl: UInt16, CaseIterable, Sendable {
    case back = 0x53
    case forward = 0x56
    case panel = 0x01A0
    case gesture = 0x00C3
    case shift = 0x00C4

    public var isSystemSideButton: Bool { self == .back || self == .forward }
    public static let sideButtons: Set<Self> = [.back, .forward]
}
