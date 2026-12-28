import CoreGraphics
import Foundation

/// Dragging along the timeline. Straight along the bar it follows the finger; lifted above it, the same movement goes a smaller
/// way, in steps you can feel, so a spot can be found to the frame. Coming back down, it catches up with the finger as you move.
struct ScrubDrag: Equatable {
    /// Where on the bar, 0 to 1.
    private(set) var at: CGFloat
    /// How far the finger is above the bar, in points.
    private(set) var lift: CGFloat = 0
    /// 0 follows the finger, each one after that is slower.
    private(set) var band = 0
    /// Whether it has been slower at all, this drag.
    private(set) var usedBands = false
    /// Where the finger was last, along the bar. Slower, that's not where the spot is.
    private(set) var lastX: CGFloat
    /// Going mostly up or down, to choose how fine: the spot stays where it is until it goes clearly sideways again.
    private(set) var held = false
    private var lastY: CGFloat = 0
    /// How much of the last stretch went sideways and how much up or down; what lies further back counts for less and less.
    private var sideways: CGFloat = 0, upright: CGFloat = 0
    /// Where it was before it turned up or down.
    private var settled: CGFloat

    /// Back where the film is: it rests there and goes along with it. Let go of here, nothing changes.
    private(set) var isHome = false
    private var homeAt: CGFloat = 0

    /// Whether it's near enough to the film's own place to rest there, `near` points of the finger's way, so finer the closer you look.
    /// Says whether it came to rest or left again, to feel.
    mutating func settle(at playing: CGFloat, width: CGFloat, near: CGFloat) -> Bool {
        let zone = near * Self.rates[band] / max(width, 1)
        if isHome {
            // By how far the finger has gone since, not from the film's place: that moves on meanwhile.
            guard abs(at - homeAt) > zone * 1.6 else { return false }
            isHome = false
            return true
        }
        guard abs(at - playing) <= zone else { return false }
        isHome = true
        homeAt = at
        return true
    }

    /// How much of the movement each band passes on.
    static let rates: [CGFloat] = [1, 1 / 4, 1 / 16, 1 / 64]
    /// Lifted this far, the next band starts.
    static let steps: [CGFloat] = [44, 104, 168]
    /// To go back a band, come this much nearer than where it started: no flicker on the line between two.
    static let slack: CGFloat = 10
    /// Back at full speed, at most this many times as fast as the finger, to catch up with it.
    static let catchUp: CGFloat = 3

    static func title(_ band: Int) -> String {
        switch band {
        case 1: L("Quarter Speed")
        case 2: L("Fine")
        case 3: L("Very Fine")
        default: L("Full Speed")
        }
    }

    /// Pressed at x, on a bar that wide: there, straight away.
    init(x: CGFloat, width: CGFloat) {
        at = min(max(x / width, 0), 1)
        settled = at
        lastX = x
    }

    /// The finger moved to (x, y), y measured from the middle of the bar, down positive.
    /// Says whether the band changed, or the drag reached an end, to feel.
    @discardableResult
    mutating func move(x: CGFloat, y: CGFloat, width: CGFloat) -> Bool {
        let width = max(width, 1)
        lift = max(0, -y)
        let distance = abs(y)
        var next = 0
        for (i, step) in Self.steps.enumerated() where distance > step - (i < band ? Self.slack : 0) { next = i + 1 }
        let changed = next != band
        band = next
        if band > 0 { usedBands = true }

        let dx = x - lastX, dy = y - lastY
        lastX = x; lastY = y
        let fades = CGFloat(exp(-Double(abs(dx) + abs(dy)) / 15))
        sideways = sideways * fades + abs(dx); upright = upright * fades + abs(dy)
        if held {
            if sideways > 5, sideways > upright * 1.1 { held = false; settled = at }
        } else if upright > 6, upright > sideways * 1.5 {
            // The first bit of the turn, before it was clear, doesn't count.
            held = true
            at = settled
        } else if sideways >= upright { settled = at }
        guard !held else { return changed }
        let before = at
        var step = dx * Self.rates[band] / width
        if band == 0 {
            // Left behind by a slower band: catches up as the finger moves, up to three times as fast, easing in as it nears;
            // never past the finger, and never against it: moving towards it, it waits.
            let finger = min(max(x / width, 0), 1)
            let gap = finger - at, before = gap - step
            if abs(before) * width > 0.5 {
                if (dx > 0) == (before > 0) {
                    let faster = 1 + min(Self.catchUp - 1, abs(before) * width / 10)
                    step = (step * faster).clamped(to: gap)
                } else {
                    step = (dx > 0) == (gap > 0) ? gap : 0
                }
            }
        }
        at = min(max(at + step, 0), 1)
        let reachedEnd = before != at && (at == 0 || at == 1)
        return changed || reachedEnd
    }
}

private extension CGFloat {
    /// No further than limit, the same way.
    func clamped(to limit: CGFloat) -> CGFloat { limit >= 0 ? Swift.min(self, limit) : Swift.max(self, limit) }
}
