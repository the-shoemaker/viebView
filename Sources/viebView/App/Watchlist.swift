import SwiftUI

/// What you mean to watch: your Plex watchlist (the one in every Plex app, also with what isn't on your server yet),
/// and on Jellyfin a playlist of yours called Watchlist. Films and shows only: an episode stands for its show.
@MainActor @Observable
final class Watchlist {
    static let shared = Watchlist()

    struct Entry: Codable, Hashable, Identifiable, Sendable {
        enum Origin: Codable, Hashable, Sendable {
            case plex
            /// The item on that server, and the playlist entry that takes it off again.
            case jellyfin(server: String, item: String, entry: String)
        }
        var id: String
        var title: String
        var year: Int?
        var kind: Item.Kind
        /// For what isn't on a server: Plex's own poster.
        var poster: String?
        var guid: String?
        var origin: Origin
    }

    /// Newest first, as the services keep them. Remembered, so Home shows them at once.
    private(set) var entries: [Entry] = Watchlist.kept { didSet { if entries != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: Whose.key("watchlist")) } } }
    private static var kept: [Entry] { UserDefaults.standard.data(forKey: Whose.key("watchlist")).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? [] }
    /// Someone else is watching now.
    func reread() { entries = Self.kept; lastLook = nil; built = nil }
    /// While a change is on its way, a look at the server mustn't undo it on screen.
    @ObservationIgnored private var changing = 0
    @ObservationIgnored private var lastLook: Date?

    private var store: LibraryStore { .shared }
    var isAvailable: Bool { store.plexUserToken != nil || !store.jellyfinClients.isEmpty }

    // MARK: Asking

    /// At most once a minute unless asked to.
    func refresh(force: Bool = false) async {
        if !force, let lastLook, Date().timeIntervalSince(lastLook) < 60 { return }
        lastLook = Date()
        var found: [Entry] = []
        var reached = false
        if let token = store.plexUserToken, let list = try? await PlexAccount.watchlist(token: token) {
            reached = true
            found += list.map { Entry(id: "plex " + $0.key, title: $0.title, year: $0.year, kind: $0.kind, poster: $0.poster, guid: $0.guid, origin: .plex) }
        }
        for client in store.jellyfinClients {
            guard let list = try? await client.watchlist() else { continue }
            reached = true
            found += list.map { Entry(id: "jellyfin \(client.serverID) \($0.item.ratingKey)", title: $0.item.title, year: $0.item.year, kind: $0.item.kind, poster: nil,
                                      guid: nil, origin: .jellyfin(server: client.serverID, item: $0.item.ratingKey, entry: $0.entry)) }
        }
        guard reached, changing == 0, found != entries else { return }
        withAnimation(.smooth(duration: 0.35)) { entries = found }
    }

    // MARK: In the libraries

    /// What the pages show: without a connection only what’s downloaded, as nothing can be said about the rest.
    var shown: [Entry] { LibraryStore.shared.showsDownloads ? entries.filter { local($0) != nil } : entries }
    /// The film or show on one of your servers, if it is there. As the list came; pages show it with what changed since.
    func local(_ entry: Entry) -> Item? {
        let found: Item? = switch entry.origin {
        case .plex: entry.guid.flatMap { index.byGuid[$0] }
        case .jellyfin(let server, let item, _): index.byKey[server + "/" + item]
        }
        return found.flatMap { store.isWithinReach($0) ? $0 : nil }
    }

    /// Built again when the libraries change, or arrive: at the start they're still empty.
    /// From the lists as they are: asked for every entry, copying the libraries each time froze Home for a second.
    @ObservationIgnored private var built: (stamp: [Int], index: (byGuid: [String: Item], byKey: [String: Item]))?
    private var index: (byGuid: [String: Item], byKey: [String: Item]) {
        let stamp = [store.libraryRevision, store.order(of: store.sources.first?.server)] + store.sources.map { store.lists[$0.id]?.count ?? -1 }
        if let built, built.stamp == stamp { return built.index }
        var byGuid: [String: Item] = [:], byKey: [String: Item] = [:]
        for source in store.sources.sorted(by: { store.order(of: $0.server) < store.order(of: $1.server) }) {
            for item in store.lists[source.id] ?? [] {
                if let guid = item.guid, byGuid[guid] == nil { byGuid[guid] = item }
                byKey[source.server + "/" + item.ratingKey] = item
            }
        }
        built = (stamp, (byGuid, byKey))
        return (byGuid, byKey)
    }

    // MARK: One item

    /// What stands on the list for it: the show for an episode or season.
    func entry(for item: Item) -> Entry? {
        if let client = store.client(for: item), client.kind == .jellyfin {
            let id = item.showID ?? item.ratingKey
            return entries.first { if case .jellyfin(let server, let it, _) = $0.origin { server == item.server && it == id } else { false } }
        }
        guard let guid = Self.guid(of: item) else { return nil }
        return entries.first { $0.guid == guid }
    }
    func contains(_ item: Item) -> Bool { entry(for: item) != nil }
    func canHold(_ item: Item) -> Bool { [.movie, .show, .season, .episode].contains(item.kind) && store.client(for: item) != nil && isAvailable }

    private static func guid(of item: Item) -> String? { item.kind == .episode || item.kind == .season ? item.showGuid : item.guid }

    /// Test runs with the demo only: these are on it.
    func pretend(_ items: [Item]) {
        guard AppInfo.isDemo else { return }
        entries = items.map { Entry(id: "jellyfin \($0.server ?? "") \($0.ratingKey)", title: $0.title, year: $0.year, kind: $0.kind == .movie ? .movie : .show, poster: nil, guid: $0.guid, origin: .jellyfin(server: $0.server ?? "", item: $0.ratingKey, entry: "")) }
    }

    func toggle(_ item: Item) async {
        guard let client = store.client(for: item) else { return }
        let adding = !contains(item)
        changing += 1
        defer { changing -= 1 }
        do {
            if client.kind == .jellyfin, let jellyfin = client as? JellyfinClient {
                let id = item.showID ?? item.ratingKey
                if adding {
                    let shown = Entry(id: "jellyfin \(jellyfin.serverID) \(id)", title: item.kind == .show || item.kind == .movie ? item.title : item.showName, year: item.year,
                                      kind: item.kind == .movie ? .movie : .show, poster: nil, guid: nil, origin: .jellyfin(server: jellyfin.serverID, item: id, entry: ""))
                    withAnimation(.smooth(duration: 0.3)) { entries.insert(shown, at: 0) }
                    try await jellyfin.addToWatchlist(id)
                } else if let old = entry(for: item), case .jellyfin(_, _, let entry) = old.origin {
                    withAnimation(.smooth(duration: 0.3)) { entries.removeAll { $0.id == old.id } }
                    if !entry.isEmpty { try await jellyfin.removeFromWatchlist(entry: entry) }
                }
            } else {
                guard let token = store.plexUserToken else { return }
                var guid = Self.guid(of: item)
                if guid == nil, let full = try? await client.item(item.showID ?? item.ratingKey) { guid = full.guid }
                // Only Plex's own matches can go on the list; libraries still on an old agent name films differently.
                guard let guid, guid.hasPrefix("plex://"), let key = guid.split(separator: "/").last.map(String.init) else {
                    store.notice = L("This one can’t go on your Plex watchlist: its library still uses an old agent.")
                    return
                }
                if adding {
                    let shown = Entry(id: "plex " + key, title: item.kind == .show || item.kind == .movie ? item.title : item.showName, year: item.year,
                                      kind: item.kind == .movie ? .movie : .show, poster: nil, guid: guid, origin: .plex)
                    withAnimation(.smooth(duration: 0.3)) { entries.insert(shown, at: 0) }
                } else {
                    withAnimation(.smooth(duration: 0.3)) { entries.removeAll { $0.guid == guid } }
                }
                try await PlexAccount.setWatchlisted(key, adding, token: token)
            }
            store.notice = adding ? L("On your watchlist.") : L("Off your watchlist.")
            // The services' own entries (posters, the playlist's entry numbers) come with the next look.
            lastLook = nil
            Task { try? await Task.sleep(for: .seconds(1.5)); await refresh(force: true) }
        } catch {
            store.notice = adding ? L("It couldn’t be added to your watchlist.") : L("It couldn’t be taken off your watchlist.")
            lastLook = nil
            Task { await refresh(force: true) }
        }
    }
}
