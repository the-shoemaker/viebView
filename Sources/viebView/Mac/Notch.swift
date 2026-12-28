import AppKit
import AVFoundation
import SwiftUI

/// The strip beside the camera, in full screen. macOS keeps a full-screen window below it, whatever frame that asks for,
/// and leaves the strip black. A borderless window may sit there: this one carries the light around the picture on up to
/// the top of the screen.
@MainActor final class NotchStrip {
    static let shared = NotchStrip()
    /// As tall as the whole light, its top at the top of the screen; the window shows only the strip of it.
    let light = CALayer()
    /// With the controls, the shade at the top of the player goes on up here, as dark as it is at that edge.
    private let shade = CALayer()
    /// The shade at the top of the player itself (a layer in its view, see `TopShade`). It and the strip's fade as one
    /// animation, begun in the same moment: the player's shade used to fade with the controls in SwiftUI and this one
    /// beside it in Core Animation, a few frames apart, and the edge between them showed while they faded.
    /// A player just opened starts without; the strip kept the last one's, and stood dark over a bright picture coming back from the small player.
    weak var playerShade: CALayer? {
        didSet {
            guard playerShade !== oldValue, playerShade != nil else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            playerShade?.opacity = isShaded ? 1 : 0
            CATransaction.commit()
        }
    }
    var isShaded = false {
        didSet {
            guard isShaded != oldValue else { return }
            CATransaction.begin()
            for (layer, to) in [(shade as CALayer?, Float(isShaded ? 0.6 : 0)), (playerShade, Float(isShaded ? 1 : 0))] {
                guard let layer else { continue }
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
                fade.toValue = to
                fade.duration = 0.35
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.removeAnimation(forKey: "shade")
                layer.add(fade, forKey: "shade")
                CATransaction.setDisableActions(true)
                layer.opacity = to
            }
            CATransaction.commit()
        }
    }
    private(set) var window: NSWindow?
    /// The window whose pages carry on up here, while it's in full screen.
    var pageWindow: NSWindow?
    /// The player is in front, with the strip for its film.
    var filmClaims = false
    let edge = CALayer()
    var pageTimer: Timer?
    var pageWatchers: [any NSObjectProtocol] = []
    /// How far it reaches down over the top of the window below, and how much of that it's still solid.
    /// Its lower edge fades out over the same picture down there. As a hard edge it showed as a thin dark line, though never in a screenshot:
    /// the display puts the windows together by itself while a film fills it, at its own pixels, which that edge lies between.
    static let overlap: CGFloat = 6, solid: CGFloat = 2
    private let fadeOut = CAGradientLayer()

    static var isOn: Bool { UserDefaults.standard.bool(forKey: "videoUnderNotch") }

    /// Wanted, and on this Mac there's a screen with a camera in it: full screen may come at any moment.
    static var isPossible: Bool { isOn && NSScreen.screens.contains { $0.safeAreaInsets.top > 0 } }

    /// How high the strip is over this window, 0 where there's none to fill.
    static func height(over window: NSWindow?) -> CGFloat {
        guard isOn, let window, window.styleMask.contains(.fullScreen), let screen = window.screen else { return 0 }
        let top = screen.safeAreaInsets.top
        // Already up there, or not over the whole screen (two apps side by side).
        guard top > 0, window.frame.width >= screen.frame.width - 1, window.frame.maxY <= screen.frame.maxY - top + 1, window.frame.maxY > screen.frame.maxY - top - 6 else { return 0 }
        // All that's left free over the window: it may start a point lower than the camera's strip ends.
        return screen.frame.maxY - window.frame.maxY
    }

