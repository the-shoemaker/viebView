import Foundation

/// Anything the demuxer can read from.
protocol ByteSource: AnyObject, Sendable {
    /// Bytes read, 0 at the end, -1 when it failed for good, -2 when interrupted on purpose.
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int
    func seek(to offset: Int64) -> Int64
    /// -1 when unknown (or not seekable).
    func size() -> Int64
    /// Makes a waiting read return -2 at once, until `resume()`.
    func interrupt()
    func resume()
    func cancel()
    /// Why it stopped, if it did.
    var failure: String? { get }
}

/// A Plex server refuses some files as they are ("500 Internal Server Error", whatever part is asked for), though it reads them fine
/// itself and hands the very same ones out as downloads. Which ones, it's only known once it has said no: from then on they're asked for that way.
enum PartAccess {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var refused: Set<String> = []
    private static func isPart(_ url: URL) -> Bool { url.path.contains("/library/parts/") }
    /// The address to ask at.
    static func url(_ url: URL) -> URL { isPart(url) && lock.withLock({ refused.contains(url.path) }) ? asDownload(url) ?? url : url }
    /// Whichever way it's asked for.
    static func plain(_ url: URL) -> URL {
        guard isPart(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.queryItems?.removeAll { $0.name == "download" }
        return parts.url ?? url
    }
    /// Refused there: the other address to try, if there is one.
    static func other(for url: URL) -> URL? {
        guard isPart(url), let other = asDownload(url) else { return nil }
        lock.withLock { _ = refused.insert(url.path) }
        return other
    }
    /// Not that way either: this one is asked for as it is again.
    static func back(from url: URL) -> URL? {
        guard isPart(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.queryItems?.contains(where: { $0.name == "download" }) == true else { return nil }
        parts.queryItems?.removeAll { $0.name == "download" }
        lock.withLock { _ = refused.remove(url.path) }
        return parts.url
    }
    private static func asDownload(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), !(parts.queryItems ?? []).contains(where: { $0.name == "download" }) else { return nil }
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "download", value: "1")]
        return parts.url
    }
}

/// A remote video file you can read like a local one.
///
/// It downloads into a sparse scratch file, as fast as the connection allows but only so far ahead of what's being
/// watched. Reads block until their bytes arrive, jumps start a new range request, and dropped or stalled connections
/// resume where they stopped: the demuxer never notices a hiccup, it just waits. Long behind the playhead, the file gives
/// its space back. A server that stays unreachable ends in an error.
final class NetworkFile: NSObject, ByteSource, URLSessionDataDelegate, @unchecked Sendable {
    /// How long the server may stay silent before giving up.
    static let patience: TimeInterval = AppInfo.isDriven && UserDefaults.standard.double(forKey: "patience") > 0 ? UserDefaults.standard.double(forKey: "patience") : 300

    private var routes: [URL]
    private var headers: [String: String]
    /// How long it has gone without an answer, counted while trying. Not by the clock since the last byte: after a long pause, or with
    /// the phone asleep meanwhile, the very first dropped connection looked like minutes of silence, and it gave up at once.
    private var silence = Silence()
    /// It gave up because nobody answered, not because the server said no.
    private(set) var isLost = false
    private let path: URL
    private let cond = NSCondition()
    private let file: Int32
    private var ranges: [Range<Int64>] = []
    private var total: Int64 = -1
    private(set) var failure: String?
    private var cancelled = false
    private var interrupted = false

    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var cursor: Int64 = 0
    private var attempts = 0
    private var rejections = 0
    private var triedOtherWay = false
    private var busySince: Date?
    private var lastProgress = Date()
    private var supportsRanges = true
    /// Downloading stopped because it's far enough ahead.
    private var resting = false
    private var readPosition: Int64 = 0
    /// For measuring the connection: only while bytes really flow.
    private var windowStart = Date(), windowBytes = 0

    /// How much to load ahead of the reader. Set by the player from the bitrate: minutes, not seconds.
    var ahead: Int64 { get { cond.withLock { aheadLimit } } set { cond.withLock { aheadLimit = max(newValue, 32 << 20); if resting, cursor - readPosition < aheadLimit * 4 / 5 { start(at: cursor) } } } }
    private var aheadLimit: Int64 = 512 << 20
    private static let usualAhead: Int64 = 512 << 20
    private var isHeld = false

    /// Another source takes over: load only what's still needed up to there, so the two don't share the connection.
    /// `holds`: nothing more at all. What's here is played, and the other one gets the whole connection.
    func windDown(keeping bytes: Int64, holds: Bool = false) {
        cond.withLock {
            aheadLimit = max(bytes, 1 << 20)
            if holds { isHeld = true; if task != nil { rest() }; return }
            if task != nil, cursor - readPosition > aheadLimit, readPosition <= cursor { rest() }
        }
    }

    /// The other source didn't come after all: load ahead as usual again.
    func windUp() {
        cond.withLock {
            aheadLimit = Self.usualAhead
            isHeld = false
            if resting, cursor - readPosition < aheadLimit * 4 / 5, total < 0 || cursor < total { start(at: cursor) }
        }
    }
    /// Kept behind the reader for jumping back without the network.
    private let behind: Int64 = 1500 << 20
    private var punchedUntil: Int64 = 0

