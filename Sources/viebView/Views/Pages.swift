import SwiftUI

struct PageView: View {
    let route: Route
    private var store: LibraryStore { .shared }
    private static func title(_ source: LibraryStore.Source) -> String { [source.library.title, LibraryStore.shared.server(source.server)?.name].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        switch route {
        case .home: HomePage()
        case .libraries: AllLibrariesPage()
        case .library(let asked):
            let alone = asked.hasPrefix(LibraryStore.aloneSign), id = alone ? String(asked.dropFirst(LibraryStore.aloneSign.count)) : asked
            if let source = store.source(id) {
                LibraryPage(title: alone ? Self.title(source) : source.library.title, items: store.items(source, alone: alone), kind: source.library.kind == .shows ? .show : .movie, key: id).id(asked)
            } else { ContentUnavailableView("This Library Is Gone", systemImage: "film.stack") }
        case .collections(let asked):
            let alone = asked.hasPrefix(LibraryStore.aloneSign), id = alone ? String(asked.dropFirst(LibraryStore.aloneSign.count)) : asked
            LibraryPage(title: L("Collections"), items: store.collections[id]?.filter { !alone || $0.server == nil || id.hasPrefix($0.server! + "/") }.map(store.fresh), kind: .collection, key: "collections." + id, emptyText: L("No collections in this library."))
                .id("c" + asked)
                .task(id: id) { if let source = store.sources.first(where: { $0.id == id }) { await store.loadCollections(source) } }
        case .item(let item):
            switch item.kind {
            case .show: ShowPage(start: item).id(item.showID ?? item.ratingKey)
            case .season: SeasonPage(start: item).id("season " + item.ratingKey)
            default: MoviePage(start: item).id(item.id)
            }
        case .collection(let item): CollectionPage(item: item).id(item.id)
        case .person(let person, let server): PersonPage(person: person, server: server).id(person.id)
        case .people(let title, let cast, let crew, let server): CastPage(title: title, cast: cast, crew: crew, server: server).id(title)
        case .covers(let title, let items, let sort):
            let items = HomeLayout.shared.isWatching(title) ? ContinueWatching.shared.still(items) : items
            LibraryPage(title: title, items: items.map(store.fresh), kind: items.first?.kind ?? .movie, key: "shelf", sort: sort).id(title)
        case .extras(let of, let items): ExtrasPage(of: of, items: items).id("extras " + of.id)
        case .watchlist: WatchlistPage()
        case .rated: RatedPage()
        case .discover: LibraryPage(title: L("Discover"), items: Suggestions.list(), kind: .other, key: "discover", emptyText: L("Nothing to suggest yet: watch a few things first."), sort: .own)
        case .requests: RequestsPage()
        case .history: HistoryPage()
        case .watched(let subject): WatchedPage(subject: subject).id("watched " + subject.item.id + subject.period)
        case .downloads: DownloadsPage()
        case .request(let title): RequestPage(start: title).id(title.id)
        }
    }
}

// MARK: - Detail headers

/// A film's or show's backdrop across the top of its page, fading into it. It reaches up under the title bar.
struct Backdrop: View {
    let path: String?
    var height: CGFloat = 600
    /// Under the title bar; on a phone under the status bar and navigation bar too, which are taller than a Mac's title bar.
    #if os(iOS)
    private let above: CGFloat = 170
    #else
    private let above: CGFloat = 70
    #endif
    @Environment(\.colorScheme) private var scheme
    /// The first picture is here. From then on one turns into the next.
    @State private var isThere = false

    var body: some View {
        let ground: Color = scheme == .dark ? .black : .white
        // Nothing until there's a picture, then all of it at once: the veil came by itself before a slow one, and after a quick one.
        let shows = isThere || path.map { ImageLoader.shared.cached($0, size: 1920) ?? ImageLoader.shared.standIn($0) } != nil
        Color.clear
            .frame(height: height + above)
            .overlay {
                if path != nil, shows {
                    TurningPicture(path: path, pixels: 1920) { Artwork(path: $0, pixels: 1920, shape: .rounded(0), symbol: "", aspect: 16 / 9) }
                        .aspectRatio(16 / 9, contentMode: .fill)
                        .frame(height: height + above)
                        .clipped()
                        // Where the text stands, the picture steps back.
                        // Bright pictures too: the text column, from about a third across, keeps a solid veil.
                        .overlay { LinearGradient(gradient: .eased(ground, [(0, scheme == .dark ? 0.8 : 0.72), (0.38, scheme == .dark ? 0.66 : 0.6), (0.7, 0.28), (1, 0.06)]), startPoint: .leading, endPoint: .trailing) }
                        .overlay { LinearGradient(gradient: .eased(.black, [(0, scheme == .dark ? 0.3 : 0.06), (1, 0)]), startPoint: .top, endPoint: .init(x: 0.5, y: 0.25)) }
                        // Faded as one piece: each by itself, the picture shone through on the left until the veil had caught up.
                        .compositingGroup()
                        .transition(.opacity)
                }
            }
            .clipped()
            .mask {
                LinearGradient(stops: (0...12).map { i in
                    let x = Double(i) / 12
                    let fade = x < 0.35 ? 1 : 1 - pow((x - 0.35) / 0.65, 1.3)
                    return .init(color: .black.opacity(fade * (scheme == .dark ? 0.9 : 0.75)), location: x)
                }, startPoint: .top, endPoint: .bottom)
            }
            .compositingGroup()
            .task(id: path) {
                guard !isThere, let path else { return }
                for wait in [1, 2, 4, 8, 15, 30, 60] {
                    let found = await ImageLoader.shared.image(path, size: 1920)
                    guard !Task.isCancelled else { return }
                    if found != nil { withAnimation(.easeOut(duration: 0.4)) { isThere = true }; return }
                    try? await Task.sleep(for: .seconds(wait))
                }
            }
            .padding(.top, -above)
            .modifier(ScrollDepth(kind: .picture(height: height + above)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// How the top of a page answers scrolling, as on viebTune's artist pages, only calmer: the picture gives a little when you pull,
/// trails behind and dims as it goes up; the words over it fade on their way.
struct ScrollDepth: ViewModifier {
    enum Kind { case picture(height: CGFloat), words }
    let kind: Kind
    /// Where it lies with the page at the top: what scrolling is measured from.
    @State private var rest: CGFloat?

    func body(content: Content) -> some View {
        let rest = rest, kind = kind, still = Platform.reduceMotion
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView(axis: .vertical)).minY } action: { if self.rest == nil { self.rest = $0 } }
            .visualEffect { view, place in
                let y = rest.map { place.frame(in: .scrollView(axis: .vertical)).minY - $0 } ?? 0
                switch kind {
                case .picture(let height):
                    // Pulled down: grows from its foot. Scrolled up: a third slower than the page, and a little darker.
                    let grow = y > 0 && !still ? 1 + y / height : 1
                    return view
                        .scaleEffect(grow, anchor: .bottom)
                        .offset(y: y < 0 && !still ? -y * 0.3 : 0)
                        .opacity(y < 0 ? max(0.45, 1 + y / (height * 1.1)) : 1)
                        .scaleEffect(1, anchor: .center)
                case .words:
                    // Gone by the time they'd slide under the bar, softly.
                    return view
                        .scaleEffect(1, anchor: .bottom)
                        .offset(y: 0)
                        .opacity(y < -50 ? max(0, 1 - (-y - 50) / 300) : 1)
                        .scaleEffect(y < -50 && !still ? 1 - min(-y - 50, 300) / 300 * 0.03 : 1, anchor: .bottom)
                }
            }
    }
}

/// Poster at the left, title, facts and buttons beside it. The poster is where the one you clicked flies to.
/// What a page says, melting into what it says about the next one, in its place. The space it takes follows along.
struct Turning<Key: Hashable, Content: View>: View {
    let key: Key
    var alignment = Alignment.topLeading
    @ViewBuilder let content: Content
    var body: some View {
        ZStack(alignment: alignment) {
            content.id(key).transition(Platform.reduceMotion ? AnyTransition.opacity
                // The old one is gone well before the new one has settled, or its blur hangs behind the new words.
                : .asymmetric(insertion: AnyTransition(.blurReplace(.downUp)), removal: AnyTransition(.blurReplace(.downUp)).combined(with: .opacity).animation(.easeOut(duration: 0.16))))
        }
    }
}

/// A picture that turns into the next: it only starts once that one is there, and comes over the old, which stays whole underneath.
struct TurningPicture<Picture: View>: View {
    let path: String?
    let pixels: Int
    @ViewBuilder let picture: (String?) -> Picture
    @State private var under: String?
    @State private var over: String?
    @State private var shown = 1.0
    @State private var busyUntil = Date.distantPast

    init(path: String?, pixels: Int, @ViewBuilder picture: @escaping (String?) -> Picture) {
        self.path = path; self.pixels = pixels; self.picture = picture
        _over = State(initialValue: path)
    }

    var body: some View {
        ZStack {
            if shown < 1 || under != nil { picture(under).id("under") }
            picture(over).opacity(shown)
        }
        .task(id: path) {
            guard path != over else { return }
            if let path, ImageLoader.shared.cached(path, size: pixels) == nil { _ = await first(within: 4) { await ImageLoader.shared.image(path, size: pixels) } }
            // Stepping on quickly: one after the other, straight to the last.
            let left = busyUntil.timeIntervalSinceNow
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            guard !Task.isCancelled else { return }
            busyUntil = Date(timeIntervalSinceNow: 0.55)
            under = over; over = path; shown = 0
            // A frame with the new one laid out, unseen, before it comes.
            try? await Task.sleep(for: .milliseconds(20))
            withAnimation(.easeInOut(duration: 0.5)) { shown = 1 } completion: { if shown == 1 { under = nil } }
        }
    }
}

struct DetailHeader<Buttons: View>: View {
    let item: Item
    let title: String
    var subtitle: (text: String, action: () -> Void)?
    let line: [String]
    var facts: [Fact] = []
    var badges: [String] = []
    /// An episode: its own picture instead of the poster, and season and episode on a line of their own above the title.
    var episodeLine: (season: String, episode: String)?
    @ViewBuilder let buttons: Buttons
    @State private var width: CGFloat = 800
    private var isEpisode: Bool { item.kind == .episode && item.stillImage != nil }
    /// From one episode or season to the next the page stays: only what's different about it changes.
    private var turns: Bool { item.kind == .episode || item.kind == .season }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        arranged.modifier(ScrollDepth(kind: .words))
    }

    /// Everyone else's, then yours to give.
    @ViewBuilder private var scores: some View {
        if !facts.isEmpty || Mine.canRate(item) {
            HStack(spacing: 14) {
                if !facts.isEmpty { FactLine(facts: facts) }
                if Mine.canRate(item) { MyStars(item: item).transition(.opacity) }
            }
            .frame(minHeight: Platform.hasTouch ? 34 : 22)
        }
    }

    @ViewBuilder private var cover: some View {
        if turns { TurningPicture(path: item.posterImage, pixels: 640) { Artwork(path: $0, pixels: 640, shape: .rounded(12), symbol: "film") } }
        else { Poster(item: item, pixels: 640, radius: 12, marks: false) }
    }

    @ViewBuilder private var arranged: some View {
        let small = width < 640
        #if os(iOS)
        if small { stacked } else { beside(small: small) }
        #else
        beside(small: small)
        #endif
    }

    #if os(iOS)
    /// On a phone held upright: the poster in the middle, everything else under it.
    private var stacked: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 36)
            if isEpisode {
                EpisodePicture(episode: item)
                    .frame(maxWidth: 520)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 9)
                    .modifier(CoverLanding(key: item.id))
            } else {
                cover
                    .frame(width: 190, height: 285)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 9)
                    .modifier(CoverLanding(key: item.id))
            }
            VStack(spacing: 6) {
                if let subtitle {
                    LinkText(subtitle.text, action: subtitle.action).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary.opacity(0.75))
                }
                if let episodeLine { EpisodeLine(item: item, season: episodeLine.season, episode: episodeLine.episode) }
                Turning(key: item.kind == .episode ? title : "", alignment: .center) { Text(title).font(.system(size: 26, weight: .bold)).tracking(-0.3).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6).contentTransition(.numericText(value: Double(item.index ?? 0))) }
                if !line.isEmpty || !badges.isEmpty {
                    VStack(spacing: 6) {
                        if !line.isEmpty { Text(line.joined(separator: " · ")).lineLimit(1).contentTransition(.numericText()) }
                        if !badges.isEmpty { HStack(spacing: 6) { ForEach(badges, id: \.self) { FormatBadge(text: $0) } } }
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
                }
                scores.padding(.top, 2)
                // On a phone always one line of four, from the first moment on. Elsewhere side by side, onto a second line only where they don't fit.
                Group { if Platform.isPhone { buttons.frame(maxWidth: 400) } else { WrapRow(spacing: 10, centered: true) { buttons } } }
                .padding(.top, 12)
            }
            .padding(.top, 20)
            .modifier(AfterCover())
        }
        .frame(maxWidth: .infinity)
        .measuresWidth { width = $0 }
    }
    #endif

    private func beside(small: Bool) -> some View {
        let poster = CGSize(width: small ? 170 : CoverFlight.width, height: small ? 255 : CoverFlight.height)
        // An episode's picture is wide: as tall as it can be beside the words, never wider than a good part of the page.
        let still = CGSize(width: min(small ? 300 : 460, width * 0.42), height: min(small ? 300 : 460, width * 0.42) * 9 / 16)
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: CoverFlight.top - pageTopGap + (small ? CoverFlight.height - poster.height : 0) + (isEpisode ? poster.height - still.height : 0))
            HStack(alignment: .bottom, spacing: small ? 22 : 30) {
                if isEpisode {
                    EpisodePicture(episode: item)
                        .frame(width: still.width, height: still.height)
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 9)
                        .modifier(CoverLanding(key: item.id))
                } else {
                    cover
                        .frame(width: poster.width, height: poster.height)
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 9)
                        .modifier(CoverLanding(key: item.id))
                }
                VStack(alignment: .leading, spacing: 0) {
                    // All of it stands at the foot of the poster, the words right above the buttons.
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 5) {
                        if let subtitle {
                            LinkText(subtitle.text, action: subtitle.action).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary.opacity(0.75))
                        }
                        if let episodeLine { EpisodeLine(item: item, season: episodeLine.season, episode: episodeLine.episode).padding(.bottom, 1) }
                        Turning(key: item.kind == .episode ? title : "", alignment: .topLeading) { Text(title).font(.system(size: small ? 27 : 36, weight: .bold)).tracking(-0.4).lineLimit(3).minimumScaleFactor(0.6).textSelection(.enabled).contentTransition(.numericText(value: Double(item.index ?? 0))) }
                            if !line.isEmpty || !badges.isEmpty {
                            HStack(spacing: 8) {
                                if !line.isEmpty { Text(line.joined(separator: " · ")).lineLimit(1).contentTransition(.numericText()) }
                                ForEach(badges, id: \.self) { FormatBadge(text: $0) }
                            }
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(.primary.opacity(0.85)).padding(.top, 2)
                        }
                        scores.padding(.top, 6)
                    }
                    // A soft halo in the page's own colour keeps every letter apart from whatever the picture has there.
                    .shadow(color: (scheme == .dark ? Color.black : .white).opacity(0.55), radius: 5)
                    .shadow(color: (scheme == .dark ? Color.black : .white).opacity(0.3), radius: 14)
                    Color.clear.frame(width: 0, height: 18)
                    if Platform.isPhone { buttons.frame(maxWidth: 400) } else { WrapRow(spacing: 10) { buttons } }
                }
                .frame(minHeight: isEpisode ? still.height : poster.height)
                .modifier(AfterCover())
                Spacer(minLength: 0)
            }
        }
        .measuresWidth { width = $0 }
    }
}

