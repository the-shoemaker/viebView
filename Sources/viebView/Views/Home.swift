import SwiftUI

/// What to watch now: where you stopped, the next episodes, what's new in each library, and something you haven't seen.
struct HomePage: View {
    private var store: LibraryStore { .shared }
    @State private var passed = TitlePassed()

    struct Shelves: Equatable, Codable {
        var going: [Item] = []
        var added: [String: [Item]] = [:]
    }
    @State private var shelves: Shelves?
    @State private var settled = false
    /// How the page looked last time, so coming back to it changes nothing.
    @MainActor private(set) static var last: Shelves?
    /// Someone else is watching now.
    static func forget() { last = nil; keptLast = nil }

    init() { if let last = Self.last { _shelves = State(initialValue: last) } }

    var body: some View {
        let shelves = shelves.map { s in Shelves(going: ContinueWatching.shared.filter(s.going.map { Rewatch.shared.dressed(store.fresh($0)) }.filter { !$0.isWatched || $0.progress != nil }), added: s.added.mapValues { Self.onePerShow($0).map(store.fresh) }) }
        let suggested = Suggestions.list()
        let layout = HomeLayout.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                #if os(iOS)
                // As in viebOmatics: the big title is part of the page, and the small one takes over in the bar once it's scrolled away.
                TabTitle(text: L("Home"), passed: passed).padding(.horizontal, pageMargin).padding(.bottom, -20)
                #endif
                // Also waits for the libraries themselves: the watchlist and "Haven't Seen Yet" are made from them, and would change a moment later.
                if let shelves, store.sources.allSatisfy(store.hasList) {
                    ForEach(layout.onPage) { shelf in
                        part(shelf, shelves: shelves, suggested: suggested)
                            // A shelf taken away is gone at once, before the others move up: fading slowly where it was, it
                            // showed through the ones sliding over it.
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.1)), removal: .opacity.animation(.easeOut(duration: 0.08))))
                    }
                    if shelves.going.isEmpty, shelves.added.values.allSatisfy(\.isEmpty), suggested.isEmpty {
                        ContentUnavailableView(store.showsDownloads ? "Nothing Downloaded" : "Nothing Here Yet", systemImage: store.showsDownloads ? "arrow.down.circle" : "film.stack",
                                               description: Text(store.showsDownloads ? "What you download from the pages of films and shows is here to watch without a connection." : "Films and shows from your server will show up here."))
                            .frame(maxWidth: .infinity, minHeight: 360)
                    }
                    // At the end, out of the way: it's needed now and then, not every time the page opens.
                    Button { layout.isEditing = true } label: { Label("Customize Home…", systemImage: "slider.horizontal.3") }
                        .buttonStyle(QuietButton(small: true)).frame(maxWidth: .infinity).padding(.top, 6)
                        .tip(L("Choose which shelves Home shows, their order and look, and add your own"))
                } else {
                    WaitingShelves().transition(.opacity)
                }
            }
            #if os(macOS)
            .padding(.top, pageTopGap + 6)
            #else
            .padding(.top, 4)
            #endif
            .padding(.bottom, 28).holdsPlace()
        }
        #if os(macOS)
        .modifier(HomeEditorPresenter())
        #endif
        #if os(iOS)
        .tabTitle(L("Home"), passed: passed)
        #endif
        .background(alignment: .top) { CoverWash(paths: colors(shelves), strength: 1.1) }
        .task { await PagesAhead.shared.warmUp() }
        .task(id: "\(store.sources.map(\.id).joined(separator: ","))|\(store.connected)|\(store.libraryRevision)|\(store.progressRevision)|\(store.goingRevision)|\(PlayerModel.shared.isFull)") {
            // Closing the player brings back what changed; while it's open nothing needs to.
            guard !PlayerModel.shared.isFull else { return }
            #if os(macOS)
            // Back from the player: once it has landed in its corner. Changed while it shrank over the page, the page flashed by in pieces.
            if Flight.shared.phase != .none { try? await Task.sleep(for: .seconds(Flight.duration + 0.35)); guard !Task.isCancelled else { return } }
            #endif
            let who = People.shared.current
            let loading = Task { try? await load() }
            // Opening the app: the page as it was last time, unless the server answers right away. Then nothing is swapped in front of you.
            if self.shelves == nil, let kept = await Self.kept() {
                let quick = await withTaskGroup(of: Shelves?.self) { group in
                    group.addTask { await loading.value }
                    group.addTask { try? await Task.sleep(for: .milliseconds(900)); return nil }
                    let first = await group.next() ?? nil
                    group.cancelAll()
                    return first
                }
                guard who == People.shared.current else { return }
                show(quick ?? kept)
            }
            let fresh = await loading.value
            guard who == People.shared.current else { return }
            if let fresh { show(fresh); if !store.showsDownloads { Self.keep(fresh) } }
            // Only once the servers have really been asked and didn't answer.
            else if self.shelves == nil, !store.sources.contains(where: { store.client($0.server) == nil }) { show(Shelves()) }
        }
    }

    /// One shelf of the page, as the layout has it.
    @ViewBuilder private func part(_ shelf: HomeShelf, shelves: Shelves, suggested: [Item]) -> some View {
        let style: Shelf.Style = shelf.look == .wide ? .wide : .posters
        switch shelf.kind {
        case .hero:
            BigPicture(going: shelves.going, suggested: suggested, start: shelf.heroStart).padding(.horizontal, pageMargin)
        case .going:
            if !shelves.going.isEmpty {
                // All of it on a page of its own, to sort by progress and the rest.
                Shelf(title: shelf.title, items: Array(shelves.going.prefix(shelf.limit)), style: style, subtitle: Self.left, menu: AnyView(menu(shelf)),
                      opens: .covers(title: shelf.title, items: shelves.going, sort: .own))
            }
        case .watchlist:
            WatchlistShelf(title: shelf.title, limit: shelf.limit, menu: AnyView(menu(shelf)))
        case .added:
            if let id = shelf.source, let source = store.source(id), let items = shelves.added[id], !items.isEmpty {
                Shelf(title: shelf.title, items: Array(items.prefix(shelf.limit)), all: store.items(source), sort: .added, style: style, menu: AnyView(menu(shelf)))
            }
        case .unseen:
            if suggested.count > 4 { Shelf(title: shelf.title, items: Array(suggested.prefix(shelf.limit)), sort: .own, style: style, menu: AnyView(menu(shelf)), opens: .discover) }
        case .custom:
            let items = shelf.items()
            if !items.isEmpty { Shelf(title: shelf.title, items: items, sort: shelf.order, style: style, menu: AnyView(menu(shelf))) }
        }
    }

    /// "S2 · E5 · 12 min left": where you are, under the poster.
    private static func left(_ item: Item) -> String? {
        let rest = item.resumeSeconds.map { L("\(Int(((item.seconds - $0) / 60).rounded(.up))) min left") }
        let bits = [item.kind == .episode ? item.episodeLabel?.replacingOccurrences(of: " · ", with: "") : item.year.map(String.init), rest].compactMap { $0 }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    /// On each shelf's heading.
    @ViewBuilder private func menu(_ shelf: HomeShelf) -> some View {
        let layout = HomeLayout.shared
        Button("Move Up", systemImage: "arrow.up") { layout.move(shelf.id, by: -1) }.disabled(!layout.canMove(shelf.id, by: -1))
        Button("Move Down", systemImage: "arrow.down") { layout.move(shelf.id, by: 1) }.disabled(!layout.canMove(shelf.id, by: 1))
        if shelf.kind != .watchlist {
            Picker("Show As", selection: Binding(get: { shelf.look }, set: { var s = shelf; s.look = $0; layout.update(s) })) {
                ForEach(HomeShelf.Look.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
        }
        Divider()
        Button("Change Shelf…", systemImage: "slider.horizontal.3") { layout.edited = shelf.id; layout.isEditing = true }
        Button("Hide from Home", systemImage: "eye.slash") { layout.show(shelf.id, false) }
        Button("Customize Home…", systemImage: "house") { layout.isEditing = true }
    }

    /// What the page showed last, kept on disk: the server's own lists for it aren't, and older leftovers would show other films first.
    nonisolated private static var keptFile: URL { AnswerCache.directory.appendingPathComponent("home.shelves") }
    private static func kept() async -> Shelves? {
        let file = keptFile
        return await Task.detached(priority: .userInitiated) { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Shelves.self, from: $0) } }.value
    }
    @MainActor private static var keptLast: Shelves?
    private static func keep(_ shelves: Shelves) {
        guard shelves != keptLast else { return }
        keptLast = shelves
        let file = keptFile
        Task.detached(priority: .utility) { try? JSONEncoder().encode(shelves).write(to: file, options: .atomic) }
    }

    private func show(_ new: Shelves) {
        Self.last = new
        if shelves == nil, !settled { shelves = new } else if shelves != new { withAnimation(.smooth(duration: 0.35)) { shelves = new } }
        settled = true
    }

    private func load() async throws -> Shelves {
        let store = store
        let servers = Array(Set(store.sources.map(\.server)))
        var going: [Item] = [], added: [String: [Item]] = [:]
        // One library that won't answer mustn't empty the whole page: each part stands alone.
        var answered = 0, asked = 0
        await withTaskGroup(of: (String?, [Item]?).self) { group in
            for server in servers {
                guard let client = store.client(server) else { continue }
                asked += 1
                group.addTask {
                    let begun = try? await client.continueWatching(), next = try? await client.nextUp()
                    return (nil, begun == nil && next == nil ? nil : (begun ?? []) + (next ?? []))
                }
            }
            for source in store.sources {
                guard let client = store.client(source.server) else { continue }
                asked += 1
                let host = store.host(of: source).id
                group.addTask { (host, try? await client.recentlyAdded(source.library)) }
            }
            for await (id, items) in group {
                guard let items else { continue }
                answered += 1
                if let id { added[id, default: []] += items } else { going += items }
            }
        }
        // From several servers in one library: the newest first again, each film as the first server's in line.
        for (id, items) in added {
            guard let source = store.source(id), !store.guests(of: source).isEmpty else { added[id] = Self.onePerShow(items); continue }
            added[id] = Self.onePerShow(Copies.shared.once(items.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.map { $0.kind == .movie || $0.kind == .show ? Copies.shared.all($0)[0] : $0 }))
        }
        // Not connected yet (asked == 0): nothing to show for now, rather than an empty page with some film on top.
        if answered == 0 { throw URLError(.cannotConnectToHost) }
        // What you watched last comes first, whether you're in the middle of an episode or the next one is due: that's what you'll most
        // likely go on with. An episode not begun yet counts from when you last watched its show. Each show once.
        var shows: [String: Int] = [:]
        for show in store.sources.flatMap({ store.items($0) ?? [] }) where show.kind == .show { if let at = show.lastViewedAt { shows[(show.server ?? "") + "/" + show.ratingKey] = at } }
        // A show you're watching again goes on with its next episode, whatever the server thinks is next in it. And a special that nobody
        // began isn't what comes next in a show.
        let again = await Rewatch.shared.items(), rewatched = Set(again.map(ContinueWatching.key))
        going.removeAll { $0.progress == nil && $0.showID != nil && rewatched.contains(ContinueWatching.key($0)) }
        going += again
        // And what was only just started, here or on another device, before the server lists it.
        for one in await JustStarted.shared.items() {
            if let i = going.firstIndex(where: { $0.id == one.id }) { going[i].lastViewedAt = max(going[i].lastViewedAt ?? 0, one.lastViewedAt ?? 0) } else { going.append(one) }
        }
        going = await store.onlyOn(going)
        store.heard(going)
        going = await Self.withoutSpecials(going)
        // Neither known: the server's own order says where it belongs, right before the one that follows.
        var times = [Int](repeating: 0, count: going.count), after: [String: Int] = [:]
        for i in going.indices.reversed() {
            let server = going[i].server ?? "", show = going[i].showID.flatMap { shows[server + "/" + $0] }
            times[i] = going[i].lastViewedAt ?? show ?? after[server] ?? 0
            after[server] = max(times[i], after[server] ?? 0)
        }
        let newest = going.indices.sorted { times[$0] != times[$1] ? times[$0] > times[$1] : $0 < $1 }
        var seenShows = Set<String>(), seen = Set<String>()
        let ordered = newest.map { going[$0] }.filter { item in
            guard seen.insert(Copies.shared.key(item)).inserted else { return false }
            if item.showID != nil { return seenShows.insert(Copies.shared.showKey(item)).inserted }
            return true
        }
        return Shelves(going: ordered, added: added)
    }

    /// The next regular episode instead of a special, unless specials are what you're watching.
    private static func withoutSpecials(_ items: [Item]) async -> [Item] {
        guard items.contains(where: { Order.isSpecial($0) && $0.progress == nil }) else { return items }
        var result: [Item] = []
        for item in items {
            guard Order.isSpecial(item), item.progress == nil, let show = item.showID else { result.append(item); continue }
            guard let all = await first(within: 4, { try? await Copies.shared.episodes(ofShow: show, on: item.server) }) else { continue }
            if let last = all.filter({ $0.lastViewedAt != nil }).max(by: { $0.lastViewedAt! < $1.lastViewedAt! }), Order.isSpecial(last) { result.append(item); continue }
            if var next = Order.next(all), !next.isWatched, !Order.isSpecial(next) {
                next.lastViewedAt = next.lastViewedAt ?? item.lastViewedAt ?? all.compactMap(\.lastViewedAt).max()
                result.append(next)
            }
        }
        return result
    }

    /// Recently added in a library of shows: each show once, where its newest episode came in, so a whole season added at once
    /// doesn't fill the shelf, and a new episode still brings its show forward.
    static func onePerShow(_ items: [Item]) -> [Item] {
        var seen = Set<String>()
        return items.filter { item in seen.insert(item.showID != nil ? Copies.shared.showKey(item) : item.id).inserted }
    }

    /// The first pictures on the page give it its colours.
    private func colors(_ shelves: Shelves?) -> [String] {
        let first = (shelves?.going.prefix(3) ?? []).compactMap(\.posterImage)
        if !first.isEmpty { return first }
        return Array(store.shown.compactMap { shelves?.added[$0.id]?.first?.posterImage }.prefix(3))
    }
}

