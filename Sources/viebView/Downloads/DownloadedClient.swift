import Foundation

/// Stands in for a server that can't be reached: everything it says comes from what's downloaded. The pages don't know the difference.
struct DownloadedClient: BareClient {
    let serverID: String
    var kind: MediaServer.Kind
    var baseURL: String { "downloads://" + serverID }
    var headers: [String: String] { [:] }

    func item(_ id: String) async throws -> Item? {
        guard let item = await Downloads.shared.kept(serverID, id) else { throw PlexError.unreachable }
        return item
    }
    func items(_ library: Library) async throws -> [Item] { await Downloads.shared.items(serverID, library) }
    func children(_ id: String) async throws -> [Item] { await Downloads.shared.children(serverID, id) }
    func episodes(ofShow id: String) async throws -> [Item] { await Downloads.shared.episodes(serverID, id) }
    func continueWatching() async throws -> [Item] { await Downloads.shared.begun(serverID) }
    func nextUp() async throws -> [Item] { await Downloads.shared.next(serverID) }
    func history() async throws -> [Item] { await Downloads.shared.seen(serverID) }
    func rated() async throws -> [Item] { await Downloads.shared.rated(serverID) }
    func recentlyAdded(_ library: Library) async throws -> [Item] { await Downloads.shared.newest(serverID, library) }
    func search(_ text: String) async throws -> [Item] { await Downloads.shared.find(serverID, text) }
    func filmography(_ person: Person) async throws -> [Item] { await Downloads.shared.with(serverID, person, episodes: false) }
    func appearances(_ person: Person) async throws -> [Item] { await Downloads.shared.with(serverID, person, episodes: true) }
    func fileURL(_ item: Item, media: Media, part: Part) -> URL? { nil }
    func setWatched(_ item: Item, _ watched: Bool) async throws { await Downloads.shared.mark(item, watched) }
    func report(_ report: PlaybackReport) async { await Downloads.shared.report(report) }
}

/// One film or episode played from this device. Everything else about it still comes from its server, while that's there.
struct LocalCopy: BareClient {
    let download: Download
    let forward: (any VideoClient)?
    private let away: DownloadedClient

    init(_ download: Download, forward: (any VideoClient)?, kind: MediaServer.Kind) {
        self.download = download; self.forward = forward
        away = DownloadedClient(serverID: download.item.server ?? "", kind: kind)
    }
    private var other: any VideoClient { forward ?? away }
    var serverID: String { away.serverID }
    var baseURL: String { other.baseURL }
    var headers: [String: String] { forward?.headers ?? [:] }
    var kind: MediaServer.Kind { away.kind }

    /// What reads the film itself.
    var source: (any ByteSource)? {
        if let file = download.file { return LocalFile(download.directory.appendingPathComponent(file)) }
        return PiecedFile(download)
    }

    /// As it lies here. The server only adds where you are in it, if it knows better.
    func item(_ id: String) async throws -> Item? {
        guard id == download.item.ratingKey else { return try await other.item(id) }
        var item = await Downloads.shared.kept(serverID, id) ?? download.item
        if let forward, let fresh = await Self.quickly({ try? await HTTPNow.item(forward, id) }) ?? nil {
            if await Downloads.shared.pending[download.id] == nil { item.viewOffset = fresh.viewOffset; item.viewCount = fresh.viewCount; item.lastViewedAt = fresh.lastViewedAt }
            if !fresh.markers.isEmpty { item.markers = fresh.markers }
            if !fresh.chapters.isEmpty { item.chapters = fresh.chapters }
        }
        if var media = download.media, var part = media.part {
            let original = item.media.first { $0.id == download.mediaID }?.part?.streams ?? []
            // Subtitles in files of their own: only those that are here.
            part.streams = part.streams.filter { !$0.isExternal || download.subtitles[$0.id] != nil }
            if download.converts { part.streams += original.filter { $0.kind == .subtitle && download.subtitles[$0.id] != nil }.map { var s = $0; s.index = nil; s.key = download.subtitles[$0.id]; return s } }
            media.parts = [part] + media.parts.dropFirst()
            item.media = [media] + item.media.filter { $0.id != media.id }
        }
        return item
    }

