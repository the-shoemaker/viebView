import Foundation

/// How big a download may be.
enum DownloadQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case original, high, good, small, tiny
    var id: String { rawValue }
    /// What the server is asked to make. Nil: the file as it is.
    var rung: Rung? {
        switch self {
        case .original: nil
        case .high: Rung(kbps: 8000, height: 1080)
        case .good: Rung(kbps: 4000, height: 720)
        case .small: Rung(kbps: 2000, height: 720)
        case .tiny: Rung(kbps: 1000, height: 480)
        }
    }
    var title: String {
        switch self {
        case .original: L("Original")
        case .high: L("High")
        case .good: L("Good")
        case .small: L("Small")
        case .tiny: L("Smallest")
        }
    }
    var detail: String {
        guard let rung else { return L("The server’s file, untouched") }
        return "\(rung.height)p, \(QualityMode.amount(rung.kbps))"
    }
    static var chosen: DownloadQuality { DownloadQuality(rawValue: UserDefaults.standard.string(forKey: "downloadQuality") ?? "") ?? .original }

    /// Whether the server has to make a smaller version of this one. A file that's hardly larger is taken as it is: converting it
    /// would cost quality and save next to nothing.
    func converts(_ media: Media, seconds: Double) -> Bool {
        guard let rung else { return false }
        let own = media.bitrate ?? media.part?.size.map { seconds > 0 ? Int(Double($0) * 8 / 1000 / seconds) : 0 } ?? 0
        return own == 0 || Double(own) > Double(rung.totalKbps) * 1.2
    }
    /// Bytes it will roughly take.
    func estimate(_ media: Media, seconds: Double) -> Int64 {
        guard converts(media, seconds: seconds), let rung else { return media.part?.size ?? Int64(Double(media.bitrate ?? 8000) * 125 * seconds) }
        return Int64(Double(rung.totalKbps) * 125 * seconds)
    }
}

/// One film or episode on this device, or on its way here.
struct Download: Codable, Identifiable, Equatable {
    enum State: Codable, Equatable { case waiting, done, failed(String) }
    /// A stretch of a conversion. Broken off, the next one goes on where it ended.
    struct Stretch: Codable, Equatable { var file: String; var offset: Double; var seconds: Double; var bytes: Int64 }
    struct SavedPreviews: Codable, Equatable { var isBIF: Bool; var files: [String]; var interval = 0.0, columns = 0, rows = 0, width = 0, height = 0 }

    /// Whose idea it was. What a show or Continue Watching brought may go again by itself; what you picked stays until you say so.
    enum Origin: Codable, Equatable { case picked, pack(String), auto }

    // Anything added here later has to be optional, or lists from before can't be read.
    var item: Item
    var origin = Origin.picked
    var quality: DownloadQuality
    /// The server was asked what there is to fetch; until then only the title is known.
    var isPrepared = false
    /// Pictures, subtitles and the like are here too.
    var hasCompanions = false
    /// The server makes a smaller version; otherwise its file is fetched in pieces.
    var converts: Bool
    /// Which version of the film.
    var mediaID: String
    /// What the smaller version is spoken in, and the subtitles drawn into it because they can't come along any other way.
    var audio: Stream?
    var burn: Stream?
    /// The server makes it in HEVC, with that much less for the same picture.
    var hevc: Bool?
    /// kbit/s asked for.
    var kbps: Int { let k = quality.rung?.kbps ?? 4000; return hevc == true ? k * 6 / 10 : k }
    var folder: String
    /// Bytes; an estimate for conversions until they're done.
    var total: Int64
    var pieceSize: Int64 = DownloadFiles.pieceSize
    var got: Set<Int> = []
    var stretches: [Stretch] = []
    /// What plays: made from the stretches of a conversion. Nil for a file in pieces.
    var file: String?
    /// How the smaller version is made up. Nil: like the server's.
    var local: Media?
    /// The files of subtitles that lie beside the video, by their stream.
    var subtitles: [String: String] = [:]
    var previews: SavedPreviews?
    var state = State.waiting
    var added = Date()
    var finished: Date?
    /// When it was seen to the end, here or anywhere.
    var watched: Date?
    /// Who downloaded it. What they've seen decides when it goes, not what anyone else has. Nil: the first person.
    var owner: String?
    /// How far the others got: `item` always says it of whoever is watching.
    struct Place: Codable, Equatable { var offset: Double?; var count: Int?; var at: Int? }
    var others: [String: Place]?

