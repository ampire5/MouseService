import AppKit
import SwiftUI
import LogiHIDPP
import os

enum DiagramDevice: Sendable { case trackball, master }

struct DiagramHit: Sendable, Equatable {
    let part: DiagramPart
    var held: TBButton?
}

struct DiagramScope: Sendable {
    var device: DiagramDevice?
    var overDrawing = false
    var overTestPad = false
    var masterIDs: Set<UInt64> = []
}

/// Page hosts stay mounted while hidden. Only the visible diagram of the key
/// window owns a session. Never observe keys from a general keyboard.
@MainActor final class DiagramInput {
    static let shared = DiagramInput()
    nonisolated static let scope = OSAllocatedUnfairLock(initialState: DiagramScope())
    private(set) weak var owner: DiagramAnchor?
    var changed: ((DiagramDevice?) -> Void)?

    func activate(_ view: DiagramAnchor) {
        guard view !== owner else { return }
        owner = view
        Self.scope.withLock { $0 = DiagramScope(device: view.device) }
        changed?(view.device)
    }

    func end(_ view: DiagramAnchor) {
        guard owner === view else { return }
        owner = nil
        Self.scope.withLock { $0 = DiagramScope() }
        changed?(nil)
    }

    func receive(_ hit: DiagramHit, device: DiagramDevice) {
        guard let owner, owner.device == device, owner.eligible else { return }
        owner.handler?(hit)
    }

    static func masterPart(_ cid: CID) -> DiagramPart? {
        switch cid {
        case .back: .back
        case .forward: .forward
        case .middle: .scroll
        case .gesture, .hapticPanel: .panel
        case .smartShift: .shift
        default: nil
        }
    }
}

final class DiagramAnchor: NSView {
    var device = DiagramDevice.trackball
    var handler: ((DiagramHit) -> Void)?
    var enabled = false
    var eligible: Bool {
        enabled && !isHiddenOrHasHiddenAncestor && window?.isKeyWindow == true &&
        window?.isVisible == true && window?.attachedSheet == nil && NSApp.isActive
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            for note in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                         NSWindow.didEndSheetNotification, NSWindow.willBeginSheetNotification] {
                center.addObserver(self, selector: #selector(notification(_:)), name: note, object: window)
            }
            for note in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                center.addObserver(self, selector: #selector(notification(_:)), name: note, object: NSApp)
            }
        }
        sync()
    }
    override func viewDidHide() { super.viewDidHide(); DiagramInput.shared.end(self) }
    override func viewDidUnhide() { super.viewDidUnhide(); sync() }
    @objc private func notification(_ note: Notification) { sync() }
    func sync() {
        if eligible { DiagramInput.shared.activate(self) }
        else { DiagramInput.shared.end(self) }
    }
}

private struct DiagramListener: NSViewRepresentable {
    let device: DiagramDevice
    let enabled: Bool
    let receive: (DiagramHit) -> Void
    func makeNSView(context: Context) -> DiagramAnchor { DiagramAnchor() }
    func updateNSView(_ view: DiagramAnchor, context: Context) {
        view.device = device
        view.enabled = enabled
        view.handler = receive
        view.sync()
    }
    static func dismantleNSView(_ view: DiagramAnchor, coordinator: ()) {
        view.enabled = false
        view.sync()
    }
}

struct LiveDiagram<Content: View>: View {
    let device: DiagramDevice
    var enabled = true
    let receive: (DiagramHit) -> Void
    @ViewBuilder var content: (DiagramPart?) -> Content
    @State private var follows = true
    @State private var visible = false
    @State private var flash: DiagramPart?
    @State private var pulse = 0
    var body: some View {
        VStack(spacing: 7) {
            content(flash)
                .onScrollVisibilityChange(threshold: 0.15) { visible = $0 }
                .onHover { over in
                    DiagramInput.scope.withLock { if $0.device == device { $0.overDrawing = over } }
                }
            if enabled {
                Toggle("Follow controls", isOn: $follows).controlSize(.small)
                if follows {
                    Label("Test click here", systemImage: "cursorarrow.click")
                        .font(.caption).padding(.vertical, 5).frame(width: 150)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .help("Click here to identify the primary button. Turn wheels over the outline to avoid scrolling.")
                        .onHover { over in
                            DiagramInput.scope.withLock { if $0.device == device { $0.overTestPad = over } }
                        }
                }
            }
        }
        .background(DiagramListener(device: device, enabled: enabled && follows && visible) { hit in
            receive(hit)
            flash = hit.part
            pulse &+= 1
        })
        .task(id: pulse) {
            guard flash != nil else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            flash = nil
        }
    }
}
