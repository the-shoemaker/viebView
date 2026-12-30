import Observation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Sign-ins, the servers and what's in the libraries you've switched on, as one collection.
@MainActor @Observable
final class LibraryStore {
    static let shared = LibraryStore()

    enum Phase: Equatable { case signedOut, waitingForSignIn, connecting, ready, failed(String) }
    /// One library that's switched on.
    struct Source: Codable, Hashable, Identifiable {
        var server: String
        var library: Library
        var id: String { server + "/" + library.id }
    }

    /// The libraries stand on more than one server: lists go by server then.
    var isSpread: Bool { Set(shown.map(\.server)).count > 1 }
    /// The servers a library's things come from, once there are several. `headed`: its own server's name stands above already, so it's only said if others join in.
    func origins(of source: Source, headed: Bool = false) -> String? {
        let all = ([source] + guests(of: source)).reduce(into: [String]()) { if !$0.contains($1.server) { $0.append($1.server) } }
        guard usedServers.count > 1, !headed || all.count > 1 else { return nil }
        return all.compactMap { server($0)?.name }.joined(separator: " + ")
    }
    /// The servers with something in them, yours first, for lists that go by server.
    var serversInOrder: [MediaServer] { servers.filter { $0.id == mainServer } + servers.filter { $0.id != mainServer } }

    private(set) var phase = Phase.connecting
    /// From your Plex account and your Jellyfin sign-ins.
    var servers: [MediaServer] {
        var all = plexServers
        // A server both accounts can open is there once, as yours.
        for server in more.flatMap(\.servers) where !all.contains(where: { $0.id == server.id }) { all.append(server) }
        return all + jellyfin
    }
    private var plexServers: [MediaServer] = []
    /// Other Plex accounts whose films and shows are shown together with yours.
    private(set) var more: [PlexLogin] = [] { didSet { if !isDemo, !swapping, more != oldValue { Self.keep(more, "plexMore"); if more.map(\.id) != oldValue.map(\.id) { SettingsSync.shared.accountsChanged() } } } }
    private var jellyfin: [MediaServer] = [] { didSet { if !isDemo, !swapping, jellyfin != oldValue { Self.keep(jellyfin, "jellyfin"); SettingsSync.shared.accountsChanged() } } }
    private static func keep<T: Codable>(_ list: [T], _ name: String, of person: String? = nil) {
        Keychain.write(list.isEmpty ? nil : (try? JSONEncoder().encode(list)).map { String(decoding: $0, as: UTF8.self) }, Whose.key(name, of: person))
    }
    private static func kept<T: Codable>(_ name: String) -> [T] {
        Keychain.read(Whose.key(name)).flatMap { try? JSONDecoder().decode([T].self, from: Data($0.utf8)) } ?? []
    }

    private(set) var sources: [Source] = [] { didSet { if !isDemo, !swapping { defaults.set(try? JSONEncoder().encode(sources), forKey: Whose.key("sources")) } } }
    /// By server: how to reach it, what it has, and whether we're trying or failed to reach it.
    private var clients: [String: any VideoClient] = [:] {
        didSet { if clients.contains(where: { oldValue[$0.key]?.baseURL != $0.value.baseURL || oldValue[$0.key]?.token != $0.value.token }) { PictureWave.shared.again() } }
    }
    private(set) var libraries: [String: [Library]] = [:]
    private(set) var checking: Set<String> = []
    private(set) var unreachable: Set<String> = [] { didSet { if unreachable != oldValue { offlineChanged(); if !oldValue.subtracting(unreachable).isEmpty { PictureWave.shared.again() } } } }

    /// Every film or show of each library that's on, by source id.
    private(set) var lists: [String: [Item]] = [:] { didSet { listsRevision += 1; asides = nil } }
    /// Specials by show, for shows that come from another list than the library's own.
    @ObservationIgnored private var asides: [String: [Int]]?
    private func aside(_ id: String) -> [Int]? {
        if asides == nil { asides = [:]; for list in lists.values where list.first?.kind == .show { for show in list { if let one = show.aside { asides?[show.id] = one } } } }
        return asides?[id]
    }
    @ObservationIgnored private(set) var listsRevision = 0
    /// Collections of each library, once asked for.
    private(set) var collections: [String: [Item]] = [:]
    /// Watched and resume points changed here, until the lists are loaded again.
    private(set) var watched: [String: Bool] = [:]
    private(set) var offsets: [String: Double] = [:]
    /// Ratings given here, until the lists are loaded again.
    private(set) var ratings: [String: Double] = [:]
    private var hearts: [String: Bool] = [:]
    /// Something was rated, and the server has it: the page of everything rated asks again.
    private(set) var ratedRevision = 0
    @ObservationIgnored private var rating: [String: Task<Void, Never>] = [:]
    private(set) var isOffline = false
    /// Counts up when something was watched or added, so open pages and the home page look again.
    private(set) var revision = 0
    /// Counts up when films or shows were added or removed.
    private(set) var libraryRevision = 0
    /// Back after a while away: where you got to may have changed on another device, so Home asks again.
    private(set) var progressRevision = 0
    @ObservationIgnored private var leftAt: Date?
    var notice: String?

    /// Several servers: which one is yours (nil: the first), whether the others' libraries join it, which copy plays, and whether what you've seen is told to all of them.
    var defaultServer: String? = Whose.choice("defaultServer") { didSet { if defaultServer != oldValue { Whose.keep("defaultServer", defaultServer); mergingChanged() } } }
    var combines = Whose.choice("combines") != "no" { didSet { if combines != oldValue { Whose.keep("combines", combines ? nil : "no"); mergingChanged() } } }
    var playsFrom = Whose.choice("playsFrom").flatMap(Copies.Choice.init) ?? .best { didSet { if playsFrom != oldValue { Whose.keep("playsFrom", playsFrom.rawValue) } } }
    var keepsInStep = Whose.choice("keepsInStep") != "no" { didSet { if keepsInStep != oldValue { Whose.keep("keepsInStep", keepsInStep ? nil : "no") } } }
    private func mergingChanged() {
        guard !swapping else { return }
        collections = [:]
        withAnimation(.smooth(duration: 0.35)) { libraryRevision += 1; revision += 1 }
        Task { await loadAllCollections() }
    }
    func rereadMerging() {
        defaultServer = Whose.choice("defaultServer"); combines = Whose.choice("combines") != "no"
        playsFrom = Whose.choice("playsFrom").flatMap(Copies.Choice.init) ?? .best; keepsInStep = Whose.choice("keepsInStep") != "no"
    }

    private var token: String?
    private var signIn: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private let isDemo: Bool

    private init() {
        let env = AppInfo.environment
        isDemo = env["VIEBVIEW_SERVER"] != nil
        if let urls = env["VIEBVIEW_SERVER"] {
            // Development: servers without a Plex account (scripts/dev/mock-server.py), separated by commas.
            let names = (env["VIEBVIEW_NAMES"] ?? "Demo,Juniper’s Films").split(separator: ",").map(String.init)
            for (i, url) in urls.split(separator: ",").map(String.init).enumerated() {
                let demo = MediaServer(id: i == 0 ? "demo" : "demo\(i + 1)", name: names.indices.contains(i) ? names[i] : "Demo \(i + 1)", token: "demo", connections: [])
                plexServers.append(demo)
                clients[demo.id] = demo.client(at: url)
            }
        } else {
            token = Keychain.read(Whose.key("plex"))
            jellyfin = Self.kept("jellyfin")
            more = Self.kept("plexMore")
            sources = Self.keptSources
        }
    }
    private static var keptSources: [Source] { UserDefaults.standard.data(forKey: Whose.key("sources")).flatMap { try? JSONDecoder().decode([Source].self, from: $0) } ?? [] }

    func client(_ server: String?) -> (any VideoClient)? {
        if server == PlexTrailers.serverID { return showsDownloads ? nil : plexUserToken.map { PlexTrailers(account: $0) } }
        if let server, usesDownloads(server) { return DownloadedClient(serverID: server, kind: self.server(server)?.kind ?? .plex) }
        return known(server)
    }
    /// The server itself, whatever the pages are shown.
    func wire(_ server: String?) -> (any VideoClient)? { offlineMode ? nil : server.flatMap { clients[$0] } }
    /// For pictures the device still has from it.
    func address(_ server: String?) -> (any VideoClient)? { known(server) }
    /// This one and no other in its place.
    func reached(_ server: String) -> (any VideoClient)? { clients[server] }
    private func known(_ server: String?) -> (any VideoClient)? { server.flatMap { clients[$0] } ?? sources.first.flatMap { clients[$0.server] } }
    func client(for item: Item) -> (any VideoClient)? { client(item.server) }
    /// Servers with an address right now; pages that ask servers wait for this.
    var connected: [String] { clients.keys.sorted() }
    var anyClient: (any VideoClient)? { sources.lazy.compactMap { self.clients[$0.server] }.first }
    func server(_ id: String?) -> MediaServer? { servers.first { $0.id == id } }
    func source(_ id: String) -> Source? { sources.first { $0.id == id } }
    /// The list with what changed here since it came. Most of the time nothing did: then it's the list itself, without copying a thing.
    func items(_ source: Source) -> [Item]? {
        let guests = guests(of: source)
        guard !guests.isEmpty else { return own(source) }
        let stamp = "\(listsRevision)|\(revision)|\(libraryRevision)|\(offlineMode)|\(away.sorted())|\(mainServer ?? "")|\(guests.count)|\(watched.count)|\(offsets.count)|\(ratings.count)|\(lists.count)"
        if let made = joined[source.id], made.stamp == stamp { return made.items }
        guard var list = own(source) else { return nil }
        /// The copies that can be shown now, each as it is here.
        func copies(_ item: Item) -> [Item] {
            let all = Copies.shared.all(item)
            return all.count < 2 ? all : all.filter { $0.id == item.id || isWithinReach($0) }.map(fresh)
        }
        for i in list.indices { let all = copies(list[i]); if all.count > 1 { list[i] = Copies.together([list[i]] + all.filter { $0.id != list[i].id }) } }
        for guest in guests {
            for item in own(guest) ?? [] {
                let all = copies(item)
                // Someone before it in line has it too: it's shown as theirs.
                if all.count < 2 { list.append(item) } else if all[0].id == item.id { list.append(Copies.together(all)) }
            }
        }
        joined[source.id] = (stamp, list)
        return list
    }
    @ObservationIgnored private var joined: [String: (stamp: String, items: [Item])] = [:]

