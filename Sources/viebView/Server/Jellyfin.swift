import Foundation

enum JellyfinAccount {
    static func headers(token: String?) -> [String: String] {
        var parts = ["Client=\"\(PlexIdentity.product)\"", "Device=\"\(Platform.clientName)\"", "DeviceId=\"\(PlexIdentity.clientID)\"", "Version=\"\(AppInfo.version)\""]
        if let token { parts.insert("Token=\"\(token)\"", at: 0) }
        return ["Accept": "application/json", "User-Agent": "viebView/\(AppInfo.version) (\(Platform.name))", "Authorization": "MediaBrowser " + parts.joined(separator: ", ")]
    }

    static func identify(_ address: String, timeout: TimeInterval) async -> (id: String, name: String)? {
        guard let data = try? await HTTP.data("GET", URL(string: address + "/System/Info/Public"), headers: ["Accept": "application/json"], timeout: timeout),
              let info = try? JSONDecoder().decode(PlexRecord.self, from: data), let id = info.string("Id") else { return nil }
        return (id, info.string("ServerName") ?? "Jellyfin")
    }

    /// People type "192.168.1.5" or "music.example.com"; the usual ports and encryption are tried in turn.
    static func find(_ typed: String) async throws -> (address: String, id: String, name: String) {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { throw Problem.notFound }
        var options = [text]
        if !text.contains("://") {
            let host = text.split(separator: "/").first.map(String.init) ?? text
            let hasPort = host.hasPrefix("[") ? host.contains("]:") : host.contains(":")
            options = ["https://" + text, "http://" + text]
            if !hasPort, !text.contains("/") { options.insert("http://\(text):8096", at: 1); options.append("https://\(text):8920") }
        }
        let tries = options.map { option in Task { await identify(option, timeout: 6) } }
        for (option, task) in zip(options, tries) { if let found = await task.value { return (option, found.id, found.name) } }
        throw Problem.notFound
    }

    enum Problem: LocalizedError {
        case notFound, wrongPassword, noQuickConnect
        var errorDescription: String? {
            switch self {
            case .notFound: L("There’s no Jellyfin server at this address.")
            case .wrongPassword: L("The name or password isn’t right.")
            case .noQuickConnect: L("Quick Connect is turned off on this server.")
            }
        }
    }

    private static func post(_ address: String, _ path: String, _ body: [String: String]) async throws -> PlexRecord {
        let data = try await HTTP.data("POST", URL(string: address + path), headers: headers(token: nil), body: JSONEncoder().encode(body))
        return try JSONDecoder().decode(PlexRecord.self, from: data)
    }

    private static func server(_ place: (address: String, id: String, name: String), _ answer: PlexRecord) throws -> MediaServer {
        guard let token = answer.string("AccessToken"), let user = answer.record("User")?.string("Id") else { throw PlexError.badResponse }
        return MediaServer(id: place.id, name: place.name, token: token,
                           connections: [.init(uri: place.address, address: "", port: 0, local: false, relay: false)], kind: .jellyfin, userID: user, userName: answer.record("User")?.string("Name"))
    }

    static func signIn(_ typed: String, name: String, password: String) async throws -> MediaServer {
        let place = try await find(typed)
        do { return try server(place, await post(place.address, "/Users/AuthenticateByName", ["Username": name, "Pw": password])) }
        catch PlexError.status(400...403) { throw Problem.wrongPassword }
    }

    /// Shows a code to approve in another Jellyfin app, instead of typing a password.
    static func quickConnect(_ typed: String, show: @MainActor (String) -> Void) async throws -> MediaServer {
        let place = try await find(typed)
        guard let start = try? await post(place.address, "/QuickConnect/Initiate", [:]), let secret = start.string("Secret"), let code = start.string("Code") else { throw Problem.noQuickConnect }
        await show(code)
        while true {
            try await Task.sleep(for: .seconds(2))
            let data = try await HTTP.data("GET", HTTP.url(place.address + "/QuickConnect/Connect", [("secret", secret)]), headers: headers(token: nil))
            if try JSONDecoder().decode(PlexRecord.self, from: data).bool("Authenticated") { break }
        }
        return try server(place, await post(place.address, "/Users/AuthenticateWithQuickConnect", ["Secret": secret]))
    }

    static func signOut(_ server: MediaServer) async {
        guard let address = server.connections.first?.uri else { return }
        _ = try? await HTTP.data("POST", URL(string: address + "/Sessions/Logout"), headers: headers(token: server.token), timeout: 8)
    }
}

struct JellyfinClient: VideoClient {
    let baseURL: String
    let token: String
    let serverID: String
    let userID: String

