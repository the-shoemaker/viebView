import SwiftUI

/// What Continue Watching leaves out, kept here and not on the server, so it works the same with Plex and Jellyfin and whatever they're set to.
/// Taken off by hand, a film or show stays off until it's played again, here or anywhere else. And left alone for too long, or past the
/// number you want there, the oldest go by themselves.
@MainActor @Observable final class ContinueWatching {
    static let shared = ContinueWatching()

    /// When each was taken off, in seconds since 1970, by `key(_:)`.
    private var removed: [String: Double]
    /// What's on the shelf now, so menus elsewhere know whether to offer taking it off.
    private(set) var showing: Set<String> = []

    /// Days a film or episode stays after you last watched it; 0 means always.
    @ObservationIgnored @AppStorage("continueDays") var days = 0
    /// At most this many; 0 means no limit.
    @ObservationIgnored @AppStorage("continueLimit") var limit = 0
    /// Changes when either does, so the page reads it again.
    private(set) var rules = 0

    private init() {
        removed = Self.kept
    }
    private static var kept: [String: Double] { (UserDefaults.standard.dictionary(forKey: Whose.key("continueRemoved")) as? [String: Double]) ?? [:] }
    func reread() { removed = Self.kept; showing = [] }

    /// A show once for all its episodes, a film by itself.
    static func key(_ item: Item) -> String {
        (item.server.map { $0 + "/" } ?? "") + (item.showID ?? item.ratingKey)
    }

    func contains(_ item: Item) -> Bool { showing.contains(Self.key(item)) }

    /// From its menu. That folds back into the card first: taken away under it, the card was gone in one blow and the menu closed over nothing.
    func remove(_ item: Item) {
        let key = Self.key(item)
        Task {
            try? await Task.sleep(for: .milliseconds(Platform.isTouch ? 420 : 120))
            // All in one move: a show that's being watched again was gone from the shelf as soon as that was forgotten, before anything moved.
            withAnimation(.smooth(duration: 0.45)) {
                removed[key] = Date().timeIntervalSince1970
                showing.remove(key)
                Rewatch.shared.forget(item)
                KeptShuffles.shared.forget(item)
                JustStarted.shared.forget(item)
            }
            save()
        }
    }
    /// The shelf on a page of its own, which was handed what was on it when it opened: without what has been taken off since.
    func still(_ items: [Item]) -> [Item] {
        items.filter { item in removed[Self.key(item)].map { Double(item.lastViewedAt ?? 0) > $0 } ?? true }
    }

    /// Played again: back on the shelf, wherever it was taken off.
    func played(_ item: Item) {
        guard removed.removeValue(forKey: Self.key(item)) != nil else { return }
        save()
    }

    func changedRules() { rules += 1 }

    /// The shelf as it should be: without what was taken off and not watched since, what's been left too long, and past the limit.
    func filter(_ items: [Item]) -> [Item] {
        _ = rules
        let now = Date().timeIntervalSince1970
        let oldest = days > 0 ? now - Double(days) * 86_400 : nil
        var kept = items.filter { item in
            let watched = item.lastViewedAt.map(Double.init)
            if let at = removed[Self.key(item)], (watched ?? 0) <= at { return false }
            // Up Next has no time of its own until it's begun: it stays.
            if let oldest, let watched, watched < oldest { return false }
            return true
        }
        if limit > 0, kept.count > limit {
            // The ones watched longest ago go first; the order on the shelf stays.
            let byAge = kept.enumerated().sorted { ($0.element.lastViewedAt ?? Int.max) > ($1.element.lastViewedAt ?? Int.max) }
            let stay = Set(byAge.prefix(limit).map(\.offset))
            kept = kept.enumerated().filter { stay.contains($0.offset) }.map(\.element)
        }
        let keys = Set(kept.map(Self.key))
        if keys != showing { Task { @MainActor in self.showing = keys } }
        return kept
    }

    private func save() {
        // Taken off a year ago and never back: long forgotten, and the list mustn't grow for ever.
        let year = Date().timeIntervalSince1970 - 365 * 86_400
        removed = removed.filter { $0.value > year }
        UserDefaults.standard.set(removed, forKey: Whose.key("continueRemoved"))
    }
}

/// What you're in the middle of, to leave out where something new is suggested: whichever server it's on, and a show for any of its
/// episodes, also when only the first one was begun and the server doesn't count it as watched yet.
@MainActor struct Begun {
    private var keys = Set<String>(), names = Set<String>()
    init(_ going: [Item]) {
        for item in going {
            keys.insert(item.showID == nil ? Copies.shared.key(item) : Copies.shared.showKey(item))
            names.insert(item.showID == nil ? Self.name(item) : "show " + Copies.plain(item.showName))
        }
    }
    /// The same film on another server while those aren't combined.
    private static func name(_ item: Item) -> String { "film " + Copies.plain(item.title) + " \(item.year ?? 0)" }
    func has(_ item: Item) -> Bool {
        guard !keys.isEmpty else { return false }
        return keys.contains(Copies.shared.key(item)) || names.contains(item.kind == .show ? "show " + Copies.plain(item.title) : Self.name(item))
    }
}

/// How long Continue Watching keeps things, and how many.
struct ContinueWatchingSettings: View {
    @AppStorage("continueDays") private var days = 0
    @AppStorage("continueLimit") private var limit = 0
    @AppStorage("keepsRewatch") private var rewatches = true

    var body: some View {
        PartCard("Continue Watching") {
            PartPicker("Remove After", selection: $days) {
                Text("Never").tag(0)
                Text("1 Week").tag(7)
                Text("2 Weeks").tag(14)
                Text("1 Month").tag(30)
                Text("3 Months").tag(91)
                Text("6 Months").tag(182)
            }
            .partSpot("Remove After")
            PartPicker("Maximum Shown", selection: $limit) {
                Text("No Limit").tag(0)
                ForEach([10, 20, 30, 50], id: \.self) { Text("\($0)").tag($0) }
            }
            .partSpot("Maximum Shown")
            Switch("Include Rewatched Shows", isOn: $rewatches)
        }
        .onChange(of: days) { ContinueWatching.shared.changedRules() }
        .onChange(of: limit) { ContinueWatching.shared.changedRules() }
        .onChange(of: rewatches) { LibraryStore.shared.progressMoved() }
    }
}
