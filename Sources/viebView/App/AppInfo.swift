import Foundation

enum AppInfo {
    static let name = "viebView"
    static let isDemo = ProcessInfo.processInfo.environment["VIEBVIEW_SERVER"] != nil
    /// Steps from VIEBVIEW_SHOW drive it, for testing.
    static let isDriven = ProcessInfo.processInfo.environment["VIEBVIEW_SHOW"] != nil
    /// Driven against your own server: it looks, but tells the server nothing, so where you are in a film and what you've seen stay as they were.
    static let staysQuiet = isDriven && !isDemo
    /// The demo stays off the lock screen, unless that's what is being tested.
    static let showsNowPlaying = !isDemo || ProcessInfo.processInfo.environment["VIEBVIEW_NOWPLAYING"] != nil
    /// For pictures of the demo: covers look as if the pointer were on them.
    static let pretendsHover = isDemo && UserDefaults.standard.bool(forKey: "hovered")
    /// Where downloads and everything else lie. Still under the first name, like the bundle identifier: nothing has to move.
    static let folder = isDemo ? "GlassFin-demo" : "GlassFin"
    static var version: String { Release.latest.version }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1" }
    static let support = URL(string: "https://nsbmedia.ch/support")!
}