/// White on a picture: the main button where the page around it is dark.
struct HeroButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.black)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(.white, in: .capsule)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The shelves before anything is there: empty shapes, so nothing jumps when it comes.
private struct WaitingShelves: View {
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var visible = false
    @State private var slow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).frame(height: 320).padding(.horizontal, pageMargin)
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    Capsule().frame(width: 200, height: 14).padding(.horizontal, pageMargin)
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(0..<10, id: \.self) { i in
                            VStack(alignment: .leading, spacing: 7) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).frame(width: size.shelf, height: size.shelf * 1.5)
                                Capsule().frame(width: size.shelf * (i % 2 == 0 ? 0.7 : 0.55), height: 9).padding(.top, 2)
                            }
                        }
                    }
                    .padding(.horizontal, pageMargin)
                    .fixedSize()
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }
            }
        }
        .foregroundStyle(.quaternary.opacity(0.5))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay(alignment: .top) {
            if slow {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Connecting to your server…") }
                    .font(.callout).padding(.horizontal, 18).frame(height: 44).glassEffect(.regular, in: .capsule).padding(.top, 140).transition(.opacity)
            }
        }
        .opacity(visible ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.easeOut(duration: 0.3)) { visible = true }
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.smooth) { slow = true }
        }
    }
}
