import SwiftUI

/// Watching in no order: a show, a season, a collection, a library. Each comes once before any comes again, and back and forth
/// go along what you've had. Lives until it's turned off in the player: `KeptShuffles` has it when the player is closed.
struct Shuffle {
    enum Scope: Equatable { case show, season, other }
    /// "Friends", "Season 3", "Films": where it was started.
    let title: String
    let scope: Scope
    /// Only what you haven't seen, each once; then it's over.
    let onlyUnwatched: Bool
    /// Films, episodes, or whole shows: of those a random episode each time.
    private(set) var pool: [Item]
    /// The same one, however often it's put away and taken up again.
    let session: String
    private var left: [Item] = []
    /// What came so far, and where in it you are.
    private var past: [Item] = []
    private var at = -1
    private var played: Set<String> = []
    /// Drawn already, so what's announced is what comes.
    private(set) var upcoming: Item?

    init(title: String, scope: Scope, onlyUnwatched: Bool, pool: [Item]) {
        self.title = title; self.scope = scope; self.onlyUnwatched = onlyUnwatched; self.pool = pool
        session = UUID().uuidString
        left = pool.shuffled()
    }

    var kept: Kept {
        Kept(session: session, title: title, scope: scope == .show ? "show" : scope == .season ? "season" : "other", onlyUnwatched: onlyUnwatched, pool: pool.map(Self.slim),
             left: left.map(\.id), past: past.map(Self.slim), at: at, played: Array(played), upcoming: upcoming.map(Self.slim))
    }
    init(_ kept: Kept) {
        session = kept.session; title = kept.title; scope = kept.scope == "show" ? .show : kept.scope == "season" ? .season : .other
        onlyUnwatched = kept.onlyUnwatched; pool = kept.pool; past = kept.past; played = Set(kept.played); upcoming = kept.upcoming
        at = min(kept.at, kept.past.count - 1)
        let known = Dictionary(kept.pool.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        left = kept.left.compactMap { known[$0] }
    }

    /// Episodes that have come out since it began are mixed in.
    @MainActor mutating func add(_ all: [Item]) {
        guard scope == .show, let first = pool.first, first.kind == .episode, let server = all.first?.server, server == first.server else { return }
        let have = Set(pool.map(\.id)), new = Order.story(all).filter { !have.contains($0.id) && !(onlyUnwatched && $0.isWatched) }
        // Only unwatched: those seen before it began aren't in there, and don't come in now either.
        guard !new.isEmpty else { return }
        pool += new
        for one in new where !played.contains(one.id) { left.insert(one, at: Int.random(in: 0...left.count)) }
    }

    var current: Item? { past.indices.contains(at) ? past[at] : nil }
    var previous: Item? { at > 0 ? past[at - 1] : nil }
    var next: Item? { at + 1 < past.count ? past[at + 1] : upcoming }

    /// How many are still to come before it begins anew.
    var count: Int { left.count + (upcoming == nil ? 0 : 1) }
    /// The same episode or film, whichever server it's from.
    @MainActor private static func same(_ a: Item, _ b: Item) -> Bool { a.id == b.id || a.server != b.server && Copies.shared.key(a) == Copies.shared.key(b) }
    @MainActor func isIn(_ item: Item) -> Bool { past.contains { Self.same($0, item) } }

    /// This one is playing now.
    @MainActor mutating func playing(_ item: Item) {
        if at >= 0, Self.same(past[at], item) { return }
        if at + 1 < past.count, Self.same(past[at + 1], item) { at += 1; return }
        if at > 0, Self.same(past[at - 1], item) { at -= 1; return }
        past = Array(past.prefix(at + 1)) + [item]
        if past.count > 400 { past.removeFirst(100) }
        at = past.count - 1
        played.insert(item.id)
        left.removeAll { Self.same($0, item) }
        if let next = upcoming, Self.same(next, item) { upcoming = nil }
    }

    /// Finds what comes next, if it isn't known yet.
    @MainActor mutating func draw() async {
        guard next == nil else { return }
        let store = LibraryStore.shared, now = at >= 0 ? past[at] : nil
        var fresh = false, tries = 0
        while tries < 60 {
            tries += 1
            if left.isEmpty {
                // All of it has been: from the top in a new order, or done.
                guard !onlyUnwatched, !fresh, !pool.isEmpty else { return }
                fresh = true
                left = pool.shuffled()
                if pool.contains(where: { $0.kind != .show }) { played = now.map { [$0.id] } ?? [] }
                if left.count > 1, left.last?.id == now?.id { left.swapAt(0, left.count - 1) }
            }
            let one = left.removeLast()
            guard one.kind == .show else {
                if one.id == now?.id && pool.count > 1 { continue }
                if onlyUnwatched, store.fresh(one).isWatched { continue }
                upcoming = one
                return
            }
            guard let all = try? await Copies.shared.episodes(ofShow: one.ratingKey, on: one.server) else { continue }
            let fits = Order.story(all).filter { !onlyUnwatched || !store.fresh($0).isWatched }
            if let pick = fits.filter({ !played.contains($0.id) }).randomElement() ?? (onlyUnwatched ? nil : fits.randomElement()) { upcoming = pick; return }
        }
    }

    // MARK: Starting

    /// Films, shows, or a mix of them. If you've seen some of them, it asks whether those should come too.
    @MainActor static func begin(_ title: String, _ items: [Item], scope: Scope = .other, more: [(verb: String, run: @MainActor () -> Void)] = []) {
        let items = items.map(LibraryStore.shared.fresh).filter { [.movie, .show, .episode].contains($0.kind) }
        guard !items.isEmpty else { LibraryStore.shared.notice = L("There’s nothing to shuffle here."); return }
        let new = items.filter { !$0.isWatched }
        let all = { @MainActor in PlayerModel.shared.shuffle(Shuffle(title: title, scope: scope, onlyUnwatched: false, pool: items)) }
        let unseen = { @MainActor in PlayerModel.shared.shuffle(Shuffle(title: title, scope: scope, onlyUnwatched: true, pool: new)) }
        let mixed = !new.isEmpty && new.count < items.count
        guard mixed || !more.isEmpty else { all(); return }
        // So the sentence is whole in every language.
        let counted = Self.counted(items)
        if mixed {
            Navigator.shared.prompt = .ask(Question(title: "Shuffle only what you haven’t seen?", message: "New to you: \(new.count) of \(counted). Those on their own come once each, until you’ve seen them all.",
                                                    verb: "Only Unwatched", destroys: false, also: (more.isEmpty ? L("Everything") : L("All of \(title)"), all), more: more, run: unseen))
        } else {
            // This part is all new (or all seen), but the rest isn't: just this, or everything?
            Navigator.shared.prompt = .ask(Question(title: "Shuffle only \(title)?", message: new.isEmpty ? "Or everything there is, in one go." : "You haven’t seen any of it yet. Only those come once each, until you’ve seen them all.",
                                                    verb: "Only \(title)", destroys: false, also: more[0], more: Array(more.dropFirst()), run: new.isEmpty ? all : unseen))
        }
    }
    /// "12 films".
    @MainActor static func counted(_ items: [Item]) -> String {
        let n = items.count
        return items.allSatisfy { $0.kind == .movie } ? L(n, "\(n) film", "\(n) films") : items.allSatisfy { $0.kind == .show } ? L(n, "\(n) show", "\(n) shows")
            : items.allSatisfy { $0.kind == .episode } ? L(n, "\(n) episode", "\(n) episodes") : L(n, "\(n) title", "\(n) titles")
    }

    /// A show, a season or a collection. Specials only from their own season.
    @MainActor static func begin(_ item: Item) {
        let store = LibraryStore.shared
        Task {
            if item.kind == .collection {
                guard let all = try? await store.client(for: item)?.collectionItems(item.ratingKey) else { store.notice = L("The collection couldn’t be loaded."); return }
                begin(item.title, await store.onlyOn(all))
                return
            }
            guard let show = item.showID, let found = try? await Copies.shared.episodes(ofShow: show, on: item.server) else { store.notice = L("The episodes couldn’t be loaded."); return }
            let all = found.map(store.fresh), story = Order.story(all)
            guard item.kind != .show else { begin(item.title, story, scope: .show); return }
            let number = item.index ?? item.parentIndex ?? 1
            let season = all.filter { ($0.parentIndex ?? 1) == number }
            // Some of the show seen and some not: then it isn't clear whether you mean this season or go across all of it.
            let mixed = number > 0 && season.count < story.count && story.contains(where: \.isWatched) && story.contains { !$0.isWatched }
            begin(item.kind == .season ? item.title : Item.season(number), season, scope: .season,
                  more: mixed ? [(L("The Whole Show"), { PlayerModel.shared.shuffle(Shuffle(title: item.showName, scope: .show, onlyUnwatched: false, pool: story)) })] : [])
        }
    }
}

/// Beside Play.
struct ShuffleButton: View {
    let run: () -> Void
    var small = false
    var body: some View {
        Button { Haptics.tap(); run() } label: { Image(systemName: "shuffle").font(.system(size: small ? 12 : 14, weight: .semibold)) }
            .buttonStyle(QuietButton(round: true, small: small))
            .tip(L("Shuffle"))
            .accessibilityLabel("Shuffle")
    }
}
