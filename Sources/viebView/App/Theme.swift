import SwiftUI

enum Look: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String { switch self { case .system: L("Same as System"); case .dark: L("Dark"); case .light: L("Light") } }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

/// Neutral by default: colour comes from the covers. The others are there for people who want one.
enum Accent: String, CaseIterable, Identifiable {
    case neutral, red, orange, yellow, green, blue, purple, pink
    var id: String { rawValue }
    var title: String {
        switch self {
        case .neutral: L("Neutral"); case .red: L("Red"); case .orange: L("Orange"); case .yellow: L("Yellow")
        case .green: L("Green"); case .blue: L("Blue"); case .purple: L("Purple"); case .pink: L("Pink")
        }
    }
    var color: Color {
        switch self {
        case .neutral: .primary
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        }
    }
}

enum Route: Hashable {
    case home
    /// Every library, also those not in the sidebar.
    case libraries
    /// A library that's switched on, by its source id.
    case library(String)
    case collections(String)
    case item(Item)
    case collection(Item)
    case person(Person, server: String?)
    /// Everyone in a film or episode, cast and crew on their own tabs.
    case people(title: String, cast: [Person], crew: [Person], server: String?)
    /// Every trailer and extra of a film or show.
    case extras(of: Item, items: [Item])
    /// Posters from a shelf, on a page of their own.
    case covers(title: String, items: [Item], sort: SortOrder)
    /// What you mean to watch, from Plex's watchlist or Jellyfin's "Watchlist" playlist.
    case watchlist
    /// Everything you gave stars.
    case rated
    /// What you haven't seen, picked by what you watch.
    case discover
    /// What you watched, and when.
    case history
    /// A season from it: everything watched of it then.
    case watched(WatchedSubject)
    /// What's on this device, or on its way here.
    case downloads
    /// Seerr: what you asked for and what there is to ask for.
    case requests
    /// One title in Seerr.
    case request(SeerrTitle)

    init?(_ item: Item) {
        switch item.kind {
        case .movie, .show, .video: self = .item(item)
        case .season, .episode:
            // The show's page, open at that season.
            self = .item(item)
        case .collection, .playlist: self = .collection(item)
        case .other: return nil
        }
    }
}

/// Where you are in the window.
@MainActor @Observable
final class Navigator {
    static let shared = Navigator()
    var section: Route? = .home { didSet { if section != oldValue { path = []; search = "" } } }
    #if os(macOS)
    var path: [Route] = [] { didSet { if path != oldValue { CoverFlight.shared.pathChanged(path.count) } } }
    var finder: Finder?
    #else
    /// Tabs on iPhone; on iPad also the sidebar's own rows: each library, its collections, and Requests.
    enum Place: Hashable { case home, library, search, requests, watchlist, discover, rated, downloads, history, source(String), collections(String) }
    var place = Place.home
    /// Counts up when the search field should get the keyboard.
    var searchCalls = 0
    var showsSettings = false
    /// Typing in the search field, or results showing: the gear at the top steps aside.
    var isSearching = false
    /// Tapping the tab you're on goes back to its first page, and from there into the search field.
    func tap(_ new: Place) {
        guard new == place else { place = new; return }
        if !path.isEmpty { path = [] } else if new == .search { searchCalls += 1 }
    }
    var paths: [Place: [Route]] = [:]
    /// The cover each open page came from.
    @ObservationIgnored var zooms: [Route: UUID] = [:]
    var path: [Route] { get { paths[place] ?? [] } set { paths[place] = newValue } }
    /// The window has become narrow, and what's in the iPad's sidebar has no tab of its own there: the page moves into the Library tab,
    /// with all that's open on it.
    func fold() {
        let page: Route
        switch place {
        case .home, .library, .search, .requests: return
        case .watchlist: page = .watchlist
        case .discover: page = .discover
        case .rated: page = .rated
        case .downloads: page = .downloads
        case .history: page = .history
        case .source(let id): page = .library(id)
        case .collections(let id): page = .collections(id)
        }
        let open = path
        paths[place] = nil
        paths[.library] = [page] + open
        place = .library
    }
    #endif
    /// The page the path starts from.
    var sectionRoute: Route? {
        #if os(macOS)
        section
        #else
        nil
        #endif
    }
    /// Typing shows the results, whatever was open before.
    var search = "" {
        didSet {
            guard search != oldValue, !search.isEmpty else { return }
            path = []
        }
    }
    /// Posters as a list instead of a grid.
    var asList = UserDefaults.standard.bool(forKey: "asList") { didSet { UserDefaults.standard.set(asList, forKey: "asList") } }
    var columns = NavigationSplitViewVisibility.all
    /// Questions about things that can't be taken back.
    var prompt: Prompt?
    /// The Jellyfin sign-in sheet.
    var addsJellyfin = false
    /// Whose films and shows are being asked for, on a sheet.
    var requesting: Someone?
    struct Someone: Identifiable { let person: Person, server: String?; var id: String { (server ?? "") + person.id + person.name } }
    /// Test runs only: the card for this item acts as if it had been pressed.
    var pressed: String?
    /// And the arrow to the episode before or after this one.
    var stepped: Int?

