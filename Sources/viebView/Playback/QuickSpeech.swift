import Accelerate
import Foundation

/// Makes the sound ready to be played faster with voices that stay clear.
///
/// The system has two ways of keeping the pitch at higher speeds: one smears the consonants, the other stutters past double speed.
/// This one leaves short pieces of the sound as they are and joins them where the waves fit (all channels at the same places,
/// so nothing wanders between the speakers). The result is then stretched back to its old length, deeper by as much:
/// the renderer plays it faster like a tape, which puts the pitch right again, and the film's times stay what they are.
///
/// Where pieces are joined that don't resemble each other (rain, a crowd, a hiss, the sharp part of an s), they'd cancel each other partly,
/// and all of that would be quieter: it's made up for. And short sounds seem quieter to the ear than long ones, so everything
/// gets a little louder with the speed, the high part of the voices a little more, held under full level.
final class QuickSpeech {
    let rate: Double, channels: Int, sampleRate: Double
    /// Length of a piece, how far apart they're laid, and how far around its place each may be taken from.
    private let piece: Int, hop: Int, reach: Int
    private let window: [Float]

    /// Sound not used up yet, as it came, and its channels together for finding where the waves fit. `base`: its first frame, counted from the start.
    private var input: [Float] = [], mono: [Float] = [], base = 0, received = 0
    private var startTime: Double?
    /// The pieces joined (shorter than the original), from frame `joinedBase` on; its last half piece still waits for the next one.
    private var joined: [Float] = [], joinedBase = 0
    private var tail: [Float] = []
    private var pieces = 0, lastTaken = 0
    private var shelves: [(x: Float, y: Float)]
    private let makeup: Float, treble: Float, pole: Float
    private var given = 0

    init(rate: Double, channels: Int, sampleRate: Double) {
        self.rate = rate; self.channels = channels; self.sampleRate = sampleRate
        // Two waves of a deep voice. Faster, the pieces are shorter, so short sounds aren't skipped.
        let hop = Int(sampleRate * (rate > 2.2 ? 0.009 : 0.011)) / 4 * 4
        self.hop = hop
        piece = hop * 2
        reach = Int(sampleRate * 0.0085) / 4 * 4
        window = (0..<hop).map { 0.5 - 0.5 * cos(.pi * (Float($0) + 0.5) / Float(hop)) }
        shelves = .init(repeating: (0, 0), count: channels)
        let much = Float(min(1, log2(rate) / log2(2.5)))
        makeup = pow(10, 2.4 * much / 20)
        treble = pow(10, 2.6 * much / 20) - 1
        pole = exp(-2 * .pi * 2600 / Float(sampleRate))
    }

    /// Takes the next sound; gives back what's ready, and when it belongs in the film.
    func feed(_ data: UnsafeBufferPointer<Float>, at time: Double) -> (sound: [Float], time: Double)? {
        if startTime == nil { startTime = time }
        input.append(contentsOf: data)
        let frames = data.count / channels
        var sum = [Float](repeating: 0, count: frames)
        if frames > 0 { for c in 0..<channels { vDSP_vadd(sum, 1, data.baseAddress! + c, vDSP_Stride(channels), &sum, 1, vDSP_Length(frames)) } }
        mono.append(contentsOf: sum)
        received += frames
        return take()
    }

    /// The rest, at the end of the sound.
    func finish() -> (sound: [Float], time: Double)? {
        guard startTime != nil else { return nil }
        let end = received
        let silence = [Float](repeating: 0, count: (piece * 2 + reach * 2 + Int(Double(hop) * rate) + 64) * channels)
        input.append(contentsOf: silence); mono.append(contentsOf: [Float](repeating: 0, count: silence.count / channels)); received += silence.count / channels
        guard var rest = take() else { return nil }
        let at = Int(((rest.time - startTime!) * sampleRate).rounded())
        rest.sound.removeLast(max(0, rest.sound.count - max(0, end - at) * channels))
        return rest.sound.isEmpty ? nil : rest
    }

    /// Where the next sound should begin.
    var expected: Double? { startTime.map { $0 + Double(received) / sampleRate } }

    private func take() -> (sound: [Float], time: Double)? {
        join()
        return stretch()
    }

    // MARK: Shorter