    /// What this one library has.
    /// `alone`: only what its own server has, also when others' libraries join it.
    func items(_ source: Source, alone: Bool) -> [Item]? { alone ? own(source) : items(source) }
    func collections(of source: Source, alone: Bool) -> [Item] { let all = collections[source.id] ?? []; return alone ? all.filter { $0.server == nil || $0.server == source.server } : all }
    /// For a page of only this server's part of a library.
    func alone(_ source: Source) -> String { guests(of: source).isEmpty ? source.id : Self.aloneSign + source.id }
    static let aloneSign = "alone "
    private func own(_ source: Source) -> [Item]? {
        if usesDownloads(source.server) { return Downloads.shared.items(source.server, source.library).map(fresh) }
        guard var list = lists[source.id] else { return nil }
        if watched.isEmpty, offsets.isEmpty, ratings.isEmpty, hearts.isEmpty { return list }
        for i in list.indices {
            let id = list[i].id
            if watched[id] != nil || offsets[id] != nil || ratings[id] != nil || hearts[id] != nil { list[i] = fresh(list[i]) }
        }
        return list
    }
    /// The whole list as the server gave it, also while only downloads are shown.
    func known(_ source: Source) -> [Item]? { lists[source.id] }
    /// Its list is there, from the server or the downloads.
    func hasList(_ source: Source) -> Bool { lists[source.id] != nil || usesDownloads(source.server) }
    /// Whether it can be opened now: always with its server there, otherwise only if it's downloaded.
    func isWithinReach(_ item: Item) -> Bool {
        guard let server = item.server, usesDownloads(server) else { return true }
        return Downloads.shared.kept(server, item.ratingKey) != nil
    }

    /// With what was changed here since the lists came.
    func fresh(_ item: Item) -> Item {
        var item = item
        if item.kind == .show, item.aside == nil, let extra = aside(item.id) { item.setAside(extra[0], seen: extra[1]) }
        if let seen = watched[item.id] {
            switch item.kind {
            case .show, .season: item.viewedLeafCount = seen ? item.leafCount : 0
            // Either way, where it was stopped is forgotten.
            default: item.viewCount = seen ? max(1, item.viewCount ?? 0) : 0; item.viewOffset = nil
            }
        }
        if let offset = offsets[item.id] { item.viewOffset = offset > 0 ? offset * 1000 : nil }
        if let rating = ratings[item.id] { item.userRating = rating > 0 ? rating : nil }
        if let heart = hearts[item.id] { item.isFavorite = heart }
        return item
    }

    /// Signed in: the app opens right away, and your music fills in as soon as it's there.
    var isOpen: Bool { phase == .ready || phase == .connecting && (isSignedIn || isDemo) }
    var isSignedIn: Bool { token != nil || !jellyfin.isEmpty }
    var hasPlex: Bool { token != nil || isDemo }

    func start() {
        SeerrWatch.shared.start()
        Downloads.shared.start()
        offlineChanged()
        watchForNews()
        Task { try? await Task.sleep(for: .seconds(4)); SettingsSync.shared.look() }
        if isDemo, AppInfo.environment["VIEBVIEW_SHOW"]?.hasPrefix("welcome") == true { phase = .signedOut; DevTools.showDemo() }
        else if isDemo { Task { await openDemo() } }
        else if !isSignedIn { phase = .signedOut }
        else if phase != .ready {
            Task {
                if await restore() { await refresh() }
                // Nothing kept to open with, but something to watch.
                else if !sources.isEmpty, offlineMode || !Connection.shared.isOnline && Downloads.shared.hasAny { phase = .ready }
                else { await connect() }
            }
            if AppInfo.staysQuiet { DevTools.showDemo() }
        }
    }

    // MARK: Without a connection

    /// Chosen in Settings or from the badge: no server is asked for anything, and only what's downloaded is shown.
    var offlineMode = AppInfo.isDemo ? false : UserDefaults.standard.bool(forKey: "offlineMode") {
        didSet {
            guard offlineMode != oldValue else { return }
            if !isDemo { defaults.set(offlineMode, forKey: "offlineMode") }
            diagnose()
            changedView()
            Downloads.shared.circumstancesChanged()
            if !offlineMode { Task { if phase == .ready, !isDemo { await refresh() } else if isDemo { reload() } else { await connect() } } }
        }
    }
    /// Servers gone for longer than a moment: until they're back, what's downloaded stands in for them.
    private(set) var away: Set<String> = [] { didSet { if away != oldValue { changedView() } } }
    @ObservationIgnored private var leaving: Task<Void, Never>?

    /// What this server has is shown from the downloads.
    func usesDownloads(_ server: String?) -> Bool {
        guard let server, server != PlexTrailers.serverID else { return false }
        return offlineMode || away.contains(server) && Downloads.shared.hasAny
    }
    /// For everything there is, so for pages that aren't about one server.
    var showsDownloads: Bool { offlineMode || isOffline && !away.isEmpty && Downloads.shared.hasAny }

    /// Nothing but this device: what needs the internet has no place now.
    var isAlone: Bool { showsDownloads && (offlineMode || !Connection.shared.isOnline) }

    /// Pages look again: what they show comes from somewhere else now.
    private func changedView() {
        withAnimation(.smooth(duration: 0.3)) { revision += 1; libraryRevision += 1; progressRevision += 1 }
    }
    func downloadsChanged() { if offlineMode || !away.isEmpty { changedView() } }

