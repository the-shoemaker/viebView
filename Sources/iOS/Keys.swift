import SwiftUI

/// An iPad's keyboard and its menu bar. The same keys as on the Mac; holding ⌘ shows them.
/// Those without a modifier only count while a film fills the window: anywhere else they belong to what you're typing.
struct PadCommands: Commands {
    private var player: PlayerModel { .shared }
    private var chrome: PlayerChrome { .shared }
    private var nav: Navigator { .shared }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) { Button("Settings…") { nav.showsSettings = true }.keyboardShortcut(",").disabled(player.isFull) }
        CommandGroup(after: .sidebar) {
            Group {
                Button("Home") { nav.tap(.home) }.keyboardShortcut("1")
                Button("Library") { nav.tap(.library) }.keyboardShortcut("2")
                if Seerr.shared.isLinked { Button("Requests") { nav.tap(.requests) }.keyboardShortcut("3") }
                Button("Search") { find() }.keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
                Button("Back") { nav.back() }.keyboardShortcut("[").disabled(nav.path.isEmpty)
                Button("Reload Library") { LibraryStore.shared.reload() }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
            .disabled(player.isFull)
        }
        CommandMenu("Playback") { playback }
    }

    @ViewBuilder private var playback: some View {
        let full = player.isFull, still = !full || player.upNextShown
        Section {
            Button("Play or Pause") { player.togglePlay(); if full { chrome.flash(player.isPlaying ? "play.fill" : "pause.fill") } }.keyboardShortcut(.space, modifiers: full ? [] : .command).disabled(!player.isOpen)
            key("Back", .leftArrow, off: still) { jump(-PlaybackPrefs.skipBack) }
            key("Ahead", .rightArrow, off: still) { jump(PlaybackPrefs.skipAhead) }
            key("Back Twice as Far", .leftArrow, .shift, off: still) { jump(-2 * PlaybackPrefs.skipBack) }
            key("Ahead Twice as Far", .rightArrow, .shift, off: still) { jump(2 * PlaybackPrefs.skipAhead) }
            key("Back One Frame", ",", off: still) { step(-1) }
            key("Ahead One Frame", ".", off: still) { step(1) }
            key("Back to Where You Were", "r", off: still || player.returnPoint == nil) { player.returnBack() }
            // Return presses what's showing: the skip button, or the next episode.
            key(player.upNextShown ? "Next Episode" : "Skip Intro or Credits", .return, off: !full || (player.upNextShown ? player.nextEpisode == nil : player.marker == nil)) {
                if player.upNextShown { player.playNext() } else { player.skipMarker() }
            }
        }
        Section {
            key("Previous Episode", .leftArrow, [.command, .shift], off: !full || player.previousEpisode == nil) { player.playPrevious() }
            key("Next Episode", .rightArrow, [.command, .shift], off: !full || player.nextEpisode == nil) { player.playNext() }
            key("Previous Chapter", "[", off: still || player.chapters.isEmpty) { player.chapter(-1) }
            key("Next Chapter", "]", off: still || player.chapters.isEmpty) { player.chapter(1) }
        }
        Section {
            key("Show Chapters", "h", off: still || player.chapters.count < 2) { show(chrome.drawer == .chapters ? nil : .chapters) }
            key("Show Episodes", "e", off: still || player.episodes.count < 2) { show(chrome.drawer == .episodes ? nil : .episodes) }
            key("Insights", "i", off: still) { chrome.poke(); withAnimation(.smooth(duration: 0.3)) { chrome.insights.toggle() } }
            key("Playback Settings", "o", off: still) { chrome.poke(); chrome.panel = chrome.panel == .settings ? nil : .settings }
            key("Playback Details", "d", off: still) { withAnimation(.smooth(duration: 0.25)) { player.showsStats.toggle() } }
            key("Next Subtitles", "c", off: still) { chrome.cycleSubtitles() }
            key("Fill the Screen", "z", off: still) { chrome.fill(!chrome.fills) }
        }
        Section {
            key("Mini Player", "v", off: !full) { withAnimation(.smooth(duration: 0.4)) { player.isMini = true } }
            Button("Picture in Picture") { PictureInPicture.shared.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!player.isOpen)
            Button("Close") { player.close() }.keyboardShortcut("w").disabled(!player.isOpen)
        }
    }

    private func key(_ title: LocalizedStringKey, _ key: KeyEquivalent, _ modifiers: EventModifiers = [], off: Bool, action: @escaping () -> Void) -> some View {
        Button(title) { chrome.poke(keys: true); action() }.keyboardShortcut(key, modifiers: modifiers).disabled(off)
    }
    private func jump(_ seconds: Double) { player.skip(seconds); chrome.showJump(seconds) }
    private func step(_ frames: Int) { player.step(frames); chrome.showJump(Double(frames), frames: true) }
    private func find() {
        nav.place = .search
        // Opened for the first time, the page has to be there to hear it.
        Task { try? await Task.sleep(for: .milliseconds(350)); nav.searchCalls += 1 }
    }
    private func show(_ drawer: PlayerChrome.Drawer?) { chrome.poke(); withAnimation(.smooth(duration: 0.28)) { chrome.drawer = drawer } }
}

/// Escape in the player. As an entry in the menus the system kept the key to itself.
/// What's open goes; between two episodes the player itself. It never ends a film.
struct EscapeKey: UIViewRepresentable {
    func makeUIView(context: Context) -> Keys { Keys() }
    func updateUIView(_ view: Keys, context: Context) {}

    final class Keys: UIView {
        override var canBecomeFirstResponder: Bool { true }
        override var keyCommands: [UIKeyCommand]? {
            let key = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))
            key.wantsPriorityOverSystemBehavior = true
            return [key]
        }
        private var watch: NSObjectProtocol?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let watch { NotificationCenter.default.removeObserver(watch) }
            watch = nil
            guard let window else { return }
            DispatchQueue.main.async { self.becomeFirstResponder() }
            // Another window in front, or this one in a new size, takes the keys away.
            watch = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.becomeFirstResponder() }
            }
        }
        @objc private func escape() {
            let player = PlayerModel.shared, chrome = PlayerChrome.shared
            if player.upNextShown { player.close() }
            else if chrome.panel != nil || chrome.drawer != nil || chrome.insights { withAnimation(.smooth(duration: 0.3)) { chrome.panel = nil; chrome.drawer = nil; chrome.insights = false } }
            else { chrome.hint(L("Close the player with ⌘W or the button at the top")) }
        }
    }
}