    var headers: [String: String] { JellyfinAccount.headers(token: token) }
    func conversionHeaders(session: String) -> [String: String] { headers }
    var kind: MediaServer.Kind { .jellyfin }

    private static let listFields = "Genres,DateCreated,SortName,Studios,ProductionLocations,OfficialRating,CriticRating,CommunityRating,ProductionYear,PremiereDate,RecursiveItemCount,ChildCount,Width,Height,MediaSourceCount,Overview"
    private static let fullFields = "MediaSources,MediaStreams,Chapters,People,Overview,Genres,Studios,Taglines,ProductionLocations,DateCreated,SortName,RecursiveItemCount,ChildCount,Trickplay,OriginalTitle,ProviderIds"

    private func data(_ path: String, _ query: [(String, String)], keep: Bool) async throws -> Data {
        try await AnswerCache.through("\(serverID)|\(userID)|\(path)|\(query)", keep: keep) {
            try await HTTP.data("GET", HTTP.url(baseURL + path, [("userId", userID)] + query), headers: headers)
        }
    }
    func get(_ path: String, _ query: [(String, String)] = [], keep: Bool = true) async throws -> PlexRecord {
        try JSONDecoder().decode(PlexRecord.self, from: await data(path, query, keep: keep))
    }
    private func items(_ path: String = "/Items", _ query: [(String, String)], keep: Bool = true) async throws -> [Item] {
        try await get(path, query, keep: keep).records("Items").compactMap(Self.item).map { $0.on(serverID) }
    }
    func send(_ method: String, _ path: String, _ query: [(String, String)] = [], body: [String: Any]? = nil) async throws {
        try await HTTP.data(method, HTTP.url(baseURL + path, query), headers: headers, body: body.map { try JSONSerialization.data(withJSONObject: $0) })
    }

    // Browsing

    func libraries() async throws -> [Library] {
        try await get("/UserViews").records("Items").compactMap { r in
            guard let id = r.string("Id") else { return nil }
            switch r.string("CollectionType") {
            case "movies": return Library(id: id, title: r.string("Name") ?? L("Movies"), kind: .movies)
            case "tvshows": return Library(id: id, title: r.string("Name") ?? L("Shows"), kind: .shows)
            default: return nil
            }
        }
    }

    func items(_ library: Library) async throws -> [Item] {
        async let extra = library.kind == .shows ? specials(library) : [:]
        var all: [Item] = []
        while true {
            let page = try await items("/Items", [("ParentId", library.id), ("IncludeItemTypes", library.kind == .shows ? "Series" : "Movie"), ("Recursive", "true"),
                                                   ("Fields", Self.listFields), ("SortBy", "SortName"), ("EnableImageTypes", "Primary,Backdrop,Logo"),
                                                   ("StartIndex", String(all.count)), ("Limit", "3000")], keep: all.isEmpty)
            all += page.map { var item = $0; item.library = library.id; item.isPartial = true; return item }
            guard page.count >= 3000 else { break }
        }
        let aside = await extra
        guard !aside.isEmpty else { return all }
        return all.map { var item = $0; if let one = aside[item.ratingKey] { item.setAside(one.0, seen: one.1) }; return item }
    }

    /// How many specials each show has, and how many of them are seen.
    private func specials(_ library: Library) async -> [String: (Int, Int)] {
        guard let found = try? await items("/Items", [("ParentId", library.id), ("IncludeItemTypes", "Episode"), ("Recursive", "true"), ("ParentIndexNumber", "0"), ("EnableImages", "false"), ("Limit", "20000")]) else { return [:] }
        return found.reduce(into: [:]) { all, item in
            guard item.parentIndex == 0, let show = item.grandparentRatingKey else { return }
            let one = all[show] ?? (0, 0)
            all[show] = (one.0 + 1, one.1 + (item.isWatched ? 1 : 0))
        }
    }

    func libraries(holding id: String) async throws -> Set<String> {
        let above = try JSONDecoder().decode([PlexRecord].self, from: try await data("/Items/\(id)/Ancestors", [], keep: true))
        return Set(above.compactMap { $0.string("Id") })
    }

    func state(_ library: Library) async throws -> String {
        let box = try await get("/Items", [("ParentId", library.id), ("IncludeItemTypes", library.kind == .shows ? "Episode" : "Movie"), ("Recursive", "true"),
                                           ("SortBy", "DateCreated"), ("SortOrder", "Descending"), ("Limit", "1"), ("EnableTotalRecordCount", "true")], keep: false)
        return "\(box.int("TotalRecordCount") ?? 0)-\(box.records("Items").first?.string("Id") ?? "")"
    }

