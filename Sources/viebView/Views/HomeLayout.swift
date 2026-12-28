import SwiftUI

/// One part of Home: the big picture, Continue Watching, what's new in a library, or a shelf of your own.
struct HomeShelf: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case hero, going, watchlist, added, unseen, custom }
    enum Look: String, Codable, CaseIterable, Identifiable {
        case posters, wide
        var id: String { rawValue }
        var title: String { self == .posters ? L("Posters") : L("Wide Pictures") }
        var symbol: String { self == .posters ? "rectangle.portrait" : "rectangle" }
    }
    /// Which of the big picture's three is in the middle when Home opens.
    enum HeroStart: String, Codable, CaseIterable, Identifiable {
        case discover, watching, watchlist
        var id: String { rawValue }
        var title: String {
            switch self {
            case .discover: L("Discover")
            case .watching: L("Continue Watching")
            case .watchlist: L("From Your Watchlist")
            }
        }
        /// Something saved by an older version can't stop the shelves from loading.
        init(from decoder: Decoder) throws { self = Self(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .watching }
    }
    var id: String
    var kind: Kind
    var source: String?
    var genre: String?
    var order: SortOrder
    var unwatched: Bool
    var name: String
    var look: Look
    var limit: Int
    var hidden: Bool
    /// Only for the big picture. Missing in what was saved before there was a choice.
    var start: HeroStart?
    var heroStart: HeroStart { start ?? .watching }

    init(id: String = "custom " + UUID().uuidString, kind: Kind = .custom, source: String? = nil, genre: String? = nil, order: SortOrder = .audience, unwatched: Bool = false, name: String = "", look: Look = .posters, limit: Int = 30, hidden: Bool = false) {
        self.id = id; self.kind = kind; self.source = source; self.genre = genre; self.order = order; self.unwatched = unwatched; self.name = name; self.look = look; self.limit = limit; self.hidden = hidden
    }

    static let limits = [10, 20, 30, 50, 100]
    static var orders: [SortOrder] { [.audience, .critics, .mine, .added, .released, .viewed, .plays, .length, .resolution, .title, .random].filter { $0 != .mine || Mine.isOn } }

    @MainActor var title: String {
        switch kind {
        case .hero: L("Big Picture")
        case .going: L("Continue Watching")
        case .watchlist: L("Watchlist")
        case .added: library.map { L("Recently Added in \($0)") } ?? L("Recently Added")
        case .unseen: L("Discover")
        case .custom: name.isEmpty ? automaticTitle : name
        }
    }

    @MainActor var library: String? { source.flatMap { LibraryStore.shared.source($0)?.library.title } }

    @MainActor var automaticTitle: String {
        let lead: String = switch order {
        case .audience, .critics: L("Top Rated")
        case .mine: L("Your Top Rated")
        case .added: L("Recently Added")
        case .released: L("Newest")
        case .viewed: L("Recently Watched")
        case .plays: L("Most Watched")
        case .length: L("Longest")
        case .resolution: L("Sharpest")
        case .random: L("Something")
        default: ""
        }
        let what = [unwatched ? L("Unwatched") : nil, genre].compactMap { $0 }.joined(separator: " ")
        let head = lead.isEmpty ? what : what.isEmpty ? lead : L("\(lead) \(what)")
        let place = library ?? L("All Films")
        return head.isEmpty ? place : L("\(head) in \(place)")
    }

    /// A line under the title in the editor.
    @MainActor var summary: String {
        switch kind {
        case .hero: heroStart == .watching ? L("Discover, Continue Watching and your watchlist · opens on what you were watching")
            : heroStart == .discover ? L("Discover, Continue Watching and your watchlist · opens on Discover") : L("Discover, Continue Watching and your watchlist · opens on your watchlist")
        case .going, .added: L("\(look.title) · up to \(limit)")
        case .unseen: L("Picked from what you watch · up to \(limit)")
        case .watchlist: L("What you mean to watch · up to \(limit)")
        case .custom: [order.title, unwatched ? L("unwatched only") : nil, look.title, L("up to \(limit)")].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var hasLook: Bool { kind != .hero }

    var symbol: String {
        switch kind {
        case .hero: "photo.on.rectangle"
        case .going: "play.circle"
        case .watchlist: "bookmark"
        case .added: "sparkles"
        case .unseen: "sparkles.tv"
        case .custom: "line.3.horizontal.decrease.circle"
        }
    }

    /// What a shelf of your own shows, from the libraries already loaded.
    @MainActor func items() -> [Item] {
        let store = LibraryStore.shared
        let pool = source.flatMap(store.source).map { store.items($0) ?? [] } ?? store.movieSources.flatMap { store.items($0) ?? [] }
        var list = pool
        if let genre { list = list.filter { $0.genres.contains(genre) } }
        if unwatched { list = list.filter { !$0.isWatched } }
        switch order {
        case .viewed: list = list.filter { $0.lastViewedAt != nil }
        case .plays: list = list.filter { ($0.viewCount ?? 0) > 0 }
        case .mine: list = list.filter { ($0.userRating ?? 0) > 0 }
        default: break
        }
        let day = Int(Date().timeIntervalSince1970 / 86400)
        return Array((order == .random ? SortOrder.shuffled(list, seed: day) : order.sort(list)).prefix(limit))
    }
}

/// Which shelves Home shows and in which order. What isn't saved yet (a library switched on later) comes where it would stand anyway.
@MainActor @Observable
final class HomeLayout {
    static let shared = HomeLayout()
    private var saved: [HomeShelf] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Whose.key("homeShelves")) } }
    /// Home stays as it was while its editor is open over it: drawing it again at every switch made the switches lag,
    /// and its shelves moved about behind the sheet. It changes once, when the editor closes.
    var isEditing = false { didSet { if isEditing != oldValue { hold(isEditing) } } }
    /// Freezing isn't watched, so Home isn't drawn again when an editor opens; only `released`, and only when something changed.
    @ObservationIgnored private var frozen: [HomeShelf] = []
    @ObservationIgnored private var holders = 0
    private var released = 0
    /// Keeps Home as it is while shelves are being changed over it.
    func hold(_ on: Bool) {
        let was = holders > 0
        if on, !was { frozen = shown }
        holders = max(0, holders + (on ? 1 : -1))
        if !on, was, holders == 0, frozen != shown { withAnimation(.smooth(duration: 0.35)) { released += 1 } }
    }
    /// What Home shows right now.
    var onPage: [HomeShelf] {
        _ = released
        return holders > 0 ? frozen : shown
    }
    /// The shelf whose settings are open, and whether a new one is being made. Their sheets hang on the whole form:
    /// from inside its list (a section) iOS never brought them up.
    var changing: HomeShelf?
    var adding = false
    /// Opens the editor at this shelf.
    var edited: String?

    private init() {
        saved = Self.kept
    }
    private static var kept: [HomeShelf] { UserDefaults.standard.data(forKey: Whose.key("homeShelves")).flatMap { try? JSONDecoder().decode([HomeShelf].self, from: $0) } ?? [] }
    func reread() { let kept = Self.kept; if kept != saved { saved = kept } }

    private var natural: [HomeShelf] {
        let store = LibraryStore.shared
        return [HomeShelf(id: "hero", kind: .hero), HomeShelf(id: "going", kind: .going)]
            + (Watchlist.shared.isAvailable ? [HomeShelf(id: "watchlist", kind: .watchlist)] : [])
            + store.shown.map { HomeShelf(id: "added " + $0.id, kind: .added, source: $0.id, order: .added) }
            + [HomeShelf(id: "unseen", kind: .unseen, order: .random, limit: 24)]
    }

    /// Everything, including shelves of libraries that are off right now.
    private var merged: [HomeShelf] {
        var list = saved
        let natural = natural
        for (i, shelf) in natural.enumerated() where !list.contains(where: { $0.id == shelf.id }) {
            let before = natural[..<i].reversed().first { p in list.contains { $0.id == p.id } }
            let at = before.flatMap { b in list.firstIndex { $0.id == b.id } }.map { $0 + 1 } ?? 0
            list.insert(shelf, at: at)
        }
        return list
    }

    /// What can be shown now: a library's shelf only while that library is on.
    var all: [HomeShelf] {
        let store = LibraryStore.shared
        // One by your stars is away as long as those are.
        return merged.filter { ($0.order != .mine || $0.kind != .custom || Extras.shared.mine) && ($0.source.map { id in store.shown.contains { $0.id == id } } ?? true) }
    }
    var shown: [HomeShelf] { all.filter { !$0.hidden } }
    func shelf(_ id: String) -> HomeShelf? { merged.first { $0.id == id } }

    func update(_ shelf: HomeShelf) {
        var list = merged
        if let i = list.firstIndex(where: { $0.id == shelf.id }) { list[i] = shelf } else { list.insert(shelf, at: min(list.firstIndex { $0.kind == .going }.map { $0 + 1 } ?? 0, list.count)) }
        withAnimation(.smooth(duration: 0.35)) { saved = list }
    }
    func show(_ id: String, _ on: Bool) { guard var s = shelf(id) else { return }; s.hidden = !on; update(s) }
    func remove(_ id: String) { withAnimation(.smooth(duration: 0.35)) { saved = merged.filter { $0.id != id } } }
    /// Among the shelves you see; steps over hidden ones.
    func move(_ id: String, by step: Int) {
        var list = merged
        let visible = all.map(\.id)
        guard let at = visible.firstIndex(of: id), visible.indices.contains(at + step), let from = list.firstIndex(where: { $0.id == id }), let to = list.firstIndex(where: { $0.id == visible[at + step] }) else { return }
        list.swapAt(from, to)
        withAnimation(.smooth(duration: 0.35)) { saved = list }
    }
    /// Dragged to another place, in the order the editor lists them. Shelves of libraries that are away keep their own places.
    func move(from: IndexSet, to: Int) {
        let visible = all.map(\.id)
        var reordered = visible
        reordered.move(fromOffsets: from, toOffset: to)
        guard reordered != visible else { return }
        var list = merged, next = reordered.makeIterator()
        for i in list.indices where visible.contains(list[i].id) {
            if let id = next.next(), let shelf = merged.first(where: { $0.id == id }) { list[i] = shelf }
        }
        withAnimation(.smooth(duration: 0.35)) { saved = list }
    }
    /// From one place in the editor's list to another.
    func move(at from: Int, to: Int) { move(from: IndexSet(integer: from), to: to > from ? to + 1 : to) }
    /// Whether that's the name of a shelf with what you're in the middle of.
    func isWatching(_ title: String) -> Bool { title == L("Continue Watching") || all.contains { (shelf: HomeShelf) -> Bool in shelf.kind == .going && shelf.title == title } }
    func canMove(_ id: String, by step: Int) -> Bool { all.map(\.id).firstIndex(of: id).map { all.indices.contains($0 + step) } ?? false }
    var isStandard: Bool { saved.isEmpty }
    func reset() { withAnimation(.smooth(duration: 0.35)) { saved = [] } }
}