    /// Everything that's loading right now, for when the network changes.
    private static let live = NSHashTable<NetworkFile>.weakObjects()
    private static let liveLock = NSLock()
    static func wakeAll() { for file in liveLock.withLock({ live.allObjects }) { file.wake() } }

    init(url: URL, others: [URL] = [], headers: [String: String]) {
        routes = [url] + others
        self.headers = headers
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("viebView", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("stream-\(UUID().uuidString)")
        file = open(path.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        // Frees itself if the app dies.
        unlink(path.path)
        super.init()
        connect()
        cond.withLock { start(at: 0) }
        Self.liveLock.withLock { Self.live.add(self) }
    }

    /// Goes on with what another one has loaded, which is over with this. A new one rather than that one again: whoever read it may
    /// still be on the way out. Asks the server for nothing until something's missing.
    init?(goingOn old: NetworkFile, url: URL, headers: [String: String]) {
        old.cancel()
        let left = old.cond.withLock { (fd: old.failure == nil ? dup(old.file) : -1, ranges: old.ranges, total: old.total, punched: old.punchedUntil, asks: old.supportsRanges) }
        file = left.fd; path = old.path; routes = [url]; self.headers = headers
        ranges = left.ranges; total = left.total; punchedUntil = left.punched; supportsRanges = left.asks
        super.init()
        guard file >= 0, total > 0, supportsRanges, !ranges.isEmpty else { return nil }
        resting = true
        connect()
        Self.liveLock.withLock { Self.live.add(self) }
    }

    private func connect() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10 // no bytes for this long = stalled, reconnect
        config.timeoutIntervalForResource = 7 * 24 * 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 2
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    deinit {
        session?.invalidateAndCancel()
        if file >= 0 { close(file) }
    }

    private func wake() {
        cond.withLock {
            guard failure == nil, !cancelled, !resting, Date().timeIntervalSince(lastProgress) > 3 else { return }
            attempts = 0; silence = Silence()
            lastProgress = Date()
            start(at: cursor)
        }
    }

    /// The same file at the server's new address (another network, a VPN): goes on there, keeping what's here.
    func move(to url: URL, headers: [String: String]) {
        cond.withLock {
            guard !cancelled, failure == nil, routes.first != url else { return }
            routes = [url]
            self.headers = headers
            attempts = 0; rejections = 0; busySince = nil; silence = Silence()
            if !resting, total < 0 || cursor < total { start(at: cursor) }
        }
    }

    func cancel() {
        cond.withLock { cancelled = true; task?.cancel(); cond.broadcast() }
        session?.invalidateAndCancel()
    }
    func interrupt() { cond.withLock { interrupted = true; cond.broadcast() } }
    func resume() { cond.withLock { interrupted = false } }

    /// Bytes there are right after where the reader is.
    var bufferedAhead: Int64 {
        cond.withLock { ranges.first { $0.contains(readPosition) }.map { $0.upperBound - readPosition } ?? 0 }
    }
    var length: Int64 { cond.withLock { total } }
    /// Bytes that have come in at all: whether anything still happens.
    var received: Int64 { cond.withLock { receivedBytes } }
    private var receivedBytes: Int64 = 0
    /// Parts of the file that are here, as shares of the whole.
    var loadedShares: [ClosedRange<Double>] {
        cond.withLock {
            guard total > 0 else { return [] }
            return ranges.map { Double($0.lowerBound) / Double(total)...Double($0.upperBound) / Double(total) }
        }
    }
    var isComplete: Bool { cond.withLock { total >= 0 && ranges.count == 1 && ranges[0] == 0..<total } }

    // MARK: Reading (demuxer thread)

    /// Where the reader is, as a share of the file.
    var readShare: Double? { cond.withLock { total > 0 ? Double(readPosition) / Double(total) : nil } }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        cond.lock()
        defer { cond.unlock() }
        while true {
            if cancelled { return -1 }
            if interrupted { return -2 }
            if total >= 0, readPosition >= total { return 0 }
            if let range = ranges.first(where: { $0.contains(readPosition) }) {
                let n = min(Int64(count), range.upperBound - readPosition)
                let got = pread(file, buffer, Int(n), off_t(readPosition))
                guard got > 0 else { return -1 }
                readPosition += Int64(got)
                afterRead()
                return got
            }
            if failure != nil { return -1 }
            // Not there yet. Wait if the download is about to reach it, otherwise fetch it directly.
            let reachable = !resting && task != nil && cursor <= readPosition && readPosition - cursor < 2 << 20
            if !reachable, supportsRanges || readPosition < cursor { start(at: readPosition) }
            cond.wait(until: Date().addingTimeInterval(0.5))
        }
    }

    /// Bytes that are here already, for someone reading along beside the player. 0: not here. Leaves the reader where it is.
    func peek(at offset: Int64, into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        cond.withLock {
            guard !cancelled, let range = ranges.first(where: { $0.contains(offset) }) else { return 0 }
            return max(0, pread(file, buffer, Int(min(Int64(count), range.upperBound - offset)), off_t(offset)))
        }
    }

    /// Where it's loaded from now, for a part of its own. None if the server only sends all of it.
    func request() -> URLRequest? {
        cond.withLock {
            guard !cancelled, supportsRanges, let url = routes.first else { return nil }
            var request = URLRequest(url: url)
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            return request
        }
    }

    private func afterRead() {
        if resting {
            // From the end of what's here in one piece: after a jump, or with a file gone on with, that isn't where it last loaded.
            let edge = ranges.first { $0.contains(readPosition) || $0.upperBound == readPosition }?.upperBound ?? cursor
            if edge - readPosition < aheadLimit * 4 / 5, total < 0 || edge < total { start(at: edge) }
        }
        // Far behind: give the disk space back, in large steps.
        let keep = readPosition - behind
        if keep - punchedUntil > 256 << 20 {
            var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(punchedUntil), fp_length: off_t(keep - punchedUntil))
            if fcntl(file, F_PUNCHHOLE, &hole) == 0 { remove(punchedUntil..<keep) }
            punchedUntil = keep
        }
    }

