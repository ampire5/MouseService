import MouseContract
import SettingsKit
import SwiftUI

/// Native buttons use the same outline for drawing and hit testing. Coordinates are
/// in a fixed 184 × 204 point artboard so the narrow rollers keep a usable width.
enum DiagramPart: Hashable, Sendable {
    case primary, secondary
    case ball
    case key(TBButton)
    case wheel(TBInput.Wheel)
    case back, forward, panel, shift, pointer, scroll, thumb
    case dial
    case dialKey(D100HButton)

    var title: String {
        switch self {
        case .primary: "Left click"
        case .secondary: "Right click"
        case .ball: "Trackball"
        case .key(let button): button.title
        case .wheel(let wheel): wheel.rawValue
        case .pointer: "Pointer"
        case .scroll: "Scroll wheel"
        case .back: "Back"
        case .forward: "Forward"
        case .panel: "Haptic panel"
        case .shift: "SmartShift"
        case .thumb: "Thumb wheel"
        case .dial: "Control dial"
        case .dialKey(let key):
            switch key {
            case .topLeft: "Top left"
            case .topMiddle: "Top middle"
            case .topRight: "Top right"
            case .sideUpperLeft: "Upper left"
            case .sideUpperRight: "Upper right"
            case .bottomLeft: "Lower left"
            case .bottomRight: "Lower right"
            }
        }
    }
}

struct DeviceDiagram: View {
    enum Kind { case trackball, master, mouse, dial }
    struct Region: Identifiable {
        let id: DiagramPart
        let path: Path
        var symbol: String?
        var number: Int?
        var ridges = false
        init(
            _ id: DiagramPart, _ path: Path, symbol: String? = nil, number: Int? = nil,
            ridges: Bool = false
        ) {
            self.id = id
            self.path = path
            self.symbol = symbol
            self.number = number
            self.ridges = ridges
        }
    }
    let kind: Kind
    let selected: Set<DiagramPart>
    var flash: DiagramPart?
    var detail: (DiagramPart) -> String = { _ in "" }
    let select: (DiagramPart) -> Void