    func item(_ id: String) async throws -> Item? {
        async let segments = try? get("/MediaSegments/\(id)", [], keep: true)
        guard var item = Self.item(try await get("/Items/\(id)", [("Fields", Self.fullFields)]))?.on(serverID) else { return nil }
        item.isPartial = false
        if let segments = await segments {
            item.markers = segments.records("Items").compactMap { s in
                let kind: Marker.Kind? = switch s.string("Type") { case "Intro": .intro; case "Outro": .credits; case "Recap": .recap; case "Preview": .preview; case "Commercial": .commercial; default: nil }
                guard let kind, let start = s.number("StartTicks"), let end = s.number("EndTicks") else { return nil }
                return Marker(kind: kind, start: start / 10_000_000, end: end / 10_000_000, isFinal: kind == .credits && item.seconds > 0 && end / 10_000_000 > item.seconds - 10)
            }
        }
        return item
    }

    func children(_ id: String) async throws -> [Item] {
        try await items("/Items", [("ParentId", id), ("Fields", "Overview,DateCreated,RecursiveItemCount,ChildCount,PremiereDate,MediaSources"), ("SortBy", "ParentIndexNumber,IndexNumber,SortName")])
    }
    func episodes(ofShow id: String) async throws -> [Item] { try await items("/Shows/\(id)/Episodes", [("Fields", "Overview,DateCreated,PremiereDate")]) }

    func continueWatching() async throws -> [Item] {
        let query = [("MediaTypes", "Video"), ("Limit", "40"), ("Fields", Self.listFields), ("EnableImageTypes", "Primary,Backdrop,Thumb")]
        if let found = try? await items("/UserItems/Resume", query, keep: false) { return found }
        return try await items("/Users/\(userID)/Items/Resume", query, keep: false)
    }
    func theme(of id: String) async -> URL? {
        guard let song = try? await get("/Items/\(id)/ThemeSongs", [("userId", userID), ("inheritFromParent", "false")], keep: true).records("Items").first?.string("Id") else { return nil }
        return URL(string: "\(baseURL)/Audio/\(song)/stream?static=true")
    }

    func history() async throws -> [Item] {
        // Jellyfin keeps when each was last played, not every time: a film seen twice is there once.
        try await items("/Users/\(userID)/Items", [("Recursive", "true"), ("IncludeItemTypes", "Movie,Episode"), ("Filters", "IsPlayed"), ("SortBy", "DatePlayed"),
                                                 ("SortOrder", "Descending"), ("Limit", "400"), ("Fields", Self.listFields)], keep: false)
            .filter { $0.lastViewedAt != nil }
    }
    func nextUp() async throws -> [Item] { try await items("/Shows/NextUp", [("Limit", "40"), ("Fields", Self.listFields), ("EnableResumable", "false")], keep: false) }

    func recentlyAdded(_ library: Library) async throws -> [Item] {
        let data = try await data("/Items/Latest", [("ParentId", library.id), ("Limit", "40"), ("Fields", Self.listFields), ("GroupItems", "true")], keep: false)
        return try JSONDecoder().decode([PlexRecord].self, from: data).compactMap(Self.item).map { $0.on(serverID) }
    }
    func similar(_ id: String) async throws -> [Item] { try await items("/Items/\(id)/Similar", [("Limit", "24"), ("Fields", Self.listFields)]) }
    func extras(_ item: Item) async throws -> [Item] {
        async let trailers = data("/Items/\(item.ratingKey)/LocalTrailers", [], keep: true)
        async let features = data("/Items/\(item.ratingKey)/SpecialFeatures", [], keep: true)
        var found: [Item] = []
        for (answer, usual) in [(try? await trailers, "Trailer"), (try? await features, "Extra")] {
            for r in answer.flatMap({ try? JSONDecoder().decode([PlexRecord].self, from: $0) }) ?? [] {
                guard var extra = Self.item(r)?.on(serverID), !found.contains(where: { $0.id == extra.id }) else { continue }
                extra.kind = .video
                extra.subtype = r.string("ExtraType") ?? usual
                found.append(extra)
            }
        }
        return found.filter { $0.subtype != "ThemeSong" && $0.subtype != "ThemeVideo" }
    }
    func collections(_ library: Library) async throws -> [Item] {
        guard library.kind == .movies else { return [] }
        return try await items("/Items", [("IncludeItemTypes", "BoxSet"), ("Recursive", "true"), ("Fields", "ChildCount,DateCreated,SortName,Overview"), ("SortBy", "SortName")])
    }
    func collectionItems(_ id: String) async throws -> [Item] { try await items("/Items", [("ParentId", id), ("Fields", Self.listFields), ("SortBy", "ProductionYear,SortName")]) }
    func search(_ text: String) async throws -> [Item] {
        try await items("/Items", [("searchTerm", text), ("IncludeItemTypes", "Movie,Series,Episode,BoxSet"), ("Recursive", "true"), ("Limit", "40"), ("Fields", Self.listFields)], keep: false)
    }
    func appearances(_ person: Person) async throws -> [Item] {
        guard person.job.kind == nil else { return [] }
        return try await items("/Items", [("PersonIds", person.id), ("IncludeItemTypes", "Episode"), ("Recursive", "true"), ("Fields", Self.listFields), ("SortBy", "ParentIndexNumber,IndexNumber")])
    }
    func filmography(_ person: Person) async throws -> [Item] {
        guard !person.isNameOnly else { return [] }
        return try await items("/Items", [("PersonIds", person.job.number), ("IncludeItemTypes", "Movie,Series"), ("Recursive", "true"), ("Fields", Self.listFields), ("SortBy", "ProductionYear"), ("SortOrder", "Descending")])
    }