// MARK: - Editing

/// The shelves, each switched on or off, moved up and down, and changed. In the settings and as a sheet from Home.
struct HomeSettings: View {
    /// In Home's own editor the two buttons below the list float at the bottom, as in viebOmatics; in the settings they're in the list.
    var floating = false
    private var layout: HomeLayout { .shared }
    static let standardQuestion = Question(title: "Go back to the standard Home?", message: "Your own shelves are removed and the order is reset.", verb: "Back to Standard") { HomeLayout.shared.reset() }

    var body: some View {
        PartCard("Shelves", note: "Press a shelf to change it.") {
            // As in viebOmatics: a press on a shelf opens its settings, the switch shows or hides it, and the handle sorts it, only up and down.
            ReorderList(entries: layout.all, rowHeight: Self.rowHeight) { from, to in layout.move(at: from, to: to) } row: { row($0) }
                .padding(.horizontal, -PartStyle.inset).padding(.vertical, -7)
        }
        .onAppear { if let id = layout.edited { layout.changing = layout.shelf(id); layout.edited = nil } }
        #if os(iOS)
        // In the settings too, which lie over Home on a phone.
        .onAppear { layout.hold(true) }
        .onDisappear { layout.hold(false) }
        #endif
        if !floating {
            PartCard {
                ActionRow("Add Shelf", "Add…") { layout.adding = true }.partSpot("Add Shelf")
                AskRow("Back to Standard", "Reset…", Self.standardQuestion).disabled(layout.isStandard)
            }
        }
    }

