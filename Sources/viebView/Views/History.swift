import SwiftUI

/// One thing watched, and when.
struct Watched: Identifiable, Equatable, Sendable {
    let item: Item
    let at: Date
    var id: String { item.id + "@" + String(Int(at.timeIntervalSince1970)) }
}

/// What was watched, from every server as they remember it. Kept while the app runs: coming back to the page shows it at once,
/// then whatever came since.
@MainActor @Observable final class WatchHistory {
    static let shared = WatchHistory()
    private(set) var entries: [Watched]?
    private(set) var failed = false

    func forget() { entries = nil; failed = false }

    func load() async {
        let store = LibraryStore.shared, servers = Array(Set(store.sources.map(\.server))), who = People.shared.current
        var found: [Item] = [], answered = 0
        await withTaskGroup(of: [Item]?.self) { group in
            for server in servers {
                guard let client = store.client(server) else { continue }
                group.addTask { try? await client.history() }
            }
            for await items in group { if let items { found += items; answered += 1 } }
        }
        found = await store.onlyOn(found)
        guard who == People.shared.current else { return }
        var new = found.compactMap { item in item.lastViewedAt.map { Watched(item: item, at: Date(timeIntervalSince1970: TimeInterval($0))) } }.sorted { $0.at > $1.at }
        if answered == 0, !servers.isEmpty { failed = true; if entries == nil { entries = [] }; return }
        failed = false
        // Seen once, and noted by every server that has it (or twice in a row by one): once is enough.
        var last: [String: Date] = [:]
        new = new.filter { entry in
            let key = Copies.shared.key(entry.item)
            defer { last[key] = entry.at }
            return last[key].map { $0.timeIntervalSince(entry.at) > (store.isMerging ? 6 : 0.5) * 3600 } ?? true
        }
        guard new != entries else { return }
        withAnimation(entries == nil ? nil : .smooth(duration: 0.3)) { entries = new }
    }

    /// The show or film an entry belongs to, whichever server it's from.
    static func subject(_ item: Item) -> String { item.kind == .episode ? "show " + Copies.shared.showKey(item) : Copies.shared.key(item) }
}

/// A film, or what was watched of a show (or one of its seasons) in some time, newest first.
struct WatchedGroup: Identifiable, Equatable {
    let entries: [Watched]
    var id: String { entries[0].id }
    var latest: Watched { entries[0] }
    var isShow: Bool { latest.item.kind == .episode }

    @MainActor static func make(_ entries: [Watched], bySeason: Bool, oldestFirst: Bool) -> [WatchedGroup] {
        var order: [String] = [], parts: [String: [Watched]] = [:]
        for entry in entries.sorted(by: { $0.at > $1.at }) {
            let key = WatchHistory.subject(entry.item) + (entry.item.kind == .episode ? bySeason ? "/\(entry.item.parentIndex ?? 1)" : "" : entry.id)
            if parts[key] == nil { order.append(key) }
            parts[key, default: []].append(entry)
        }
        let all = order.compactMap { parts[$0].map(WatchedGroup.init) }
        return oldestFirst ? all.sorted { $0.entries.last!.at < $1.entries.last!.at } : all
    }
}

/// Days and spans in as few words as they need.
enum WatchedTime {
    static func time(_ at: Date) -> String { PartDate.time(at) }

