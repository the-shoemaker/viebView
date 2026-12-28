import AppKit

/// In full screen macOS moves the toolbar into a window of its own and gives it the title bar's grey, a band across the top of every page.
/// In a window the bar is see-through, and the page runs up under it; this makes full screen the same.
final class FullScreenBar {
    private var watching: [Any] = []
    /// Only then is there a bar to look after; the windows update all the time.
    @MainActor private static var isFull = false {
        didSet {
            guard isFull != oldValue else { return }
            if isFull {
                // macOS puts the bar's background back whenever the bar changes: the sidebar opens or closes, a button comes or goes, the
                // player leaves. So it's looked at last thing before anything is drawn, and never seen.
                let new = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_900_000) { _, _ in MainActor.assumeIsolated { clear() } }
                CFRunLoopAddObserver(CFRunLoopGetMain(), new, .commonModes)
                beforeDrawing = new
            } else if let old = beforeDrawing { CFRunLoopRemoveObserver(CFRunLoopGetMain(), old, .commonModes); beforeDrawing = nil }
        }
    }
    @MainActor private static var beforeDrawing: CFRunLoopObserver?

    func watch() {
        let center = NotificationCenter.default
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.willEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            watching.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    Self.isFull = name != NSWindow.didExitFullScreenNotification
                    Self.clear()
                }
                // The toolbar's window is made as the move starts and filled in on the way.
                for delay in [0.05, 0.3, 0.8] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { Self.clear() } } }
            })
        }
        // Clicks on the bar's empty parts go to the page under it (see `pass`).
        watching.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            MainActor.assumeIsolated { Self.pass(event) }
        } as Any)
        // It is also made anew when the menu bar comes down over it.
        watching.append(center.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { note in
            guard let w = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { if Self.isBar(w) { Self.isFull = true; Self.clear(w) } }
        })
    }

    /// Where clicks that began on the bar's empty part are going.
    @MainActor private static var passingTo: NSWindow?

    /// In full screen the bar's window lies over the top of the page even while you can't see it, and took every click
    /// there: the player's buttons along the top did nothing. A click on it that doesn't land on one of its own buttons
    /// goes to the window underneath instead, all of it (down, drags, up) so buttons there work as usual.
    @MainActor private static func pass(_ event: NSEvent) -> NSEvent? {
        if event.type != .leftMouseDown, let target = passingTo {
            forward(event, to: target)
            if event.type == .leftMouseUp { passingTo = nil; hiddenTitlebar?.isHidden = false; hiddenTitlebar = nil }
            return nil
        }
        guard event.type == .leftMouseDown, isFull, let bar = event.window else { return event }
        // The title bar's view inside the page's own window: out of the way for this click, back once it's over.
        if !isBar(bar) {
            guard let titlebar = titlebarHit(event, in: bar) else { return event }
            titlebar.isHidden = true
            hiddenTitlebar = titlebar
            passingTo = bar
            forward(event, to: bar)
            return nil
        }
        if let frame = bar.contentView?.superview ?? bar.contentView, let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil)), isOwnControl(hit) { return event }
        let at = bar.convertPoint(toScreen: event.locationInWindow)
        guard let main = NSApp.windows.first(where: { $0 !== bar && !isBar($0) && $0.isVisible && $0.styleMask.contains(.fullScreen) && $0.frame.contains(at) }) else { return event }
        if main === bar { return event }
        passingTo = main
        forward(event, to: main)
        return nil
    }

    @MainActor private static var hiddenTitlebar: NSView?

    /// The title bar's container, when a click in the main window landed on it (and not on one of its buttons).
    @MainActor private static func titlebarHit(_ event: NSEvent, in window: NSWindow) -> NSView? {
        guard window.styleMask.contains(.fullScreen), let frame = window.contentView?.superview,
              let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil)), !isOwnControl(hit) else { return nil }
        var v: NSView? = hit
        while let each = v {
            if String(describing: type(of: each)).contains("TitlebarContainer") { return each }
            v = each.superview
        }
        return nil
    }

    /// The window buttons and anything else really in the bar.
    @MainActor private static func isOwnControl(_ view: NSView) -> Bool {
        var v: NSView? = view
        while let each = v {
            if each is NSControl { return true }
            let name = String(describing: type(of: each))
            if name.contains("ToolbarItem") || name.contains("Widget") { return true }
            v = each.superview
        }
        return false
    }

    @MainActor private static func forward(_ event: NSEvent, to window: NSWindow) {
        let screen = (event.window ?? window).convertPoint(toScreen: event.locationInWindow)
        guard let copy = NSEvent.mouseEvent(with: event.type, location: window.convertPoint(fromScreen: screen), modifierFlags: event.modifierFlags,
                                            timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) else { return }
        window.sendEvent(copy)
    }

    @MainActor static func isBar(_ w: NSWindow) -> Bool { String(describing: type(of: w)).contains("ToolbarFullScreen") }

    @MainActor static func clear() { for w in NSApp.windows where isBar(w) { clear(w) } }

    @MainActor static func clear(_ w: NSWindow) {
        if w.isOpaque { w.isOpaque = false }
        if w.backgroundColor != .clear { w.backgroundColor = .clear }
        // Only if the page really runs up under the bar: otherwise there'd be nothing but black behind it.
        guard let main = NSApp.windows.first(where: { $0.styleMask.contains(.fullScreen) && $0.styleMask.contains(.fullSizeContentView) }),
              let content = main.contentView, content.frame.height >= main.frame.height - 1,
              let top = w.contentView?.superview ?? w.contentView else { return }
        hideBackgrounds(in: top, across: w.frame.width)
    }

    /// The bar's material and the line under it. The buttons in it keep their own glass.
    @MainActor private static func hideBackgrounds(in view: NSView, across width: CGFloat) {
        for sub in view.subviews {
            let kind = kind(of: sub)
            // With the sidebar open the bar's background comes in two pieces, one over it and one over the page.
            if kind == .background || kind == .material && sub.frame.width >= width - 2 {
                if !sub.isHidden { sub.isHidden = true }
            } else if kind != .items { hideBackgrounds(in: sub, across: width) }
        }
    }

    private enum Kind { case background, material, items, other }
    /// By class, worked out once each: this is asked before every frame.
    @MainActor private static var kinds: [ObjectIdentifier: Kind] = [:]
    @MainActor private static func kind(of view: NSView) -> Kind {
        let id = ObjectIdentifier(type(of: view))
        if let known = kinds[id] { return known }
        let name = String(describing: type(of: view))
        let new: Kind = name.contains("TitlebarBackground") || name.contains("TitlebarSeparator") ? .background
            : view is NSVisualEffectView && !name.contains("Glass") || name.contains("Separator") ? .material
            : name.contains("NSToolbarView") ? .items : .other
        kinds[id] = new
        return new
    }
}
