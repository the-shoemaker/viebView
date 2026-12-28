import Accelerate
import Foundation

/// The sound of whole episodes in short (see `SoundPrint`), noted while they're watched. A recap is made of scenes from earlier episodes:
/// where the beginning of an episode sounds like one place after another of those before it, that's the recap.
/// About 120 kB an episode. Nothing but which bands of sound got louder is kept: nobody can listen to it.
final class SoundPast: @unchecked Sendable {
    /// One episode in one language: where its file lies, and its place among the show's.
    struct Page: Equatable, Sendable {
        var show: String, order: Int, item: String, language: String
        fileprivate var name: String { String(format: "%08d-", order) + item + ending }
        fileprivate var ending: String { "." + language + ".sound" }
        fileprivate func isAfter(_ name: String) -> Bool { name.hasSuffix(ending) && name.prefix(8) < String(format: "%08d", order) }
    }

    private let lock = NSLock()
    private let folder: URL
    private let files = DispatchQueue(label: "sound past", qos: .utility)
    private var page: Page?
    private var values: [UInt32] = []
    /// 0: not heard, 1: too quiet to tell, 2: heard.
    private var states: [UInt8] = []
    private var unsaved = 0
    private var printer: SoundPrinter?, at = 0, expected = -1.0, wait = 0
    private var filter: [Float] = [], left: [Float] = [], filterRate = 0

    init(folder: URL) { self.folder = folder }

    /// What's heard from now on belongs to this one; nil: to nothing worth keeping.
    func begin(_ new: Page?) {
        lock.withLock {
            guard new != page else { return }
            saveLocked()
            page = new; values = []; states = []; unsaved = 0; printer = nil; expected = -1
        }
    }
    func save() { lock.withLock { saveLocked() } }

    /// Decoded sound: interleaved, `channels` per frame, the first at `start` seconds.
    func hear(_ data: UnsafeBufferPointer<Float>, frames: Int, channels: Int, rate: Int, at start: Double) {
        guard frames > 0, channels > 0, start.isFinite, start >= 0, start < 5 * 3600 else { return }
        lock.lock(); defer { lock.unlock() }
        guard page != nil, rate % Int(SoundPrint.sampleRate) == 0 else { return }
        let fewer = rate / Int(SoundPrint.sampleRate)
        if filterRate != rate {
            filterRate = rate
            // Nothing above 3.6 kHz: at 8000 values a second it would come back as something else.
            let taps = 8 * fewer + 1, middle = Double(taps - 1) / 2, cut = 3600 / Double(rate)
            filter = (0..<taps).map { i in
                let x = Double(i) - middle, sinc = x == 0 ? 2 * cut : sin(2 * .pi * cut * x) / (.pi * x)
                return Float(sinc * (0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(taps - 1))))
            }
            printer = nil
        }
        // After a jump, and wherever the sound has a hole, on the same raster: value n always begins at n steps.
        if printer == nil || abs(start - expected) > 0.02 {
            at = Int((start / SoundPrint.step).rounded(.up))
            wait = Int(((Double(at) * SoundPrint.step - start) * Double(rate)).rounded())
            printer = SoundPrinter(start: Double(at) * SoundPrint.step)
            left = []
        }
        expected = start + Double(frames) / Double(rate)
        var from = 0
        if wait > 0 { from = min(wait, frames); wait -= from }
        guard from < frames else { return }
        var mono = [Float](repeating: 0, count: frames - from)
        for i in 0..<mono.count {
            let f = (i + from) * channels
            mono[i] = switch channels {
            case 1: data[f]
            case 2..<6: (data[f] + data[f + 1]) * 0.5
            default: (data[f] + data[f + 1]) * 0.35 + data[f + 2] * 0.5 + (data[f + 4] + data[f + 5]) * 0.2
            }
        }
        left += mono
        let count = (left.count - filter.count) / fewer
        guard count > 0 else { return }
        var out = [Float](repeating: 0, count: count)
        vDSP_desamp(left, vDSP_Stride(fewer), filter, &out, vDSP_Length(count), vDSP_Length(filter.count))
        left.removeFirst(count * fewer)
        out.withUnsafeBufferPointer { printer?.feed($0) }
        guard let new = printer?.take(), !new.values.isEmpty else { return }
        let end = at + new.values.count
        if end > values.count { values += [UInt32](repeating: 0, count: end - values.count); states += [UInt8](repeating: 0, count: end - states.count) }
        for i in 0..<new.values.count { values[at + i] = new.values[i]; states[at + i] = new.silent[i] ? 1 : 2 }
        at = end; unsaved += new.values.count
        // Now and then, should the app be ended in the middle.
        if Double(unsaved) * SoundPrint.step > 300 { saveLocked() }
    }

    private func saveLocked() {
        guard let page, Double(unsaved) * SoundPrint.step > 20 else { return }
        unsaved = 0
        files.async { [folder, values, states] in
            let dir = folder.appendingPathComponent(page.show), file = dir.appendingPathComponent(page.name)
            var values = values, states = states
            // Watched in two goes: together they're the whole.
            if let (old, had) = Self.read(file) {
                if old.count > values.count { values += [UInt32](repeating: 0, count: old.count - values.count); states += [UInt8](repeating: 0, count: old.count - states.count) }
                for i in old.indices where states[i] == 0 { values[i] = old[i]; states[i] = had[i] }
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? (values.withUnsafeBytes { Data($0) } + Data(states)).write(to: file, options: .atomic)
            Self.trim(folder)
        }
    }
    private static func read(_ file: URL) -> ([UInt32], [UInt8])? {
        guard let data = try? Data(contentsOf: file), !data.isEmpty, data.count % 5 == 0 else { return nil }
        let n = data.count / 5
        return (data.prefix(n * 4).withUnsafeBytes { raw in (0..<n).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) } }, [UInt8](data.suffix(n)))
    }
    /// The last eighty episodes.
    private static func trim(_ folder: URL) {
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "sound" }
        guard files.count > 80 else { return }
        let old = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }.sorted { $0.1 < $1.1 }
        for (file, _) in old.prefix(files.count - 80) { try? FileManager.default.removeItem(at: file) }
    }

    /// The episodes before this one, the nearest first, as far as they were watched here.
    func before(_ page: Page, most: Int = 6) -> [SoundPrint] {
        files.sync {
            let dir = folder.appendingPathComponent(page.show)
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter(page.isAfter).sorted().suffix(most)
            return names.reversed().compactMap { Self.read(dir.appendingPathComponent($0)) }.map { SoundPrint(start: 0, values: $0.0, silent: $0.1.map { $0 != 2 }) }
        }
    }
    func hasAny(before page: Page) -> Bool {
        let dir = folder.appendingPathComponent(page.show)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).contains(where: page.isAfter)
    }
}

