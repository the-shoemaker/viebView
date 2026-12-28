import Foundation

/// Where intros and credits are, when the server of whoever is watching doesn't say.
///
/// A Plex server tells its times only to some accounts: the owner sees a Skip Intro button, someone else in the family doesn't, for the same
/// episode. And some title sequences it never finds. So, in this order: what the server says; what it said to anyone else who watches here;
/// and otherwise by ear, as the server does it too: episodes of a season share their title music, so that's where they sound the same.
/// It's kept for everyone who uses the app on this device.
@MainActor final class SkipFinder {
    static let shared = SkipFinder()

    private struct Known: Codable {
        var markers: [Marker] = []
        /// Another cut of the episode has them somewhere else.
        var seconds: Double
        /// How often it was listened to without finding everything.
        var tries = 0
        var at = Date()
        /// A scene seen in the last credits: where it begins, and where it ends if more credits follow it.
        var sceneAt: Double? = nil
        var sceneEnd: Double? = nil
        /// How many earlier episodes there were to compare with when no recap was found.
        var recapTries: Int? = nil
    }
    private struct Heard: Codable { var episode: String; var head: SoundPrint?; var tail: SoundPrint? }

    private var known: [String: Known] = [:]
    /// The sound of the last few episodes of a season, for comparing the next one with.
    private var heard: [String: [Heard]] = [:]
    private var seasons: [String] = []
    private let folder = Storage.folder(AppInfo.isDemo ? "Demo-Skips" : "Skips")

    /// What was watched here, by its sound: recaps are made of it.
    let past = SoundPast(folder: Storage.folder(AppInfo.isDemo ? "Demo-Heard" : "Heard"))
    static func page(_ item: Item, _ language: String?) -> SoundPast.Page? {
        guard item.kind == .episode, let show = item.showID, let season = item.parentIndex, let episode = item.index, season > 0, isOn, PlaybackPrefs.recapSkip != .off else { return nil }
        return .init(show: Storage.fileName((item.server ?? "") + "/" + show), order: season * 10000 + episode, item: Storage.fileName(item.id), language: Languages.canonical(language) ?? "und")
    }
    /// Dubbed scenes only sound like themselves in the same language, and which one a file has first differs from one to the next.
    private static func language(_ item: Item) -> String? { item.media.first?.part?.streams.first { $0.kind == .audio }?.language }
    /// The beginnings of the episodes started last or next, ready for comparing.
    private var openings: [(item: String, prints: [SoundPrint])] = []
    private func opening(_ item: Item, _ place: SkipListener.Place, _ pace: Pace) async -> [SoundPrint]? {
        let key = item.id + " " + (place.language ?? "")
        if let kept = openings.first(where: { $0.item == key }) { return kept.prints }
        guard let prints = await SkipListener.opening(place, pace: pace), !pace.isCancelled else { return nil }
        openings = openings.suffix(3) + [(key, prints)]
        return prints
    }