    /// AppKit moves any window out of that strip as it's placed, unless the window says otherwise.
    private final class Strip: NSPanel {
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    func show(over parent: NSWindow, height: CGFloat) {
        guard let screen = parent.screen else { return }
        // A little lower than the strip: the black band macOS lays there is a point taller than it, and showed as a hairline under it.
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - height - Self.overlap, width: screen.frame.width, height: height + Self.overlap)
        let fresh = window == nil || window?.parent == nil
        let strip = window ?? make()
        window = strip
        // Comes in softly once the window has arrived, instead of the band turning light all at once.
        if fresh { strip.alphaValue = 0; fading = true } else if strip.alphaValue < 1, !madeWay { fading = true }
        if strip.frame != frame { strip.setFrame(frame, display: true) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let total = parent.frame.height + height
        light.frame = CGRect(x: 0, y: frame.height - total, width: frame.width, height: total)
        shade.frame = CGRect(origin: .zero, size: frame.size)
        edge.frame = CGRect(origin: .zero, size: frame.size)
        fadeOut.frame = edge.frame
        let steps = 8, soft = (Self.overlap - Self.solid) / frame.height
        fadeOut.colors = (0...steps).map { let x = CGFloat($0) / CGFloat(steps); return CGColor(gray: 0, alpha: x * x * (3 - 2 * x)) }
        fadeOut.locations = (0...steps).map { NSNumber(value: Double(soft) * Double($0) / Double(steps)) }
        CATransaction.commit()
        if strip.parent !== parent { strip.parent?.removeChildWindow(strip); parent.addChildWindow(strip, ordered: .above) }
        // macOS lays a black band of its own over that strip, as high as the menu bar, at the menu bar's level plus one; on the same level
        // the two took turns being on top, and its lower edge showed as a thin dark line where the camera's strip ends (never in a
        // screenshot, which leaves that band out). One higher, the strip is over it for good; it makes way when the menu bar comes.
        let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        if strip.level != level { strip.level = level; strip.orderFrontRegardless() }
        if watcher == nil {
            // Asked for, not waited for: at the very top the pointer is over the menu bar, and its moves are no longer told to this app.
            let timer = Timer(timeInterval: 0.035, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.makeWay() } }
            timer.tolerance = 0.005
            RunLoop.main.add(timer, forMode: .common)
            watcher = timer
            for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
                menus.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let bar = (note.object as? NSMenu).map { ObjectIdentifier($0) }
                    MainActor.assumeIsolated { if bar == NSApp.mainMenu.map({ ObjectIdentifier($0) }) { self?.menuOpen = open } }
                })
            }
        }
        makeWay()
        if fading {
            fading = false
            NSAnimationContext.runAnimationGroup { $0.duration = 0.35; $0.timingFunction = CAMediaTimingFunction(name: .easeOut); strip.animator().alphaValue = madeWay ? 0 : 1 }
        }
    }
    private var fading = false

    private var watcher: Timer?
    private var menus: [any NSObjectProtocol] = []
    private var menuOpen = false
    private var madeWay = false
    private var leftAt: TimeInterval = 0, pokedAt: TimeInterval = 0
    /// While a film fills the screen macOS covers the menu bar beside the camera with a black band, and takes it away to show the bar.
    /// `nil` where it can't be told.
    private var bandSeen = false
    private func menuBarShows(on screen: NSScreen) -> Bool? {
        guard let main = NSScreen.screens.first, let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let top = main.frame.maxY - screen.frame.maxY
        let band = all.contains { info in
            guard info[kCGWindowLayer as String] as? Int == NSWindow.Level.mainMenu.rawValue + 1, info[kCGWindowOwnerPID as String] as? Int32 != ProcessInfo.processInfo.processIdentifier,
                  let b = info[kCGWindowBounds as String] as? [String: Double] else { return false }
            return abs((b["Y"] ?? -1) - top) < 1 && abs((b["X"] ?? -1) - screen.frame.minX) < 1 && (b["Width"] ?? 0) >= screen.frame.width - 1
        }
        if band { bandSeen = true }
        return bandSeen ? !band : nil
    }
    /// The menu bar comes down where the strip is, once the pointer is pushed against the very top. The strip steps aside in that
    /// moment, or as soon as the bar shows for any other reason, and stays away for as long as the bar is there: also with a menu open that belongs to another app.
    private func makeWay() {
        guard let window, let screen = window.screen else { return }
        let at = NSEvent.mouseLocation, now = ProcessInfo.processInfo.systemUptime
        let inside = NSMouseInRect(at, screen.frame, false)
        // Asked only where it can matter: the bar comes with the pointer at the top or resting beside the camera.
        let shows = !bandSeen || madeWay || inside && at.y > screen.frame.maxY - window.frame.height - 30 ? menuBarShows(on: screen) : false
        let there = inside && at.y > screen.frame.maxY - (madeWay || !bandSeen ? window.frame.height + 12 : 2)
        if there || menuOpen || shows == true { leftAt = now }
        // Up there the app hears nothing of the pointer: the controls, and the window's buttons with them, would fade away under it.
        let near = inside && at.y > screen.frame.maxY - window.frame.height
        if near || (madeWay && now - leftAt < 1.5), now - pokedAt > 0.5 { pokedAt = now; PlayerChrome.shared.poke() }
        // Where the band can be seen, its return is the sign; elsewhere a moment after the pointer has gone.
        let away = there || menuOpen || shows == true || madeWay && now - leftAt < (bandSeen ? 0.12 : 0.45)
        guard away != madeWay else { return }
        madeWay = away
        NSAnimationContext.runAnimationGroup { $0.duration = away ? 0.06 : 0.3; window.animator().alphaValue = away ? 0 : 1 }
    }

    // MARK: The film itself up here

    /// The film's own place, lying as it does in the player below: whatever moves it there moves this one too.
    let film = CALayer()
    private var copy: AVSampleBufferDisplayLayer?
    private var closing = 0
    /// Shows the film here too, for when it fills the whole screen.
    func showFilm(_ on: Bool) {
        closing += 1
        if on {
            if copy == nil { let layer = PlayerModel.shared.engine.openSecond(); copy = layer; film.addSublayer(layer) }
        } else if copy != nil {
            // Until it has slid back down under the camera.
            let this = closing
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if this == self.closing { self.dropFilm() } }
        }
    }
    private func dropFilm() {
        guard let copy else { return }
        PlayerModel.shared.engine.closeSecond()
        copy.removeFromSuperlayer()
        self.copy = nil
    }
    /// Where the player is, and the picture in it (before it's made to fill).
    func placeFilm(in bounds: CGRect, picture: CGRect) {
        guard let window else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        film.bounds = CGRect(origin: .zero, size: bounds.size)
        // Its top where the player's window begins, just above this one's lower edge.
        _ = window
        film.position = CGPoint(x: bounds.width / 2, y: Self.overlap - bounds.height / 2)
        copy?.frame = picture
        CATransaction.commit()
    }

    /// `softly`: fades first, as full screen is left, so the light doesn't snap to black before the window moves.
    /// Where pages are shown in full screen, it stays for them instead (see `pages`).
    func hide(softly: Bool = false) {
        if let page = pageWindow, Self.height(over: page) > 0 {
            filmClaims = false
            if window?.parent !== page || window?.isVisible != true { show(over: page, height: Self.height(over: page)) }
            plain(tone)
            return
        }
        guard let window, window.isVisible || window.parent != nil else { return }
        watcher?.invalidate(); watcher = nil
        menus.forEach(NotificationCenter.default.removeObserver); menus = []
        menuOpen = false; madeWay = false; fading = false
        closing += 1
        plain(nil)
        let gone = { [weak self] in
            guard let self, self.watcher == nil else { return }
            self.dropFilm()
            window.parent?.removeChildWindow(window)
            window.orderOut(nil)
            window.alphaValue = 1
        }
        if softly, window.alphaValue > 0 {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.16; window.animator().alphaValue = 0 } completionHandler: { MainActor.assumeIsolated { gone() } }
        } else { gone() }
    }

    private func make() -> NSWindow {
        let strip = Strip(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        strip.isReleasedWhenClosed = false
        strip.backgroundColor = .clear
        strip.isOpaque = false
        strip.hasShadow = false
        strip.hidesOnDeactivate = false
        strip.ignoresMouseEvents = true
        strip.animationBehavior = .none
        strip.isExcludedFromWindowsMenu = true
        strip.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = .black
        view.layer?.masksToBounds = true
        light.contentsGravity = .resize
        light.opacity = 0
        light.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
        view.layer?.addSublayer(light)
        film.actions = ["transform": NSNull(), "bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
        view.layer?.addSublayer(film)
        shade.backgroundColor = .black
        shade.opacity = isShaded ? 0.6 : 0
        view.layer?.addSublayer(shade)
        edge.opacity = 0
        edge.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "opacity": NSNull()]
        view.layer?.addSublayer(edge)
        fadeOut.startPoint = CGPoint(x: 0.5, y: 0); fadeOut.endPoint = CGPoint(x: 0.5, y: 1)
        view.layer?.mask = fadeOut
        strip.contentView = view
        return strip
    }
}