    func seek(to offset: Int64) -> Int64 {
        cond.withLock {
            readPosition = offset
            if offset < punchedUntil { punchedUntil = max(0, offset - behind) }
        }
        return offset
    }

    /// Waits for the response headers; -1 when the server doesn't say.
    func size() -> Int64 {
        cond.lock()
        defer { cond.unlock() }
        while total < 0, !cancelled, !interrupted, failure == nil, ranges.isEmpty { cond.wait(until: Date().addingTimeInterval(0.5)) }
        return total
    }

    // MARK: Downloading (call with the lock held)

    private func start(at offset: Int64) {
        guard !cancelled, failure == nil, !isHeld else { return }
        task?.cancel()
        resting = false
        let offset = supportsRanges ? offset : 0
        cursor = offset
        var request = URLRequest(url: routes[0])
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let new = session.dataTask(with: request)
        task = new
        new.resume()
        windowStart = Date(); windowBytes = 0
    }

    private func rest() {
        task?.cancel()
        task = nil
        resting = true
        flushWindow()
    }

    /// A slow line brings little in a second: counted together until it's enough to tell. `last`: loading stops here.
    private func flushWindow(last: Bool = true) {
        let elapsed = Date().timeIntervalSince(windowStart)
        let tells = elapsed > 0.25 && windowBytes > 64 << 10 || elapsed > 2 && windowBytes > 8 << 10
        if tells { Throughput.shared.add(bytes: windowBytes, seconds: elapsed) } else if !last { return }
        windowStart = Date(); windowBytes = 0
    }

    private func add(_ new: Range<Int64>) {
        var merged = new
        ranges.removeAll { range in
            guard range.lowerBound <= merged.upperBound, range.upperBound >= merged.lowerBound else { return false }
            merged = min(range.lowerBound, merged.lowerBound)..<max(range.upperBound, merged.upperBound)
            return true
        }
        ranges.append(merged)
        ranges.sort { $0.lowerBound < $1.lowerBound }
    }

    private func remove(_ gone: Range<Int64>) {
        ranges = ranges.flatMap { range -> [Range<Int64>] in
            guard range.overlaps(gone) else { return [range] }
            var left: [Range<Int64>] = []
            if range.lowerBound < gone.lowerBound { left.append(range.lowerBound..<gone.lowerBound) }
            if range.upperBound > gone.upperBound { left.append(gone.upperBound..<range.upperBound) }
            return left
        }
    }

    private func fail(_ reason: String) {
        guard failure == nil else { return }
        failure = reason
        task = nil
        cond.broadcast()
    }