    // Changes

    func setWatched(_ item: Item, _ watched: Bool) async throws {
        try await send(watched ? "POST" : "DELETE", "/Users/\(userID)/PlayedItems/\(item.ratingKey)")
    }
    func refresh(_ id: String) async throws { try await send("POST", "/Items/\(id)/Refresh", [("MetadataRefreshMode", "FullRefresh"), ("ImageRefreshMode", "Default")]) }
    func analyze(_ id: String) async throws { try await send("POST", "/Items/\(id)/Refresh", [("MetadataRefreshMode", "Default")]) }
    func webURL(_ item: Item) -> URL? { URL(string: "\(baseURL)/web/#/details?id=\(item.ratingKey)&serverId=\(serverID)") }

    func favor(_ id: String, _ on: Bool) async throws { try await send(on ? "POST" : "DELETE", "/Users/\(userID)/FavoriteItems/\(id)") }

    /// Each user has a rating of their own, 0 to 10, beside the heart. Its own apps don't show it.
    func rate(_ item: Item, stars: Double) async throws {
        let id = item.ratingKey
        if stars > 0 { try await send("POST", "/UserItems/\(id)/UserData", [("userId", userID)], body: ["Rating": stars * 2]) }
        else { try await send("DELETE", "/Users/\(userID)/Items/\(id)/Rating") }
        if item.kind == .season || item.kind == .episode { await Self.note(id, server: serverID, stars > 0) }
    }
    // The server can't be asked for what has a rating, only for what has a good one: the rest is remembered here.
    @MainActor private static func note(_ id: String, server: String, _ on: Bool) {
        var ids = noted(server).filter { $0 != id }
        if on { ids.append(id) }
        UserDefaults.standard.set(Array(ids.suffix(300)), forKey: "ratedOn." + server)
    }
    private static func noted(_ server: String) -> [String] { UserDefaults.standard.stringArray(forKey: "ratedOn." + server) ?? [] }
    func rated() async throws -> [Item] {
        let fields = [("IncludeItemTypes", "Season,Episode"), ("Recursive", "true"), ("Fields", Self.listFields)]
        async let liked = items("/Items", fields + [("Filters", "Likes"), ("Limit", "1000")])
        // Not all at once: that many make an address longer than servers take.
        let ids = Self.noted(serverID)
        var mine: [Item] = []
        for start in stride(from: 0, to: ids.count, by: 80) { mine += try await items("/Items", fields + [("Ids", ids[start..<min(start + 80, ids.count)].joined(separator: ","))]) }
        var seen = Set<String>()
        return try await (mine + liked).filter { ($0.userRating ?? 0) > 0 && seen.insert($0.id).inserted }
    }

    /// Jellyfin wants to hear about the start and the end of every video.
    private actor Reporter {
        static let shared = Reporter()
        private var playing: String?
        func report(_ r: PlaybackReport, _ send: (String, [String: Any]) async -> Void) async {
            var body: [String: Any] = ["ItemId": r.item.ratingKey, "PositionTicks": Int64(max(0, r.position) * 10_000_000), "PlaySessionId": r.session,
                                       "PlayMethod": r.converting ? "Transcode" : "DirectPlay", "CanSeek": true, "IsPaused": r.state == .paused]
            if let media = r.media { body["MediaSourceId"] = media.id }
            if let audio = r.audio { body["AudioStreamIndex"] = Int(audio.id) ?? 0 }
            body["SubtitleStreamIndex"] = r.subtitle.flatMap { Int($0.id) } ?? -1
            let key = r.item.ratingKey + r.session
            if r.state == .stopped {
                if playing == key { playing = nil; await send("/Sessions/Playing/Stopped", body) }
            } else if playing != key {
                playing = key
                await send("/Sessions/Playing", body)
            } else {
                await send("/Sessions/Playing/Progress", body)
            }
        }
    }
    func report(_ report: PlaybackReport) async {
        await Reporter.shared.report(report) { path, body in try? await send("POST", path, body: body) }
    }

