import SwiftUI

/// Something that hands out video but has no library to browse: Plex's trailers, and what's been downloaded.
protocol BareClient: VideoClient {}
extension BareClient {
    var token: String { "" }
    func conversionHeaders(session: String) -> [String: String] { headers }
    var converts: Bool { false }
    func libraries() async throws -> [Library] { [] }
    func items(_ library: Library) async throws -> [Item] { [] }
    func state(_ library: Library) async throws -> String { "" }
    func children(_ id: String) async throws -> [Item] { [] }
    func episodes(ofShow id: String) async throws -> [Item] { [] }
    func continueWatching() async throws -> [Item] { [] }
    func nextUp() async throws -> [Item] { [] }
    func history() async throws -> [Item] { [] }
    func recentlyAdded(_ library: Library) async throws -> [Item] { [] }
    func similar(_ id: String) async throws -> [Item] { [] }
    func extras(_ item: Item) async throws -> [Item] { [] }
    func collections(_ library: Library) async throws -> [Item] { [] }
    func collectionItems(_ id: String) async throws -> [Item] { [] }
    func search(_ text: String) async throws -> [Item] { [] }
    func filmography(_ person: Person) async throws -> [Item] { [] }
    func appearances(_ person: Person) async throws -> [Item] { [] }
    func setWatched(_ item: Item, _ watched: Bool) async throws {}
    func rate(_ item: Item, stars: Double) async throws {}
    func refresh(_ id: String) async throws {}
    func analyze(_ id: String) async throws {}
    func webURL(_ item: Item) -> URL? { nil }
    func report(_ report: PlaybackReport) async {}
    func imageURL(_ path: String, width: Int, height: Int) -> URL? { URL(string: path) }
    func conversion(_ request: ConversionRequest) -> URL? { nil }
    func stopConversion(_ session: String) async {}
    func select(part: Part, audio: Stream?, subtitle: Stream?) async {}
    func subtitleURL(_ item: Item, media: Media, stream: Stream) -> URL? { nil }
    func previews(_ item: Item, media: Media, part: Part) async -> PreviewSource? { nil }
    func findSubtitles(_ item: Item, language: String) async throws -> [SubtitleOffer] { [] }
    func fetchSubtitle(_ item: Item, _ offer: SubtitleOffer) async throws {}
}

/// Plex's own trailers, as its apps show them: files the player here plays like any other. They come with a Plex sign-in.
struct PlexTrailers: BareClient {
    static let serverID = "plex.tv"
    private static var home: String { ProcessInfo.processInfo.environment["VIEBVIEW_TRAILERS"] ?? "https://metadata.provider.plex.tv" }
    let account: String
    var baseURL: String { Self.home }
    var serverID: String { Self.serverID }
    var headers: [String: String] { PlexIdentity.headers(token: account) }
    var kind: MediaServer.Kind { .plex }

    func item(_ id: String) async throws -> Item? { await ExtraVideos.kept[Self.serverID + "/" + id]?.item }
    func fileURL(_ item: Item, media: Media, part: Part) -> URL? { URL(string: part.key.hasPrefix("http") ? part.key : baseURL + part.key) }

    /// For a film or show, by Plex's number for it; without one, Plex is asked by The Movie Database's.
    func extras(_ item: Item) async throws -> [Item] {
        var key = item.guid.flatMap { $0.hasPrefix("plex://") ? $0.components(separatedBy: "/").last : nil }
        if key == nil, let tmdb = item.tmdb {
            let found = try await records("/library/metadata/matches", [("type", item.kind == .show ? "2" : "1"), ("guid", "tmdb://\(tmdb)")])
            key = found.first?.string("ratingKey")
        }
        guard let key else { return [] }
        return try await records("/library/metadata/\(key)/extras").compactMap { r in
            guard let id = r.string("ratingKey"), let title = r.string("title") else { return nil }
            var extra = Item(kind: .video, ratingKey: id, key: r.string("key") ?? "", title: title, thumb: r.string("thumb"), duration: r.number("duration"), year: r.int("year"), released: r.string("originallyAvailableAt"), subtype: r.string("subtype"), server: Self.serverID)
            // The best first: the player takes what the connection carries.
            extra.media = r.records("Media").enumerated().compactMap { i, m in
                guard let p = m.records("Part").first, let path = p.string("key") else { return nil }
                let streams = p.records("Stream").enumerated().compactMap { n, s -> Stream? in
                    guard let kind = s.int("streamType").flatMap(Stream.Kind.init) else { return nil }
                    return Stream(id: "\(id)-\(i)-\(n)", kind: kind, index: n, codec: s.string("codec"), language: s.string("languageCode").flatMap(Languages.code), displayTitle: s.string("displayTitle"), channels: s.int("channels"), bitrate: s.int("bitrate"), width: s.int("width"), height: s.int("height"))
                }
                return Media(id: "\(id)-\(i)", duration: m.number("duration"), bitrate: m.int("bitrate"), width: m.int("width"), height: m.int("height"), container: m.string("container"), videoCodec: m.string("videoCodec"),
                             audioCodec: m.string("audioCodec"), parts: [Part(id: "\(id)-\(i)", key: path, container: m.string("container"), duration: m.number("duration"), streams: streams)])
            }
            .sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
            return extra.media.isEmpty ? nil : extra
        }
    }

