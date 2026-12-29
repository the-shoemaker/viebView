import AuthenticationServices
import AVKit
import SwiftUI

@main
struct ViebViewApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    init() { Screens.lookBack(); CoverZoom.install() }

    var body: some Scene {
        WindowGroup { RootView() }
            .commands { PadCommands() }
            .onChange(of: phase) {
                if phase == .active { Screens.look(); LibraryStore.shared.lookForNews(); LiveNews.shared.woke(); SettingsSync.shared.look(); ConversionTime.shared.cameBack() }
                if phase == .background { ConversionTime.shared.leftFront(); SettingsSync.shared.leaving() }
            }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// A phone turns sideways for a film and stays that way until the player closes. An iPad goes any way.
    nonisolated(unsafe) static var orientations = UIInterfaceOrientationMask.allButUpsideDown

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Sound like a film: on with the silent switch, through AirPlay, and in Picture in Picture.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        ConversionTime.register()
        // Woken for downloads that arrived, no window may ever open.
        Downloads.shared.start()
        return true
    }

    /// Everything the system was fetching has arrived.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Transfers.identifier else { completionHandler(); return }
        Transfers.woken = completionHandler
        Downloads.shared.start()
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : Self.orientations
    }

    func applicationWillTerminate(_ application: UIApplication) {
        MainActor.assumeIsolated { PlayerModel.shared.close(); Downloads.shared.leave() }
    }
}

/// A tap anywhere outside a text field puts the keyboard away, and still does what it was meant for.
@MainActor
private final class KeyboardCloser: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardCloser()
    private weak var window: UIWindow?

    func watch() {
        guard window == nil, let found = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(close))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        found.addGestureRecognizer(tap)
        window = found
    }
    @objc private func close() { window?.endEditing(true) }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let at = view { if at is UITextField || at is UITextView || at is UISearchBar { return false }; view = at.superview }
        return true
    }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

struct RootView: View {
    @AppStorage("look") private var look = Look.system
    @AppStorage("accent") private var accent = Accent.neutral
    private var store: LibraryStore { .shared }
    private var player: PlayerModel { .shared }
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var across
    @State private var size = CGSize.zero

    private func measure() {
        let was = Room.shared.isSmall
        Room.shared.update(size, compact: across == .compact)
        if Room.shared.isSmall != was { Upright.shared.unfolded() }
    }

    var body: some View {
        // Before the pages are built with it.
        let _ = (textSize, TextScale.update())
        Group {
            // Someone else is watching: everything anew, in one soft change.
            if store.isOpen { Tabs().id(People.shared.current).transition(.opacity.animation(.easeInOut(duration: 0.35))) } else { WelcomeView().transition(.opacity) }
        }
        .tint(accent.color)
        .onGeometryChange(for: CGSize.self) { $0.frame(in: .global).size } action: { size = $0; measure() }
        .onChange(of: across) { measure() }
        .animation(.smooth(duration: 0.45), value: store.isOpen)
        .preferredColorScheme(store.isOpen ? look.scheme : .dark)
        .modifier(Prompts(active: !player.isFull))
        .modifier(PlaysThemes())
        .appScreens(Screens.shared)
        .onChange(of: store.isOpen, initial: true) { if store.isOpen { Screens.look() } }
        .onAppear { store.start(); Screens.start(); KeyboardCloser.shared.watch() }
    }
}

private struct Tabs: View {
    @Bindable private var nav = Navigator.shared
    /// What you've put where in the iPad's sidebar and bar.
    @AppStorage("tabs") private var tabs = TabViewCustomization()
    @State private var covers = false
    @AppStorage("requestsTab") private var requestsTab = true
    @AppStorage("accent") private var accent = Accent.neutral
    @Environment(\.colorScheme) private var scheme
    private var player: PlayerModel { .shared }

    /// The sidebar writes in white on this: the neutral accent is white too when it's dark, and the row you're on was only a white patch.
    /// Only there: in the bar at the top the name itself has this colour.
    private var tint: Color { Room.shared.hasSidebar && !Platform.isPhone && accent == .neutral && scheme == .dark ? Color(white: 0.45) : accent.color }

    /// The iPad's own rows: each page with the gear, as it has no other place there.
    private func page(_ place: Navigator.Place, _ route: Route) -> some View { Stack(place: place) { PageView(route: route).toolbar { SettingsButton() } } }