    // Media

    func imageURL(_ path: String, width: Int, height: Int) -> URL? {
        HTTP.url(baseURL + path, [("fillWidth", "\(width)"), ("fillHeight", "\(height)"), ("quality", "90")])
    }
    func fileURL(_ item: Item, media: Media, part: Part) -> URL? {
        HTTP.url(baseURL + "/Videos/\(item.ratingKey)/stream", [("static", "true"), ("MediaSourceId", media.id)])
    }
    /// Told where to start (`StartTimeTicks`), the server turns every piece away: the list has all of the film, and the one wanted is asked for.
    var listsWholeFilm: Bool { true }
    func conversion(_ r: ConversionRequest) -> URL? {
        var query = [
            ("MediaSourceId", r.media.id), ("DeviceId", PlexIdentity.clientID), ("PlaySessionId", r.session), ("api_key", token),
            ("VideoCodec", r.copyVideo ? "hevc,h264" : r.hevc ? "hevc,h264" : "h264"), ("AudioCodec", r.hevc ? "aac" : "aac,ac3,eac3"), ("TranscodingMaxAudioChannels", "6"), ("SegmentContainer", r.hevc ? "mp4" : "ts"), ("MinSegments", "1"), ("BreakOnNonKeyFrames", "false"),
            ("VideoBitrate", "\((r.copyVideo ? 400_000 : r.bitrate) * 1000)"), ("AudioBitrate", "\((r.copyVideo ? 1536 : r.audioKbps) * 1000)"),
            ("MaxWidth", "\(r.copyVideo ? 7680 : r.width)"), ("MaxHeight", "\(r.copyVideo ? 4320 : r.height)"),
            ("AllowVideoStreamCopy", r.copyVideo ? "true" : "false"), ("AllowAudioStreamCopy", r.copyVideo ? "true" : "false"),
            ("h264-profile", "high,main"), ("h264-level", "51"),
        ]
        if let audio = r.audio { query.append(("AudioStreamIndex", audio.id)) }
        if let burn = r.burn { query += [("SubtitleStreamIndex", burn.id), ("SubtitleMethod", "Encode")] } else { query.append(("SubtitleStreamIndex", "-1")) }
        return HTTP.url(baseURL + "/Videos/\(r.item.ratingKey)/master.m3u8", query)
    }
    /// Its playlist says what it's going to make, before it makes any of it.
    func makesHEVC(_ r: ConversionRequest) async -> Bool {
        var r = r; r.hevc = true
        guard let url = conversion(r), let data = try? await HTTP.data("GET", url, headers: conversionHeaders(session: r.session), timeout: 15) else { return false }
        let list = String(decoding: data, as: UTF8.self)
        return list.contains("hvc1") || list.contains("hev1")
    }
    func stopConversion(_ session: String) async {
        _ = try? await HTTP.data("DELETE", HTTP.url(baseURL + "/Videos/ActiveEncodings", [("DeviceId", PlexIdentity.clientID), ("PlaySessionId", session)]), headers: headers, timeout: 8)
    }
    func select(part: Part, audio: Stream?, subtitle: Stream?) async {}

    func findSubtitles(_ item: Item, language: String) async throws -> [SubtitleOffer] {
        let data = try await HTTP.data("GET", HTTP.url(baseURL + "/Items/\(item.ratingKey)/RemoteSearch/Subtitles/\(Languages.code(language) ?? language)", []), headers: headers)
        let found = (try? JSONDecoder().decode([PlexRecord].self, from: data)) ?? []
        return found.compactMap { r in
            guard let id = r.string("Id") else { return nil }
            let rating = r.number("CommunityRating")
            return SubtitleOffer(id: id, title: r.string("Name") ?? "Subtitles", provider: r.string("ProviderName"),
                                 language: r.string("ThreeLetterISOLanguageName"), score: rating.map { min(100, $0 * 10) }, downloads: r.int("DownloadCount"),
                                 hearingImpaired: r.bool("HearingImpaired"), forced: r.bool("Forced"), format: r.string("Format"),
                                 exact: r.bool("IsHashMatch"), machine: r.bool("MachineTranslated") || r.bool("AiTranslated"))
        }
        .sorted { ($0.exact ? 1 : 0, $0.machine ? 0 : 1, $0.downloads ?? 0) > ($1.exact ? 1 : 0, $1.machine ? 0 : 1, $1.downloads ?? 0) }
    }

