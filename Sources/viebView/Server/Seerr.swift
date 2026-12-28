import Foundation
import SwiftUI

/// Seerr (and Overseerr and Jellyseerr before it): asking for films and shows your server doesn't have yet.
/// Linked with your Plex account, a Jellyfin sign-in, or an API key; the sign-in stays in the Keychain.
struct SeerrTitle: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case movie, tv }
    let kind: Kind
    let tmdb: Int
    var title: String
    var year: Int?
    var overview: String?
    var poster: String?
    var backdrop: String?
    var status: SeerrStatus
    var id: String { "\(kind.rawValue)\(tmdb)" }

    /// Pictures come from The Movie Database's image server.
    static func image(_ path: String?, wide: Bool) -> String? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http") { return path }
        return "https://image.tmdb.org/t/p/\(wide ? "w1280" : "w500")\(path)"
    }
}

/// Someone from The Movie Database: who they are and everything they worked on.
struct SeerrPerson: Sendable {
    let tmdb: Int
    var name: String
    var biography: String?
    var birthday: Date?
    var deathday: Date?
    var place: String?
    /// What they're known for: "Acting", "Directing", "Writing"…
    var department: String?
    var photo: String?
    var credits: [SeerrCredit]

    var age: Int? {
        guard let birthday else { return nil }
        return Calendar.current.dateComponents([.year], from: birthday, to: deathday ?? .now).year
    }

    static func day(_ text: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)
    }

    /// The Movie Database's departments, as headings.
    static func title(_ department: String) -> String {
        switch department {
        case "Acting": L("Acting")
        case "Appearances": L("Appearances")
        case "Directing": L("Directing")
        case "Writing": L("Writing")
        case "Production": L("Producing")
        case "Creator": L("Created")
        case "Sound": L("Music & Sound")
        case "Camera": L("Camera")
        case "Editing": L("Editing")
        default: department
        }
    }
}

/// One title someone worked on, in one department: the parts they played or the jobs they did on it.
struct SeerrCredit: Identifiable, Hashable, Sendable {
    let title: SeerrTitle
    let department: String
    var roles: [String]
    /// Shows: how many episodes they're in.
    var episodes: Int?
    var id: String { department + title.id }
}

/// Where a title stands in Seerr.
enum SeerrStatus: Int, Sendable, Comparable {
    case none = 1, pending = 2, processing = 3, partial = 4, available = 5, blocked = 6, deleted = 7
    static func < (a: SeerrStatus, b: SeerrStatus) -> Bool { a.rawValue < b.rawValue }

    var label: String? {
        switch self {
        case .none, .deleted: nil
        case .pending: L("Requested")
        case .processing: L("Coming")
        case .partial: L("Partly Here")
        case .available: L("In Your Library")
        case .blocked: L("Blocked")
        }
    }
    var symbol: String {
        switch self {
        case .none, .deleted: "plus"
        case .pending: "clock"
        case .processing: "arrow.down.circle"
        case .partial: "circle.lefthalf.filled"
        case .available: "checkmark"
        case .blocked: "nosign"
        }
    }
    var color: Color {
        switch self {
        case .none, .deleted: .secondary
        case .pending: .orange
        case .processing: .blue
        case .partial, .available: .green
        case .blocked: .red
        }
    }
    /// Something you can still ask for.
    var isOpen: Bool { self == .none || self == .deleted || self == .partial }
}

struct SeerrSeason: Identifiable, Hashable, Sendable {
    let number: Int
    var name: String
    var episodes: Int
    var status: SeerrStatus
    var id: Int { number }
}

struct SeerrDetails: Sendable {
    var title: SeerrTitle
    var seasons: [SeerrSeason] = []
    var genres: [String] = []
    var runtime: Int?
    var rating: Double?
    var tagline: String?
    /// The library item, when it's there already.
    var plexRatingKey: String?
}

/// One of your requests.
struct SeerrRequest: Identifiable, Sendable {
    enum State: Int, Sendable { case waiting = 1, approved = 2, declined = 3, failed = 4, completed = 5 }
    let id: Int
    var title: SeerrTitle
    var state: State
    var seasons: [Int]
    var at: Date?

    var label: String {
        switch state {
        case .waiting: L("Waiting for Approval")
        case .approved: title.status == .available ? L("Available") : L("Approved")
        case .declined: L("Declined")
        case .failed: L("Failed")
        case .completed: L("Available")
        }
    }
}

