import CoreMedia
import CVideo
import Foundation
import VideoToolbox

/// One stream inside a file, as the file describes it.
struct MediaStream: Sendable, Hashable {
    enum Kind: Sendable { case video, audio, subtitle, other }
    let index: Int
    let kind: Kind
    let codec: String
    let language: String
    let title: String
    let isDefault, isForced, isHearingImpaired, isBitmap: Bool
    let width, height, bitDepth: Int
    let fps: Double
    let channels: Int
    let bitrate: Int64
    let dovi: Int?
    let hdr: String?
    /// How wide one of its pixels is: not 1 on discs and in television, where a picture is stored squeezed.
    var sampleAspect = 1.0
    /// How far it's turned to stand upright, clockwise.
    var rotation = 0
    var isInterlaced = false
    /// Width by height, as it's meant to be seen.
    var shape: Double? {
        guard width > 0, height > 0 else { return nil }
        let own = Double(width) * sampleAspect / Double(height)
        return rotation % 180 == 0 ? own : 1 / own
    }
}

/// FFmpeg's reader over a `ByteSource`. Used from one thread at a time.
final class Demuxer: @unchecked Sendable {
    enum Failure: Error { case source(String?), format, interrupted }

    let source: ByteSource
    private final class Box { let source: ByteSource; init(_ s: ByteSource) { source = s } }
    private let box: Box
    private let handle: OpaquePointer
    let streams: [MediaStream]
    private(set) var raw: [GFStream]
    let duration: Double
    let startTime: Double
    let format: String
    let bitrate: Int64
    let chapters: [(start: Double, end: Double, title: String)]

    init(source: ByteSource, hint: String) throws {
        self.source = source
        box = Box(source)
        let io = GFSource(
            context: Unmanaged.passUnretained(box).toOpaque(),
            read: { ctx, buffer, size in Int32(Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue().source.read(into: buffer!, count: Int(size))) },
            seek: { ctx, offset in Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue().source.seek(to: offset) },
            size: { ctx in Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue().source.size() })
        var error: Int32 = 0
        guard let handle = gf_open(io, hint, &error) else {
            if Int(error) == Int(GF_INTERRUPTED) { throw Failure.interrupted }
            throw Int(error) == Int(GF_ERROR_SOURCE) ? Failure.source(source.failure) : Failure.format
        }
        self.handle = handle
        var raw: [GFStream] = []
        for i in 0..<Int(gf_stream_count(handle)) { var s = GFStream(); gf_stream(handle, Int32(i), &s); raw.append(s) }
        self.raw = raw
        streams = raw.map(Self.describe)
        duration = gf_duration(handle)
        startTime = gf_start_time(handle)
        format = String(cString: gf_format(handle))
        bitrate = gf_bitrate(handle)
        var chapters: [(Double, Double, String)] = []
        for i in 0..<Int(gf_chapter_count(handle)) {
            var start = 0.0, end = 0.0
            var title = [CChar](repeating: 0, count: 256)
            gf_chapter(handle, Int32(i), &start, &end, &title, 256)
            chapters.append((start, end, String(cString: title)))
        }
        self.chapters = chapters
    }

    deinit { gf_close(handle) }

    private static func describe(_ s: GFStream) -> MediaStream {
        let kind: MediaStream.Kind = switch Int(s.type) { case Int(GF_VIDEO): s.isAttachedPicture != 0 ? .other : .video; case Int(GF_AUDIO): .audio; case Int(GF_SUBTITLE): .subtitle; default: .other }
        var hdr: String?
        if s.hasDovi != 0 { hdr = "Dolby Vision" } else if s.transfer == 16 { hdr = "HDR10" } else if s.transfer == 18 { hdr = "HLG" }
        return MediaStream(index: Int(s.index), kind: kind, codec: string(s.codec), language: string(s.language), title: string(s.title),
                           isDefault: s.isDefault != 0, isForced: s.isForced != 0, isHearingImpaired: s.isHearingImpaired != 0, isBitmap: s.isBitmap != 0,
                           width: Int(s.width), height: Int(s.height), bitDepth: Int(s.bitDepth), fps: s.fps, channels: Int(s.channels), bitrate: s.bitrate,
                           dovi: s.hasDovi != 0 ? Int(s.doviProfile) : nil, hdr: hdr,
                           sampleAspect: s.sampleAspect, rotation: Int(s.rotation), isInterlaced: s.isInterlaced != 0)
    }

