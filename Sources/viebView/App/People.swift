import SwiftUI

/// Whose things are in use right now. Everything that belongs to one person (sign-ins, libraries, Home, the watchlist, languages) is kept
/// under names of their own. The first one has the plain names: that's everything from before there were several.
enum Whose {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = AppInfo.isDemo ? "" : UserDefaults.standard.string(forKey: "person") ?? ""
    static var id: String {
        get { lock.withLock { current } }
        set {
            lock.withLock { current = newValue }
            if !AppInfo.isDemo { UserDefaults.standard.set(newValue, forKey: "person") }
        }
    }
    /// The demo shares its settings with the real app: what belongs to a person must never mix with that.
    static func key(_ name: String, of person: String? = nil) -> String {
        let id = person ?? id
        return (AppInfo.isDemo ? demo : "") + name + (id.isEmpty ? "" : "-" + id)
    }
    /// Development: -demoDevice 2 keeps settings of its own, as if it were another device.
    private static let demo = "demo" + (UserDefaults.standard.string(forKey: "demoDevice") ?? "") + "."
    /// What a new person starts with from the one before, and what goes with them.
    /// Small choices of a person.
    static func choice(_ name: String) -> String? { UserDefaults.standard.string(forKey: key(name)) }
    static func keep(_ name: String, _ value: String?) { UserDefaults.standard.set(value, forKey: key(name)) }
    static let settings = ["homeShelves", "sidebarOrder", "sidebarHidden", "pinnedLibraries", "languages"]
    static let everything = settings + ["sources", "plexUsers", "watchlist", "continueRemoved", "rewatching", "justStarted", "shuffles", "bigPicture.pins", "showTracks", "joinNoted", "defaultServer", "combines", "playsFrom", "keepsInStep", "syncs", "syncStamps", "syncSeen"]
    static let secrets = ["plex", "plexMain", "plexServers", "plexMore", "jellyfin"]
}

/// Someone who watches here, with their own sign-ins: what they've seen, where they are, their Home and their watchlist.
struct Watcher: Codable, Hashable, Identifiable, Sendable {
    /// Empty for the first.
    var id: String
    var name: String
    var picture: URL?
    /// Their number in the Plex Home, if they're in one.
    var homeUser: String?
    /// Plex asks for it every time someone switches to them; so does the app.
    var needsPin = false
    var kind: MediaServer.Kind?
}

/// Everyone who watches here, and who does right now.
@MainActor @Observable final class People {
    static let shared = People()

    private(set) var all: [Watcher] { didSet { if all.map(\.id) != oldValue.map(\.id) { SettingsSync.shared.accountsChanged() }; if !AppInfo.isDemo, all != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: "people") } } }
    private(set) var current: String

    private init() {
        let kept = AppInfo.isDemo ? nil : UserDefaults.standard.data(forKey: "people").flatMap { try? JSONDecoder().decode([Watcher].self, from: $0) }
        let list = kept?.isEmpty == false ? kept! : [Watcher(id: "", name: "")]
        all = list
        current = list.contains { $0.id == Whose.id } ? Whose.id : list[0].id
        if current != Whose.id { Whose.id = current }
    }

    var me: Watcher { all.first { $0.id == current } ?? all[0] }
    func isMe(_ person: Watcher) -> Bool { person.id == current }

    /// The others in the Plex Home who haven't watched here yet: they can be switched to all the same.
    var fromHome: [PlexUser] { LibraryStore.shared.plexUsers.filter { user in !all.contains { $0.homeUser == user.id } } }
    /// There's someone to switch to.
    var isShared: Bool { all.count > 1 || !fromHome.isEmpty }

    /// A new one, with the look of the pages the one before has.
    func add(_ person: Watcher) {
        if !AppInfo.isDemo { for name in Whose.settings { UserDefaults.standard.set(UserDefaults.standard.object(forKey: Whose.key(name)), forKey: Whose.key(name, of: person.id)) } }
        withAnimation(.smooth(duration: 0.3)) { all.append(person) }
    }
    func change(_ id: String, _ edit: (inout Watcher) -> Void) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        var new = all[i]
        edit(&new)
        if new != all[i] { all[i] = new }
    }
    /// Only the note of it; the library store has let go of it before.
    func forget(_ id: String) {
        withAnimation(.smooth(duration: 0.3)) { all.removeAll { $0.id == id } }
        guard !AppInfo.isDemo else { return }
        for name in Whose.everything { UserDefaults.standard.removeObject(forKey: Whose.key(name, of: id)) }
        for name in Whose.secrets { Keychain.write(nil, Whose.key(name, of: id)) }
        if !id.isEmpty { try? FileManager.default.removeItem(at: AnswerCache.folder(of: id)) }
    }
    /// From the library store, which has everything of theirs ready.
    func became(_ id: String) { current = id }

    /// Changed on another device.
    func settingsArrived() {
        HomeLayout.shared.reread(); LibraryPins.shared.reread(); ContinueWatching.shared.reread(); Rewatch.shared.reread(); KeptShuffles.shared.reread(); Extras.shared.reread()
        #if os(macOS)
        SidebarLayout.shared.reread(); Shortcuts.shared.reread()
        #endif
        JustStarted.shared.reread(); SavedFilters.shared.reread()
        LibraryStore.shared.rereadMerging()
        LibraryStore.shared.goingMoved()
    }

    /// What's kept per person, read again.
    func reread() {
        ContinueWatching.shared.reread()
        Rewatch.shared.reread()
        JustStarted.shared.reread()
        KeptShuffles.shared.reread()
        Watchlist.shared.reread()
        SavedFilters.shared.reread()
        HomeLayout.shared.reread()
        #if os(macOS)
        SidebarLayout.shared.reread()
        #endif
        LibraryPins.shared.reread()
        HeroPins.shared.reread()
        LastSeen.shared.clear()
        SettingsSync.shared.reread()
        HomePage.forget()
        HistoryPage.forget()
    }
}

/// Another Plex account whose films and shows are shown together with yours.
struct PlexLogin: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var token: String
    var servers: [MediaServer]
}
