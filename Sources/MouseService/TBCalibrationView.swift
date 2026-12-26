import SwiftUI

struct TBCalibrationView: View {
    @Binding var settings: TBSettings
    let meter: TBMotionMeter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var rows: [TBAim.Trial] = []
    @State private var trial: TBAim.Trial?
    @State private var started = 0.0
    @State private var baseline: TBProfile?
    @State private var message = ""
    @State private var previous: [TBAim.Trial] = []
    @State private var backup: String?
    @State private var applied: Double?

    @State private var record: TBCalibrationRecord?
    @State private var measuring = false
    @State private var origin: CGPoint?
    @State private var history = TBCalibrationRecord.history()
    @State private var saveError = false
    @State private var reviewing = false
    @State private var bounds = NSScreen.main?.frame ?? .zero
    private let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 900, height: 720)
    private var complete: Bool { rows.count == TBAim.sequence.count }
    private var valid: Bool {
        settings.enabled && settings.base.adaptive &&
        !settings.profile(Bundle.main.bundleIdentifier).changedFields(from: settings.base).contains("ball")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("TB900 calibration", systemImage: "scope").font(.title2.bold())
                Spacer()
                if saveError { Text("Could not save results").foregroundStyle(.red) }
                if measuring {
                    Text("Comfortable reach · \(record?.reach.count ?? 0) / 8")
                } else if baseline != nil {
                    Text("\(rows.count) / \(TBAim.sequence.count)").monospacedDigit()
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !valid {
                Text("Enable global Trackball Adaptive and link MouseService’s ball settings to All applications.")
                Spacer()
            } else if measuring, let record, record.reach.count < TBReach.sequence.count {
                reachStage(TBReach.sequence[record.reach.count])
            } else if reviewing {
                ScrollView { results }
                Button("Back") { reviewing = false; rows = []; record = nil }
            } else if baseline == nil {
                Spacer()
                Text("Aim at your usual pace").font(.largeTitle.bold())
                Text("Click the orange center, then the green target. Repeat for 24 targets. If you miss, correct your aim and click again.")
                Text("Use only the TB900. Keep DPI fixed. Then measure eight comfortable strokes. The last 30 runs are saved locally without cursor coordinates. No settings change until you apply a suggestion.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Start calibration") { restart() }.buttonStyle(.borderedProminent)
                    if !history.isEmpty {
                        Menu("Saved results") {
                            ForEach(history) { entry in
                                Button(entry.date.formatted(date: .abbreviated, time: .standard)) {
                                    record = entry
                                    rows = entry.trials
                                    reviewing = true
                                }
                            }
                        }
                    }
                }
                Spacer()
            } else if complete {
                ScrollView { results }
            } else {
                ProgressView(value: Double(rows.count), total: Double(TBAim.sequence.count))
                Text(message.isEmpty ? (trial == nil ? "Click the orange center" : "Click the green target") : message)
                    .foregroundStyle(message.isEmpty ? Color.secondary : Color.orange)
                field
            }
        }
        .padding(24).frame(width: min(1160, max(720, screen.width * 0.70)), height: min(1100, max(584, screen.height * 0.72)), alignment: .topLeading)
        .onDisappear { _ = meter.finish() }
        .onChange(of: phase) { _, value in
            if value != .active && origin != nil {
                origin = nil
                cancelTrial("Interrupted. Start this stroke again.")
            }
            if value != .active && trial != nil { cancelTrial("Resume at the center.") }
        }
        .onChange(of: settings.base) { _, new in
            if let baseline, (!complete || measuring), new.changedFields(from: baseline).contains("ball") {
                cancelTrial("")
                self.baseline = nil
                measuring = false
                origin = nil
                rows = []
            }
        }
    }

    private func restart() {
        bounds = NSScreen.main?.frame ?? bounds
        record = nil
        previous = rows
        rows = []
        baseline = settings.base
        cancelTrial("")
    }

    private func cancelTrial(_ hint: String) {
        _ = meter.finish()
        trial = nil
        message = hint
    }

    private var field: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let distance = min(center.x, center.y) * (trial?.far == true ? 0.85 : 0.38)
            let amount = distance * CGFloat(trial?.direction.sign ?? 0)
            let horizontal = trial?.direction.horizontal == true
            let target = CGPoint(x: center.x + (horizontal ? amount : 0), y: center.y + (horizontal ? 0 : amount))
            let radius: CGFloat = trial == nil ? 14 : 9
            RoundedRectangle(cornerRadius: 16).fill(.primary.opacity(0.05))
                .overlay {
                    Circle().fill(trial == nil ? Color.orange : Color.green)
                        .frame(width: 2 * radius, height: 2 * radius)
                        .position(target)
                }
                .contentShape(Rectangle())
                .onContinuousHover { state in
                    if case let .active(p) = state, trial != nil, trial?.over == false {
                        let offset = CGPoint(x: p.x-target.x, y: p.y-target.y)
                        if let trial, trial.direction.along(offset) > radius {
                            self.trial?.observe(offset: offset, radius: radius, click: false)
                        }
                    }
                }
                .gesture(SpatialTapGesture().onEnded { tap in
                    let offset = CGPoint(x: tap.location.x-target.x, y: tap.location.y-target.y)
                    guard hypot(offset.x, offset.y) <= radius else {
                        trial?.observe(offset: offset, radius: radius, click: true)
                        message = "Try the same circle again."
                        return
                    }
                    guard var result = trial else {
                        guard rows.count < TBAim.sequence.count else { return }
                        message = ""
                        trial = TBAim.sequence[rows.count]
                        started = ProcessInfo.processInfo.systemUptime
                        meter.begin()
                        return
                    }
                    guard result.accept(meter.finish(), elapsed: ProcessInfo.processInfo.systemUptime - started) else {
                        cancelTrial("No matching TB900 motion. Check the receiver and retry from the center.")
                        return
                    }
                    rows.append(result)
                    trial = nil
                    message = ""
                    if complete, let base = baseline {
                        record = TBCalibrationRecord(size: bounds.size, trials: rows, reach: [],
                            fine: base.fine, sensitivity: base.sensitivity, maximum: base.maximum, knee: base.knee,
                            recommendation: TBAim.suggestion(rows, base: base).knee,
                            precisionStart: base.precisionStart == true)
                        persist()
                        measuring = true
                    }
                })
        }
    }

    @ViewBuilder private var results: some View {
        let profile = baseline ?? settings.base
        let suggestion = TBAim.suggestion(rows, base: profile)
        let unchanged = !settings.base.changedFields(from: profile).contains("ball")
        VStack(alignment: .leading, spacing: 14) {
            if let record {
                Text(record.date.formatted() + String(format: "   ·   %.0f × %.0f   ·   Threshold %.2f → %.2f", record.size.width, record.size.height, record.knee, record.recommendation))
                    .font(.headline)
                if let value = record.applied { Text(String(format: "Applied %.2f", value)) }
            }
            Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 9) {
                GridRow {
                    Text("Direction"); Text("Median"); Text("First click"); Text("Past edge"); Text("HID peak")
                }.foregroundStyle(.secondary)
                Divider()
                ForEach(TBAim.Direction.allCases, id: \.self) { direction in
                    let group = rows.filter { $0.direction == direction }
                    GridRow {
                        Text(direction.rawValue)
                        Text("\(TBAim.median(group.map(\.ms))) ms")
                        Text("\(group.filter { !$0.missed }.count) / \(group.count)")
                        Text("\(group.filter(\.over).count)")
                        Text("\(TBAim.median(group.map(\.peak)))")
                    }
                }
            }.monospacedDigit()
            Text("Past edge counts overshoots even if you corrected before clicking. HID peak is the median peak movement per 40 ms in raw units.")
                .font(.callout).foregroundStyle(.secondary)
            if let record, !record.reach.isEmpty {
                Text("Comfortable reach · share of screen width or height").font(.headline)
                ForEach(TBAim.Direction.allCases, id: \.self) { direction in
                    let values = record.reach.filter { $0.direction == direction }
                    HStack {
                        Text(direction.rawValue).frame(width: 64, alignment: .leading)
                        ProgressView(value: Double(TBAim.median(values.map(\.percent))), total: 100)
                        Text(values.map { "\($0.percent)%" + ($0.clipped ? "+" : "") }.joined(separator: "  /  "))
                            .monospacedDigit().frame(width: 140)
                    }
                }
                Text("+ means the cursor reached the screen edge. Actual reach may be longer. Only aiming errors affect the threshold suggestion.")
                    .foregroundStyle(.secondary)
            }
            if !previous.isEmpty && !reviewing {
                Text("Previous → current     \(TBAim.median(previous.map(\.ms))) → \(TBAim.median(rows.map(\.ms))) ms     ·     \(previous.filter(\.over).count) → \(rows.filter(\.over).count) overshoots")
            }
            Divider()
            if !reviewing {
                if unchanged {
                    Text(suggestion.reason).font(.headline)
                    if suggestion.knee != profile.knee {
                        Text(String(format: "Acceleration threshold   %.2f → %.2f", profile.knee, suggestion.knee))
                        Button("Save current preset and apply globally") {
                            backup = settings.applyCalibration(knee: suggestion.knee)
                            applied = suggestion.knee
                            record?.applied = applied
                            persist()
                        }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Text("Curve changed. Repeat the test to measure it.")
                }
                Spacer()
                HStack {
                    Button("Test again") { restart() }
                    if let backup, let saved = settings.presets?[backup] {
                        Text("Saved as “\(backup)”").foregroundStyle(.secondary)
                        Spacer()
                        Button("Undo threshold") {
                            settings.base.knee = saved.knee
                            self.backup = nil
                            record?.applied = nil
                            persist()
                        }.disabled(settings.base.knee != applied)
                    }
                }
            }
        }
    }

    private func persist() {
        guard let record else { return }
        saveError = !record.save()
        history = TBCalibrationRecord.history()
    }

    private func reachStage(_ direction: TBAim.Direction) -> some View {
        let edge = switch direction {
        case .right: "left"
        case .left: "right"
        case .up: "bottom"
        case .down: "top"
        }
        let symbol = direction == .up ? "up" : direction == .down ? "down" : direction == .right ? "right" : "left"
        return VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Image(systemName: "arrow." + symbol + ".circle.fill")
                .font(.system(size: 68)).foregroundStyle(origin == nil ? Color.orange : Color.green)
            Text(direction.rawValue).font(.largeTitle.bold())
            Text(origin == nil ? "Place the cursor near the \(edge) screen edge. Rest your fingers on the ball and press Space."
                : "Roll once in the indicated direction. Keep contact, stop comfortably, then press Space again.")
                .font(.title2)
            Text("Use the whole screen. Avoid throwing the ball or repositioning your fingers. Don’t click outside this window.")
                .foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            Spacer()
            HStack {
                Button(origin == nil ? "Start stroke" : "Finish stroke") { mark(direction) }
                    .keyboardShortcut(.space, modifiers: []).buttonStyle(.borderedProminent)
                Button("Show results now") {
                    cancelTrial("")
                    origin = nil
                    measuring = false
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mark(_ direction: TBAim.Direction) {
        let point = NSEvent.mouseLocation
        guard bounds.contains(point) else { message = "Use the same screen."; return }
        message = ""
        guard let start = origin else {
            guard TBReach.progress(point, in: bounds, toward: direction) <= 0.15 else {
                message = "Move closer to the starting screen edge."
                return
            }
            origin = point
            meter.begin()
            return
        }
        origin = nil
        guard let stroke = TBReach(direction: direction, from: start, to: point, bounds: bounds, sample: meter.finish()) else {
            message = "No matching movement. Start this stroke again."
            return
        }
        record?.reach.append(stroke)
        persist()
        if record?.reach.count == TBReach.sequence.count { measuring = false }
    }
}