// MARK: Pages up here

/// What the strip shows while it isn't the film's: one plain colour from side to side, and the window below comes out of that same colour
/// along its top (see `NotchFade`). It used to carry the page's own upper edge on up there, the sidebar's beside it: two shades, a line
/// between them, and never quite the ones right below, as the sidebar's glass is only put together on the screen.
@MainActor @Observable final class NotchTone {
    static let shared = NotchTone()
    enum Tone { case page, dark }
    fileprivate(set) var tone: Tone?
    static func color(_ tone: Tone) -> NSColor { tone == .page ? .windowBackgroundColor : .black }
}

/// Over the top of the window, for as long as the strip above it is plain.
struct NotchFade: View {
    var body: some View {
        let tone = NotchTone.shared.tone
        ZStack {
            shade(.page).opacity(tone == .page ? 1 : 0)
            shade(.dark).opacity(tone == .dark ? 1 : 0)
        }
        .frame(height: 96)
        .animation(.easeInOut(duration: 0.25), value: tone)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func shade(_ tone: NotchTone.Tone) -> some View {
        LinearGradient(gradient: .eased(Color(nsColor: NotchTone.color(tone)), [(0, 1), (0.04, 1), (1, 0)]), startPoint: .top, endPoint: .bottom)
    }
}

extension NotchStrip {
    /// In full screen, whatever isn't the film (the pages, the next episode's card, the small player's way into its corner) has the strip too.
    func watchPages() {
        guard pageWatchers.isEmpty else { return }
        let center = NotificationCenter.default
        pageWatchers.append(center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if let window, Self.isPageWindow(window) { self.pages(in: window) } }
        })
        pageWatchers.append(center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if window === self.pageWindow { self.pages(in: nil) } }
        })
        if let window = NSApp.windows.first(where: { Self.isPageWindow($0) && $0.styleMask.contains(.fullScreen) }) { pages(in: window) }
    }
    private static func isPageWindow(_ window: NSWindow) -> Bool { window.styleMask.contains(.titled) && window.frame.width >= 800 && !(window is NSPanel) }

    private func pages(in window: NSWindow?) {
        pageWindow = window
        pageTimer?.invalidate(); pageTimer = nil
        guard window != nil else { plain(nil); hide(softly: true); return }
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pageTick() } }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        pageTimer = timer
        pageTick()
    }

    /// Dark with the player in front, which is black at its edges; the pages' own colour otherwise.
    var tone: NotchTone.Tone { PlayerModel.shared.isFull || Flight.shared.holdsBig ? .dark : .page }

    /// The film has it (with its light) while the player shows it whole; the rest of the time it's plain.
    private func pageTick() {
        guard let page = pageWindow else { return }
        let height = Self.height(over: page)
        guard height > 0 else { if !filmClaims { plain(nil) }; return }
        let player = PlayerModel.shared
        if filmClaims && !player.upNextShown && AsideMotion.shared.progress == 0 && !Flight.shared.holdsBig { plain(nil); return }
        if window?.parent !== page || window?.isVisible != true { show(over: page, height: height) }
        plain(tone)
    }

    func plain(_ tone: NotchTone.Tone?) {
        if let tone {
            // Asked each time: light or dark may have changed.
            let look = pageWindow?.effectiveAppearance ?? NSApp.effectiveAppearance
            var color: CGColor = .black
            look.performAsCurrentDrawingAppearance { color = NotchTone.color(tone).cgColor }
            if edge.backgroundColor != color {
                if edge.opacity > 0, let from = edge.presentation()?.backgroundColor ?? edge.backgroundColor {
                    let turn = CABasicAnimation(keyPath: "backgroundColor")
                    turn.fromValue = from; turn.toValue = color; turn.duration = 0.25; turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    edge.add(turn, forKey: "tone")
                }
                edge.backgroundColor = color
            }
        }
        guard tone != NotchTone.shared.tone else { return }
        let was = NotchTone.shared.tone
        NotchTone.shared.tone = tone
        guard (was == nil) != (tone == nil) else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = edge.presentation()?.opacity ?? edge.opacity
        fade.toValue = tone == nil ? 0 : 1
        fade.duration = 0.25
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        edge.add(fade, forKey: "plain")
        edge.opacity = tone == nil ? 0 : 1
    }
}

/// The shade along the top of the player, so its buttons read on bright pictures: black, easing out downwards.
enum TopShade {
    static let height: CGFloat = 170
    @MainActor static func make() -> CAGradientLayer {
        let layer = CAGradientLayer()
        // Eased at both ends, as the bottom one is: 0.6 at the very top, flat there, then down to nothing.
        let steps = 24
        layer.colors = (0...steps).map { n in
            let t = Double(n) / Double(steps), eased = t * t * (3 - 2 * t)
            return CGColor(gray: 0, alpha: 0.6 * (1 - eased))
        }
        layer.locations = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        // Counted from the bottom: the top is 1.
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        layer.opacity = 0
        return layer
    }
}
