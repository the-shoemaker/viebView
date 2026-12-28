import Foundation

/// Finds out how far subtitles are off, from the sound itself: where there are voices, there should be words.
///
/// It keeps a coarse picture of what's been heard, 20 values a second of how much there is where voices are (200 to 3500 Hz,
/// in the middle), and how lively it is: speech goes up and down several times a second, music and wind mostly don't.
/// Then the subtitles are slid along it, and the place where they fit best tells the delay. If no place stands out, it says so.
final class VoiceMatch: @unchecked Sendable {
    /// Values per second.
    static let rate = 20
    /// Seconds it looks in either direction.
    static let reach = 30.0

    private let lock = NSLock()
    private var item: String?
    /// Loudness in the voices' range, in decibels, by twentieth of a second into the film.
    private var heard: [Int: Float] = [:]
    private var low = Biquad(), high = Biquad(), filterRate = 0
    private var bin = Int.min, sum = 0.0, count = 0

    func begin(item: String?) {
        lock.withLock {
            guard item == nil || item != self.item else { return }
            self.item = item; heard = [:]; bin = .min; sum = 0; count = 0
        }
    }

    /// Decoded sound: interleaved, `channels` per frame, the first at `start` seconds.
    func hear(_ data: UnsafeBufferPointer<Float>, frames: Int, channels: Int, rate: Int, at start: Double) {
        guard frames > 0, channels > 0, start.isFinite, start > -1 else { return }
        lock.lock(); defer { lock.unlock() }
        if filterRate != rate { filterRate = rate; low = .highPass(200, rate: Double(rate)); high = .lowPass(3500, rate: Double(rate)) }
        // Voices are in the centre channel where there is one, and in what both sides share otherwise.
        let centre = channels >= 6 ? 2 : nil
        for i in 0..<frames {
            let f = i * channels
            let x = centre.map { data[f + $0] } ?? (channels > 1 ? (data[f] + data[f + 1]) / 2 : data[f])
            let y = high.run(low.run(Double(x)))
            let now = Int(((start + Double(i) / Double(rate)) * Double(Self.rate)).rounded(.down))
            if now != bin {
                if count > rate / Self.rate / 2 { heard[bin] = Float(10 * log10(sum / Double(count) + 1e-9)) }
                bin = now; sum = 0; count = 0
            }
            sum += y * y; count += 1
        }
    }

    /// Seconds of sound it has to go by near these subtitles.
    func seconds(_ cues: [(Double, Double)]) -> Double { Double(lock.withLock { heard.count }) / Double(Self.rate) }

    struct Finding: Equatable, Sendable { var delay: Double, sure: Double; var isSure: Bool { sure >= 1 } }

    /// The delay that fits best (positive: later), and how much it stands out: from 1 on it can be trusted.
    func delay(for cues: [(start: Double, end: Double)]) -> Finding? {
        let heard = lock.withLock { self.heard }
        guard heard.count > Self.rate * 60, let first = heard.keys.min(), let last = heard.keys.max(), last - first < 6 * 3600 * Self.rate else { return nil }
        let n = last - first + 1, reach = Int(Self.reach * Double(Self.rate))

        // How much voice there seems to be, at every moment that was heard.
        var level = [Float](repeating: .nan, count: n)
        for (k, v) in heard { level[k - first] = v }
        var voice = [Float](repeating: 0, count: n), known = [Bool](repeating: false, count: n)
        let window = Self.rate / 2
        for i in 0..<n where !level[i].isNaN {
            // Up and down within a second around it.
            var moves: Float = 0, steps = 0
            for j in max(1, i - window)...min(n - 1, max(1, i + window)) where !level[j].isNaN && !level[j - 1].isNaN { moves += min(abs(level[j] - level[j - 1]), 12); steps += 1 }
            guard steps > window else { continue }
            voice[i] = max(level[i], -60) + 2.5 * moves / Float(steps)
            known[i] = true
        }
        // Against what's usual around it (half a minute): a loud scene isn't more talkative for being loud.
        Self.flatten(&voice, known, over: Self.rate * 15)

        // Where there should be words, as long as the subtitles are slid over what was heard.
        var words = [Float](repeating: 0, count: n + 2 * reach)
        var there = 0
        for cue in cues where cue.end.isFinite && cue.end > cue.start && cue.end - cue.start < 12 {
            // Words stay up a little longer than they're spoken.
            let end = max(cue.end - 0.4, min(cue.end, cue.start + 0.6))
            let a = Int(cue.start * Double(Self.rate)) - first + reach, b = Int(end * Double(Self.rate)) - first + reach
            guard b > 0, a < words.count else { continue }
            if a > reach, b < n + reach { there += 1 }
            for i in max(0, a)..<min(words.count, max(b, a + 1)) { words[i] = 1 }
        }
        guard there >= 10 else { return nil }

        var scores = [Double](repeating: 0, count: 2 * reach + 1)
        for shift in -reach...reach {
            // A delay of `shift`: what's heard at i goes with the words from i - shift.
            var both = 0.0, w = 0.0, m = 0.0
            for i in 0..<n where known[i] {
                let word = Double(words[i - shift + reach])
                both += word * Double(voice[i]); w += word; m += 1
            }
            guard w > 20, m - w > 20 else { continue }
            // The difference between voice with and without words, weighed by how much of either there is.
            scores[shift + reach] = both / (w * (1 - w / m)).squareRoot()
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[best] > 0 else { return nil }
        let apart = Self.rate * 2
        let others = scores.indices.filter { abs($0 - best) > apart }.map { scores[$0] }
        guard others.count > 100, let second = others.max() else { return nil }
        let mean = others.reduce(0, +) / Double(others.count), spread = (others.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(others.count)).squareRoot()
        guard spread > 0 else { return nil }
        // It has to stand well above all, and clearly above the next best.
        let height = (scores[best] - mean) / spread, lead = (scores[best] - second) / spread
        let sure = min(height / 4.5, lead / 1.2)
        // Between the steps, where the top of the curve would be.
        var fine = 0.0
        if best > 0, best < scores.count - 1 {
            let a = scores[best - 1], b = scores[best], c = scores[best + 1], bend = a - 2 * b + c
            if bend < 0 { fine = max(-0.5, min(0.5, 0.5 * (a - c) / bend)) }
        }
        return Finding(delay: (Double(best - reach) + fine) / Double(Self.rate), sure: sure)
    }

    private static func flatten(_ values: inout [Float], _ known: [Bool], over half: Int) {
        let n = values.count
        var sums = [Double](repeating: 0, count: n + 1), counts = [Int](repeating: 0, count: n + 1)
        for i in 0..<n { sums[i + 1] = sums[i] + (known[i] ? Double(values[i]) : 0); counts[i + 1] = counts[i] + (known[i] ? 1 : 0) }
        let before = values
        for i in 0..<n where known[i] {
            let a = max(0, i - half), b = min(n, i + half + 1), count = counts[b] - counts[a]
            guard count > 0 else { continue }
            values[i] = max(-12, min(12, before[i] - Float((sums[b] - sums[a]) / Double(count))))
        }
    }

    private struct Biquad {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var z1 = 0.0, z2 = 0.0
        mutating func run(_ x: Double) -> Double { let y = b0 * x + z1; z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; return y }
        static func lowPass(_ f: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * f / rate, alpha = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + alpha
            return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
        }
        static func highPass(_ f: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * f / rate, alpha = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + alpha
            return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
        }
    }
}