    private static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in String(cString: raw.bindMemory(to: CChar.self).baseAddress!) }
    }

    func enable(_ stream: Int, _ on: Bool) { gf_enable(handle, Int32(stream), on) }
    func enableOnly(_ wanted: Set<Int>) { for s in streams { enable(s.index, wanted.contains(s.index)) } }

    struct Packet {
        let stream: Int
        let pts, dts, duration: Double
        let keyframe: Bool
        let data: UnsafeBufferPointer<UInt8>
        let position: Int64
        let newExtradata: UnsafeBufferPointer<UInt8>?
        let raw: GFPacket
    }

    /// Nil at the end. The packet's bytes are only valid until the next call.
    func read() throws -> Packet? {
        var p = GFPacket()
        let r = Int(gf_read(handle, &p))
        switch r {
        case Int(GF_OK):
            return Packet(stream: Int(p.stream), pts: p.pts, dts: p.dts, duration: p.duration, keyframe: p.keyframe != 0,
                          data: UnsafeBufferPointer(start: p.data, count: Int(p.size)), position: p.position,
                          newExtradata: p.newExtradata.map { UnsafeBufferPointer(start: $0, count: Int(p.newExtradataSize)) }, raw: p)
        case Int(GF_EOF): return nil
        case Int(GF_INTERRUPTED): throw Failure.interrupted
        default: throw Failure.source(source.failure)
        }
    }

    func seek(_ seconds: Double) -> Bool { gf_seek(handle, seconds) }
    /// How long somebody who knows says it is.
    func expect(_ seconds: Double) { gf_expect(handle, seconds) }

    func raw(_ stream: Int) -> GFStream { raw[stream] }

    private let fontLock = NSLock()
    private var ownFonts: StyledFonts?
    /// Fonts a film brings along for its subtitles.
    var fonts: StyledFonts {
        fontLock.withLock {
            if let ownFonts { return ownFonts }
            let files: [Data] = raw.compactMap { s in
                guard Int(s.type) != Int(GF_VIDEO), Int(s.type) != Int(GF_AUDIO), Int(s.type) != Int(GF_SUBTITLE), let bytes = s.extradata, s.extradataSize > 1000 else { return nil }
                let head = [UInt8](UnsafeBufferPointer(start: bytes, count: 4))
                guard [[0, 1, 0, 0], Array("OTTO".utf8), Array("ttcf".utf8), Array("true".utf8)].contains(head) else { return nil }
                return Data(bytes: bytes, count: Int(s.extradataSize))
            }
            let made = StyledFonts(files)
            ownFonts = made
            return made
        }
    }
    var pointer: OpaquePointer { handle }
}

// MARK: - Audio

final class AudioDecoder {
    private let handle: OpaquePointer
    let channels: Int, rate: Int
    init?(_ demuxer: Demuxer, stream: Int, channels: Int, rate: Int, dialogue: Double) {
        guard let handle = gf_audio_open(demuxer.pointer, Int32(stream), Int32(channels), Int32(rate), dialogue) else { return nil }
        self.handle = handle; self.channels = channels; self.rate = rate
    }
    deinit { gf_audio_close(handle) }
    func send(_ packet: Demuxer.Packet) { var raw = packet.raw; _ = gf_audio_send(handle, &raw) }
    /// Each decoded block: interleaved samples and the time of the first one.
    func receive(_ take: (UnsafeBufferPointer<Float>, Int, Double) -> Void) {
        var data: UnsafePointer<Float>?, frames: Int32 = 0, pts = 0.0
        while gf_audio_receive(handle, &data, &frames, &pts) == Int32(GF_OK), let data {
            take(UnsafeBufferPointer(start: data, count: Int(frames) * channels), Int(frames), pts)
        }
    }
    func flush() { gf_audio_flush(handle) }
    var layout: String { String(cString: gf_audio_layout(handle)) }
}

// MARK: - Subtitles

/// One subtitle on the screen: lines of text, or a picture placed on the video.
struct Cue: Sendable, Identifiable {
    let id: Int
    var start: Double
    var end: Double
    var text: AttributedString?
    var plain: String?
    var image: PackedPicture?
    /// With a look of its own (see `StyledScript`).
    var styled: StyledLine?
    /// Where the picture goes, as shares of the video.
    var frame: CGRect?
    /// ASS position, if the subtitle asks to stand at the top.
    var top = false

    /// Read once more, after a jump. Several with the same words at the same time are no mistake in a styled file: one is the other's glow.
    func isSame(as other: Cue) -> Bool {
        guard abs(start - other.start) < 0.01, plain == other.plain, (image == nil) == (other.image == nil) else { return false }
        return styled?.order == other.styled?.order
    }
}

/// A subtitle that's a picture, kept small: a whole film's worth of them, laid out in full, takes hundreds of megabytes.
final class PackedPicture: @unchecked Sendable {
    let width: Int, height: Int
    private let packed: Data, isPacked: Bool
    /// Those on the screen, and the last few.
    private static let open: NSCache<PackedPicture, CGImage> = { let c = NSCache<PackedPicture, CGImage>(); c.countLimit = 12; return c }()

