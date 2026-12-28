import SwiftUI

/// The order things are watched in. Specials are extras, not the story: they never come by themselves, never keep a show from being
/// watched, and play one after the other only once you've picked one of them.
enum Order {
    static func isSpecial(_ episode: Item) -> Bool { episode.parentIndex == 0 }
    /// The episodes of the seasons proper. All of them where there's nothing but specials.
    static func story(_ all: [Item]) -> [Item] {
        let regular = all.filter { !isSpecial($0) }
        return regular.isEmpty ? all : regular
    }
    /// What an episode stands in line with: the story, or the specials for one of those.
    static func line(of episode: Item, in all: [Item]) -> [Item] { isSpecial(episode) ? all.filter(isSpecial) : story(all) }
    static func place(of episode: Item, in line: [Item]) -> Int? {
        line.firstIndex { $0.id == episode.id } ?? line.firstIndex { $0.index != nil && $0.index == episode.index && $0.parentIndex == episode.parentIndex }
    }

    /// Where you are: what you began, or the first you haven't seen after the last you have; from the beginning again once it's all seen.
    static func next(_ all: [Item]) -> Item? {
        let line = story(all)
        if let begun = line.filter({ $0.progress != nil && !$0.isWatched }).max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }) { return begun }
        // Seen all of it, and in the middle of one again.
        if line.allSatisfy(\.isWatched), let again = line.filter({ $0.progress != nil }).max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }) { return again }
        if let last = line.lastIndex(where: \.isWatched) { return line[(last + 1)...].first { !$0.isWatched } ?? line.first { !$0.isWatched } ?? line.first }
        return line.first
    }
}

/// Playing something from a page. A film just starts. With a show you've seen before it asks first whether it should count as new again:
/// otherwise nothing follows you from episode to episode, as everything after it is watched already.
@MainActor enum Begin {
    private static var store: LibraryStore { .shared }
    /// "Just Play" holds for a while: not the same question at every episode.
    private static var justPlay: [String: Date] = [:]

    /// `episodes`: the show's (or season's), if the page has them already.
    static func play(_ item: Item, from at: Double? = nil, mediaID: String? = nil, here: Bool = false, episodes: [Item]? = nil) {
        let item = store.fresh(item)
        func start(_ one: Item, from at: Double?) { PlayerModel.shared.play(one, from: at, mediaID: mediaID, here: here) }
        guard let show = item.showID, [.show, .season, .episode].contains(item.kind) else { start(item, from: at); return }
        // In a shuffle everything counts, seen or not.
        if item.kind == .episode, KeptShuffles.shared.holds(item) { start(item, from: at); return }
        // One you're in the middle of, one that's new, or a special: nothing to ask.
        if item.kind == .episode, !item.isWatched || item.progress != nil && at == nil || Order.isSpecial(item) { start(item, from: at); return }
        Task {
            var known = episodes
            if known == nil { known = await first(within: 4) { try? await Copies.shared.episodes(ofShow: show, on: item.server) } }
            guard let found = known, !found.isEmpty else { start(item, from: at); return }
            let all = found.map(store.fresh)
            let again = Rewatch.shared.next(of: item)
            let line: [Item], first: Item
            switch item.kind {
            case .episode:
                line = Order.story(all)
                first = item
            case .season:
                line = all.filter { ($0.parentIndex ?? 1) == (item.index ?? 1) }
                guard let next = Rewatch.shared.place(in: line) else { start(item, from: at); return }
                first = next
            default:
                line = Order.story(all)
                guard let next = Rewatch.shared.place(in: line) else { start(item, from: at); return }
                first = next
            }
            guard first.isWatched, let i = Order.place(of: first, in: line) else { start(first, from: at); return }
            let from = first.progress != nil && at == nil ? nil : 0.0
            // Going on with a show you're watching again, or the last one you've seen: what comes after it is new anyway.
            let seen = line[i...].filter(\.isWatched)
            let key = ContinueWatching.key(first)
            if from == nil || first.id == again || seen.count < 2 || justPlay[key].map({ Date().timeIntervalSince($0) < 8 * 3600 }) == true { start(first, from: from); return }
            // The same three ways as in its menu: again from here, all of it again, or only play it.
            let name = first.showName, whole = i == 0 && seen.count == line.count, season = item.kind == .season
            let place = first.episodeLabel?.replacingOccurrences(of: " · ", with: "") ?? first.title
            let just = (L("Just Play"), { @MainActor in justPlay[key] = Date(); start(first, from: from) })
            let over = (L("Restart Show"), { @MainActor in restart(first, whole: true, episodes: all, mediaID: mediaID) })
            let from1 = { @MainActor in startOver(Array(seen), of: all, mediaID: mediaID) }
            Navigator.shared.prompt = .ask(Question(
                title: whole ? season ? "Watch \(item.title) of “\(name)” again?" : "Watch “\(name)” again?" : "Watch “\(name)” again from \(place)?",
                message: whole ? "You’ve seen all \(seen.count) episodes. Restarted, they count as new, and Continue Watching follows you from one to the next."
                    : "You’ve already seen this one and \(seen.count - 1) after it. Restarted, they count as new, and Continue Watching follows you from one to the next.",
                verb: whole ? season ? "Restart Season" : "Restart Show" : "Restart from \(place)", destroys: false,
                also: whole && !season ? just : over, more: whole && !season ? [] : [just], run: from1))
        }
    }