    /// Nothing waits long for a server that's only asked for details.
    private static func quickly<T: Sendable>(_ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    func children(_ id: String) async throws -> [Item] { try await other.children(id) }
    func episodes(ofShow id: String) async throws -> [Item] {
        if let forward, let all = await Self.quickly({ try? await forward.episodes(ofShow: id) }) { return all }
        return try await away.episodes(ofShow: id)
    }
    func continueWatching() async throws -> [Item] { try await other.continueWatching() }
    func nextUp() async throws -> [Item] { try await other.nextUp() }
    func setWatched(_ item: Item, _ watched: Bool) async throws { try await other.setWatched(item, watched) }
    func report(_ report: PlaybackReport) async {
        // Noted here in any case: the connection may be gone without anybody having noticed.
        await away.report(report)
        await forward?.report(report)
    }
    func select(part: Part, audio: Stream?, subtitle: Stream?) async { if !download.converts { await forward?.select(part: part, audio: audio, subtitle: subtitle) } }
    func fileURL(_ item: Item, media: Media, part: Part) -> URL? { download.directory }
    func subtitleURL(_ item: Item, media: Media, stream: Stream) -> URL? {
        if let name = download.subtitles[stream.id] { return download.directory.appendingPathComponent(name) }
        return forward?.subtitleURL(item, media: media, stream: stream)
    }
    func previews(_ item: Item, media: Media, part: Part) async -> PreviewSource? {
        guard let kept = download.previews else { return await forward?.previews(item, media: media, part: part) }
        let files = kept.files.map(download.directory.appendingPathComponent)
        if kept.isBIF { return files.first.map(PreviewSource.bif) }
        return .tiles(urls: files, interval: kept.interval, columns: kept.columns, rows: kept.rows, width: kept.width, height: kept.height)
    }
    func findSubtitles(_ item: Item, language: String) async throws -> [SubtitleOffer] { try await forward?.findSubtitles(item, language: language) ?? [] }
    func fetchSubtitle(_ item: Item, _ offer: SubtitleOffer) async throws {
        guard let forward else { throw PlexError.unreachable }
        try await forward.fetchSubtitle(item, offer)
    }
}

/// The library as it looks from what's here.
extension Downloads {
    private func mine(_ server: String) -> [Item] { list.filter { $0.isDone && $0.item.server == server }.map(\.item) }

    private func order(_ a: Item, _ b: Item) -> Bool { (a.parentIndex ?? 0, a.index ?? 0) < (b.parentIndex ?? 0, b.index ?? 0) }

    /// A show or season with the numbers of what's here.
    private func counted(_ item: Item, _ episodes: [Item]) -> Item {
        var item = item
        let all = episodes, episodes = item.kind == .show ? Order.story(all) : all
        if item.kind == .show { item.aside = all.count > episodes.count ? [all.count - episodes.count, all.filter { Order.isSpecial($0) && $0.isWatched }.count] : nil }
        item.leafCount = episodes.count
        item.viewedLeafCount = episodes.filter(\.isWatched).count
        item.lastViewedAt = all.compactMap(\.lastViewedAt).max() ?? item.lastViewedAt
        if item.kind == .show { item.childCount = Set(episodes.compactMap(\.parentIndex)).count }
        return item
    }

    private func shows(_ server: String) -> [Item] {
        Dictionary(grouping: mine(server).filter { $0.kind == .episode && $0.grandparentRatingKey != nil }) { $0.grandparentRatingKey! }.map { key, episodes in
            let e = episodes[0]
            let show = shelves[server + "/" + key] ?? Item(kind: .show, ratingKey: key, key: "", title: e.showName, thumb: e.showThumb, art: e.showArt ?? e.art, library: e.library, server: server, isPartial: true)
            return counted(show, episodes)
        }
    }

    func kept(_ server: String, _ id: String) -> Item? {
        if let one = self[server + "/" + id] { return one.item }
        if let show = shows(server).first(where: { $0.ratingKey == id }) { return show }
        return shelves[server + "/" + id].map { shelf in counted(shelf, mine(server).filter { $0.parentRatingKey == id }) }
    }

    func items(_ server: String, _ library: Library) -> [Item] {
        let all = library.kind == .shows ? shows(server) : library.kind == .movies ? mine(server).filter { $0.kind == .movie } : shows(server) + mine(server).filter { $0.kind == .movie }
        let only = LibraryStore.shared.sources.filter { $0.server == server && $0.library.kind == library.kind }.count < 2
        return all.filter { $0.library == library.id || only && $0.library == nil }.sorted { $0.sortKey.localizedStandardCompare($1.sortKey) == .orderedAscending }
    }