    private func retryLater(_ reason: String) {
        guard !cancelled else { return }
        if silence.goesOn() > Self.patience { isLost = true; fail(reason); return }
        attempts += 1
        let delay = min(0.25 * pow(2, Double(attempts - 1)), 4)
        let waiting = task
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.cond.withLock {
                guard self.task === waiting, self.failure == nil, !self.resting else { return }
                self.start(at: self.cursor)
            }
        }
    }

    // MARK: URLSessionDataDelegate

    /// Sent on to another host (Plex's trailers are): who you are stays behind.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        guard request.url?.host != task.originalRequest?.url?.host else { return request }
        var next = request
        for name in (request.allHTTPHeaderFields ?? [:]).keys where name.lowercased().hasPrefix("x-plex") || name.lowercased() == "authorization" { next.setValue(nil, forHTTPHeaderField: name) }
        return next
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        cond.lock()
        defer { cond.unlock() }
        guard dataTask === task, let http = response as? HTTPURLResponse else { return .cancel }
        switch http.statusCode {
        case 206:
            if let range = http.value(forHTTPHeaderField: "Content-Range"), let size = range.split(separator: "/").last.flatMap({ Int64($0) }) { total = size }
        case 200:
            // The whole file, even if we asked for a part.
            if cursor > 0 { supportsRanges = false }
            cursor = 0
            if http.expectedContentLength > 0 { total = http.expectedContentLength }
        case 416 where total < 0 || cursor >= total:
            return .cancel
        default:
            if [408, 429, 502, 503, 504].contains(http.statusCode) {
                let since = busySince ?? Date()
                busySince = since
                if Date().timeIntervalSince(since) > 30 { fail(L("The server is busy (\(http.statusCode)).")) }
                return .cancel
            }
            // Once each way: a server that wants neither isn't asked in turns for ever.
            if http.statusCode == 500, !triedOtherWay, let other = PartAccess.other(for: routes[0]) {
                if AppInfo.isDriven { print("REFUSED (\(http.statusCode)): asked for as a download") }
                triedOtherWay = true
                routes[0] = other; start(at: cursor); return .cancel
            }
            if let plain = PartAccess.back(from: routes[0]) { triedOtherWay = true; routes[0] = plain; start(at: cursor); return .cancel }
            if routes.count > 1 { routes.removeFirst(); start(at: cursor); return .cancel }
            rejections += 1
            if rejections >= 3 { fail(L("The server refused the file (\(http.statusCode)).")) }
            return .cancel
        }
        // Counted from the answer: on a line with a long way there, waiting for it says nothing about how much fits through.
        windowStart = Date(); windowBytes = 0
        cond.broadcast()
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        cond.lock()
        defer { cond.unlock() }
        guard dataTask === task, !cancelled else { return }
        var offset = cursor
        for chunk in data.regions {
            let written = chunk.withUnsafeBytes { pwrite(file, $0.baseAddress!, $0.count, off_t(offset)) }
            guard written == chunk.count else { fail(L("The disk is full.")); dataTask.cancel(); return }
            offset += Int64(written)
        }
        add(cursor..<offset)
        cursor = offset
        receivedBytes += Int64(data.count)
        attempts = 0; rejections = 0; busySince = nil; silence = Silence()
        // Nothing for a while and now again: a tunnel, not a slow line.
        if Date().timeIntervalSince(lastProgress) > 3 { windowStart = Date(); windowBytes = 0 }
        lastProgress = Date()
        windowBytes += data.count
        if lastProgress.timeIntervalSince(windowStart) > 1 { flushWindow(last: false) }
        cond.broadcast()
        // Far enough ahead: rest until the reader comes closer.
        if cursor - readPosition > aheadLimit, readPosition <= cursor { rest(); return }
        // Running into a part we already have: continue at the next hole after it.
        if supportsRanges, total >= 0, cursor < total, let range = ranges.first(where: { $0.contains(cursor) }), range.upperBound - cursor > 256 << 10 {
            if range.upperBound >= total { rest() } else { start(at: range.upperBound) }
        }
    }

    func urlSession(_ session: URLSession, task finished: URLSessionTask, didCompleteWithError error: Error?) {
        cond.lock()
        defer { cond.unlock() }
        guard finished === task, !cancelled, failure == nil else { return }
        if let error { retryLater(error.localizedDescription); return }
        if let http = finished.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { retryLater(L("Error \(http.statusCode)")); return }
        flushWindow()
        if total < 0 { total = cursor }
        if cursor < total { retryLater(L("The connection closed early")); return }
        task = nil
        resting = true
        cond.broadcast()
    }
}

/// How long something has been failing, counted from one try to the next. A gap far longer than any try takes was the device
/// asleep or the app put away, and counts for no more than one try.
struct Silence {
    private var last: Date?
    private var total: TimeInterval = 0
    mutating func goesOn(now: Date = Date()) -> TimeInterval {
        if let last { total += min(max(0, now.timeIntervalSince(last)), 15) }
        last = now
        return total
    }
}

/// How fast the connection to the server really is, from what was transferred while it was busy.
/// Two averages, a quick and a slow one; the lower counts, so one fast moment doesn't promise too much.
final class Throughput: @unchecked Sendable {
    static let shared = Throughput()
    private let lock = NSLock()
    private var fast: Double?, slow: Double?
    private var weightFast = 0.0, weightSlow = 0.0
    private var last = Date.distantPast
    /// Bits per second, nil when nothing was measured lately.
    var bitsPerSecond: Double? {
        lock.withLock {
            guard let fast, let slow, Date().timeIntervalSince(last) < 600 else { return remembered }
            return min(fast, slow, fallen)
        }
    }
    private var remembered: Double?
    /// The last two samples. Both far below the averages: the line fell, and the averages take long to follow.
    private var recent: [Double] = []
    private var fallen: Double { recent.count > 1 ? recent.max()! * 1.25 : .infinity }

    /// Only what was measured in the last few seconds: nil before the first piece arrives.
    func fresh(within seconds: TimeInterval = 3) -> Double? {
        lock.withLock {
            guard let fast, let slow, Date().timeIntervalSince(last) < seconds else { return nil }
            return min(fast, slow, fallen)
        }
    }

    func add(bytes: Int, seconds: Double) {
        let bps = Double(bytes) * 8 / seconds
        lock.withLock {
            // Exponential averages weighted by how long each sample took (half-lives of 3 and 10 seconds).
            func mix(_ old: Double?, _ weight: inout Double, halfLife: Double) -> Double {
                let alpha = pow(0.5, seconds / halfLife)
                let value = (old ?? bps) * alpha + bps * (1 - alpha)
                weight = weight * alpha + (1 - alpha)
                return value
            }
            fast = mix(fast, &weightFast, halfLife: 3)
            slow = mix(slow, &weightSlow, halfLife: 10)
            last = Date()
            recent = recent.suffix(1) + [bps]
            remembered = min(fast!, slow!, fallen)
        }
        let value = bitsPerSecond
        DispatchQueue.main.async { UserDefaults.standard.set(value, forKey: "lastThroughput") }
    }

