import AVFoundation
import CoreImage
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Light from the picture in the bars around it. The picture's outermost strip is turned over at each edge and stretched across
/// the bar, then blurred more and more towards the screen's edge, so a wide film on a taller screen looks as if it simply went
/// on. No mirror image can be made out in it, and the colour holds right out to the edge.
/// The picture's own outer few percent are already softened a little, under a band of the same light: the seam falls where
/// things are blurred anyway. Made anew for every frame (about 2 ms, on the graphics chip), so it never lags behind the film.
@MainActor final class AmbientGlow {
    let layer = CALayer()
    /// Holds the picture (in `stage`) with the band of light over its edges (`veil`), so the two move and zoom as one.
    let mirror = CALayer()
    let stage = CALayer()
    /// The light again, over the picture's outer edges only: there the light is barely blurred, so the picture softens into it.
    /// Only as large as the two bands: masked over the whole screen, the display had to put all of it together twice for every picture.
    private let veil = CALayer()
    private let bands = [CALayer(), CALayer()], bandMasks = [CAGradientLayer(), CAGradientLayer()], bandLights = [CALayer(), CALayer()]
    /// Keeps the picture from going through the window's rounded corner bare (see `staysInWindow`).
    private let fadeOut = CAGradientLayer()
    private var picture = CGRect.zero
    private var timer: Timer?
    private var size = CGSize.zero
    private var lastFrame: UInt = 0
    private var lastRender: CFTimeInterval = 0
    private var busy = false
    private var shown = false
    /// Just started, for a player that comes back (from the small one, say): its first light is there at once, not faded in.
    private var fresh = false
    /// Filling the screen: the picture and the light are scaled up together, so the bars simply
    /// go off the edges. Nothing switches off, so nothing can jump.
    private(set) var zoom: CGFloat = 1
    /// Filling a strip above the view too, its middle is a little higher up.
    private(set) var shift: CGFloat = 0
    /// The picture's second copy in that strip, moving along with it.
    var beside: CALayer?
    /// The picture steps aside, fills the screen, or is somewhere else (Picture in Picture): no light then.
    var paused = false {
        didSet {
            guard paused != oldValue else { return }
            arrangeMask()
            veilShown(animated: true)
            tick()
        }
    }

    /// In a window on the Mac, the picture goes through the mask even when it fills the window and there are no bars.
    /// Handed over bare, it got a white fringe along the window's rounded edge, on the display only (never in
    /// screenshots), while nothing lay over it. With bars, and so a mask, it never did. While the light rests, too: on its way
    /// aside for the next episode, the picture still fills the window at first.
    var staysInWindow = false

