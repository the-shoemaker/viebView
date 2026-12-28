import CoreGraphics
import CoreImage
import Foundation
import VideoToolbox

/// The exact picture of a moment, for finding a spot to the frame. The server's little pictures are seconds apart; dragging slower
/// than that, nothing in them moved. So the film is read a second time around that spot only, and its own frames are shown.
@MainActor @Observable final class FineFrames {
    /// Counts up when a better picture is there.
    private var revision = 0
    @ObservationIgnored private var reader: FrameReader?
    @ObservationIgnored private var emptying: Task<Void, Never>?

    /// A slower drag is here now. `band` as in `ScrubDrag`: the higher, the closer it has to be.
    func look(at seconds: Double, band: Int, open: () -> FrameReader?) {
        emptying?.cancel(); emptying = nil
        if reader == nil {
            guard let new = open() else { return }
            new.found = { [weak self] in Task { @MainActor in self?.revision += 1 } }
            reader = new
        }
        reader?.want(seconds, within: band >= 3 ? 0.03 : band == 2 ? 0.08 : 0.3, ahead: band >= 3)
    }

    /// The nearest one there is, and when it is.
    func nearest(_ seconds: Double) -> (image: CGImage, at: Double)? { _ = revision; return reader?.nearest(seconds) }

    /// Let go. What was read stays a moment, for another try.
    func rest() {
        guard let reader else { return }
        reader.pause()
        emptying = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() { emptying?.cancel(); emptying = nil; reader?.close(); reader = nil }
}

/// Reads and decodes around the wanted moment, on a thread of its own.
final class FrameReader: @unchecked Sendable {
    /// How wide the pictures are kept, in pixels.
    private static let width: CGFloat = 480
    /// Around the wanted moment every frame is kept (up to thirty a second), further off a few a second.
    private static let dense = 1.2, sparse = 0.25, limit = 110

    private struct Wish: Equatable { var at: Double, within: Double, ahead: Bool }
    private let cond = NSCondition()
    private var wish: Wish?
    private var served: Wish?
    private var closed = false
    private var frames: [(at: Double, image: CGImage)] = []
    var found: (@Sendable () -> Void)?

    private let source: ByteSource
    private let hint: String
    private let aspect: CGFloat
    private static let context = CIContext(options: [.cacheIntermediates: false])

    init(source: ByteSource, hint: String, aspect: CGFloat) {
        self.source = source; self.hint = hint; self.aspect = aspect
        let thread = Thread { [self] in run() }
        thread.qualityOfService = .userInitiated
        thread.name = "FrameReader"
        thread.start()
    }

    func want(_ at: Double, within: Double, ahead: Bool) {
        cond.withLock {
            let new = Wish(at: at, within: within, ahead: ahead)
            if new != wish { wish = new; cond.broadcast() }
        }
    }
    func pause() { cond.withLock { wish = nil } }
    func close() { cond.withLock { closed = true; frames = []; cond.broadcast() }; source.cancel() }

    func nearest(_ at: Double) -> (image: CGImage, at: Double)? {
        cond.withLock { frames.min { abs($0.at - at) < abs($1.at - at) }.map { ($0.image, $0.at) } }
    }

    // MARK: The thread

    private var demuxer: Demuxer?
    private var format: VideoFormat?
    private var stream = -1
    private var rotation = 0
    /// Many files don't begin at zero.
    private var zero = 0.0
    private var session: VTDecompressionSession?
    private var soft: SoftVideo?
    private var sessionFormat: CMVideoFormatDescription?

