import CoreImage
import CryptoKit
import SwiftUI

/// Covers stay here until there are too many, the ones not seen for longest go first. The system's own cache forgets
/// everything whenever the app is in the background, and then every page would fade in anew when you come back.
/// Pictures that turned out to be one flat colour: a blank frame the server took for an episode without one of its own.
private final class Blanks: @unchecked Sendable {
    private let lock = NSLock()
    private var all = Set<String>()
    private var gone: [String: ContinuousClock.Instant] = [:]
    func insert(_ path: String) { lock.lock(); all.insert(path); lock.unlock() }

    /// The server says it hasn't got it, and some take ten seconds to say so. Asked over and over, those held up all the others.
    func isGone(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return gone[path].map { $0.duration(to: .now) < .seconds(600) } ?? false }
    func wentMissing(_ path: String) { lock.lock(); gone[path] = .now; lock.unlock() }

    /// How long a server gets before Plex is asked too: one that has listed pictures it hasn't got will do so again.
    private var doubtful = Set<Substring>()
    func patience(_ path: String) -> Duration { lock.lock(); defer { lock.unlock() }; return .milliseconds(doubtful.contains(path.prefix { $0 != "|" }) ? 500 : 1200) }
    func doubt(_ path: String) { lock.lock(); doubtful.insert(path.prefix { $0 != "|" }); lock.unlock() }
    func contains(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return all.contains(path) }

    /// All of it within a few steps of one colour, at 8 × 8.
    static func isFlat(_ image: CGImage) -> Bool {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        for channel in 0..<3 {
            let values = stride(from: channel, to: pixels.count, by: 4).map { Int(pixels[$0]) }
            guard let low = values.min(), let high = values.max(), high - low <= 6 else { return false }
        }
        return true
    }
}

private final class PictureMemory: @unchecked Sendable {
    private struct Kept { let image: PlatformImage, cost: Int; var seen: Int }
    private let lock = NSLock()
    private var all: [String: Kept] = [:]
    private var total = 0, clock = 0
    private static let limit = 200 << 20
    private var pressure: DispatchSourceMemoryPressure?

    init() {
        #if os(iOS)
        // Still enough for what's on the screen.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in self?.trim(to: 70 << 20) }
        #endif
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .global())
        source.setEventHandler { [weak self] in self?.trim(to: 40 << 20) }
        source.activate()
        pressure = source
    }

    subscript(_ key: String) -> PlatformImage? {
        lock.withLock { clock += 1; all[key]?.seen = clock; return all[key]?.image }
    }
    func keep(_ image: PlatformImage, _ key: String, cost: Int) {
        let full = lock.withLock {
            clock += 1
            total += cost - (all[key]?.cost ?? 0)
            all[key] = Kept(image: image, cost: cost, seen: clock)
            return total > Self.limit
        }
        if full { trim(to: Self.limit * 4 / 5) }
    }
    private func trim(to size: Int) {
        lock.withLock {
            guard total > size else { return }
            for (key, one) in all.sorted(by: { $0.value.seen < $1.value.seen }) {
                all[key] = nil; total -= one.cost
                if total <= size { break }
            }
        }
    }
}