    private init() {
        if let data = try? Data(contentsOf: folder.appendingPathComponent("known.json")), let kept = try? JSONDecoder().decode([String: Known].self, from: data) { known = kept }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("heard.json")), let kept = try? JSONDecoder().decode([String: [Heard]].self, from: data) { heard = kept; seasons = Array(kept.keys) }
    }

    static var isOn: Bool { UserDefaults.standard.object(forKey: "findsSkips") as? Bool ?? true }

    /// What's known without asking anyone, added to what the server said.
    func complete(_ markers: [Marker], of item: Item, seconds: Double) -> [Marker] {
        guard let kept = known[item.id], abs(kept.seconds - seconds) < 3 else { return markers }
        return Self.past(Self.together(markers, kept.markers), scene: kept.sceneAt, to: kept.sceneEnd)
    }
    /// The last credits end where the scene in them begins; if more credits follow it, those are the last.
    private static func past(_ markers: [Marker], scene at: Double?, to end: Double?) -> [Marker] {
        guard let at, let i = markers.indices.filter({ markers[$0].kind == .credits }).max(by: { markers[$0].start < markers[$1].start }),
              markers[i].start < at - 5, markers[i].end > at else { return markers }
        var all = markers, after = markers[i]
        all[i].end = at
        all[i].isFinal = false
        all[i].isSeen = true
        if let end, end < after.end - 5 { after.start = end; all.insert(after, at: i + 1) }
        return all
    }
    private static func together(_ first: [Marker], _ second: [Marker]) -> [Marker] {
        first + second.filter { new in !first.contains { $0.kind == new.kind } }
    }
    private static func isDone(_ markers: [Marker]) -> Bool { markers.contains { $0.kind == .intro } && markers.contains { $0.kind == .credits } }

    private func keep(_ markers: [Marker], of item: Item, seconds: Double, tried: Bool = false) {
        guard seconds > 0 else { return }
        var one = known[item.id] ?? Known(seconds: seconds)
        if abs(one.seconds - seconds) >= 3 { one = Known(seconds: seconds) }
        one.markers = Self.together(markers, one.markers)
        if tried { one.tries += 1 }
        one.at = Date()
        known[item.id] = one
        if known.count > 4000 { for (key, _) in known.sorted(by: { $0.value.at < $1.value.at }).prefix(500) { known[key] = nil } }
        write(known, "known.json")
    }
    private func write<T: Encodable & Sendable>(_ what: T, _ name: String) {
        let file = folder.appendingPathComponent(name)
        Task.detached(priority: .utility) { try? JSONEncoder().encode(what).write(to: file, options: .atomic) }
    }

    /// Finds what's missing. `ahead`: for the episode after the one that's playing. `tell` hears of everything as soon as it's there.
    func find(_ item: Item, has: [Marker], client: any VideoClient, episodes: @MainActor () async -> [Item], pace: Pace, language: String? = nil, ahead: Bool = false, tell: @MainActor ([Marker]) -> Void) async {
        guard let media = item.media.first, let seconds = (media.duration ?? item.duration).map({ $0 / 1000 }), seconds > 120 else { return }
        var have = complete(has, of: item, seconds: seconds)
        let language = Languages.canonical(language ?? Self.language(item))
        func add(_ new: [Marker], tried: Bool = false) {
            let more = Self.together(have, new)
            keep(more, of: item, seconds: seconds, tried: tried)
            if more != have { have = more; tell(more) }
        }
        if !has.isEmpty { add([]) }
        if !have.contains(where: { $0.kind == .recap }), let recap = await recap(item, seconds, client, language: language, intro: have.first { $0.kind == .intro }?.start, pace: pace, ahead: ahead) { add([recap]) }
        guard !Self.isDone(have), !Task.isCancelled else { return }

        add(await asked(item))
        guard !Self.isDone(have), !Task.isCancelled, Self.isOn, item.kind == .episode, (item.parentIndex ?? 1) > 0, (known[item.id]?.tries ?? 0) < 2 else { return }
        guard let mine = Self.place(item, client, language), Self.mayListen(mine) else {
            if AppInfo.isDriven { print("SKIPS not listening to it:", media.bitrate ?? 0, "kbit/s, the connection", Throughput.shared.bitsPerSecond.map { Int($0 / 1000) } ?? -1) }
            return
        }

        // The one before it is the best to compare with; at the start of a season the one after.
        let all = await episodes().filter { $0.parentIndex == item.parentIndex }
        guard let i = all.firstIndex(where: { $0.id == item.id || $0.index == item.index }) else { return }
        let season = (item.server ?? "") + "/" + (item.showID ?? item.ratingKey) + "/\(item.parentIndex ?? 0)"
        let near = (i > 0 ? [all[i - 1]] : []) + (i + 1 < all.count ? [all[i + 1]] : [])
        let before = (heard[season] ?? []).filter { $0.episode != item.id }
        var other: SkipListener.Place?
        func neighbour() async -> SkipListener.Place? {
            if let other { return other }
            for one in near { if let full = try? await client.item(one.ratingKey), let place = Self.place(full, client, language), Self.mayListen(place) { other = place; return place } }
            return nil
        }

        var mineHeard = Heard(episode: item.id)
        if !have.contains(where: { $0.kind == .intro }), PlaybackPrefs.introSkip != .off {
            let prints = before.compactMap(\.head)
            let result = await SkipListener.listen(.head, to: mine, comparing: prints, or: prints.isEmpty ? await neighbour() : nil, pace: pace)
            guard !Task.isCancelled, !pace.isCancelled else { return }
            mineHeard.head = result.print
            if let other, let print = result.other { remember(Heard(episode: other.id, head: print), season) }
            if let found = result.found { add([Marker(kind: .intro, start: found.here, end: found.here + found.length)]) }
        }
        if !have.contains(where: { $0.kind == .credits }), PlaybackPrefs.creditsSkip != .off || PlaybackPrefs.upNextAtCredits {
            let prints = before.compactMap(\.tail)
            let result = await SkipListener.listen(.tail, to: mine, comparing: prints, or: prints.isEmpty ? await neighbour() : nil, pace: pace)
            guard !Task.isCancelled, !pace.isCancelled else { return }
            mineHeard.tail = result.print
            if let other, let print = result.other { remember(Heard(episode: other.id, tail: print), season) }
            // Only the last few seconds alike is a studio's sign: the end itself is known without it.
            if let found = result.found, found.here < seconds - 30 {
                let end = found.here + found.length, last = end > seconds - 25
                add([Marker(kind: .credits, start: found.here, end: last ? seconds : end, isFinal: last, isHeard: true)])
            }
        }
        remember(mineHeard, season)
        // Without anything heard it wasn't a try: the connection broke off.
        add([], tried: mineHeard.head != nil || mineHeard.tail != nil)
    }

    #if os(macOS)
    /// For tests: the whole of it noted without playing it.
    func pretendHeard(_ item: Item, _ client: any VideoClient, _ language: String? = nil) async {
        let language = Languages.canonical(language ?? Self.language(item))
        guard let page = Self.page(item, language), let place = Self.place(item, client, language) else { return }
        let past = past
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                past.begin(page)
                var at = 0.0
                SkipListener.hear(place, .all, Pace(), sound: { past.hear($0, frames: $0.count, channels: 1, rate: 8000, at: at); at += Double($0.count) / 8000 }) { _, _ in false }
                past.begin(nil)
                done.resume()
            }
        }
    }
    #endif

    /// Its beginning, against the episodes watched here before it. For the one after the one playing the beginning is only made ready:
    /// what it's compared with is just being watched.
    private func recap(_ item: Item, _ seconds: Double, _ client: any VideoClient, language: String?, intro: Double?, pace: Pace, ahead: Bool) async -> Marker? {
        guard let page = Self.page(item, language), let place = Self.place(item, client, language), Self.mayListen(place) else { return nil }
        let past = past
        if ahead { _ = await opening(item, place, pace); return nil }
        guard past.hasAny(before: page) else { return nil }
        let before = await Task.detached(priority: .userInitiated) { past.before(page) }.value
        let old = known[item.id].flatMap { abs($0.seconds - seconds) < 3 ? $0.recapTries : nil }
        guard !before.isEmpty, before.count > old ?? 0, let opening = await opening(item, place, pace), !Task.isCancelled else { return nil }
        let found = await Task.detached(priority: .userInitiated) { Recap.find(opening, before, intro: intro) }.value
        if AppInfo.isDriven { print("SKIPS recap of", item.episodeLabel ?? "", "with", before.count, "before it, intro", intro ?? -1, found.map { String(format: "%.1f-%.1f", $0.lowerBound, $0.upperBound) } ?? "none") }
        guard let found else {
            var one = known[item.id] ?? Known(seconds: seconds)
            one.recapTries = before.count
            known[item.id] = one
            write(known, "known.json")
            return nil
        }
        return Marker(kind: .recap, start: found.lowerBound, end: found.upperBound, isHeard: true)
    }

    /// A scene seen in the last credits (see `SceneSpotter`): kept, so it's known from the start next time.
    func spotted(_ item: Item, seconds: Double, scene: ClosedRange<Double>) {
        var one = known[item.id] ?? Known(seconds: seconds)
        if abs(one.seconds - seconds) >= 3 { one = Known(seconds: seconds) }
        one.sceneAt = scene.lowerBound.rounded()
        one.sceneEnd = scene.upperBound < seconds - 1 ? scene.upperBound.rounded() : nil
        one.at = Date()
        known[item.id] = one
        write(known, "known.json")
    }

    private func remember(_ new: Heard, _ season: String) {
        guard new.head != nil || new.tail != nil else { return }
        var list = heard[season] ?? []
        if let i = list.firstIndex(where: { $0.episode == new.episode }) { if new.head != nil { list[i].head = new.head }; if new.tail != nil { list[i].tail = new.tail } } else { list.append(new) }
        heard[season] = Array(list.suffix(4))
        seasons.removeAll { $0 == season }; seasons.append(season)
        while seasons.count > 30 { heard[seasons.removeFirst()] = nil }
        write(heard, "heard.json")
    }

    /// For a test: asks as if whoever is watching were someone else here.
    var asksMeToo = false
    /// The times only, of the same episode on the same server, as told to the others who watch on this device.
    private func asked(_ item: Item) async -> [Marker] {
        guard let server = item.server, !AppInfo.isDemo, let here = LibraryStore.shared.client(server), here.kind == .plex else { return [] }
        for person in People.shared.all where asksMeToo || !People.shared.isMe(person) {
            guard let kept = Keychain.read(Whose.key("plexServers", of: person.id)).flatMap({ try? JSONDecoder().decode([MediaServer].self, from: Data($0.utf8)) }),
                  let theirs = kept.first(where: { $0.id == server }) else { continue }
            let client = PlexClient(baseURL: here.baseURL, token: theirs.token, serverID: server)
            if let found = await first(within: 6, { try? await client.markers(of: item.ratingKey) }), !found.isEmpty { return found }
        }
        return []
    }

    static func place(_ item: Item, _ client: any VideoClient, _ language: String? = nil) -> SkipListener.Place? {
        // Not in one of several files: its times aren't the film's.
        guard let media = item.media.first, media.parts.count < 2, let part = media.part, let seconds = (media.duration ?? item.duration).map({ $0 / 1000 }), seconds > 120 else { return nil }
        let hint = "file." + (part.container ?? media.container ?? "mkv")
        if let copy = client as? LocalCopy, copy.download.item.ratingKey == item.ratingKey {
            guard let file = copy.download.file else { return nil }
            return .init(id: item.id, hint: hint, seconds: seconds, bitrate: 0, language: language) { LocalFile(copy.download.directory.appendingPathComponent(file)) }
        }
        guard let url = client.fileURL(item, media: media, part: part), !url.isFileURL else { return nil }
        let headers = client.headers
        return .init(id: item.id, hint: hint, seconds: seconds, bitrate: Double(media.bitrate ?? 8000) * 1000, language: language) {
            let file = NetworkFile(url: url, headers: headers)
            file.ahead = 32 << 20
            return file
        }
    }
    /// A few minutes of each file are read for it: not on mobile data, and only where the connection has plenty to spare.
    private static func mayListen(_ place: SkipListener.Place) -> Bool {
        if place.bitrate == 0 { return true }
        guard !Connection.shared.isMobile, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        return place.bitrate < 40_000_000 && Throughput.shared.bitsPerSecond.map { $0 > place.bitrate * 4 } ?? true
    }
}