    func fetchSubtitle(_ item: Item, _ offer: SubtitleOffer) async throws {
        try await send("POST", "/Items/\(item.ratingKey)/RemoteSearch/Subtitles/\(offer.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? offer.id)")
    }
    func subtitleURL(_ item: Item, media: Media, stream: Stream) -> URL? {
        let format = switch stream.codec?.lowercased() { case "ass", "ssa": "ass"; case "webvtt", "vtt": "vtt"; default: "srt" }
        return URL(string: baseURL + "/Videos/\(item.ratingKey)/\(media.id)/Subtitles/\(stream.id)/0/Stream.\(format)")
    }
    func pictureSubtitles(_ item: Item, media: Media, stream: Stream) -> (pictures: [URL], index: [URL]) {
        func at(_ endings: [String]) -> [URL] { endings.compactMap { URL(string: baseURL + "/Videos/\(item.ratingKey)/\(media.id)/Subtitles/\(stream.id)/0/Stream.\($0)") } }
        return stream.isDisc ? (at(["sub", "dvdsub"]), at(["idx"])) : (at(["pgssub", "sup"]), [])
    }
    func previews(_ item: Item, media: Media, part: Part) async -> PreviewSource? {
        guard let tiles = part.tiles, tiles.count > 0 else { return nil }
        let perSheet = tiles.columns * tiles.rows
        let sheets = (tiles.count + perSheet - 1) / perSheet
        let urls = (0..<sheets).compactMap { HTTP.url(baseURL + "/Videos/\(item.ratingKey)/Trickplay/\(tiles.width)/\($0).jpg", [("MediaSourceId", media.id)]) }
        return .tiles(urls: urls, interval: tiles.interval, columns: tiles.columns, rows: tiles.rows, width: tiles.width, height: tiles.height)
    }

    // Reading Jellyfin's JSON

    private static let dates: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
    private static func seconds(_ text: String?) -> Int? {
        // "2024-03-01T12:00:00.1234567Z": more digits than the parser takes.
        text.flatMap { dates.date(from: String($0.prefix(19)) + "Z") }.map { Int($0.timeIntervalSince1970) }
    }

