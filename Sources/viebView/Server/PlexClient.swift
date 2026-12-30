import CryptoKit
import Foundation

enum PlexError: LocalizedError {
    case status(Int), unreachable, badResponse

    var errorDescription: String? {
        switch self {
        case .status(401): L("Your sign-in has expired. Sign out and in again.")
        case .status(let code): L("The server answered with an error (\(code)).")
        case .unreachable: L("Your server can’t be reached.")
        case .badResponse: L("The server sent something unexpected.")
        }
    }
}

/// How this device identifies itself to Plex.
enum PlexIdentity {
    static let product = "viebView"
    static let session = UUID().uuidString.lowercased()
    static let clientID: String = {
        let key = "plexClientID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    static func headers(token: String?) -> [String: String] {
        var h = [
            "Accept": "application/json",
            "X-Plex-Client-Identifier": clientID,
            "X-Plex-Product": product,
            "X-Plex-Version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1",
            "X-Plex-Platform": Platform.name,
            "X-Plex-Device": Platform.device,
            "X-Plex-Device-Name": Platform.clientName,
            "User-Agent": "viebView/\(AppInfo.version) (\(Platform.name))",
            "X-Plex-Session-Identifier": session,
        ]
        h["X-Plex-Token"] = token
        return h
    }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    /// Asks over a connection of its own: one that died quietly would make a healthy server look gone.
    static func ask(_ url: URL?, headers: [String: String], timeout: TimeInterval) async throws -> Data {
        let own = URLSession(configuration: .ephemeral)
        defer { own.finishTasksAndInvalidate() }
        return try await data("GET", url, headers: headers, timeout: timeout, over: own)
    }

    static func url(_ string: String, _ query: [(String, String)] = []) -> URL? {
        guard var parts = URLComponents(string: string) else { return nil }
        if !query.isEmpty {
            // "+" means a space to Plex, so it has to be escaped too.
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "+&=?/")
            let encoded = query.map { name, value in
                "\(name.addingPercentEncoding(withAllowedCharacters: allowed.union(CharacterSet(charactersIn: "!"))) ?? name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
            }
            parts.percentEncodedQuery = ([parts.percentEncodedQuery].compactMap { $0 } + encoded).joined(separator: "&")
        }
        return parts.url
    }

    @discardableResult
    static func data(_ method: String = "GET", _ url: URL?, headers: [String: String], timeout: TimeInterval? = nil, body: Data? = nil, over session: URLSession = session) async throws -> Data {
        guard let url else { throw PlexError.badResponse }
        if url.isFileURL { return try Data(contentsOf: url) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        // Reading again after a dropped connection is harmless, changing something twice isn't.
        var attempt = 0
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { throw PlexError.status(status) }
                return data
            } catch let error as URLError where error.code != .cancelled {
                attempt += 1
                guard method == "GET", timeout == nil, attempt < 3 else { throw error }
                try await Task.sleep(for: .milliseconds(400 * attempt))
            }
        }
    }
}

// MARK: - plex.tv account

struct PlexUser: Identifiable, Equatable, Sendable, Codable { let id: String, name: String, needsPin: Bool; var picture: URL?
    /// The Plex Home is theirs. Nil in what was kept before this was asked for.
    var isOwner: Bool? }

enum PlexAccount {
    struct Pin: Sendable {
        let id: String
        let url: URL
    }

    static func requestPin() async throws -> Pin {
        let data = try await HTTP.data("POST", HTTP.url("https://plex.tv/api/v2/pins", [("strong", "true")]), headers: PlexIdentity.headers(token: nil))
        let record = try JSONDecoder().decode(PlexRecord.self, from: data)
        guard let id = record.string("id"), let code = record.string("code") else { throw PlexError.badResponse }
        // No forwardUrl: with an app's own address Plex opens its web app instead of the approval page.
        let query = HTTP.url("https://x/", [("clientID", PlexIdentity.clientID), ("code", code), ("context[device][product]", PlexIdentity.product)])?.query(percentEncoded: true) ?? ""
        guard let url = URL(string: "https://app.plex.tv/auth#?\(query)") else { throw PlexError.badResponse }
        return Pin(id: id, url: url)
    }

    /// The account token once the sign-in was approved in the browser.
    static func token(for pin: Pin) async throws -> String? {
        let data = try await HTTP.data("GET", URL(string: "https://plex.tv/api/v2/pins/\(pin.id)"), headers: PlexIdentity.headers(token: nil))
        return try JSONDecoder().decode(PlexRecord.self, from: data).string("authToken")
    }

