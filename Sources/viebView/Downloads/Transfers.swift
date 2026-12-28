import Foundation

/// The system's own downloader: it goes on while the app is in the background or closed. Every piece of a file is a transfer of its own.
/// Its callbacks arrive on a queue of their own.
final class Transfers: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Event: Sendable {
        /// Bytes of the pieces on their way, by download.
        case progress([String: Int64])
        case arrived(String, piece: Int)
        /// `status`: what the server said, if it said anything.
        case failed(String, piece: Int, why: String, status: Int?)
        case allDelivered
    }
    var onEvent: (@Sendable (Event) -> Void)?
    #if os(macOS)
    static let identifier = "ch.nsbmedia.viebview.downloads" + (AppInfo.isDemo ? ".demo" : "")
    #else
    static let identifier = "app.glassfin.downloads" + (AppInfo.isDemo ? ".demo" : "")
    #endif
    /// iOS wakes the app with this once everything has arrived, and wants to hear back.
    @MainActor static var woken: (() -> Void)?

    /// `base`: the server's address. Another network, another address: those on the old one are begun anew.
    struct Label: Codable, Hashable { var id: String; var piece: Int; var folder: String; var bytes: Int64; var whole: Bool; var base: String }

    private let lock = NSLock()
    private var onWay: [Label: Int64] = [:]
    private var reported = Date.distantPast
    /// Ended on purpose: nothing to tell.
    private var quiet: Set<Int> = []
    private var session: URLSession!

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 14 * 24 * 3600
        config.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    private func label(_ task: URLSessionTask) -> Label? { task.taskDescription.flatMap { try? JSONDecoder().decode(Label.self, from: Data($0.utf8)) } }

    func start(_ request: URLRequest, _ label: Label) {
        let task = session.downloadTask(with: request)
        task.taskDescription = (try? JSONEncoder().encode(label)).map { String(decoding: $0, as: UTF8.self) }
        task.countOfBytesClientExpectsToReceive = label.bytes
        task.resume()
    }

    /// What is on its way, each piece once. Those nobody wants any more, or twice, are ended.
    func sort(wanted: @Sendable (Label) -> Bool) async -> Set<Label> {
        var kept = Set<Label>()
        for task in await session.allTasks.sorted(by: { $0.countOfBytesReceived > $1.countOfBytesReceived }) where task.state == .running || task.state == .suspended {
            if let label = label(task), wanted(label), kept.insert(label).inserted { continue }
            _ = lock.withLock { quiet.insert(task.taskIdentifier) }
            task.cancel()
        }
        return kept
    }

    /// Nil: everything.
    func stop(_ ids: Set<String>?) async {
        if ids?.isEmpty == true { return }
        for task in await session.allTasks {
            guard let label = label(task), ids?.contains(label.id) ?? true else { continue }
            lock.withLock { quiet.insert(task.taskIdentifier); onWay[label] = nil }
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let label = label(downloadTask) else { return }
        // The whole file instead of the piece asked for: that would fetch it all, again and again.
        if !label.whole, let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, status == 200 {
            _ = lock.withLock { quiet.insert(downloadTask.taskIdentifier) }
            downloadTask.cancel()
            onEvent?(.failed(label.id, piece: label.piece, why: L("The server doesn’t send parts of files."), status: 200))
            return
        }
        let news: [String: Int64]? = lock.withLock {
            onWay[label] = totalBytesWritten
            guard Date().timeIntervalSince(reported) > 0.4 else { return nil }
            reported = Date()
            return onWay.reduce(into: [:]) { $0[$1.key.id, default: 0] += $1.value }
        }
        if let news { onEvent?(.progress(news)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let label = label(downloadTask), let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 206 || label.whole && http.statusCode == 200,
              // An error page or half a piece isn't one.
              DownloadFiles.size(location) == label.bytes else { return }
        let folder = DownloadFiles.directory.appendingPathComponent(label.folder, isDirectory: true)
        // Removed meanwhile: then it's not wanted.
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let target = folder.appendingPathComponent(DownloadFiles.piece(label.piece))
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.moveItem(at: location, to: target)) != nil else { return }
        DownloadFiles.unlock(target)
        lock.withLock { quiet.insert(downloadTask.taskIdentifier); onWay[label] = nil }
        onEvent?(.arrived(label.id, piece: label.piece))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let label = label(task) else { return }
        let silent = lock.withLock { onWay[label] = nil; return quiet.remove(task.taskIdentifier) != nil }
        if silent { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        // Not handed out like this, but perhaps the other way: the next try asks for it so.
        if let status, status >= 400, ![401, 408, 429, 502, 503, 504].contains(status), let url = task.originalRequest?.url, PartAccess.back(from: url) == nil, status == 500 { _ = PartAccess.other(for: url) }
        if let error { onEvent?(.failed(label.id, piece: label.piece, why: error.localizedDescription, status: nil)) }
        else { onEvent?(.failed(label.id, piece: label.piece, why: status.map { (200..<300).contains($0) ? L("A piece didn’t arrive completely.") : L("The server answered with error \($0).") } ?? L("The server didn’t answer."), status: status)) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onEvent?(.allDelivered)
        Task { @MainActor in
            // After the list has been written.
            try? await Task.sleep(for: .milliseconds(800))
            Self.woken?(); Self.woken = nil
        }
    }
}

/// Fetches a smaller version as the server makes it, stretch by stretch into files. Broken off, the next try goes on where this one ended.
struct ConversionSaver: Sendable {
    enum Failure: LocalizedError {
        case refused(Int), ended, unreadable
        var errorDescription: String? {
            switch self {
            case .refused(let status): L("The server wouldn’t convert it (\(status)).")
            case .ended: L("The server ended the conversion.")
            case .unreadable: L("What the server sent couldn’t be read.")
            }
        }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()
    let url: URL
    let headers: [String: String]
    let file: URL
    let mobileData: Bool

    private func fetch(_ url: URL, timeout: Double = 60) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.allowsExpensiveNetworkAccess = mobileData
        request.allowsConstrainedNetworkAccess = mobileData
        // A piece may take a moment to be made; a line may drop for one.
        var tries = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await Self.session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status) { return data }
                tries += 1
                if tries > (status == 404 ? 12 : 4) { throw status == 404 || status == 410 ? Failure.ended : Failure.refused(status) }
            } catch let error as URLError where error.code != .cancelled {
                tries += 1
                if tries > 4 { throw error }
            }
            try await Task.sleep(for: .milliseconds(min(500 * tries, 3000)))
        }
    }

    private func playlist(_ url: URL) async throws -> (segments: [(URL, Double)], ended: Bool, at: URL) {
        let lines = String(decoding: try await fetch(url, timeout: 30), as: UTF8.self).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if let i = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }), let next = lines[(i + 1)...].first(where: { !$0.hasPrefix("#") && !$0.isEmpty }), let variant = URL(string: next, relativeTo: url)?.absoluteURL {
            return try await playlist(variant)
        }
        var segments: [(URL, Double)] = [], length = 0.0
        for line in lines {
            // MP4 pieces (HEVC comes that way) need the beginning they share.
            if line.hasPrefix("#EXT-X-MAP:"), segments.isEmpty, let from = line.range(of: "URI=\""), let to = line[from.upperBound...].firstIndex(of: "\""), let first = URL(string: String(line[from.upperBound..<to]), relativeTo: url)?.absoluteURL { segments.append((first, 0)) }
            if line.hasPrefix("#EXTINF:") { length = Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0 }
            else if !line.hasPrefix("#"), !line.isEmpty, let segment = URL(string: line, relativeTo: url)?.absoluteURL { segments.append((segment, length)) }
        }
        return (segments, lines.contains("#EXT-X-ENDLIST"), url)
    }

    /// Until the end of the conversion. `step` hears after every piece: seconds and bytes written so far.
    func run(_ step: @Sendable (Double, Int64) async -> Void) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        DownloadFiles.unlock(file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var done = 0, seconds = 0.0, bytes: Int64 = 0, variant = url
        while true {
            let list = try await playlist(variant)
            variant = list.at
            for (segment, length) in list.segments.dropFirst(done) {
                let data = try await fetch(segment)
                try handle.write(contentsOf: data)
                done += 1; seconds += length; bytes += Int64(data.count)
                await step(seconds, bytes)
            }
            if list.ended { return }
            try await Task.sleep(for: .seconds(1))
        }
    }
}
