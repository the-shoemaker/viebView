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

/// Lines of chips that wrap like words.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    /// Longer than a whole line, it's cut off there.
    private static func size(_ view: LayoutSubview, _ width: CGFloat) -> CGSize {
        let size = view.sizeThatFits(.unspecified)
        return size.width > width ? view.sizeThatFits(ProposedViewSize(width: width, height: nil)) : size
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = Self.size(view, width)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing; line = max(line, size.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = Self.size(view, bounds.width)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}
