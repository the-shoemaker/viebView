import Foundation

/// The same film or show on several of your servers: found by Plex's own name for it, The Movie Database's number, or title and year.
/// The pages show it once, and playing picks the copy that suits best.
@MainActor final class Copies {
    static let shared = Copies()
    private var store: LibraryStore { .shared }

    /// Every film and show that's on more than one server, the main server's first in each.
    private var groups: [[Item]] = []
    private var place: [String: Int] = [:]
    private var stamp = ""

    /// Which copy is played.
    enum Choice: String, CaseIterable, Identifiable {
        case best, main
        var id: String { rawValue }
        var title: String { self == .best ? L("Best Quality There Is") : L("Default Server First") }
    }

    // MARK: Finding them

    private func update() {
        // Read in any case, so pages notice when a list arrives.
        let now = store.isMerging ? "\(store.listsRevision)|\(store.mainServer ?? "")|\(store.lists.count)" : ""
        guard now != stamp else { return }
        stamp = now
        groups = []; place = [:]
        guard store.isMerging else { return }

        struct Group { var items: [Item]; var guid: String?; var tmdb: Int? }
        var all: [Group] = [], byGuid: [String: Int] = [:], byNumber: [String: Int] = [:], byName: [String: [Int]] = [:]
        for source in store.sources.enumerated().sorted(by: { (store.order(of: $0.element.server), $0.offset) < (store.order(of: $1.element.server), $1.offset) }).map(\.element) {
            for item in store.lists[source.id] ?? [] where item.kind == .movie || item.kind == .show {
                let kind = item.kind.rawValue + "|", guid = item.guid.flatMap { $0.hasPrefix("plex://") ? $0 : nil }
                let names = Set([item.title, item.originalTitle ?? ""].map(Self.plain).filter { !$0.isEmpty })
                /// Never two of the same server together: those are two on purpose (another cut, say).
                func fits(_ i: Int) -> Bool { !all[i].items.contains { $0.server == item.server } }
                var found = guid.flatMap { byGuid[$0] }.flatMap { fits($0) ? $0 : nil }
                if found == nil, let n = item.tmdb { found = byNumber[kind + String(n)].flatMap { fits($0) ? $0 : nil } }
                if found == nil {
                    found = names.lazy.flatMap { byName[kind + $0] ?? [] }.first { i in
                        // Known by different numbers they're different, however much alike the names.
                        fits(i) && !(guid != nil && all[i].guid != nil) && !(item.tmdb != nil && all[i].tmdb != nil) && Self.alike(all[i].items[0], item)
                    }
                }
                let i = found ?? all.count
                if found == nil { all.append(Group(items: [], guid: nil, tmdb: nil)) }
                all[i].items.append(item)
                if let guid { all[i].guid = all[i].guid ?? guid; if byGuid[guid] == nil { byGuid[guid] = i } }
                if let n = item.tmdb { all[i].tmdb = all[i].tmdb ?? n; if byNumber[kind + String(n)] == nil { byNumber[kind + String(n)] = i } }
                for name in names where byName[kind + name]?.contains(i) != true { byName[kind + name, default: []].append(i) }
            }
        }
        for group in all where group.items.count > 1 {
            for item in group.items { place[item.id] = groups.count }
            groups.append(group.items)
        }
    }