    private static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat)
        -> Path
    {
        Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
    }
    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    static func layout(_ kind: Kind) -> (body: Path, regions: [Region]) {
        switch kind {
        case .trackball:
            let body = box(16, 3, 152, 198, 30)
            var parts: [Region] = []
            for (i, b) in [TBButton.small1, .small2, .small3, .small4].enumerated() {
                parts.append(Region(.key(b), box(31 + CGFloat(i) * 31, 10, 29, 23, 8), number: i + 1))
            }
            let top = Path { p in
                p.move(to: .init(x: 24, y: 49))
                p.addQuadCurve(to: .init(x: 36, y: 38), control: .init(x: 24, y: 38))
                p.addLine(to: .init(x: 90, y: 38))
                p.addLine(to: .init(x: 90, y: 56))
                p.addQuadCurve(to: .init(x: 33, y: 111), control: .init(x: 39, y: 61))
                p.addLine(to: .init(x: 24, y: 111))
                p.closeSubpath()
            }
            let flip = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 184, ty: 0)
            let bottom = top.applying(.init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 231))
            parts += [
                Region(.key(.upperLeft), top), Region(.key(.upperRight), top.applying(flip)),
                Region(.key(.lowerLeft), bottom), Region(.key(.lowerRight), bottom.applying(flip)),
                Region(.wheel(.left), box(2, 76, 21, 55, 8), ridges: true),
                Region(.wheel(.right), box(161, 76, 21, 55, 8), ridges: true),
                Region(.wheel(.ring), circle(92, 115.5, 56)),
                Region(.ball, circle(92, 115.5, 36)),
            ]
            return (body, parts)
        case .master:
            let body = Path { p in
                p.move(to: .init(x: 44, y: 31))
                p.addCurve(
                    to: .init(x: 163, y: 29), control1: .init(x: 47, y: -2), control2: .init(x: 154, y: -5))
                p.addCurve(
                    to: .init(x: 154, y: 176), control1: .init(x: 178, y: 90), control2: .init(x: 176, y: 150)
                )
                p.addCurve(
                    to: .init(x: 61, y: 186), control1: .init(x: 137, y: 204), control2: .init(x: 88, y: 207))
                p.addCurve(
                    to: .init(x: 7, y: 146), control1: .init(x: 39, y: 171), control2: .init(x: 6, y: 176))
                p.addCurve(
                    to: .init(x: 44, y: 31), control1: .init(x: 7, y: 116), control2: .init(x: 35, y: 111))
                p.closeSubpath()
            }
            let panel = Path { p in
                p.move(to: .init(x: 14, y: 146))
                p.addQuadCurve(to: .init(x: 65, y: 109), control: .init(x: 15, y: 116))
                p.addLine(to: .init(x: 69, y: 178))
                p.addQuadCurve(to: .init(x: 14, y: 146), control: .init(x: 13, y: 161))
                p.closeSubpath()
            }
            return (
                body,
                [
                    Region(.primary, box(62, 17, 29, 23, 8)),
                    Region(.secondary, box(128, 20, 30, 49, 10)),
                    Region(.scroll, box(97, 16, 25, 48, 11), ridges: true),
                    Region(.shift, box(96, 70, 27, 22, 9), symbol: "arrow.triangle.2.circlepath"),
                    Region(.thumb, box(42, 43, 43, 20, 8), ridges: true),
                    Region(.back, box(29, 79, 23, 32, 9), symbol: "chevron.left"),
                    Region(.forward, box(55, 68, 23, 34, 9), symbol: "chevron.right"),
                    Region(.panel, panel, symbol: "waveform"),
                ]
            )
        case .mouse:
            return (
                box(33, 5, 118, 194, 57),
                [
                    Region(.pointer, box(40, 84, 104, 107, 47), symbol: "cursorarrow"),
                    Region(.scroll, box(78, 22, 28, 52, 13), ridges: true),
                ]
            )
        case .dial:
            return (
                box(4, 13, 176, 178, 19),
                [
                    Region(.dialKey(.topLeft), box(14, 24, 48, 32, 8), number: 1),
                    Region(.dialKey(.topMiddle), box(68, 24, 48, 32, 8), number: 2),
                    Region(.dialKey(.topRight), box(122, 24, 48, 32, 8), number: 3),
                    Region(.dialKey(.sideUpperLeft), box(13, 68, 28, 47, 9), number: 4),
                    Region(.dialKey(.sideUpperRight), box(143, 68, 28, 47, 9), number: 5),
                    Region(.dialKey(.bottomLeft), box(13, 126, 28, 47, 9), number: 6),
                    Region(.dialKey(.bottomRight), box(143, 126, 28, 47, 9), number: 7),
                    Region(.dial, circle(92, 120, 47), symbol: "arrow.triangle.2.circlepath"),
                ]
            )
        }
    }

    var body: some View {
        let layout = Self.layout(kind)
        ZStack(alignment: .topLeading) {
            layout.body.fill(.primary.opacity(0.045))
            layout.body.stroke(.secondary.opacity(0.8), lineWidth: 1.4)
            if kind == .master || kind == .mouse {
                let x: CGFloat = kind == .master ? 109 : 92
                Path { p in
                    p.move(to: .init(x: x, y: 6))
                    p.addLine(to: .init(x: x, y: 17))
                    p.move(to: .init(x: kind == .master ? 82 : 36, y: 79))
                    p.addLine(to: .init(x: kind == .master ? 168 : 148, y: 79))
                }.stroke(.secondary.opacity(0.45), lineWidth: 1)
            }
            ForEach(layout.regions) { part in
                DiagramButton(part: part, active: selected.contains(part.id), flashing: flash == part.id, hint: detail(part.id)) {
                    select(part.id)
                }
            }
        }.frame(width: 184, height: 204)
    }
}

