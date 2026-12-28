import AppKit

/// Decides which way two fingers are going, a few pixels into the gesture.
/// The system decides by the very first movement: a single pixel sideways, and it holds the whole gesture for a sideways one. Pages that only go
/// up and down then don't move at all, until you happen to start straight.
@MainActor final class ScrollStart {
    private static let enough = 5.0, patience = 6
    private var monitor: Any?
    private var isUndecided = false
    private var x = 0.0, y = 0.0, seen = 0

    nonisolated init() {}

    func watch() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { guard let self else { return event }; return self.look(at: event) }
        }
    }

    /// Nothing means: swallow it for now, it comes along with the next one.
    private enum Answer { case pass(NSEvent), wait }
    private func look(at event: NSEvent) -> NSEvent? {
        // Decided which way first: then a swipe to the right may be one back.
        switch answer(to: event) { case .pass(let event): SwipeBack.shared.take(event) ? nil : event; case .wait: NSEvent?.none }
    }

    private func answer(to event: NSEvent) -> Answer {
        guard event.hasPreciseScrollingDeltas else { return .pass(event) }
        if !event.momentumPhase.isEmpty { return .pass(event) }
        if event.phase.contains(.began) {
            x = 0; y = 0; seen = 0
            // Clearly up or down: nothing to wait for.
            isUndecided = abs(event.scrollingDeltaY) <= abs(event.scrollingDeltaX)
        } else if !event.phase.contains(.changed) { isUndecided = false }
        guard isUndecided else { return .pass(event) }
        x += event.scrollingDeltaX; y += event.scrollingDeltaY; seen += 1
        guard hypot(x, y) >= Self.enough || seen >= Self.patience else { return .wait }
        isUndecided = false
        // Fingers lean a little even when they mean straight.
        let isVertical = abs(y) >= abs(x) * 0.7
        return .pass(Self.beginning(event, x: isVertical ? 0 : x, y: isVertical ? y : 0) ?? event)
    }

    /// The first movement, with everything that was held back.
    private static func beginning(_ event: NSEvent, x: Double, y: Double) -> NSEvent? {
        guard let copy = event.cgEvent?.copy() else { return nil }
        copy.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        copy.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(y.rounded())); copy.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(x.rounded()))
        copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: y / 10); copy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: x / 10)
        return NSEvent(cgEvent: copy)
    }
}