/// Loads covers through the server's resizer, keeps them in memory and on disk.
actor ImageLoader {
    static let shared = ImageLoader()

    private nonisolated let memory = PictureMemory()
    private nonisolated let blanks = Blanks()
    /// Loaded, and nothing on it: better left out for another picture.
    nonisolated func isBlank(_ path: String) -> Bool { blanks.contains(path) || blanks.isGone(path) }
    private nonisolated let disk = PictureDisk()
    private nonisolated let line = PictureLine()
    private nonisolated let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 16
        return URLSession(configuration: config)
    }()

    /// `path` is "server|/path/on/it", as `Item.image` makes it. Wider pictures are asked for as wide as they are.
    private static func key(_ path: String, _ size: Int) -> String { "\(size)|\(path)" }

    /// Already loaded: shown immediately, without a fade.
    nonisolated func cached(_ path: String, size: Int) -> PlatformImage? { memory[Self.key(path, size)] }

    /// The cover in any size, to show while the right one is on its way.
    nonisolated func standIn(_ path: String) -> PlatformImage? {
        for size in [1920, 1280, 960, 640, 400, 240, 160, 120] { if let hit = cached(path, size: size) { return hit } }
        return nil
    }

    nonisolated func image(_ path: String, size: Int) async -> PlatformImage? {
        let key = Self.key(path, size)
        if let hit = memory[key] { return hit }
        // Those that lie here don't stand in line behind those that have to come from the server.
        let here = await Task.detached(priority: .userInitiated) { [self] () -> PlatformImage? in
            guard let data = disk.read(key) else { return nil }
            if let image = decoded(data, path, size) { return image }
            disk.remove(key)
            return nil
        }.value
        if let here { memory.keep(here, key, cost: size * size * 4); return here }
        guard !Task.isCancelled, !blanks.isGone(path) else { return nil }
        return await line.fetch(key, from: String(path.prefix { $0 != "|" })) { [self] in
            let began = ContinuousClock.now
            let (url, original, away) = await Self.places(path, size: size)
            // What was found in the meantime.
            func keep(_ image: PlatformImage, _ data: Data?) {
                if let data { disk.write(data, key) }
                memory.keep(image, key, cost: size * size * 4)
            }
            guard !away, let url else {
                let image = DownloadFiles.picture(path).flatMap { decoded($0, path, size) }
                if let image { keep(image, nil) } else if AppInfo.isDriven, !away { print("PICTURE missing", size, path, "no address") }
                return image
            }
            let own = Task { await fromServer(url, original, path, size) }
            // Not a task group: that waits for all its parts, so what was long there would stand behind the server's slow answer.
            enum Step { case own(Loaded), late, away((Data, PlatformImage)?) }
            let (steps, next) = AsyncStream.makeStream(of: Step.self)
            Task { next.yield(.own(await own.value)) }
            Task { try? await Task.sleep(for: blanks.patience(path)); next.yield(.late) }
            var answer: Loaded?, askedAway = false, cameBack = false
            for await step in steps {
                switch step {
                case .own(.came(let data, let image)):
                    keep(image, data)
                    if AppInfo.isDriven { print("PICTURE came", size, ContinuousClock.now - began) }
                    return image
                case .away((let data, let image)?):
                    // The server's own wins in the end, should it still come. Only if it hasn't got one is this kept for good.
                    if case .gone = answer { keep(image, data) } else {
                        keep(image, nil)
                        blanks.doubt(path)
                        Task.detached { [disk] in
                            switch await own.value { case .came(let own, _): disk.write(own, key); case .gone: disk.write(data, key); case .failed: break }
                        }
                    }
                    if AppInfo.isDriven { print("PICTURE from Plex", size, ContinuousClock.now - began) }
                    return image
                case .own(let failure): answer = failure
                case .late: break
                case .away(nil): cameBack = true
                }
                if !askedAway { askedAway = true; Task { next.yield(.away(await fromPlex(path, size))) } }
                if answer != nil, cameBack { break }
            }
            if let data = DownloadFiles.picture(path), let image = decoded(data, path, size) { keep(image, nil); return image }
            if case .gone = answer { blanks.wentMissing(path) }
            if AppInfo.isDriven { print("PICTURE missing", size, path, answer ?? .gone, "after", ContinuousClock.now - began) }
            return nil
        }
    }

    private enum Loaded: @unchecked Sendable, CustomStringConvertible {
        case came(Data, PlatformImage), gone, failed(String)
        var description: String { switch self { case .came: "came"; case .gone: "gone"; case .failed(let why): why } }
    }

    private nonisolated func fromServer(_ url: URL, _ original: URL?, _ path: String, _ size: Int) async -> Loaded {
        var trouble = ""
        // Some the server can't make smaller. It may still hand them out as they are.
        for url in [url, original].compactMap({ $0 }) {
            do {
                let (data, response) = try await session.data(from: url), code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { blanks.doubt(path); return .gone }
                if code == 200, let image = decoded(data, path, size) { return .came(data, image) }
                trouble = "answer \(code)"
            } catch { return .failed("\((error as NSError).code)") }
        }
        return .failed(trouble)
    }

    /// Some Plex servers list pictures they haven't got: they'd fetch them first, try for ten seconds and give up. Plex itself has them.
    private nonisolated func fromPlex(_ path: String, _ size: Int) async -> (Data, PlatformImage)? {
        guard let url = await PlexTrailers.picture(path, width: size), let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, let image = decoded(data, path, size) else { return nil }
        return (data, image)
    }

    /// Decoded here, not on the main thread while scrolling.
    private nonisolated func decoded(_ data: Data, _ path: String, _ size: Int) -> PlatformImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        if Blanks.isFlat(decoded) { blanks.insert(path) }
        return PlatformImage.from(decoded)
    }

    /// Where it lies in the wanted size, where as it is, and whether there's no asking for it now.
    @MainActor private static func places(_ path: String, size: Int) -> (URL?, URL?, Bool) {
        (url(path, size: size), url(path, size: nil), LibraryStore.shared.showsDownloads)
    }

    @MainActor private static func url(_ key: String, size: Int?) -> URL? {
        guard let bar = key.firstIndex(of: "|") else { return size.flatMap { LibraryStore.shared.anyClient?.imageURL(key, width: $0, height: $0) } }
        let server = String(key[..<bar]), path = String(key[key.index(after: bar)...])
        if path.hasPrefix("http") { return URL(string: path) }
        // The server sizes it: a poster's height is half again its width, a backdrop's a little more than half.
        let clean = path.replacingOccurrences(of: "#wide", with: "").replacingOccurrences(of: "#square", with: "")
        // Only from its own server: another one has something else under the same number, or nothing.
        guard let client = server.isEmpty ? LibraryStore.shared.anyClient : LibraryStore.shared.reached(server) else { return nil }
        guard let size else { return client.originalImageURL(clean) }
        let height = path.hasSuffix("#wide") ? size * 9 / 16 : path.hasSuffix("#square") ? size : size * 3 / 2
        return client.imageURL(clean, width: size, height: height)
    }

    // MARK: People

    nonisolated func cachedPicture(_ url: URL) -> PlatformImage? { memory["person|" + url.absoluteString] }

    /// Somebody's picture from the Plex account. Kept as a file of its own: the server asks for them not to be cached, and they'd come anew every time.
    func picture(_ url: URL) async -> PlatformImage? {
        let key = "person|" + url.absoluteString
        if let hit = memory[key] { return hit }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("\(Bundle.main.bundleIdentifier ?? AppInfo.folder)/People")
        let file = folder.appendingPathComponent(SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined())
        let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) } ?? .infinity
        var data = try? Data(contentsOf: file)
        // Somebody may have chosen a new one: looked up once a day.
        if data == nil || age > 86400, let (new, response) = try? await session.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)), (response as? HTTPURLResponse)?.statusCode == 200 {
            data = new
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? new.write(to: file, options: .atomic)
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 120, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options).map({ PlatformImage.from($0) }) else { return nil }
        memory.keep(image, key, cost: 120 * 120 * 4)
        return image
    }

    private static let filters = CIContext(options: [.cacheIntermediates: false])

    /// The picture blurred, by so much of its width. Small, in sixteen bits a channel: drawn many times larger, eight would show as steps.
    func soft(_ path: String, blur: CGFloat) async -> CGImage? {
        guard let picture = await image(path, size: 1280) else { return nil }
        #if os(macOS)
        let pixels = picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let pixels = picture.cgImage
        #endif
        guard let pixels, pixels.width > 0 else { return nil }
        let width: CGFloat = 480, scale = width / CGFloat(pixels.width), frame = CGRect(x: 0, y: 0, width: width, height: (CGFloat(pixels.height) * scale).rounded())
        let image = CIImage(cgImage: pixels).transformed(by: CGAffineTransform(scaleX: scale, y: scale)).clampedToExtent()
            // On the colours as they are stored, as SwiftUI's own blur does it.
            .applyingFilter("CILinearToSRGBToneCurve").applyingGaussianBlur(sigma: Double(blur * width)).applyingFilter("CISRGBToneCurveToLinear")
        return Self.filters.createCGImage(image, from: frame, format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
    }

    /// The cover as soft, slightly muted colour.
    func wash(_ path: String) async -> PlatformImage? {
        let key = "wash|" + path
        if let hit = memory[key] { return hit }
        guard let cover = await image(path, size: 120) else { return nil }
        #if os(macOS)
        let pixels = cover.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let pixels = cover.cgImage
        #endif
        guard let pixels else { return nil }
        let whole = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        let soft = CIImage(cgImage: pixels).clampedToExtent()
            .applyingGaussianBlur(sigma: Double(pixels.width) / 5)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.85, kCIInputContrastKey: 0.6])
            // The middle only: edges repeat themselves.
            .cropped(to: whole.insetBy(dx: whole.width * 0.1, dy: whole.height * 0.1))
        guard let result = Self.filters.createCGImage(soft, from: soft.extent) else { return nil }
        let image = PlatformImage.from(result)
        memory.keep(image, key, cost: result.width * result.height * 4)
        return image
    }
}

