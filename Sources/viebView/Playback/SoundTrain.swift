import Foundation

/// Couples a film's decoded sound into one unbroken line.
///
/// Files describe where each piece of sound belongs in rounded times, and some have real holes or pieces that lie over each other
/// (damaged recordings, films cut together). Laid down as described, each of those joints clicks. So pieces that belong together
/// go on right behind each other, what's there twice is left out, and either side of a real hole the sound goes down and comes
/// up within a few thousandths of a second. Very small pieces (some formats have twelve hundred a second) are gathered into larger ones.
final class SoundTrain {
    private let channels: Int, rate: Int
    /// Held back, until it's known what follows.
    private var waiting: [Float] = []
    /// Where the first of them belongs, and where the next piece does, in samples.
    private var start: Int64 = 0, next: Int64?
    private var rising: Int
    private let ease: Int, least = 1024
    typealias Give = (UnsafeBufferPointer<Float>, _ frames: Int, _ at: Int64) -> Void

    init(channels: Int, rate: Int) {
        self.channels = channels; self.rate = rate
        ease = rate / 200
        rising = 0
    }

    func reset() { waiting.removeAll(keepingCapacity: true); next = nil; rising = 0 }

    func add(_ data: UnsafeBufferPointer<Float>, frames: Int, at place: Int64, _ give: Give) {
        var skip = 0
        if let next {
            let gap = place - next
            if abs(gap) < Int64(rate / 100) {
                // Only rounding.
            } else if gap < 0, gap > -Int64(rate) {
                skip = Int(-gap)
                guard skip < frames else { return }
                goDown()
            } else {
                goDown(); empty(all: true, give)
                start = place
                self.next = place
            }
        } else { start = place; next = place }
        let from = waiting.count
        waiting.append(contentsOf: UnsafeBufferPointer(rebasing: data[(skip * channels)..<(frames * channels)]))
        next! += Int64(frames - skip)
        if rising < ease {
            let n = min(ease - rising, frames - skip)
            for f in 0..<n {
                let level = Float(rising + f) / Float(ease)
                for c in 0..<channels { waiting[from + f * channels + c] *= level }
            }
            rising += n
        }
        if waiting.count >= (least + ease) * channels { empty(all: false, give) }
    }

    /// Nothing more comes.
    func finish(_ give: Give) { goDown(); empty(all: true, give); next = nil }

    private func goDown() {
        let frames = waiting.count / channels, n = min(ease, frames)
        for f in 0..<n {
            let level = Float(n - 1 - f) / Float(ease)
            for c in 0..<channels { waiting[(frames - n + f) * channels + c] *= level }
        }
        rising = 0
    }

    private func empty(all: Bool, _ give: Give) {
        let frames = waiting.count / channels - (all ? 0 : ease)
        guard frames > 0 else { return }
        waiting.withUnsafeBufferPointer { give(UnsafeBufferPointer(rebasing: $0[..<(frames * channels)]), frames, start) }
        waiting.removeFirst(frames * channels)
        start += Int64(frames)
    }
}