    var id: String { item.id }
    var isDone: Bool { state == .done }
    var problem: String? { if case .failed(let why) = state { why } else { nil } }
    var pieceCount: Int { converts ? 0 : Int((max(total, 1) + pieceSize - 1) / pieceSize) }
    func range(of piece: Int) -> Range<Int64> { Int64(piece) * pieceSize..<min(total, Int64(piece + 1) * pieceSize) }
    var directory: URL { DownloadFiles.directory.appendingPathComponent(folder, isDirectory: true) }
    /// Seconds of the conversion that are here.
    var secondsDone: Double { stretches.reduce(0) { $0 + $1.seconds } }
    /// The film's length.
    var length: Double { (local?.duration ?? item.media.first { $0.id == mediaID }?.duration ?? item.duration ?? 0) / 1000 }
    /// Bytes here, not counting what's arriving right now.
    var bytes: Int64 {
        if isDone { return total }
        return converts ? stretches.reduce(0) { $0 + $1.bytes } : got.reduce(0) { $0 + Int64(range(of: $1).count) }
    }
    /// The version to play from here.
    var media: Media? { local ?? item.media.first { $0.id == mediaID } ?? item.media.first }
}

/// Where everything is. Safe to ask from any thread.
enum DownloadFiles {
    static let directory = Storage.folder("Downloads")
    static let pictures = Storage.folder("Downloads/Pictures")
    static let list = directory.appendingPathComponent("downloads.json")
    /// A connection that drops costs one of these at most, whatever happens: each is a transfer of its own, and stays once it's here.
    static let pieceSize: Int64 = (ProcessInfo.processInfo.environment["VIEBVIEW_PIECE"].flatMap { Int64($0) } ?? 64 << 10) << 10

    static func piece(_ n: Int) -> String { String(format: "p%05d", n) }

    static func size(_ url: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value }

    /// Readable while the phone is locked: downloads go on then, and so does a film's sound.
    static func unlock(_ url: URL) {
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    /// The system keeps what's left of cancelled transfers for good.
    static func removeLeftovers() {
        guard let id = Bundle.main.bundleIdentifier, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let folder = caches.appendingPathComponent("com.apple.nsurlsessiond/Downloads/\(id)")
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where url.lastPathComponent.hasPrefix("CFNetworkDownload_") {
            guard let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed.timeIntervalSinceNow < -3600 else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Pictures

    /// Pictures are known as "server|/path#shape"; every size of one is made from the same file.
    static func pictureName(_ key: String) -> String { Storage.fileName(key.replacingOccurrences(of: "#wide", with: "").replacingOccurrences(of: "#square", with: "")) }
    static func picture(_ key: String) -> Data? { try? Data(contentsOf: pictures.appendingPathComponent(pictureName(key))) }
    static func hasPicture(_ key: String) -> Bool { FileManager.default.fileExists(atPath: pictures.appendingPathComponent(pictureName(key)).path) }
    static func keepPictures(_ wanted: Set<String>) {
        let names = Set(wanted.map(pictureName))
        for url in (try? FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? [] where !names.contains(url.lastPathComponent) { try? FileManager.default.removeItem(at: url) }
    }
}

/// A file that lies here in pieces, read as if it were one. The pieces are never joined: that would take the room of the film twice.
final class PiecedFile: ByteSource, @unchecked Sendable {
    private let folder: URL, pieceSize: Int64, total: Int64
    private var position: Int64 = 0
    private var open: (piece: Int, handle: FileHandle)?

    init?(_ download: Download) {
        folder = download.directory; pieceSize = download.pieceSize; total = download.total
        guard total > 0, FileManager.default.fileExists(atPath: folder.appendingPathComponent(DownloadFiles.piece(0)).path) else { return nil }
    }
    deinit { try? open?.handle.close() }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        guard position < total else { return 0 }
        let piece = Int(position / pieceSize)
        if open?.piece != piece {
            try? open?.handle.close()
            open = (try? FileHandle(forReadingFrom: folder.appendingPathComponent(DownloadFiles.piece(piece)))).map { (piece, $0) }
        }
        guard let open else { return -1 }
        let within = position - Int64(piece) * pieceSize
        let n = pread(open.handle.fileDescriptor, buffer, min(count, Int(min(pieceSize - within, total - position))), off_t(within))
        guard n > 0 else { return -1 }
        position += Int64(n)
        return n
    }
    func seek(to offset: Int64) -> Int64 { position = max(0, offset); return position }
    func size() -> Int64 { total }
    var failure: String? { nil }
    func interrupt() {}
    func resume() {}
    func cancel() {}
}