    /// "Today", "Sunday", "Sunday, 14.12.2026".
    static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return L("Today") }
        if calendar.isDateInYesterday(day) { return L("Yesterday") }
        return isRecent(day) ? PartDate.string(day, "EEEE") : PartDate.weekday(day, long: true)
    }
    private static func isRecent(_ day: Date) -> Bool {
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: .now)).day.map { $0 < 7 } ?? false
    }
    /// "Today", "Sunday", "14.12.2026".
    static func short(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) || calendar.isDateInYesterday(day) || isRecent(day) { return title(day) }
        return PartDate.day(day)
    }
    /// One day, or from one to another: "Sunday to Today", "14.12. to 18.12.2026".
    static func span(_ entries: [Watched]) -> String {
        guard let last = entries.map(\.at).max(), let first = entries.map(\.at).min() else { return "" }
        if Calendar.current.isDate(first, inSameDayAs: last) { return short(last) }
        if isRecent(last) { return L("\(short(first)) to \(short(last))") }
        return L("\(Calendar.current.isDate(first, equalTo: last, toGranularity: .year) ? PartDate.short(first) : PartDate.day(first)) to \(PartDate.day(last))")
    }

    /// What covers are gathered under: this week, last week, then month by month.
    static func period(_ at: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(at, equalTo: .now, toGranularity: .weekOfYear) { return L("This Week") }
        if let before = calendar.date(byAdding: .weekOfYear, value: -1, to: .now), calendar.isDate(at, equalTo: before, toGranularity: .weekOfYear) { return L("Last Week") }
        let month = PartDate.string(at, "LLLL")
        if calendar.isDate(at, equalTo: .now, toGranularity: .month) { return L("Earlier in \(month)") }
        return calendar.isDate(at, equalTo: .now, toGranularity: .year) ? month : PartDate.string(at, "LLLL yyyy")
    }
}

/// What you watched. As a list day by day, each show once with that day's episodes; as covers week by week and month by month,
/// each season once, opening on everything watched of it.
struct HistoryPage: View {
    private var history: WatchHistory { .shared }
    @AppStorage("historyKind") private var kind = Kind.all
    @AppStorage("historyGrid") private var grid = false
    @AppStorage("historyOldest") private var oldest = false
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var find = ""

    enum Kind: String, CaseIterable, Identifiable {
        case all, films, episodes
        var id: Self { self }
        var title: String { switch self { case .all: L("All"); case .films: L("Films"); case .episodes: L("Shows") } }
    }

    static func forget() { WatchHistory.shared.forget() }