@MainActor @Observable
final class Seerr {
    static let shared = Seerr()

    enum Method: String, Codable, CaseIterable, Identifiable { case plex, jellyfin, key; var id: String { rawValue } }
    private struct Credential: Codable { var address: String; var method: Method; var secret: String; var user: String; var userID: Int? }

    private var credential: Credential? {
        didSet { Keychain.write(credential.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }, "seerr"); SettingsSync.shared.accountsChanged() }
    }
    /// How it's linked, for your other devices, and from one of them.
    var link: String? { credential.flatMap(Self.written) }
    /// Always the same for the same link: without an order, its parts came out in another one in every run of the app, and each device
    /// took the other's for a new link, again and again.
    nonisolated private static func written(_ credential: Credential) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(credential)).map { String(decoding: $0, as: UTF8.self) }
    }
    nonisolated static func tidied(_ link: String) -> String { (try? JSONDecoder().decode(Credential.self, from: Data(link.utf8))).flatMap(written) ?? link }
    nonisolated static func isTest(_ link: String) -> Bool { !AppInfo.isDemo && link.contains("\"secret\":\"demo\"") }
    func take(_ link: String) -> Bool {
        guard Self.tidied(link) != self.link, !Self.isTest(link), let new = try? JSONDecoder().decode(Credential.self, from: Data(link.utf8)) else { return false }
        credential = new; asked = [:]; revision += 1
        return true
    }
    var isLinked: Bool { credential != nil }
    var address: String? { credential?.address }
    var userName: String? { credential?.user }
    var method: Method? { credential?.method }
    /// What was asked for in this run, so cards show it at once without asking the server again.
    private(set) var asked: [String: SeerrStatus] = [:]
    @ObservationIgnored private var scenes: [Int: Bool] = [:]
    /// Past whatever is in front of Seerr, if something is. Not shared with your other devices: some passes only hold where they were given.
    @ObservationIgnored private var pass = Keychain.read("seerr-pass").flatMap { try? JSONDecoder().decode(SeerrPass.self, from: Data($0.utf8)) } {
        didSet { if pass != oldValue { Keychain.write(pass.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }, "seerr-pass") } }
    }
    /// The page in front of it wants you to sign in, first or again.
    private(set) var needsSignIn = false
    /// Test runs only: opens that page.
    var opensGate = false
    @ObservationIgnored private var renewing: (address: String, task: Task<GateBrowser.Way?, Never>)?
    @ObservationIgnored private var renewedAt = Date.distantPast
    /// Counts up when what's kept changed by your own doing: a renewal begun before that comes too late.
    @ObservationIgnored private var turn = 0
    /// Counts up when the link changes, so lists reload.
    private(set) var revision = 0
    /// Counts up when something was requested. Only what shows your own requests looks again: the rest keeps its place.
    private(set) var requested = 0

    private init() {
        if AppInfo.isDemo, let mock = ProcessInfo.processInfo.environment["VIEBVIEW_SEERR"] {
            credential = Credential(address: mock, method: .key, secret: "demo", user: "Alex", userID: 1)
            return
        }
        let kept = Keychain.read("seerr")
        // Left by a test run that wrote where it shouldn't have.
        if let kept, Self.isTest(kept) { Keychain.write(nil, "seerr"); return }
        credential = kept.flatMap { try? JSONDecoder().decode(Credential.self, from: Data($0.utf8)) }
    }

    enum Problem: LocalizedError {
        case address, answer(Int, String?), signIn, gate, token
        var errorDescription: String? {
            switch self {
            case .address: L("That doesn’t look like a Seerr address.")
            case .answer(let code, let message): message ?? L("Seerr answered with error \(code).")
            case .signIn: L("Seerr didn’t accept the sign-in.")
            case .gate: L("Sign in to the page in front of Seerr first, under Requests.")
            case .token: L("This service token doesn’t get through. It has to be allowed in the policy for Seerr’s address.")
            }
        }
    }

    // MARK: Linking

    /// Signs in and keeps the sign-in. `secret` is the API key, or the Jellyfin password with `name`.
    func link(address raw: String, method: Method, name: String = "", secret: String = "") async throws {
        let address = try await settled(Self.normalized(raw))
        var cookie: String?
        switch method {
        case .plex:
            guard let token = LibraryStore.shared.plexAccountToken else { throw Problem.signIn }
            cookie = try await Self.signIn(address, path: "/api/v1/auth/plex", body: ["authToken": token])
        case .jellyfin:
            cookie = try await Self.signIn(address, path: "/api/v1/auth/jellyfin", body: ["username": name, "password": secret])
        case .key: break
        }
        let kept = Credential(address: address, method: method, secret: cookie ?? secret, user: "", userID: nil)
        let me = try await Self.call(kept, "GET", "/api/v1/auth/me")
        let user = (me["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (me["plexUsername"] as? String) ?? (me["jellyfinUsername"] as? String) ?? (me["username"] as? String) ?? (me["email"] as? String) ?? "you"
        credential = Credential(address: address, method: method, secret: kept.secret, user: user, userID: me["id"] as? Int)
        asked = [:]; needsSignIn = false; revision += 1
    }

    func unlink(everywhere: Bool = false) {
        AccountSync.shared.letGo("requests", everywhere: everywhere)
        credential = nil; asked = [:]; needsSignIn = false; revision += 1
        turn += 1; renewedAt = .distantPast
        if pass != nil { pass = nil; GateBrowser.forget() }
    }

    // MARK: Whatever is in front of it

    /// Back from the browser. What's on screen asks again.
    func signedIn(_ way: GateBrowser.Way, from address: String) {
        turn += 1; renewedAt = .distantPast
        keep(way, from: address)
        needsSignIn = false
        if isLinked { revision += 1 }
    }
    private func keep(_ way: GateBrowser.Way, from old: String) {
        pass = way.pass
        // Seerr answers somewhere else now: the link goes along, on your other devices too.
        if let mine = credential, mine.address == old, way.address != old { credential?.address = way.address }
    }
    /// Cloudflare's way in for apps, without a browser. It never runs out.
    func useToken(id: String, secret: String, for address: String) async throws {
        guard let origin = SeerrPass.origin(URL(string: address)) else { throw Problem.address }
        let new = SeerrPass(origin: origin, tokenID: id.trimmingCharacters(in: .whitespacesAndNewlines), tokenSecret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
        guard await Self.answers(address, new) else { throw Problem.token }
        signedIn(.init(pass: new, address: address), from: address)
    }

    private func pass(for address: String) -> SeerrPass? {
        guard let pass, pass.origin == SeerrPass.origin(URL(string: address)) else { return nil }
        return pass
    }

    /// Before anything is sent there: is it Seerr that answers, or something in front of it? An address that only leads on to another
    /// becomes that other one, and a sign-in page that still knows you lets you through without being seen.
    private func settled(_ address: String) async throws -> String {
        guard let url = URL(string: address + "/api/v1/status") else { throw Problem.address }
        do { _ = try await Self.ask(URLRequest(url: url, timeoutInterval: 20), with: pass(for: address)) }
        catch Problem.gate {
            guard let way = await renewed(address, asked: true) else { throw Problem.gate }
            return way.address
        }
        return address
    }

    /// Whether it's Seerr itself that answers there, asked for something anyone may know.
    static func answers(_ address: String, _ pass: SeerrPass?) async -> Bool {
        guard let url = URL(string: address + "/api/v1/status") else { return false }
        guard let (data, http) = try? await ask(URLRequest(url: url, timeoutInterval: 12), with: pass), (200..<300).contains(http.statusCode) else { return false }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] != nil
    }
    nonisolated static func tidy(_ text: String) -> String { var text = text; while text.hasSuffix("/") { text.removeLast() }; return text }

    /// Sent on to anywhere but the same server, it stops: Seerr's key and your sign-in are nobody else's business.
    /// Only from plain to encrypted it goes along, and never with something to hand over, which would get lost on the way.
    private final class StaysHome: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            guard task.originalRequest?.httpMethod ?? "GET" == "GET", let from = SeerrPass.origin(task.originalRequest?.url), let to = SeerrPass.origin(request.url) else { return nil }
            let safer = from.hasPrefix("http://") && from.hasSuffix(":80") ? "https://" + from.dropFirst(7).dropLast(3) + ":443" : from
            return to == from || to == safer ? request : nil
        }
    }

    /// Asks with this pass. Seerr always answers in JSON: a way elsewhere, or a page, is something in front of it.
    private static func ask(_ request: URLRequest, with pass: SeerrPass?) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.httpShouldHandleCookies = false
        pass?.sign(&request)
        let (data, response) = try await session.data(for: request, delegate: StaysHome())
        guard let http = response as? HTTPURLResponse else { throw Problem.answer(0, nil) }
        let code = http.statusCode, speaksJSON = http.value(forHTTPHeaderField: "Content-Type")?.localizedCaseInsensitiveContains("json") == true
        let refused = [401, 403, 407].contains(code), led = [301, 302, 303, 307, 308].contains(code)
        if speaksJSON {
            // Seerr says why it refuses. Some gates answer an app in JSON too, but with nothing in it.
            if refused, let said = try? JSONSerialization.jsonObject(with: data) as? [String: Any], said["message"] == nil, said["error"] == nil { throw Problem.gate }
        } else if led || refused || (200..<300).contains(code) && !data.isEmpty || http.url?.path.hasPrefix("/cdn-cgi/") == true { throw Problem.gate }
        // A pass that's made longer while it's used comes along with the answer.
        if let pass, !pass.cookies.isEmpty, shared.pass?.origin == pass.origin, let url = http.url {
            let fresh = HTTPCookie.cookies(withResponseHeaderFields: (http.allHeaderFields as? [String: String]) ?? [:], for: url)
            for cookie in fresh where !cookie.value.isEmpty && (cookie.expiresDate ?? .distantFuture) > .now && pass.cookies[cookie.name] != nil { shared.pass?.cookies[cookie.name] = cookie.value }
        }
        return (data, http)
    }

    /// Asks, and once more after a pass that ran out was renewed out of sight.
    private static func send(_ request: URLRequest, to address: String) async throws -> (Data, HTTPURLResponse) {
        let used = shared.pass(for: address)
        do { return try await ask(request, with: used) }
        catch Problem.gate {
            // Renewed meanwhile, for another question: that one will do.
            if let now = shared.pass(for: address), now != used, let answer = try? await ask(request, with: now) { return answer }
            guard let way = await shared.renewed(address) else { throw Problem.gate }
            var request = request
            if let old = request.url?.absoluteString, old.hasPrefix(address) { request.url = URL(string: way.address + old.dropFirst(address.count)) }
            return try await ask(request, with: way.pass)
        }
    }

    /// Everything that's waiting for it shares the one try. Where it can't work, it isn't tried again for a while, unless you asked.
    private func renewed(_ address: String, asked: Bool = false) async -> GateBrowser.Way? {
        if let renewing, renewing.address == address { return await renewing.task.value }
        // Behind other apps a page doesn't load on iPhone: later, then.
        guard renewing == nil, Platform.isInFront || AppInfo.isDriven || !Platform.isTouch, let url = URL(string: address), asked || Date().timeIntervalSince(renewedAt) > 600 else { return nil }
        renewedAt = Date()
        let began = turn, task = Task { await GateBrowser.renew(url) }
        renewing = (address, task)
        let way = await task.value
        renewing = nil
        guard turn == began else { return nil }
        if let way { keep(way, from: address); renewedAt = .now.addingTimeInterval(-570) }
        else if !Platform.isInFront, Platform.isTouch { renewedAt = .distantPast }
        return way
    }

    static func normalized(_ raw: String) throws -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Problem.address }
        if !text.contains("://") { text = (text.contains(":") || text.first?.isNumber == true ? "http://" : "https://") + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard URL(string: text)?.host != nil else { throw Problem.address }
        return text
    }

    /// Sign-ins answer with a session cookie; that's what's kept.
    private static func signIn(_ address: String, path: String, body: [String: Any]) async throws -> String {
        guard let url = URL(string: address + path) else { throw Problem.address }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await send(request, to: address)
        guard (200..<300).contains(http.statusCode) else { throw Problem.answer(http.statusCode, message(data)) }
        let header = http.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        guard let range = header.range(of: #"connect\.sid=[^;]+"#, options: .regularExpression) else { throw Problem.signIn }
        return String(header[range])
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private static func message(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
    }

    @discardableResult
    private static func call(_ credential: Credential, _ method: String, _ path: String, _ query: [(String, String)] = [], body: [String: Any]? = nil) async throws -> [String: Any] {
        guard var parts = URLComponents(string: credential.address + path) else { throw Problem.address }
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        // Seerr wants spaces as %20 and is strict about "+".
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw Problem.address }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        // No word about wanting JSON: some gates then refuse in it, instead of showing their page.
        switch credential.method {
        case .key: request.setValue(credential.secret, forHTTPHeaderField: "X-Api-Key")
        case .plex, .jellyfin: request.setValue(credential.secret, forHTTPHeaderField: "Cookie")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, http) = try await send(request, to: credential.address)
        let code = http.statusCode
        if code == 401 || code == 403 { throw Problem.answer(code, message(data) ?? L("Seerr wants you to link it again.")) }
        guard (200..<300).contains(code) else { throw Problem.answer(code, message(data)) }
        if data.isEmpty { return [:] }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func call(_ method: String, _ path: String, _ query: [(String, String)] = [], body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let credential else { throw Problem.signIn }
        do {
            let answer = try await Self.call(credential, method, path, query, body: body)
            if needsSignIn { withAnimation(.smooth(duration: 0.3)) { needsSignIn = false } }
            return answer
        } catch Problem.gate {
            // Behind other apps nothing could be renewed. That's no reason to ask you.
            if !needsSignIn, Platform.isInFront || AppInfo.isDriven || !Platform.isTouch { withAnimation(.smooth(duration: 0.3)) { needsSignIn = true } }
            throw Problem.gate
        }
    }

    // MARK: Finding

    func search(_ text: String) async throws -> [SeerrTitle] {
        let answer = try await call("GET", "/api/v1/search", [("query", text), ("page", "1"), ("language", Self.language)])
        return titles(answer["results"])
    }

    enum Shelf: Int, CaseIterable, Identifiable {
        case trending, movies, tv, upcoming, upcomingTV
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .trending: L("Trending")
            case .movies: L("Popular Films")
            case .tv: L("Popular Shows")
            case .upcoming: L("Films Coming Soon")
            case .upcomingTV: L("Shows Coming Soon")
            }
        }
        var path: String {
            switch self {
            case .trending: "/api/v1/discover/trending"
            case .movies: "/api/v1/discover/movies"
            case .tv: "/api/v1/discover/tv"
            case .upcoming: "/api/v1/discover/movies/upcoming"
            case .upcomingTV: "/api/v1/discover/tv/upcoming"
            }
        }
    }

    func discover(_ shelf: Shelf) async throws -> [SeerrTitle] {
        titles(try await call("GET", shelf.path, [("page", "1"), ("language", Self.language)])["results"])
    }

    func details(_ title: SeerrTitle) async throws -> SeerrDetails {
        let answer = try await call("GET", "/api/v1/\(title.kind.rawValue)/\(title.tmdb)", [("language", Self.language)])
        guard var found = Self.title(answer, kind: title.kind) else { return SeerrDetails(title: title) }
        found.status = asked[found.id].map { max($0, found.status) } ?? found.status
        let info = answer["mediaInfo"] as? [String: Any]
        let had = Dictionary((info?["seasons"] as? [[String: Any]] ?? []).compactMap { s -> (Int, SeerrStatus)? in
            guard let n = s["seasonNumber"] as? Int else { return nil }
            return (n, SeerrStatus(rawValue: s["status"] as? Int ?? 1) ?? .none)
        }, uniquingKeysWith: max)
        // Seasons asked for but not here yet show as requested.
        var wanted: [Int: SeerrStatus] = [:]
        for request in info?["requests"] as? [[String: Any]] ?? [] where (request["status"] as? Int ?? 0) != 3 {
            for s in request["seasons"] as? [[String: Any]] ?? [] { if let n = s["seasonNumber"] as? Int { wanted[n] = .pending } }
        }
        let seasons = (answer["seasons"] as? [[String: Any]] ?? []).compactMap { s -> SeerrSeason? in
            guard let n = s["seasonNumber"] as? Int, n > 0 else { return nil }
            let status = max(had[n] ?? .none, wanted[n] ?? .none, asked["\(found.id)s\(n)"] ?? .none)
            return SeerrSeason(number: n, name: Item.seasonName(s["name"] as? String) ?? Item.season(n), episodes: s["episodeCount"] as? Int ?? 0, status: status)
        }
        return SeerrDetails(
            title: found, seasons: seasons,
            genres: (answer["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String },
            runtime: answer["runtime"] as? Int ?? (answer["episodeRunTime"] as? [Int])?.first,
            rating: answer["voteAverage"] as? Double, tagline: (answer["tagline"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            plexRatingKey: info?["ratingKey"] as? String ?? (info?["ratingKey"] as? Int).map(String.init))
    }

    /// The Movie Database notes which films go on in or after their credits. Asked once each.
    func hasSceneInCredits(_ title: SeerrTitle) async -> Bool {
        if let known = scenes[title.tmdb] { return known }
        guard title.kind == .movie, let answer = try? await call("GET", "/api/v1/movie/\(title.tmdb)", [("language", Self.language)]) else { return false }
        let has = (answer["keywords"] as? [[String: Any]] ?? []).contains { ["aftercreditsstinger", "duringcreditsstinger"].contains($0["name"] as? String ?? "") }
        scenes[title.tmdb] = has
        return has
    }

    /// Asks for it. Shows: the seasons given, or all of them. `oneOfMany`: whoever asks for several says itself when it's done.
    func request(_ title: SeerrTitle, seasons: [Int]? = nil, oneOfMany: Bool = false) async throws {
        var body: [String: Any] = ["mediaType": title.kind.rawValue, "mediaId": title.tmdb]
        if title.kind == .tv { body["seasons"] = seasons.map { $0 as Any } ?? "all" }
        let answer = try await call("POST", "/api/v1/request", body: body)
        // Some servers approve at once; the answer says.
        let approved = (answer["status"] as? Int) == 2
        let status: SeerrStatus = approved ? .processing : .pending
        withAnimation(.smooth(duration: 0.3)) {
            asked[title.id] = status
            for n in seasons ?? [] { asked["\(title.id)s\(n)"] = status }
        }
        if !oneOfMany { wasAsked() }
    }
    /// The pages with your requests look again, and you're asked once whether you want to hear when something comes.
    func wasAsked() {
        requested += 1
        if SeerrWatch.isOn, !AppInfo.isDemo { Screens.askForNotices(.requests) }
    }

    func requests() async throws -> [SeerrRequest] {
        var query = [("take", "30"), ("skip", "0"), ("sort", "added"), ("filter", "all")]
        if let id = credential?.userID { query.append(("requestedBy", "\(id)")) }
        let answer = try await call("GET", "/api/v1/request", query)
        let list = answer["results"] as? [[String: Any]] ?? []
        // Requests carry only the numbers: names and pictures come from each title.
        return await withTaskGroup(of: (Int, SeerrRequest?).self) { group in
            for (i, r) in list.enumerated() {
                group.addTask { @MainActor in
                    guard let id = r["id"] as? Int, let media = r["media"] as? [String: Any], let tmdb = media["tmdbId"] as? Int,
                          let kind = SeerrTitle.Kind(rawValue: media["mediaType"] as? String ?? (r["type"] as? String ?? "")) else { return (i, nil) }
                    let status = SeerrStatus(rawValue: media["status"] as? Int ?? 1) ?? .none
                    var title = SeerrTitle(kind: kind, tmdb: tmdb, title: kind == .movie ? L("Film") : L("Show"), status: status)
                    if let found = try? await self.details(title) { title = found.title; title.status = max(status, found.title.status) }
                    let at = (r["createdAt"] as? String).flatMap { ISO8601DateFormatter.withFractions.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
                    return (i, SeerrRequest(id: id, title: title, state: SeerrRequest.State(rawValue: r["status"] as? Int ?? 1) ?? .waiting,
                                            seasons: (r["seasons"] as? [[String: Any]] ?? []).compactMap { $0["seasonNumber"] as? Int }, at: at))
                }
            }
            var found: [(Int, SeerrRequest)] = []
            for await (i, request) in group { if let request { found.append((i, request)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// For a film or show in the library: its Seerr side, to ask for what's missing.
    func title(for item: Item) -> SeerrTitle? {
        guard let tmdb = item.tmdb, item.kind == .movie || item.kind == .show else { return nil }
        return SeerrTitle(kind: item.kind == .movie ? .movie : .tv, tmdb: tmdb, title: item.title, year: item.year, overview: item.summary, status: .partial)
    }

    // MARK: People

    /// Who someone is and everything they made, from The Movie Database by way of Seerr.
    /// Found by name; among people of the same name, the one who made what's in your library.
    func person(named name: String, making library: Set<String>) async throws -> SeerrPerson? {
        let found = try await call("GET", "/api/v1/search", [("query", name), ("page", "1"), ("language", Self.language)])
        let people = (found["results"] as? [[String: Any]] ?? []).filter { ($0["mediaType"] as? String) == "person" }
        func score(_ r: [String: Any]) -> Int {
            let known = (r["knownFor"] as? [[String: Any]] ?? []).compactMap { k -> String? in
                guard let kind = k["mediaType"] as? String, let id = k["id"] as? Int else { return nil }
                return kind + String(id)
            }
            let same = (r["name"] as? String)?.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            return known.filter(library.contains).count * 10 + (same ? 5 : 0)
        }
        guard let best = people.max(by: { score($0) < score($1) }), score(best) > 0, let id = best["id"] as? Int else { return nil }
        async let details = call("GET", "/api/v1/person/\(id)", [("language", Self.language)])
        async let worked = call("GET", "/api/v1/person/\(id)/combined_credits", [("language", Self.language)])
        let (d, c) = try await (details, worked)
        return SeerrPerson(
            tmdb: id, name: d["name"] as? String ?? name,
            biography: (d["biography"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
            birthday: (d["birthday"] as? String).flatMap(SeerrPerson.day), deathday: (d["deathday"] as? String).flatMap(SeerrPerson.day),
            place: (d["placeOfBirth"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            department: d["knownForDepartment"] as? String,
            photo: d["profilePath"] as? String,
            credits: credits(c))
    }

    private func credits(_ answer: [String: Any]) -> [SeerrCredit] {
        var all: [String: SeerrCredit] = [:], order: [String] = []
        func add(_ r: [String: Any], department: String, role: String?) {
            guard let kind = SeerrTitle.Kind(rawValue: r["mediaType"] as? String ?? ""), var title = Self.title(r, kind: kind) else { return }
            if let mine = asked[title.id] { title.status = max(title.status, mine) }
            let key = department + title.id
            let role = role.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            if var known = all[key] {
                if let role, !known.roles.contains(role) { known.roles.append(role) }
                known.episodes = max(known.episodes ?? 0, r["episodeCount"] as? Int ?? 0)
                all[key] = known
            } else {
                order.append(key)
                all[key] = SeerrCredit(title: title, department: department, roles: role.map { [$0] } ?? [], episodes: r["episodeCount"] as? Int)
            }
        }
        for r in answer["cast"] as? [[String: Any]] ?? [] {
            let character = r["character"] as? String
            // Playing themselves, on talk shows and in documentaries: not a part they played.
            let isSelf = character.map { $0.range(of: #"^(self|himself|herself|themselves|themself)\b"#, options: [.regularExpression, .caseInsensitive]) != nil } ?? false
            let genres = r["genreIds"] as? [Int] ?? []
            add(r, department: isSelf || genres.contains(10767) || genres.contains(10763) ? "Appearances" : "Acting", role: isSelf ? nil : character)
        }
        for r in answer["crew"] as? [[String: Any]] ?? [] { add(r, department: r["department"] as? String ?? "Crew", role: r["job"] as? String) }
        return order.compactMap { all[$0] }
    }

    // MARK: Reading answers

    private func titles(_ list: Any?) -> [SeerrTitle] {
        (list as? [[String: Any]] ?? []).compactMap { r in
            guard let kind = SeerrTitle.Kind(rawValue: r["mediaType"] as? String ?? ""), var title = Self.title(r, kind: kind) else { return nil }
            if let mine = asked[title.id] { title.status = max(title.status, mine) }
            return title
        }
    }

    private static func title(_ r: [String: Any], kind: SeerrTitle.Kind) -> SeerrTitle? {
        guard let tmdb = r["id"] as? Int, let name = (r["title"] as? String) ?? (r["name"] as? String) else { return nil }
        let date = (r["releaseDate"] as? String) ?? (r["firstAirDate"] as? String)
        let info = r["mediaInfo"] as? [String: Any]
        return SeerrTitle(kind: kind, tmdb: tmdb, title: name, year: date.flatMap { Int($0.prefix(4)) },
                          overview: (r["overview"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          poster: r["posterPath"] as? String, backdrop: r["backdropPath"] as? String,
                          status: SeerrStatus(rawValue: info?["status"] as? Int ?? 1) ?? .none)
    }

    private static var language: String { Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en" }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
