import MouseContract

@MainActor public extension MouseClient {
    var watchedControls: Set<PointerControl> {
        Set(watching.compactMap(PointerControl.init(rawValue:)))
    }

    func observeControls(_ handler: @escaping (PointerControl, Bool, Double) -> Void) {
        onButton = { code, pressed, time in
            guard let control = PointerControl(rawValue: code) else { return }
            handler(control, pressed, time)
        }
    }

    func wantControls(divert: Set<PointerControl>, watch: Set<PointerControl>, thumbWheel: Bool = false,
                      wheel: [WheelWish] = []) {
        want(Want(divert: Set(divert.map(\.rawValue)), watch: Set(watch.map(\.rawValue)),
                  thumbWheel: thumbWheel, wheel: wheel))
    }

    func play(_ pattern: PointerHapticPattern, strength: UInt8? = nil) {
        play(pattern: pattern.rawValue, strength: strength)
    }
}
