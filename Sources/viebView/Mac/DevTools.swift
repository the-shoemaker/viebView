#if DEV
import AppKit
import AVFoundation
import Foundation
import SwiftUI
import WebKit

/// Checks for development. With the demo server (scripts/dev/mock-server.py):
///
///     VIEBVIEW_SERVER=http://127.0.0.1:32410 VIEBVIEW_SHOW="library:1 wait:2 shot:/tmp/a.png" viebView
///
/// Steps run one after the other: home, library:N, collections:N, item:ID, play:ID[@seconds], wait:seconds, shot:path,
/// film:path-prefix:count:ms (pictures in a row, for checking motion), click:x:y (from the top left), key:code, hover:x:y,
/// search:text, back, size:w:h, net:kbps (tells the mock server how fast to be), quit.
enum DevTools {
    /// Where the pretend finger is, during scrub steps: x along the bar, y from its middle.
    @MainActor private static var scrubFinger = CGPoint.zero
    /// inwindow:settings — the steps after it are about that window.
    @MainActor private static var inSettings = false, inScreens = false
    @MainActor private static var window: NSWindow? { inScreens ? NSApp.windows.first { $0.isVisible && $0.frame.width == 480 && $0.styleMask.contains(.titled) } : inSettings ? NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.lowercased().contains("settings") == true } : NSApp.windows.first { $0.isVisible && $0.frame.width > 500 && $0.frame.height > 100 } }

    /// Saves a picture of our own window. Needs no screen recording permission.
    @MainActor static func photograph(to path: String, key: Bool = false) {
        let other = NSApp.orderedWindows.first { $0.isVisible && $0 !== window && !String(describing: type(of: $0)).contains("Popover") }
        let popover = path.contains("/pop-") ? NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } : nil
        guard let found = popover ?? (key ? (other ?? NSApp.keyWindow) : window) else { print("no window"); return }
        let window = found.attachedSheet ?? found
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { print("no picture"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @MainActor private static var sparkleWindows: [NSWindow] { NSApp.windows.filter { $0.isVisible && ($0.windowController.map { NSStringFromClass(type(of: $0)).hasPrefix("SU") } ?? false || String(describing: type(of: $0)).contains("Alert")) } }
    /// From now on no window comes to the front and the app isn't activated, whoever asks for it.
    @MainActor private static func keepBehind() {
        guard !behind else { return }
        behind = true
        func swap(_ type: AnyClass, _ one: Selector, _ other: Selector) { if let a = class_getInstanceMethod(type, one), let b = class_getInstanceMethod(type, other) { method_exchangeImplementations(a, b) } }
        swap(NSWindow.self, #selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.comeBehind(_:)))
        swap(NSApplication.self, #selector(NSApplication.activate(ignoringOtherApps:)), #selector(NSApplication.stayBehind(_:)))
        swap(NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void), #selector(NSApplication.stayBehind as (NSApplication) -> () -> Void))
    }
    @MainActor private static var behind = false
    @MainActor private static func picture(of window: NSWindow, to path: String) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { print("no picture"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The number written into each frame of the test film, as 14 black or white fields across the middle; -1: no picture.
    @MainActor static func numbered(_ player: PlayerModel) -> Int {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 | 1 << 4)?.takeRetainedValue() else { return -1 }
        let map = NSBitmapImageRep(cgImage: image)
        return (0..<14).reduce(0) { $0 * 2 + ((map.colorAt(x: image.width * (2 * $1 + 1) / 28, y: image.height * 2 / 5)?.redComponent ?? 0) > 0.5 ? 1 : 0) }
    }

    /// Films the window off the main thread, so what's filmed isn't held up by it: reel:prefix:seconds.
    /// `top`: the top of the screen that high instead, with all of this app's windows there (the strip beside the camera too).
    @MainActor static func reel(to prefix: String, seconds: Double, top: Double? = nil) {
        let pop = NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        guard let window = pop ?? window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let capture = unsafeBitCast(symbol, to: Capture.self), number = UInt32(window.windowNumber)
        let screen = window.screen ?? NSScreen.main
        let area = top.map { CGRect(x: screen?.frame.minX ?? 0, y: 0, width: screen?.frame.width ?? 1000, height: $0) }
        Thread.detachNewThread {
            let begun = Date()
            var taken: [(Int, CGImage)] = []
            while Date().timeIntervalSince(begun) < seconds {
                let at = Int(Date().timeIntervalSince(begun) * 1000)
                if let image = (area.map { capture($0, 1, 0, 1 << 4) } ?? capture(.null, 1 << 3, number, 1 | 1 << 4))?.takeRetainedValue() { taken.append((at, image)) }
                Thread.sleep(forTimeInterval: 0.008)
            }
            for (at, image) in taken { try? NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@%04d.jpg", prefix, at))) }
            print("reel \(taken.count)")
        }
    }

    @MainActor private static func click(_ x: Double, _ y: Double, count: Int = 1, other: Bool = false) {
        guard let window = other ? NSApp.windows.first(where: { $0.isVisible && $0.title == "Untitled" }) : window else { return }
        let at = NSPoint(x: x, y: window.frame.height - y)
        for n in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) { NSApp.postEvent(event, atStart: false) }
            }
        }
    }

    /// Drags only reach a window in front, unless its views take the first click too: then nobody at the Mac is disturbed.
    /// What the system's Picture in Picture window has been given, drawn by the window server itself: a picture of the window comes out white.
    @MainActor private static func lookInPiP(_ path: String) async {
        guard let (context, layer) = PictureInPicture.shared.shown, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CARenderServerRenderLayer") else { print("PIPLOOK nothing"); return }
        typealias Render = @convention(c) (UInt32, UInt32, UInt64, IOSurfaceRef, Int32, Int32) -> Bool
        let display = PlayerModel.shared.engine.display
        guard let surface = IOSurfaceCreate([kIOSurfaceWidth: Int(layer.bounds.width), kIOSurfaceHeight: Int(layer.bounds.height), kIOSurfaceBytesPerElement: 4, kIOSurfacePixelFormat: 0x42475241] as CFDictionary) else { return }
        let drawn = unsafeBitCast(symbol, to: Render.self)(0, context, UInt64(UInt(bitPattern: Unmanaged.passUnretained(layer).toOpaque())), surface, 0, 0)
        print("PIPLOOK", drawn, "window", layer.bounds.size, "film", display.convert(display.bounds, to: layer), display.videoGravity.rawValue, "time", PlayerModel.shared.time)
        let image = CIImage(ioSurface: surface)
        if let made = CIContext().createCGImage(image, from: image.extent) { try? NSBitmapImageRep(cgImage: made).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
    }
    @MainActor private static func front(_ window: NSWindow) async {
        guard !NSApp.isActive || !window.isKeyWindow else { return }
        guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) > 120 else { 
            var all: [NSView] = [window.contentView?.superview ?? NSView()], done: Set<ObjectIdentifier> = []
            while let view = all.popLast() {
                all += view.subviews
                let kind: AnyClass = object_getClass(view)!
                guard done.insert(ObjectIdentifier(kind)).inserted else { continue }
                let yes: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }
                class_replaceMethod(kind, #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(yes), "B@:@")
            }
            print("FRONT stays behind")
            return
        }
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))
        print("FRONT active", NSApp.isActive, "key", window.isKeyWindow)
    }

    @MainActor private static func move(_ x: Double, _ y: Double) {
        guard let window else { return }
        let at = NSPoint(x: x, y: window.frame.height - y)
        if let event = NSEvent.mouseEvent(with: .mouseMoved, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { NSApp.postEvent(event, atStart: false) }
        let screen = window.convertPoint(toScreen: at)
        CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y))
    }

    /// The settings, once they're open.
    @MainActor private static var typedIn: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.lowercased().contains("settings") == true } ?? window }

    @MainActor private static func key(_ code: UInt16, _ characters: String = "") {
        guard let window = typedIn else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// An address without the token in it, for printing.
    nonisolated static func redacted(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: #"(X-Plex-Token|api_key)=[^&]+"#, with: "$1=…", options: .regularExpression)
    }

    @MainActor static func showDemo() {
        guard AppInfo.isDriven, let steps = ProcessInfo.processInfo.environment["VIEBVIEW_SHOW"] else { return }
        Task { await run(steps.split(separator: " ").map(String.init)) }
    }

    @MainActor private static func run(_ steps: [String]) async {
        let nav = Navigator.shared, store = LibraryStore.shared, player = PlayerModel.shared
        // The lists first, so the steps find what they look for.
        let began = Date()
        for _ in 0..<600 where store.sources.contains(where: { store.lists[$0.id] == nil }) || store.sources.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        print(String(format: "lists after %.1f s: ", Date().timeIntervalSince(began)) + store.sources.map { "\($0.library.title) \(store.lists[$0.id]?.count ?? -1)" }.joined(separator: ", "))
        // In front, so a click is a click and not just the one that activates the window. Only when something is clicked or typed: otherwise it stays out of the way.
        if steps.contains(where: { ["click", "key", "hover", "keyshot"].contains($0.components(separatedBy: ":")[0]) }) {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        for step in steps {
            let parts = step.components(separatedBy: ":")
            let arg = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "home": nav.choose(.home)
            case "poster":
                let all = store.sources.flatMap { store.items($0) ?? [] }
                print("POSTERLESS", all.filter { $0.posterImage == nil }.count, "of", all.count)
                for item in all where item.title.lowercased().contains(arg.lowercased().replacingOccurrences(of: "_", with: " ")) { print("POSTER", item.title, item.server ?? "-", item.ratingKey, "thumb", item.thumb ?? "nil", "art", item.art ?? "nil", "guid", item.guid ?? "nil", item.media.count) }
            case "turn": nav.stepped = Int(arg) ?? 1
            case "library": if let source = store.sources.first(where: { $0.library.id == arg }) ?? store.sources.first { nav.choose(.library(source.id)) }
            case "collections": if let source = store.movieSources.first { nav.choose(.collections(source.id)) }
            case "item":
                if let item = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.ratingKey == arg }) { nav.open(.item(item)) }
                else if let found = try? await store.anyClient?.item(arg) { print("item", found.kind, "show", found.showID ?? "-", "season", found.parentRatingKey ?? "-"); nav.open(.item(found)) }
            case "play":
                let bits = arg.split(separator: "@")
                if let found = try? await store.anyClient?.item(String(bits[0])) { player.play(found, from: bits.count > 1 ? Double(bits[1]) : nil) }
            case "playtitle":
                // playtitle:<Title_with_underscores>@<seconds>: a film of the libraries by its name.
                let bits = arg.split(separator: "@"), name = bits[0].replacingOccurrences(of: "_", with: " ")
                if let found = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .movie && $0.title == name }) { print("PLAYTITLE", found.title, found.media.first?.width ?? 0, found.media.first?.height ?? 0); player.play(found, from: bits.count > 1 ? Double(bits[1]) : nil) } else { print("PLAYTITLE none") }
            case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
            case "shot": photograph(to: parts.dropFirst().joined(separator: ":"))
            case "film":
                // film:/tmp/x:12:40 — twelve pictures, 40 ms apart.
                let prefix = arg, count = Int(parts.count > 2 ? parts[2] : "") ?? 10, gap = Double(parts.count > 3 ? parts[3] : "") ?? 40
                for i in 0..<count { photograph(to: String(format: "%@%02d.png", prefix, i)); try? await Task.sleep(for: .milliseconds(Int(gap))) }
            case "episode":
                // episode:<show>:<season>:<episode>:<seconds> — plays it from there, from a real library.
                guard parts.count > 4, let s = Int(parts[2]), let n = Int(parts[3]), let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }),
                      let client = store.client(for: show), let one = (try? await client.episodes(ofShow: show.ratingKey))?.first(where: { $0.parentIndex == s && $0.index == n }) else { print("EPISODE not found"); break }
                player.play(one, from: Double(parts[4]))
            case "skips":
                // skips:<show>:<season>:<episode>[:blind]: what would be found for it, step by step; "blind" doesn't look at what the server says.
                guard parts.count > 3, let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }), let client = store.client(for: show),
                      let all = try? await client.episodes(ofShow: show.ratingKey), let one = all.first(where: { $0.parentIndex == Int(parts[2]) && $0.index == Int(parts[3]) }), let full = try? await client.item(one.ratingKey) else { print("SKIPS nothing"); break }
                let began = Date(), blind = parts.count > 4
                SkipFinder.shared.asksMeToo = parts.last == "ask"
                print("SKIPS server says", full.markers.map { "\($0.kind.rawValue) \($0.start)-\($0.end)" })
                await SkipFinder.shared.find(full, has: blind ? [] : full.markers, client: client, episodes: { all }, pace: Pace()) { print("SKIPS", one.episodeLabel ?? "", $0.map { "\($0.kind.rawValue) \(String(format: "%.1f-%.1f", $0.start, $0.end)) \($0.isFinal)" }, String(format: "after %.1f s", Date().timeIntervalSince(began))) }
                print("SKIPS done", one.episodeLabel ?? "", String(format: "%.1f s", Date().timeIntervalSince(began)))
            case "tracksof":
                if let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }), let client = store.client(for: show),
                   let all = try? await client.episodes(ofShow: show.ratingKey) {
                    for one in all.prefix(12) { if let full = try? await client.item(one.ratingKey) { print("TRACKS", full.episodeLabel ?? "", Int(full.seconds), full.media.first?.frameRate ?? "-", full.media.first?.bitrate ?? 0, full.media.first?.part?.streams.filter { $0.kind == .audio }.map { "\($0.language ?? "?") \($0.codec ?? "") \($0.channels ?? 0)" } ?? [], full.chapters.filter { $0.title.lowercased().contains("recap") || $0.title.lowercased().contains("previous") || $0.title.lowercased().contains("intro") }.map { "\($0.title) \(Int($0.start))-\(Int($0.end))" }) } }
                }
            case "pretendheard":
                // pretendheard:<show>:<season>:<episode>: listened to from beginning to end, as if it had been watched here.
                guard parts.count > 3, let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }), let client = store.client(for: show),
                      let all = try? await client.episodes(ofShow: show.ratingKey), let one = all.first(where: { $0.parentIndex == Int(parts[2]) && $0.index == Int(parts[3]) }), let full = try? await client.item(one.ratingKey) else { print("PAST nothing"); break }
                await SkipFinder.shared.pretendHeard(full, client, parts.count > 4 ? parts[4] : nil)
                print("PAST noted", one.episodeLabel ?? "")
            case "recapscan":
                // Shows whose files name a recap among their chapters, or whose subtitles begin with one.
                let shows = store.sources.flatMap { s in (store.items(s) ?? []).filter { $0.kind == .show } }.compactMap { show in store.client(for: show).map { (show, $0) } }
                await withTaskGroup(of: String?.self) { group in
                    var i = 0
                    func more() {
                        guard i < shows.count else { return }
                        let (show, client) = shows[i]; i += 1
                        group.addTask {
                            guard let all = try? await client.episodes(ofShow: show.ratingKey), all.count > 3 else { return nil }
                            var said: [String] = []
                            for n in [2, 1, all.count / 2] where n < all.count {
                                guard let full = try? await client.item(all[n].ratingKey) else { continue }
                                for c in full.chapters where c.title.lowercased().contains("previous") || c.title.lowercased().contains("recap") { said.append("\(full.episodeLabel ?? "") \(c.title) \(Int(c.start))-\(Int(c.end)) \(full.media.first?.bitrate ?? 0) kbit/s") }
                            }
                            return said.isEmpty ? nil : show.title + ": " + said.joined(separator: "; ")
                        }
                    }
                    for _ in 0..<4 { more() }
                    for await found in group { if let found { print("RECAP", found) }; more() }
                }
                print("RECAP over", shows.count)
            case "soundprint":
                // soundprint:<show>:<season>:<episode>:<file>: the sound of a whole episode in short, to try things out with.
                guard parts.count > 4, let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }), let client = store.client(for: show),
                      let all = try? await client.episodes(ofShow: show.ratingKey), let one = all.first(where: { $0.parentIndex == Int(parts[2]) && $0.index == Int(parts[3]) }), let full = try? await client.item(one.ratingKey),
                      let place = SkipFinder.place(full, client) else { print("PRINT nothing", arg); break }
                let began = Date(), whole = await SkipListener.whole(place, pace: Pace())
                print("PRINT", arg, one.episodeLabel ?? "", full.media.first?.bitrate ?? 0, "kbit/s", Int(whole?.length ?? 0), "s of", Int(place.seconds), String(format: "after %.0f s", Date().timeIntervalSince(began)), full.markers.map { "\($0.kind.rawValue) \(Int($0.start))-\(Int($0.end))" })
                if let whole { try? JSONEncoder().encode(whole).write(to: URL(fileURLWithPath: parts.dropFirst(4).joined(separator: ":"))) }
            case "pip":
                // pip: Picture in Picture on or off; then the windows that are about, with whose they are.
                // pip:look:<png> only looks; pip:size:<w>:<h> pulls the window to that size.
                if arg == "look" { await lookInPiP(parts.dropFirst(2).joined(separator: ":")); break }
                // pip:press:<close, restore, play, pause, on, back>: that button of the window; pip:state: what it and the player think is going on.
                if arg == "press" { PictureInPicture.shared.press(parts.count > 2 ? String(parts[2]) : ""); break }
                if arg == "state" { print("PIPSTATE active", PictureInPicture.shared.isActive, "playing", player.isPlaying, "mini", player.isMini, "open", player.isOpen, "time", player.time, "|", PictureInPicture.shared.state); break }
                if arg == "size", parts.count > 3 { PictureInPicture.shared.resize(to: CGSize(width: Double(parts[2]) ?? 480, height: Double(parts[3]) ?? 270)); break }
                PictureInPicture.shared.toggle()
                try? await Task.sleep(for: .seconds(2.5))
                let display = player.engine.display
                print("PIP active", PictureInPicture.shared.isActive, "layer frame", display.frame, "bounds", display.bounds, "super", display.superlayer.map { "\(type(of: $0)) \($0.frame)" } ?? "-", "gravity", display.videoGravity.rawValue, "transform", display.transform.m11, "sublayerT of super", display.superlayer?.sublayerTransform.m11 ?? -1)
                var up = display.superlayer, chain: [String] = []
                while let each = up, chain.count < 8 { chain.append("\(type(of: each))\(each.name.map { "'\($0)'" } ?? "") \(each.frame) mask \(each.masksToBounds)"); up = each.superlayer }
                print("PIP chain", chain.joined(separator: " < "), "delegate", display.superlayer?.superlayer?.delegate.map { "\(type(of: $0))" } ?? "-")
                if let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
                    for w in all where (w[kCGWindowLayer as String] as? Int ?? 0) > 0 || (w[kCGWindowOwnerName as String] as? String ?? "").contains("PIP") || (w[kCGWindowOwnerName as String] as? String ?? "").contains("viebView") {
                        print("PIP window", w[kCGWindowOwnerName as String] ?? "", w[kCGWindowName as String] ?? "", w[kCGWindowLayer as String] ?? "", (w[kCGWindowBounds as String] as? [String: Double]).map { "\($0["X"] ?? 0),\($0["Y"] ?? 0) \($0["Width"] ?? 0)x\($0["Height"] ?? 0)" } ?? "")
                        if !arg.isEmpty, w[kCGWindowName as String] as? String == "PIPPanel", let number = w[kCGWindowNumber as String] as? UInt32, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                            if let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, number, 1)?.takeRetainedValue(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: arg)) }
                        }
                    }
                }
            case "bifscan":
                // bifscan:<show>:<season>:<episode>[:<prefix for pictures>]: how dark the little pictures through the credits are, and the scene found in them.
                guard parts.count > 3, let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }), let client = store.client(for: show),
                      let all = try? await client.episodes(ofShow: show.ratingKey), let one = all.first(where: { $0.parentIndex == Int(parts[2]) && $0.index == Int(parts[3]) }), let full = try? await client.item(one.ratingKey),
                      let media = full.media.first, let part = media.part, let source = await client.previews(full, media: media, part: part), let previews = await Previews.load(source, headers: client.headers) else { print("BIF nothing"); break }
                let seconds = (media.duration ?? full.duration ?? 0) / 1000
                let credits = full.markers.filter { $0.kind == .credits }.max { $0.start < $1.start }
                print("BIF spacing", previews.spacing ?? -1, "length", seconds, "credits", credits.map { "\($0.start)-\($0.end) \($0.isFinal)" } ?? "-")
                for time in stride(from: max(0, (credits?.start ?? seconds - 120) - 10), to: seconds, by: previews.spacing ?? 2) {
                    guard let image = previews.image(at: time) else { continue }
                    print("BIF", String(format: "%.0f %.2f", time, SceneSpotter.darkness(image)))
                    if parts.count > 4, let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]) { try? data.write(to: URL(fileURLWithPath: parts[4] + String(format: "%05.0f.jpg", time))) }
                }
                if let credits { print("BIF scene", SceneSpotter.scene(in: credits, previews: previews, duration: seconds).map { "\($0)" } ?? "none") }
            case "urls":
                // urls:<show>:<season>:<file>: where its files are, for looking at them with other tools. Holds the sign-in: never print it.
                guard parts.count > 3, let show = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.kind == .show && $0.title.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }), let client = store.client(for: show), let all = try? await client.episodes(ofShow: show.ratingKey) else { break }
                var lines = ""
                for e in all where e.parentIndex == Int(parts[2]) { if let full = try? await client.item(e.ratingKey), let part = full.media.first?.part { lines += "\(e.index ?? 0) \(client.baseURL)\(part.key)?X-Plex-Token=\(client.headers["X-Plex-Token"] ?? "")\n" } }
                FileManager.default.createFile(atPath: parts[3], contents: Data(lines.utf8), attributes: [.posixPermissions: 0o600])
                print("URLS written", lines.split(separator: "\n").count)
            case "mstate":
                print(String(format: "MSTATE t %.1f of %.1f starting %d", player.time, player.duration, player.isStarting ? 1 : 0), "marker", player.marker.map { "\($0.kind) \($0.start)-\($0.end) final \($0.isFinal)" } ?? "none", "of", player.markers.map { "\($0.kind.rawValue) \($0.start)-\($0.end) \($0.isFinal)" }, "mode", PlaybackPrefs.introSkip, PlaybackPrefs.creditsSkip, "next", player.nextEpisode?.episodeLabel ?? "-", "upnext", player.upNextShown, "server", player.item?.server ?? "-")
            case "playpick": var found = Suggestions.list().filter { $0.kind == .movie }; if found.isEmpty { found = LibraryStore.shared.sources.flatMap { LibraryStore.shared.items($0) ?? [] }.filter { $0.kind == .movie } }; if let one = found.dropFirst(Int(arg) ?? 0).first { player.play(one, from: 900) }
            case "playhdr":
                // The first 4K film with HDR; only the details say which have it.
                for one in LibraryStore.shared.sources.flatMap({ LibraryStore.shared.items($0) ?? [] }).filter({ $0.kind == .movie && $0.media.contains { $0.videoResolution?.lowercased().contains("4k") == true || $0.videoResolution == "2160" } }).prefix(20) {
                    guard let full = try? await store.anyClient?.item(one.ratingKey), let hdr = full.media.first?.hdr else { continue }
                    print("HDR film:", hdr); player.play(full, from: 900); break
                }
            case "again": player.tryAgain()
            case "full":
                // full:on, full:off, or the other one; waits until it's there.
                guard let w = window else { break }
                let is_ = w.styleMask.contains(.fullScreen), to = arg.isEmpty ? !is_ : arg == "on"
                if to, !is_ { NSApp.setActivationPolicy(.regular); await front(w); w.collectionBehavior.remove([.fullScreenAuxiliary, .fullScreenNone]); w.collectionBehavior.insert(.fullScreenPrimary) }
                if to != is_ {
                    print("FULL before: style", w.styleMask.rawValue, "behaviour", w.collectionBehavior.rawValue, "delegate", w.delegate.map { "\(type(of: $0))" } ?? "-", "sheet", w.attachedSheet != nil, "screen", w.screen != nil, "active space", w.isOnActiveSpace, "can", w.validateUserInterfaceItem(NSMenuItem(title: "", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")))
                    let seen = ["willEnter", "didEnter", "willExit", "didExit"].map { name in NotificationCenter.default.addObserver(forName: Notification.Name("NSWindow\(name.prefix(1).uppercased())\(name.dropFirst())FullScreenNotification"), object: w, queue: .main) { _ in print("FULL", name) } }
                    DispatchQueue.main.async { w.toggleFullScreen(nil) }
                    for _ in 0..<40 where w.styleMask.contains(.fullScreen) != to { try? await Task.sleep(for: .milliseconds(100)) }
                    seen.forEach(NotificationCenter.default.removeObserver)
                }
                try? await Task.sleep(for: .seconds(1.5))
                print("FULL", is_, "->", w.styleMask.contains(.fullScreen), w.frame)
            case "second":
                // The film a second time, over the lower third of the window: do both show the same frame?
                if let root = window?.contentView?.layer {
                    let copy = player.engine.openSecond()
                    copy.frame = CGRect(x: 0, y: root.isGeometryFlipped ? root.bounds.height * 0.62 : 0, width: root.bounds.width, height: root.bounds.height * 0.38)
                    copy.videoGravity = .resize; copy.zPosition = 1000
                    // The other way round, to tell the two apart.
                    copy.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
                    root.addSublayer(copy)
                }
            case "side": withAnimation { nav.columns = arg == "off" ? .detailOnly : .all }
            case "down":
                // down:<points>: scrolls the page.
                var all = [window?.contentView].compactMap { $0 }, found: NSScrollView?
                while let v = all.popLast() { if let s = v as? NSScrollView, s.frame.width > 700, s.frame.height > (found?.frame.height ?? 300) { found = s }; all += v.subviews }
                if let found { found.contentView.scroll(to: NSPoint(x: found.contentView.bounds.minX, y: found.contentView.bounds.minY + (Double(arg) ?? 0))); found.reflectScrolledClipView(found.contentView) } else { print("nothing to scroll") }
            case "bars":
                // What's at the top in full screen: every window, and the views of the toolbar's own.
                func dump(_ v: NSView, _ depth: Int) {
                    guard depth < 9 else { return }
                    var extra = ""
                    if let e = v as? NSVisualEffectView { extra = " material \(e.material.rawValue) state \(e.state.rawValue) blend \(e.blendingMode.rawValue)" }
                    if let bg = v.layer?.backgroundColor { extra += " bg \(bg)" }
                    print("BARS", String(repeating: "  ", count: depth), type(of: v), v.frame, v.isHidden ? "hidden" : "", v.alphaValue, extra)
                    for sub in v.subviews { dump(sub, depth + 1) }
                }
                for w in NSApp.windows where w.isVisible {
                    print("BARS window", type(of: w), w.frame, "level", w.level.rawValue, "opaque", w.isOpaque, "bg", w.backgroundColor ?? .clear, "contentLayout", w.contentLayoutRect)
                    if String(describing: type(of: w)).contains("FullScreen") || String(describing: type(of: w)).contains("Toolbar"), let frame = w.contentView?.superview { dump(frame, 0) }
                }
                if let w = window, let frame = w.contentView?.superview {
                    for sub in frame.subviews { print("BARS main frame sub", type(of: sub), sub.frame, sub.isHidden) }
                }
            case "ambient":
                // How often the light was made since the last look, and how long each took.
                let n = AmbientGlow.renders, t = AmbientGlow.spent
                AmbientGlow.renders = 0; AmbientGlow.spent = 0
                print("AMBIENT renders", n, "avg ms", n > 0 ? String(format: "%.2f", t / Double(n) * 1000) : "-")
            case "history": nav.choose(.history)
            case "going": print("GOING", (HomePage.last?.going ?? []).map { "\($0.showName) \($0.episodeLabel ?? "") at \(Int($0.resumeSeconds ?? 0)) seen \($0.lastViewedAt ?? 0)" })
            case "tonext": player.playNext()
            case "watchcredits": player.dismissUpNext()
            case "cwout":
                // Continue Watching without its first, then (cwout:back) with it again.
                let shown = HomePage.last?.going ?? []
                print("CW before", ContinueWatching.shared.filter(shown).map(\.title))
                if arg == "back" { shown.forEach(ContinueWatching.shared.played) } else if let first = ContinueWatching.shared.filter(shown).first { ContinueWatching.shared.remove(first) }
                try? await Task.sleep(for: .milliseconds(600))
                print("CW after", ContinueWatching.shared.filter(shown).map(\.title), "menu offers", shown.map { ContinueWatching.shared.contains($0) })
            case "closefront":
                // What ⌘W would do in each window.
                for w in NSApp.windows where w.isVisible { print("CLOSE", type(of: w), w.identifier?.rawValue ?? "-", w.title, "closes", player.isOpen && PlayerKeys.isPlayers(w) ? "the player" : "the window") }
            case "fill": PlayerChrome.shared.fill(arg != "off")
            case "season": withAnimation(.smooth(duration: 0.25)) { PlayerChrome.shared.season = Int(arg) }
            case "notch":
                // Is the strip beside the camera filled, and does macOS show it?
                guard let w = window else { print("NOTCH no window"); break }
                print("NOTCH shaded", NotchStrip.shared.isShaded, "player's", NotchStrip.shared.playerShade?.opacity ?? -1)
                print("NOTCH full", w.styleMask.contains(.fullScreen), "frame", w.frame, "screen", w.screen?.frame ?? .zero, "height", NotchStrip.height(over: w))
                if let strip = NotchStrip.shared.window { print("NOTCH strip", strip.frame, "visible", strip.isVisible, "seen", strip.occlusionState.contains(.visible), "space", strip.isOnActiveSpace, "light", NotchStrip.shared.light.frame, NotchStrip.shared.light.opacity, NotchStrip.shared.light.contents != nil) }
                for i in CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]] ?? [] {
                    if let b = i["kCGWindowBounds"] as? [String: CGFloat], (b["Width"] ?? 0) > 1000 { print("NOTCH onscreen", i["kCGWindowOwnerName"] ?? "", i["kCGWindowNumber"] ?? "", "layer", i["kCGWindowLayer"] ?? "", "y", b["Y"] ?? 0, "h", b["Height"] ?? 0) }
                }
                if parts.count > 1, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                    // Everything of ours on the screen, as it lies there.
                    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                    if let image = unsafeBitCast(symbol, to: Capture.self)(.infinite, 1, 0, 0)?.takeRetainedValue() { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts.dropFirst().joined(separator: ":"))) }
                }
            case "trail":
                // trail:<seconds>: how far what lies over the picture is behind the window's size, frame by frame. Its top strip is a view of ours as wide as all of it.
                func strip(_ view: NSView) -> NSView? { String(describing: type(of: view)) == "Strip" ? view : view.subviews.lazy.compactMap(strip).first }
                let until = Date().addingTimeInterval(Double(arg) ?? 2)
                Task { @MainActor in
                    var worst = 0.0, behind = 0, all = 0, last = 0.0
                    while Date() < until {
                        if let content = window?.contentView, let one = strip(content) {
                            let off = content.bounds.width - one.convert(one.bounds, to: content).width
                            all += 1; if abs(off) > 1 { behind += 1 }; worst = max(worst, abs(off))
                            if content.bounds.width != last { last = content.bounds.width; print("TRAIL window", last, "off", off) }
                        }
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    print("TRAIL looks", all, "behind", behind, "most", worst)
                }
            case "scrollto":
                // scrollto:<pt>: the page in front, that far down.
                func scrollers(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollers) }
                if let content = window?.contentView, let page = scrollers(content).reversed().max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                    page.contentView.scroll(to: NSPoint(x: 0, y: (Double(arg) ?? 0) - page.contentInsets.top)); page.reflectScrolledClipView(page.contentView)
                }
            case "rowto":
                // rowto:<height>:<x>:<y>: every list that is that high (0: any), in any window, scrolled to there.
                func scrollers(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollers) }
                let high = Double(arg) ?? 0, x = parts.count > 2 ? Double(parts[2]) ?? 0 : 0, y = parts.count > 3 ? Double(parts[3]) ?? 0 : 0
                for each in NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(scrollers) where high == 0 || abs(each.frame.height - high) < 1 {
                    print("ROW", each.frame.size, "holds", each.documentView?.frame.size ?? .zero, "top", each.contentInsets.top)
                    each.contentView.scroll(to: NSPoint(x: x == 0 ? each.contentView.bounds.minX : x - each.contentInsets.left, y: y - each.contentInsets.top)); each.reflectScrolledClipView(each.contentView)
                }
            case "stripshot":
                // stripshot:<png>: the strip beside the camera and the top of the window under it, put together as they lie, wherever that is on.
                guard let strip = NotchStrip.shared.window, let page = window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { print("STRIP none"); break }
                typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                let take = unsafeBitCast(symbol, to: Capture.self)
                guard let below = take(.null, 1 << 3, UInt32(page.windowNumber), 1)?.takeRetainedValue(), let above = take(.null, 1 << 3, UInt32(strip.windowNumber), 1)?.takeRetainedValue() else { print("STRIP no picture"); break }
                let scale = Double(below.width) / page.frame.width, high = 160.0
                if let context = CGContext(data: nil, width: below.width, height: Int(high * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    context.scaleBy(x: scale, y: scale)
                    let top = strip.frame.maxY
                    for (image, frame) in [(below, page.frame), (above, strip.frame)] { context.draw(image, in: CGRect(x: frame.minX - page.frame.minX, y: high - (top - frame.minY), width: frame.width, height: frame.height)) }
                    if let made = context.makeImage() { try? NSBitmapImageRep(cgImage: made).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg)) }
                }
                print("STRIP", strip.frame, "page", page.frame, "alpha", strip.alphaValue)
            case "marks":
                // What the server knows of intros and credits: marks:<title>, read only.
                for source in store.sources {
                    for show in (store.items(source) ?? []) where show.kind == .show && show.title.lowercased() == arg.lowercased() {
                        guard let client = store.client(for: show), let all = try? await client.episodes(ofShow: show.ratingKey) else { continue }
                        for e in all {
                            guard let full = try? await client.item(e.ratingKey) else { continue }
                            func day(_ t: Int?) -> String { t.map { Date(timeIntervalSince1970: Double($0)).formatted(.iso8601.dateSeparator(.dash).year().month().day().timeSeparator(.colon).time(includingFractionalSeconds: false)) } ?? "-" }
                            print("MARKS", full.server?.prefix(4) ?? "", "added", day(full.addedAt), "updated", day(full.updatedAt), "seen", day(full.lastViewedAt), "count", full.viewCount ?? 0, "at", Int((full.viewOffset ?? 0) / 1000), full.episodeLabel ?? "", full.title, "|", full.markers.map { "\($0.kind.rawValue) \($0.start.clock)-\($0.end.clock)" }.joined(separator: ", "), "| chapters", full.chapters.map { "\($0.title) \($0.start.clock)" }.joined(separator: ", "))
                        }
                    }
                }
            case "respond":
                // How long until the film really stands still, or moves.
                let t0 = CACurrentMediaTime(), at = player.engine.currentTime, starts = !player.isPlaying
                player.togglePlay()
                if starts { while player.engine.currentTime <= at + 0.001, CACurrentMediaTime() - t0 < 3 { try? await Task.sleep(for: .milliseconds(3)) }; print(String(format: "MOVES %.0f ms after asked", (CACurrentMediaTime() - t0) * 1000)) }
            case "frame":
                // frame:n:times:pause between — steps, then says which frame of the numbered test film is on the screen.
                let times = Int(parts.count > 2 ? parts[2] : "") ?? 1, pause = Int(parts.count > 3 ? parts[3] : "") ?? 600
                for _ in 0..<times {
                    let t0 = CACurrentMediaTime(), was = numbered(player)
                    player.step(Int(arg) ?? 1)
                    while numbered(player) == was, CACurrentMediaTime() - t0 < Double(pause) / 1000 { try? await Task.sleep(for: .milliseconds(4)) }
                    let took = CACurrentMediaTime() - t0
                    try? await Task.sleep(for: .milliseconds(max(0, pause - Int(took * 1000))))
                    print(String(format: "FRAME %@ was %d now %d, time %.4f (= %.2f), changed after %.0f ms, buffering %@", arg, was, numbered(player), player.time, player.time * 24, took * 1000, "\(player.isBuffering)"))
                }
            case "space":
                // The key as the player's own handler gets it, without sending it through the app.
                if let window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) { let was = player.isPlaying; print("SPACE handled", PlayerKeys.handle(e), "main", window.isMainWindow, "playing", was, "->", player.isPlaying) }
            // The key as the player gets it: press:keycode:character:shift
            case "press": if let window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: parts.count > 3 ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: parts[2], charactersIgnoringModifiers: parts[2], isARepeat: false, keyCode: UInt16(arg) ?? 0) { print("PRESS", arg, Shortcut(e)?.label ?? "-", Shortcuts.shared.action(for: e)?.title ?? "nothing", PlayerKeys.handle(e)) }
            case "timeflip": withAnimation(.smooth(duration: 0.35)) { PlayerChrome.shared.showsRemaining.toggle() }
            case "volume": if let step = Float(arg) { player.turn(by: step) }; PlayerChrome.shared.showVolume()
            case "mute": player.muted.toggle(); PlayerChrome.shared.showVolume()
            case "flash": PlayerChrome.shared.flash(arg); try? await Task.sleep(for: .milliseconds(300)); print("FLASH", arg, PlayerChrome.shared.flash?.symbol ?? "gone", "playing", player.isPlaying, "seen", NSApp.occlusionState.contains(.visible)); photograph(to: parts.dropFirst(2).joined(separator: ":"))
            case "tapplay": player.togglePlay(); PlayerChrome.shared.flash(player.isPlaying ? "play.fill" : "pause.fill")
            case "page": PlayerChrome.shared.panelStart = arg
            case "dropsound": player.engine.dropSoundForTesting()
            case "sounds":
                // Is sounding out words on bytes the same as on text, and how much quicker?
                let words = Array(Set(LibraryStore.shared.sources.flatMap { LibraryStore.shared.items($0) ?? [] }.flatMap { NameIndex.words($0.title) + $0.cast.prefix(4).flatMap { NameIndex.words($0.name) } }))
                var t = CACurrentMediaTime(); let slow = words.map(NameIndex.soundSlowly); let a = CACurrentMediaTime() - t
                t = CACurrentMediaTime(); let quick = words.map(NameIndex.sound); let b = CACurrentMediaTime() - t
                print(String(format: "SOUNDS %d words, %d differ, %.1f ms before, %.1f ms now", words.count, zip(slow, quick).filter { $0 != $1 }.count, a * 1000, b * 1000))
                let all = LibraryStore.shared.sources.flatMap { LibraryStore.shared.items($0) ?? [] }
                t = CACurrentMediaTime(); let n = NameIndex(all).count; print(String(format: "INDEX %d items %.1f ms", n, (CACurrentMediaTime() - t) * 1000))
            case "reel": reel(to: arg, seconds: Double(parts.count > 2 ? parts[2] : "") ?? 1)
            case "topreel": reel(to: arg, seconds: Double(parts.count > 2 ? parts[2] : "") ?? 1, top: Double(parts.count > 3 ? parts[3] : "") ?? 200)
            case "click": click(Double(arg) ?? 0, Double(parts.count > 2 ? parts[2] : "") ?? 0, count: Int(parts.count > 3 ? parts[3] : "") ?? 1)
            case "hostclick": click(Double(arg) ?? 0, Double(parts.count > 2 ? parts[2] : "") ?? 0, other: true)
            case "hover": move(Double(arg) ?? 0, Double(parts.count > 2 ? parts[2] : "") ?? 0)
            case "key": key(UInt16(arg) ?? 0, parts.count > 2 ? parts[2] : "")
            case "search": nav.search = arg
            case "barhover": PlayerChrome.shared.poke(); PlayerChrome.shared.pretendedHover = Double(arg).map { CGFloat($0) }
            case "typein":
                // typein:<text>: into the first text field of the window in front, as if clicked; then typed. "typed" says who has the cursor.
                func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
                if let window = typedIn, let one = window.contentView?.superview.flatMap(field) { window.makeFirstResponder(one); (window.firstResponder as? NSTextView)?.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0)) }
            case "typed":
                let window = typedIn, editor = window?.firstResponder as? NSTextView
                print("TYPED", window?.title ?? "-", window?.firstResponder.map { "\(type(of: $0))" } ?? "-", "in", editor?.delegate.map { "\(type(of: $0))" } ?? "-", "text '\(editor?.string ?? "")'", "search '\(nav.search)' settings '\(SettingsPart.nav.text)'")
            case "back": nav.back()
            case "size": window?.setContentSize(NSSize(width: Double(arg) ?? 1280, height: Double(parts.count > 2 ? parts[2] : "") ?? 820))
            case "net":
                if let base = store.anyClient?.baseURL, let url = URL(string: base + "/dev/net?kbps=\(arg)" + (parts.count > 2 ? "&chaos=\(parts[2])" : "")) { _ = try? await URLSession.shared.data(from: url) }
            case "stats": player.showsStats = true
            // trace:<s>: ten times a second what plays, how much is in hand and whether a picture is up. Runs beside the steps that follow.
            case "trace":
                let until = Date().addingTimeInterval(Double(arg) ?? 60), began = Date()
                Task { @MainActor in
                    var last = (0, 0), blank = 0, sizes = ""
                    while Date() < until {
                        for _ in 0..<6 {
                            if player.isOpen, !player.isStarting, !player.engine.showsPicture { blank += 1 }
                            if let b = player.engine.display.sampleBufferRenderer.displayedPixelBuffer() { sizes = "\(CVPixelBufferGetWidth(b))x\(CVPixelBufferGetHeight(b))" }
                            try? await Task.sleep(for: .milliseconds(16))
                        }
                        let counts = player.engine.frameCounts
                        let mode = switch player.mode { case .direct: "original"; case .converted(let r): r.copies ? "copy" : "\(r.kbps)" }
                        print(String(format: "TR %.2f t %.2f start %d wait %d play %d mode %@ ahead %.1f bps %.0f stalls %d switches %d blank %d late %d given %d", Date().timeIntervalSince(began), player.time, player.isStarting ? 1 : 0, player.isBuffering ? 1 : 0, player.isPlaying ? 1 : 0,
                                     mode, player.stats.aheadSeconds, (Throughput.shared.bitsPerSecond ?? 0) / 1000, player.stats.stalls, player.stats.switches, blank, counts.late - last.1, counts.given), sizes, player.problem ?? "")
                        last = counts; blank = 0
                    }
                }
            case "chrome": PlayerChrome.shared.poke()
            case "scrub":
                // scrub:<where 0-1, on pressing>:<lift pt>:<sideways pt> — the finger goes from where it is to that lift and that far
                // sideways, in 30 moves through the real path, and stays held.
                let c = PlayerChrome.shared, w = c.barWidth
                if c.scrub == nil { print("SCRUB start: time", player.time, "duration", player.duration, "bar", w) }
                if c.scrub == nil { let x = CGFloat(Double(arg) ?? 0.5) * w; c.scrub = ScrubDrag(x: x, width: w); scrubFinger = CGPoint(x: x, y: 0) }
                guard var drag = c.scrub else { break }
                let from = scrubFinger, to = CGPoint(x: from.x + CGFloat(parts.count > 3 ? Double(parts[3]) ?? 0 : 0), y: -CGFloat(parts.count > 2 ? Double(parts[2]) ?? 0 : 0))
                for i in 1...30 {
                    let t = CGFloat(i) / 30
                    if drag.move(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t, width: w) { print("SCRUB felt: band \(drag.band) at \(String(format: "%.4f", drag.at))") }
                    if drag.settle(at: CGFloat(player.time / max(player.duration, 1)), width: w, near: 5) { print("SCRUB", drag.isHome ? "home" : "left home", "at \(String(format: "%.4f", drag.at)) film \(String(format: "%.4f", player.time / player.duration))") }
                    c.scrub = drag
                    try? await Task.sleep(for: .milliseconds(12))
                }
                scrubFinger = to
                print("SCRUB at", String(format: "%.4f", drag.at), "band", drag.band, "lift", drag.lift, "bar", Int(w), "time", (Double(drag.at) * player.duration).clock)
            case "fine":
                // How near the film's own frame is, and how the preview is doing.
                guard let drag = PlayerChrome.shared.scrub else { break }
                let at = Double(drag.at) * player.duration
                print(String(format: "FINE wants %.3f has %.3f band %d", at, player.fine.nearest(at)?.at ?? -1, drag.band))
            case "throw":
                // throw:<x>:<y>:<dx>:<dy>[:<ms>] — drags from there by that much in so many milliseconds, and lets go at once.
                guard let window, let x = Double(arg), parts.count > 4, let y = Double(parts[2]), let dx = Double(parts[3]), let dy = Double(parts[4]) else { break }
                await front(window)
                let steps = max((parts.count > 5 ? Double(parts[5]) ?? 160 : 160) / 16, 2)
                for i in 0...Int(steps) + 1 {
                    let t = min(Double(i) / steps, 1), type: NSEvent.EventType = i == 0 ? .leftMouseDown : i > Int(steps) ? .leftMouseUp : .leftMouseDragged
                    if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x + dx * t, y: window.frame.height - y - dy * t), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                print("THROW let go")
            case "specials":
                // Which question brings the specials of every show in one go.
                for source in store.sources { guard let client = store.client(source.server) as? PlexClient, source.library.kind == .shows else { continue }
                    for query in [[("type", "3"), ("season.index", "0")], [("type", "3"), ("index", "0")], [("type", "3")], [("type", "4"), ("season.index", "0")]] {
                        let began = Date()
                        let box = try? await client.container("/library/sections/\(source.library.id)/all", query + [("excludeElements", "Image,UltraBlurColors,Field,Guid"), ("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "5000")], keep: false)
                        let all = box?.records("Metadata") ?? []
                        print("SPECIALS", query.map { $0.0 + "=" + $0.1 }, "count", all.count, "of season 0:", all.filter { ($0.int("type") == nil && $0.string("type") == "season" ? $0.int("index") : $0.int("parentIndex")) == 0 }.count, "leaf", all.first?.int("leafCount") ?? -1, String(format: "%.2f s", Date().timeIntervalSince(began)))
                    }
                }
            case "dragbar":
                // dragbar:<from 0-1>:<to 0-1>:<lift>: takes hold of the timeline, moves up and over, waits for Escape from elsewhere, moves on, lets go.
                guard let w = window, let from = Double(arg), parts.count > 3, let to = Double(parts[2]), let lift = Double(parts[3]) else { break }
                await front(w)
                let c = PlayerChrome.shared, bar = c.barFrame
                func press(_ type: NSEvent.EventType, _ share: Double, _ up: Double) {
                    let at = NSPoint(x: bar.minX + bar.width * share, y: w.frame.height - bar.midY + up)
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                }
                func say(_ what: String) { print("DRAGBAR", what, String(format: "at %@ time %.2f playing \(player.isPlaying)", c.scrub.map { String(format: "%.4f", $0.at) } ?? "-", player.time)) }
                say("before")
                press(.leftMouseDown, from, 0)
                for i in 1...20 { try? await Task.sleep(for: .milliseconds(16)); let t = Double(i) / 20; press(.leftMouseDragged, from + (to - from) * t, lift * t) }
                try? await Task.sleep(for: .milliseconds(250)); say("held")
                if let shot = UserDefaults.standard.string(forKey: "holdShot") { photograph(to: shot) }
                try? await Task.sleep(for: .seconds(2.5)); say("after Escape")
                photograph(to: (UserDefaults.standard.string(forKey: "holdShot") ?? "/tmp/x") + ".after.png")
                press(.leftMouseDragged, to + 0.05, lift); try? await Task.sleep(for: .milliseconds(150)); say("moved on")
                press(.leftMouseUp, to + 0.05, lift); try? await Task.sleep(for: .milliseconds(600)); say("let go")
            case "dragsort":
                // dragsort:<x>:<y>:<way down>[:esc] — takes hold there and moves, without the real pointer; with "esc", Escape on the way, then lets go.
                guard let window = window?.attachedSheet ?? window, let x = Double(arg), parts.count > 3, let y = Double(parts[2]), let way = Double(parts[3]) else { break }
                await front(window)
                func mouse(_ type: NSEvent.EventType, _ by: Double) {
                    let at = NSPoint(x: x, y: window.frame.height - y - by)
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                }
                mouse(.leftMouseDown, 0)
                for i in 1...20 { try? await Task.sleep(for: .milliseconds(16)); mouse(.leftMouseDragged, way * Double(i) / 20) }
                try? await Task.sleep(for: .milliseconds(300))
                if let shot = UserDefaults.standard.string(forKey: "holdShot") { photograph(to: shot) }
                print("DRAGSORT held")
                if parts.count > 4 {
                    if parts[4] == "hold" { try? await Task.sleep(for: .seconds(2)) } // Escape comes from elsewhere.
                    else if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(e, atStart: false) }
                    try? await Task.sleep(for: .milliseconds(700))
                    mouse(.leftMouseDragged, way * 1.3)
                    try? await Task.sleep(for: .milliseconds(200))
                }
                mouse(.leftMouseUp, way)
                print("DRAGSORT let go")
            case "scrubend":
                guard let drag = PlayerChrome.shared.scrub else { break }
                PlayerChrome.shared.scrub = nil
                if drag.isHome { print("SCRUB let go at home, time", player.time); break }
                player.jump(to: Double(drag.at) * player.duration, remember: true)
                print("SCRUB ended at", String(format: "%.1f", Double(drag.at) * player.duration))
            case "hevc":
                // hevc:<part of a title>[:get]: would the server make HEVC; and with "get", its first pieces into a file, then stopped.
                let name = arg.replacingOccurrences(of: "_", with: " ")
                if let listed = store.movieSources.lazy.compactMap({ store.items($0)?.first { $0.title.localizedStandardContains(name) } }).first, let client = store.client(for: listed), let item = try? await client.item(listed.ratingKey), let media = item.media.first, let part = media.part {
                    var request = ConversionRequest(item: item, media: media, part: part, session: UUID().uuidString.lowercased(), offset: 60, bitrate: 1200, width: 1280, height: 720, audio: part.streams.first { $0.kind == .audio }, burn: nil)
                    let can = await client.makesHEVC(request)
                    print("HEVC \(item.title): \(can)")
                    if parts.count > 2 {
                        request.hevc = can
                        let file = URL(fileURLWithPath: parts[2...].joined(separator: ":"))
                        if let url = client.conversion(request) {
                            let saver = ConversionSaver(url: url, headers: client.conversionHeaders(session: request.session), file: file, mobileData: true)
                            let task = Task { try await saver.run { seconds, bytes in print("HEVC got \(seconds) s, \(bytes) bytes"); if seconds >= 4 { withUnsafeCurrentTask { $0?.cancel() } } } }
                            do { try await task.value } catch { print("HEVC ended: \(error)") }
                            await client.stopConversion(request.session)
                        }
                    }
                }
            case "front": NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
            case "filterpanel": nav.pressed = "Filter"
            // filter:<list>:<its JSON in Base64>; popscroll:<pt>: the open popover, that far down.
            case "filter": UserDefaults.standard.set(parts.count > 2 ? Data(base64Encoded: parts[2]).flatMap { String(data: $0, encoding: .utf8) } : nil, forKey: arg)
            // fits:<library>:<filter in Base64>: which of it that leaves.
            case "fits":
                if let json = Data(base64Encoded: parts.count > 2 ? parts[2] : "").flatMap({ String(data: $0, encoding: .utf8) }), let wanted = PartFilter(rawValue: json), let source = store.sources.first(where: { $0.library.id == arg }) {
                    let same = PartFilter(rawValue: wanted.rawValue).map { $0.isLike(wanted) } ?? false
                    print("FITS", json, wanted.apply(store.items(source) ?? []).map(\.ratingKey).sorted().joined(separator: ","), same ? "kept" : "LOST", "|", FilmFilter.kit.chips(wanted).map(\.title).joined(separator: " + "))
                }
            case "savefilter": if let f = Data(base64Encoded: parts.count > 2 ? parts[2] : "").flatMap({ PartFilter(rawValue: String(decoding: $0, as: UTF8.self)) }) { FilmFilter.saved.keep(f, as: arg.replacingOccurrences(of: "_", with: " ")) } else { FilmFilter.saved.all.forEach(FilmFilter.saved.remove) }
            case "popscroll":
                func scroller(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(scroller).first }
                if let pop = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") })?.contentView, let page = scroller(pop) { page.contentView.scroll(to: NSPoint(x: 0, y: min(Double(arg) ?? 0, (page.documentView?.frame.height ?? 0) - page.contentView.bounds.height))); page.reflectScrolledClipView(page.contentView) }
            case "place":
                // place:built-in, or part of another screen's name: the window in the middle of it.
                if let s = NSScreen.screens.first(where: { $0.localizedName.lowercased().contains(arg.lowercased()) }), let w = window { w.setFrameOrigin(NSPoint(x: s.frame.midX - w.frame.width / 2, y: s.frame.midY - w.frame.height / 2)) }
            case "whereabouts": print("SPACE active", NSApp.isActive, "key", NSApp.keyWindow.map { "\(type(of: $0))" } ?? "-", NSApp.windows.filter { $0.isVisible }.map { "\(type(of: $0)) \($0.isOnActiveSpace ? "here" : "elsewhere")\($0.styleMask.contains(.fullScreen) ? " full" : "")" })
            case "run":
                // run:/path/to/tool — a helper outside the app, at just this moment (switching Spaces, ⌘Tab).
                let tool = Process(); tool.executableURL = URL(fileURLWithPath: arg); tool.arguments = Array(parts.dropFirst(2))
                try? tool.run()
                while tool.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
            case "extras", "extra":
                // extras:<ratingKey or part of a title> opens the page with all of them; extra:<same>:<number>[@sec] plays one.
                let wanted = arg.lowercased().replacingOccurrences(of: "_", with: " ")
                guard let short = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.ratingKey == arg || $0.title.lowercased().hasPrefix(wanted) }),
                      let whole = try? await store.client(for: short)?.item(short.ratingKey) else { print("EXTRAS no item"); break }
                let found = await ExtraVideos.load(whole)
                print("EXTRAS", whole.title, found.map { "\(ExtraVideos.Kind($0).title): \($0.title) [\($0.server ?? "-") \($0.media.map { "\($0.bitrate ?? 0)" }.joined(separator: "/"))]" })
                if parts[0] == "extras" { nav.open(.extras(of: whole, items: found)) }
                else {
                    let bits = (parts.count > 2 ? parts[2] : "0").split(separator: "@")
                    if let i = Int(bits[0]), found.indices.contains(i) { player.play(found[i], from: bits.count > 1 ? Double(bits[1]) ?? 0 : 0) }
                }
            case "rawextras":
                // rawextras:<part of a title> — what the server and Plex's own service say about a film's extras, without anything private.
                guard let item = store.sources.lazy.compactMap({ store.items($0)?.first { $0.title.localizedCaseInsensitiveContains(arg.replacingOccurrences(of: "_", with: " ")) } }).first, let client = store.client(for: item) else { print("rawextras: none"); break }
                func show(_ name: String, _ url: URL?, _ headers: [String: String]) async {
                    do {
                        let data = try await HTTP.data("GET", url, headers: headers, timeout: 15)
                        var text = String(decoding: data, as: UTF8.self)
                        for secret in headers.values where secret.count > 15 { text = text.replacingOccurrences(of: secret, with: "***") }
                        text = text.replacingOccurrences(of: #"X-Plex-Token=[^"&]+"#, with: "X-Plex-Token=***", options: .regularExpression)
                        print("RAW \(name) \(data.count):", text.prefix(3500))
                    } catch { print("RAW \(name) failed", error) }
                }
                print("RAW item", item.title, item.guid ?? "-")
                await show("server", HTTP.url(client.baseURL + "/library/metadata/\(item.ratingKey)/extras"), client.headers)
                if let key = item.guid?.components(separatedBy: "/").last, let token = store.plexUserToken {
                    await show("plex", HTTP.url("https://metadata.provider.plex.tv/library/metadata/\(key)/extras"), PlexIdentity.headers(token: token))
                }
            case "findsubs":
                let found = (try? await player.findSubtitles(language: arg)) ?? []
                print("SUBS", found.map { "\($0.title) \(Int($0.score ?? -1)) exact \($0.exact)" })
                if let pick = found.first, parts.count > 2 {
                    do { try await player.fetch(pick); print("FETCHED now", player.subtitle?.menuTitle ?? "-", "tracks", player.subtitleTracks.count, "cues", player.cues.count) }
                    catch { print("FETCH failed", error.localizedDescription) }
                }
            case "chromestate": let c = PlayerChrome.shared; print("CHROME mini", player.isMini, "visible", c.visible, "drawer", c.drawer.map { "\($0)" } ?? "-", "panel", c.panel.map { "\($0)" } ?? "-", "starting", player.isStarting, "playing", player.isPlaying, "rest", player.rest != nil, "upnext", player.upNextShown)
            case "tracks": PlayerChrome.shared.panel = .tracks
            case "limit": player.setQuality(.limit(kbps: Int(arg) ?? 4000))
            case "decide":
                // Why the server won't convert: decide:<ratingKey>, tries variations of the headers.
                guard let client = store.anyClient, let item = try? await client.item(arg), let media = item.media.first, let part = media.part else { print("decide: no item"); break }
                let session = UUID().uuidString
                let request = ConversionRequest(item: item, media: media, part: part, session: session, offset: 600, bitrate: 4000, width: 1280, height: 720, audio: nil, burn: nil)
                guard let start = client.conversion(request) else { break }
                let variants: [(String, (inout [String: String]) -> Void)] = [
                    ("as is", { _ in }),
                    ("same session", { $0["X-Plex-Session-Identifier"] = session }),
                    ("no session header", { $0["X-Plex-Session-Identifier"] = nil }),
                    ("platform iOS", { $0["X-Plex-Platform"] = "iOS" }),
                    ("no accept", { $0["Accept"] = nil }),
                    ("bare", { h in h = ["X-Plex-Token": h["X-Plex-Token"] ?? "", "X-Plex-Client-Identifier": h["X-Plex-Client-Identifier"] ?? ""] }),
                ]
                for (name, change) in variants {
                    for endpoint in ["decision", "start.m3u8"] {
                        guard let url = URL(string: start.absoluteString.replacingOccurrences(of: "start.m3u8", with: endpoint)) else { continue }
                        var r = URLRequest(url: url)
                        var headers = client.headers
                        change(&headers)
                        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
                        if let (data, response) = try? await URLSession.shared.data(for: r), let http = response as? HTTPURLResponse {
                            print("decide \(name) \(endpoint) → \(http.statusCode) \(String(decoding: data.prefix(endpoint == "decision" ? 1400 : 120), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))")
                        }
                    }
                }
            case "server":
                if let client = store.anyClient, let data = try? await HTTP.data("GET", URL(string: client.baseURL + "/"), headers: client.headers) {
                    if let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let container = root["MediaContainer"] as? [String: Any] {
                        for (k, v) in container.sorted(by: { $0.key < $1.key }) where !["ownerFeatures", "machineIdentifier", "myPlexUsername", "Directory"].contains(k) { print("server \(k) = \(v)") }
                    }
                }
            case "convtest":
                // Why a conversion is turned away: convtest:<ratingKey>:<conv|app|fixed> (which playback session the headers name)
                guard let client = store.anyClient, let item = try? await client.item(arg), let media = item.media.first, let part = media.part else { print("convtest: no item"); break }
                let how = parts.count > 2 ? parts[2] : "conv", fixed = UUID().uuidString.lowercased()
                func headers(_ session: String) -> [String: String] {
                    var h = client.conversionHeaders(session: session)
                    if how == "app" { h["X-Plex-Session-Identifier"] = PlexIdentity.session } else if how == "fixed" { h["X-Plex-Session-Identifier"] = fixed }
                    return h
                }
                func start(_ session: String, at offset: Double) async -> String {
                    let request = ConversionRequest(item: item, media: media, part: part, session: session, offset: offset, bitrate: 4000, width: 1280, height: 720, audio: nil, burn: nil)
                    guard let url = client.conversion(request) else { return "no url" }
                    var pre = ""
                    if how.hasSuffix("decide"), let decision = URL(string: url.absoluteString.replacingOccurrences(of: "start.m3u8", with: "decision")) {
                        var d = URLRequest(url: decision); for (k, v) in headers(session) { d.setValue(v, forHTTPHeaderField: k) }
                        if let (_, resp) = try? await HTTPPlain.session.data(for: d), let h = resp as? HTTPURLResponse { pre = "decision \(h.statusCode) " }
                    }
                    var r = URLRequest(url: url); for (k, v) in headers(session) { r.setValue(v, forHTTPHeaderField: k) }
                    guard let (data, response) = try? await HTTPPlain.session.data(for: r), let http = response as? HTTPURLResponse else { return "no answer" }
                    var out = pre + "\(http.statusCode)"
                    if let text = String(data: data, encoding: .utf8), let line = text.split(separator: "\n").first(where: { !$0.hasPrefix("#") }), let next = URL(string: String(line), relativeTo: url) {
                        var r2 = URLRequest(url: next.absoluteURL); for (k, v) in headers(session) { r2.setValue(v, forHTTPHeaderField: k) }
                        if let (_, resp2) = try? await HTTPPlain.session.data(for: r2), let h2 = resp2 as? HTTPURLResponse { out += " variant \(h2.statusCode)" }
                    }
                    return out
                }
                func stop(_ session: String) async -> Int {
                    guard let url = HTTP.url(client.baseURL + "/video/:/transcode/universal/stop", [("session", session)]) else { return -1 }
                    var r = URLRequest(url: url); for (k, v) in headers(session) { r.setValue(v, forHTTPHeaderField: k) }
                    guard let (_, response) = try? await HTTPPlain.session.data(for: r), let http = response as? HTTPURLResponse else { return -2 }
                    return http.statusCode
                }
                var line = "convtest \(how):"
                if how == "reuse" {
                    // The same name again after it was stopped: does the server take it?
                    let one = UUID().uuidString.lowercased()
                    print("convtest reuse: start \(await start(one, at: 600)) stop \(await stop(one))")
                    try? await Task.sleep(for: .seconds(2))
                    print("convtest reuse: again \(await start(one, at: 640)) again \(await start(one, at: 680)) stop \(await stop(one))")
                    break
                }
                if how == "polldecide" {
                    let began = Date()
                    while Date().timeIntervalSince(began) < 70 {
                        let session = UUID().uuidString.lowercased()
                        let got = await start(session, at: 600 + Date().timeIntervalSince(began))
                        let stopped = await stop(session)
                        print(String(format: "poll %4.0f s: %@ stop %d", Date().timeIntervalSince(began), got, stopped))
                        if got.contains(" 400"), let data = try? await HTTP.data("GET", URL(string: client.baseURL + "/transcode/sessions"), headers: client.headers),
                           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let box = root["MediaContainer"] as? [String: Any] {
                            for t in box["TranscodeSession"] as? [[String: Any]] ?? [] { print("   transcode", t["key"] ?? "", t["videoDecision"] ?? "", "throttled", t["throttled"] ?? "", "progress", t["progress"] ?? "", "speed", t["speed"] ?? "") }
                            if let data2 = try? await HTTP.data("GET", URL(string: client.baseURL + "/status/sessions"), headers: client.headers), let r2 = (try? JSONSerialization.jsonObject(with: data2)) as? [String: Any], let b2 = r2["MediaContainer"] as? [String: Any] {
                                for m in b2["Metadata"] as? [[String: Any]] ?? [] { let p = m["Player"] as? [String: Any] ?? [:]; print("   session", p["product"] ?? "", p["state"] ?? "", (m["Session"] as? [String: Any])?["id"] ?? "", (m["TranscodeSession"] as? [String: Any])?["key"] ?? "-") }
                            }
                            break
                        }
                        try? await Task.sleep(for: .seconds(5))
                    }
                    break
                }
                let one = UUID().uuidString.lowercased()
                for (i, offset) in [600.0, 630, 660, 690].enumerated() {
                    let session = how.hasPrefix("same") ? one : UUID().uuidString.lowercased()
                    line += " start\(i) \(await start(session, at: offset))"
                    try? await Task.sleep(for: .seconds(1))
                    if how != "same" { line += " stop \(await stop(session))" }
                }
                if how == "same" { line += " stop \(await stop(one))" }
                print(line)
            case "rest": player.showRestForTesting(arg == "still" ? .stillWatching : .slept)
            case "autostarts": player.pretendAutoStarts(Int(arg) ?? 3)
            // The demo server as if it didn't answer: what the badge then finds out and says. "back" undoes it.
            case "outage":
                LibraryStore.shared.pretendUnreachable(arg != "back")
                try? await Task.sleep(for: .seconds(arg == "back" ? 1 : 9))
                print("OUTAGE \(LibraryStore.shared.outage)")
            case "sleepin": player.sleep = .at(Date().addingTimeInterval(Double(arg) ?? 3))
            case "upto":
                // upto:<episode ratingKey>:<in|from>
                if let found = try? await store.anyClient?.item(arg) { store.setWatched(upTo: found, including: parts.count < 3 || parts[2] == "in") }
            case "edr":
                // How much brighter than white the screens show right now: above 1, HDR is on screen.
                for screen in NSScreen.screens { print(String(format: "EDR %@ now %.2f potential %.2f layer %@", screen.localizedName, screen.maximumExtendedDynamicRangeColorComponentValue, screen.maximumPotentialExtendedDynamicRangeColorComponentValue, player.engine.display.preferredDynamicRange.rawValue)) }
            case "save":
                // Saves what the server answers to a file: save:<path, "~" for "/">:<file>
                if let client = store.anyClient, let data = try? await HTTP.data("GET", URL(string: client.baseURL + arg.replacingOccurrences(of: "~", with: "/")), headers: client.headers, timeout: 120) {
                    try? data.write(to: URL(fileURLWithPath: parts[2...].joined(separator: ":"))); print("saved \(data.count) bytes")
                } else { print("save: nothing") }
            case "get":
                // Reads from the server, flattened to key paths: get:<path, "~" for "/">:<regex the line must match>
                guard let client = store.anyClient, let data = try? await HTTP.data("GET", URL(string: client.baseURL + arg.replacingOccurrences(of: "~", with: "/")), headers: client.headers),
                      let root = try? JSONSerialization.jsonObject(with: data) else { print("get: nothing"); break }
                let pattern = parts.count > 2 ? parts[2...].joined(separator: ":") : "."
                func walk(_ value: Any, _ path: String) {
                    if let dict = value as? [String: Any] { for (k, v) in dict.sorted(by: { $0.key < $1.key }) { walk(v, path + "." + k) } }
                    else if let list = value as? [Any] { for (i, v) in list.enumerated() { walk(v, path + "[\(i)]") } }
                    else {
                        let line = "\(path) = \(value)"
                        if line.range(of: pattern, options: .regularExpression) != nil, !line.lowercased().contains("token") { print("get", line) }
                    }
                }
                walk(root, "")
            case "probe":
                // What the server says about a film's file: probe:<ratingKey>
                guard let client = store.anyClient, let item = try? await client.item(arg) else { print("probe: no item"); break }
                if let base = client.baseURL as String?, let data = try? await HTTP.data("GET", HTTP.url(base + "/library/metadata/\(arg)", [("checkFiles", "1")]), headers: client.headers) {
                    let text = String(decoding: data, as: UTF8.self)
                    if let at = text.range(of: "\"Part\"") { print("  checkFiles: " + text[at.lowerBound...].prefix(500)) }
                }
                for media in item.media {
                    for part in media.parts {
                        print("probe \(item.title) media \(media.id) \(media.container ?? "?") \(media.videoCodec ?? "?") part \(part.key) size \(part.size ?? -1) file \(part.file ?? "?")")
                        guard let url = client.fileURL(item, media: media, part: part) else { continue }
                        for more in ["?download=1", "?X-Plex-Token=" + (store.plexUserToken ?? ""), "?direct=1"] {
                            var request = URLRequest(url: URL(string: url.absoluteString + more)!)
                            for (k, v) in client.headers { request.setValue(v, forHTTPHeaderField: k) }
                            request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
                            if let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse { print("  \(more.prefix(8)) → \(http.statusCode) \(data.count)", http.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: " | ")) }
                        }
                        for range in ["bytes=0-1023", "bytes=10000000-10001023", nil] {
                            var request = URLRequest(url: url)
                            for (k, v) in client.headers { request.setValue(v, forHTTPHeaderField: k) }
                            if let range { request.setValue(range, forHTTPHeaderField: "Range") } else { request.httpMethod = "HEAD" }
                            if let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse {
                                print("  \(range ?? "HEAD") → \(http.statusCode) \(http.value(forHTTPHeaderField: "Content-Range") ?? "") \(http.value(forHTTPHeaderField: "Content-Type") ?? "") \((200..<300).contains(http.statusCode) ? "\(data.count) bytes" : String(decoding: data.prefix(300), as: UTF8.self))")
                            } else { print("  \(range ?? "HEAD") → no answer") }
                        }
                    }
                }
            case "episodes":
                if let client = store.anyClient, let list = try? await client.episodes(ofShow: arg) {
                    for e in list.prefix(Int(parts.count > 2 ? parts[2] : "") ?? 6) { print("ep \(e.ratingKey) \(e.episodeLabel ?? "") \(e.title) watched \(e.isWatched)") }
                }
            case "inventory":
                // What the files are: inventory:<library title or "all">
                for source in store.sources where arg == "all" || source.library.title == arg.replacingOccurrences(of: "_", with: " ") {
                    for item in store.items(source) ?? [] {
                        if item.media.isEmpty { print("inv\t\(source.library.title)\t\(item.ratingKey)\t\(item.title)\t\(item.kind)") }
                        for m in item.media { print("inv\t\(source.library.title)\t\(item.ratingKey)\t\(item.title)\t\(m.container ?? "?")\t\(m.videoCodec ?? "?")\t\(m.resolutionLabel ?? "?")\t\(m.hdr ?? "-")\t\(m.audioCodec ?? "?")/\(m.audioChannels ?? 0)\t\(m.bitrate ?? 0)") }
                    }
                }
            case "windows": for w in NSApp.windows where w.isVisible { print("window \(type(of: w)) \(w.frame)") }
            case "quality": PlayerChrome.shared.panel = .quality
            case "panel":
                PlayerChrome.shared.panelStart = parts.count > 2 ? parts[2] : nil
                PlayerChrome.shared.panel = arg == "settings" ? .settings : arg == "tracks" ? .tracks : arg == "volume" ? .volume : nil
            case "mini": withAnimation(.smooth(duration: 0.4)) { player.isMini = arg != "off" }
            case "drawer": PlayerChrome.shared.drawer = arg == "episodes" ? .episodes : arg == "chapters" ? .chapters : nil
            case "insights": PlayerChrome.shared.insights = arg != "off"
            case "counton": player.countdownPaused = arg == "off"
            case "upnext": player.previewUpNext(counting: arg == "count")
            case "credits": player.dismissUpNext()
            case "libraries": nav.choose(.libraries)
            case "requests": nav.choose(.requests)
            case "watchpage": nav.choose(.watchlist)
            case "ratedpage": nav.choose(.rated)
            case "rate":
                // rate:<ratingKey>:<stars>
                if let item = try? await store.anyClient?.item(arg) { store.rate(store.fresh(item), stars: Double(parts.count > 2 ? parts[2] : "0") ?? 0); print("RATE", item.title, store.fresh(item).userRating ?? 0) }
            case "rated":
                // Counts only.
                for id in store.connected { if let client = store.client(id) { let some = (try? await client.rated()) ?? []; print("RATED seasons \(some.filter { $0.kind == .season }.count) episodes \(some.filter { $0.kind == .episode }.count)") } }
                print("RATED all", Dictionary(grouping: RatedPage.gather([]), by: { "\($0.kind)" }).mapValues(\.count))
            case "discoverpage": nav.choose(.discover)
            case "alllibraries": nav.choose(.libraries)
            case "hangs": HangLog.start()
            case "skip": player.skip(Double(arg) ?? 30)
            case "skippart": print("SKIPPART", player.marker.map { "\($0.kind) \($0.start)-\($0.end)" } ?? "none", "scene", player.marker.flatMap { player.sceneAfter($0) }.map { "\($0.lowerBound)" } ?? "none", "from", player.time); player.skipMarker()
            case "prevep": print("prevep", player.previousEpisode?.ratingKey ?? "-"); player.playPrevious()
            case "nextep": print("nextep", player.nextEpisode?.ratingKey ?? "-"); player.playNext()
            case "pstate": print(String(format: "PSTATE %@ t %.1f dur %.1f starting %d buffering %d playing %d problem %@", player.item?.ratingKey ?? "-", player.time, player.duration, player.isStarting ? 1 : 0, player.isBuffering ? 1 : 0, player.isPlaying ? 1 : 0, player.problem ?? "-"), "open", player.isOpen, "mini", player.isMini, "flight", Flight.shared.phase, "seen", NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.map { $0.occlusionState.contains(.visible) })
            case "census":
                // What kinds of files the libraries hold: counts only.
                var count: [String: Int] = [:]
                func note(_ i: Item) {
                    for m in i.media {
                        count["video \(m.videoCodec ?? "?")", default: 0] += 1; count["sound \(m.audioCodec ?? "?")", default: 0] += 1; count["box \(m.container ?? "?")", default: 0] += 1
                        if m.parts.count > 1 { count["PARTS \(m.parts.count)", default: 0] += 1 }
                        for v in m.part?.streams.filter({ $0.kind == .video }) ?? [] { for (k, f) in v.facts ?? [:] where ["Scan", "Interlaced", "Anamorphic", "Rotation"].contains(k) { count["\(k) \(f)", default: 0] += 1 } }
                    }
                }
                for source in store.sources { (store.items(source) ?? []).forEach(note) }
                print("CENSUS listed", count.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
                count = [:]
                let shows = store.sources.flatMap { store.items($0) ?? [] }.filter { $0.kind == .show }.shuffled().prefix(Int(arg) ?? 60)
                for show in shows { if let all = try? await store.client(for: show)?.episodes(ofShow: show.ratingKey) { all.forEach(note) } }
                print("CENSUS episodes of \(shows.count) shows", count.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
            case "scenes":
                // How credits are marked: times only. scenes:<films>:<shows>
                let films = store.sources.flatMap { store.items($0) ?? [] }.filter { $0.kind == .movie }.shuffled().prefix(Int(arg) ?? 60)
                let some = store.sources.flatMap { store.items($0) ?? [] }.filter { $0.kind == .show }.shuffled().prefix(Int(parts.count > 2 ? parts[2] : "") ?? 20)
                var list = Array(films)
                for show in some { if let all = try? await store.client(for: show)?.episodes(ofShow: show.ratingKey) { list += all.shuffled().prefix(3) } }
                var counts: [String: Int] = [:]
                await withTaskGroup(of: Item?.self) { group in
                    var rest = list[...]
                    for _ in 0..<6 { if let one = rest.popFirst(), let client = store.client(for: one) { group.addTask { try? await client.item(one.ratingKey) } } }
                    while let got = await group.next() {
                        if let one = rest.popFirst(), let client = store.client(for: one) { group.addTask { try? await client.item(one.ratingKey) } }
                        guard let full = got else { continue }
                        let c = full.markers.filter { $0.kind == .credits }.sorted { $0.start < $1.start }, end = full.seconds
                        for m in Set(full.markers).subtracting(Marker.believable(full.markers, duration: end)) { print("SCENES not believed: \(full.kind) id \(full.ratingKey) \(Int(m.start))-\(Int(m.end))\(m.isFinal ? "F" : "") of \(Int(end))"); counts["not believed", default: 0] += 1 }
                        counts["\(full.kind) credits \(c.count)", default: 0] += 1
                        if !c.isEmpty { counts["\(full.kind) tail \(min(9, Int((end - c.last!.end) / 5)) * 5)+", default: 0] += 1 }
                        if c.count > 1 || c.last.map({ end - $0.end > 5 }) == true { print("SCENES \(full.kind) id \(full.ratingKey) end \(Int(end))", c.map { "\(Int($0.start))-\(Int($0.end))\($0.isFinal ? "F" : "")" }, "gaps", zip(c, c.dropFirst()).map { Int($1.start - $0.end) }, "tail", Int(end - c.last!.end)) }
                        for ch in full.chapters where ["credit", "stinger", "scene after"].contains(where: ch.title.lowercased().contains) { counts["chapter \(ch.title.lowercased())", default: 0] += 1 }
                    }
                }
                print("SCENES", counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
            case "parts":
                // Films in several files: how the server describes them.
                for source in store.sources { for i in store.items(source) ?? [] where i.media.contains(where: { $0.parts.count > 1 }) {
                    guard let full = try? await store.client(for: i)?.item(i.ratingKey) else { continue }
                    for m in full.media where m.parts.count > 1 { print("PARTS id \(full.ratingKey) film \(Int((full.duration ?? 0) / 1000)) media \(Int((m.duration ?? 0) / 1000)) \(m.videoCodec ?? "") \(m.width ?? 0)x\(m.height ?? 0) offset \(Int((full.viewOffset ?? 0) / 1000)) chapters \(full.chapters.count) last \(Int(full.chapters.last?.start ?? 0)):", m.parts.map { "\(Int(($0.duration ?? 0) / 1000)) s \($0.container ?? "") \($0.streams.map { "\($0.kind)\($0.isExternal ? "*" : "")" }.joined(separator: "+")) previews \($0.hasPreviews)" }) }
                } }
            // swipes: down the middle of the window, every 20 points, whether two fingers there would move something sideways (#) or go back (.).
            case "rowsby":
                // rowsby:<pt>: every row there is goes that much to its side.
                func rows(_ view: NSView) { for sub in view.subviews { if let s = sub as? NSScrollView, let w = s.documentView?.frame.width, w > s.contentView.bounds.width + 100 { let c = s.contentView; print("ROW at", c.bounds.minX, "insets", s.contentInsets.left); c.scroll(to: NSPoint(x: c.bounds.minX + (Double(arg) ?? 0), y: c.bounds.minY)); s.reflectScrolledClipView(c); print("ROW now", c.bounds.minX) }; rows(sub) } }
                if let view = window?.contentView { rows(view) }
            case "swipes":
                if let window, let height = window.contentView?.bounds.height {
                    let x = Double(arg) ?? 0.6
                    print("SWIPES", stride(from: 10.0, to: height, by: 20).map { SwipeBack.shared.goesSideways(at: NSPoint(x: window.frame.width * x, y: height - $0), in: window) ? "#" : "." }.joined())
                }
            // seerrlink:<address, _ for :>:<key>, through whatever is in front, as the settings do it. gate: signs in at the page in front. gatesheet: shows it.
            case "seerrlink":
                Seerr.shared.unlink()
                let address = arg.replacingOccurrences(of: "_", with: ":")
                do { try await Seerr.shared.link(address: address, method: .key, secret: parts.count > 2 ? parts[2] : "demo"); print("SEERR linked at once") }
                catch Seerr.Problem.gate {
                    print("SEERR gate")
                    await GateBrowser.press(try? Seerr.normalized(address))
                    do { try await Seerr.shared.link(address: address, method: .key, secret: parts.count > 2 ? parts[2] : "demo"); print("SEERR linked as", Seerr.shared.userName ?? "-") } catch { print("SEERR problem", error.localizedDescription) }
                } catch { print("SEERR problem", error.localizedDescription) }
            case "seerrshelf":
                do { print("SEERR shelf", try await Seerr.shared.discover(.trending).count, "needs sign-in", Seerr.shared.needsSignIn) } catch { print("SEERR problem", error.localizedDescription, "needs sign-in", Seerr.shared.needsSignIn) }
            case "gate": await GateBrowser.press(Seerr.shared.address)
            case "gatesheet": Seerr.shared.opensGate = true
            // tone:page|dark|off: the window's top as it is under the strip beside the camera, without going there.
            case "tone": NotchStrip.shared.plain(arg == "page" ? .page : arg == "dark" ? .dark : nil)
            case "scrollers":
                if let content = window?.contentView {
                    func walk(_ view: NSView) {
                        if let scroll = view as? NSScrollView {
                            print("SCROLLER", scroll.convert(scroll.bounds, to: nil), "in", scroll.contentView.bounds, "holds", scroll.documentView?.frame ?? .zero, "insets", scroll.contentInsets, scroll.isHidden, scroll.alphaValue, scroll.visibleRect, type(of: scroll))
                        }
                        view.subviews.forEach(walk)
                    }
                    walk(content)
                }
            // runon: as if the clock hadn't heard it's paused.
            case "runon": player.engine.runOnForTesting()
            case "serve":
                if let base = store.anyClient?.baseURL, let url = URL(string: base + "/dev/parts?mode=\(arg)" + (parts.count > 2 ? "&secs=\(parts[2])" : "")) { _ = try? await URLSession.shared.data(from: url) }
            case "how":
                let frames = player.engine.frameCounts
                print(String(format: "HOW t %.2f playing %d buffering %d", player.time, player.isPlaying ? 1 : 0, player.isBuffering ? 1 : 0), player.isConverting ? "CONVERTED" : "original", "|", player.stats.video, "|", player.stats.audio, "| frames \(frames.given) late \(frames.late) | cue", player.cues.map { $0.plain ?? "picture" }, "|", player.problem ?? "")
            case "hero":
                let saved = HeroPins.shared.saved(BigPicture.slotNow)
                let hero = HomeLayout.shared.all.first { $0.kind == .hero }
                print("HERO start \(hero?.heroStart.rawValue ?? "-") suggested \(Suggestions.list().count) withPoster \(Suggestions.list().filter { $0.posterImage != nil }.count) pinned \(saved.kept.sorted { $0.key < $1.key }.map { $0.key + ": " + $0.value.title }) skipped \(saved.skipped.count)")
            case "goingpage":
                // Continue Watching as a page, as from the shelf's title or the big picture.
                let going = HomePage.last?.going ?? []
                print("goingpage \(going.count)")
                nav.open(.covers(title: "Continue Watching", items: going, sort: .own))
            case "half": NotificationCenter.default.post(name: .init("viebView.half"), object: arg.isEmpty ? nil : arg)
            case "bandgo": NotificationCenter.default.post(name: .init("viebView.band"), object: Int(arg) ?? 1)
            case "band": NotificationCenter.default.post(name: .init("viebView.band"), object: CGFloat(Double(arg) ?? 0))
            case "unplug": NowPlaying.shared.headphonesGone()
            case "resume": player.resume()
            case "nodecode": player.pretendDecodingFailed()
            case "mark": HangLog.label = arg
            case "suggest": for item in Suggestions.list().prefix(30) { print("SUGGEST", item.kind, store.sources.first { $0.library.id == item.library && $0.server == item.server }?.library.title ?? "?", "|", item.title, item.year ?? 0, "|", item.genres.prefix(3).joined(separator: ","), "|", item.directors.first ?? "-", "|", item.cast.count) }
            case "watch": if let found = try? await store.anyClient?.item(arg) { await Watchlist.shared.toggle(found) }
            case "watchlist": let all = Set(store.sources.flatMap { store.items($0) ?? [] }.compactMap(\.guid)); print("library guids", all.count, "on watchlist and in library", Watchlist.shared.entries.filter { all.contains($0.guid ?? "") }.count); print("entry guids", Watchlist.shared.entries.prefix(3).map { "\($0.guid ?? "nil") \($0.id)" }); print("guids", store.sources.compactMap { store.items($0)?.first?.guid ?? "nil" }, "rev", store.libraryRevision); print("watchlist", Watchlist.shared.isAvailable, Watchlist.shared.entries.map { "\($0.title)=\(Watchlist.shared.local($0)?.ratingKey ?? "-")" })
            case "cardpress": nav.pressed = parts.dropFirst().joined(separator: ":").replacingOccurrences(of: "_", with: " ")
            // castpage:<ratingKey>: everyone in it, on its own page.
            case "castpage":
                if let found = try? await store.anyClient?.item(arg) {
                    nav.open(.people(title: found.title, cast: found.cast, crew: found.directors.map { Person(id: "director:" + $0, name: $0, role: "Director") }, server: found.server))
                }
            // person:<id>:<name>, from a cast list.
            // director:<film>: whoever directed it, as from its page.
            case "director": if let film = try? await store.anyClient?.item(arg), let one = film.crew?.first { print("DIRECTOR", one.id, one.name); nav.open(.person(one, server: film.server)) }
            case "restart": if let found = try? await store.anyClient?.item(arg) { Begin.restart(found, whole: parts.count > 2) }
            case "askperson": nav.requesting = .init(person: Person(id: arg, name: parts.dropFirst(2).joined(separator: ":").replacingOccurrences(of: "_", with: " ")), server: store.sources.first?.server)
            case "person": nav.open(.person(Person(id: arg, name: parts.dropFirst(2).joined(separator: ":").replacingOccurrences(of: "_", with: " ")), server: store.sources.first?.server))
            case "seerr":
                if parts.count > 2, let kind = SeerrTitle.Kind(rawValue: arg), let id = Int(parts[2]) { nav.open(.request(SeerrTitle(kind: kind, tmdb: id, title: "", status: .none))) }
            case "seerrask":
                if parts.count > 2, let kind = SeerrTitle.Kind(rawValue: arg), let id = Int(parts[2]) {
                    try? await Seerr.shared.request(SeerrTitle(kind: kind, tmdb: id, title: "", status: .none), seasons: parts.count > 3 ? parts[3].split(separator: ",").compactMap { Int($0) } : nil)
                }
            case "going":
                for server in Set(store.sources.map(\.server)) {
                    guard let client = store.client(server) else { continue }
                    do { print("continue", try await client.continueWatching().map { "\($0.showName) \($0.episodeLabel ?? "") \($0.title) @\(Int(($0.viewOffset ?? 0) / 1000))s" }.prefix(5)) } catch { print("continue failed", error) }
                    do { print("next", try await client.nextUp().count) } catch { print("next failed", error) }
                }
                for source in store.sources {
                    do { print("added", source.library.title, try await store.client(source.server)!.recentlyAdded(source.library).count) } catch { print("added failed", source.library.title, error) }
                }
            case "editor": HomeLayout.shared.isEditing = arg != "off"
            case "host":
                // A settings page in a window of its own, for pictures of it.
                let view: AnyView = arg == "watchers" ? AnyView(WatcherPopover(isOpen: .constant(true)).padding(30).frame(maxHeight: .infinity, alignment: .top)) : AnyView(SettingsPage(id: arg).environmentObject(SettingsPart.nav))
                let host = NSWindow(contentViewController: NSHostingController(rootView: view.frame(width: 620, height: 720).environment(\.colorScheme, .dark)))
                host.appearance = NSAppearance(named: .darkAqua)
                host.isReleasedWhenClosed = false
                host.makeKeyAndOrderFront(nil)
            case "plexpage":
                // Plex's real sign-in page, as for another account. Nobody signs in: closed again after the picture.
                store.beginSignIn(.someoneElse)
                try? await Task.sleep(for: .seconds(Double(arg) ?? 8))
                func web(_ v: NSView) -> WKWebView? { (v as? WKWebView) ?? v.subviews.lazy.compactMap(web).first }
                if let page = NSApp.windows.first(where: { $0.title == "Sign In with Plex" })?.contentView.flatMap(web) {
                    let text = try? await page.evaluateJavaScript("document.title + ' | ' + document.body.innerText + ' | inputs ' + document.querySelectorAll('input').length + ' frames ' + [...document.querySelectorAll('iframe')].map(f => f.src.split('?')[0] + ' ' + f.clientHeight).join(',') + ' ' + document.visibilityState") as? String
                    print("SIGNIN says \((text ?? "nothing").replacingOccurrences(of: "\n", with: " / ").prefix(300))")
                }
                print("SIGNIN page \(SignInWindow.shared.isOpen) \(String(describing: SignInWindow.shared.page).prefix(40)) phase \(store.phase) windows \(NSApp.windows.filter(\.isVisible).map { ($0.identifier?.rawValue ?? "-") + "|" + $0.title })")
            case "keyset":
                // keyset:<action>:<key>, or "off". The demo's own keys.
                if AppInfo.isDemo, let action = PlayerAction(rawValue: arg) { if parts.count > 2, parts[2] != "off" { Shortcuts.shared.set(action, Shortcut(key: parts[2])) } else { Shortcuts.shared.setOn(action, false) } }
            case "opens":
                // opens:<part>, the way buttons in the app do it. "old" is the way it was.
                SettingsPart(rawValue: arg)?.open()
                try? await Task.sleep(for: .seconds(1))
                print("WINDOWS \(NSApp.windows.filter(\.isVisible).map(\.title)) part \(UserDefaults.standard.string(forKey: "settingsPart") ?? "")")
            // begin:<id> and shuffle:<id> as their buttons do; prompt prints what's asked, answer:<n> presses one of its buttons.
            case "begin": if let found = try? await store.anyClient?.item(arg) { Begin.play(found) }
            case "shuffle":
                if let source = store.sources.first(where: { $0.library.title == arg }) { Shuffle.begin(arg, store.items(source) ?? []) }
                else if let found = try? await store.anyClient?.item(arg) { Shuffle.begin(found) }
            case "prompt", "answer":
                guard case .ask(let q)? = nav.prompt else { print("PROMPT none"); break }
                let all = [(q.verb, q.run)] + (q.also.map { [($0.verb, $0.run)] } ?? []) + q.more.map { ($0.verb, $0.run) }
                if parts[0] == "prompt" { print("PROMPT", q.title, "|", q.message, "|", all.map(\.0)) } else if let n = Int(arg), all.indices.contains(n) { nav.prompt = nil; all[n].1() }
            case "blocks":
                // How long the main thread was held up at a time, for the next so many seconds: blocks:<s>:<name>. Each is a stutter.
                let seconds = Double(arg) ?? 2, name = parts.dropFirst(2).joined(separator: ":")
                Task { @MainActor in
                    var last = CACurrentMediaTime(), held: [Int] = []
                    let end = last + seconds
                    while last < end {
                        try? await Task.sleep(for: .milliseconds(4))
                        let now = CACurrentMediaTime()
                        if now - last > 0.02 { held.append(Int((now - last) * 1000)) }
                        last = now
                    }
                    print("BLOCKS \(name) longest \(held.max() ?? 0) ms, over 20 ms: \(held)")
                }
            case "pointer": if let item = try? await store.anyClient?.item(arg) { PagesAhead.shared.pointer(on: item, true) }
            case "goinglist": print("GOING", (HomePage.last?.going ?? []).map { i in let j = Rewatch.shared.dressed(store.fresh(i)); return "\(j.showName) \(j.episodeLabel ?? j.title) at \(Int(j.resumeSeconds ?? 0)) seen \(j.isWatched)" })
            case "begingoing": if let one = (HomePage.last?.going ?? []).first(where: { $0.showName == arg.replacingOccurrences(of: "_", with: " ") }) { Begin.play(one) } else { print("begingoing: none") }
            case "removegoing": if let one = (HomePage.last?.going ?? []).first(where: { $0.showName == arg.replacingOccurrences(of: "_", with: " ") }) { ContinueWatching.shared.remove(one) }
            case "gaps":
                // What the server's own little pictures show around the credits. gaps:<folder>:<films>
                let folder = arg, films = store.sources.flatMap { store.items($0) ?? [] }.filter { $0.kind == .movie }.shuffled()
                var left = Int(parts.count > 2 ? parts[2] : "") ?? 8
                for film in films where left > 0 {
                    guard let client = store.client(for: film), let full = try? await client.item(film.ratingKey), let media = full.media.first, let part = media.parts.first else { continue }
                    let scenes = Marker.scenes(in: full.markers, chapters: full.chapters, duration: full.seconds)
                    guard let scene = scenes.first, let source = await client.previews(full, media: media, part: part), let pictures = await Previews.load(source, headers: client.headers) else { continue }
                    var says = false
                    if let title = Seerr.shared.title(for: full) { says = await Seerr.shared.hasSceneInCredits(title) }
                    let length = scene.upperBound - scene.lowerBound
                    for n in 0..<8 {
                        let at = scene.lowerBound - 10 + (length + 20) * Double(n) / 7
                        if let picture = pictures.image(at: at) { try? NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(String(format: "%02d", left))-\(n).png")) }
                    }
                    print("GAPS \(left) scenes", scenes.map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" }, "end", Int(full.seconds), "credits", full.markers.filter { $0.kind == .credits }.map { "\(Int($0.start))-\(Int($0.end))\($0.isFinal ? "F" : "")" }, "seerr", says)
                    left -= 1
                }
                print("GAPS done")
            case "rawgoing":
                // What the servers themselves say you're watching, and what's playing on them now.
                for server in Set(store.sources.map(\.server)) {
                    guard let client = store.client(server) else { continue }
                    func line(_ i: Item) -> String { "\(i.showName) \(i.episodeLabel ?? i.title) at \(Int((i.viewOffset ?? 0) / 1000)) seen \(i.viewCount ?? 0) ago \(i.lastViewedAt.map { Int(Date().timeIntervalSince1970) - $0 } ?? -1)" }
                    let begun = (try? await client.continueWatching()) ?? [], next = (try? await client.nextUp()) ?? [], past = (try? await client.history()) ?? []
                    print("RAW begun", begun.prefix(8).map(line)); print("RAW next", next.prefix(8).map(line)); print("RAW history", past.prefix(6).map(line))
                    if let plex = client as? PlexClient, let box = try? await plex.container("/status/sessions", keep: false) { print("RAW sessions", box.records("Metadata").map { "\($0.string("title") ?? "") at \(($0.int("viewOffset") ?? 0) / 1000) \($0.record("Player")?.string("state") ?? "")" }) }
                    for show in Set(past.prefix(6).compactMap(\.showID)) { if let all = try? await client.episodes(ofShow: show) { let begun = all.filter { $0.progress != nil }; print("RAW \(all.first?.showName ?? "") episodes \(all.count) seen \(all.filter(\.isWatched).count) begun", begun.map(line)) } }
                }
            case "pretendscene": player.pretendHiddenScene()
            case "stingers":
                // Which films Seerr knows to go on in the credits, and whether the server marks a place for it: titles aren't printed.
                let films = store.sources.flatMap { store.items($0) ?? [] }.filter { $0.kind == .movie }.shuffled().prefix(Int(arg) ?? 40)
                var both = 0, only = 0, marked = 0, neither = 0, unknown = 0
                for film in films {
                    guard let full = try? await store.client(for: film)?.item(film.ratingKey), let title = Seerr.shared.title(for: full) else { unknown += 1; continue }
                    let says = await Seerr.shared.hasSceneInCredits(title), has = !Marker.scenes(in: full.markers, chapters: full.chapters, duration: full.seconds).isEmpty
                    if says, has { both += 1 } else if says { only += 1 } else if has { marked += 1 } else { neither += 1 }
                }
                print("STINGERS linked \(Seerr.shared.isLinked) both \(both) onlySeerr \(only) onlyMarked \(marked) neither \(neither) unknown \(unknown)")
            case "inorder": print("inorder", player.nextInOrder?.episodeLabel ?? "-"); player.playInOrder()
            case "shuffleoff": player.change(shuffle: nil)
            case "endings": print("ENDINGS scenes", player.scenes, "ending", player.ending, "marker", player.marker.map { "\($0.start)-\($0.end)" } ?? "-", "upnext", player.upNextShown, "t", player.time, "stinger", player.hidesScene)
            case "nowis": print("NOW", player.item?.showName ?? "-", player.item?.episodeLabel ?? player.item?.title ?? "-", "seen", player.item?.isWatched == true, "shuffle", player.shuffle?.title ?? "off", "left", player.shuffle?.count ?? -1, "next", player.shuffle?.next?.episodeLabel ?? "-")
            case "watched":
                // The page behind the n-th cover of the history.
                let of = (WatchHistory.shared.entries ?? []).filter { $0.item.kind == .episode }
                if let g = WatchedGroup.make(of, bySeason: true, oldestFirst: false).dropFirst(Int(arg) ?? 0).first { nav.open(.watched(WatchedSubject(item: g.latest.item, period: "This Month", from: g.entries.last!.at, to: g.latest.at))) }
            case "themes":
                // How many of the first shows have title music the player can read.
                var with = 0, tried = 0
                for show in store.sources.filter({ $0.library.kind == .shows }).flatMap({ store.items($0) ?? [] }).prefix(Int(arg) ?? 6) {
                    tried += 1
                    if let client = store.client(for: show), let url = await client.theme(of: show.ratingKey), let data = try? await HTTP.data("GET", url, headers: client.headers, timeout: 20), let sound = try? AVAudioPlayer(data: data) { with += 1; print("THEMES", Int(sound.duration), "s", data.count / 1024, "KB") }
                }
                print("THEMES", with, "of", tried)
            case "scrubwait":
                // Held still for so many seconds while the film goes on, as the bar does it.
                let c = PlayerChrome.shared
                for _ in 0..<Int((Double(arg) ?? 1) * 10) {
                    guard var drag = c.scrub else { break }
                    _ = drag.settle(at: CGFloat(player.time / max(player.duration, 1)), width: c.barWidth, near: 5); c.scrub = drag
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if let drag = c.scrub { print("SCRUB held", drag.isHome ? "home" : "away", String(format: "at %.4f film %.4f", drag.at, player.time / player.duration)) }
            // As if the pointer were at that height in the player's panel.
            case "panelhover": PlayerChrome.shared.pretendHover = Double(arg).map { CGFloat($0) }
            case "setting":
                // setting:<key>:<value>, as if it had been chosen just now.
                let value = parts.count > 2 ? parts[2] : ""
                UserDefaults.standard.set(value == "YES" ? true : value == "NO" ? false : Int(value) ?? Double(value) ?? value as Any, forKey: arg)
            case "settings" where arg == "quiet": SettingsPart.window.present = { $0.orderBack(nil) }; SettingsPart.window.show()
            case "settings": SettingsPart.window.present = nil; SettingsPart.window.show(); NSApp.activate(); SettingsPart.window.window?.makeKeyAndOrderFront(nil)
            case "setshot":
                // The settings window alone, though it lies behind the others.
                if let number = SettingsPart.window.window?.windowNumber, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                    if let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(number), 1)?.takeRetainedValue() {
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts.dropFirst().joined(separator: ":")))
                    }
                }
            // Sparkle's windows, without them ever coming to the front: update, updshot:<path>, updpress:<button's text>, updstate.
            case "update": keepBehind(); Updater.shared.start(); Updater.shared.check()
            case "updshot":
                for (n, window) in sparkleWindows.enumerated() { picture(of: window, to: parts.dropFirst().joined(separator: ":").replacingOccurrences(of: ".png", with: n == 0 ? ".png" : "-\(n).png")) }
            case "updpress":
                func buttons(_ v: NSView) -> [NSButton] { (v as? NSButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
                let wanted = arg.replacingOccurrences(of: "_", with: " "), all = sparkleWindows.compactMap(\.contentView).flatMap(buttons)
                if let one = all.first(where: { $0.title == wanted }) { one.performClick(nil) } else { print("UPDATE no button", wanted, all.map(\.title)) }
            // Whether it looks by itself: what the switch says, what Sparkle says, and what the welcome asks. updlooks:on answers yes.
            case "updlooks":
                if arg == "on" { Updater.shared.looks = true; try? await Task.sleep(for: .milliseconds(300)) }
                print("LOOKS switch", Updater.shared.looks, "kept", UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") ?? "-", "screen", Screens.shared.screen?.id ?? "none", "steps", Screens.shared.steps.map { "\($0)" })
            case "updstate": print("UPDATE available", Updater.shared.available ?? "-", "checking", Updater.shared.isChecking, "problem", Updater.shared.problem ?? "-", "windows", sparkleWindows.map { "\($0.title) \($0.frame.size)" })
            case "keyshot": photograph(to: parts.dropFirst().joined(separator: ":"), key: true)
            case "popshot":
                // The open popover alone: it's a window of its own.
                if let pop = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }),
                   let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                    if let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(pop.windowNumber), 1)?.takeRetainedValue() {
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts.dropFirst().joined(separator: ":")))
                    }
                } else { print("no popover") }
            case "inwindow": inSettings = arg == "settings"; inScreens = arg == "screens"
            // equiv:s:cc — ⌃⌘S in that window; equiv:f — ⌘F.
            case "equiv":
                if let window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: parts.count > 2 ? [.command, .control] : .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: arg, charactersIgnoringModifiers: arg, isARepeat: false, keyCode: 0) { print("EQUIV", arg, window.performKeyEquivalent(with: e)); try? await Task.sleep(for: .milliseconds(400)); print("FOCUS", window.firstResponder.map { "\(type(of: $0))" } ?? "-") }
            // drags:<x>:<y>:<to x>: takes something in that window sideways.
            case "drags":
                guard let window, parts.count > 3, let x = Double(arg), let y = Double(parts[2]), let to = Double(parts[3]) else { break }
                func send(_ type: NSEvent.EventType, _ at: Double) {
                    if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: at, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
                }
                send(.leftMouseDown, x)
                for i in 1...20 { send(.leftMouseDragged, x + (to - x) * Double(i) / 20); try? await Task.sleep(for: .milliseconds(16)) }
                send(.leftMouseUp, to); print("SIDE width", UserDefaults.standard.double(forKey: "settingsSidebarWidth"), "closed", UserDefaults.standard.bool(forKey: "settingsSidebarClosed"))
            case "sidewidth": print("SIDE width", UserDefaults.standard.double(forKey: "settingsSidebarWidth"), "window", window?.frame.size ?? .zero, "smallest", window?.contentMinSize ?? .zero)
            // screen:welcome|ask|askagain|look — look reads the file given with -messages.
            case "screen":
                switch arg {
                case "welcome": Screens.welcomeAgain()
                case "ask": Screens.askForNotices(.downloads)
                case "askagain": Screens.askForNotices(.downloads, switched: true)
                default: Screens.look()
                }
                try? await Task.sleep(for: .seconds(1)); print("SCREEN", Screens.shared.screen?.id ?? "none")
            case "part": SettingsPart.nav.text = ""; SettingsPart.nav.open(arg)
            case "find":
                SettingsPart.nav.text = arg.replacingOccurrences(of: "_", with: " ")
                print("FOUND", SettingsPart.nav.text)
                for hit in SettingsPart.nav.hits.prefix(5) {
                    let score = String(format: "%.1f", hit.score), why: String = hit.because ?? ""
                    print("  ", score, hit.entry.title, "|", hit.entry.page, hit.entry.section ?? "", "|", why)
                }
            case "unset": UserDefaults.standard.removeObject(forKey: arg)
            case "aslist": withAnimation(Morph.move) { nav.asList = arg != "off" }
            case "pick": let hits = SettingsPart.nav.hits, n = Int(arg) ?? 0; if hits.indices.contains(n) { SettingsPart.nav.open(hits[n].entry) }
            case "findall":
                // Opens everything the search knows and says what isn't there. A sheet is closed again after.
                var missing: [String] = []
                let nav = SettingsPart.nav, all = SettingsEntries.all.filter { $0.spot != nil && (arg.isEmpty || $0.page == arg) }
                for one in all {
                    nav.open(one)
                    let spot = one.needs?.spot ?? one.spot ?? ""
                    let inSheet = one.sheet != nil && one.needs == nil
                    for _ in 0..<(inSheet ? 40 : 24) { try? await Task.sleep(for: .milliseconds(50)); if nav.lit == spot, inSheet || nav.sees(spot) { break } }
                    // In a sheet a row right at the top doesn't count as seen, though it is.
                    if nav.lit != spot || !inSheet && !nav.sees(spot) { missing.append(one.id) }
                    if inSheet { try? await Task.sleep(for: .milliseconds(150)); HomeLayout.shared.changing = nil; HomeLayout.shared.adding = false; try? await Task.sleep(for: .milliseconds(450)) }
                }
                print("FINDALL \(arg) \(all.count) looked up, \(missing.count) not reached \(missing)")
            case "views":
                func dump(_ v: NSView, _ depth: Int) { print(String(repeating: "  ", count: depth) + "\(type(of: v)) \(v.frame) a=\(v.alphaValue)"); if depth < 7 { v.subviews.forEach { dump($0, depth + 1) } } }
                if let b = window?.standardWindowButton(.closeButton) { var top: NSView = b; while let s = top.superview, String(describing: type(of: s)) != "NSThemeFrame" { top = s }; dump(top, 0) }
            case "log":
                // Prints what the player does, every half second, for a while: log:seconds
                let until = Date().addingTimeInterval(Double(arg) ?? 10)
                while Date() < until {
                    let s = player.stats
                    print(String(format: "t %7.2f  %@  buffering %@  ahead %5.1fs (memory %4.1f)  net %@  %@  stalls %d  switches %d",
                                 player.time, player.isPlaying ? "▶︎" : "❚❚", player.isBuffering ? "Y" : "n", s.aheadSeconds, s.memorySeconds,
                                 s.throughput.map { String(format: "%6.1f Mbps", $0 / 1_000_000) } ?? "    ?     ", s.source, s.stalls, s.switches))
                    try? await Task.sleep(for: .milliseconds(500))
                }
            case "seek": player.jump(to: Double(arg) ?? 0)
            case "fit": fitWindow(to: player.videoAspect, in: window, duration: Double(arg) ?? 0.35)
            case "pause": player.pause()
            case "speed": player.speed = Float(arg) ?? 1
            case "frames": let f = player.engine.frameCounts; print("frames given \(f.given) late \(f.late) buffering \(player.isBuffering)", String(format: "at %.3f, clock %.3f", player.engine.currentTime, CACurrentMediaTime()))
            case "resume": player.resume()
            case "close": player.close()
            case "subs": if let found = player.subtitleTracks.first(where: { Languages.same($0.language, arg) || arg == "first" }) { player.select(subtitle: found) } else if arg == "off" { player.select(subtitle: nil) }
            case "audio": if let found = player.audioTracks.first(where: { Languages.same($0.language, arg) }) { player.select(audio: found) }
            case "quit": NSApp.terminate(nil)
            default: if await !DownloadSteps.run(parts) { print("unknown step", step) }
            }
        }
    }

    /// `viebView --play URL-or-file [--seek T@AT]...`: the engine alone, in a plain window, with a line every half second.
    static func run(_ arguments: [String]) -> Bool {
        guard let at = arguments.firstIndex(of: "--play"), at + 1 < arguments.count else { return false }
        MainActor.assumeIsolated { playAlone(arguments[at + 1], arguments) }
        return true
    }

    @MainActor private static func playAlone(_ path: String, _ args: [String]) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 960, height: 540), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let engine = Engine()
        let view = NSView()
        view.wantsLayer = true
        view.layer = CALayer()
        engine.display.frame = CGRect(x: 0, y: 0, width: 960, height: 540)
        engine.display.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer!.addSublayer(engine.display)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        let url = path.hasPrefix("http") ? URL(string: path)! : URL(fileURLWithPath: path)
        let source: ByteSource = url.isFileURL ? LocalFile(url) : (url.path.hasSuffix(".m3u8") ? HLSStream(url: url, headers: [:]).start() as ByteSource : NetworkFile(url: url, headers: [:]))
        engine.events = { event in
            switch event {
            case .opened(_, let d, let c): print("opened", d.format, d.duration, d.streams.map { "\($0.index):\($0.kind):\($0.codec):\($0.language)" }, c.video as Any, c.audio as Any)
            case .buffering(let b): print(String(format: "%.2f", engine.currentTime), "buffering", b)
            case .cues(_, let s, let cues): print("cues", s, cues.map { "\($0.start)-\($0.end) \($0.plain ?? "picture")" })
            case .failed(_, let r, let d): print("failed", r, d)
            case .spliced: print("spliced")
            case .pictureLost: print("picture lost")
            case .ended: print("ended at", engine.currentTime); exit(0)
            }
        }
        let start = Double(ProcessInfo.processInfo.environment["START"] ?? "0") ?? 0
        engine.load(Engine.Input(id: UUID(), source: source, hint: url.lastPathComponent, startsAt: url.path.hasSuffix(".m3u8") ? start : nil, choose: { d in
            Engine.Choice(video: d.streams.first { $0.kind == .video }?.index, audio: d.streams.first { $0.kind == .audio }?.index, subtitles: d.streams.filter { $0.kind == .subtitle }.map(\.index))
        }), at: start)
        engine.play()
        let began = Date()
        var seeks: [(at: Double, to: Double)] = []
        for (i, a) in args.enumerated() where a == "--seek" && i + 1 < args.count {
            let parts = args[i + 1].split(separator: "@").compactMap { Double($0) }
            if parts.count == 2 { seeks.append((parts[1], parts[0])) }
        }
        let quitAfter = Double(ProcessInfo.processInfo.environment["QUIT"] ?? "20") ?? 20
        var shot = ProcessInfo.processInfo.environment["SHOT"]
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let wall = Date().timeIntervalSince(began)
                print(String(format: "wall %.1f  t %.3f  ahead %.2f  buf %@", wall, engine.currentTime, engine.readyAhead, engine.isBuffering ? "Y" : "n"))
                if let s = seeks.first, wall >= s.at { seeks.removeFirst(); print("seek ->", s.to); engine.seek(to: s.to) }
                if let path = shot, wall >= quitAfter - 1 { photograph(to: path); shot = nil }
                if wall > quitAfter { exit(0) }
            }
        }
        app.run()
    }
}


/// Test runs only: prints how long the main thread was stuck, after the last "mark:" step.
@MainActor enum HangLog {
    static var label = "start"
    private static var last = CACurrentMediaTime()
    private static var timer: Timer?
    static func start() {
        timer = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                if now - last > 0.034 { print(String(format: "HANG %4.0f ms after %@", (now - last) * 1000, label)) }
                last = now
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }
}

private extension NSWindow {
    @objc func comeBehind(_ sender: Any?) { orderBack(sender) }
}
private extension NSApplication {
    @objc func stayBehind(_ ignoring: Bool) {}
    @objc func stayBehind() {}
}
#endif