    init(_ pixels: Data, width: Int, height: Int) {
        self.width = width; self.height = height
        let small = try? (pixels as NSData).compressed(using: .lz4) as Data
        packed = small ?? pixels; isPacked = small != nil
    }
    var image: CGImage? {
        if let image = Self.open.object(forKey: self) { return image }
        guard let data = isPacked ? try? (packed as NSData).decompressed(using: .lz4) as Data : packed, data.count >= width * height * 4, let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        Self.open.setObject(image, forKey: self)
        return image
    }
}

final class SubtitleDecoder {
    private let handle: OpaquePointer
    private var counter = 0
    private let script: StyledScript?
    init?(_ demuxer: Demuxer, stream: Int, fonts: StyledFonts? = nil, videoHeight: Int? = nil) {
        guard let handle = gf_subtitles_open(demuxer.pointer, Int32(stream)) else { return nil }
        self.handle = handle
        script = ["ass", "ssa"].contains(demuxer.streams.first { $0.index == stream }?.codec ?? "")
            ? StyledScript(header: String(cString: gf_subtitles_header(handle)), videoHeight: videoHeight ?? demuxer.streams.first { $0.kind == .video }?.height ?? 0, fonts: fonts ?? demuxer.fonts) : nil
    }
    /// Pictures without a file around them: `extra` is what a file would say about them beside them.
    init?(codec: String, extra: Data) {
        guard let handle = extra.withUnsafeBytes({ gf_subtitles_open_alone(codec, $0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count)) }) else { return nil }
        self.handle = handle
        script = nil
    }
    deinit { gf_subtitles_close(handle) }

    /// Nil when nothing came out. A cue without text or picture means "clear".
    func decode(_ packet: Demuxer.Packet, base: Double = 0) -> [Cue]? { decode(packet.raw, base: base) }
    func decode(_ data: Data, at time: Double) -> [Cue]? {
        data.withUnsafeBytes { bytes in
            var raw = GFPacket()
            raw.pts = time; raw.dts = time; raw.data = bytes.bindMemory(to: UInt8.self).baseAddress; raw.size = Int32(bytes.count); raw.position = -1
            return decode(raw, base: 0)
        }
    }
    private func decode(_ packet: GFPacket, base: Double) -> [Cue]? {
        var raw = packet
        var sub = GFSubtitle()
        guard gf_subtitles_decode(handle, &raw, &sub) == 1 else { return nil }
        let start = sub.start - base, end = sub.end.isNaN ? Double.infinity : sub.end - base
        if sub.count == 0 { counter += 1; return [Cue(id: counter, start: start, end: start)] }
        var cues: [Cue] = []
        for i in 0..<Int(sub.count) {
            var rect = GFSubtitleRect()
            gf_subtitles_rect(handle, Int32(i), &rect)
            counter += 1
            if rect.isBitmap != 0, let rgba = rect.rgba, rect.width > 0, rect.height > 0 {
                let w = Int(rect.width), h = Int(rect.height)
                let image = PackedPicture(Data(bytes: rgba, count: w * h * 4), width: w, height: h)
                let cw = Double(rect.canvasWidth > 0 ? rect.canvasWidth : 1920), ch = Double(rect.canvasHeight > 0 ? rect.canvasHeight : 1080)
                cues.append(Cue(id: counter, start: start, end: end, image: image, frame: CGRect(x: Double(rect.x) / cw, y: Double(rect.y) / ch, width: Double(w) / cw, height: Double(h) / ch)))
            } else if let text = rect.text {
                let event = String(cString: text), (styled, plain, top) = SubtitleText.parse(event)
                let own = script?.line(event).flatMap { $0.isPlain ? nil : $0 }
                if !plain.isEmpty || own != nil { cues.append(Cue(id: counter, start: start, end: end, text: styled, plain: plain, styled: own, top: top)) }
            }
        }
        return cues.isEmpty ? nil : cues
    }
}

/// ASS events and SubRip text as styled lines: italics and bold kept, everything else (fonts, colours, positions, karaoke) dropped.
enum SubtitleText {
    static func parse(_ event: String) -> (AttributedString, String, Bool) {
        // "ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text"
        var text = event
        let fields = event.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        if fields.count == 9, Int(fields[0]) != nil { text = String(fields[8]) }
        let top = text.contains("\\an8") || text.contains("\\an7") || text.contains("\\an9")
        // Drawings and comments in braces carry no words.
        if text.contains("\\p1") { return (AttributedString(), "", false) }
        text = text.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
        var result = AttributedString()
        var plain = ""
        var italic = false, bold = false
        var rest = Substring(text)
        func append(_ piece: Substring) {
            guard !piece.isEmpty else { return }
            var part = AttributedString(String(piece))
            var intent: InlinePresentationIntent = []
            if italic { intent.insert(.emphasized) }
            if bold { intent.insert(.stronglyEmphasized) }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            result += part
            plain += piece
        }
        while !rest.isEmpty {
            if let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
                append(rest[..<open])
                let tags = rest[rest.index(after: open)..<close]
                if tags.contains("\\i1") { italic = true }
                if tags.contains("\\i0") { italic = false }
                if tags.contains("\\b1") { bold = true }
                if tags.contains("\\b0") { bold = false }
                rest = rest[rest.index(after: close)...]
            } else if let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">"), rest.distance(from: open, to: close) < 12 {
                append(rest[..<open])
                let tag = rest[rest.index(after: open)..<close].lowercased()
                if tag == "i" { italic = true } else if tag == "/i" { italic = false } else if tag == "b" { bold = true } else if tag == "/b" { bold = false }
                rest = rest[rest.index(after: close)...]
            } else { append(rest); break }
        }
        let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        return (result, trimmed, top)
    }
}

