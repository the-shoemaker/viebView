import Foundation

/// A shuffle outlives the player: closed and resumed, also after the app was quit, it goes on where it was, with everything that has been
/// on already. As long as the show is in Continue Watching, or until it's turned off. For each person, and the same on all their devices.
@MainActor final class KeptShuffles {
    static let shared = KeptShuffles()

    private struct Entry: Equatable {
        /// The shuffle itself is in a file of this name.
        var session: String
        /// Where you are: the episode you stopped in, or, once that was over, the one that comes next.
        var server: String?, id: String
        /// Its numbers, for the same one on another server.
        var season: Int?, index: Int?
        var over: Bool
        /// A show or a season: any of its episodes goes on with it. Otherwise only the one you stopped in.
        var whole: Bool
        var at: Double
        /// How it's told to your other devices, once it has been worked out.
        var code: Data?
        var place: String { (server.map { $0 + "/" } ?? "") + id }
    }
    private var entries: [String: Entry]
    /// Ended, and when: so the others end it too.
    private var ended: [String: Double]
    private let folder = Storage.folder(AppInfo.isDemo ? "Demo-Shuffles" + (ProcessInfo.processInfo.environment["VIEBVIEW_DEVICE"] ?? "") : "Shuffles")

    private init() { entries = Self.kept; ended = Self.keptEnds }
    private static var keptEnds: [String: Double] { UserDefaults.standard.dictionary(forKey: Whose.key("shufflesEnded")) as? [String: Double] ?? [:] }
    private static var kept: [String: Entry] {
        (UserDefaults.standard.dictionary(forKey: Whose.key("shuffles")) as? [String: [String: Any]] ?? [:]).compactMapValues { d in
            guard let session = d["session"] as? String, let id = d["id"] as? String, let at = d["at"] as? Double else { return nil }
            return Entry(session: session, server: d["server"] as? String, id: id, season: d["season"] as? Int, index: d["index"] as? Int, over: d["over"] as? Bool ?? false, whole: d["whole"] as? Bool ?? false, at: at, code: d["code"] as? Data)
        }
    }
    func reread() { entries = Self.kept; ended = Self.keptEnds; building.values.forEach { $0.cancel() }; building = [:] }
    private func save(tells: Bool = true) {
        if entries.count > 40 { for (key, _) in entries.sorted(by: { $0.value.at < $1.value.at }).prefix(entries.count - 40) { drop(key) } }
        UserDefaults.standard.set(entries.mapValues { e -> [String: Any] in
            var d: [String: Any] = ["session": e.session, "id": e.id, "over": e.over, "whole": e.whole, "at": e.at]
            d["server"] = e.server; d["season"] = e.season; d["index"] = e.index; d["code"] = e.code
            return d
        }, forKey: Whose.key("shuffles"))
        let old = Date().timeIntervalSince1970 - 60 * 86_400
        ended = ended.filter { $0.value > old }
        UserDefaults.standard.set(ended.isEmpty ? nil : ended, forKey: Whose.key("shufflesEnded"))
        if tells { SettingsSync.shared.shufflesChanged() }
    }
    private func file(_ session: String) -> URL { folder.appendingPathComponent(session + ".json") }
    private func drop(_ key: String, at: Double = Date().timeIntervalSince1970) {
        guard let old = entries.removeValue(forKey: key) else { return }
        ended[key] = at
        write(nil, old.session)
    }
    /// One after the other: an older one written last would be the one that's kept.
    private func write(_ kept: Shuffle.Kept?, _ session: String) {
        latest = kept
        let to = file(session)
        writing = Task.detached(priority: .utility) { [writing] in
            await writing?.value
            if let kept { try? JSONEncoder().encode(kept).write(to: to, options: .atomic) } else { try? FileManager.default.removeItem(at: to) }
        }
    }
    private var writing: Task<Void, Never>?
    /// Perhaps not in its file yet.
    private var latest: Shuffle.Kept?

    /// Also under the name another server has for the same show.
    private func key(_ item: Item) -> String? {
        let own = ContinueWatching.key(item)
        return entries[own] != nil ? own : Copies.shared.others(item).map(ContinueWatching.key).first { entries[$0] != nil }
    }

    // MARK: Keeping

    /// As it is now, with this one playing. `over`: that one has been watched to its end.
    func keep(_ shuffle: Shuffle, at item: Item, over: Bool) {
        // As the shuffle knows it: played may be a better copy from another server.
        let item = shuffle.current ?? item
        let whole = shuffle.scope != .other, old = entries
        // The same shuffle, a show further on.
        for (key, e) in entries where e.session == shuffle.session { entries[key] = nil; ended[key] = Date().timeIntervalSince1970 }
        let place = over ? shuffle.next : item
        // Nothing left of it; or one across many shows and films, with none of them begun.
        guard let place, whole || !over else {
            write(nil, shuffle.session)
            if entries != old { save() }
            return
        }
        let key = key(item) ?? ContinueWatching.key(item)
        if entries[key] != nil { drop(key) }
        let kept = shuffle.kept
        ended[key] = nil
        entries[key] = Entry(session: shuffle.session, server: place.server, id: place.ratingKey, season: place.parentIndex, index: place.index, over: over, whole: whole, at: Date().timeIntervalSince1970, code: Self.code(kept))
        save()
        write(kept, shuffle.session)
        // Home shows what's next in it.
        if over, whole { LibraryStore.shared.progressMoved() }
        if AppInfo.isDriven { print("SHUFFLE kept at", place.episodeLabel ?? place.title, "over", over) }
    }

