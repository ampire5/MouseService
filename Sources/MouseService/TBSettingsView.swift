import UniformTypeIdentifiers
import AppKit
import SwiftUI
import SettingsKit
import MouseContract

struct TBSettingsView: View {
    let store: ServiceSettings
    @State private var settings: TBSettings
    @State private var calibrating = false
    @State private var section = Tab.ball
    @State private var application: String?
    @State private var wheel = TBInput.Wheel.ring
    @State private var selectedButton = TBButton.upperRight
    @State private var chordButton = TBButton.small4
    @State private var chordWheel = TBInput.Wheel.ring
    private enum Tab: String, CaseIterable { case ball = "Ball", buttons = "Buttons", wheels = "Wheels", combos = "Combinations" }

    init(store: ServiceSettings) {
        self.store = store
        _settings = State(initialValue: store.trackball)
    }

    private var profile: Binding<TBProfile> {
        Binding(get: { settings.profile(application) }, set: { settings.edit($0, app: application) })
    }

    private var inheritance: TBInheritance {
        TBInheritance(app: application, settings: $settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Enable TB900 controls", isOn: $settings.enabled).toggleStyle(.switch)
                .font(.headline)
            if settings.enabled {
                TBReadout(status: store.tbStatus)
            } else {
                Text("Uses the 2.4 GHz receiver’s factory button assignments. MouseService handles shortcuts and media keys from this receiver.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Picker("Profile", selection: $application) {
                    Text("All applications").tag(nil as String?)
                    ForEach(settings.apps.keys.sorted(), id: \.self) { key in
                        Text(key).tag(Optional(key))
                    }
                }
                Button("Add App…", action: chooseApplication)
            }
            if let application {
                HStack {
                    Text("Linked controls follow All applications. Use ↶ to restore the link.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove profile") {
                        self.application = nil
                        settings.apps.removeValue(forKey: application)
                    }
                }
            }
            TBPresets(settings: $settings, profile: profile)
            Picker("Controls", selection: $section) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 18) {
                LiveDiagram(device: .trackball, enabled: settings.enabled && !calibrating, receive: { hit in
                    if let held = hit.held, case .wheel(let control) = hit.part {
                        if held == profile.wrappedValue.modifier && control == .ring &&
                            profile.wrappedValue.chords?[TBProfile.chord(held, control.id)] == nil {
                            section = .wheels
                            wheel = .held
                        } else {
                            section = .combos
                            chordButton = held
                            chordWheel = control
                        }
                    } else {
                        if section == .combos { section = .buttons }
                        pick(hit.part)
                    }
                }) { flash in
                    DeviceDiagram(kind: .trackball, selected: highlights, flash: flash, detail: hint, select: pick)
                }
                inspector.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            switch section {
            case .ball:
                LazyVStack(alignment: .leading, spacing: 14) {
                    TBBallView(profile: profile, inheritance: inheritance)
                }
            case .buttons: TBButtonsView(profile: profile, inheritance: inheritance)
            case .wheels:
                Picker("Control", selection: $wheel) {
                    ForEach([TBInput.Wheel.ring, .held, .left, .right], id: \.self) { Text($0.rawValue) }
                }
                inheritance.control(wheel.id)
                TBWheelView(modeInDiagram: true, rule: wheelBinding, wheel: wheel, commands: profile.wrappedValue.commands ?? [:])
                if wheel == .ring && profile.wrappedValue.ring.mode == .native {
                    Toggle("Timeline step metadata", isOn: Binding(get: { profile.wrappedValue.timedRing == true },
                        set: { enabled in
                            profile.wrappedValue.timedRing = enabled
                            if enabled && profile.wrappedValue.accelerateTimedWheel == nil {
                                profile.wrappedValue.accelerateTimedWheel = true
                            }
                        }))
                    if profile.wrappedValue.timedRing == true {
                        inheritance.control("timelineWheel")
                        Toggle("Accelerate timeline steps", isOn: Binding(get: { profile.wrappedValue.accelerateTimedWheel ?? true },
                            set: { profile.wrappedValue.accelerateTimedWheel = $0 }))
                    }
                }
            case .combos:
                combinations
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .onChange(of: settings) { _, value in
            if store.trackball != value { try? store.setValue(value.encoded, forKey: TBSettings.key) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsStoreDidChange)) { notification in
            guard notification.object as AnyObject? === store, settings != store.trackball else { return }
            settings = store.trackball
            if let application, settings.apps[application] == nil { self.application = nil }
        }
    }

    private var highlights: Set<DiagramPart> {
        switch section {
        case .ball: [.ball]
        case .buttons: [.key(selectedButton)]
        case .wheels:
            if wheel == .held, let modifier = profile.wrappedValue.modifier {
                [.wheel(.ring), .key(modifier)]
            } else { [.wheel(wheel == .held ? .ring : wheel)] }
        case .combos: [.key(chordButton), .wheel(chordWheel)]
        }
    }

    private func pick(_ part: DiagramPart) {
        switch part {
        case .ball: section = .ball
        case .key(let key):
            if section == .combos { chordButton = key }
            else { selectedButton = key; section = .buttons }
        case .wheel(let control):
            if section == .combos { chordWheel = control }
            else { wheel = control; section = .wheels }
        default: break
        }
    }

    private func hint(_ part: DiagramPart) -> String {
        let local = profile.wrappedValue
        switch part {
        case .key(let b):
            let a = local.action(b)
            return local.commands?[a.rawValue] ?? a.key?.title ?? a.rawValue
        case .wheel(.left): return local.left.mode.rawValue
        case .wheel(.right): return local.right.mode.rawValue
        case .wheel: return local.ring.mode.rawValue
        default: return local.adaptive ? "Adaptive" : "System acceleration"
        }
    }

    private var inspector: some View {
        let local = profile.wrappedValue
        return VStack(alignment: .leading, spacing: 9) {
            switch section {
            case .ball:
                Text("Trackball").font(.headline)
                Text("Select a button or wheel on the outline to edit its assignment.")
                    .foregroundStyle(.secondary)
                if let modifier = local.modifier {
                    Label(modifier.title + " · Gestures", systemImage: "hand.draw")
                }
                if application == nil && settings.enabled && settings.base.adaptive {
                    Button("Calibrate ball…", systemImage: "scope") { calibrating = true }
                        .sheet(isPresented: $calibrating) {
                            TBCalibrationView(settings: $settings, meter: store.tbStatus.calibration)
                        }
                }
            case .buttons:
                Text(selectedButton.title + (local.modifier == selectedButton ? " · Gestures" : "")).font(.headline)
                ForEach([false, true], id: \.self) { hold in
                    HStack {
                        inheritance.control((hold ? "hold." : "") + selectedButton.rawValue, compact: true)
                        Text(hold ? "Hold" : "Press").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        TBActionPicker(selection: profile.actionBinding(selectedButton, hold: hold), commands: local.commands ?? [:], allowsContinuous: !hold && local.modifier != selectedButton)
                            .accessibilityLabel(hold ? "Hold assignment" : "Press assignment")
                    }
                }
                Button("Combine with wheel…") {
                    chordButton = selectedButton
                    section = .combos
                }
            case .wheels:
                Text(wheel.rawValue).font(.headline)
                TBModePicker(rule: wheelBinding)
                Button("Combine with button…") {
                    chordWheel = wheel == .held ? .ring : wheel
                    section = .combos
                }
            case .combos:
                Text(chordButton.title + " + " + chordWheel.rawValue).font(.headline)
                Text("Choose a button and a wheel on the outline.").foregroundStyle(.secondary)
                if let mode = local.chords?[TBProfile.chord(chordButton, chordWheel.id)]?.mode {
                    Text(mode.rawValue).foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    @ViewBuilder private var combinations: some View {
        Picker("Hold", selection: $chordButton) {
            ForEach(TBButton.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("Turn", selection: $chordWheel) {
            ForEach([TBInput.Wheel.ring, .left, .right], id: \.self) { Text($0.rawValue).tag($0) }
        }
        let name = TBProfile.chord(chordButton, chordWheel.id)
        let local = profile.wrappedValue
        let combo = Binding<TBWheel?>(get: { profile.wrappedValue.chords?[name] }, set: { rule in
            var value = profile.wrappedValue
            var bindings = value.chords ?? [:]
            bindings[name] = rule
            value.chords = bindings.isEmpty ? nil : bindings
            profile.wrappedValue = value
        })
        HStack {
            Toggle("Use a separate wheel action", isOn: Binding(get: { combo.wrappedValue != nil },
                set: { combo.wrappedValue = $0 ? TBWheel(mode: .custom) : nil }))
            inheritance.control("chord." + name)
        }
        if let binding = Binding(combo) {
            Text(chordButton == .lowerLeft && local.passesPrimary ? "Left click and dragging stay active while the wheel uses this assignment." : "Turning this wheel suppresses the button’s click and hold. A button used for combinations cannot start a native drag.")
                .font(.callout).foregroundStyle(.secondary)
            TBWheelView(rule: binding, wheel: chordWheel, commands: local.commands ?? [:])
        } else if chordButton == local.modifier && chordWheel == .ring {
            Text("Uses Modified ring from Wheels.").foregroundStyle(.secondary)
        }
        Divider()
        ForEach((local.chords ?? [:]).keys.sorted(), id: \.self) { key in
            if let button = TBButton.allCases.first(where: { key.hasPrefix($0.rawValue + ".") }),
               let control = [TBInput.Wheel.ring, .left, .right].first(where: { key.hasSuffix("." + $0.id) }) {
                Button(button.title + " + " + control.rawValue) { chordButton = button; chordWheel = control }
                    .buttonStyle(.link)
            }
        }
    }

    private var wheelBinding: Binding<TBWheel> {
        switch wheel {
        case .ring: profile.ring
        case .held: profile.held
        case .left: profile.left
        case .right: profile.right
        }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { result in
            guard result == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            settings.add(id)
            application = id
            section = .ball
        }
    }
}

private struct TBPresets: View {
    @Binding var settings: TBSettings
    @Binding var profile: TBProfile
    @State private var name = ""
    @State private var saving = false
    @State private var previous: TBProfile?

    var body: some View {
        HStack {
            Menu("Presets") {
                Button("Built-in defaults · Smooth glide") { load(TBSettings.smoothGlide) }
                Button("System acceleration") { load(TBProfile()) }
                Button("Adaptive defaults") { load(TBProfile(adaptive: true)) }
                if let previous { Button("Undo last load") { load(previous) } }
                Divider()
                ForEach((settings.presets ?? [:]).keys.sorted(), id: \.self) { key in
                    Button(key) { if let saved = settings.presets?[key] { load(saved) } }
                }
                if let presets = settings.presets, !presets.isEmpty {
                    Menu("Delete preset") {
                        ForEach(presets.keys.sorted(), id: \.self) { key in
                            Button(key, role: .destructive) { settings.presets?[key] = nil }
                        }
                    }
                }
            }
            Button("Save As…") { name = ""; saving = true }
        }
        .onAppear {
            if settings.presets == nil { settings.presets = ["Starting settings": settings.base] }
        }
        .alert("Save controls as a preset", isPresented: $saving) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { settings.presets?[trimmed] = profile }
                .disabled(trimmed.isEmpty || settings.presets?[trimmed] != nil)
        } message: { Text("Choose a unique name. The preset includes the ball, gestures, buttons and wheels.") }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func load(_ value: TBProfile) {
        previous = profile
        profile = value
    }
}

private struct TBReadout: View {
    let status: TBStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(status.message).foregroundStyle(.secondary)
            HStack {
                if let rate = status.rate {
                    Label("Last movement · \(rate) Hz", systemImage: "waveform.path.ecg")
                        .foregroundStyle(rate < 900 ? Color.orange : .green).monospacedDigit()
                } else { Text("Move the ball continuously for a second to measure Hz.") }
                Spacer()
                Text(status.lastInput).foregroundStyle(.secondary)
            }
            if let rate = status.rate, rate < 900 {
                Text("Below 1000 Hz. Press the hardware Hz button once, then move again to check.")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }
}

private struct TBInheritance {
    let app: String?
    @Binding var settings: TBSettings

    @ViewBuilder func control(_ field: String, compact: Bool = false) -> some View {
        if let app {
            let pinned = settings.apps[app]?.overrides?.contains(field) ?? true
            Button { settings.pin(field, app: app, enabled: !pinned) } label: {
                HStack {
                    Image(systemName: pinned ? "arrow.uturn.backward.circle" : "link")
                    if !compact { Text(pinned ? "Use global settings" : "Inherited · customize") }
                }
            }
            .buttonStyle(.borderless)
            .help(pinned ? "Restore inheritance from All applications" : "Keep this value when global settings change")
            .accessibilityLabel(pinned ? "Use global settings" : "Customize for this app")
        }
    }
}

private struct TBBallView: View {
    @Binding var profile: TBProfile
    let inheritance: TBInheritance
    var body: some View {
        inheritance.control("ball")
        Toggle("Trackball Adaptive", isOn: $profile.adaptive)
        if profile.adaptive {
            slider("Sensitivity", $profile.sensitivity, 0.1...4, expandedCenter: true)
            Toggle("Precision start", isOn: Binding(get: { profile.precisionStart == true },
                set: { profile.precisionStart = $0 }))
            if profile.precisionStart == true {
                Text("Near-linear slow movement with the same fast glide. Use the steppers for 0.01 adjustments.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            slider("Fine control", $profile.fine, 0.1...1)
            slider("Maximum gain", $profile.maximum, 1...5)
            slider("Acceleration threshold", $profile.knee, 1...30)
            Text("Fine control sets slow movement gain. A higher threshold spreads acceleration over a wider speed range. Hardware DPI stays unchanged.")
                .foregroundStyle(.secondary)
        } else {
            Text("Uses Pointer & Scrolling. Enable Trackball Adaptive to override the pointer curve for this profile.")
                .foregroundStyle(.secondary)
        }
        Divider()
        inheritance.control("motionCalibration")
        Toggle("Customize timeline motion", isOn: Binding(get: { profile.motionCalibration != nil },
            set: { profile.motionCalibration = $0 ? .init() : nil }))
        if profile.motionCalibration != nil {
            let calibration = Binding<PointingMotionCalibration>(get: { profile.motionCalibration ?? .init() },
                set: { profile.motionCalibration = $0 })
            Stepper("Seconds per stroke: \(calibration.wrappedValue.secondsPerStroke.formatted())",
                    value: calibration.secondsPerStroke, in: 0...10, step: 0.1)
            HStack {
                Text("Input units per stroke")
                TextField("Units", value: Binding(get: { calibration.wrappedValue.strokeUnits }, set: { value in
                    guard value.isFinite else { return }
                    calibration.wrappedValue.strokeUnits = value == 0 ? 0 : min(24_000, max(240, value))
                }), format: .number).monospacedDigit()
            }
            Toggle("Accelerate timeline motion", isOn: calibration.accelerates)
            if calibration.wrappedValue.accelerates {
                Stepper("Acceleration threshold: \(Int(calibration.wrappedValue.accelerationThreshold)) units/s",
                        value: calibration.accelerationThreshold, in: 100...200_000, step: 500)
                Stepper("Maximum gain: \(calibration.wrappedValue.maximumGain.formatted())×",
                        value: calibration.maximumGain, in: 1...2.5, step: 0.1)
            }
            Text("Zero stroke units or time keeps the application's default sensitivity.").foregroundStyle(.secondary)
        }
        Divider()
        inheritance.control("gesture")
        Picker("Gesture modifier", selection: $profile.modifier) {
            Text("None").tag(nil as TBButton?)
            ForEach(TBButton.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        if profile.modifier != nil {
            slider("Gesture sensitivity", $profile.gestureSensitivity, 0.5...12)
            Text("Starts at 1× and gradually reaches the selected gain after the threshold.")
                .font(.callout).foregroundStyle(.secondary)
            Stepper("Gesture threshold: \(Int(profile.threshold)) pt", value: $profile.threshold, in: 1...30)
            Text("Hold and roll sideways for Spaces, up for Mission Control, down for App Exposé. Hold and turn the ring for its modified action.")
                .foregroundStyle(.secondary)
        }
    }
    private func slider(_ title: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>,
                        expandedCenter: Bool = false) -> some View {
        let scale = expandedCenter ? TBSlider.position(range.lowerBound)...TBSlider.position(range.upperBound) : range
        let value = Binding<Double>(
            get: { expandedCenter ? TBSlider.position(binding.wrappedValue) : binding.wrappedValue },
            set: { binding.wrappedValue = TBSlider.value(expandedCenter ? TBSlider.sensitivity($0) : $0, in: range) })
        return HStack {
            Text(title).frame(width: 150, alignment: .leading)
            Slider(value: value, in: scale).accessibilityLabel(title)
            Text(binding.wrappedValue, format: .number.precision(.fractionLength(2)))
                .monospacedDigit().frame(width: 46)
            Stepper(title, onIncrement: {
                binding.wrappedValue = TBSlider.value(binding.wrappedValue, in: range, ticks: 1)
            }, onDecrement: {
                binding.wrappedValue = TBSlider.value(binding.wrappedValue, in: range, ticks: -1)
            }).labelsHidden().help("Adjust by 0.01")
        }
    }
}

enum TBSlider {
    // Expand the neighborhood of unity without a snap zone or a discontinuity.
    static func position(_ value: Double) -> Double { asinh((value - 1) / 0.1) }
    static func sensitivity(_ position: Double) -> Double { 1 + 0.1 * sinh(position) }

    static func value(_ value: Double, in range: ClosedRange<Double>, ticks: Int = 0) -> Double {
        min(range.upperBound, max(range.lowerBound, ((value * 100).rounded() + Double(ticks)) / 100))
    }
}

private struct TBButtonsView: View {
    @Binding var profile: TBProfile
    let inheritance: TBInheritance
    @State private var editingHold = false
    var body: some View {
        Picker("Binding", selection: $editingHold) {
            Text("Press").tag(false)
            Text("Hold and release").tag(true)
        }.pickerStyle(.segmented)
        Text(editingHold ? "Hold for 0.3 seconds, then release without a gesture. A hold binding delays the regular press and replaces native dragging." : "Top row numbered from left to right. Keep a left click assigned.")
            .foregroundStyle(.secondary)
        ForEach(TBButton.allCases, id: \.self) { button in
            if button == .small1 { Divider() }
            HStack {
                inheritance.control((editingHold ? "hold." : "") + button.rawValue, compact: true)
                TBActionMenu(title: button.title + (profile.modifier == button ? " · gesture" : ""),
                         selection: $profile.actionBinding(button, hold: editingHold), commands: profile.commands ?? [:], allowsContinuous: !editingHold && profile.modifier != button)
            }
        }
        Divider()
        ForEach([TBAction.shortcut1, .shortcut2], id: \.self) { action in
            LabeledContent(action.rawValue) {
                inheritance.control(action.rawValue, compact: true)
                TBShortcutRecorder(title: profile.shortcuts[action]?.title ?? "Record…") {
                    profile.shortcuts[action] = $0
                }.frame(width: 184, height: 26)
            }
        }
        Button("Restore button defaults") {
            profile.buttons = [:]
            profile.longPress = [:]
            profile.modifier = .upperRight
        }
    }
}

private struct TBActionMenu: View {
    let title: String
    @Binding var selection: TBAction
    let commands: [String: String]
    var allowsContinuous = false
    var wheel = false
    var body: some View {
        LabeledContent(title) {
            TBShortcutRecorder(title: selection.key?.title ?? "Record…") {
                selection = $0.map(TBAction.key) ?? .none
            }.frame(width: 98, height: 25)
            TBActionPicker(selection: $selection, commands: commands, allowsContinuous: allowsContinuous, wheel: wheel)
        }
    }
}

private extension Binding where Value == TBProfile {
    func actionBinding(_ button: TBButton, hold: Bool) -> Binding<TBAction> {
        Binding<TBAction>(get: {
            hold ? (wrappedValue.longPress[button] ?? .none) : wrappedValue.action(button)
        }, set: { action in
            if hold { wrappedValue.longPress[button] = action == .none ? nil : action }
            else { wrappedValue.buttons[button] = action }
        })
    }
}

private struct TBActionPicker: View {
    @Binding var selection: TBAction
    let commands: [String: String]
    var allowsContinuous = false
    var wheel = false
    var body: some View {
        Menu(commands[selection.rawValue] ?? (selection.key?.title ?? selection.rawValue)) {
            ForEach(commands.keys.filter { key in
                let action = TBAction(rawValue: key)
                return (!action.continuous || allowsContinuous) && (!action.percentage || wheel)
            }.sorted(), id: \.self) { key in
                Button(commands[key] ?? key) { selection = TBAction(rawValue: key) }
            }
            if !commands.isEmpty { Divider() }
            ForEach(TBAction.allCases, id: \.self) { item in
                Button(item.rawValue) { selection = item }
            }
        }.frame(maxWidth: 200)
    }
}

private struct TBModePicker: View {
    @Binding var rule: TBWheel
    var body: some View {
        Picker("Mode", selection: Binding(get: { rule.mode }, set: { mode in
            if mode == .smooth && rule.amount == 1 { rule.amount = 24 }
            if rule.mode == .smooth && mode != .pixels { rule.amount = 1 }
            rule.mode = mode
        })) {
            ForEach(TBWheel.Mode.allCases, id: \.self) { Text($0.rawValue) }
        }
    }
}

private struct TBWheelView: View {
    var modeInDiagram = false
    @Binding var rule: TBWheel
    let wheel: TBInput.Wheel
    let commands: [String: String]
    var body: some View {
        if !modeInDiagram { TBModePicker(rule: $rule) }
        if rule.mode != .off {
            Stepper("Pulses per step: \(rule.units)", value: $rule.units, in: 1...16)
            Toggle("Reverse direction", isOn: $rule.reversed)
            if rule.mode == .custom {
                TBActionMenu(title: "Positive (+)", selection: $rule.positive, commands: commands, wheel: true)
                TBActionMenu(title: "Negative (−)", selection: $rule.negative, commands: commands, wheel: true)
                if rule.positive.percentage || rule.negative.percentage {
                    Stepper("Step size: \(rule.amount)%", value: $rule.amount, in: 1...60)
                }
            } else if rule.mode != .native && rule.mode != .precision {
                Stepper("Amount per step: \(rule.amount) \(rule.mode == .pixels || rule.mode == .smooth ? "px" : "lines")", value: $rule.amount, in: 1...60)
            }
            Text(wheel == .right ? "Native sends the receiver’s zoom shortcuts." :
                 "Native keeps system acceleration. With timeline metadata, pulses per step only applies to discrete navigation. Discrete emits synthetic steps.")
                .foregroundStyle(.secondary)
        }
        Button("Reset control") { rule = wheel == .held ? TBWheel(mode: .custom) : TBWheel() }
    }
}

/// Local first-responder capture only while the user is recording.
private struct TBShortcutRecorder: NSViewRepresentable {
    let title: String
    let save: (TBShortcut?) -> Void
    func makeNSView(context: Context) -> Recorder {
        let button = Recorder(title: title, target: nil, action: nil)
        button.target = button
        button.action = #selector(Recorder.record)
        button.bezelStyle = .rounded
        return button
    }
    func updateNSView(_ button: Recorder, context: Context) {
        button.savedTitle = title
        if !button.recording { button.title = title }
        button.save = save
    }
    final class Recorder: NSButton {
        var save: ((TBShortcut?) -> Void)?
        var savedTitle = ""
        var recording = false
        override var acceptsFirstResponder: Bool { true }
        @objc func record() {
            guard window?.makeFirstResponder(self) == true else { return }
            recording = true
            title = "Press keys…"
        }
        override func resignFirstResponder() -> Bool {
            recording = false
            title = savedTitle
            return super.resignFirstResponder()
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event)
            return true
        }
        override func keyDown(with event: NSEvent) {
            guard recording else { super.keyDown(with: event); return }
            window?.makeFirstResponder(nil)
            guard event.keyCode != 53 else { return }
            if event.keyCode == 51 { save?(nil); return }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            var name = ""
            if flags.contains(.control) { name += "⌃" }
            if flags.contains(.option) { name += "⌥" }
            if flags.contains(.shift) { name += "⇧" }
            if flags.contains(.command) { name += "⌘" }
            name += event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
            save?(TBShortcut(code: event.keyCode, flags: UInt64(flags.rawValue), title: name))
        }
    }
}
