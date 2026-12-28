import AVKit
import SwiftUI

/// The controls around the picture: when they show, what the keys tell you, and the menus.
@MainActor @Observable
final class PlayerChrome {
    static let shared = PlayerChrome()
    private(set) var visible = true
    /// A menu or popover is open: the controls stay.
    var menuOpen = false { didSet { poke() } }
    enum Panel { case tracks, quality, settings, volume }
    /// Pulled up over the bar: the chapters or the show's episodes.
    enum Drawer { case chapters, episodes }
    /// One at a time with the insights: they'd lie over each other.
    var drawer: Drawer? { didSet { if drawer != oldValue { season = nil }; if drawer != nil, insights { insights = false }; poke() } }
    /// The season picked in the episodes drawer; none yet: the one playing.
    var season: Int?
    /// About what's playing: the episode, its people, the chapter.
    var insights = false { didSet { if insights, drawer != nil { drawer = nil }; poke() } }
    /// The popover that's open, if any.
    var panel: Panel? { didSet { if panel != oldValue { menuOpen = panel != nil } } }
    /// Whether this one is open. One that closes because another opened leaves that one alone.
    func isOpen(_ one: Panel) -> Binding<Bool> {
        Binding(get: { self.panel == one }, set: { if $0 { self.panel = one } else if self.panel == one { self.panel = nil } })
    }
    /// On a phone held sideways the settings are a panel at the side, like insights, instead of a sheet.
    func settingsBeside(_ size: CGSize) -> Bool { Platform.isHandset && Platform.isPhone && size.width > size.height && panel == .settings }
    /// A phone has room for the panel or for the controls, not for both: with one open, the bar and the buttons go. Under
    /// the panel they shone through, and their glass moved along with every touch on it.
    func isCovered(_ size: CGSize) -> Bool { Platform.isPhone && insights || settingsBeside(size) }
    /// The time at the end of the bar: what's left, or the whole length.
    var showsRemaining = true
    /// The pointer rests on the controls.
    var hovering = false { didSet { poke() } }
    /// The buttons at the top the pointer is on. Each counts for itself: from one to the next, leaving can come after arriving.
    @ObservationIgnored private var pointedAt: Set<UUID> = []
    func points(_ on: Bool, at id: UUID) {
        if on { pointedAt.insert(id) } else if pointedAt.remove(id) == nil { return }
        poke(quietly: !on)
    }
    /// A finger is down somewhere: held on a button, or moving through a list. The controls wait with going until it's
    /// lifted, and only then does their time start again. It brings nothing by itself: a tap decides that.
    @ObservationIgnored var touching = false { didSet { if touching != oldValue, visible { poke(quietly: true) } } }
    var scrubbing = false { didSet { poke() } }
    /// The drag along the timeline, while there is one.
    /// Where on the bar the mouse or finger went down.
    @ObservationIgnored var scrubStart: CGPoint?
    /// Where the bar is, for tests.
    @ObservationIgnored var barFrame = CGRect.zero
    var scrub: ScrubDrag? { didSet { if (scrub != nil) != scrubbing { scrubbing = scrub != nil } } }
    /// How wide the timeline is, for the development checks that drag along it.
    @ObservationIgnored var barWidth: CGFloat = 1
    /// For checks: as if the pointer were there on the bar.
    var pretendedHover: CGFloat?
    /// The picture fills the screen and loses its edges, instead of showing all of it with bars.
    var fills = false
    func fill(_ on: Bool) {
        guard on != fills, !PlayerModel.shared.upNextShown else { return }
        Haptics.tick()
        withAnimation(.smooth(duration: 0.42)) { fills = on }
        hint(on ? L("Filling the Screen") : L("Whole Picture"))
    }
    /// For the development checks: the settings page to open on.
    var panelStart: String?
    /// Test runs only: where the pointer would be in the panel.
    var pretendHover: CGFloat?
    private(set) var volumeShown = false
    private(set) var hintText: String?
    /// The big sign in the middle after play or pause, briefly.
    private(set) var flash: (symbol: String, id: Int)?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored private var flashes = 0

    /// Something happened: the controls come and stay a while.
    func poke(keys: Bool = false, quietly: Bool = false) {
        if !visible, !keys, !quietly { withAnimation(.easeOut(duration: 0.2)) { visible = true } }
        hiding?.cancel()
        // Paused, they stay longer: you may be about to do something.
        let paused = !PlayerModel.shared.isPlaying && Self.hidesWhenPaused
        hiding = Task {
            try? await Task.sleep(for: .seconds(paused ? 6 : keys ? 1.2 : 2.6))
            guard !Task.isCancelled else { return }
            hideIfIdle()
        }
    }

    /// Paused, the bars and buttons still fade after a while, once the pointer has left them: a still frame to look at.
    static var hidesWhenPaused: Bool { UserDefaults.standard.object(forKey: "hidesWhenPaused") as? Bool ?? true }

    func hideIfIdle() {
        let player = PlayerModel.shared
        guard visible, player.isPlaying || Self.hidesWhenPaused && !player.isStarting && player.item != nil, !player.isBuffering || !player.isStarting, !menuOpen, !hovering, pointedAt.isEmpty, !touching, !scrubbing, drawer == nil, !insights, player.problem == nil else { return }
        withAnimation(.easeInOut(duration: 0.45)) { visible = false }
        #if os(macOS)
        NSCursor.setHiddenUntilMouseMoves(true)
        #endif
    }

    func toggle() {
        if visible, PlayerModel.shared.isPlaying { hiding?.cancel(); withAnimation(.easeInOut(duration: 0.3)) { visible = false } } else { poke() }
    }

    func reset() { visible = true; hiding?.cancel(); poke() }

    #if os(iOS)
    @ObservationIgnored private var lastTap = (time: Date.distantPast, side: 0)
    @ObservationIgnored private var skipped = Date.distantPast
    @ObservationIgnored private var waitingTap: Task<Void, Never>?

    /// A tap on the picture. In the middle it shows or hides the controls at once. At the sides it waits a moment:
    /// a second tap there jumps back or ahead instead, and each tap after that, while they keep coming, jumps again.
    func tap(side: Int) {
        guard side != 0 else { tapToggle(); return }
        let now = Date()
        let streak = lastTap.side == side && (now.timeIntervalSince(lastTap.time) < 0.32 || now.timeIntervalSince(skipped) < 0.8)
        lastTap = (now, side)
        waitingTap?.cancel()
        if streak {
            let player = PlayerModel.shared
            guard !player.upNextShown, player.problem == nil else { return }
            let back = side < 0
            let by = back ? -PlaybackPrefs.skipBack : PlaybackPrefs.skipAhead
            player.skip(by)
            showJump(by)
            Haptics.tick()
            skipped = now
            return
        }
        waitingTap = Task {
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            tapToggle()
        }
    }

    /// Showing, a tap puts the controls away, paused too (episodes or insights open close first); hidden, it brings them.
    private func tapToggle() {
        guard visible else { poke(); return }
        hiding?.cancel()
        if drawer != nil || insights || panel != nil {
            withAnimation(.smooth(duration: 0.35)) { drawer = nil; insights = false; panel = nil }
            poke()
            return
        }
        withAnimation(.easeInOut(duration: 0.4)) { visible = false }
    }
    #endif

    func showVolume() {
        withAnimation(.smooth(duration: 0.2)) { volumeShown = true }
        volumeTask?.cancel()
        volumeTask = Task {
            try? await Task.sleep(for: .seconds(1.3))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.4)) { volumeShown = false }
        }
    }

    func hint(_ text: String, seconds: Double = 1.8) {
        withAnimation(.smooth(duration: 0.2)) { hintText = text }
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.4)) { hintText = nil }
        }
    }

    func flash(_ symbol: String) {
        flashes += 1
        let id = flashes
        withAnimation(.spring(response: 0.32, dampingFraction: 0.68)) { flash = (symbol, id) }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if flash?.id == id { withAnimation(.easeOut(duration: 0.3)) { flash = nil } }
        }
    }

    /// How far it has just jumped, in seconds or frames, back if negative. Jumps the same way in quick succession add up.
    private(set) var jump: (amount: Double, frames: Bool, id: Int)?
    @ObservationIgnored private var jumpCount = 0
    func showJump(_ amount: Double, frames: Bool = false) {
        jumpCount += 1
        let id = jumpCount
        let before = jump.flatMap { $0.frames == frames && ($0.amount < 0) == (amount < 0) ? $0.amount : nil } ?? 0
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { jump = (before + amount, frames, id) }
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            if jump?.id == id { withAnimation(.easeOut(duration: 0.3)) { jump = nil } }
        }
    }

    func endFlash() { flashes += 1; withAnimation(.easeOut(duration: 0.15)) { flash = nil } }

    /// Off, then each subtitle in turn.
    func cycleSubtitles() {
        let player = PlayerModel.shared
        let all = player.subtitleTracks
        guard !all.isEmpty else { hint(L("No subtitles")); return }
        let next: Stream? = if let current = player.subtitle, let i = all.firstIndex(of: current) { i + 1 < all.count ? all[i + 1] : nil } else { all.first }
        player.select(subtitle: next)
        hint(next.map { L("Subtitles: \($0.menuTitle)") } ?? L("Subtitles Off"))
    }
}

struct PlayerView: View {
    var body: some View {
        #if os(macOS)
        // The picture is an AppKit layer, which would cover anything SwiftUI draws beside it: the controls live in a view of their own above it.
        VideoSurface(overlay: PlayerOverlay(), fills: PlayerChrome.shared.fills, flight: Flight.shared.phase, pip: PictureInPicture.shared.isActive)
            .background(WindowChrome(visible: PlayerChrome.shared.visible || PlayerModel.shared.upNextShown, leaving: Flight.shared.holdsBig))
            .onAppear { PlayerChrome.shared.reset() }
        #else
        // UIKit puts SwiftUI's views above a layer view of its own accord.
        ZStack {
            VideoLayer(fills: PlayerChrome.shared.fills).ignoresSafeArea()
            PlayerOverlay()
        }
        .background(Color.black)
        .statusBarHidden(!PlayerChrome.shared.visible)
        .persistentSystemOverlays(.hidden)
        .onAppear { PlayerChrome.shared.reset(); UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #endif
    }
}

/// Everything over the picture.
struct PlayerOverlay: View {
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }
    private var pip: PictureInPicture { .shared }
    @State private var slowStart = false
    @State private var lastClick: TimeInterval = 0
    @State private var clickToggled = false
    /// Just opened: black first, the picture only once the player has faded in. A picture that came at once showed
    /// through the page still fading out behind it.
    @State private var opening = Date().timeIntervalSince(PlayerModel.shared.startedAt) < 1
    /// The next episode while it's announced, and how far the picture has stepped aside for it: 0 in its own place, 1 in the corner.
    @State private var announced: Item? = PlayerModel.shared.upNextShown ? PlayerModel.shared.nextEpisode : nil
    @State private var aside: CGFloat = PlayerModel.shared.upNextShown ? 1 : 0
    /// One that's still fading out has no more say in where the picture is.
    @State private var me = UUID()
    /// From one episode to the next everything goes dark for a moment, however quickly the next one is there: what changes, changes behind that.
    @State private var changing = false
    @State private var changes = 0
    /// A phone turns sideways for the player. Until it has, the controls would only flash by in a place that isn't theirs; if it stays upright, they come after all.
    @State private var staysUpright = false
    @State private var pinched = Date.distantPast

    var body: some View {
        #if os(iOS)
        // The controls keep clear of the notch and the home bar; the picture and its subtitles don't.
        GeometryReader { outer in overlay(insets: outer.safeAreaInsets) }
        #else
        overlay(insets: EdgeInsets())
        #endif
    }

    private func overlay(insets: EdgeInsets) -> some View {
        GeometryReader { geo in
            let size = geo.size
            // Filling the screen, the picture (and so where subtitles sit) is the whole screen.
            #if os(iOS)
            let turning = Platform.isHandset && size.height > size.width && !staysUpright && Upright.shared.expectsSideways
            #else
            let turning = false
            #endif
            let video = chrome.fills ? CGRect(origin: .zero, size: size) : fitted(size, aspect: player.videoAspect)
            ZStack {
                // A skip dips through black.
                Color.black.opacity(player.dimmed ? 1 : 0).ignoresSafeArea().allowsHitTesting(false)
                SubtitleLayer(video: video, picture: filled(size, aspect: player.videoAspect), height: size.height, lifted: chrome.visible ? 150 : 0).opacity(player.upNextShown ? 0 : 1)
                // iPhone: a tap shows or hides the controls (with a pause button in the middle). Mac: a click pauses, as in other players, and a double click is full screen.
                #if os(iOS)
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { p in chrome.tap(side: p.x < size.width / 3 ? -1 : p.x > size.width * 2 / 3 ? 1 : 0) }
                    // Well clear of the lower edge, where the same swipe leaves the app.
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { g in
                        let up = -g.translation.height
                        guard up > 70, up > abs(g.translation.width) * 1.6, g.startLocation.y < size.height * 0.86, Date().timeIntervalSince(pinched) > 0.4 else { return }
                        Upright.shared.swiped()
                    })
                    .overlay { SwipeZones() }
                #else
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { click() }
                #endif
                #if os(macOS)
                // The top edge still moves the window, as a title bar would.
                TopEdge(click: click).frame(height: 52)
                    .frame(maxHeight: .infinity, alignment: .top)
                #endif
                if pip.isActive { Color.black; PictureInPicturePlaceholder() }
                // Under the curtain: on to the next episode, all of this goes dark as it is.
                UpNextStage(progress: aside, holder: me, next: announced, size: size, insets: insets).allowsHitTesting(announced != nil && !player.isStarting)
                if player.isStarting || player.item == nil || opening || changing {
                    StartingCurtain().transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: PlayerModel.curtainFall)), removal: .opacity.animation(.easeOut(duration: 0.45))))
                }
                let next = announced
                CenterSigns().opacity(next == nil ? 1 : 0)
                // Not one of the controls: it stays while they come and go, to read while the film plays, until it's closed.
                if player.showsStats {
                    let upright = size.height > size.width
                    let shown = next == nil && player.rest == nil && !turning && !pip.isActive && (!Platform.isTouch || player.isFull) && !chrome.settingsBeside(size) && !(chrome.isCovered(size) && upright)
                    StatsPanel().padding(.top, Platform.isPhone ? (upright ? 104 : 58) : 64).padding(.leading, 20).padding(insets)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .opacity(shown ? 1 : 0).allowsHitTesting(shown).animation(.easeOut(duration: 0.2), value: shown)
                        .transition(.opacity.combined(with: .offset(y: -6)))
                }
                // While it starts, the curtain alone: controls fading in over the page behind looked broken. Only a slow start brings them.
                let controls = chrome.visible && !turning && (!Platform.isTouch || player.isFull) && next == nil && !opening && (!player.isStarting || slowStart) && player.rest == nil
                Controls(size: size, insets: insets).opacity(controls ? 1 : 0).allowsHitTesting(controls)
                    .animation(.easeInOut(duration: 0.35), value: controls)
                    #if os(macOS)
                    .onChange(of: controls, initial: true) { NotchStrip.shared.isShaded = controls }
                    #endif
                // Never higher than the screen: above the open drawer it was on a phone, and pushed the bar down to the edge.
                FloatingButtons(barShown: chrome.visible, isUpright: Platform.isPhone && UpNextLayout.isUpright(size)).padding(insets).frame(width: size.width, height: size.height, alignment: .bottom).opacity(next == nil && player.rest == nil && !player.isStarting && !turning && !chrome.isCovered(size) && (!Platform.isTouch || player.isFull) ? 1 : 0).allowsHitTesting(next == nil && player.rest == nil && !chrome.isCovered(size))
                    .animation(.easeOut(duration: 0.2), value: chrome.isCovered(size))
                    .animation(.easeOut(duration: 0.25), value: next == nil && !player.isStarting)
                if let problem = player.problem { ProblemCard(text: problem).transition(.scale(scale: 0.96).combined(with: .opacity)) }
                if let rest = player.rest { RestScreen(rest: rest).transition(.opacity) }
            }
            .onContinuousHover { phase in if case .active = phase { chrome.poke() } }
            #if os(iOS)
            .gesture(TouchWatch())
            #endif
            #if os(macOS)
            // The picture takes a new size of the window at once, so what lies over it does too, whatever else is being animated just then.
            .transaction(value: size) { $0.animation = nil }
            #endif
            #if os(iOS)
            .task(id: size.height > size.width) {
                staysUpright = false
                guard size.height > size.width else { return }
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled { staysUpright = true }
            }
            #endif
            // Pinch out anywhere (on a trackpad too) to fill the screen without bars, pinch in for the whole picture again.
            .simultaneousGesture(MagnifyGesture().onEnded { pinch in
                pinched = Date()
                chrome.fill(pinch.magnification > 1.06 ? true : pinch.magnification < 0.94 ? false : chrome.fills)
            })
        }
        // The picture fills the window, title bar included: so does everything that's placed by it.
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onChange(of: player.isPlaying) { _, playing in if !playing { chrome.poke() } }
        // What the player has to say (switching to a conversion, the sleep timer) shows as a hint for a while.
        .onChange(of: player.notice) { _, text in if let text { chrome.hint(text, seconds: 4); player.notice = nil } }
        .animation(.smooth(duration: 0.3), value: player.problem)
        .animation(.easeOut(duration: 0.4), value: player.isStarting)
        .task {
            guard opening else { return }
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeOut(duration: 0.45)) { opening = false }
        }
        .task(id: player.isStarting) {
            slowStart = false
            guard player.isStarting else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled, player.isStarting { slowStart = true }
        }
        .onChange(of: player.upNextShown) { _, shown in announce(shown) }
        .onAppear { AsideMotion.shared.holder = me; AsideMotion.shared.move(to: announced == nil ? 0 : aside, by: me) }
        // Closed with the next episode announced, and opened again before it had faded: nothing is left of the announcement. The same
        // once a film has started, whatever came in between: without an announcement the picture is in its place.
        .onChange(of: player.isOpen) { _, open in if open { settle() } }
        .onChange(of: player.isStarting) { _, starting in if !starting { settle() } }
        .onChange(of: player.item?.id) { old, new in
            guard old != nil, new != nil, !opening, player.isStarting else { return }
            changes += 1
            let this = changes
            changing = true
            Task {
                try? await Task.sleep(for: .seconds(PlayerModel.curtainFall + 0.1))
                if this == changes { withAnimation(.easeOut(duration: 0.45)) { changing = false } }
            }
        }
    }

    private func settle() {
        guard !player.upNextShown else { return }
        var still = Transaction(); still.disablesAnimations = true
        withTransaction(still) { announced = nil; aside = 0 }
        AsideMotion.shared.holder = me
        AsideMotion.shared.move(to: 0, by: me)
    }

    /// The picture steps aside for the next episode, or goes back to its place, in one movement with everything around it.
    private func announce(_ shown: Bool) {
        let move: Animation? = Platform.reduceMotion ? nil : .timingCurve(0.3, 0, 0.16, 1, duration: 0.55)
        if shown {
            announced = player.nextEpisode
            withAnimation(move) { aside = 1 }
        } else if !player.isOpen {
            // Closing: it all fades as it is.
        } else if player.isStarting {
            // On to the next one. Nothing grows or shrinks: once it's dark, the picture is in its place again.
            Task {
                try? await Task.sleep(for: .seconds(PlayerModel.curtainFall + 0.03))
                guard !player.upNextShown, player.isOpen else { return }
                var still = Transaction(); still.disablesAnimations = true
                withTransaction(still) { announced = nil; aside = 0 }
                AsideMotion.shared.move(to: 0, by: me)
            }
        } else {
            withAnimation(move) { aside = 0 } completion: { if !player.upNextShown { announced = nil } }
        }
    }

    #if os(macOS)
    /// Acts at once. Waiting to see whether a second click comes held up every pause; when one does, it takes the first
    /// one back and goes full screen.
    private func click() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastClick < NSEvent.doubleClickInterval {
            lastClick = 0
            if clickToggled { player.togglePlay(); chrome.endFlash() }
            toggleFullScreen()
        } else {
            lastClick = now
            clickToggled = clickPause()
        }
    }

    /// Pause or play, with the sign in the middle. Panels open close first instead. Whether it paused or played.
    private func clickPause() -> Bool {
        if chrome.drawer != nil || chrome.insights || chrome.panel != nil {
            withAnimation(.smooth(duration: 0.3)) { chrome.drawer = nil; chrome.insights = false; chrome.panel = nil }
            return false
        }
        guard !player.upNextShown, player.problem == nil else { return false }
        player.togglePlay()
        chrome.flash(player.isPlaying ? "play.fill" : "pause.fill")
        chrome.poke()
        return true
    }
    #endif

    private func fitted(_ size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        let width = min(size.width, size.height * aspect), height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// The whole picture made to cover the screen, over its edges.
    private func filled(_ size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        let width = max(size.width, size.height * aspect), height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func toggleFullScreen() {
        #if os(macOS)
        NSApp.keyWindow?.toggleFullScreen(nil)
        #endif
    }
}

extension AnyTransition {
    /// Comes the last few points to its place while it fades in, and goes with a quicker fade, barely moving.
    /// All the way from the edge, a panel crossed the bar and everything else on its way.
    static func nudge(x: CGFloat = 0, y: CGFloat = 0) -> AnyTransition {
        .asymmetric(insertion: .offset(x: x, y: y).combined(with: .opacity), removal: .offset(x: x / 2, y: y / 2).combined(with: .opacity).animation(.easeOut(duration: 0.16)))
    }
}

extension Animation {
    /// Down at once, up again softly, together with what the press changed.
    static func press(_ down: Bool) -> Animation { down ? .easeOut(duration: 0.1) : .spring(response: 0.26, dampingFraction: 0.9) }
}

extension View {
    /// Play turning into pause and the like: the system's own pace for it lags behind the press.
    func quickSwap() -> some View { contentTransition(.symbolEffect(.replace, options: .speed(2.6))) }
}

// MARK: - The picture

/// Where a picture of this shape sits, whole, in the middle of these bounds.
func pictureRect(in bounds: CGRect, aspect: CGFloat) -> CGRect {
    guard bounds.width > 0, bounds.height > 0, aspect > 0 else { return bounds }
    let width = min(bounds.width, bounds.height * aspect), height = width / aspect
    // A gap of a point on either side is rounding, not a bar: the picture covers it.
    if bounds.width - width <= 2, bounds.height - height <= 2 { return bounds }
    return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height).integral
}

