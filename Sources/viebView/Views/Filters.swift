import SwiftUI

// What a list shows of itself. Two halves that work together: chips to press for what's wanted most of the time, and rules for everything else,
// as in Plex: a field, how it's compared, and with what. A filter can be kept under a name and used in any list.
// All of it is answered from the lists this device already has, so it's instant and works without a connection.

// MARK: - Rules

/// "Duration · at most · 100 min".
struct FilterRule: Codable, Hashable, Identifiable {
    enum Field: String, Codable, CaseIterable {
        case title, kind, genre, year, released, added, viewed, plays, watched, progress, length, critics, audience, mine, age, episodes, unwatched
        case actor, director, writer, studio, country
        case resolution, hdr, video, audio, channels, bitrate, size
        case server, downloaded, watchlist, favorite

        var title: String {
            switch self {
            case .title: L("Title")
            case .kind: L("Kind")
            case .genre: L("Genre")
            case .year: L("Year")
            case .released: L("Released")
            case .added: L("Added")
            case .viewed: L("Last Watched")
            case .plays: L("Plays")
            case .watched: L("Watched")
            case .progress: L("In Progress")
            case .length: L("Duration")
            case .critics: L("Critic Rating")
            case .audience: L("Audience Rating")
            case .mine: L("Your Rating")
            case .age: L("Age Rating")
            case .episodes: L("Episodes")
            case .unwatched: L("Unwatched Episodes")
            case .actor: L("Cast")
            case .director: L("Director")
            case .writer: L("Writer")
            case .studio: L("Studio")
            case .country: L("Country")
            case .resolution: L("Resolution")
            case .hdr: "HDR"
            case .video: L("Video Format")
            case .audio: L("Audio Format")
            case .channels: L("Channels")
            case .bitrate: L("Bitrate")
            case .size: L("File Size")
            case .server: L("Server")
            case .downloaded: L("Downloaded")
            case .watchlist: L("On Watchlist")
            case .favorite: L("Favourite")
            }
        }

        enum Shape { case text, choice, number, date, flag }
        var shape: Shape {
            switch self {
            case .title, .actor, .director, .writer: .text
            case .kind, .genre, .age, .studio, .country, .resolution, .video, .audio, .channels, .server: .choice
            case .released, .added, .viewed: .date
            case .watched, .progress, .hdr, .downloaded, .watchlist, .favorite: .flag
            default: .number
            }
        }
        /// Behind the number.
        var unit: String {
            switch self { case .length: L("min."); case .bitrate: "Mbps"; case .size: "GB"; case .mine: "★"; default: "" }
        }
        /// A number most people could mean, to begin with.
        var usual: Double {
            switch self {
            case .year: 2000; case .length: 120; case .critics, .audience: 7; case .mine: 4; case .plays, .unwatched: 1; case .episodes: 10; case .bitrate: 10; case .size: 10
            default: 0
            }
        }
        /// In the menu they stand together.
        static let groups: [(title: LocalizedStringResource, fields: [Field])] = [
            ("About It", [.title, .kind, .genre, .year, .released, .length, .age, .critics, .audience, .studio, .country, .episodes]),
            ("People", [.actor, .director, .writer]),
            ("You", [.watched, .progress, .viewed, .plays, .unwatched, .mine, .favorite, .watchlist, .downloaded, .added, .server]),
            ("File", [.resolution, .hdr, .video, .audio, .channels, .bitrate, .size]),
        ]
    }

    enum Test: String, Codable {
        case any, none, contains, lacks, exactly, atLeast, atMost, within, before, yes, no

        var title: String {
            switch self {
            case .any: L("is")
            case .none: L("is not")
            case .contains: L("contains")
            case .lacks: L("doesn’t contain")
            case .exactly: L("is exactly")
            case .atLeast: L("is at least")
            case .atMost: L("is at most")
            case .within: L("in the last")
            case .before: L("not in the last")
            case .yes: L("Yes")
            case .no: L("No")
            }
        }
        static func all(for shape: Field.Shape) -> [Test] {
            switch shape {
            case .text: [.contains, .lacks]
            case .choice: [.any, .none]
            case .number: [.atLeast, .atMost, .exactly]
            case .date: [.within, .before]
            case .flag: [.yes, .no]
            }
        }
    }

    enum Span: Int, Codable, CaseIterable {
        case days = 1, weeks = 7, months = 30, years = 365
        func title(_ n: Int) -> String {
            switch self { case .days: n == 1 ? L("day") : L("days"); case .weeks: n == 1 ? L("week") : L("weeks"); case .months: n == 1 ? L("month") : L("months"); case .years: n == 1 ? L("year") : L("years") }
        }
    }

    var id = UUID()
    private(set) var field: Field
    var test: Test
    var text = ""
    var values: Set<String> = []
    var number: Double
    var span = Span.months

    init(_ field: Field) { self.field = field; test = field == .length || field == .size ? .atMost : Test.all(for: field.shape)[0]; number = field.shape == .date ? 3 : field.usual }

    mutating func change(to new: Field) {
        guard new != field else { return }
        let id = id
        self = FilterRule(new); self.id = id
    }