    var body: some View {
        let store = LibraryStore.shared
        // A narrow window on an iPad has the iPhone's tabs.
        let wide = !Platform.isPhone, barred = wide && !Platform.isHandset
        TabView(selection: Binding(get: { nav.place }, set: { nav.tap($0) })) {
            Tab("Home", systemImage: "house", value: Navigator.Place.home) { Stack(place: .home) { HomePage().toolbar { if barred { NewsButton(); SettingsButton() } } } }
            Tab("Library", systemImage: "film.stack", value: Navigator.Place.library) { Stack(place: .library) { LibraryTab().toolbar { if barred { SettingsButton() } } } }
            if Seerr.shared.isLinked, requestsTab {
                Tab("Requests", systemImage: "tray.and.arrow.down", value: Navigator.Place.requests) { Stack(place: .requests) { RequestsPage().toolbar { if barred { SettingsButton() } } } }
            }
            Tab(value: Navigator.Place.search, role: .search) { Stack(place: .search) { SearchTab() } }
            // The rest is for the iPad's sidebar, as on the Mac. On an iPhone, a folding one open too, it's all in the Library tab: here it
            // would crowd the bar.
            if barred {
                Tab("Discover", systemImage: "sparkles.tv", value: Navigator.Place.discover) { page(.discover, .discover) }
                    .customizationID("discover").defaultVisibility(.hidden, for: .tabBar)
                if Watchlist.shared.isAvailable {
                    Tab("Watchlist", systemImage: "bookmark", value: Navigator.Place.watchlist) { page(.watchlist, .watchlist) }
                        .customizationID("watchlist").defaultVisibility(.hidden, for: .tabBar)
                }
                if Extras.shared.mine {
                    Tab("Your Ratings", systemImage: "star", value: Navigator.Place.rated) { page(.rated, .rated) }
                        .customizationID("rated").defaultVisibility(.hidden, for: .tabBar)
                }
                Tab("Downloads", systemImage: "arrow.down.circle", value: Navigator.Place.downloads) { page(.downloads, .downloads) }
                    .customizationID("downloads").defaultVisibility(.hidden, for: .tabBar)
                Tab("History", systemImage: "clock.arrow.circlepath", value: Navigator.Place.history) { page(.history, .history) }
                    .customizationID("history").defaultVisibility(.hidden, for: .tabBar)
                TabSection("Libraries") {
                    ForEach(store.shown) { source in
                        Tab(LibraryTab.name(source), systemImage: source.library.kind == .shows ? "tv" : "film", value: Navigator.Place.source(source.id)) { page(.source(source.id), .library(source.id)) }
                            .customizationID("library " + source.id)
                    }
                }
                .customizationID("libraries").defaultVisibility(.hidden, for: .tabBar)
                let withCollections = store.movieSources.filter { store.collections[$0.id]?.isEmpty != true && !store.usesDownloads($0.server) }
                if !withCollections.isEmpty {
                    TabSection("Collections") {
                        ForEach(withCollections) { source in
                            Tab(withCollections.count > 1 ? "\(LibraryTab.name(source)) Collections" : "Collections", systemImage: "rectangle.stack", value: Navigator.Place.collections(source.id)) { page(.collections(source.id), .collections(source.id)) }
                                .customizationID("collections " + source.id)
                        }
                    }
                    .customizationID("collections").defaultVisibility(.hidden, for: .tabBar)
                }
            }
        }
        // Without it the visibility asked for above isn't kept to.
        .tabViewCustomization($tabs)
        // A sidebar on iPad (and in a wide window beside another app), the tab bar on iPhone and in narrow split views.
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(tint)
        .onChange(of: wide) { if !wide { nav.fold() } }
        .task(id: store.movieSources.map(\.id)) { await store.loadAllCollections() }
        .overlay(alignment: .bottom) { Notice().padding(.bottom, 96) }
        // Without the system's slide: with the fade and the phone turning at once, the player hung half way down the screen, the page above it.
        .fullScreenCover(isPresented: Binding(get: { covers }, set: { if !$0, !player.isMini { player.close() } })) { PlayerScreen() }
        .onChange(of: player.isFull, initial: true) { _, full in
            var still = Transaction(); still.disablesAnimations = true
            if full { withTransaction(still) { covers = true } } else {
                // It fades by itself first.
                Task {
                    try? await Task.sleep(for: .seconds(PlayerScreen.fade + 0.03))
                    if !player.isFull { withTransaction(still) { covers = false } }
                }
            }
        }
        .overlay { if player.isOpen, player.isMini { MiniPlayer().transition(MiniPlayer.change) } }
        .animation(.smooth(duration: 0.38), value: player.isMini)
        .onChange(of: nav.place) { Haptics.pick() }
        .onChange(of: nav.path.count) { old, new in if new > old { Haptics.opened() } }
        // As in viebOmatics: on an iPhone one gear (and on Home the bell with it) above every tab, staying put when you switch.
        .overlay(alignment: .topTrailing) { if !barred { TopButtons() } }
        .sheet(isPresented: $nav.showsSettings) { SettingsSheet() }
        // From here: asked for inside the Home tab's own page, the sheet didn't come up at all.
        // In a modifier of its own, so opening it doesn't build every tab again.
        .modifier(HomeEditorPresenter())
    }
}

private struct Stack<Root: View>: View {
    let place: Navigator.Place
    @ViewBuilder let root: Root
    private var nav: Navigator { .shared }
    @Namespace private var space
    @AppStorage("accent") private var accent = Accent.neutral
    @Environment(\.tabBarPlacement) private var bar

    var body: some View {
        NavigationStack(path: Binding(get: { nav.paths[place] ?? [] }, set: { nav.paths[place] = $0 })) {
            root.navigationDestination(for: Route.self) { PageView(route: $0).toolbarTitleDisplayMode(.inline).modifier(ZoomIn(route: $0)) }
        }
        .environment(\.zoomSpace, space)
        .tint(accent.color)
        .onChange(of: bar, initial: true) { if nav.place == place { Room.shared.hasSidebar = bar == .sidebar } }
        // Pages fade away slowly behind the tabs. Their glass would show every hard edge.
        .scrollEdgeEffectStyle(.soft, for: .all)
        // On the iPhone the shade under the tab bar is drawn here, always the same. The system's own follows whichever
        // scroll view it takes to be the page's, and with shelves inside a page it came and went from screen to screen.
        .scrollEdgeEffectHidden(Platform.isPhone, for: .bottom)
        .overlay(alignment: .bottom) { if Platform.isPhone { BarShade() } }
    }
}

