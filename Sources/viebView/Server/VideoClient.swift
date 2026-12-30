import Foundation

/// What the app needs from a media server. Everything outside this folder only knows this.
protocol VideoClient: Sendable {
    var baseURL: String { get }
    var token: String { get }
    var serverID: String { get }
    /// Sent with every request, including those for video and images.
    var headers: [String: String] { get }
    /// For a conversion's playlist and pieces.
    func conversionHeaders(session: String) -> [String: String]
    var kind: MediaServer.Kind { get }

    func libraries() async throws -> [Library]
    /// A show's title music, if the server has it.
    func theme(of id: String) async -> URL?
    /// Every film or show of a library: enough for grids, sorting and filters.
    func items(_ library: Library) async throws -> [Item]
    /// Changes whenever something is added or removed. Much cheaper to ask for than the lists.
    func state(_ library: Library) async throws -> String
    /// The ids of the libraries it's in, for servers whose items don't say so.
    func libraries(holding id: String) async throws -> Set<String>
    /// Everything about one item: versions, streams, markers, chapters, cast.
    func item(_ id: String) async throws -> Item?
    /// Seasons of a show, episodes of a season.
    func children(_ id: String) async throws -> [Item]
    /// Every episode of a show, in order.
    func episodes(ofShow id: String) async throws -> [Item]
    /// Begun and not finished, newest first.
    func continueWatching() async throws -> [Item]
    /// The next episode of shows you're following.
    func nextUp() async throws -> [Item]
    /// What you watched, newest first, each with when in `lastViewedAt`. A film seen twice is there twice.
    func history() async throws -> [Item]
    func recentlyAdded(_ library: Library) async throws -> [Item]
    func similar(_ id: String) async throws -> [Item]
    /// Trailers, deleted scenes, interviews and so on, as items to play.
    func extras(_ item: Item) async throws -> [Item]
    func collections(_ library: Library) async throws -> [Item]
    func collectionItems(_ id: String) async throws -> [Item]
    func search(_ text: String) async throws -> [Item]
    /// Films and shows someone appears in.
    func filmography(_ person: Person) async throws -> [Item]
    /// Episodes with them in it, of shows they're not a regular in too.
    func appearances(_ person: Person) async throws -> [Item]

    func setWatched(_ item: Item, _ watched: Bool) async throws
    func rate(_ item: Item, stars: Double) async throws
    /// Seasons and episodes you gave stars. Films and shows have theirs in the lists already.
    func rated() async throws -> [Item]
    /// Jellyfin's heart.
    func favor(_ id: String, _ on: Bool) async throws
    /// Looks for new information about it on the internet.
    func refresh(_ id: String) async throws
    /// Reads the file again: length, streams, loudness.
    func analyze(_ id: String) async throws
    /// The same item in the server's own web app, for what only it can do (matching, editing).
    func webURL(_ item: Item) -> URL?
    /// Tells the server where you are (resume points, Now Playing, watched once near the end).
    func report(_ report: PlaybackReport) async

    func imageURL(_ path: String, width: Int, height: Int) -> URL?
    /// The same as it lies there, if the server has trouble making it smaller.
    func originalImageURL(_ path: String) -> URL?
    /// The file itself, for direct play.
    func fileURL(_ item: Item, media: Media, part: Part) -> URL?
    /// The server converts as it sends: HLS at the given rate, starting at `offset` seconds.
    func conversion(_ request: ConversionRequest) -> URL?
    /// The conversion's list has the whole film from its first second, wherever it's begun: the first piece is picked by its time.
    /// Otherwise it begins at `offset`.
    var listsWholeFilm: Bool { get }
    /// It can make smaller versions as it sends. Otherwise there's only the file.
    var converts: Bool { get }
    /// Whether it would make this one in HEVC, which looks the same at a good deal less.
    func makesHEVC(_ request: ConversionRequest) async -> Bool
    /// Ends a conversion the server is still making.
    func stopConversion(_ session: String) async
    /// Plex remembers the tracks chosen per file.
    func select(part: Part, audio: Stream?, subtitle: Stream?) async
    /// A subtitle file beside the video.
    func subtitleURL(_ item: Item, media: Media, stream: Stream) -> URL?
    /// The same for subtitles that are pictures: where it may be, best first, and where the index that goes with a disc's may be.
    func pictureSubtitles(_ item: Item, media: Media, stream: Stream) -> (pictures: [URL], index: [URL])
    /// Scrub pictures, if the server made them.
    func previews(_ item: Item, media: Media, part: Part) async -> PreviewSource?
    /// Subtitles the server can fetch from its providers (OpenSubtitles and the like), best first.
    func findSubtitles(_ item: Item, language: String) async throws -> [SubtitleOffer]
    /// Has the server fetch one and put it beside the file; it then turns up among the item's streams.
    func fetchSubtitle(_ item: Item, _ offer: SubtitleOffer) async throws
    /// A text of this account's, kept by the server for the app's other devices.
    func notes() async throws -> String?
    func keepNotes(_ text: String) async throws
}

extension VideoClient {
    var converts: Bool { true }
    var listsWholeFilm: Bool { false }
    func originalImageURL(_ path: String) -> URL? { nil }
    func pictureSubtitles(_ item: Item, media: Media, stream: Stream) -> (pictures: [URL], index: [URL]) {
        guard let url = subtitleURL(item, media: media, stream: stream) else { return ([], []) }
        // Plex keeps the two files of a disc's under one address.
        return stream.isDisc ? ([url.appendingPathExtension("sub"), url], [url.appendingPathExtension("idx"), url]) : ([url], [])
    }
    func rated() async throws -> [Item] { [] }
    func libraries(holding id: String) async throws -> Set<String> { [] }
    func favor(_ id: String, _ on: Bool) async throws {}
    func theme(of id: String) async -> URL? { nil }
    func makesHEVC(_ request: ConversionRequest) async -> Bool { false }
    func notes() async throws -> String? { throw SettingsSync.Trouble.notHere }
    func keepNotes(_ text: String) async throws { throw SettingsSync.Trouble.notHere }
}