    func offlineChanged() {
        let used = used
        let now = !Connection.shared.isOnline || (!used.isEmpty && unreachable.isSuperset(of: used))
        diagnose()
        let gone = Connection.shared.isOnline ? unreachable.intersection(used) : Set(used)
        leaving?.cancel()
        // Back at once; gone only after a moment, unless this device itself is offline: a hiccup shouldn't turn every page over.
        if gone.isSubset(of: away) || !Connection.shared.isOnline { away = gone }
        else { leaving = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { away = gone } } }
        if now != isOffline { isOffline = now }
        Downloads.shared.circumstancesChanged()
    }

    // MARK: Whose fault

    /// Why a server can't be reached, as far as can be told: so you know whether it's you or the server.
    enum Outage: Equatable {
        case none
        /// You wanted it so.
        case chosen
        /// This device has no network at all.
        case device
        /// A network, but nothing past it answers: no internet, or a sign-in page in the way.
        case internet
        /// The internet works; the server doesn't answer. `away` when plex.tv says so too, with when it last saw it.
        case server(name: String, away: Bool, since: Date?)

        var title: String {
            switch self {
            case .none: ""
            case .chosen: L("Offline Mode")
            case .device: L("Offline")
            case .internet: L("No Internet")
            case .server(_, let away, _): away ? L("Server Offline") : L("Server Not Responding")
            }
        }

        var explanation: String {
            switch self {
            case .none: ""
            case .chosen: L("Only what’s downloaded is shown, and no server is asked for anything.")
            case .device: L("This device has no network connection.")
            case .internet: L("There’s a network, but the internet doesn’t answer. It may want you to sign in first.")
            case .server(let name, let away, let since):
                away ? since.map { L("Plex says “\(name)” is offline since \(Calendar.current.isDateInToday($0) ? PartDate.time($0) : PartDate.dayAndTime($0)). Your internet works.") } ?? L("Plex says “\(name)” is offline. Your internet works.")
                     : L("Your internet works, but “\(name)” doesn’t answer. It may be busy, asleep or restarting.")
            }
        }

        /// For the player, which goes on by itself once it can.
        var playerText: String? {
            switch self {
            case .none: nil
            case .chosen: L("This isn’t downloaded, and Offline Mode is on. This goes on by itself once you turn it off.")
            case .device: L("You’re offline. This goes on by itself as soon as you’re back.")
            case .internet: L("The internet doesn’t answer. This goes on by itself as soon as it does.")
            case .server(let name, let away, _):
                away ? L("“\(name)” is offline. Your internet works. This goes on by itself as soon as the server is back.")
                     : L("“\(name)” doesn’t answer, but your internet works. This goes on by itself as soon as it does.")
            }
        }
    }
    private(set) var outage = Outage.none
    @ObservationIgnored private var diagnosing: Task<Void, Never>?

    /// Asks the internet and plex.tv, so the badge can say whether it's this device or the server.
    func diagnose() {
        diagnosing?.cancel()
        guard !offlineMode else { outage = .chosen; return }
        let used = used
        let gone = servers.filter { used.contains($0.id) && unreachable.contains($0.id) }
        guard Connection.shared.isOnline else { outage = .device; return }
        guard !gone.isEmpty else { outage = .none; return }
        let token = gone.contains { $0.kind == .plex } && !isDemo ? token : nil
        diagnosing = Task {
            // A beat first: a server that's gone for a second shouldn't flash a badge.
            try? await Task.sleep(for: .seconds(outage == .none ? 2 : 0))
            guard !Task.isCancelled else { return }
            async let internet = Self.internetAnswers()
            async let plex: [String: PlexAccount.Presence]? = token == nil ? nil : try? await PlexAccount.presence(token: token!)
            let (works, presence) = await (internet, plex)
            guard !Task.isCancelled else { return }
            let still = gone.filter { unreachable.contains($0.id) }
            guard let first = still.first(where: { presence?[$0.id]?.online == false }) ?? still.first else { outage = .none; return }
            // plex.tv answering is the internet answering.
            guard works || presence != nil else { outage = .internet; return }
            let seen = presence?[first.id]
            outage = .server(name: still.count > 1 ? still.map(\.name).formatted() : first.name, away: seen?.online == false, since: seen?.online == false ? seen?.lastSeen : nil)
        }
    }

    /// Test runs only.
    func pretendUnreachable(_ gone: Bool, only one: String? = nil) { let these = one.map { [$0] } ?? used; if gone { unreachable.formUnion(these) } else { unreachable.subtract(these) } }

    /// Apple's own page that devices use to find out whether they're really on the internet.
    nonisolated private static func internetAnswers() async -> Bool {
        guard let url = URL(string: "http://captive.apple.com/hotspot-detect.html") else { return false }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 6)
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(decoding: data, as: UTF8.self).contains("Success")
    }

    // MARK: Opening from the last time

    /// Everything the main pages need. The servers' own tokens stay in the Keychain.
    private struct Snapshot: Codable {
        var sources: [Source], addresses: [String: String], libraries: [String: [Library]]
        var lists: [String: [Item]]
    }
    nonisolated private static var snapshotFile: URL { AnswerCache.directory.appendingPathComponent("library.snapshot") }

    private func saveSnapshot() {
        guard !isDemo, sources.allSatisfy({ lists[$0.id] != nil }) else { return }
        let snapshot = Snapshot(sources: sources, addresses: clients.mapValues(\.baseURL), libraries: libraries, lists: lists)
        let file = Self.snapshotFile
        Task.detached(priority: .utility) { try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic) }
    }

    private func restore() async -> Bool {
        guard !sources.isEmpty else { return false }
        if token != nil {
            let known: [MediaServer] = Self.kept("plexServers")
            guard !known.isEmpty else { return false }
            plexServers = known
        }
        let file = Self.snapshotFile, era = era
        let snapshot = await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        }.value
        guard era == self.era else { return true }
        guard let snapshot, snapshot.sources == sources else { return false }
        for server in servers { if let address = snapshot.addresses[server.id] { clients[server.id] = server.client(at: address) } }
        libraries = snapshot.libraries
        lists = snapshot.lists
        // Kept before the heart was something of its own.
        for source in snapshot.sources where server(source.server)?.kind == .jellyfin { lists[source.id] = lists[source.id]?.map(\.withHeart) }
        guard anyClient != nil else { reset(); return false }
        phase = .ready
        PlayerModel.shared.serverReady()
        return true
    }

    private func rememberServers() {
        guard !isDemo else { return }
        Self.keep(plexServers, "plexServers")
    }

    /// Behind the restored library: find the servers again, then load what's new.
    private func refresh() async {
        guard !offlineMode else { return }
        let era = era
        async let account: Void = updateAccount()
        await withTaskGroup(of: Void.self) { group in for id in used { group.addTask { await self.reach(id) } } }
        await account
        // New addresses from the account may help with the ones that didn't answer.
        for id in used where era == self.era && unreachable.contains(id) { await reach(id) }
        guard era == self.era, phase == .ready, anyClient != nil else { return }
        reload()
        guard !unreachable.isDisjoint(with: used) else { return }
        // Still missing: ask again whose fault it is, as that may have changed.
        diagnose()
        let missing = servers.filter { used.contains($0.id) && unreachable.contains($0.id) }.map(\.name)
        notice = missing.count != used.count ? L("\(missing.formatted()) can’t be reached.") : Downloads.shared.hasAny ? L("Your server can’t be reached. You see what’s downloaded.") : L("Your server can’t be reached.")
        try? await Task.sleep(for: .seconds(30))
        if era == self.era, phase == .ready, !unreachable.isDisjoint(with: used) { await refresh() }
    }

    private var used: [String] { usedServers }

    private func updateAccount() async {
        let era = era
        for login in more {
            guard let found = try? await PlexAccount.servers(token: login.token), !found.isEmpty, era == self.era, let i = more.firstIndex(where: { $0.id == login.id }) else { continue }
            if more[i].servers != found { more[i].servers = found }
        }
        guard era == self.era, let token else { return }
        do {
            let found = try await PlexAccount.servers(token: token)
            guard era == self.era else { return }
            plexServers = found
            rememberServers()
            await loadUsers()
        } catch PlexError.status(401) {
            guard era == self.era else { return }
            notice = L("Your Plex sign-in has expired.")
            signOutOfPlex()
        } catch {}
    }
    /// The plex.tv sign-in that opens this server.
    private func login(for server: String) -> String? { plexServers.contains { $0.id == server } ? token : more.first { $0.servers.contains { $0.id == server } }?.token ?? token }

    /// Finds a server's best address and what's on it. The last address gets the first try.
    private func reach(_ id: String) async {
        guard !isDemo, !offlineMode, !checking.contains(id), var server = servers.first(where: { $0.id == id }) else { return }
        checking.insert(id)
        let era = era
        defer { if era == self.era { checking.remove(id) } }
        var address: String?
        if let last = clients[id]?.baseURL, !server.isRelay(last), await server.answers(at: last, timeout: 3) { address = last }
        if address == nil { address = await server.connect() }
        // Nothing, or only the detour: the server may have a new address that Plex knows about.
        if address.map(server.isRelay) ?? true, server.kind == .plex, era == self.era, let token = login(for: id), Date().timeIntervalSince(askedPlex) > 30 {
            askedPlex = Date()
            if let fresh = try? await PlexAccount.servers(token: token), !fresh.isEmpty, era == self.era {
                if token == self.token { plexServers = fresh; rememberServers() }
                else if let i = more.firstIndex(where: { $0.token == token }) { more[i].servers = fresh }
                if let new = fresh.first(where: { $0.id == id }), new.connections != server.connections { server = new; address = await server.connect() ?? address }
            }
        }
        guard era == self.era else { return }
        if let address, server.isRelay(address) { lookForDirectWay(id) }
        guard let address else { unreachable.insert(id); return }
        let new = server.client(at: address)
        do {
            let found = try await new.libraries()
            guard era == self.era, servers.contains(where: { $0.id == id }) else { return }
            unreachable.remove(id)
            libraries[id] = found
            let changed = clients[id]?.baseURL != address || clients[id]?.token != new.token
            clients[id] = new
            let gone = sources.filter { source in source.server == id && !found.contains { $0.id == source.library.id } }
            if !gone.isEmpty, !found.isEmpty { sources.removeAll { gone.contains($0) } }
            if changed || !gone.isEmpty { PlayerModel.shared.serverMoved() }
        } catch PlexError.status(401) where server.kind == .jellyfin {
            guard era == self.era else { return }
            notice = L("Your sign-in for “\(server.name)” has expired.")
            remove(server)
        } catch { if era == self.era { unreachable.insert(id) } }
    }

    private var askedPlex = Date.distantPast
    private var searching: Set<String> = []
    /// On the detour: keep trying for a direct connection.
    private func lookForDirectWay(_ id: String) {
        guard searching.insert(id).inserted else { return }
        Task {
            try? await Task.sleep(for: .seconds(45))
            searching.remove(id)
            await reach(id)
        }
    }

    /// For the settings: what every server has to offer.
    func lookAround() async {
        guard !isDemo else { return }
        await withTaskGroup(of: Void.self) { group in for server in servers where libraries[server.id] == nil || unreachable.contains(server.id) { group.addTask { await self.reach(server.id) } } }
    }

    // MARK: Account

    /// Whose the next sign-in is.
    enum Joining: Equatable { case first, someoneElse, together }
    @ObservationIgnored var joining = Joining.first

    func beginSignIn(_ joining: Joining = .first) {
        self.joining = joining
        signIn?.cancel()
        let before = phase
        // With films to go on watching, the pages stay as they are meanwhile.
        adding = joining != .first && before == .ready
        if !adding { phase = .waitingForSignIn }
        #if os(macOS)
        if joining != .first { SignInWindow.shared.show(.loading) }
        #endif
        signIn = Task {
            do {
                let pin = try await PlexAccount.requestPin()
                #if os(macOS)
                // Another account needs a page where nobody is signed in yet.
                guard !Task.isCancelled else { return }
                if joining == .first { NSWorkspace.shared.open(pin.url) } else { SignInWindow.shared.show(.open(pin.url)) }
                defer { if !Task.isCancelled { SignInWindow.shared.close() } }
                #else
                WebSignIn.shared.open(pin.url)
                defer { WebSignIn.shared.close() }
                #endif
                // Plex codes are valid for a while; keep asking until it's approved or cancelled.
                let deadline = Date().addingTimeInterval(15 * 60)
                while Date() < deadline {
                    try await Task.sleep(for: .seconds(2))
                    if let token = try? await PlexAccount.token(for: pin) {
                        #if os(macOS)
                        NSApp.activate()
                        #endif
                        switch joining {
                        case .first:
                            forgetUsers()
                            self.token = token
                            Keychain.write(token, Whose.key("plex"))
                            await connect(adding: true)
                        case .someoneElse: adding = false; phase = .ready; closeSignIn(); await welcome(token: token)
                        case .together: adding = false; phase = .ready; closeSignIn(); await join(token: token)
                        }
                        return
                    }
                }
                adding = false
                phase = before == .ready ? .ready : .signedOut
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                adding = false
                #if os(macOS)
                if SignInWindow.shared.isOpen { SignInWindow.shared.show(.failed(L("Plex can’t be reached right now. Check your internet connection."))); if before == .ready { return } }
                #endif
                if before == .ready { phase = .ready; notice = L("Plex can’t be reached right now.") }
                else { phase = .failed(L("Plex can’t be reached right now. Check your internet connection.")) }
            }
        }
    }

    /// Another account is being signed in, while everything else goes on.
    @ObservationIgnored private var adding = false
    private func closeSignIn() {
        #if os(macOS)
        SignInWindow.shared.close()
        #else
        WebSignIn.shared.close()
        #endif
    }

    /// Closed by hand, perhaps right after approving: ask a little longer before giving up.
    func signInPageClosed() {
        let asking = signIn
        Task {
            try? await Task.sleep(for: .seconds(6))
            if phase == .waitingForSignIn || adding, signIn == asking { cancelSignIn() }
        }
    }

    func cancelSignIn() {
        signIn?.cancel()
        if adding { adding = false; return }
        if anyClient != nil { phase = .ready } else { phase = isSignedIn ? .failed(L("None of your servers can be reached.")) : .signedOut }
    }

    /// Adds a signed-in Jellyfin server; its film and show libraries join the others.
    func add(_ new: MediaServer) async {
        if joining == .someoneElse {
            joining = .first
            let person = Watcher(id: Self.newID(), name: new.userName ?? new.name, picture: new.userPicture, kind: .jellyfin)
            Self.keep([new], "jellyfin", of: person.id)
            settle(person, plex: [], jellyfin: [new])
            return
        }
        jellyfin = jellyfin.filter { $0.id != new.id } + [new]
        if anyClient == nil { phase = .connecting }
        await reach(new.id)
        guard let found = libraries[new.id], !found.isEmpty else {
            jellyfin.removeAll { $0.id == new.id }
            notice = L("“\(new.name)” has no film or show library you can open.")
            phase = anyClient != nil ? .ready : .signedOut
            return
        }
        for library in found { set(library, on: new, to: true) }
        nameMe()
    }

    // MARK: Several people

    private static func newID() -> String { String(UUID().uuidString.lowercased().prefix(8)) }

    /// Everything of one person, kept while someone else is watching: coming back takes no time at all.
    private struct Life {
        var token: String?, plexServers: [MediaServer], more: [PlexLogin], jellyfin: [MediaServer], sources: [Source]
        var clients: [String: any VideoClient], libraries: [String: [Library]], lists: [String: [Item]], collections: [String: [Item]], known: [String: String]
        var plexUsers: [PlexUser], plexUser: String?, phase: Phase
    }
    @ObservationIgnored private var lives: [String: Life] = [:]
    /// Counts up whenever someone else takes over: what was asked for the one before is no longer wanted.
    @ObservationIgnored private var era = 0
    /// Taking things over from storage: nothing of it is new, so nothing is written back.
    @ObservationIgnored private var swapping = false

    /// Someone who has watched here before.
    func use(_ person: Watcher, pin: String? = nil) {
        guard person.id != People.shared.current, switchingTo == nil else { return }
        guard person.needsPin, !isDemo else { become(person.id); return }
        switchingTo = person.homeUser ?? person.id
        Task {
            defer { switchingTo = nil }
            guard let home = person.homeUser, let main = Keychain.read(Whose.key("plexMain", of: person.id)) ?? Keychain.read(Whose.key("plex", of: person.id)) else { become(person.id); return }
            do {
                let new = try await PlexAccount.become(PlexUser(id: home, name: person.name, needsPin: true), pin: pin, token: main)
                Keychain.write(main, Whose.key("plexMain", of: person.id))
                Keychain.write(new, Whose.key("plex", of: person.id))
                lives[person.id]?.token = new
                become(person.id)
            } catch PlexError.status(401), PlexError.status(403) { notice = L("That PIN isn’t right.") }
            catch { notice = L("Plex has to check the PIN, and can’t be reached right now.") }
        }
    }

    private func become(_ id: String) {
        let people = People.shared, before = people.current
        guard id != before else { return }
        PlayerModel.shared.close()
        lives[before] = Life(token: token, plexServers: plexServers, more: more, jellyfin: jellyfin, sources: sources, clients: clients, libraries: libraries, lists: lists, collections: collections, known: known, plexUsers: plexUsers, plexUser: plexUser, phase: phase)
        era += 1
        signIn?.cancel(); diagnosing?.cancel(); leaving?.cancel()
        Whose.id = id
        swapping = true
        withAnimation(.smooth(duration: 0.3)) {
            if let life = lives.removeValue(forKey: id) {
                token = life.token; plexServers = life.plexServers; more = life.more; jellyfin = life.jellyfin; sources = life.sources
                clients = life.clients; libraries = life.libraries; lists = life.lists; collections = life.collections; known = life.known
                plexUsers = life.plexUsers; plexUser = life.plexUser; phase = life.phase
            } else {
                token = Keychain.read(Whose.key("plex")); plexServers = Self.kept("plexServers"); more = Self.kept("plexMore"); jellyfin = Self.kept("jellyfin"); sources = Self.keptSources
                clients = [:]; libraries = [:]; lists = [:]; collections = [:]; known = [:]
                plexUsers = Self.keptUsers; plexUser = people.all.first { $0.id == id }?.homeUser; phase = .connecting
            }
            watched = [:]; offsets = [:]; ratings = [:]; hearts = [:]; checking = []; unreachable = []; away = []
            notice = nil
            people.became(id)
            rereadMerging()
            people.reread()
            Navigator.shared.startOver()
        }
        swapping = false
        askedPlex = .distantPast; askedAt = .distantPast; leftAt = nil
        revision += 1; libraryRevision += 1; progressRevision += 1
        offlineChanged()
        Downloads.shared.became(id, after: before)
        Haptics.done()
        Task {
            if phase == .ready { if isDemo { reload() } else { await refresh() } }
            else if await restore() { await refresh() }
            else if !sources.isEmpty, offlineMode || !Connection.shared.isOnline && Downloads.shared.hasAny { phase = .ready }
            else if !isDemo { await connect() }
        }
    }

    /// Someone new, signed in already: with the libraries you have on, as far as they can open them too.
    private func settle(_ person: Watcher, plex: [MediaServer], jellyfin: [MediaServer]) {
        let open = Set((plex + jellyfin).map(\.id))
        People.shared.add(person)
        let same = sources.filter { open.contains($0.server) }
        if !isDemo { defaults.set(try? JSONEncoder().encode(same), forKey: Whose.key("sources", of: person.id)) }
        become(person.id)
        notice = L("Watching as \(person.name)")
    }

    /// Another Plex account, for someone else.
    private func welcome(token new: String) async {
        do {
            guard let me = try await PlexAccount.user(token: new) else { throw PlexError.badResponse }
            let found = try await PlexAccount.servers(token: new)
            guard !found.isEmpty else { notice = L("There’s no server on \(me.name)’s account."); return }
            if let known = People.shared.all.first(where: { $0.homeUser == me.id }) {
                guard known.id != People.shared.current else { notice = L("\(me.name) is watching already. Sign out of Plex in your browser first to use another account."); return }
                Keychain.write(new, Whose.key("plex", of: known.id)); lives[known.id] = nil
                become(known.id)
                return
            }
            let person = Watcher(id: Self.newID(), name: me.name, picture: me.picture, homeUser: me.id, kind: .plex)
            Keychain.write(new, Whose.key("plex", of: person.id))
            Self.keep(found, "plexServers", of: person.id)
            settle(person, plex: found, jellyfin: [])
        } catch { notice = L("Plex can’t be reached right now.") }
    }

    /// Another Plex account, for its films and shows.
    private func join(token new: String) async {
        do {
            guard let me = try await PlexAccount.user(token: new) else { throw PlexError.badResponse }
            guard me.id != plexUser else { notice = L("That’s the account you’re using. Sign out of Plex in your browser first to use another one."); return }
            let found = try await PlexAccount.servers(token: new)
            let known = Set(servers.map(\.id)), news = found.filter { !known.contains($0.id) }
            guard !news.isEmpty else { notice = found.isEmpty ? L("There’s no server on \(me.name)’s account.") : L("You can open everything of \(me.name)’s already. To keep what each of you has seen apart, add the account for someone else."); return }
            await bring(PlexLogin(id: me.id, name: me.name, token: new, servers: found))
            notice = L("\(news.map(\.name).formatted()) joined your libraries.")
        } catch { notice = L("Plex can’t be reached right now.") }
    }

    /// An account added for its films and shows goes again.
    func leave(_ login: PlexLogin, everywhere: Bool = false) {
        AccountSync.shared.letGo("together/plex/" + login.id, everywhere: everywhere)
        let before = Set(servers.map(\.id))
        more.removeAll { $0.id == login.id }
        leave(Array(before.subtracting(servers.map(\.id))))
    }

    /// Someone who no longer watches here.
    func remove(_ person: Watcher, everywhere: Bool = false) {
        let people = People.shared
        guard people.all.count > 1 else { return }
        // Their sign-in may be in use on your other devices.
        let goesOn = account(of: person).map { AccountSync.shared.letGo($0.id, everywhere: everywhere) } ?? false
        if person.id == people.current, let other = people.all.first(where: { $0.id != person.id }) { become(other.id) }
        let servers = lives[person.id]?.jellyfin ?? []
        if !goesOn { for server in servers { Task { await JellyfinAccount.signOut(server) } } }
        lives[person.id] = nil
        Downloads.shared.forget(person: person.id)
        people.forget(person.id)
    }

    // MARK: The same accounts on all devices

    /// Someone here as the other devices know them. Not the first: with that one you sign in yourself. Not those in the Plex Home: they're there everywhere anyway.
    func account(of person: Watcher) -> AccountSync.Account? {
        guard !person.id.isEmpty else { return nil }
        if let user = person.homeUser {
            guard !plexUsers.contains(where: { $0.id == user }), Keychain.read(Whose.key("plexMain", of: person.id)) == nil,
                  let token = isDemo ? "demo-" + user : Keychain.read(Whose.key("plex", of: person.id)) else { return nil }
            return .init(id: "person/plex/" + user, role: .person, name: person.name, picture: person.picture, token: token)
        }
        let theirs: [MediaServer] = Keychain.read(Whose.key("jellyfin", of: person.id)).flatMap { try? JSONDecoder().decode([MediaServer].self, from: Data($0.utf8)) } ?? []
        guard let server = theirs.first else { return nil }
        return .init(id: "person/jellyfin/\(server.id)/\(server.userID ?? "")", role: .person, name: person.name, picture: person.picture, server: server)
    }
    /// Everything that was added here, while the first person is watching. Nil as long as it isn't known who's in the Plex Home.
    func accounts(besides main: String) -> [AccountSync.Account]? {
        guard Whose.id.isEmpty, token == nil && !isDemo || !plexUsers.isEmpty else { return nil }
        var all = People.shared.all.compactMap(account(of:))
        all += more.map { .init(id: "together/plex/" + $0.id, role: .together, name: $0.name, token: $0.token) }
        all += jellyfin.filter { $0.id != main }.map { .init(id: "together/jellyfin/" + $0.id, role: .together, name: $0.name, server: $0) }
        if !isDemo, let link = Seerr.shared.link { all.append(.init(id: "requests", role: .requests, name: "Seerr", requests: link)) }
        return all
    }
    /// From another device: what was added there comes, what was removed for all goes. What can't be reached now is tried again at the next look.
    func take(_ news: AccountSync.Outcome) async {
        for id in news.goes {
            AccountSync.shared.forget(id)
            if id == "requests" { Seerr.shared.unlink() }
            else if let person = People.shared.all.first(where: { account(of: $0)?.id == id }) { remove(person) }
            else if let login = more.first(where: { "together/plex/" + $0.id == id }) { leave(login) }
            else if let server = jellyfin.first(where: { "together/jellyfin/" + $0.id == id }) { remove(server) }
        }
        var came: [String] = []
        for one in news.comes {
            guard Whose.id.isEmpty else { return }
            switch (one.role, one.token, one.server) {
            // Only said when it's new here: linked anew elsewhere, nothing changes for you.
            case (.requests, _, _): let new = !Seerr.shared.isLinked; if let link = one.requests, Seerr.shared.take(link), new { came.append("Seerr") }
            case (.person, let token?, _):
                guard let found = await serversHere(token), !found.isEmpty, let user = one.id.split(separator: "/").last.map(String.init),
                      !People.shared.all.contains(where: { $0.homeUser == user }) else { continue }
                let person = Watcher(id: Self.newID(), name: one.name, picture: one.picture, homeUser: user, kind: .plex)
                if isDemo { lives[person.id] = demoLife(found, user: user) }
                else { Keychain.write(token, Whose.key("plex", of: person.id)); Self.keep(found, "plexServers", of: person.id) }
                settleQuietly(person, open: found); came.append(one.name)
            case (.person, _, let server?):
                let person = Watcher(id: Self.newID(), name: one.name, picture: one.picture, kind: .jellyfin)
                Self.keep([server], "jellyfin", of: person.id)
                settleQuietly(person, open: [server]); came.append(one.name)
            case (.together, let token?, _):
                guard let found = await serversHere(token), Whose.id.isEmpty, let id = one.id.split(separator: "/").last.map(String.init), !more.contains(where: { $0.id == id }) else { continue }
                await bring(PlexLogin(id: id, name: one.name, token: token, servers: found)); came.append(one.name)
            case (.together, _, let server?):
                guard !servers.contains(where: { $0.id == server.id }) else { continue }
                jellyfin.append(server)
                await reach(server.id)
                guard let found = libraries[server.id], !found.isEmpty else { jellyfin.removeAll { $0.id == server.id }; unreachable.remove(server.id); continue }
                for library in found { set(library, on: server, to: true) }
                came.append(one.name)
            default: continue
            }
        }
        if !came.isEmpty { notice = L("\(came.formatted()) came along from your other devices.") }
    }
    private func settleQuietly(_ person: Watcher, open: [MediaServer]) {
        let ids = Set(open.map(\.id))
        if !isDemo { defaults.set(try? JSONEncoder().encode(sources.filter { ids.contains($0.server) }), forKey: Whose.key("sources", of: person.id)) }
        People.shared.add(person)
    }
    /// What a sign-in opens. In the demo: the demo's own server, or the friend's for an account that starts with "friend".
    private func serversHere(_ token: String) async -> [MediaServer]? {
        guard isDemo else { return try? await PlexAccount.servers(token: token) }
        guard token.hasPrefix("demo-friend") else { return plexServers.map { MediaServer(id: $0.id, name: $0.name, token: token, connections: []) } }
        return [MediaServer(id: "demo2", name: "Juniper’s Films", token: "demo", connections: [.init(uri: "http://127.0.0.1:32418", address: "", port: 0, local: true, relay: false)])]
    }
    /// The films and shows of another account join yours.
    private func bring(_ login: PlexLogin) async {
        let known = Set(servers.map(\.id))
        more = more.filter { $0.id != login.id } + [login]
        for server in login.servers where !known.contains(server.id) {
            if isDemo { let client = server.client(at: server.connections.first?.uri ?? ""); clients[server.id] = client; libraries[server.id] = try? await client.libraries() } else { await reach(server.id) }
            for library in libraries[server.id] ?? [] { set(library, on: server, to: true) }
        }
    }
    private func demoLife(_ all: [MediaServer], user: String) -> Life {
        let made = Dictionary(uniqueKeysWithValues: all.compactMap { server in clients[server.id].map { (server.id, server.client(at: $0.baseURL)) } })
        return Life(token: nil, plexServers: all, more: [], jellyfin: [], sources: sources, clients: made, libraries: libraries, lists: [:], collections: [:], known: [:],
                    plexUsers: plexUsers.contains { $0.id == user } ? plexUsers : [PlexUser(id: user, name: user.capitalized, needsPin: false)], plexUser: user, phase: .ready)
    }
    /// Development: as if someone had signed in here. A name that starts with "friend" joins with a server of its own.
    func pretendAccount(_ name: String) async {
        let user = name.lowercased(), found = await serversHere("demo-" + user) ?? []
        if user.hasPrefix("friend") { await bring(PlexLogin(id: user, name: name, token: "demo-" + user, servers: found)); return }
        let person = Watcher(id: Self.newID(), name: name, homeUser: user, kind: .plex)
        lives[person.id] = demoLife(found, user: user)
        settleQuietly(person, open: found)
    }

    /// The name and picture beside everyone else's.
    private func nameMe() {
        People.shared.change(People.shared.current) { me in
            if let plexUser, token != nil || isDemo {
                me.kind = .plex; me.homeUser = plexUser
                if let user = plexUsers.first(where: { $0.id == plexUser }) { me.name = user.name; me.picture = user.picture; me.needsPin = user.needsPin }
            } else if token == nil, let server = jellyfin.first {
                me.kind = .jellyfin; me.homeUser = nil; me.needsPin = false
                me.name = server.userName ?? server.name; me.picture = server.userPicture
            }
        }
    }

    func remove(_ server: MediaServer, everywhere: Bool = false) {
        if server.kind == .jellyfin {
            let goesOn = Whose.id.isEmpty && AccountSync.shared.letGo("together/jellyfin/" + server.id, everywhere: everywhere)
            if !goesOn { Task { await JellyfinAccount.signOut(server) } }
            jellyfin.removeAll { $0.id == server.id }
        }
        leave([server.id])
    }

    // MARK: Users of one Plex account

    /// Remembered from last time, so Settings opens with them there instead of the list popping in a moment later.
    private(set) var plexUsers: [PlexUser] = LibraryStore.keptUsers {
        didSet { if !isDemo, !swapping, plexUsers != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(plexUsers), forKey: Whose.key("plexUsers")) } }
    }
    private static var keptUsers: [PlexUser] { UserDefaults.standard.data(forKey: Whose.key("plexUsers")).flatMap { try? JSONDecoder().decode([PlexUser].self, from: $0) } ?? [] }
    /// The one you're listening as.
    private(set) var plexUser: String?
    private(set) var switchingTo: String?
    /// The account that signed in. Only its sign-in opens the other users.
    private static var mainToken: String? { Keychain.read(Whose.key("plexMain")) }
    /// The plex.tv sign-in of the account itself, for services that sign in with Plex (Seerr).
    var plexAccountToken: String? { Self.mainToken ?? token }
    /// The plex.tv sign-in of whoever is watching: each user has a watchlist of their own.
    var plexUserToken: String? { isDemo ? (AppInfo.environment["VIEBVIEW_DISCOVER"] != nil ? "demo" : nil) : token }
    var jellyfinClients: [JellyfinClient] { clients.values.compactMap { $0 as? JellyfinClient } }

    func loadUsers() async {
        if isDemo {
            if plexUsers.isEmpty { plexUsers = [PlexUser(id: "1", name: "Alex", needsPin: false, isOwner: true), PlexUser(id: "2", name: "Kids", needsPin: true)]; plexUser = "1"; nameMe() }
            return
        }
        guard let token else { nameMe(); return }
        let era = era
        async let all = PlexAccount.users(token: Self.mainToken ?? token)
        async let me = PlexAccount.user(token: token)
        let (users, mine) = (try? await all, (try? await me) ?? nil)
        guard era == self.era else { return }
        // Only a real change moves anything on screen.
        if let users {
            // Not in a Plex Home: there's still you.
            let new = users.isEmpty ? mine.map { [$0] } ?? [] : users
            if new != plexUsers { withAnimation(.smooth(duration: 0.3)) { plexUsers = new } }
        }
        if let mine, mine.id != plexUser { plexUser = mine.id }
        nameMe()
    }

    /// Who else is in someone's Plex Home, as it was when they last watched here.
    func home(of person: Watcher) -> [PlexUser] {
        guard person.id != People.shared.current else { return plexUsers }
        return lives[person.id]?.plexUsers ?? (isDemo ? [] : UserDefaults.standard.data(forKey: Whose.key("plexUsers", of: person.id)).flatMap { try? JSONDecoder().decode([PlexUser].self, from: $0) } ?? [])
    }
    /// The Jellyfin server someone signed in to.
    func jellyfinServer(of person: Watcher) -> MediaServer? {
        guard person.id != People.shared.current else { return jellyfin.first }
        if let life = lives[person.id] { return life.jellyfin.first }
        return Keychain.read(Whose.key("jellyfin", of: person.id)).flatMap { try? JSONDecoder().decode([MediaServer].self, from: Data($0.utf8)) }?.first
    }

    /// Someone in the Plex Home. The first time they get a place of their own here; from then on it's theirs.
    func switchUser(to user: PlexUser, pin: String?) {
        if let known = People.shared.all.first(where: { $0.homeUser == user.id }) { use(known, pin: pin); return }
        if isDemo {
            let person = Watcher(id: Self.newID(), name: user.name, homeUser: user.id, needsPin: user.needsPin, kind: .plex)
            let all = plexServers.map { MediaServer(id: $0.id, name: $0.name, token: "demo-" + user.id, connections: []) }
            lives[person.id] = demoLife(all, user: user.id)
            settle(person, plex: all, jellyfin: [])
            return
        }
        guard let token, switchingTo == nil else { return }
        switchingTo = user.id
        Task {
            defer { switchingTo = nil }
            do {
                let main = Self.mainToken ?? token
                let new = try await PlexAccount.become(user, pin: pin, token: main)
                let found = try await PlexAccount.servers(token: new)
                guard !found.isEmpty else { notice = L("No server is shared with \(user.name)."); return }
                let person = Watcher(id: Self.newID(), name: user.name, picture: user.picture, homeUser: user.id, needsPin: user.needsPin, kind: .plex)
                Keychain.write(main, Whose.key("plexMain", of: person.id))
                Keychain.write(new, Whose.key("plex", of: person.id))
                Self.keep(found, "plexServers", of: person.id)
                if let users = try? JSONEncoder().encode(plexUsers) { defaults.set(users, forKey: Whose.key("plexUsers", of: person.id)) }
                settle(person, plex: found, jellyfin: [])
            } catch PlexError.status(401), PlexError.status(403) {
                notice = pin == nil ? L("Plex didn’t allow switching to \(user.name).") : L("That PIN isn’t right.")
            } catch { notice = L("Plex can’t be reached right now.") }
        }
    }

    private func forgetUsers() { Keychain.write(nil, Whose.key("plexMain")); plexUsers = []; plexUser = nil }

    func signOutOfPlex() {
        // Nothing else of theirs left: the others go on without them.
        if jellyfin.isEmpty, more.isEmpty, People.shared.all.count > 1 { remove(People.shared.me); return }
        forgetUsers()
        let gone = plexServers.map(\.id)
        Keychain.write(nil, Whose.key("plex")); token = nil; plexServers = []
        rememberServers()
        leave(gone.filter { id in !servers.contains { $0.id == id } })
    }

    /// From the welcome page, where nothing works: start over.
    func signOut() {
        if People.shared.all.count > 1 { remove(People.shared.me); return }
        for server in jellyfin { Task { await JellyfinAccount.signOut(server) } }
        let gone = servers.map(\.id)
        jellyfin = []; more = []
        forgetUsers()
        Keychain.write(nil, Whose.key("plex")); token = nil; plexServers = []
        rememberServers()
        leave(gone)
    }

    private func leave(_ ids: [String]) {
        PlayerModel.shared.close()
        for id in ids { clients[id] = nil; libraries[id] = nil; unreachable.remove(id) }
        let left = sources.filter { !ids.contains($0.server) }
        guard left != sources || anyClient == nil else { return }
        sources = left
        AnswerCache.clear()
        reset()
        if anyClient != nil { reload() } else if isSignedIn { Task { await connect() } } else { phase = .signedOut }
    }

    // MARK: Servers and libraries

    /// With nothing to go by: the last choice, otherwise the first server that answers and has films or shows.
    func connect(adding: Bool = false) async {
        guard isSignedIn else { phase = .signedOut; return }
        phase = .connecting
        let era = era
        if let token {
            do {
                let found = try await PlexAccount.servers(token: token)
                guard era == self.era else { return }
                plexServers = found
                rememberServers()
                Task { await loadUsers() }
            } catch PlexError.status(401) {
                guard era == self.era else { return }
                Keychain.write(nil, Whose.key("plex")); self.token = nil; plexServers = []
                if jellyfin.isEmpty { phase = .signedOut; return }
            } catch {
                guard era == self.era else { return }
                if jellyfin.isEmpty { phase = .failed(L("Plex can’t be reached right now. Check your internet connection.")); return }
            }
        }
        guard !servers.isEmpty else { phase = .failed(L("There’s no Plex server on this account.")); return }
        await withTaskGroup(of: Void.self) { group in for id in used { group.addTask { await self.reach(id) } } }
        let covered = used.contains { clients[$0] != nil }
        if !covered || (adding && !sources.contains { source in plexServers.contains { $0.id == source.server } }) {
            let pool = adding ? plexServers : servers
            for server in pool {
                await reach(server.id)
                guard let found = libraries[server.id], !found.isEmpty else { continue }
                sources += found.map { Source(server: server.id, library: $0) }
                break
            }
        }
        guard era == self.era else { return }
        guard anyClient != nil else { phase = .failed(L("None of your servers can be reached.")); return }
        phase = .ready
        reset()
        reload()
        PlayerModel.shared.serverReady()
    }

    func isOn(_ library: Library, on server: MediaServer) -> Bool { sources.contains { $0.server == server.id && $0.library.id == library.id } }

    func set(_ library: Library, on server: MediaServer, to on: Bool) {
        let rest = sources.filter { !($0.server == server.id && $0.library.id == library.id) }
        // Something has to be left to watch.
        guard on || !rest.isEmpty else { notice = L("At least one library has to stay on."); return }
        withAnimation(.smooth(duration: 0.3)) {
            sources = on ? rest + [Source(server: server.id, library: library)] : rest
            // Nothing of it stays behind: not in the search, not on the pages of people, not as someone else's copy.
            if !on { let id = Source(server: server.id, library: library).id; lists[id] = nil; collections[id] = nil }
            libraryRevision += 1
        }
        guard anyClient != nil else { return }
        phase = .ready
        reload()
        PlayerModel.shared.serverReady()
    }

    /// Without what's in a library that's switched off. Lists go by library anyway; this is for what servers answer from all of theirs:
    /// their search, Continue Watching, the history, what's similar, what somebody appears in, collections.
    func onlyOn(_ items: [Item]) async -> [Item] {
        var off: [String: Set<String>] = [:]
        for (server, all) in libraries {
            let gone = Set(all.map(\.id)).subtracting(sources.filter { $0.server == server }.map(\.library.id))
            if !gone.isEmpty { off[server] = gone }
        }
        guard !off.isEmpty, !items.isEmpty else { return items }
        // Plex says which library something is in. Jellyfin doesn't: what's in the lists is on, and for the rest it's asked, once.
        var listed: [String: Set<String>] = [:], unknown: [String: (server: String, key: String)] = [:]
        func place(_ item: Item) -> (server: String, key: String)? {
            guard item.library == nil, item.kind != .collection, item.kind != .video, let server = item.server, off[server] != nil else { return nil }
            return (server, item.showID ?? item.ratingKey)
        }
        for item in items {
            guard let (server, key) = place(item), !usesDownloads(server) else { continue }
            if listed[server] == nil { listed[server] = Set(sources.filter { $0.server == server }.flatMap { lists[$0.id] ?? [] }.map(\.ratingKey)) }
            if listed[server]?.contains(key) != true, homes[server + "/" + key] == nil { unknown[server + "/" + key] = (server, key) }
        }
        if !unknown.isEmpty {
            let found = await withTaskGroup(of: (String, Set<String>?).self) { group in
                for (id, one) in unknown { if let client = clients[one.server] { group.addTask { (id, try? await client.libraries(holding: one.key)) } } }
                var all: [String: Set<String>] = [:]
                for await (id, some) in group { if let some { all[id] = some } }
                return all
            }
            homes.merge(found) { $1 }
        }
        return items.filter { item in
            guard let server = item.server, let gone = off[server] else { return true }
            if let library = item.library { return !gone.contains(library) }
            guard let (_, key) = place(item), !usesDownloads(server), listed[server]?.contains(key) != true else { return true }
            // It didn't say: rather one too few than something from a library you don't want to see.
            return homes[server + "/" + key].map { $0.isDisjoint(with: gone) } ?? false
        }
    }
    /// Which libraries hold something that's in none of the lists.
    @ObservationIgnored private var homes: [String: Set<String>] = [:]

    /// Libraries in your own order, for the sidebar.
    func move(_ source: Source, before other: Source?) {
        var list = sources.filter { $0 != source }
        let at = other.flatMap { o in list.firstIndex(of: o) } ?? list.count
        list.insert(source, at: at)
        sources = list
    }

    private func openDemo() async {
        // Development: VIEBVIEW_JELLYFIN="name:password" turns the last demo server into a Jellyfin one.
        if let login = AppInfo.environment["VIEBVIEW_JELLYFIN"]?.split(separator: ":", omittingEmptySubsequences: false).map(String.init), login.count == 2,
           let last = plexServers.last, let address = clients[last.id]?.baseURL {
            do {
                let found = try await JellyfinAccount.signIn(address, name: login[0], password: login[1])
                plexServers.removeLast(); plexServers.append(found); clients[last.id] = nil; clients[found.id] = found.client(at: address)
            } catch { phase = .failed(error.localizedDescription); return }
        }
        for server in plexServers {
            guard let found = try? await clients[server.id]?.libraries(), !found.isEmpty else { continue }
            libraries[server.id] = found
            sources += found.map { Source(server: server.id, library: $0) }
        }
        guard anyClient != nil else { phase = .failed("No demo server."); return }
        phase = .ready
        reload()
        PlayerModel.shared.serverReady()
        DevTools.showDemo()
    }

    /// The address can change (VPN, other network). Finds the servers again after requests start failing.
    func reconnect() async {
        await withTaskGroup(of: Void.self) { group in for id in used { group.addTask { await self.reach(id) } } }
        lookForNews()
    }

    private func reset() { lists = [:]; collections = [:]; watched = [:]; offsets = [:]; ratings = [:]; hearts = [:]; known = [:] }

    // MARK: News

    /// What each library had when its list was loaded.
    @ObservationIgnored private var known: [String: String] = [:]
    @ObservationIgnored private var loadedAt = Date.distantPast
    @ObservationIgnored private var askedAt = Date.distantPast
    @ObservationIgnored private var watching: Task<Void, Never>?

    /// While the app is in front: every two minutes, and whenever you come back to it.
    private func watchForNews() {
        guard watching == nil else { return }
        let pause = isDemo ? 5.0 : 120
        LiveNews.shared.start()
        watching = Task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(pause)); if Platform.isInFront { lookForNews() } } }
    }

    /// Loads the lists again if something was added or removed. Other changes, like new posters, are picked up once an hour.
    func lookForNews() {
        guard phase == .ready, !isOffline, !offlineMode, !lists.isEmpty, Date().timeIntervalSince(askedAt) > (isDemo ? 3 : 20) else { return }
        askedAt = Date()
        SettingsSync.shared.look()
        let era = era
        Task {
            var changed = false
            for source in sources {
                guard let client = clients[source.server], let state = try? await client.state(source.library) else { continue }
                if known[source.id] != nil, known[source.id] != state { changed = true }
            }
            guard era == self.era else { return }
            if changed || Date().timeIntervalSince(loadedAt) > 3600 { reload(quietly: true) }
            revision += 1
            await Watchlist.shared.refresh()
        }
    }

    /// What's on screen stays until the new lists are here.
    func reload(quietly: Bool = false) {
        guard !offlineMode else { return }
        let sources = sources, era = era, began = Date()
        // The watchlist is matched to what the libraries hold, and belongs to whoever is watching: with them, anew.
        if !quietly { Task { await Watchlist.shared.refresh(force: true) } }
        Task {
            var failure: Error?
            await withTaskGroup(of: (Source, String?, Result<[Item], Error>)?.self) { group in
                for source in sources {
                    guard let client = clients[source.server] else { continue }
                    group.addTask {
                        // Asked first: what's added while the lists load is noticed next time.
                        let state = try? await client.state(source.library)
                        do { return (source, state, .success(try await client.items(source.library))) } catch { return (source, state, .failure(error)) }
                    }
                }
                for await answer in group {
                    guard let (source, state, result) = answer, era == self.era, self.sources.contains(source) else { continue }
                    switch result {
                    case .success(let found):
                        if lists[source.id] != found { lists[source.id] = found }
                        if let state {
                            if let old = known[source.id], old != state { libraryRevision += 1 }
                            known[source.id] = state
                        }
                    case .failure(let error):
                        failure = error
                        if lists[source.id] == nil { lists[source.id] = [] }
                    }
                }
            }
            guard era == self.era else { return }
            loadedAt = Date()
            watched = [:]; offsets = [:]; hearts = [:]
            // What the server had before these lists were asked for is in them, and may have been changed elsewhere since. Anything newer
            // isn't yet; and what's in no list (seasons, episodes, a page that's open) goes on by what's noted here.
            if !ratings.isEmpty {
                for item in lists.values.joined() where ratings[item.id] != nil && rating[item.id] == nil && (ratedAt[item.id] ?? .distantPast) < began {
                    if ratings[item.id] != item.userRating ?? 0 { ratings[item.id] = item.userRating ?? 0 }
                }
            }
            saveSnapshot()
            // Collections change with the lists: the ones already shown are brought up to date too.
            for source in sources where collections[source.id] != nil { await loadCollections(source) }
            if let failure, !quietly, !isOffline { notice = failure.localizedDescription }
        }
    }

    /// One question per library, a few at a time, for those not asked yet.
    func loadAllCollections() async {
        let missing = movieSources.filter { collections[$0.id] == nil }
        await withTaskGroup(of: Void.self) { group in
            for (i, source) in missing.enumerated() {
                if i >= 3 { await group.next() }
                group.addTask { await self.loadCollections(source) }
            }
        }
    }

    func loadCollections(_ source: Source) async {
        let era = era
        var found: [Item]?
        for one in [source] + guests(of: source) {
            guard let some = try? await clients[one.server]?.collections(one.library) else { continue }
            found = (found ?? []) + some.filter { new in found?.contains { $0.title.localizedCaseInsensitiveCompare(new.title) == .orderedSame } != true }
        }
        guard era == self.era else { return }
        guard let found else { if collections[source.id] == nil { collections[source.id] = [] }; return }
        if collections[source.id] != found { collections[source.id] = found }
    }

    // MARK: Changes

    func setWatched(_ item: Item, _ seen: Bool) {
        guard let client = client(for: item) else { return }
        let before = watched[item.id]
        withAnimation(.smooth(duration: 0.3)) {
            for one in [item] + (item.kind == .movie || item.kind == .show ? Copies.shared.others(item) : []) { watched[one.id] = seen; offsets[one.id] = nil }
            revision += 1
        }
        Copies.shared.passOn(item, watched: seen)
        Task {
            if AppInfo.staysQuiet { return }
            do { try await client.setWatched(item, seen); Downloads.shared.plan(after: 6) }
            catch { watched[item.id] = before; notice = L("That couldn’t be saved on the server.") }
            revision += 1
        }
    }

    /// Makes an episode the point you're at in its show: every episode before it seen, every one after it not.
    /// `including`: this one counts as seen too, so the one after it is next; otherwise this one is next.
    func setWatched(upTo episode: Item, including: Bool) {
        guard let show = episode.showID, client(for: episode) != nil else { return }
        Task {
            guard let all = try? await Copies.shared.episodes(ofShow: show, on: episode.server) else { notice = L("The episodes couldn’t be loaded."); return }
            // Specials stand apart from the order of the seasons: left alone, unless it's one of them.
            let special = episode.parentIndex == 0
            let list = all.filter { ($0.parentIndex == 0) == special }
            guard let at = list.firstIndex(where: { $0.ratingKey == episode.ratingKey }) else { return }
            let changes = list.enumerated().compactMap { i, each -> (Item, Bool)? in
                let seen = i < at || (i == at && including), now = fresh(each)
                // The one to continue with stays where it was stopped.
                if i == at, !including, now.progress != nil { return nil }
                return now.isWatched == seen && now.progress == nil ? nil : (each, seen)
            }
            guard !changes.isEmpty else { notice = L("Already like that."); return }
            withAnimation(.smooth(duration: 0.3)) {
                for (each, seen) in changes { watched[each.id] = seen; offsets[each.id] = nil }
                revision += 1
            }
            let seen = changes.filter(\.1).count, unseen = changes.count - seen
            notice = unseen == 0 ? L("\(seen) marked as watched.") : seen == 0 ? L("\(unseen) marked as unwatched.") : L("\(seen) marked as watched, \(unseen) as unwatched.")
            if AppInfo.staysQuiet { return }
            var failed = 0
            for (each, seen) in changes { do { try await client(for: each)?.setWatched(each, seen) } catch { failed += 1 } }
            await Copies.shared.passOn(changes)
            if failed > 0 { notice = L("\(failed) of them couldn’t be saved on the server.") }
            revision += 1
            progressRevision += 1
            Downloads.shared.plan(after: 3)
        }
    }

    /// Said where it's seen: over the player while that fills the window.
    private func tell(_ text: String) { if PlayerModel.shared.isFull { PlayerModel.shared.notice = text } else { notice = text } }

    /// This episode and every one after it count as new again; what came before stays as it is.
    func unwatch(from episode: Item) {
        guard let show = episode.showID, client(for: episode) != nil else { return }
        Task {
            guard let all = try? await Copies.shared.episodes(ofShow: show, on: episode.server) else { tell(L("The episodes couldn’t be loaded.")); return }
            let special = episode.parentIndex == 0
            let list = all.map(fresh).filter { ($0.parentIndex == 0) == special }
            guard let at = list.firstIndex(where: { $0.ratingKey == episode.ratingKey }) else { return }
            let seen = list[at...].filter { $0.isWatched || $0.progress != nil }
            guard let first = seen.first else { tell(L("From here on, nothing was marked as watched.")); return }
            Rewatch.shared.forget(episode)
            guard await unwatch(Array(seen), of: list, first: first) else { return }
            tell(seen.count == 1 ? L("1 episode marked as unwatched.") : L("\(seen.count) episodes marked as unwatched."))
        }
    }

    /// To be watched again: these episodes of a show count as new. Back once `first` is, as that's what plays now; the rest follows.
    /// Whole seasons go in one request each.
    @discardableResult func unwatch(_ episodes: [Item], of all: [Item], first: Item) async -> Bool {
        let ids = Set(episodes.map(\.id))
        withAnimation(.smooth(duration: 0.3)) {
            for each in episodes { watched[each.id] = false; offsets[each.id] = 0 }
            if let show = first.showID { watched[(first.server.map { $0 + "/" } ?? "") + show] = nil }
            for season in Set(episodes.compactMap(\.parentRatingKey)) { watched[(first.server.map { $0 + "/" } ?? "") + season] = nil }
            revision += 1
        }
        if AppInfo.staysQuiet { return true }
        var asked: [(Item, Bool)] = []
        for (_, some) in Dictionary(grouping: episodes, by: { "\($0.server ?? "")/\($0.parentRatingKey ?? $0.ratingKey)" }) {
            let one = some[0], whole = one.parentRatingKey != nil && all.filter { $0.parentRatingKey == one.parentRatingKey && $0.server == one.server }.allSatisfy { ids.contains($0.id) }
            let has = some.contains { $0.id == first.id }
            asked += whole ? [(SeasonPage.season(of: one), has)] : some.map { ($0, $0.id == first.id) }
        }
        var worked = true
        for (item, _) in asked.filter(\.1) { do { try await client(for: item)?.setWatched(item, false) } catch { worked = false; tell(L("That couldn’t be saved on the server.")) } }
        progressRevision += 1
        let rest = asked.filter { !$0.1 }.map(\.0)
        Task {
            var failed = 0
            for item in rest { do { try await client(for: item)?.setWatched(item, false) } catch { failed += 1 } }
            await Copies.shared.passOn(episodes.map { ($0, false) })
            if failed > 0 { tell(L("Some of them couldn’t be marked on the server.")) }
            reload(quietly: true)
            revision += 1; progressRevision += 1
            Downloads.shared.plan(after: 3)
        }
        return worked
    }
    /// What's next in some show is another one now.
    func progressMoved() { progressRevision += 1 }
    /// What you're in the middle of may have changed, here or on another device: only Home's shelf asks again.
    private(set) var goingRevision = 0
    func goingMoved() { goingRevision += 1 }
    /// Just asked for: where you are in these by what the server says. If that's newer than what was noted here, you went on elsewhere.
    func heard(_ items: [Item]) {
        var changed = false
        for item in items where offsets[item.id] != nil || watched[item.id] != nil {
            guard let mine = notedAt[item.id], let theirs = item.lastViewedAt, Double(theirs) > mine + 5, let at = item.resumeSeconds, offsets[item.id] != at else { continue }
            offsets[item.id] = at
            changed = true
        }
        if changed { revision += 1 }
    }
    @ObservationIgnored private var notedAt: [String: Double] = [:]

    /// Stars from a half to 5; 0 takes the rating away. Seen everywhere at once, and on every server that has it; taken back if its own
    /// server doesn't take it. The servers count to ten, twice the stars.
    func rate(_ item: Item, stars: Double) {
        guard let client = client(for: item) else { return }
        // Without the server there's nowhere to keep it: better said than lost later.
        guard item.server.map({ !usesDownloads($0) }) ?? true else { tell(L("Ratings are kept on your server, and it can’t be reached now.")); return }
        let id = item.id, before = rating[id] == nil ? item.userRating ?? 0 : nil
        withAnimation(.smooth(duration: 0.3)) { ratings[id] = stars * 2; revision += 1 }
        if let before { settled[id] = before }
        // One after the other: with several quick changes, the last one has to be the last to arrive.
        let last = rating[id]
        turn += 1
        let mine = turn
        turns[id] = mine
        rating[id] = Task {
            await last?.value
            // Changed again meanwhile: that one goes on from here.
            guard turns[id] == mine else { return }
            defer { if turns[id] == mine { rating[id] = nil } }
            if AppInfo.staysQuiet { return }
            do {
                try await client.rate(item, stars: stars)
                settled[id] = stars * 2
                keep(item, stars * 2)
                for other in await Copies.shared.find(item) {
                    guard (try? await self.client(for: other)?.rate(other, stars: stars)) != nil else { continue }
                    ratings[other.id] = stars * 2
                    keep(other, stars * 2)
                }
                revision += 1; ratedRevision += 1
            } catch {
                guard turns[id] == mine else { return }
                withAnimation(.smooth(duration: 0.3)) { ratings[id] = settled[id] ?? 0; revision += 1 }
                tell(L("Your rating couldn’t be saved on the server."))
            }
        }
    }
    /// Into what's shown at the next start, before any server has answered, and with what's downloaded.
    private func keep(_ item: Item, _ value: Double) {
        ratedAt[item.id] = Date()
        Downloads.shared.rated(item.id, value)
        if item.kind == .movie || item.kind == .show {
            for (source, list) in lists { if let i = list.firstIndex(where: { $0.id == item.id }) { lists[source]?[i].userRating = value > 0 ? value : nil } }
        }
        keeping?.cancel()
        keeping = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { saveSnapshot() } }
    }
    @ObservationIgnored private var keeping: Task<Void, Never>?
    @ObservationIgnored private var ratedAt: [String: Date] = [:]
    /// What the server has, while newer ratings are on their way.
    @ObservationIgnored private var settled: [String: Double] = [:]
    @ObservationIgnored private var turns: [String: Int] = [:]
    @ObservationIgnored private var turn = 0

    func favor(_ item: Item, _ on: Bool) {
        guard let client = client(for: item) else { return }
        withAnimation(.smooth(duration: 0.3)) { hearts[item.id] = on; revision += 1 }
        Task {
            if AppInfo.staysQuiet { return }
            do { try await client.favor(item.ratingKey, on) }
            catch { hearts[item.id] = !on; revision += 1; tell(L("That couldn’t be saved on the server.")) }
        }
    }

    /// Asks the server to look again: for new information, or at the file.
    func refresh(_ item: Item, analyze: Bool = false) {
        guard let client = client(for: item) else { return }
        notice = analyze ? L("The server reads the file again.") : L("The server looks for new information.")
        Task {
            if AppInfo.staysQuiet { return }
            do { if analyze { try await client.analyze(item.ratingKey) } else { try await client.refresh(item.ratingKey) } }
            catch { notice = L("The server didn’t take that. Only its owner may.") }
        }
    }

    /// From the player: where you stopped, or that you finished.
    func wentAway() { leftAt = Date() }

    /// Back from another app or device. What was noted here about where you got to is on the server too by now,
    /// and may be older than what another device did since: the server's word counts again.
    func cameBack() {
        guard let leftAt, Date().timeIntervalSince(leftAt) > 15, phase == .ready, !isDemo else { return }
        self.leftAt = nil
        if !offsets.isEmpty { offsets = [:]; reload(quietly: true) }
        progressRevision += 1
    }

    /// The server knows better now: what was noted here about where you got to goes.
    func forgetLocalProgress(of item: Item) {
        guard offsets[item.id] != nil else { return }
        offsets[item.id] = nil
        revision += 1
    }

    func played(_ item: Item, at seconds: Double, finished: Bool) {
        guard item.kind != .video else { return }
        if finished { watched[item.id] = true; offsets[item.id] = 0 } else { offsets[item.id] = seconds }
        notedAt[item.id] = Date().timeIntervalSince1970
        if finished { Downloads.shared.saw(item, at: nil, watched: true) } else if seconds > 5 { Downloads.shared.saw(item, at: seconds, watched: nil) }
        Downloads.shared.push()
        Downloads.shared.plan(after: 6)
        for one in item.kind == .movie ? Copies.shared.others(item) : [] { if finished { watched[one.id] = true; offsets[one.id] = 0 } else { offsets[one.id] = seconds } }
        if finished { Copies.shared.passOn(item, watched: true) } else { Copies.shared.passOn(item, at: seconds, duration: item.seconds) }
        revision += 1
    }
}
