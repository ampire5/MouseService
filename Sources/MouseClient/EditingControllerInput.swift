import Foundation
import MouseContract

/// Owns the loopback transport, per-report decoding and finite hold deadlines for an editing controller.
@MainActor public final class EditingControllerInput {
    private let receiver = ConsoleByteReceiver()
    private var bindings = EditingControllerBindings()
    private var tap: DispatchWorkItem?
    public var acceptsInput: () -> Bool = { false }
    public var mode: () -> EditingControllerMode = { .viewing }
    public var onActions: ([EditingControllerAction]) -> Void = { _ in }
    public var onDisconnect: () -> Void = {}
    public var onError: (String) -> Void = { _ in }

    public init() {
        receiver.onBytes = { [weak self] bytes in self?.receive(bytes) }
        receiver.onDisconnect = { [weak self] in
            guard let self else { return }
            cancel()
            onDisconnect()
        }
        receiver.onError = { [weak self] message in self?.onError(message) }
    }

    public func configure(framesPerPulse: Double, accelerates: Bool, accelerationStart: Double,
                          scrollPointsPerPulse: Double, invertsScroll: Bool, swapsKnobModifiers: Bool) {
        bindings.framesPerPulse = framesPerPulse
        bindings.accelerates = accelerates
        bindings.accelerationStart = accelerationStart
        bindings.scrollPointsPerPulse = scrollPointsPerPulse
        bindings.invertsScroll = invertsScroll
        bindings.swapsKnobModifiers = swapsKnobModifiers
    }

    public func start() { receiver.start() }
    public func stop() { receiver.stop() }

    public func cancel() {
        tap?.cancel(); tap = nil
        _ = bindings.cancel()
    }

    private func receive(_ bytes: [UInt8]) {
        guard acceptsInput() else { cancel(); onDisconnect(); return }
        let time = ProcessInfo.processInfo.systemUptime
        // The application can change profile or file synchronously in response to any one report.
        for byte in bytes {
            guard acceptsInput() else { cancel(); onDisconnect(); break }
            onActions(bindings.receive([byte], at: time, profile: mode()))
        }
        scheduleTap()
    }

    private func scheduleTap() {
        tap?.cancel(); tap = nil
        guard let deadline = bindings.nextDeadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.tap = nil
            guard acceptsInput() else { cancel(); onDisconnect(); return }
            onActions(bindings.flush(at: ProcessInfo.processInfo.systemUptime))
            scheduleTap()
        }
        tap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: work)
    }
}
