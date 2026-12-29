import CryptoKit
import SwiftUI

/// The same settings on every device, kept by your own media server and nobody else. Jellyfin has a place for apps to do that;
/// Plex doesn't, so there it's the description of a playlist only you can see.
/// Each setting by itself, with when it was changed: the latest change counts, wherever it was made.
@MainActor @Observable final class SettingsSync {
    static let shared = SettingsSync()

    enum State: Equatable { case off, working, done(Date), failed(String) }
    private(set) var state = State.off
    /// One switch for this device, for everyone who watches here: each one's settings are kept with their own account.
    var isOn = UserDefaults.standard.string(forKey: Whose.key("syncs", of: "")) == "yes" {
        didSet {
            guard isOn != oldValue else { return }
            UserDefaults.standard.set(isOn ? "yes" : nil, forKey: Whose.key("syncs", of: ""))
            state = .off
            if isOn { now(); keepLooking() } else { task?.cancel() }
        }
    }

    /// A person's own, and what belongs to the app as a whole. The latter, and the accounts, go along with the first person: that's viebView's own account.
    /// Not among them: whatever fits a device rather than you. Light or dark, the size of posters and subtitles, ambient light, loudness, sound and picture, qualities, downloads,
    /// notifications, haptics and layouts of windows.
    private static let personal = ["homeShelves", "sidebarOrder", "sidebarHidden", "pinnedLibraries", "languages", "continueRemoved", "rewatching", "justStarted", "showTracks", "defaultServer", "combines", "playsFrom", "keepsInStep", "savedFilters"]
    private static let common = ["accent", "introSkip", "recapSkip", "creditsSkip", "findsSkips", "autoplayNext", "upNextSeconds", "upNextAtCredits", "askStillWatching", "stillWatchingAfter", "skipBack", "skipAhead", "returnSeconds", "backAfterBreak",
                                 "internetTrailers", "hidesWhenPaused", "continueLimit", "keepsRewatch", "themeMusic", "continueDays", "downloadMarks", "showsRatings", "showsMyRatings", "showsYear", "showsWatchedMarks", "hidesSpoilers", "showsFormats", "subtitleDelays", "shortcuts", "shortcutsOff"]
    /// The demo shares the app's settings with the real one: there only what has names of its own.
    private var names: [(name: String, key: String)] { Self.personal.map { ($0, Whose.key($0)) } + (Whose.id.isEmpty && !AppInfo.isDemo ? Self.common.map { ($0, $0) } : []) }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var lastLook = Date.distantPast
    private let defaults = UserDefaults.standard

    func reread() { task?.cancel(); state = .off; lastLook = .distantPast }
    /// Someone or something was added, or let go.
    func accountsChanged() { if isOn, !applying { owes = true; now(after: 2) } }

    /// The app is in front, or was just opened.
    func look() {
        guard isOn else { return }
        keepLooking()
        if Date().timeIntervalSince(lastLook) > 3 { now() }
    }
    /// With two devices in your hands, a change on one shows on the other within seconds. Quicker still for a while after something changed.
    private func keepLooking() {
        guard looking == nil else { return }
        looking = Task {
            while !Task.isCancelled, isOn {
                let busy = Date() < busyUntil, inFront = Platform.isInFront || AppInfo.isDriven, pause = !inFront ? 30.0 : busy ? 4 : Connection.shared.isMobile ? 15 : 8
                try? await Task.sleep(for: .seconds(1))
                guard Date().timeIntervalSince(lastLook) > pause, Platform.isInFront || !Platform.isTouch else { continue }
                now()
            }
            looking = nil
        }
    }
    /// Until there was no room for them.
    @ObservationIgnored private var sharesShuffles = true
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var busyUntil = Date.distantPast
    /// Something changed here that the server doesn't know yet.
    @ObservationIgnored private var owes = false
    /// The app goes to the back: what was just changed goes along before it's put to sleep.
    func leaving() {
        guard isOn, owes || pendingCompare != nil else { return }
        #if os(iOS)
        let app = UIApplication.shared
        var ticket = UIBackgroundTaskIdentifier.invalid
        ticket = app.beginBackgroundTask { app.endBackgroundTask(ticket) }
        now()
        let last = task
        Task { await last?.value; app.endBackgroundTask(ticket) }
        #else
        now()
        #endif
    }
    func shufflesChanged() { changedHere() }
    /// Something happens on another device: no need to wait for the next look.
    func lookNow() { if isOn { busyUntil = max(busyUntil, Date().addingTimeInterval(30)); now() } }
    /// Soon after something was changed here; several changes in a row go together.
    private func changedHere() {
        guard isOn, !applying else { return }
        owes = true
        now(after: 1)
    }