#if os(macOS)
/// The engine's layer, filling the view, with the controls in a hosting view on top. Resizing never animates, so the picture never lags behind the window.
private struct VideoSurface<Overlay: View>: NSViewRepresentable {
    let overlay: Overlay
    var fills = false
    var flight = Flight.Phase.none
    var pip = false
    final class Surface: NSView {
        /// The picture fills the window (or the whole screen, up beside the camera) and loses its edges.
        var fills = false { didSet { if fills != oldValue { zoomTime = 0.42; needsLayout = true } } }
        private let flyer = FlightLayer()
        /// On its way between here and the small player in the corner.
        var flight = Flight.Phase.none { didSet { if flight != oldValue, flight == .up || flight == .down { flies = true; needsLayout = true } } }
        private var flies = false
        private func fly() {
            guard flies, bounds.width > 0, let layer else { return }
            flies = false
            let mini = Flight.shared.mini
            guard mini.width > 0 else { return }
            let frame = CGRect(x: mini.minX, y: bounds.height - mini.maxY, width: mini.width, height: mini.height)
            let whole = pictureRect(in: bounds, aspect: aspect), zoom = glow.zoom
            let big = CGRect(x: whole.midX - whole.width * zoom / 2, y: whole.midY + glow.shift - whole.height * zoom / 2, width: whole.width * zoom, height: whole.height * zoom)
            flyer.fly(layer, controls: host.layer, up: flight == .up, frame: frame, picture: pictureRect(in: frame, aspect: aspect), big: big)
        }
        private var zoomTime = 0.0
        /// Gliding between the two: layout leaves it alone until then.
        private var glidesUntil: CFTimeInterval = 0
        let display = PlayerModel.shared.engine.display
        let host: NSHostingView<Overlay>
        /// Light from the picture in the bars, under it.
        let glow = AmbientGlow()
        var pip = false { didSet { glow.paused = pip || AsideMotion.shared.progress > 0 } }
        var aspect: CGFloat = 16 / 9 { didSet { if aspect != oldValue { needsLayout = true } } }
        init(_ overlay: Overlay) {
            host = NSHostingView(rootView: overlay)
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = .black
            layer?.addSublayer(glow.layer)
            layer?.addSublayer(glow.mirror)
            // Over the picture, under the controls.
            layer?.addSublayer(topShade)
            NotchStrip.shared.playerShade = topShade
            host.sizingOptions = []
            addSubview(host)
        }
        private let topShade = TopShade.make()
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { glow.start() } else {
                glow.stop(); NotchStrip.shared.filmClaims = false; NotchStrip.shared.hide()
                if NotchStrip.shared.playerShade === topShade { NotchStrip.shared.isShaded = false }
            }
            if window != nil { AsideMotion.shared.moved = { [weak self] in self?.placePicture() } }
            watching.forEach(NotificationCenter.default.removeObserver); watching = []
            guard let window else { return }
            entered = window.styleMask.contains(.fullScreen)
            // Only once there, and gone before it leaves: on the way the window flies between its two sizes.
            for (name, on) in [(NSWindow.didEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)] {
                watching.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.entered = on; self?.needsLayout = true }
                })
            }
        }
        private var watching: [any NSObjectProtocol] = []
        private var entered = false
        override func layout() {
            super.layout()
            host.frame = bounds
            CATransaction.begin(); CATransaction.setDisableActions(true)
            topShade.frame = CGRect(x: 0, y: bounds.height - TopShade.height, width: bounds.width, height: TopShade.height)
            CATransaction.commit()
            let strip = entered && !Flight.shared.holdsBig ? NotchStrip.height(over: window) : 0
            NotchStrip.shared.filmClaims = strip > 0
            if strip > 0, let window { NotchStrip.shared.show(over: window, height: strip) } else { NotchStrip.shared.hide(softly: !entered) }
            glow.reach(up: strip, with: strip > 0 ? NotchStrip.shared.light : nil)
            self.strip = strip
            placePicture()
            fly()
        }
        private var strip: CGFloat = 0

        /// Where the picture is while it steps aside. AppKit counts from the bottom.
        private var asideRect: CGRect {
            let r = AsideMotion.shared.rect(in: bounds.size, aspect: aspect, fills: fills, strip: strip)
            return CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        }

        /// The picture and its light, where they belong now: with every layout, and with every step of its way aside.
        private func placePicture() {
            guard bounds.width > 0 else { return }
            let aside = AsideMotion.shared.progress > 0
            let filled = fills && !aside && !pip
            PlayerModel.shared.engine.keepVideo(NotchStrip.isPossible)
            if strip > 0 {
                NotchStrip.shared.showFilm(filled)
                NotchStrip.shared.placeFilm(in: bounds, picture: pictureRect(in: bounds, aspect: aspect))
                glow.beside = NotchStrip.shared.film
            } else { glow.beside = nil }
            defer { fill(filled, strip: strip) }
            glow.staysInWindow = window.map { !$0.styleMask.contains(.fullScreen) } ?? true
            CATransaction.begin(); CATransaction.setDisableActions(true)
            glow.place(in: bounds, picture: pictureRect(in: bounds, aspect: aspect))
            glow.paused = pip || aside
            CATransaction.commit()
            // Picture in Picture borrows the layer, and the mini player has it while this one is put away: neither may be taken back.
            guard VideoOwner.claims(mini: false) else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let moves = display.superlayer !== glow.stage
            if moves { VideoOwner.move(to: glow.stage) }
            // The layer already has the picture's shape; filling it covers the last fraction of a pixel the rounding
            // leaves, which would otherwise show as a hairline at the edge (twice over, with its mirror image).
            if display.videoGravity != .resizeAspectFill { display.videoGravity = .resizeAspectFill }
            // Exactly the picture's shape: the bars around it are empty, for the light from below to show in.
            display.frame = aside ? asideRect : pictureRect(in: bounds, aspect: aspect)
            if moves { VideoOwner.fillIn() }
            CATransaction.commit()
        }

        /// Opened with it on: filled from the start, without gliding there.
        func begin(fills: Bool) { self.fills = fills; zoomTime = 0 }

        private func fill(_ filled: Bool, strip: CGFloat) {
            let picture = pictureRect(in: bounds, aspect: aspect)
            guard picture.width > 0, picture.height > 0 else { return }
            let scale = filled ? max(bounds.width / picture.width, (bounds.height + strip) / picture.height) : 1, shift = filled ? strip / 2 : 0
            let time = zoomTime, now = CACurrentMediaTime()
            zoomTime = 0
            if time > 0, glow.zoom != scale || glow.shift != shift {
                glidesUntil = now + time
                glow.zoom(to: scale, shift: shift, duration: time)
            } else if glow.zoom != scale || glow.shift != shift || (now > glidesUntil && glow.beside.map { !CATransform3DEqualToTransform($0.transform, glow.mirror.transform) } ?? false) {
                glow.zoom(to: scale, shift: shift)
            }
        }
    }
    func makeNSView(context: Context) -> Surface { let view = Surface(overlay); view.begin(fills: fills); view.flight = flight; return view }
    func updateNSView(_ view: Surface, context: Context) { view.host.rootView = overlay; view.fills = fills; view.flight = flight; view.pip = pip; view.aspect = PlayerModel.shared.videoAspect; view.needsLayout = true }
}

/// Moves the window like a title bar: from the first point of the drag, and by exactly the spot it was taken at.
/// SwiftUI's own drag of a window waited for quite a way first, and then was behind the pointer by it.
private struct TopEdge: NSViewRepresentable {
    let click: () -> Void
    final class Strip: NSView {
        var click: () -> Void = {}
        private var pressed: NSEvent?
        private var wasInFront = false
        /// From behind other windows too, as with any title bar; only the click that brings it forward doesn't count as one.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { pressed = event; wasInFront = window?.isKeyWindow ?? false }
        override func mouseDragged(with event: NSEvent) {
            guard let began = pressed, let window else { return }
            pressed = nil
            if AppInfo.isDriven { print("DRAG of the window begins after \(hypot(event.locationInWindow.x - began.locationInWindow.x, event.locationInWindow.y - began.locationInWindow.y)) pt") }
            if !window.styleMask.contains(.fullScreen) { window.performDrag(with: began) }
        }
        override func mouseUp(with event: NSEvent) {
            if pressed != nil, wasInFront { click() }
            pressed = nil
        }
    }
    func makeNSView(context: Context) -> Strip { let view = Strip(); view.click = click; return view }
    func updateNSView(_ view: Strip, context: Context) { view.click = click }
}

/// The window's own buttons come and go with the controls; the toolbar (sidebar button, back, find) stays away while the player is open.
private struct WindowChrome: NSViewRepresentable {
    let visible: Bool
    var leaving = false
    final class Probe: NSView {
        /// Shrinking into the corner: the window's own things come back meanwhile, not after.
        var leaving = false { didSet { if leaving != oldValue, window != nil { show(leaving || visible, animated: true); toolbar(shown: leaving) } } }
        var visible = true { didSet { if visible != oldValue { apply(animated: true) } } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            apply(animated: false)
            toolbar(shown: false)
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { show(true, animated: true); toolbar(shown: true) }
            super.viewWillMove(toWindow: newWindow)
        }
        private var buttons: [NSView] { [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) } }
        private var toolbarView: NSView? { window?.standardWindowButton(.closeButton)?.superview?.subviews.first { String(describing: type(of: $0)) == "NSToolbarView" } }
        func apply(animated: Bool) { show(visible, animated: animated) }
        private func show(_ on: Bool, animated: Bool) {
            let buttons = buttons
            if animated {
                NSAnimationContext.runAnimationGroup { context in context.duration = on ? 0.2 : 0.45; buttons.forEach { $0.animator().alphaValue = on ? 1 : 0 } }
            } else { buttons.forEach { $0.alphaValue = on ? 1 : 0 } }
        }
        /// In full screen the toolbar has a window of its own, and that has a grey band of its own: it goes too.
        private var fullScreenBar: NSWindow? {
            guard let window, window.styleMask.contains(.fullScreen) else { return nil }
            return NSApp.windows.first { String(describing: type(of: $0)) == "NSToolbarFullScreenWindow" && $0.screen === window.screen }
        }
        /// Hidden, not only clear: clear toolbar items would still take clicks.
        private func toolbar(shown: Bool) {
            if let bar = fullScreenBar {
                if shown { bar.ignoresMouseEvents = false }
                NSAnimationContext.runAnimationGroup { context in context.duration = shown ? 0.3 : 0.2; bar.animator().alphaValue = shown ? 1 : 0 }
                if !shown { bar.ignoresMouseEvents = true }
            }
            guard let bar = toolbarView else { return }
            if shown {
                bar.isHidden = false
                NSAnimationContext.runAnimationGroup { context in context.duration = 0.3; bar.animator().alphaValue = 1 }
            } else {
                NSAnimationContext.runAnimationGroup { context in context.duration = 0.2; bar.animator().alphaValue = 0 } completionHandler: { [weak self] in
                    if self?.window != nil { bar.isHidden = true }
                }
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.visible = visible; view.leaving = leaving }
}
#else
/// The engine's layer, filling the screen. Pinching out fills it edge to edge, pinching in shows the whole picture again.
private struct VideoLayer: UIViewRepresentable {
    final class Surface: UIView {
        let display = PlayerModel.shared.engine.display
        /// Light from the picture in the bars, under it. Not in the mini player, which has the picture's own shape.
        let glow = AmbientGlow()
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            isUserInteractionEnabled = false
            layer.addSublayer(glow.layer)
            layer.addSublayer(glow.mirror)
        }
        required init?(coder: NSCoder) { nil }
        var mini = false
        var fills = false
        var aspect: CGFloat = 16 / 9
        /// How much bigger the picture is when it fills the screen.
        var fillScale: CGFloat {
            let picture = pictureRect(in: bounds, aspect: aspect)
            guard !mini, fills, AsideMotion.shared.progress == 0, picture.width > 0, picture.height > 0 else { return 1 }
            return max(bounds.width / picture.width, bounds.height / picture.height)
        }
        /// While it glides between filling and not, layout leaves the zoom alone.
        var animating = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, !mini { glow.start() } else { glow.stop() }
            if window != nil, !mini { AsideMotion.shared.moved = { [weak self] in self?.placePicture() } }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            placePicture()
        }
        /// The picture and its light, where they belong now: with every layout, and with every step of its way aside.
        func placePicture() {
            guard bounds.width > 0 else { return }
            let aside = !mini && AsideMotion.shared.progress > 0
            glow.paused = mini || aside || PictureInPicture.shared.isActive
            CATransaction.begin(); CATransaction.setDisableActions(true)
            glow.place(in: bounds, picture: pictureRect(in: bounds, aspect: aspect))
            CATransaction.commit()
            guard VideoOwner.claims(mini: mini) else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let moves = display.superlayer !== glow.stage
            if moves { VideoOwner.move(to: glow.stage) }
            // Exactly the picture's shape (unless it fills the screen): the bars are empty, for the light from below.
            // Filling that shape covers the fraction of a pixel left by rounding, which would show as a hairline.
            let gravity: AVLayerVideoGravity = mini ? .resizeAspect : .resizeAspectFill
            if display.videoGravity != gravity { display.videoGravity = gravity }
            display.frame = mini ? bounds : aside ? AsideMotion.shared.rect(in: bounds.size, aspect: aspect, fills: fills, strip: 0) : pictureRect(in: bounds, aspect: aspect)
            VideoOwner.fitCover()
            if moves { VideoOwner.fillIn() }
            CATransaction.commit()
            if !animating, glow.zoom != fillScale { glow.zoom(to: fillScale) }
        }
    }
    var mini = false
    /// Handed in, so a change always reaches the layer.
    var fills = false
    func makeUIView(context: Context) -> Surface { let view = Surface(); view.mini = mini; return view }
    func updateUIView(_ view: Surface, context: Context) {
        let changed = view.fills != fills && view.mini == mini
        view.mini = mini
        view.fills = fills
        view.aspect = PlayerModel.shared.videoAspect
        _ = PlayerModel.shared.isMini
        _ = PictureInPicture.shared.isActive
        view.setNeedsLayout()
        // Filling the screen or showing the whole picture: everything zooms together, smoothly.
        guard changed, VideoOwner.claims(mini: mini) else { return }
        view.animating = true
        view.glow.zoom(to: view.fillScale, duration: 0.42)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak view] in view?.animating = false }
    }
}
#endif

/// Before the first picture: the backdrop, softly, with the title.
private struct StartingCurtain: View {
    private var player: PlayerModel { .shared }
    @State private var spinner = false
    /// A quick start is only black, then the picture. The title and the backdrop come only if it takes a moment.
    @State private var slow = false

    var body: some View {
        let item = player.item
        ZStack {
            // The picture fills the window inside the black, never wider than it: wider, it pushed the title off the middle.
            Color.black.overlay {
                if let item {
                    Artwork(path: item.image(item.kind == .episode ? item.thumb ?? item.showArt : item.art, wide: true), pixels: 1280, shape: .rounded(0), symbol: "", aspect: 16 / 9)
                        .aspectRatio(16 / 9, contentMode: .fill)
                        .blur(radius: 30).opacity(slow ? 0.45 : 0)
                }
            }
            .clipped()
            VStack(spacing: 14) {
                if let item {
                    Text(item.kind == .episode ? item.showName : item.title).font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                    if item.kind == .episode { Text([item.episodeLabel, item.title].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.75)) }
                }
                ProgressView().controlSize(.regular).tint(.white).opacity(spinner ? 1 : 0).padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(40)
            .opacity(slow ? 1 : 0)
        }
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(for: .milliseconds(800))
            withAnimation(.easeOut(duration: 0.5)) { slow = true }
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeOut(duration: 0.3)) { spinner = true }
        }
    }
}

/// Waiting for the connection, and the sign after play or pause.
private struct CenterSigns: View {
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }
    @State private var showsWaiting = false

    var body: some View {
        ZStack {
            if showsWaiting, !player.isStarting {
                ProgressView().controlSize(.large).tint(.white).frame(width: 74, height: 74).glassEffect(.regular, in: .circle).transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if let flash = chrome.flash {
                PlayPauseSign(playing: flash.symbol == "pause.fill", size: 30, bold: true).foregroundStyle(.white)
                    .frame(width: 84, height: 84).glassEffect(.regular, in: .circle)
                    .transition(.asymmetric(insertion: .scale(scale: 0.55).combined(with: .opacity), removal: .scale(scale: 1.2).combined(with: .opacity)))
            }
            if let jump = chrome.jump {
                let back = jump.amount < 0
                // On the side it goes to. The same one counts on; the other way, another comes on the other side.
                JumpSign(amount: abs(jump.amount), back: back, frames: jump.frames, id: jump.id)
                    .frame(maxWidth: .infinity, alignment: back ? .leading : .trailing)
                    .padding(.horizontal, 56)
                    // Around its place too, or the old one slid over to the other side as it went.
                    .id(back)
                    .transition(.asymmetric(insertion: .offset(x: back ? 10 : -10).combined(with: .opacity), removal: .opacity.animation(.easeOut(duration: 0.14))))
            }
        }
        .allowsHitTesting(false)
        .task(id: player.isBuffering) {
            // A short wait isn't worth a spinner: it would only flash.
            if player.isBuffering { try? await Task.sleep(for: .milliseconds(450)); if !Task.isCancelled, player.isBuffering { withAnimation(.smooth(duration: 0.25)) { showsWaiting = true } } }
            else { withAnimation(.smooth(duration: 0.25)) { showsWaiting = false } }
        }
    }
}

/// How far a jump went and which way: one arrow that glides off with each jump while the next one follows, and the amount, counting on.
private struct JumpSign: View {
    let amount: Double, back: Bool, frames: Bool, id: Int
    var small = false

    var body: some View {
        HStack(spacing: small ? 7 : 10) {
            if back { arrow }
            HStack(alignment: .firstTextBaseline, spacing: frames ? 5 : 3) {
                Text("\(Int(amount.rounded()))").font(.system(size: small ? 17 : 23, weight: .semibold)).monospacedDigit().contentTransition(.numericText(value: amount))
                Text(frames ? (amount == 1 ? "frame" : "frames") : "s").font(.system(size: small ? 12 : 15, weight: .medium)).opacity(0.7)
            }
            if !back { arrow }
        }
        .foregroundStyle(.white)
        // No plate behind it: it's there for a second, over the film.
        .shadow(color: .black.opacity(0.6), radius: 1.5).shadow(color: .black.opacity(0.5), radius: 5).shadow(color: .black.opacity(0.5), radius: 16)
        .accessibilityElement(children: .combine)
    }

    private var arrow: some View {
        let way: CGFloat = back ? -1 : 1
        return ZStack {
            Image(systemName: back ? "chevron.left" : "chevron.right").font(.system(size: small ? 14 : 18, weight: .semibold))
                .id(id)
                .transition(.asymmetric(insertion: .offset(x: -9 * way).combined(with: .opacity), removal: .offset(x: 16 * way).combined(with: .opacity)))
        }
        .frame(width: 14)
    }
}

/// The sleep timer went off, or after several episodes in a row: is anyone still watching? The picture sinks slowly into the
/// dark behind a card, instead of stopping hard. Return or space goes on; a click beside the card, or Esc, only lets it go.
private struct RestScreen: View {
    let rest: PlayerModel.Rest
    private var player: PlayerModel { .shared }
    @State private var shown = false

    var body: some View {
        ZStack {
            // The picture only gets darker: you still see where you stopped.
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { if rest == .slept { player.dismissRest() } }
            card
                .scaleEffect(shown ? 1 : 0.94)
                .opacity(shown ? 1 : 0)
                .blur(radius: shown ? 0 : 6)
        }
        .onAppear { withAnimation(.smooth(duration: 0.7).delay(0.25)) { shown = true } }
    }

    private var card: some View {
        VStack(spacing: 0) {
            Image(systemName: rest == .slept ? "moon.zzz.fill" : "play.square.stack")
                .font(.system(size: 34, weight: .regular)).foregroundStyle(.white.opacity(0.9))
                .symbolEffect(.breathe, options: .repeat(.continuous), isActive: rest == .slept)
                .frame(height: 44)
                .padding(.bottom, 14)
            Text(rest == .slept ? "Sleep Timer" : "Still Watching?").font(.system(size: 22, weight: .bold))
            Text(subtitle).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).frame(maxWidth: 300).padding(.top, 6)
            if rest == .stillWatching, let next = player.nextEpisode {
                HStack(spacing: 12) {
                    Artwork(path: next.stillImage, pixels: 320, shape: .rounded(6), symbol: "play.rectangle", aspect: 16 / 9).frame(width: 96)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(next.episodeLabel ?? L("Next")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                        Text(next.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                    }
                    .frame(maxWidth: 200, alignment: .leading)
                }
                .padding(.top, 16)
            }
            HStack(spacing: 10) {
                Button { Haptics.tap(); player.close() } label: { Text("Close").frame(minWidth: 86) }.buttonStyle(RestButton())
                Button { Haptics.tap(); player.wakeUp() } label: { Text("Keep Watching").frame(minWidth: 86) }.buttonStyle(RestButton(main: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 24)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 36).padding(.top, 32).padding(.bottom, 30)
        .frame(minWidth: 340)
        .background {
            let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            shape.fill(.ultraThinMaterial).overlay { shape.fill(.black.opacity(0.28)) }.overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.7) }
                .environment(\.colorScheme, .dark)
                .shadow(color: .black.opacity(0.35), radius: 40, y: 16)
        }
        // Only the card goes: still paused, with everything as it was.
        .overlay(alignment: .topTrailing) {
            Button { Haptics.tap(); player.dismissRest() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.75)).frame(width: 28, height: 28)
                    .background(.white.opacity(0.1), in: .circle).padding(8).contentShape(Circle())
            }
            .buttonStyle(PressDim()).padding(6)
            .keyboardShortcut(.cancelAction)
            .help("Stay here, paused").accessibilityLabel("Stay here, paused")
        }
    }

    private var subtitle: String {
        switch rest {
        case .slept:
            let at = player.duration > 0 ? L("\(player.time.clock) of \(player.duration.clock)") : nil
            return L("Paused, as you asked.") + (at.map { "\n" + L("You’re at \($0).") } ?? "")
        case .stillWatching:
            return L("A few episodes have played in a row. The next one starts when you say so.")
        }
    }
}

/// On the card that asks whether to go on: two of the same size, the likelier one white.
private struct RestButton: ButtonStyle {
    var main = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(main ? .black : .white)
            .padding(.horizontal, 18).frame(height: 40)
            .background(.white.opacity(main ? 1 : 0.14), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.7 : 1).scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ProblemCard: View {
    let text: String
    private var player: PlayerModel { .shared }
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(.white.opacity(0.8))
            Text("This Can’t Play Right Now").font(.system(size: 17, weight: .bold))
            Text(player.waitsForServer ? LibraryStore.shared.outage.playerText ?? text : text).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
                .contentTransition(.opacity).animation(.smooth(duration: 0.25), value: LibraryStore.shared.outage)
            HStack(spacing: 10) {
                Button("Close") { player.close() }.buttonStyle(QuietButton())
                Button("Try Again") { player.resume() }.buttonStyle(HeroButton()).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
    }
}

private struct PictureInPicturePlaceholder: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "pip").font(.system(size: 40, weight: .light))
            Text("Playing in Picture in Picture").font(.system(size: 15, weight: .medium))
            Button("Bring Back") { PictureInPicture.shared.toggle() }.buttonStyle(QuietButton())
        }
        .foregroundStyle(.white.opacity(0.7))
    }
}

// MARK: - Subtitles

/// Subtitles in the look their file gives them, each at its place on the picture.
struct StyledLayer: View {
    static let key = "subtitleStyles"
    let cues: [Cue]
    /// Where lines without a place of their own go, and where the picture is that signs belong to.
    let video: CGRect, picture: CGRect
    let rise: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var places = Places()

    /// Lines at the same edge stand on each other, and stay where they are when one of them goes.
    private final class Places {
        var taken: [Int: (group: Int, from: CGFloat, to: CGFloat)] = [:]
        func shift(_ id: Int, group: Int, height: CGFloat) -> CGFloat {
            if let mine = taken[id] { return mine.from }
            var at: CGFloat = 0
            for other in taken.values.filter({ $0.group == group }).sorted(by: { $0.from < $1.from }) where at < other.to && at + height > other.from { at = other.to }
            taken[id] = (group, at, at + height)
            return at
        }
        func keep(_ ids: Set<Int>) { taken = taken.filter { ids.contains($0.key) } }
    }

    @MainActor private static var last: (signs: CGSize, words: CGSize) = (.zero, .zero)
    @MainActor private static var warm: [StyledLine] = []
    private static let queue = DispatchQueue(label: "viebview.styled", qos: .userInitiated)
    /// Drawn a moment before they're due, so the player never waits for one. Those that are over are let go.
    @MainActor static func prepare(_ next: [StyledLine], showing: [StyledLine]) {
        guard !next.isEmpty || !warm.isEmpty || !showing.isEmpty else { return }
        let needed = next + showing, ids = Set(needed.map { ObjectIdentifier($0) })
        let new = next.filter { line in !warm.contains { $0 === line } }
        for line in warm where !ids.contains(ObjectIdentifier(line)) { line.forget() }
        warm = needed
        let (signs, words) = last, larger = PlayerModel.shared.subtitleSize
        guard signs.width > 1, !new.isEmpty else { return }
        queue.async { for line in new { _ = line.picture(line.place == nil ? words : signs, larger: larger) } }
    }

    private func pixels(_ rect: CGRect) -> CGSize { CGSize(width: rect.width * scale, height: rect.height * scale) }

    var body: some View {
        let moves = cues.contains { $0.styled?.lives == true }
        let _ = Self.last = (pixels(picture), pixels(video))
        Group {
            if moves { TimelineView(.animation) { _ in all(PlayerModel.shared.engine.currentTime - PlayerModel.shared.subtitleDelay) } } else { all(nil) }
        }
        .onChange(of: cues.map(\.id)) { _, ids in places.keep(Set(ids)) }
    }

    private func all(_ now: Double?) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(cues.sorted { ($0.styled!.layer, $0.styled!.order) < ($1.styled!.layer, $1.styled!.order) }) { cue in
                if let line = cue.styled, let made = line.picture(pixels(line.place == nil ? video : picture), larger: PlayerModel.shared.subtitleSize) {
                    let on = line.place == nil ? video : picture, t = (now ?? cue.start) - cue.start, length = cue.end - cue.start
                    let step = line.moved(at: t, of: length), level = (line.align - 1) / 3
                    let shift = line.place == nil && level != 1 ? places.shift(cue.id, group: line.layer * 3 + level, height: made.block.height / scale) : 0
                    Image(decorative: made.image, scale: scale)
                        .position(x: on.minX + made.frame.midX / scale + step.x * on.width / line.script.width,
                                  y: on.minY + made.frame.midY / scale + step.y * on.height / line.script.height + (level == 0 ? -shift - (line.place == nil ? rise : 0) : level == 2 ? shift : 0))
                        .opacity(now == nil ? 1 : line.opacity(at: t, of: length))
                }
            }
        }
    }
}

