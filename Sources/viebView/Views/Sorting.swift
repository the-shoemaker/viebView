import SwiftUI

enum SortOrder: String, Codable, CaseIterable, Identifiable {
    case title, released, added, viewed, plays, critics, audience, mine, contentRating, length, resolution, bitrate, unwatched, episodes, progress, random
    /// As the collection or season has it.
    case own
    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: L("Title")
        case .released: L("Release Date")
        case .added: L("Date Added")
        case .viewed: L("Last Watched")
        case .plays: L("Plays")
        case .critics: L("Critic Rating")
        case .audience: L("Audience Rating")
        case .mine: L("Your Rating")
        case .contentRating: L("Age Rating")
        case .length: L("Duration")
        case .resolution: L("Resolution")
        case .bitrate: L("Bitrate")
        case .unwatched: L("Unwatched Episodes")
        case .episodes: L("Episodes")
        case .progress: L("Progress")
        case .random: L("Random")
        case .own: L("Original Order")
        }
    }
    var name: String { title }

    static func options(for kind: Item.Kind) -> [SortOrder] { all(for: kind).filter { $0 != .mine || Mine.isOn } }
    private static func all(for kind: Item.Kind) -> [SortOrder] {
        switch kind {
        case .movie: [.title, .released, .added, .viewed, .plays, .critics, .audience, .mine, .contentRating, .length, .resolution, .bitrate, .progress, .random]
        case .show: [.title, .released, .added, .viewed, .critics, .audience, .mine, .contentRating, .unwatched, .episodes, .random]
        case .collection: [.title, .added, .episodes, .random]
        case .episode: [.own, .progress, .viewed, .title, .released, .added, .mine, .length]
        default: [.own, .title, .released, .added, .viewed, .critics, .audience, .mine, .length, .random]
        }
    }

    /// Which way most people want it first: newest, highest, most.
    var startsHigh: Bool { ![.title, .own, .contentRating, .random].contains(self) }

    @MainActor func sort(_ items: [Item]) -> [Item] {
        func by<T: Comparable>(_ value: (Item) -> T?) -> [Item] {
            // What has no value goes to the end, in either direction; ties stay alphabetical.
            let named = Self.alphabetical(items, by: \.sortKey)
            let with = named.filter { value($0) != nil }, without = named.filter { value($0) == nil }
            return with.enumerated().sorted { a, b in
                let x = value(a.element)!, y = value(b.element)!
                return x == y ? a.offset < b.offset : (startsHigh ? x > y : x < y)
            }.map(\.element) + without
        }
        switch self {
        case .title: return Self.alphabetical(items, by: \.sortKey)
        case .own: return items
        case .released: return by { $0.released ?? $0.year.map { String(format: "%04d", $0) } }
        case .added: return by(\.addedAt)
        case .viewed: return by(\.lastViewedAt)
        case .plays: return by { ($0.viewCount ?? 0) > 0 ? $0.viewCount : nil }
        case .critics: return by(\.rating)
        case .audience: return by(\.audienceRating)
        case .mine: return by(\.userRating)
        case .contentRating: return by { $0.contentRating.map(Self.age) }
        case .length: return by { $0.seconds > 0 ? $0.seconds : nil }
        case .resolution: return by { $0.best.map { ($0.width ?? 0) * ($0.height ?? 0) } }
        case .bitrate: return by { $0.best?.bitrate }
        case .unwatched: return by { $0.unwatchedCount > 0 ? $0.unwatchedCount : nil }
        case .episodes: return by(\.leafCount)
        case .progress: return by(\.progress)
        case .random: return Self.shuffled(items)
        }
    }

    /// Age ratings of all countries as one scale, roughly the youngest age they allow.
    static func age(_ rating: String) -> Int {
        let r = rating.uppercased().replacingOccurrences(of: "DE/", with: "").replacingOccurrences(of: "GB/", with: "")
        switch r {
        case "G", "TV-G", "TV-Y", "U", "FSK 0", "0", "ALL": return 0
        case "TV-Y7", "PG", "TV-PG", "FSK 6", "6", "7": return 6
        case "12", "12A", "FSK 12", "PG-13": return 12
        case "TV-14", "14", "15", "FSK 16", "16": return 15
        case "R", "TV-MA", "NC-17", "18", "FSK 18", "R18": return 18
        default: return Int(r.filter(\.isNumber)) ?? 10
        }
    }

    /// What's worth telling under a poster when it's sorted by this.
    @MainActor func detail(_ item: Item) -> String? {
        switch self {
        case .added: item.addedAt.map { PartDate.day(Date(timeIntervalSince1970: TimeInterval($0))) }
        case .viewed: item.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)).formatted(.relative(presentation: .named)) } ?? L("Not watched")
        case .plays: (item.viewCount ?? 0) == 1 ? L("Watched once") : (item.viewCount ?? 0) > 1 ? L("Watched \(item.viewCount!) times") : L("Not watched")
        case .critics: item.rating.map { String(format: "%.1f", $0) }
        case .audience: item.audienceRating.map { String(format: "%.1f", $0) }
        case .mine: [item.kind == .episode ? item.episodeLabel : item.kind == .season && !item.showName.isEmpty ? item.showName : nil, Mine.fact(item) ?? L("Not rated")].compactMap { $0 }.joined(separator: " · ")
        case .contentRating: item.contentRating
        case .length: item.seconds > 0 ? item.seconds.spoken : nil
        case .resolution: item.best?.label.split(separator: "·").prefix(2).joined(separator: "·").trimmingCharacters(in: .whitespaces)
        case .bitrate: item.best?.bitrate.map { String(format: "%.1f Mbps", Double($0) / 1000) }
        case .unwatched: item.unwatchedCount > 0 ? L("\(item.unwatchedCount) unwatched") : L("All watched")
        case .episodes: item.leafCount.map { item.kind == .collection ? L($0, "\($0) item", "\($0) items") : L($0, "\($0) episode", "\($0) episodes") }
        case .progress: item.progress.map { L("\(Int($0 * 100))% watched") }
        case .released: item.released.flatMap(Self.date).map(PartDate.day) ?? item.year.map(String.init)
        default: nil
        }
    }

    static func date(_ text: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(text.prefix(10)))
    }

    /// What a name is filed under: no brackets or quotes in front, "#" for numbers and signs.
    static func letter(_ name: String) -> (letter: String, name: Substring) {
        let name = name.drop { !$0.isLetter && !$0.isNumber }
        guard let first = name.first, first.isLetter else { return ("#", name) }
        return (String(String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased().prefix(1)), name)
    }

    /// A to Z, then everything under "#", so every letter is one stretch of the list.
    static func alphabetical(_ items: [Item], by name: (Item) -> String) -> [Item] {
        items.enumerated().map { i, item in (i, item, filed: letter(name(item))) }.sorted { a, b in
            if a.filed.letter != b.filed.letter {
                if a.filed.letter == "#" || b.filed.letter == "#" { return b.filed.letter == "#" }
                return a.filed.letter.localizedStandardCompare(b.filed.letter) == .orderedAscending
            }
            let order = String(a.filed.name).localizedStandardCompare(String(b.filed.name))
            return order == .orderedSame ? a.0 < b.0 : order == .orderedAscending
        }.map { $0.1 }
    }

    /// A new start of the app is a new order, too.
    private static let launch = Int.random(in: 0...1_000_000)
    static func shuffled(_ items: [Item], seed: Int = 0) -> [Item] {
        items.map { item -> (UInt64, Item) in
            // FNV, so the same seed always gives the same order.
            var h: UInt64 = 0xcbf29ce484222325 ^ UInt64(truncatingIfNeeded: (seed &+ launch) &* 0x9E3779B97F4A7C1)
            for byte in item.id.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
            h ^= h >> 33; h = h &* 0xff51afd7ed558ccd; h ^= h >> 33
            return (h, item)
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

/// An order and which way round. Choosing the one that's on already turns it around; a new one starts its usual way.
struct Sorting: RawRepresentable, Hashable {
    var order: SortOrder
    var reversed = false
    /// For random: which one of the many.
    var seed = 0

    init(_ order: SortOrder, reversed: Bool = false) { self.order = order; self.reversed = reversed }
    init?(rawValue: String) {
        let parts = rawValue.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard let order = parts.first.flatMap(SortOrder.init) else { return nil }
        self.init(order, reversed: parts.dropFirst().first == "-")
        seed = parts.count > 2 ? Int(parts[2]) ?? 0 : 0
    }
    var rawValue: String { "\(order.rawValue)|\(reversed ? "-" : "")|\(seed)" }

    /// By your stars, while those are switched off: by title instead. Switched on again, it's as it was.
    var usable: Sorting { order == .mine && !Mine.isOn ? Sorting(.title) : self }

    mutating func press(_ new: SortOrder) {
        if new == .random { self = Sorting(.random); seed = .random(in: 1...1_000_000) }
        else if new == order { if order != .own { reversed.toggle() } }
        else { self = Sorting(new) }
    }

    @MainActor func sort(_ items: [Item]) -> [Item] {
        if order == .random { return SortOrder.shuffled(items, seed: seed) }
        if order == .mine, !Mine.isOn { return usable.sort(items) }
        let sorted = order.sort(items)
        return reversed ? sorted.reversed() : sorted
    }

    /// Which way round it is, in words.
    func direction(_ reversed: Bool) -> String {
        switch order {
        case .title: reversed ? L("Z to A") : L("A to Z")
        case .released, .added, .viewed: reversed ? L("Oldest First") : L("Newest First")
        case .plays, .unwatched, .episodes, .progress: reversed ? L("Least First") : L("Most First")
        case .critics, .audience, .mine, .resolution, .bitrate: reversed ? L("Lowest First") : L("Highest First")
        case .contentRating: reversed ? L("Oldest Audience First") : L("Youngest Audience First")
        case .length: reversed ? L("Shortest First") : L("Longest First")
        case .random: L("New Every Time")
        case .own: ""
        }
    }
}

/// What stands under a poster: the year, or what it's sorted by.
@MainActor func facts(_ item: Item, sortedBy: SortOrder?) -> String {
    let told = plainFacts(item, sortedBy: sortedBy)
    guard sortedBy != .mine, let mine = Mine.fact(item) else { return told }
    return told.isEmpty ? mine : told + " · " + mine
}
@MainActor private func plainFacts(_ item: Item, sortedBy: SortOrder?) -> String {
    if let sortedBy, sortedBy != .title, sortedBy != .random, sortedBy != .own, let told = sortedBy.detail(item) { return told }
    switch item.kind {
    case .show:
        let years = item.year.map(String.init)
        if Extras.shared.watchedMarks, item.unwatchedCount > 0, (item.viewedLeafCount ?? 0) > 0 { return [years, L("\(item.unwatchedCount) left")].compactMap { $0 }.joined(separator: " · ") }
        return years ?? ""
    case .collection: return item.leafCount.map { L($0, "\($0) item", "\($0) items") } ?? ""
    case .season: return item.leafCount.map { L($0, "\($0) episode", "\($0) episodes") } ?? ""
    case .episode: return [item.episodeLabel, item.seconds > 0 ? item.seconds.spoken : nil].compactMap { $0 }.joined(separator: " · ")
    default: return Extras.shared.year ? item.year.map(String.init) ?? "" : ""
    }
}

/// A line with a fact at its right end. Text that's too long dissolves before it instead of pushing it away.
struct FadingLine<Content: View>: View {
    let fact: String?
    @ViewBuilder let content: Content

    var body: some View {
        let shows = fact?.isEmpty == false
        HStack(spacing: 4) {
            content.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).opacity(shows ? 0 : 1)
                .overlay(alignment: .leading) { if shows { content.fixedSize().transition(.identity) } }
                .clipped()
                .mask { HStack(spacing: 0) { Rectangle(); LinearGradient(gradient: .eased(.black, [(0, 1), (1, shows ? 0 : 1)]), startPoint: .leading, endPoint: .trailing).frame(width: 26) } }
            if let fact, shows { Text(fact).monospacedDigit().lineLimit(1).fixedSize().transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
    }
}

extension EnvironmentValues {
    /// What the posters here are sorted by, so they can show it.
    @Entry var sortedBy: SortOrder?
    /// On the page that shows nothing but downloads, the mark says nothing.
    @Entry var marksDownloads = true
}

/// "Sort" as a button with a menu. Pressing the chosen order again turns it around.
struct SortMenu<More: View>: View {
    @Binding var sorting: Sorting
    let options: [SortOrder]
    @ViewBuilder var more: More

    var body: some View {
        let sorting = sorting.usable
        Menu {
            ForEach(options) { order in
                let on = sorting.order == order
                Toggle(isOn: Binding(get: { on }, set: { _ in withAnimation(.smooth(duration: 0.3)) { self.sorting.press(order) } })) {
                    Text(order.name)
                    if on, order != .own { Text(sorting.direction(sorting.reversed)) }
                }
            }
            more
        } label: {
            Label { Text(sorting.order.name) } icon: { Image(systemName: sorting.order == .random ? "shuffle" : sorting.order == .own ? "list.number" : sorting.reversed ? "arrow.up" : "arrow.down") }
        }
        #if os(iOS)
        .menuActionDismissBehavior(.disabled)
        #endif
        .buttonStyle(QuietButton(small: true)).menuIndicator(.hidden).fixedSize()
        .tip(L("Sort. Choose the same again to turn it around."))
    }
}
extension SortMenu where More == EmptyView {
    init(sorting: Binding<Sorting>, options: [SortOrder]) { self.init(sorting: sorting, options: options) { EmptyView() } }
}

// MARK: - Filters

/// Which part of a library shows, like Plex's filters: what you've seen, genres, decades, age ratings, picture quality, studios.
struct LibraryFilter: Hashable, RawRepresentable {
    enum Status: String, Codable, CaseIterable { case all, unwatched, inProgress, watched
        var title: String { switch self { case .all: L("All"); case .unwatched: L("Unwatched"); case .inProgress: L("In Progress"); case .watched: L("Watched") } }
    }
    var status = Status.all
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

    init() {}
    /// Kept as JSON. Not Codable itself: with a raw value that's JSON too, encoding would call itself forever.
    private struct Stored: Codable {
        var status: Status, genres: Set<String>, decades: Set<Int>, ratings: Set<String>, resolutions: Set<String>, hdr: Bool, studios: Set<String>, countries: Set<String>
        // Missing in what was kept before there was one.
        var stars: Mine.Part?
    }
    init?(rawValue: String) {
        guard let s = try? JSONDecoder().decode(Stored.self, from: Data(rawValue.utf8)) else { return nil }
        status = s.status; genres = s.genres; decades = s.decades; ratings = s.ratings; resolutions = s.resolutions; hdr = s.hdr; studios = s.studios; countries = s.countries; stars = s.stars
    }
    var rawValue: String {
        let s = Stored(status: status, genres: genres, decades: decades, ratings: ratings, resolutions: resolutions, hdr: hdr, studios: studios, countries: countries, stars: stars)
        return (try? JSONEncoder().encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    // Field by field: the standard one for raw values would compare JSON, where sets come out in any order.
    static func == (a: LibraryFilter, b: LibraryFilter) -> Bool {
        a.status == b.status && a.genres == b.genres && a.decades == b.decades && a.ratings == b.ratings && a.resolutions == b.resolutions
            && a.hdr == b.hdr && a.studios == b.studios && a.countries == b.countries && a.stars == b.stars
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(status); hasher.combine(genres); hasher.combine(decades); hasher.combine(ratings)
        hasher.combine(resolutions); hasher.combine(hdr); hasher.combine(studios); hasher.combine(countries); hasher.combine(stars)
    }
    var isEmpty: Bool { count == 0 }
    var count: Int { (status == .all ? 0 : 1) + genres.count + decades.count + ratings.count + resolutions.count + (hdr ? 1 : 0) + studios.count + countries.count + (starred == nil ? 0 : 1) }

    @MainActor func apply(_ items: [Item]) -> [Item] {
        guard !isEmpty else { return items }
        return items.filter { item in
            switch status {
            case .all: break
            case .unwatched: if item.kind == .show ? item.unwatchedCount == 0 && (item.leafCount ?? 0) > 0 : item.isWatched || item.progress != nil { return false }
            case .inProgress: if item.kind == .show ? !((item.viewedLeafCount ?? 0) > 0 && item.unwatchedCount > 0) : item.progress == nil { return false }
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
            return true
        }
    }

    /// 1990s
    static func decade(_ d: Int) -> String { L("\(String(d))s") }

    /// The filters that are on, as chips to take away one by one.
    var chips: [(title: String, remove: (inout LibraryFilter) -> Void)] {
        var all: [(String, (inout LibraryFilter) -> Void)] = []
        if status != .all { all.append((status.title, { $0.status = .all })) }
        if let starred { all.append((starred == .rated ? L("Rated by You") : starred == .unrated ? L("Not Rated by You") : L("Yours: \(starred.title)"), { $0.stars = nil })) }
        for g in genres.sorted() { all.append((g, { $0.genres.remove(g) })) }
        for d in decades.sorted() { all.append((Self.decade(d), { $0.decades.remove(d) })) }
        for r in ratings.sorted() { all.append((r, { $0.ratings.remove(r) })) }
        for r in resolutions.sorted() { all.append((r, { $0.resolutions.remove(r) })) }
        if hdr { all.append(("HDR", { $0.hdr = false })) }
        for s in studios.sorted() { all.append((s, { $0.studios.remove(s) })) }
        for c in countries.sorted() { all.append((c, { $0.countries.remove(c) })) }
        return all
    }
}

/// The filter button and its popover. What can be chosen comes from the library itself, most common first.
struct FilterButton: View {
    @Binding var filter: LibraryFilter
    let items: [Item]
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                Text(filter.isEmpty ? L("Filter") : L(filter.count, "\(filter.count) Filter", "\(filter.count) Filters")).contentTransition(.numericText())
            }
        }
        .buttonStyle(QuietButton(small: true))
        .tip(L("Show only some of them"))
        .popover(isPresented: $open, arrowEdge: .bottom) { FilterPanel(filter: $filter, items: items).presentationCompactAdaptation(.popover) }
    }
}

private struct FilterPanel: View {
    @Binding var filter: LibraryFilter
    let items: [Item]
    @State private var choices = Choices()

    struct Choices {
        var genres: [String] = [], decades: [Int] = [], ratings: [String] = [], resolutions: [String] = [], studios: [String] = [], countries: [String] = [], hasHDR = false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Filter").font(.system(size: 15, weight: .bold))
                    Spacer()
                    if !filter.isEmpty { Button("Clear All") { change { $0 = LibraryFilter() } }.buttonStyle(.borderless) }
                }
                Picker("", selection: Binding(get: { filter.status }, set: { s in change { $0.status = s } })) {
                    ForEach(LibraryFilter.Status.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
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
        }
        .frame(width: 380).frame(maxHeight: 560)
        .task(id: items.count) {
            let items = items
            choices = await Task.detached(priority: .userInitiated) { Self.choices(items) }.value
        }
    }

    private func change(_ edit: (inout LibraryFilter) -> Void) {
        Haptics.pick()
        withAnimation(.smooth(duration: 0.3)) { edit(&filter) }
    }

    @ViewBuilder private func group(_ title: String, _ options: [String], _ chosen: Set<String>, toggle: @escaping (String) -> Void) -> some View {
        if options.count > 1 || !chosen.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                FlowLayout(spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        let on = chosen.contains(option)
                        Button { toggle(option) } label: {
                            Text(option).font(.system(size: 12, weight: on ? .semibold : .regular))
                                .padding(.horizontal, 10).frame(height: 24)
                                .background(Capsule().fill(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.08))))
                                .foregroundStyle(on ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(FeltButton())
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }

    nonisolated private static func choices(_ items: [Item]) -> Choices {
        func common(_ values: [String], limit: Int) -> [String] {
            var counts: [String: Int] = [:]
            for v in values where !v.isEmpty { counts[v, default: 0] += 1 }
            return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
        }
        var c = Choices()
        c.genres = common(items.flatMap(\.genres), limit: 40).sorted()
        c.decades = Set(items.compactMap { $0.year.map { $0 / 10 * 10 } }).sorted(by: >)
        c.ratings = common(items.compactMap(\.contentRating), limit: 16).sorted { SortOrder.age($0) < SortOrder.age($1) }
        let order = ["4K", "1080p", "720p", "576p", "SD"]
        c.resolutions = Set(items.compactMap(\.resolutionLabel)).sorted { (order.firstIndex(of: $0) ?? 9) < (order.firstIndex(of: $1) ?? 9) }
        c.hasHDR = items.contains { $0.media.contains { $0.hdr != nil } }
        c.studios = common(items.compactMap(\.studio), limit: 24)
        c.countries = common(items.flatMap(\.countries), limit: 16)
        return c
    }
}

/// Chips for the filters that are on, each with a way to take it away.
struct FilterChips: View {
    @Binding var filter: LibraryFilter
    var body: some View {
        if !filter.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(Array(filter.chips.enumerated()), id: \.element.title) { _, chip in
                    Button { Haptics.pick(); withAnimation(.smooth(duration: 0.3)) { chip.remove(&filter) } } label: {
                        HStack(spacing: 5) { Text(chip.title); Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary) }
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

/// Lines of chips that wrap like words.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing; line = max(line, size.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}
