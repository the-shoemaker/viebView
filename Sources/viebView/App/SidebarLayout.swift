#if os(macOS)
import SwiftUI

/// What the sidebar shows and in which order.
@MainActor @Observable
final class SidebarLayout {
    static let shared = SidebarLayout()

    struct Entry: Identifiable, Equatable {
        let id: String, title: String, symbol: String, route: Route
    }
    /// The app's own places first, then your libraries on their own, so they're quick to find; collections last.
    enum Part: String, CaseIterable, Identifiable { case library = "Library", libraries = "Libraries", collections = "Collections"
        var id: String { rawValue }
    var title: String { switch self { case .library: L("Browse"); case .libraries: L("Libraries"); case .collections: L("Collections") } }
    }

    /// Ids in your own order. What isn't in it yet comes last, the way it would stand anyway.
    private var order = UserDefaults.standard.stringArray(forKey: Whose.key("sidebarOrder")) ?? [] { didSet { UserDefaults.standard.set(order, forKey: Whose.key("sidebarOrder")) } }
    private var hidden = Set(UserDefaults.standard.stringArray(forKey: Whose.key("sidebarHidden")) ?? []) { didSet { UserDefaults.standard.set(Array(hidden), forKey: Whose.key("sidebarHidden")) } }
    private var closed = Set(UserDefaults.standard.stringArray(forKey: "sidebarClosed") ?? []) { didSet { UserDefaults.standard.set(Array(closed), forKey: "sidebarClosed") } }

    func reread() {
        order = UserDefaults.standard.stringArray(forKey: Whose.key("sidebarOrder")) ?? []
        hidden = Set(UserDefaults.standard.stringArray(forKey: Whose.key("sidebarHidden")) ?? [])
    }

    func all(_ part: Part) -> [Entry] {
        let store = LibraryStore.shared
        let several = Set(store.shown.map(\.server)).count > 1
        func name(_ source: LibraryStore.Source) -> String {
            guard several, source.server != store.mainServer, let server = store.server(source.server) else { return source.library.title }
            return "\(source.library.title) – \(server.name)"
        }
        // Libraries without collections get no entry.
        let having = store.movieSources.filter { store.collections[$0.id]?.isEmpty != true && !store.usesDownloads($0.server) }
        let natural: [Entry] = switch part {
        case .library: [Entry(id: "home", title: L("Home"), symbol: "house", route: .home), Entry(id: "libraries", title: L("All Libraries"), symbol: "square.grid.2x2", route: .libraries)]
            + [Entry(id: "discover", title: L("Discover"), symbol: "sparkles.tv", route: .discover)]
            + (Watchlist.shared.isAvailable ? [Entry(id: "watchlist", title: L("Watchlist"), symbol: "bookmark", route: .watchlist)] : [])
            + (Extras.shared.mine ? [Entry(id: "rated", title: L("Your Ratings"), symbol: "star", route: .rated)] : [])
            + [Entry(id: "downloads", title: L("Downloads"), symbol: "arrow.down.circle", route: .downloads)]
            + [Entry(id: "history", title: L("History"), symbol: "clock.arrow.circlepath", route: .history)]
            + (Seerr.shared.isLinked ? [Entry(id: "requests", title: L("Requests"), symbol: "tray.and.arrow.down", route: .requests)] : [])
        case .libraries: store.shown.map { Entry(id: "library " + $0.id, title: name($0), symbol: $0.library.kind == .shows ? "tv" : "film", route: .library($0.id)) }
        case .collections: having.map { Entry(id: "collections " + $0.id, title: having.count > 1 ? L("\(name($0)) Collections") : L("Collections"), symbol: "rectangle.stack", route: .collections($0.id)) }
        }
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return natural.enumerated().sorted { (place[$0.element.id] ?? .max, $0.offset) < (place[$1.element.id] ?? .max, $1.offset) }.map(\.element)
    }
    func shown(_ part: Part) -> [Entry] {
        let alone = LibraryStore.shared.isAlone
        return all(part).filter { !hidden.contains($0.id) && !(alone && ($0.id == "discover" || $0.id == "requests")) }
    }

    func isShown(_ id: String) -> Bool { !hidden.contains(id) }
    func show(_ id: String, _ on: Bool) { withAnimation(.smooth(duration: 0.25)) { if on { hidden.remove(id) } else { hidden.insert(id) } } }
    func isOpen(_ part: Part) -> Bool { !closed.contains(part.id) }
    func toggle(_ part: Part) { withAnimation(.smooth(duration: 0.25)) { if closed.remove(part.id) == nil { closed.insert(part.id) } } }
    var isStandard: Bool { order.isEmpty && hidden.isEmpty }
    func reset() { withAnimation(.smooth(duration: 0.25)) { order = []; hidden = [] } }

    /// Places among the rows you see; hidden ones keep theirs.
    func move(_ id: String, to target: Int, in part: Part) {
        var ids = all(part).map(\.id)
        let seen = shown(part).map(\.id).filter { $0 != id }
        ids.removeAll { $0 == id }
        let at = seen.indices.contains(target) ? ids.firstIndex(of: seen[target]) ?? ids.count : seen.last.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        ids.insert(id, at: at)
        let mine = Set(ids)
        order = order.filter { !mine.contains($0) } + ids
    }
}
#endif
