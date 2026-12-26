import AppKit
import MouseContract

/// Groups native wheel reports into semantic steps for a surface that navigates discrete items.
/// Other surfaces keep the full original scrolling event.
public struct DiscreteWheelInput {
    public init() {}
    public static var legacyMarker: Int64 { NativeWheel.legacyMarker }
    private var steps = RelativeStepAccumulator()

    public mutating func acceptsStep(_ event: NSEvent) -> Bool {
        guard !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty,
              let reports = NativeWheel.reportsPerStep(event.cgEvent, legacy: 2) else {
            reset()
            return true
        }
        let delta = event.scrollingDeltaY
        return delta == 0 || steps.accepts(delta: delta, reportsPerStep: reports)
    }

    public mutating func reset() { steps.reset() }
}