    #if os(macOS)
    private static let rowHeight: CGFloat = 50
    #else
    private static let rowHeight: CGFloat = 62
    #endif

    private func row(_ shelf: HomeShelf) -> some View {
        HStack(spacing: 10) {
            Button { layout.changing = shelf } label: {
                HStack(spacing: 12) {
                    Image(systemName: shelf.symbol).foregroundStyle(.secondary).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shelf.title).foregroundStyle(.primary).minimumScaleFactor(0.8)
                        Text(shelf.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .opacity(shelf.hidden ? 0.5 : 1)
                .padding(.leading, 14).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(FeltButton())
            .tip(L("Change “\(shelf.title)”"))
            Toggle(shelf.title, isOn: Binding(get: { !shelf.hidden }, set: { layout.show(shelf.id, $0) }))
                .labelsHidden().toggleStyle(AccentSwitch()).fixedSize()
        }
        .partSpot("shelf/" + shelf.id)
    }
}

/// A shelf's settings, and a new shelf, over Home's editor.
struct ShelfSheets: ViewModifier {
    /// Only where Home's shelves are listed, so one press never brings up two.
    var active = true
    @Bindable private var layout = HomeLayout.shared
    func body(content: Content) -> some View {
        content
            .sheet(item: active ? $layout.changing : .constant(nil)) { shelf in ShelfEditor(shelf: shelf, isNew: false) }
            .sheet(isPresented: active ? $layout.adding : .constant(false)) { ShelfEditor(shelf: HomeShelf(), isNew: true) }
    }
}

/// Brings up Home's editor. A modifier of its own, so opening it draws nothing else again.
struct HomeEditorPresenter: ViewModifier {
    @Bindable private var layout = HomeLayout.shared
    func body(content: Content) -> some View { content.sheet(isPresented: $layout.isEditing) { HomeEditorSheet() } }
}

/// Home's editor on its own, from the page.
struct HomeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var layout: HomeLayout { .shared }
    @State private var path: [Int] = []
    var body: some View {
        DialogStack(path: $path, title: { _ in L("Customize Home") }, confirm: { _ in (L("Done"), { dismiss() }) }) { _ in
            DialogCards { HomeSettings(floating: true) }.modifier(ShelfSheets())
                #if os(iOS)
                // As in viebOmatics: the two buttons float over the list at the bottom.
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    VStack(spacing: 4) {
                        Button { layout.adding = true } label: { Label("Add Shelf…", systemImage: "plus").frame(maxWidth: .infinity).padding(.vertical, 5) }
                            .buttonStyle(.glass).controlSize(.large).fontWeight(.semibold)
                        AskButton("Back to Standard…", HomeSettings.standardQuestion)
                            .buttonStyle(FeltButton()).font(.system(size: 15)).foregroundStyle(.secondary).padding(8)
                            .disabled(layout.isStandard)
                    }
                    .padding(.horizontal, 20).padding(.top, 10)
                }
                #endif
        } extra: { _ in
            #if os(macOS)
            Button("Add Shelf…", systemImage: "plus") { layout.adding = true }.buttonStyle(QuietButton())
            AskButton("Back to Standard…", HomeSettings.standardQuestion).buttonStyle(QuietButton()).disabled(layout.isStandard)
            #endif
        }
        #if os(macOS)
        .frame(width: 520, height: 600)
        #endif
    }
}