/// A subtitle file a provider has for something, not yet on the server.
struct SubtitleOffer: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var provider: String?
    var language: String?
    /// 0 to 100, as sure as the provider is that it fits this very file.
    var score: Double?
    var downloads: Int?
    var hearingImpaired = false
    var forced = false
    var format: String?
    /// Made for this very file (its hash matched).
    var exact = false
    var machine = false
    /// What the server needs back to fetch it.
    var fields: [String: String] = [:]
}

struct ConversionRequest: Sendable {
    var item: Item
    var media: Media
    var part: Part
    var session: String
    var offset: Double
    /// kbit/s
    var bitrate: Int
    /// Width × height it may have at most.
    var width: Int
    var height: Int
    var audio: Stream?
    /// Subtitles drawn into the picture (for those the app can't show itself). Nil: none.
    var burn: Stream?
    /// The video track can be copied as it is; only the audio or the container change.
    var copyVideo = false
    /// HEVC, in pieces of MP4: for downloads, which are packed anew here anyway.
    var hevc = false
    /// kbit/s for the sound: on a poor connection every bit counts, and speech stays clear at 96.
    var audioKbps: Int { Rung.audioKbps(for: bitrate) }
}

struct PlaybackReport: Sendable {
    enum State: String, Sendable { case playing, paused, buffering, stopped }
    var item: Item
    var state: State
    /// Seconds.
    var position: Double
    var duration: Double
    var session: String
    var media: Media?
    var audio: Stream?
    var subtitle: Stream?
    var converting: Bool
}

/// Scrub pictures: Plex's BIF file or Jellyfin's tile sheets.
enum PreviewSource: Sendable {
    case bif(URL)
    case tiles(urls: [URL], interval: Double, columns: Int, rows: Int, width: Int, height: Int)
}

struct MediaServer: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case plex, jellyfin }
    struct Connection: Codable, Hashable, Sendable {
        var uri: String
        var address: String
        var port: Int
        var local: Bool
        var relay: Bool
    }
    var id: String
    var name: String
    var token: String
    var connections: [Connection]
    private var type: Kind?
    /// Jellyfin only.
    var userID: String?
    var userName: String?
    var userPicture: URL? { kind == .jellyfin ? userID.flatMap { id in connections.first.flatMap { URL(string: "\($0.uri)/Users/\(id)/Images/Primary?maxWidth=160") } } : nil }
    var kind: Kind { type ?? .plex }

    init(id: String, name: String, token: String, connections: [Connection], kind: Kind = .plex, userID: String? = nil, userName: String? = nil) {
        self.userName = userName
        self.id = id; self.name = name; self.token = token; self.connections = connections; type = kind; self.userID = userID
    }

    func client(at address: String) -> any VideoClient {
        switch kind {
        case .plex: PlexClient(baseURL: address, token: token, serverID: id)
        case .jellyfin: JellyfinClient(baseURL: address, token: token, serverID: id, userID: userID ?? "")
        }
    }

    /// Also proves it's the right server, not just something on that address.
    func answers(at uri: String, timeout: TimeInterval) async -> Bool {
        switch kind {
        case .plex:
            guard let data = try? await HTTP.ask(URL(string: uri + "/identity"), headers: ["Accept": "application/json"], timeout: timeout),
                  let box = try? JSONDecoder().decode(PlexRecord.self, from: data).record("MediaContainer") else { return false }
            return box.string("machineIdentifier") == id
        case .jellyfin: return await JellyfinAccount.identify(uri, timeout: timeout)?.id == id
        }
    }

    /// Plex's detour for servers that can't be reached directly. Slow, limited, and quick to fall asleep.
    func isRelay(_ uri: String) -> Bool { connections.contains { $0.relay && $0.uri == uri } }
    func isLocal(_ uri: String) -> Bool { connections.contains { $0.local && ($0.uri == uri || uri.contains($0.address)) } || uri.contains("127.0.0.1") || uri.contains("localhost") }

    /// The fastest address that answers: local first, then remote, then Plex's relay.
    /// Unencrypted addresses are only tried when no encrypted one works.
    func connect() async -> String? {
        var plan: [(uri: String, delay: Double)] = []
        func add(_ uris: [String], after delay: Double) {
            for uri in uris where !plan.contains(where: { $0.uri == uri }) { plan.append((uri, delay)) }
        }
        let local = connections.filter { $0.local && !$0.relay }
        add(local.map(\.uri), after: 0)
        if kind == .plex { add(local.map { "http://\($0.address.contains(":") ? "[\($0.address)]" : $0.address):\($0.port)" }, after: 0) }
        add(connections.filter { !$0.local && !$0.relay }.map(\.uri), after: 1.2)
        add(connections.filter(\.relay).map(\.uri), after: 3)
        let secure = plan.filter { $0.uri.hasPrefix("https") }
        let plain = plan.filter { !$0.uri.hasPrefix("https") }
        if let uri = await race(secure) { return uri }
        return await race(plain)
    }

    private func race(_ plan: [(uri: String, delay: Double)]) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            let start = plan.map(\.delay).min() ?? 0
            for (uri, delay) in plan {
                group.addTask {
                    try? await Task.sleep(for: .seconds(delay - start))
                    guard !Task.isCancelled else { return nil }
                    return await answers(at: uri, timeout: 6) ? uri : nil
                }
            }
            for await uri in group { if let uri { group.cancelAll(); return uri } }
            return nil
        }
    }
}