struct Artwork: View {
    enum Shape { case rounded(CGFloat), circle }

    private let asked: String?
    /// Pixels to request.
    var pixels = 360
    var shape = Shape.rounded(8)
    var symbol = "film"
    /// Width to height: 2:3 for posters, 16:9 for backdrops and stills, 1 for faces.
    var aspect: CGFloat = 2.0 / 3
    /// Shown instead when there's no picture, or it's blank: the show's backdrop for an episode without a still of its own.
    var fallback: String? = nil

    @State private var image: PlatformImage?
    @State private var loadedPath: String?
    @State private var blank = false
    init(path: String?, pixels: Int = 360, shape: Shape = .rounded(8), symbol: String = "film", aspect: CGFloat = 2.0 / 3, fallback: String? = nil) {
        asked = path; self.pixels = pixels; self.shape = shape; self.symbol = symbol; self.aspect = aspect; self.fallback = fallback
    }
    private var path: String? { (asked == nil || blank || asked.map(ImageLoader.shared.isBlank) == true) && fallback != nil ? fallback : asked }

    private var outline: AnyShape {
        switch shape {
        case .rounded(let r): AnyShape(RoundedRectangle(cornerRadius: r, style: .continuous))
        case .circle: AnyShape(Circle())
        }
    }

    var body: some View {
        let shown = (loadedPath == path ? image : nil) ?? path.flatMap { ImageLoader.shared.cached($0, size: pixels) ?? ImageLoader.shared.standIn($0) }
        Rectangle()
            .fill(.quaternary.opacity(0.6))
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let shown {
                    Image(platform: shown).resizable().interpolation(.high).scaledToFill().transition(.opacity)
                } else {
                    GeometryReader { geo in
                        Image(systemName: symbol)
                            .font(.system(size: min(geo.size.width, geo.size.height) * 0.3, weight: .light))
                            .foregroundStyle(.tertiary)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }
            .clipShape(outline)
            .overlay { outline.stroke(.white.opacity(0.1), lineWidth: 0.5) }
            .accessibilityHidden(true)
            // One that didn't come is asked for again as soon as there's reason to, not only after a while.
            .task(id: "\(path ?? "")|\(shown == nil ? PictureWave.shared.count : -1)") {
                guard let path else { image = nil; loadedPath = nil; return }
                if let hit = ImageLoader.shared.cached(path, size: pixels) { image = hit; loadedPath = path; return }
                // Covers that only fly past while scrolling aren't worth a request.
                let asked = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(40))
                for turn in 0... {
                    guard !Task.isCancelled else { return }
                    let hadOne = ImageLoader.shared.standIn(path) != nil
                    let found = await ImageLoader.shared.image(path, size: pixels)
                    guard !Task.isCancelled else { return }
                    if path == self.asked, fallback != nil, ImageLoader.shared.isBlank(path) { blank = true; return }
                    if let new = found {
                        guard !Task.isCancelled else { return }
                        // The same picture, only sharper: it just takes the place of the other. Fading would tear it apart while it flies.
                        // From disk it's there in a blink, and a page full of covers fading in is just restless.
                        if hadOne || ContinuousClock.now - asked < .milliseconds(160) { image = new; loadedPath = path } else { withAnimation(.easeOut(duration: 0.2)) { image = new; loadedPath = path } }
                        return
                    }
                    // For as long as it's on the screen.
                    try? await Task.sleep(for: .seconds([1, 2, 4, 8, 15, 30, 60][min(turn, 6)]))
                }
            }
    }
}