/// A long text that opens up when you click it.
struct Summary: View {
    let text: String
    var lines = 4
    /// For the reader it opens in: what it's about, and its picture.
    var title = ""
    var picture: String? = nil
    var round = false
    @State private var cut = false
    @State private var reading = false

    var body: some View {
        let text = Reader.tidy(text)
        VStack(alignment: .leading, spacing: 4) {
            Turning(key: text) { Text(text).font(.system(size: 14)).lineSpacing(3).foregroundStyle(.primary.opacity(0.88)).lineLimit(lines) }
                .background {
                    // Whether it is cut off at all: the full text, measured unseen.
                    Text(text).font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full in cut = full > 14 * 1.45 * CGFloat(lines) + 6 }
                }
                .contentShape(Rectangle())
                .onTapGesture { if cut { Haptics.tap(); reading = true } }
            // A long one opens on its own, to read in peace, rather than pushing the page apart.
            if cut {
                Button { Haptics.tap(); reading = true } label: {
                    HStack(spacing: 4) { Text("Read More"); Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.secondary) }
                        .font(.system(size: 13, weight: .semibold)).padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(FeltButton())
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .sheet(isPresented: $reading) { Reader(title: title, text: text, picture: picture, round: round) }
    }
}

/// A long text on a sheet of its own, set for reading.
struct Reader: View {
    let title: String
    let text: String
    var picture: String?
    var round = false
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    private static let size: CGFloat = 15.5, margin: CGFloat = 44
    #else
    private static let size: CGFloat = 18, margin: CGFloat = 24
    #endif

    /// Paragraphs with room between them, and real dashes.
    static func tidy(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n\n").replacingOccurrences(of: " -- ", with: " – ")
    }

    var body: some View {
        #if os(macOS)
        page
            .mask { VStack(spacing: 0) { Color.black; fade.frame(height: 130) } }
            .overlay(alignment: .bottomTrailing) {
                Button { dismiss() } label: { Text("Done").fontWeight(.semibold).padding(.horizontal, 10).frame(height: 24) }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large).keyboardShortcut(.defaultAction).padding(20)
            }
            .frame(width: 660, height: 600)
            .background { Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
        #else
        NavigationStack {
            page.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #endif
    }

    /// The text dissolves on its way out, without an edge.
    private var fade: some View {
        LinearGradient(stops: (0...10).map { i in let x = Double(i) / 10; return .init(color: .black.opacity(1 - x * x * (3 - 2 * x)), location: x * 0.62) }, startPoint: .top, endPoint: .bottom)
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    if let picture { Artwork(path: picture, pixels: 240, shape: round ? .circle : .rounded(8), aspect: round ? 1 : 2.0 / 3).frame(width: round ? 68 : 52, height: round ? 68 : 78) }
                    Text(title).font(.system(size: 28, weight: .bold)).tracking(-0.3).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                }
                Text(text).font(.system(size: Self.size)).lineSpacing(Self.size * 0.42).foregroundStyle(.primary.opacity(0.88)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Self.margin)
            .padding(.top, Platform.isPhone ? 4 : 34)
            .padding(.bottom, Platform.isPhone ? 36 : 110)
        }
    }
}

/// Critics' and audiences' scores with where they come from.
@MainActor func ratingFacts(_ item: Item) -> [Fact] {
    guard Extras.shared.ratings else { return [] }
    func source(_ image: String?, critics: Bool) -> (String, String) {
        let i = image ?? ""
        if i.contains("rottentomatoes") { return (critics ? (i.contains("rotten") && !i.contains("ripe") && !i.contains("certified") ? "drop.fill" : "leaf.fill") : (i.contains("spilled") ? "popcorn" : "popcorn.fill"), "%") }
        if i.contains("imdb") { return ("star.fill", "IMDb") }
        if i.contains("themoviedb") { return ("star.fill", "TMDB") }
        return ("star.fill", "")
    }
    var all: [Fact] = []
    if let r = item.rating, r > 0 {
        let (symbol, from) = source(item.ratingImage, critics: true)
        all.append(Fact(symbol: symbol, text: from == "%" ? "\(Int(r * 10))%" : String(format: "%.1f", r) + (from.isEmpty ? "" : " " + from)))
    }
    if let r = item.audienceRating, r > 0 {
        let (symbol, from) = source(item.audienceRatingImage, critics: false)
        let fact = Fact(symbol: symbol == "star.fill" ? "person.2.fill" : symbol, text: from == "%" ? "\(Int(r * 10))%" : String(format: "%.1f", r) + (from.isEmpty ? "" : " " + from))
        if !all.contains(fact) { all.append(fact) }
    }
    return all
}

/// "4K", "HDR10", "5.1" for the header.
@MainActor func formatBadges(_ media: Media?) -> [String] {
    guard Extras.shared.formats, let media else { return [] }
    var all: [String] = []
    if let r = media.resolutionLabel, r == "4K" || r == "1080p" || r == "720p" { all.append(r == "4K" ? "4K" : r == "1080p" ? "HD" : "720p") }
    if let hdr = media.hdr { all.append(hdr == "Dolby Vision" ? "DOLBY VISION" : hdr.uppercased()) }
    if let ch = media.audioChannels, ch > 2 { all.append(Stream.channelName(ch)) }
    if let codec = media.audioCodec?.lowercased(), codec == "truehd" || codec == "eac3" && (media.audioChannels ?? 0) > 6 { all.append("ATMOS") }
    return all
}


/// Who's in it: round pictures, name and role, scrolling sideways.
struct CastRow: View {
    let people: [Person]
    let server: String?
    var title = L("Cast & Crew")
    /// Where the heading leads: everyone, on a page of their own.
    var all: Route?
    @State private var row = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLink(title, action: all.map { route in { Haptics.tap(); Navigator.shared.open(route) } }).padding(.horizontal, pageMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(people) { person in
                        PersonBubble(person: person, server: server).onAppear {
                            guard let i = people.firstIndex(where: { $0.id == person.id }) else { return }
                            PicturesAhead.shared.reached(i, of: people.count, row: row) { PersonBubble.picture(people[$0], server).map { .init(path: $0, size: 240) } }
                        }
                    }
                }
                .padding(.horizontal, pageMargin)
                // Room for a picture that grows under the pointer, so the scroll view doesn't cut its top off.
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
            .onDisappear { PicturesAhead.shared.left(row) }
        }
    }
}

struct PersonBubble: View {
    let person: Person
    let server: String?
    var side: CGFloat = 92
    @State private var hovering = false
    static func picture(_ person: Person, _ server: String?) -> String? { person.thumb.map { $0.hasPrefix("http") ? $0 : (server ?? "") + "|" + $0 + "#square" } }

    var body: some View {
        let path = Self.picture(person, server)
        Button { Haptics.tap(); Navigator.shared.open(.person(person, server: server)) } label: {
            VStack(spacing: 6) {
                Artwork(path: path, pixels: 240, shape: .circle, symbol: "person.fill", aspect: 1)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
                    .scaleEffect(hovering ? 1.04 : 1)
                VStack(spacing: 1) {
                    Text(person.name).font(.system(size: side > 100 ? 14 : 12.5, weight: .medium)).lineLimit(2)
                    if let role = person.role, !role.isEmpty { Text(role).font(.system(size: side > 100 ? 12.5 : 11.5)).foregroundStyle(.secondary).lineLimit(2) }
                }
                .multilineTextAlignment(.center)
            }
            .frame(width: side + 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        .pageHover { inside in withAnimation(.smooth(duration: 0.2)) { hovering = inside } }
        .itemMenu { PersonMenu(person: person, server: server, opens: true).labelStyle(.titleAndIcon) }
        .tip(L("Films and shows with \(person.name)"))
    }
}

/// Small facts in two columns: who made it, where from, what's in the file.
struct DetailsGrid: View {
    let rows: [(String, String)]
    var title = L("Details")
    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 19, weight: .bold))
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                    ForEach(rows, id: \.0) { row in
                        GridRow {
                            Text(row.0).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            Turning(key: row.1) { Text(row.1).textSelection(.enabled).lineLimit(3) }
                        }
                    }
                }
                .font(.system(size: 13))
            }
        }
    }
}