/// A whole subtitle file, read at once.
enum SubtitleFile {
    static func cues(_ data: Data, hint: String, language: String? = nil, fonts: StyledFonts? = nil, videoHeight: Int? = nil) -> [Cue] {
        let data = readable(data, language)
        guard let demuxer = try? Demuxer(source: MemoryBytes(data), hint: hint), let stream = demuxer.streams.first(where: { $0.kind == .subtitle }),
              let decoder = SubtitleDecoder(demuxer, stream: stream.index, fonts: fonts, videoHeight: videoHeight) else { return [] }
        var all: [Cue] = []
        while let packet = try? demuxer.read() {
            guard packet.stream == stream.index, let cues = decoder.decode(packet) else { continue }
            all += cues
        }
        return Cues.settle(all)
    }

    /// A disc's subtitles beside the film come as two files: the index says when and in which colours, the other holds the pictures of all languages.
    static func cues(index: Data, pictures: Data, language: String?) -> [Cue] {
        guard let text = String(data: readable(index, nil), encoding: .utf8) else { return [] }
        var extra = "", tracks: [(language: String, number: Int, entries: [(at: Double, place: Int)])] = [], delay = 0.0
        func seconds(_ s: Substring) -> Double? {
            let p = s.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
            return p.count == 4 ? p[0] * 3600 + p[1] * 60 + p[2] + p[3] / 1000 : nil
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("size:") || line.hasPrefix("palette:") { extra += line + "\n" }
            else if line.hasPrefix("id:") {
                let parts = line.dropFirst(3).split(separator: ",")
                let number = parts.first { $0.contains("index") }?.split(separator: ":").last.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? tracks.count
                tracks.append((parts.first?.trimmingCharacters(in: .whitespaces) ?? "", number, []))
                delay = 0
            } else if line.hasPrefix("delay:") { delay += seconds(line.dropFirst(6).drop { $0 == " " || $0 == "-" }).map { line.contains("-") ? -$0 : $0 } ?? 0 }
            else if line.hasPrefix("timestamp:"), !tracks.isEmpty, let comma = line.firstIndex(of: ","), let at = seconds(line[line.index(line.startIndex, offsetBy: 10)..<comma]),
                    let place = line.range(of: "filepos:").flatMap({ Int(line[$0.upperBound...].trimmingCharacters(in: .whitespaces), radix: 16) }) {
                tracks[tracks.count - 1].entries.append((at + delay, place))
            }
        }
        let filled = tracks.filter { !$0.entries.isEmpty }
        guard let track = filled.first(where: { language != nil && Languages.canonical($0.language) == language }) ?? filled.first,
              let decoder = SubtitleDecoder(codec: "dvd_subtitle", extra: Data(extra.utf8)) else { return [] }
        let bytes = [UInt8](pictures)
        var all: [Cue] = []
        for entry in track.entries {
            if let packet = picture(bytes, entry.place, track: UInt8(truncatingIfNeeded: 0x20 + track.number)), let cues = decoder.decode(packet, at: entry.at) { all += cues }
        }
        return Cues.settle(all)
    }
    /// One picture out of a disc's stream, where it lies in pieces among others.
    private static func picture(_ b: [UInt8], _ place: Int, track: UInt8) -> Data? {
        var i = place, found = Data(), length = 0
        while i + 9 < b.count, found.count < 1 << 20 {
            guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else { return nil }
            switch b[i + 3] {
            case 0xBA:
                guard i + 14 <= b.count else { return nil }
                // The newer kind says how much filler follows; the older is always twelve long.
                i += b[i + 4] >> 6 == 1 ? 14 + Int(b[i + 13] & 7) : 12
            case 0xB9: return nil
            case 0xBD:
                let size = Int(b[i + 4]) << 8 | Int(b[i + 5]), end = i + 6 + size, from = i + 9 + Int(b[i + 8])
                guard end <= b.count, from < end else { return nil }
                if b[from] == track {
                    found.append(contentsOf: b[(from + 1)..<end])
                    if length == 0, found.count >= 2 { length = Int(found[0]) << 8 | Int(found[1]) }
                    if length > 0, found.count >= length { return found.prefix(length) }
                }
                i = end
            default: i += 6 + (Int(b[i + 4]) << 8 | Int(b[i + 5]))
            }
        }
        return nil
    }