/// The page dimming and blurring away towards the tab bar.
private struct BarShade: View {
    var body: some View {
        let fade = LinearGradient(gradient: .eased(.black, [(0, 0), (0.45, 0.6), (1, 1)]), startPoint: .top, endPoint: .bottom)
        ZStack {
            Rectangle().fill(.ultraThinMaterial).mask(fade)
            LinearGradient(gradient: .eased(Color(uiColor: .systemBackground), [(0, 0), (0.5, 0.45), (1, 0.8)]), startPoint: .top, endPoint: .bottom)
        }
        .frame(height: 110)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }
}

/// The bell at the top of Home: what arrived of what you asked for, with a dot for what's new.
private struct NewsBell: View {
    @State private var open = false
    var body: some View {
        let unseen = RequestNews.shared.unseen
        Button { open = true } label: {
            Image(systemName: unseen > 0 ? "bell.badge" : "bell")
                .symbolRenderingMode(unseen > 0 ? .palette : .monochrome)
                .foregroundStyle(unseen > 0 ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary), .primary)
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(unseen > 0 ? L("Requests: \(unseen) new") : L("Requests"))
        .sheet(isPresented: $open) { NewsSheet() }
    }
}

/// On iPad, in the bar.
private struct NewsButton: ToolbarContent {
    var body: some ToolbarContent {
        if Seerr.shared.isLinked { ToolbarItem(placement: .topBarTrailing) { NewsBell() } }
    }
}

/// The bell and the gear, in one piece of glass where the bar's own buttons would be, as in viebOmatics. On a page further in, that
/// page's buttons take the place, and while you search the field has it to itself.
private struct TopButtons: View {
    private var nav: Navigator { .shared }
    /// A folded iPhone Duo has its clock at the side and nothing above: the buttons would touch the edge.
    @State private var atEdge = false

    var body: some View {
        let shows = nav.path.isEmpty && !(nav.place == .search && nav.isSearching)
        let asks = Seerr.shared.isLinked, bell = nav.place == .home && asks
        HStack(spacing: 8) {
            // Its own piece of glass, beside the bell and gear.
            OutageBadge()
            // One pill, always the same: only its left end moves, to let the bell in or out. Pieces of glass of their own that melted
            // together came apart on the way from tab to tab, and the pill wobbled over to the other side.
            HStack(spacing: 0) {
                if asks {
                    NewsBell().font(.system(size: 19)).frame(width: 46, height: 44).contentShape(Rectangle())
                        .padding(.leading, 4)
                        .opacity(bell ? 1 : 0).blur(radius: bell ? 0 : 4)
                        .frame(width: bell ? 50 : 0, alignment: .trailing)
                        .allowsHitTesting(bell).accessibilityHidden(!bell)
                }
                if People.shared.isShared { WatcherButton() }
                Button { Navigator.shared.showsSettings = true } label: { Image(systemName: "gearshape").font(.system(size: 19)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Settings")
            }
            .buttonStyle(FeltButton()).foregroundStyle(Color.primary)
            .clipShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(.trailing, 16)
        // All of it by one clock, whatever else moves on the way to the other tab.
        .geometryGroup()
        .animation(.smooth(duration: 0.3), value: bell)
        // Faded rather than taken away: glass that leaves can stay behind half seen.
        .opacity(shows ? 1 : 0)
        .allowsHitTesting(shows)
        .accessibilityHidden(!shows)
        .animation(.smooth(duration: 0.22), value: shows)
        .padding(.top, atEdge ? 12 : 0)
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).minY < 8 } action: { atEdge = $0 }
    }
}

private struct NewsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("requestsTab") private var requestsTab = true
    private var news: RequestNews { .shared }

