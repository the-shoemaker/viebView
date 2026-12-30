import CVideo
import Observation
import SwiftUI
import UserNotifications

/// Films and episodes kept on this device: what's here, what's on its way, and what should come or go by itself.
@MainActor @Observable
final class Downloads {
    static let shared = Downloads()

    /// A show or season to keep at hand: its episodes come and go by themselves.
    struct Pack: Codable, Identifiable, Equatable {
        enum Scope: Codable, Hashable { case all, unwatched, next(Int)
            var title: String {
                switch self {
                case .all: L("All Episodes")
                case .unwatched: L("Unwatched Episodes")
                case .next(let n): n == 1 ? L("Next Episode") : L("Next \(n) Episodes")
                }
            }
            /// Beside a show's name on a phone.
            var short: String {
                switch self {
                case .all: L("All")
                case .unwatched: L("Unwatched")
                case .next(let n): L("Next \(n)")
                }
            }
        }
        var item: Item
        var scope: Scope
        var quality: DownloadQuality
        /// Taken off by hand: these don't come back by themselves.
        var removed: Set<String> = []
        var added = Date()
        /// Who wants it kept. Nil: the first person.
        var owner: String?
        var id: String { item.id }
    }

    /// What happened here and the server may not know yet.
    struct Pending: Codable, Equatable { var item: Item; var seconds: Double?; var watched: Bool?; var at: Date }

    private struct Kept: Codable {
        var list: [Lenient<Download>], packs: [Lenient<Pack>], shelves: [String: Lenient<Item>], pending: [String: Lenient<Pending>], declined: Set<String>
        var others: [String: Own]?
    }
    /// What's kept for someone while another is watching: it's told to the server once they're back.
    private struct Own: Codable { var pending: [String: Pending]; var declined: Set<String> }
    @ObservationIgnored private var others: [String: Own] = [:]
    /// One entry that can't be read doesn't take the others with it.
    private struct Lenient<T: Codable>: Codable {
        var value: T?
        init(_ value: T) { self.value = value }
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        func encode(to encoder: Encoder) throws { try value?.encode(to: encoder) }
    }

    private(set) var list: [Download] = []
    private(set) var packs: [Pack] = []
    /// The shows and seasons of the episodes, by id: pages need them without a server.
    private(set) var shelves: [String: Item] = [:]
    private(set) var pending: [String: Pending] = [:]
    /// Automatic downloads taken off by hand.
    private var declined: Set<String> = []
    /// Bytes of pieces that are arriving right now, by download.
    private(set) var arriving: [String: Int64] = [:]
    /// Bytes per second, for all of them together. Nil when nothing arrives.
    private(set) var speed: Double?
    /// What each is doing about a problem: "Trying again", "Waiting for Wi-Fi".
    private(set) var troubles: [String: String] = [:]
    /// Being packed into one file.
    private(set) var packing: Set<String> = []
    private(set) var isLoaded = false
    var isPaused = UserDefaults.standard.bool(forKey: "downloadsPaused") { didSet { UserDefaults.standard.set(isPaused, forKey: "downloadsPaused"); if isPaused { stopAll() } else { tries = [:]; notBefore = [:]; wake() } } }

    @ObservationIgnored private let transfers = Transfers()
    @ObservationIgnored private var places: [String: Int] = [:]
    @ObservationIgnored private var tries: [String: Int] = [:]
    @ObservationIgnored private var notBefore: [String: Date] = [:]
    @ObservationIgnored private var converting: (id: String, task: Task<Void, Never>)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var movedAt = Date()
    @ObservationIgnored private var measured: (at: Date, bytes: Int64)?
    @ObservationIgnored private var activity: NSObjectProtocol?
    private var store: LibraryStore { .shared }

    // MARK: Settings

    static var usesMobileData: Bool { UserDefaults.standard.bool(forKey: "downloadsOnMobile") }
    static var auto: Bool { UserDefaults.standard.bool(forKey: "autoDownload") }
    static var autoEpisodes: Int { max(1, Int(number("autoEpisodes", 3))) }
    static var autoMovies: Bool { UserDefaults.standard.object(forKey: "autoMovies") as? Bool ?? true }
    static var autoLimit: Int64 { Int64(number("autoLimitGB", 20) * 1_000_000_000) }
    /// Days something stays after it was seen. Negative: for good.
    static var keepWatched: Double { number("downloadsKeepWatched", 1) }
    private static func number(_ key: String, _ usual: Double) -> Double { UserDefaults.standard.object(forKey: key) == nil ? usual : UserDefaults.standard.double(forKey: key) }
    static var removesPicked: Bool { UserDefaults.standard.bool(forKey: "downloadsRemovePicked") }
    enum Notify: String, CaseIterable, Identifiable { case off, picked, all
        var id: String { rawValue }
        var title: String { switch self { case .off: L("Never"); case .picked: L("For What I Picked"); case .all: L("For Everything") } }
    }
    static var notify: Notify { Notify(rawValue: UserDefaults.standard.string(forKey: "downloadsNotify") ?? "") ?? .picked }
    /// Play a smaller copy even where the server could send the original.
    static var prefersSmall: Bool { UserDefaults.standard.bool(forKey: "playsSmallDownloads") }

    // MARK: Asking

    subscript(_ id: String) -> Download? { places[id].flatMap { list.indices.contains($0) ? list[$0] : nil } }
    func download(_ item: Item) -> Download? { _ = list.count; return self[item.id] }
    func isHere(_ item: Item) -> Bool { here.contains(item.id) }
    var hasAny: Bool { !here.isEmpty }
    var finished: [Download] { list.filter(\.isDone) }
    var unfinished: [Download] { list.filter { !$0.isDone } }
    /// Bytes on this device.
    var size: Int64 { list.reduce(0) { $0 + $1.bytes } }

    /// 0 to 1, with what's arriving.
    func progress(_ d: Download) -> Double {
        if d.isDone { return 1 }
        if d.converts { return d.length > 0 ? min(1, d.secondsDone / d.length) : 0 }
        return d.total > 0 ? min(1, Double(d.bytes + (arriving[d.id] ?? 0)) / Double(d.total)) : 0
    }

    /// Episodes here of a show or season.
    func episodes(of item: Item) -> [Download] {
        list.filter { item.kind == .show ? $0.item.kind == .episode && $0.item.server == item.server && $0.item.grandparentRatingKey == item.ratingKey
            : $0.item.kind == .episode && $0.item.server == item.server && $0.item.parentRatingKey == item.ratingKey }
    }
    func pack(_ item: Item) -> Pack? { packs.first { $0.id == item.id && isMine($0) } }
    private var me: String { People.shared.current }
    func isMine(_ d: Download) -> Bool { (d.owner ?? "") == me }
    private func isMine(_ p: Pack) -> Bool { (p.owner ?? "") == me }