    private static let queue = DispatchQueue(label: "ambient", qos: .userInitiated)
    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false, .priorityRequestLow: true])
    static var isOn: Bool { UserDefaults.standard.object(forKey: "ambient") as? Bool ?? true }

    init() {
        layer.contentsGravity = .resize
        layer.opacity = 0
        let still: [String: any CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "opacity": NSNull(), "transform": NSNull()]
        layer.actions = still
        mirror.actions = still.merging(["mask": NSNull(), "sublayers": NSNull()]) { $1 }
        stage.actions = still.merging(["sublayers": NSNull()]) { $1 }
        veil.actions = still
        veil.opacity = 0
        // The two never overlap: each fades by itself, not both as one picture first.
        veil.allowsGroupOpacity = false
        for (band, (mask, light)) in zip(bands, zip(bandMasks, bandLights)) {
            for each in [band, light] { each.actions = still }
            light.contentsGravity = .resize
            band.masksToBounds = true
            band.mask = mask
            band.addSublayer(light)
            veil.addSublayer(band)
        }
        for gradient in bandMasks + [fadeOut] {
            gradient.actions = still.merging(["colors": NSNull(), "locations": NSNull(), "startPoint": NSNull(), "endPoint": NSNull()]) { $1 }
        }
        mirror.addSublayer(stage)
        mirror.addSublayer(veil)
    }

    /// The last light shown anywhere: a player that comes back (from the mini player, say) starts with it at once
    /// instead of with black bars until a new one is made.
    private static var kept: (image: IOSurface, size: CGSize, item: String)?

    private func restore() {
        guard !shown, timer != nil, !paused, Self.isOn, zoom == 1, let kept = Self.kept, kept.item == PlayerModel.shared.item?.id,
              // A little bigger or smaller (the strip beside the camera, gone while it went small) is still near enough for the moment until the next frame.
              abs(kept.size.width - size.width) < max(2, size.width * 0.06), abs(kept.size.height - size.height) < max(2, size.height * 0.06) else { return }
        shown = true
        fresh = false
        for each in [layer, twin].compactMap({ $0 }) + bandLights { each.contents = kept.image }
        for each in [layer, twin].compactMap({ $0 }) {
            each.removeAnimation(forKey: "opacity")
            each.opacity = 1
        }
        veilShown(animated: false)
    }

    func start() {
        guard timer == nil else { return }
        fresh = true
        defer { restore(); tick() }
        // Looks often, and makes a new light only when there's a new frame: as often as the film changes, and not at all while paused.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer?.tolerance = 0.002
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop() {
        timer?.invalidate(); timer = nil
        fade(to: false)
    }

    /// Further light over the view's top edge, shown by a layer elsewhere (the strip beside a Mac's camera).
    private var above: CGFloat = 0
    private var twin: CALayer?
    func reach(up height: CGFloat, with other: CALayer?) {
        guard height != above || other !== twin else { return }
        above = height
        twin?.opacity = 0
        twin = other
        guard let other else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        other.contents = layer.contents
        other.opacity = layer.opacity
        CATransaction.commit()
    }

    /// Where the light goes, and where in it the picture sits (in the same coordinates).
    func place(in bounds: CGRect, picture: CGRect) {
        // The light is one piece, up into the strip; the view shows its lower part.
        let whole = CGSize(width: bounds.width, height: bounds.height + above)
        if whole != size { lastFrame = 0 }
        // At once, with the window: left to Core Animation's own quarter-second glide, the light trailed behind the
        // picture while the window was being resized, and the band over the edges slid about.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Bounds and position, not frame: these two may be scaled.
        layer.bounds = CGRect(origin: .zero, size: whole)
        layer.position = CGPoint(x: bounds.midX, y: bounds.minY + whole.height / 2)
        mirror.bounds = CGRect(origin: .zero, size: bounds.size)
        mirror.position = CGPoint(x: bounds.midX, y: bounds.midY)
        stage.frame = mirror.bounds
        fadeOut.frame = mirror.bounds
        // Lies exactly on the light below, in the mirror's coordinates (the same as the view's).
        veil.bounds = layer.bounds
        veil.position = CGPoint(x: bounds.width / 2, y: whole.height / 2)
        size = whole
        self.picture = picture
        arrangeMask()
        restore()
    }

    /// Scales the picture with everything around it about the middle; `animated` glides there with the given timing.
    func zoom(to scale: CGFloat, shift: CGFloat = 0, duration: Double = 0) {
        zoom = scale
        self.shift = shift
        // The band over the picture's edges goes as the picture grows over the bars, and comes back as it shrinks,
        // in step: gone at once, the picture's hard edge showed for the length of the zoom.
        veilShown(animated: true, over: duration > 0 ? duration : nil)
        for each in [layer, mirror, beside].compactMap({ $0 }) {
            let from = (each === layer ? layer : mirror).presentation()?.transform ?? each.transform
            // The light reaches up there already: its middle is where the picture's goes.
            let to = CATransform3DScale(CATransform3DMakeTranslation(0, each === layer ? 0 : shift, 0), scale, scale, 1)
            each.removeAnimation(forKey: "zoom")
            if duration > 0 {
                let animation = CABasicAnimation(keyPath: "transform")
                animation.fromValue = NSValue(caTransform3D: from)
                animation.toValue = NSValue(caTransform3D: to)
                animation.duration = duration
                animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
                each.add(animation, forKey: "zoom")
            }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            each.transform = to
            CATransaction.commit()
        }
        // Back to the whole picture: the light should be of now, not of when it filled.
        if scale == 1 { lastFrame = 0; tick() }
    }

    /// The band of light over the picture's edges: none inside, rising smoothly to all of it at the edge, and all of it in the bars.
    private func arrangeMask() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let bounds = mirror.bounds
        let wide = picture.width < bounds.width - 2, tall = picture.height < bounds.height - 2
        let bars = !paused && bounds.width > 0 && picture.width > 0 && picture.height > 0 && (wide || tall)
        // A mask always, in a window: all of it shows, not quite solid at one end (less than one step of 256), or it might be skipped as pointless.
        // Never in full screen: there's no rounded corner there, and it has the whole screen put together once more for every picture.
        if staysInWindow && bounds.width > 0 {
            fadeOut.startPoint = CGPoint(x: 0, y: 0.5)
            fadeOut.endPoint = CGPoint(x: 1, y: 0.5)
            fadeOut.locations = [0, 1]
            fadeOut.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0.996)]
            if mirror.mask !== fadeOut { mirror.mask = fadeOut }
        } else if mirror.mask != nil { mirror.mask = nil }
        guard bars else { return }
        // Across the bars: up and down for a wide film, sideways for a narrow one. In the veil's own coordinates, which reach up into the strip.
        let length = wide ? veil.bounds.width : veil.bounds.height
        guard length > 0 else { return }
        let low = wide ? picture.minX : picture.minY, high = wide ? picture.maxX : picture.maxY
        let band = (high - low) * Self.band
        let steps = 8
        for (i, outer) in [low, high].enumerated() {
            // From a little outside the picture, where the light is solid, to where nothing of it is left inside.
            let from = i == 0 ? max(0, outer - 2) : outer - band, to = i == 0 ? outer + band : min(length, outer + 2)
            guard to > from else { continue }
            let place = wide ? CGRect(x: from, y: 0, width: to - from, height: veil.bounds.height) : CGRect(x: 0, y: from, width: veil.bounds.width, height: to - from)
            bands[i].frame = place
            // Lies exactly where the light below does.
            bandLights[i].frame = CGRect(x: -place.minX, y: -place.minY, width: veil.bounds.width, height: veil.bounds.height)
            let mask = bandMasks[i]
            mask.frame = CGRect(origin: .zero, size: place.size)
            mask.startPoint = wide ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 0.5, y: 0)
            mask.endPoint = wide ? CGPoint(x: 1, y: 0.5) : CGPoint(x: 0.5, y: 1)
            var stops: [(CGFloat, CGFloat)] = i == 0 ? [(from, 1)] : []
            for step in 0...steps {
                let t = CGFloat(step) / CGFloat(steps), eased = t * t * (3 - 2 * t)
                stops.append(i == 0 ? (low + band * t, 1 - eased) : (high - band * (1 - t), eased))
            }
            if i == 1 { stops.append((to, 1)) }
            mask.locations = stops.map { NSNumber(value: Double(min(1, max(0, ($0.0 - from) / (to - from))))) }
            mask.colors = stops.map { CGColor(gray: 0, alpha: $0.1) }
        }
    }

    /// How much of the picture, at each edge across the bars, the light lies over.
    nonisolated private static let band: CGFloat = 0.07

    /// The band shows with the light, and only around the whole picture: filled, its edges are off the screen and the band would lie inside it.
    private func veilShown(animated: Bool, over zoomDuration: Double? = nil) {
        let to: Float = shown && !paused && zoom == 1 ? 1 : 0
        guard veil.opacity != to || veil.animation(forKey: "opacity") != nil else { return }
        veil.removeAnimation(forKey: "opacity")
        if animated {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = veil.presentation()?.opacity ?? veil.opacity
            animation.toValue = to
            animation.duration = zoomDuration ?? (to == 1 ? Self.fadeIn : 0.25)
            animation.timingFunction = zoomDuration != nil ? CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1) : to == 1 ? Self.fadeInCurve : CAMediaTimingFunction(name: .easeOut)
            veil.add(animation, forKey: "opacity")
        }
        veil.opacity = to
    }

    /// Coming in: long, and gentle at both ends, so the bars seem to fill with light rather than switch on.
    private static let fadeIn = 1.4
    private static let fadeInCurve = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.25, 1)

    private func tick() {
        let player = PlayerModel.shared
        let aspect = player.videoAspect
        // However thin the bars are: a narrow one left black stood out more than a wide one. Smaller gaps the picture covers itself.
        let bars = size.width > 0 && size.height > 0 && (picture.width < size.width - 2 || picture.height < size.height - 2)
        guard Self.isOn, bars, !paused, player.item != nil, !player.isStarting else { fade(to: false); return }
        // Filled, the bars are off the screen: the light keeps what it has.
        guard zoom == 1 || !shown else { return }
        // Nobody sees it: hidden behind other windows, or the app in the background.
        guard Self.isSeen else { return }
        guard !busy, let buffer = player.engine.display.sampleBufferRenderer.displayedPixelBuffer() else { return }
        // By the memory it lies in and how often that was written to: the buffer handed out is a new object every time, and going by
        // that the light was made sixty times a second for a film with twenty-four pictures.
        let id = CVPixelBufferGetIOSurface(buffer).map { UInt(IOSurfaceGetID($0.takeUnretainedValue())) << 32 | UInt(IOSurfaceGetSeed($0.takeUnretainedValue())) } ?? UInt(bitPattern: Unmanaged.passUnretained(buffer).toOpaque())
        // Paused: the same frame, nothing to do.
        guard id != lastFrame else { return }
        let now = CACurrentMediaTime()
        // Saving power, half as often: still every other frame of most films.
        if ProcessInfo.processInfo.isLowPowerModeEnabled, shown, now - lastRender < 1.0 / 30 { return }
        lastFrame = id
        lastRender = now
        busy = true
        let view = size, place = picture
        Self.queue.async {
            let began = CACurrentMediaTime()
            let image = Self.render(buffer, view: view, picture: place)
            Self.renders += 1; Self.spent += CACurrentMediaTime() - began
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    guard let image, Self.isOn, !self.paused else { return }
                    self.show(image)
                }
            }
        }
    }

    /// For the development checks: how many lights were made, and the time it took.
    nonisolated(unsafe) static var renders = 0
    nonisolated(unsafe) static var spent: CFTimeInterval = 0

    private static var isSeen: Bool {
        #if os(macOS)
        NSApp.occlusionState.contains(.visible) || AppInfo.isDriven && UserDefaults.standard.bool(forKey: "pretendsSeen")
        #else
        UIApplication.shared.applicationState != .background
        #endif
    }

    /// The light of a new frame. No crossfade: it is the film's own frame, as the picture is.
    private func show(_ image: IOSurface) {
        let instant = fresh && !shown && Self.kept?.item == PlayerModel.shared.item?.id
        fresh = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for each in [layer, twin].compactMap({ $0 }) + bandLights { each.contents = image }
        CATransaction.commit()
        Self.kept = (image, size, PlayerModel.shared.item?.id ?? "")
        fade(to: true, instantly: instant)
    }

    private func fade(to on: Bool, instantly: Bool = false) {
        guard on != shown else { return }
        shown = on
        let to: Float = on ? 1 : 0
        if instantly {
            for each in [layer, twin].compactMap({ $0 }) { each.removeAnimation(forKey: "opacity"); each.opacity = to }
            veilShown(animated: false)
            return
        }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
        animation.toValue = to
        animation.duration = on ? Self.fadeIn : 0.35
        animation.timingFunction = on ? Self.fadeInCurve : CAMediaTimingFunction(name: .easeInEaseOut)
        for each in [layer, twin].compactMap({ $0 }) {
            each.add(animation, forKey: "opacity")
            each.opacity = to
        }
        veilShown(animated: true)
        if !on { lastFrame = 0 }
    }

    /// How far the film is turned clockwise to stand upright: what comes out of the decoder still lies on its side.
    nonisolated(unsafe) static var turned = 0
    nonisolated static func upright(_ image: CIImage, _ degrees: Int) -> CIImage {
        switch degrees { case 90: image.oriented(.right); case 180: image.oriented(.down); case 270: image.oriented(.left); default: image }
    }

    /// The frame as it is, so wide in pixels (never wider than it was filmed).
    static func still(_ buffer: CVPixelBuffer, width: CGFloat, aspect: CGFloat) -> CGImage? {
        let frame = upright(CIImage(cvPixelBuffer: buffer, options: [.toneMapHDRtoSDR: true]), turned), extent = frame.extent
        guard extent.width > 0, extent.height > 0, aspect > 0 else { return nil }
        let width = min(width, extent.width, 1600).rounded(), height = (width / aspect).rounded()
        return stills.createCGImage(frame.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: width / extent.width, y: height / extent.height)), from: CGRect(x: 0, y: 0, width: width, height: height))
    }
    /// Its own, not held up by the light's work in the background.
    private static let stills = CIContext(options: [.cacheIntermediates: false])

    /// The light for one frame. Worked out as if the bars were above and below (a narrow film is turned on its side first):
    /// - the picture's outermost 3 % at each edge, turned over and stretched across the whole bar (at least six times over), so
    ///   no shape in it can be made out as a reflection;
    /// - blurred from little at the picture's edge to a lot at the screen's, evenly; a little already inside the picture's outer 7 %;
    /// - blurred on the colours as they are stored rather than as light, or it comes out paler and greyer;
    /// - a little more colourful, a quarter darker by the screen's edge, fully opaque, in sixteen bits so the soft runs don't band.
    /// The last light made, for the next to keep a little of. Only touched on `queue`.
    nonisolated(unsafe) private static var lastImage: CIImage?
    /// The light is drawn right into memory the display reads, taking turns: one may be on the screen, one on its way there,
    /// and the next is made from the last. As a picture handed to the layers, every one was copied and its colours converted
    /// on the main thread, once for each layer: a tenth of its time, and it showed whenever there was something else to do.
    nonisolated(unsafe) private static var surfaces: [IOSurface] = []
    nonisolated(unsafe) private static var turn = 0
    nonisolated private static func surface(_ width: Int, _ height: Int) -> IOSurface? {
        if surfaces.first.map({ $0.width != width || $0.height != height }) ?? true {
            surfaces = (0..<7).compactMap { _ in
                guard let new = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 8, .pixelFormat: kCVPixelFormatType_64RGBAHalf]) else { return nil }
                if let space = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(new, kIOSurfaceColorSpace, space) }
                return new
            }
            turn = 0
        }
        guard surfaces.count == 7 else { return nil }
        turn = (turn + 1) % 7
        return surfaces[turn]
    }

    nonisolated private static func render(_ buffer: CVPixelBuffer, view: CGSize, picture: CGRect) -> IOSurface? {
        let width: CGFloat = 320
        let height = max(8, (width * view.height / view.width).rounded())
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        guard view.width > 0, picture.width > 0, picture.height > 0 else { return nil }
        let small = width / view.width
        let fit = CGRect(x: picture.minX * small, y: picture.minY * small, width: picture.width * small, height: picture.height * small)
        let frame = upright(CIImage(cvPixelBuffer: buffer, options: [.toneMapHDRtoSDR: true]), turned)
        let extent = frame.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        // From the frame clamped at its edges: nothing below can pick up a half-transparent edge, so the light stays solid out to the screen's edge.
        var placed = frame.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: fit.width / extent.width, y: fit.height / extent.height))
            .transformed(by: CGAffineTransform(translationX: fit.minX, y: fit.minY))
        // Bars at the sides: on its side, so they're above and below. (Swapping x and y is its own undoing.)
        let pillar = fit.width < width - 0.5
        let swap = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        let box = pillar ? CGRect(x: fit.minY, y: fit.minX, width: fit.height, height: fit.width) : fit
        let across = pillar ? width : height
        if pillar { placed = placed.transformed(by: swap) }
        placed = placed.applyingFilter("CILinearToSRGBToneCurve")
        let reach = max(box.minY, across - box.maxY, width * 0.06)

        // The outer strip turned over at each edge and stretched k times outwards, so it covers the whole bar.
        let strip = max(1, min(0.03 * box.height, reach / 6)), k = reach / strip
        func flip(_ edge: CGFloat) -> CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -k, tx: 0, ty: (1 + k) * edge) }
        let far: CGFloat = 100_000
        let above = CGRect(x: -far, y: box.maxY, width: 2 * far, height: far), below = CGRect(x: -far, y: box.minY - far, width: 2 * far, height: far)
        // The strip is softened a little before it's stretched: stretched as it is, the film's grain and the noise of dark
        // scenes were drawn out into streaks many times their size, and read as noise in the bars.
        let soft = placed.applyingGaussianBlur(sigma: Double(max(1, 0.005 * width)))
        let source = soft.transformed(by: flip(box.maxY)).cropped(to: above)
            .composited(over: soft.transformed(by: flip(box.minY)).cropped(to: below))
            .composited(over: placed)

        // How blurred each point is, as a share of the most: rising evenly across the bar, and inside the picture
        // from nothing to the seam's own over its outer 7 %, eased.
        let sigmaMax = 0.12 * width, sigmaSeam = 0.008 * width
        let outside = Self.distance(from: box, reach: reach)
        let seam = sigmaSeam / sigmaMax
        let inner = band * box.height
        let inside = Self.gradient(CGPoint(x: 0, y: box.maxY - inner), CGPoint(x: 0, y: box.maxY))
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: Self.gradient(CGPoint(x: 0, y: box.minY + inner), CGPoint(x: 0, y: box.minY))])
        let outsideShare = Self.matrix(outside, scale: 1 - seam, bias: seam)
        let share = outsideShare.cropped(to: above).composited(over: outsideShare.cropped(to: below)).composited(over: Self.matrix(inside, scale: seam, bias: 0))

        // Ever softer copies, each taking over across its own part of the range. Close together near the picture, where the
        // light changes fastest: with only a few, each hand-over from one to the next showed as a line along the picture's edge.
        let levels: [CGFloat] = Self.levels.map { $0 * sigmaMax }
        var image = source
        for i in 1..<levels.count {
            let span = levels[i] - levels[i - 1]
            let mask = Self.matrix(share, scale: sigmaMax / span, bias: -levels[i - 1] / span)
                .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
            image = source.applyingGaussianBlur(sigma: Double(levels[i])).applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask])
        }
        image = image.applyingFilter("CISRGBToneCurveToLinear")

        var toned = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.12])
        // A quarter darker by the screen's edge, so the eye stays on the picture.
        toned = Self.matrix(outside, scale: -0.25, bias: 1).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: toned])
        if pillar { toned = toned.transformed(by: swap) }
        toned = toned
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        // Softened once more as a whole, a little: drawn six to eight times larger on the screen, a step from one of its pixels to
        // the next showed as a line where the picture meets the light.
        toned = toned.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: canvas)
        guard var output = draw(toned, canvas) else { return nil }
        // A little of the last frame kept in: grain that changes every frame no longer flickers in the light. Not after a cut, or
        // anything else that changes much of the picture at once: then the light is the new frame's right away. Both are made
        // already and small, so comparing and mixing them costs next to nothing.
        if let previous = lastImage, previous.extent == canvas, let mixed = surface(Int(width), Int(height)) {
            let fresh = Self.image(output)
            // Both at once, then the one that fits.
            let target = CIRenderDestination(ioSurface: mixed)
            target.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            target.alphaMode = .none
            let mixing = try? context.startTask(toRender: fresh.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: previous, kCIInputTimeKey: 0.4]), from: canvas, to: target, at: .zero)
            let cut = Self.isCut(from: previous, to: fresh, in: canvas)
            if (try? mixing?.waitUntilCompleted()) != nil, !cut { output = mixed }
        }
        lastImage = Self.image(output)
        // Made in sixteen bits a channel instead of dithering: the image is small and drawn many times larger, so dither's
        // single-pixel speckle became blotches you could see as noise. With the finer steps the soft runs don't band anyway.
        return output
    }

    nonisolated private static func draw(_ image: CIImage, _ canvas: CGRect) -> IOSurface? {
        guard let output = surface(Int(canvas.width), Int(canvas.height)) else { return nil }
        let target = CIRenderDestination(ioSurface: output)
        target.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        target.alphaMode = .none
        guard let task = try? context.startTask(toRender: image.cropped(to: canvas), from: canvas, to: target, at: .zero), (try? task.waitUntilCompleted()) != nil else { return nil }
        return output
    }
    nonisolated private static func image(_ surface: IOSurface) -> CIImage { CIImage(ioSurface: surface, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any]) }

    /// As shares of the most blur.
    nonisolated private static let levels: [CGFloat] = [0, 1 / 96, 1 / 48, 1 / 28, 1 / 17, 1 / 11, 1 / 7, 1 / 4.5, 1 / 3, 1 / 2, 1 / 1.4, 1]

    /// How different two lights are, on average over all of it: grain and movement stay well below, a cut goes far above.
    nonisolated private static func isCut(from old: CIImage, to new: CIImage, in canvas: CGRect) -> Bool {
        let difference = new.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: old])
            .applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: canvas)])
        var pixel = [Float](repeating: 0, count: 4)
        context.render(difference, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        let change = (pixel[0] + pixel[1] + pixel[2]) / 3
        if AppInfo.isDriven, UserDefaults.standard.bool(forKey: "showsCuts") { print(String(format: "AMBIENT change %.3f", change)) }
        return change > cutLevel
    }
    nonisolated private static let cutLevel: Float = 0.045

    /// Black at `from`, white at `to` and beyond, eased.
    nonisolated private static func gradient(_ from: CGPoint, _ to: CGPoint) -> CIImage {
        CIFilter(name: "CISmoothLinearGradient", parameters: [
            "inputPoint0": CIVector(cgPoint: from), "inputColor0": CIColor.black,
            "inputPoint1": CIVector(cgPoint: to), "inputColor1": CIColor.white,
        ])?.outputImage ?? CIImage(color: .black)
    }

    /// Each colour times `scale`, plus `bias`; alpha kept.
    nonisolated private static func matrix(_ image: CIImage, scale: CGFloat, bias: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
        ])
    }

    /// Grey for how far outside the rectangle a point is: black inside and at its edge, white `reach` away and beyond.
    nonisolated private static func distance(from rect: CGRect, reach: CGFloat) -> CIImage {
        func side(_ from: CGPoint, _ to: CGPoint) -> CIImage {
            CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: from), "inputColor0": CIColor.black,
                "inputPoint1": CIVector(cgPoint: to), "inputColor1": CIColor.white,
            ])?.outputImage ?? CIImage(color: .black)
        }
        let sides = [
            side(CGPoint(x: rect.minX, y: 0), CGPoint(x: rect.minX - reach, y: 0)),
            side(CGPoint(x: rect.maxX, y: 0), CGPoint(x: rect.maxX + reach, y: 0)),
            side(CGPoint(x: 0, y: rect.minY), CGPoint(x: 0, y: rect.minY - reach)),
            side(CGPoint(x: 0, y: rect.maxY), CGPoint(x: 0, y: rect.maxY + reach)),
        ]
        return sides.dropFirst().reduce(sides[0]) { $1.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) }
    }
}
