import AppKit
import SwiftUI

FormerApp.takeOver()
if DevTools.run(CommandLine.arguments) { exit(0) }
ViebViewApp.main()

struct ViebViewApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() { FilmFilter.prepare(); Screens.lookBack() }

    var body: some Scene {
        Window("viebView", id: "main") { RootView() }
            .defaultSize(width: 1280, height: 820)
            .windowToolbarStyle(.unified)
            .commands { PlayerCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keys: Any?
    private var escapes: Any?
    private var clicks: Any?
    private let scrolling = ScrollStart()
    private let edge = SidebarEdge()
    private let bar = FullScreenBar()

    /// A test run must never take the keyboard from whoever is working at this Mac.
    private var before: NSRunningApplication?
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard AppInfo.isDriven else { return }
        before = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(.accessory)
    }
    func applicationDidResignActive(_ notification: Notification) { SettingsSync.shared.leaving() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        if AppInfo.isDriven { if NSApp.isActive { before?.activate(from: .current) }; NSApp.setActivationPolicy(.accessory); NSApp.windows.forEach { $0.orderBack(nil) } }
        scrolling.watch(); edge.watch(); bar.watch()
        // A click anywhere else leaves the text field, so the keys work for the player again.
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let window = event.window, window.attachedSheet == nil, let editor = window.firstResponder as? NSText {
                let field = (editor.delegate as? NSView) ?? editor
                if !field.convert(field.bounds, to: nil).insetBy(dx: -24, dy: -8).contains(event.locationInWindow) { window.makeFirstResponder(nil) }
            }
            return event
        }
        // Esc empties a search field, and once it's empty leaves it.
        escapes = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, let window = event.window, window.attachedSheet == nil,
                  let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText() else { return event }
            // In the settings' own search field, by what's in it.
            let settings = SettingsPart.isSettings(window) && MainActor.assumeIsolated { SettingsPart.nav.text == editor.string }
            guard editor.delegate is NSSearchField || settings else { return event }
            if editor.string.isEmpty { window.makeFirstResponder(nil); return nil }
            guard settings else { return event }
            MainActor.assumeIsolated { SettingsPart.nav.text = "" }
            return nil
        }
        // The player's keys, unless you're typing. Menu shortcuts would steal them from text fields.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .control]).isEmpty, !(event.window?.firstResponder is NSText), event.window?.attachedSheet == nil else { return event }
            let handled = MainActor.assumeIsolated { PlayerKeys.handle(event) }
            return handled ? nil : event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidBecomeActive(_ notification: Notification) {
        Screens.look(); LibraryStore.shared.lookForNews(); LiveNews.shared.woke(); SettingsSync.shared.look()
        // With "switch to a Space with open windows" off in System Settings, ⌘Tab makes the app active and leaves its
        // full-screen window where it is, out of sight. Unless there's a window of ours here to go to, that's where you wanted to be.
        MainActor.assumeIsolated {
            let windows = NSApp.windows.filter { $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey && !FullScreenBar.isBar($0) }
            guard !windows.contains(where: \.isOnActiveSpace), let full = windows.first(where: { $0.styleMask.contains(.fullScreen) }) else { return }
            full.makeKeyAndOrderFront(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { PlayerModel.shared.close(); Downloads.shared.leave() }
        // A moment for the server to hear where you stopped.
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }
}

/// Keys while a video plays. Each does one clear thing; nothing ends the film by accident.
@MainActor enum PlayerKeys {
    /// With a sign of how far and which way.
    private static func jump(_ seconds: Double) { PlayerModel.shared.skip(seconds); PlayerChrome.shared.showJump(seconds) }
    private static func step(_ frames: Int) { PlayerModel.shared.step(frames); PlayerChrome.shared.showJump(Double(frames), frames: true) }

    static func closeFront() {
        let player = PlayerModel.shared, key = NSApp.keyWindow
        if player.isOpen, key.map(isPlayers) ?? true { player.close() } else { key?.performClose(nil) }
    }
    /// Whether the player is in this window, or in the one it belongs to (a popover's, a sheet's).
    private static var pictures: NSWindow? {
        var layer: CALayer? = PlayerModel.shared.engine.display
        while let each = layer { if let view = each.delegate as? NSView { return view.window }; layer = each.superlayer }
        return nil
    }
    /// The app's own window, the one that goes full screen. Not simply the one with the keys: a popover, the strip beside the camera
    /// or the bar on top may have them, and then neither the key for full screen nor Esc did anything.
    static var home: NSWindow? {
        func fits(_ w: NSWindow?) -> NSWindow? { w.flatMap { $0.collectionBehavior.contains(.fullScreenPrimary) || $0.styleMask.contains(.fullScreen) ? $0 : nil } }
        if !PictureInPicture.shared.isActive { var w = pictures; while let each = w { if let found = fits(each) { return found }; w = each.sheetParent ?? each.parent } }
        return fits(NSApp.mainWindow) ?? NSApp.windows.first { fits($0) != nil && $0.isVisible && !SettingsPart.isSettings($0) }
    }
    static func isPlayers(_ window: NSWindow) -> Bool {
        let home = pictures
        // In Picture in Picture the film is in none of them: then it's any but the settings.
        guard let home, !PictureInPicture.shared.isActive else { return !SettingsPart.isSettings(window) }
        var front: NSWindow? = window
        while let each = front { if each === home { return true }; front = each.sheetParent ?? each.parent }
        return false
    }

    static func handle(_ event: NSEvent) -> Bool {
        let player = PlayerModel.shared
        // The sleep timer's card, or the question whether you're still watching: return or space goes on, Esc lets it go.
        if player.rest != nil, player.isOpen, !event.isARepeat, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           event.window.map(isPlayers) ?? true || AppInfo.isDriven {
            switch event.keyCode {
            case 36, 76, 49: player.wakeUp(); return true
            case 53: player.dismissRest(); return true
            default: break
            }
        }
        // Something went wrong: return tries again, as the button does.
        if player.problem != nil, player.isOpen, event.keyCode == 36 || event.keyCode == 76, !event.isARepeat,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           event.window.map(isPlayers) ?? true || AppInfo.isDriven {
            player.resume()
            return true
        }
        // The mini player's key brings it back big.
        if player.isMini, player.item != nil, !player.isFull, Shortcuts.shared.action(for: event) == .miniPlayer, event.window?.isMainWindow ?? true {
            withAnimation(.smooth(duration: 0.4)) { player.isMini = false }
            return true
        }
        // And what makes sense without seeing much of it works wherever you are in the app: pause, jumps, frames and volume
        // (in a text field they're only keys: those never get here).
        if player.isMini, player.item != nil, !player.isFull, event.window?.isMainWindow ?? true || AppInfo.isDriven,
           !SettingsPart.isSettings(event.window) {
            switch Shortcuts.shared.action(for: event) {
            case .playPause: if !event.isARepeat { player.togglePlay(); PlayerChrome.shared.flash(player.isPlaying ? "play.fill" : "pause.fill") }
            case .back: jump(-(event.modifierFlags.contains(.option) ? 5 : PlaybackPrefs.skipBack))
            case .ahead: jump(event.modifierFlags.contains(.option) ? 5 : PlaybackPrefs.skipAhead)
            case .backLong: jump(-2 * PlaybackPrefs.skipBack)
            case .aheadLong: jump(2 * PlaybackPrefs.skipAhead)
            case .frameBack: step(-1)
            case .frameAhead: step(1)
            case .framesBack: step(-10)
            case .framesAhead: step(10)
            case .volumeUp: player.turn(by: 0.05); PlayerChrome.shared.showVolume()
            case .volumeDown: player.turn(by: -0.05); PlayerChrome.shared.showVolume()
            case .mute: withAnimation(.smooth(duration: 0.3)) { player.muted.toggle() }; PlayerChrome.shared.showVolume()
            default: return false
            }
            return true
        }
        guard player.isFull else { return false }
        let option = event.modifierFlags.contains(.option)
        PlayerChrome.shared.poke(keys: true)
        // Esc: out of full screen, and it never closes a film. Between two episodes it does.
        if event.keyCode == 53 {
            if player.upNextShown { player.close() }
            else if let window = home, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            else if PlayerChrome.shared.menuOpen || PlayerChrome.shared.drawer != nil || PlayerChrome.shared.insights {
                if PlayerChrome.shared.menuOpen { return false }
                withAnimation(.smooth(duration: 0.3)) { PlayerChrome.shared.drawer = nil; PlayerChrome.shared.insights = false }
            }
            else { PlayerChrome.shared.hint(L("Close the player with ⌘W or the button at the top")) }
            return true
        }
        // What's on screen first: between episodes return starts the next one now, and space once this one is over (until then it pauses, as ever); return presses a skip button that's showing.
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, !event.isARepeat, !PlayerChrome.shared.menuOpen {
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            if player.upNextShown, player.nextEpisode != nil, isReturn || event.keyCode == 49 && player.isOver { player.playNext(); return true }
            if isReturn, player.marker != nil { player.skipMarker(); return true }
        }
        guard let action = Shortcuts.shared.action(for: event) else { return false }
        let chrome = PlayerChrome.shared
        switch action {
        case .playPause: if !event.isARepeat { player.togglePlay(); chrome.flash(player.isPlaying ? "play.fill" : "pause.fill") }
        case .back: jump(-(option ? 5 : PlaybackPrefs.skipBack))
        case .ahead: jump(option ? 5 : PlaybackPrefs.skipAhead)
        case .backLong: jump(-2 * PlaybackPrefs.skipBack)
        case .aheadLong: jump(2 * PlaybackPrefs.skipAhead)
        case .frameBack: step(-1)
        case .frameAhead: step(1)
        case .framesBack: step(-10)
        case .framesAhead: step(10)
        case .volumeUp: player.turn(by: 0.05); chrome.showVolume()
        case .volumeDown: player.turn(by: -0.05); chrome.showVolume()
        case .mute: withAnimation(.smooth(duration: 0.3)) { player.muted.toggle() }; chrome.showVolume()
        case .fullScreen: (home ?? NSApp.keyWindow)?.toggleFullScreen(nil)
        case .fillScreen: chrome.fill(!chrome.fills)
        case .miniPlayer: withAnimation(.smooth(duration: 0.4)) { player.isMini = true }
        case .returnBack: player.returnBack()
        case .skipPart: if player.marker != nil { player.skipMarker() } else { return false }
        case .subtitles: chrome.cycleSubtitles()
        // Quarter steps up to double speed, half steps beyond, up to four times.
        case .slower: player.speed = max(0.5, player.speed - (player.speed > 2 ? 0.5 : 0.25)); chrome.hint(String(format: L("Speed %g×"), player.speed))
        case .faster: player.speed = min(4, player.speed + (player.speed >= 2 ? 0.5 : 0.25)); chrome.hint(String(format: L("Speed %g×"), player.speed))
        case .previousChapter: player.chapter(-1)
        case .nextChapter: player.chapter(1)
        case .previousEpisode: if player.previousEpisode != nil { player.playPrevious() } else { return false }
        case .nextEpisode: if player.nextEpisode != nil { player.playNext() } else { return false }
        case .chapters: if player.chapters.count > 1 { chrome.drawer = chrome.drawer == .chapters ? nil : .chapters } else { chrome.hint(L("No chapters")) }
        case .episodes: if player.episodes.count > 1 { chrome.drawer = chrome.drawer == .episodes ? nil : .episodes } else { return false }
        case .insights: withAnimation(.smooth(duration: 0.3)) { chrome.insights.toggle() }
        case .settings: chrome.panel = chrome.panel == .settings ? nil : .settings
        case .details: withAnimation(.smooth(duration: 0.25)) { player.showsStats.toggle() }
        }
        return true
    }
}

struct PlayerCommands: Commands {
    private var player: PlayerModel { .shared }
    private var nav: Navigator { .shared }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About viebView") { SettingsPart.about.open() }
            if Updater.isPossible { Button("Check for Updates…") { Updater.shared.check() } }
        }
        CommandGroup(replacing: .appSettings) { Button("Settings…") { SettingsPart.window.show() }.keyboardShortcut(",") }
        CommandGroup(replacing: .newItem) {}
        // While something plays, ⌘W in its window closes the player, not the window. In any other (the settings, say) it closes that one.
        CommandGroup(replacing: .saveItem) {
            Button("Close") { PlayerKeys.closeFront() }.keyboardShortcut("w")
        }
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlay() }.keyboardShortcut("p").disabled(!player.isOpen)
            Divider()
            Button("Skip Ahead \(Int(PlaybackPrefs.skipAhead)) Seconds") { player.skip(PlaybackPrefs.skipAhead) }.disabled(!player.isOpen)
            Button("Skip Back \(Int(PlaybackPrefs.skipBack)) Seconds") { player.skip(-PlaybackPrefs.skipBack) }.disabled(!player.isOpen)
            Button("Back to Where You Were") { player.returnBack() }.disabled(player.returnPoint == nil)
            Divider()
            Button("Next Chapter") { player.chapter(1) }.disabled(player.chapters.isEmpty)
            Button("Previous Chapter") { player.chapter(-1) }.disabled(player.chapters.isEmpty)
            Button("Next Episode") { player.playNext() }.disabled(player.nextEpisode == nil)
            Button("Previous Episode") { player.playPrevious() }.disabled(player.previousEpisode == nil)
            Button("Mini Player") { withAnimation(.smooth(duration: 0.4)) { player.isMini.toggle() } }.disabled(!player.isOpen)
            Divider()
            Button("Picture in Picture") { PictureInPicture.shared.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!player.isOpen)
            Button("Playback Details") { withAnimation(.smooth(duration: 0.25)) { player.showsStats.toggle() } }.keyboardShortcut("i").disabled(!player.isOpen)
        }
        CommandGroup(after: .sidebar) {
            Button("Back") { nav.back() }.keyboardShortcut("[")
            Button("Reload Library") { LibraryStore.shared.reload() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
        }
    }
}
