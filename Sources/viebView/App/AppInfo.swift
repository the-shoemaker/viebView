import Foundation

enum AppInfo {
    static let name = "viebView"
    /// What a test run is told from outside. Only a test build listens (DEV, see Package.swift and ios/project.yml): the one everybody
    /// gets can't be driven by another program, or be sent to another address with your sign-in.
    #if DEV
    static let environment = ProcessInfo.processInfo.environment
    #else
    static let environment: [String: String] = [:]
    #endif
    static let isDemo = AppInfo.environment["VIEBVIEW_SERVER"] != nil
    /// Steps from VIEBVIEW_SHOW drive it, for testing.
    static let isDriven = AppInfo.environment["VIEBVIEW_SHOW"] != nil
    /// Driven against your own server: it looks, but tells the server nothing, so where you are in a film and what you've seen stay as they were.
    static let staysQuiet = isDriven && !isDemo
    /// The demo stays off the lock screen, unless that's what is being tested.
    static let showsNowPlaying = !isDemo || AppInfo.environment["VIEBVIEW_NOWPLAYING"] != nil
    /// For pictures of the demo: covers look as if the pointer were on them.
    static let pretendsHover = isDemo && UserDefaults.standard.bool(forKey: "hovered")
    /// Where downloads and everything else lie. On the iPhone still under the app's first name, like its identifier: nothing has to move.
    #if os(macOS)
    static let folder = isDemo ? "viebView-demo" : "viebView"
    #else
    static let folder = isDemo ? "GlassFin-demo" : "GlassFin"
    #endif
    static var version: String { Release.latest.version }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1" }
    static let support = URL(string: "https://nsbmedia.ch/support")!
    static let website = URL(string: "https://nsbmedia.ch/apps/viebview")!
    static let policy = URL(string: "https://nsbmedia.ch/datenschutz/viebview")!
    static let source = URL(string: "https://github.com/the-shoemaker/viebView")!
    static let releases = URL(string: "https://github.com/the-shoemaker/viebView/releases/latest")!
}

#if !DEV
/// The checks for development aren't in this build.
enum DevTools {
    @MainActor static func showDemo() {}
    static func run(_ arguments: [String]) -> Bool { false }
    nonisolated static func redacted(_ url: URL) -> String { "" }
}
#endif
