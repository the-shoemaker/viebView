#if os(iOS)
import SwiftUI
import UIKit

/// A finger going sideways, and only sideways. It doesn't start at all for one going up or down, so the page under it scrolls as
/// usual; a tap or a long press never moves far enough to start it, so they stay buttons and menus.
struct SidewaysPan: UIGestureRecognizerRepresentable {
    var changed: (CGFloat) -> Void
    var ended: (_ x: CGFloat, _ ahead: CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view), t = pan.translation(in: pan.view)
            // By how it's moving, or where it got to when it's slow.
            let x = abs(v.x) + abs(v.y) > 30 ? v.x : t.x, y = abs(v.x) + abs(v.y) > 30 ? v.y : t.y
            return abs(x) > abs(y) * 1.2
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
        // The page's own scrolling waits for this one to decide: it does at once, and only takes what goes sideways.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let page = other.view as? UIScrollView, other === page.panGestureRecognizer, let mine = g.view else { return false }
            return mine.isDescendant(of: page)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: changed(x == 0 ? 0.01 : x)
        case .ended: ended(x, x + pan.velocity(in: pan.view).x * 0.2)
        case .cancelled, .failed: ended(x, x)
        default: break
        }
    }
}
#endif