/// One shelf: what it shows (for your own), how it looks and how much.
struct ShelfEditor: View {
    @State var shelf: HomeShelf
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Int] = []
    private var layout: HomeLayout { .shared }
    private var store: LibraryStore { .shared }

    var body: some View {
        DialogStack(path: $path, title: { _ in isNew ? L("New Shelf") : shelf.title }, cancel: isNew ? { dismiss() } : nil, confirm: { _ in (isNew ? L("Add") : L("Done"), { save() }) }) { _ in
            DialogCards {
                if shelf.kind == .custom {
                    PartCard("What It Shows") {
                        LabeledContent("Name") { TextField("Name", text: $shelf.name, prompt: Text(shelf.automaticTitle)).cardField() }
                        PartPicker("From", selection: $shelf.source) {
                            Text("All Films").tag(String?.none)
                            ForEach(store.shown) { Text($0.library.title).tag(Optional($0.id)) }
                        }
                        .partSpot("From")
                        PartPicker("Genre", selection: $shelf.genre) {
                            Text("Any").tag(String?.none)
                            ForEach(genres, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .partSpot("Genre")
                        PartPicker("Order", selection: $shelf.order) { ForEach(HomeShelf.orders) { Text(name($0)).tag($0) } }.partSpot("Order")
                        Switch("Unwatched Only", isOn: $shelf.unwatched)
                    }
                }
                if shelf.kind == .hero {
                    PartCard(note: "The other two are beside it: swipe to see them.") {
                        PartPicker("First Picture", selection: Binding(get: { shelf.heroStart }, set: { shelf.start = $0 })) {
                            ForEach(HomeShelf.HeroStart.allCases) { Text($0.title).tag($0) }
                        }
                        .partSpot("First Picture")
                    }
                }
                if shelf.hasLook {
                    PartCard("Look") {
                        if shelf.kind != .watchlist {
                            PartPicker("Show As", selection: $shelf.look) { ForEach(HomeShelf.Look.allCases) { Text($0.title).tag($0) } }.partSpot("Show As")
                        }
                        PartPicker("Maximum Shown", selection: $shelf.limit) { ForEach(HomeShelf.limits, id: \.self) { Text("\($0)").tag($0) } }.partSpot("Maximum Shown")
                    }
                }
                if shelf.kind == .custom {
                    let found = shelf.items()
                    PartCard("Preview") {
                        if found.isEmpty { Text("Nothing fits yet.").foregroundStyle(.secondary) }
                        else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                // Drawn as the shelf will be: posters, or wide pictures.
                                HStack(spacing: 8) {
                                    ForEach(found.prefix(12)) { item in
                                        if shelf.look == .wide {
                                            Artwork(path: item.stillImage, pixels: 320, shape: .rounded(6), symbol: "play.rectangle", aspect: 16 / 9, fallback: item.stillFallback).frame(width: 150, height: 84)
                                        } else {
                                            Poster(item: item, pixels: 200, radius: 6, marks: false).frame(width: 56, height: 84)
                                        }
                                    }
                                }
                                .animation(.smooth(duration: 0.25), value: shelf.look)
                            }
                            Text("\(found.count == shelf.limit ? "\(found.count)+" : "\(found.count)") fit").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !isNew, shelf.kind == .custom {
                    DeleteButton(title: "Delete Shelf", question: Question(title: "Delete the shelf “\(shelf.title)”?", message: "Only the shelf goes; the films stay.", verb: "Delete") { layout.remove(shelf.id); dismiss() })
                }
            }
        }
        #if os(macOS)
        .frame(width: 480, height: shelf.kind == .custom ? 600 : 300)
        #endif
    }

    private func name(_ order: SortOrder) -> String {
        switch order {
        case .audience: L("Audience Rating")
        case .critics: L("Critic Rating")
        case .mine: L("Your Rating")
        case .viewed: L("Recently Watched")
        case .plays: L("Most Watched")
        case .added: L("Recently Added")
        case .released: L("Newest First")
        default: order.title
        }
    }

    /// The genres of the chosen library, most common first.
    private var genres: [String] {
        let pool = shelf.source.flatMap(store.source).map { store.items($0) ?? [] } ?? store.movieSources.flatMap { store.items($0) ?? [] }
        var count: [String: Int] = [:]
        for item in pool { for g in item.genres { count[g, default: 0] += 1 } }
        return count.filter { $0.value >= 3 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    private func save() {
        if shelf.genre.map({ g in !genres.contains(g) }) ?? false { shelf.genre = nil }
        layout.update(shelf)
        dismiss()
    }
}

// MARK: - All libraries

/// On iPhone and iPad: the libraries you pinned come first in the Library tab, the rest behind "All Libraries".
@MainActor @Observable final class LibraryPins {
    static let shared = LibraryPins()
    /// "library <id>" or "collections <id>", in the order pinned.
    private(set) var ids: [String] = UserDefaults.standard.stringArray(forKey: Whose.key("pinnedLibraries")) ?? [] {
        didSet { UserDefaults.standard.set(ids, forKey: Whose.key("pinnedLibraries")) }
    }
    func reread() { ids = UserDefaults.standard.stringArray(forKey: Whose.key("pinnedLibraries")) ?? [] }
    func isPinned(_ id: String) -> Bool { ids.contains(id) }
    func toggle(_ id: String) {
        withAnimation(.smooth(duration: 0.3)) { if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) } }
    }
    func move(from: IndexSet, to: Int) { ids.move(fromOffsets: from, toOffset: to) }
}

/// Every library at a glance, also those you've taken out of the sidebar, and those not switched on yet.
struct AllLibrariesPage: View {
    /// The iPad's Library tab: under its own title, the pinned ones first, and after them what else there is.
    var isTab = false
    private var store: LibraryStore { .shared }
    @Environment(\.found) private var find

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                #if os(iOS)
                if isTab { TabTitle(text: L("Library"), passed: passed).padding(.bottom, -8) } else { PageHeading(L("All Libraries")) }
                #else
                PageHeading(L("All Libraries"))
                #endif
                let servers = store.serversInOrder.filter { !libraries(of: $0).isEmpty }
                ForEach(servers) { server in
                    VStack(alignment: .leading, spacing: 14) {
                        // Several servers: each under its name with what's on it and nothing else, whether they're combined elsewhere or not.
                        if servers.count > 1 { ServerHeading(server: server) }
                        tiles(on: server)
                    }
                    .padding(.bottom, 8)
                }
                #if os(iOS)
                if isTab { LibraryPlaces() }
                #endif
            }
            .pagePadding()
        }
        #if os(iOS)
        .modifier(IsTab(on: isTab, passed: passed))
        #endif
        .task(id: store.sources.map(\.id)) {
            await store.loadAllCollections()
            for source in store.sources where source.library.kind == .movies && store.collections[source.id] == nil { await store.loadCollections(source) }
        }
    }

    #if os(iOS)
    @State private var passed = TitlePassed()
    private struct IsTab: ViewModifier {
        let on: Bool, passed: TitlePassed
        func body(content: Content) -> some View { if on { content.tabTitle(L("Library"), passed: passed) } else { content } }
    }
    #endif

    /// All of a server's libraries in its own order, on or not: switched on, one stays where it is.
    private func libraries(of server: MediaServer) -> [Library] {
        let listed = store.libraries[server.id] ?? []
        // Without a connection the server can't be asked, but those that are on are known.
        return listed + store.sources.filter { source in source.server == server.id && !listed.contains { $0.id == source.library.id } }.map(\.library)
    }

    /// One server's libraries, then their collections.
    private func tiles(on server: MediaServer) -> some View {
        let mine = libraries(of: server).map { library in Tile(source: .init(server: server.id, library: library), isOn: store.isOn(library, on: server)) }
        var all = mine + mine.filter { $0.isOn && $0.source.library.kind == .movies && !store.collections(of: $0.source, alone: true).isEmpty }.map { Tile(source: $0.source, collections: true) }
        if isTab {
            let pins = LibraryPins.shared.ids
            all = pins.compactMap { id in all.first { $0.id == id } } + all.filter { !pins.contains($0.id) }
        }
        let each = ForEach(all) { tile in
            if tile.isOn { LibraryTile(source: tile.source, collections: tile.collections) } else { OffTile(library: tile.source.library) { store.set(tile.source.library, on: server, to: true) } }
        }
        return Group {
            // One below the other on a phone, and only a few: a lazy grid left a gap there for the collections, which come a moment later.
            if Platform.isPhone { VStack(spacing: 18) { each } } else { LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 18)], spacing: 18) { each } }
        }
    }
    private struct Tile: Identifiable {
        let source: LibraryStore.Source
        var isOn = true, collections = false
        var id: String { (collections ? "collections " : "library ") + source.id }
    }
}