    enum Prompt: Identifiable {
        case ask(Question)
        var id: String {
            switch self {
            case .ask(let q): "ask" + q.title
            }
        }
    }

    /// When the last page opened.
    @ObservationIgnored private var opened = ContinuousClock.now - .seconds(10)
    /// How long the second press of a double-click or a double tap may take.
    private static var second: Duration {
        #if os(macOS)
        .seconds(min(NSEvent.doubleClickInterval, 0.6))
        #else
        .milliseconds(500)
        #endif
    }
    func open(_ route: Route) {
        guard path.last != route else { return }
        // A cover pressed twice in a row: the second press fell on whatever the page that had just opened has in that place, often someone
        // in the cast, and opened that on top.
        let now = ContinuousClock.now
        guard path.isEmpty || now - opened > Self.second || AppInfo.isDriven && !AppInfo.isDemo else { return }
        opened = now
        path.append(route)
    }
    #if os(macOS)
    /// From the sidebar. What's open on top of the section you're already in closes, all at once.
    func choose(_ new: Route?) {
        if !search.isEmpty { search = "" }
        guard section == new else { section = new; return }
        // One page deep, its cover flies back to where it came from.
        if path.count == 1 { back() } else if !path.isEmpty { path = [] }
    }
    #endif
    /// Your ratings were switched off: their page is gone, wherever it's open.
    func closeRated() {
        #if os(macOS)
        if section == .rated { section = .home }
        if path.contains(.rated) { path.removeAll { $0 == .rated } }
        #else
        for (place, path) in paths where path.contains(.rated) { paths[place] = path.filter { $0 != .rated } }
        if place == .rated { place = .home }
        #endif
    }
    /// Someone else is watching now: every page from its beginning.
    func startOver() {
        search = ""
        #if os(macOS)
        path = []
        if case .library = section { section = .home } else if case .collections = section { section = .home }
        #else
        paths = [:]
        if case .source = place { place = .home } else if case .collections = place { place = .home }
        #endif
    }
    func back() {
        guard !path.isEmpty else { return }
        #if os(macOS)
        CoverFlight.shared.back(to: path.count - 1)
        #endif
        path.removeLast()
    }
    func open(_ item: Item) {
        // A trailer has no page: what it belongs to does.
        let item = ExtraVideos.parent(of: item) ?? item
        if let route = Route(item) { open(route) }
    }
    /// For names without a page of their own.
    func find(_ name: String) {
        #if os(iOS)
        place = .search
        #endif
        search = name
    }
    /// The show an episode or season belongs to.
    func openShow(of item: Item) {
        guard let id = item.showID else { return }
        var show = item
        show.kind = .show; show.ratingKey = id; show.title = item.showName; show.thumb = item.showThumb ?? item.thumb; show.isPartial = true
        show.media = []
        open(.item(show))
    }

    /// The season an episode is in.
    func openSeason(of item: Item) {
        guard item.kind == .episode, let id = item.parentRatingKey else { return }
        var season = item
        season.kind = .season; season.ratingKey = id; season.index = item.parentIndex
        season.title = item.parentTitle ?? item.parentIndex.map(Item.season) ?? L("Season")
        season.parentTitle = item.showName; season.parentRatingKey = item.showID
        season.thumb = item.showThumb ?? item.thumb; season.isPartial = true
        season.media = []; season.viewOffset = nil
        open(.item(season))
    }

    /// How panels come and go.
    static let panelMotion = Animation.spring(response: 0.55, dampingFraction: 0.86)
}