    var body: some View {
        let shown = (history.entries ?? []).filter { entry in
            (kind == .all || (kind == .films) == (entry.item.kind != .episode))
                && (find.isEmpty || entry.item.title.localizedStandardContains(find) || entry.item.showName.localizedStandardContains(find))
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let entries = history.entries, entries.isEmpty || shown.isEmpty {
                    if !find.isEmpty, !entries.isEmpty { NothingFound(text: find) }
                    else {
                        ContentUnavailableView(history.failed ? "History Isn’t Available" : "Nothing Watched Yet", systemImage: "clock.arrow.circlepath",
                                               description: Text(history.failed ? "The server didn’t answer. Try again in a moment." : "Whatever you watch, here or in other apps, shows up here with the day and time."))
                            .frame(maxWidth: .infinity, minHeight: 360)
                    }
                } else if history.entries == nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 300)
                }
                Morphing(grid) { LazyVStack(alignment: .leading, spacing: 0) { days(shown) } } second: { LazyVStack(alignment: .leading, spacing: 0) { covers(shown) } }
            }
            .animation(.smooth(duration: 0.3), value: kind)
            .animation(.smooth(duration: 0.3), value: oldest)
            .pagePadding()
        }
        .task { await history.load() }
        .modifier(FindInPage(text: $find, prompt: L("Find in History")))
    }

    @ViewBuilder private var header: some View {
        let has = history.entries?.isEmpty == false
        // On a phone the choice gets a row of its own, the width of the page, under the title.
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                PageHeading(L("History"))
                if Platform.isPhone, has { kinds.frame(maxWidth: .infinity) } else { Spacer() }
                if has {
                    if !Platform.isPhone { kinds.fixedSize() }
                    Button { Haptics.pick(); oldest.toggle() } label: { Image(systemName: oldest ? "arrow.up" : "arrow.down").contentTransition(.symbolEffect(.replace)) }
                        .buttonStyle(QuietButton(round: true, small: !Platform.isPhone))
                        .tip(oldest ? L("Oldest first") : L("Latest first")).accessibilityLabel(oldest ? "Oldest first" : "Latest first")
                    EpisodeLayoutSwitch(key: "historyGrid")
                }
            }
        }
        .padding(.bottom, Platform.isPhone ? 0 : 6)
    }
    private var kinds: some View {
        Picker("Show", selection: $kind) { ForEach(Kind.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
    }

    private func days(_ shown: [Watched]) -> some View {
        let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.at) }.sorted { oldest ? $0.key < $1.key : $0.key > $1.key }
        return ForEach(days, id: \.key) { day, entries in
            VStack(alignment: .leading, spacing: 0) {
                WatchedHeading(title: WatchedTime.title(day), detail: Self.count(entries))
                VStack(alignment: .leading, spacing: Platform.isPhone ? 22 : 24) {
                    ForEach(WatchedGroup.make(entries, bySeason: false, oldestFirst: oldest)) { WatchedDay(group: $0, oldest: oldest) }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .transition(.opacity)
        }
    }

    private func covers(_ shown: [Watched]) -> some View {
        // In the order they come: the entries are sorted by time already.
        var titles: [String] = [], parts: [String: [Watched]] = [:]
        for entry in oldest ? shown.reversed() : shown {
            let title = WatchedTime.period(entry.at)
            if parts[title] == nil { titles.append(title) }
            parts[title, default: []].append(entry)
        }
        return ForEach(titles, id: \.self) { title in
            let entries = parts[title] ?? []
            VStack(alignment: .leading, spacing: 0) {
                WatchedHeading(title: title, detail: Self.count(entries))
                LazyVGrid(columns: size.columns, alignment: .leading, spacing: size.rowSpacing) {
                    ForEach(WatchedGroup.make(entries, bySeason: true, oldestFirst: oldest)) { group in cover(group, title) }
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private func cover(_ group: WatchedGroup, _ period: String) -> some View {
        let item = LibraryStore.shared.fresh(group.latest.item), span = WatchedTime.span(group.entries)
        if group.isShow {
            let season = SeasonPage.season(of: item), n = group.entries.count
            // Short enough for three across on a phone.
            let name = Platform.isPhone ? season.index.flatMap { season.title == Item.season($0) && $0 > 0 ? "S\($0)" : nil } ?? season.title : season.title
            Card(item: season, subtitle: name + " · " + L(n, "\(n) episode", "\(n) episodes"), flight: Self.flight(group), tap: {
                Navigator.shared.open(.watched(WatchedSubject(item: group.latest.item, period: period, from: group.entries.last!.at, to: group.latest.at)))
            }, heading: item.showName, detail: span)
        } else {
            Card(item: item, subtitle: Calendar.current.isDateInToday(group.latest.at) || Calendar.current.isDateInYesterday(group.latest.at) ? "\(span), \(WatchedTime.time(group.latest.at))" : span, flight: Self.flight(group))
        }
    }

    /// The cover a day's film or show belongs to, once the days turn into covers.
    fileprivate static func flight(_ group: WatchedGroup) -> String {
        let item = group.latest.item
        return WatchedTime.period(group.latest.at) + "/" + WatchHistory.subject(item) + "/" + (group.isShow ? "\(item.parentIndex ?? 1)" : group.latest.id)
    }

    /// "2 films, 5 episodes".
    static func count(_ entries: [Watched]) -> String {
        let episodes = entries.filter { $0.item.kind == .episode }.count, films = entries.count - episodes
        return [films > 0 ? L(films, "\(films) film", "\(films) films") : nil, episodes > 0 ? L(episodes, "\(episodes) episode", "\(episodes) episodes") : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct WatchedHeading: View {
    let title: String, detail: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 19, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.top, 28).padding(.bottom, 14)
        .morphs()
    }
}

/// A film, or a show with what was watched of it that day beside its one cover.
private struct WatchedDay: View {
    let group: WatchedGroup
    let oldest: Bool
    private var phone: Bool { Platform.isPhone }

    var body: some View {
        let item = LibraryStore.shared.fresh(group.latest.item), n = group.entries.count, flight = HistoryPage.flight(group)
        HStack(alignment: .top, spacing: phone ? 12 : 18) {
            Button { open(item) } label: {
                Artwork(path: item.posterImage, pixels: 320, shape: .rounded(8), symbol: group.isShow ? "tv" : "film")
                    .frame(width: phone ? 68 : 92, height: phone ? 102 : 138)
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
                    .morphs(flight, .picture)
            }
            .buttonStyle(FeltButton())
            .itemMenu { ItemMenu(item: item) }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                if group.isShow {
                    Button { open(item) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.showName).font(.system(size: phone ? 17 : 16, weight: .semibold)).lineLimit(1).morphs(flight, .words)
                            if n > 1 { Text("\(n) episodes").font(.system(size: 13)).foregroundStyle(.secondary).fixedSize().morphs(flight) }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FeltButton())
                    .padding(.top, 2).padding(.bottom, 6)
                    ForEach(oldest ? group.entries.reversed() : group.entries) { WatchedRow(entry: $0).morphs(flight) }
                } else {
                    film(item)
                }
            }
        }
    }

    private func open(_ item: Item) { if group.isShow { Navigator.shared.openShow(of: item) } else { Navigator.shared.open(item) } }

    private func film(_ item: Item) -> some View {
        WatchedLine(item: item) { Navigator.shared.open(item) } content: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: phone ? 17 : 16, weight: .semibold)).lineLimit(2).morphs(HistoryPage.flight(group), .words)
                    let facts = Self.facts(item)
                    if !facts.isEmpty { Text(facts).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2).morphs(HistoryPage.flight(group)) }
                    if let words = item.tagline ?? item.summary, !words.isEmpty { Text(words).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 2).morphs(HistoryPage.flight(group)) }
                }
                Spacer(minLength: 0)
                Text(WatchedTime.time(group.latest.at)).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit().padding(.top, 2).morphs(HistoryPage.flight(group))
            }
            .multilineTextAlignment(.leading)
        }
    }

    /// "2019 · 2 h 12 min · Drama, Thriller · ★ 8.1".
    private static func facts(_ item: Item) -> String {
        [item.year.map(String.init), item.seconds > 0 ? item.seconds.spoken : nil, item.genres.isEmpty ? nil : item.genres.prefix(2).joined(separator: ", "),
         (item.audienceRating ?? item.rating).flatMap { $0 > 0 ? String(format: "★ %.1f", $0) : nil }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// An episode: a small picture, its name and number, and when.
private struct WatchedRow: View {
    let entry: Watched
    private var phone: Bool { Platform.isPhone }
    var body: some View {
        let episode = LibraryStore.shared.fresh(entry.item)
        WatchedLine(item: episode) { Navigator.shared.open(episode) } content: {
            HStack(spacing: phone ? 12 : 14) {
                Artwork(path: episode.stillImage, pixels: 320, shape: .rounded(7), symbol: "play.rectangle", aspect: 16 / 9, fallback: episode.stillFallback)
                    .frame(width: phone ? 92 : 112, height: phone ? 52 : 63)
                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.title).font(.system(size: phone ? 15.5 : 14.5, weight: .medium)).lineLimit(phone ? 2 : 1).multilineTextAlignment(.leading)
                    HStack(spacing: 0) {
                        if let label = episode.episodeLabel { Text(label) }
                        if phone { Text(" · " + WatchedTime.time(entry.at)) } else if episode.seconds > 0 { Text(" · " + episode.seconds.spoken) }
                    }
                    .font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                Spacer(minLength: 0)
                if !phone { Text(WatchedTime.time(entry.at)).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
    }
}

/// Something to click, bare on the page. Under the pointer it lights up; held for its menu, it's lifted on a solid ground.
private struct WatchedLine<Content: View>: View {
    let item: Item
    let open: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false
    var body: some View {
        Button(action: open) {
            content.padding(.vertical, 6).padding(.horizontal, 8)
                .background(.primary.opacity(hovering ? 0.07 : 0), in: .rect(cornerRadius: 11, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        .itemMenu { ItemMenu(item: item) }
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .padding(.horizontal, -8)
    }
}

/// A season as the history has it: which show and season, in which time.
struct WatchedSubject: Hashable, Sendable {
    let item: Item
    let period: String
    let from: Date, to: Date
}

/// Everything watched of a season in some time, or of the whole show ever.
struct WatchedPage: View {
    let subject: WatchedSubject
    private var history: WatchHistory { .shared }
    @State private var scope = Scope.period
    @AppStorage("historyOldest") private var oldest = false
    enum Scope { case period, show }

    var body: some View {
        let item = subject.item, key = WatchHistory.subject(item)
        let ever = (history.entries ?? []).filter { WatchHistory.subject($0.item) == key }
        let some = ever.filter { $0.item.parentIndex == item.parentIndex && $0.at >= subject.from && $0.at <= subject.to }
        let shown = scope == .period ? some : ever
        let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.at) }.sorted { oldest ? $0.key < $1.key : $0.key > $1.key }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                top(item, shown)
                if ever.count > some.count {
                    Picker("Show", selection: $scope) {
                        Text(subject.period).tag(Scope.period)
                        Text("The Whole Show").tag(Scope.show)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 22)
                }
                if history.entries == nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200) }
                ForEach(days, id: \.key) { day, entries in
                    VStack(alignment: .leading, spacing: 0) {
                        WatchedHeading(title: WatchedTime.title(day), detail: HistoryPage.count(entries))
                        ForEach(entries.sorted { oldest ? $0.at < $1.at : $0.at > $1.at }) { WatchedRow(entry: $0) }
                    }
                    .frame(maxWidth: 860, alignment: .leading)
                    .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.3), value: scope)
            .animation(.smooth(duration: 0.3), value: oldest)
            .pagePadding()
        }
        .task { if history.entries == nil { await history.load() } }
    }

    private func top(_ item: Item, _ shown: [Watched]) -> some View {
        let season = SeasonPage.season(of: item), phone = Platform.isPhone
        let seconds = shown.reduce(0) { $0 + $1.item.seconds }
        return HStack(alignment: .center, spacing: phone ? 16 : 22) {
            Artwork(path: scope == .period ? season.posterImage : item.posterImage, pixels: 480, shape: .rounded(10), symbol: "tv")
                .frame(width: phone ? 104 : 132, height: phone ? 156 : 198)
                .shadow(color: .black.opacity(0.25), radius: 9, y: 5)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.showName).font(.system(size: phone ? 22 : 28, weight: .bold)).lineLimit(3)
                // The same lines for both, each in its place: only what they say changes.
                let seasons = Set(shown.map { $0.item.parentIndex ?? 1 }).count
                Group {
                    Text(scope == .period || seasons < 2 ? season.title : L("\(seasons) Seasons")).font(.system(size: 15, weight: .medium))
                    Text([HistoryPage.count(shown), seconds > 0 ? seconds.spoken : nil].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 13.5)).monospacedDigit()
                    Text(WatchedTime.span(shown)).font(.system(size: 13.5)).monospacedDigit()
                }
                .foregroundStyle(.secondary).lineLimit(1).contentTransition(.numericText())
                HStack(spacing: 8) {
                    Button(season.title) { Navigator.shared.open(season) }.buttonStyle(QuietButton())
                    Button { Haptics.pick(); oldest.toggle() } label: { Image(systemName: oldest ? "arrow.up" : "arrow.down").contentTransition(.symbolEffect(.replace)) }
                        .buttonStyle(QuietButton(round: true)).tip(oldest ? L("Oldest first") : L("Latest first")).accessibilityLabel(oldest ? "Oldest first" : "Latest first")
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
    }
}
