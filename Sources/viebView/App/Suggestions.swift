import Foundation

/// What you haven't seen, chosen by what you do watch: the libraries you watch most, and the genres, directors and actors
/// of what you watched (recent watching and your own ratings count more). A little different each day, and mixed, so one genre doesn't take over.
@MainActor enum Suggestions {
    private static var cache: (stamp: String, list: [Item])?

    /// Best first. Films and shows from every library.
    static func list() -> [Item] {
        let store = LibraryStore.shared
        let day = Int(Date().timeIntervalSince1970 / 86400)
        // All of it, also what was taken off Continue Watching: that's no reason to suggest it as something new.
        let going = HomePage.last?.going ?? []
        let stamp = going.map(\.id).joined(separator: ",") + "|\(Mine.isOn)|\(People.shared.current)|\(store.isMerging)|\(day)|\(store.listsRevision)|\(store.revision)|\(store.libraryRevision)|\(store.progressRevision)|\(store.watched.count)|" + store.sources.map { "\($0.id):\(store.lists[$0.id]?.count ?? -1)" }.joined(separator: ",")
        if let cache, cache.stamp == stamp { return cache.list }
        let begun = Begun(going)
        let made = make(day: day).filter { !begun.has($0) }
        cache = (stamp, made)
        return made
    }

    /// Short things (intros, trailers, clips) are no evening's watching.
    private static func isFeature(_ item: Item) -> Bool {
        guard !item.genres.contains("Short") else { return false }
        return switch item.kind {
        case .show: (item.leafCount ?? 1) > 0
        case .movie: ((item.duration ?? item.media.first?.duration ?? 0) / 60_000) >= (AppInfo.isDemo ? 0 : 40)
        default: false
        }
    }

    private static func make(day: Int) -> [Item] {
        let store = LibraryStore.shared
        let now = Date().timeIntervalSince1970
        var libraries: [String: Double] = [:], genres: [String: Double] = [:], people: [String: Double] = [:]
        var candidates: [(item: Item, source: String)] = []

        for source in store.shown {
            for item in store.items(source) ?? [] where item.kind == .movie || item.kind == .show {
                let seen: Double = item.kind == .show
                    ? min(Double(item.viewedLeafCount ?? 0) / Double(max(item.leafCount ?? 1, 1)) * 2, 1)
                    : (item.viewCount ?? 0) > 0 ? 1 : 0
                if seen > 0 {
                    // Watched lately counts most: half as much after a year.
                    let ago = item.lastViewedAt.map { max(now - Double($0), 0) / (365 * 86400) } ?? 1.5
                    var weight = seen * pow(0.5, ago)
                    if let mine = item.userRating, Mine.isOn { weight *= mine >= 8 ? 1.6 : mine <= 4 ? -0.6 : 1 }
                    libraries[source.id, default: 0] += abs(weight)
                    for g in item.genres { genres[g, default: 0] += weight }
                    for d in item.directors { people[d, default: 0] += weight * 1.2 }
                    for p in item.cast.prefix(4) { people[p.name, default: 0] += weight * 0.7 }
                } else if item.progress == nil, isFeature(item) {
                    candidates.append((item, source.id))
                }
            }
        }
        guard !candidates.isEmpty else { return [] }

        // Libraries you never watch still come up now and then.
        let libraryTotal = max(libraries.values.reduce(0, +), 0.001)
        func libraryWeight(_ id: String) -> Double { libraries.isEmpty ? 1 : 0.06 + libraries[id, default: 0] / libraryTotal }
        let topGenre = max(genres.values.max() ?? 1, 0.001), topPerson = max(people.values.max() ?? 1, 0.001)

        var scored: [(item: Item, score: Double, genre: String?, source: String)] = candidates.map { c in
            let item = c.item
            let genre = item.genres.isEmpty ? 0 : item.genres.map { max(genres[$0, default: 0], -topGenre) / topGenre }.reduce(0, +) / Double(item.genres.count).squareRoot()
            let person = (item.directors.map { people[$0, default: 0] } + item.cast.prefix(6).map { people[$0.name, default: 0] }).filter { $0 > 0 }.reduce(0, +) / topPerson
            let liking = max(0.2 + max(genre, -0.15) + 0.5 * min(person, 1.5), 0.05)
            let quality = 0.55 + 0.45 * min((item.audienceRating ?? item.rating ?? 6) / 10, 1)
            return (item, libraryWeight(c.source) * liking * quality * jitter(item.id, day), item.genres.first, c.source)
        }

        // The best one, then the best of the rest, with what's like the ones taken counting a little less each time.
        var taken: [Item] = [], genreUse: [String: Int] = [:], sourceUse: [String: Int] = [:]
        while taken.count < 120, !scored.isEmpty {
            var best = 0, bestScore = -Double.infinity
            for (i, s) in scored.enumerated() {
                let tired = pow(0.8, Double(s.genre.map { genreUse[$0, default: 0] } ?? 0)) * pow(0.9, Double(sourceUse[s.source, default: 0]))
                if s.score * tired > bestScore { bestScore = s.score * tired; best = i }
            }
            let one = scored.remove(at: best)
            taken.append(one.item)
            if let g = one.genre { genreUse[g, default: 0] += 1 }
            sourceUse[one.source, default: 0] += 1
        }
        return taken
    }

    /// The same all day, different the next.
    private static func jitter(_ id: String, _ day: Int) -> Double {
        var h: UInt64 = 0xcbf29ce484222325 ^ UInt64(truncatingIfNeeded: day &* 0x9E3779B97F4A7C1)
        for byte in id.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
        h ^= h >> 33
        return 0.8 + 0.4 * Double(h % 10_000) / 10_000
    }
}