    /// Without asking: this episode as it is, whatever has been seen after it. The same question doesn't come up at the next one either.
    static func just(_ item: Item) {
        justPlay[ContinueWatching.key(item)] = Date()
        play(item, from: 0)
    }

    /// Watching again: from an episode on, a season, or the whole show. What's been seen of it counts as new, and it plays from its beginning.
    static func restart(_ item: Item, whole: Bool = false, episodes: [Item]? = nil, mediaID: String? = nil) {
        guard let show = item.showID else { return }
        Task {
            var known = episodes
            if known == nil { known = try? await Copies.shared.episodes(ofShow: show, on: item.server) }
            guard let all = known?.map(store.fresh), !all.isEmpty else { store.notice = L("The episodes couldn’t be loaded."); return }
            let line: [Item]
            if whole || item.kind == .show { line = Order.story(all) }
            else if item.kind == .season { line = all.filter { ($0.parentIndex ?? 1) == (item.index ?? 1) } }
            else {
                let same = Order.line(of: item, in: all)
                line = Order.place(of: item, in: same).map { Array(same[$0...]) } ?? [item]
            }
            startOver(line, of: all, mediaID: mediaID)
        }
    }

    private static func startOver(_ line: [Item], of all: [Item], mediaID: String?) {
        guard let first = line.first else { return }
        let seen = line.filter { $0.isWatched || $0.progress != nil }
        Task {
            Rewatch.shared.forget(first)
            // From the beginning is in order.
            KeptShuffles.shared.forget(first)
            if !seen.isEmpty { await store.unwatch(seen, of: all, first: first) }
            if AppInfo.isDriven { print("RESTART", first.showName, first.episodeLabel ?? "", "unwatched", seen.count) }
            // Only from this copy if it's the episode that was picked in it.
            PlayerModel.shared.play(store.fresh(first), from: 0, mediaID: first.media.contains { $0.id == mediaID } ? mediaID : nil)
        }
    }
}

/// Shows you've seen and are watching again without having marked them as unwatched. No server keeps those in Continue Watching:
/// the next episode is watched already. So viebView remembers it, until the last episode or until you take it off.
@MainActor @Observable final class Rewatch {
    static let shared = Rewatch()
    private struct Entry: Equatable { var server: String?; var id: String; var at: Double }
    private var entries: [String: Entry] = [:]
    static var isOn: Bool { UserDefaults.standard.object(forKey: "keepsRewatch") as? Bool ?? true }

