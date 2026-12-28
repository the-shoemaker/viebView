import Foundation

/// Finds things by name, also when they're spelled wrong, best match first.
///
/// All words of all names are kept once. A search first compares its words with those, which is quick even for
/// a big library, and then only adds up the results.
struct NameIndex: Sendable {
    private struct Entry: Sendable { let item: Item; let title: [Int32], artist: [Int32], album: [Int32]; let whole: String; let bonus: Float }
    private struct Word: Sendable { let letters: [Unicode.Scalar]; let sound: String }
    private var entries: [Entry] = []
    private var words: [Word] = []
    var count: Int { entries.count }
    var items: [Item] { entries.map(\.item) }

    init(_ items: [Item]) {
        var known: [String: Int32] = [:]
        var split: [String: [Int32]] = [:]
        func number(_ word: String) -> Int32 {
            if let n = known[word] { return n }
            let n = Int32(words.count)
            known[word] = n
            words.append(Word(letters: Array(word.unicodeScalars), sound: Self.sound(word)))
            return n
        }
        func parts(_ text: String) -> [Int32] {
            if let done = split[text] { return done }
            let names = Self.words(text)
            var all = names.map(number)
            // "AC/DC" is also found as "acdc", "Day Light" as "daylight".
            if names.count > 1, names.count < 5 { all += zip(names, names.dropFirst()).map { number($0 + $1) } }
            split[text] = all
            return all
        }
        entries.reserveCapacity(items.count)
        for item in items {
            var bonus: Float = switch item.kind { case .show: 0.04; case .movie: 0.03; case .collection: 0.02; default: 0 }
            bonus += min(0.05 * log10(1 + Float(item.viewCount ?? item.viewedLeafCount ?? 0)), 0.1)
            let people = (item.directors + item.cast.prefix(4).map(\.name)).joined(separator: " ")
            entries.append(Entry(item: item, title: parts(item.title), artist: (item.originalTitle ?? "").isEmpty ? [] : parts(item.originalTitle!), album: people.isEmpty ? [] : parts(people),
                                 whole: Self.words(item.title).joined(separator: " "), bonus: bonus))
        }
    }

    /// The best first. What fits much worse than that is left out.
    func find(_ text: String, limit: Int = 400) -> [Item] { matches(text, limit: limit).map(\.item) }

    func matches(_ text: String, limit: Int = 400) -> [(item: Item, score: Float)] {
        var asked = Self.words(text)
        guard !asked.isEmpty else { return [] }
        // Little words only count when there's nothing else.
        let small: Set<String> = ["the", "a", "an", "and", "of", "der", "die", "das", "und", "le", "la", "les"]
        let weights = asked.map { asked.count > 1 && small.contains($0) ? Float(0.15) : 1 }
        let whole = asked.joined(separator: " "), joined = asked.joined()
        let open = !(text.last?.isWhitespace ?? true)
        if asked.count > 8 { asked = Array(asked.prefix(8)) }
        let tables = asked.enumerated().map { table($1, open: open && $0 == asked.count - 1) }
        // Two words that are really one.
        let pairs = asked.count > 1 ? zip(asked, asked.dropFirst()).enumerated().map { i, two in table(two.0 + two.1, open: open && i == asked.count - 2) } : []
        let total = zip(asked.indices, weights).map(\.1).reduce(0, +)

        var found: [(Item, Float)] = []
        for entry in entries {
            func best(_ table: [Float]) -> Float {
                var top: Float = 0
                for w in entry.title { top = max(top, table[Int(w)]) }
                for w in entry.artist { top = max(top, table[Int(w)] * 0.9) }
                for w in entry.album { top = max(top, table[Int(w)] * 0.6) }
                return top
            }
            var single = tables.map(best)
            for (i, pair) in pairs.enumerated() { let both = best(pair) * 0.95; if both > 0.5 { single[i] = max(single[i], both); single[i + 1] = max(single[i + 1], both) } }
            var sum: Float = 0, missing: Float = 0
            for (i, x) in single.enumerated() { sum += x * weights[i]; if x < 0.3 { missing += weights[i] } }
            // Every word has to be there; of four or more, one may be wrong altogether.
            guard missing < 0.5 || (asked.count >= 4 && missing <= 1) else { continue }
            var score = sum / total - missing * 0.15
            if entry.whole == whole || entry.whole.replacingOccurrences(of: " ", with: "") == joined { score += 0.5 }
            else if entry.whole.hasPrefix(whole) { score += 0.22 * Float(whole.count) / Float(entry.whole.count) + 0.08 }
            found.append((entry.item, score + entry.bonus))
        }
        guard let top = found.map(\.1).max(), top > 0.4 else { return [] }
        // Next to what you typed exactly, guesses at typos only get in when they're close.
        return found.filter { $0.1 > max(0.42, top * (top >= 0.95 ? 0.62 : 0.55)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.sortKey.localizedStandardCompare($1.0.sortKey) == .orderedAscending }
            .prefix(limit).map { ($0.0, $0.1) }
    }

    /// How well each known word fits the one that was typed, 0…1. `open`: it may not be finished yet.
    private func table(_ word: String, open: Bool) -> [Float] {
        let q = Array(word.unicodeScalars), sound = Self.sound(word), n = q.count
        let allowed = n < 3 ? 0 : n < 5 ? 1 : n < 9 ? 2 : 3
        var rows = [[Int]](repeating: .init(repeating: 0, count: 48), count: 3)
        return words.map { known in
            let w = known.letters, m = w.count
            if q == w { return 1 }
            if m > n, w.starts(with: q) { return n > 1 || open ? 0.72 + 0.22 * Float(n) / Float(m) : 0 }
            guard n > 2, m < 47 else { return 0 }
            if n > 3, known.sound == sound { return 0.82 }
            var best: Float = 0
            if m > n, w.indices.dropLast(n - 1).contains(where: { w[$0] == q[0] && w[$0..<($0 + n)].elementsEqual(q) }) { best = 0.5 }
            guard m >= n - allowed, open || m <= n + allowed else { return best }
            // Letters missing, too many, wrong or swapped. `rows` are the last three lines of the usual table.
            for j in 0...m { rows[0][j] = j }
            var now = 0
            for i in 1...n {
                let last = now, before = (now + 2) % 3
                now = (now + 1) % 3
                rows[now][0] = i
                var least = i
                for j in 1...max(m, 1) where j <= m {
                    var cost = min(rows[last][j] + 1, rows[now][j - 1] + 1, rows[last][j - 1] + (q[i - 1] == w[j - 1] ? 0 : 1))
                    if i > 1, j > 1, q[i - 1] == w[j - 2], q[i - 2] == w[j - 1] { cost = min(cost, rows[before][j - 2] + 1) }
                    rows[now][j] = cost
                    least = min(least, cost)
                }
                if least > allowed { return best }
            }
            let distance = rows[now][m]
            if distance <= allowed, abs(m - n) <= allowed {
                // A wrong first letter is rarer than a wrong one later on.
                // Two mistakes in a short word make another word ("matrix", "maria"): possible, but well behind one.
                best = max(best, 0.9 * (1 - Float(distance) / Float(max(m, n))) - (q[0] == w[0] ? 0 : 0.08) - (distance >= 2 && n < 9 ? 0.12 : 0))
            }
            if open, m > n, n > 3 {
                let begun = rows[now][(n - 1)...min(n + 1, m)].min()!
                if begun < allowed || begun == 1 { best = max(best, 0.74 * (1 - Float(begun) / Float(n))) }
            }
            return best >= 0.4 ? best : 0
        }
    }

    static func words(_ text: String) -> [String] {
        var t = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "$", with: "s")
        t.removeAll { "'’‘`´.".contains($0) }
        let parts = t.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // A name of nothing but signs ("÷", "★") stays as it is.
        return parts.isEmpty ? [t.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty } : parts
    }

