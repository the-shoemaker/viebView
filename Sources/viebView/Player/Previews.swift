import CoreGraphics
import Foundation
import ImageIO

/// Little pictures along the timeline, for scrubbing: Plex's BIF file or Jellyfin's tile sheets, loaded once in the background.
final class Previews: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Data] = []
    private var interval = 10.0
    private var sheets: [Int: CGImage] = [:]
    private var tiles: (columns: Int, rows: Int, width: Int, height: Int)?
    private var decoded: [Int: CGImage] = [:]
    private var order: [Int] = []
    /// A film in several files: each one's own, and where it begins.
    private var joined: [(start: Double, own: Previews)] = []

    private init() {}
    convenience init(joining all: [(Double, Previews)]) { self.init(); joined = all.map { ($0.0, $0.1) } }
    private func own(_ seconds: Double) -> (Previews, Double)? { joined.last { $0.start <= seconds }.map { ($0.own, seconds - $0.start) } }

    static func load(_ source: PreviewSource, headers: [String: String]) async -> Previews? {
        let previews = Previews()
        switch source {
        case .bif(let url):
            guard let data = try? await HTTP.data("GET", url, headers: headers, timeout: 30), previews.readBIF(data) else { return nil }
        case let .tiles(urls, interval, columns, rows, width, height):
            previews.interval = interval
            previews.tiles = (columns, rows, width, height)
            // The first sheet now, the others as they come.
            for (i, url) in urls.enumerated() {
                guard let data = try? await HTTP.data("GET", url, headers: headers, timeout: 30),
                      let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
                previews.lock.withLock { previews.sheets[i] = image }
            }
            if previews.lock.withLock({ previews.sheets.isEmpty }) { return nil }
        }
        return previews
    }

    /// "\x89BIF\r\n\x1a\n", version, count, interval in ms, then (index, offset) pairs.
    private func readBIF(_ data: Data) -> Bool {
        guard data.count > 64, data.prefix(8) == Data([0x89, 0x42, 0x49, 0x46, 0x0d, 0x0a, 0x1a, 0x0a]) else { return false }
        func u32(_ at: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) } }
        let count = u32(12)
        let ms = u32(16)
        interval = ms > 0 ? Double(ms) / 1000 : 10
        var offsets: [Int] = []
        for i in 0...count {
            let at = 64 + i * 8
            guard at + 8 <= data.count else { break }
            offsets.append(u32(at + 4))
        }
        var found: [Data] = []
        for i in 0..<max(0, offsets.count - 1) {
            let a = offsets[i], b = offsets[i + 1]
            guard a < b, b <= data.count else { continue }
            found.append(data.subdata(in: a..<b))
        }
        frames = found
        return !found.isEmpty
    }

    /// The picture for a moment of the film.
    func image(at seconds: Double) -> CGImage? {
        if !joined.isEmpty { return own(seconds).flatMap { $0.0.image(at: $0.1) } }
        let index = max(0, Int(seconds / interval))
        return lock.withLock {
            if let tiles {
                let per = tiles.columns * tiles.rows
                guard let sheet = sheets[index / per] else { return nil }
                let n = index % per
                let rect = CGRect(x: (n % tiles.columns) * tiles.width, y: (n / tiles.columns) * tiles.height, width: tiles.width, height: tiles.height)
                return sheet.cropping(to: rect)
            }
            guard !frames.isEmpty else { return nil }
            let i = min(index, frames.count - 1)
            if let image = decoded[i] { return image }
            guard let source = CGImageSourceCreateWithData(frames[i] as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            decoded[i] = image
            order.append(i)
            if order.count > 120 { decoded[order.removeFirst()] = nil }
            return image
        }
    }

    /// How far apart the pictures are; `nil` for a film in several files.
    var spacing: Double? { joined.isEmpty ? lock.withLock { interval } : nil }

    /// How far off the picture for that moment is, at most.
    func off(at seconds: Double) -> Double { if let (own, at) = own(seconds) { return own.off(at: at) }; return interval > 0 ? seconds.truncatingRemainder(dividingBy: interval) : 0 }

    var aspect: CGFloat {
        if let first = joined.first { return first.own.aspect }
        if let tiles { return CGFloat(tiles.width) / CGFloat(max(tiles.height, 1)) }
        guard let first = image(at: 0) else { return 16 / 9 }
        return CGFloat(first.width) / CGFloat(max(first.height, 1))
    }
}