    func now(after delay: Double = 0) {
        if !watching {
            watching = true
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { SettingsSync.shared.noticed() } }
        }
        task?.cancel()
        task = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, isOn else { return }
            await exchange()
        }
    }
    /// Something in the settings was written: only of interest if it's one of ours.
    private func noticed() {
        guard isOn, !applying, let before = defaults.dictionary(forKey: Whose.key("syncSeen")) as? [String: String] else { return }
        // The position in the volume bar, the speed of the connection and so on are written all the time: compared at most once a second.
        guard Date().timeIntervalSince(comparedAt) > 1 else { pendingCompare?.cancel(); pendingCompare = Task { try? await Task.sleep(for: .seconds(1.1)); if !Task.isCancelled { pendingCompare = nil; noticed() } }; return }
        comparedAt = Date()
        if names.contains(where: { Self.print(defaults.object(forKey: $0.key)) != before[$0.name] ?? "" }) { changedHere() }
    }
    @ObservationIgnored private var comparedAt = Date.distantPast
    @ObservationIgnored private var pendingCompare: Task<Void, Never>?

    /// Which playlist it is, by server and person.
    @ObservationIgnored private(set) var found: [String: String] = [:]
    func remember(_ id: String?, _ place: String) { found[place] = id }

    // MARK: Giving and taking

    struct Entry { var at: Double; var value: Any? }

    private func exchange() async {
        let store = LibraryStore.shared, who = People.shared.current
        guard store.phase == .ready, !store.offlineMode, !AppInfo.staysQuiet, let server = store.mainServer, let client = store.wire(server) else { return }
        lastLook = Date()
        if state == .off { state = .working }
        do {
            let text = try await client.notes()
            guard who == People.shared.current, isOn else { return }
            var theirs = text.map(Self.read) ?? [:]
            var stamps = defaults.dictionary(forKey: Whose.key("syncStamps")) as? [String: Double] ?? [:]
            let seen = defaults.dictionary(forKey: Whose.key("syncSeen")) as? [String: String] ?? [:]
            var taken: [(String, Any?)] = [], gives = false
            for (name, key) in names {
                let mine = defaults.object(forKey: key), print = Self.print(mine)
                // Never looked at before, it's as old as can be: what another device already has comes first.
                if let last = seen[name], last != print { stamps[name] = Date().timeIntervalSince1970 }
                let at = stamps[name] ?? 0
                if let other = theirs[name], other.at > at || (seen[name] == nil && mine == nil) {
                    stamps[name] = other.at
                    if Self.print(other.value) != print { taken.append((key, other.value)) }
                } else if theirs[name] == nil ? mine != nil : theirs[name]!.at < at {
                    stamps[name] = at > 0 ? at : Date().timeIntervalSince1970
                    theirs[name] = Entry(at: stamps[name]!, value: mine)
                    gives = true
                }
            }
            let accounts = who.isEmpty ? store.accounts(besides: server) : nil
            var outcome = AccountSync.Outcome()
            if let accounts {
                if AccountSync.shared.prepare(&theirs) { gives = true }
                outcome = AccountSync.shared.exchange(&theirs, mine: accounts)
                gives = gives || outcome.gives
            }
            let shuffles = sharesShuffles ? KeptShuffles.shared.exchange(&theirs) : (gives: false, takes: [:])
            gives = gives || shuffles.gives
            if gives {
                do { try await client.keepNotes(Self.write(theirs)) } catch Trouble.tooMuch where sharesShuffles {
                    // The settings come first.
                    sharesShuffles = false
                    try await client.keepNotes(Self.write(KeptShuffles.without(theirs)))
                }
                guard who == People.shared.current else { return }
            }
            applying = true
            for (key, value) in taken { defaults.set(value, forKey: key) }
            // Only what's new: this runs every few seconds.
            if stamps != defaults.dictionary(forKey: Whose.key("syncStamps")) as? [String: Double] { defaults.set(stamps, forKey: Whose.key("syncStamps")) }
            let now = Dictionary(uniqueKeysWithValues: names.map { ($0.name, Self.print(defaults.object(forKey: $0.key))) })
            if now != seen { defaults.set(now, forKey: Whose.key("syncSeen")) }
            if !taken.isEmpty { withAnimation(.smooth(duration: 0.35)) { People.shared.settingsArrived() } }
            KeptShuffles.shared.take(sharesShuffles ? shuffles.takes : [:])
            applying = false
            owes = false
            if gives || !taken.isEmpty || !shuffles.takes.isEmpty || !AccountSync.shared.isSettled { busyUntil = Date().addingTimeInterval(120) }
            if accounts != nil { AccountSync.shared.kept() }
            if AppInfo.isDriven { Swift.print("SYNC took \(taken.map(\.0)) gave \(gives) accounts +\(outcome.comes.map(\.name)) -\(outcome.goes)") }
            if !outcome.goes.isEmpty || !outcome.comes.isEmpty { await store.take(outcome) }
            guard who == People.shared.current else { return }
            state = .done(Date())
        } catch {
            // Asked again meanwhile: that one has the say.
            guard who == People.shared.current, !Task.isCancelled else { return }
            if AppInfo.isDriven { Swift.print("SYNC failed \(error)") }
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: On paper

    /// The same for the same value, whatever order its parts were written in.
    private static func print(_ value: Any?) -> String {
        guard var value else { return "" }
        if let data = value as? Data, let parsed = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) { value = parsed }
        if let table = value as? [String: Any] { return digest(table.keys.sorted().map { $0 + "=" + print(table[$0]) }.joined(separator: "\n")) }
        if let list = value as? [Any] { return digest(list.map { print($0) }.joined(separator: "\n")) }
        if let data = value as? Data { return digest(data.base64EncodedString()) }
        return digest("\(value)")
    }
    private static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(9).map { String(format: "%02x", $0) }.joined() }

    /// Small and safe to put in an address: a property list, compressed, in letters and digits.
    private static func write(_ entries: [String: Entry]) throws -> String {
        let list = entries.mapValues { e in var d: [String: Any] = ["a": e.at]; d["v"] = e.value; return d }
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        let text = try (data as NSData).compressed(using: .lzfse).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard text.count < 24_000 else { throw Trouble.tooMuch }
        return mark + text
    }
    private static func read(_ text: String) -> [String: Entry] {
        guard let range = text.range(of: mark) else { return [:] }
        var body = text[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while body.count % 4 != 0 { body += "=" }
        guard let packed = Data(base64Encoded: body), let data = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]] else { return [:] }
        return list.compactMapValues { d in (d["a"] as? Double).map { Entry(at: $0, value: d["v"]) } }
    }
    /// Never changes: every device looks for exactly this.
    private static let mark = "GlassFin1."

    enum Trouble: LocalizedError {
        case notHere, tooMuch
        var errorDescription: String? { self == .notHere ? L("This server can’t keep settings.") : L("There’s too much to keep on the server.") }
    }
}