    /// A promise from a conversion: it can only show the connection is better than thought.
    func atLeast(_ bps: Double) {
        lock.withLock {
            guard let current = remembered, bps > current else { if remembered == nil { remembered = bps }; return }
            fast = max(fast ?? bps, bps); slow = max(slow ?? bps, bps); recent = []; remembered = bps; last = Date()
        }
    }

    /// Nothing is loading, so nothing says whether the connection got better: fetch a little of the original to see.
    func probe(_ url: URL, headers: [String: String], at offset: Int64, bytes: Int64 = 3 << 20) async {
        var request = URLRequest(url: url, timeoutInterval: 30)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("bytes=\(offset)-\(offset + bytes - 1)", forHTTPHeaderField: "Range")
        let timing = TransferTiming()
        guard let (data, response) = try? await HTTPPlain.session.data(for: request, delegate: timing),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count > 256 << 10,
              let took = timing.transfer, took > 0 else { return }
        // Counted as if it took two seconds at that speed: a short sample alone would hardly move the averages.
        let bps = Double(data.count) * 8 / took
        add(bytes: Int(bps * 2 / 8), seconds: 2)
    }

    func forget() { lock.withLock { fast = nil; slow = nil; weightFast = 0; weightSlow = 0; recent = []; remembered = nil } }

    init() { remembered = UserDefaults.standard.object(forKey: "lastThroughput") as? Double }
}

/// Notes when the body began to arrive: a conversion holds a piece back until it's made, and only the time after that says how fast the connection is.
final class TransferTiming: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    var transfer: TimeInterval?
    /// The request itself, to see how much of it has come so far.
    private let lock = NSLock()
    private var task: URLSessionTask?
    var cameIn: Int64 { lock.withLock { task }?.countOfBytesReceived ?? 0 }
    /// How much of it is here, 0 to 1, if the server said how long it is.
    var share: Double {
        guard let task = lock.withLock({ task }), task.countOfBytesExpectedToReceive > 0 else { return 0 }
        return min(1, Double(task.countOfBytesReceived) / Double(task.countOfBytesExpectedToReceive))
    }
    func cancel() { lock.withLock { task }?.cancel() }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { lock.withLock { self.task = task } }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last, let start = last.responseStartDate, let end = last.responseEndDate else { return }
        transfer = end.timeIntervalSince(start)
    }
}