#if os(iOS)
/// What else the Library tab leads to on an iPad, beside each other.
private struct LibraryPlaces: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 222, maximum: 420), spacing: 14)], spacing: 14) {
            if !LibraryStore.shared.isAlone { place(L("Discover"), "sparkles.tv", .discover) }
            if Watchlist.shared.isAvailable { place(L("Watchlist"), "bookmark", .watchlist) }
            place(L("Downloads"), "arrow.down.circle", .downloads)
            if Extras.shared.mine { place(L("Your Ratings"), "star", .rated) }
            place(L("History"), "clock.arrow.circlepath", .history)
        }
    }
    private func place(_ title: String, _ symbol: String, _ route: Route) -> some View {
        Button { Haptics.tap(); Navigator.shared.open(route) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary).frame(width: 26)
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if route == .downloads { DownloadBadge() }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).frame(height: 58)
            .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(FeltButton())
    }
}
#endif

/// A library that isn't switched on: the same size as the others, but quiet.
private struct OffTile: View {
    let library: Library
    let on: () -> Void
    private func switchOn() { withAnimation(.smooth(duration: 0.3)) { on() } }
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35))
            .aspectRatio(Platform.isPhone ? 3 : 2.2, contentMode: .fit)
            #if os(macOS)
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
            #endif
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label { Text(library.title).lineLimit(1) } icon: { Image(systemName: library.kind == .shows ? "tv" : "film").font(.system(size: 14, weight: .semibold)) }
                            .font(.system(size: 18, weight: .bold)).foregroundStyle(.secondary)
                        Text("Not Switched On").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button("Switch On") { switchOn() }.buttonStyle(QuietButton(small: true)).fixedSize()
                }
                .padding(14)
            }
            .contentShape(.rect(cornerRadius: 14))
            #if os(iOS)
            .contentShape(.contextMenuPreview, .rect(cornerRadius: 14, style: .continuous))
            #endif
            .contextMenu {
                Button("Switch On", systemImage: "eye") { switchOn() }
                Section { Button("Servers & Libraries…", systemImage: "gearshape") { SettingsPart.library.open() } }
            }
    }
}

