import AppKit
import SwiftUI

/// Two fingers to the right on a page further in goes back, as in Safari. The page follows a little and an arrow comes in from the
/// edge; past the point where letting go goes back, the trackpad ticks.
/// Over a row that scrolls sideways the fingers move the row. Only once it stands at its very start does a swipe go back, and only a
/// new one: what a swipe does is settled as the fingers begin, so the one that brought the row there never takes you away as well.
@MainActor @Observable
final class SwipeBack {
    static let shared = SwipeBack()
    /// 0 while nothing happens, 1 where letting go goes back, a little more past it.
    private(set) var progress: CGFloat = 0
    var isArmed: Bool { progress >= 1 }
    /// Following the fingers, or swallowing the glide after them: nothing else should act on the trackpad meanwhile.
    func holds(_ event: NSEvent) -> Bool { tracking && event.momentumPhase.isEmpty || swallowsMomentum && !event.momentumPhase.isEmpty }

    private static let distance: CGFloat = 150
    @ObservationIgnored private var tracking = false
    @ObservationIgnored private var swallowsMomentum = false
    @ObservationIgnored private var x: CGFloat = 0
    @ObservationIgnored private var last: CGFloat = 0

    private init() {}

    /// True: the event is ours and goes no further.
    func take(_ event: NSEvent) -> Bool {
        guard event.hasPreciseScrollingDeltas else { return false }
        if !event.momentumPhase.isEmpty { return swallowsMomentum }
        if event.phase.contains(.began) {
            swallowsMomentum = false
            tracking = false
            // Natural scrolling or not, this is the way the fingers go.
            let fingers = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            guard fingers > 0, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.5, canGoBack(event) else { return false }
            tracking = true
            x = fingers; last = fingers
            move(to: x)
            return true
        }
        guard tracking else { return false }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            tracking = false
            swallowsMomentum = true
            // A quick flick counts too, short of the full way.
            let goes = !event.phase.contains(.cancelled) && (progress >= 1 || (progress > 0.35 && last > 6))
            if goes {
                Navigator.shared.back()
                withAnimation(.smooth(duration: 0.3)) { progress = 0 }
            } else {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { progress = 0 }
            }
            return true
        }
        let fingers = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        x = max(0, x + fingers); last = fingers
        move(to: x)
        return true
    }

    private func move(to x: CGFloat) {
        let new = x / Self.distance
        // Beyond the point, it gives less and less.
        let eased = new <= 1 ? new : 1 + (1 - 1 / (1 + (new - 1) * 0.6)) * 0.4
        if (eased >= 1) != (progress >= 1) { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        progress = eased
    }

    private func canGoBack(_ event: NSEvent) -> Bool {
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, !Navigator.shared.path.isEmpty, !PlayerModel.shared.isFull,
              let window = NSApp.mainWindow, event.window == nil || event.window === window, window.attachedSheet == nil else { return false }
        // Where the pointer is, not where the event says: that one may have been made anew, a few movements in.
        return !goesSideways(at: window.mouseLocationOutsideOfEventStream, in: window)
    }

    /// Whether what's there can be moved sideways, further towards its start. Then that's what the fingers mean.
    func goesSideways(at point: NSPoint, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        // `hitTest` counts in the view around it. Asked in its own way of counting, which begins at the top, it looked as far from the
        // bottom as the pointer was from the top: whether a swipe over a row went back depended on what lay mirrored to it.
        guard let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return false }
        func isRow(_ scroll: NSScrollView) -> Bool {
            guard let width = scroll.documentView?.frame.width else { return false }
            let clip = scroll.contentView.bounds, insets = scroll.contentInsets
            // A page as wide as the window, lying under the sidebar with it: that one only goes up and down.
            if abs(width - clip.width) <= 1, abs(clip.minX) <= 1 { return false }
            // What the sidebar covers isn't room: a row a little too wide for the rest does scroll.
            guard width + insets.left + insets.right > clip.width + 1 else { return false }
            // As far as the row itself would let anyone go, whatever it keeps free at its edge.
            let start = scroll.contentView.constrainBoundsRect(NSRect(x: -100_000, y: clip.minY, width: clip.width, height: clip.height)).minX
            return clip.minX > start + 1
        }
        var view: NSView? = hit, page: NSView = content, foundPage = false
        while let current = view {
            if let scroll = current as? NSScrollView {
                if isRow(scroll) { return true }
                if !foundPage { page = scroll; foundPage = true }
            }
            view = current.superview
        }
        // Between two of its covers the pointer may be on nothing at all: any row of this page that reaches there counts.
        func holds(_ view: NSView) -> Bool {
            view.subviews.contains { sub in
                guard !sub.isHidden, sub.alphaValue > 0.01 else { return false }
                if let scroll = sub as? NSScrollView, isRow(scroll), scroll.visibleRect.contains(scroll.convert(point, from: nil)) { return true }
                return holds(sub)
            }
        }
        return holds(page)
    }
}

/// The arrow at the left edge while two fingers take you back.
struct SwipeBackSign: View {
    private var swipe: SwipeBack { .shared }
    var body: some View {
        let progress = min(swipe.progress, 1.3), armed = swipe.isArmed
        Image(systemName: "chevron.left")
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(armed ? Color.black : Color.primary)
            .frame(width: 42, height: 42)
            .background { Circle().fill(.white).opacity(armed ? 1 : 0) }
            .glassEffect(.regular, in: .circle)
            .scaleEffect(0.7 + 0.3 * min(progress, 1) + (armed ? 0.06 : 0))
            .offset(x: -46 + 64 * progress)
            .opacity(Double(min(1, progress * 2.5)))
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: armed)
            .padding(.leading, 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