    /// Everyone in the Plex Home.
    static func users(token: String) async throws -> [PlexUser] {
        let data = try await HTTP.data("GET", URL(string: "https://plex.tv/api/v2/home/users"), headers: PlexIdentity.headers(token: token))
        let answer = try JSONDecoder().decode(PlexRecord.self, from: data)
        return answer.records("users").compactMap { r in
            guard let id = r.string("uuid"), let name = r.string("friendlyName") ?? r.string("title") ?? r.string("username") else { return nil }
            return PlexUser(id: id, name: name, needsPin: r.bool("protected"), picture: r.string("thumb").flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }, isOwner: r.bool("admin"))
        }
    }

    /// Whose token this is.
    static func user(token: String) async throws -> PlexUser? {
        let r = try JSONDecoder().decode(PlexRecord.self, from: await HTTP.data("GET", URL(string: "https://plex.tv/api/v2/user"), headers: PlexIdentity.headers(token: token)))
        guard let id = r.string("uuid") else { return nil }
        let name = [r.string("friendlyName"), r.string("title"), r.string("username")].compactMap { $0 }.first { !$0.isEmpty }
        return PlexUser(id: id, name: name ?? "Plex", needsPin: false, picture: r.string("thumb").flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil })
    }

    /// The account's number, which the server's history goes by.
    static func number(token: String) async throws -> String? {
        try JSONDecoder().decode(PlexRecord.self, from: await HTTP.data("GET", URL(string: "https://plex.tv/api/v2/user"), headers: PlexIdentity.headers(token: token))).string("id")
    }

    /// Another user's token.
    static func become(_ user: PlexUser, pin: String?, token: String) async throws -> String {
        let data = try await HTTP.data("POST", HTTP.url("https://plex.tv/api/v2/home/users/\(user.id)/switch", pin.map { [("pin", $0)] } ?? []), headers: PlexIdentity.headers(token: token))
        guard let new = try JSONDecoder().decode(PlexRecord.self, from: data).string("authToken") else { throw PlexError.badResponse }
        return new
    }

    static func servers(token: String) async throws -> [MediaServer] {
        let url = HTTP.url("https://plex.tv/api/v2/resources", [("includeHttps", "1"), ("includeRelay", "1"), ("includeIPv6", "1")])
        let data = try await HTTP.data("GET", url, headers: PlexIdentity.headers(token: token))
        return try JSONDecoder().decode([PlexRecord].self, from: data).compactMap { r in
            guard r.string("provides")?.components(separatedBy: ",").contains("server") == true,
                  let id = r.string("clientIdentifier"), let access = r.string("accessToken") else { return nil }
            let connections = r.records("connections").compactMap { c -> MediaServer.Connection? in
                guard let uri = c.string("uri"), let address = c.string("address") else { return nil }
                return .init(uri: uri, address: address, port: c.int("port") ?? 32400, local: c.bool("local"), relay: c.bool("relay"))
            }
            return MediaServer(id: id, name: r.string("name") ?? "Plex Server", token: access, connections: connections)
        }
    }

    /// What plex.tv knows: whether each server is connected to it right now, and when it last was.
    struct Presence: Sendable { let online: Bool, lastSeen: Date? }
    static func presence(token: String) async throws -> [String: Presence] {
        let url = HTTP.url("https://plex.tv/api/v2/resources")
        let data = try await HTTP.data("GET", url, headers: PlexIdentity.headers(token: token), timeout: 8)
        let dates = ISO8601DateFormatter()
        return try JSONDecoder().decode([PlexRecord].self, from: data).reduce(into: [:]) { all, r in
            guard r.string("provides")?.components(separatedBy: ",").contains("server") == true, let id = r.string("clientIdentifier") else { return }
            let seen = r.string("lastSeenAt").flatMap { dates.date(from: $0) ?? Double($0).map(Date.init(timeIntervalSince1970:)) }
            all[id] = Presence(online: r.bool("presence"), lastSeen: seen)
        }
    }
}

// MARK: - Answers kept on disk

/// The server's last answers. Pages show them at once and then refresh; without a connection they're all there is.
enum AnswerCache {
    /// True: answer from disk or fail, without asking the server.
    @TaskLocal static var only = false
    /// True: the server's own answer or none.
    @TaskLocal static var fromServer = false

    /// Notes whether the server said anything new compared with what was kept.
    final class News: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0, fresh = false
        func heard(_ new: Bool) { lock.withLock { asked += 1; if new { fresh = true } } }
        /// Only certain if every question went through here.
        var nothing: Bool { lock.withLock { asked > 0 && !fresh } }
    }
    @TaskLocal static var news: News?

    /// Each person has their own: what they've seen and how far they got is in the answers.
    static var directory: URL { folder(of: Whose.id) }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var folders: [String: URL] = [:]
    static func folder(of person: String) -> URL {
        lock.withLock {
            if let known = folders[person] { return known }
            // Not in the caches folder: iOS would empty it, and then nothing opens without a connection.
            let new = Storage.folder((AppInfo.isDemo ? "Demo" : "Library") + (person.isEmpty ? "" : "-" + person))
            folders[person] = new
            return new
        }
    }
    private static func file(_ key: String, _ folder: URL?) -> URL { (folder ?? directory).appendingPathComponent(Storage.fileName(key) + ".json") }
    static func read(_ key: String, in folder: URL? = nil) -> Data? { try? Data(contentsOf: file(key, folder)) }
    static func write(_ data: Data, _ key: String, in folder: URL? = nil) { try? data.write(to: file(key, folder), options: .atomic) }

    /// Asks the server and keeps the answer. Without a connection, the last answer has to do.
    static func through(_ key: String, keep: Bool, _ ask: () async throws -> Data) async throws -> Data {
        // Someone else may have taken over by the time the answer comes: it stays with whoever asked.
        let folder = directory
        if only { if let kept = read(key, in: folder) { return kept }; throw PlexError.unreachable }
        do {
            let data = try await ask()
            // The same answer again needn't be written again.
            let new = !keep || read(key, in: folder) != data
            news?.heard(new)
            if keep, new { write(data, key, in: folder) }
            return data
        } catch let error as URLError where error.code != .cancelled {
            guard !fromServer, let kept = read(key, in: folder) else { throw error }
            return kept
        }
    }

    static func clear() {
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: url) }
    }
}