    /// Someone else is watching now: how far they got is theirs, and so is what comes by itself.
    func became(_ person: String, after before: String) {
        others[before] = Own(pending: pending, declined: declined)
        let own = others.removeValue(forKey: person)
        pending = own?.pending ?? [:]; declined = own?.declined ?? []
        for i in list.indices {
            let item = list[i].item
            var places = list[i].others ?? [:]
            places[before] = .init(offset: item.viewOffset, count: item.viewCount, at: item.lastViewedAt)
            let mine = places.removeValue(forKey: person)
            list[i].others = places
            list[i].item.viewOffset = mine?.offset; list[i].item.viewCount = mine?.count; list[i].item.lastViewedAt = mine?.at
        }
        planning?.cancel()
        save(atOnce: true)
        push()
        plan(after: 5)
    }

    /// They no longer watch here: what came for them goes, what they picked stays.
    func forget(person: String) {
        packs.removeAll { ($0.owner ?? "") == person }
        others[person] = nil
        var gone = Set<String>()
        for i in list.indices {
            list[i].others?[person] = nil
            guard (list[i].owner ?? "") == person else { continue }
            if list[i].origin == .picked { list[i].owner = me } else { gone.insert(list[i].id) }
        }
        drop(gone)
    }

    // MARK: Starting up

    private init() {}