private struct DiagramButton: View {
    let part: DeviceDiagram.Region
    let active: Bool
    let flashing: Bool
    let hint: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let rect = part.path.boundingRect
        let path = part.path.offsetBy(dx: -rect.minX, dy: -rect.minY)
        let tint: Color = flashing ? .orange : active || hover ? .accentColor : .primary
        Button(action: action) {
            ZStack {
                path.fill(Color(nsColor: .controlBackgroundColor))
                path.fill(tint.opacity(active ? 0.26 : hover ? 0.14 : 0.055))
                if part.id == .ball {
                    path.fill(
                        RadialGradient(
                            colors: [.white.opacity(0.34), .clear, .black.opacity(0.16)],
                            center: .init(x: 0.32, y: 0.24), startRadius: 0, endRadius: 60))
                }
                if part.ridges {
                    let horizontal = rect.width > rect.height
                    Path { p in
                        for offset in stride(from: CGFloat(6), through: max(rect.width, rect.height) - 6, by: 4) {
                            p.move(to: horizontal ? .init(x: offset, y: 4) : .init(x: 4, y: offset))
                            p.addLine(
                                to: horizontal
                                    ? .init(x: offset, y: rect.height - 4) : .init(x: rect.width - 4, y: offset))
                        }
                    }.stroke(tint.opacity(0.4), lineWidth: 1)
                }
                if part.id == .wheel(.ring) || part.id == .dial {
                    Circle().inset(by: 6).stroke(
                        tint.opacity(0.42), style: StrokeStyle(lineWidth: 5, dash: [1.4, 4.64]))
                }
                path.stroke(tint.opacity(active || hover ? 1 : 0.48), lineWidth: active ? 2 : 1)
                if case .key(let b) = part.id, part.number == nil {
                    let left = b == .upperLeft || b == .lowerLeft
                    let upper = b == .upperLeft || b == .upperRight
                    Circle().fill(tint.opacity(active || hover ? 1 : 0.46)).frame(width: 6, height: 6)
                        .position(x: left ? 16 : rect.width - 16, y: upper ? 16 : rect.height - 16)
                }
                if let number = part.number { Text(String(number)).font(.caption.bold()) }
                if let symbol = part.symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                }
            }
            .frame(width: rect.width, height: rect.height).contentShape(path)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(part.id.title)
        .accessibilityValue(hint)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(hint.isEmpty ? part.id.title : part.id.title + " · " + hint)
        .onHover { hover = $0 }
        .position(x: rect.midX, y: rect.midY)
    }
}

struct MasterDiagram: View {
    @Environment(SettingsModel.self) private var model
    @State private var part = DiagramPart.back
    private func value(_ key: String) -> Binding<String> {
        Binding(get: { model.value(key) }, set: { model.set(key, $0) })
    }
    private func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { model.value(key) == "yes" }, set: { model.set(key, $0 ? "yes" : "no") })
    }
    var body: some View {
        HStack(spacing: 16) {
            LiveDiagram(device: .master, receive: { part = $0.part }) { flash in
                DeviceDiagram(kind: .master, selected: [part], flash: flash) { part = $0 }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(part.title).font(.headline)
                switch part {
                case .primary, .secondary:
                    Text("Standard mouse click. The app under the pointer handles this button.").foregroundStyle(.secondary)
                case .back, .forward:
                    let key = part == .back ? "back" : "forward"
                    Toggle(
                        "Use for gestures",
                        isOn: Binding(
                            get: {
                                model.value(ServiceSettings.dragKey) == "yes"
                                    && model.value(ServiceSettings.dragButtonKey) == key
                            },
                            set: { on in
                                if on { model.set(ServiceSettings.dragButtonKey, key) }
                                model.set(ServiceSettings.dragKey, on ? "yes" : "no")
                            }))
                    Toggle("Page swipes", isOn: toggle(ServiceSettings.pageSwipesKey))
                    Text("Page swipes apply to both side buttons. Connected apps can handle clicks.")
                        .foregroundStyle(.secondary)
                case .scroll, .shift:
                    Picker("Default mode", selection: value(ServiceSettings.wheelModeKey)) {
                        Text("Ratchet").tag("ratchet")
                        Text("Free spin").tag("free-spin")
                    }.pickerStyle(.segmented).labelsHidden()
                    Text("SmartShift switches the default wheel mode. Apps can override it.").foregroundStyle(
                        .secondary)
                case .panel:
                    strength("Panel force", key: ServiceSettings.panelForceKey)
                    strength("Haptics", key: ServiceSettings.hapticStrengthKey)
                case .thumb:
                    Text("Horizontal scrolling. Connected apps assign their own thumb wheel actions.")
                        .foregroundStyle(.secondary)
                default: EmptyView()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(14)
    }

    private func strength(_ title: String, key: String) -> some View {
        Picker(title, selection: value(key)) {
            Text("Keep").tag("keep")
            if key == ServiceSettings.panelForceKey { Text("Default").tag("default") }
            let current = model.value(key)
            if let n = Int(current), n % 5 != 0 { Text(current).tag(current) }
            ForEach(Array(stride(from: 0, through: 100, by: 5)), id: \.self) { n in
                Text(String(n)).tag(String(n))
            }
        }
    }
}

struct DialDiagram: View {
    @State private var part = DiagramPart.dial
    var body: some View {
        HStack(spacing: 16) {
            DeviceDiagram(kind: .dial, selected: [part]) { part = $0 }
            VStack(alignment: .leading, spacing: 10) {
                Text(part.title).font(.headline)
                if part == .dial {
                    Label("Turn or press and turn", systemImage: "dial.medium")
                } else {
                    Label("Press and release", systemImage: "hand.tap")
                }
                Text("The connected app assigns actions to these controls while it owns the dial.")
                    .foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(14)
    }
}