/// What a version of a film holds, in words.
@MainActor func fileDetails(_ media: Media?) -> [(String, String)] {
    guard let media, let part = media.part else { return [] }
    var rows: [(String, String)] = []
    let video = part.streams.first { $0.kind == .video }
    rows.append((L("Video"), [media.resolutionLabel, media.hdr, media.videoCodec.map(Media.codecName), media.frameRate.map { $0.hasSuffix("p") ? $0 : $0 + " fps" }].compactMap { $0 }.joined(separator: " · ")))
    if let video, let w = video.width, let h = video.height { rows[0].1 += " · \(w)×\(h)" }
    let audio = part.streams.filter { $0.kind == .audio }
    if !audio.isEmpty { rows.append((L("Audio"), audio.map(\.menuTitle).joined(separator: "\n"))) }
    let subs = part.streams.filter { $0.kind == .subtitle }
    if !subs.isEmpty { rows.append((L("Subtitles"), Array(Set(subs.map(\.languageName))).sorted().joined(separator: ", "))) }
    var file: [String] = []
    if let size = part.size { file.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
    if let rate = media.bitrate { file.append(String(format: "%.1f Mbps", Double(rate) / 1000)) }
    if let c = media.container { file.append(c.uppercased()) }
    if !file.isEmpty { rows.append((L("File"), file.joined(separator: " · "))) }
    return rows
}

// MARK: - Films

/// An episode's season and its show's cast, kept while the app runs: the next episode's page has them from the start.
@MainActor enum EpisodeContext {
    static var seasons: [String: [Item]] = [:]
    static var casts: [String: [Person]] = [:]
    /// All of a show's episodes: the arrows go on into the next season.
    static var shows: [String: [Item]] = [:]
    /// Episodes with everything known about them; the ones beside the open one are fetched ahead.
    private static var full: [String: Item] = [:]
    static func whole(_ episode: Item) -> Item? { full[(People.shared.current) + episode.id] }
    static func fetch(_ episode: Item) async -> Item? {
        if let known = whole(episode) { return known }
        guard let found = (try? await LibraryStore.shared.client(for: episode)?.item(episode.ratingKey)) ?? nil else { return nil }
        if full.count > 80 { full = [:] }
        full[(People.shared.current) + episode.id] = found
        return found
    }
    static func key(_ item: Item, _ id: String?) -> String { (item.server ?? "") + "|" + (id ?? "") }
}

struct MoviePage: View {
    let start: Item
    private var store: LibraryStore { .shared }
    @State private var version: String?
    @State private var similar: [Item] = []
    @State private var extras: [Item] = []
    /// An episode: the show's regular cast after its own guests, and the rest of its season.
    @State private var showCast: [Person]
    @State private var season: [Item]
    /// The same on other servers, with their versions.
    @State private var copies: [Item] = []
    /// Another episode, chosen here: the page stays and only what's different changes.
    @State private var turned: Item?
    /// The one on its way: the season's strip and the arrows are there already.
    @State private var aim: Item?
    @State private var turning: Task<Void, Never>?
    @State private var whole: [Item] = []
    /// Its episode was played: the page goes along with the ones after it, so the player closes onto the one you're at.
    @State private var follows = false

    /// Behind the player, unseen. While that's small in its corner, the page stays: you may be reading it.
    private func follow(from old: Item?, shown: Item) {
        guard shown.kind == .episode, let new = PlayerModel.shared.item, new.kind == .episode else { return }
        let copies = Copies.shared
        if let old, copies.key(old) == copies.key(shown) { follows = true }
        guard follows, PlayerModel.shared.isFull, copies.key(new) != copies.key(shown), copies.showKey(new) == copies.showKey(shown) else { return }
        turn(to: new, from: shown)
    }

    private func turn(to next: Item, from now: Item) {
        guard next.id != (aim ?? now).id else { return }
        turning?.cancel()
        let sameSeason = next.parentRatingKey == now.parentRatingKey && next.parentIndex == now.parentIndex
        withAnimation(.smooth(duration: 0.4)) { aim = next }
        turning = Task {
            // With all of it at once, where that's quick; otherwise what the list knows, and the rest as it comes.
            let full = await first(within: 0.7) { await EpisodeContext.fetch(next) }
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.5)) {
                version = nil; copies = []
                turned = full ?? next
                if !sameSeason { season = EpisodeContext.seasons[EpisodeContext.key(next, next.parentRatingKey)] ?? whole.filter { $0.parentIndex == next.parentIndex } }
            }
            if full == nil, let late = await EpisodeContext.fetch(next), !Task.isCancelled { withAnimation(.smooth(duration: 0.4)) { turned = late } }
        }
    }
    /// What the arrows go through: the whole show in its order, or the season until that's known.
    private func line(at episode: Item) -> [Item] {
        guard whole.contains(where: { $0.ratingKey == episode.ratingKey }) else { return season }
        return Order.line(of: episode, in: whole)
    }

    private static func load(_ start: Item) async throws -> Item {
        guard let client = LibraryStore.shared.client(for: start), let full = try await client.item(start.ratingKey) else { return start }
        return full
    }
    /// An episode's season and its show's cast, for the rows below.
    private static func around(_ movie: Item) async -> (cast: [Person], season: [Item]) {
        let showID = movie.showID ?? "", seasonID = movie.parentRatingKey ?? ""
        async let show = showID.isEmpty ? nil : try? await LibraryStore.shared.client(for: movie)?.item(showID)
        async let siblings = seasonID.isEmpty ? nil : try? await Copies.shared.episodes(ofSeason: SeasonPage.season(of: movie))
        let (s, e) = await (show, siblings)
        let cast = (s ?? nil)?.cast ?? [], episodes = e ?? []
        EpisodeContext.casts[EpisodeContext.key(movie, showID)] = cast
        EpisodeContext.seasons[EpisodeContext.key(movie, seasonID)] = episodes
        return (cast, episodes)
    }
    /// Its details, before it's opened, and the pictures it begins with.
    static func ahead(_ start: Item) async -> [PicturesAhead.Wanted?] {
        guard let full = try? await load(start) else { return [] }
        LastSeen.shared.expect(full, for: [start.id])
        let episode = full.kind == .episode
        if episode, EpisodeContext.seasons[EpisodeContext.key(full, full.parentRatingKey)] == nil { _ = await around(full) }
        let cast = (full.cast + (episode ? EpisodeContext.casts[EpisodeContext.key(full, full.showID)] ?? [] : [])).prefix(10)
        return [(episode ? full.stillImage : nil).map { .init(path: $0, size: 1280) } ?? full.posterImage.map { .init(path: $0, size: 640) }, full.backdropImage.map { .init(path: $0, size: 1920) }]
            + cast.map { PersonBubble.picture($0, full.server).map { .init(path: $0, size: 240) } }
    }

    init(start: Item) {
        self.start = start
        // Stepping from episode to episode: the season and the show's cast are known already, so nothing below moves in afterwards.
        _season = State(initialValue: start.kind == .episode ? EpisodeContext.seasons[EpisodeContext.key(start, start.parentRatingKey)] ?? [] : [])
        _showCast = State(initialValue: start.kind == .episode ? EpisodeContext.casts[EpisodeContext.key(start, start.showID)] ?? [] : [])
        _whole = State(initialValue: start.kind == .episode ? EpisodeContext.shows[EpisodeContext.key(start, start.showID)] ?? [] : [])
    }

    var body: some View {
        let early = start.isPartial || start.media.first?.parts.first?.streams.isEmpty != false ? nil : start
        Loading(id: [start.id], early: early ?? start) { try await Self.load(start) } content: { loaded in
            let movie = store.fresh(turned ?? loaded)
            let goal = aim ?? movie
            let media = movie.media.first { $0.id == version } ?? movie.best
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    let episode = movie.kind == .episode
                    DetailHeader(item: movie, title: movie.title, subtitle: episode && !movie.showName.isEmpty ? (movie.showName, { Navigator.shared.openShow(of: movie) }) : nil, line: line(movie), facts: ratingFacts(movie), badges: formatBadges(version == nil && !copies.isEmpty ? Copies.shared.best(of: [movie] + copies, memory: nil)?.best : media), episodeLine: episodeLine(movie)) { buttons(movie, media) }
                        .padding(.horizontal, pageMargin)
                        .steps(movie.kind == .episode && max(season.count, whole.count) > 1 ? EpisodeSteps(current: goal, season: line(at: goal)) { follows = false; turn(to: $0, from: movie) } : nil)
                    VStack(alignment: .leading, spacing: 8) {
                        if let tagline = movie.tagline, !tagline.isEmpty { Text(tagline).font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary) }
                        if let summary = movie.summary, !summary.isEmpty { Summary(text: summary, title: movie.kind == .episode ? "\(movie.showName) · \(movie.title)" : movie.title, picture: movie.posterImage) }
                    }
                    .padding(.horizontal, pageMargin)
                    .modifier(AfterCover())
                    let cast = people(movie)
                    if !cast.isEmpty {
                        CastRow(people: cast, server: movie.server, all: .people(title: episode ? "\(movie.showName) · \(movie.episodeLabel ?? movie.title)" : movie.title, cast: allCast(movie), crew: crew(movie), server: movie.server))
                            .transition(.opacity.animation(.easeOut(duration: 0.25)))
                    }
                    if episode, season.count > 1 {
                        // Where this one is, in the middle and ringed.
                        SeasonStrip(title: movie.parentIndex.map(Item.season) ?? L("Season"), episodes: season.map(store.fresh), current: goal.id, open: { follows = false; turn(to: $0, from: movie) }) {
                            Haptics.tap(); Navigator.shared.openSeason(of: movie)
                        }
                        .transition(.opacity.animation(.easeOut(duration: 0.25)))
                    }
                    if !extras.isEmpty { ExtrasShelf(of: movie, extras: extras).transition(.opacity.animation(.easeOut(duration: 0.25))) }
                    DetailColumns(about: details(movie), file: fileDetails(media), item: movie, media: media).padding(.horizontal, pageMargin)
                    // Last, and set apart: something else entirely, after everything about this one.
                    if !similar.isEmpty { Shelf(title: L("More Like This"), items: similar.map(store.fresh)).padding(.top, 22).transition(.opacity.animation(.easeOut(duration: 0.25))) }
                }
                .padding(.bottom, 32)
                .background(alignment: .top) { Backdrop(path: movie.backdropImage).ignoresSafeArea(edges: .top) }
                .holdsPlace()
            }
            .onChange(of: PlayerModel.shared.item) { old, _ in follow(from: old, shown: goal) }
            .onChange(of: PlayerModel.shared.isFull) { follow(from: nil, shown: goal) }
            .task(id: movie.id + "|" + String(store.isMerging)) { copies = Copies.shared.others(movie).isEmpty ? [] : await Copies.shared.details(movie) }
            .task(id: movie.id) {
                guard let client = store.client(for: movie) else { return }
                if movie.kind == .episode {
                    defer { Task { await lookAhead(movie) } }
                    guard season.isEmpty else { return }
                    let (cast, episodes) = await Self.around(movie)
                    // Without moving what's there: the new rows only fade in where they belong.
                    showCast = cast; season = episodes
                } else {
                    async let more = ExtraVideos.load(movie)
                    if similar.isEmpty { similar = await store.onlyOn((try? await client.similar(movie.ratingKey)) ?? []) }
                    let found = await more
                    if extras != found { withAnimation(.smooth(duration: 0.3)) { extras = found } }
                }
            }
        }
    }

    /// The rest of the show for the arrows, and what's beside this one, so a step is there at once.
    private func lookAhead(_ m: Item) async {
        if whole.isEmpty, let show = m.showID {
            let key = EpisodeContext.key(m, show)
            var all = EpisodeContext.shows[key]
            if all == nil { all = try? await Copies.shared.episodes(ofShow: show, on: m.server) }
            if let all, !all.isEmpty { EpisodeContext.shows[key] = all; whole = all }
        }
        // From here it often goes on to its season.
        if m.parentRatingKey != nil { PagesAhead.shared.prepare(SeasonPage.season(of: m)) }
        let all = line(at: m)
        guard let at = all.firstIndex(where: { $0.ratingKey == m.ratingKey }) else { return }
        for i in [at + 1, at - 1] where all.indices.contains(i) {
            guard !Task.isCancelled, let next = await EpisodeContext.fetch(all[i]), let still = next.stillImage else { continue }
            _ = await ImageLoader.shared.image(still, size: 1280)
        }
    }

    private func line(_ m: Item) -> [String] {
        if m.kind == .episode {
            let aired = m.released.flatMap(SortOrder.date).map(PartDate.day)
            // Season and episode have a line of their own above the title.
            return [store.origin(of: m), m.index == nil ? m.episodeLabel : nil, aired ?? m.year.map(String.init), m.contentRating, m.seconds > 0 ? m.seconds.spoken : nil].compactMap { $0 }.filter { !$0.isEmpty }
        }
        return [store.origin(of: m), m.year.map(String.init), m.contentRating, m.seconds > 0 ? m.seconds.spoken : nil, m.genres.prefix(3).joined(separator: ", ")].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private func episodeLine(_ m: Item) -> (season: String, episode: String)? {
        guard m.kind == .episode, let n = m.index else { return nil }
        return (m.parentIndex.map(Item.season) ?? L("Season"), L("Episode \(n)"))
    }

    private func allCast(_ m: Item) -> [Person] {
        m.cast + showCast.filter { r in !m.cast.contains { $0.name == r.name } }
    }

    /// With picture and number, as far as the server gives them.
    private func member(_ name: String, _ kind: String, _ role: String, of m: Item) -> Person {
        var one = m.crew?.first { $0.name == name && $0.job.kind == kind } ?? Person(id: kind + ":" + name, name: name)
        one.role = role
        if one.thumb == nil { one.thumb = m.crew?.first { $0.name == name && $0.thumb != nil }?.thumb ?? m.cast.first { $0.name == name }?.thumb }
        return one
    }

    private func crew(_ m: Item) -> [Person] {
        var people: [Person] = []
        for name in m.directors where !people.contains(where: { $0.name == name }) { people.append(member(name, "director", L("Director"), of: m)) }
        for name in m.writers {
            if let i = people.firstIndex(where: { $0.name == name }) { people[i].role = [people[i].role, L("Writer")].compactMap { $0 }.joined(separator: ", ") }
            else { people.append(member(name, "writer", L("Writer"), of: m)) }
        }
        return people
    }

    private func people(_ m: Item) -> [Person] {
        let directors = m.directors.map { member($0, "director", L("Director"), of: m) }
        let regulars = showCast.filter { r in !m.cast.contains { $0.name == r.name } }
        let cast = Array((m.cast + regulars).prefix(30))
        return cast + directors.filter { d in !cast.contains { $0.name == d.name } }
    }

    private func details(_ m: Item) -> [(String, String)] {
        var rows: [(String, String)] = []
        if !m.directors.isEmpty { rows.append((L("Directed by"), m.directors.joined(separator: ", "))) }
        if !m.writers.isEmpty { rows.append((L("Written by"), m.writers.prefix(4).joined(separator: ", "))) }
        if let studio = m.studio { rows.append((L("Studio"), studio)) }
        if !m.countries.isEmpty { rows.append((L("Country"), m.countries.joined(separator: ", "))) }
        if let released = m.released.flatMap(SortOrder.date) { rows.append((L("Released"), PartDate.day(released))) }
        if let original = m.originalTitle, original != m.title { rows.append((L("Original Title"), original)) }
        return rows
    }

    @ViewBuilder private func buttons(_ movie: Item, _ media: Media?) -> some View {
        if Platform.isPhone {
            PhoneActions(title: movie.resumeSeconds != nil ? L("Resume") : movie.isWatched ? L("Play Again") : L("Play"), resuming: movie.resumeSeconds != nil ? movie : nil, item: movie, mediaID: media?.id) {
                Begin.play(movie, from: movie.resumeSeconds ?? 0, mediaID: version)
            } extra: {
                trailer
                if movie.media.count > 1 || !copies.isEmpty { Menu("Version", systemImage: "square.stack") { versions(movie, media) } }
            }
        } else { allButtons(movie, media) }
    }
    @ViewBuilder private var trailer: some View { TrailerEntry(extras: extras) }
    @ViewBuilder private func versions(_ movie: Item, _ media: Media?) -> some View {
        Section(copies.isEmpty ? L("Version") : store.server(movie.server)?.name ?? L("Version")) {
            ForEach(movie.media) { m in
                Toggle(isOn: Binding(get: { (media?.id ?? "") == m.id }, set: { _ in withAnimation(.smooth(duration: 0.25)) { version = m.id } })) { Text(m.title ?? m.label) }
            }
        }
        // On other servers: chosen, it plays from there.
        ForEach(copies) { other in
            Section(store.server(other.server)?.name ?? L("Another Server")) {
                ForEach(other.media) { m in Button("Play \(m.title ?? m.label)", systemImage: "play") { PlayerModel.shared.play(other, from: movie.resumeSeconds, mediaID: m.id) } }
            }
        }
    }
    @ViewBuilder private func allButtons(_ movie: Item, _ media: Media?) -> some View {
        let resume = movie.resumeSeconds
        // The same button either way: its words change, and it grows or shrinks with them.
        Button { Begin.play(movie, from: resume ?? 0, mediaID: version) } label: { PlayLabel(title: resume != nil ? L("Resume") : movie.isWatched ? L("Play Again") : L("Play"), symbol: "play.fill", resuming: resume != nil ? movie : nil) }
            .buttonStyle(PrimaryButton()).fontWeight(.semibold)
            .tip(resume.map { L("From \($0.clock), \(Int(((movie.seconds - $0) / 60).rounded(.up))) min left") } ?? L("Play"))
        if resume != nil {
            Button { Begin.play(movie, from: 0, mediaID: version) } label: { PlayLabel(title: L("From Beginning"), symbol: "arrow.counterclockwise") }
                .buttonStyle(QuietButton()).fontWeight(.semibold)
        }
        WatchedButton(item: movie)
        if movie.kind == .movie, Watchlist.shared.canHold(movie) { WatchlistButton(item: movie) }
        if movie.kind == .movie || movie.kind == .episode { DownloadButton(item: movie, mediaID: media?.id) }
        TrailerButton(extras: extras)
        if movie.media.count > 1 || !copies.isEmpty {
            Menu { versions(movie, media) } label: { Image(systemName: "square.stack") }
                .menuButton().tip(L("Version: \(media?.label ?? "")")).accessibilityLabel("Version")
        }
        Menu { ItemMenu(item: movie) } label: { Image(systemName: "ellipsis") }
            .menuButton().accessibilityLabel("More")
    }
}

/// The buttons of a film's or show's page on a phone. Always the same four in one line, whatever is known by then: play as wide as the rest
/// leaves it, two round ones, and the menu with everything else. They came and went while the page loaded, and jumped into two lines.
struct PhoneActions<Extra: View>: View {
    let title: String
    var resuming: Item?
    let item: Item
    var mediaID: String?
    var ready = true
    /// A show's or a season's.
    var shuffle: (() -> Void)?
    let play: () -> Void
    /// First in the menu.
    @ViewBuilder let extra: Extra

    var body: some View {
        HStack(spacing: 10) {
            Button { Haptics.tap(); play() } label: { PlayLabel(title: title, symbol: "play.fill", isNarrow: true, resuming: resuming) }
                .buttonStyle(PrimaryButton()).fontWeight(.semibold).disabled(!ready)
            if let shuffle { ShuffleButton(run: shuffle) } else { WatchedButton(item: item) }
            DownloadButton(item: item, mediaID: mediaID)
            Menu { extra; ItemMenu(item: item) } label: { Image(systemName: "ellipsis") }
                .menuButton().accessibilityLabel("More")
        }
        .animation(.smooth(duration: 0.3), value: title)
    }
}

/// Seen or not, as a round button with a tick.
struct WatchedButton: View {
    let item: Item
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let seen = item.isTicked
        // Not watched yet: a plain tick, as clear as the other buttons. Watched: filled, so the two can't be mistaken.
        Button { Haptics.pick(); WatchedChange.ask(item, !seen) } label: {
            Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                // Plain colours: inside glass on iOS the system background style turns out as light as the fill.
                .foregroundStyle(seen ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Circle().fill(scheme == .dark ? Color.white : Color.black).opacity(seen ? 1 : 0) }
                .animation(.smooth(duration: 0.25), value: seen)
        }
        .buttonStyle(QuietButton(round: true))
        .tip(seen ? L("Watched. Click to mark as unwatched.") : L("Mark as watched"))
        .accessibilityLabel(seen ? "Mark as unwatched" : "Mark as watched")
    }
}

