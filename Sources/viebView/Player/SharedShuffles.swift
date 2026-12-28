import Foundation

/// A shuffle small enough to travel with the settings to your other devices: not its episodes themselves, only which are left, which have
/// been on, and what comes next. Over there it's put together again from what the server says about the show.
@MainActor enum ShuffleCode {
    /// One that's bigger stays on its device; all of them together leave room for the settings.
    static let most = 7000, mostOfAll = 11_000

    // MARK: Packing

    static func pack(_ kept: Shuffle.Kept) -> [String: Any]? {
        var d: [String: Any] = ["session": kept.session, "title": kept.title, "scope": kept.scope, "new": kept.onlyUnwatched]
        let left = Set(kept.left), numbered = kept.scope != "other" ? numbers(kept.pool + kept.past) : nil
        let over = kept.pool.filter { !left.contains($0.id) }
        let way = max(0, kept.at - 11)..<max(0, min(kept.past.count, kept.at + 6))
        d["at"] = kept.at - way.lowerBound
        if let numbered {
            guard let first = kept.pool.first, let show = first.showID else { return nil }
            func number(_ item: Item) -> Int { numbered[item.id] ?? 0 }
            d["show"] = show; d["server"] = first.server
            if kept.scope == "season" { d["season"] = first.parentIndex ?? 1 }
            d["left"] = bytes(kept.pool.filter { left.contains($0.id) }.map(number)); d["gone"] = bytes(over.map(number))
            d["past"] = kept.past[way].map(number)
            if let next = kept.upcoming { d["next"] = numbers([next])?[next.id] }
        } else {
            d["left"] = names(kept.pool.filter { left.contains($0.id) }.map(\.id)); d["gone"] = names(over.map(\.id))
            // Of whole shows, their episodes that have been on.
            if kept.pool.contains(where: { $0.kind == .show }) { d["played"] = names(kept.played) }
            d["past"] = kept.past[way].map(\.id)
            d["next"] = kept.upcoming?.id
        }
        guard let size = try? PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0).count, size <= most else { return nil }
        return d
    }

    /// Season and number: the same on every server. Nil if they don't tell the episodes apart.
    private static func numbers(_ items: [Item]) -> [String: Int]? {
        var found: [String: Int] = [:], taken: [Int: String] = [:]
        for item in items {
            guard item.kind == .episode, let index = item.index, (0..<10_000).contains(index), let season = item.parentIndex, (0..<10_000).contains(season) else { return nil }
            let number = season * 10_000 + index
            guard taken[number] == nil || taken[number] == item.id else { return nil }
            taken[number] = item.id; found[item.id] = number
        }
        return found
    }
    /// In ascending order only the steps between them, which are nearly always 1.
    private static func bytes(_ numbers: [Int]) -> Data {
        var out = Data(), last = 0
        for number in numbers.sorted() {
            var step = UInt64(max(0, number - last)); last = number
            while step >= 0x80 { out.append(UInt8(step & 0x7f) | 0x80); step >>= 7 }
            out.append(UInt8(step))
        }
        return out
    }
    private static func numbers(_ data: Data) -> [Int] {
        var out: [Int] = [], last = 0, step: UInt64 = 0, shift: UInt64 = 0
        for byte in data {
            step |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 != 0 { shift += 7; if shift > 56 { return out }; continue }
            last += Int(step); out.append(last); step = 0; shift = 0
        }
        return out
    }
    /// By server: Plex counts, so those are small as well.
    private static func names(_ ids: [String]) -> [String: Any] {
        Dictionary(grouping: ids) { $0.contains("/") ? String($0.split(separator: "/", maxSplits: 1)[0]) : "" }.mapValues { all in
            let own = all.map { String($0.split(separator: "/", maxSplits: 1).last ?? "") }, counted = own.compactMap(Int.init)
            return counted.count == own.count ? bytes(counted) as Any : own as Any
        }
    }
    private static func names(_ d: Any?) -> [String] {
        (d as? [String: Any] ?? [:]).flatMap { server, all -> [String] in
            let own = (all as? Data).map { numbers($0).map(String.init) } ?? all as? [String] ?? []
            return server.isEmpty ? own : own.map { server + "/" + $0 }
        }
    }

    // MARK: Unpacking

    /// Nil while its server can't be asked.
    static func unpack(_ d: [String: Any]) async -> Shuffle.Kept? {
        guard let session = d["session"] as? String, let title = d["title"] as? String, let scope = d["scope"] as? String, let at = d["at"] as? Int else { return nil }
        let new = d["new"] as? Bool ?? false
        var left: [Item] = [], gone: [Item] = [], past: [Item] = [], next: Item?, played: Set<String> = []
        if let show = d["show"] as? String {
            guard let found = try? await Copies.shared.episodes(ofShow: show, on: d["server"] as? String), !found.isEmpty else { return nil }
            let all = (d["season"] as? Int).map { season in found.filter { ($0.parentIndex ?? 1) == season } } ?? found
            let known = Dictionary(all.compactMap { item in item.index.map { ((item.parentIndex ?? 1) * 10_000 + $0, item) } }, uniquingKeysWith: { a, _ in a })
            left = numbers(d["left"] as? Data ?? Data()).compactMap { known[$0] }
            gone = numbers(d["gone"] as? Data ?? Data()).compactMap { known[$0] }
            past = (d["past"] as? [Int] ?? []).compactMap { known[$0] }
            next = (d["next"] as? Int).flatMap { known[$0] }
            played = Set(gone.map(\.id)).union(past.map(\.id)).subtracting(next.map { [$0.id] } ?? [])
        } else {
            let store = LibraryStore.shared
            let lists = store.sources.compactMap { store.items($0) }
            guard !lists.isEmpty, lists.count == store.sources.count else { return nil }
            let known = Dictionary(lists.flatMap { $0 }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            func item(_ id: String) async -> Item? {
                if let one = known[id] { return one }
                let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
                return try? await store.client(parts.count > 1 ? parts[0] : nil)?.item(parts.last ?? id)
            }
            left = names(d["left"]).compactMap { known[$0] }
            gone = names(d["gone"]).compactMap { known[$0] }
            for id in d["past"] as? [String] ?? [] { if let one = await item(id) { past.append(one) } }
            if let id = d["next"] as? String { next = await item(id) }
            played = d["played"] == nil ? Set(gone.map(\.id)) : Set(names(d["played"]))
            if let next { played.remove(next.id) }
        }
        guard !past.isEmpty || next != nil else { return nil }
        // What's left is in no order anyway: this device draws its own. Only the next one is settled.
        return Shuffle.Kept(session: session, title: title, scope: scope, onlyUnwatched: new, pool: left + gone, left: left.map(\.id).shuffled(), past: past, at: min(at, past.count - 1), played: Array(played), upcoming: next)
    }
}