/// Text and pictures, on the picture, above the controls while they show.
private struct SubtitleLayer: View {
    let video: CGRect
    /// The whole picture when it fills the screen, also what's cut off of it.
    let picture: CGRect
    let height: CGFloat
    let lifted: CGFloat
    private var player: PlayerModel { .shared }
    @AppStorage(StyledLayer.key) private var usesStyles = true

    var body: some View {
        let cues = player.cues
        let size = max(16, video.height * 0.047) * player.subtitleSize
        // On the picture, a little above its edge; above the controls while they show.
        let baseline = min(video.maxY - video.height * 0.065, lifted > 0 ? height - lifted : .infinity)
        let rise = max(0, video.maxY - video.height * 0.065 - baseline)
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(cues.filter { $0.image != nil }) { cue in
                if let image = cue.image?.image, let frame = cue.frame {
                    // Pictures in the lower half move up with the text.
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                        .frame(width: frame.width * video.width, height: frame.height * video.height)
                        .position(x: video.minX + frame.midX * video.width, y: video.minY + frame.midY * video.height - (frame.midY > 0.5 ? rise : 0))
                }
            }
            let styled = usesStyles ? cues.filter { $0.styled != nil } : []
            if !styled.isEmpty { StyledLayer(cues: styled, video: video, picture: PlayerChrome.shared.fills ? picture : video, rise: rise) }
            let texts = cues.filter { $0.image == nil && $0.plain?.isEmpty == false && (!usesStyles || $0.styled == nil) }
            let bottom = texts.filter { !$0.top }, top = texts.filter(\.top)
            if !bottom.isEmpty {
                lines(bottom, size)
                    .frame(width: video.width * 0.88)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, max(0, height - baseline))
            }
            if !top.isEmpty {
                lines(top, size).frame(width: video.width * 0.88)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, video.minY + video.height * 0.06)
            }
        }
        .animation(.smooth(duration: 0.35), value: lifted)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func lines(_ cues: [Cue], _ size: CGFloat) -> some View {
        VStack(spacing: size * 0.12) {
            ForEach(cues) { cue in
                Text(cue.text ?? AttributedString(cue.plain ?? ""))
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineSpacing(size * 0.08)
                    // An outline and a soft shadow: readable on white snow and in the dark.
                    .shadow(color: .black.opacity(0.95), radius: 0.6)
                    .shadow(color: .black.opacity(0.85), radius: 2.2)
                    .shadow(color: .black.opacity(0.45), radius: size * 0.3, y: 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Controls

#if os(iOS)
/// Only looks on: says whether a finger is down, and never takes a touch from anyone.
private struct TouchWatch: UIGestureRecognizerRepresentable {
    final class Watcher: UIGestureRecognizer {
        private var down = 0 { didSet { PlayerChrome.shared.touching = down > 0 } }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { down += touches.count }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches.count) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches.count) }
        override func reset() { super.reset(); if down != 0 { down = 0 } }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
        private func lifted(_ n: Int) { down = max(0, down - n); if down == 0 { state = .failed } }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ one: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> Watcher {
        let one = Watcher()
        one.cancelsTouchesInView = false; one.delaysTouchesBegan = false; one.delaysTouchesEnded = false
        one.delegate = context.coordinator
        return one
    }
}
#endif

/// The pointer on it keeps the controls from going.
private struct HoldsControls: ViewModifier {
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content.onHover { PlayerChrome.shared.points($0, at: id) }.onDisappear { PlayerChrome.shared.points(false, at: id) }
    }
}

private struct Controls: View {
    let size: CGSize
    var insets = EdgeInsets()
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }

    #if os(iOS)
    private func middleButton(_ symbol: String, size: CGFloat, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            Image(systemName: symbol).font(.system(size: size)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 10, y: 2)
                .frame(width: 64, height: 64).contentShape(Circle())
        }
        .buttonStyle(PressDim())
        .disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
    #endif

    var body: some View {
        let covered = chrome.isCovered(size)
        VStack(spacing: 0) {
            TopBar()
                .opacity(covered || Platform.isPhone && (chrome.scrub?.band ?? 0) > 0 ? 0 : 1)
                .animation(.easeOut(duration: 0.2), value: (chrome.scrub?.band ?? 0) > 0)
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                if let drawer = chrome.drawer {
                    PlayerDrawer(kind: drawer).transition(.nudge(y: 12))
                }
                BottomBar(width: size.width - insets.leading - insets.trailing)
            }
            .onHover { chrome.hovering = $0 }
            .animation(.smooth(duration: 0.28), value: chrome.drawer)
            .opacity(covered ? 0 : 1)
        }
        .allowsHitTesting(!covered).accessibilityHidden(covered)
        .animation(.easeOut(duration: 0.2), value: covered)
        .overlay(alignment: .trailing) {
            #if os(iOS)
            if chrome.settingsBeside(size) {
                PlaybackPanel(wide: true).padding(6).transition(.nudge(x: 12))
            }
            #endif
            if chrome.insights {
                // On a phone it has the whole height, over the bar and the buttons: between them there was hardly room to read.
                InsightsPanel().padding(.top, Platform.isPhone ? 6 : 64).padding(.bottom, Platform.isPhone ? 6 : 96 + (chrome.drawer == nil ? 0 : PlayerDrawer.height + 10)).padding(.trailing, Platform.isPhone ? 6 : 20)
                    .onHover { chrome.hovering = $0 }
                    .transition(.nudge(x: 12))
            }
        }
        .animation(.smooth(duration: 0.28), value: chrome.insights)
        .animation(.smooth(duration: 0.28), value: chrome.settingsBeside(size))
        .animation(.smooth(duration: 0.28), value: chrome.drawer)
        #if os(iOS)
        // A tap on the picture brings the controls; only then is there a button in the middle to pause with.
        .overlay {
            // An iPad has room for them over the open drawer and beside the panel at the right.
            let roomy = !Platform.isPhone, hidden = chrome.scrub != nil || covered || !roomy && chrome.insights
            if chrome.drawer == nil || roomy, !player.isStarting {
                // The episodes either side of pause; jumping a few seconds is a double tap at the side. An iPad has buttons for it too.
                HStack(spacing: roomy ? 26 : 34) {
                    if roomy { middleButton("gobackward.\(Int(PlaybackPrefs.skipBack))", size: 30, label: L("Back \(Int(PlaybackPrefs.skipBack)) seconds"), enabled: true) { player.skip(-PlaybackPrefs.skipBack); chrome.poke() } }
                    if player.item?.kind == .episode || player.shuffle != nil {
                        middleButton("backward.end.fill", size: 26, label: player.time > 10 ? L("Back to the Start") : L("Previous"), enabled: player.previousEpisode != nil || player.time > 10) { player.playPrevious() }
                    }
                    Button { Haptics.tap(); player.togglePlay(); chrome.poke() } label: {
                        PlayPauseSign(playing: player.isPlaying, size: 46).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 10, y: 2)
                            .frame(width: 96, height: 96).contentShape(Circle())
                    }
                    .buttonStyle(PressDim())
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    if player.item?.kind == .episode || player.shuffle != nil {
                        middleButton("forward.end.fill", size: 26, label: L("Next"), enabled: player.nextEpisode != nil) { player.playNext() }
                    }
                    if roomy { middleButton("goforward.\(Int(PlaybackPrefs.skipAhead))", size: 30, label: L("Ahead \(Int(PlaybackPrefs.skipAhead)) seconds"), enabled: true) { player.skip(PlaybackPrefs.skipAhead); chrome.poke() } }
                }
                // Beside the playback details, not on them.
                .offset(x: Platform.isPhone && player.showsStats && size.width > size.height ? (insets.leading - insets.trailing + 20 + StatsPanel.width) / 2 : 0)
                .offset(x: roomy && chrome.insights ? -160 : 0)
                .animation(.smooth(duration: 0.3), value: player.showsStats)
                // Out of the way of the preview while looking for a spot.
                .opacity(hidden ? 0 : 1).allowsHitTesting(!hidden)
                .animation(.easeOut(duration: 0.2), value: hidden)
            }
        }
        #endif
        .padding(insets)
        .background {
            // Light shade where the controls are, so white reads on bright pictures.
            VStack(spacing: 0) {
                #if os(macOS)
                // On the Mac the top one is a layer of the player's own (`TopShade`), so it fades exactly with the strip beside the camera.
                #else
                LinearGradient(gradient: .eased(.black, [(0, 0.6), (1, 0)]), startPoint: .top, endPoint: .bottom).frame(height: 170)
                #endif
                Spacer()
                LinearGradient(gradient: .eased(.black, [(0, 0), (1, 0.62)]), startPoint: .top, endPoint: .bottom).frame(height: 250)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Escape on an iPad's or iPhone's keyboard. The Mac's keys come through `PlayerKeys`.
private struct EscCloses: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        #if os(iOS)
        if on { content.keyboardShortcut(.cancelAction) } else { content }
        #else
        content
        #endif
    }
}

private struct IsName: LayoutValueKey { static let defaultValue = false }

/// A row of buttons, the first at the left and the others at the right, and what it is on a line of its own under them.
private struct NarrowBar: Layout {
    private static let gap: CGFloat = 10
    private func parts(_ all: Subviews) -> (buttons: [LayoutSubview], name: LayoutSubview?) { (all.filter { !$0[IsName.self] }, all.first { $0[IsName.self] }) }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (buttons, name) = parts(subviews), width = proposal.width ?? 350
        let tall = buttons.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: width, height: tall + 8 + (name?.sizeThatFits(.init(width: width, height: nil)).height ?? 0))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (buttons, name) = parts(subviews)
        let tall = buttons.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0, y = bounds.minY + tall / 2
        var x = bounds.maxX
        for button in buttons.dropFirst().reversed() {
            button.place(at: CGPoint(x: x, y: y), anchor: .trailing, proposal: .unspecified)
            x -= button.sizeThatFits(.unspecified).width + Self.gap
        }
        buttons.first?.place(at: CGPoint(x: bounds.minX, y: y), anchor: .leading, proposal: .unspecified)
        name?.place(at: CGPoint(x: bounds.minX + 4, y: bounds.minY + tall + 8), anchor: .topLeading, proposal: .init(width: bounds.width - 8, height: nil))
    }
}

private struct TopBar: View {
    /// While the next episode is announced: only the ways out, not what's about the picture.
    var brief = false
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }
    @State private var fullScreen = false
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var tall
    /// A phone held upright has no room for all of them, and a row too wide pushed everything off the screen.
    private var isNarrow: Bool { Platform.isPhone && tall == .regular }
    #else
    private let isNarrow = false
    #endif

    /// Off to a page, with the picture going on in the mini player meanwhile.
    private func leave(_ go: () -> Void) {
        withAnimation(.smooth(duration: 0.4)) { player.isMini = true }
        go()
    }

    var body: some View {
        let item = player.item
        // Upright on a phone all of them in one row leave nothing for the name: it goes under them.
        let row = isNarrow ? AnyLayout(NarrowBar()) : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        row {
            Button { withAnimation(.smooth(duration: 0.4)) { player.isMini = true } } label: { Image(systemName: "chevron.down").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36) }
                .buttonStyle(QuietButton(round: true)).modifier(HoldsControls())
                .help(L("Mini Player: keeps playing in a corner while you look around"), key: "miniPlayer")
                .accessibilityLabel("Mini Player")
            if !brief || !isNarrow { VStack(alignment: .leading, spacing: 1) {
                // The name leads to its page, with the film going on in the mini player meanwhile.
                Button {
                    guard let item else { return }
                    withAnimation(.smooth(duration: 0.4)) { player.isMini = true }
                    if item.kind == .episode { Navigator.shared.openShow(of: item) } else { Navigator.shared.open(item) }
                } label: {
                    Text(item.map { $0.kind == .episode ? $0.showName : $0.title } ?? "").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                .buttonStyle(TitleLink())
                .help(item?.kind == .episode ? "Go to the show" : "Go to its page")
                if let item, item.kind == .episode {
                    // Each part leads to its own page: the season, or this episode's.
                    HStack(spacing: 0) {
                        if let season = item.parentIndex {
                            Button { leave { Navigator.shared.openSeason(of: item) } } label: { Text(season == 0 ? "Specials" : "S\(season)") }
                                .buttonStyle(TitleLink()).help("Go to the season")
                            Text(" · ")
                        }
                        Button { leave { Navigator.shared.open(item) } } label: {
                            Text([item.index.map { "E\($0)" }, item.title].compactMap { $0 }.joined(separator: " · "))
                        }
                        .buttonStyle(TitleLink()).help("Go to the episode")
                    }
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                } else if let item, let parent = ExtraVideos.parent(of: item) {
                    Text(item.title.contains(ExtraVideos.Kind(item).title) ? parent.title : ExtraVideos.Kind(item).title + " · " + parent.title).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                } else if let chapter = player.currentChapter, player.chapters.count > 1, !chapter.title.isEmpty {
                    Text(chapter.title).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).contentTransition(.opacity)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 6)
            .layoutValue(key: IsName.self, value: true)
            }
            if !isNarrow { Spacer(minLength: 10) }
            #if os(macOS)
            // Arrows for the picture that grows into the bars; the shape for the window that takes the picture's.
            if !brief {
            Button { chrome.fill(!chrome.fills) } label: {
                Image(systemName: chrome.fills ? "arrow.down.right.and.arrow.up.left.rectangle.fill" : "arrow.up.left.and.arrow.down.right.rectangle")
                    .contentTransition(.symbolEffect(.replace)).frame(width: 34, height: 34)
            }
            .buttonStyle(QuietButton(round: true)).modifier(HoldsControls())
            .help(chrome.fills ? L("Show the Whole Picture") : fullScreen ? L("Fill the Screen: crops the picture, no bars") : L("Fill the Window: crops the picture, no bars"), key: "fillScreen").accessibilityLabel(fullScreen ? "Fill the Screen" : "Fill the Window")
            if !fullScreen {
                Button { fitWindow(to: player.videoAspect) } label: { Image(systemName: "aspectratio").frame(width: 34, height: 34) }
                    .buttonStyle(QuietButton(round: true)).modifier(HoldsControls()).help("Fit the Window to the Picture: about the same size, without black bars").accessibilityLabel("Fit Window to Picture")
            }
            }
            #endif
            if !brief { Button { withAnimation(.smooth(duration: 0.3)) { chrome.insights.toggle() } } label: { FillingIcon(symbol: "sparkles.rectangle.stack", filled: chrome.insights).frame(width: 34, height: 34) }
                .buttonStyle(QuietButton(round: true)).modifier(HoldsControls()).help(L("Insights: the episode, its people and the chapter"), key: "insights").accessibilityLabel("Insights") }
            if PictureInPicture.isPossible {
                Button { PictureInPicture.shared.toggle() } label: { Image(systemName: "pip.enter").frame(width: 34, height: 34) }
                    .buttonStyle(QuietButton(round: true)).modifier(HoldsControls()).help("Picture in Picture (⇧⌘P)").accessibilityLabel("Picture in Picture")
            }
            if !brief { Button { withAnimation(.smooth(duration: 0.25)) { player.showsStats.toggle() } } label: { Image(systemName: "info").frame(width: 34, height: 34) }
                .buttonStyle(QuietButton(round: true)).modifier(HoldsControls()).help(L("Playback Details"), key: "details").accessibilityLabel("Playback Details") }
            #if os(iOS)
            if Platform.isPhone { CastButton() }
            #endif
            // Closing is the last one, at the far right.
            Button { player.close() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 34, height: 34) }
                .buttonStyle(QuietButton(round: true)).modifier(HoldsControls()).help(brief ? "Stop and Close (Esc)" : "Stop and Close (⌘W)").accessibilityLabel("Stop and Close")
                .modifier(EscCloses(on: brief))
        }
        #if os(macOS)
        .padding(.leading, fullScreen ? 20 : 92)
        #else
        // In a window of its own on an iPad the three window buttons are in that corner.
        // Where the row has no width to spare, it goes under them.
        .containerCornerOffset(isNarrow ? .top : .leading, sizeToFit: !isNarrow)
        .padding(.leading, 20)
        #endif
        .padding(.trailing, 20)
        .padding(.top, fullScreen ? 16 : 10)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
            // At once: the window takes its new size in the same moment, and everything around the picture glided there after it.
            fullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in withAnimation(.smooth(duration: 0.3)) { fullScreen = false } }
        .onAppear { fullScreen = NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false }
        #endif
    }
}

#if os(macOS)
/// Takes a window to another size in small steps, each laid out and drawn like one of a hand dragging its edge. Neither
/// setFrame(animate:), which holds the picture and the light in the bars still until it's done, nor the animator, which
/// lets the picture's layer animate on its own while the window is already elsewhere.
@MainActor private final class WindowGlide {
    static let shared = WindowGlide()
    private var timer: Timer?
    func move(_ window: NSWindow, to target: NSRect, duration: Double) {
        timer?.invalidate()
        let from = window.frame, start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self, weak window] timer in
            MainActor.assumeIsolated {
                guard let window, !window.styleMask.contains(.fullScreen), !window.inLiveResize else { timer.invalidate(); self?.timer = nil; return }
                let t = duration > 0 ? min(1, (CACurrentMediaTime() - start) / duration) : 1
                let p = t * t * (3 - 2 * t)
                func at(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
                window.setFrame(t >= 1 ? target : NSRect(x: at(from.minX, target.minX), y: at(from.minY, target.minY), width: at(from.width, target.width), height: at(from.height, target.height)).integral, display: true)
                if t >= 1 { timer.invalidate(); self?.timer = nil }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

/// The window takes the picture's shape, keeping about the area it had and its middle, and staying on its screen.
@MainActor func fitWindow(to aspect: CGFloat, in given: NSWindow? = nil, duration: Double = 0.35) {
    guard aspect > 0, let window = given ?? NSApp.keyWindow ?? NSApp.mainWindow, !window.styleMask.contains(.fullScreen) else { return }
    let frame = window.frame
    let content = window.contentRect(forFrameRect: frame)
    let extra = frame.height - content.height
    guard abs(content.width / aspect - content.height) > 2 else { PlayerChrome.shared.hint(L("Already Fits")); return }
    var width = (content.width * content.height * aspect).squareRoot(), height = width / aspect
    let least = window.contentMinSize
    let grow = max(1, least.width / width, least.height / height)
    width *= grow; height *= grow
    if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
        let shrink = min(1, screen.width / width, (screen.height - extra) / height)
        width *= shrink; height *= shrink
        var target = NSRect(x: frame.midX - width / 2, y: frame.midY - (height + extra) / 2, width: width, height: height + extra)
        target.origin.x = min(max(target.minX, screen.minX), screen.maxX - target.width)
        target.origin.y = min(max(target.minY, screen.minY), screen.maxY - target.height)
        WindowGlide.shared.move(window, to: target.integral, duration: duration)
    } else {
        window.setContentSize(NSSize(width: width, height: height))
    }
}
#endif

private struct StatsPanel: View {
    private var player: PlayerModel { .shared }
    var body: some View {
        let s = player.stats
        VStack(alignment: .leading, spacing: Platform.isPhone ? 1 : 3) {
            if let part = player.part {
                let name = part.file.map { ($0 as NSString).lastPathComponent } ?? ""
                // Clear of the button in the corner; so is the line under it.
                row(L("File"), [name, part.container?.uppercased(), part.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).padding(.trailing, Self.close + 4)
            }
            row(L("Source"), s.source).padding(.trailing, Self.close + 4)
            if player.copy == nil, let item = player.item, LibraryStore.shared.usedServers.count > 1 { row(L("Server"), LibraryStore.shared.server(item.server)?.name ?? "") }
            row(L("Video"), s.video)
            row(L("Audio"), s.audio)
            row(L("Frames"), s.frames == 0 ? "" : L("\(s.dropped) dropped of \(s.frames)") + (s.dropped > 0 ? String(format: " (%.2f%%)", Double(s.dropped) / Double(s.frames) * 100) : ""))
            if player.speed != 1 { row(L("Speed"), String(format: "%.2g×", player.speed)) }
            if player.copy == nil { row(L("Connection"), s.throughput.map { Rung.rate(Int($0 / 1000)) } ?? L("measuring…")) }
            if player.copy == nil { row(L("Buffer"), L("\(Int(s.aheadSeconds.rounded())) s (\(Int(s.memorySeconds.rounded())) s decoded)")) }
            row(L("Stalls"), L("\(s.stalls) · switches \(s.switches)"))
            if let subtitle = player.subtitle { row(L("Subtitles"), subtitle.menuTitle + (player.burned != nil ? " · " + L("drawn in") : "")) }
            if player.samples.count > 1 {
                PerformanceGraph(samples: player.samples, isLocal: player.copy != nil).padding(.top, Platform.isPhone ? 5 : 10)
            }
        }
        .frame(width: Self.width - (Platform.isPhone ? 20 : 28), alignment: .leading)
        .font(.system(size: Platform.isPhone ? 9.5 : 11.5, design: .monospaced))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, Platform.isPhone ? 10 : 14).padding(.vertical, Platform.isPhone ? 9 : 14)
        .glassEffect(.regular, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button { withAnimation(.smooth(duration: 0.25)) { player.showsStats = false } } label: {
                Image(systemName: "xmark").font(.system(size: Platform.isPhone ? 10 : 9, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                    .frame(width: Self.close, height: Self.close).background(.white.opacity(0.14), in: .circle)
                    // Easier to hit than it's big.
                    .padding(Platform.isPhone ? 9 : 7).contentShape(Rectangle())
            }
            .buttonStyle(FeltButton()).help("Close").accessibilityLabel("Close")
        }
    }
    private static var close: CGFloat { Platform.isPhone ? 24 : 20 }
    /// All of it, with its edges.
    static var width: CGFloat { Platform.isPhone ? 320 : 468 }
    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).foregroundStyle(.white.opacity(0.55)).frame(width: PerformanceGraph.labels, alignment: .trailing)
            Text(value.isEmpty ? "·" : value).lineLimit(1).truncationMode(.middle)
        }
    }
}

private struct BottomBar: View {
    let width: CGFloat
    /// How much taller it is upright on a phone.
    static let second: CGFloat = 36
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }

    var body: some View {
        // One line: play and the jumps, where you are, then what you choose. The rest waits behind the settings button.
        let tight = width < 620
        // For fingers pause and the episodes are in the middle of the picture, jumps are a double tap, and on a phone AirPlay is at the top:
        // the bar is all position.
        let phone = Platform.isTouch
        // Upright there'd be no bar left between the times and the buttons: these go under it.
        let two = Platform.isPhone && width < 500
        VStack(spacing: 0) {
        HStack(spacing: tight ? 2 : phone && !Platform.isPhone ? 10 : 4) {
            if !phone {
            // Back a bit, the episode before, play, the episode after, ahead a bit: each pair either side of play.
            let episodes = player.item?.kind == .episode || player.nextEpisode != nil || player.shuffle != nil
            let episode = player.item?.kind == .episode
            if !tight {
                Button { player.skip(-PlaybackPrefs.skipBack) } label: { Image(systemName: "gobackward.\(Int(PlaybackPrefs.skipBack))").font(.system(size: 15)).frame(width: 34, height: 40) }
                    .buttonStyle(BarButton()).help(L("Back \(Int(PlaybackPrefs.skipBack)) seconds"), key: "back")
            }
            // For episodes both are always there, so they don't move about; the one with nothing behind it is dimmed.
            if episodes {
                Button { player.playPrevious() } label: { Image(systemName: "backward.end.fill").font(.system(size: 13)).frame(width: 32, height: 40) }
                    .buttonStyle(BarButton()).help(player.time > 10 ? L("Back to the Start") : player.previousEpisode == nil ? L("Nothing before this") : episode ? L("Previous Episode") : L("Previous Film"), key: player.time > 10 || player.previousEpisode != nil ? "previousEpisode" : nil)
                    .disabled(player.previousEpisode == nil && player.time <= 10).opacity(player.previousEpisode == nil && player.time <= 10 ? 0.35 : 1)
            }
            // The button itself shows it: no sign in the middle as well.
            Button { player.togglePlay() } label: {
                PlayPauseSign(playing: player.isPlaying, size: 19).frame(width: 40, height: 40)
            }
            .buttonStyle(BarButton(shrinks: false)).help(player.isPlaying ? L("Pause") : L("Play"), key: "playPause")
            if episodes {
                Button { player.playNext() } label: { Image(systemName: "forward.end.fill").font(.system(size: 13)).frame(width: 32, height: 40) }
                    .buttonStyle(BarButton()).help(player.nextEpisode == nil ? (episode ? L("This is the last episode") : L("This is the last film")) : player.shuffle != nil ? L("Next, Shuffled") : episode ? L("Next Episode") : L("Next Film"), key: player.nextEpisode == nil ? nil : "nextEpisode")
                    .disabled(player.nextEpisode == nil).opacity(player.nextEpisode == nil ? 0.35 : 1)
            }
            if !tight {
                Button { player.skip(PlaybackPrefs.skipAhead) } label: { Image(systemName: "goforward.\(Int(PlaybackPrefs.skipAhead))").font(.system(size: 15)).frame(width: 34, height: 40) }
                    .buttonStyle(BarButton()).help(L("Ahead \(Int(PlaybackPrefs.skipAhead)) seconds"), key: "ahead")
            }
            }
            Text(player.time.clock).frame(minWidth: 44, alignment: .trailing).padding(.leading, 4)
                .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
            Scrubber().padding(.horizontal, 6)
            Button { withAnimation(.smooth(duration: 0.35)) { chrome.showsRemaining.toggle() } } label: {
                // The digits roll over into the other time; only then, not with every second.
                Text(chrome.showsRemaining ? "-" + player.remaining.clock : player.duration.clock).contentTransition(.numericText(countsDown: !chrome.showsRemaining))
                    .frame(minWidth: 50, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(FeltButton())
            .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
            .help("Ends at \(player.endsAt)")
            if !two { choices }
            #if os(macOS)
            VolumeButton()
            Button { NSApp.keyWindow?.toggleFullScreen(nil) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold)).frame(width: 32, height: 40) }
                .buttonStyle(BarButton()).help(L("Full Screen"), key: "fullScreen")
            #else
            // The phone's buttons (or a swipe at the right edge) do the volume. AirPlay instead, at the top on a phone.
            if !Platform.isPhone { CastButton(inBar: true) }
            #endif
        }
        .frame(height: two ? 40 : nil)
        if two { HStack(spacing: 26) { choices }.frame(height: 40).padding(.top, Self.second - 40) }
        }
        .foregroundStyle(.white)
        .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 4)
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 1180)
        .padding(.horizontal, two ? 14 : 20)
        .padding(.bottom, Platform.isPhone ? 6 : 18)
    }

    @ViewBuilder private var choices: some View {
        if player.chapters.count > 1 {
            DrawerButton(kind: .chapters, symbol: "rectangle.split.3x1", title: L("Chapters"))
        }
        if player.item?.kind == .episode, player.episodes.count > 1 {
            DrawerButton(kind: .episodes, symbol: "rectangle.stack", title: L("Episodes"))
        }
        // Audio and subtitles are in here too (C still turns subtitles on and off).
        SettingsButton()
    }
}