// MARK: - Shows

struct ShowPage: View {
    let start: Item
    private var store: LibraryStore { .shared }
    @State private var season: Int?
    @State private var similar: [Item] = []
    @State private var extras: [Item] = []

    private struct Loaded: Sendable { var show: Item; var seasons: [Item]; var episodes: [Item] }

    private func load() async throws -> Loaded {
        guard let client = store.client(for: start) else { return early }
        async let show = client.item(showID)
        async let seasons = Copies.shared.seasons(ofShow: showID, on: start.server)
        async let episodes = Copies.shared.episodes(ofShow: showID, on: start.server)
        return Loaded(show: try await show ?? early.show, seasons: (try? await seasons) ?? [], episodes: try await episodes)
    }
    static func ahead(_ start: Item) async -> [PicturesAhead.Wanted?] {
        let page = ShowPage(start: start)
        guard let all = try? await page.load() else { return [] }
        LastSeen.shared.expect(all, for: [start.server ?? "", page.showID])
        let covers = all.seasons.filter { $0.index != 0 }
        return [all.show.posterImage.map { .init(path: $0, size: 640) }, all.show.backdropImage.map { .init(path: $0, size: 1920) }]
            + (covers.count > 1 ? covers.prefix(8).map { Card.picture(season($0, of: all.show, episodes: all.episodes)) } : all.episodes.prefix(8).map(EpisodeRow.picture))
    }

    private var showID: String { start.showID ?? start.ratingKey }
    private var early: Loaded {
        var show = start
        if start.kind != .show { show = Item(kind: .show, ratingKey: showID, key: "", title: start.showName, thumb: start.showThumb ?? start.thumb, art: start.showArt ?? start.art, server: start.server, isPartial: true) }
        return Loaded(show: show, seasons: [], episodes: [])
    }

    var body: some View {
        Loading(id: [start.server ?? "", showID], early: early) { try await load() } content: { loaded in
            let show = store.fresh(Self.counted(loaded.show, loaded.episodes)), episodes = loaded.episodes.map(store.fresh)
            let next = Self.upNext(episodes)
            let numbers = Array(Set(episodes.map { $0.parentIndex ?? 1 })).sorted { ($0 == 0 ? 999 : $0) < ($1 == 0 ? 999 : $1) }
            let shown = season ?? initialSeason(next, numbers)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    DetailHeader(item: show, title: show.title, line: line(show, numbers), facts: ratingFacts(show), badges: formatBadges(next?.best)) { buttons(show, next, episodes) }
                        .padding(.horizontal, pageMargin)
                    if let summary = show.summary, !summary.isEmpty { Summary(text: summary, lines: 3, title: show.title, picture: show.posterImage).padding(.horizontal, pageMargin).modifier(AfterCover()) }
                    // Several seasons: their covers, each leading to its own page. One season: its episodes right here.
                    // Specials aren't a season: they come after, as episodes of their own, not as one more cover that looks just like the rest.
                    let regular = loaded.seasons.filter { $0.index != 0 }
                    let specials = episodes.filter { $0.parentIndex == 0 }
                    if numbers.filter({ $0 != 0 }).count > 1, !regular.isEmpty {
                        Shelf(title: L("\(regular.count) Seasons"), items: regular.map { store.fresh(Self.season($0, of: show, episodes: episodes)) }, sort: .own, subtitle: { season in
                            let count = episodes.filter { ($0.parentIndex ?? 1) == season.index }.count, left = episodes.filter { ($0.parentIndex ?? 1) == season.index && !$0.isWatched }.count
                            return [Self.began(season, episodes).map { String($0.prefix(4)) }, left > 0 && left < count && !Self.isNarrow ? L("\(left) of \(count) left") : L(count, "\(count) episode", "\(count) episodes")].compactMap { $0 }.joined(separator: " · ")
                        })
                        .modifier(AfterCover())
                        if !specials.isEmpty {
                            Shelf(title: L("Specials"), items: specials.map(store.fresh), all: specials.map(store.fresh), sort: .own, style: .episodes)
                        }
                    } else if !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                if numbers.count > 1 {
                                    SeasonPicker(numbers: numbers, seasons: loaded.seasons, selection: shown) { n in withAnimation(.smooth(duration: 0.3)) { season = n } }
                                } else {
                                    Text(numbers.first == 0 ? "Specials" : "Episodes").font(.system(size: 19, weight: .bold))
                                }
                                Spacer(minLength: 0)
                                EpisodeLayoutSwitch()
                            }
                            EpisodeList(episodes: episodes.filter { ($0.parentIndex ?? 1) == shown }, next: next)
                                .id(shown)
                                .transition(.opacity)
                        }
                        .padding(.horizontal, pageMargin)
                        .modifier(AfterCover())
                    }
                    if !show.cast.isEmpty { CastRow(people: Array(show.cast.prefix(30)), server: show.server) }
                    if !extras.isEmpty { ExtrasShelf(of: show, extras: extras).transition(.opacity.animation(.easeOut(duration: 0.25))) }
                    if !similar.isEmpty { Shelf(title: L("More Like This"), items: similar.map(store.fresh)) }
                    DetailsGrid(rows: details(show)).padding(.horizontal, pageMargin)
                }
                .padding(.bottom, 32)
                .background(alignment: .top) { Backdrop(path: show.backdropImage).ignoresSafeArea(edges: .top) }
                .holdsPlace()
            }
            .task(id: [show.id, show.guid ?? ""]) {
                // Asked again once the whole show is here: only then its number at Plex is known.
                guard let client = store.client(for: start) else { return }
                async let more = ExtraVideos.load(show)
                if similar.isEmpty {
                    let found = await store.onlyOn((try? await client.similar(showID)) ?? [])
                    withAnimation(.smooth(duration: 0.3)) { similar = found }
                }
                let found = await more
                if extras != found, !Task.isCancelled { withAnimation(.smooth(duration: 0.3)) { extras = found } }
            }
        }
    }

    /// On iPhone's covers there's no room for more than the year and the episodes. How many are left stands on the cover itself.
    private static var isNarrow: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }
    /// When a season began, as year-month-day or only the year: with its first episode, whatever order they lie in. Plex says nothing about it at the season itself.
    static func began(_ season: Item, _ episodes: [Item]) -> String? {
        let own = episodes.filter { season.index == nil || ($0.parentIndex ?? season.index) == season.index }
        return own.compactMap(\.released).filter { $0.count >= 4 }.min() ?? season.released ?? own.compactMap(\.year).min().map(String.init) ?? season.year.map(String.init)
    }

    /// A season as the list of seasons has it, with what a cover needs from its show and episodes.
    static func season(_ season: Item, of show: Item, episodes: [Item]) -> Item {
        var season = season
        let own = episodes.filter { ($0.parentIndex ?? 1) == season.index }
        if season.leafCount == nil { season.leafCount = own.count }
        if season.released == nil { season.released = began(season, own) }
        season.viewedLeafCount = own.filter(\.isWatched).count
        if season.showThumb == nil { season.showThumb = show.thumb }
        if season.showArt == nil { season.showArt = show.art }
        if season.parentTitle == nil { season.parentTitle = show.title }
        if season.parentRatingKey == nil { season.parentRatingKey = show.ratingKey }
        if season.server == nil { season.server = show.server }
        return season
    }

    /// Where you are in a show, or in one of its seasons.
    static func upNext(_ episodes: [Item]) -> Item? { Rewatch.shared.place(in: episodes) }
    /// The show as its server counts it, without the specials.
    private static func counted(_ show: Item, _ episodes: [Item]) -> Item {
        var show = show
        let extra = episodes.filter { Order.isSpecial($0) && $0.server == show.server }
        show.setAside(extra.count, seen: extra.filter(\.isWatched).count)
        return show
    }

    private func initialSeason(_ next: Item?, _ numbers: [Int]) -> Int {
        if start.kind == .season, let n = start.index { return n }
        if start.kind == .episode, let n = start.parentIndex { return n }
        return next?.parentIndex ?? numbers.first { $0 > 0 } ?? numbers.first ?? 1
    }

    private func line(_ show: Item, _ seasons: [Int]) -> [String] {
        let count = seasons.filter { $0 > 0 }.count
        return [store.origin(of: show), show.year.map(String.init), show.contentRating, count > 0 ? L(count, "\(count) Season", "\(count) Seasons") : nil, show.genres.prefix(3).joined(separator: ", ")].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private func details(_ show: Item) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let studio = show.studio { rows.append((L("Network"), studio)) }
        if let leaves = show.leafCount { rows.append((L("Episodes"), (show.viewedLeafCount ?? 0) > 0 ? L("\(leaves), \(show.viewedLeafCount!) watched") : "\(leaves)")) }
        if !show.countries.isEmpty { rows.append((L("Country"), show.countries.joined(separator: ", "))) }
        if let original = show.originalTitle, original != show.title { rows.append((L("Original Title"), original)) }
        return rows
    }

    @ViewBuilder private func buttons(_ show: Item, _ next: Item?, _ episodes: [Item]) -> some View {
        if Platform.isPhone {
            PhoneActions(title: Self.verb(next, next?.episodeLabel), resuming: next?.progress != nil ? next : nil, item: show, ready: next != nil, shuffle: { Shuffle.begin(show) }) { Begin.play(show, episodes: episodes) } extra: { trailer }
        } else { allButtons(show, next, episodes) }
    }
    @ViewBuilder private var trailer: some View { TrailerEntry(extras: extras) }
    /// "Resume S2E5".
    static func verb(_ next: Item?, _ label: String?) -> String {
        guard let next else { return L("Play") }
        let again = next.isWatched && Rewatch.shared.next(of: next) != next.id
        guard let label = label?.replacingOccurrences(of: " · ", with: "") else { return next.progress != nil ? L("Resume") : again ? L("Play Again") : L("Play") }
        return next.progress != nil ? L("Resume \(label)") : again ? L("Play \(label) Again") : L("Play \(label)")
    }
    @ViewBuilder private func allButtons(_ show: Item, _ next: Item?, _ episodes: [Item]) -> some View {
        if let next {
            let resumes = next.progress != nil
            Button { Begin.play(show, episodes: episodes) } label: { PlayLabel(title: Self.verb(next, next.episodeLabel), symbol: "play.fill", resuming: resumes ? next : nil) }
                .buttonStyle(PrimaryButton()).fontWeight(.semibold)
                .tip(next.title)
        }
        ShuffleButton { Shuffle.begin(show) }
        WatchedButton(item: show)
        if Watchlist.shared.canHold(show) { WatchlistButton(item: show) }
        DownloadButton(item: show)
        TrailerButton(extras: extras)
        Menu { ItemMenu(item: show) } label: { Image(systemName: "ellipsis") }
            .menuButton().accessibilityLabel("More")
    }
}

/// One season: its cover and episodes, with the show a click away. Episodes open here too, at their season.
struct SeasonPage: View {
    let start: Item
    private var store: LibraryStore { .shared }

    private struct Loaded: Sendable { var season: Item; var episodes: [Item]; var siblings: [Item] }
    /// Another season, chosen with the arrows: the page stays and only what's different changes.
    @State private var turned: Loaded?
    /// All of the show's episodes.
    @State private var whole: [Item] = []
    @State private var aim: Item?
    @State private var turning: Task<Void, Never>?