    /// The poster or scene Plex has for what a server's own picture, "server|/library/metadata/12/thumb/34", belongs to.
    static func picture(_ path: String, width: Int) async -> URL? {
        let parts = path.split(separator: "|", maxSplits: 1), steps = parts.last?.split(separator: "/") ?? []
        guard parts.count == 2, steps.count >= 4, steps[0] == "library", steps[1] == "metadata", steps[3] == "thumb" || steps[3] == "art" else { return nil }
        let (own, plex) = await MainActor.run { (LibraryStore.shared.reached(String(parts[0])), LibraryStore.shared.client(serverID) as? PlexTrailers) }
        guard let own, own.kind == .plex, let plex, let guid = await Guids.shared.of(String(steps[2]), own), guid.hasPrefix("plex://"), let key = guid.split(separator: "/").last,
              let found = try? await plex.records("/library/metadata/\(key)").first, let address = found.string(String(steps[3])), address.hasPrefix("https://") else { return nil }
        // The Movie Database's come in fixed widths; the original is far too large for a cover.
        let fitting = [185, 342, 500, 780].first { $0 >= width } ?? 1280
        return URL(string: address.replacingOccurrences(of: "image.tmdb.org/t/p/original/", with: "image.tmdb.org/t/p/w\(fitting)/"))
    }
    private actor Guids {
        static let shared = Guids()
        private var all: [String: Task<String?, Never>] = [:]
        func of(_ id: String, _ client: any VideoClient) async -> String? {
            let key = client.serverID + "/" + id
            if let asked = all[key] { return await asked.value }
            let task = Task { try? await client.item(id)?.guid }
            all[key] = task
            let guid = await task.value
            if guid == nil { all[key] = nil }
            return guid
        }
    }

    private func records(_ path: String, _ query: [(String, String)] = []) async throws -> [PlexRecord] {
        let data = try await AnswerCache.through("trailers|\(path)|\(query.map { $0.0 + $0.1 })", keep: true) { try await HTTP.data("GET", HTTP.url(baseURL + path, query), headers: headers, timeout: 12) }
        return try JSONDecoder().decode(PlexRecord.self, from: data).record("MediaContainer")?.records("Metadata") ?? []
    }
}

/// Trailers and extras of films and shows: the server's own, then Plex's.
@MainActor enum ExtraVideos {
    struct Kept { var item: Item, of: Item }
    /// What was found, by its id, with what it belongs to: the player's title leads there.
    static var kept: [String: Kept] = [:]
    static var usesInternet: Bool { UserDefaults.standard.object(forKey: "internetTrailers") as? Bool ?? true }

    static func parent(of extra: Item) -> Item? { extra.kind == .video ? kept[extra.id]?.of : nil }

