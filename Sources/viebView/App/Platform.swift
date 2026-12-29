import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

extension PlatformImage {
    static func from(_ image: CGImage) -> PlatformImage {
        #if os(macOS)
        NSImage(cgImage: image, size: .zero)
        #else
        UIImage(cgImage: image)
        #endif
    }
}

extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

/// For menu items that delete: menus would otherwise draw the symbol in the app's accent colour.
struct TrashLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Label { Text(title) } icon: {
            #if os(macOS)
            let symbol = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            if let symbol { Image(nsImage: symbol) }
            #else
            if let symbol = UIImage(systemName: "trash")?.withTintColor(.systemRed, renderingMode: .alwaysOriginal) { Image(uiImage: symbol) }
            #endif
        }
    }
}

@MainActor
enum Platform {
    /// An iPhone or iPad, where an app that's put away may do little.
    static var isTouch: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }
    /// For popovers that open under their button. iOS means the popover's own edge with it, the Mac the button's.
    static var below: Edge { isTouch ? .top : .bottom }
    /// As much room as a phone has: an iPhone, or a narrow window on an iPad. Pages that ask are laid out anew when the window changes.
    @MainActor static var isPhone: Bool {
        #if os(iOS)
        Room.shared.isSmall
        #else
        false
        #endif
    }
    /// An iPhone itself, held in the hand and turned sideways for a film, whatever room it has.
    @MainActor static var isHandset: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    /// Fingers, not a pointer: nothing appears on hover, so it has to be there.
    static var hasTouch: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    static var reduceMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// Worth keeping up to date: someone may be looking.
    static var isInFront: Bool {
        #if os(macOS)
        NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    /// How big a page really is, for previews.
    static var page: CGSize {
        #if os(macOS)
        let window = NSApp.windows.first { $0.toolbar != nil && $0.frame.width > 800 && $0.styleMask.contains(.resizable) }?.frame.size ?? CGSize(width: 1180, height: 760)
        return CGSize(width: max(window.width - 220, 600), height: max(window.height - 52, 400))
        #else
        return UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.effectiveGeometry.coordinateSpace.bounds.size }.first ?? CGSize(width: 390, height: 844)
        #endif
    }

    /// How servers list this app in their dashboard and logs: "viebView (Living Room Mac)".
    nonisolated static let clientName: String = {
        #if os(macOS)
        let own = Host.current().localizedName ?? device
        #else
        let own = device // iOS keeps the real name to itself.
        #endif
        // Headers only take plain letters.
        let plain = own.replacingOccurrences(of: "’", with: "'").folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.filter { $0.isASCII && $0.value >= 32 && $0 != "\"" }
        let text = String(String.UnicodeScalarView(plain)).trimmingCharacters(in: .whitespaces)
        return "viebView (\(text.isEmpty ? device : text))"
    }()

    #if os(macOS)
    nonisolated static let name = "macOS", device = "Mac"
    /// What uses up someone's data plan.
    nonisolated static let mobileNet = L("Hotspots"), usualNet = L("On Wi-Fi and Ethernet")
    #else
    nonisolated static let name = "iOS"
    nonisolated static let device: String = {
        if let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return model.hasPrefix("iPad") ? "iPad" : "iPhone" }
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return model.hasPrefix("iPad") ? "iPad" : "iPhone"
    }()
    nonisolated static let mobileNet = L("Mobile Data"), usualNet = L("On Wi-Fi")
    #endif
}

/// Side margins of every page.
#if os(macOS)
let pageMargin: CGFloat = 28
/// Titles start close under the buttons in the title bar.
let pageTopGap: CGFloat = 2
#else
/// Lines up with the system's large titles.
@MainActor var pageMargin: CGFloat { Room.shared.isTight ? 16 : 20 }
let pageTopGap: CGFloat = 6

/// How much room the window has. An iPad's can be any size, and changes while the app runs.
@MainActor @Observable final class Room {
    static let shared = Room()
    /// As on a phone: one column, the bar at the bottom.
    private(set) var isSmall: Bool
    /// The smaller iPhones, and windows no wider than those.
    private(set) var isTight: Bool
    /// The tabs are in the sidebar right now, not in the bar.
    var hasSidebar = false

    private init() {
        let size = Platform.page
        isSmall = Platform.isHandset ? min(size.width, size.height) < 600 : false
        isTight = min(size.width, size.height) < 414
    }
    /// `compact` is what the system goes by, too, when it puts the tabs at the bottom.
    func update(_ size: CGSize, compact: Bool) {
        guard size.width > 0, size.height > 0 else { return }
        let small = Platform.isHandset ? min(size.width, size.height) < 600 : compact
        let tight = (Platform.isHandset ? min(size.width, size.height) : size.width) < 414
        if small != isSmall { isSmall = small }
        if tight != isTight { isTight = tight }
    }
}
#endif