    private func turn(to next: Item, from now: Loaded) {
        var next = next
        if next.server == nil { next.server = now.season.server }
        if next.showID == nil { next.parentRatingKey = now.season.showID }
        if next.showThumb == nil { next.showThumb = now.season.showThumb }
        if next.showArt == nil { next.showArt = now.season.showArt }
        guard next.ratingKey != (aim ?? now.season).ratingKey else { return }
        turning?.cancel()
        aim = next
        turning = Task {
            async let full = try? store.client(for: next)?.item(next.ratingKey)
            let episodes = (try? await Copies.shared.episodes(ofSeason: next)) ?? []
            var season = (await full ?? nil) ?? next
            if season.showThumb == nil { season.showThumb = next.showThumb }
            if season.showArt == nil { season.showArt = next.showArt }
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.5)) { turned = Loaded(season: season, episodes: episodes, siblings: now.siblings) }
        }
    }

    private var seasonID: String { start.kind == .season ? start.ratingKey : start.parentRatingKey ?? start.ratingKey }
    private var early: Loaded {
        Loaded(season: start.kind == .episode ? Self.season(of: start) : start, episodes: [], siblings: [])
    }
    private func load() async throws -> Loaded {
        guard let client = store.client(for: start) else { return early }
        async let season = client.item(seasonID)
        async let episodes = Copies.shared.episodes(ofSeason: early.season)
        var found = try await season ?? early.season
        if found.showThumb == nil { found.showThumb = early.season.showThumb }
        if found.showArt == nil { found.showArt = start.showArt }
        var siblings: [Item] = []
        if let show = found.showID { siblings = (try? await Copies.shared.seasons(ofShow: show, on: found.server ?? start.server)) ?? [] }
        return Loaded(season: found, episodes: try await episodes, siblings: siblings)
    }
    static func ahead(_ start: Item) async -> [PicturesAhead.Wanted?] {
        let page = SeasonPage(start: start)
        guard let all = try? await page.load() else { return [] }
        LastSeen.shared.expect(all, for: [start.server ?? "", page.seasonID])
        return [all.season.posterImage.map { .init(path: $0, size: 640) }, all.season.backdropImage.map { .init(path: $0, size: 1920) }] + all.episodes.prefix(8).map(EpisodeRow.picture)
    }
    static func season(of episode: Item) -> Item {
        var season = Item(kind: .season, ratingKey: episode.parentRatingKey ?? episode.ratingKey, key: "", title: episode.parentIndex.map(Item.season) ?? L("Season"), thumb: episode.seasonThumb, art: episode.showArt ?? episode.art, server: episode.server, isPartial: true)
        season.index = episode.parentIndex; season.parentTitle = episode.showName; season.parentRatingKey = episode.showID; season.showThumb = episode.showThumb
        return season
    }

    var body: some View {
        Loading(id: [start.server ?? "", seasonID], early: early) { try await load() } content: { first in
            let loaded = turned ?? first
            let episodes = loaded.episodes.map(store.fresh)
            let season = store.fresh(ShowPage.season(loaded.season, of: Item(kind: .show, ratingKey: loaded.season.showID ?? "", key: "", title: loaded.season.showName, server: loaded.season.server), episodes: episodes))
            let next = ShowPage.upNext(episodes.map { var e = $0; if e.parentIndex == nil { e.parentIndex = season.index }; return e }) ?? episodes.first
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    DetailHeader(item: season, title: season.title, subtitle: season.showName.isEmpty ? nil : (season.showName, { Navigator.shared.openShow(of: season) }), line: line(season, episodes), badges: formatBadges(next?.best)) { buttons(season, next, episodes) }
                        .padding(.horizontal, pageMargin)
                        .steps(loaded.siblings.count > 1 ? EpisodeSteps(current: aim ?? season, season: loaded.siblings.sorted { ($0.index ?? 0) < ($1.index ?? 0) }, noun: "season") { turn(to: $0, from: loaded) } : nil)
                    if let summary = season.summary, !summary.isEmpty { Summary(text: summary, lines: 3, title: "\(season.showName) · \(season.title)", picture: season.posterImage).padding(.horizontal, pageMargin).modifier(AfterCover()) }
                    if !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                Text(L(episodes.count, "\(episodes.count) Episode", "\(episodes.count) Episodes")).font(.system(size: 19, weight: .bold)).contentTransition(.numericText(value: Double(episodes.count)))
                                Spacer(minLength: 0)
                                EpisodeLayoutSwitch()
                            }
                            EpisodeList(episodes: episodes, next: episodes.count > 1 ? next : nil).id(loaded.season.ratingKey).transition(.opacity)
                        }
                        .padding(.horizontal, pageMargin)
                        .modifier(AfterCover())
                    }
                    let others = loaded.siblings.filter { $0.ratingKey != season.ratingKey }
                    if !others.isEmpty {
                        Shelf(title: L("More Seasons"), items: others.map { var s = $0; if s.showThumb == nil { s.showThumb = season.showThumb }; if s.server == nil { s.server = season.server }; if s.released == nil { s.released = ShowPage.began(s, whole) }; return store.fresh(s) }, sort: .own)
                    }
                }
                .padding(.bottom, 32)
                .background(alignment: .top) { Backdrop(path: season.backdropImage).ignoresSafeArea(edges: .top) }
                .holdsPlace()
            }
            .task(id: first.siblings.count) {
                if let next = ShowPage.upNext(first.episodes) { PagesAhead.shared.prepare(next) }
                // For the years of the other seasons.
                guard whole.isEmpty, first.siblings.count > 1, let show = first.season.showID else { return }
                whole = (try? await Copies.shared.episodes(ofShow: show, on: first.season.server ?? start.server)) ?? []
            }
        }
    }

    private func line(_ season: Item, _ episodes: [Item]) -> [String] {
        let minutes = Int(episodes.reduce(0) { $0 + $1.seconds } / 60)
        return [store.origin(of: season), ShowPage.began(season, episodes).map { began in SortOrder.date(began).map(PartDate.day) ?? String(began.prefix(4)) }, episodes.isEmpty ? nil : L(episodes.count, "\(episodes.count) Episode", "\(episodes.count) Episodes"), minutes > 0 ? Double(minutes * 60).spoken : nil].compactMap { $0 }
    }

    @ViewBuilder private func buttons(_ season: Item, _ next: Item?, _ episodes: [Item]) -> some View {
        if Platform.isPhone {
            PhoneActions(title: ShowPage.verb(next, next?.index.map { "E\($0)" }), resuming: next?.progress != nil ? next : nil, item: season, ready: next != nil, shuffle: { Shuffle.begin(season) }) {
                Begin.play(season, episodes: episodes.map { var e = $0; if e.parentIndex == nil { e.parentIndex = season.index }; return e })
            } extra: { }
        } else { allButtons(season, next, episodes) }
    }
    @ViewBuilder private func allButtons(_ season: Item, _ next: Item?, _ episodes: [Item]) -> some View {
        if let next {
            let resumes = next.progress != nil
            Button { Begin.play(season, episodes: episodes.map { var e = $0; if e.parentIndex == nil { e.parentIndex = season.index }; return e }) } label: { PlayLabel(title: ShowPage.verb(next, next.index.map { "E\($0)" }), symbol: "play.fill", resuming: resumes ? next : nil) }
                .buttonStyle(PrimaryButton()).fontWeight(.semibold)
                .tip(next.title)
        }
        ShuffleButton { Shuffle.begin(season) }
        WatchedButton(item: season)
        DownloadButton(item: season)
        Menu { ItemMenu(item: season) } label: { Image(systemName: "ellipsis") }
            .menuButton().accessibilityLabel("More")
    }
}

/// Seasons as tabs, or as a menu when there are too many for one line.
private struct SeasonPicker: View {
    let numbers: [Int]
    let seasons: [Item]
    let selection: Int
    let choose: (Int) -> Void

    private func title(_ n: Int) -> String {
        if let named = seasons.first(where: { $0.index == n })?.title, !named.isEmpty { return named }
        return Item.season(n)
    }

    var body: some View {
        if numbers.count <= 6 {
            SwitchTabs(options: numbers.map { ($0, title($0)) }, selection: selection, choose: choose).frame(maxWidth: CGFloat(numbers.count) * 108)
        } else {
            Menu {
                ForEach(numbers, id: \.self) { n in Toggle(title(n), isOn: Binding(get: { n == selection }, set: { _ in choose(n) })) }
            } label: {
                HStack(spacing: 6) { Text(title(selection)).font(.system(size: 19, weight: .bold)); Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary) }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
    }
}

/// An episode: its picture, number and title, how long, and what happens. Clicking plays it.
struct EpisodeRow: View {
    static func picture(_ episode: Item) -> PicturesAhead.Wanted? { (episode.stillImage ?? episode.stillFallback).map { .init(path: $0, size: Platform.isPhone ? 720 : 480) } }
    let episode: Item
    var isNext = false
    /// In the grid: picture on top, the words under it, its buttons on the picture.
    var tile = false
    @State private var hovering = AppInfo.pretendsHover
    private var extras: Extras { .shared }

    var body: some View {
        let hides = extras.hideSpoilers && !episode.isWatched && !hovering
        // The same three parts in both arrangements, so switching moves them instead of swapping one for another.
        let upright = tile || Platform.isPhone
        let layout = upright ? AnyLayout(VStackLayout(alignment: .leading, spacing: tile ? 9 : 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            picture(hides: hides)
                .frame(width: upright ? nil : 208)
                .overlay(alignment: .topTrailing) {
                    if tile { buttons(onPicture: true).padding(8).transition(.opacity) }
                }
                .morphs(episode.id, .picture)
            VStack(alignment: .leading, spacing: 4) {
                // The buttons sit beside the two lines of the heading and always have their room; the text below them has the whole width.
                HStack(alignment: .top, spacing: 10) {
                    heading.morphs(episode.id, .words).frame(maxWidth: .infinity, alignment: .leading)
                    if !tile { buttons(onPicture: false).morphs(episode.id).transition(.opacity) }
                }
                summary(hides: hides).padding(.top, 2).morphs(episode.id)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, upright ? 0 : 2)
        }
        .padding(.vertical, tile ? 8 : 10).padding(.horizontal, rowInset)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside }; PagesAhead.shared.pointer(on: episode, inside) }
        .onTapGesture { Haptics.tap(); Begin.play(episode) }
        .itemMenu { ItemMenu(item: episode) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Plays")
    }

    private func picture(hides: Bool) -> some View {
        Artwork(path: episode.stillImage, pixels: Platform.isPhone ? 720 : 480, shape: .rounded(8), symbol: "play.rectangle", aspect: 16 / 9, fallback: episode.stillFallback)
            .blur(radius: hides ? 14 : 0)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .overlay { PosterMarks(item: episode, radius: 8, wide: true) }
            .overlay {
                if hovering {
                    ZStack { Color.black.opacity(0.2); Image(systemName: "play.fill").font(.system(size: 15)).frame(width: 38, height: 38).glassEffect(.regular, in: .circle) }
                        .clipShape(.rect(cornerRadius: 8, style: .continuous)).transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text([episode.index.map { "\($0)." }, episode.title].compactMap { $0 }.joined(separator: " ")).font(.system(size: Platform.isPhone ? 16 : 14, weight: .semibold)).lineLimit(2)
                if isNext { Text("UP NEXT").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 2).overlay { Capsule().strokeBorder(.secondary.opacity(0.5), lineWidth: 0.8) }.fixedSize() }
            }
            Text(facts).font(.system(size: Platform.isPhone ? 13.5 : 12)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    @ViewBuilder private func summary(hides: Bool) -> some View {
        if let summary = episode.summary, !summary.isEmpty {
            Text(summary).font(.system(size: Platform.isPhone ? 14.5 : 12.5)).foregroundStyle(.primary.opacity(0.75)).lineLimit(tile ? 2 : 3).lineSpacing(1.5)
                .blur(radius: hides ? 4 : 0)
        }
    }

    private func buttons(onPicture: Bool) -> some View {
        // Its place is kept while it's not there: nothing beside it moves as the pointer comes and goes.
        // On a picture without a pointer, only once it's watched: a mark there already looks like one. The menu has it as well.
        let shown = hovering || episode.isTicked || (Platform.hasTouch && !onPicture)
        return HStack(spacing: Platform.isPhone && !onPicture ? 8 : 6) {
            watchedButton(onPicture: onPicture).opacity(shown ? 1 : 0).allowsHitTesting(shown)
            infoButton
        }
    }

    private func watchedButton(onPicture: Bool) -> some View {
        Button { Haptics.pick(); LibraryStore.shared.setWatched(episode, !episode.isTicked) } label: {
            Group {
                if onPicture {
                    // Not watched yet: an empty ring, as in the rows. The check is only there when it's true.
                    Image(systemName: episode.isTicked ? "checkmark" : "circle").font(.system(size: Platform.isPhone ? 14 : episode.isTicked ? 12 : 13, weight: .bold)).foregroundStyle(episode.isTicked ? Color.black : Color.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: Platform.isPhone ? 36 : 30, height: Platform.isPhone ? 36 : 30)
                        .background { Circle().fill(.white).opacity(episode.isTicked ? 1 : 0) }
                        .glassEffect(.regular.interactive(), in: .circle)
                } else {
                    Image(systemName: episode.isTicked ? "checkmark.circle.fill" : "circle").font(.system(size: Platform.isPhone ? 21 : 17)).foregroundStyle(.secondary)
                        .frame(width: Platform.isPhone ? 36 : 30, height: Platform.isPhone ? 36 : 30)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(FeltButton())
        .tip(episode.isTicked ? L("Mark as unwatched") : L("Mark as watched"))
        .accessibilityLabel(episode.isTicked ? "Mark as unwatched" : "Mark as watched")
    }

    /// Its own page: guests, writers, the file. Always there, in glass, as everything else on the row plays.
    private var infoButton: some View {
        Button { Haptics.tap(); Navigator.shared.open(episode) } label: {
            Image(systemName: "info").font(.system(size: Platform.isPhone ? 15 : 12.5, weight: .bold))
                .foregroundStyle(hovering || Platform.hasTouch ? .primary : .secondary)
                .frame(width: Platform.isPhone ? 36 : 30, height: Platform.isPhone ? 36 : 30)
                .contentShape(Circle())
        }
        .buttonStyle(FeltButton())
        .glassEffect(.regular.interactive(), in: .circle)
        .tip(L("Episode details"))
        .accessibilityLabel("Episode details")
    }

    private var facts: String {
        var bits: [String] = []
        if episode.seconds > 0 {
            if let resume = episode.resumeSeconds { bits.append(L("\(Int(((episode.seconds - resume) / 60).rounded(.up))) min left")) } else { bits.append(episode.seconds.spoken) }
        }
        if let aired = episode.released.flatMap(SortOrder.date) { bits.append(PartDate.day(aired)) }
        if let mine = Mine.fact(episode) { bits.append(mine) }
        return bits.joined(separator: " · ")
    }
}

// MARK: - Collections and people

struct CollectionPage: View {
    let item: Item
    @AppStorage("sort.collection") private var order = Sorting(.released)
    @Environment(\.found) private var find
    private var store: LibraryStore { .shared }

    var body: some View {
        Findable(prompt: L("Find in Collection")) {
            Loading(id: [item.id, "\(store.libraryRevision)"], early: []) {
                await store.onlyOn(try await store.client(for: item)?.collectionItems(item.ratingKey) ?? [])
            } content: { loaded in
                let items = loaded.map(store.fresh)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        DetailHeader(item: item, title: item.title, line: [(items.isEmpty ? item.leafCount : items.count).map { L($0, "\($0) item", "\($0) items") }].compactMap { $0 }) {
                            if let first = items.first(where: { !$0.isWatched }) ?? items.first {
                                Button { Begin.play(first) } label: { PlayLabel(title: L("Play"), symbol: "play.fill") }.buttonStyle(PrimaryButton()).fontWeight(.semibold).tip(first.title)
                                if items.count > 1 { ShuffleButton { Shuffle.begin(item.title, items) } }
                            }
                        }
                        if let summary = item.summary, !summary.isEmpty { Summary(text: summary, lines: 3, title: item.title, picture: item.posterImage) }
                        CollectionGrid(items: items, order: $order)
                    }
                    .pagePadding()
                    .background(alignment: .top) { Backdrop(path: item.backdropImage ?? items.first?.backdropImage).ignoresSafeArea(edges: .top).padding(.horizontal, -pageMargin) }
                }
            }
        }
    }
}

private struct CollectionGrid: View {
    let items: [Item]
    @Binding var order: Sorting
    /// Goes with the page: the next collection is another one.
    @State private var filter = PartFilter()
    @Environment(\.found) private var find
    var body: some View {
        let found = filter.apply(items).found(by: find)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("In This Collection").font(.system(size: 19, weight: .bold))
                Spacer()
                ArrangeControls(order: $order, options: SortOrder.options(for: .movie), filter: items.count > 1 ? $filter : nil, items: items)
            }
            PartFilterChips(filter: $filter, kit: FilmFilter.kit)
            if found.isEmpty, !find.isEmpty { NothingFound(text: find) } else if found.isEmpty, !filter.isEmpty { NothingFits(filter: $filter) }
            let _ = Extras.shared.mine
            Covers(items: order.sort(found)).environment(\.sortedBy, order.usable.order)
        }
        .modifier(AfterCover())
    }
}

/// Someone in the cast or crew: who they are, what of theirs is in your libraries, and, with Seerr, everything they made.
/// The picture and the name are there as the page opens; all else comes in at once, in the places kept for it, instead of piece by piece
/// with everything below moving each time.
struct PersonPage: View {
    let person: Person
    let server: String?
    private var store: LibraryStore { .shared }
    /// What took too long to be waited for.
    @State private var late: Found.Rest?

