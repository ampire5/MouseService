import MouseContract

/// Subscribes to an external viewing controller and owns the device binding lifetime.
@MainActor public final class ViewingControlClient {
    private let client: MouseClient
    private var bindings = ViewingControlBindings()
    private var requested = false
    public var onAction: ((ViewingControlAction, Double) -> Void)?

    public init(client: MouseClient) {
        self.client = client
        client.onD100HInput = { [weak self] input, time in
            guard let self else { return }
            if input == .cancelled || !self.requested {
                self.reset()
                self.onAction?(.cancelled, time)
                return
            }
            if let action = self.bindings.receive(input, at: time) { self.onAction?(action, time) }
        }
    }

    public func request(_ enabled: Bool, muteDetents: Bool) {
        if !enabled && requested { reset() }
        requested = enabled
        client.setD100HInputRequested(enabled)
        client.setD100HDetentsMuted(enabled && muteDetents)
    }

    public func reset() { bindings = ViewingControlBindings() }
}