    static func load(_ item: Item) async -> [Item] {
        guard item.kind == .movie || item.kind == .show || item.kind == .season, let client = LibraryStore.shared.client(for: item) else { return [] }
        async let own = try? client.extras(item)
        async let away: [Item]? = {
            guard item.kind != .season, await usesInternet, let trailers = await LibraryStore.shared.client(PlexTrailers.serverID) as? PlexTrailers else { return nil }
            return try? await trailers.extras(item)
        }()
        var found = await own ?? []
        for extra in await away ?? [] where !found.contains(where: { same($0, extra) }) { found.append(extra) }
        for extra in found { kept[extra.id] = Kept(item: extra, of: item) }
        // By kind, trailers first; the newest trailer before older ones.
        return found.enumerated().sorted { a, b in
            let (x, y) = (Kind(a.element), Kind(b.element))
            if x != y { return x.rawValue < y.rawValue }
            if x == .trailer, let r = a.element.released, let s = b.element.released, r != s { return r > s }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// The server often lists Plex's trailers itself: the same length and a name that begins alike is the same one.
    private static func same(_ a: Item, _ b: Item) -> Bool {
        guard abs(a.seconds - b.seconds) < 1.5, Kind(a) == Kind(b) else { return false }
        let x = a.title.lowercased(), y = b.title.lowercased()
        return x.contains(y) || y.contains(x) || a.released == b.released
    }

    enum Kind: Int, CaseIterable {
        case trailer, behindTheScenes, featurette, interview, deleted, scene, short, other
        init(_ item: Item) {
            self = switch item.subtype?.lowercased() {
            case "trailer", "teaser", "primarytrailer": .trailer
            case "behindthescenes": .behindTheScenes
            case "featurette": .featurette
            case "interview": .interview
            case "deletedscene": .deleted
            case "scene", "sceneorsample", "clip", "sample": .scene
            case "short": .short
            default: .other
            }
        }
        var title: String {
            switch self {
            case .trailer: L("Trailer"); case .behindTheScenes: L("Behind the Scenes"); case .featurette: L("Featurette"); case .interview: L("Interview")
            case .deleted: L("Deleted Scene"); case .scene: L("Scene"); case .short: L("Short"); case .other: L("Extra")
            }
        }
        var plural: String {
            switch self {
            case .behindTheScenes: title; default: title + "s"
            }
        }
    }
}

// MARK: - On the pages

/// One of them: its picture plays it.
struct ExtraCard: View {
    let item: Item
    var width: CGFloat? = 260
    @State private var hovering = false

    var body: some View {
        let parent = ExtraVideos.parent(of: item)
        VStack(alignment: .leading, spacing: 2) {
            Artwork(path: item.image(item.thumb, wide: true) ?? parent?.backdropImage, pixels: 640, shape: .rounded(10), symbol: "play.rectangle", aspect: 16 / 9, fallback: parent?.backdropImage)
                .overlay {
                    ZStack {
                        Color.black.opacity(hovering ? 0.22 : 0).clipShape(.rect(cornerRadius: 10, style: .continuous))
                        Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(.white).frame(width: 40, height: 40)
                            .glassEffect(.regular, in: .circle).scaleEffect(hovering ? 1.08 : 1)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.seconds > 0 {
                        Text(item.seconds.clock).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.6), in: .rect(cornerRadius: 6, style: .continuous)).padding(7)
                    }
                }
                .shadow(color: .black.opacity(0.2), radius: 7, y: 4)
                .padding(.bottom, 7)
            Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Text([ExtraVideos.Kind(item).title, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .onTapGesture { play() }
        .tip(item.title)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { play() }
    }
    private func play() { Haptics.tap(); PlayerModel.shared.play(item, from: 0) }
}

/// Trailers and extras on a film's or show's page; the heading opens them all, by kind.
struct ExtrasShelf: View {
    let of: Item
    let extras: [Item]
    var body: some View {
        let onlyTrailers = extras.allSatisfy { ExtraVideos.Kind($0) == .trailer }
        VStack(alignment: .leading, spacing: 12) {
            SectionLink(onlyTrailers ? (extras.count == 1 ? L("Trailer") : L("Trailers")) : L("Trailers & Extras"), action: extras.count > 3 ? { Navigator.shared.open(.extras(of: of, items: extras)) } : nil)
                .padding(.horizontal, pageMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) { ForEach(extras) { ExtraCard(item: $0) } }
                    .padding(.horizontal, pageMargin)
                    #if os(macOS)
                    .padding(.bottom, 12)
                    #endif
            }
            #if os(iOS)
            .scrollClipDisabled()
            #endif
        }
    }
}

/// All of a film's or show's, by kind.
struct ExtrasPage: View {
    let of: Item
    let items: [Item]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 2) {
                    PageHeading(L("Trailers & Extras"))
                    Text(of.title).font(.system(size: 14)).foregroundStyle(.secondary)
                }
                ForEach(ExtraVideos.Kind.allCases, id: \.self) { kind in
                    let group = items.filter { ExtraVideos.Kind($0) == kind }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 6) {
                                Text(group.count == 1 ? kind.title : kind.plural).font(.system(size: 19, weight: .bold))
                                if group.count > 1 { Text("\(group.count)").font(.system(size: 15, weight: .semibold)).foregroundStyle(.tertiary) }
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: Platform.isPhone ? 160 : 230, maximum: 340), spacing: 16, alignment: .top)], alignment: .leading, spacing: 18) {
                                ForEach(group) { ExtraCard(item: $0, width: nil) }
                            }
                        }
                    }
                }
            }
            .pagePadding()
        }
    }
}

/// The trailer, in the row of buttons at the top of a page.
/// The same in a menu.
struct TrailerEntry: View {
    let extras: [Item]
    var body: some View {
        if let trailer = extras.first(where: { ExtraVideos.Kind($0) == .trailer }) { Button("Play Trailer", systemImage: "movieclapper") { PlayerModel.shared.play(trailer, from: 0) } }
    }
}

struct TrailerButton: View {
    let extras: [Item]
    var body: some View {
        if let trailer = extras.first(where: { ExtraVideos.Kind($0) == .trailer }) {
            Button { Haptics.tap(); PlayerModel.shared.play(trailer, from: 0) } label: {
                Image(systemName: "movieclapper").font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(QuietButton(round: true))
            .tip(L("Play the trailer")).accessibilityLabel("Trailer")
            .transition(.opacity.animation(.easeOut(duration: 0.25)))
        }
    }
}