extension PlayerModel {
    /// What comes with the credits: the episode of a show may only show what's next.
    var sceneName: String { L("After-Credits Scene") }
    /// What the picture is right now, in a few words.
    var modeLabel: String {
        switch mode {
        case .direct: quality == .automatic ? L("Original") : quality.title
        case .converted(let rung) where rung.copies: quality == .automatic ? L("Original") : quality.title
        case .converted(let rung): (quality == .automatic && hasOriginal ? L("Auto") + " · " : "") + QualityMode.feel(rung.kbps) + " · " + (rung.height >= 2160 ? "4K" : "\(rung.height)p")
        }
    }
}

/// Only the symbol, white. Pointed at, it grows a little and is at its brightest, without a disc behind it; pressed, it dims.
private struct BarButton: ButtonStyle {
    /// Not where the symbol changes with the press: that shrinks by itself, and the two got in each other's way.
    var shrinks = true
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .contentShape(Rectangle())
            // Moves by itself: the symbol inside keeps its own pace when it changes with the press.
            .animation(.press(configuration.isPressed)) { [hovering] in
                $0.opacity(configuration.isPressed ? 0.7 : hovering || Platform.hasTouch ? 1 : 0.88).scaleEffect(configuration.isPressed && shrinks ? (hovering ? 1.03 : 0.92) : hovering ? 1.12 : 1)
            }
            .onHover { hovering = $0 }
    }
}

// MARK: - Scrubber

/// Where you are, what's loaded, chapters and where a jump came from. Pointing shows a picture of that moment; only letting go jumps.
private struct Scrubber: View {
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }
    @State private var hover: CGFloat?
    /// Where the bubble is, or last was: it leaves from there. Not looked at by the view itself, only kept for it.
    private final class Place {
        private(set) var at: CGFloat = 0, lift: CGFloat = 0
        func note(_ new: CGFloat?, lift: CGFloat) { if let new { at = new; self.lift = lift } }
    }
    @State private var place = Place()
    /// Only coming and going is animated; in between it stays right at the pointer.
    private func hovers(_ at: CGFloat?) {
        if at == nil || hover == nil { withAnimation(.smooth(duration: 0.2)) { hover = at } } else { hover = at }
    }
    @State private var width: CGFloat = 1
    @State private var bubble = CGSize(width: 232, height: 180)
    /// Where the bar is on the screen, from the top.
    @State private var top: CGFloat = 1000
    /// The preview is up at the edge and the finger has come that high too: it goes to this side of it. -1 left, 1 right, 0 over it.
    @State private var side = 0
    /// The drag Escape has ended, by where it began. The mouse is still down: what it does until it's let go counts for nothing.
    @State private var droppedDrag: CGPoint?

    /// Escape: back to where the film is. It was never moved, so there's nothing to undo, and it plays on through it.
    private func drop() {
        droppedDrag = chrome.scrubStart
        withAnimation(.smooth(duration: 0.28)) { chrome.scrub = nil; hover = nil }
    }

    /// The film's own place holds on to the finger this close, in points. Small, so a spot right beside it can still be chosen.
    static let near: CGFloat = Platform.isTouch ? 7 : 5
    /// How far the preview can rise with the finger before its top would leave the screen.
    private var highest: CGFloat { max(0, top - 26 - bubble.height - 12) }
    /// How far its middle may go either way: a little past the bar's ends.
    private var reach: ClosedRange<CGFloat> { bubble.width / 2 - 70...max(bubble.width / 2 - 70, width - bubble.width / 2 + 70) }
    /// Its middle, clear of the finger on that side.
    private func beside(_ finger: CGFloat, _ side: Int) -> CGFloat { finger + CGFloat(side) * (bubble.width / 2 + 44) }

    /// Which side it belongs on now. It stays on the one it's on as long as there's room.
    private func newSide(_ scrub: ScrubDrag) -> Int {
        let over = scrub.lift - highest
        guard over > (side == 0 ? 14 : 4) else { return 0 }
        let fits = { (one: Int) in reach.contains(beside(scrub.lastX, one)) }
        if side != 0, fits(side) { return side }
        let first = scrub.lastX < width / 2 ? 1 : -1
        return fits(first) ? first : fits(-first) ? -first : first
    }
    fileprivate static let sceneColor = Color(red: 0.36, green: 0.82, blue: 1)
    /// Shown below the time the first few drags, until slower scrubbing has been found.
    @AppStorage("scrubHints") private var hints = 0

    var body: some View {
        let duration = max(player.duration, 1)
        let scrub = chrome.scrub
        let band = scrub?.band ?? 0
        // Kept within the bar: a time not known yet, or past a length not known yet, made the shaded span endless.
        let ratio = player.time / duration
        let played = ratio.isFinite ? CGFloat(min(max(ratio, 0), 1)) : 0
        let home = scrub?.isHome == true
        let drag = home ? played : scrub?.at
        let active = hover != nil || drag != nil
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.18))
            ForEach(Array(player.loaded.enumerated()), id: \.offset) { _, range in
                Rectangle().fill(.white.opacity(0.22)).frame(width: max(0, CGFloat(range.upperBound - range.lowerBound) * width)).offset(x: CGFloat(range.lowerBound) * width)
            }
            ForEach(Array(player.markers.enumerated()), id: \.offset) { _, marker in
                Rectangle().fill(Color(red: 1, green: 0.8, blue: 0.35).opacity(0.35))
                    .frame(width: max(2, CGFloat((marker.end - marker.start) / duration) * width)).offset(x: CGFloat(marker.start / duration) * width)
            }
            // What still comes in or after the credits stands out from them.
            ForEach(Array(player.scenes.enumerated()), id: \.offset) { _, scene in
                Rectangle().fill(Self.sceneColor.opacity(0.75))
                    .frame(width: max(3, CGFloat((scene.upperBound - scene.lowerBound) / duration) * width)).offset(x: CGFloat(scene.lowerBound / duration) * width)
            }
            Rectangle().fill(.white).frame(width: max(0, min(1, played)) * width)
            if let drag {
                // Where you'd go: lighter, until you let go.
                let from = min(drag, played), to = max(drag, played)
                Rectangle().fill(.white.opacity(0.45)).frame(width: (to - from) * width).offset(x: from * width)
            }
            // Gaps between chapters.
            ForEach(Array(player.chapters.dropFirst().enumerated()), id: \.offset) { _, chapter in
                Rectangle().fill(.black.opacity(0.55)).frame(width: 2).offset(x: CGFloat(chapter.start / duration) * width - 1)
            }
        }
        // Always laid out at its full height and cut to size: growing by layout went in whole pixels, a few visible jerks.
        // And as wide as there's room for, whatever is in it: that's drawn for the width it had, and sideways' width, still in there after
        // turning a phone upright, kept the bar from getting any narrower and pushed everything off the screen.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 8, maxHeight: 8, alignment: .leading)
        .animation(.smooth(duration: 0.28)) { $0.clipShape(SlimBar(height: active ? 8 : 5)) }
        .overlay(alignment: .leading) {
            if let point = player.returnPoint, player.returnShown {
                Circle().strokeBorder(.white, lineWidth: 2).background(Circle().fill(.black.opacity(0.4))).frame(width: 11, height: 11)
                    .offset(x: CGFloat(point / duration) * width - 5.5)
                    .transition(.scale.combined(with: .opacity))
                    .help("Where you were")
            }
        }
        .overlay(alignment: .leading) {
            // Where the film is while you look elsewhere: it plays on, and coming back here you can let go without having moved.
            if scrub != nil {
                Capsule().fill(.white).frame(width: 3, height: home ? 8 : 16)
                    .overlay { Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.5) }
                    .opacity(home ? 0 : 1)
                    .offset(x: played * width - 1.5)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .overlay(alignment: .leading) {
            // Slower, the knob narrows to a line, to place exactly; held up by a thread to the time above it.
            let x = (drag ?? min(1, played)) * width
            ZStack {
                if let scrub, band > 0 {
                    // From inside the knob up to the bubble's foot, which sits 37 above the finger; with the bubble beside the finger, up to the finger.
                    let height = max(min(scrub.lift, highest) + 31, scrub.lift - 6)
                    Rectangle().fill(LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0.15)], startPoint: .bottom, endPoint: .top))
                        .frame(width: 1.5, height: height)
                        .overlay(alignment: .bottom) {
                            // A rung where each slower one began.
                            ForEach(Array(ScrubDrag.steps.enumerated()), id: \.offset) { i, step in
                                Capsule().fill(.white).frame(width: i + 1 == band ? 15 : 9, height: 2)
                                    .opacity(i < band ? i + 1 == band ? 0.95 : 0.5 : 0)
                                    .offset(y: -step + 6)
                            }
                        }
                        .offset(y: -height / 2 - 6)
                        .transition(.opacity)
                }
                RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(.white)
                    .frame(width: band > 0 ? 5 : 15, height: band > 0 ? 21 : 15)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .animation(.smooth(duration: 0.28)) { $0.opacity(active ? 1 : 0).scaleEffect(drag != nil && band == 0 ? 1.15 : active ? 1 : 0.4) }
            }
            .animation(.smooth(duration: 0.22), value: band)
            .frame(width: 15)
            .offset(x: x - 7.5)
        }
        .frame(height: 22)
        .contentShape(Rectangle())
        .overlay(alignment: .bottomLeading) {
            // Over the pointer, as far as the bar reaches; clear of the bar's own edge, which it would otherwise cut.
            // Lifted, it rises with the finger, so the finger never covers it; at the top of the screen it makes way to the side.
            let _ = place.note(drag ?? hover, lift: min(scrub?.lift ?? 0, highest))
            let within = { (x: CGFloat) in min(max(x, reach.lowerBound), reach.upperBound) }
            let x = within(place.at * width), finger = scrub?.lastX ?? x
            // The place belongs to what's around the bubble, which is always there: so the bubble comes and goes about its own middle,
            // wherever that is, and never on its way from somewhere else.
            ZStack {
                if let at = drag ?? hover {
                    PreviewBubble(seconds: home ? player.time : Double(at) * duration, band: band, home: home, hint: scrub != nil && band == 0 && hints < 4 && !(scrub?.usedBands ?? false))
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { bubble = $0 }
                        .modifier(MakesWay(left: side < 0 ? 1 : 0, right: side > 0 ? 1 : 0,
                                           toLeft: min(0, within(beside(finger, -1)) - x), toRight: max(0, within(beside(finger, 1)) - x)))
                        .animation(.smooth(duration: 0.32), value: side)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .bottom)
            // Under the pointer it's simply there; only a finger's pull to where the film is glides.
            .transaction { if scrub == nil { $0.animation = nil } } body: { $0.offset(x: x - width / 2) }
            .offset(y: -48 - place.lift)
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1); chrome.barWidth = width }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chrome.barFrame = $0 }
        .onChange(of: scrub) { _, now in
            let new = now.map(newSide) ?? 0
            if new != side { side = new }
            if let now { player.looksFor(Double(now.at) * duration, band: now.band) } else { player.fine.rest() }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): hovers(min(max(p.x / width, 0), 1))
            case .ended: hovers(nil)
            }
        }
        .onChange(of: chrome.pretendedHover) { _, at in hovers(at) }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                guard g.startLocation != droppedDrag else { return }
                let y = g.location.y - 11
                guard var now = chrome.scrub else {
                    droppedDrag = nil
                    chrome.scrubStart = g.startLocation
                    chrome.scrub = ScrubDrag(x: g.location.x, width: width)
                    DragCancel.shared.began(drop)
                    return
                }
                if now.move(x: g.location.x, y: y, width: width) { Haptics.tick() }
                let ratio = player.time / max(player.duration, 1)
                if ratio.isFinite, now.settle(at: CGFloat(ratio), width: width, near: Self.near) {
                    if now.isHome { Haptics.lift() } else { Haptics.tick() }
                    withAnimation(.snappy(duration: 0.18)) { chrome.scrub = now }
                } else { chrome.scrub = now }
            }
            .onEnded { _ in
                droppedDrag = nil
                DragCancel.shared.ended()
                guard let scrub = chrome.scrub else { return }
                // Found it: no more telling.
                hints = scrub.usedBands ? 99 : hints + 1
                // Let go where the film is: it was never moved.
                if scrub.isHome { withAnimation(.smooth(duration: 0.2)) { chrome.scrub = nil }; return }
                chrome.scrub = nil
                player.jump(to: Double(scrub.at) * duration, remember: true)
            })
        // Gone while held (closed, or on to the next episode): Escape is everyone's again.
        .onDisappear { if chrome.scrub != nil { chrome.scrub = nil; DragCancel.shared.ended() } }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(player.time.clock) of \(player.duration.clock)")
        .accessibilityAdjustableAction { direction in player.skip(direction == .increment ? 30 : -30) }
    }
}

/// Beside the finger, by so much of the way to either side. Only that is animated: the finger's own movement shows at once.
private struct MakesWay: ViewModifier, @preconcurrency Animatable {
    var left: CGFloat
    var right: CGFloat
    let toLeft: CGFloat
    let toRight: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> { get { .init(left, right) } set { left = newValue.first; right = newValue.second } }
    func body(content: Content) -> some View { content.offset(x: left * toLeft + right * toRight) }
}

/// Held at that height, from the top: laid out anew for every step of the way there, so everything around it goes along.
private struct Tall: ViewModifier, @preconcurrency Animatable {
    var height: CGFloat
    var animatableData: CGFloat { get { height } set { height = newValue } }
    func body(content: Content) -> some View { content.frame(height: height > 0 ? height : nil, alignment: .top) }
}

/// A bar with round ends, as high as it says, in the middle of the room it has. Any height, not just whole pixels.
private struct SlimBar: Shape {
    var height: CGFloat
    var animatableData: CGFloat { get { height } set { height = newValue } }
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height), cornerRadius: height / 2, style: .circular)
    }
}