/// A server's name over its libraries, and what kind of server it is.
struct ServerHeading: View {
    let server: MediaServer
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(server.name).font(.system(size: 19, weight: .bold)).lineLimit(1)
            Text(verbatim: server.kind == .plex ? "Plex" : "Jellyfin").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// Posters from the library in tilted rows, like a wall in a cinema's foyer. Pointing at it lets the rows drift apart.
private struct PosterWall: View {
    let posters: [String]
    let drift: Bool

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let posterHeight = height * 0.68, posterWidth = posterHeight * 2 / 3, gap = posterHeight * 0.07
            let perRow = Int(geo.size.width * 1.35 / (posterWidth + gap)) + 2
            VStack(spacing: gap) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0..<perRow, id: \.self) { column in
                            Artwork(path: posters[(row * perRow + column + row * 5) % posters.count], pixels: 240, shape: .rounded(posterWidth * 0.06), aspect: 2 / 3)
                                .frame(width: posterWidth, height: posterHeight)
                        }
                    }
                    .offset(x: (row.isMultiple(of: 2) ? 0 : -(posterWidth + gap) / 2) + (drift ? (row.isMultiple(of: 2) ? -1 : 1) * posterWidth * 0.3 : 0))
                }
            }
            .rotationEffect(.degrees(-9))
            .position(x: geo.size.width / 2, y: height / 2)
            .animation(.easeInOut(duration: 1.4), value: drift)
        }
        .background(Color(white: 0.1))
        .clipped()
        .accessibilityHidden(true)
    }
}