    /// Roughly how it sounds: "fisics" and "physics", "kween" and "queen".
    static func sound(_ word: String) -> String {
        // Plain letters, as nearly all are: the same replacements on bytes, without making fifteen strings on the way.
        var bytes = Array(word.utf8)
        if bytes.allSatisfy({ $0 < 128 }) {
            for (a, b) in spellings where bytes.count >= a.count {
                var out: [UInt8] = [], i = 0, hit = false
                while i < bytes.count {
                    if bytes[i] == a[0], i + a.count <= bytes.count, a.count == 1 || bytes[i + 1] == a[1], a.count < 3 || bytes[i + 2] == a[2] {
                        if !hit { hit = true; out.reserveCapacity(bytes.count + 4); out.append(contentsOf: bytes[..<i]) }
                        out.append(contentsOf: b); i += a.count
                    } else { if hit { out.append(bytes[i]) }; i += 1 }
                }
                if hit { bytes = out }
            }
            var out: [UInt8] = []
            for c in bytes where c != out.last && !(c == 104 && !out.isEmpty) { out.append(c) }
            if out.count > 3, out.last == 101 { out.removeLast() }
            return String(decoding: out, as: UTF8.self)
        }
        return soundSlowly(word)
    }
    private static let respelled = [("ph", "f"), ("sch", "s"), ("sh", "s"), ("ck", "k"), ("qu", "kw"), ("wh", "w"), ("x", "ks"), ("c", "k"), ("z", "s"), ("y", "i"), ("v", "f"), ("ee", "i"), ("ea", "i"), ("oo", "u"), ("ou", "u")]
    private static let spellings = respelled.map { (Array($0.0.utf8), Array($0.1.utf8)) }

    /// Any letters at all.
    static func soundSlowly(_ word: String) -> String {
        var t = word
        for (a, b) in respelled { t = t.replacingOccurrences(of: a, with: b) }
        var out = ""
        for c in t where c != out.last && !(c == "h" && !out.isEmpty) { out.append(c) }
        if out.count > 3, out.last == "e" { out.removeLast() }
        return out
    }
}

/// Every film and show of the libraries that are on, so searching them is instant and forgives typos.
@MainActor
enum LibraryIndex {
    private static var made: (revision: Int, index: NameIndex)?
    private static var making: (revision: Int, task: Task<NameIndex, Never>)?

    /// Made away from the main thread: reading every name of a big library there held the page still at the first letter typed.
    static func current() async -> NameIndex {
        let store = LibraryStore.shared, revision = store.libraryRevision
        if let made, made.revision == revision { return made.index }
        if let making, making.revision == revision { return await making.task.value }
        let all = store.shown.flatMap { store.items($0) ?? [] } + store.collections.values.flatMap { $0 }
        let task = Task.detached(priority: .userInitiated) { NameIndex(all) }
        making = (revision, task)
        let index = await task.value
        if making?.revision == revision { made = (revision, index); making = nil }
        return index
    }
}