    /// Older subtitle files are written in their country's own alphabet instead of Unicode and don't say which: read as they are,
    /// every ä or й came out as nonsense. The track's language tells, and without one, what makes the most sense of it.
    static func readable(_ data: Data, _ language: String?) -> Data {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { return data.dropFirst(3) + Data() }
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16).map { Data($0.utf8) } ?? data }
        // Pictures, not text.
        if data.prefix(4096).contains(0) || String(data: data, encoding: .utf8) != nil { return data }
        let kinds: [CFStringEncodings] = switch language {
        case "pl", "cs", "sk", "hu", "sl", "hr", "bs", "ro", "sq": [.windowsLatin2]
        case "ru", "uk", "bg", "sr", "mk", "be": [.windowsCyrillic]
        case "el": [.windowsGreek]
        case "tr": [.windowsLatin5]
        case "he": [.windowsHebrew]
        case "ar", "fa": [.windowsArabic]
        case "et", "lv", "lt": [.windowsBalticRim]
        case "vi": [.windowsVietnamese]
        case "th": [.dosThai]
        case "ja": [.EUC_JP, .dosJapanese]
        case "ko": [.dosKorean]
        case "zh": [.GB_18030_2000, .big5]
        default: []
        }
        // A file somebody saved as something else than its language's: one that has a character it can't have isn't it.
        for kind in kinds { if let text = String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(kind.rawValue)))) { return Data(text.utf8) } }
        if language == nil {
            var text: NSString?
            if NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false], convertedString: &text, usedLossyConversion: nil) != 0, let text { return Data((text as String).utf8) }
        }
        return (String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)).map { Data($0.utf8) } ?? data
    }
}

enum Cues {
    /// Pictures that last "until the next one" end where the next begins, and empty ones only mark that end.
    static func settle(_ cues: [Cue]) -> [Cue] {
        let sorted = cues.sorted { $0.start < $1.start }
        var result: [Cue] = []
        for (i, cue) in sorted.enumerated() {
            if cue.text == nil, cue.image == nil, cue.styled == nil { continue }
            var cue = cue
            if cue.end.isInfinite || cue.end <= cue.start {
                let next = sorted[(i + 1)...].first { $0.start > cue.start }
                cue.end = next?.start ?? cue.start + 5
            }
            result.append(cue)
        }
        return result
    }
}

// MARK: - Video samples

/// Turns packets of one video stream into samples the Mac's decoder takes: length-prefixed NAL units with a format description.
final class VideoFormat {
    /// `soft`: decoded here, not by the hardware. Its packets stay as they are.
    enum Codec { case h264, hevc, dolbyVision, av1, soft, other }
    let codec: Codec
    private(set) var description: CMVideoFormatDescription?
    private let annexB: Bool
    private var nalLength = 4
    private var parameterSets: [Data] = []
    /// What was in force from when on, in a film put together from several encodings. The first is what the file says beside the picture.
    /// Jumping back over a change, the pictures there need the ones before it: with the later ones they came out grey.
    private var past: [(from: Double, sets: [Data], description: CMVideoFormatDescription?)] = []
    private let stream: GFStream
    /// Dolby Vision layers the Mac shouldn't see when it only shows the HDR base.
    private let dropsDoviNals: Bool

    var isSupported: Bool { description != nil }

    /// What a sample for the own decoder says it is. Nothing of the system's ever sees it.
    static let softType: CMVideoCodecType = 0x6766_7377

    init(_ s: GFStream, soft: Bool = false) {
        stream = s
        let name = Self.string(s.codec)
        let isDoviOnly = s.hasDovi != 0 && s.doviProfile == 5
        codec = switch name {
        // The hardware decodes interlaced pictures but leaves the halves as they are.
        case "h264": soft || s.isInterlaced != 0 ? .soft : .h264
        case "hevc": isDoviOnly ? .dolbyVision : soft ? .soft : .hevc
        // Hardware for it is only in newer devices (from M3 and A17 Pro on).
        case "av1": Self.hasAV1 && !soft ? .av1 : .soft
        default: SoftVideo.can(name) ? .soft : .other
        }
        dropsDoviNals = codec == .hevc && s.hasDovi != 0
        var extra = s.extradata.map { Data(bytes: $0, count: Int(s.extradataSize)) } ?? Data()
        annexB = extra.isEmpty || extra.starts(with: [0, 0, 0, 1]) || extra.starts(with: [0, 0, 1])
        switch codec {
        case .h264, .hevc, .dolbyVision:
            if annexB {
                if !extra.isEmpty { learn(Self.nals(extra)) }
            } else {
                let at = codec == .h264 ? 4 : 21
                nalLength = Int(extra.count > at ? extra[at] & 3 : 3) + 1
                // Shorter lengths are rewritten as four bytes, so that's what the description has to say too.
                if extra.count > at { extra[at] |= 3 }
                parameterSets = Self.sets(in: extra, h264: codec == .h264)
                description = make(atoms: [codec == .h264 ? "avcC" : "hvcC": extra] .merging(dovi()) { a, _ in a })
            }
        case .av1:
            if !extra.isEmpty { description = make(atoms: ["av1C": extra]) }
        case .soft: description = make(atoms: [:])
        case .other: break
        }
        past = [(-.infinity, parameterSets, description)]
    }

