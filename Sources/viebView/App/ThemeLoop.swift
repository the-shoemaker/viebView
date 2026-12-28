import AVFoundation

/// A theme made ready to go round: the silence before and after it is taken off, it dies away at its end, rests for a breath and comes
/// in again softly. Most themes on servers are cut out of a longer piece and stop somewhere in the middle: joined to the beginning
/// without a seam, as this once did, the music jumped from there to its start, which sounded like a mistake.
enum ThemeLoop {
    /// How long it takes to die away, to rest, and to come in again.
    static let out = 4.0, rest = 1.2, back = 0.9
    /// Longer ones are played as they are, and turned down in time by the player: made ready they'd take a lot of memory.
    static let longest = 300.0

    /// The sound as a WAV file, or nothing if it can't be read.
    static func make(_ data: Data) async -> Data? {
        await Task.detached(priority: .utility) { () -> Data? in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            guard (try? data.write(to: file)) != nil, let source = try? AVAudioFile(forReading: file) else { return nil }
            let format = source.processingFormat, channels = Int(format.channelCount), rate = format.sampleRate
            guard source.length > Int64(rate), Double(source.length) / rate < longest, (1...2).contains(channels),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(source.length)),
                  (try? source.read(into: buffer)) != nil, let sound = buffer.floatChannelData else { return nil }
            let frames = Int(buffer.frameLength)
            guard let range = heard(sound, channels: channels, frames: frames, rate: rate) else { return nil }
            // A very short one is mostly left as it is.
            let count = range.count, out = min(Int(Self.out * rate), count / 4), back = min(Int(Self.back * rate), count / 8), rest = Int(Self.rest * rate)
            var pcm = [Int16](repeating: 0, count: (count + rest) * channels)
            for f in 0..<count {
                var level: Float = 1
                // Straight in loudness as it's heard: gently at first, and nothing left to click at the end.
                if f < back { level = sin(Float(f) / Float(back) * .pi / 2) }
                if f >= count - out { let left = Float(count - f) / Float(out); level *= left * left * (3 - 2 * left) }
                for c in 0..<channels { pcm[f * channels + c] = Int16(max(-1, min(1, sound[c][range.lowerBound + f] * level)) * 32767) }
            }
            var data = Data(capacity: 44 + pcm.count * 2)
            header(&data, frames: count + rest, channels: channels, rate: Int(rate))
            pcm.withUnsafeBytes { data.append(contentsOf: $0) }
            return data
        }.value
    }

    /// Without the quiet at both ends. Themes that die away are cut once hardly anything is left of them: the pause would be longer than the breath a listener expects.
    private static func heard(_ sound: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int, rate: Double) -> Range<Int>? {
        let step = Int(rate / 100)
        var levels: [Float] = []
        for start in stride(from: 0, to: frames - step, by: step) {
            var sum: Float = 0
            for c in 0..<channels { for f in start..<(start + step) { sum += sound[c][f] * sound[c][f] } }
            levels.append((sum / Float(step * channels)).squareRoot())
        }
        guard let top = levels.max(), top > 0.002 else { return nil }
        let first = levels.firstIndex { $0 > top * 0.003 } ?? 0
        let last = levels.lastIndex { $0 > top * 0.012 } ?? levels.count - 1
        let from = max(0, first * step - step), to = min(frames, (last + 2) * step)
        return to - from > Int(rate) ? from..<to : nil
    }

    private static func header(_ out: inout Data, frames: Int, channels: Int, rate: Int) {
        func four(_ s: String) { out.append(contentsOf: s.utf8) }
        func n32(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { out.append(contentsOf: $0) } }
        func n16(_ n: Int) { withUnsafeBytes(of: UInt16(n).littleEndian) { out.append(contentsOf: $0) } }
        let bytes = frames * channels * 2
        four("RIFF"); n32(36 + bytes); four("WAVE"); four("fmt "); n32(16); n16(1); n16(channels); n32(rate); n32(rate * channels * 2); n16(channels * 2); n16(16); four("data"); n32(bytes)
    }
}