// MARK: - The watchlist, which belongs to the account, not to a server

extension PlexAccount {
    /// Development: a stand-in (scripts/dev/mock-server.py).
    private static var discover: String { AppInfo.environment["VIEBVIEW_DISCOVER"] ?? "https://discover.provider.plex.tv" }

    struct Watched: Sendable {
        /// Plex's number for it, the end of its guid.
        let key: String
        let guid: String?
        let title: String
        let year: Int?
        let kind: Item.Kind
        let poster: String?
    }

    static func watchlist(token: String) async throws -> [Watched] {
        var all: [Watched] = []
        while true {
            let url = HTTP.url(discover + "/library/sections/watchlist/all", [("X-Plex-Container-Start", String(all.count)), ("X-Plex-Container-Size", "100")])
            let data = try await HTTP.data("GET", url, headers: PlexIdentity.headers(token: token))
            guard let box = try JSONDecoder().decode(PlexRecord.self, from: data).record("MediaContainer") else { throw PlexError.badResponse }
            let page = box.records("Metadata").compactMap { r -> Watched? in
                guard let key = r.string("ratingKey"), let title = r.string("title") else { return nil }
                return Watched(key: key, guid: r.string("guid"), title: title, year: r.int("year"), kind: r.string("type") == "show" ? .show : .movie, poster: r.string("thumb"))
            }
            all += page
            if page.isEmpty || all.count >= (box.int("totalSize") ?? all.count) { return all }
        }
    }

    static func setWatchlisted(_ key: String, _ on: Bool, token: String) async throws {
        try await HTTP.data("PUT", HTTP.url(discover + "/actions/" + (on ? "addToWatchlist" : "removeFromWatchlist"), [("ratingKey", key)]), headers: PlexIdentity.headers(token: token))
    }
}

// MARK: - Plex Media Server

struct PlexClient: VideoClient {
    let baseURL: String
    let token: String
    let serverID: String

    var headers: [String: String] { PlexIdentity.headers(token: token) }
    /// Plex picks how to convert by the platform, and it only knows the ones of its own apps: "macOS" gets a 400 for every conversion.
    /// So conversions ask as the iPhone app does; everything else says what the app really runs on.
    func conversionHeaders(session: String) -> [String: String] {
        var h = headers
        h["X-Plex-Platform"] = "iOS"
        h["X-Plex-Session-Identifier"] = session
        return h
    }
    var kind: MediaServer.Kind { .plex }

    func container(_ path: String, _ query: [(String, String)] = [], keep: Bool = true) async throws -> PlexRecord {
        let key = "\(serverID)|\(path)|\(query.map { "\($0.0)=\($0.1)" }.joined(separator: "&"))"
        let data = try await AnswerCache.through(key, keep: keep && !path.hasPrefix("/hubs/")) { try await HTTP.data("GET", HTTP.url(baseURL + path, query), headers: headers) }
        guard let box = try JSONDecoder().decode(PlexRecord.self, from: data).record("MediaContainer") else { throw PlexError.badResponse }
        return box
    }

    private func items(_ path: String, _ query: [(String, String)] = [], keep: Bool = true) async throws -> [Item] {
        let box = try await container(path, query, keep: keep)
        let library = box.string("librarySectionID")
        return box.records("Metadata").compactMap { r in
            guard var item = Self.item(r) else { return nil }
            if item.library == nil { item.library = library }
            item.server = serverID
            return item
        }
    }

    func send(_ method: String, _ path: String, _ query: [(String, String)] = []) async throws {
        try await HTTP.data(method, HTTP.url(baseURL + path, query), headers: headers)
    }

    // Browsing

    func libraries() async throws -> [Library] {
        try await container("/library/sections").records("Directory").compactMap { r in
            guard let id = r.string("key") else { return nil }
            switch r.string("type") {
            case "movie": return Library(id: id, title: r.string("title") ?? L("Movies"), kind: .movies)
            case "show": return Library(id: id, title: r.string("title") ?? L("TV Shows"), kind: .shows)
            default: return nil
            }
        }
    }