/// Finds the recap at the beginning of an episode.
enum Recap {
    /// Seconds of the beginning that are looked at. A recap lasts three minutes at most and comes after a studio's sign at the latest.
    static let reach = 270.0
    /// The scenes are cut to a different raster than when they were noted: with four of them, one is never more than a sixtieth of a second off.
    static let rasters = 4

    static func printers() -> [(printer: SoundPrinter, skip: Int)] {
        (0..<rasters).map { k in let skip = k * SoundPrint.hop / rasters; return (SoundPrinter(start: Double(skip) / SoundPrint.sampleRate), skip) }
    }

    /// `isSign`: in several of the others as well, or at the very beginning of one: title music or a studio's sign, not a scene.
    struct Scene: Equatable, Sendable { var here: ClosedRange<Double>, there: Double, episode: Int, isSign = false }

    /// `opening`: the beginning in several rasters; `past`: whole episodes before it.
    static func scenes(_ opening: [SoundPrint], _ past: [SoundPrint]) -> [Scene] {
        let lock = NSLock()
        var all: [(SoundPrint.Shared, Int)] = []
        DispatchQueue.concurrentPerform(iterations: opening.count * past.count) { i in
            let found = opening[i % opening.count].all(with: past[i / opening.count], least: 1.6)
            lock.withLock { all += found.map { ($0, i / opening.count) } }
        }
        all.sort { $0.0.length * ($0.0.likeness - 0.55) > $1.0.length * ($1.0.likeness - 0.55) }
        var scenes: [Scene] = []
        for (one, episode) in all {
            let here = one.here...(one.here + one.length)
            if !scenes.contains(where: { $0.here.overlaps(here) }) { scenes.append(Scene(here: here, there: one.there, episode: episode)) }
        }
        for i in scenes.indices {
            let here = scenes[i].here, length = here.upperBound - here.lowerBound
            // Not counting where the others may have had it in a recap of their own.
            let also = Set(all.filter { one, _ in one.there > 90 && min(one.here + one.length, here.upperBound) - max(one.here, here.lowerBound) > min(one.length, length) * 0.6 }.map(\.1))
            scenes[i].isSign = scenes[i].there < 20 || also.count > 1
        }
        return scenes.sorted { $0.here.lowerBound < $1.here.lowerBound }
    }

    /// From where to where. `intro`: where the title sequence begins, if that's known.
    static func find(_ opening: [SoundPrint], _ past: [SoundPrint], intro: Double?) -> ClosedRange<Double>? {
        let scenes = scenes(opening, past)
        let signs = scenes.filter(\.isSign).map(\.here.lowerBound)
        var recap: [Scene] = []
        for scene in scenes where !scene.isSign && scene.here.lowerBound < intro ?? .infinity {
            if let last = recap.last { if scene.here.lowerBound - last.here.upperBound > 25 { break } } else if scene.here.lowerBound > 60 { return nil }
            recap.append(scene)
        }
        // From one place only it's the last scene told on, or a tune the show uses again.
        var places: [Scene] = []
        for scene in recap where !places.contains(where: { $0.episode == scene.episode && abs(($0.there - $0.here.lowerBound) - (scene.there - scene.here.lowerBound)) < 5 }) { places.append(scene) }
        guard places.count >= 3, let first = recap.first, let last = recap.last else { return nil }
        let length = last.here.upperBound - first.here.lowerBound, alike = recap.reduce(0) { $0 + $1.here.upperBound - $1.here.lowerBound }
        guard length > 12, length < 200, alike / length > 0.2 else { return nil }
        // Up to the end of the last scene known, so nothing new is ever skipped; a little further only if the titles or a sign come right then.
        let end = ([intro].compactMap { $0 } + signs).filter { $0 >= last.here.upperBound - 1 && $0 < last.here.upperBound + 12 }.min() ?? last.here.upperBound
        return (first.here.lowerBound < 25 ? 0 : first.here.lowerBound - 4)...end
    }
}
