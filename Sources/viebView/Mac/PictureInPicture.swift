import AppKit
import AVFoundation
import SwiftUI

/// Picture in Picture on the Mac. The system's window takes a view of ours, with the film's own layer in it.
///
/// AVKit's way for such a layer doesn't work here: it leaves the layer in the player and shows a copy of it, one to one and from its
/// corner, so the window had a shifted corner of the film or nothing at all in it. AVKit itself puts everything into the same system
/// window (`PIPViewController`), which takes any view: with the real layer in it, it's the film, at the window's size.
@MainActor @Observable
final class PictureInPicture: NSObject {
    static let shared = PictureInPicture()
    private(set) var isActive = false
    @ObservationIgnored private(set) var isComing = false
    @ObservationIgnored private var panel: (any SystemPanel)?
    @ObservationIgnored private var picture: NSViewController?

    /// The system's class for it, if this system has it the way it's used here.
    private static let panelClass: NSViewController.Type? = {
        guard dlopen("/System/Library/PrivateFrameworks/PIP.framework/PIP", RTLD_NOW) != nil, let found = NSClassFromString("PIPViewController") as? NSViewController.Type,
              found.instancesRespond(to: #selector(SystemPanel.presentViewControllerAsPictureInPicture(_:))),
              found.instancesRespond(to: #selector(setter: SystemPanel.aspectRatio)), found.instancesRespond(to: #selector(setter: SystemPanel.delegate)) else { return nil }
        return found
    }()
    static var isPossible: Bool { panelClass != nil }

    func toggle() { isActive ? leave() : enter() }

    private func enter() {
        let player = PlayerModel.shared
        guard player.isOpen, panel == nil, let made = Self.panelClass?.init() else { return }
        let panel = unsafeBitCast(made, to: (any SystemPanel).self)
        let view = PictureView(frame: CGRect(x: 0, y: 0, width: 480, height: 480 / max(player.videoAspect, 0.1)))
        view.autoresizingMask = [.width, .height]
        let controller = NSViewController()
        controller.view = view
        self.panel = panel; picture = controller
        isComing = true
        panel.delegate = self
        shaped = 0
        follow()
        panel.presentViewControllerAsPictureInPicture(controller)
        // Only now the film moves over, with a still of itself left behind; the player says where it is meanwhile.
        view.take()
        isComing = false
        withAnimation(.smooth(duration: 0.3)) { isActive = true }
    }

    /// Back to where it came from: it flies into its place there, if that can be seen.
    private func leave() {
        guard let panel, let picture else { return }
        if let (window, rect) = place { panel.replacementWindow = window; panel.replacementRect = rect }
        panel.dismiss(picture)
    }

    /// Where the player has the picture: AppKit's way, from the window's bottom.
    private var place: (NSWindow, CGRect)? {
        guard let window = home, window.isVisible, !window.isMiniaturized, window.isOnActiveSpace, let bounds = window.contentView?.bounds else { return nil }
        let player = PlayerModel.shared
        guard player.isMini else { return (window, pictureRect(in: bounds, aspect: player.videoAspect)) }
        guard let r = MiniHover.shared.rect else { return nil }
        return (window, CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height))
    }
    private var home: NSWindow? {
        NSApp.windows.first { $0.styleMask.contains(.titled) && $0.frame.width >= 500 && !($0 is NSPanel) && $0.identifier?.rawValue.contains("Settings") != true }
    }

    /// The film's shape as the window has been told it.
    @ObservationIgnored private var shaped: CGFloat = 0

    /// Playing, paused, moved on in the film: the window has to know.
    func follow() {
        guard let panel else { return }
        let player = PlayerModel.shared, aspect = max(player.videoAspect, 0.1)
        if abs(aspect - shaped) > 0.001 { shaped = aspect; panel.aspectRatio = CGSize(width: 1000 * aspect, height: 1000) }
        let length = max(player.duration, player.time + 1, 1), at = player.time, rate = Double(player.speed)
        // 0 stands, 1 waits, 2 runs.
        let status = !player.isPlaying ? 0 : player.isBuffering ? 1 : 2
        guard (panel as? NSObject)?.responds(to: #selector(SystemPanel.updatePlaybackState(using:))) == true else { return }
        panel.updatePlaybackState { state in
            guard let state = state as? NSObject else { return }
            let known = unsafeBitCast(state, to: (any SystemPanelState).self)
            if state.responds(to: #selector(SystemPanelState.setContentType(_:))) { known.setContentType(1) }
            if state.responds(to: #selector(SystemPanelState.setContentDuration(_:))) { known.setContentDuration(length) }
            if state.responds(to: #selector(SystemPanelState.setPlaybackRate(_:elapsedTime:timeControlStatus:))) { known.setPlaybackRate(status == 2 ? rate : 0, elapsedTime: at, timeControlStatus: status) }
        }
    }

    func cameToFront() {}

    /// The player is closed: nothing goes back anywhere.
    func stop() {
        guard panel != nil else { return }
        if let panel, let picture { panel.delegate = nil; panel.dismiss(picture) }
        over()
    }

    private func over() {
        panel = nil; picture = nil; isComing = false
        // The player takes the film back as soon as it hears of this.
        withAnimation(.smooth(duration: 0.3)) { isActive = false }
    }

    /// What's in the window, for a look at it.
    var shown: (context: UInt32, layer: CALayer)? {
        guard let context = (panel as? NSObject)?.value(forKey: "context") as? NSObject, let id = context.value(forKey: "contextId") as? UInt32, let layer = context.value(forKey: "layer") as? CALayer else { return nil }
        return (id, layer)
    }
    /// The window made this big, as if it had been pulled at.
    func resize(to size: CGSize) {
        guard let window = picture?.view.window else { return }
        window.setFrame(CGRect(origin: window.frame.origin, size: size), display: true)
    }

    /// One of the window's own buttons, by the way the system says it. For checks.
    func press(_ name: String) {
        guard let object = panel as? NSObject else { return }
        func method(_ name: String) -> (Selector, IMP)? { let s = NSSelectorFromString(name); return object.responds(to: s) ? (s, object.method(for: s)) : nil }
        func act(_ n: Int) { if let (s, m) = method("_pipAction:") { unsafeBitCast(m, to: (@convention(c) (NSObject, Selector, Int) -> Void).self)(object, s, n) } }
        func playing(_ on: Bool) { if let (s, m) = method("_pipActionSetPlaying:") { unsafeBitCast(m, to: (@convention(c) (NSObject, Selector, Bool) -> Void).self)(object, s, on) } }
        func skip(_ by: Double) { if let (s, m) = method("_pipActionSkipInterval:") { unsafeBitCast(m, to: (@convention(c) (NSObject, Selector, Double) -> Void).self)(object, s, by) } }
        switch name {
        case "close": act(0)
        case "restore": act(1)
        case "play": playing(true)
        case "pause": playing(false)
        case "on": skip(15)
        default: skip(-15)
        }
    }
    var state: String { "\((panel as? NSObject)?.value(forKey: "playbackState").map { ($0 as? NSObject)?.debugDescription ?? "" } ?? "no window")" }

    /// Holds the film's layer, always as big as the window.
    private final class PictureView: NSView {
        private let display = PlayerModel.shared.engine.display
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = .black
            layer?.masksToBounds = true
        }
        required init?(coder: NSCoder) { nil }
        func take() {
            guard let layer else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            VideoOwner.move(to: layer)
            fit()
            VideoOwner.fillIn()
            CATransaction.commit()
        }
        override func layout() { super.layout(); fit() }
        override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); fit() }
        private func fit() {
            guard let layer, display.superlayer === layer, bounds.width > 1, bounds.height > 1 else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            display.removeAnimation(forKey: "position"); display.removeAnimation(forKey: "bounds")
            // The window has the film's shape but for a fraction of a point, which would show as a hairline.
            let alike = abs(bounds.width / bounds.height / max(PlayerModel.shared.videoAspect, 0.1) - 1) < 0.02
            let gravity: AVLayerVideoGravity = alike ? .resizeAspectFill : .resizeAspect
            if display.videoGravity != gravity { display.videoGravity = gravity }
            if display.frame != bounds { display.frame = bounds }
            CATransaction.commit()
        }
    }
}

// MARK: - What the window says

extension PictureInPicture {
    @objc(pipAction:setPlaying:) func pip(_ panel: NSObject, setPlaying playing: Bool) {
        playing ? PlayerModel.shared.resume() : PlayerModel.shared.pause()
        follow()
    }
    @objc(pipAction:skipInterval:) func pip(_ panel: NSObject, skip seconds: Double) { PlayerModel.shared.skip(seconds) }
    /// Its cross: as everywhere on the Mac, the film stands then, back in the player.
    @objc(pipActionClose:) func pipClose(_ panel: NSObject) {
        PlayerModel.shared.pause()
        leave()
    }
    /// Its button back to the app.
    @objc(pipActionRestore:) func pipRestore(_ panel: NSObject) {
        if let home { if home.isMiniaturized { home.deminiaturize(nil) }; if !AppInfo.isDriven { NSApp.activate(); home.makeKeyAndOrderFront(nil) } }
        leave()
    }
    @objc(pipDidClose:) func pipDidClose(_ panel: NSObject) { if self.panel != nil { over() } }
}

/// The parts of the system's class that are used. It has no public header.
@objc private protocol SystemPanel {
    weak var delegate: AnyObject? { get set }
    var aspectRatio: CGSize { get set }
    weak var replacementWindow: NSWindow? { get set }
    var replacementRect: CGRect { get set }
    func presentViewControllerAsPictureInPicture(_ controller: NSViewController)
    @objc(dismissViewController:) func dismiss(_ controller: NSViewController)
    @objc(updatePlaybackStateUsingBlock:) func updatePlaybackState(using block: (AnyObject) -> Void)
}
@objc private protocol SystemPanelState {
    func setContentType(_ type: Int)
    func setContentDuration(_ seconds: Double)
    func setPlaybackRate(_ rate: Double, elapsedTime: Double, timeControlStatus: Int)
}