    private static func string<T>(_ tuple: T) -> String { withUnsafeBytes(of: tuple) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) } }

    /// For a test: as on a device without it.
    static let hasAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && !(AppInfo.isDriven && UserDefaults.standard.bool(forKey: "noAV1"))

    /// Whether this Mac decodes it in hardware (or at all).
    static func canDecode(codec: String, doviProfile: Int?) -> Bool {
        switch codec {
        case "h264": return true
        case "hevc": return doviProfile == 5 ? VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC) : VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case "av1": return hasAV1 || SoftVideo.can(codec)
        case "msmpeg4", "msmpeg4v1", "msmpeg4v2": return SoftVideo.can("msmpeg4v3")
        case "mpeg2": return SoftVideo.can("mpeg2video")
        default: return SoftVideo.can(codec)
        }
    }

    private func dovi() -> [String: Data] {
        guard codec == .dolbyVision else { return [:] }
        // dvcC: version 1.0, profile, level, flags, compatibility.
        var bytes = [UInt8](repeating: 0, count: 24)
        bytes[0] = 1; bytes[1] = 0
        let p = UInt16(stream.doviProfile & 0x7f), l = UInt16(stream.doviLevel & 0x3f)
        let packed = p << 9 | l << 3 | UInt16(stream.doviRpu & 1) << 2 | UInt16(stream.doviEl & 1) << 1 | UInt16(stream.doviBl & 1)
        bytes[2] = UInt8(packed >> 8); bytes[3] = UInt8(packed & 0xff)
        bytes[4] = UInt8((stream.doviCompatibility & 0xf) << 4)
        return ["dvcC": Data(bytes)]
    }

    /// Colours, and for HDR how bright it was made to be: also for the pictures of the own decoder.
    var extensions: [CFString: Any] {
        var ext = Colours.tags(primaries: stream.primaries, transfer: stream.transfer, matrix: stream.matrix, width: Int(stream.width), height: Int(stream.height), sampleAspect: stream.sampleAspect)
        if stream.fullRange != 0 { ext[kCMFormatDescriptionExtension_FullRangeVideo] = true }
        if stream.hasLightLevel != 0 {
            ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] = Data([UInt8(stream.maxCLL >> 8 & 0xff), UInt8(stream.maxCLL & 0xff), UInt8(stream.maxFALL >> 8 & 0xff), UInt8(stream.maxFALL & 0xff)])
        }
        if stream.hasMastering != 0 {
            // SMPTE ST 2086 as in the mdcv box: G, B, R primaries and white point in 0.00002 steps, luminance in 0.0001 cd/m².
            var d = Data()
            func u16(_ v: Double) { let x = UInt16(clamping: Int((v / 0.00002).rounded())); d.append(UInt8(x >> 8)); d.append(UInt8(x & 0xff)) }
            func u32(_ v: Double) { let x = UInt32(clamping: Int((v / 0.0001).rounded())); for s in [24, 16, 8, 0] { d.append(UInt8(x >> UInt32(s) & 0xff)) } }
            let p = withUnsafeBytes(of: stream.display) { Array($0.bindMemory(to: Double.self)) }
            for i in [1, 2, 0] { u16(p[i * 2]); u16(p[i * 2 + 1]) }
            u16(p[6]); u16(p[7]); u32(stream.maxLuminance); u32(stream.minLuminance)
            ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = d
        }
        return ext
    }

    private func make(atoms: [String: Data]) -> CMVideoFormatDescription? {
        var ext = extensions
        ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = atoms
        let type: CMVideoCodecType = switch codec { case .h264: kCMVideoCodecType_H264; case .hevc: kCMVideoCodecType_HEVC; case .dolbyVision: kCMVideoCodecType_DolbyVisionHEVC; case .av1: kCMVideoCodecType_AV1; case .soft: Self.softType; case .other: 0 }
        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: type, width: stream.width, height: stream.height, extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        return fd
    }

    /// NAL units of an Annex B stream.
    private static func nals(_ data: Data) -> [Data] {
        var result: [Data] = []
        data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            var i = 0, start = -1
            while i + 2 < n {
                if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                    if start >= 0 {
                        var end = i
                        while end > start, b[end - 1] == 0 { end -= 1 }
                        if end > start { result.append(Data(b[start..<end])) }
                    }
                    i += 3; start = i
                } else { i += 1 }
            }
            if start >= 0, start < n { result.append(Data(b[start..<n])) }
        }
        return result
    }

    private func type(_ nal: Data) -> Int { codec == .h264 ? Int(nal[nal.startIndex] & 0x1f) : Int(nal[nal.startIndex] >> 1 & 0x3f) }

    /// Its kind and its own number: a film may have several of a kind in use at once, each with a number of its own.
    private func name(_ set: Data) -> Int {
        let kind = type(set)
        // Without the bytes put in so nothing looks like a start code.
        var b: [UInt8] = [], zeros = 0
        for x in set.dropFirst(codec == .h264 ? 1 : 2).prefix(80) {
            if zeros >= 2, x == 3 { zeros = 0; continue }
            zeros = x == 0 ? zeros + 1 : 0
            b.append(x)
        }
        var at = 0
        func bit() -> Int { defer { at += 1 }; return at / 8 < b.count ? Int(b[at / 8] >> (7 - at % 8) & 1) : 1 }
        func bits(_ n: Int) -> Int { (0..<n).reduce(0) { v, _ in v << 1 | bit() } }
        func number() -> Int { var n = 0; while n < 24, bit() == 0 { n += 1 }; return (1 << n) - 1 + bits(n) }
        let id: Int
        switch (codec == .h264, kind) {
        case (true, 7): at = 24; id = number()
        case (true, _): id = number()
        case (false, 32): id = bits(4)
        case (false, 33):
            _ = bits(4); let layers = bits(3); _ = bit()
            at += 96
            if layers > 0 {
                let has = (0..<8).map { i in i < layers ? (bit() == 1, bit() == 1) : (bits(2) < 0, false) }
                for (profile, level) in has { at += (profile ? 88 : 0) + (level ? 8 : 0) }
            }
            id = number()
        default: id = number()
        }
        return kind << 8 | min(id, 255)
    }

    /// The parameter sets a file keeps beside the picture.
    private static func sets(in extra: Data, h264: Bool) -> [Data] {
        let b = [UInt8](extra)
        var sets: [Data] = [], i = h264 ? 5 : 22
        func take(_ count: Int) {
            for _ in 0..<count {
                guard i + 2 <= b.count else { return }
                let n = Int(b[i]) << 8 | Int(b[i + 1]); i += 2
                guard n > 0, i + n <= b.count else { return }
                sets.append(Data(b[i..<(i + n)])); i += n
            }
        }
        guard b.count > i + 1 else { return [] }
        if h264 {
            let many = Int(b[i] & 31); i += 1; take(many)
            if i < b.count { let more = Int(b[i]); i += 1; take(more) }
        } else {
            let arrays = Int(b[i]); i += 1
            for _ in 0..<arrays {
                guard i + 3 <= b.count else { break }
                let kind = b[i] & 63, many = Int(b[i + 1]) << 8 | Int(b[i + 2]); i += 3
                let before = sets.count
                take(many)
                if !(32...34).contains(kind) { sets.removeSubrange(before...) }
            }
        }
        return sets
    }

    /// At a whole picture: back to what counted there, if a jump led over a change.
    private func recall(at time: Double) {
        guard past.count > 1, !time.isNaN, let then = past.last(where: { $0.from <= time + 0.001 }), then.sets != parameterSets, then.description != nil else { return }
        parameterSets = then.sets; description = then.description
    }
    private func remember(at time: Double) {
        guard !time.isNaN, description != nil else { return }
        if let first = past.first, first.description == nil { past[0] = (-.infinity, parameterSets, description); return }
        guard let i = past.lastIndex(where: { $0.from <= time + 0.001 }), past[i].sets != parameterSets else { return }
        // The same change met a little earlier, after a jump to its middle: from here on.
        if i + 1 < past.count, past[i + 1].sets == parameterSets { past[i + 1].from = time } else { past.insert((time, parameterSets, description), at: i + 1) }
        if past.count > 400 { past.remove(at: 1) }
    }

    /// Picks up parameter sets; a new set of them (another resolution) makes a new description.
    private func learn(_ nals: [Data]) {
        let wanted: Set<Int> = codec == .h264 ? [7, 8] : [32, 33, 34]
        let sets = nals.filter { $0.count > 2 && wanted.contains(type($0)) }
        guard !sets.isEmpty else { return }
        var merged = parameterSets
        for set in sets {
            let n = name(set)
            if let i = merged.firstIndex(where: { name($0) == n }) { merged[i] = set } else { merged.append(set) }
        }
        guard merged != parameterSets || description == nil else { return }
        merged = merged.map { (name($0), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
        guard merged != parameterSets || description == nil else { return }
        parameterSets = merged
        guard Set(merged.map(type)).isSuperset(of: wanted) else { return }
        var fd: CMFormatDescription?
        let pointers = merged.map { d -> UnsafeMutablePointer<UInt8> in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: d.count); d.copyBytes(to: p, count: d.count); return p }
        defer { pointers.forEach { $0.deallocate() } }
        let sizes = merged.map(\.count)
        let ptrs = pointers.map { UnsafePointer($0) }
        let ext = extensions
        if codec == .h264 {
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: merged.count, parameterSetPointers: ptrs, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
            // This way in takes only what the picture itself says about its colours and shape: the rest is put in here.
            if let plain = fd, let own = CMFormatDescriptionGetExtensions(plain) as? [CFString: Any] {
                var all = own.merging(ext) { said, _ in said }
                if let shape = ext[kCMFormatDescriptionExtension_PixelAspectRatio] { all[kCMFormatDescriptionExtension_PixelAspectRatio] = shape }
                let size = CMVideoFormatDescriptionGetDimensions(plain)
                var whole: CMFormatDescription?
                CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: size.width, height: size.height, extensions: all as CFDictionary, formatDescriptionOut: &whole)
                fd = whole ?? plain
            }
        } else {
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: merged.count, parameterSetPointers: ptrs, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        }
        if let fd { description = fd }
    }

    /// Films put together from several encodings bring new parameter sets along with the picture, though the file has only the first
    /// ones beside it: the rest of such a film was grey, or nothing at all.
    private func learnInside(_ packet: Demuxer.Packet) {
        let b = packet.data, n = b.count
        var i = 0, found: [Data] = []
        while i + nalLength < n {
            var length = 0
            for k in 0..<nalLength { length = length << 8 | Int(b[i + k]) }
            i += nalLength
            guard length > 0, i + length <= n else { return }
            let t = codec == .h264 ? Int(b[i] & 31) : Int(b[i] >> 1 & 63)
            // They come before the picture itself.
            if codec == .h264 ? (1...5).contains(t) : t < 32 { break }
            if codec == .h264 ? t == 7 || t == 8 : (32...34).contains(t) { found.append(Data(b[i..<(i + length)])) }
            i += length
        }
        if !found.isEmpty { learn(found) }
    }

    /// The packet in the form the decoder takes, or nil if it can't be used (no description yet).
    func sampleData(_ packet: Demuxer.Packet) -> Data? {
        if codec == .soft { return Data(packet.data) }
        let time = packet.pts.isNaN ? packet.dts : packet.pts
        if packet.keyframe { recall(at: time) }
        defer { if packet.keyframe || packet.newExtradata != nil { remember(at: time) } }
        if let extra = packet.newExtradata, extra.count > 0 {
            let data = Data(extra)
            if annexB || data.starts(with: [0, 0, 0, 1]) || data.starts(with: [0, 0, 1]) { learn(Self.nals(data)) }
            else if codec == .h264 || codec == .hevc {
                // Its own size comes with it: made from the first one's numbers, the picture kept the first one's shape.
                let at = codec == .h264 ? 4 : 21, sets = Self.sets(in: data, h264: codec == .h264)
                if data.count > at, !sets.isEmpty { nalLength = Int(data[data.startIndex + at] & 3) + 1; parameterSets = []; learn(sets) }
            }
        }
        if annexB, codec != .av1 {
            let units = Self.nals(Data(packet.data))
            learn(units)
            guard description != nil else { return nil }
            var out = Data(capacity: packet.data.count + 64)
            for nal in units where !nal.isEmpty {
                let t = type(nal)
                // Access unit delimiters and filler only cost time; Dolby Vision layers confuse a plain HEVC decoder.
                if codec == .h264 ? (t == 9 || t == 12) : (t == 35 || t == 38 || (dropsDoviNals && (t == 62 || t == 63))) { continue }
                var length = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
                out.append(nal)
            }
            return out
        }
        guard description != nil else { return nil }
        if packet.keyframe, codec == .h264 || codec == .hevc { learnInside(packet) }
        if dropsDoviNals || nalLength != 4 {
            // Rewritten with four-byte lengths, without the Dolby Vision layers.
            var out = Data(capacity: packet.data.count)
            var i = 0
            let b = packet.data, n = b.count
            while i + nalLength <= n {
                var length = 0
                for k in 0..<nalLength { length = length << 8 | Int(b[i + k]) }
                i += nalLength
                guard length > 0, i + length <= n else { break }
                let t = Int(b[i] >> 1 & 0x3f)
                if !(dropsDoviNals && (t == 62 || t == 63)) {
                    var be = UInt32(length).bigEndian
                    withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
                    out.append(contentsOf: UnsafeBufferPointer(rebasing: b[i..<(i + length)]))
                }
                i += length
            }
            return out
        }
        return Data(packet.data)
    }
}