    var body: some View {
        NavigationStack {
            List {
                if news.entries.isEmpty {
                    Text("When something you asked for arrives in your library, it shows here.").foregroundStyle(.secondary).listRowBackground(Color.clear)
                }
                ForEach(news.entries) { entry in
                    Button { go { if let title = entry.seerrTitle { Navigator.shared.open(.request(title)) } } } label: {
                        HStack(spacing: 12) {
                            Artwork(path: SeerrTitle.image(entry.poster, wide: false), pixels: 160, shape: .rounded(6), symbol: entry.kind == "tv" ? "tv" : "film").frame(width: 40, height: 60)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                                Text((entry.status == SeerrStatus.available.rawValue ? L("In your library") : L("Partly in your library")) + " · " + entry.at.formatted(.relative(presentation: .named)))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if entry.at > seenBefore { Circle().fill(.red).frame(width: 8, height: 8).accessibilityLabel("New") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FeltButton())
                }
                Section {
                    Button { go { if requestsTab { Navigator.shared.place = .requests } else { Navigator.shared.open(.requests) } } } label: {
                        Label("All Requests", systemImage: "tray.and.arrow.down")
                    }
                }
            }
            .navigationTitle("Requests")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done", systemImage: "checkmark") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { seenBefore = news.seenUntil; news.markSeen() }
    }
    @State private var seenBefore = Date.distantFuture

    /// Closes the sheet, then goes there.
    private func go(_ action: @escaping @MainActor () -> Void) {
        dismiss()
        Task { try? await Task.sleep(for: .milliseconds(400)); action() }
    }
}

private struct SettingsButton: ToolbarContent {
    var body: some ToolbarContent {
        if LibraryStore.shared.outage != .none { ToolbarItem(placement: .topBarTrailing) { OutageBadge() }.sharedBackgroundVisibility(.hidden) }
        if People.shared.isShared { ToolbarItem(placement: .topBarTrailing) { WatcherButton() } }
        ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { Haptics.tap(); Navigator.shared.showsSettings = true } }
    }
}

// MARK: - Pages

/// A band to press or hold.
private struct LibraryRow<Band: View>: View {
    @ViewBuilder let band: Band
    let entries: @MainActor () -> [SteadyMenu.Entry]
    let press: () -> Void
    @State private var pressed = false
    var body: some View {
        band.opacity(pressed ? 0.75 : 1).animation(.easeOut(duration: 0.15), value: pressed)
            .overlay { SteadyMenu(pressed: $pressed, entries: entries) { Haptics.tap(); press() } }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { press() }
    }
}

/// Every library that's on, and their collections.
private struct LibraryTab: View {
    @State private var passed = TitlePassed()
    /// Pinned libraries are sorted by their handles only: up and down, never floating about under the finger.
    @State private var sorting = false
    /// The sorting rows are up: a moment before the handles slide out, and until they've slid back in. The plain rows and these
    /// faded over each other, every banner twice for a moment.
    @State private var sorter = false
    private var store: LibraryStore { .shared }
    private var pins: LibraryPins { .shared }

    @MainActor static func name(_ source: LibraryStore.Source) -> String {
        let store = LibraryStore.shared
        guard Set(store.shown.map(\.server)).count > 1, source.server != store.mainServer, let server = store.server(source.server) else { return source.library.title }
        return "\(source.library.title) · \(server.name)"
    }
    private func name(_ source: LibraryStore.Source) -> String { Self.name(source) }

    private struct Entry: Identifiable { let id: String, title: String, symbol: String, route: Route, source: LibraryStore.Source, collections: Bool }

    /// Every library, then the collections of those that have any.
    private var entries: [Entry] {
        let withCollections = store.movieSources.filter { store.collections[$0.id]?.isEmpty != true && !store.usesDownloads($0.server) }
        // Where they come from stands in the heading over them, or beside how many there are.
        func name(_ source: LibraryStore.Source) -> String { source.library.title }
        return store.shown.map { Entry(id: "library " + $0.id, title: name($0), symbol: $0.library.kind == .shows ? "tv" : "film", route: .library($0.id), source: $0, collections: false) }
            + withCollections.map { Entry(id: "collections " + $0.id, title: withCollections.count > 1 ? L("\(name($0)) Collections") : L("Collections"), symbol: "rectangle.stack", route: .collections($0.id), source: $0, collections: true) }
    }

    private func origin(_ entry: Entry) -> String? { store.origins(of: entry.source, headed: false) }

    private func row(_ entry: Entry, grouped: Bool = false) -> some View {
        let pinned = pins.isPinned(entry.id)
        // A band of the library's posters, as on the Mac, but one under the other.
        // No pin on it: what's pinned stands in its own part at the top.
        return LibraryRow {
            LibraryBanner(source: entry.source, collections: entry.collections, title: entry.title, origin: grouped ? (entry.collections ? nil : store.origins(of: entry.source, headed: true)) : origin(entry))
        } entries: {
            [.init(title: pinned ? L("Unpin") : L("Pin to the Top"), symbol: pinned ? "pin.slash" : "pin") { pins.toggle(entry.id) }]
        } press: { Navigator.shared.open(entry.route) }
            .listRowInsets(EdgeInsets(top: 4, leading: pageMargin, bottom: 4, trailing: pageMargin))
            .listRowSeparator(.hidden)
            .swipeActions(edge: .trailing) {
                Button(pinned ? L("Unpin") : L("Pin"), systemImage: pinned ? "pin.slash" : "pin") { pins.toggle(entry.id) }.tint(.orange)
            }
    }

    var body: some View {
        if Platform.isPhone { list } else { AllLibrariesPage(isTab: true) }
    }

    private var list: some View {
        let all = entries
        let pinned = pins.ids.compactMap { id in all.first { $0.id == id } }
        return List {
            TabTitle(text: L("Library"), passed: passed).listRowInsets(EdgeInsets(top: 4, leading: pageMargin, bottom: 8, trailing: pageMargin)).listRowSeparator(.hidden).listRowBackground(Color.clear)
            if pinned.isEmpty {
                // Nothing pinned yet: everything, as it comes.
                Section {
                    if store.isSpread {
                        ForEach(store.serversInOrder.filter { server in all.contains { $0.source.server == server.id } }) { server in
                            ServerHeading(server: server)
                                .listRowInsets(EdgeInsets(top: 14, leading: pageMargin, bottom: 6, trailing: pageMargin)).listRowSeparator(.hidden)
                            ForEach(all.filter { $0.source.server == server.id }) { row($0, grouped: true) }
                        }
                    } else {
                        ForEach(all) { row($0) }
                    }
                } footer: {
                    Text("Swipe a library to the left to pin it: pinned ones come first here, and can be sorted.").font(.footnote).foregroundStyle(.secondary).padding(.top, 6)
                }
                .listRowBackground(Color.clear)
                if !LibraryStore.shared.isAlone {
                    Section {
                        NavigationLink(value: Route.discover) {
                            Label { Text("Discover").font(.system(size: 19)) } icon: { Image(systemName: "sparkles.tv").foregroundStyle(.secondary) }.padding(.vertical, 5)
                        }
                    }.listRowBackground(Color.clear)
                }
                if Watchlist.shared.isAvailable {
                    Section { NavigationLink(value: Route.watchlist) {
                        Label { Text("Watchlist").font(.system(size: 19)) } icon: { Image(systemName: "bookmark").foregroundStyle(.secondary) }.padding(.vertical, 5)
                    } }.listRowBackground(Color.clear)
                }
                Section {
                    NavigationLink(value: Route.downloads) {
                        HStack {
                            Label { Text("Downloads").font(.system(size: 19)) } icon: { Image(systemName: "arrow.down.circle").foregroundStyle(.secondary) }.padding(.vertical, 5)
                            Spacer(minLength: 8)
                            DownloadBadge()
                        }
                    }
                    if Extras.shared.mine {
                        NavigationLink(value: Route.rated) {
                            Label { Text("Your Ratings").font(.system(size: 19)) } icon: { Image(systemName: "star").foregroundStyle(.secondary) }.padding(.vertical, 5)
                        }
                    }
                    NavigationLink(value: Route.history) {
                        Label { Text("History").font(.system(size: 19)) } icon: { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary) }.padding(.vertical, 5)
                    }
                }.listRowBackground(Color.clear)
            } else {
                Section {
                    if sorter {
                        // Sorted by the handles, the banners moving only up and down: the list's own way of sorting let a lifted row float
                        // about in every direction. The handle takes the arrow's place on the banner, so nothing has to make room for it.
                        ReorderList(entries: pinned, rowHeight: 76, move: { from, to in pins.move(from: IndexSet(integer: from), to: to > from ? to + 1 : to) }, row: { entry in
                            LibraryBanner(source: entry.source, collections: entry.collections, title: entry.title, origin: origin(entry), sorts: sorting).padding(.vertical, 4)
                        }, editing: sorting, onRow: true)
                        .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                        .listRowSeparator(.hidden)
                    } else {
                        ForEach(pinned) { row($0) }
                            .deleteDisabled(true)
                    }
                }
                .listRowBackground(Color.clear)
                Section {
                    if !LibraryStore.shared.isAlone {
                        NavigationLink(value: Route.discover) {
                            Label { Text("Discover").font(.system(size: 19)) } icon: { Image(systemName: "sparkles.tv").foregroundStyle(.secondary) }.padding(.vertical, 5)
                        }
                    }
                    if Watchlist.shared.isAvailable {
                        NavigationLink(value: Route.watchlist) {
                        Label { Text("Watchlist").font(.system(size: 19)) } icon: { Image(systemName: "bookmark").foregroundStyle(.secondary) }.padding(.vertical, 5)
                    }
                    }
                    NavigationLink(value: Route.downloads) {
                        HStack {
                            Label { Text("Downloads").font(.system(size: 19)) } icon: { Image(systemName: "arrow.down.circle").foregroundStyle(.secondary) }.padding(.vertical, 5)
                            Spacer(minLength: 8)
                            DownloadBadge()
                        }
                    }
                    if Extras.shared.mine {
                        NavigationLink(value: Route.rated) {
                            Label { Text("Your Ratings").font(.system(size: 19)) } icon: { Image(systemName: "star").foregroundStyle(.secondary) }.padding(.vertical, 5)
                        }
                    }
                    NavigationLink(value: Route.history) {
                        Label { Text("History").font(.system(size: 19)) } icon: { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary) }.padding(.vertical, 5)
                    }
                    NavigationLink(value: Route.libraries) {
                        Label { Text("All Libraries").font(.system(size: 19)) } icon: { Image(systemName: "square.grid.2x2").foregroundStyle(.secondary) }.padding(.vertical, 5)
                    }
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .refreshable { store.reload(); try? await Task.sleep(for: .seconds(1)) }
        .task(id: store.movieSources.map(\.id)) { await store.loadAllCollections() }
        .tabTitle(L("Library"), passed: passed)
        .toolbar {
            if pinned.count > 1 || sorting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(sorting ? L("Done") : L("Sort"), systemImage: sorting ? "checkmark" : "arrow.up.arrow.down") { Haptics.pick(); sort(!sorting) }
                        .accessibilityHint(sorting ? "" : "Sort pinned libraries")
                }
            }
        }
    }
}

extension LibraryTab {
    /// The same rows stay: the sorting ones take the plain ones' place unseen, then the arrows on the banners turn into handles.
    /// Done, the other way round.
    fileprivate func sort(_ on: Bool) {
        var still = Transaction(); still.disablesAnimations = true
        if on {
            withTransaction(still) { sorter = true }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                withAnimation(.smooth(duration: 0.32)) { sorting = true }
            }
        } else {
            withAnimation(.smooth(duration: 0.32)) { sorting = false }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(360))
                if !sorting { withTransaction(still) { sorter = false } }
            }
        }
    }
}