    static func item(_ r: PlexRecord) -> Item? {
        guard let id = r.string("Id"), let title = r.string("Name") else { return nil }
        let kind: Item.Kind = switch r.string("Type") {
        case "Movie": .movie
        case "Series": .show
        case "Season": .season
        case "Episode": .episode
        case "BoxSet": .collection
        case "Playlist": .playlist
        case "Video", "MusicVideo", "Trailer": .video
        default: .other
        }
        guard kind != .other else { return nil }
        func image(_ owner: String?, _ type: String, _ tag: String?) -> String? {
            guard let owner, let tag else { return nil }
            return "/Items/\(owner)/Images/\(type)?tag=\(tag)"
        }
        let tags = r.record("ImageTags")
        let thumb = image(id, "Primary", tags?.string("Primary"))
        var art = r.strings("BackdropImageTags").first.flatMap { image(id, "Backdrop/0", $0) }
        if art == nil { art = image(r.string("ParentBackdropItemId"), "Backdrop/0", r.strings("ParentBackdropImageTags").first) }
        let showThumb = image(r.string("SeriesId"), "Primary", r.string("SeriesPrimaryImageTag"))
        let logo = image(id, "Logo", tags?.string("Logo")) ?? image(r.string("ParentLogoItemId"), "Logo", r.string("ParentLogoImageTag"))
        let user = r.record("UserData")
        let duration = r.number("RunTimeTicks").map { $0 / 10_000 }
        let leaves = r.int("RecursiveItemCount") ?? (kind == .season ? r.int("ChildCount") : nil)
        let unplayed = user?.int("UnplayedItemCount")
        let people = r.records("People")
        func names(_ type: String) -> [String] { people.filter { $0.string("Type") == type }.compactMap { $0.string("Name") } }
        let critic = r.number("CriticRating")
        let episode = kind == .episode, season = kind == .season
        var item = Item(
            kind: kind, ratingKey: id, key: id, title: season ? Item.seasonName(title) ?? title : title, titleSort: r.string("SortName"), originalTitle: r.string("OriginalTitle").flatMap { $0 == title ? nil : $0 },
            parentTitle: episode ? Item.seasonName(r.string("SeasonName")) : season ? r.string("SeriesName") : nil,
            parentRatingKey: episode ? r.string("SeasonId") : season ? r.string("SeriesId") : nil,
            grandparentTitle: episode ? r.string("SeriesName") : nil, grandparentRatingKey: episode ? r.string("SeriesId") : nil,
            thumb: thumb, art: art, showThumb: episode || season ? showThumb : nil, showArt: nil, logo: logo,
            index: r.int("IndexNumber"), parentIndex: r.int("ParentIndexNumber"), duration: duration,
            year: r.int("ProductionYear"), released: r.string("PremiereDate").map { String($0.prefix(10)) },
            addedAt: seconds(r.string("DateCreated")), updatedAt: nil, lastViewedAt: seconds(user?.string("LastPlayedDate")),
            viewOffset: user?.number("PlaybackPositionTicks").flatMap { $0 > 0 ? $0 / 10_000 : nil },
            viewCount: user.map { $0.bool("Played") ? max(1, $0.int("PlayCount") ?? 1) : 0 },
            leafCount: leaves, viewedLeafCount: leaves.map { max(0, $0 - (unplayed ?? $0)) }, childCount: kind == .show ? r.int("ChildCount") : nil,
            contentRating: r.string("OfficialRating"), studio: r.records("Studios").first?.string("Name"),
            rating: critic.map { $0 / 10 }, audienceRating: r.number("CommunityRating"),
            ratingImage: critic.map { $0 >= 60 ? "rottentomatoes://image.rating.ripe" : "rottentomatoes://image.rating.rotten" },
            audienceRatingImage: r.number("CommunityRating") != nil ? "themoviedb://image.rating" : nil,
            userRating: user?.number("Rating").flatMap { $0 > 0 ? $0 : nil },
            summary: r.string("Overview"), tagline: r.strings("Taglines").first,
            genres: r.strings("Genres"), directors: names("Director"), writers: names("Writer"), countries: r.strings("ProductionLocations"),
            cast: people.filter { $0.string("Type") == "Actor" || $0.string("Type") == "GuestStar" }.compactMap { p in
                guard let pid = p.string("Id"), let name = p.string("Name") else { return nil }
                return Person(id: pid, name: name, role: p.string("Role"), thumb: image(pid, "Primary", p.string("PrimaryImageTag")))
            })
        let crew = people.compactMap { p -> Person? in
            guard let kind = ["Director": "director", "Writer": "writer"][p.string("Type") ?? ""], let pid = p.string("Id"), let name = p.string("Name") else { return nil }
            return Person(id: kind + ":" + pid, name: name, thumb: image(pid, "Primary", p.string("PrimaryImageTag")))
        }
        item.crew = crew.isEmpty ? nil : crew
        item.isFavorite = user?.bool("IsFavorite")
        item.tmdb = r.record("ProviderIds")?.string("Tmdb").flatMap { Int($0) }
        let trickplay = r.record("Trickplay")
        item.media = r.records("MediaSources").compactMap { m in media(m, item: id, duration: duration, trickplay: trickplay) }
        if item.media.isEmpty, kind == .movie || kind == .episode, let w = r.int("Width"), let h = r.int("Height") {
            // Lists don't carry the files; the size is enough for the badges.
            item.media = [Media(id: id, duration: duration, width: w, height: h)]
        }
        let chapters = r.records("Chapters")
        item.chapters = chapters.enumerated().compactMap { i, c in
            guard let start = c.number("StartPositionTicks") else { return nil }
            let end = i + 1 < chapters.count ? chapters[i + 1].number("StartPositionTicks") ?? 0 : (r.number("RunTimeTicks") ?? 0)
            return Chapter(title: c.string("Name") ?? L("Chapter \(i + 1)"), start: start / 10_000_000, end: end / 10_000_000,
                           thumb: c.string("ImageTag").map { "/Items/\(id)/Images/Chapter/\(i)?tag=\($0)" })
        }
        return item
    }