    func start() {
        guard timer == nil else { return }
        transfers.onEvent = { event in Task { @MainActor in Downloads.shared.handle(event) } }
        load()
        isLoaded = true
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in MainActor.assumeIsolated { Downloads.shared.tick() } }
        guard works else { return }
        DownloadFiles.removeLeftovers()
        wake()
        plan(after: AppInfo.isDemo ? 2 : 10)
    }

    /// Driven against your own server, everything here is only looked at.
    private var works: Bool { !AppInfo.staysQuiet }

    private func load() {
        guard let data = try? Data(contentsOf: DownloadFiles.list), let kept = try? JSONDecoder().decode(Kept.self, from: data) else { return }
        list = kept.list.compactMap(\.value)
        // Jellyfin's items go by long numbers without a slash or colon in them, Plex's by short ones.
        for i in list.indices where list[i].item.ratingKey.count >= 32 { list[i].item = list[i].item.withHeart }
        packs = kept.packs.compactMap(\.value)
        shelves = kept.shelves.compactMapValues(\.value)
        pending = kept.pending.compactMapValues(\.value)
        declined = kept.declined
        others = kept.others ?? [:]
        index()
        guard works else { return }
        // What's on the disk counts: pieces may have come while the app was closed.
        for i in list.indices { count(i) }
        mark()
        let wanted = Set(list.map(\.folder))
        for url in (try? FileManager.default.contentsOfDirectory(at: DownloadFiles.directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            let name = url.lastPathComponent
            guard name != "Pictures", (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, !wanted.contains(name) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func count(_ i: Int) {
        let d = list[i]
        if d.isDone {
            // Emptied by somebody else: fetched again.
            let first = d.file.map { d.directory.appendingPathComponent($0) } ?? d.directory.appendingPathComponent(DownloadFiles.piece(0))
            if !FileManager.default.fileExists(atPath: first.path) { list[i].state = .waiting; list[i].finished = nil; list[i].got = []; list[i].stretches = []; list[i].file = nil; list[i].local = nil }
            return
        }
        guard d.isPrepared, !d.converts else { return }
        list[i].got = Set((0..<d.pieceCount).filter { DownloadFiles.size(d.directory.appendingPathComponent(DownloadFiles.piece($0))) == Int64(d.range(of: $0).count) })
    }

    private func index() { places = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }); mark() }
    /// Ids of what's here, and of what's coming: marks on covers ask these, which change far less often than the list.
    private(set) var here: Set<String> = []
    private(set) var coming: Set<String> = []
    private func mark() {
        let done = Set(list.filter(\.isDone).map(\.id)), rest = Set(list.filter { !$0.isDone && $0.problem == nil }.map(\.id))
        if done != here { here = done }
        if rest != coming { coming = rest }
    }

    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private let writer = DispatchQueue(label: "downloads.list", qos: .utility)
    private func save(atOnce: Bool = false) {
        guard works else { return }
        saving?.cancel()
        saving = Task {
            if !atOnce { try? await Task.sleep(for: .seconds(0.6)) }
            guard !Task.isCancelled else { return }
            let kept = Kept(list: list.map(Lenient.init), packs: packs.map(Lenient.init), shelves: shelves.mapValues(Lenient.init), pending: pending.mapValues(Lenient.init), declined: declined, others: others.isEmpty ? nil : others)
            writer.async {
                guard let data = try? JSONEncoder().encode(kept) else { return }
                try? data.write(to: DownloadFiles.list, options: .atomic)
                DownloadFiles.unlock(DownloadFiles.list)
            }
        }
    }

    private func change(_ id: String, _ edit: (inout Download) -> Void) {
        guard let i = places[id], list.indices.contains(i) else { return }
        let before = list[i].state
        edit(&list[i])
        if list[i].state != before { mark() }
    }

    // MARK: Adding and removing

    /// A film or an episode; a show or season with which of its episodes.
    func add(_ item: Item, scope: Pack.Scope = .all, quality: DownloadQuality = .chosen, mediaID: String? = nil) {
        guard works else { return }
        askPermission()
        if item.kind == .show || item.kind == .season {
            var item = item; item.library = item.library ?? library(of: item)
            packs.removeAll { $0.id == item.id && isMine($0) }
            packs.append(Pack(item: item, scope: scope, quality: quality, owner: me))
            save()
            plan(after: 0)
            return
        }
        if let d = self[item.id] {
            change(d.id) { $0.origin = .picked }
            if d.problem != nil { retry(d) }
            return
        }
        insert(item, origin: .picked, quality: quality, mediaID: mediaID)
        save(atOnce: true)
        wake()
    }

    private func insert(_ item: Item, origin: Download.Origin, quality: DownloadQuality, mediaID: String? = nil) {
        var item = item
        item.library = item.library ?? library(of: item)
        let media = item.media.first { $0.id == mediaID } ?? item.media.first
        var d = Download(item: item, origin: origin, quality: quality, converts: false, mediaID: mediaID ?? "", folder: Storage.fileName(item.id), total: 0)
        d.owner = me
        if let media { d.converts = quality.converts(media, seconds: item.seconds); d.total = quality.estimate(media, seconds: item.seconds) }
        withAnimation(.smooth(duration: 0.3)) { list.append(d); index() }
    }

    private func library(of item: Item) -> String? {
        let key = item.showID ?? item.ratingKey
        return store.sources.first { source in source.server == item.server && store.known(source)?.contains { $0.ratingKey == key } == true }?.library.id
    }

    func remove(_ item: Item) {
        if item.kind == .show || item.kind == .season {
            let gone = episodes(of: item).map(\.id)
            packs.removeAll { p in isMine(p) && (p.id == item.id || p.item.kind == .season && item.kind == .show && p.item.parentRatingKey == item.ratingKey) }
            for i in packs.indices where item.kind == .season && packs[i].item.ratingKey == item.parentRatingKey { packs[i].removed.formUnion(gone) }
            drop(Set(gone), byHand: true)
        } else { drop([item.id], byHand: true) }
    }

    func removeAll() { packs = []; drop(Set(list.map(\.id)), byHand: true) }

    /// Seen ones, whatever brought them.
    func removeWatched() { drop(Set(finished.filter { store.fresh($0.item).isWatched }.map(\.id)), byHand: true) }

    private func drop(_ ids: Set<String>, byHand: Bool = false) {
        guard !ids.isEmpty else { save(); return }
        for id in ids {
            guard let d = self[id] else { continue }
            if byHand {
                if d.origin == .auto { declined.insert(id) }
                if case .pack(let pack) = d.origin, let i = packs.firstIndex(where: { $0.id == pack && $0.owner == d.owner }) { packs[i].removed.insert(id) }
            }
            if converting?.id == id { converting?.task.cancel(); converting = nil }
            if AppInfo.isDriven { print("DOWNLOAD removed \(d.item.title)", byHand ? "by hand" : "by itself") }
        }
        let folders = ids.compactMap { self[$0]?.directory }
        withAnimation(.smooth(duration: 0.3)) { list.removeAll { ids.contains($0.id) }; index() }
        for id in ids { arriving[id] = nil; troubles[id] = nil; tries[id] = nil; notBefore[id] = nil }
        let transfers = transfers
        Task {
            await transfers.stop(ids)
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
            tidy()
            store.downloadsChanged()
            wake()
        }
        save(atOnce: true)
    }

    /// Shows nobody needs any more, and pictures of what's gone.
    private func tidy() {
        let shows = Set(list.compactMap { d in d.item.grandparentRatingKey.map { (d.item.server ?? "") + "/" + $0 } } + list.compactMap { d in d.item.parentRatingKey.map { (d.item.server ?? "") + "/" + $0 } })
        shelves = shelves.filter { shows.contains($0.key) }
        let wanted = Set(list.flatMap { Self.pictures($0.item).map(\.key) } + shelves.values.flatMap { Self.pictures($0).map(\.key) })
        Task.detached(priority: .utility) { DownloadFiles.keepPictures(wanted) }
        save()
    }

    func retry(_ d: Download) {
        tries[d.id] = nil; notBefore[d.id] = nil; troubles[d.id] = nil
        change(d.id) { $0.state = .waiting }
        wake()
    }
    func retryAll() { for d in list where d.problem != nil { retry(d) } }

    /// To the top of those waiting.
    func first(_ d: Download) {
        guard let at = places[d.id], let to = list.firstIndex(where: { !$0.isDone }), at != to else { return }
        withAnimation(.smooth(duration: 0.3)) { let one = list.remove(at: at); list.insert(one, at: to); index() }
        if let running = converting, d.converts, running.id != d.id { running.task.cancel(); converting = nil }
        save()
        let transfers = transfers
        // Asked for anew, in the new order.
        Task { await transfers.stop(nil); wake() }
    }

    private func stopAll() {
        converting?.task.cancel(); converting = nil
        arriving = [:]; speed = nil; measured = nil
        let transfers = transfers
        Task { await transfers.stop(nil) }
        rest()
    }

    // MARK: Working

    /// Why nothing moves, if nothing should.
    var holdUp: String? {
        if isPaused { return L("Paused") }
        if store.offlineMode { return L("Waits for Offline Mode to end") }
        if !Connection.shared.isOnline { return L("Waits for a connection") }
        if Connection.shared.isMobile, !Self.usesMobileData { return L("Waits for Wi-Fi") }
        return nil
    }

    @ObservationIgnored private var isWorking = false
    @ObservationIgnored private var again = false
    /// Looks at what there is to do. Any number of calls while it's at it come to one more look.
    func wake() {
        guard isLoaded, works else { return }
        guard !isWorking else { again = true; return }
        isWorking = true
        Task {
            repeat { again = false; await work() } while again
            isWorking = false
            if list.allSatisfy({ $0.isDone || $0.problem != nil }) { rest() }
        }
    }

    private func isReady(_ id: String) -> Bool { notBefore[id].map { $0 <= Date() } ?? true }

    private func work() async {
        guard holdUp == nil else {
            converting?.task.cancel(); converting = nil
            // Those on their way wait by themselves for Wi-Fi; asked for with mobile data allowed they'd go on, though.
            if isPaused || store.offlineMode || Connection.shared.isOnline { await transfers.stop(nil); arriving = [:]; speed = nil }
            return
        }
        for d in list where !d.isDone && d.problem == nil && !d.isPrepared && isReady(d.id) { await prepare(d.id) }
        for d in list where d.isPrepared && !d.hasCompanions && store.wire(d.item.server) != nil { await fetchCompanions(d.id) }

        // Originals: every missing piece as a transfer of its own, in order, as many as the system likes to have waiting.
        var plan: [(Transfers.Label, URLRequest)] = []
        var room = Storage.free - 1_000_000_000
        for d in list where d.isPrepared && !d.isDone && d.problem == nil {
            let left = d.total - d.bytes
            guard left < room else { fail(d.id, L("There isn’t enough room on this device.")); continue }
            room -= left
            guard !d.converts, isReady(d.id), plan.count < 200, let client = store.wire(d.item.server), let media = d.item.media.first(where: { $0.id == d.mediaID }), let part = media.part,
                  let url = client.fileURL(d.item, media: media, part: part) else { continue }
            let whole = d.pieceCount == 1
            for piece in 0..<d.pieceCount where !d.got.contains(piece) {
                guard plan.count < 200 else { break }
                let range = d.range(of: piece)
                var request = URLRequest(url: url)
                for (key, value) in client.headers { request.setValue(value, forHTTPHeaderField: key) }
                if !whole { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
                request.allowsExpensiveNetworkAccess = Self.usesMobileData
                request.allowsConstrainedNetworkAccess = Self.usesMobileData
                plan.append((Transfers.Label(id: d.id, piece: piece, folder: d.folder, bytes: Int64(range.count), whole: whole, base: client.baseURL), request))
            }
        }
        let wanted = Set(plan.map(\.0))
        let running = await transfers.sort { wanted.contains($0) }
        for (label, request) in plan where !running.contains(label) { transfers.start(request, label) }
        if AppInfo.isDriven, !plan.isEmpty { print("DOWNLOAD pieces wanted \(plan.count), on their way \(running.count)") }
        if !plan.isEmpty { stayAwake() }

        // One conversion at a time: servers have few places for them.
        if converting == nil, let next = list.first(where: { $0.isPrepared && $0.converts && !$0.isDone && $0.problem == nil && isReady($0.id) && store.wire($0.item.server) != nil }) { convert(next.id) }
    }

    /// Asks the server what there is, and decides what to fetch.
    private func prepare(_ id: String) async {
        guard let d = self[id], let client = store.wire(d.item.server) else { return }
        do {
            guard var full = try await HTTPNow.item(client, d.item.ratingKey), let media = full.media.first(where: { $0.id == d.mediaID }) ?? full.media.first, let part = media.part else { throw PlexError.badResponse }
            guard media.parts.count < 2 else { fail(id, L("It’s in several files. Those can’t be downloaded yet.")); return }
            full.library = full.library ?? d.item.library
            var total = part.size ?? 0
            let picked = TrackChoice.pick(part.streams, countries: full.countries, prefs: .current, memory: TrackMemory.recall(full.showID.map { (full.server ?? "") + "/" + $0 }))
            // A file this device can't decode is no use as it is.
            let quality = d.quality.rung == nil && !PlayerModel.canPlay(media, part) ? DownloadQuality.high : d.quality
            let converts = quality.rung != nil && (quality.converts(media, seconds: full.seconds) || !PlayerModel.canPlay(media, part)) && client.converts
            if converts { total = quality.estimate(media, seconds: full.seconds); if total < 1 { total = Int64(Double((quality.rung?.totalKbps ?? 4000)) * 125 * max(full.seconds, 60)) } }
            else if total == 0, let url = client.fileURL(full, media: media, part: part) { total = await Self.length(url, client.headers) }
            guard total > 0 else { throw PlexError.badResponse }
            guard self[id] != nil else { return }
            try FileManager.default.createDirectory(at: d.directory, withIntermediateDirectories: true)
            let burn = converts ? picked.subtitle.flatMap { Self.canKeep($0, client.kind) ? nil : $0 } : nil
            let known = !d.got.isEmpty || !d.stretches.isEmpty
            var hevc = d.hevc
            if converts, hevc == nil, let rung = quality.rung {
                hevc = await client.makesHEVC(ConversionRequest(item: full, media: media, part: part, session: UUID().uuidString.lowercased(), offset: 0, bitrate: rung.kbps * 6 / 10, width: rung.width, height: rung.height, audio: picked.audio, burn: burn))
                if hevc == true { total = total * 65 / 100 }
                if AppInfo.isDriven { print("DOWNLOAD \(full.title) comes in \(hevc == true ? "HEVC" : "H.264")") }
            }
            change(id) {
                // The file changed on the server: what's here of the old one is no use.
                if known, $0.total != total && !converts || $0.mediaID != media.id { $0.got = []; $0.stretches = [] }
                $0.item = full; $0.mediaID = media.id; $0.converts = converts; $0.quality = quality; $0.total = total
                $0.audio = picked.audio ?? part.streams.first { $0.kind == .audio }; $0.burn = burn; $0.hevc = hevc; $0.isPrepared = true
            }
            tries[id] = nil; troubles[id] = nil
            if let i = places[id] { count(i) }
            save()
        } catch { trouble(id, error, L("The server doesn’t say what there is to download.")) }
    }

    /// How large a file is that the server doesn't say it of.
    private nonisolated static func length(_ url: URL, _ headers: [String: String]) async -> Int64 {
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await HTTPPlain.session.data(for: request), let http = response as? HTTPURLResponse, let range = http.value(forHTTPHeaderField: "Content-Range"), let whole = range.split(separator: "/").last else { return 0 }
        return Int64(whole) ?? 0
    }

    /// Text subtitles the server hands out as files. The others are inside the original, and have to be drawn into a smaller version.
    private static func canKeep(_ s: Stream, _ kind: MediaServer.Kind) -> Bool { s.isText && (s.isExternal || kind == .jellyfin) || s.isExternal && !s.isDisc }

    // MARK: What comes along

    static func pictures(_ item: Item) -> [(key: String, width: Int, height: Int)] {
        var all: [(String, Int, Int)] = []
        func add(_ path: String?, _ w: Int, _ h: Int) { if let path, !path.hasPrefix("http") { all.append(((item.server ?? "") + "|" + path, w, h)) } }
        if item.kind == .episode { add(item.thumb, 960, 540); add(item.showThumb, 800, 1200) } else { add(item.thumb, 800, 1200) }
        add(item.art, 1920, 1080); add(item.showArt, 1920, 1080); add(item.showThumb, 800, 1200); add(item.logo, 800, 400)
        for person in item.cast.prefix(24) {
            if let thumb = person.thumb { if thumb.hasPrefix("http") { all.append((thumb, 0, 0)) } else { add(thumb, 300, 300) } }
        }
        for chapter in item.chapters { add(chapter.thumb, 480, 270) }
        return all.map { (key: $0.0, width: $0.1, height: $0.2) }
    }

    private nonisolated static func keepPictures(_ items: [Item], _ client: any VideoClient) async {
        var wanted: [(key: String, width: Int, height: Int)] = []
        for item in items { wanted += await pictures(item) }
        var seen = Set<String>()
        let missing = wanted.filter { seen.insert($0.key).inserted && !DownloadFiles.hasPicture($0.key) }
        await withTaskGroup(of: Void.self) { group in
            for (i, one) in missing.enumerated() {
                if i >= 6 { await group.next() }
                group.addTask {
                    let path = one.key.hasPrefix("http") ? one.key : String(one.key.drop { $0 != "|" }.dropFirst())
                    guard let url = one.key.hasPrefix("http") ? URL(string: one.key) : client.imageURL(path, width: one.width, height: one.height), let data = try? await HTTP.data("GET", url, headers: [:], timeout: 20), data.count > 100 else { return }
                    let file = DownloadFiles.pictures.appendingPathComponent(DownloadFiles.pictureName(one.key))
                    try? data.write(to: file, options: .atomic)
                    DownloadFiles.unlock(file)
                }
            }
        }
    }

    /// Everything a page and the player show of it: pictures, subtitles, scrub pictures, its show and seasons.
    private func fetchCompanions(_ id: String) async {
        guard isReady("companions " + id), let d = self[id], let client = store.wire(d.item.server), let media = d.item.media.first(where: { $0.id == d.mediaID }), let part = media.part else { return }
        let folder = d.directory, headers = client.headers
        var complete = true
        var subtitles: [String: String] = [:]
        for s in part.streams where s.kind == .subtitle && Self.canKeep(s, client.kind) && (s.isExternal || d.converts) {
            guard let url = s.isText ? client.subtitleURL(d.item, media: media, stream: s) : client.pictureSubtitles(d.item, media: media, stream: s).pictures.first else { continue }
            let ending = !s.isText ? "sup" : url.pathExtension.isEmpty ? s.codec ?? "srt" : url.pathExtension
            guard let data = try? await HTTP.data("GET", url, headers: headers, timeout: 40) else { complete = false; continue }
            let name = "sub-\(Storage.fileName(s.id)).\(ending)"
            if (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil { subtitles[s.id] = name }
        }
        var previews: Download.SavedPreviews?
        switch await client.previews(d.item, media: media, part: part) {
        case .bif(let url)?:
            if let data = try? await HTTP.data("GET", url, headers: headers, timeout: 60), (try? data.write(to: folder.appendingPathComponent("previews.bif"), options: .atomic)) != nil { previews = .init(isBIF: true, files: ["previews.bif"]) }
        case let .tiles(urls, interval, columns, rows, width, height)?:
            var files: [String] = []
            for (i, url) in urls.enumerated() {
                guard let data = try? await HTTP.data("GET", url, headers: headers, timeout: 60), (try? data.write(to: folder.appendingPathComponent("tiles\(i).jpg"), options: .atomic)) != nil else { complete = false; break }
                files.append("tiles\(i).jpg")
            }
            if files.count == urls.count { previews = .init(isBIF: false, files: files, interval: interval, columns: columns, rows: rows, width: width, height: height) }
        case nil: break
        }
        var around: [Item] = [d.item]
        if d.item.kind == .episode, let show = d.item.grandparentRatingKey {
            let key = (d.item.server ?? "") + "/" + show
            if shelves[key] == nil || shelves[key]?.isPartial == true || d.item.parentRatingKey.map({ shelves[(d.item.server ?? "") + "/" + $0] == nil }) == true {
                if var full = (try? await client.item(show)) ?? nil { full.library = full.library ?? d.item.library; shelves[key] = full } else { complete = false }
                for var season in (try? await client.children(show)) ?? [] { season.library = season.library ?? d.item.library; season.server = d.item.server; shelves[season.id] = season }
            }
            if let full = shelves[key] { around.append(full) }
            if let season = d.item.parentRatingKey.flatMap({ shelves[(d.item.server ?? "") + "/" + $0] }) { around.append(season) }
        }
        await Self.keepPictures(around, client)
        guard self[id] != nil else { return }
        change(id) { $0.subtitles.merge(subtitles) { _, new in new }; if let previews { $0.previews = previews }; $0.hasCompanions = complete }
        if !complete { notBefore["companions " + id] = Date().addingTimeInterval(120) }
        save()
    }

    // MARK: Originals

    private func handle(_ event: Transfers.Event) {
        switch event {
        case .progress(let now):
            arriving = now.filter { self[$0.key].map { !$0.isDone } ?? false }
            measure()
        case .arrived(let id, let piece):
            guard let d = self[id], !d.isDone else { return }
            movedAt = Date()
            tries[id] = nil; troubles[id] = nil
            change(id) { $0.got.insert(piece) }
            measure()
            if let now = self[id], now.got.count >= now.pieceCount { finish(id) } else { save() }
            if transfersLeft(d) { return }
            wake()
        case .failed(let id, _, let why, let status):
            guard let d = self[id], !d.isDone, d.problem == nil else { return }
            if AppInfo.isDriven { print("DOWNLOAD piece failed: \(why) (\(status ?? 0))") }
            switch status {
            // It sends files only whole: then the file is one piece.
            case 200?: change(id) { $0.pieceSize = max($0.total, 1); $0.got = [] }; wake()
            case 404?, 410?, 416?:
                // Replaced on the server, perhaps: asked anew what there is.
                if (tries[id] ?? 0) < 3 { change(id) { $0.isPrepared = false }; trouble(id, nil, why) } else { fail(id, L("The file is gone from the server.")) }
            case 401?, 403?: if (tries[id] ?? 0) < 3 { trouble(id, nil, why) } else { fail(id, L("The server doesn’t let you download this.")) }
            default: trouble(id, nil, why)
            }
        case .allDelivered: save(atOnce: true); wake()
        }
    }

    /// Enough is on its way already.
    private func transfersLeft(_ d: Download) -> Bool { d.pieceCount - d.got.count > 0 && list.filter { !$0.isDone && !$0.converts }.reduce(0) { $0 + $1.pieceCount - $1.got.count } < 200 }

    /// Something didn't work: again in a while, longer every time, for as long as it takes.
    private func trouble(_ id: String, _ error: Error?, _ why: String) {
        // Several pieces failing at once are one trouble.
        if let until = notBefore[id], until > Date() { return }
        let n = (tries[id] ?? 0) + 1
        tries[id] = n
        let pause = AppInfo.isDemo ? min(Double(n), 4) : [3, 10, 30, 60, 120, 300][min(n - 1, 5)]
        notBefore[id] = Date().addingTimeInterval(pause)
        if n > 1 { troubles[id] = L("Trying again soon") }
        if AppInfo.isDriven { print("DOWNLOAD trouble \(n) with \(self[id]?.item.title ?? id): \(error?.localizedDescription ?? why), again in \(pause) s") }
        // Maybe the server has another address by now.
        if n == 2 || n % 5 == 0 { Task { await store.reconnect(); wake() } }
        Task { try? await Task.sleep(for: .seconds(pause + 0.1)); wake() }
    }

    private func fail(_ id: String, _ why: String) {
        guard self[id]?.problem != why else { return }
        if AppInfo.isDriven { print("DOWNLOAD failed: \(why)") }
        withAnimation(.smooth(duration: 0.3)) { change(id) { $0.state = .failed(why) } }
        arriving[id] = nil; troubles[id] = nil
        save()
    }

    private func finish(_ id: String) {
        guard let d = self[id], !d.isDone else { return }
        if !d.converts {
            // Every piece as long as it should be, or it's fetched again.
            if let i = places[id] { count(i) }
            guard let now = self[id], now.got.count == now.pieceCount else { wake(); return }
        }
        withAnimation(.smooth(duration: 0.3)) { change(id) { $0.state = .done; $0.finished = Date() } }
        arriving[id] = nil; troubles[id] = nil; tries[id] = nil; packing.remove(id)
        save(atOnce: true)
        if AppInfo.isDriven { print("DOWNLOAD done: \(d.item.title), \(self[id]?.total ?? 0) bytes") }
        tell(d)
        store.downloadsChanged()
        wake()
    }

    private func measure() {
        let bytes = list.reduce(Int64(0)) { $0 + $1.bytes } + arriving.values.reduce(0, +)
        let now = Date()
        guard let before = measured else { measured = (now, bytes); return }
        let took = now.timeIntervalSince(before.at)
        guard took > 1 else { return }
        if bytes > before.bytes {
            movedAt = now
            let new = Double(bytes - before.bytes) / took
            speed = speed.map { $0 * 0.6 + new * 0.4 } ?? new
        }
        measured = (now, bytes)
    }

    /// Now and then: what stands still gets a push, and what failed another chance.
    private func tick() {
        guard works else { return }
        let still = Date().timeIntervalSince(movedAt)
        if still > 20 { speed = nil; measured = nil }
        let moving = list.contains { !$0.isDone && $0.problem == nil }
        if moving, holdUp == nil {
            stayAwake()
            if still > 90, Platform.isInFront {
                // A connection that died without a word: everything on its way is begun anew.
                movedAt = Date()
                if AppInfo.isDriven { print("DOWNLOAD stands still: anew") }
                let transfers = transfers
                converting?.task.cancel(); converting = nil
                Task { await transfers.stop(nil); await store.reconnect(); wake() }
            } else { wake() }
        }
        // Room may have been made.
        if let d = list.first(where: { $0.problem?.contains("room") == true }), Storage.free - 1_500_000_000 > d.total - d.bytes { retry(d) }
        if Date().timeIntervalSince(plannedAt) > 3 * 3600 { plan(after: 0) }
        if !pending.isEmpty { push() }
    }

    // MARK: Smaller versions

    private func convert(_ id: String) {
        guard let d = self[id], let client = store.wire(d.item.server), let media = d.item.media.first(where: { $0.id == d.mediaID }), let part = media.part, let rung = d.quality.rung else { return }
        stayAwake()
        let folder = d.directory, length = d.length
        converting = (id, Task {
            defer { if converting?.id == id, !Task.isCancelled { converting = nil } }
            do {
                // All there already, only not packed yet.
                if length == 0 || d.secondsDone < length * 0.985 {
                    // The last stretch may have been written further than was noted: only whole pieces count.
                    var stretches = d.stretches
                    if let last = stretches.last {
                        if last.seconds < 1 { stretches.removeLast(); try? FileManager.default.removeItem(at: folder.appendingPathComponent(last.file)) }
                        else if let handle = try? FileHandle(forWritingTo: folder.appendingPathComponent(last.file)) { try? handle.truncate(atOffset: UInt64(last.bytes)); try? handle.close() }
                    }
                    let offset = stretches.reduce(0) { $0 + $1.seconds }
                    let name = "s\(stretches.count).ts", session = UUID().uuidString.lowercased()
                    stretches.append(.init(file: name, offset: offset, seconds: 0, bytes: 0))
                    change(id) { $0.stretches = stretches }
                    var request = ConversionRequest(item: d.item, media: media, part: part, session: session, offset: offset, bitrate: d.kbps, width: rung.width, height: rung.height, audio: d.audio, burn: d.burn)
                    request.hevc = d.hevc == true
                    guard let url = client.conversion(request) else { throw ConversionSaver.Failure.refused(0) }
                    if AppInfo.isDriven { print(String(format: "DOWNLOAD converts %@ from %.0f of %.0f s", d.item.title, offset, length)) }
                    let saver = ConversionSaver(url: url, headers: client.conversionHeaders(session: session), file: folder.appendingPathComponent(name), mobileData: Self.usesMobileData)
                    conversion = (client, session)
                    do { try await saver.run { seconds, bytes in await self.grew(id, name, seconds, bytes) } } catch { stopConversion(session); throw error }
                    stopConversion(session)
                    try Task.checkCancellation()
                    // It ended early: on from there, unless nothing more comes.
                    if let now = self[id], let last = now.stretches.last, length > 0, now.secondsDone < length * 0.97 {
                        guard last.seconds > 1 else { throw ConversionSaver.Failure.ended }
                        converting = nil; wake(); return
                    }
                }
                try await pack(id)
                converting = nil
                finish(id)
            } catch is CancellationError { save() } catch {
                guard !Task.isCancelled else { save(); return }
                converting = nil
                save()
                if (tries[id] ?? 0) >= 8, !(error is URLError) { fail(id, error.localizedDescription) } else { trouble(id, error, "") }
            }
        })
    }

    @ObservationIgnored private var conversion: (client: any VideoClient, session: String)?
    /// In a task of its own: a cancelled one can't ask anybody anything any more.
    private func stopConversion(_ session: String) {
        guard let (client, name) = conversion, name == session else { return }
        conversion = nil
        Task.detached { await client.stopConversion(session) }
    }
    /// The app quits: the server mustn't go on converting for nobody.
    func leave() {
        converting?.task.cancel()
        guard let (client, session) = conversion else { return }
        conversion = nil
        let told = DispatchSemaphore(value: 0)
        Task.detached { await client.stopConversion(session); told.signal() }
        _ = told.wait(timeout: .now() + 1.5)
    }

    @ObservationIgnored private var savedAt = Date.distantPast
    private func grew(_ id: String, _ name: String, _ seconds: Double, _ bytes: Int64) {
        guard let d = self[id], d.stretches.last?.file == name else { return }
        movedAt = Date(); tries[id] = nil; troubles[id] = nil
        change(id) {
            $0.stretches[$0.stretches.count - 1].seconds = seconds
            $0.stretches[$0.stretches.count - 1].bytes = bytes
            // What it takes is known better and better.
            if d.length > 0, $0.secondsDone > 60 { $0.total = Int64(Double($0.stretches.reduce(0) { $0 + $1.bytes }) / $0.secondsDone * d.length) }
        }
        measure()
        #if os(iOS)
        ConversionTime.shared.update()
        #endif
        if Date().timeIntervalSince(savedAt) > 4 { savedAt = Date(); save(atOnce: true) }
    }

    /// The stretches into one ordinary file.
    private func pack(_ id: String) async throws {
        guard let d = self[id] else { throw CancellationError() }
        packing.insert(id)
        defer { packing.remove(id) }
        let folder = d.directory, target = folder.appendingPathComponent("film.mkv"), draft = folder.appendingPathComponent("film.part")
        let stretches = d.stretches.map { (folder.appendingPathComponent($0.file).path, $0.offset) }
        let language = d.audio?.language ?? ""
        let (result, seconds) = await Task.detached(priority: .utility) { () -> (Int32, Double) in
            var paths = stretches.map { strdup($0.0) }
            defer { for p in paths { free(p) }; paths = [] }
            let pieces = zip(paths, stretches).map { GFStretch(path: UnsafePointer($0), offset: $1.1) }
            var seconds = 0.0
            return (gf_join(pieces, Int32(pieces.count), draft.path, language, &seconds, nil), seconds)
        }.value
        guard result == GF_OK, d.length == 0 || seconds > d.length * 0.9 else {
            // Of no use as they are: from the start.
            for s in d.stretches { try? FileManager.default.removeItem(at: folder.appendingPathComponent(s.file)) }
            change(id) { $0.stretches = [] }
            throw ConversionSaver.Failure.unreadable
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: draft, to: target)
        DownloadFiles.unlock(target)
        for s in d.stretches { try? FileManager.default.removeItem(at: folder.appendingPathComponent(s.file)) }
        let size = DownloadFiles.size(target) ?? d.total
        let found = await Task.detached(priority: .utility) { (try? Demuxer(source: LocalFile(target), hint: "film.mkv"))?.streams ?? [] }.value
        guard let original = d.item.media.first(where: { $0.id == d.mediaID }), let part = original.part else { return }
        let video = found.first { $0.kind == .video }, sound = found.first { $0.kind == .audio }
        var streams = [Stream(id: "video", kind: .video, index: video?.index ?? 0, codec: video?.codec ?? "h264", width: video?.width, height: video?.height)]
        if var audio = d.audio, let sound { audio.index = sound.index; audio.codec = sound.codec; audio.channels = sound.channels; audio.bitrate = nil; audio.key = nil; audio.title = nil; audio.isSelected = true; streams.append(audio) }
        var local = Media(id: original.id, duration: original.duration ?? d.item.duration, bitrate: d.length > 0 ? Int(Double(size) * 8 / 1000 / d.length) : nil, width: video?.width, height: video?.height, container: "mkv", videoCodec: video?.codec ?? "h264", audioCodec: sound?.codec, audioChannels: sound?.channels)
        local.parts = [Part(id: part.id, key: part.key, size: size, container: "mkv", duration: part.duration, streams: streams)]
        change(id) { $0.file = "film.mkv"; $0.local = local; $0.total = size; $0.stretches = [] }
    }

    // MARK: Staying awake

    private func stayAwake() {
        #if os(macOS)
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Downloading")
        #else
        if list.contains(where: { $0.converts && !$0.isDone && $0.problem == nil }) { ConversionTime.shared.begin() }
        #endif
    }
    private func rest() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        #if os(iOS)
        ConversionTime.shared.end(true)
        #endif
    }
    /// The system takes the time back that was asked for: what's here stays, the rest later.
    func outOfTime() { converting?.task.cancel(); converting = nil; save(atOnce: true) }

    // MARK: Coming and going by itself

    @ObservationIgnored private var plannedAt = Date.distantPast
    @ObservationIgnored private var planning: Task<Void, Never>?
    /// What should be here changed, perhaps: something was watched, begun or added to a show. Called often, done once.
    func plan(after seconds: Double) {
        guard isLoaded, works else { return }
        planning?.cancel()
        planning = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await makePlan()
        }
    }

    private func makePlan() async {
        guard store.phase == .ready, !store.offlineMode, Connection.shared.isOnline else { return }
        plannedAt = Date()
        await pushNow()
        await learnWatched()
        guard !Task.isCancelled else { return }
        var wanted: [String: (Item, Download.Origin, DownloadQuality)] = [:]
        /// Whose wishes are known; the others keep what they have.
        var sure = Set<String>()

        for pack in packs where isMine(pack) {
            guard let client = store.wire(pack.item.server), !store.unreachable.contains(pack.item.server ?? ""),
                  let all = try? await (pack.item.kind == .show ? client.episodes(ofShow: pack.item.ratingKey) : client.children(pack.item.ratingKey)), !all.isEmpty else { continue }
            sure.insert(pack.id)
            // Specials only when asked for: a season of their own.
            let regular = pack.item.kind == .show ? all.filter { $0.parentIndex != 0 } : all
            let picked: [Item] = switch pack.scope {
            case .all: regular
            case .unwatched: regular.filter { !store.fresh($0).isWatched }
            case .next(let n): Array(Self.ahead(regular.map(store.fresh)).prefix(n))
            }
            for item in picked where !pack.removed.contains(item.id) { wanted[item.id] = (item, .pack(pack.id), pack.quality) }
        }

        var hasAuto = false
        if Self.auto {
            var begun: [Item] = [], next: [Item] = []
            hasAuto = true
            for server in Set(store.sources.map(\.server)) {
                guard let client = store.wire(server), !store.unreachable.contains(server), let mine = try? await client.continueWatching() else { hasAuto = false; continue }
                begun += mine
                next += (try? await client.nextUp()) ?? []
            }
            begun = await store.onlyOn(begun); next = await store.onlyOn(next)
            begun.sort { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }
            // Every show once, films as they are.
            var seen = Set<String>(), lines: [[Item]] = []
            for item in ContinueWatching.shared.filter(begun + next) where seen.insert(item.kind == .episode ? Copies.shared.showKey(item) : Copies.shared.key(item)).inserted && lines.count < 25 {
                if item.kind == .movie { if Self.autoMovies { lines.append([item]) } }
                else if item.kind == .episode, let show = item.grandparentRatingKey, let client = store.wire(item.server), let all = try? await client.episodes(ofShow: show), let at = all.firstIndex(where: { $0.ratingKey == item.ratingKey }) {
                    lines.append(Array(all[at...].filter { ($0.parentIndex == 0) == (item.parentIndex == 0) && !store.fresh($0).isWatched }.prefix(Self.autoEpisodes)))
                }
            }
            // In rounds, the next one of everything first: with little room, every show gets something.
            // The limit is for everyone together.
            var used = list.reduce(Int64(0)) { $0 + ($1.origin == .auto && !isMine($1) ? max($1.total, $1.bytes) : 0) }
            let quality = DownloadQuality.chosen
            for round in 0..<Self.autoEpisodes {
                for line in lines where round < line.count {
                    let item = line[round]
                    if wanted[item.id] != nil || declined.contains(item.id) { continue }
                    if let here = self[item.id], here.origin != .auto || !isMine(here) { continue }
                    let size = self[item.id].map { max($0.total, $0.bytes) } ?? item.media.first.map { quality.estimate($0, seconds: item.seconds) } ?? 2_000_000_000
                    guard used + size <= Self.autoLimit else { continue }
                    used += size
                    wanted[item.id] = (item, .auto, quality)
                }
            }
            // Taken off by hand counts for as long as it would come back.
            if hasAuto { declined.formIntersection(lines.flatMap { $0.map(\.id) }) }
            // Seen ones that stay a while longer, as far as there's room.
            for d in list.filter({ isMine($0) && $0.origin == .auto && $0.watched != nil && wanted[$0.id] == nil }).sorted(by: { $0.watched! > $1.watched! }) where !isOver(d) && used + d.bytes <= Self.autoLimit { used += d.bytes; wanted[d.id] = (d.item, .auto, d.quality) }
        }
        guard !Task.isCancelled else { return }

        var gone = Set<String>()
        for d in list where isMine(d) && !isPlaying(d) && wanted[d.id] == nil {
            switch d.origin {
            case .picked: if Self.removesPicked, isOver(d) { gone.insert(d.id) }
            case .auto: if !Self.auto || hasAuto { gone.insert(d.id) }
            case .pack(let id):
                // Unless the show itself isn't kept any more, only what was seen goes.
                guard let pack = packs.first(where: { $0.id == id && isMine($0) }) else { gone.insert(d.id); continue }
                if sure.contains(id), pack.scope == .all ? Self.removesPicked && isOver(d) : isOver(d) { gone.insert(d.id) }
            }
        }
        // All of a show stays all of it, unless seen ones go; then they mustn't come back either.
        let new = wanted.values.filter { item, origin, _ in
            if let here = self[item.id] { if here.origin == .auto, origin != .auto, isMine(here) { change(item.id) { $0.origin = origin } }; return false }
            if case .pack(let id) = origin, packs.first(where: { $0.id == id && isMine($0) })?.scope == .all, Self.removesPicked, Self.keepWatched >= 0, store.fresh(item).isWatched { return false }
            return true
        }.sorted { a, b in
            // Whole shows in their order; what's next to be watched before that.
            if (a.1 == .auto) != (b.1 == .auto) { return a.1 == .auto }
            return (a.0.grandparentRatingKey ?? "", a.0.parentIndex ?? 0, a.0.index ?? 0) < (b.0.grandparentRatingKey ?? "", b.0.parentIndex ?? 0, b.0.index ?? 0)
        }
        for (item, origin, quality) in new { insert(item, origin: origin, quality: quality) }
        if AppInfo.isDriven { print("DOWNLOAD plan: \(new.count) more, \(gone.count) to go") }
        if !gone.isEmpty { drop(gone) }
        if !new.isEmpty { save(atOnce: true); wake() }
    }

    /// From where you are in a show: what you began, then what follows and wasn't seen.
    private static func ahead(_ episodes: [Item]) -> [Item] {
        guard let next = ShowPage.upNext(episodes), let at = episodes.firstIndex(where: { $0.id == next.id }) else { return [] }
        return episodes[at...].filter { !$0.isWatched }
    }

    /// Seen, and kept long enough since.
    private func isOver(_ d: Download) -> Bool {
        guard let watched = d.watched, Self.keepWatched >= 0 else { return false }
        return Date().timeIntervalSince(watched) >= Self.keepWatched * 86400
    }
    private func isPlaying(_ d: Download) -> Bool { PlayerModel.shared.item?.id == d.id }

    /// What the server knows about them now: seen elsewhere, or begun.
    private func learnWatched() async {
        var fresh: [String: Item] = [:]
        for server in Set(list.compactMap(\.item.server)) {
            guard let client = store.wire(server), !store.unreachable.contains(server) else { continue }
            let mine = list.filter { $0.item.server == server }
            for show in Set(mine.compactMap { $0.item.kind == .episode ? $0.item.grandparentRatingKey : nil }) { for e in (try? await client.episodes(ofShow: show)) ?? [] { fresh[e.id] = e } }
            for d in mine where d.item.kind != .episode { if let m = (try? await client.item(d.item.ratingKey)) ?? nil { fresh[m.id] = m } }
        }
        var changed = false
        for d in list {
            guard let new = fresh[d.id], pending[d.id] == nil else { continue }
            let seen = (new.viewCount ?? 0) > 0
            let when = !isMine(d) ? d.watched : seen ? (d.watched ?? new.lastViewedAt.map { Date(timeIntervalSince1970: Double($0)) } ?? Date()) : nil
            guard d.item.viewOffset != new.viewOffset || d.item.viewCount != new.viewCount || d.item.lastViewedAt != new.lastViewedAt || d.watched != when else { continue }
            change(d.id) { $0.item.viewOffset = new.viewOffset; $0.item.viewCount = new.viewCount; $0.item.lastViewedAt = new.lastViewedAt; $0.watched = when }
            changed = true
        }
        if changed { save() }
    }

    // MARK: What happened here

    /// From the player and the menus: noted here first, and told to the server as soon as it can be.
    func rated(_ id: String, _ value: Double) {
        guard places[id] != nil else { return }
        change(id) { $0.item.userRating = value > 0 ? value : nil }
        save()
    }
    func saw(_ item: Item, at seconds: Double?, watched: Bool?) {
        let id = item.id, now = Date()
        guard places[id] != nil || store.showsDownloads else { return }
        func edit(_ i: inout Item) {
            i.lastViewedAt = Int(now.timeIntervalSince1970)
            if watched == true { i.viewCount = max(1, i.viewCount ?? 0); i.viewOffset = nil }
            else if watched == false { i.viewCount = 0; i.viewOffset = nil }
            else if let seconds { i.viewOffset = seconds * 1000 }
        }
        let mine = self[id].map(isMine) ?? false
        change(id) { edit(&$0.item); guard mine else { return }; if watched == true { $0.watched = $0.watched ?? now } else if watched == false { $0.watched = nil } }
        pending[id] = Pending(item: self[id]?.item ?? item, seconds: watched == nil ? seconds : nil, watched: watched, at: now)
        save()
    }

    @ObservationIgnored private var isPushing = false
    func push() { Task { await pushNow() } }
    private func pushNow() async {
        guard works, !isPushing, !store.offlineMode, Connection.shared.isOnline, !pending.isEmpty else { return }
        isPushing = true
        defer { isPushing = false }
        for (id, p) in pending.sorted(by: { $0.value.at < $1.value.at }) {
            guard PlayerModel.shared.item?.id != id, let client = store.wire(p.item.server), !store.unreachable.contains(p.item.server ?? "") else { continue }
            guard let now = (try? await HTTPNow.item(client, p.item.ratingKey)) ?? nil else { continue }
            // Watched on somewhere else since: that counts.
            let newer = Double(now.lastViewedAt ?? 0) > p.at.timeIntervalSince1970 + 5
            if !newer {
                if let watched = p.watched { if now.isWatched != watched || now.progress != nil { guard (try? await client.setWatched(p.item, watched)) != nil else { continue } } }
                else if let seconds = p.seconds, abs((now.viewOffset ?? 0) / 1000 - seconds) > 2 {
                    let session = UUID().uuidString.lowercased()
                    for state in [PlaybackReport.State.playing, .stopped] { await client.report(PlaybackReport(item: p.item, state: state, position: seconds, duration: p.item.seconds, session: session, converting: false)) }
                    guard let after = (try? await HTTPNow.item(client, p.item.ratingKey)) ?? nil, abs((after.viewOffset ?? 0) / 1000 - seconds) < 30 || (after.viewCount ?? 0) > (now.viewCount ?? 0) else { continue }
                }
            }
            if AppInfo.isDriven { print("DOWNLOAD told the server about \(p.item.title):", newer ? "it knows better" : p.watched.map { "watched \($0)" } ?? "at \(Int(p.seconds ?? 0))") }
            if pending[id] == p { pending[id] = nil }
            if newer { change(id) { $0.item.viewOffset = now.viewOffset; $0.item.viewCount = now.viewCount; $0.item.lastViewedAt = now.lastViewedAt } }
        }
        save()
    }

    /// The network, a server or Offline Mode changed.
    func circumstancesChanged() {
        guard isLoaded else { return }
        if holdUp == nil { notBefore = [:]; push() }
        wake()
    }

    // MARK: Telling

    private func askPermission() {
        guard Self.notify != .off, !AppInfo.isDemo else { return }
        Screens.askForNotices(.downloads)
    }

    @ObservationIgnored private var news: [Download] = []
    @ObservationIgnored private var telling: Task<Void, Never>?
    /// Several episodes in a row make one message.
    private func tell(_ d: Download) {
        guard Self.notify == .all || Self.notify == .picked && d.origin != .auto, !AppInfo.isDemo else { return }
        news.append(d)
        telling?.cancel()
        telling = Task {
            let more = list.contains { other in !other.isDone && other.problem == nil && other.item.kind == .episode && other.item.grandparentRatingKey == d.item.grandparentRatingKey && other.origin == d.origin }
            try? await Task.sleep(for: .seconds(more ? 600 : 1))
            guard !Task.isCancelled else { return }
            let films = news.filter { $0.item.kind != .episode }
            let shows = Dictionary(grouping: news.filter { $0.item.kind == .episode }) { $0.item.showName }
            news = []
            for film in films { Self.notify(film.item.title, L("Downloaded. You can watch it without a connection."), id: film.folder) }
            for (show, all) in shows { Self.notify(show, all.count == 1 ? L("\([all[0].item.episodeLabel, all[0].item.title].compactMap { $0 }.joined(separator: " ")) is downloaded.") : L("\(all.count) episodes are downloaded."), id: all[0].folder) }
        }
    }
    private static func notify(_ title: String, _ body: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "download-" + id, content: content, trigger: nil))
    }
}

/// Asks past everything that's kept: only the server's own word counts here.
enum HTTPNow {
    static func item(_ client: any VideoClient, _ id: String) async throws -> Item? {
        try await AnswerCache.$fromServer.withValue(true) { try await client.item(id) }
    }
}