/// A cover blurred beyond recognition. Worked out once as a small picture: blurring live costs the graphics chip dearly in every frame.
struct BlurredCover: View {
    let path: String?
    @State private var image: PlatformImage?
    @State private var shownPath: String?

    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(platform: image).resizable().interpolation(.high).scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .id(shownPath).transition(.opacity)
            }
        }
        .task(id: path) {
            let new = await path.asyncMap { await ImageLoader.shared.wash($0) }
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: image == nil ? 0.4 : 1.2)) { image = new ?? nil; shownPath = path }
        }
    }
}

/// A backdrop blurred, filling its place. Worked out once, not in every frame: over a film in full screen, that alone cost it pictures.
struct SoftPicture: View {
    let path: String?
    /// How far, as a share of the width it's drawn at.
    let blur: CGFloat
    @State private var image: CGImage?

    var body: some View {
        Color.clear.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill().transition(.opacity) }
        }
        .accessibilityHidden(true)
        .task(id: path) {
            guard let path else { image = nil; return }
            for wait in [1, 2, 4, 8, 15] {
                if let new = await ImageLoader.shared.soft(path, blur: blur) {
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.25)) { image = new }
                    return
                }
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }
}

/// Behind the player and lyrics: the cover's own colours as soft light, rich but always dark enough for white text.
struct ArtworkBackdrop: View {
    let path: String?
    @State private var tones = ArtworkBackdrop.plain
    private static let plain = [Tone](repeating: Tone(0.24, 0, 0), count: 9)

