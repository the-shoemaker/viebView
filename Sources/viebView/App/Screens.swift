import SwiftUI
import UserNotifications

/// The welcome, the question about notifications, and now and then a word from nsbmedia.ch: the same screens as in viebTune and the others.
/// They come from Parts/AppScreens.swift, which stays as it is; here is only what viebView says and when.
@MainActor enum Screens {
    static let shared = AppScreens(about: about, source: testing)

    private static let about: AppScreensAbout = {
        var about = said
        #if os(macOS)
        // The welcome asks whether it may look for new versions by itself.
        if Updater.isPossible { about.automaticUpdates = ({ Updater.shared.looks }, { Updater.shared.looks = $0 }) }
        #endif
        return about
    }()
    private static let said = AppScreensAbout(
        id: "viebview", name: AppInfo.name, icon: icon,
        line: L("The films and shows on your own server."),
        points: [
            .init("server.rack", L("Plex and Jellyfin"), L("All your servers and libraries in one place.")),
            .init("play.rectangle", L("Picks up where you stopped"), L("On this device and all your others. Intros and credits are skipped if you like.")),
            .init("arrow.down.circle", L("Without internet too"), L("Download films and episodes and take them along.")),
        ],
        update: {
            #if os(macOS)
            if Updater.isPossible { Updater.shared.check() } else { NSWorkspace.shared.open(AppInfo.releases) }
            #else
            UIApplication.shared.open(AppInfo.support)
            #endif
        },
        mayShow: { isQuiet },
        mayFetch: { !LibraryStore.shared.offlineMode && (!AppInfo.isDriven || testing != nil) })

    /// A file on this device in place of the one on the server, for tests: -messages <path>.
    private static var testing: URL? { AppInfo.isDriven ? UserDefaults.standard.string(forKey: "messages").map { URL(fileURLWithPath: $0) } : nil }

    static var icon: Image {
        #if os(macOS)
        Image(nsImage: NSApp.applicationIconImage)
        #else
        Image("AboutIcon")
        #endif
    }

    /// No film open, nothing else in front, and the app is what you're looking at.
    private static var isQuiet: Bool {
        guard LibraryStore.shared.isOpen, !PlayerModel.shared.isOpen else { return false }
        #if os(macOS)
        return (NSApp.isActive || AppInfo.isDriven) && !NSApp.windows.contains { $0.isVisible && ($0.attachedSheet != nil || $0.styleMask.contains(.fullScreen)) } && NSApp.modalWindow == nil
        #else
        return !Navigator.shared.showsSettings && top?.presentedViewController == nil
        #endif
    }

    #if os(iOS)
    private static var top: UIViewController? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
    }
    #endif

    // MARK: Welcome

    private static var usedBefore = true
    /// First of all, before anything is written: whoever has anything kept here already knows the app.
    static func lookBack() {
        let kept = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        usedBefore = kept.keys.contains { key in !["NS", "Apple", "com.apple", "WebKit", "PK", "INNext"].contains { key.hasPrefix($0) } }
    }
    static func start() {
        // VIEBVIEW_FRESH: a test copy that starts like a new user's.
        let isFresh = AppInfo.environment["VIEBVIEW_FRESH"] != nil
        guard isFresh || !AppInfo.isDriven && !AppInfo.isDemo else { return }
        #if os(macOS)
        Updater.shared.start()
        #endif
        shared.start(isNewUser: !usedBefore && (isFresh || !LibraryStore.shared.isSignedIn))
    }
    static func welcomeAgain() { shared.show(.welcome) }

    /// The app was opened, or you came back to it. It really looks once a day.
    static func look() { if isQuiet { shared.check() } }

    // MARK: Permissions

    /// Shown in the settings. The welcome doesn't ask for them: that comes with the first thing they're good for.
    static var permissions: [AppPermission] {
        [.notifications(reason: L("viebView tells you when a download is finished, or when something you asked for has arrived."))]
    }

    enum Reason {
        case requests, downloads
        var text: String {
            switch self {
            case .requests: L("viebView tells you when a film or show you asked for has arrived.")
            case .downloads: L("viebView tells you when a download is finished and ready to take along.")
            }
        }
    }
    /// - Parameter switched: somebody just turned them on. Then it also says so if the system has them off; otherwise it's asked once and never again.
    static func askForNotices(_ why: Reason, switched: Bool = false) {
        let notices = AppPermission.notifications(reason: why.text)
        Task {
            let status = await notices.status()
            guard status == .notAsked || switched && status == .denied else { return }
            #if os(iOS)
            // Another sheet is open, and ours can't come over it. The system's own question can.
            if !Navigator.shared.showsSettings, top?.presentedViewController != nil { await notices.request(); return }
            #endif
            shared.ask(for: notices) { _ in }
        }
    }
}