extension PlexClient {
    /// Under the name the app had before, it's found as well, and gets the new one with the next change.
    private static let notesTitle = "viebView Settings", oldTitle = "GlassFin Settings"
    private func notesList() async throws -> PlexRecord? {
        // Once found, only that one: it's asked for often.
        let place = "glassfin.notes." + serverID + "." + (Whose.id)
        if let id = await SettingsSync.shared.found[place], let one = try? await container("/playlists/" + id, keep: false).records("Metadata").first, [Self.notesTitle, Self.oldTitle].contains(one.string("title")) { return one }
        let lists = try await container("/playlists", [("playlistType", "video")], keep: false).records("Metadata")
        let all = lists.first { $0.string("title") == Self.notesTitle } ?? lists.first { $0.string("title") == Self.oldTitle }
        await SettingsSync.shared.remember(all?.string("ratingKey"), place)
        return all
    }
    func notes() async throws -> String? { try await notesList()?.string("summary") }
    func keepNotes(_ text: String) async throws {
        let found = try await notesList()
        var id = found?.string("ratingKey")
        if id == nil {
            // A playlist needs something in it to begin with: whichever film or show comes first.
            guard let library = try await libraries().first, let one = try await container("/library/sections/\(library.id)/all", [("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "1")]).records("Metadata").first?.string("ratingKey") else { throw SettingsSync.Trouble.notHere }
            try await send("POST", "/playlists", [("type", "video"), ("title", Self.notesTitle), ("smart", "0"), ("uri", "server://\(serverID)/com.plexapp.plugins.library/library/metadata/\(one)")])
            id = try await notesList()?.string("ratingKey")
        }
        guard let id else { throw SettingsSync.Trouble.notHere }
        try await send("PUT", "/playlists/\(id)", (found?.string("title") == Self.oldTitle ? [("title", Self.notesTitle)] : []) + [("summary", text)])
        // Trust is good: a server that cut it short would hand every device half of it.
        guard try await notesList()?.string("summary") == text else { throw SettingsSync.Trouble.tooMuch }
    }
}

extension JellyfinClient {
    private static let notesPath = "/DisplayPreferences/glassfin"
    func notes() async throws -> String? { try await get(Self.notesPath, [("client", "GlassFin")], keep: false).record("CustomPrefs")?.string("settings") }
    func keepNotes(_ text: String) async throws {
        try await send("POST", Self.notesPath, [("userId", userID), ("client", "GlassFin")], body: ["Id": "glassfin", "Client": "GlassFin", "CustomPrefs": ["settings": text]])
    }
}