    func children(_ server: String, _ id: String) -> [Item] {
        let episodes = mine(server).filter { $0.kind == .episode }
        let own = episodes.filter { $0.parentRatingKey == id }
        if !own.isEmpty { return own.sorted(by: order) }
        return Dictionary(grouping: episodes.filter { $0.grandparentRatingKey == id && $0.parentRatingKey != nil }) { $0.parentRatingKey! }.map { key, all in
            let e = all[0]
            var season = shelves[server + "/" + key] ?? Item(kind: .season, ratingKey: key, key: "", title: e.parentIndex.map(Item.season) ?? L("Season"), parentTitle: e.showName, parentRatingKey: id, thumb: e.showThumb, server: server)
            season.index = season.index ?? e.parentIndex
            return counted(season, all)
        }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }
    func episodes(_ server: String, _ show: String) -> [Item] { mine(server).filter { $0.kind == .episode && $0.grandparentRatingKey == show }.sorted(by: order) }

    func begun(_ server: String) -> [Item] { mine(server).filter { $0.progress != nil }.sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) } }

    /// The next one of every show that's here and isn't begun.
    func next(_ server: String) -> [Item] {
        let begun = Set(begun(server).compactMap(\.grandparentRatingKey))
        return shows(server).filter { !begun.contains($0.ratingKey) }.sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }.compactMap { show in
            let all = Order.story(episodes(server, show.ratingKey))
            let after = all.lastIndex(where: \.isWatched).map { all[($0 + 1)...] } ?? all[...]
            return after.first { !$0.isWatched }
        }
    }
    func seen(_ server: String) -> [Item] { mine(server).filter { $0.lastViewedAt != nil && ($0.isWatched || $0.progress != nil) }.sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) } }

    func rated(_ server: String) -> [Item] { mine(server).filter { $0.kind == .episode && ($0.userRating ?? 0) > 0 } }

    func newest(_ server: String, _ library: Library) -> [Item] {
        list.filter { $0.isDone && $0.item.server == server && ($0.item.library == library.id || $0.item.library == nil) && ($0.item.kind == .episode) == (library.kind == .shows) }
            .sorted { ($0.finished ?? $0.added) > ($1.finished ?? $1.added) }.map(\.item)
    }
    func find(_ server: String, _ text: String) -> [Item] { (shows(server) + mine(server)).filter { $0.title.localizedStandardContains(text) || $0.originalTitle?.localizedStandardContains(text) == true } }
    func with(_ server: String, _ person: Person, episodes: Bool) -> [Item] {
        (episodes ? mine(server).filter { $0.kind == .episode } : shows(server) + mine(server).filter { $0.kind != .episode })
            .filter { $0.cast.contains { $0.id == person.id || $0.name == person.name } || $0.directors.contains(person.name) || $0.writers.contains(person.name) }
    }

    func mark(_ item: Item, _ watched: Bool) {
        let all = item.kind == .show || item.kind == .season ? finished.map(\.item).filter { $0.server == item.server && ($0.parentRatingKey == item.ratingKey || $0.grandparentRatingKey == item.ratingKey) } : [item]
        for one in all { saw(one, at: nil, watched: watched) }
    }
    func report(_ r: PlaybackReport) {
        guard r.position > 5 else { return }
        if r.duration > 0, r.position / r.duration > 0.92 { if self[r.item.id]?.item.isWatched != true || self[r.item.id]?.item.progress != nil { saw(r.item, at: nil, watched: true) } }
        else { saw(r.item, at: r.position, watched: nil) }
    }

    /// Whether to play the copy here. The original always; a smaller version where the server's own can't be had, or costs mobile data.
    func copy(for item: Item, mediaID: String? = nil, force: Bool = false) -> LocalCopy? {
        guard let d = self[item.id], d.isDone, mediaID == nil || mediaID == d.mediaID else { return nil }
        let store = LibraryStore.shared, away = store.usesDownloads(item.server)
        guard force || !d.converts || Self.prefersSmall || away || Connection.shared.isMobile || store.unreachable.contains(item.server ?? "") else { return nil }
        return LocalCopy(d, forward: away ? nil : store.wire(item.server), kind: store.server(item.server)?.kind ?? .plex)
    }
}