    /// Turned off, or taken off Continue Watching.
    func forget(_ item: Item) {
        guard let key = key(item) else { return }
        drop(key)
        save()
    }

    // MARK: Your other devices

    private static let mark = "shuffle."
    private static func code(_ kept: Shuffle.Kept) -> Data? { ShuffleCode.pack(kept).flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) } }
    private func read(_ session: String) -> Shuffle.Kept? {
        latest?.session == session ? latest : (try? Data(contentsOf: file(session))).flatMap { try? JSONDecoder().decode(Shuffle.Kept.self, from: $0) }
    }
    @ObservationIgnored private var building: [String: Task<Void, Never>] = [:]

    /// Each show by itself, and of each the latest counts. Changes what the server has, and says whether it did; what's new for this
    /// device is taken over with `take`, once the server has the rest.
    func exchange(_ theirs: inout [String: SettingsSync.Entry]) -> (gives: Bool, takes: [String: SettingsSync.Entry]) {
        var gives = false, takes: [String: SettingsSync.Entry] = [:], room = ShuffleCode.mostOfAll
        let old = Date().timeIntervalSince1970 - 60 * 86_400
        for (name, one) in theirs where name.hasPrefix(Self.mark) {
            let key = String(name.dropFirst(Self.mark.count)), mine = entries[key]?.at ?? ended[key] ?? 0
            if one.value == nil, one.at < old { theirs[name] = nil; gives = true }
            else if one.at > mine { if one.value != nil || entries[key] != nil { takes[key] = one }; room -= Self.size(one) }
        }
        for (key, e) in entries.sorted(by: { $0.value.at > $1.value.at }) where takes[key] == nil {
            // From before it was shared.
            if e.code == nil, let kept = read(e.session) { entries[key]?.code = Self.code(kept) }
            var value: [String: Any]?
            if let code = entries[key]?.code, code.count <= room {
                value = ["c": code, "id": e.id, "over": e.over, "whole": e.whole]
                value!["server"] = e.server; value!["season"] = e.season; value!["index"] = e.index
                room -= code.count
            }
            let now = theirs[Self.mark + key]
            // Too big to go along: what the others have of it is out of date, though.
            if now.map({ $0.at < e.at }) ?? (value != nil) { theirs[Self.mark + key] = SettingsSync.Entry(at: e.at, value: value); gives = true }
        }
        for (key, at) in ended where entries[key] == nil { if let now = theirs[Self.mark + key], now.at < at { theirs[Self.mark + key] = SettingsSync.Entry(at: at, value: nil); gives = true } }
        return (gives, takes)
    }
    private static func size(_ one: SettingsSync.Entry) -> Int { ((one.value as? [String: Any])?["c"] as? Data)?.count ?? 0 }
    static func without(_ theirs: [String: SettingsSync.Entry]) -> [String: SettingsSync.Entry] { theirs.filter { !$0.key.hasPrefix(mark) } }

    func take(_ takes: [String: SettingsSync.Entry]) {
        for (key, one) in takes where one.at > entries[key]?.at ?? ended[key] ?? 0 {
            guard let d = one.value as? [String: Any], let code = d["c"] as? Data, let id = d["id"] as? String,
                  let told = try? PropertyListSerialization.propertyList(from: code, format: nil) as? [String: Any], let session = told["session"] as? String else {
                let was = entries[key]?.session
                building[key]?.cancel(); building[key] = nil
                drop(key, at: one.at)
                if let was { PlayerModel.shared.shuffleEnded(was) }
                if AppInfo.isDriven { print("SHUFFLE ended elsewhere: \(key)") }
                continue
            }
            if let was = entries[key]?.session, was != session { write(nil, was) }
            ended[key] = nil
            entries[key] = Entry(session: session, server: d["server"] as? String, id: id, season: d["season"] as? Int, index: d["index"] as? Int, over: d["over"] as? Bool ?? false, whole: d["whole"] as? Bool ?? false, at: one.at, code: code)
            // What's in its file is from before.
            behind.insert(session)
        }
        if !takes.isEmpty { save(tells: false); LibraryStore.shared.progressMoved() }
        complete()
    }
    /// Told by another device, but not put together here yet. Kept over a restart by there being no file.
    @ObservationIgnored private var behind: Set<String> = []
    @ObservationIgnored private var triedAt: [String: Date] = [:]
    /// Puts together what came, or what couldn't be last time because its server didn't answer.
    func complete() {
        for (key, e) in entries where building[key] == nil && (behind.contains(e.session) || latest?.session != e.session && !FileManager.default.fileExists(atPath: file(e.session).path)) {
            guard let code = e.code, Date().timeIntervalSince(triedAt[key] ?? .distantPast) > 20 || behind.contains(e.session) && triedAt[key].map({ $0.timeIntervalSince1970 < e.at }) ?? true,
                  let told = try? PropertyListSerialization.propertyList(from: code, format: nil) as? [String: Any] else { continue }
            triedAt[key] = Date()
            building[key] = Task {
                let kept = await ShuffleCode.unpack(told)
                guard !Task.isCancelled else { return }
                building[key] = nil
                guard let kept, let now = entries[key], now.session == e.session else { return }
                // Meanwhile it went on over there, or here.
                guard now.at == e.at else { if behind.contains(now.session) { complete() }; return }
                behind.remove(e.session)
                write(kept, e.session)
                if AppInfo.isDriven { print("SHUFFLE came along: \(kept.title) left \(kept.left.count) next \(kept.upcoming?.episodeLabel ?? kept.upcoming?.title ?? "-") at \(e.id) over \(e.over)") }
                await PlayerModel.shared.shuffleArrived(kept, over: e.over)
            }
        }
    }

    // MARK: Going on

    private func entry(for item: Item) -> Entry? {
        guard let key = key(item), let e = entries[key] else { return nil }
        // Gone from Continue Watching by its age, it's no longer what you're in the middle of.
        let days = ContinueWatching.shared.days
        return days > 0 && e.at < Date().timeIntervalSince1970 - Double(days) * 86_400 ? nil : e
    }
    /// This one goes on with the shuffle it was in.
    func holds(_ item: Item) -> Bool {
        guard let e = entry(for: item) else { return false }
        return e.whole ? item.kind == .show || !Order.isSpecial(item) : e.place == item.id
    }
    func shuffle(for item: Item) -> Shuffle? {
        guard holds(item), let e = entry(for: item),
              !behind.contains(e.session), let kept = read(e.session) else { return nil }
        let found = Shuffle(kept)
        // Of one season: the others aren't part of it.
        if found.scope == .season, item.parentIndex != kept.pool.first?.parentIndex { return nil }
        return found
    }

    /// For tests.
    var told: [String] { entries.map { "\($0.key) at \($0.value.id) over \($0.value.over) code \($0.value.code?.count ?? -1) of \(read($0.value.session)?.pool.count ?? -1) left \(read($0.value.session)?.left.count ?? -1)" }.sorted() + ["ended \(ended.keys.sorted())"] }

    /// The id of the episode you're at in this one's show.
    func next(of item: Item) -> String? { entry(for: item).flatMap { $0.whole ? $0.place : nil } }
    func place(in line: [Item]) -> Item? {
        guard let first = line.first, let e = entry(for: first), e.whole, let one = line.first(where: { $0.id == e.place }) ?? line.first(where: { $0.server != e.server && $0.index != nil && $0.index == e.index && $0.parentIndex == e.season }), !Self.isPast(one, e) else { return nil }
        // Began another one since, perhaps on another device: that's where you are.
        if let begun = line.filter({ $0.progress != nil }).max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }), Double(begun.lastViewedAt ?? 0) >= e.at + 60 { return begun }
        return dressed(one) ?? one
    }
    /// It's next, and hasn't been begun since: from its start then, wherever you once stopped in it.
    func isNew(_ item: Item) -> Bool { entry(for: item).map { $0.over && $0.place == item.id && Double(item.lastViewedAt ?? 0) <= $0.at + 60 } ?? false }
    /// Seen to its end since, somewhere else.
    private static func isPast(_ item: Item, _ e: Entry) -> Bool { item.isWatched && item.progress == nil && Double(item.lastViewedAt ?? 0) > e.at + 60 }

    /// Where you are in each of them, for Continue Watching: a server would go on with the next in order.
    func items() async -> [Item] {
        var found: [Item] = []
        await withTaskGroup(of: Item?.self) { group in
            for e in entries.values where e.whole {
                guard let client = LibraryStore.shared.client(e.server) else { continue }
                group.addTask { try? await client.item(e.id) }
            }
            for await one in group { if let one, let e = entry(for: one), !Self.isPast(one, e) { found.append(one) } }
        }
        return found.map { dressed($0) ?? $0 }
    }
    /// As it's shown there: not begun, and in its place by when you last watched.
    func dressed(_ item: Item) -> Item? {
        guard item.kind == .episode, item.progress == nil || isNew(item), let e = entry(for: item), e.whole, e.place == item.id, !Self.isPast(item, e) else { return nil }
        var item = item
        item.viewCount = 0
        item.viewOffset = nil
        item.lastViewedAt = Int(e.at)
        return item
    }
}

extension Shuffle {
    /// All of it, small enough to be written with every episode.
    struct Kept: Codable, Sendable {
        var session: String, title: String, scope: String, onlyUnwatched: Bool
        var pool: [Item], left: [String], past: [Item], at: Int, played: [String], upcoming: Item?
    }
    /// What a list needs: not who's in it, nor what the file is like.
    static func slim(_ item: Item) -> Item {
        var item = item
        item.cast = []; item.media = []; item.markers = []; item.chapters = []; item.genres = []; item.directors = []; item.writers = []; item.countries = []
        item.duration = item.duration ?? 0
        return item
    }
}