    var body: some View {
        MeshGradient(width: 3, height: 3,
                     points: [[0, 0], [0.45, 0], [1, 0], [0, 0.42], [0.58, 0.5], [1, 0.6], [0, 1], [0.6, 1], [1, 1]],
                     colors: tones.map(\.color), smoothsColors: true, colorSpace: .perceptual)
            .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.04), location: 0), .init(color: .black.opacity(0.12), location: 0.5), .init(color: .black.opacity(0.42), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay { Grain(strength: 0.045) }
            .task(id: path) {
                let new = await path.asyncMap { await ImageLoader.shared.tones($0) } ?? nil
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 1.1)) { tones = new ?? Self.plain }
            }
    }
}

extension ImageLoader {
    /// The cover's colours, three by three, as light behind white text.
    func tones(_ path: String) async -> [Tone]? {
        await image(path, size: 160).flatMap(Self.tones(of:))
    }

    /// At once, if the cover has been on the screen in any size.
    nonisolated func tonesAtHand(_ path: String) -> [Tone]? { (cached(path, size: 160) ?? standIn(path)).flatMap(Self.tones(of:)) }

    nonisolated private static func tones(of cover: PlatformImage) -> [Tone]? {
        #if os(macOS)
        guard let pixels = cover.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let pixels = cover.cgImage else { return nil }
        #endif
        let side = 24
        var data = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &data, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: side, height: side))
        return withExtendedLifetime(context) { (0..<9).map { cell in
            // Colourful spots count more than grey ones, or every mix would end up brown.
            var a = 0.0, b = 0.0, light = 0.0, weight = 0.0, count = 0.0
            for y in 0..<8 { for x in 0..<8 {
                let i = ((cell / 3 * 8 + y) * side + cell % 3 * 8 + x) * 4
                let tone = Tone(red: Double(data[i]) / 255, green: Double(data[i + 1]) / 255, blue: Double(data[i + 2]) / 255), w = tone.chroma + 0.015
                a += tone.chroma * cos(tone.hue * .pi / 180) * w; b += tone.chroma * sin(tone.hue * .pi / 180) * w
                light += tone.light; weight += w; count += 1
            } }
            a /= weight; b /= weight; light /= count
            let chroma = (a * a + b * b).squareRoot()
            return Tone(0.2 + min(light, 0.9) * 0.3, chroma < 0.012 ? chroma : min(chroma * 1.25, 0.14), atan2(b, a) * 180 / .pi)
        } }
    }
}