/// A library as a wide band of its posters, for a list: the name and how much it holds at the left, over the wall.
struct LibraryBanner: View {
    let source: LibraryStore.Source
    var collections = false
    var title: String
    /// Its server, where several are mixed and no heading says it.
    var origin: String?
    /// While they're sorted there's a handle in the arrow's place.
    var sorts = false
    private var store: LibraryStore { .shared }

    var body: some View {
        let items = collections ? store.collections[source.id] ?? [] : store.items(source) ?? []
        let day = Int(Date().timeIntervalSince1970 / 86400)
        let posters = LibraryTile.posters(items, day: day)
        let withArt = items.filter { $0.art != nil }
        let face = withArt.isEmpty ? nil : withArt[(day + source.id.count) % withArt.count]
        ZStack(alignment: .leading) {
            if posters.count >= 3 {
                PosterWall(posters: posters, drift: false)
            } else {
                Artwork(path: face?.backdropImage, pixels: 800, shape: .rounded(0), symbol: collections ? "rectangle.stack" : source.library.kind == .shows ? "tv" : "film", aspect: 16 / 9)
                    .aspectRatio(contentMode: .fill)
            }
            LinearGradient(gradient: .eased(.black, [(0, 0.85), (0.5, 0.5), (1, 0.1)]), startPoint: .leading, endPoint: .trailing).padding(-3)
            // The posters are at their brightest where the handle is.
            LinearGradient(gradient: .eased(.black, [(0, 0), (1, 0.8)]), startPoint: UnitPoint(x: 0.68, y: 0.5), endPoint: UnitPoint(x: 0.94, y: 0.5)).padding(-3).opacity(sorts ? 1 : 0)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label { Text(title).lineLimit(1).minimumScaleFactor(0.8) } icon: { Image(systemName: LibraryTile.symbol(source, collections: collections)).font(.system(size: 14, weight: .semibold)) }
                        .font(.system(size: 18, weight: .bold))
                    Group {
                        Text(LibraryTile.count(items.count, source: source, collections: collections))
                        if let origin { Text(origin) }
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                Spacer(minLength: 8)
                ZStack {
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .opacity(sorts ? 0 : 1).offset(x: sorts ? 6 : 0).frame(maxWidth: .infinity, alignment: .trailing)
                    Image(systemName: "line.3.horizontal").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                        .opacity(sorts ? 1 : 0).offset(x: sorts ? 0 : -6).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(width: 28)
            }
            .foregroundStyle(.white)
            .padding(.leading, 16).padding(.trailing, 18)
        }
        .frame(height: origin == nil ? 68 : 82)
        .compositingGroup()
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect(cornerRadius: 14))
    }
}

/// A library as a wall of its posters (or a wide picture, when it has few), with its name and how much it holds.
private struct LibraryTile: View {
    let source: LibraryStore.Source
    var collections = false
    @State private var hovering = false
    @State private var pressed = false
    private var store: LibraryStore { .shared }

