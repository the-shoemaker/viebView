import SwiftUI

/// What pages show besides the essentials. Pages behind the settings window change smoothly along with the switches.
@MainActor @Observable
final class Extras {
    static let shared = Extras()
    /// Critics' and audiences' scores on posters and pages.
    var ratings = UserDefaults.standard.object(forKey: "showsRatings") as? Bool ?? true { didSet { UserDefaults.standard.set(ratings, forKey: "showsRatings") } }
    /// Your own stars. Off, there's nothing of them anywhere: no stars, order, filter, shelf or page.
    var mine = Mine.isOn { didSet { UserDefaults.standard.set(mine, forKey: "showsMyRatings"); if !mine { Navigator.shared.closeRated() } } }
    /// The year under each poster.
    var year = UserDefaults.standard.object(forKey: "showsYear") as? Bool ?? true { didSet { UserDefaults.standard.set(year, forKey: "showsYear") } }
    /// A tick on what you've seen, and how many episodes are left.
    var watchedMarks = UserDefaults.standard.object(forKey: "showsWatchedMarks") as? Bool ?? true { didSet { UserDefaults.standard.set(watchedMarks, forKey: "showsWatchedMarks") } }
    /// Summaries of episodes you haven't seen yet stay hidden until you hover them.
    var hideSpoilers = UserDefaults.standard.bool(forKey: "hidesSpoilers") { didSet { UserDefaults.standard.set(hideSpoilers, forKey: "hidesSpoilers") } }
    /// 4K, HDR and Dolby Vision badges.
    var formats = UserDefaults.standard.object(forKey: "showsFormats") as? Bool ?? true { didSet { UserDefaults.standard.set(formats, forKey: "showsFormats") } }

    func reread() {
        func kept(_ name: String) -> Bool { UserDefaults.standard.object(forKey: name) as? Bool ?? true }
        ratings = kept("showsRatings"); mine = kept("showsMyRatings"); year = kept("showsYear"); watchedMarks = kept("showsWatchedMarks"); formats = kept("showsFormats")
        hideSpoilers = UserDefaults.standard.bool(forKey: "hidesSpoilers")
    }

    /// For a switch in the settings.
    static func binding<Value>(_ what: ReferenceWritableKeyPath<Extras, Value>) -> Binding<Value> {
        Binding(get: { shared[keyPath: what] }, set: { on in withAnimation(.smooth(duration: 0.35)) { shared[keyPath: what] = on } })
    }
}
