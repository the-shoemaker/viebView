import CryptoKit
import Foundation
import ImageIO

/// Covers on disk, by where they lie on which server and how large: they're there before the server answers, whichever way it's reached
/// this time (at home or from outside), and without it. What wasn't seen for longest goes first.
final class PictureDisk: @unchecked Sendable {
    private let folder: URL
    private static let limit = 500 << 20

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(Bundle.main.bundleIdentifier ?? AppInfo.folder)
        folder = caches.appendingPathComponent("Pictures")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 20) { [folder] in
            // How they were kept until 1.20: by address, so coming home every one was fetched anew.
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("Artwork"))
            Self.trim(folder)
        }
    }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()) }

    func read(_ key: String) -> Data? {
        let file = file(key)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        if let seen = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(seen) > 86400 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
        return data
    }
    func write(_ data: Data, _ key: String) { try? data.write(to: file(key), options: .atomic) }
    func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    private static func trim(_ folder: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }
        var total = all.reduce(0) { $0 + $1.2 }
        guard total > limit else { return }
        all.sort { $0.1 < $1.1 }
        for (url, _, size) in all { try? FileManager.default.removeItem(at: url); total -= size; if total < limit * 4 / 5 { break } }
    }
}

/// Which pictures are fetched next. A few at a time from each server, and what was asked for last comes first: that's what's on the screen now.
/// Covers scrolled past before their turn aren't fetched at all. All asked for at once, those on the screen waited behind hundreds of others,
/// ran out of time and stayed grey.
actor PictureLine {
    private final class Job {
        let key: String, server: String, work: @Sendable () async -> PlatformImage?
        var waiting: [UUID: CheckedContinuation<PlatformImage?, Never>] = [:], isRunning = false, holdsPlace = false
        init(_ key: String, _ server: String, _ work: @escaping @Sendable () async -> PlatformImage?) { self.key = key; self.server = server; self.work = work }
    }
    private var jobs: [String: Job] = [:]
    private var line: [String] = []
    private var running: [String: Int] = [:]
    private static let atOnce = 8

    func fetch(_ key: String, from server: String, _ work: @escaping @Sendable () async -> PlatformImage?) async -> PlatformImage? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { asker in
                guard !Task.isCancelled else { asker.resume(returning: nil); return }
                let job = jobs[key] ?? Job(key, server, work)
                jobs[key] = job
                job.waiting[id] = asker
                if !job.isRunning { line.removeAll { $0 == key }; line.append(key); next() }
            }
        } onCancel: { Task { await self.leave(key, id) } }
    }

    private func leave(_ key: String, _ id: UUID) {
        guard let job = jobs[key], let asker = job.waiting.removeValue(forKey: id) else { return }
        asker.resume(returning: nil)
        if job.waiting.isEmpty, !job.isRunning { jobs[key] = nil; line.removeAll { $0 == key } }
    }

    private func next() {
        var i = line.count - 1
        while i >= 0 {
            guard let job = jobs[line[i]] else { line.remove(at: i); i -= 1; continue }
            if running[job.server, default: 0] < Self.atOnce {
                line.remove(at: i)
                running[job.server, default: 0] += 1
                job.isRunning = true
                job.holdsPlace = true
                // One the server takes ages over doesn't hold up the others.
                Task { try? await Task.sleep(for: .seconds(2)); self.giveUpPlace(job); self.next() }
                Task {
                    let image = await job.work()
                    self.done(job, image)
                }
            }
            i -= 1
        }
    }
    private func giveUpPlace(_ job: Job) {
        guard job.holdsPlace else { return }
        job.holdsPlace = false
        running[job.server, default: 1] -= 1
    }
    private func done(_ job: Job, _ image: PlatformImage?) {
        giveUpPlace(job)
        jobs[job.key] = nil
        for asker in job.waiting.values { asker.resume(returning: image) }
        next()
    }
}

/// When it's worth asking again for what didn't come: a server has turned up, or the connection is back.
@MainActor @Observable final class PictureWave {
    static let shared = PictureWave()
    private(set) var count = 0
    func again() { count += 1 }
}

/// The pictures of a row that come next, loaded before they're swiped to: asked for only once they were on the screen, a quick swipe ran past
/// grey boxes that filled in behind it. The row you're at now goes first, the nearest picture first, and never so many at once that those on
/// the screen would have to wait.
@MainActor final class PicturesAhead {
    static let shared = PicturesAhead()
    struct Wanted { let path: String, size: Int }
    private var rows: [(id: UUID, wanted: [Wanted])] = []
    private var running = 0
    private static let atOnce = 4, ahead = 14, behind = 4

    /// Number `i` of a row has just come onto the screen.
    func reached(_ i: Int, of count: Int, row: UUID, _ picture: (Int) -> Wanted?) {
        rows.removeAll { $0.id == row }
        let near = Array(min(i + 1, count)..<min(i + 1 + Self.ahead, count)) + (max(i - Self.behind, 0)..<i).reversed()
        let wanted = near.compactMap(picture).filter { ImageLoader.shared.cached($0.path, size: $0.size) == nil }
        guard !wanted.isEmpty else { return }
        rows.insert((row, wanted), at: 0)
        next()
    }
    func left(_ row: UUID) { rows.removeAll { $0.id == row } }

    private func next() {
        while running < Self.atOnce, !rows.isEmpty {
            let one = rows[0].wanted.removeFirst()
            if rows[0].wanted.isEmpty { rows.removeFirst() }
            guard ImageLoader.shared.cached(one.path, size: one.size) == nil else { continue }
            running += 1
            Task {
                _ = await ImageLoader.shared.image(one.path, size: one.size)
                running -= 1
                next()
            }
        }
    }
}