    // Written down without its number, and without what isn't used.
    private enum CodingKeys: String, CodingKey { case field = "f", test = "t", text = "x", values = "v", number = "n", span = "s" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Field.self, forKey: .field))
        let test = try c.decode(Test.self, forKey: .test)
        self.test = Test.all(for: field.shape).contains(test) ? test : self.test
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        values = try c.decodeIfPresent(Set<String>.self, forKey: .values) ?? []
        number = try c.decodeIfPresent(Double.self, forKey: .number) ?? number
        span = try c.decodeIfPresent(Span.self, forKey: .span) ?? .months
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(field, forKey: .field); try c.encode(test, forKey: .test)
        switch field.shape {
        case .text: try c.encode(text, forKey: .text)
        case .choice: try c.encode(values.sorted(), forKey: .values)
        case .number: try c.encode(number, forKey: .number)
        case .date: try c.encode(number, forKey: .number); try c.encode(span, forKey: .span)
        case .flag: break
        }
    }
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.isLike(b)
    }
    /// The same rule, wherever it stands.
    func isLike(_ b: Self) -> Bool { field == b.field && test == b.test && text == b.text && values == b.values && number == b.number && span == b.span }

    /// Nothing filled in yet: it lets everything through instead of nothing.
    var isReady: Bool {
        switch field.shape { case .text: !text.trimmingCharacters(in: .whitespaces).isEmpty; case .choice: !values.isEmpty; default: true }
    }

    /// In one line, for its chip.
    var summary: String {
        switch field.shape {
        case .flag: return test == .yes ? field.title : L("Not: \(field.title)")
        case .text: return "\(field.title) \(test.title) “\(text)”"
        case .choice: return "\(field.title) \(test.title) \(values.sorted().map { field == .kind ? LibraryFilter.kindName($0) : $0 }.formatted(.list(type: .or)))"
        case .number: return field == .mine ? "\(field.title) \(test.title) \(Self.plain(number)) ★" : ["\(field.title) \(test.title) \(Self.plain(number))", field.unit].filter { !$0.isEmpty }.joined(separator: " ")
        case .date:
            // One month is «the last month», not «the last 1 month».
            let one = switch span {
            case .days: test == .within ? L("in the last day") : L("not in the last day")
            case .weeks: test == .within ? L("in the last week") : L("not in the last week")
            case .months: test == .within ? L("in the last month") : L("not in the last month")
            case .years: test == .within ? L("in the last year") : L("not in the last year")
            }
            return Int(number) == 1 ? "\(field.title) \(one)" : "\(field.title) \(test.title) \(Int(number)) \(span.title(Int(number)))"
        }
    }
    static func plain(_ n: Double) -> String { n == n.rounded() ? String(Int(n)) : n.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
}

/// What a rule wants to know that isn't in the item itself. Gathered once for a whole list.
@MainActor struct FilterFacts {
    let servers: [String: String]
    let downloaded: Set<String>
    let wanted: Set<String>
    let now = Date().timeIntervalSince1970

    init(for rules: [FilterRule], _ items: [Item]) {
        func uses(_ field: FilterRule.Field) -> Bool { rules.contains { $0.field == field } }
        servers = uses(.server) ? Self.serverNames(items) : [:]
        // An episode that's here counts for its season and its show.
        downloaded = uses(.downloaded) ? Set(Downloads.shared.finished.flatMap { d in [d.id] + [d.item.grandparentRatingKey, d.item.parentRatingKey].compactMap { $0 }.map { (d.item.server ?? "") + "/" + $0 } }) : []
        wanted = uses(.watchlist) ? Set(items.filter(Watchlist.shared.contains).map(\.id)) : []
    }
    static func serverNames(_ items: [Item]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Set(items.compactMap(\.server)).compactMap { id in LibraryStore.shared.server(id).map { (id, $0.name) } })
    }
}

extension FilterRule {
    @MainActor func holds(_ item: Item, _ facts: FilterFacts) -> Bool {
        guard isReady else { return true }
        switch field.shape {
        case .flag:
            let is_: Bool = switch field {
            case .watched: item.isWatched
            case .progress: item.isUnderway
            case .hdr: item.media.contains { $0.hdr != nil }
            case .downloaded: facts.downloaded.contains(item.id)
            case .watchlist: facts.wanted.contains(item.id)
            case .favorite: item.isFavorite == true
            default: false
            }
            return is_ == (test == .yes)
        case .text:
            let words = text.split(separator: " ")
            let found = texts(item).contains { name in words.allSatisfy { name.localizedStandardContains($0) } }
            return found == (test == .contains)
        case .choice:
            return Set(choices(item, facts.servers)).isDisjoint(with: values) == (test == .none)
        case .number:
            // What has no value is neither long nor short. Never played is a number, though.
            guard let value = number(item) else { return false }
            return switch test { case .atMost: value <= number; case .exactly: abs(value - number) < 0.05; default: value >= number }
        case .date:
            let since = facts.now - number * Double(span.rawValue) * 86400
            guard let at = date(item) else { return test == .before && field == .viewed }
            return test == .within ? at >= since && at <= facts.now + 86400 : at < since
        }
    }