/// A picture of that moment, its time and chapter.
private struct PreviewBubble: View {
    let seconds: Double
    var band = 0
    var home = false
    var hint = false
    /// As high as what's in it, gliding there: a line that comes or goes changed the height at once, and the picture jumped down with it.
    @State private var height: CGFloat = 0
    private var player: PlayerModel { .shared }
    var body: some View {
        // Slower, the film's own frame of that moment, as soon as it's nearer than the server's picture.
        let own = band > 0 ? player.fine.nearest(seconds) : nil
        let coarse = player.previews
        let exact = own.flatMap { abs($0.at - seconds) <= max(coarse?.off(at: seconds) ?? 1, 0.1) ? $0.image : nil }
        let image = exact ?? coarse?.image(at: seconds)
        let chapter = player.chapters.last { $0.start <= seconds }
        VStack(spacing: 6) {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(coarse?.aspect ?? player.videoAspect, contentMode: .fit)
                    // Smaller on a phone: the finer steps are higher up, and it should have room to rise with the finger.
                    .frame(width: Platform.isPhone ? 188 : 220).clipShape(.rect(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 6) {
                // Finer, the tenths count too.
                Text(band >= 2 ? seconds.clock + String(format: ".%d", Int(seconds * 10) % 10) : seconds.clock).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .contentTransition(.identity)
                if player.scenes.contains(where: { $0.contains(seconds) }) {
                    Text(player.sceneName).font(.system(size: 12, weight: .medium)).foregroundStyle(Scrubber.sceneColor).lineLimit(1)
                } else if let chapter, !chapter.title.isEmpty, player.chapters.count > 1 { Text(chapter.title).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
            .padding(.horizontal, image == nil ? 4 : 0)
            if band > 0 {
                HStack(spacing: 6) {
                    // How far down the ladder: one more lit for each slower band.
                    HStack(spacing: 3) {
                        ForEach(1..<ScrubDrag.rates.count, id: \.self) { i in
                            Capsule().fill(.white.opacity(i <= band ? 0.95 : 0.25)).frame(width: 3, height: 5 + CGFloat(i) * 2)
                        }
                    }
                    .frame(height: 11, alignment: .bottom)
                    Text(ScrubDrag.title(band)).font(.system(size: 11.5, weight: .semibold))
                    Text(band == 1 ? "×¼" : band == 2 ? "×1⁄16" : "×1⁄64").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).monospacedDigit()
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.white.opacity(0.12), in: .capsule)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
            if home {
                Label("Let go to stay here", systemImage: "arrow.uturn.backward").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    .transition(.opacity)
            } else if hint, band == 0 {
                Label("Drag up for finer control", systemImage: "chevron.up").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.24), value: band)
        .animation(.smooth(duration: 0.24), value: home)
        .animation(.smooth(duration: 0.24), value: hint)
        .padding(image == nil ? 8 : 6)
        .padding(.bottom, image == nil ? 0 : 2)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
            // The first time, and when the picture arrives, straight away.
            if height == 0 || abs(new - height) > 60 { height = new } else { withAnimation(.smooth(duration: 0.24)) { height = new } }
        }
        .modifier(Tall(height: height))
        .clipShape(.rect(cornerRadius: image == nil ? 14 : 16, style: .continuous))
        // Around the picture: its 10 plus the 6 between, so the two corners run alongside.
        .glassEffect(.regular, in: .rect(cornerRadius: image == nil ? 14 : 16, style: .continuous))
    }
}

// MARK: - Menus

/// Above the bar: the Mac counts the edge from the popover, iOS from the button.
#if os(macOS)
private let popoverEdge = Edge.top
#else
private let popoverEdge = Edge.bottom
#endif

/// Audio and subtitles side by side, in one popover.
private struct TrackButton: View {
    @Bindable private var chrome = PlayerChrome.shared
    private var player: PlayerModel { .shared }
    private var open: Binding<Bool> { chrome.isOpen(.tracks) }

    var body: some View {
        Button { open.wrappedValue.toggle() } label: { Image(systemName: player.subtitle == nil ? "captions.bubble" : "captions.bubble.fill").font(.system(size: 16)).frame(width: 38, height: 40) }
            .buttonStyle(BarButton())
            .help(Keys.label("subtitles").map { L("Audio and Subtitles (\($0) for the next subtitles)") } ?? L("Audio and Subtitles"))
            .accessibilityLabel("Audio and Subtitles")
            .popover(isPresented: open, arrowEdge: popoverEdge) { TrackPanel().environment(\.colorScheme, .dark).presentationCompactAdaptation(.popover) }
    }
}

/// Puts the subtitles in step with the voices, and tells how it went.
private struct VoiceMatchRow: View {
    private var player: PlayerModel { .shared }
    var body: some View {
        let state = player.matching
        Button { Haptics.pick(); if case .listening? = state { player.stopMatching() } else { player.matchSubtitles() } } label: {
            HStack(spacing: 9) {
                ZStack {
                    switch state {
                    case .listening(let share)?:
                        Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                        Circle().trim(from: 0, to: max(0.04, share)).stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                    case .moved?, .fits?: Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                    default: Image(systemName: "waveform").font(.system(size: 13, weight: .medium))
                    }
                }
                .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title(state)).font(.system(size: 13)).contentTransition(.opacity)
                    if let detail = detail(state) { Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(PanelRow())
    }
    private func title(_ state: PlayerModel.Matching?) -> String {
        switch state {
        case nil: L("Match to the Voices")
        case .listening?: L("Listening for Voices…")
        case .moved(let by)?: L("Moved by \(String(format: "%+.1f", by)) s")
        case .fits?: L("They Already Fit")
        case .unsure?: L("Couldn’t Tell")
        }
    }
    private func detail(_ state: PlayerModel.Matching?) -> String? {
        switch state {
        case .listening?: L("Just watch on: it takes a few minutes with people talking.")
        case .unsure?: L("These may be for another cut, or there’s too much going on. Try other ones.")
        default: nil
        }
    }
}

private struct TrackPanel: View {
    private var player: PlayerModel { .shared }
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            column(L("Audio")) {
                ForEach(player.audioTracks) { track in row(track.menuTitle, on: track.id == player.audio?.id) { player.select(audio: track) } }
                ForEach(player.elsewhere(.audio)) { one in row(one.stream.languageName, detail: one.place, on: false) { player.select(one) } }
                if player.audioTracks.isEmpty { Text("From the file").foregroundStyle(.secondary).font(.system(size: 13)).padding(.horizontal, 10) }
            }
            Divider().padding(.vertical, 12)
            column(L("Subtitles")) {
                row(L("Off"), on: player.subtitle == nil) { player.select(subtitle: nil) }
                ForEach(player.subtitleTracks) { track in row(track.menuTitle, on: track.id == player.subtitle?.id) { player.select(subtitle: track) } }
                ForEach(player.elsewhere(.subtitle)) { one in row(one.stream.languageName, detail: one.place, on: false) { player.select(one) } }
                if player.subtitle != nil {
                    Divider().padding(.vertical, 6)
                    HStack {
                        Text("Delay").font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        Stepper(String(format: "%+.1f s", player.subtitleDelay), value: Binding(get: { player.subtitleDelay }, set: { player.subtitleDelay = $0 }), in: -30...30, step: 0.1)
                            .font(.system(size: 12)).monospacedDigit()
                    }
                    .padding(.horizontal, 10)
                    HStack {
                        Text("Size").font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: Binding(get: { player.subtitleSize }, set: { player.subtitleSize = $0 })) {
                            Text("S").tag(0.8); Text("M").tag(1.0); Text("L").tag(1.25); Text("XL").tag(1.5)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 150)
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
        .padding(.top, 6).padding(.bottom, 12)
        .frame(width: 560)
        .frame(maxHeight: 460)
    }

    private func column<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
            ScrollView { VStack(alignment: .leading, spacing: 2) { content() } }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func row(_ title: String, detail: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        TrackRow(title: title, detail: detail, on: on, action: action)
    }
}

private struct TrackRow: View {
    let title: String
    /// The server it comes from, if it's another one.
    var detail: String?
    let on: Bool, action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button { Haptics.pick(); action() } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(on ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                    if let detail { Text(L("From \(detail)")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(hovering ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct QualityButton: View {
    @Bindable private var chrome = PlayerChrome.shared
    private var player: PlayerModel { .shared }
    private var open: Binding<Bool> { chrome.isOpen(.quality) }
    var body: some View {
        Button { open.wrappedValue.toggle() } label: { Image(systemName: "dial.high").font(.system(size: 15)).frame(width: 36, height: 40) }
            .buttonStyle(BarButton())
            .help("Quality")
            .accessibilityLabel("Quality")
            .popover(isPresented: open, arrowEdge: popoverEdge) { QualityPanel().environment(\.colorScheme, .dark).presentationCompactAdaptation(.popover) }
    }
}

private struct QualityPanel: View {
    private var player: PlayerModel { .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Quality").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
            if player.convertible { TrackRow(title: L("Automatic"), on: player.quality == .automatic) { player.setQuality(.automatic) } }
            if player.hasOriginal { TrackRow(title: L("Original") + (player.media?.bitrate.map { " · " + Rung.rate($0) } ?? ""), on: player.quality == .original) { player.setQuality(.original) } }
            ForEach(QualityMode.limits.filter { player.convertible && Double($0) < Double(player.media?.bitrate ?? 100_000) * 1.1 }, id: \.self) { kbps in
                TrackRow(title: L("At most \(Rung.rate(kbps))"), on: player.quality == .limit(kbps: kbps)) { player.setQuality(.limit(kbps: kbps)) }
            }
            Divider().padding(.vertical, 6)
            Text(now).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 8).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(width: 270)
    }
    private var now: String { player.qualityNote }
}

private struct SpeedButton: View {
    private var player: PlayerModel { .shared }
    var body: some View {
        Menu {
            ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4] as [Float], id: \.self) { s in
                Toggle(s == 1 ? L("Normal") : String(format: "%g×", s), isOn: Binding(get: { player.speed == s }, set: { _ in player.speed = s }))
            }
        } label: {
            Text(player.speed == 1 ? "1×" : String(format: "%g×", player.speed)).font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(width: 36, height: 40)
        }
        .menuStyle(.button).buttonStyle(BarButton()).menuIndicator(.hidden).fixedSize()
        .help("Speed")
    }
}

#if os(macOS)
/// Only the speaker: a click opens the slider, as in viebTune. Leaves its room to the time line.
private struct VolumeButton: View {
    private var player: PlayerModel { .shared }
    @Bindable private var chrome = PlayerChrome.shared
    private var open: Binding<Bool> { chrome.isOpen(.volume) }

    var body: some View {
        let goal = player.muted ? 0 : Double(player.volume)
        Button { open.wrappedValue.toggle() } label: {
            SpeakerSign(level: goal).frame(width: 34, height: 40)
        }
        .buttonStyle(BarButton()).help(L("Volume") + {
            let keys = [[Keys.label("volumeUp"), Keys.label("volumeDown")].compactMap { $0 }.joined(separator: " "), Keys.label("mute").map { L("\($0) mutes") } ?? ""].filter { !$0.isEmpty }
            return keys.isEmpty ? "" : " (" + keys.joined(separator: ", ") + ")"
        }()).accessibilityLabel("Volume")
        .popover(isPresented: open, arrowEdge: popoverEdge) {
            HStack(spacing: 10) {
                // The bar slides down to nothing and back up, rather than jumping.
                Button { withAnimation(.smooth(duration: 0.16)) { player.muted.toggle() } } label: {
                    SpeakerSign(level: goal, size: 13).frame(width: 22, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(FeltButton()).foregroundStyle(.secondary).help(player.muted ? L("Unmute") : L("Mute"), key: "mute").accessibilityLabel(player.muted ? "Unmute" : "Mute")
                // The popover hands the keyboard to its first control, and the Mac paints a grey disc behind it.
                .focusEffectDisabled()
                SlimSlider(value: goal, range: 0...1, label: L("Volume"), live: true) { player.muted = false; player.volume = Float($0) }.frame(width: 170)
                Text("\(Int((goal * 100).rounded()))").font(.system(size: 12, weight: .medium).monospacedDigit()).contentTransition(.numericText(value: goal)).foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .environment(\.colorScheme, .dark)
        }
    }
}
#endif

// MARK: - Things that stay while the controls hide

/// Back to where you were, skip intro, the next episode, and what the keys did.
private struct FloatingButtons: View {
    let barShown: Bool
    var isUpright = false
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }

    var body: some View {
        VStack {
            HStack {
                Spacer()
                if let hint = chrome.hintText {
                    Text(hint).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 36)
                        .glassEffect(.regular, in: .capsule).transition(.opacity.combined(with: .offset(y: -8)))
                }
                Spacer()
            }
            .overlay(alignment: .trailing) {
                // With the slider open it shows the change itself: a second one up here would only repeat it.
                if chrome.volumeShown, chrome.panel != .volume {
                    HStack(spacing: 10) {
                        SpeakerSign(level: player.muted ? 0 : Double(player.volume), size: 13).frame(width: 22)
                        Capsule().fill(.white.opacity(0.25)).frame(width: 110, height: 5)
                            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 110 * CGFloat(player.muted ? 0 : player.volume), height: 5) }
                    }
                    .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 36).glassEffect(.regular, in: .capsule)
                    .transition(.opacity)
                    .padding(.trailing, 20)
                }
            }
            .padding(.top, barShown ? 64 : 20)
            Spacer()
            HStack(alignment: .bottom, spacing: 12) {
                // Always there, only shown or not: a clicked glass button taken out mid-animation could stay on screen for good.
                let returning = player.returnShown && player.returnPoint != nil
                ReturnPill(point: player.returnPoint ?? 0)
                    .opacity(returning ? 1 : 0)
                    .scaleEffect(returning ? 1 : 0.9, anchor: .bottomLeading)
                    .allowsHitTesting(returning)
                    .accessibilityHidden(!returning)
                Spacer()
                VStack(alignment: .trailing, spacing: 10) {
                if player.hidesScene, let credits = player.markers.last(where: { $0.kind == .credits }), credits.start <= player.time, player.time < credits.end, barShown || player.time < credits.start + 12 {
                    Label("A scene comes with the credits", systemImage: "film").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 30).glassEffect(.regular, in: .capsule).transition(.opacity)
                }
                // Pressed, it stays for its answer, whatever happens to the part meanwhile; then it goes. The same button all along, so the answer plays on it.
                let press = player.skipPress
                if let marker = press?.marker ?? player.marker.flatMap({ $0 == player.skipGone ? nil : $0 }), press != nil || marker.kind == .intro || marker.kind == .credits || marker.kind == .recap || marker.kind == .commercial,
                   // Final credits can run for minutes, so after a while it only comes along with the controls.
                   press != nil || barShown || !marker.isFinal || player.time < marker.start + 12 {
                    SkipButton(marker: marker, press: press).transition(SkipButton.change)
                }
                }
            }
            // Beside insights, not on top of them.
            .padding(.trailing, chrome.insights && barShown && !Platform.isPhone ? 312 : 0)
            // Between the same edges as the bar below.
            .frame(maxWidth: 1180)
            .padding(.horizontal, 20)
            .padding(.bottom, barShown ? (chrome.drawer == nil ? 96 : PlayerDrawer.height + (Platform.isPhone ? 73 : 110)) + (isUpright ? BottomBar.second : 0) : 34)
        }
        .animation(.smooth(duration: 0.35), value: barShown)
        .animation(.smooth(duration: 0.28), value: chrome.drawer)
        .animation(.smooth(duration: 0.28), value: chrome.insights)
        .animation(.smooth(duration: 0.3), value: player.returnShown)
        .animation(.smooth(duration: 0.3), value: player.marker)
        .animation(.smooth(duration: 0.3), value: player.skipPress)
    }
}

/// After every jump: a way back, for a while, in case it was a slip.
private struct ReturnPill: View {
    let point: Double
    private var player: PlayerModel { .shared }
    /// Which way the way back goes, fixed when the jump happens: worked out from the playing time it would flip
    /// back and forth (and cross-fade) as playback passes the point.
    @State private var forward = false

    var body: some View {
        Button { Haptics.tap(); player.returnBack() } label: {
            let back = player.returned
            HStack(spacing: 9) {
                // The time left runs round the arrow, in the round end of the pill.
                ZStack {
                    Circle().fill(.white.opacity(0.12))
                    Circle().strokeBorder(.white.opacity(0.14), lineWidth: 2)
                    // Read off the clock every frame: it starts full with every jump and is never out of step.
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.returnShown || back != nil)) { context in
                        let total = max(0.1, PlaybackPrefs.returnSeconds)
                        let left = min(1, max(0, player.returnUntil.timeIntervalSince(context.date) / total))
                        Circle().inset(by: 1).trim(from: 0, to: left).stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .opacity(back == nil ? 1 : 0)
                    Image(systemName: back != nil ? "checkmark" : forward ? "arrow.uturn.forward" : "arrow.uturn.backward")
                        .font(.system(size: 11.5, weight: .bold)).quickSwap()
                }
                .frame(width: 28, height: 28)
                ZStack(alignment: .leading) {
                    if let back { words(L("Now at"), back).transition(.opacity) } else { words(forward ? L("Forward to") : L("Back to"), point).transition(.opacity) }
                }
            }
            .foregroundStyle(.white)
            .padding(.leading, 6).padding(.trailing, 16).frame(height: 40)
            .contentShape(Capsule())
        }
        .buttonStyle(FeltButton())
        .disabled(player.returned != nil)
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(.smooth(duration: 0.25), value: player.returned)
        .help(forward ? L("Go forward again to where the jump went") : L("Go back to where you were before the jump"), key: "returnBack")
        .onChange(of: point, initial: true) { forward = point > player.time }
        // The ring runs down with the real clock, starting again with every jump, and the pill goes when it's empty.
        .task(id: player.returnUntil) {
            let left = player.returnUntil.timeIntervalSinceNow
            guard left > -1 else { return }
            try? await Task.sleep(for: .seconds(max(0, left) + 0.15))
            guard !Task.isCancelled else { return }
            player.returnRanOut()
        }
    }
    private func words(_ what: String, _ time: Double) -> some View {
        Text("\(Text(what).foregroundStyle(.white.opacity(0.7)).fontWeight(.medium)) \(Text(time.clock).fontWeight(.semibold))")
            .font(.system(size: 14)).monospacedDigit().fixedSize()
    }

}

private struct SkipButton: View {
    let marker: Marker
    var press: PlayerModel.SkipPress?
    private var player: PlayerModel { .shared }
    /// Its answer to a press, one movement: it gives a little, and as it comes back the arrows run on ahead and a ring goes out from it.
    /// Plain values moved by plain animations: those the system can go on drawing by itself while the film jumps, in the middle of it.
    @State private var gives = false
    @State private var goes = false
    @State private var width: CGFloat = 130
    private static let height: CGFloat = 42, reach: CGFloat = 13
    var body: some View {
        Button { Haptics.tap(); player.skipMarker() } label: {
            HStack(spacing: 8) {
                Text(press?.title ?? player.skipTitle(marker)).font(.system(size: 15, weight: .semibold))
                Image(systemName: "forward.fill").font(.system(size: 12))
                    .offset(x: goes ? 5 : 0)
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 20).frame(height: Self.height)
            .background(.white, in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(SkipDim())
        .allowsHitTesting(press == nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .background {
            // As far out on every side: scaled evenly, a wide button's ring went far out at its ends and hardly at all above it.
            Capsule().strokeBorder(.white, lineWidth: 1.5)
                .animation(.easeOut(duration: 0.6)) {
                    $0.scaleEffect(x: goes ? (width + 2 * Self.reach) / width : 1, y: goes ? (Self.height + 2 * Self.reach) / Self.height : 1)
                        .opacity(goes ? 0 : 0.7)
                }
                .opacity(gives || goes ? 1 : 0)
        }
        .animation(gives ? .easeOut(duration: 0.12) : .spring(response: 0.44, dampingFraction: 0.72)) { $0.scaleEffect(gives ? 0.95 : 1) }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .help(L("Skip This Part"), key: "skipPart")
        .task(id: press?.id) {
            guard press != nil else { gives = false; goes = false; return }
            gives = true
            try? await Task.sleep(for: .seconds(0.11))
            gives = false
            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { goes = true }
        }
    }

    /// Comes in softly; goes the way it points.
    static let change = AnyTransition.asymmetric(
        insertion: .scale(scale: 0.95).combined(with: .opacity),
        removal: .modifier(active: Leaving(gone: 1), identity: Leaving(gone: 0)).animation(.easeInOut(duration: 0.36)))
    private struct Leaving: ViewModifier {
        let gone: CGFloat
        func body(content: Content) -> some View { content.scaleEffect(1 - 0.03 * gone).offset(x: 14 * gone).opacity(1 - gone) }
    }
    /// Only dims: its size is the answer's.
    private struct SkipDim: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.animation(.easeOut(duration: 0.12)) { $0.opacity(configuration.isPressed ? 0.85 : 1) }
        }
    }
}

struct PressDim: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.animation(.press(configuration.isPressed)) { $0.opacity(configuration.isPressed ? 0.75 : 1).scaleEffect(configuration.isPressed ? 0.96 : 1) }
    }
}

/// The mini player's taps: with a pointer a double click opens it; on a touch screen a tap shows its buttons at once.
private struct MiniTaps: ViewModifier {
    let touch: Bool
    let expand: () -> Void
    let toggle: () -> Void
    func body(content: Content) -> some View {
        if touch { content.onTapGesture { toggle() } } else { content.onTapGesture(count: 2) { expand() } }
    }
}

/// Where the picture goes while the next episode is announced: smaller, still playing, beside the next one.
/// On a phone in landscape it sits at the top left with the next one beside it; elsewhere the two stand side by side, now and next.
enum UpNextLayout {
    static func isCompact(_ size: CGSize) -> Bool { size.height < 500 || size.width < 820 }
    /// A phone held upright.
    static func isUpright(_ size: CGSize) -> Bool { size.width < 500 && size.height > size.width }
    /// In the picture's own shape: no bars in it. A tall one gets no higher than an old television's.
    static func picture(in size: CGSize, aspect: CGFloat) -> CGRect {
        func shaped(_ width: CGFloat) -> CGSize {
            let height = min(width / max(aspect, 0.1), width * 3 / 4)
            return CGSize(width: (height * max(aspect, 0.1)).rounded(), height: height.rounded())
        }
        if isCompact(size) {
            // Whole, in the middle of the room it has.
            let room = small(in: size).now, wide = min(room.width, room.height * max(aspect, 0.1)), high = wide / max(aspect, 0.1)
            return CGRect(x: (isUpright(size) ? room.minX : room.midX - wide / 2).rounded(), y: (room.midY - high / 2).rounded(), width: wide.rounded(), height: high.rounded())
        }
        let row = Self.row(size)
        return CGRect(origin: CGPoint(x: row.x.rounded(), y: row.top.rounded()), size: shaped(row.current))
    }
    /// On a phone or in a small window, both pictures too: on its side beside each other, upright one over the other. What's under the next one
    /// counts as well, so all of it together sits in the middle of the room left under the buttons at the top.
    static let label: CGFloat = 22, words: CGFloat = 46, buttons: CGFloat = 42
    static func small(in size: CGSize) -> (now: CGRect, next: CGRect) {
        if size.height > size.width {
            let top: CGFloat = 104, bottom: CGFloat = 34, gap: CGFloat = 30
            let wide = min(size.width - 40, 460), high = wide * 9 / 16, small = wide * 0.52
            let all = small * 9 / 16 + gap + label + high + 12 + words + 44 + 14 + buttons
            let x = (size.width - wide) / 2, y = top + max(0, (size.height - top - bottom - all) / 2)
            return (CGRect(x: x, y: y, width: small, height: small * 9 / 16), CGRect(x: x, y: y + small * 9 / 16 + gap + label, width: wide, height: high))
        }
        let top: CGFloat = 50, bottom: CGFloat = 18, gap: CGFloat = 32, under = label + 10 + words + 10 + buttons
        let wide = max(140, min(size.width * 0.42, (size.height - top - bottom - under - 8) * 16 / 9)), high = wide * 9 / 16, small = wide * 0.62
        let x = (size.width - small - gap - wide) / 2, y = top + max(0, (size.height - top - bottom - under - high) / 2) + label
        return (CGRect(x: x, y: y + (high - small * 9 / 16) / 2, width: small, height: small * 9 / 16), CGRect(x: x + small + gap, y: y, width: wide, height: high))
    }
    /// The next one's picture, the bigger of the two.
    static func next(in size: CGSize) -> CGRect {
        let row = Self.row(size)
        return CGRect(x: row.x + row.current + row.gap, y: row.top, width: row.next, height: row.next * 9 / 16)
    }
    private static func row(_ size: CGSize) -> (x: CGFloat, top: CGFloat, current: CGFloat, next: CGFloat, gap: CGFloat) {
        let gap: CGFloat = 40
        let next = min(size.width * 0.44, 820), current = min(size.width * 0.27, 500)
        let x = max(44, (size.width - current - gap - next) / 2)
        // Room under the next one for what it is and the buttons.
        let below: CGFloat = 200
        let top = max(84, (size.height - next * 9 / 16 - below) / 2)
        return (x, top, current, next, gap)
    }
}

/// The picture's way aside for the next episode, and back. The announcement around it is drawn by SwiftUI, the picture is a layer:
/// each step of the one places the other, so the two move as one. Left to animations of their own, the picture lagged behind its
/// frame, and shone through everything meanwhile.
@MainActor final class AsideMotion {
    static let shared = AsideMotion()
    private(set) var progress: CGFloat = 0
    /// The view with the picture, to be told of each step.
    var moved: (() -> Void)?
    /// The strip beside a Mac's camera, which a picture filling the screen reaches into.
    private var strip: CGFloat = 0

    /// The player that's on screen.
    var holder: UUID?
    func move(to new: CGFloat, by who: UUID) {
        guard who == holder, new != progress else { return }
        progress = new
        moved?()
    }

    /// Where the picture is now, from the top left.
    func rect(in size: CGSize, aspect: CGFloat, fills: Bool, strip given: CGFloat? = nil) -> CGRect {
        if let given { strip = given }
        var from = pictureRect(in: CGRect(origin: .zero, size: size), aspect: aspect)
        guard from.width > 0, from.height > 0 else { return from }
        if fills {
            let scale = max(size.width / from.width, (size.height + strip) / from.height)
            from = CGRect(x: from.midX - from.width * scale / 2, y: from.midY - strip / 2 - from.height * scale / 2, width: from.width * scale, height: from.height * scale)
        }
        let to = UpNextLayout.picture(in: size, aspect: aspect), p = progress
        guard p < 1 else { return to }
        func at(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        return CGRect(x: at(from.minX, to.minX), y: at(from.minY, to.minY), width: at(from.width, to.width), height: at(from.height, to.height))
    }
}

/// Which view holds the picture: the full player, the mini player, or Picture in Picture (which borrows it).
@MainActor enum VideoOwner {
    static func claims(mini: Bool) -> Bool {
        #if os(macOS)
        // The big player keeps it until it has landed in the corner.
        if Flight.shared.phase == .down { return !mini }
        #endif
        return !PictureInPicture.shared.isActive && PlayerModel.shared.isMini == mini
    }

    /// There's only one layer with the film. Taken from the view that's on its way out, it left a black box there that faded
    /// over the new one, so the picture of that moment stays behind in its place until the fade is over.
    @discardableResult static func leaveStill(for seconds: Double = 0.7, sharp: Bool = false) -> CGImage? {
        let display = PlayerModel.shared.engine.display
        guard PlayerModel.shared.isOpen, !PictureInPicture.shared.isActive, let from = display.superlayer, display.frame.width > 1,
              let buffer = display.sampleBufferRenderer.displayedPixelBuffer(), let image = AmbientGlow.still(buffer, width: sharp ? 1600 : display.frame.width * 2, aspect: PlayerModel.shared.videoAspect) else { return nil }
        put(image, in: from, for: seconds) { from.insertSublayer($0, above: display) }
        return image
    }

    #if os(iOS)
    /// Over the picture for as long as the app is away, and a moment longer.
    private static var still: CALayer?
    static func cover() {
        let display = PlayerModel.shared.engine.display
        still?.removeFromSuperlayer(); still = nil
        guard let from = display.superlayer, display.frame.width > 1, PlayerModel.shared.engine.showsPicture,
              let buffer = display.sampleBufferRenderer.displayedPixelBuffer(), let image = AmbientGlow.still(buffer, width: 1600, aspect: PlayerModel.shared.videoAspect) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let new = CALayer()
        new.frame = display.frame
        new.contentsGravity = display.videoGravity == .resizeAspectFill ? .resizeAspectFill : .resizeAspect
        new.masksToBounds = true
        new.contents = image
        from.insertSublayer(new, above: display)
        still = new
        CATransaction.commit()
    }
    /// The screen may turn meanwhile.
    static func fitCover() { if let still { let display = PlayerModel.shared.engine.display; if still.frame != display.frame { still.frame = display.frame } } }
    static func uncover(slowly: Bool = true) {
        guard let old = still else { return }
        still = nil
        guard slowly else { old.removeFromSuperlayer(); return }
        CATransaction.begin(); CATransaction.setAnimationDuration(0.12); CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
        old.opacity = 0
        CATransaction.commit()
    }
    #endif

    private static func put(_ image: CGImage, in layer: CALayer, for seconds: Double, _ insert: (CALayer) -> Void) {
        let display = PlayerModel.shared.engine.display
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let still = CALayer()
        still.frame = display.frame
        still.contentsGravity = display.videoGravity == .resizeAspectFill ? .resizeAspectFill : .resizeAspect
        still.masksToBounds = true
        still.contents = image
        insert(still)
        CATransaction.commit()
        Task { try? await Task.sleep(for: .seconds(seconds)); still.removeFromSuperlayer() }
    }

    /// The picture on its way to another view, for `fillIn`.
    private static var carried: CGImage?
    static func move(to layer: CALayer) {
        carried = leaveStill(sharp: true)
        layer.insertSublayer(PlayerModel.shared.engine.display, at: 0)
    }
    /// Moved to another view, the film's layer is blank for a few pictures: the black behind it flashed. The same picture lies
    /// under it until the film shows. Call it once the layer is in its place.
    static func fillIn() {
        let display = PlayerModel.shared.engine.display
        guard let image = carried, let layer = display.superlayer else { return }
        carried = nil
        put(image, in: layer, for: 0.4) { layer.insertSublayer($0, below: display) }
    }
}

/// Fills while the time until the next episode runs out: by the clock, for every picture the screen shows.
private struct CountBar<Form: Shape>: View {
    let shape: Form
    private var player: PlayerModel { .shared }
    var body: some View {
        TimelineView(.animation(paused: player.countdownEnd == nil)) { now in
            GeometryReader { g in shape.fill(.white).frame(width: g.size.width * player.counted(at: now.date)) }
        }
        .transaction { $0.animation = nil }
    }
}

/// Between two episodes: the next one, big, with a bar that fills until it starts. From the credits on it's already there, without counting.
private struct UpNextStage: View, @preconcurrency Animatable {
    var progress: CGFloat
    let holder: UUID
    let next: Item?
    let size: CGSize
    let insets: EdgeInsets
    var animatableData: CGFloat { get { progress } set { progress = newValue } }

    var body: some View {
        let step = min(1, max(0, progress))
        // Only for an announcement: without one the picture stays where it belongs.
        let _ = AsideMotion.shared.move(to: next == nil ? 0 : step, by: holder)
        ZStack { if let next { UpNextScreen(next: next, size: size, insets: insets, progress: step).transition(.identity) } }
    }
}

private struct UpNextScreen: View {
    let next: Item
    let size: CGSize
    let insets: EdgeInsets
    /// How far the picture has come on its way aside.
    let progress: CGFloat
    private var player: PlayerModel { .shared }
    /// As it was when the next one started: the words don't change while it all goes dark.
    @State private var wasCounting = false
    @State private var wasOver = false

    private var counting: Bool { player.upNextShown ? player.countdown != nil : wasCounting }
    private var isOver: Bool { player.upNextShown ? player.time >= player.duration - 0.5 : wasOver }
    /// 0 until that far along the way, 1 at its end, softly.
    private func from(_ start: CGFloat) -> CGFloat { let t = max(0, (progress - start) / (1 - start)); return t * t * (3 - 2 * t) }

    var body: some View {
        let picture = AsideMotion.shared.rect(in: size, aspect: player.videoAspect, fills: PlayerChrome.shared.fills)
        let place = UpNextLayout.picture(in: size, aspect: player.videoAspect)
        let phone = UpNextLayout.isCompact(size)
        let round = RoundedRectangle(cornerRadius: 14 * progress, style: .continuous)
        ZStack(alignment: .topLeading) {
            // The next one's picture fills the room around the current one.
            SoftPicture(path: next.stillImage ?? next.backdropImage, blur: 34 / max(size.width, size.height * 16 / 9, 1))
                .opacity(0.7).frame(width: size.width, height: size.height).clipped()
                .overlay { LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom) }
                .background(.black)
                // A window for the picture underneath, going along with it.
                .mask { AroundPicture(hole: picture.insetBy(dx: 0.5, dy: 0.5), radius: 14 * progress).fill(style: FillStyle(eoFill: true)) }
                .opacity(min(1, progress * 5))
                .allowsHitTesting(false)
            #if os(macOS)
            // A right click anywhere around the two pictures.
            Color.clear.contentShape(Rectangle()).contextMenu { UpNextMenu(next: next, isOver: isOver) }
            #endif
            // The current one, playing on: clicking it goes back to it.
            Button { player.dismissUpNext() } label: {
                // The same fine edge as the next one's picture, and only once this one is there.
                round.strokeBorder(.white.opacity(0.1 * from(0.8)), lineWidth: 0.5)
                    .background {
                        // Over, it mostly ends on black: its own picture instead.
                        if isOver, let item = player.item {
                            Artwork(path: item.stillImage ?? item.backdropImage, pixels: 960, shape: .rounded(14 * progress), symbol: "play.rectangle", aspect: 16 / 9)
                                .frame(width: picture.width, height: picture.height).clipShape(round)
                                .opacity(from(0.7)).transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.5), value: isOver)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottomLeading) {
                        Label(isOver ? "Ended" : "Watch the Credits", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 28).glassEffect(.regular, in: .capsule).padding(10)
                            .opacity(from(0.7))
                    }
            }
            .buttonStyle(FeltButton())
            .frame(width: picture.width, height: picture.height)
            .offset(x: picture.minX, y: picture.minY)
            .help("Back to this episode")
            Group {
                if phone {
                    compact(place)
                } else {
                    wide(UpNextLayout.next(in: size), picture: place)
                }
            }
            // Comes to its place as the picture leaves it free.
            .offset(x: 28 * (1 - from(0.5)))
            .opacity(from(0.68))
            // The way out, and the mini player, are where they always are.
            TopBar(brief: true).padding(insets).opacity(from(0.35))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in player.holdCount(true) }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in player.holdCount(false) }
        #endif
        .onChange(of: player.countdown != nil, initial: true) { _, on in if player.upNextShown { wasCounting = on } }
        .onChange(of: player.time >= player.duration - 0.5, initial: true) { _, on in if player.upNextShown { wasOver = on } }
    }