/// Lets the film itself go first.
final class Pace: @unchecked Sendable {
    private let lock = NSLock()
    private var waits = false, over = false
    var isCancelled: Bool { lock.withLock { over } }
    func wait(_ on: Bool) { lock.withLock { waits = on } }
    func cancel() { lock.withLock { over = true } }
    /// Holds on while the film needs the connection. False: no longer wanted.
    func goesOn() -> Bool {
        while true {
            let (waits, over) = lock.withLock { (waits, over) }
            if over { return false }
            if !waits { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }
}

/// Listens to the beginning or the end of two episodes until it knows where they sound the same.
enum SkipListener {
    enum Part { case head, tail, all }
    struct Place: Sendable {
        var id: String, hint: String, seconds: Double, bitrate: Double
        /// Which sound to listen to, where there are several.
        var language: String? = nil
        var open: @Sendable () -> ByteSource
    }
    struct Result: Sendable { var found: SoundPrint.Shared?; var print: SoundPrint?; var other: SoundPrint? }

    private final class Table: @unchecked Sendable {
        let lock = NSLock(), part: Part, known: [SoundPrint], seconds: Double
        var mine = SoundPrint(), other = SoundPrint(), mineDone = false, otherDone = false
        var found: SoundPrint.Shared?
        init(_ part: Part, _ known: [SoundPrint], _ seconds: Double) { self.part = part; self.known = known; self.seconds = seconds }

        /// Compares what there is. True once it's found, both ends of it.
        func look() -> Bool {
            let (a, b, aDone, bDone, had) = lock.withLock { (mine, other, mineDone, otherDone, found != nil) }
            if had { return true }
            var best: SoundPrint.Shared?
            for (print, done) in known.map({ ($0, true) }) + [(b, bDone)] {
                // Title music lasts from a dozen seconds (shorter is a station's sign) to two and a half minutes.
                guard let one = a.all(with: print, least: 12).first(where: { part == .tail ? $0.here > seconds * 0.7 : $0.length < 160 }) else { continue }
                // Not if it only ends because one of them has been heard no further.
                guard aDone || one.here + one.length + 4 < a.start + a.length, done || one.there + one.length + 4 < print.start + print.length else { continue }
                if one.length > best?.length ?? 0 { best = one }
            }
            guard let best else { return false }
            lock.withLock { found = best }
            return true
        }
    }

    static func listen(_ part: Part, to mine: Place, comparing known: [SoundPrint], or other: Place?, pace: Pace) async -> Result {
        guard !known.isEmpty || other != nil else { return Result() }
        let table = Table(part, known, mine.seconds)
        await withTaskGroup(of: Void.self) { group in
            for (place, isMine) in [(mine, true)] + (other.map { [($0, false)] } ?? []) {
                group.addTask {
                    await withCheckedContinuation { done in
                        DispatchQueue.global(qos: .utility).async {
                            hear(place, part, pace) { print, over in
                                table.lock.withLock { if isMine { table.mine = print; table.mineDone = over } else { table.other = print; table.otherDone = over } }
                                return table.look()
                            }
                            done.resume()
                        }
                    }
                }
            }
        }
        return Result(found: table.found, print: table.mine.values.isEmpty ? nil : table.mine, other: table.other.values.isEmpty ? nil : table.other)
    }

    /// The sound of all of it.
    static func whole(_ place: Place, pace: Pace) async -> SoundPrint? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                var found: SoundPrint?
                hear(place, .all, pace) { print, over in if over { found = print }; return false }
                done.resume(returning: found)
            }
        }
    }

    /// The first minutes, in several rasters (see `Recap`).
    static func opening(_ place: Place, pace: Pace) async -> [SoundPrint]? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let printers = Recap.printers()
                var skips = printers.map(\.skip), whole = false, began = 0.0
                hear(place, .head, pace, sound: { samples in
                    for (i, one) in printers.enumerated() {
                        let skip = min(skips[i], samples.count)
                        skips[i] -= skip
                        one.printer.feed(UnsafeBufferPointer(rebasing: samples[skip...]))
                    }
                }) { print, over in
                    began = print.start
                    whole = over || print.start + print.length > Recap.reach
                    return whole
                }
                done.resume(returning: whole ? printers.map { one in var print = one.printer.print; print.start += began; return print } : nil)
            }
        }
    }

    /// `heard` gets the print so far, every few seconds of sound; true ends it.
    static func hear(_ place: Place, _ part: Part, _ pace: Pace, sound: ((UnsafeBufferPointer<Float>) -> Void)? = nil, _ heard: (SoundPrint, Bool) -> Bool) {
        let source = place.open()
        defer { source.cancel() }
        func say(_ what: String) { if AppInfo.isDriven { print("SKIPS hearing", place.id.suffix(8), part, what) } }
        guard let demuxer = try? Demuxer(source: source, hint: place.hint), let audio = demuxer.streams.first(where: { $0.kind == .audio && place.language != nil && Languages.canonical($0.language) == place.language }) ?? demuxer.streams.first(where: { $0.kind == .audio }),
              let decoder = AudioDecoder(demuxer, stream: audio.index, channels: 1, rate: Int(SoundPrint.sampleRate), dialogue: 0) else { return say("doesn't work: \(source.failure.map { "\($0)" } ?? "no sound")") }
        demuxer.enableOnly([audio.index])
        // Titles come in the first quarter of an episode, after a cold open at the latest; credits in the last few minutes.
        let end = part == .head ? min(max(place.seconds * 0.25, 300), 780) : place.seconds
        if part == .tail { guard demuxer.seek(max(0, place.seconds - min(max(place.seconds * 0.08, 120), 300))) else { return } }
        var printer: SoundPrinter?, told = 0.0, packets = 0
        while true {
            packets += 1
            if packets % 32 == 0, !pace.goesOn() { return }
            var packet: Demuxer.Packet?
            do { packet = try demuxer.read() } catch { say("broke off: \(error)") }
            guard let packet else { break }
            guard packet.stream == audio.index else { continue }
            decoder.send(packet)
            decoder.receive { samples, _, pts in
                if printer == nil { printer = SoundPrinter(start: max(0, pts - demuxer.startTime)) }
                printer?.feed(samples)
                sound?(samples)
            }
            guard let print = printer?.print else { continue }
            if print.length - told > 12 { told = print.length; if heard(print, false) { return } }
            if print.start + print.length > end { break }
        }
        say("to its end, \(packets) packets, \(Int(printer?.print.length ?? 0)) s")
        if let print = printer?.print { _ = heard(print, true) }
    }
}