    func texts(_ item: Item) -> [String] {
        switch field {
        case .title: [item.title, item.originalTitle, item.kind == .episode || item.kind == .season ? item.showName : nil].compactMap { $0 }
        case .actor: item.cast.map(\.name)
        case .director: item.directors
        case .writer: item.writers
        default: []
        }
    }
    /// Every version of a film counts: with one in 4K, it's there in 4K.
    func choices(_ item: Item, _ servers: [String: String]) -> [String] {
        switch field {
        case .kind: [item.kind.rawValue]
        case .genre: item.genres
        case .age: [item.contentRating].compactMap { $0 }
        case .studio: [item.studio].compactMap { $0 }
        case .country: item.countries
        case .resolution: item.media.compactMap(\.resolutionLabel)
        case .video: item.media.compactMap { $0.videoCodec.map(Media.codecName) }
        case .audio: item.media.compactMap { $0.audioCodec.map(Media.codecName) }
        case .channels: item.media.compactMap { $0.audioChannels.map(Stream.channelName) }
        case .server: [item.server.flatMap { servers[$0] }].compactMap { $0 }
        default: []
        }
    }
    func number(_ item: Item) -> Double? {
        switch field {
        case .year: item.year.map(Double.init)
        case .length: item.seconds > 0 ? (item.seconds / 60).rounded() : nil
        case .critics: item.rating
        case .audience: item.audienceRating
        case .mine: (item.userRating ?? 0) > 0 ? item.userRating! / 2 : nil
        case .plays: Double(item.viewCount ?? 0)
        case .episodes: item.leafCount.map(Double.init)
        case .unwatched: item.leafCount == nil ? nil : Double(item.unwatchedCount)
        case .bitrate: item.media.compactMap(\.bitrate).max().map { Double($0) / 1000 }
        case .size: item.media.compactMap { m in m.parts.isEmpty || m.parts.contains { $0.size == nil } ? nil : m.parts.reduce(0) { $0 + Double($1.size ?? 0) } }.max().map { $0 / 1e9 }
        default: nil
        }
    }
    func date(_ item: Item) -> Double? {
        switch field {
        case .added: item.addedAt.map(Double.init)
        case .viewed: item.lastViewedAt.map(Double.init)
        case .released: item.released.flatMap(SortOrder.date)?.timeIntervalSince1970
        default: nil
        }
    }
    /// Whether a list has anything to say to it. A field nothing here has isn't offered.
    func speaks(of item: Item) -> Bool {
        switch field {
        case .watched, .watchlist: true
        case .downloaded: [.movie, .show, .season, .episode].contains(item.kind)
        case .progress: item.isUnderway
        case .hdr: item.media.contains { $0.hdr != nil }
        case .favorite: item.isFavorite != nil
        case .plays: (item.viewCount ?? 0) > 0
        case .server: item.server != nil
        default:
            switch field.shape { case .text: !texts(item).isEmpty; case .choice: !choices(item, [:]).isEmpty; case .number: number(item) != nil; case .date: date(item) != nil; case .flag: false }
        }
    }
}

extension Item {
    /// Begun and not finished, a show too.
    var isUnderway: Bool { kind == .show || kind == .season ? (viewedLeafCount ?? 0) > 0 && unwatchedCount > 0 : progress != nil }
}

// MARK: - The whole filter

/// Which part of a list shows: what you've seen, what kind, genres, decades, age ratings, picture quality, studios, and rules of your own.
struct LibraryFilter: Hashable, RawRepresentable {
    enum Status: String, Codable, CaseIterable { case all, unwatched, inProgress, watched
        var title: String { switch self { case .all: L("All"); case .unwatched: L("Unwatched"); case .inProgress: L("In Progress"); case .watched: L("Watched") } }
    }
    var status = Status.all
    /// "movie", "show" and so on, where a list has several.
    var kind: String?
    var genres: Set<String> = []
    var decades: Set<Int> = []
    var ratings: Set<String> = []
    var resolutions: Set<String> = []
    var hdr = false
    var studios: Set<String> = []
    var countries: Set<String> = []
    /// By your stars.
    var stars: Mine.Part?
    private var starred: Mine.Part? { Mine.isOn ? stars : nil }
    var rules: [FilterRule] = []
    /// One of the rules is enough.
    var anyRule = false