    private func join() {
        while true {
            let wanted = Int((Double(pieces * hop) * rate).rounded())
            if pieces == 0 {
                guard received >= piece else { return }
                joined.append(contentsOf: input[0..<(hop * channels)])
                tail = Array(input[(hop * channels)..<(piece * channels)])
                lastTaken = 0; pieces = 1
                continue
            }
            let from = max(wanted - reach, base), to = wanted + reach
            // What would have come next if nothing had been left out: the piece that resembles it most goes on from there.
            let next = lastTaken + hop
            guard received >= max(to, next) + piece else { break }
            let place = best(like: next, from: from, to: to, near: wanted)
            input.withUnsafeBufferPointer { source in
                let start = source.baseAddress! + (place - base) * channels
                // How much the two resemble each other, channel by channel: what they'd lose by cancelling out is put back.
                var alike = [Float](repeating: 1, count: channels)
                for c in 0..<channels {
                    var dot: Float = 0, a: Float = 0, b: Float = 0
                    vDSP_dotpr(tail.withUnsafeBufferPointer { $0.baseAddress! } + c, vDSP_Stride(channels), start + c, vDSP_Stride(channels), &dot, vDSP_Length(hop))
                    vDSP_svesq(tail.withUnsafeBufferPointer { $0.baseAddress! } + c, vDSP_Stride(channels), &a, vDSP_Length(hop))
                    vDSP_svesq(start + c, vDSP_Stride(channels), &b, vDSP_Length(hop))
                    alike[c] = max(0, min(1, dot / ((a * b).squareRoot() + 1e-9)))
                }
                var i = 0
                joined.reserveCapacity(joined.count + hop * channels)
                for f in 0..<hop {
                    let up = window[f], down = 1 - up, both = up * up + down * down, across = 2 * up * down
                    for c in 0..<channels { joined.append((tail[i] * down + start[i] * up) / (both + across * alike[c]).squareRoot()); i += 1 }
                }
                tail.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: start + hop * channels, count: hop * channels) }
            }
            lastTaken = place; pieces += 1
            // What no piece can need any more.
            let done = min(lastTaken + hop, Int((Double(pieces * hop) * rate).rounded()) - reach) - base
            if done > Int(sampleRate / 4) { input.removeFirst(done * channels); mono.removeFirst(done); base += done }
        }
    }

    /// The place between `from` and `to` whose sound resembles most what follows at `next`, with a small liking for the middle.
    private func best(like next: Int, from: Int, to: Int, near: Int) -> Int {
        mono.withUnsafeBufferPointer { all in
            let a = all.baseAddress! + (next - base)
            func likeness(_ place: Int, _ step: Int) -> Float {
                let b = all.baseAddress! + (place - base), n = vDSP_Length(hop / step)
                var dot: Float = 0, power: Float = 0
                vDSP_dotpr(a, vDSP_Stride(step), b, vDSP_Stride(step), &dot, n)
                vDSP_svesq(b, vDSP_Stride(step), &power, n)
                return dot / (power + 1e-6).squareRoot() * (1 - 0.06 * Float(abs(place - near)) / Float(reach))
            }
            var place = near, top = -Float.infinity
            // Roughly first, then exactly around the best.
            for p in stride(from: from, through: to, by: 6) { let l = likeness(p, 3); if l > top { top = l; place = p } }
            let middle = place; top = -.infinity
            for p in max(from, middle - 6)...min(to, middle + 6) { let l = likeness(p, 1); if l > top { top = l; place = p } }
            return place
        }
    }

    /// A little louder, the high part a little more. What goes over full level by that is held back afterwards (`SoundLimit`).
    private func finishing(_ out: inout [Float]) {
        // It's played faster than this: what's high for the ear is lower here.
        let pole = pow(self.pole, Float(1 / rate))
        out.withUnsafeMutableBufferPointer { p in
            var i = 0
            while i < p.count {
                for c in 0..<channels {
                    let x = p[i + c], y = pole * (shelves[c].y + x - shelves[c].x)
                    shelves[c] = (x, y)
                    p[i + c] = (x + y * treble) * makeup
                }
                i += channels
            }
        }
    }

    // MARK: Back to its length

    private static let taps = 24, phases = 512
    private static let filter: [Float] = {
        var all: [Float] = []
        for phase in 0...phases {
            let shift = Double(phase) / Double(phases)
            var row: [Double] = (0..<taps).map { i in
                let x = Double(i - taps / 2 + 1) - shift, w = x / Double(taps / 2)
                let sinc = abs(x) < 1e-9 ? 0.95 : sin(.pi * x * 0.95) / (.pi * x)
                return abs(w) >= 1 ? 0 : sinc * (0.42 + 0.5 * cos(.pi * w) + 0.08 * cos(2 * .pi * w))
            }
            let sum = row.reduce(0, +); row = row.map { $0 / sum }
            all += row.map(Float.init)
        }
        return all
    }()

    private func stretch() -> (sound: [Float], time: Double)? {
        let taps = Self.taps, half = taps / 2, available = joinedBase + joined.count / channels
        // The last frame that has enough sound after it.
        let last = Int((Double(available - half - 1) * rate).rounded(.down))
        guard last > given, let startTime else { return nil }
        let count = last - given, first = given
        var out = [Float](repeating: 0, count: count * channels)
        out.withUnsafeMutableBufferPointer { out in joined.withUnsafeBufferPointer { joined in Self.filter.withUnsafeBufferPointer { filter in
            for j in 0..<count {
                let at = Double(first + j) / rate, whole = Int(at)
                let row = filter.baseAddress! + Int(((at - Double(whole)) * Double(Self.phases)).rounded()) * taps
                let begin = whole - half + 1 - joinedBase
                if begin >= 0 {
                    for c in 0..<channels { vDSP_dotpr(joined.baseAddress! + begin * channels + c, vDSP_Stride(channels), row, 1, out.baseAddress! + j * channels + c, vDSP_Length(taps)) }
                } else {
                    for c in 0..<channels { var sum: Float = 0; for t in max(0, -begin)..<taps { sum += joined[(begin + t) * channels + c] * row[t] }; out[j * channels + c] = sum }
                }
            }
        } } }
        given = last
        finishing(&out)
        let done = Int(Double(given) / rate) - half - joinedBase
        if done > 4096 { joined.removeFirst(done * channels); joinedBase += done }
        return (out, startTime + Double(first) / sampleRate)
    }
}