    func items(_ library: Library) async throws -> [Item] {
        let type = library.kind == .shows ? "2" : "1"
        async let extra = library.kind == .shows ? specials(library) : [:]
        var all: [Item] = []
        while true {
            let page = try await items("/library/sections/\(library.id)/all", [("type", type), ("includeGuids", "0"), ("excludeElements", "Image,UltraBlurColors,Field"),
                                                                                ("X-Plex-Container-Start", String(all.count)), ("X-Plex-Container-Size", "3000")])
            all += page.map { var item = $0; item.library = library.id; item.isPartial = true; return item }
            guard page.count >= 3000 else { break }
        }
        let aside = await extra
        guard !aside.isEmpty else { return all }
        return all.map { var item = $0; if let one = aside[item.ratingKey] { item.setAside(one.0, seen: one.1) }; return item }
    }

    /// How many specials each show has, and how many of them are seen.
    private func specials(_ library: Library) async -> [String: (Int, Int)] {
        guard let box = try? await container("/library/sections/\(library.id)/all", [("type", "4"), ("season.index", "0"), ("includeGuids", "0"), ("excludeElements", "Media,Image,UltraBlurColors,Field,Director,Writer,Role"),
                                                                                    ("excludeFields", "summary,tagline"), ("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "20000")]) else { return [:] }
        return box.records("Metadata").reduce(into: [:]) { found, r in
            // A server that doesn't know the question answers with every episode.
            guard r.int("parentIndex") == 0, let show = r.string("grandparentRatingKey") else { return }
            let one = found[show] ?? (0, 0)
            found[show] = (one.0 + 1, one.1 + ((r.int("viewCount") ?? 0) > 0 ? 1 : 0))
        }
    }

    func state(_ library: Library) async throws -> String {
        let type = library.kind == .shows ? "4" : "1"
        let box = try await container("/library/sections/\(library.id)/all", [("type", type), ("sort", "addedAt:desc"), ("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "1")], keep: false)
        let newest = box.records("Metadata").first
        return "\(box.int("totalSize") ?? box.int("size") ?? 0)-\(newest?.string("ratingKey") ?? "")-\(newest?.int("addedAt") ?? 0)"
    }

    func item(_ id: String) async throws -> Item? {
        try await items("/library/metadata/\(id)", [("includeMarkers", "1"), ("includeChapters", "1"), ("includeExtras", "0"), ("includeGuids", "1"), ("checkFiles", "0")]).first
    }

    func theme(of id: String) async -> URL? {
        guard let path = try? await container("/library/metadata/\(id)", [("includeExtras", "0"), ("checkFiles", "0")]).records("Metadata").first?.string("theme") else { return nil }
        return URL(string: baseURL + path)
    }

    /// Only where its intro and credits are. Not kept: it may be asked on behalf of someone else than who's watching.
    func markers(of id: String) async throws -> [Marker] {
        try await items("/library/metadata/\(id)", [("includeMarkers", "1"), ("includeExtras", "0"), ("checkFiles", "0")], keep: false).first?.markers ?? []
    }

    func children(_ id: String) async throws -> [Item] { try await items("/library/metadata/\(id)/children", [("includeMarkers", "1")]) }
    func episodes(ofShow id: String) async throws -> [Item] { try await items("/library/metadata/\(id)/allLeaves") }

    func continueWatching() async throws -> [Item] {
        if let found = try? await items("/hubs/continueWatching/items", [("X-Plex-Container-Size", "40")], keep: false), !found.isEmpty { return found }
        return try await items("/library/onDeck", [("X-Plex-Container-Size", "40")], keep: false).filter { $0.progress != nil }
    }

    func history() async throws -> [Item] {
        // The server's owner sees everyone's: only yours. On the server the owner is account 1, anyone else their plex.tv number.
        let mine = AppInfo.environment["VIEBVIEW_SERVER"] != nil ? nil : try? await PlexAccount.number(token: token)
        func ask(_ account: String?) async throws -> [Item] {
            let box = try await container("/status/sessions/history/all", [("sort", "viewedAt:desc"), ("X-Plex-Container-Size", "400")] + (account.map { [("accountID", $0)] } ?? []), keep: false)
            return box.records("Metadata").compactMap { r in
                guard var item = Self.item(r), let at = r.int("viewedAt") else { return nil }
                item.lastViewedAt = at
                item.server = serverID
                // Here only the paths of its season and show are given, not their numbers.
                if item.parentRatingKey == nil { item.parentRatingKey = r.string("parentKey")?.split(separator: "/").last.map(String.init) }
                if item.grandparentRatingKey == nil { item.grandparentRatingKey = r.string("grandparentKey")?.split(separator: "/").last.map(String.init) }
                return item
            }
        }
        if let mine, let found = try? await ask(mine), !found.isEmpty { return found }
        return try await ask(mine == nil ? nil : "1")
    }

    func nextUp() async throws -> [Item] {
        try await items("/library/onDeck", [("X-Plex-Container-Size", "40")], keep: false).filter { $0.kind == .episode && $0.progress == nil }
    }

    func recentlyAdded(_ library: Library) async throws -> [Item] {
        // More for shows: one season added at once is many episodes, and each show only shows once.
        try await items("/library/sections/\(library.id)/recentlyAdded", [("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", library.kind == .shows ? "150" : "40")], keep: false)
    }

    func similar(_ id: String) async throws -> [Item] { try await items("/library/metadata/\(id)/similar", [("count", "24")]) }
    func extras(_ item: Item) async throws -> [Item] { try await items("/library/metadata/\(item.ratingKey)/extras") }
    func collections(_ library: Library) async throws -> [Item] { try await items("/library/sections/\(library.id)/collections") }
    func collectionItems(_ id: String) async throws -> [Item] { try await items("/library/collections/\(id)/children") }

    func search(_ text: String) async throws -> [Item] {
        let box = try await container("/hubs/search", [("query", text), ("limit", "30"), ("includeCollections", "1")], keep: false)
        return box.records("Hub").flatMap { $0.records("Metadata") }.compactMap(Self.item).map { $0.on(serverID) }
    }

    func filmography(_ person: Person) async throws -> [Item] {
        guard !person.isNameOnly else { return [] }
        let libraries = try await libraries(), job = person.job
        // All libraries at once: one after the other, the page waited for the sum of them.
        let answers = await withTaskGroup(of: (Int, [Item]?).self) { group in
            for (i, library) in libraries.enumerated() {
                group.addTask { (i, try? await self.items("/library/sections/\(library.id)/all", [("type", library.kind == .shows ? "2" : "1"), (job.kind ?? "actor", job.number)])) }
            }
            var all = [[Item]?](repeating: nil, count: libraries.count)
            for await (i, items) in group { all[i] = items }
            return all
        }
        // One that doesn't answer mustn't take the rest along. But with none, or not all of it kept from last time, "nothing" would be wrong.
        if !answers.isEmpty, answers.allSatisfy({ $0 == nil }) || AnswerCache.only && answers.contains(where: { $0 == nil }) { throw PlexError.unreachable }
        return answers.compactMap { $0 }.flatMap { $0 }.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
    }

    func appearances(_ person: Person) async throws -> [Item] {
        guard !person.id.contains(":") else { return [] }
        var found: [Item] = []
        for library in try await libraries() where library.kind == .shows {
            found += (try? await items("/library/sections/\(library.id)/all", [("type", "4"), ("actor", person.id)])) ?? []
        }
        return found.filter { $0.kind == .episode }
    }

    // Changes

    func setWatched(_ item: Item, _ watched: Bool) async throws {
        try await send("GET", watched ? "/:/scrobble" : "/:/unscrobble", [("identifier", "com.plexapp.plugins.library"), ("key", item.ratingKey)])
    }

    func refresh(_ id: String) async throws { try await send("PUT", "/library/metadata/\(id)/refresh") }
    func analyze(_ id: String) async throws { try await send("PUT", "/library/metadata/\(id)/analyze") }
    func webURL(_ item: Item) -> URL? {
        let key = "/library/metadata/\(item.ratingKey)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "https://app.plex.tv/desktop/#!/server/\(serverID)/details?key=\(key)")
    }

    func rate(_ item: Item, stars: Double) async throws {
        try await send("GET", "/:/rate", [("identifier", "com.plexapp.plugins.library"), ("key", item.ratingKey), ("rating", String(stars > 0 ? stars * 2 : -1))])
    }

    func rated() async throws -> [Item] {
        var found: [Item] = []
        for library in try await libraries() where library.kind == .shows {
            for type in ["3", "4"] {
                // The server's way of saying "more than nothing". One that doesn't know it answers with everything: only what has stars counts.
                found += (try await items("/library/sections/\(library.id)/all", [("type", type), ("userRating>>", "0"), ("includeGuids", "0"), ("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "2000")], keep: false))
                    .filter { ($0.userRating ?? 0) > 0 }.map { var item = $0; item.isPartial = true; return item }
            }
        }
        return found
    }

    func report(_ report: PlaybackReport) async {
        var query = [
            ("ratingKey", report.item.ratingKey), ("key", "/library/metadata/\(report.item.ratingKey)"), ("state", report.state.rawValue),
            ("time", String(Int(report.position * 1000))), ("duration", String(Int(report.duration * 1000))),
            ("playbackTime", String(Int(report.position * 1000))), ("hasMDE", "1"), ("context", "library"),
            ("X-Plex-Session-Identifier", report.session),
        ]
        if report.converting { query.append(("transcodeSession", report.session)) }
        var headers = headers
        headers["X-Plex-Session-Identifier"] = report.session
        _ = try? await HTTP.data("GET", HTTP.url(baseURL + "/:/timeline", query), headers: headers, timeout: 10)
    }

    // Media

    func imageURL(_ path: String, width: Int, height: Int) -> URL? {
        if path.hasPrefix("http") { return URL(string: path) }
        // Pictures load without our headers: the token rides along in the address, as in every Plex client.
        return HTTP.url(baseURL + "/photo/:/transcode", [("width", "\(width)"), ("height", "\(height)"), ("minSize", "1"), ("upscale", "1"), ("url", path), ("X-Plex-Token", token)])
    }

    func originalImageURL(_ path: String) -> URL? { path.hasPrefix("/") ? HTTP.url(baseURL + path, [("X-Plex-Token", token)]) : nil }

    func fileURL(_ item: Item, media: Media, part: Part) -> URL? { URL(string: baseURL + part.key).map(PartAccess.url) }

    func conversion(_ r: ConversionRequest) -> URL? { universal("start.m3u8", r) }

    /// What the server would do, without doing it.
    func makesHEVC(_ r: ConversionRequest) async -> Bool {
        var r = r; r.hevc = true
        guard let data = try? await HTTP.data("GET", universal("decision", r), headers: conversionHeaders(session: r.session).merging(["Accept": "application/json"]) { $1 }, timeout: 15),
              let box = try? JSONDecoder().decode(PlexRecord.self, from: data).record("MediaContainer"), let media = box.records("Metadata").first?.records("Media").first(where: { $0.bool("selected") }) ?? box.records("Metadata").first?.records("Media").first else { return false }
        let video = media.records("Part").first?.records("Stream").first { $0.int("streamType") == 1 }
        if AppInfo.isDriven { print("HEVC? general \(box.int("generalDecisionCode") ?? 0) transcode \(box.int("transcodeDecisionCode") ?? 0) video \(video?.string("codec") ?? "-") \(video?.string("decision") ?? "-") container \(media.string("container") ?? "-")") }
        return video?.string("decision") == "transcode" && video?.string("codec") == "hevc"
    }

    private func universal(_ verb: String, _ r: ConversionRequest) -> URL? {
        let index = r.item.media.firstIndex { $0.id == r.media.id } ?? 0
        let partIndex = r.media.parts.firstIndex { $0.id == r.part.id } ?? 0
        // Copying: the original's picture (HDR and all) and sound, only put into another container. Nothing for it to stay under.
        let bitrate = r.copyVideo ? 400_000 : r.bitrate, audioKbps = r.copyVideo ? 1536 : r.audioKbps
        let (width, height) = r.copyVideo ? (7680, 4320) : (r.width, r.height)
        let profile = [
            "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=\(r.hevc ? "mp4" : "mpegts")&videoCodec=\(r.copyVideo ? "hevc,h264" : r.hevc ? "hevc" : "h264")&audioCodec=\(r.hevc ? "aac" : "aac,ac3,eac3"))",
            "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=\(bitrate))",
            "add-limitation(scope=audioCodec&scopeName=*&type=upperBound&name=audio.bitrate&value=\(audioKbps))",
        ].joined(separator: "+")
        return HTTP.url(baseURL + "/video/:/transcode/universal/" + verb, [
            ("path", "/library/metadata/\(r.item.ratingKey)"), ("mediaIndex", "\(index)"), ("partIndex", "\(partIndex)"),
            ("protocol", "hls"), ("offset", String(format: "%.3f", r.offset)), ("fastSeek", "1"),
            ("directPlay", "0"), ("directStream", r.copyVideo ? "1" : "0"), ("directStreamAudio", r.copyVideo ? "1" : "0"),
            ("videoQuality", "100"), ("maxVideoBitrate", "\(bitrate)"), ("videoBitrate", "\(bitrate)"), ("videoResolution", "\(width)x\(height)"), ("audioBitrate", "\(audioKbps)"),
            ("audioBoost", "100"), ("autoAdjustQuality", "0"), ("hasMDE", "1"), ("copyts", "0"), ("mediaBufferSize", "102400"),
            ("subtitles", r.burn == nil ? "none" : "burn"), ("subtitleSize", "100"), ("location", "lan"),
            ("session", r.session), ("X-Plex-Session-Identifier", r.session),
            ("X-Plex-Client-Identifier", PlexIdentity.clientID), ("X-Plex-Product", PlexIdentity.product), ("X-Plex-Platform", "iOS"),
            ("X-Plex-Client-Profile-Extra", profile), ("X-Plex-Token", token),
        ])
    }

    func stopConversion(_ session: String) async {
        _ = try? await HTTP.data("GET", HTTP.url(baseURL + "/video/:/transcode/universal/stop", [("session", session)]), headers: conversionHeaders(session: session), timeout: 8)
    }

    func select(part: Part, audio: Stream?, subtitle: Stream?) async {
        var query = [("allParts", "1")]
        if let audio { query.append(("audioStreamID", audio.id)) }
        query.append(("subtitleStreamID", subtitle?.id ?? "0"))
        _ = try? await HTTP.data("PUT", HTTP.url(baseURL + "/library/parts/\(part.id)", query), headers: headers, timeout: 10)
    }

    func subtitleURL(_ item: Item, media: Media, stream: Stream) -> URL? {
        guard let key = stream.key else { return nil }
        return URL(string: baseURL + key)
    }

    func findSubtitles(_ item: Item, language: String) async throws -> [SubtitleOffer] {
        let box = try await container("/library/metadata/\(item.ratingKey)/subtitles", [("language", Languages.canonical(language) ?? language), ("hearingImpaired", "0"), ("forced", "0")], keep: false)
        return box.records("Stream").compactMap { r in
            guard let key = r.string("key") else { return nil }
            var fields: [String: String] = ["key": key]
            for name in ["codec", "languageCode", "providerTitle", "score", "sourceKey", "title"] { if let v = r.string(name) { fields[name] = v } }
            if let lang = r.string("languageCode") { fields["language"] = lang }
            return SubtitleOffer(id: key, title: r.string("title") ?? r.string("displayTitle") ?? L("Subtitles"), provider: r.string("providerTitle"),
                                 language: r.string("languageCode") ?? r.string("language"), score: r.number("score"), downloads: nil,
                                 hearingImpaired: r.bool("hearingImpaired"), forced: r.bool("forced"), format: r.string("codec"),
                                 exact: r.bool("perfectMatch"), machine: false, fields: fields)
        }
        .sorted { ($0.exact ? 1 : 0, $0.score ?? 0) > ($1.exact ? 1 : 0, $1.score ?? 0) }
    }

    func fetchSubtitle(_ item: Item, _ offer: SubtitleOffer) async throws {
        var query = offer.fields.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        query.append(("hearingImpaired", offer.hearingImpaired ? "1" : "0"))
        query.append(("forced", offer.forced ? "1" : "0"))
        try await send("PUT", "/library/metadata/\(item.ratingKey)/subtitles", query)
    }

    func previews(_ item: Item, media: Media, part: Part) async -> PreviewSource? {
        guard part.hasPreviews, let url = HTTP.url(baseURL + "/library/parts/\(part.id)/indexes/sd", [("interval", "10000")]) else { return nil }
        return .bif(url)
    }

    // Reading Plex's JSON

    static func item(_ r: PlexRecord) -> Item? {
        guard let title = r.string("title"), let ratingKey = r.string("ratingKey") else { return nil }
        let kind: Item.Kind = switch r.string("type") {
        case "movie": .movie
        case "show": .show
        case "season": .season
        case "episode": .episode
        case "collection": .collection
        case "playlist": .playlist
        case "clip": .video
        default: .other
        }
        guard kind != .other else { return nil }
        let tags = { (name: String) in r.records(name).compactMap { $0.string("tag") } }
        let logo = r.records("Image").first { $0.string("type") == "clearLogo" }?.string("url")
        return Item(
            kind: kind, ratingKey: ratingKey, key: r.string("key") ?? "", title: kind == .season ? Item.seasonName(title) ?? title : title, titleSort: r.string("titleSort"), originalTitle: r.string("originalTitle"),
            parentTitle: kind == .episode ? Item.seasonName(r.string("parentTitle")) : r.string("parentTitle"), parentRatingKey: r.string("parentRatingKey"),
            grandparentTitle: r.string("grandparentTitle"), grandparentRatingKey: r.string("grandparentRatingKey"),
            thumb: kind == .collection ? r.string("thumb") ?? r.string("composite") : r.string("thumb"),
            art: r.string("art"), showThumb: kind == .episode ? r.string("grandparentThumb") ?? r.string("parentThumb") : kind == .season ? r.string("parentThumb") : nil,
            showArt: r.string("grandparentArt") ?? (kind == .season ? r.string("parentArt") : nil), logo: logo,
            index: r.int("index"), parentIndex: r.int("parentIndex"), duration: r.number("duration"),
            // Of a season it only says the show's year.
            year: r.int("year") ?? (kind == .season ? nil : r.int("parentYear")), released: r.string("originallyAvailableAt"),
            addedAt: r.int("addedAt"), updatedAt: r.int("updatedAt"), lastViewedAt: r.int("lastViewedAt"),
            viewOffset: r.number("viewOffset"), viewCount: r.int("viewCount"), leafCount: r.int("leafCount"), viewedLeafCount: r.int("viewedLeafCount"),
            childCount: r.int("childCount"), contentRating: r.string("contentRating"), studio: r.string("studio"),
            rating: r.number("rating"), audienceRating: r.number("audienceRating"), ratingImage: r.string("ratingImage"), audienceRatingImage: r.string("audienceRatingImage"),
            userRating: r.number("userRating"), summary: r.string("summary"), tagline: r.string("tagline"),
            genres: tags("Genre"), directors: tags("Director"), writers: tags("Writer"), countries: tags("Country"),
            cast: r.records("Role").compactMap { p in p.string("tag").map { Person(id: p.string("id") ?? $0, name: $0, role: p.string("role"), thumb: p.string("thumb")) } },
            crew: crew(r),
            subtype: r.string("subtype"), smart: r.bool("smart"),
            media: r.records("Media").compactMap(media),
            markers: r.records("Marker").compactMap { m in
                guard let type = m.string("type"), let kind = Marker.Kind(rawValue: type), let start = m.number("startTimeOffset"), let end = m.number("endTimeOffset") else { return nil }
                return Marker(kind: kind, start: start / 1000, end: end / 1000, isFinal: m.bool("final"))
            },
            chapters: r.records("Chapter").compactMap { c in
                guard let start = c.number("startTimeOffset"), let end = c.number("endTimeOffset") else { return nil }
                return Chapter(title: c.string("tag") ?? L("Chapter \(c.int("index") ?? 0)"), start: start / 1000, end: end / 1000, thumb: c.string("thumb"))
            },
            library: r.string("librarySectionID"),
            tmdb: r.records("Guid").compactMap { $0.string("id") }.first { $0.hasPrefix("tmdb://") }.flatMap { Int($0.dropFirst(7)) },
            guid: r.string("guid"), showGuid: kind == .episode ? r.string("grandparentGuid") : kind == .season ? r.string("parentGuid") : nil, seasonThumb: kind == .episode ? r.string("parentThumb") : nil)
    }

    private static func crew(_ r: PlexRecord) -> [Person]? {
        let all = [("Director", "director"), ("Writer", "writer")].flatMap { box, kind in
            r.records(box).compactMap { p in p.string("id").flatMap { id in p.string("tag").map { Person(id: kind + ":" + id, name: $0, thumb: p.string("thumb")) } } }
        }
        return all.isEmpty ? nil : all
    }

    private static func media(_ m: PlexRecord) -> Media? {
        guard let id = m.string("id") else { return nil }
        let parts = m.records("Part").compactMap { p -> Part? in
            guard let id = p.string("id"), let key = p.string("key") else { return nil }
            return Part(id: id, key: key, size: p.number("size").map { Int64($0) }, container: p.string("container"), duration: p.number("duration"), file: p.string("file"),
                        streams: p.records("Stream").compactMap(stream), hasPreviews: p.string("indexes")?.contains("sd") == true)
        }
        let video = parts.first?.streams.first { $0.kind == .video }
        var hdr = video?.hdr
        if hdr == nil, let title = m.string("displayTitle") ?? video?.displayTitle {
            hdr = title.contains("DoVi") || title.contains("Dolby Vision") ? "Dolby Vision" : title.contains("HDR") ? "HDR10" : nil
        }
        return Media(id: id, duration: m.number("duration"), bitrate: m.int("bitrate"), width: m.int("width"), height: m.int("height"), container: m.string("container"),
                     videoCodec: m.string("videoCodec"), audioCodec: m.string("audioCodec"), audioChannels: m.int("audioChannels"), videoResolution: m.string("videoResolution"),
                     frameRate: m.string("videoFrameRate"), hdr: hdr, title: m.string("title"), parts: parts)
    }

    private static func stream(_ s: PlexRecord) -> Stream? {
        guard let id = s.string("id"), let type = s.int("streamType"), let kind = Stream.Kind(rawValue: type) else { return nil }
        var hdr: String?
        if s.bool("DOVIPresent") { hdr = "Dolby Vision" }
        else if s.string("colorTrc") == "smpte2084" { hdr = "HDR10" }
        else if s.string("colorTrc") == "arib-std-b67" { hdr = "HLG" }
        let key = s.string("key")
        return Stream(id: id, kind: kind, index: key != nil && s.int("index") == nil ? nil : s.int("index"), codec: s.string("codec"),
                      language: s.string("languageCode") ?? s.string("languageTag").flatMap(Languages.code), title: s.string("title"), displayTitle: s.string("displayTitle"),
                      isDefault: s.bool("default"), isForced: s.bool("forced"), isHearingImpaired: s.bool("hearingImpaired"), isSelected: s.bool("selected"),
                      channels: s.int("channels"), bitrate: s.int("bitrate"), width: s.int("width"), height: s.int("height"),
                      key: key, dovi: s.bool("DOVIPresent") ? s.int("DOVIProfile") : nil, hdr: hdr,
                      facts: Self.facts(s, ["profile": "Profile", "level": "Level", "bitDepth": "Bit Depth", "chromaSubsampling": "Chroma", "colorPrimaries": "Primaries",
                                            "colorTrc": "Transfer", "colorSpace": "Matrix", "colorRange": "Range", "frameRate": "Frame Rate", "scanType": "Scan",
                                            "refFrames": "Reference Frames", "samplingRate": "Sample Rate", "audioChannelLayout": "Layout", "extendedDisplayTitle": "Described As",
                                            "DOVILevel": "Dolby Vision Level", "DOVIBLCompatID": "Dolby Vision Compatibility"]))
    }

    /// The fields there are, by their names in the details.
    static func facts(_ s: PlexRecord, _ names: [String: String]) -> [String: String]? {
        var out: [String: String] = [:]
        for (key, name) in names {
            if let text = s.string(key), !text.isEmpty { out[name] = text } else if let n = s.number(key) { out[name] = n.rounded() == n ? String(Int(n)) : String(n) }
        }
        return out.isEmpty ? nil : out
    }
}