/// A hint of the cover's colours at the top of a page.
struct CoverWash: View {
    /// One cover, or several side by side whose colours run into each other.
    let paths: [String]
    var strength = 1.0
    init(path: String?, strength: Double = 1) { paths = path.map { [$0] } ?? []; self.strength = strength }
    init(paths: [String], strength: Double = 1) { self.paths = paths; self.strength = strength }
    var body: some View { TopWash(strength: strength) { CoverTones(paths: paths) } }
}

/// The cover's colours without its blacks and whites: a dark edge of a cover used to look like the page fading out.
private struct CoverTones: View {
    let paths: [String]
    @State private var tones: [Tone]?
    @State private var grown: Bool

    /// What was worked out before. A page that opens has its colours from its first moment, instead of starting out black.
    @MainActor private static var known: [[String]: [Tone]] = [:]
    @MainActor private static func ready(_ paths: [String]) -> [Tone]? {
        guard !paths.isEmpty else { return nil }
        if let hit = known[paths] { return hit }
        let found = paths.compactMap { ImageLoader.shared.tonesAtHand($0) }.filter { $0.count == 9 }
        guard found.count == paths.count, let new = mixed(found) else { return nil }
        if known.count > 300 { known = [:] }
        known[paths] = new
        return new
    }
    private static func mixed(_ found: [[Tone]]) -> [Tone]? {
        // Several covers: the most colourful spots of each, taking turns.
        let vivid = found.map { $0.sorted { $0.chroma > $1.chroma } }
        let new: [Tone]? = found.count < 2 ? found.first : (0..<RoundGlows.count).map { vivid[$0 % vivid.count][$0 / vivid.count * 2 % 9] }
        return new.map { all in
            // All about equally light.
            let middle = all.map(\.light).reduce(0, +) / Double(all.count)
            return all.map { Tone(max(0.46, 0.4 + middle * 0.3) + ($0.light - middle) * 0.3, $0.chroma, $0.hue) }
        }
    }

    init(paths: [String]) {
        self.paths = paths
        let tones = Self.ready(paths)
        _tones = State(initialValue: tones); _grown = State(initialValue: tones != nil)
    }