    static func plain(_ title: String) -> String {
        String(title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).replacingOccurrences(of: "&", with: "and").filter { $0.isLetter || $0.isNumber })
    }
    /// Of the same name: the same year, or one beside it and the same length.
    private static func alike(_ a: Item, _ b: Item) -> Bool {
        guard let x = a.year, let y = b.year else { return false }
        if x == y || a.kind == .show && abs(x - y) == 1 { return true }
        guard abs(x - y) == 1, a.kind == .movie, a.seconds > 0, b.seconds > 0 else { return false }
        return abs(a.seconds - b.seconds) < a.seconds * 0.03
    }

    /// All copies of a film or show, the main server's first; only itself if there's no other.
    func all(_ item: Item) -> [Item] {
        guard store.isMerging else { return [item] }
        update()
        return place[item.id].map { groups[$0] } ?? [item]
    }
    /// By server and number, for the show of an episode.
    private func all(server: String?, key: String) -> [Item]? {
        guard store.isMerging, let server else { return nil }
        update()
        return place[server + "/" + key].map { groups[$0] }
    }

    /// The same for every copy: for shows, films, seasons and episodes alike.
    func key(_ item: Item) -> String {
        guard store.isMerging else { return item.id }
        switch item.kind {
        case .movie, .show: return all(item)[0].id
        case .season: return showKey(item) + "/S\(item.index ?? -1)"
        case .episode:
            guard item.showID != nil, let season = item.parentIndex, let number = item.index else { return item.id }
            return showKey(item) + "/S\(season)E\(number)"
        default: return item.id
        }
    }
    /// Its show, wherever the episode comes from.
    func showKey(_ item: Item) -> String {
        guard let show = item.showID else { return item.id }
        return all(server: item.server, key: show)?.first?.id ?? (item.server.map { $0 + "/" } ?? "") + show
    }

    /// Each once: the first of them stays.
    func once(_ items: [Item]) -> [Item] {
        guard store.isMerging else { return items }
        var seen = Set<String>()
        return items.filter { seen.insert(key($0)).inserted }
    }

    /// There's another one of it somewhere: known at once for films and shows, for an episode as far as its show goes.
    func others(_ item: Item) -> [Item] {
        switch item.kind {
        case .movie, .show: all(item).filter { $0.id != item.id }
        case .season, .episode: (item.showID.flatMap { all(server: item.server, key: $0) } ?? []).filter { $0.server != item.server }
        default: []
        }
    }

    /// The other copies themselves, from the servers that can be reached; an episode's by its number in the show.
    func find(_ item: Item) async -> [Item] {
        let others = others(item).filter { isThere($0.server) }
        guard !others.isEmpty else { return [] }
        if item.kind == .movie || item.kind == .show { return others }
        guard let number = item.index else { return [] }
        let clients = others.compactMap { show in store.client(show.server).map { (show.ratingKey, $0) } }
        let isSeason = item.kind == .season, season = item.parentIndex
        return await withTaskGroup(of: Item?.self) { group in
            for (show, client) in clients {
                group.addTask {
                    await first(within: 4) {
                        isSeason ? (try? await client.children(show))?.first { $0.index == number }
                            : (try? await client.episodes(ofShow: show))?.first { $0.index == number && ($0.parentIndex ?? 1) == (season ?? 1) }
                    }
                }
            }
            var found: [Item] = []
            for await one in group { if let one { found.append(one) } }
            return found.sorted { store.order(of: $0.server) < store.order(of: $1.server) }
        }
    }
    /// With their versions and tracks.
    func details(_ item: Item) async -> [Item] {
        let clients = await find(item).compactMap { one in store.client(one.server).map { (one.ratingKey, $0) } }
        return await withTaskGroup(of: Item?.self) { group in
            for (key, client) in clients { group.addTask { await first(within: 4) { try? await client.item(key) } } }
            var found: [Item] = []
            for await one in group { if let one, one.media.first?.part != nil { found.append(one) } }
            return found.sorted { store.order(of: $0.server) < store.order(of: $1.server) }
        }
    }
    private func isThere(_ server: String?) -> Bool {
        guard let server else { return false }
        return !store.usesDownloads(server) && !store.unreachable.contains(server) && store.connected.contains(server)
    }

    // MARK: Which one to play

    /// The one that has your language, then the better picture. The main server's where it makes no real difference: it's usually the one nearby.
    func best(of copies: [Item], memory: TrackMemory?) -> Item? {
        guard copies.count > 1 else { return copies.first }
        if store.playsFrom == .main, let own = copies.first(where: { $0.server == store.mainServer }) { return own }
        // What would be picked if one file had it all.
        let pool = copies.flatMap { $0.media.first?.part?.streams ?? [] }
        let ideal = TrackChoice.pick(pool, countries: copies.lazy.map(\.countries).first { !$0.isEmpty } ?? [], prefs: .current, memory: memory)
        func score(_ item: Item) -> Double {
            guard let media = item.media.first else { return -1 }
            let streams = media.part?.streams ?? []
            var points = 0.0
            if let audio = ideal.audio, audio.language != nil { points += streams.contains { $0.kind == .audio && Languages.same($0.language, audio.language) } ? 1000 : 0 }
            if let subtitle = ideal.subtitle, !subtitle.isForced { points += streams.contains { $0.kind == .subtitle && Languages.same($0.language, subtitle.language) } ? 500 : 0 }
            points += picture(media, on: item.server)
            if item.server == store.mainServer { points += 6 }
            if let server = item.server, let address = store.client(server)?.baseURL {
                // Plex's detour carries 2 Mbit/s at most: only if there's nothing else.
                if store.server(server)?.isRelay(address) == true { points -= 200 }
                else if store.server(server)?.isLocal(address) == true { points += 2 }
            }
            return points
        }
        return copies.enumerated().max { (score($0.element), -$0.offset) < (score($1.element), -$1.offset) }?.element
    }

    /// 0 to about 100: size first, then HDR, then how much there is of it.
    private func picture(_ media: Media, on server: String?) -> Double {
        var points: Double = switch media.resolutionLabel { case "4K": 60; case "1080p": 40; case "720p": 20; case "576p": 6; default: 0 }
        if media.hdr != nil { points += 12 }
        let rate = Double(media.bitrate ?? 0)
        if rate > 0 { points += min(12, log2(max(rate / 1000, 1)) * 2) }
        // It didn't come through whole the last times: then it would be made smaller, whatever it is.
        if let carried = Self.carried(server), rate > 0, rate * 1000 > carried { points = min(points, carried > 12_000_000 ? 42 : carried > 5_000_000 ? 30 : 15) }
        return points
    }

    // MARK: What a server's connection carries

    private static var speeds: [String: [Double]] = UserDefaults.standard.dictionary(forKey: "serverSpeeds") as? [String: [Double]] ?? [:]
    private static func carried(_ server: String?) -> Double? {
        guard let server, let known = speeds[server], known.count == 2, Date().timeIntervalSince1970 - known[1] < 5 * 86400 else { return nil }
        return known[0]
    }
    /// From the player: this had to be made smaller to come through (or, with nil, it came through as it is).
    static func note(_ server: String?, carries bps: Double?) {
        guard let server, !AppInfo.isDemo, (speeds[server] != nil) != (bps == nil) || bps != nil else { return }
        speeds[server] = bps.map { [$0, Date().timeIntervalSince1970] }
        UserDefaults.standard.set(speeds, forKey: "serverSpeeds")
    }

    // MARK: Shows

    /// Every episode, also those only another server has.
    func episodes(ofShow id: String, on server: String?) async throws -> [Item] {
        guard let client = store.client(server) else { throw PlexError.unreachable }
        let others = (all(server: server, key: id) ?? []).filter { $0.server != server && isThere($0.server) }
        guard !others.isEmpty else { return try await client.episodes(ofShow: id) }
        let own = try? await client.episodes(ofShow: id), more = await ask(others) { try? await $0.episodes(ofShow: $1) }
        guard own != nil || !more.isEmpty else { throw PlexError.unreachable }
        return joined([own ?? []] + more) { ($0.parentIndex ?? 1, $0.index ?? -1) }.sorted { (Self.last($0.parentIndex ?? 1), $0.index ?? 0) < (Self.last($1.parentIndex ?? 1), $1.index ?? 0) }
    }
    /// The seasons, also those only another server has.
    func seasons(ofShow id: String, on server: String?) async throws -> [Item] {
        guard let client = store.client(server) else { throw PlexError.unreachable }
        let others = (all(server: server, key: id) ?? []).filter { $0.server != server && isThere($0.server) }
        guard !others.isEmpty else { return try await client.children(id) }
        let own = try? await client.children(id), more = await ask(others) { try? await $0.children($1) }
        guard own != nil || !more.isEmpty else { throw PlexError.unreachable }
        return joined([own ?? []] + more) { (0, $0.index ?? -1) }.sorted { Self.last($0.index ?? 1) < Self.last($1.index ?? 1) }
    }
    /// A season's episodes: the season itself is one server's, what's missing in it may be on another.
    func episodes(ofSeason season: Item) async throws -> [Item] {
        guard let client = store.client(for: season) else { throw PlexError.unreachable }
        let own = try await client.children(season.ratingKey)
        guard let number = season.index ?? own.first?.parentIndex, let show = season.showID ?? own.first?.grandparentRatingKey else { return own }
        let others = (all(server: season.server, key: show) ?? []).filter { $0.server != season.server && isThere($0.server) }
        guard !others.isEmpty else { return own }
        let more = await ask(others) { try? await $0.episodes(ofShow: $1) }.map { $0.filter { ($0.parentIndex ?? 1) == number } }
        return joined([own] + more) { (0, $0.index ?? -1) }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }
    /// Specials after everything else.
    private static func last(_ season: Int) -> Int { season == 0 ? .max : season }

    private func ask(_ shows: [Item], _ question: @escaping @Sendable (any VideoClient, String) async -> [Item]?) async -> [[Item]] {
        let clients = shows.compactMap { show in store.client(show.server).map { ($0, show.ratingKey) } }
        return await withTaskGroup(of: (Int, [Item]?).self) { group in
            for (i, (client, key)) in clients.enumerated() { group.addTask { (i, await first(within: 5) { await question(client, key) }) } }
            var found: [(Int, [Item])] = []
            for await (i, items) in group { if let items { found.append((i, items)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
    /// The first list's, then what the next ones have besides, everything with the latest of where you are in it.
    private func joined(_ lists: [[Item]], by number: (Item) -> (Int, Int)) -> [Item] {
        var result: [Item] = [], at: [String: Int] = [:]
        for list in lists {
            let before = result.count
            for item in list {
                let n = number(item), key = "\(n.0)/\(n.1)"
                if n.1 >= 0, let i = at[key], i < before { result[i] = Self.together([result[i], item]) } else { result.append(item) }
            }
            for i in before..<result.count { let n = number(result[i]); if at["\(n.0)/\(n.1)"] == nil { at["\(n.0)/\(n.1)"] = i } }
        }
        return result
    }

    // MARK: Where you are

    /// The first one, with what's known from all of them: seen where it was seen anywhere, and the latest place.
    static func together(_ copies: [Item]) -> Item {
        guard var item = copies.first, copies.count > 1 else { return copies[0] }
        switch item.kind {
        case .show, .season:
            let most = copies.max { ($0.viewedLeafCount ?? 0) < ($1.viewedLeafCount ?? 0) }?.viewedLeafCount
            item.viewedLeafCount = most.map { min($0, item.leafCount ?? $0) }
        default:
            if let latest = copies.filter({ $0.lastViewedAt != nil && ($0.progress != nil || $0.isWatched) }).max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }) { item.viewOffset = latest.viewOffset }
            item.viewCount = copies.compactMap(\.viewCount).max()
        }
        item.lastViewedAt = copies.compactMap(\.lastViewedAt).max()
        return item
    }

    /// Seen or not, told to the other servers that have it too.
    func passOn(_ item: Item, watched: Bool) {
        guard store.keepsInStep, !AppInfo.staysQuiet, !others(item).isEmpty else { return }
        Task { for one in await find(item) { try? await store.client(for: one)?.setWatched(one, watched) } }
    }
    /// Many episodes of one show, one after the other.
    func passOn(_ changes: [(Item, Bool)]) async {
        guard store.keepsInStep, !AppInfo.staysQuiet, let first = changes.first?.0, let show = first.showID else { return }
        for other in (all(server: first.server, key: show) ?? []).filter({ $0.server != first.server && isThere($0.server) }) {
            guard let client = store.client(other.server), let theirs = try? await client.episodes(ofShow: other.ratingKey) else { continue }
            for (each, seen) in changes {
                if let one = theirs.first(where: { $0.index == each.index && ($0.parentIndex ?? 1) == (each.parentIndex ?? 1) }), one.isWatched != seen { try? await client.setWatched(one, seen) }
            }
        }
    }
    /// Where you stopped.
    func passOn(_ item: Item, at seconds: Double, duration: Double) {
        guard store.keepsInStep, !AppInfo.staysQuiet, seconds > 60, !others(item).isEmpty else { return }
        Task {
            for one in await find(item) {
                // Another cut of it: the same minute would be another scene.
                let length = one.seconds
                guard length > 0, abs(length - duration) < max(90, duration * 0.04) else { continue }
                await store.client(for: one)?.report(PlaybackReport(item: one, state: .stopped, position: min(seconds, length - 5), duration: length, session: UUID().uuidString.lowercased(), media: one.media.first, converting: false))
            }
        }
    }
}

extension LibraryStore {
    // MARK: Several servers as one

    /// Servers with a library that's on, in that order.
    var usedServers: [String] { sources.reduce(into: []) { if !$0.contains($1.server) { $0.append($1.server) } } }
    /// The one that counts as yours: things from it bear no name, and its libraries take in the others'.
    var mainServer: String? { let used = usedServers; return defaultServer.flatMap { used.contains($0) ? $0 : nil } ?? used.first }
    func order(of server: String?) -> Int { server == mainServer ? -1 : usedServers.firstIndex { $0 == server } ?? .max }
    var isMerging: Bool { combines && sources.contains { $0.server != sources[0].server } }

    /// The libraries as the pages list them: with several servers together, one "Films" for all of them.
    var shown: [Source] { isMerging ? sources.filter { host(of: $0).id == $0.id } : sources }
    var movieSources: [Source] { shown.filter { $0.library.kind == .movies } }

    /// Which library takes this one in: the main server's of the same name, or else its first of the same kind.
    func host(of source: Source) -> Source {
        guard isMerging, source.library.kind != .mixed else { return source }
        let main = mainServer
        guard source.server != main else { return source }
        let alike = sources.filter { $0.library.kind == source.library.kind }
        let mine = alike.filter { $0.server == main }
        // The main server has none of the kind: the next one's then.
        let hosts = mine.isEmpty ? alike.filter { $0.server == alike[0].server } : mine
        if hosts.contains(source) { return source }
        return hosts.first { $0.library.title.localizedCaseInsensitiveCompare(source.library.title) == .orderedSame } ?? hosts[0]
    }
    func guests(of source: Source) -> [Source] { isMerging ? sources.filter { $0.id != source.id && host(of: $0).id == source.id } : [] }

    /// Whose it is, if it's only on another server than yours.
    func origin(of item: Item) -> String? {
        guard let server = item.server, server != PlexTrailers.serverID, sources.contains(where: { $0.server != server }), let main = mainServer, server != main else { return nil }
        if isMerging, Copies.shared.others(item).contains(where: { $0.server == main }), item.kind == .movie || item.kind == .show { return nil }
        return self.server(server)?.name
    }
}