    init() {}
    /// Kept as JSON. Not Codable itself: with a raw value that's JSON too, encoding would call itself forever.
    /// Only what's set is written, and everything may be missing: older versions wrote less, or more.
    private struct Stored: Codable {
        var status: Status?, genres: Set<String>?, decades: Set<Int>?, ratings: Set<String>?, resolutions: Set<String>?, hdr: Bool?, studios: Set<String>?, countries: Set<String>?
        var stars: Mine.Part?, kind: String?, rules: [FilterRule]?, anyRule: Bool?
    }
    init?(rawValue: String) {
        guard let s = try? JSONDecoder().decode(Stored.self, from: Data(rawValue.utf8)) else { return nil }
        status = s.status ?? .all; genres = s.genres ?? []; decades = s.decades ?? []; ratings = s.ratings ?? []; resolutions = s.resolutions ?? []; hdr = s.hdr ?? false
        studios = s.studios ?? []; countries = s.countries ?? []; stars = s.stars; kind = s.kind; rules = s.rules ?? []; anyRule = s.anyRule ?? false
    }
    var rawValue: String {
        func some<T>(_ set: Set<T>) -> Set<T>? { set.isEmpty ? nil : set }
        let ready = rules.filter(\.isReady)
        let s = Stored(status: status == .all ? nil : status, genres: some(genres), decades: some(decades), ratings: some(ratings), resolutions: some(resolutions), hdr: hdr ? true : nil, studios: some(studios),
                       countries: some(countries), stars: stars, kind: kind, rules: ready.isEmpty ? nil : ready, anyRule: anyRule && ready.count > 1 ? true : nil)
        return (try? JSONEncoder().encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    // Field by field: the standard one for raw values would compare JSON, where sets come out in any order.
    static func == (a: LibraryFilter, b: LibraryFilter) -> Bool { a.chosen(like: b) && a.rules == b.rules }
    private func chosen(like b: LibraryFilter) -> Bool {
        status == b.status && kind == b.kind && genres == b.genres && decades == b.decades && ratings == b.ratings && resolutions == b.resolutions
            && hdr == b.hdr && studios == b.studios && countries == b.countries && stars == b.stars && anyRule == b.anyRule
    }
    /// Shows the same, even if its rules were made another time.
    func isLike(_ b: LibraryFilter) -> Bool {
        let mine = rules.filter(\.isReady), theirs = b.rules.filter(\.isReady)
        var a = self, b = b
        if mine.count < 2 { a.anyRule = false; b.anyRule = false }
        return a.chosen(like: b) && mine.count == theirs.count && zip(mine, theirs).allSatisfy { $0.isLike($1) }
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(status); hasher.combine(kind); hasher.combine(genres); hasher.combine(decades); hasher.combine(ratings)
        hasher.combine(resolutions); hasher.combine(hdr); hasher.combine(studios); hasher.combine(countries); hasher.combine(stars); hasher.combine(rules); hasher.combine(anyRule)
    }
    var isEmpty: Bool { count == 0 }
    var count: Int {
        (status == .all ? 0 : 1) + (kind == nil ? 0 : 1) + genres.count + decades.count + ratings.count + resolutions.count + (hdr ? 1 : 0) + studios.count + countries.count + (starred == nil ? 0 : 1) + rules.count(where: \.isReady)
    }

    @MainActor func apply(_ items: [Item]) -> [Item] {
        guard !isEmpty else { return items }
        let rules = rules.filter { $0.isReady && ($0.field != .mine || Mine.isOn) }
        let facts = FilterFacts(for: rules, items)
        return items.filter { item in
            if let kind, item.kind.rawValue != kind { return false }
            switch status {
            case .all: break
            case .unwatched: if item.kind == .show || item.kind == .season ? item.unwatchedCount == 0 && (item.leafCount ?? 0) > 0 : item.isWatched || item.progress != nil { return false }
            case .inProgress: if !item.isUnderway { return false }
            case .watched: if !item.isWatched { return false }
            }
            if let starred, !starred.holds(item) { return false }
            if !genres.isEmpty, !genres.isSubset(of: Set(item.genres)) { return false }
            if !decades.isEmpty, !decades.contains((item.year ?? 0) / 10 * 10) { return false }
            if !ratings.isEmpty, !ratings.contains(item.contentRating ?? "") { return false }
            if !resolutions.isEmpty, !resolutions.contains(item.resolutionLabel ?? "") { return false }
            if hdr, !item.media.contains(where: { $0.hdr != nil }) { return false }
            if !studios.isEmpty, !studios.contains(item.studio ?? "") { return false }
            if !countries.isEmpty, Set(item.countries).isDisjoint(with: countries) { return false }
            guard !rules.isEmpty else { return true }
            return anyRule ? rules.contains { $0.holds(item, facts) } : rules.allSatisfy { $0.holds(item, facts) }
        }
    }

    /// 1990s
    static func decade(_ d: Int) -> String { L("\(String(d))s") }
    static func kindName(_ kind: String) -> String {
        switch Item.Kind(rawValue: kind) {
        case .movie: L("Films")
        case .show: L("Shows")
        case .season: L("Seasons")
        case .episode: L("Episodes")
        case .collection: L("Collections")
        case .playlist: L("Playlists")
        default: L("Videos")
        }
    }

    /// `isOr`: it, or the one before it.
    struct Chip: Identifiable { let id: String; let title: String; var isOr = false; let remove: (inout LibraryFilter) -> Void }
    /// The filters that are on, as chips to take away one by one.
    @MainActor var chips: [Chip] {
        var all: [Chip] = []
        func add(_ id: String, _ title: String, _ remove: @escaping (inout LibraryFilter) -> Void) { all.append(Chip(id: id, title: title, remove: remove)) }
        if let kind { add("kind", Self.kindName(kind)) { $0.kind = nil } }
        if status != .all { add("status", status.title) { $0.status = .all } }
        if let starred { add("stars", starred == .rated ? L("Rated by You") : starred == .unrated ? L("Not Rated by You") : L("Yours: \(starred.title)")) { $0.stars = nil } }
        for g in genres.sorted() { add("g" + g, g) { $0.genres.remove(g) } }
        for d in decades.sorted() { add("d\(d)", Self.decade(d)) { $0.decades.remove(d) } }
        for r in ratings.sorted() { add("a" + r, r) { $0.ratings.remove(r) } }
        for r in resolutions.sorted() { add("r" + r, r) { $0.resolutions.remove(r) } }
        if hdr { add("hdr", "HDR") { $0.hdr = false } }
        for c in countries.sorted() { add("c" + c, c) { $0.countries.remove(c) } }
        for s in studios.sorted() { add("s" + s, s) { $0.studios.remove(s) } }
        for (i, rule) in rules.filter(\.isReady).enumerated() { all.append(Chip(id: rule.id.uuidString, title: rule.summary, isOr: anyRule && i > 0) { $0.rules.removeAll { $0.id == rule.id } }) }
        return all
    }
}

/// Filters kept under a name, the same in every list and, with settings on every device, on all of them.
@MainActor @Observable final class SavedFilters {
    static let shared = SavedFilters()
    struct One: Codable, Hashable, Identifiable { var id = UUID().uuidString; var name: String; var filter: String }
    private(set) var all: [One] = SavedFilters.kept
    private static var kept: [One] { UserDefaults.standard.data(forKey: Whose.key("savedFilters")).flatMap { try? JSONDecoder().decode([One].self, from: $0) } ?? [] }
    /// Someone else is watching now, or another device changed them.
    func reread() { let now = Self.kept; if now != all { all = now } }

    private func change(_ edit: (inout [One]) -> Void) {
        edit(&all)
        UserDefaults.standard.set(all.isEmpty ? nil : try? JSONEncoder().encode(all), forKey: Whose.key("savedFilters"))
    }
    /// Under a name that's there already, it takes its place.
    func keep(_ filter: LibraryFilter, as name: String) {
        change { all in
            if let i = all.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { all[i].filter = filter.rawValue } else { all.append(One(name: name, filter: filter.rawValue)) }
        }
    }
    func remove(_ one: One) { change { $0.removeAll { $0.id == one.id } } }
}

// MARK: - On screen

/// The filter button and its panel. What can be chosen comes from the list itself, most common first.
struct FilterButton: View {
    @Binding var filter: LibraryFilter
    let items: [Item]
    /// Not where tabs above the list already do that.
    var offersKinds = true
    @State private var open = false
    #if os(iOS)
    @Environment(\.colorScheme) private var scheme
    #endif

    var body: some View {
        let on = !filter.isEmpty
        Button { open.toggle() } label: {
            #if os(macOS)
            HStack(spacing: 6) {
                Image(systemName: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                Text(on ? L(filter.count, "\(filter.count) Filter", "\(filter.count) Filters") : L("Filter")).contentTransition(.numericText())
            }
            #else
            // Only the symbol: beside it there's the order, whose names are long.
            Image(systemName: "line.3.horizontal.decrease")
            #endif
        }
        #if os(macOS)
        .buttonStyle(QuietButton(small: true))
        #else
        .buttonStyle(QuietButton(round: true, small: true))
        // How many are on, on the glass and not in it: there a number that came later had its place, but stayed invisible.
        .overlay(alignment: .topTrailing) {
            if on {
                Text("\(filter.count)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(scheme == .dark ? .black : .white)
                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18).background(scheme == .dark ? .white : .black, in: .capsule)
                    .offset(x: 5, y: -5).allowsHitTesting(false).transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        #endif
        .tip(L("Show only some of them"))
        .accessibilityLabel(on ? L(filter.count, "\(filter.count) Filter", "\(filter.count) Filters") : L("Filter"))
        .popover(isPresented: $open, arrowEdge: Platform.below) { FilterPanel(kept: $filter, filter: filter, items: items, offersKinds: offersKinds).presentationCompactAdaptation(.sheet) }
        #if DEV
        .onChange(of: Navigator.shared.pressed) { _, what in if what == "Filter" { open.toggle(); Navigator.shared.pressed = nil } }
        #endif
    }
}

private struct FilterPanel: View {
    @Binding var kept: LibraryFilter
    /// What's being put together. The list's own is read from its JSON each time: rules would be new ones after every letter, and those with nothing
    /// filled in yet aren't in it at all.
    @State var filter: LibraryFilter
    let items: [Item]
    let offersKinds: Bool
    @State private var choices = Choices()
    @State private var naming = false
    /// Of everything in it: a popover asks for its size before the choices are there.
    @State private var height: CGFloat = 400
    @State private var name = ""
    @FocusState private var namesIt: Bool
    @Environment(\.horizontalSizeClass) private var across
    private var saved: SavedFilters { .shared }

    struct Choices: Sendable {
        var kinds: [String] = [], genres: [String] = [], decades: [Int] = [], ratings: [String] = [], resolutions: [String] = [], studios: [String] = [], countries: [String] = [], hasHDR = false
        /// For rules: which fields say something here, and what there is to choose from in each.
        var fields: Set<FilterRule.Field> = [], options: [FilterRule.Field: [String]] = [:], names: [FilterRule.Field: [String]] = [:]
    }
    private var isSheet: Bool { Platform.isTouch && across == .compact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heading
                if !saved.all.isEmpty { keptOnes }
                if naming { nameField }
                Picker("", selection: Binding(get: { filter.status }, set: { s in change { $0.status = s } })) {
                    ForEach(LibraryFilter.Status.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if offersKinds { group(L("Kind"), choices.kinds.map(LibraryFilter.kindName), Set([filter.kind.map(LibraryFilter.kindName)].compactMap { $0 })) { k in change { f in f.kind = f.kind.map(LibraryFilter.kindName) == k ? nil : choices.kinds.first { LibraryFilter.kindName($0) == k } } } }
                rules
                if Extras.shared.mine {
                    group(L("Your Rating"), Mine.Part.allCases.map(\.title), Set([filter.stars?.title].compactMap { $0 })) { r in change { $0.stars = $0.stars?.title == r ? nil : Mine.Part.allCases.first { $0.title == r } } }
                }
                group(L("Genre"), choices.genres, filter.genres) { g in change { $0.genres.formSymmetricDifference([g]) } }
                group(L("Decade"), choices.decades.map(LibraryFilter.decade), Set(filter.decades.map(LibraryFilter.decade))) { d in change { $0.decades.formSymmetricDifference([Int(d.prefix(4)) ?? 0]) } }
                group(L("Age Rating"), choices.ratings, filter.ratings) { r in change { $0.ratings.formSymmetricDifference([r]) } }
                group(L("Resolution"), choices.resolutions + (choices.hasHDR ? ["HDR"] : []), filter.resolutions.union(filter.hdr ? ["HDR"] : [])) { r in
                    change { if r == "HDR" { $0.hdr.toggle() } else { $0.resolutions.formSymmetricDifference([r]) } }
                }
                group(L("Country"), choices.countries, filter.countries) { c in change { $0.countries.formSymmetricDifference([c]) } }
                group(L("Studio"), choices.studios, filter.studios) { s in change { $0.studios.formSymmetricDifference([s]) } }
            }
            .padding(18)
            .padding(.top, isSheet ? 8 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        // What has a size of its own grows with `TextScale`, the buttons and fields up to about the same.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .modifier(PanelSize(isSheet: isSheet, height: height))
        .onChange(of: filter) { if !filter.isLike(kept) { withAnimation(.smooth(duration: 0.3)) { kept = filter } } }
        // Taken away on the page, where its chips are.
        .onChange(of: kept) { if !kept.isLike(filter) { withAnimation(.smooth(duration: 0.3)) { filter = kept } } }
        .task(id: items.count) {
            let items = items, servers = FilterFacts.serverNames(items)
            choices = await Task.detached(priority: .userInitiated) { Self.choices(items, servers) }.value
        }
    }

    private struct PanelSize: ViewModifier {
        let isSheet: Bool
        let height: CGFloat
        func body(content: Content) -> some View {
            // On an iPhone it covers half the page, so the list can be seen changing above it.
            if isSheet { content.presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)).presentationBackground(.thickMaterial).scrollDismissesKeyboard(.interactively) }
            else { content.frame(width: 400, height: min(height, 620)) }
        }
    }

    // MARK: Head

    private var heading: some View {
        HStack(spacing: 14) {
            Text("Filter").font(.scaled(size: isSheet ? 20 : 15, weight: .bold))
            if !filter.isEmpty { Text("\(filter.apply(items).count) of \(items.count)").font(.scaled(size: 12)).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText()) }
            Spacer()
            if !filter.isEmpty {
                if !naming, !saved.all.contains(where: { isOn($0) }) { Button("Save…") { withAnimation(.smooth(duration: 0.25)) { name = suggestion; naming = true }; namesIt = true }.buttonStyle(.borderless) }
                Button("Clear All") { change { $0 = LibraryFilter() }; naming = false }.buttonStyle(.borderless)
            }
        }
    }

    /// What it does, short.
    private var suggestion: String { filter.chips.prefix(2).map(\.title).joined(separator: ", ") }
    private func isOn(_ one: SavedFilters.One) -> Bool { LibraryFilter(rawValue: one.filter).map { $0.isLike(filter) } ?? false }

    private var nameField: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($namesIt).onSubmit(keep).submitLabel(.done)
            Button("Cancel") { withAnimation(.smooth(duration: 0.25)) { naming = false } }.buttonStyle(.borderless)
            Button("Save", action: keep).buttonStyle(.borderless).fontWeight(.semibold).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .transition(.opacity)
    }
    private func keep() {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Haptics.tap()
        withAnimation(.smooth(duration: 0.25)) { saved.keep(filter, as: name); naming = false }
    }

    private var keptOnes: some View {
        titled(L("Saved")) {
            ForEach(saved.all) { one in
                let on = isOn(one)
                ChipButton(title: one.name, on: on) { change { $0 = on ? LibraryFilter() : LibraryFilter(rawValue: one.filter) ?? $0 } }
                    .contextMenu {
                        if !filter.isEmpty, !on { Button("Replace with Current Filter", systemImage: "arrow.triangle.2.circlepath") { withAnimation(.smooth(duration: 0.25)) { saved.keep(filter, as: one.name) } } }
                        Button("Delete", systemImage: "trash", role: .destructive) { withAnimation(.smooth(duration: 0.25)) { saved.remove(one) } }
                    }
            }
        }
    }

    // MARK: Chips

    private func change(_ edit: (inout LibraryFilter) -> Void) {
        Haptics.pick()
        withAnimation(.smooth(duration: 0.3)) { edit(&filter) }
    }

    private func titled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.scaled(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) { content() }
        }
    }
    @ViewBuilder private func group(_ title: String, _ options: [String], _ chosen: Set<String>, toggle: @escaping (String) -> Void) -> some View {
        // From a saved filter or an earlier visit, something may be on that nothing here has: it still has to be there to be taken away.
        let options = options + chosen.subtracting(options).sorted()
        if options.count > 1 || !chosen.isEmpty {
            titled(title) { ForEach(options, id: \.self) { option in ChipButton(title: option, on: chosen.contains(option)) { toggle(option) } } }
        }
    }

    // MARK: Rules

    private var rules: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Rules").font(.scaled(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if filter.rules.count > 1 {
                    Menu(filter.anyRule ? L("One is enough") : L("All have to fit")) {
                        Picker("", selection: Binding(get: { filter.anyRule }, set: { any in change { $0.anyRule = any } })) {
                            Text("All have to fit").tag(false)
                            Text("One is enough").tag(true)
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    .menuStyle(.button).buttonStyle(.borderless).font(.scaled(size: 12)).fixedSize()
                }
                Menu { fieldMenu { field in change { $0.rules.append(FilterRule(field)) } } } label: { Label("Add Rule", systemImage: "plus") }
                    .menuStyle(.button).buttonStyle(QuietButton(small: true)).menuIndicator(.hidden).fixedSize()
            }
            ForEach($filter.rules) { $rule in
                RuleRow(rule: $rule, options: choices.options[rule.field] ?? [], names: choices.names[rule.field] ?? [], fields: fieldMenu) { change { $0.rules.removeAll { $0.id == rule.id } } }
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            if filter.rules.isEmpty { Text("For everything else: length, people, formats, dates and more.").font(.scaled(size: 12)).foregroundStyle(.secondary) }
        }
    }