    var body: some View {
        let items = collections ? store.collections(of: source, alone: true) : store.items(source, alone: true) ?? []
        // The same picture every day, a new one tomorrow.
        let day = Int(Date().timeIntervalSince1970 / 86400)
        let withArt = items.filter { $0.art != nil }
        let face = withArt.isEmpty ? nil : withArt[(day + source.id.count) % withArt.count]
        let posters = Self.posters(items, day: day)
        Button(action: open) {
            ZStack(alignment: .bottomLeading) {
                if posters.count >= 3 {
                    PosterWall(posters: posters, drift: hovering)
                } else {
                    // Laid over the band, so the picture can't make it taller.
                    Color.clear.overlay {
                        Artwork(path: face?.backdropImage, pixels: 800, shape: .rounded(0), symbol: source.library.kind == .shows ? "tv" : "film", aspect: 16 / 9)
                            .aspectRatio(16 / 9, contentMode: .fill)
                            .scaleEffect(hovering ? 1.03 : 1)
                    }
                }
                // Dark enough that the name reads over bright posters, deepest in the corner where it stands.
                LinearGradient(gradient: .eased(.black, [(0, 0.05), (0.3, 0.18), (0.62, 0.62), (1, 0.9)]), startPoint: .top, endPoint: .bottom).padding(-3)
                LinearGradient(gradient: .eased(.black, [(0, 0.45), (0.7, 0)]), startPoint: .bottomLeading, endPoint: .topTrailing).padding(-3)
                VStack(alignment: .leading, spacing: 2) {
                    Label { Text(collections ? L("\(source.library.title) Collections") : source.library.title).lineLimit(1) } icon: { Image(systemName: Self.symbol(source, collections: collections)).font(.system(size: 14, weight: .semibold)) }
                        .font(.system(size: 18, weight: .bold))
                    Text(collections || store.hasList(source) ? count(items.count) : "…").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(14)
            }
            // Low bands, not big pictures: a phone shows several at once.
            .aspectRatio(Platform.isPhone ? 3 : 2.2, contentMode: .fit)
            // One picture first: see the cards at the top of Home.
            .compositingGroup()
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(FeltButton())
        .pageHover { inside in withAnimation(.smooth(duration: 0.4)) { hovering = inside } }
        #if os(macOS)
        .contextMenu {
            // One that's combined with another has no place of its own there.
            if store.host(of: source).id == source.id {
                if SidebarLayout.shared.isShown(id) { Button("Remove from Sidebar", systemImage: "minus.circle") { SidebarLayout.shared.show(id, false) } }
                else { Button("Add to Sidebar", systemImage: "plus.circle") { SidebarLayout.shared.show(id, true) } }
            }
            Section {
                // It stays where it is, and can be switched on again there.
                if !collections { Button("Switch Off", systemImage: "eye.slash", action: switchOff) }
                Button("Servers & Libraries…", systemImage: "gearshape") { SettingsPart.library.open() }
            }
        }
        #else
        .overlay(alignment: .topTrailing) {
            if LibraryPins.shared.isPinned(id) {
                Image(systemName: "pin.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26).background(.black.opacity(0.45), in: .circle).padding(10)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                    .accessibilityLabel("Pinned")
            }
        }
        .opacity(pressed ? 0.75 : 1).animation(.easeOut(duration: 0.15), value: pressed)
        .overlay {
            SteadyMenu(pressed: $pressed) {
                var all: [SteadyMenu.Entry] = []
                if store.host(of: source).id == source.id {
                    let pinned = LibraryPins.shared.isPinned(id)
                    all.append(.init(title: pinned ? L("Unpin") : Platform.isPhone ? L("Pin to Library Tab") : L("Pin to the Top"), symbol: pinned ? "pin.slash" : "pin") { LibraryPins.shared.toggle(id) })
                }
                if !collections { all.append(.init(title: L("Switch Off"), symbol: "eye.slash", section: 1, run: switchOff)) }
                all.append(.init(title: L("Servers & Libraries…"), symbol: "gearshape", section: 1) { SettingsPart.library.open() })
                return all
            } press: { open() }
        }
        #endif
    }

    private var id: String { (collections ? "collections " : "library ") + source.id }
    private func open() { Haptics.tap(); Navigator.shared.open(collections ? .collections(store.alone(source)) : .library(store.alone(source))) }
    private func switchOff() {
        guard let server = store.server(source.server) else { return }
        Task {
            // The menu closes over the tile first.
            try? await Task.sleep(for: .milliseconds(Platform.isTouch ? 420 : 120))
            withAnimation(.smooth(duration: 0.3)) { store.set(source.library, on: server, to: false) }
        }
    }

    static func symbol(_ source: LibraryStore.Source, collections: Bool) -> String { collections ? "rectangle.stack" : source.library.kind == .shows ? "tv" : "film" }

    /// Up to two dozen posters from all through the library, a different set each day.
    static func posters(_ items: [Item], day: Int) -> [String] {
        let all = items.compactMap(\.posterImage)
        guard all.count > 24 else { return all }
        let step = Double(all.count) / 24, start = day % all.count
        return (0..<24).map { all[(start + Int(Double($0) * step)) % all.count] }
    }

    private func count(_ n: Int) -> String { Self.count(n, source: source, collections: collections) }
    static func count(_ n: Int, source: LibraryStore.Source, collections: Bool) -> String {
        if collections { return L(n, "\(n) collection", "\(n) collections") }
        return source.library.kind == .shows ? L(n, "\(n) show", "\(n) shows") : L(n, "\(n) film", "\(n) films")
    }
}