/// A conversion the server makes as HLS, fetched piece by piece. What's been fetched is kept, behind the place
/// being read too (up to a limit), so a jump back or a little ahead within it plays at once from memory instead of
/// having the server start converting again. Read through a `Reader`; a jump makes a new one at a piece's start.
final class HLSStream: @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let cond = NSCondition()
    /// Every piece fetched and still kept: where it begins and ends in the conversion, and its bytes.
    private var pieces: [(start: Double, end: Double, data: Data)] = []
    /// How many pieces were let go from the front, to keep the memory in bounds.
    private var dropped = 0
    private var stored = 0
    /// Where the reader is: which piece (counted from the very first) and how far into it.
    private var readIndex = 0, readOffset = 0
    private var finished = false
    private(set) var failure: String?
    /// Nobody answered, or the server has put this conversion away (it does when one is paused for long): a new one can go on from here.
    private(set) var isLost = false, isGone = false
    /// The server took the request to start and never answered it: it does get stuck on one sometimes. Asking again under the same
    /// name only waits again.
    private(set) var isStuck = false
    /// It said no, again and again.
    private(set) var isRefused = false
    private var cancelled = false
    private var worker: Task<Void, Never>?
    /// The one reader reading now; the others only end themselves. Weak: the reader holds on to this.
    private weak var reader: Reader?
    /// Seconds of the conversion fetched so far, from its start.
    private(set) var fetchedSeconds = 0.0
    private var readSeconds = 0.0
    /// Ahead of the reader, at most this much; behind it, what's kept for going back.
    #if os(iOS)
    // All of it is kept in memory, and a phone closes an app that takes too much.
    private let limit = 140 << 20, behind = 80 << 20
    #else
    private let limit = 400 << 20, behind = 300 << 20
    #endif
    /// Bytes that have come in at all, those of a piece still on its way too: on a slow line one takes long.
    var received: Int64 { let (all, now) = cond.withLock { (receivedBytes, underway) }; return all + (now?.cameIn ?? 0) }
    private var receivedBytes: Int64 = 0
    private var underway: TransferTiming?
    /// How many seconds to fetch beyond what's been read.
    private var aheadSeconds = 900.0
    /// Small pieces are measured together: one alone is over too quickly to tell.
    private var pendingBytes = 0, pendingSeconds = 0.0
    /// What was measured of the piece on its way already, and when it was last looked at.
    private var looked: (of: ObjectIdentifier, at: Date, bytes: Int64)?
    private var countedBytes: Int64 = 0, countedSeconds = 0.0

    /// Where to begin, for a list that has the whole film.
    private let from: Double
    /// Where the first piece begins, once the list is here.
    private var firstBegins: Double?
    var begins: Double? { cond.withLock { firstBegins } }

    /// Fetch nothing that begins after this many seconds of the conversion.
    private var stopAt = Double.infinity

    /// Another source takes over at `seconds` into this conversion: fetch only what's still needed up to there.
    /// `now`: and what's on its way for after that isn't waited for, it only takes from the other.
    func windDown(until seconds: Double, now: Bool = false) {
        let late = cond.withLock { stopAt = seconds; cond.broadcast(); return now && fetchedSeconds >= seconds ? underway : nil }
        late?.cancel()
    }
    func windUp() { cond.withLock { stopAt = .infinity } }

    /// `after`: the conversion this one replaces is being stopped. Asked for before that's done, the server may turn the new one away.
    /// `from`: the piece to begin with, by its time, if the list has the whole film.
    init(url: URL, headers: [String: String], from: Double = 0, after: Task<Void, Never>? = nil) {
        self.from = from
        self.url = url
        self.headers = headers
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            if let after { await after.value }
            await self?.run()
        }
    }

    deinit { worker?.cancel() }

    func cancel() { worker?.cancel(); cond.withLock { cancelled = true; cond.broadcast() } }
    /// What's here can still be read, but the server isn't asked for more.
    func fetchNoMore() { worker?.cancel() }

    /// Seconds fetched beyond what the demuxer has taken.
    var secondsAhead: Double { cond.withLock { max(0, fetchedSeconds - readSeconds) } }

    /// Seconds of the film that have come in, with the share of the piece on its way. Nil before the first bytes of film.
    var arrivedSeconds: Double? {
        cond.withLock {
            let share = underwaySeconds * (underway?.share ?? 0)
            return receivedBytes > 0 || share > 0 ? fetchedSeconds + share : nil
        }
    }
    /// How much of the piece on its way is here already.
    var share: Double { cond.withLock { underwaySeconds > 0 ? underway?.share ?? 0 : 1 } }
    private var underwaySeconds = 0.0

    /// How long until the next piece is all here, going by the size of the last one and the line. Nil if there's nothing to go by.
    var secondsToNext: Double? {
        guard let bps = Throughput.shared.bitsPerSecond, bps > 0 else { return nil }
        return cond.withLock {
            guard !finished, fetchedSeconds < stopAt, let last = pieces.last, last.end > last.start else { return nil }
            let size = Double(last.data.count) * (underwaySeconds > 0 ? underwaySeconds / (last.end - last.start) : 1)
            return max(0, size - Double(underwaySeconds > 0 ? underway?.cameIn ?? 0 : 0)) * 8 / bps
        }
    }

    /// Measures the piece on its way, now and then: a big one on a slow line takes so long that waiting for its end would be too late.
    func look() {
        let sample: (Int64, Double)? = cond.withLock {
            guard underwaySeconds > 0, let underway else { looked = nil; return nil }
            let now = Date(), here = underway.cameIn, id = ObjectIdentifier(underway)
            guard here > 0 else { return nil }
            guard let last = looked, last.of == id else { looked = (id, now, here); return nil }
            let bytes = here - last.bytes, seconds = now.timeIntervalSince(last.at)
            // Nothing for a while: a tunnel, not a slow line.
            if bytes == 0 { if seconds > 3 { looked = (id, now, here); countedSeconds += seconds }; return nil }
            guard seconds > 1 && bytes > 64 << 10 || seconds > 2 && bytes > 8 << 10 else { return nil }
            looked = (id, now, here)
            countedBytes += bytes; countedSeconds += seconds
            return (bytes, seconds)
        }
        if let sample { Throughput.shared.add(bytes: Int(sample.0), seconds: sample.1) }
    }

    /// The first reader, from the conversion's start.
    func start() -> Reader { let r = Reader(self); cond.withLock { reader = r }; return r }

    /// A new reader from the start of the kept piece holding `seconds` (into the conversion), if it's there and fetched
    /// with a little to spare: then the jump needs nothing from the server. Returns it and where its piece begins.
    func reader(at seconds: Double) -> (Reader, Double)? {
        cond.withLock {
            guard !cancelled, failure == nil, seconds < fetchedSeconds - 1.5,
                  let i = pieces.firstIndex(where: { $0.start <= seconds + 0.01 && seconds < $0.end }) else { return nil }
            // A piece that begins at a keyframe: the one found, or the one before if the jump lands right at its start.
            let r = Reader(self)
            reader?.end()
            reader = r
            readIndex = dropped + i; readOffset = 0
            readSeconds = pieces[i].start
            cond.broadcast()
            return (r, pieces[i].start)
        }
    }

    /// What a reader reads: only the one reading now gets bytes.
    fileprivate func read(for r: Reader, into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        cond.lock()
        defer { cond.unlock() }
        while true {
            if cancelled || r.isEnded { return -1 }
            if r.isInterrupted { return -2 }
            guard r === reader else { return -1 }
            let i = readIndex - dropped
            if i >= 0, i < pieces.count {
                let piece = pieces[i]
                let n = min(count, piece.data.count - readOffset)
                piece.data.withUnsafeBytes { raw in buffer.update(from: raw.bindMemory(to: UInt8.self).baseAddress! + readOffset, count: n) }
                readOffset += n
                if readOffset >= piece.data.count {
                    readIndex += 1; readOffset = 0
                    readSeconds = piece.end
                    trim()
                    cond.broadcast()
                }
                return n
            }
            // Wound down and all of it read: this source ends here, the next one takes over.
            if finished || fetchedSeconds >= stopAt { return 0 }
            if failure != nil { return -1 }
            cond.wait(until: Date().addingTimeInterval(0.5))
        }
    }

    /// Lets go of the oldest pieces behind the reader once more than is kept for going back. Call with `cond` held.
    private func trim() {
        while readIndex - dropped > 0, let first = pieces.first, stored > limit + behind || stored - aheadBytes() > behind {
            stored -= first.data.count
            pieces.removeFirst(); dropped += 1
        }
    }

    /// Bytes fetched and not yet read. Call with `cond` held.
    private func aheadBytes() -> Int {
        var n = 0
        for piece in pieces.dropFirst(max(0, readIndex - dropped)) { n += piece.data.count }
        return n - readOffset
    }

    /// One way into the conversion, for the demuxer.
    final class Reader: ByteSource, @unchecked Sendable {
        private let owner: HLSStream?
        private let lock = NSLock()
        private var interrupted = false, ended = false
        fileprivate init(_ owner: HLSStream) { self.owner = owner }
        fileprivate var isInterrupted: Bool { lock.withLock { interrupted } }
        fileprivate var isEnded: Bool { lock.withLock { ended } }
        fileprivate func end() { lock.withLock { ended = true } }

        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
            guard let owner else { return -1 }
            return owner.read(for: self, into: buffer, count: count)
        }
        /// What's here and not yet read, and how long until the next piece, in seconds.
        var supply: (here: Double, next: Double)? { owner.flatMap { stream in stream.secondsToNext.map { (stream.secondsAhead, $0) } } }
        func seek(to offset: Int64) -> Int64 { -1 }
        func size() -> Int64 { -1 }
        func interrupt() { lock.withLock { interrupted = true }; owner?.wake() }
        func resume() { lock.withLock { interrupted = false } }
        /// Only the reader reading now ends the conversion; one left behind by a jump just stops.
        func cancel() {
            end()
            guard let owner else { return }
            if owner.isCurrent(self) { owner.cancel() } else { owner.wake() }
        }
        var failure: String? { owner?.failure }
    }

    fileprivate func wake() { cond.withLock { cond.broadcast() } }
    fileprivate func isCurrent(_ r: Reader) -> Bool { cond.withLock { reader === r } }

    private struct Segment { let url: URL; let seconds: Double }

    private func fetch(_ url: URL, timeout: TimeInterval = 60) async throws -> (Data, HTTPURLResponse, TimeInterval?) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let timing = TransferTiming()
        cond.withLock { underway = timing }
        defer { cond.withLock { if underway === timing { underway = nil } } }
        let (data, response) = try await HTTPPlain.session.data(for: request, delegate: timing)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http, timing.transfer)
    }

    /// Asks again on failures, until the server has been silent for too long.
    /// `starting`: the first request, the one that has the server start converting. It answers that in well under a second
    /// normally; silence then means it got stuck on it.
    private func patiently(_ url: URL, starting: Bool = false) async -> (Data, TimeInterval?)? {
        var silence = Silence(), missing = Silence()
        var attempt = 0, refusals = 0
        while !Task.isCancelled {
            let answer: (Data, HTTPURLResponse, TimeInterval?)?
            do { answer = try await fetch(url, timeout: starting ? 12 : 60) } catch {
                if (error as? URLError)?.code == .cancelled {
                    // Another one takes over: only if it doesn't come is this asked for again.
                    while !Task.isCancelled, cond.withLock({ fetchedSeconds >= stopAt }) { try? await Task.sleep(for: .milliseconds(100)) }
                    continue
                }
                if starting, (error as? URLError)?.code == .timedOut {
                    cond.withLock { isStuck = true; failure = L("The server didn’t start the conversion."); cond.broadcast() }
                    return nil
                }
                answer = nil
            }
            if let (data, http, took) = answer {
                silence = Silence()
                if (200..<300).contains(http.statusCode) { return (data, took) }
                if [400, 401, 403].contains(http.statusCode), AppInfo.isDriven { print("conversion \(http.statusCode) \(DevTools.redacted(url)): \(String(decoding: data.prefix(400), as: UTF8.self))") }
                // Often only for a moment: while it's still putting away the one before, say. Asked again a few times first.
                if [400, 401, 403].contains(http.statusCode) {
                    refusals += 1
                    if refusals >= 4 { cond.withLock { isRefused = true; failure = L("The server stopped the conversion (\(http.statusCode))."); cond.broadcast() }; return nil }
                    try? await Task.sleep(for: .milliseconds(600 * refusals))
                    continue
                }
                // A piece may take a moment to be made. One that stays away never comes.
                // Neither does one the server fails at again and again.
                if missing.goesOn() > ([404, 410].contains(http.statusCode) ? 12 : 25) { cond.withLock { isGone = true; failure = L("The server ended the conversion."); cond.broadcast() }; return nil }
            }
            attempt += 1
            if silence.goesOn() > NetworkFile.patience { cond.withLock { isLost = true; failure = L("The server stopped answering."); cond.broadcast() }; return nil }
            try? await Task.sleep(for: .milliseconds(min(250 * attempt, 3000)))
        }
        return nil
    }

    private func playlist(_ url: URL, starting: Bool = false) async -> (segments: [Segment], ended: Bool, at: URL)? {
        guard let (data, _) = await patiently(url, starting: starting), let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        // A master playlist: take its (only) variant.
        if let i = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }), let next = lines[(i + 1)...].first(where: { !$0.hasPrefix("#") && !$0.isEmpty }),
           let variant = URL(string: next, relativeTo: url)?.absoluteURL {
            return await playlist(variant)
        }
        var segments: [Segment] = [], length = 0.0
        for line in lines {
            if line.hasPrefix("#EXTINF:") { length = Double(line.dropFirst(8).split(separator: ",").first ?? "") ?? 0 }
            else if !line.hasPrefix("#"), !line.isEmpty, let segment = URL(string: line, relativeTo: url)?.absoluteURL { segments.append(Segment(url: segment, seconds: length)) }
        }
        return (segments, lines.contains("#EXT-X-ENDLIST"), url)
    }

    private func run() async {
        var done = 0
        var variant = url
        while !Task.isCancelled {
            let asked = ContinuousClock.now
            guard let list = await playlist(variant, starting: variant == url) else { return }
            variant = list.at
            if from > 0, done == 0, cond.withLock({ firstBegins == nil }) {
                var start = 0.0
                for segment in list.segments.dropLast() where start + segment.seconds <= from + 0.05 { start += segment.seconds; done += 1 }
                cond.withLock { fetchedSeconds = start; readSeconds = start; firstBegins = start }
            }
            let todo = Array(list.segments.dropFirst(done))
            for segment in todo {
                // Not too far ahead: the server only converts what's asked for anyway.
                while !Task.isCancelled { if cond.withLock({ aheadBytes() < limit && fetchedSeconds - readSeconds < aheadSeconds && fetchedSeconds < stopAt }) { break }; try? await Task.sleep(for: .milliseconds(200)) }
                cond.withLock { underwaySeconds = segment.seconds; countedBytes = 0; countedSeconds = 0; looked = nil }
                guard let (data, took) = await patiently(segment.url) else { return }
                let counted = cond.withLock { underwaySeconds = 0; return (bytes: countedBytes, seconds: countedSeconds) }
                if let took, took > counted.seconds, data.count > counted.bytes {
                    pendingBytes += data.count - Int(counted.bytes); pendingSeconds += took - counted.seconds
                    if pendingBytes > 256 << 10 && pendingSeconds > 0.05 || pendingBytes > 8 << 10 && pendingSeconds > 2 { Throughput.shared.add(bytes: pendingBytes, seconds: pendingSeconds); pendingBytes = 0; pendingSeconds = 0 }
                }
                cond.withLock {
                    pieces.append((fetchedSeconds, fetchedSeconds + segment.seconds, data)); stored += data.count; receivedBytes += Int64(data.count)
                    fetchedSeconds += segment.seconds
                    trim()
                    cond.broadcast()
                }
                done += 1
            }
            if list.ended { cond.withLock { finished = true; cond.broadcast() }; return }
            // Once a second is enough to ask for more. Fetching what was in the list took longer than that on a slow line: no time to lose then.
            try? await Task.sleep(until: asked + .seconds(1), clock: .continuous)
        }
    }
}