    private func run() {
        guard let demuxer = try? Demuxer(source: source, hint: hint), let video = demuxer.streams.first(where: { $0.kind == .video }) else { return }
        let format = VideoFormat(demuxer.raw(video.index))
        // Dolby Vision of its own kind comes out of the decoder in colours only the display layer understands.
        guard format.codec != .dolbyVision, format.codec != .other else { return }
        self.demuxer = demuxer; self.format = format; stream = video.index
        rotation = video.rotation; zero = demuxer.startTime
        if format.codec == .soft {
            guard let new = SoftVideo(demuxer, stream: video.index, fields: false) else { return }
            soft = new
        }
        demuxer.enableOnly([video.index])
        defer { drop(); self.demuxer = nil }

        /// How far it has been fed since the last jump, and where that began.
        var from: Double?, fed: Double?
        while true {
            cond.lock()
            while !closed, wish == nil || wish == served { cond.wait() }
            if closed { cond.unlock(); return }
            let wanted = wish!
            let has = frames.contains { abs($0.at - wanted.at) <= wanted.within }
            cond.unlock()
            if !has {
                if let from, let fed, wanted.at >= from, wanted.at >= fed - 0.05, wanted.at < fed + 6 {} else {
                    finish()
                    soft?.flush()
                    guard demuxer.seek(max(0, wanted.at - 0.01)) else { serve(wanted); continue }
                    from = nil; fed = nil
                }
                guard feed(until: wanted.at, from: &from, fed: &fed, demuxer, format) else { return }
                finish()
            }
            serve(wanted)
            // The next few come along while the finger rests, so on from here it's at once.
            while wanted.ahead, let now = fed, now < wanted.at + Self.dense, cond.withLock({ !closed && wish == wanted }) {
                guard feed(until: now + 0.15, from: &from, fed: &fed, demuxer, format) else { return }
            }
        }
    }

    /// Reads on until everything up to there is on its way through the decoder. If the finger is further on by then, up to there. False: closed, or broken.
    private func feed(until goal: Double, from: inout Double?, fed: inout Double?, _ demuxer: Demuxer, _ format: VideoFormat) -> Bool {
        var goal = goal
        // The own decoder works on several at once and hands them out late: a little further for those to come through.
        while fed ?? -.infinity <= goal + (soft == nil ? 0 : 0.8) {
            let (now, over) = cond.withLock { (wish, closed) }
            if over { return false }
            if let now {
                // Somewhere else entirely meanwhile: no use going on here.
                if let from, now.at < from - 0.05 || now.at > (fed ?? from) + 6 { return true }
                if now.at > goal { goal = now.at }
            } else { return true }
            do {
                guard let packet = try demuxer.read() else { fed = .infinity; return true }
                guard packet.stream == stream else { continue }
                let pts = (packet.pts.isNaN ? packet.dts : packet.pts) - zero, dts = packet.dts.isNaN ? pts : packet.dts - zero
                if from == nil { guard packet.keyframe else { continue }; from = pts }
                fed = max(fed ?? dts, dts)
                guard let data = format.sampleData(packet), let description = format.description,
                      let sample = Engine.videoSample(data, description, pts: pts, dts: dts, duration: packet.duration, keyframe: packet.keyframe, hidden: false) else { continue }
                decode(sample, description)
            } catch { return false }
        }
        return true
    }

    private func decode(_ sample: CMSampleBuffer, _ description: CMVideoFormatDescription) {
        if let soft { for frame in soft.decode(sample) { keep(frame.buffer, at: frame.pts) }; return }
        if session == nil || sessionFormat.map({ !CFEqual($0, description) }) ?? true {
            drop()
            var new: VTDecompressionSession?
            VTDecompressionSessionCreate(allocator: nil, formatDescription: description, decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &new)
            session = new; sessionFormat = description
        }
        guard let session else { return }
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] status, _, buffer, pts, _ in
            guard let self, status == noErr, let buffer else { return }
            self.keep(buffer, at: pts.seconds)
        }
    }

    private func keep(_ buffer: CVPixelBuffer, at: Double) {
        let wanted: Bool = cond.withLock {
            guard !closed, let here = (wish ?? served)?.at else { return false }
            let gap = abs(at - here) <= Self.dense ? 0.03 : Self.sparse
            return !frames.contains { abs($0.at - at) < gap }
        }
        guard wanted, let image = picture(buffer) else { return }
        cond.withLock {
            guard !closed else { return }
            frames.append((at, image))
            if frames.count > Self.limit, let here = (wish ?? served)?.at, let far = frames.indices.max(by: { abs(frames[$0].at - here) < abs(frames[$1].at - here) }) { frames.remove(at: far) }
        }
    }

    private func picture(_ buffer: CVPixelBuffer) -> CGImage? {
        let frame = AmbientGlow.upright(CIImage(cvPixelBuffer: buffer, options: [.toneMapHDRtoSDR: true]), rotation), extent = frame.extent
        guard extent.width > 0, extent.height > 0, aspect > 0 else { return nil }
        let width = min(Self.width, extent.width).rounded(), height = (width / aspect).rounded()
        return Self.context.createCGImage(frame.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: width / extent.width, y: height / extent.height)), from: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private func serve(_ wanted: Wish) {
        cond.withLock { served = wanted }
        found?()
    }
    private func finish() { if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) } }
    private func drop() {
        finish()
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil; sessionFormat = nil
    }
}

