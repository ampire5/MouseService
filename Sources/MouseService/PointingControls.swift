import Foundation

/// One-way control changes only. Continuous movement goes directly to the player's Game Controller input.
final class PointingControls: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.mouseservice.player", qos: .userInteractive)
    private let slots = DispatchSemaphore(value: 32)
    private var target: String?
    private var port: CFMessagePort?

    func send(_ command: String, to pid: pid_t, endpoint: String, source: String?, status: TBStatus) {
        let name = "\(endpoint).pointing.v1.\(pid)"
        let request = source.map { command + ":" + $0 } ?? command
        guard request.utf8.count < 128 else { return }
        guard slots.wait(timeout: .now()) == .success else { return }
        queue.async { [self] in
            defer { slots.signal() }
            if target != name || port.map({ !CFMessagePortIsValid($0) }) != false {
                target = name
                port = CFMessagePortCreateRemote(nil, name as CFString)
            }
            guard let port,
                  CFMessagePortSendRequest(port, 1, Data(request.utf8) as CFData,
                                           0.05, 0, nil, nil) == kCFMessagePortSuccess else {
                self.port = nil
                Task { @MainActor in status.lastInput = "App controls unavailable" }
                return
            }
        }
    }
}
