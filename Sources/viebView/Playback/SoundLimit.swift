import Foundation

/// Turns a block of sound up or down and keeps it under full level without a trace: the change in level goes evenly across the block
/// (a step would click), and before a peak that would be too loud the level goes down within a few milliseconds and comes back slowly.
/// Surround sound mixed down to two channels needs it: together, the channels easily go past what a speaker can be given.
final class SoundLimit {
    static let top: Float = 0.95
    /// Frames per step, a millisecond; how much of the way back up it goes in one.
    private let step = 48, back: Float = 0.006
    private var gain: Float?, held: Float = 1

    func reset() { gain = nil; held = 1 }

    func apply(_ sound: UnsafeMutablePointer<Float>, frames: Int, channels: Int, gain wanted: Float) {
        guard frames > 0 else { return }
        let from = gain ?? wanted
        gain = wanted
        if from != 1 || wanted != 1 {
            let slope = (wanted - from) / Float(frames)
            for f in 0..<frames { let g = from + slope * Float(f + 1); for c in 0..<channels { sound[f * channels + c] *= g } }
        }
        let steps = (frames + step - 1) / step
        var need = [Float](repeating: 1, count: steps), quiet = held >= 1
        for s in 0..<steps {
            var top: Float = 0
            for i in (s * step * channels)..<(min(frames, (s + 1) * step) * channels) { top = max(top, abs(sound[i])) }
            if top > Self.top { need[s] = Self.top / top; quiet = false }
        }
        if quiet { return }
        // Down in time: each step may only be so far above what comes next.
        for s in stride(from: steps - 2, through: 0, by: -1) { need[s] = min(need[s], need[s + 1] + 0.12) }
        for s in 0..<steps {
            let next = s + 1 < steps ? min(need[s], need[s + 1]) : need[s]
            let end = min(next, held + (1 - held) * back + 0.0002, 1)
            let first = s * step, count = min(frames, first + step) - first
            for f in 0..<count {
                let g = held + (end - held) * Float(f + 1) / Float(count)
                for c in 0..<channels {
                    var v = sound[(first + f) * channels + c] * g
                    // Only where a block begins with a peak nobody could see coming.
                    if abs(v) > Self.top { v = (v < 0 ? -1 : 1) * (Self.top + 0.05 * tanhf((abs(v) - Self.top) / 0.05)) }
                    sound[(first + f) * channels + c] = v
                }
            }
            held = end
        }
    }
}