    struct Found: Sendable {
        /// From The Movie Database, and shows they're only a guest in: the first episode with them, and how many.
        struct Rest: Sendable { var about: SeerrPerson?; var guests: [Guest] = [] }
        struct Guest: Sendable { let episode: Item; let count: Int }
        var items: [Item] = []
        var rest: Rest?
        /// Nothing asked yet.
        var isEarly = false
    }

    var body: some View {
        Loading(id: [server ?? "", person.id], early: Found(isEarly: true)) { try await find() } content: { found in
            let items = found.items.map(store.fresh), rest = found.rest ?? late, about = rest?.about, guests = rest?.guests ?? []
            let films = items.filter { $0.kind != .show }, shows = items.filter { $0.kind == .show }
            let episodes = episodeCounts(about)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    PersonHeader(person: person, server: server, about: about, items: items, count: found.isEarly ? nil : items.count + guests.count, waits: found.isEarly && Seerr.shared.isLinked)
                        .padding(.horizontal, pageMargin)
                    if found.isEarly { WaitingShelf() } else {
                        VStack(alignment: .leading, spacing: 30) {
                            if !films.isEmpty { Shelf(title: L("Films"), items: films, sort: .released) }
                            if !shows.isEmpty {
                                Shelf(title: L("Shows"), items: shows, sort: .released, subtitle: { show in
                                    show.tmdb.flatMap { episodes["tv\($0)"] }.map { L($0, "\($0) episode", "\($0) episodes") }
                                })
                            }
                            if !guests.isEmpty {
                                // Straight to the first episode with them in it.
                                Shelf(title: L("Guest Appearances"), items: guests.map { store.fresh($0.episode) }, sort: .own, style: .wide).transition(.opacity)
                            }
                            if items.isEmpty, guests.isEmpty, rest != nil {
                                Text("Nothing with \(person.name) in your libraries.").foregroundStyle(.secondary).padding(.horizontal, pageMargin)
                            }
                            if let about, !about.credits.isEmpty {
                                Filmography(credits: about.credits, main: about.department, library: Self.library)
                                    .padding(.horizontal, pageMargin).transition(.opacity)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.bottom, 32)
                // Across the top, a scene from the best known of what they're in; nothing of theirs at hand, a wash of colour from their name.
                // Neither before it's known which: the one would only make way for the other.
                .background(alignment: .top) {
                    if let scene = items.filter({ $0.backdropImage != nil }).max(by: { ($0.audienceRating ?? $0.rating ?? 0) < ($1.audienceRating ?? $1.rating ?? 0) })?.backdropImage {
                        Backdrop(path: scene, height: Platform.isPhone ? 420 : 520).ignoresSafeArea(edges: .top).transition(.opacity.animation(.easeOut(duration: 0.45)))
                    } else if !found.isEarly {
                        // From behind the title bar down, as the pictures are: it began below it, with a hard edge.
                        let above: CGFloat = Platform.isTouch ? 170 : 70
                        NameWash(name: person.name).frame(height: (Platform.isPhone ? 420 : 520) + above).padding(.top, -above).modifier(ScrollDepth(kind: .picture(height: 520))).transition(.opacity.animation(.easeOut(duration: 0.45)))
                    }
                }
            }
            .task(id: "\(person.id) \(found.isEarly) \(found.rest == nil)") {
                guard !found.isEarly, found.rest == nil, late == nil else { return }
                let answer = await self.rest(found.items)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.3)) { late = answer }
            }
        }
    }

    /// All of it, as long as it comes in good time.
    private func find() async throws -> Found {
        guard let client = store.client(server) else { throw URLError(.notConnectedToInternet) }
        // And what your lists know of them by name: a director who also acts has another number for each, and some have none.
        let listed = Self.listed(person.name, on: server)
        let answer = await store.onlyOn(try await client.filmography(person))
        var seen = Set<String>(), items: [Item] = []
        for one in Copies.shared.once(answer + listed) where seen.insert(one.id).inserted { items.append(one) }
        items.sort { ($0.year ?? 0) > ($1.year ?? 0) }
        // From disk, there's nothing yet to say about them: the server isn't far behind, and then it's all there at once.
        if AnswerCache.only, Seerr.shared.isLinked, Self.known[person.name] == nil { throw URLError(.cannotLoadFromNetwork) }
        let all = items
        return Found(items: all, rest: await first(within: 1.6) { await self.rest(all) })
    }

    /// What your lists have with them, by name.
    static func listed(_ name: String, on server: String?) -> [Item] {
        let store = LibraryStore.shared
        func isTheirs(_ item: Item) -> Bool {
            guard item.kind == .movie || item.kind == .show else { return false }
            return item.directors.contains(name) || item.writers.contains(name) || item.cast.contains { $0.name == name }
        }
        return store.shown.filter { store.isMerging || $0.server == server }.flatMap { (store.items($0) ?? []).filter(isTheirs) }
    }

    /// What The Movie Database said about someone, or that it knows nobody of that name.
    private static var known: [String: SeerrPerson?] = [:]

    /// Asked once per run. What's in your libraries tells people of the same name apart.
    static func who(_ name: String, making items: [Item]) async throws -> SeerrPerson? {
        if let known = known[name] { return known }
        let mine = Set(items.compactMap { i in i.tmdb.map { (i.kind == .movie ? "movie" : "tv") + String($0) } })
        let answer = try await Seerr.shared.person(named: name, making: mine)
        if known.count > 60 { known = [:] }
        known[name] = .some(answer)
        return answer
    }

    private func rest(_ items: [Item]) async -> Found.Rest {
        async let episodes = store.onlyOn((try? await store.client(server)?.appearances(person)) ?? [])
        async let details: SeerrPerson? = {
            guard Seerr.shared.isLinked else { return nil }
            return (try? await Self.who(person.name, making: items)) ?? nil
        }()
        let (found, info) = await (episodes, details)
        // One card per show, at the first episode with them; not the shows they're a regular in.
        let regulars = Set(items.filter { $0.kind == .show }.map(\.ratingKey))
        var byShow: [String: [Item]] = [:]
        for e in found where e.kind == .episode { if let show = e.showID, !regulars.contains(show) { byShow[show, default: []].append(e) } }
        let firsts = byShow.values.compactMap { list -> Found.Guest? in
            guard let first = list.min(by: { ($0.parentIndex ?? 0, $0.index ?? 0) < ($1.parentIndex ?? 0, $1.index ?? 0) }) else { return nil }
            return .init(episode: first, count: list.count)
        }
        .sorted { ($0.episode.year ?? 0, $0.episode.id) > ($1.episode.year ?? 0, $1.episode.id) }
        return .init(about: info, guests: firsts)
    }

    /// From The Movie Database: how many episodes of each show.
    private func episodeCounts(_ about: SeerrPerson?) -> [String: Int] {
        Dictionary((about?.credits ?? []).filter { $0.department == "Acting" && $0.title.kind == .tv }.compactMap { c in c.episodes.map { (c.title.id, $0) } }, uniquingKeysWith: max)
    }

    /// Every film and show in your libraries, by its id in The Movie Database.
    static var library: [String: Item] {
        var found: [String: Item] = [:]
        for list in LibraryStore.shared.lists.values {
            for item in list where item.kind == .movie || item.kind == .show {
                guard let tmdb = item.tmdb else { continue }
                let key = (item.kind == .movie ? "movie" : "tv") + String(tmdb)
                if found[key] == nil { found[key] = item }
            }
        }
        return found
    }
}

/// The place of a shelf that's on its way. Not for one that's there in a blink.
private struct WaitingShelf: View {
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var visible = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Capsule().frame(width: 110, height: 14)
            HStack(alignment: .top, spacing: 18) {
                ForEach(0..<8, id: \.self) { _ in RoundedRectangle(cornerRadius: 10, style: .continuous).frame(width: size.shelf, height: size.shelf * 1.5) }
            }
            .fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, pageMargin).clipped()
        .foregroundStyle(.quaternary.opacity(0.5))
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(false).accessibilityHidden(true)
        .task { try? await Task.sleep(for: .milliseconds(350)); withAnimation(.easeOut(duration: 0.3)) { visible = true } }
    }
}

/// The picture, the name, and what there is to know.
private struct PersonHeader: View {
    let person: Person
    let server: String?
    let about: SeerrPerson?
    let items: [Item]
    /// Not known yet: nil.
    let count: Int?
    /// More about them is on its way: its place is kept.
    var waits = false

    var body: some View {
        let phone = Platform.isPhone
        let plex = person.thumb.map { $0.hasPrefix("http") ? $0 : (server ?? "") + "|" + $0 + "#square" }
        let photo = Artwork(path: plex ?? SeerrTitle.image(about?.photo, wide: false), pixels: 480, shape: .circle, symbol: "person.fill", aspect: 1)
            .frame(width: phone ? 120 : 156, height: phone ? 120 : 156)
            .shadow(color: .black.opacity(0.3), radius: 14, y: 7)
        Group {
            if phone {
                VStack(spacing: 14) {
                    photo
                    VStack(spacing: 6) { names(center: true) }.multilineTextAlignment(.center)
                    buttons
                    biography.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
            } else {
                HStack(alignment: .top, spacing: 30) {
                    photo
                    VStack(alignment: .leading, spacing: 8) {
                        names(center: false)
                        buttons.padding(.vertical, 4)
                        biography.frame(maxWidth: 680, alignment: .leading).padding(.top, 4)
                    }
                    .padding(.top, 18)
                    Spacer(minLength: 0)
                }
                .padding(.top, 18)
            }
        }
    }

    /// Always there, so nothing below moves once it's known what they made.
    private var buttons: some View {
        HStack(spacing: 10) {
            ShuffleButton { Shuffle.begin(person.name, items) }.disabled(items.isEmpty).opacity(items.isEmpty ? 0.45 : 1).animation(.smooth(duration: 0.25), value: items.isEmpty)
            Menu { PersonMenu(person: person, server: server, about: about) } label: { Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)) }
                .menuButton().tip(L("More")).accessibilityLabel("More")
        }
    }

    @ViewBuilder private func names(center: Bool) -> some View {
        // As it was in the list you came from, also when it's spelled another way elsewhere.
        Text(person.name).font(.system(size: Platform.isPhone ? 28 : 36, weight: .bold)).tracking(-0.4).textSelection(.enabled)
        let facts = facts
        if !facts.isEmpty || waits {
            Text(waits ? " " : facts.joined(separator: " · ")).font(.system(size: Platform.isPhone ? 14 : 13.5, weight: .medium)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
        }
        Group {
            if let count { Text(count == 1 ? "1 film or show in your libraries" : count == 0 ? "Nothing in your libraries" : "\(count) films and shows in your libraries") } else { Text(verbatim: " ") }
        }
        .font(.system(size: 12.5)).foregroundStyle(.tertiary).contentTransition(.opacity)
    }

    private var facts: [String] {
        guard let about else { return [] }
        var bits: [String] = []
        if let job = about.department { bits.append(SeerrPerson.title(job)) }
        if let born = about.birthday.map(PartDate.day) {
            var text = about.place.map { L("Born \(born) in \($0)") } ?? L("Born \(born)")
            if about.deathday == nil, let age = about.age { text += " (\(age))" }
            bits.append(text)
        } else if let place = about.place { bits.append(L("From \(place)")) }
        if let died = about.deathday.map(PartDate.day) { bits.append(about.age.map { L("Died \(died), aged \($0)") } ?? L("Died \(died)")) }
        return bits
    }

    @ViewBuilder private var biography: some View {
        if let text = about?.biography {
            let plex = person.thumb.map { $0.hasPrefix("http") ? $0 : (server ?? "") + "|" + $0 + "#square" }
            Summary(text: text, lines: 4, title: about?.name ?? person.name, picture: plex ?? SeerrTitle.image(about?.photo, wide: false), round: true)
                .transition(.opacity)
        } else if waits {
            // As tall as most turn out: four lines and the way to the rest.
            Text(verbatim: "\n\n\n").font(.system(size: 14)).lineSpacing(3).padding(.bottom, 25).accessibilityHidden(true)
        }
    }
}

/// What there is to do with someone: behind the three dots on their page, and in the menu of their picture.
struct PersonMenu: View {
    let person: Person
    let server: String?
    /// What's known already.
    var about: SeerrPerson?
    /// Not on their own page: there's a way to it, and their titles can be shuffled from here.
    var opens = false

    var body: some View {
        if opens {
            let items = PersonPage.listed(person.name, on: server)
            Button("Show Films and Shows", systemImage: "person.crop.circle") { Navigator.shared.open(.person(person, server: server)) }
            Button("Shuffle", systemImage: "shuffle") { Shuffle.begin(person.name, items) }.disabled(items.isEmpty)
        }
        Section {
            if Seerr.shared.isLinked {
                let missing = about.map { Set(RequestMany.missing($0.credits, nil).map(\.title.id)).count }
                Button(missing.map { $0 == 0 ? L("Nothing Missing") : L("Request What’s Missing (\($0))…") } ?? L("Request What’s Missing…"), systemImage: "plus.circle") {
                    Navigator.shared.requesting = .init(person: person, server: server)
                }
                .disabled(missing == 0)
            } else {
                Button("Link Seerr to Request…", systemImage: "plus.circle") { Seerr.openSettings() }
            }
        }
        if let about, let page = URL(string: "https://www.themoviedb.org/person/\(about.tmdb)") {
            Section { Link(destination: page) { Label("Open in The Movie Database", systemImage: "safari") } }
        }
    }
}