/// Results while you type.
private struct SearchTab: View {
    @Bindable private var nav = Navigator.shared
    @FocusState private var typing: Bool

    var body: some View {
        let query = nav.search.trimmingCharacters(in: .whitespaces)
        Group {
            if !query.isEmpty { SearchPage(text: query) }
            else if Seerr.shared.isLinked { RequestsPage(embedded: true) }
            else {
                ContentUnavailableView("Films, shows, people", systemImage: "magnifyingglass", description: Text("Search everything on your servers."))
            }
        }
        .navigationTitle("Search").toolbarTitleDisplayMode(.large)
        // Always there, not only after pulling the page down.
        .searchable(text: $nav.search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Films, shows, people")
        .searchFocused($typing)
        .onChange(of: nav.searchCalls) { typing = true }
        // The gear steps aside while you type.
        .onChange(of: typing || !query.isEmpty, initial: true) { _, now in nav.isSearching = now }
    }
}

private struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsView { action in dismiss(); after(action) }
            .appScreens(Screens.shared)
            // Next time from the start again.
            .onDisappear { if !Navigator.shared.showsSettings { SettingsPart.nav.path = []; SettingsPart.nav.text = "" } }
    }

    /// One sheet has to be gone before the next can come.
    private func after(_ action: @escaping @MainActor () -> Void) { Task { try? await Task.sleep(for: .milliseconds(500)); action() } }
}