    private var upNext: some View {
        HStack(spacing: 6) { if player.shuffle != nil { Image(systemName: "shuffle") }; Text("Up Next") }.font(.system(size: 13, weight: .semibold))
    }
    /// From another show, which one too; a film's year.
    private var label: String? {
        guard next.kind == .episode else { return next.year.map(String.init) }
        return [next.showID == player.item?.showID ? nil : next.showName, next.episodeLabel].compactMap { $0 }.joined(separator: " · ")
    }

    /// Side by side: now on the left, next on the right and bigger, what it is underneath.
    private func wide(_ rect: CGRect, picture: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            now.offset(x: picture.minX + 2, y: picture.minY - 24)
            watched(width: picture.width - 2).offset(x: picture.minX + 2, y: picture.maxY + 18)
            upNext.foregroundStyle(.white.opacity(0.75))
                .offset(x: rect.minX + 2, y: rect.minY - 24)
            nextPicture(rect)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let label { Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7)) }
                    if next.seconds > 0 { Text(next.seconds.spoken).font(.system(size: 13)).foregroundStyle(.white.opacity(0.55)) }
                }
                Text(next.title).font(.system(size: 28, weight: .bold)).lineLimit(1)
                if let summary = next.summary, !summary.isEmpty, !Extras.shared.hideSpoilers || next.isWatched {
                    Text(summary).font(.system(size: 13)).foregroundStyle(.white.opacity(0.78)).lineLimit(2)
                }
                buttons.padding(.top, 10)
            }
            .foregroundStyle(.white)
            .frame(width: rect.width, alignment: .leading)
            .offset(x: rect.minX, y: rect.maxY + 18)
        }
    }

    private func nextPicture(_ rect: CGRect, small: Bool = false) -> some View {
        Button { Haptics.tap(); player.playNext() } label: {
            Artwork(path: next.stillImage ?? next.backdropImage, pixels: 1280, shape: .rounded(small ? 12 : 16), symbol: "play.rectangle", aspect: 16 / 9)
                .frame(width: rect.width, height: rect.height)
                .overlay {
                    Image(systemName: "play.fill").font(.system(size: small ? 19 : 26, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: small ? 50 : 66, height: small ? 50 : 66).glassEffect(.regular, in: .circle)
                }
                .shadow(color: .black.opacity(0.45), radius: 22, y: 10)
                .contentShape(RoundedRectangle(cornerRadius: small ? 12 : 16, style: .continuous))
        }
        .buttonStyle(PressDim())
        #if os(iOS)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: small ? 12 : 16, style: .continuous))
        #endif
        .contextMenu { UpNextMenu(next: next, isOver: isOver) }
        .offset(x: rect.minX, y: rect.minY)
        .help("Play it now")
    }

    /// A phone, either way up, or a small window: both pictures as well, just closer together.
    private func compact(_ picture: CGRect) -> some View {
        let rect = UpNextLayout.small(in: size).next, upright = size.height > size.width
        return ZStack(alignment: .topLeading) {
            if upright {
                // Beside the small picture there's room for what it is.
                VStack(alignment: .leading, spacing: 4) {
                    now
                    if let item = player.item {
                        if let label = item.episodeLabel, item.kind == .episode { Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.55)).padding(.top, 3) }
                        Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    }
                }
                .frame(width: max(0, rect.maxX - picture.maxX - 16), height: picture.height, alignment: .leading)
                .offset(x: picture.maxX + 16, y: picture.minY)
            } else {
                now.offset(x: picture.minX + 2, y: picture.minY - UpNextLayout.label)
            }
            upNext.foregroundStyle(.white.opacity(0.75)).offset(x: rect.minX + 2, y: rect.minY - UpNextLayout.label)
            nextPicture(rect, small: true)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text([label, next.seconds > 0 ? next.seconds.spoken : nil].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    Text(next.title).font(.system(size: 19, weight: .bold)).lineLimit(1)
                }
                .frame(height: UpNextLayout.words, alignment: .top)
                if upright {
                    Text(!Extras.shared.hideSpoilers || next.isWatched ? next.summary ?? "" : "").font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                        .frame(height: 44, alignment: .top)
                }
                buttons.padding(.top, upright ? 14 : 10)
            }
            .foregroundStyle(.white)
            .frame(width: rect.width, alignment: .leading)
            .offset(x: rect.minX, y: rect.maxY + (upright ? 12 : 10))
        }
    }

    private var now: some View { Text(isOver ? "Just Watched" : "Now · Credits").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6)) }
    /// The one just watched, under its picture: which it was.
    private func watched(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let item = player.item {
                let label = item.kind == .episode ? [next.showID == item.showID ? nil : item.showName, item.episodeLabel].compactMap { $0 }.joined(separator: " · ") : item.year.map(String.init) ?? ""
                if !label.isEmpty { Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.55)) }
                Text(item.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    /// As much as there's room for. The picture of the one playing does the same as Watch Credits, so that button goes first.
    @ViewBuilder private var buttons: some View {
        let order = player.nextInOrder
        // In little room the small picture alone says it.
        let back = isOver || !UpNextLayout.isCompact(size) || UpNextLayout.isUpright(size)
        if let order {
            let number = order.episodeLabel.map { L("Continue in Order") + " · " + $0.replacingOccurrences(of: " · ", with: "") } ?? L("Continue in Order")
            ViewThatFits(in: .horizontal) {
                if back { row(order, number, back: true); row(order, L("Continue in Order"), back: true) }
                row(order, number, back: false)
                row(order, L("Continue in Order"), back: false)
                row(order, L("In Order"), back: false)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                if back { row(nil, "", back: true) }
                row(nil, "", back: false)
            }
        }
    }
    private func row(_ order: Item?, _ words: String, back: Bool) -> some View {
        HStack(spacing: 10) {
            Button { Haptics.tap(); player.playNext() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                    if counting {
                        let left = Int((player.countdown ?? 0).rounded(.up))
                        // Both, one over the other: stopping the count leaves the button as wide as it was, and the others where they were.
                        ZStack {
                            Text("Next in \(left)").opacity(player.countdownPaused ? 0 : 1)
                            Text("Paused · \(left) s").opacity(player.countdownPaused ? 1 : 0)
                        }
                        .monospacedDigit().contentTransition(.numericText(countsDown: true)).lineLimit(1).fixedSize()
                        .animation(.easeInOut(duration: 0.2), value: player.countdownPaused)
                    } else { Text("Play Next").lineLimit(1).fixedSize() }
                }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 20).frame(height: 42)
                .background {
                    // The bar fills as the time runs out.
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(counting ? 0.7 : 1))
                        if counting { CountBar(shape: Rectangle()) }
                    }
                    .clipShape(Capsule())
                }
                .contentShape(Capsule())
            }
            .buttonStyle(FeltButton())
            .keyboardShortcut(.defaultAction)
            if counting {
                Button { Haptics.tap(); player.countdownPaused.toggle() } label: {
                    PlayPauseSign(playing: !player.countdownPaused, size: 14, bold: true).frame(width: 42, height: 42)
                }
                .buttonStyle(QuietButton(round: true))
                .help(player.countdownPaused ? "Count on" : "Stop the countdown")
            }
            if let order {
                // Out of the shuffle: with the one that follows this in the show.
                Button { Haptics.tap(); player.playInOrder() } label: { Text(words).font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize() }
                    .buttonStyle(QuietButton())
                    .help("Plays “\(order.title)” and turns shuffle off")
            }
            if back {
                Button { player.dismissUpNext() } label: { Text(isOver ? "Not Now" : "Watch Credits").font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize() }
                    .buttonStyle(QuietButton())
            }
            Menu { UpNextMenu(next: next, isOver: isOver) } label: { Image(systemName: "ellipsis") }
                .menuButton().accessibilityLabel("More")
        }
    }
}

/// What can be done about the next one before it starts: above all, that it and everything after it count as new again.
private struct UpNextMenu: View {
    let next: Item
    let isOver: Bool
    private var player: PlayerModel { .shared }
    private var store: LibraryStore { .shared }

    /// To its page, with the film on in the corner.
    private func go(_ route: @escaping @MainActor () -> Void) {
        withAnimation(.smooth(duration: 0.4)) { player.isMini = true }
        route()
    }

    var body: some View {
        let item = store.fresh(next), isEpisode = item.kind == .episode
        Group {
            // What the buttons beside it do isn't repeated here: on an iPhone on its side there's room for five or six rows.
            Section([item.episodeLabel, item.title].compactMap { $0 }.joined(separator: " · ")) {
                if isEpisode, item.showID != nil {
                    // From here on the show is new again, and Continue Watching goes along with it.
                    Button("Mark This and All After as Unwatched", systemImage: "circle.dashed") { store.unwatch(from: item) }
                }
                if !item.isTicked { Button("Mark as Watched", systemImage: "checkmark.circle") { store.setWatched(item, true) } }
                if item.isTicked || item.progress != nil { Button("Mark as Unwatched", systemImage: isEpisode ? "circle" : "circle.dashed") { store.setWatched(item, false) } }
                DownloadMenu(item: item)
            }
            Section {
                Button(isEpisode ? "Episode Info" : "Film Info", systemImage: "info.circle") { go { Navigator.shared.open(item) } }
                if isEpisode { Button(item.showName.isEmpty ? L("Show") : item.showName, systemImage: "tv") { go { Navigator.shared.openShow(of: item) } } }
            }
            if let last = player.item, last.id != item.id {
                Section([last.episodeLabel, last.title].compactMap { $0 }.joined(separator: " · ")) {
                    if Mine.canRate(last) { ItemMenu(item: last).rating(store.fresh(last)) }
                    Button("Watch This One Again", systemImage: "arrow.counterclockwise") { player.dismissUpNext(); player.jump(to: 0); player.resume() }
                }
            }
        }
        .labelStyle(.titleAndIcon)
        #if os(iOS)
        .onAppear { player.holdCount(true); OpenMenu.whenGone { player.holdCount(false) } }
        #endif
    }
}

#if os(iOS)
/// iOS says when a menu opens, but not when it has gone: its content isn't told either, and the countdown stood still for good.
/// So it's looked for, for as long as one is open.
@MainActor private enum OpenMenu {
    private static var looking: Task<Void, Never>?
    static func whenGone(_ done: @escaping @MainActor () -> Void) {
        looking?.cancel()
        looking = Task {
            try? await Task.sleep(for: .seconds(0.7))
            while !Task.isCancelled, isThere { try? await Task.sleep(for: .seconds(0.2)) }
            if !Task.isCancelled { done() }
        }
    }
    private static var isThere: Bool {
        func holds(_ view: UIView, _ depth: Int) -> Bool {
            String(describing: type(of: view)).contains("ContextMenu") || depth > 0 && view.subviews.contains { holds($0, depth - 1) }
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains { holds($0, 3) }
    }
}
#endif

/// Everything but the picture's place.
private struct AroundPicture: SwiftUI.Shape {
    let hole: CGRect
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(Path(roundedRect: hole.intersection(rect), cornerRadius: radius, style: .continuous))
        return path
    }
}

// MARK: - Picture in Picture

#if os(iOS)
/// The Mac has its own (Mac/PictureInPicture.swift).
@MainActor @Observable
final class PictureInPicture: NSObject {
    static let shared = PictureInPicture()
    private(set) var isActive = false
    @ObservationIgnored private var controller: AVPictureInPictureController?
    /// On its way: already certain, though not there yet.
    @ObservationIgnored fileprivate(set) var isComing = false
    /// It came because the app was left, so it goes again when the app is back.
    @ObservationIgnored fileprivate var cameByItself = false
    /// Its button back to the app was pressed, not the one that ends it.
    @ObservationIgnored fileprivate var goesBack = false

    private func make() {
        guard controller == nil else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: PlayerModel.shared.engine.display, playbackDelegate: self)
        let made = AVPictureInPictureController(contentSource: source)
        made.delegate = self
        controller = made
    }

    /// Playing, paused, small or closed: the system's window has to know. From the mini player it takes over by itself when the app is
    /// left; the full player pauses instead.
    func follow() {
        let player = PlayerModel.shared
        guard player.isOpen, Self.isPossible else { return }
        if player.isMini { make() }
        controller?.canStartPictureInPictureAutomaticallyFromInline = player.isMini
        controller?.invalidatePlaybackState()
    }

    /// The app is in front again: what had only taken over meanwhile goes back into the mini player.
    func cameToFront() {
        guard isActive || isComing, cameByItself else { return }
        controller?.stopPictureInPicture()
    }

    static var isPossible: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func toggle() {
        if isActive { controller?.stopPictureInPicture(); return }
        let player = PlayerModel.shared
        guard player.isOpen, Self.isPossible else { return }
        make()
        // It needs a moment after being made before it's possible.
        Task {
            for _ in 0..<20 {
                if controller?.isPictureInPicturePossible == true { controller?.startPictureInPicture(); return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func stop() {
        controller?.stopPictureInPicture()
        controller = nil
        isActive = false; isComing = false; cameByItself = false
    }
}

extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor in playing ? PlayerModel.shared.resume() : PlayerModel.shared.pause() }
    }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            // On the picture's own clock, which is the film's time: from its beginning to its end. (Told on the device's clock, the bar was somewhere else entirely.)
            let player = PlayerModel.shared
            return CMTimeRange(start: .zero, duration: CMTime(seconds: max(player.duration, player.engine.currentTime + 1, 1), preferredTimescale: 600))
        }
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { !PlayerModel.shared.isPlaying }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {
        await MainActor.run { PlayerModel.shared.skip(skipInterval.seconds) }
    }
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            let pip = PictureInPicture.shared
            pip.isComing = true; pip.goesBack = false
            pip.cameByItself = UIApplication.shared.applicationState != .active
        }
    }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            PictureInPicture.shared.isComing = false
            withAnimation(.smooth(duration: 0.3)) { PictureInPicture.shared.isActive = true }
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { PictureInPicture.shared.isComing = false }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { PictureInPicture.shared.goesBack = true }
        completionHandler(true)
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            let pip = PictureInPicture.shared
            pip.isComing = false; pip.cameByItself = false
            withAnimation(.smooth(duration: 0.3)) { pip.isActive = false }
            // Closed from somewhere else, there's nothing left to see of it: it doesn't go on unseen.
            if !pip.goesBack, UIApplication.shared.applicationState == .background, PlayerModel.shared.isPlaying { PlayerModel.shared.pause() }
        }
    }
}

/// AirPlay to a television or speakers, looking like the buttons beside it. The system's own picker lies over it,
/// drawn in no colour, and takes the tap: it's the only way to the AirPlay list.
private struct CastButton: View {
    var inBar = false
    @State private var active = false

    var body: some View {
        let icon = Image(systemName: "airplay.video").font(.system(size: inBar ? 15 : 14, weight: .semibold))
            .foregroundStyle(active ? Color.accentColor : .white)
        Group {
            if inBar { Button {} label: { icon.frame(width: 34, height: 40) }.buttonStyle(BarButton()) }
            else { Button {} label: { icon.frame(width: 34, height: 34) }.buttonStyle(QuietButton(round: true)) }
        }
        .overlay { RoutePicker() }
        .accessibilityLabel(active ? "AirPlay: On" : "AirPlay")
        .onAppear(perform: update)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            DispatchQueue.main.async(execute: update)
        }
    }

    private func update() {
        active = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }
}

private struct RoutePicker: UIViewRepresentable {
    /// Clear colours weren't enough: in some states the system draws a box of its own behind the symbol. Any less than this, and it gets no taps.
    private static let faint = 0.015

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        let view = AVRoutePickerView(frame: holder.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.tintColor = .clear
        view.activeTintColor = .clear
        view.prioritizesVideoDevices = true
        view.alpha = Self.faint
        holder.addSubview(view)
        holder.clipsToBounds = true
        return holder
    }
    func updateUIView(_ holder: UIView, context: Context) {}
}
#endif


// MARK: - Settings, drawers and insights

/// Speed, quality, the sleep timer and the rest you change now and then.
private struct SettingsButton: View {
    @Bindable private var chrome = PlayerChrome.shared
    private var open: Binding<Bool> { chrome.isOpen(.settings) }
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var tall
    /// Sideways on a phone it's a panel beside the picture (`Controls`), so no sheet; turning the phone goes from one to the other.
    private var sheet: Binding<Bool> {
        let beside = Platform.isHandset && Platform.isPhone && tall == .compact
        return Binding(get: { open.wrappedValue && !beside }, set: { if !beside { open.wrappedValue = $0 } })
    }
    #endif
    var body: some View {
        Button { open.wrappedValue.toggle() } label: { FillingIcon(symbol: "gearshape", filled: open.wrappedValue).font(.system(size: 15)).frame(width: 34, height: 40) }
            .buttonStyle(BarButton())
            .help(L("Playback Settings: speed, quality, audio, subtitles, sleep timer"), key: "settings")
            .accessibilityLabel("Playback Settings")
            .overlay(alignment: .topTrailing) {
                if PlayerModel.shared.shuffleShown {
                    // Resumed in a shuffle: said once, where it's turned off.
                    Button { Haptics.tap(); chrome.panelStart = "shuffle"; open.wrappedValue = true } label: {
                        Label("Shuffle Is On", systemImage: "shuffle").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 13).frame(height: 32).contentShape(Capsule())
                    }
                    .buttonStyle(PressDim()).glassEffect(.regular, in: .capsule)
                    .fixedSize().offset(x: Platform.isPhone ? 8 : 40, y: -46)
                    .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
                }
            }
            #if os(macOS)
            .popover(isPresented: open, arrowEdge: popoverEdge) { PlaybackPanel().environment(\.colorScheme, .dark) }
            #else
            // On a phone a popover has no room to scroll in, least of all sideways: a sheet that can be pulled up instead.
            .popover(isPresented: sheet, arrowEdge: popoverEdge) {
                PlaybackPanel()
                    .environment(\.colorScheme, .dark)
                    .presentationCompactAdaptation(.sheet)
                    .presentationDragIndicator(.visible)
            }
            #endif
    }
}

/// One main page and a page for each thing you'd change.
private struct PlaybackPanel: View {
    enum Page: String { case main, speed, quality, audio, subtitles, findSubtitles, sleep, skipping, shuffle }
    /// A phone held sideways: the list at the left stays, with the page you chose beside it.
    var wide = false
    /// Fingers need more than a pointer does.
    private let big = Platform.isTouch
    /// It comes up from below where there's no room for a panel at the button.
    private let sheet = Platform.isPhone
    private var words: CGFloat { big ? 15 : 13 }
    private var line: CGFloat { big ? 44 : 34 }
    /// How tall the main page is: as a sheet it comes up just far enough to show all of it.
    @State private var mainHeight: CGFloat?
    private var player: PlayerModel { .shared }
    @Bindable private var chrome = PlayerChrome.shared
    @AppStorage("autoplayNext") private var autoplay = true
    @AppStorage("introSkip") private var introSkip = PlaybackPrefs.introSkip
    @AppStorage("recapSkip") private var recapSkip = PlaybackPrefs.recapSkip
    @AppStorage("creditsSkip") private var creditsSkip = PlaybackPrefs.creditsSkip
    @AppStorage("ambient") private var ambient = true
    @State private var page = Page.main
    @State private var now = Date()
    // Finding subtitles through the server.
    @State private var findLanguage: String?
    @State private var offers: [SubtitleOffer]?
    @State private var findError: String?
    @State private var fetching: String?
    /// The page's own height: the panel glides to it, instead of jumping as one page leaves and the other comes.
    @State private var height: CGFloat?
    /// What stays above the list: the sheet's grip on a phone, and the way back.
    private var top: CGFloat { (sheet && !wide ? 24 : 0) + (page == .main ? 0 : 44) }

    var body: some View {
        content
            .animation(.smooth(duration: 0.25), value: page)
            .onAppear { if let start = chrome.panelStart.flatMap(Page.init) { page = start }; chrome.panelStart = nil }
            .onChange(of: chrome.panelStart) { _, to in if let to = to.flatMap(Page.init) { page = to; chrome.panelStart = nil } }
            .task { while !Task.isCancelled { now = Date(); try? await Task.sleep(for: .seconds(1)) } }
    }