/// Two soft colours of their own, picked from the name, running out down the page: someone without a picture still gets a place of their own.
struct NameWash: View {
    let name: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let seed = name.unicodeScalars.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1.value) }
        let a = Double(seed % 360) / 360, b = (a + 0.12 + Double((seed >> 9) % 20) / 100).truncatingRemainder(dividingBy: 1)
        ZStack {
            RadialGradient(colors: [Color(hue: a, saturation: 0.55, brightness: 0.55), .clear], center: .init(x: 0.18, y: 0.1), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(hue: b, saturation: 0.5, brightness: 0.5), .clear], center: .init(x: 0.85, y: 0.25), startRadius: 0, endRadius: 600)
        }
        .opacity(scheme == .dark ? 0.55 : 0.35)
        .mask { LinearGradient(stops: (0...10).map { i in let x = Double(i) / 10; return .init(color: .black.opacity(1 - x * x * (3 - 2 * x)), location: x) }, startPoint: .top, endPoint: .bottom) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Everything they made, by what they did: one tab each, newest first, what's in your library in bold.
private struct Filmography: View {
    let credits: [SeerrCredit]
    let main: String?
    let library: [String: Item]
    @State private var tab: String?
    @Namespace private var space

    private var groups: [(name: String, credits: [SeerrCredit])] {
        let grouped = Dictionary(grouping: credits, by: \.department)
        let order = ["Acting", "Appearances", "Directing", "Writing", "Creator", "Production", "Sound", "Camera", "Editing", "Art", "Costume & Make-Up", "Visual Effects", "Lighting", "Crew"]
        let names = grouped.keys.sorted { a, b in
            if a == main { return true }
            if b == main { return false }
            return (order.firstIndex(of: a) ?? order.count, a) < (order.firstIndex(of: b) ?? order.count, b)
        }
        return names.map { name in
            (name, grouped[name, default: []].sorted { a, b in
                // Not out yet first, as they're the newest.
                (a.title.year ?? 9999, a.title.title) > (b.title.year ?? 9999, b.title.title)
            })
        }
    }

    var body: some View {
        let groups = groups
        let chosen = groups.first { $0.name == tab } ?? groups.first
        VStack(alignment: .leading, spacing: 12) {
            Text("Filmography").font(.system(size: 19, weight: .bold))
            if groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(groups, id: \.name) { group in
                            let on = group.name == chosen?.name
                            Button { Haptics.pick(); withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) { tab = group.name } } label: {
                                HStack(spacing: 5) {
                                    Text(SeerrPerson.title(group.name)).fontWeight(on ? .semibold : .medium)
                                    Text("\(group.credits.count)").foregroundStyle(on ? .secondary : .tertiary).monospacedDigit()
                                }
                                .font(.system(size: Platform.isPhone ? 15 : 13))
                                .padding(.horizontal, 12)
                                .frame(height: Platform.isPhone ? 36 : 28)
                                .background { if on { Capsule().fill(.primary.opacity(0.12)).matchedGeometryEffect(id: "tab", in: space) } }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(FeltButton())
                            .foregroundStyle(on ? .primary : .secondary)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                .scrollClipDisabled()
            }
            if let chosen {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chosen.credits.enumerated()), id: \.element.id) { i, credit in
                        let year = credit.title.year
                        CreditRow(credit: credit, item: library[credit.title.id], showsYear: i == 0 || chosen.credits[i - 1].title.year != year)
                    }
                }
                .padding(.horizontal, -rowInset)
                .id(chosen.name)
                .transition(.opacity)
            }
        }
    }
}

private struct CreditRow: View {
    let credit: SeerrCredit
    let item: Item?
    let showsYear: Bool
    @State private var hovering = false

    var body: some View {
        let phone = Platform.isPhone
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(showsYear ? credit.title.year.map(String.init) ?? L("Soon") : "")
                    .foregroundStyle(.secondary).monospacedDigit()
                    .frame(width: phone ? 44 : 40, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(credit.title.title).fontWeight(item != nil ? .semibold : .regular).lineLimit(2)
                    let detail = detail
                    if !detail.isEmpty { Text(detail).font(.system(size: phone ? 13.5 : 12)).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 8)
                if item != nil {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: phone ? 15 : 13)).foregroundStyle(.secondary).accessibilityLabel("In your library")
                } else if let label = credit.title.status.label {
                    Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2).overlay { Capsule().strokeBorder(.secondary.opacity(0.5), lineWidth: 0.8) }
                }
                Text(credit.title.kind == .tv ? "Show" : "Film").font(.system(size: phone ? 12.5 : 11.5)).foregroundStyle(.tertiary).frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: phone ? 15.5 : 13.5))
            .padding(.vertical, phone ? 10 : 7)
            .padding(.horizontal, rowInset)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hovering ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
    }

    private var detail: String {
        var bits: [String] = []
        if !credit.roles.isEmpty { bits.append(credit.department == "Acting" ? L("as \(credit.roles.prefix(3).joined(separator: ", "))") : credit.roles.prefix(3).joined(separator: ", ")) }
        if let n = credit.episodes, n > 0, credit.title.kind == .tv { bits.append(L(n, "\(n) episode", "\(n) episodes")) }
        return bits.joined(separator: " · ")
    }

    private func open() {
        Haptics.tap()
        if let item { Navigator.shared.open(item) } else { Navigator.shared.open(.request(credit.title)) }
    }
}

// MARK: - Episode pages

/// A season's episodes as rows or as a grid of tiles, switched in one move: each episode glides to its new place.
struct EpisodeList: View {
    let episodes: [Item]
    var next: Item?
    @AppStorage("episodeGrid") private var grid = false

    var body: some View {
        // Long seasons stay lazy: hundreds of episodes laid out at once would hold up the page.
        let long = episodes.count > 40
        Morphing(grid) {
            if long { LazyVStack(spacing: 0) { rows(false) } } else { VStack(spacing: 0) { rows(false) } }
        } second: {
            if long {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: TileGrid.usual, maximum: TileGrid.usual * 1.6), spacing: TileGrid.gap, alignment: .top)], alignment: .leading, spacing: 6) { rows(true) }
            } else { TileGrid(tile: TileGrid.usual) { rows(true) } }
        }
        .padding(.horizontal, -rowInset)
    }
    private func rows(_ tile: Bool) -> some View { ForEach(episodes) { EpisodeRow(episode: $0, isNext: $0.id == next?.id, tile: tile) } }
}

/// Rows or tiles, beside a list's heading.
struct EpisodeLayoutSwitch: View {
    @AppStorage private var grid: Bool
    @Namespace private var space
    /// Each page that has one remembers its own.
    init(key: String = "episodeGrid") { _grid = AppStorage(wrappedValue: false, key) }
    var body: some View {
        HStack(spacing: 2) {
            option(false, "list.bullet", L("Rows"))
            option(true, "square.grid.2x2", L("Grid"))
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
    }

    private func option(_ value: Bool, _ symbol: String, _ name: String) -> some View {
        let on = grid == value
        return Button {
            guard !on else { return }
            Haptics.pick()
            withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) { grid = value }
        } label: {
            Image(systemName: symbol).font(.system(size: Platform.isPhone ? 15 : 12.5, weight: .semibold))
                .foregroundStyle(on ? .primary : .secondary)
                .frame(width: Platform.isPhone ? 40 : 32, height: Platform.isPhone ? 32 : 24)
                .background { if on { Capsule().fill(.primary.opacity(0.13)).matchedGeometryEffect(id: "on", in: space) } }
                .contentShape(Capsule())
        }
        .buttonStyle(FeltButton())
        .tip(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Tiles in as many columns as fit, each row as tall as its tallest.
struct TileGrid: Layout {
    /// The narrowest a tile gets: on a phone two fit across.
    var tile: CGFloat = 250
    static let gap: CGFloat = 14
    @MainActor static var usual: CGFloat { Platform.isPhone ? 160 : 250 }

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        let count = max(1, Int((width + Self.gap) / (tile + Self.gap)))
        return (count, (width - Self.gap * CGFloat(count - 1)) / CGFloat(count))
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> (column: CGFloat, count: Int, heights: [CGFloat]) {
        let (count, column) = columns(width)
        var heights: [CGFloat] = []
        for start in stride(from: 0, to: subviews.count, by: count) {
            let row = subviews[start..<min(start + count, subviews.count)]
            heights.append(row.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0)
        }
        return (column, count, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 900
        let r = rows(subviews, width: width)
        return CGSize(width: width, height: r.heights.reduce(0, +) + 6 * CGFloat(max(0, r.heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = rows(subviews, width: bounds.width)
        var y = bounds.minY
        for (i, view) in subviews.enumerated() {
            let row = i / r.count, column = i % r.count
            if column == 0, row > 0 { y += r.heights[row - 1] + 6 }
            view.place(at: CGPoint(x: bounds.minX + CGFloat(column) * (r.column + Self.gap), y: y), proposal: ProposedViewSize(width: r.column, height: nil))
        }
    }
}


/// What it is and what the file holds, side by side where there's room.
struct DetailColumns: View {
    let about: [(String, String)]
    let file: [(String, String)]
    /// With these, everything about the file opens on a sheet of its own.
    var item: Item? = nil
    var media: Media? = nil
    @State private var technical = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 56) {
                    if !about.isEmpty { DetailsGrid(rows: about, title: String(localized: "about.title", defaultValue: "About")).fixedSize() }
                    if !file.isEmpty { DetailsGrid(rows: file, title: L("File")).fixedSize() }
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 26) {
                    if !about.isEmpty { DetailsGrid(rows: about, title: String(localized: "about.title", defaultValue: "About")) }
                    if !file.isEmpty { DetailsGrid(rows: file, title: L("File")) }
                }
            }
            if let item, let media, media.part != nil {
                Button { Haptics.tap(); technical = true } label: {
                    HStack(spacing: 4) { Text("All File Details"); Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.secondary) }
                        .font(.system(size: 13, weight: .semibold)).padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(FeltButton())
                .sheet(isPresented: $technical) { TechnicalDetails(item: item, media: media) }
            }
        }
    }
}

/// Everything known about a file and each of its tracks: for the curious, and for finding out why something won't play directly.
struct TechnicalDetails: View {
    let item: Item
    let media: Media
    @Environment(\.dismiss) private var dismiss

    private var sections: [(title: String, rows: [(String, String)])] {
        guard let part = media.part else { return [] }
        var out: [(String, [(String, String)])] = []
        var file: [(String, String)] = []
        if let name = part.file { file.append((L("Name"), (name as NSString).lastPathComponent)) }
        if let c = part.container ?? media.container { file.append((L("Container"), c.uppercased())) }
        if let size = part.size { file.append((L("Size"), ByteCountFormatter.string(fromByteCount: size, countStyle: .file))) }
        if let rate = media.bitrate { file.append((L("Bitrate"), String(format: "%.1f Mbps", Double(rate) / 1000))) }
        if let d = part.duration ?? media.duration { file.append((L("Length"), (d / 1000).clock)) }
        if let name = part.file { file.append((L("Folder"), (name as NSString).deletingLastPathComponent)) }
        out.append((L("File"), file))
        let kinds: [(Stream.Kind, String)] = [(.video, L("Video")), (.audio, L("Audio")), (.subtitle, L("Subtitles"))]
        for (kind, word) in kinds {
            let streams = part.streams.filter { $0.kind == kind }
            for (n, stream) in streams.enumerated() {
                var rows: [(String, String)] = []
                if kind != .video { rows.append((L("Language"), stream.languageName)) }
                if let codec = stream.codec { rows.append((L("Codec"), Media.codecName(codec) + (Media.codecName(codec).lowercased() == codec.lowercased() ? "" : " (\(codec))"))) }
                if let w = stream.width, let h = stream.height { rows.append((L("Size"), "\(w) × \(h)")) }
                if let hdr = stream.hdr { rows.append((L("Dynamic Range"), hdr + (stream.dovi.map { " · " + L("Profile \($0)") } ?? ""))) }
                if let c = stream.channels { rows.append((L("Channels"), Stream.channelName(c))) }
                if let b = stream.bitrate { rows.append((L("Bitrate"), b >= 1000 ? String(format: "%.1f Mbps", Double(b) / 1000) : "\(b) kbps")) }
                if let title = stream.title, !title.isEmpty { rows.append((L("Title"), title)) }
                var flags: [String] = []
                if stream.isDefault { flags.append(L("Default")) }
                if stream.isForced { flags.append(L("Forced")) }
                if stream.isHearingImpaired { flags.append("SDH") }
                if stream.isExternal { flags.append(L("Separate file")) }
                if !flags.isEmpty { rows.append((L("Marked"), flags.joined(separator: ", "))) }
                for (name, value) in (stream.facts ?? [:]).sorted(by: { $0.key < $1.key }) where !rows.contains(where: { $0.0 == name }) {
                    rows.append((String(localized: String.LocalizationValue(name)), value))
                }
                out.append((streams.count > 1 ? "\(word) \(n + 1)" : word, rows))
            }
        }
        return out.filter { !$0.1.isEmpty }
    }

    var body: some View {
        let content = ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.kind == .episode ? item.showName : item.title).font(.system(size: 24, weight: .bold))
                    Text(item.kind == .episode ? [item.episodeLabel, item.title].compactMap { $0 }.joined(separator: " · ") : media.label)
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                }
                ForEach(sections, id: \.title) { section in
                    DetailsGrid(rows: section.rows, title: section.title)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Platform.isPhone ? 22 : 34)
            .padding(.bottom, 40)
        }
        #if os(macOS)
        content
            .overlay(alignment: .bottomTrailing) {
                Button { dismiss() } label: { Text("Done").fontWeight(.semibold).padding(.horizontal, 10).frame(height: 24) }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large).keyboardShortcut(.defaultAction).padding(20)
            }
            .frame(width: 620, height: 640)
        #else
        NavigationStack {
            content.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #endif
    }
}

/// The episode (or season) before and after this one, without going back to the list.
struct EpisodeSteps: View {
    let current: Item
    let season: [Item]
    var noun = "episode"
    /// The page shows that one instead, itself staying where it is.
    let turn: (Item) -> Void
    @Environment(\.isTopPage) private var isTopPage

    var body: some View {
        let at = season.firstIndex { $0.ratingKey == current.ratingKey }
        let before = at.flatMap { $0 > 0 ? season[$0 - 1] : nil }
        let after = at.flatMap { $0 + 1 < season.count ? season[$0 + 1] : nil }
        HStack(spacing: Platform.isTouch ? 0 : 8) {
            step(before, symbol: "chevron.left", word: L("Previous"))
            step(after, symbol: "chevron.right", word: L("Next"))
        }
        .onChange(of: Navigator.shared.stepped) { _, by in
            guard isTopPage, let by else { return }
            Navigator.shared.stepped = nil
            if let to = by < 0 ? before : after { turn(to) }
        }
    }

    private func step(_ episode: Item?, symbol: String, word: String) -> some View {
        Button {
            guard let episode else { return }
            Haptics.tap()
            turn(episode)
        } label: {
            Image(systemName: symbol).font(.system(size: Platform.isTouch ? 17 : 14, weight: .semibold))
                .frame(width: Platform.isTouch ? 44 : 34, height: Platform.isTouch ? 44 : 34)
                .contentShape(Circle())
        }
        .buttonStyle(FeltButton())
        #if os(macOS)
        .glassEffect(.regular.interactive(), in: .circle)
        #endif
        .opacity(episode == nil ? 0.35 : 1)
        .disabled(episode == nil)
        .tip(episode.map { "\(word): \((noun == "episode" ? [$0.episodeLabel, $0.title] : [$0.title]).compactMap { $0 }.joined(separator: " · "))" } ?? word)
        .accessibilityLabel(episode.map { word + ": " + $0.title } ?? word)
    }
}


extension View {
    /// On the Mac at the top right of the page. On iPhone and iPad in the bar, level with the way back: on the page they sat right on top of the picture.
    @ViewBuilder fileprivate func steps(_ steps: EpisodeSteps?) -> some View {
        #if os(iOS)
        toolbar { if let steps { ToolbarItem(placement: .topBarTrailing) { steps } } }
        #else
        overlay(alignment: .topTrailing) { if let steps { steps.padding(.trailing, pageMargin).padding(.top, 12) } }
        #endif
    }
}