    private init() { entries = Self.kept }
    private static var kept: [String: Entry] {
        (UserDefaults.standard.dictionary(forKey: Whose.key("rewatching")) as? [String: [String: Any]] ?? [:]).compactMapValues { d in
            guard let id = d["id"] as? String, let at = d["at"] as? Double else { return nil }
            return Entry(server: d["server"] as? String, id: id, at: at)
        }
    }
    func reread() { let new = Self.kept; if new != entries { entries = new } }
    private func save() {
        if entries.count > 40 { for (key, _) in entries.sorted(by: { $0.value.at < $1.value.at }).prefix(entries.count - 40) { entries[key] = nil } }
        UserDefaults.standard.set(entries.mapValues { e -> [String: Any] in var d: [String: Any] = ["id": e.id, "at": e.at]; d["server"] = e.server; return d }, forKey: Whose.key("rewatching"))
    }

    /// The id of the episode that's next in this one's show.
    func next(of item: Item) -> String? {
        if let shuffled = KeptShuffles.shared.next(of: item) { return shuffled }
        guard Self.isOn, let e = entries[ContinueWatching.key(item)] else { return nil }
        return (e.server.map { $0 + "/" } ?? "") + e.id
    }
    /// Where you are in a show (or the season these are of): in the one you're watching again, or as the server has it.
    func place(in all: [Item]) -> Item? {
        let line = Order.story(all)
        if let shuffled = KeptShuffles.shared.place(in: line) { return shuffled }
        if Self.isOn, let first = line.first, let e = entries[ContinueWatching.key(first)] {
            if let begun = line.filter({ $0.progress != nil }).max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }), Double(begun.lastViewedAt ?? 0) >= e.at - 60 { return begun }
            if let next = line.first(where: { $0.ratingKey == e.id && $0.server == e.server }) { return next }
        }
        return Order.next(line)
    }
    func forget(_ item: Item) { if entries.removeValue(forKey: ContinueWatching.key(item)) != nil { save() } }

    /// An episode was watched to its end. `before`: it had been seen already when it began.
    func finished(_ item: Item, before: Bool) {
        guard item.kind == .episode, !Order.isSpecial(item), let show = item.showID, Self.isOn else { return }
        Task {
            guard let all = try? await Copies.shared.episodes(ofShow: show, on: item.server) else { return }
            let line = Order.story(all)
            guard let i = Order.place(of: item, in: line) else { return }
            // The end of the show, or new territory: from here on the server knows what's next.
            guard i + 1 < line.count, LibraryStore.shared.fresh(line[i + 1]).isWatched else { forget(item); return }
            let next = line[i + 1]
            // New to you, and all that follows seen: only a season begun anew leads on into the next one. Otherwise it was the one still missing.
            guard before || entries[ContinueWatching.key(item)] != nil || next.parentIndex != item.parentIndex && line[(i + 1)...].allSatisfy({ LibraryStore.shared.fresh($0).isWatched }) && line.filter({ $0.parentIndex == item.parentIndex }).count > 1 else { return }
            entries[ContinueWatching.key(item)] = Entry(server: next.server, id: next.ratingKey, at: Date().timeIntervalSince1970)
            save()
            if AppInfo.isDriven { print("REWATCH next is", next.showName, next.episodeLabel ?? "") }
            LibraryStore.shared.progressMoved()
        }
    }

    /// Those episodes, for Continue Watching.
    func items() async -> [Item] {
        let shuffled = await KeptShuffles.shared.items(), others = Set(shuffled.map(ContinueWatching.key))
        guard Self.isOn, !entries.isEmpty else { return shuffled }
        var found: [Item] = []
        await withTaskGroup(of: Item?.self) { group in
            for (key, e) in entries where !others.contains(key) {
                guard let client = LibraryStore.shared.client(e.server) else { continue }
                group.addTask { try? await client.item(e.id) }
            }
            for await one in group { if let one { found.append(one) } }
        }
        return found.map(dressed) + shuffled
    }
    /// As it's shown there: not begun, and in its place by when you last watched the show.
    func dressed(_ item: Item) -> Item {
        if let begun = JustStarted.shared.dressed(item) { return begun }
        if let shuffled = KeptShuffles.shared.dressed(item) { return shuffled }
        guard Self.isOn, let e = entries[ContinueWatching.key(item)], e.id == item.ratingKey, item.progress == nil else { return item }
        var item = item
        item.viewCount = 0
        item.lastViewedAt = Int(e.at)
        return item
    }
}