    private func fieldMenu(_ pick: @escaping (FilterRule.Field) -> Void) -> AnyView {
        AnyView(ForEach(FilterRule.Field.groups, id: \.title.key) { group in
            let fields = group.fields.filter { choices.fields.contains($0) && ($0 != .mine || Mine.isOn) }
            if !fields.isEmpty { Section(String(localized: group.title)) { ForEach(fields, id: \.self) { field in Button(field.title) { pick(field) } } } }
        })
    }

    nonisolated private static func choices(_ items: [Item], _ servers: [String: String]) -> Choices {
        func common(_ values: [String], limit: Int) -> [String] {
            var counts: [String: Int] = [:]
            for v in values where !v.isEmpty { counts[v, default: 0] += 1 }
            return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
        }
        var c = Choices()
        let kinds = Set(items.map(\.kind.rawValue)), all: [Item.Kind] = [.movie, .show, .season, .episode, .collection, .playlist, .video, .other]
        c.kinds = all.map(\.rawValue).filter(kinds.contains)
        c.genres = common(items.flatMap(\.genres), limit: 40).sorted()
        c.decades = Set(items.compactMap { $0.year.map { $0 / 10 * 10 } }).sorted(by: >)
        c.ratings = common(items.compactMap(\.contentRating), limit: 16).sorted { SortOrder.age($0) < SortOrder.age($1) }
        let order = ["4K", "1080p", "720p", "576p", "SD"]
        c.resolutions = Set(items.compactMap(\.resolutionLabel)).sorted { (order.firstIndex(of: $0) ?? 9) < (order.firstIndex(of: $1) ?? 9) }
        c.hasHDR = items.contains { $0.media.contains { $0.hdr != nil } }
        c.studios = common(items.compactMap(\.studio), limit: 24)
        c.countries = common(items.flatMap(\.countries), limit: 16)
        for field in FilterRule.Field.allCases {
            let rule = FilterRule(field)
            guard items.contains(where: rule.speaks) else { continue }
            switch field.shape {
            case .choice:
                let found = common(items.flatMap { rule.choices($0, servers) }, limit: 200)
                // Everything the same: nothing to tell apart.
                guard found.count > 1 else { continue }
                c.options[field] = switch field {
                case .resolution: c.resolutions.isEmpty ? found : order.filter(found.contains)
                case .age: found.sorted { SortOrder.age($0) < SortOrder.age($1) }
                case .kind: c.kinds
                case .video, .audio, .channels: found
                default: found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                }
            case .text: if field != .title { c.names[field] = common(items.flatMap(rule.texts), limit: 5000) }
            default: break
            }
            c.fields.insert(field)
        }
        return c
    }
}