/// An episode's own picture, with what you've seen of it on top: how far, how long is left, or that it's watched. The show's poster
/// sits in the corner and leads to the show.
struct EpisodePicture: View {
    let episode: Item
    @State private var overPoster = false

    var body: some View {
        let radius: CGFloat = 12
        TurningPicture(path: episode.stillImage, pixels: 1280) { Artwork(path: $0, pixels: 1280, shape: .rounded(radius), symbol: "play.rectangle", aspect: 16 / 9, fallback: episode.stillFallback) }
            .overlay { PosterMarks(item: episode, radius: radius, wide: true) }
            .overlay(alignment: .bottomTrailing) {
                if let resume = episode.resumeSeconds, episode.seconds > 0 {
                    // Just above the bar, at its end.
                    Text("\(max(1, Int(((episode.seconds - resume) / 60).rounded(.up)))) min left")
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(Capsule().fill(.black.opacity(0.3))).glassEffect(.clear, in: .capsule)
                        .padding(.trailing, 10).padding(.bottom, 22)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if episode.isTicked {
                    Label("Watched", systemImage: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Capsule().fill(.black.opacity(0.3))).glassEffect(.clear, in: .capsule)
                        .padding(10)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topLeading) {
                if let poster = episode.image(episode.showThumb) {
                    Button { Haptics.tap(); Navigator.shared.openShow(of: episode) } label: {
                        Artwork(path: poster, pixels: 200, shape: .rounded(6), symbol: "tv", aspect: 2 / 3)
                            .frame(width: Platform.isPhone ? 40 : 46, height: Platform.isPhone ? 60 : 69)
                            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5) }
                            .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                            .scaleEffect(overPoster ? 1.06 : 1)
                    }
                    .buttonStyle(FeltButton())
                    .pageHover { inside in withAnimation(.smooth(duration: 0.2)) { overPoster = inside } }
                    .tip(L("Open \(episode.showName)"))
                    .accessibilityLabel("Open \(episode.showName)")
                    .padding(10)
                }
            }
            .animation(.smooth(duration: 0.3), value: episode.isTicked)
    }
}

/// "Season 1 · Episode 4", bigger than the facts under it, with the season a click away.
struct EpisodeLine: View {
    let item: Item
    let season: String
    let episode: String
    var body: some View {
        HStack(spacing: 7) {
            // The words stay, the numbers roll over, and what's after them makes room.
            LinkText(season) { Navigator.shared.openSeason(of: item) }.contentTransition(.numericText(value: Double(item.parentIndex ?? 0)))
            Text("·").foregroundStyle(.secondary)
            Text(episode).monospacedDigit().contentTransition(.numericText(value: Double(item.index ?? 0)))
        }
        .font(.system(size: Platform.isPhone ? 17 : 18, weight: .semibold))
        .foregroundStyle(.primary.opacity(0.9))
    }
}


/// The rest of the season, with the episode this page is about in the middle and ringed: as near the middle as the ends allow.
struct SeasonStrip: View {
    let title: String
    let episodes: [Item]
    let current: String
    /// The page turns to that one.
    let open: (Item) -> Void
    var openTitle: (() -> Void)?
    @State private var shown: String?
    @State private var row = UUID()
    @AppStorage("posterWidth") private var size = CoverSize.standard

    var body: some View {
        let width = max(240, size.width * 1.9)
        VStack(alignment: .leading, spacing: 12) {
            SectionLink(title, action: openTitle).contentTransition(.numericText()).padding(.horizontal, pageMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(episodes) { episode in
                        let here = episode.id == current
                        WideCard(item: episode, width: width, inSeason: true, open: open)
                            .overlay(alignment: .top) {
                                // Around the picture only, not the words under it. Right at its edge, its corners those of the picture and its own
                                // width more; half a point over it, so nothing shines through between the two.
                                RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                                    .strokeBorder(.primary.opacity(here ? 1 : 0), lineWidth: 3)
                                    .padding(-2.5)
                                    .frame(width: width, height: width * 9 / 16)
                                    .allowsHitTesting(false)
                            }
                            .opacity(here ? 1 : 0.82)
                            .id(episode.id)
                            .onAppear {
                                guard let i = episodes.firstIndex(where: { $0.id == episode.id }) else { return }
                                PicturesAhead.shared.reached(i, of: episodes.count, row: row) { WideCard.picture(episodes[$0], width: width) }
                            }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, pageMargin)
                .padding(.vertical, 6)
            }
            .scrollPosition(id: $shown, anchor: .center)
            .onDisappear { PicturesAhead.shared.left(row) }
            .onAppear { shown = current }
            .onChange(of: current) { _, new in if episodes.contains(where: { $0.id == new }) { withAnimation(.smooth(duration: 0.4)) { shown = new } } }
            // Another season's: one row fades into the other, each where it belongs.
            .id(episodes.first?.id)
            .transition(.opacity)
        }
    }
}

/// Everyone, as in the row on the page, but all of them: the cast and the crew, each on their own tab.
struct CastPage: View {
    let title: String
    let cast: [Person]
    let crew: [Person]
    let server: String?
    @State private var tab = 0

    var body: some View {
        let people = tab == 0 ? cast : crew
        let side: CGFloat = Platform.isPhone ? 96 : 132
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(title).font(.system(size: Platform.isPhone ? 26 : 32, weight: .bold)).tracking(-0.3).padding(.top, 14)
                if !crew.isEmpty, !cast.isEmpty {
                    SwitchTabs(options: [(0, L("Cast")), (1, L("Crew"))], selection: tab) { new in withAnimation(.smooth(duration: 0.25)) { tab = new } }
                        .frame(maxWidth: 240)
                }
                if people.isEmpty { Text(tab == 0 ? "No cast listed." : "No crew listed.").foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: side + 20, maximum: side + 60), spacing: 18, alignment: .top)], alignment: .leading, spacing: 24) {
                    ForEach(people) { person in PersonBubble(person: person, server: server, side: side) }
                }
                .id(tab)
                .transition(.opacity)
            }
            .pagePadding()
            .padding(.bottom, 32)
        }
    }
}

// MARK: - Buttons

/// Buttons side by side; those that don't fit go on to the next line, rather than every one on a line of its own.
struct WrapRow: Layout {
    var spacing: CGFloat = 10
    var centered = false

    private struct Line { var members: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = [], line = Line()
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            guard size.width > 0 || size.height > 0 else { continue }
            if !line.members.isEmpty, line.width + spacing + size.width > width {
                lines.append(line); line = Line()
            }
            line.width += (line.members.isEmpty ? 0 : spacing) + size.width
            line.height = max(line.height, size.height)
            line.members.append(i)
        }
        if !line.members.isEmpty { lines.append(line) }
        // One left over on a line of its own looks dropped: the first, the main one, goes alone instead, the rest together under it.
        if lines.count == 2, lines[1].members.count == 1, lines[0].members.count >= 2, let first = lines[0].members.first {
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            let rest = Array(lines[0].members.dropFirst()) + lines[1].members
            let restWidth = rest.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(rest.count - 1)
            if restWidth <= width {
                return [Line(members: [first], width: sizes[first].width, height: sizes[first].height),
                        Line(members: rest, width: restWidth, height: rest.map { sizes[$0].height }.max() ?? 0)]
            }
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, width: proposal.width ?? .infinity)
        let height = lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1))
        let width = lines.map(\.width).max() ?? 0
        return CGSize(width: centered ? (proposal.width ?? width) : width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = centered ? bounds.midX - line.width / 2 : bounds.minX
            for i in line.members {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }
}

/// A switch between pages. Unlike the system's, it also tells when you press what's already chosen.
struct SwitchTabs<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    let selection: Value
    #if os(macOS)
    var height: CGFloat = 30
    private let font: CGFloat = 13
    #else
    var height: CGFloat = 38
    private let font: CGFloat = 15
    #endif
    let choose: (Value) -> Void
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let on = option.value == selection
                Button { Haptics.pick(); choose(option.value) } label: {
                    Text(option.title).font(.system(size: font, weight: on ? .semibold : .medium)).foregroundStyle(on ? .primary : .secondary).lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity).frame(height: height - 6).contentShape(Rectangle())
                        .background { if on { Capsule().fill(.primary.opacity(0.14)).matchedGeometryEffect(id: "chosen", in: space) } }
                }
                .buttonStyle(FeltButton())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: selection)
    }
}

/// "Play" and the like, always on one line.
struct PlayLabel: View {
    let title: String, symbol: String
    var isNarrow = false
    /// Part way in: how far, as a little bar in the button, and the minutes left beside it where there's room.
    var resuming: Item? = nil
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol); Text(title).contentTransition(.numericText())
            if let item = resuming, let progress = item.progress, let resume = item.resumeSeconds {
                ZStack(alignment: .leading) {
                    Capsule().fill(.tertiary)
                    Capsule().frame(width: max(4, 34 * min(1, progress)))
                }
                .frame(width: 34, height: 4)
                .padding(.leading, 3)
                .accessibilityHidden(true)
                if !Platform.isPhone, item.seconds > 0 {
                    Text("\(max(1, Int(((item.seconds - resume) / 60).rounded(.up)))) min left").fontWeight(.medium).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
                }
            }
        }
        // As wide as it's given, the words a little smaller where they need it; or as wide as the words.
        .lineLimit(1).minimumScaleFactor(isNarrow ? 0.7 : 1).fixedSize(horizontal: !isNarrow, vertical: true)
        .frame(minWidth: 84, maxWidth: isNarrow ? .infinity : nil)
    }
}

extension View {
    /// A round "…" button whose menu opens flush with its edge. The system puts menus a little to the left of the control.
    func menuButton(small: Bool = false) -> some View {
        #if os(macOS)
        menuIndicator(.hidden).menuLook(QuietButton(round: true, small: small, shift: 4.5)).offset(x: 4.5)
        #else
        menuIndicator(.hidden).menuLook(QuietButton(round: true, small: small))
        #endif
    }
}

/// Plain glass. The system's own style would take on the accent colour and look like a second main button.
struct QuietButton: ButtonStyle {
    var round = false
    var small = false
    var shift: CGFloat = 0
    #if os(macOS)
    private var height: CGFloat { small ? 26 : 34 }
    #else
    private var height: CGFloat { small ? 34 : 46 }
    #endif

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            // Its height is fixed: with the largest text the symbols would stand over the glass.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .foregroundStyle(.primary)
            .padding(.horizontal, round ? 0 : 14)
            .frame(width: round ? height : nil, height: height)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: .capsule)
            .offset(x: -shift)
    }
}

/// The one filled button on a page: black on white, or the other way round.
struct PrimaryButton: ButtonStyle {
    #if os(macOS)
    private let height: CGFloat = 34
    #else
    private let height: CGFloat = 46
    #endif

    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        // Solid, not `.primary`: on the Mac that's the label colour, white at 85 %, which reads grey next to the
        // watched tick's solid fill.
        configuration.label
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .padding(.horizontal, 16)
            .frame(height: height)
            .background(scheme == .dark ? Color.white : Color.black, in: .capsule)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Search

struct SearchPage: View {
    let text: String
    private var store: LibraryStore { .shared }
    private struct Group: Identifiable { let title: String, items: [Item], score: Float, wide: Bool; var id: String { title } }
    @State private var results: [Group]?
    /// From Seerr: what isn't on your server, to request.
    @State private var requestable: [SeerrTitle] = []

    var body: some View {
        ZStack {
            if let results {
                if results.isEmpty, requestable.isEmpty { ContentUnavailableView.search(text: text) } else { list(results) }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: "\(store.libraryRevision)|\(text)") { await look() }
        .task(id: "\(text)|\(Seerr.shared.isLinked)") { await askSeerr() }
    }

    private func askSeerr() async {
        guard Seerr.shared.isLinked else { requestable = []; return }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled, let found = try? await Seerr.shared.search(text), !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.25)) { requestable = found.filter { $0.status != .available } }
    }

    private func look() async {
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        let text = text, index = await LibraryIndex.current()
        guard !Task.isCancelled else { return }
        let here = await Task.detached(priority: .userInitiated) { index.matches(text, limit: 120) }.value
        guard !Task.isCancelled else { return }
        results = Self.ranked(here)
        guard !store.isOffline else { return }
        // The server knows episodes and people, too.
        try? await Task.sleep(for: .milliseconds(320))
        guard !Task.isCancelled else { return }
        var found: [Item] = []
        let servers = Array(Set(store.sources.map(\.server)))
        await withTaskGroup(of: [Item].self) { group in
            for server in servers { if let client = store.client(server) { group.addTask { (try? await client.search(text)) ?? [] } } }
            for await some in group { found += some }
        }
        found = await store.onlyOn(found)
        guard !Task.isCancelled else { return }
        let known = Set(here.map(\.item.id))
        let new = Copies.shared.once(found.map { Copies.shared.all($0)[0] }).filter { !known.contains($0.id) }
        let more = new.isEmpty ? [] : await Task.detached(priority: .userInitiated) { NameIndex(new).matches(text) }.value
        guard !Task.isCancelled else { return }
        if !more.isEmpty { withAnimation(.smooth(duration: 0.25)) { results = Self.ranked(here + more) } }
    }

    private static func ranked(_ found: [(item: Item, score: Float)]) -> [Group] {
        let best = found.map(\.score).max() ?? 0
        // Films and shows are what you came for: a collection or an episode leads only when it fits clearly better.
        let names: [(Item.Kind, String, Int, Bool, Float)] = [(.movie, L("Films"), 40, false, 1), (.show, L("Shows"), 40, false, 1), (.episode, L("Episodes"), 30, true, 0.85), (.collection, L("Collections"), 24, false, 0.8)]
        return names.compactMap { kind, title, limit, wide, weight in
            var seen = Set<String>()
            let fit = found.filter { $0.item.kind == kind && $0.score > best * 0.5 && seen.insert($0.item.id).inserted }.sorted { $0.score > $1.score }
            return fit.isEmpty ? nil : Group(title: title, items: fit.prefix(limit).map { LibraryStore.shared.fresh($0.item) }, score: fit[0].score * weight, wide: wide)
        }
        .sorted { $0.score > $1.score }
    }

    private func list(_ results: [Group]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(results) { group in Shelf(title: group.title, items: group.items, style: group.wide ? .wide : .posters) }
                if !requestable.isEmpty { SeerrShelf(title: L("Not on Your Server"), titles: requestable) }
            }
            .padding(.top, pageTopGap + 8)
            .padding(.bottom, 28).holdsPlace()
        }
    }
}