    @ViewBuilder private var content: some View {
        #if os(iOS)
        if wide {
            HStack(spacing: 0) {
                ScrollView { links.padding(12) }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).frame(width: 292)
                pages.padding(.leading, -12)
            }
            .frame(maxWidth: 624)
            .foregroundStyle(.white)
            .modifier(SidePanel())
        } else if sheet {
            pages
                .presentationDetents(mainHeight.map { [.height($0 + 24), .large] } ?? [.medium, .large])
                .presentationBackground(SidePanel.dark)
        } else { pages }
        #else
        pages
        #endif
    }

    private var pages: some View {
        ScrollView {
            // Over each other while they swap, never one under the other.
            ZStack(alignment: .top) {
                switch page {
                case .main: main.transition(Self.swap)
                default: subpage.transition(Self.swap)
                }
            }
            .padding(12)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                if page == .main, mainHeight == nil { mainHeight = new }
                if height == nil { height = new } else { withAnimation(.smooth(duration: 0.28)) { height = new } }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.top, top, for: .scrollContent)
        // The rows dissolve on their way up under it: cut off straight, they and their card ended in the middle of a letter.
        .mask {
            VStack(spacing: 0) {
                Color.clear.frame(height: max(0, top - 14))
                LinearGradient(gradient: .eased(.black, [(0, 0), (1, 1)]), startPoint: .top, endPoint: .bottom).frame(height: top > 0 ? 24 : 0)
                Color.black
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) { if page != .main { back.transition(Self.swap) } }
        #if os(macOS)
        // Only with more than fits: while the panel glided to a page's height, a bar flashed up at the side.
        .scrollIndicators((height ?? 0) + top > 540 ? .automatic : .never)
        .frame(width: 310)
        .frame(height: height.map { min(540, $0 + top) })
        .fixedSize(horizontal: false, vertical: height == nil)
        #else
        // As a sheet it takes the width it's given, but no wider than reads well; in a popover (iPad) it keeps its own, as tall as its page.
        .frame(maxWidth: 520)
        .frame(minWidth: 310, idealWidth: 370, idealHeight: height.map { min(640, $0 + top) } ?? 600)
        #endif
    }

    /// One page is gone before the other comes: faded over each other, the lines of both could be read at once.
    /// In place, without sliding in from a side.
    private static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.08)), removal: .opacity.animation(.easeOut(duration: 0.09)))

    // MARK: The main page

    @ViewBuilder private var main: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !wide { links }
            switches
            if wide { note(player.qualityNote) }
        }
    }

    private var links: some View {
            card {
                link(L("Speed"), symbol: "gauge.with.dots.needle.67percent", value: speedLabel(player.speed), to: .speed)
                divider
                link(L("Quality"), symbol: "dial.high", value: player.modeLabel, to: .quality)
                // Always there, so you know what you hear; with one track it only tells which.
                if let audio = player.audio ?? player.audioTracks.first {
                    divider
                    link(L("Audio"), symbol: "waveform", value: player.audioTracks.count > 1 ? audio.languageName : audio.languageName + " · " + L("Only One"), to: .audio)
                }
                divider
                link(L("Subtitles"), symbol: player.subtitle == nil ? "captions.bubble" : "captions.bubble.fill", value: player.subtitle?.menuTitle ?? L("Off"), to: .subtitles)
                divider
                link(L("Sleep Timer"), symbol: "moon.zzz", value: sleepLabel, to: .sleep)
                divider
                link(L("Skipping"), symbol: "forward", value: skipLabel, to: .skipping)
                if canShuffle {
                    divider
                    link(L("Shuffle"), symbol: "shuffle", value: shuffleLabel, to: .shuffle)
                }
            }
    }

    private var switches: some View {
            card {
                if player.item?.kind == .episode || player.shuffle != nil {
                    toggle(player.item?.kind == .episode ? L("Autoplay Next Episode") : L("Autoplay Next"), symbol: "play.square.stack", isOn: $autoplay)
                    divider
                }
                toggle(L("Ambient Light in the Bars"), symbol: "light.max", isOn: $ambient)
                divider
                toggle(L("Fill the Screen"), symbol: "arrow.up.left.and.arrow.down.right", isOn: $chrome.fills)
                divider
                toggle(L("Playback Details"), symbol: "info.circle", isOn: Binding(get: { player.showsStats }, set: { v in withAnimation(.smooth(duration: 0.25)) { player.showsStats = v } }))
            }
    }

    // MARK: The pages behind it

    /// Always in reach, however long the list below it.
    private var back: some View {
        Button { Haptics.pick(); page = page == .findSubtitles ? .subtitles : .main } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: big ? 14 : 12, weight: .semibold))
                Text(title(of: page)).font(.system(size: big ? 16 : 14, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(height: big ? 40 : 32).contentShape(Rectangle())
        }
        .buttonStyle(PanelRow())
        .accessibilityLabel("Back")
        .padding(.horizontal, 12).padding(.top, sheet && !wide ? 24 : big ? 8 : 12)
    }

    @ViewBuilder private var subpage: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch page {
            case .speed:
                card {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4] as [Float], id: \.self) { s in
                        option(s == 1 ? L("Normal") : speedLabel(s), on: player.speed == s) { player.speed = s; page = .main }
                    }
                }
                note(L("The voices keep their pitch at every speed."))
            case .quality:
                card {
                    if player.convertible { option(L("Automatic"), detail: L("The best the connection carries"), on: player.quality == .automatic) { player.setQuality(.automatic); page = .main } }
                    if player.hasOriginal {
                        option(L("Original"), detail: player.media?.bitrate.map { QualityMode.described($0) }, on: player.quality == .original) { player.setQuality(.original); page = .main }
                    }
                    ForEach(QualityMode.limits.filter { player.convertible && Double($0) < Double(player.media?.bitrate ?? 100_000) * 1.1 }, id: \.self) { kbps in
                        option(QualityMode.feel(kbps), detail: L("Up to \(Rung.rate(kbps)) · \(QualityMode.perHour(kbps))"), on: player.quality == .limit(kbps: kbps)) { player.setQuality(.limit(kbps: kbps)); page = .main }
                    }
                }
                note(player.qualityNote)
                if !player.copies.isEmpty, let playing = player.item {
                    heading(L("Server")).padding(.top, 4)
                    card {
                        ForEach(([playing] + player.copies).sorted { LibraryStore.shared.order(of: $0.server) < LibraryStore.shared.order(of: $1.server) }) { one in
                            option(LibraryStore.shared.server(one.server)?.name ?? L("Server"), detail: one.media.first?.label, on: one.id == playing.id) { if one.id != playing.id { player.change(to: one); page = .main } }
                        }
                    }
                }
            case .audio:
                card {
                    ForEach(player.audioTracks) { track in option(track.menuTitle, on: track.id == player.audio?.id) { player.select(audio: track); page = .main } }
                    ForEach(player.elsewhere(.audio)) { one in option(one.stream.languageName, detail: L("From \(one.place)"), on: false) { player.select(one); page = .main } }
                }
                if player.audioTracks.count < 2, player.elsewhere(.audio).isEmpty { note(L("This file has only the one audio track.")) }
                else { note(L("Switching goes on from the same moment, the sound easing over.")) }
            case .subtitles:
                card {
                    option(L("Off"), on: player.subtitle == nil) { player.select(subtitle: nil) }
                    ForEach(player.subtitleTracks) { track in option(track.menuTitle, on: track.id == player.subtitle?.id) { player.select(subtitle: track) } }
                    ForEach(player.elsewhere(.subtitle)) { one in option(one.stream.languageName, detail: L("From \(one.place)"), on: false) { player.select(one) } }
                }
                card { link(L("Find Subtitles"), symbol: "magnifyingglass", value: player.subtitleTracks.isEmpty ? L("None in the File") : "", to: .findSubtitles) }
                if player.subtitle != nil {
                    heading(L("Look and Timing")).padding(.top, 4)
                    card {
                        HStack {
                            Text("Size").font(.system(size: words))
                            Spacer()
                            Picker("", selection: Binding(get: { player.subtitleSize }, set: { player.subtitleSize = $0 })) {
                                Text("S").tag(0.8); Text("M").tag(1.0); Text("L").tag(1.25); Text("XL").tag(1.5)
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 150)
                        }
                        .padding(.horizontal, 10).frame(height: line + 4)
                        divider
                        HStack {
                            Text("Delay").font(.system(size: words))
                            Spacer()
                            Stepper(String(format: "%+.1f s", player.subtitleDelay), value: Binding(get: { player.subtitleDelay }, set: { player.subtitleDelay = $0 }), in: -30...30, step: 0.1)
                                .font(.system(size: 12.5)).monospacedDigit()
                        }
                        .padding(.horizontal, 10).frame(height: line + 4)
                        if player.burned == nil {
                            divider
                            VoiceMatchRow()
                        }
                    }
                    note(L("Later if the words come before the voices.") + (Keys.label("subtitles").map { " " + L("\($0) goes on to the next subtitles.") } ?? ""))
                }
            case .findSubtitles:
                finder
            case .sleep:
                card {
                    option(L("Off"), on: player.sleep == .off) { player.sleep = .off; page = .main }
                    option(player.item?.kind == .episode ? L("After This Episode") : L("At the End"), on: player.sleep == .afterThis) { player.sleep = .afterThis; player.notice = L("Stops at the end."); page = .main }
                    if let ends = player.chapterEnds {
                        option(L("At the End of This Chapter"), on: player.sleep == .atTime(ends.this)) { player.sleep = .atTime(ends.this); player.notice = L("Pauses when this chapter ends."); page = .main }
                        if let next = ends.next { option(L("After One More Chapter"), on: player.sleep == .atTime(next)) { player.sleep = .atTime(next); player.notice = L("Pauses after the next chapter."); page = .main } }
                        if let third = ends.third { option(L("After Three More Chapters"), on: player.sleep == .atTime(third)) { player.sleep = .atTime(third); player.notice = L("Pauses after three more chapters."); page = .main } }
                    }
                    ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                        option(L("In \(minutes) Minutes"), on: false) {
                            player.sleep = .at(Date().addingTimeInterval(Double(minutes) * 60)); player.notice = L("Pauses in \(minutes) minutes."); page = .main
                        }
                    }
                }
                switch player.sleep {
                case .at, .atTime: note(L("Pauses in \(sleepRest).")).monospacedDigit()
                default: EmptyView()
                }
            case .skipping:
                heading(L("Intros"))
                card { ForEach(SkipMode.allCases) { m in option(m.title, on: introSkip == m) { introSkip = m } } }
                heading(L("Recaps")).padding(.top, 4)
                card { ForEach(SkipMode.allCases) { m in option(m.title, on: recapSkip == m) { recapSkip = m } } }
                heading(L("Credits")).padding(.top, 4)
                card { ForEach(SkipMode.allCases) { m in option(m.title, on: creditsSkip == m) { creditsSkip = m } } }
            case .shuffle:
                let now = player.shuffle
                card {
                    option(L("Off"), on: now == nil) { player.change(shuffle: nil); page = .main }
                    // Whatever it was started with: a library, a collection, a show.
                    if let one = now ?? player.pausedShuffle, one.scope == .other || one.onlyUnwatched {
                        option(one.title, detail: one.onlyUnwatched ? L("Only what you haven’t seen") : Shuffle.counted(one.pool), on: now != nil) { if now == nil { player.change(shuffle: one) }; page = .main }
                    }
                    if let item = player.item, item.kind == .episode, player.episodes.count > 1 {
                        ForEach(choices(item), id: \.title) { one in
                            option(one.title, detail: one.detail, on: now != nil && now?.scope == one.scope && now?.onlyUnwatched == one.onlyNew) {
                                player.change(shuffle: Shuffle(title: one.scope == .show ? item.showName : one.title, scope: one.scope, onlyUnwatched: one.onlyNew, pool: one.pool)); page = .main
                            }
                        }
                    }
                }
                note(L("Next, and what plays by itself after this, is a random one. Nothing comes twice until everything has been on.") + (player.item.map(Order.isSpecial) == false && player.episodes.contains(where: Order.isSpecial) ? " " + L("Specials stay out of it.") : ""))
            case .main: EmptyView()
            }
        }
    }

    // MARK: Shuffle

    private var canShuffle: Bool { player.shuffle != nil || player.pausedShuffle != nil || player.item?.kind == .episode && player.episodes.count > 1 }
    private var shuffleLabel: String {
        guard let shuffle = player.shuffle else { return L("Off") }
        return shuffle.onlyUnwatched ? L("Only Unwatched") : shuffle.scope == .show ? L("All Episodes") : shuffle.title
    }
    private struct Choice { let title: String, detail: String, scope: Shuffle.Scope, onlyNew: Bool, pool: [Item] }
    private func choices(_ item: Item) -> [Choice] {
        let all = player.episodes.map(LibraryStore.shared.fresh), line = Order.line(of: item, in: all)
        func count(_ n: Int) -> String { L(n, "\(n) episode", "\(n) episodes") }
        if Order.isSpecial(item) { return line.count > 1 ? [Choice(title: L("Specials"), detail: count(line.count), scope: .season, onlyNew: false, pool: line)] : [] }
        let season = line.filter { $0.parentIndex == item.parentIndex }, new = line.filter { !$0.isWatched }
        var found = [Choice(title: L("All Episodes"), detail: count(line.count), scope: .show, onlyNew: false, pool: line)]
        if season.count > 1, season.count < line.count { found.append(Choice(title: Item.season(item.parentIndex ?? 1), detail: count(season.count), scope: .season, onlyNew: false, pool: season)) }
        if new.count > 1, new.count < line.count, player.shuffle?.onlyUnwatched != true, player.pausedShuffle?.onlyUnwatched != true { found.append(Choice(title: L("Only Unwatched"), detail: L("\(count(new.count)), each once"), scope: .show, onlyNew: true, pool: new)) }
        return found
    }

    // MARK: Words

    private func title(of page: Page) -> String {
        switch page {
        case .main: L("Settings")
        case .speed: L("Speed")
        case .quality: L("Quality")
        case .audio: L("Audio")
        case .subtitles: L("Subtitles")
        case .findSubtitles: L("Find Subtitles")
        case .sleep: L("Sleep Timer")
        case .skipping: L("Skipping")
        case .shuffle: L("Shuffle")
        }
    }

    private func speedLabel(_ speed: Float) -> String { speed == 1 ? L("Normal") : String(format: "%g×", speed) }

    private var sleepLabel: String {
        switch player.sleep {
        case .off: L("Off")
        case .afterThis: L("At the End")
        case .at, .atTime: L("In \(sleepRest)")
        }
    }
    private var sleepRest: String {
        switch player.sleep {
        case .at(let when): max(0, when.timeIntervalSince(now)).clock
        case .atTime(let end): max(0, end - player.time).clock
        default: ""
        }
    }

    private var skipLabel: String {
        introSkip == creditsSkip && introSkip == recapSkip ? (introSkip == .automatic ? L("Automatically") : introSkip == .button ? L("Button") : L("Off")) : L("Intros: \(introSkip.short)")
    }

    // MARK: Pieces

    private var divider: some View { PanelDivider() }

    // MARK: Finding subtitles

    /// The languages offered first: the one showing, the ones you understand, the one spoken.
    private var findLanguages: [String] {
        var seen: [String] = []
        for raw in [player.subtitle?.language] + LanguagePrefs.current.spoken.map(Optional.some) + [player.audio?.language] {
            if let code = Languages.canonical(raw), !seen.contains(code) { seen.append(code) }
        }
        if let chosen = findLanguage, !seen.contains(chosen) { seen.append(chosen) }
        return Array(seen.prefix(6))
    }

    private var finder: some View {
        let language = findLanguage ?? findLanguages.first ?? "en"
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(findLanguages, id: \.self) { code in
                        let on = code == language
                        Button { Haptics.pick(); findLanguage = code } label: {
                            Text(Languages.name(code) ?? code).font(.system(size: 12, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 10).frame(height: 26)
                                .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.1)), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(FeltButton())
                    }
                    Menu {
                        ForEach(Languages.choices, id: \.self) { code in Button(Languages.name(code) ?? code) { findLanguage = code } }
                    } label: {
                        Text("Other…").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10).frame(height: 26).background(.white.opacity(0.1), in: .capsule)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }
            }
            if let findError {
                card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(findError).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") { Task { await search(language) } }.buttonStyle(FeltButton()).font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let offers {
                if offers.isEmpty {
                    note(L("Nothing found in \(Languages.name(language) ?? language). The server looks through the subtitle providers it’s set up with (on Plex: Settings › Agents, OpenSubtitles)."))
                } else {
                    card {
                        ForEach(Array(offers.prefix(40).enumerated()), id: \.element.id) { i, offer in
                            if i > 0 { divider }
                            offerRow(offer)
                        }
                    }
                    note(L("Fetched to the server and kept beside the file, so it’s there next time and on every device."))
                }
            } else {
                card {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Asking the subtitle providers…").font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.7))
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                }
            }
        }
        .task(id: language) { await search(language) }
    }

    private func search(_ language: String) async {
        withAnimation(.smooth(duration: 0.2)) { offers = nil; findError = nil }
        do {
            let found = try await player.findSubtitles(language: language)
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { offers = found }
        } catch {
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { findError = L("The server couldn’t search just now. \(error.localizedDescription)") }
        }
    }

    private func offerRow(_ offer: SubtitleOffer) -> some View {
        let busy = fetching == offer.id
        var bits: [String] = []
        if offer.exact { bits.append(L("Made for this file")) } else if let score = offer.score { bits.append(L("\(Int(score.rounded()))% match")) }
        if let provider = offer.provider { bits.append(provider) }
        if let downloads = offer.downloads, downloads > 0 { bits.append(L("\(downloads.formatted(.number.notation(.compactName))) downloads")) }
        if offer.hearingImpaired { bits.append("SDH") }
        if offer.forced { bits.append(L("Forced")) }
        if offer.machine { bits.append(L("Machine translated")) }
        return Button {
            guard fetching == nil else { return }
            Haptics.tap()
            fetching = offer.id
            Task {
                do {
                    try await player.fetch(offer)
                    player.notice = L("Subtitles added.")
                    page = .subtitles
                } catch {
                    withAnimation(.smooth(duration: 0.25)) { findError = error.localizedDescription }
                }
                fetching = nil
            }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                ZStack {
                    if busy { ProgressView().controlSize(.mini) }
                    else { Image(systemName: offer.exact ? "checkmark.seal.fill" : "arrow.down.circle").font(.system(size: 13)).foregroundStyle(.white.opacity(offer.exact ? 0.9 : 0.6)) }
                }
                .frame(width: 24, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(offer.title).font(.system(size: 12.5)).lineLimit(2).multilineTextAlignment(.leading)
                    if !bits.isEmpty { Text(bits.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(PanelRow())
        .disabled(fetching != nil && !busy)
        .opacity(fetching != nil && !busy ? 0.5 : 1)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: big ? 13 : 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: big ? 13 : 11.5)).foregroundStyle(.white.opacity(0.5)).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .padding(3)
            .background(.white.opacity(0.07), in: .rect(cornerRadius: 11, style: .continuous))
    }

    private func link(_ title: String, symbol: String, value: String, to target: Page) -> some View {
        // Beside the list, the one that's open stays lit; once more, and it closes.
        let lit = wide && (page == target || page == .findSubtitles && target == .subtitles)
        return Button { Haptics.pick(); page = lit ? .main : target } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: words)).foregroundStyle(.white.opacity(0.7)).frame(width: big ? 28 : 24)
                Text(title).font(.system(size: words)).foregroundStyle(.white).layoutPriority(1)
                Spacer(minLength: 8)
                Text(value).font(.system(size: big ? 14 : 12.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
            }
            .padding(.horizontal, 7).frame(height: line).contentShape(Rectangle())
            .background(.white.opacity(lit ? 0.12 : 0), in: .rect(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PanelRow())
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    private func toggle(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: words)).foregroundStyle(.white.opacity(0.7)).frame(width: big ? 28 : 24)
            Text(title).font(.system(size: words)).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(AccentSwitch()).controlSize(.mini)
        }
        .padding(.horizontal, 7).frame(height: line)
    }

    private func option(_ title: String, detail: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.pick(); action() } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(on ? 1 : 0).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: words, weight: on ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.system(size: big ? 12.5 : 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, big ? 12 : 8).contentShape(Rectangle())
        }
        .buttonStyle(PanelRow())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A row in the settings panel: lights up under the pointer, dims while pressed.
private struct PanelRow: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Lit(configuration: configuration) }

    private struct Lit: View {
        let configuration: Configuration
        @State private var hovering = false
        @State private var place = CGRect.zero
        private var lit: Bool { hovering || configuration.isPressed }
        var body: some View {
            configuration.label
                .foregroundStyle(.white)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(configuration.isPressed ? 0.14 : hovering ? 0.08 : 0)))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place = $0; if lit { PanelHover.shared.place = $0 } }
                .onHover { inside in withAnimation(.easeOut(duration: inside ? 0.1 : 0.2)) { hovering = inside } }
                .onChange(of: PlayerChrome.shared.pretendHover) { _, y in if let y { withAnimation(.easeOut(duration: 0.1)) { hovering = place.minY < y && y < place.maxY } } }
                .onChange(of: lit) { _, on in
                    let hover = PanelHover.shared
                    withAnimation(.easeOut(duration: on ? 0.1 : 0.2)) { if on { hover.place = place } else if hover.place == place { hover.place = nil } }
                }
                .onDisappear { if PanelHover.shared.place == place { PanelHover.shared.place = nil } }
        }
    }
}

/// Which row of the panel is lit up: the lines right above and below it fade out, instead of running along its edge.
@MainActor @Observable private final class PanelHover {
    static let shared = PanelHover()
    var place: CGRect?
}
private struct PanelDivider: View {
    @State private var y: CGFloat = -1
    private var touches: Bool { PanelHover.shared.place.map { abs($0.minY - y) < 4 || abs($0.maxY - y) < 4 } ?? false }
    var body: some View {
        Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.leading, 40)
            .opacity(touches ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midY } action: { y = $0 }
    }
}

extension PlayerModel {
    /// How the picture gets here, and how fast the line is.
    var qualityNote: String {
        let how = switch mode {
        case .direct: L("Playing the original file.")
        case .converted(let rung) where rung.copies: L("The server won’t hand out the file, so it sends the original repackaged: the same picture and sound.")
        case .converted(let rung): cannotDecode ? L("The server converts to \(rung.label) because this device can’t decode the original.")
            : fileRefused ? L("The server converts to \(rung.label) because it won’t hand out the file.") : L("The server converts to \(rung.label).")
        }
        return how + " " + (stats.throughput.map { L("Connection \(Rung.rate(Int($0 / 1000))).") } ?? L("Connection not measured yet."))
    }
}

extension SkipMode {
    var short: String { self == .automatic ? L("Automatically") : self == .button ? L("Button") : L("Off") }
}

private struct Chip: View {
    let title: String, on: Bool, action: () -> Void
    var body: some View {
        Button { Haptics.pick(); action() } label: {
            Text(title).font(.system(size: 12, weight: on ? .bold : .medium)).monospacedDigit()
                .foregroundStyle(on ? .black : .white)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.08)), in: .capsule)
                .contentShape(Capsule())
        }
        .buttonStyle(FeltButton())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Opens and closes a drawer over the bar.
/// An icon that's filled while what it opens is open. The filled one fades in over the outline, in place: nothing shrinks or jumps.
private struct FillingIcon: View {
    let symbol: String, filled: Bool
    var body: some View {
        Image(systemName: symbol).opacity(filled ? 0 : 1)
            .overlay { Image(systemName: symbol + ".fill").opacity(filled ? 1 : 0) }
            .animation(.easeInOut(duration: 0.2), value: filled)
    }
}

private struct DrawerButton: View {
    let kind: PlayerChrome.Drawer, symbol: String, title: String
    private var chrome: PlayerChrome { .shared }
    var body: some View {
        let open = chrome.drawer == kind
        Button { Haptics.tap(); chrome.drawer = open ? nil : kind } label: {
            FillingIcon(symbol: symbol, filled: open).font(.system(size: 15)).frame(width: 34, height: 40)
        }
        .buttonStyle(BarButton()).help(title, key: kind == .chapters ? "chapters" : "episodes").accessibilityLabel(title).accessibilityAddTraits(open ? .isSelected : [])
    }
}

/// Pictures in a row over the bar, the one you're at in the middle. Clicking one goes there.
private struct PlayerDrawer: View {
    let kind: PlayerChrome.Drawer
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }

    private var seasons: [Int] {
        var seen: [Int] = []
        for episode in player.episodes { if let n = episode.parentIndex, !seen.contains(n) { seen.append(n) } }
        // Specials are extras, not the story: after the seasons, set a little apart.
        return seen.filter { $0 != 0 } + seen.filter { $0 == 0 }
    }
    /// How tall a drawer stands, for what has to keep clear of it.
    static let height: CGFloat = 10 + 26 + 8 + strip + 14
    /// A picture (94.5) and its line of text under it: no more, or an empty band was left below the titles.
    static let strip: CGFloat = 94.5 + 5 + 17
    private var shownSeason: Int? { chrome.season ?? player.item?.parentIndex ?? seasons.first }
    private var shownEpisodes: [Item] {
        guard seasons.count > 1, let shown = shownSeason else { return player.episodes }
        return player.episodes.filter { $0.parentIndex == shown }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(kind == .chapters ? "Chapters" : "Episodes").font(.system(size: 13, weight: .semibold))
                if kind == .episodes, seasons.count > 1 {
                    SeasonChips(seasons: seasons, shown: shownSeason) { n in
                        Haptics.pick(); withAnimation(.smooth(duration: 0.25)) { chrome.season = n }
                    }
                }
                Spacer(minLength: 0)
                Button { chrome.drawer = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26) }
                    .buttonStyle(BarButton()).accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
            // Each season is a strip of its own, already at the right place when it fades in: one strip for all slid and scrolled at every change.
            ZStack {
                DrawerStrip(start: startID, centered: startID == currentID) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        switch kind {
                        case .chapters:
                            ForEach(Array(player.chapters.enumerated()), id: \.offset) { i, chapter in
                                tile(id: "c\(i)", title: chapter.title.isEmpty ? L("Chapter \(i + 1)") : chapter.title, detail: chapter.start.clock, image: chapter.thumb.flatMap { player.item?.image($0, wide: true) }, still: player.previews?.image(at: chapter.start + 2), progress: nil, watched: false, current: player.currentChapter == chapter) {
                                    player.jump(to: chapter.start, remember: true)
                                }
                            }
                        case .episodes:
                            ForEach(shownEpisodes) { episode in
                                let fresh = LibraryStore.shared.fresh(episode)
                                let playing = episode.ratingKey == player.item?.ratingKey
                                tile(id: episode.ratingKey, title: fresh.title, detail: fresh.episodeLabel ?? "", image: fresh.stillImage, fallback: fresh.stillFallback, still: nil,
                                     progress: playing ? player.progress : fresh.isTicked ? nil : fresh.progress, watched: !playing && fresh.isTicked, current: playing) {
                                    guard episode.ratingKey != player.item?.ratingKey else { return }
                                    chrome.drawer = nil
                                    // Picked from the same show, a shuffle goes on after it.
                                    player.play(fresh, goesOn: true)
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .id(shownSeason)
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.08)), removal: .opacity.animation(.easeOut(duration: 0.09))))
            }
            .frame(height: Self.strip)
            // Pictures cut off at the sides fade out instead of ending at a hard edge.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                }
            }
        }
        .padding(.top, 10).padding(.bottom, 14)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 1180)
        .padding(.horizontal, 20)
    }

    /// Where a strip opens: at what's playing; another season at its first episode you haven't seen, or its start.
    private var startID: String {
        guard kind == .episodes, !shownEpisodes.contains(where: { $0.ratingKey == currentID }) else { return currentID }
        return (shownEpisodes.first { !LibraryStore.shared.fresh($0).isWatched } ?? shownEpisodes.first)?.ratingKey ?? currentID
    }

    private var currentID: String {
        switch kind {
        case .chapters: "c\(player.chapters.lastIndex { $0.start <= player.time + 0.25 } ?? 0)"
        case .episodes: player.item?.ratingKey ?? ""
        }
    }

    private func tile(id: String, title: String, detail: String, image: String?, fallback: String? = nil, still: CGImage?, progress: Double?, watched: Bool, current: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    if let still { Image(decorative: still, scale: 1).resizable().aspectRatio(16 / 9, contentMode: .fill) }
                    else { Artwork(path: image, pixels: 400, shape: .rounded(0), symbol: "play.rectangle", aspect: 16 / 9, fallback: fallback) }
                }
                .frame(width: 168, height: 94.5)
                .clipShape(.rect(cornerRadius: 9, style: .continuous))
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        Capsule().fill(.black.opacity(0.45)).frame(height: 3)
                            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: max(3, 152 * progress), height: 3) }
                            .padding(.horizontal, 8).padding(.bottom, 6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if watched {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                            .frame(width: 18, height: 18).background(.black.opacity(0.5), in: .circle)
                            .padding(6).accessibilityLabel("Watched")
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white, lineWidth: current ? 2 : 0) }
                Text(detail.isEmpty ? title : "\(detail) · \(title)").font(.system(size: 11.5, weight: current ? .semibold : .regular)).foregroundStyle(.white.opacity(current ? 1 : 0.8)).lineLimit(1).frame(width: 168, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        .id(id)
    }
}

