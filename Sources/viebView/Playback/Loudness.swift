import Foundation
#if os(iOS)
import AVFoundation
#endif

/// How loud a place on a volume bar is. Ears hear steps, not amounts: with too gentle a curve everything quiet is squeezed into the last bit of the bar.
enum Loudness {
    /// For the app's own bar, from 0 to 1. A tenth of the way up is 60 decibels down, half way 18.
    static func gain(at place: Float) -> Float { place * place * place }

    /// Where the bar stands. Until 1.18 its curve was gentler: what was chosen then moves to where it sounds the same.
    static func remembered() -> Float {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "volume") != nil else { return 1 }
        let place = defaults.float(forKey: "volume")
        guard !AppInfo.isDriven, !defaults.bool(forKey: "volumeIsCubic") else { return place }
        let same = (pow(max(place, 0), 2 / 3) * 100).rounded() / 100
        defaults.set(same, forKey: "volume"); defaults.set(true, forKey: "volumeIsCubic")
        return same
    }
    static func remember(_ place: Float) {
        guard !AppInfo.isDriven else { return }
        UserDefaults.standard.set(place, forKey: "volume"); UserDefaults.standard.set(true, forKey: "volumeIsCubic")
    }

    #if os(iOS)
    /// On iPhone and iPad the system's volume counts, and its lowest steps are still loud at night. The swipe goes down faster than the
    /// system's own bar, and near the bottom the app turns its own sound down on top. That depends on the system's volume alone,
    /// so the buttons at the side reach just as far down.
    static func system(at place: Double) -> Float { Float(pow(place, 1.5)) }
    static func place(ofSystem volume: Float) -> Double { pow(Double(volume), 1 / 1.5) }
    private static let quietBelow = 0.3
    static func extra(atSystem volume: Float) -> Float {
        let part = min(place(ofSystem: volume) / quietBelow, 1)
        return Float(part * part)
    }
    #endif
}