    var body: some View {
        ZStack {
            // Always as big as it gets. Without this, the colours grew out of nothing as a box with edges.
            Color.clear
            if let tones, tones.count != 9 {
                RoundGlows(tones: tones).transition(.opacity)
            } else if let tones {
                MeshGradient(width: 3, height: 3, points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.55, 0.5], [1, 0.55], [0, 1], [0.5, 1], [1, 1]],
                             colors: tones.map(\.color), smoothsColors: true, colorSpace: .perceptual).transition(.opacity)
            }
        }
        // They spread from the top like light, without an edge.
        .mask {
            GeometryReader { geo in
                let side = hypot(geo.size.width / 2, geo.size.height) * 2
                RadialGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.5), .init(color: .black.opacity(0.5), location: 0.72), .init(color: .clear, location: 1)], center: .center, startRadius: 0, endRadius: side)
                    .frame(width: side * 2, height: side * 2)
                    .scaleEffect(grown ? 1 : 0.18)
                    .position(x: geo.size.width / 2, y: 0)
            }
        }
        .task(id: paths) {
            var new = Self.ready(paths)
            // Known already: they are simply there, like the last time.
            if let new, tones == nil { tones = new; grown = true; return }
            if new != nil {
                if !grown { withAnimation(.easeOut(duration: 0.55)) { grown = true } }
                withAnimation(.easeOut(duration: 0.35)) { tones = new }
                return
            }
            if paths.isEmpty { withAnimation(.easeOut(duration: 0.35)) { tones = nil }; return }
            // Opening the app, the page shows what it had last time before the server answers: the covers can't be fetched yet.
            // Asked only then, the colours never came, until the page was opened again; so it keeps asking a while.
            for wait in [0, 1, 2, 3, 5, 8, 13, 21] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                var found: [[Tone]] = []
                for path in paths { if let one = await ImageLoader.shared.tones(path), one.count == 9 { found.append(one) } }
                guard !Task.isCancelled else { return }
                guard let mixed = Self.mixed(found) else { continue }
                if found.count == paths.count { Self.known[paths] = mixed }
                if !grown { withAnimation(.easeOut(duration: 0.55)) { grown = true } }
                withAnimation(.easeOut(duration: 0.35)) { tones = mixed }
                if found.count == paths.count { return }
            }
        }
    }
}

/// Big soft lights of different colours that run into each other, at an angle.
private struct RoundGlows: View {
    let tones: [Tone]
    static let count = 7
    /// Middle (in parts of the width and height), size in parts of the longer side, how flat, and the angle.
    private static let places: [(x: Double, y: Double, size: Double, flat: Double, angle: Double)] = [
        (0.50, 0.75, 1.35, 0.75, -20), (0.04, 0.10, 0.95, 0.80, -32), (0.96, 0.02, 0.90, 0.78, 28), (0.40, -0.12, 0.72, 0.80, -18),
        (0.74, 0.50, 0.70, 0.82, -38), (0.20, 0.62, 0.64, 0.85, 24), (0.60, 0.14, 0.50, 0.90, -30)]
    /// A bell curve: no visible middle and no visible edge.
    private static let bell: [(at: Double, strength: Double)] = (0...16).map { let x = Double($0) / 16; return (x, (exp(-4 * x * x) - exp(-4)) / (1 - exp(-4))) }

    var body: some View {
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height)
            ZStack {
                tones[0].color
                ForEach(0..<min(tones.count, Self.count), id: \.self) { i in
                    let place = Self.places[i], color = tones[i].color, size = side * place.size
                    RadialGradient(stops: Self.bell.map { .init(color: color.opacity($0.strength * 0.95), location: $0.at) }, center: .center, startRadius: 0, endRadius: size / 2)
                        .frame(width: size, height: size)
                        .scaleEffect(y: place.flat).rotationEffect(.degrees(place.angle))
                        .position(x: geo.size.width * place.x, y: geo.size.height * place.y)
                }
            }
            .drawingGroup()
        }
        .clipped()
        // Fine grain, or the long soft runs would show steps.
        .overlay { Grain(strength: 0.03) }
    }
}

/// Colours that run out down the page.
struct TopWash<Colors: View>: View {
    var strength = 1.0
    @ViewBuilder let colors: Colors
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        colors
            #if os(macOS)
            .frame(height: 620)
            #endif
            .opacity((scheme == .dark ? 0.42 : 0.3) * strength)
            .mask { // Eased, or the end would show as an edge.
                LinearGradient(stops: (0...12).map { i in
                    let x = Double(i) / 12
                    #if os(macOS)
                    let floor = 0.0
                    #else
                    // The whole screen keeps a little of it: ending in black looked like a mistake.
                    let floor = 0.3
                    #endif
                    return .init(color: .black.opacity(1 - (1 - floor) * x * x * (3 - 2 * x)), location: x)
                }, startPoint: .top, endPoint: .bottom) }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension Optional where Wrapped: Sendable {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        if let self { try await transform(self) } else { nil }
    }
}