/// The seasons over the episodes drawer. However many there are they scroll inside the drawer, fading out at
/// the edges before the close button, and the chosen one is always brought into view.
private struct SeasonChips: View {
    let seasons: [Int]
    let shown: Int?
    let choose: (Int) -> Void

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(seasons, id: \.self) { n in
                        if n == 0, seasons.count > 1 {
                            Capsule().fill(.white.opacity(0.18)).frame(width: 1, height: 14).padding(.horizontal, 5)
                        }
                        chip(n)
                    }
                }
                .padding(.horizontal, 10)
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 10)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                }
            }
            .padding(.horizontal, -10)
            .onAppear { if let shown { reader.scrollTo(shown, anchor: .center) } }
            .onChange(of: shown) { _, now in if let now { withAnimation(.smooth(duration: 0.3)) { reader.scrollTo(now, anchor: .center) } } }
        }
        .frame(height: 26)
    }

    private func chip(_ n: Int) -> some View {
        let on = n == shown
        let special = n == 0
        return Button { choose(n) } label: {
            HStack(spacing: 5) {
                if special { Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold)) }
                Text(Item.season(n))
            }
            .font(.system(size: 12, weight: on ? .semibold : .medium))
            .foregroundStyle(on ? .black : .white.opacity(special ? 0.62 : 0.8))
            .padding(.horizontal, 11).frame(height: 26)
            // Specials stand a shade apart: a fainter fill with a thin line round it, and a warmer white when chosen.
            .background(on ? AnyShapeStyle(special ? Color(white: 0.86) : .white) : AnyShapeStyle(.white.opacity(special ? 0.04 : 0.1)), in: .capsule)
            .overlay { if special, !on { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1) } }
            .contentShape(.capsule)
        }
        .buttonStyle(FeltButton())
        .id(n)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct DrawerStrip<Content: View>: View {
    let start: String
    let centered: Bool
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition(idType: String.self)

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { content }
            .scrollPosition($position, anchor: centered ? .center : .leading)
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .onAppear { position.scrollTo(id: start, anchor: centered ? .center : .leading) }
    }
}

/// What's playing, who's in it and where you are in it. Plex doesn't know who is on screen at a moment, so the people are the episode's.
/// What a panel beside the picture lies on. Glass, but on a phone plain dark: there the panel is most of the screen, and
/// glass took on the colour of whatever was behind it.
private struct SidePanel: ViewModifier {
    static let dark = Color(white: 0.11)
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if Platform.isPhone {
            content.clipShape(shape).background(Self.dark, in: shape).overlay { shape.strokeBorder(.white.opacity(0.08)) }
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

private struct InsightsPanel: View {
    private var player: PlayerModel { .shared }
    @State private var showCast: [Person] = []

    var body: some View {
        let item = player.item
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let item {
                    VStack(alignment: .leading, spacing: 4) {
                        if item.kind == .episode {
                            Button { leave { Navigator.shared.openShow(of: item) } } label: {
                                Text(item.showName).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                            }
                            .buttonStyle(TitleLink()).help("Go to the show")
                        }
                        Button { leave { Navigator.shared.open(item) } } label: {
                            Text(item.title).font(.system(size: 18, weight: .bold)).lineLimit(3).multilineTextAlignment(.leading)
                        }
                        .buttonStyle(TitleLink()).help(item.kind == .episode ? "Go to the episode" : "Go to its page")
                        Text(facts(item)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                    }
                    .padding(.trailing, Platform.isPhone ? 34 : 0)
                    if let chapter = player.currentChapter, player.chapters.count > 1 {
                        info(L("Now"), chapter.title.isEmpty ? L("Chapter \((player.chapters.firstIndex(of: chapter) ?? 0) + 1)") : chapter.title)
                    }
                    if let coming = coming { info(L("Coming Up"), coming) }
                    if let summary = item.summary, !summary.isEmpty {
                        Text(summary).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.85)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    }
                    let people = cast(item)
                    if !people.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(item.kind == .episode ? "In This Episode" : "Cast").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                            ForEach(people.prefix(24)) { person in
                                Button { leave { Navigator.shared.open(.person(person, server: item.server)) } } label: { HStack(spacing: 10) {
                                    Artwork(path: person.thumb.map { $0.hasPrefix("http") ? $0 : (item.server ?? "") + "|" + $0 + "#square" }, pixels: 120, shape: .circle, symbol: "person.fill", aspect: 1)
                                        .frame(width: 38, height: 38)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(person.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                        if let role = person.role, !role.isEmpty { Text(role).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle()) }
                                .buttonStyle(TitleLink())
                                .help("See what else \(person.name) is in")
                            }
                        }
                    }
                    if !item.directors.isEmpty { info(L("Directed by"), item.directors.joined(separator: ", ")) }
                    if !item.writers.isEmpty { info(L("Written by"), item.writers.prefix(4).joined(separator: ", ")) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: Platform.isPhone ? 340 : 300)
        .modifier(SidePanel())
        // Over the buttons on a phone, so it closes itself.
        .overlay(alignment: .topTrailing) {
            if Platform.isPhone {
                Button { withAnimation(.smooth(duration: 0.28)) { PlayerChrome.shared.insights = false } } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 30, height: 30).background(.white.opacity(0.12), in: .circle)
                }
                .buttonStyle(FeltButton()).padding(10).accessibilityLabel("Close")
            }
        }
        .foregroundStyle(.white)
        .task(id: item?.id) {
            showCast = []
            guard let item, item.kind == .episode, let show = item.showID, let client = LibraryStore.shared.client(for: item) else { return }
            showCast = (try? await client.item(show))?.cast ?? []
        }
    }

    /// Off to a page, with the picture going on in the mini player meanwhile; the panel closes behind it.
    private func leave(_ go: () -> Void) {
        withAnimation(.smooth(duration: 0.4)) { PlayerChrome.shared.insights = false; player.isMini = true }
        go()
    }

    private func cast(_ item: Item) -> [Person] {
        item.cast + showCast.filter { r in !item.cast.contains { $0.name == r.name } }
    }

    private func facts(_ item: Item) -> String {
        let aired = item.released.flatMap(SortOrder.date).map(PartDate.day)
        return [item.kind == .episode ? item.episodeLabel : nil, aired ?? item.year.map(String.init), item.contentRating, item.seconds > 0 ? item.seconds.spoken : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// The next intro, credits or chapter, and in how long.
    private var coming: String? {
        let t = player.time
        if let scene = player.scenes.first(where: { $0.lowerBound > t }), !player.markers.contains(where: { $0.start > t && $0.start < scene.lowerBound }) { return L("\(player.sceneName) in \(Int(((scene.lowerBound - t) / 60).rounded(.up))) min") }
        if let m = player.markers.filter({ $0.start > t }).min(by: { $0.start < $1.start }) {
            let what = m.kind == .intro ? L("Intro") : m.kind == .credits ? L("Credits") : m.kind == .recap ? L("Recap") : m.kind == .commercial ? L("Ad Break") : L("Preview")
            return L("\(what) in \(Int(((m.start - t) / 60).rounded(.up))) min")
        }
        if let c = player.chapters.first(where: { $0.start > t }), !c.title.isEmpty { return L("\(c.title) in \(Int(((c.start - t) / 60).rounded(.up))) min") }
        return nil
    }

    private func info(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            Text(value).font(.system(size: 13))
        }
    }
}


// MARK: - Mini player

/// Small in a corner, over everything, while you look around the app. Drag it to another corner; double-click (or the arrows) for the full player.
struct MiniPlayer: View {
    private var player: PlayerModel { .shared }
    /// In driven runs from the start: there's no pointer to bring them.
    @State private var shown = AppInfo.isDriven
    /// Where it was when taken hold of, measured from its corner: not zero when it's caught on the way.
    @State private var held: CGSize?
    @State private var drag: CGSize = .zero
    @State private var slide = Slide()
    @AppStorage("miniCorner") private var corner = 3

    /// Gone well before the big one has come in over it, and in its place: two of them at once looked like a leftover.
    static let change = AnyTransition.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)), removal: .opacity.animation(.easeOut(duration: 0.18)))

    static func frame(in size: CGSize, corner: Int) -> CGRect {
        let width: CGFloat = Platform.isPhone ? 236 : 340, height = width * 9 / 16
        let margin: CGFloat = 20, bottom: CGFloat = Platform.isPhone ? 100 : 24
        return CGRect(x: corner % 2 == 0 ? margin : size.width - margin - width, y: corner < 2 ? (Platform.isPhone ? 70 : 64) : size.height - bottom - height, width: width, height: height)
    }

    #if os(macOS)
    private static var isFlying: Bool { Flight.shared.hidesMini }
    /// Clear while it takes over from the big one, whose picture still lies under it.
    private static var backdrop: Color { Flight.shared.phase == .landed ? .clear : .black }
    #else
    private static var isFlying: Bool { false }
    private static var backdrop: Color { .black }
    #endif

    var body: some View {
        GeometryReader { geo in
            let place = Self.frame(in: geo.size, corner: corner)
            let width = place.width, height = place.height, x = place.midX, y = place.midY
            ZStack {
                Self.backdrop
                MiniVideo()
                // Under the buttons, not around them: waiting for a second click (or tap) would hold up each of them.
                Color.clear.contentShape(Rectangle())
                    .modifier(MiniTaps(touch: Platform.hasTouch, expand: expand) { withAnimation(.easeOut(duration: 0.15)) { shown.toggle() } })
                if shown || player.isStarting { controls.opacity(Self.isFlying ? 0 : 1).transition(.opacity) }
                // Paused or played with the space bar: the controls only show under the pointer, so say it briefly.
                else if let sign = PlayerChrome.shared.flash {
                    PlayPauseSign(playing: sign.symbol == "pause.fill", size: 40).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 8)
                        .transition(.scale(scale: 0.6).combined(with: .opacity)).allowsHitTesting(false)
                }
                signs
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(Self.isFlying ? 0 : 0.12), lineWidth: 1) }
            .shadow(color: .black.opacity(Self.isFlying ? 0 : 0.4), radius: 18, y: 8)
            .contentShape(.rect(cornerRadius: 14))
            #if os(macOS)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                if AppInfo.isDriven { print("MINI at \($0), expected \(Flight.shared.mini)") }
                if Flight.shared.phase != .up { Flight.shared.mini = $0 }
            }
            // Once the picture has landed the edge and the shadow come softly. The picture itself is there at once, in the very place of the
            // big one: faded in as well, it went dark for a moment and then lit up again.
            .animation(Flight.shared.phase == .landed ? .easeOut(duration: 0.28) : nil, value: Self.isFlying)
            .opacity(Flight.shared.hidesMini || PictureInPicture.shared.isActive ? 0 : 1)
            // The film is in the system's window: an empty black box with a second set of buttons stayed here.
            .allowsHitTesting(!PictureInPicture.shared.isActive)
            #endif
            .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { shown = inside } }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { MiniHover.shared.place($0) }
            .onDisappear { MiniHover.shared.place(nil) }
            #if os(macOS)
            .contextMenu { menu }
            #endif
            .modifier(Sliding(slide: slide, held: held.map { CGSize(width: $0.width + drag.width, height: $0.height + drag.height) }))
            .position(x: x, y: y)
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { g in
                    if held == nil { held = slide.offset(at: .now); slide = Slide() }
                    drag = g.translation
                }
                .onEnded { g in
                    let from = held ?? .zero
                    let now = CGPoint(x: x + from.width + g.translation.width, y: y + from.height + g.translation.height)
                    // Thrown, it goes on a little, but never further than a good part of the window: a quick flick up doesn't end at the other side.
                    func throwing(_ way: CGFloat, _ room: CGFloat) -> CGFloat { min(max(way, -room * 0.35), room * 0.35) }
                    let end = CGPoint(x: now.x + throwing(g.predictedEndTranslation.width - g.translation.width, geo.size.width), y: now.y + throwing(g.predictedEndTranslation.height - g.translation.height, geo.size.height))
                    corner = (end.y < geo.size.height / 2 ? 0 : 2) + (end.x < geo.size.width / 2 ? 0 : 1)
                    let to = Self.frame(in: geo.size, corner: corner)
                    slide = Slide(from: CGSize(width: now.x - to.midX, height: now.y - to.midY), velocity: g.velocity)
                    held = nil; drag = .zero
                    Haptics.drop()
                })
        }
    }

    /// The way into a corner: as fast as it was let go, but never past the corner. Its place is known at any time, so it can be caught on the way without a jump.
    struct Slide: Equatable {
        private var from = CGSize.zero, speed = CGSize.zero, began = Date.distantPast
        private static let pull = 15.0, takes = 0.7
        init() {}
        init(from: CGSize, velocity: CGSize) {
            self.from = from; began = .now
            // Faster than this towards the corner would carry it past; away from it, only a little.
            func fits(_ v: CGFloat, _ at: CGFloat) -> CGFloat {
                let most = abs(at) * Self.pull
                return at > 0 ? min(max(v, -most), 600) : max(min(v, most), -600)
            }
            speed = CGSize(width: fits(velocity.width, from.width), height: fits(velocity.height, from.height))
        }
        var ends: Date { began.addingTimeInterval(Self.takes) }
        func offset(at date: Date) -> CGSize {
            let t = max(date.timeIntervalSince(began), 0)
            guard t < Self.takes else { return .zero }
            let left = exp(-Self.pull * t)
            func at(_ x: CGFloat, _ v: CGFloat) -> CGFloat { (x + (v + x * Self.pull) * t) * left }
            return CGSize(width: at(from.width, speed.width), height: at(from.height, speed.height))
        }
    }

    private struct Sliding: ViewModifier {
        let slide: Slide
        /// In the hand, and how far from its corner.
        let held: CGSize?
        @State private var arrived: Slide?

        func body(content: Content) -> some View {
            TimelineView(.animation(paused: held != nil || arrived == slide || slide.ends < .now)) { line in
                let at = held ?? (arrived == slide ? .zero : slide.offset(at: line.date))
                content.offset(at)
            }
            .task(id: slide) {
                let left = slide.ends.timeIntervalSinceNow
                if left > 0 { try? await Task.sleep(for: .seconds(left + 0.02)) }
                if !Task.isCancelled { arrived = slide }
            }
        }
    }

    /// What the keys did: a jump at the side it went to, under the buttons; the volume at the top.
    @ViewBuilder private var signs: some View {
        let chrome = PlayerChrome.shared
        ZStack {
            if let jump = chrome.jump {
                let back = jump.amount < 0
                JumpSign(amount: abs(jump.amount), back: back, frames: jump.frames, id: jump.id, small: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: back ? .bottomLeading : .bottomTrailing)
                    .padding(.horizontal, 14).padding(.bottom, 20)
                    .id(back)
                    .transition(.asymmetric(insertion: .offset(x: back ? 8 : -8).combined(with: .opacity), removal: .opacity.animation(.easeOut(duration: 0.14))))
            }
            if chrome.volumeShown {
                HStack(spacing: 8) {
                    SpeakerSign(level: player.muted ? 0 : Double(player.volume), size: 12).frame(width: 20)
                    Capsule().fill(.white.opacity(0.3)).frame(width: 80, height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 80 * CGFloat(player.muted ? 0 : player.volume), height: 4) }
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 1.5).shadow(color: .black.opacity(0.5), radius: 6)
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, 16)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }

    private var controls: some View {
        ZStack {
            // Darker at the top and the bottom, where the words are: they read over any picture.
            LinearGradient(stops: [.init(color: .black.opacity(0.62), location: 0), .init(color: .black.opacity(0.28), location: 0.4),
                                   .init(color: .black.opacity(0.28), location: 0.62), .init(color: .black.opacity(0.6), location: 1)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            // Big enough to hit, with a thumb too, each a whole square of its own.
            let phone = Platform.isPhone, side: CGFloat = phone ? 48 : 56
            HStack(spacing: phone ? 6 : 12) {
                Button { Haptics.tap(); player.skip(-PlaybackPrefs.skipBack) } label: { Image(systemName: "gobackward.\(Int(PlaybackPrefs.skipBack))").font(.system(size: phone ? 23 : 25)).frame(width: side, height: side).contentShape(Rectangle()) }
                Button { Haptics.tap(); player.togglePlay() } label: { PlayPauseSign(playing: player.isGoing, size: phone ? 36 : 40).frame(width: side + 12, height: side + 12).contentShape(Rectangle()) }
                    .buttonStyle(BarButton(shrinks: false))
                Button { Haptics.tap(); player.skip(PlaybackPrefs.skipAhead) } label: { Image(systemName: "goforward.\(Int(PlaybackPrefs.skipAhead))").font(.system(size: phone ? 23 : 25)).frame(width: side, height: side).contentShape(Rectangle()) }
            }
            .buttonStyle(BarButton())
            VStack {
                HStack {
                    Button { expand() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 15, weight: .semibold)).frame(width: 38, height: 38) }
                        .help(L("Full Player"), key: "miniPlayer")
                    info.frame(maxWidth: .infinity, alignment: .leading)
                    Button { player.close() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).frame(width: 38, height: 38) }
                        .help("Stop and Close")
                }
                .buttonStyle(BarButton())
                Spacer()
                // Where it is, and how much is left.
                HStack {
                    Text(player.time.clock)
                    Spacer()
                    Text("-" + player.remaining.clock)
                }
                .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.5), radius: 3)
                .padding(.horizontal, 12).padding(.bottom, 1).allowsHitTesting(false)
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                    .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(.white).frame(width: g.size.width * player.progress) } }
                    .padding(.horizontal, 10).padding(.bottom, 8).allowsHitTesting(false)
            }
            .padding(4)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func expand() { Haptics.tap(); withAnimation(.smooth(duration: 0.4)) { player.isMini = false } }

    /// A right click: what the buttons do, and a little more.
    @ViewBuilder private var menu: some View {
        Button("Full Player") { expand() }
        Button(player.isGoing ? "Pause" : "Play") { player.togglePlay() }
        Divider()
        Button("Back \(Int(PlaybackPrefs.skipBack)) Seconds") { player.skip(-PlaybackPrefs.skipBack) }
        Button("Ahead \(Int(PlaybackPrefs.skipAhead)) Seconds") { player.skip(PlaybackPrefs.skipAhead) }
        if player.nextEpisode != nil { Button("Next Episode") { player.playNext() } }
        if PictureInPicture.isPossible {
            Divider()
            Button("Picture in Picture") { PictureInPicture.shared.toggle() }
        }
        if let item = player.item, item.kind == .episode {
            Divider()
            Button("Go to the Show") { Navigator.shared.openShow(of: item) }
        }
        Divider()
        Button("Stop and Close") { player.close() }
    }

    /// What's playing, between the two buttons at the top: the show, and which episode it is.
    @ViewBuilder private var info: some View {
        if let item = player.item {
            let episode = item.kind == .episode
            let detail = episode ? [item.episodeLabel, item.title].compactMap { $0 }.joined(separator: " · ") : item.year.map(String.init) ?? ""
            VStack(alignment: .leading, spacing: 0) {
                Text(episode ? item.showName ?? item.title : item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
            .padding(.leading, -2)
            .allowsHitTesting(false)
        }
    }
}

#if os(macOS)
private struct MiniVideo: NSViewRepresentable {
    final class Surface: NSView {
        let display = PlayerModel.shared.engine.display
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.backgroundColor = .black }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            guard VideoOwner.claims(mini: true) else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let moves = display.superlayer !== layer
            if moves, let layer { VideoOwner.move(to: layer) }
            if display.videoGravity != .resizeAspect { display.videoGravity = .resizeAspect }
            display.frame = bounds
            if moves { VideoOwner.fillIn() }
            CATransaction.commit()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        _ = PlayerModel.shared.isMini
        view.layer?.backgroundColor = Flight.shared.phase == .landed ? .clear : .black
        view.needsLayout = true
    }
}
#else
private struct MiniVideo: View {
    var body: some View { VideoLayer(mini: true) }
}
#endif


#if os(iOS)
import MediaPlayer

/// Up and down along the left edge: brightness. Along the right edge: volume. The middle is left alone, so nothing changes by accident.
private struct SwipeZones: View {
    @AppStorage("swipeZones") private var on = true
    private enum Kind { case brightness, volume }
    @State private var active: Kind?
    @State private var level: Double = 0
    @State private var start: Double = 0
    @State private var step = 0
    private var chrome: PlayerChrome { .shared }

    var body: some View {
        GeometryReader { geo in
            if on {
                HStack(spacing: 0) {
                    zone(.brightness, height: geo.size.height).frame(width: geo.size.width * 0.2)
                    Spacer(minLength: 0).allowsHitTesting(false)
                    zone(.volume, height: geo.size.height).frame(width: geo.size.width * 0.2)
                }
                // Clear of the bars at the top and the bottom.
                .padding(.vertical, geo.size.height * 0.18)
                .overlay(alignment: active == .volume ? .trailing : .leading) {
                    if let active { meter(active).padding(.horizontal, 44).transition(.opacity) }
                }
                .background { SystemVolume().frame(width: 1, height: 1).opacity(0.01) }
            }
        }
        .animation(.smooth(duration: 0.2), value: active)
    }

    private func zone(_ kind: Kind, height: CGFloat) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { chrome.tap(side: kind == .brightness ? -1 : 1) }
            .gesture(DragGesture(minimumDistance: 14)
                .onChanged { g in
                    if active == nil {
                        // Only up and down: a sideways swipe is something else.
                        guard abs(g.translation.height) > abs(g.translation.width) else { return }
                        start = current(kind); level = start; step = Int((start * 10).rounded()); active = kind; Haptics.tick()
                    }
                    let new = min(max(start - Double(g.translation.height) / Double(height * 0.55), 0), 1)
                    level = new
                    apply(kind, new)
                    let now = Int((new * 10).rounded())
                    if now != step { step = now; if now == 0 || now == 10 { Haptics.drop() } else { Haptics.tick() } }
                }
                .onEnded { _ in active = nil })
    }

    private func meter(_ kind: Kind) -> some View {
        VStack(spacing: 10) {
            Capsule().fill(.white.opacity(0.25)).frame(width: 6, height: 150)
                .overlay(alignment: .bottom) { Capsule().fill(.white).frame(width: 6, height: 150 * level) }
            Image(systemName: kind == .brightness ? (level < 0.5 ? "sun.min.fill" : "sun.max.fill") : (level == 0 ? "speaker.slash.fill" : level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"))
                .font(.system(size: 15)).frame(width: 22)
        }
        .foregroundStyle(.white)
        .padding(.vertical, 16).padding(.horizontal, 12)
        .glassEffect(.regular, in: .capsule)
    }

    private var screen: UIScreen? { (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen }

    private func current(_ kind: Kind) -> Double {
        kind == .brightness ? Double(screen?.brightness ?? 0.5) : Loudness.place(ofSystem: AVAudioSession.sharedInstance().outputVolume)
    }

    private func apply(_ kind: Kind, _ value: Double) {
        switch kind {
        case .brightness: screen?.brightness = CGFloat(value)
        case .volume: SystemVolume.set(Loudness.system(at: value))
        }
    }
}

/// The system's volume, which only a volume view may change. Hidden, it also keeps the system's own volume sign away.
private struct SystemVolume: UIViewRepresentable {
    @MainActor static weak var view: MPVolumeView?
    func makeUIView(context: Context) -> MPVolumeView { let v = MPVolumeView(frame: .zero); Self.view = v; return v }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
    @MainActor static func set(_ value: Float) {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = value
        slider.sendActions(for: .valueChanged)
    }
}
#endif
