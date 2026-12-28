import Foundation

/// A rate the server converts to, with the picture size that suits it.
struct Rung: Hashable, Sendable, Identifiable {
    /// kbit/s
    let kbps: Int
    let height: Int
    /// Not converted at all: the server sends the original's picture and sound repackaged, because it won't hand out the file itself.
    /// `kbps` is then the original's rate.
    var copies = false
    var id: Int { copies ? -1 : kbps }
    var width: Int { height * 16 / 9 }
    /// kbit/s for the sound that goes with it: on a poor connection every bit counts, and speech stays clear at 96.
    static func audioKbps(for video: Int) -> Int { video >= 4000 ? 384 : video >= 1000 ? 192 : 96 }
    /// Picture and sound together: what the connection has to carry.
    var totalKbps: Int { kbps + Rung.audioKbps(for: kbps) }
    var label: String { copies ? L("Original · \(Rung.rate(kbps))") : "\(height >= 2160 ? "4K" : "\(height)p") · \(Rung.rate(kbps))" }
    static func rate(_ kbps: Int) -> String { kbps >= 1_000_000 ? String(format: "%.1f Gbps", Double(kbps) / 1_000_000) : kbps >= 1000 ? (kbps % 1000 == 0 ? "\(kbps / 1000) Mbps" : String(format: "%.1f Mbps", Double(kbps) / 1000)) : "\(kbps) kbps" }

    static let ladder: [Rung] = [
        Rung(kbps: 40000, height: 2160), Rung(kbps: 20000, height: 2160), Rung(kbps: 20000, height: 1080), Rung(kbps: 12000, height: 1080),
        Rung(kbps: 8000, height: 1080), Rung(kbps: 5000, height: 720), Rung(kbps: 4000, height: 720), Rung(kbps: 3000, height: 720),
        Rung(kbps: 2000, height: 720), Rung(kbps: 1500, height: 576), Rung(kbps: 1000, height: 480), Rung(kbps: 720, height: 480), Rung(kbps: 400, height: 360),
        // For trains and hotel wifi: still the film, never a spinner.
        Rung(kbps: 220, height: 270),
    ]

    /// The steps that make sense for a file: below its own rate and size.
    static func steps(for media: Media?, converting: Bool = false) -> [Rung] {
        // A file that has to be converted anyway may get more than its own rate: H.264 needs about twice what AV1 or VP9 do for the
        // same picture, and a starved conversion of a small file looks worse. Plex makes 1080p only from 8 Mbps up, so a 1080p file can always reach that.
        // Wide films are less tall: 1920 × 800 is 1080p all the same.
        let height = media.map { max($0.height ?? 0, ($0.width ?? 0) * 9 / 16) }.flatMap { $0 > 0 ? $0 : nil } ?? 2160
        let own = converting ? max((media?.bitrate ?? 100_000) * 5 / 2, height >= 1000 ? 8001 : 1500) : media?.bitrate ?? 100_000
        var seen = Set<Int>()
        return ladder.filter { rung in
            guard rung.kbps < own, rung.height <= max(height, 360) || rung.height <= 480 else { return false }
            return seen.insert(rung.kbps).inserted
        }
    }
}

/// How good the picture may be: the original whenever the connection carries it, or a limit.
enum QualityMode: Hashable, Sendable, Identifiable, Codable {
    case automatic
    /// Never converted, unless the Mac can't play the file.
    case original
    case limit(kbps: Int)

    var id: String { switch self { case .automatic: "auto"; case .original: "original"; case .limit(let k): "\(k)" } }
    var title: String {
        switch self {
        case .automatic: L("Automatic")
        case .original: L("Original")
        case .limit(let kbps): QualityMode.feel(kbps)
        }
    }
    var cap: Int? { if case .limit(let k) = self { k } else { nil } }

    static let limits = [20000, 12000, 8000, 4000, 2000, 1000]

    /// The rate in words anyone can read: how good, and what it costs.
    static func feel(_ kbps: Int) -> String {
        switch kbps {
        case 30000...: L("Extremely High")
        case 16000...: L("Very High")
        case 10000...: L("High")
        case 6000...: L("Good")
        case 3000...: L("Medium")
        case 1500...: L("Low")
        default: L("Very Low")
        }
    }
    /// Roughly what an hour takes: "about 3.6 GB an hour", "about 450 MB an hour".
    static func perHour(_ kbps: Int) -> String {
        let mb = megabytes(kbps)
        return mb >= 1000 ? L("about \(String(format: "%.1f", mb / 1000)) GB an hour") : L("about \(Int((mb / 50).rounded() * 50)) MB an hour")
    }
    /// The same for a menu beside its title, where there's little room: "3.6 GB/h".
    static func amount(_ kbps: Int) -> String {
        let mb = megabytes(kbps)
        return mb >= 1000 ? String(format: "%.1f GB/h", mb / 1000) : "\(Int((mb / 50).rounded() * 50)) MB/h"
    }
    private static func megabytes(_ kbps: Int) -> Double { Double(kbps + Rung.audioKbps(for: kbps)) * 3600 / 8 / 1000 }
    /// "High · 12 Mbps · about 5.6 GB an hour"
    static func described(_ kbps: Int) -> String { "\(feel(kbps)) · \(Rung.rate(kbps)) · \(perHour(kbps))" }

    static func setting(_ key: String) -> QualityMode {
        switch UserDefaults.standard.string(forKey: key) ?? "auto" {
        case "auto": .automatic
        case "original": .original
        case let raw: Int(raw).map { .limit(kbps: $0) } ?? .automatic
        }
    }
    static func save(_ mode: QualityMode, _ key: String) { UserDefaults.standard.set(mode.id, forKey: key) }
}