// MARK: - Player

/// The film, full screen. A phone turns sideways for it.
private struct PlayerScreen: View {
    private var player: PlayerModel { .shared }

    var body: some View {
        PlayerView()
            .background { EscapeKey().frame(width: 1, height: 1).accessibilityHidden(true) }
            .opacity(shown ? 1 : 0)
            .presentationBackground(.clear)
            .onAppear {
                Upright.shared.enter()
                withAnimation(.easeOut(duration: 0.3)) { shown = true }
            }
            .onChange(of: player.isFull) { _, full in
                withAnimation(.easeOut(duration: Self.fade)) { shown = full }
                if full { Upright.shared.enter() } else { Upright.shared.leave() }
            }
            .onDisappear { Upright.shared.leave() }
    }
    @State private var shown = false
    static let fade = 0.26
}

// MARK: - Test runs

#if DEV
/// Opens pages of the demo library for screenshots: VIEBVIEW_SHOW="library:1 item:101 play:101@30 …".
enum DevTools {
    /// An address without the token in it, for printing.
    nonisolated static func redacted(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: #"(X-Plex-Token|api_key)=[^&]+"#, with: "$1=…", options: .regularExpression)
    }

    @MainActor static func showDemo() {
        guard AppInfo.isDemo, let steps = AppInfo.environment["VIEBVIEW_SHOW"] else { return }
        // Line by line: whoever drives it waits for them.
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { await run(steps.split(separator: " ").map(String.init)) }
    }

