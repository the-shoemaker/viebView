import Foundation

/// Evens out loudness between films and episodes, so one isn't much louder than the last.
///
/// It listens to the sound as it is decoded and works out how loud the whole thing is: blocks of 0.4 s, with the
/// low rumble taken off first (the ear hears it less), and quiet stretches left out (gated, the way broadcast
/// loudness is measured). The gain moves towards the level slowly, never with a jump, and what was measured is kept,
/// per episode and per show, so the next time (and the show's next episode) starts at the right level at once.
final class Leveler: @unchecked Sendable {
    /// On or off in Settings.
    static var isOn: Bool { UserDefaults.standard.object(forKey: "levelsLoudness") as? Bool ?? true }

    /// Where everything is brought to: about where dialogue sits in films mixed for the home.
    private static let target = -23.0
    private static let most = 9.0, least = -12.0
    private static let storeKey = "loudness"

    private let lock = NSLock()
    private var item: String?, show: String?
    /// Block loudness counted in half-decibel steps from -70 to 0: the gates need all of it, not a running average.
    private var histogram = [Int](repeating: 0, count: 140)
    private var counted = 0
    private var blockSum = 0.0, blockFrames = 0
    private var hp: [(x: Float, y: Float)] = []
    /// What's applied now and where it's heading, in decibels.
    private var current = 0.0, aim: Double?
    private var savedAt = 0

    /// A new film or episode: starts from what's known about it, or its show.
    func begin(item: String?, show: String?) {
        lock.withLock {
            // The same one again (another quality, a restart): it goes on listening where it was.
            if let item, item == self.item { return }
            self.item = item; self.show = show
            histogram = .init(repeating: 0, count: 140); counted = 0; blockSum = 0; blockFrames = 0; hp = []; savedAt = 0
            let known = UserDefaults.standard.dictionary(forKey: Self.storeKey) as? [String: Double] ?? [:]
            if let level = item.flatMap({ known["i/" + $0] }) ?? show.flatMap({ known["s/" + $0] }) {
                current = Self.gain(for: level); aim = current
            } else { current = 0; aim = nil }
        }
    }

    /// The factor to multiply samples by just now; 1 when switched off.
    var factor: Float {
        guard Self.isOn else { return 1 }
        return lock.withLock { Float(pow(10, current / 20)) }
    }

    /// Takes in decoded sound: interleaved, `channels` per frame, at `rate`.
    func measure(_ data: UnsafeBufferPointer<Float>, frames: Int, channels: Int, rate: Int) {
        guard Self.isOn, frames > 0, channels > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        if hp.count != channels { hp = .init(repeating: (0, 0), count: channels) }
        // First-order high-pass near 100 Hz.
        let a = Float(1 / (1 + 2 * Double.pi * 100 / Double(rate)))
        let block = rate * 2 / 5
        var i = 0
        for _ in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels {
                let x = data[i + c]
                let y = a * (hp[c].y + x - hp[c].x)
                hp[c] = (x, y)
                sum += y * y
            }
            i += channels
            blockSum += Double(sum)
            blockFrames += 1
            if blockFrames >= block { closeBlock(channels: channels) }
        }
    }

    private func closeBlock(channels: Int) {
        // Summed over the channels, like loudness is: a stereo mix counts both sides.
        let ms = blockSum / Double(blockFrames)
        blockSum = 0; blockFrames = 0
        let db = 10 * log10(max(ms, 1e-12))
        if db > -70 {
            histogram[min(139, max(0, Int((db + 70) * 2)))] += 1
            counted += 1
        }
        // Once there's enough to go by (about 12 seconds of sound), head for it.
        if counted >= 30, counted % 5 == 0, let level = integrated() {
            aim = Self.gain(for: level)
            if counted - savedAt >= 150 || savedAt == 0 { save(level); savedAt = counted }
        }
        // Glide: at most a quarter decibel a block, about 0.6 dB a second: too slow to hear as a change.
        if let aim { current += max(-0.25, min(0.25, aim - current)) }
    }

    /// Gated loudness of what's been heard: blocks quieter than 10 dB under the rough level don't count.
    private func integrated() -> Double? {
        func mean(from bin: Int) -> Double? {
            var power = 0.0, n = 0
            for b in bin..<140 where histogram[b] > 0 {
                power += Double(histogram[b]) * pow(10, (Double(b) / 2 - 70 + 0.25) / 10)
                n += histogram[b]
            }
            return n > 0 ? 10 * log10(power / Double(n)) : nil
        }
        guard let rough = mean(from: 0) else { return nil }
        return mean(from: max(0, Int((rough - 10 + 70) * 2)))
    }

    private static func gain(for level: Double) -> Double { max(least, min(most, target - level)) }

    /// On the main thread: this runs with the sound, once a minute, and every settings switch on show listens to what's kept there.
    private func save(_ level: Double) {
        let item = item, show = show
        DispatchQueue.main.async {
            var known = UserDefaults.standard.dictionary(forKey: Self.storeKey) as? [String: Double] ?? [:]
            if let item { known["i/" + item] = level }
            // The show's: moves a little with each episode, so one odd episode doesn't set it for all.
            if let show { known["s/" + show] = known["s/" + show].map { $0 * 0.7 + level * 0.3 } ?? level }
            if known.count > 4000 { known = Dictionary(uniqueKeysWithValues: known.shuffled().prefix(3000).map { ($0.key, $0.value) }) }
            UserDefaults.standard.set(known, forKey: Self.storeKey)
        }
    }
}