/// The film's file, read here and there in small pieces: from what the player has already loaded where it can, otherwise from the
/// server, without the player's own download noticing.
final class PeekFile: ByteSource, @unchecked Sendable {
    private let beside: NetworkFile
    private let lock = NSLock()
    private var position: Int64 = 0
    private var blocks: [(from: Int64, data: Data)] = []
    private var lastEnd: Int64 = -1, lastSize = 0
    private var task: URLSessionDataTask?
    private var cancelled = false
    private(set) var failure: String?
    private let session: URLSession
    /// Kept in memory, for going back and forth.
    private static let limit = 48 << 20

    init(beside: NetworkFile) {
        self.beside = beside
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config)
    }
    deinit { session.invalidateAndCancel() }

    func size() -> Int64 { beside.length }
    func seek(to offset: Int64) -> Int64 { position = offset; return offset }
    func interrupt() {}
    func resume() {}
    func cancel() { lock.withLock { cancelled = true; task?.cancel() } }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        let total = beside.length
        guard total > 0, position < total else { return 0 }
        if lock.withLock({ cancelled }) { return -2 }
        let near = beside.peek(at: position, into: buffer, count: count)
        if near > 0 { position += Int64(near); return near }
        if let n = copy(into: buffer, count) { return n }
        guard fetch(total) else { return lock.withLock { cancelled } ? -2 : -1 }
        return copy(into: buffer, count) ?? -1
    }

    private func copy(into buffer: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int? {
        guard let i = blocks.lastIndex(where: { $0.from <= position && position < $0.from + Int64($0.data.count) }) else { return nil }
        let block = blocks[i], at = Int(position - block.from), n = min(count, block.data.count - at)
        block.data.withUnsafeBytes { buffer.update(from: $0.bindMemory(to: UInt8.self).baseAddress! + at, count: n) }
        position += Int64(n)
        return n
    }

    private func fetch(_ total: Int64) -> Bool {
        // Reading on, in larger and larger pieces: a round trip each would take longer than the bytes.
        lastSize = position == lastEnd ? min(lastSize * 2, 4 << 20) : 512 << 10
        let end = min(position + Int64(lastSize), total)
        for _ in 0..<2 {
            guard var request = beside.request() else { return false }
            request.setValue("bytes=\(position)-\(end - 1)", forHTTPHeaderField: "Range")
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var got: Data?
            let new = session.dataTask(with: request) { data, response, _ in
                if let data, !data.isEmpty, (response as? HTTPURLResponse)?.statusCode == 206 { got = data }
                done.signal()
            }
            guard lock.withLock({ if cancelled { return false }; task = new; return true }) else { return false }
            new.resume()
            done.wait()
            if let got {
                blocks.append((position, got))
                while blocks.count > 1, blocks.reduce(0, { $0 + $1.data.count }) > Self.limit { blocks.removeFirst() }
                lastEnd = position + Int64(got.count)
                return true
            }
            if lock.withLock({ cancelled }) { return false }
        }
        failure = L("The server didn’t send it.")
        return false
    }
}