    @MainActor private static func run(_ steps: [String]) async {
        let nav = Navigator.shared, store = LibraryStore.shared, player = PlayerModel.shared
        for _ in 0..<100 where store.sources.contains(where: { store.lists[$0.id] == nil }) || store.sources.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        for step in steps {
            let parts = step.components(separatedBy: ":")
            let arg = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "home": nav.place = .home
            case "tab": nav.path = []; nav.place = arg == "library" ? .library : arg == "search" ? .search : .home
            case "library":
                nav.place = .library
                if let source = store.sources.first(where: { $0.library.id == arg }) ?? store.sources.first { nav.open(.library(source.id)) }
            case "collections": nav.place = .library; if let source = store.movieSources.first { nav.open(.collections(source.id)) }
            case "item":
                if let item = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.ratingKey == arg }) { nav.open(.item(item)) }
                else if let found = try? await store.anyClient?.item(arg) { nav.open(.item(found)) }
            // screen:welcome|ask|askagain|look — look reads the file given with -messages.
            case "screen":
                switch arg {
                case "welcome": Screens.welcomeAgain()
                case "ask": Screens.askForNotices(.downloads)
                case "askagain": Screens.askForNotices(.downloads, switched: true)
                default: Screens.look()
                }
                try? await Task.sleep(for: .seconds(1)); print("SCREEN", Screens.shared.screen?.id ?? "none")
            case "press": nav.pressed = arg
            case "savefilter": if let f = Data(base64Encoded: parts.count > 2 ? parts[2] : "").flatMap({ LibraryFilter(rawValue: String(decoding: $0, as: UTF8.self)) }) { SavedFilters.shared.keep(f, as: arg.replacingOccurrences(of: "_", with: " ")) } else { SavedFilters.shared.all.forEach(SavedFilters.shared.remove) }
            case "watchpage": nav.open(.watchlist)
            case "filterpanel": nav.pressed = "Filter"
            case "filter": UserDefaults.standard.set(parts.count > 2 ? Data(base64Encoded: parts[2]).flatMap { String(data: $0, encoding: .utf8) } : nil, forKey: arg)
            case "turn": nav.stepped = Int(arg) ?? 1
            case "history": nav.open(.history)
            case "rated": nav.open(.rated)
            case "watched":
                let of = (WatchHistory.shared.entries ?? []).filter { $0.item.kind == .episode }
                if let g = WatchedGroup.make(of, bySeason: true, oldestFirst: false).dropFirst(Int(arg) ?? 0).first { nav.open(.watched(WatchedSubject(item: g.latest.item, period: "This Month", from: g.entries.last!.at, to: g.latest.at))) }
            case "begin": if let found = try? await store.anyClient?.item(arg) { Begin.play(found) }
            case "shuffle": if let found = try? await store.anyClient?.item(arg) { Shuffle.begin(found) }
            case "pretendscene": player.pretendHiddenScene()
            // Which way round: sideways, upright, or as it likes.
            case "way":
                AppDelegate.orientations = arg == "side" ? .landscape : arg == "up" ? .portrait : .allButUpsideDown
                for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: AppDelegate.orientations))
                    scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
                }
            case "rest": PlayerModel.shared.showRestForTesting(.slept)
            case "setting":
                let value = parts.count > 2 ? parts[2] : ""
                UserDefaults.standard.set(value == "YES" ? true : value == "NO" ? false : Int(value) ?? Double(value) ?? value as Any, forKey: arg)
            case "restart": if let found = try? await store.anyClient?.item(arg) { Begin.restart(found, whole: parts.count > 2) }
            case "askperson": nav.requesting = .init(person: Person(id: arg, name: parts.dropFirst(2).joined(separator: ":").replacingOccurrences(of: "_", with: " ")), server: store.sources.first?.server)
            case "person": nav.open(.person(Person(id: arg, name: parts.dropFirst(2).joined(separator: ":").replacingOccurrences(of: "_", with: " ")), server: store.sources.first?.server))
            // What the system says when headphones go away, or a call comes and goes.
            case "unplug": NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
            case "plug": NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
            case "call": NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
            case "callends": NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue, AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
            case "resume": PlayerModel.shared.resume()
            case "pstate": let p = PlayerModel.shared; print("PSTATE \(arg) t \(String(format: "%.2f", p.time)) engine \(String(format: "%.2f", p.engine.currentTime)) playing \(p.isPlaying) starting \(p.isStarting) clock \(String(format: "%.2f", CMTimebaseGetTime(p.engine.display.sampleBufferRenderer.timebase).seconds)) of \(p.duration)")
            case "show": if let found = try? await store.anyClient?.item(arg) { nav.openShow(of: found) }
            case "play":
                let bits = arg.split(separator: "@")
                if !bits.isEmpty, let found = try? await store.anyClient?.item(String(bits[0])) { player.play(found, from: bits.count > 1 ? Double(bits[1]) : nil) }
            case "search": nav.place = .search; nav.search = arg.replacingOccurrences(of: "_", with: " ")
            case "settings":
                if let part = SettingsPart(rawValue: arg) { part.open() } else { nav.showsSettings = true }
            case "find": SettingsPart.nav.text = arg.replacingOccurrences(of: "_", with: " ")
            case "pick": let hits = SettingsPart.nav.hits, n = Int(arg) ?? 0; if hits.indices.contains(n) { SettingsPart.nav.open(hits[n].entry) }
            case "landed": print("LANDED", SettingsPart.nav.aim.map { SettingsPart.nav.sees($0.spot) ? $0.spot : "-" } ?? "-")
            case "scroll":
                // scroll:<points>: the page that's on top, that far down.
                var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
                while let next = top?.presentedViewController { top = next }
                func list(_ v: UIView) -> [UIScrollView] { v.isHidden || v.alpha == 0 ? [] : (v as? UIScrollView).map { [$0] } ?? v.subviews.flatMap(list) }
                if let view = top?.view, let window = view.window, let page = list(view).last(where: { $0.contentSize.height > $0.bounds.height && $0.convert($0.bounds, to: window).intersects(window.bounds.insetBy(dx: 40, dy: 40)) }) { page.setContentOffset(CGPoint(x: 0, y: (Double(arg) ?? 0) - page.adjustedContentInset.top), animated: false) }
            case "back": nav.back()
            case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
            // shot:/tmp/a — asks whoever drives it for a picture: puts down /tmp/a.want and goes on once that's gone.
            case "shot":
                let want = arg + ".want"
                FileManager.default.createFile(atPath: want, contents: nil)
                for _ in 0..<300 where FileManager.default.fileExists(atPath: want) { try? await Task.sleep(for: .milliseconds(100)) }
            // place:discover|watchlist|requests|1: what the iPad's sidebar has.
            case "place": nav.place = arg == "downloads" ? .downloads : arg == "history" ? .history : arg == "rated" ? .rated : arg == "discover" ? .discover : arg == "watchlist" ? .watchlist : arg == "requests" ? .requests : store.sources.first { $0.library.id == arg }.map { .source($0.id) } ?? .home
            case "net":
                if let base = store.anyClient?.baseURL, let url = URL(string: base + "/dev/net?kbps=\(arg)" + (parts.count > 2 ? "&chaos=\(parts[2])" : "")) { _ = try? await URLSession.shared.data(from: url) }
            case "stats": player.showsStats = arg != "off"
            case "airplay":
                // Who gets a tap on the AirPlay button.
                let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                func find(_ v: UIView) -> AVRoutePickerView? { (v as? AVRoutePickerView) ?? v.subviews.lazy.compactMap(find).first }
                if let window, let picker = find(window) {
                    let middle = picker.convert(CGPoint(x: picker.bounds.midX, y: picker.bounds.midY), to: window)
                    let hit = window.hitTest(middle, with: nil)
                    print("AIRPLAY at \(middle) size \(picker.bounds.size) tap goes to the picker \(hit?.isDescendant(of: picker) ?? false) \(hit.map { String(describing: type(of: $0)) } ?? "-")")
                } else { print("AIRPLAY no picker") }
            case "chrome": PlayerChrome.shared.poke()
            case "tracks": PlayerChrome.shared.panel = .tracks
            case "quality": PlayerChrome.shared.panel = .quality
            case "hide": PlayerChrome.shared.toggle()
            case "tap": PlayerChrome.shared.tap(side: Int(arg) ?? 0)
            case "fill": withAnimation(.smooth(duration: 0.42)) { PlayerChrome.shared.fills = arg != "off" }
            case "panel": PlayerChrome.shared.panelStart = parts.count > 2 ? parts[2] : nil; PlayerChrome.shared.panel = arg == "settings" ? .settings : arg == "tracks" ? .tracks : nil
            case "swipe": Upright.shared.swiped()
            case "leave": player.wentAway()
            case "mini": withAnimation(.smooth(duration: 0.4)) { player.isMini = arg != "off" }
            case "drawer": PlayerChrome.shared.drawer = arg == "episodes" ? .episodes : arg == "chapters" ? .chapters : nil
            case "insights": PlayerChrome.shared.insights = arg != "off"
            case "scrub":
                // As on the Mac: scrub:<where 0-1, on pressing>:<lift pt>:<sideways pt>, in 30 moves, and it stays held.
                let c = PlayerChrome.shared, w = c.barWidth
                if c.scrub == nil { c.scrub = ScrubDrag(x: CGFloat(Double(arg) ?? 0.5) * w, width: w) }
                guard var drag = c.scrub else { break }
                let from = CGPoint(x: drag.lastX, y: -drag.lift), to = CGPoint(x: from.x + CGFloat(parts.count > 3 ? Double(parts[3]) ?? 0 : 0), y: -CGFloat(parts.count > 2 ? Double(parts[2]) ?? 0 : 0))
                for i in 1...30 {
                    let t = CGFloat(i) / 30
                    drag.move(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t, width: w)
                    if drag.settle(at: CGFloat(player.time / max(player.duration, 1)), width: w, near: 7) { print("SCRUB", drag.isHome ? "home" : "left home") }
                    c.scrub = drag
                    try? await Task.sleep(for: .milliseconds(16))
                }
                print("SCRUB band \(drag.band) lift \(drag.lift) finger \(drag.lastX) of \(w)")
            case "fine":
                guard let drag = PlayerChrome.shared.scrub else { break }
                let at = Double(drag.at) * player.duration
                print(String(format: "FINE wants %.3f has %.3f band %d", at, player.fine.nearest(at)?.at ?? -1, drag.band))
            case "scrubend": PlayerChrome.shared.scrub = nil
            case "counton": player.countdownPaused = arg == "off"
            case "upnext": player.previewUpNext(counting: arg == "count")
            case "credits": player.dismissUpNext()
            case "editor": HomeLayout.shared.isEditing = arg != "off"
            case "requests": nav.place = Seerr.shared.isLinked ? .requests : .search
            case "seerr":
                if parts.count > 2, let kind = SeerrTitle.Kind(rawValue: arg), let id = Int(parts[2]) { nav.open(.request(SeerrTitle(kind: kind, tmdb: id, title: "", status: .none))) }
            case "seerrask":
                if parts.count > 2, let kind = SeerrTitle.Kind(rawValue: arg), let id = Int(parts[2]) {
                    try? await Seerr.shared.request(SeerrTitle(kind: kind, tmdb: id, title: "", status: .none), seasons: parts.count > 3 ? parts[3].split(separator: ",").compactMap { Int($0) } : nil)
                }
            case "seek": player.jump(to: Double(arg) ?? 0)
            case "pause": player.pause()
            case "resume": player.resume()
            case "close": player.close()
            case "subs": if let found = player.subtitleTracks.first(where: { Languages.same($0.language, arg) }) { player.select(subtitle: found) } else if arg == "off" { player.select(subtitle: nil) }
            case "audio": if let found = player.audioTracks.first(where: { Languages.same($0.language, arg) }) { player.select(audio: found) }
            case "light": UserDefaults.standard.set("light", forKey: "look")
            case "dark": UserDefaults.standard.set("dark", forKey: "look")
            default: if await !DownloadSteps.run(parts) { print("unknown step", step) }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
}
#endif