/// Bytes already in memory: subtitle files.
final class MemoryBytes: ByteSource, @unchecked Sendable {
    private let data: Data
    private var position = 0
    init(_ data: Data) { self.data = data }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        let n = min(count, data.count - position)
        guard n > 0 else { return 0 }
        data.withUnsafeBytes { raw in buffer.update(from: raw.bindMemory(to: UInt8.self).baseAddress! + position, count: n) }
        position += n
        return n
    }
    func seek(to offset: Int64) -> Int64 { position = Int(offset); return offset }
    func size() -> Int64 { Int64(data.count) }
    func interrupt() {}
    func resume() {}
    func cancel() {}
    var failure: String? { nil }
}

enum HTTPPlain {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()
}

/// A file on this Mac.
final class LocalFile: ByteSource, @unchecked Sendable {
    private let handle: FileHandle?
    private let length: Int64
    init(_ url: URL) {
        handle = try? FileHandle(forReadingFrom: url)
        length = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
    }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        guard let handle else { return -1 }
        let n = Darwin.read(handle.fileDescriptor, buffer, count)
        return n < 0 ? -1 : n
    }
    func seek(to offset: Int64) -> Int64 { guard let handle else { return -1 }; return lseek(handle.fileDescriptor, offset, SEEK_SET) }
    func size() -> Int64 { length }
    func interrupt() {}
    func resume() {}
    func cancel() {}
    var failure: String? { handle == nil ? L("The file can’t be opened.") : nil }
}
