import Accelerate
import Foundation

/// The sound of a stretch of film in very short: 32 yes-or-no answers, eight times a second, about how it changes from band to band.
/// The same music gives the same answers whatever the file's format or volume, so two episodes' prints show where they share a title sequence.
struct SoundPrint: Codable, Sendable {
    static let sampleRate = 8000.0
    static let window = 2048, hop = 1024
    /// Seconds from one value to the next.
    static let step = Double(hop) / sampleRate

    /// Where it begins in the film.
    var start = 0.0
    var values: [UInt32] = []
    /// Too quiet to tell anything.
    var silent: [Bool] = []
    var length: Double { Double(values.count) * Self.step }

    /// A stretch both have.
    struct Shared: Equatable, Sendable {
        /// Seconds in the film of either.
        var here: Double, there: Double, length: Double
        /// How many of the answers are the same: a half is chance.
        var likeness: Double
    }

    /// The longest stretch both share, if there's one of at least `least` seconds.
    func shared(with other: SoundPrint, least: Double) -> Shared? { all(with: other, least: least).first }

    /// Every way of laying one over the other that has a long enough stretch alike, the longest first.
    func all(with other: SoundPrint, least: Double) -> [Shared] {
        let a = values, b = other.values, need = max(Int(least / Self.step), 8)
        guard a.count >= need, b.count >= need else { return [] }
        var found: [Shared] = []
        for offset in (need - b.count)...(a.count - need) {
            let from = max(0, offset), to = min(a.count, b.count + offset)
            guard to - from >= need else { continue }
            // Of 32 answers about 15 differ by chance, 5 to 11 in the same music with a voice over it or mixed another way. Each value counts
            // for or against, so both ends come out where it begins to be alike, and a word or a bang in between doesn't cut it in two.
            var sum: Float = 0, top: Float = 0, first = from, last = from, alike = 0, topAlike = 0
            func close() {
                guard top > Float(need) * 1.2, last - first + 1 >= need else { return }
                let quiet = (first...last).count { silent[$0] }
                guard Double(quiet) < Double(last - first) * 0.4 else { return }
                found.append(Shared(here: start + Double(first) * Self.step, there: other.start + Double(first - offset) * Self.step,
                                    length: Double(last - first + 1) * Self.step, likeness: 1 - Double(topAlike) / Double((last - first + 1) * 32)))
            }
            a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in
                for i in from..<to {
                    let d = silent[i] && other.silent[i - offset] ? 13 : (a[i] ^ b[i - offset]).nonzeroBitCount
                    if sum <= 0 { sum = 0; top = 0; first = i; last = i; alike = 0; topAlike = 0 }
                    sum += 12.8 - Float(d); alike += d
                    if sum > top { top = sum; last = i; topAlike = alike }
                    // Unlike for three or four seconds: over.
                    else if top - sum > 60 { close(); sum = 0; top = 0 }
                }
            } }
            if top > 0 { close() }
        }
        return found.sorted { $0.length > $1.length }
    }
}

/// Makes a print from sound as it's decoded.
final class SoundPrinter {
    private(set) var print = SoundPrint()
    private var samples: [Float] = []
    private var last: [Float]?
    private let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    private var hann = [Float](repeating: 0, count: SoundPrint.window)
    /// From 300 to 3400 Hz, each a little wider than the one before.
    private let edges: [Int] = (0...33).map { Int((300 * pow(3400.0 / 300, Double($0) / 33) / SoundPrint.sampleRate * Double(SoundPrint.window)).rounded()) }

    init(start: Double = 0) { print.start = start; vDSP_hann_window(&hann, vDSP_Length(SoundPrint.window), Int32(vDSP_HANN_NORM)) }
    deinit { vDSP_destroy_fftsetup(setup) }

    /// What's new since the last time, for whoever keeps it elsewhere.
    func take() -> SoundPrint {
        defer { print.start += print.length; print.values = []; print.silent = [] }
        return print
    }

    /// One channel, 8000 a second.
    func feed(_ new: UnsafeBufferPointer<Float>) {
        samples.append(contentsOf: new)
        var at = 0
        while samples.count - at >= SoundPrint.window { take(at); at += SoundPrint.hop }
        samples.removeFirst(at)
    }

    private func take(_ at: Int) {
        let n = SoundPrint.window
        var part = [Float](repeating: 0, count: n)
        samples.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + at, 1, hann, 1, &part, 1, vDSP_Length(n)) }
        var real = [Float](repeating: 0, count: n / 2), imaginary = real, power = real
        real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            part.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2)) }
            vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
            vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
        } }
        var bands = [Float](repeating: 0, count: 33), total: Float = 0
        for b in 0..<33 { var sum: Float = 0; vDSP_sve(Array(power[edges[b]..<max(edges[b + 1], edges[b] + 1)]), 1, &sum, vDSP_Length(max(edges[b + 1] - edges[b], 1))); bands[b] = log(sum + 1e-9); total += sum }
        defer { last = bands }
        var bits: UInt32 = 0
        if let last { for b in 0..<32 where (bands[b + 1] - bands[b]) - (last[b + 1] - last[b]) > 0 { bits |= 1 << UInt32(b) } }
        print.values.append(bits)
        print.silent.append(total < 0.02)
    }
}