private struct ChipButton: View {
    let title: String
    let on: Bool
    let press: () -> Void
    #if os(macOS)
    private let height: CGFloat = 24, size: CGFloat = 12
    #else
    private let height: CGFloat = 30, size: CGFloat = 14
    #endif
    /// Solid, like the filled button on a page: `.primary` turns to nothing on a popover's glass.
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: press) {
            Text(title).font(.scaled(size: size, weight: on ? .semibold : .regular)).lineLimit(1)
                .padding(.horizontal, height * 0.42).frame(height: height)
                .background(Capsule().fill(on ? AnyShapeStyle(scheme == .dark ? Color.white : Color.black) : AnyShapeStyle(.primary.opacity(0.08))))
                .foregroundStyle(on ? AnyShapeStyle(scheme == .dark ? Color.black : Color.white) : AnyShapeStyle(.primary))
                .contentShape(Capsule())
        }
        .buttonStyle(FeltButton())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One rule: what, how compared, with what.
private struct RuleRow: View {
    @Binding var rule: FilterRule
    let options: [String]
    let names: [String]
    let fields: (@escaping (FilterRule.Field) -> Void) -> AnyView
    let remove: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Menu { fields { field in withAnimation(.smooth(duration: 0.25)) { rule.change(to: field) } } } label: { word(rule.field.title, bold: true) }
                Menu {
                    Picker("", selection: $rule.test) { ForEach(FilterRule.Test.all(for: rule.field.shape), id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
                } label: { word(rule.test.title) }
                Spacer(minLength: 0)
                Button(action: remove) { Image(systemName: "xmark").font(.scaled(size: 10, weight: .bold)).foregroundStyle(.secondary).frame(width: 24, height: 24).contentShape(Circle()) }
                    .buttonStyle(FeltButton()).accessibilityLabel("Remove Rule")
            }
            .menuStyle(.button).buttonStyle(FeltButton()).menuIndicator(.hidden)
            value
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14))
    }

    private func word(_ text: String, bold: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(text).font(.scaled(size: Platform.isTouch ? 15 : 13, weight: bold ? .semibold : .regular)).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.scaled(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var value: some View {
        switch rule.field.shape {
        case .flag: EmptyView()
        case .choice:
            Menu {
                ForEach(options + rule.values.subtracting(options).sorted(), id: \.self) { option in
                    Toggle(shown(option), isOn: Binding(get: { rule.values.contains(option) }, set: { _ in Haptics.pick(); withAnimation(.smooth(duration: 0.3)) { _ = rule.values.formSymmetricDifference([option]) } }))
                }
            } label: { word(rule.values.isEmpty ? L("Choose…") : rule.values.sorted().map(shown).formatted(.list(type: .or))).foregroundStyle(rule.values.isEmpty ? .secondary : .primary) }
                #if os(iOS)
                .menuActionDismissBehavior(.disabled)
                #endif
                .menuStyle(.button).buttonStyle(FeltButton()).menuIndicator(.hidden)
        case .text:
            TextField(rule.field == .title ? "Word in the title" : "Name", text: $rule.text).textFieldStyle(.roundedBorder).focused($typing).autocorrectionDisabled()
            let near = suggestions
            if !near.isEmpty { FlowLayout(spacing: 6) { ForEach(near, id: \.self) { name in ChipButton(title: name, on: false) { Haptics.pick(); rule.text = name; typing = false } } } }
        case .number:
            HStack(spacing: 8) {
                NumberField(number: $rule.number, step: step, range: rule.field == .mine ? 0.5...5 : 0...100_000)
                if !rule.field.unit.isEmpty { Text(rule.field.unit).foregroundStyle(.secondary) }
            }
        case .date:
            HStack(spacing: 8) {
                NumberField(number: $rule.number, step: 1, range: 1...10_000)
                Menu {
                    Picker("", selection: $rule.span) { ForEach(FilterRule.Span.allCases, id: \.self) { Text($0.title(Int(rule.number))).tag($0) } }.pickerStyle(.inline).labelsHidden()
                } label: { word(rule.span.title(Int(rule.number))) }
                    .menuStyle(.button).buttonStyle(FeltButton()).menuIndicator(.hidden)
            }
        }
    }
    private func shown(_ option: String) -> String { rule.field == .kind ? LibraryFilter.kindName(option) : option }
    private var step: Double { switch rule.field { case .critics, .audience, .mine: 0.5; case .length: 5; default: 1 } }

    /// Names of theirs as you type, whoever is in most of the list first.
    private var suggestions: [String] {
        let words = rule.text.split(separator: " ")
        guard rule.text.count > 1, !words.isEmpty else { return [] }
        let found = names.lazy.filter { name in words.allSatisfy { name.localizedStandardContains($0) } }.prefix(4)
        return found.count == 1 && found.first == rule.text || found.contains(rule.text) ? [] : Array(found)
    }
}

/// A number to type, or to change step by step.
private struct NumberField: View {
    @Binding var number: Double
    let step: Double
    let range: ClosedRange<Double>
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("", value: Binding(get: { number }, set: { number = min(max($0, range.lowerBound), range.upperBound) }), format: .number.grouping(.never).precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: (Platform.isTouch ? 84 : 64) * TextScale.now)
                .focused($typing)
                #if os(iOS)
                .keyboardType(.decimalPad)
                // What's typed takes the number's place, instead of standing in front of it.
                .onChange(of: typing) { if typing { Task { try? await Task.sleep(for: .milliseconds(50)); UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) } } }
                #endif
            Stepper("", value: $number, in: range, step: step).labelsHidden()
        }
    }
}

/// Chips for the filters that are on, each with a way to take it away.
struct FilterChips: View {
    @Binding var filter: LibraryFilter
    var body: some View {
        if !filter.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(filter.chips) { chip in
                    if chip.isOr { Text("or").font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 24).padding(.horizontal, 2) }
                    Button { Haptics.pick(); withAnimation(.smooth(duration: 0.3)) { chip.remove(&filter) } } label: {
                        HStack(spacing: 5) { Text(chip.title).lineLimit(1); Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary) }
                            .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 24)
                            .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .buttonStyle(FeltButton())
                    .accessibilityLabel("Remove filter \(chip.title)")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
        }
    }
}

/// Everything filtered away.
struct NothingFits: View {
    var kind: Item.Kind?
    let clear: () -> Void
    var body: some View {
        ContentUnavailableView { Label("Nothing Fits", systemImage: "line.3.horizontal.decrease") } description: {
            Text(kind == .show ? "No show here fits all those filters." : kind == .movie ? "No film here fits all those filters." : "Nothing here fits all those filters.")
        } actions: { Button("Clear Filters") { withAnimation(.smooth(duration: 0.3)) { clear() } } }
            .padding(.top, 40)
    }
}