    private static func media(_ m: PlexRecord, item: String, duration: Double?, trickplay: PlexRecord?) -> Media? {
        guard let id = m.string("Id") else { return nil }
        let streams = m.records("MediaStreams").compactMap { s -> Stream? in
            let kind: Stream.Kind? = switch s.string("Type") { case "Video": .video; case "Audio": .audio; case "Subtitle": .subtitle; default: nil }
            guard let kind, let index = s.int("Index") else { return nil }
            let external = s.bool("IsExternal")
            var hdr: String?
            switch s.string("VideoRangeType") ?? "" {
            case let t where t.hasPrefix("DOVI"): hdr = "Dolby Vision"
            case "HDR10", "HDR10Plus": hdr = "HDR10"
            case "HLG": hdr = "HLG"
            default: if s.string("VideoRange") == "HDR" { hdr = "HDR10" }
            }
            return Stream(id: String(index), kind: kind, index: external ? nil : index, codec: s.string("Codec"), language: s.string("Language"), title: s.string("Title"),
                          displayTitle: s.string("DisplayTitle"), isDefault: s.bool("IsDefault"), isForced: s.bool("IsForced"), isHearingImpaired: s.bool("IsHearingImpaired"),
                          isSelected: false, channels: s.int("Channels"), bitrate: s.int("BitRate").map { $0 / 1000 }, width: s.int("Width"), height: s.int("Height"),
                          key: external ? "external" : nil, dovi: hdr == "Dolby Vision" ? s.int("DvProfile") : nil, hdr: hdr,
                          facts: PlexClient.facts(s, ["Profile": "Profile", "Level": "Level", "BitDepth": "Bit Depth", "PixelFormat": "Pixel Format", "ColorPrimaries": "Primaries",
                                                      "ColorTransfer": "Transfer", "ColorSpace": "Matrix", "VideoRangeType": "Range", "RealFrameRate": "Frame Rate",
                                                      "RefFrames": "Reference Frames", "SampleRate": "Sample Rate", "ChannelLayout": "Layout", "DisplayTitle": "Described As",
                                                      "IsInterlaced": "Interlaced"]))
        }
        let video = streams.first { $0.kind == .video }
        let audio = streams.first { $0.kind == .audio && $0.isDefault } ?? streams.first { $0.kind == .audio }
        var tiles: Part.Tiles?
        if let sizes = trickplay?.record(id) ?? trickplay?.record(id.replacingOccurrences(of: "-", with: "")) {
            for width in ["320", "480", "240", "640"] {
                if let t = sizes.record(width), let w = t.int("Width"), let h = t.int("Height") {
                    tiles = Part.Tiles(width: w, height: h, columns: t.int("TileWidth") ?? 10, rows: t.int("TileHeight") ?? 10, count: t.int("ThumbnailCount") ?? 0, interval: (t.number("Interval") ?? 10000) / 1000)
                    break
                }
            }
        }
        let container = m.string("Container")?.components(separatedBy: ",").first
        let part = Part(id: id, key: id, size: m.number("Size").map { Int64($0) }, container: container, duration: duration, file: m.string("Path"), streams: streams, tiles: tiles)
        return Media(id: id, duration: m.number("RunTimeTicks").map { $0 / 10_000 } ?? duration, bitrate: m.int("Bitrate").map { $0 / 1000 },
                     width: video?.width, height: video?.height, container: container, videoCodec: video?.codec, audioCodec: audio?.codec, audioChannels: audio?.channels,
                     videoResolution: nil, frameRate: nil, hdr: video?.hdr, title: m.string("Name"), parts: [part])
    }
}

// MARK: - Watchlist

/// Jellyfin has no watchlist of its own, and its favourites already stand for ratings here: a playlist of yours called Watchlist
/// does it instead, so it's there in Jellyfin's own apps too.
extension JellyfinClient {
    static let watchlistName = "Watchlist"

    private func watchlistPlaylist() async throws -> String? {
        let found = try await get("/Users/\(userID)/Items", [("IncludeItemTypes", "Playlist"), ("Recursive", "true"), ("SearchTerm", Self.watchlistName)], keep: false)
        return found.records("Items").first { $0.string("Name") == Self.watchlistName }?.string("Id")
    }

    /// What's on it, each with the entry that takes it off again.
    func watchlist() async throws -> [(item: Item, entry: String)] {
        guard let list = try await watchlistPlaylist() else { return [] }
        let box = try await get("/Playlists/\(list)/Items", [("Fields", Self.listFields), ("EnableImageTypes", "Primary,Backdrop")], keep: false)
        return box.records("Items").compactMap { r in
            guard let item = Self.item(r), let entry = r.string("PlaylistItemId") else { return nil }
            return (item.on(serverID), entry)
        }
    }

    func addToWatchlist(_ id: String) async throws {
        if let list = try await watchlistPlaylist() {
            try await send("POST", "/Playlists/\(list)/Items", [("ids", id), ("userId", userID)])
        } else {
            try await send("POST", "/Playlists", body: ["Name": Self.watchlistName, "Ids": [id], "UserId": userID, "MediaType": "Video", "IsPublic": false])
        }
    }

    func removeFromWatchlist(entry: String) async throws {
        guard let list = try await watchlistPlaylist() else { return }
        try await send("DELETE", "/Playlists/\(list)/Items", [("entryIds", entry)])
    }
}
