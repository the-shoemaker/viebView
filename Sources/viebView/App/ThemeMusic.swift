import AVFoundation
import SwiftUI

/// A show's title music, or a film's, softly, while you're on its pages. It comes in slowly and goes the same way: when you leave, change tabs,
/// play something or put the app away. Back soon, it goes on where it was; after a while, it begins anew. It never ends by itself.
@MainActor @Observable final class ThemeMusic {
    static let shared = ThemeMusic()
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "themeMusic") }
    static let usualVolume = 0.6, volumes = 0.01...1.0
    static var volume: Double { UserDefaults.standard.object(forKey: volumeKey) as? Double ?? usualVolume }
    static let volumeKey: String = { bringOver("themeLoudness"); return "themeLoudness" }()
    /// Even to the ear along the slider, half a decibel for every per cent: from quite soft at the top down to where there's hardly anything
    /// left. Squared, as it was, half of the slider was louder than anyone wants it under a page, and its foot still well to be heard.
    static func gain(_ volume: Double) -> Double { pow(10, (top - (1 - volume) * span) / 20) }
    private static let top = -8.0, span = 52.0
    private static var gain: Float { AppInfo.isDriven ? 0 : Float(gain(volume)) }

    /// Until 1.21.1 the slider was another one. What was set there sounds as it did.
    private static func bringOver(_ key: String) {
        let store = UserDefaults.standard
        guard store.object(forKey: key) == nil, let old = store.object(forKey: "themeVolume") as? Double, old > 0 else { return }
        store.set(min(max(1 - (top - 40 * log10(old)) / span, 0.01), 1), forKey: key)
    }

    @ObservationIgnored private var key: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var start: Task<Void, Never>?
    @ObservationIgnored private var leaving: [ObjectIdentifier: AVAudioPlayer] = [:]
    @ObservationIgnored private var places: [String: (at: Double, left: Date, patience: Double)] = [:]
    @ObservationIgnored private var heard: [(key: String, data: Data)] = []
    @ObservationIgnored private var none: Set<String> = []
    /// Kept up to date by the app coming and going.
    fileprivate(set) var isAway = false

    /// The show or film whose pages are open: also from an episode's page, its cast or its extras.
    static var subject: Item? {
        for route in Navigator.shared.path.reversed() {
            switch route {
            case .item(let item): return item.showID == nil && item.kind != .movie ? nil : item
            case .person, .people, .extras: continue
            default: return nil
            }
        }
        return nil
    }
    fileprivate static func key(_ item: Item) -> String { Copies.shared.showKey(item) }

    /// What should be heard now: nothing, or this show's.
    fileprivate func follow(_ show: Item?) {
        let new = show.map(Self.key)
        guard new != key else { return }
        let toStart = Navigator.shared.path.isEmpty
        leave(over: 1.4, patience: toStart ? 45 : 600)
        key = new
        guard let show, let new, !none.contains(new) else { return }
        start = Task {
            // Not for a page you only pass through.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, key == new, let data = await music(of: show, new), !Task.isCancelled, key == new else { return }
            play(data, new)
        }
    }

    private func music(of show: Item, _ key: String) async -> Data? {
        if let known = heard.first(where: { $0.key == key }) { return known.data }
        // Of the copies on several servers, the first that has some.
        var asked = false
        for one in [show] + (show.kind == .show || show.kind == .movie ? Copies.shared.others(show) : []) {
            guard let id = one.showID ?? (one.kind == .movie ? one.ratingKey : nil), let client = LibraryStore.shared.wire(one.server) else { continue }
            guard let url = await client.theme(of: id) else { asked = true; continue }
            guard let file = try? await HTTP.data("GET", url, headers: client.headers, timeout: 20), file.count > 2000 else { continue }
            let data = await ThemeLoop.make(file) ?? file
            heard.append((key, data)); if heard.count > 4 { heard.removeFirst() }
            return data
        }
        if asked, !Task.isCancelled { none.insert(key) }
        if AppInfo.isDriven { print("THEME none for", show.kind == .movie ? show.title : show.showName) }
        return nil
    }

    private func play(_ data: Data, _ key: String) {
        #if os(iOS)
        // Beside whatever else is on, never instead of it, and quiet with the silent switch.
        let session = AVAudioSession.sharedInstance()
        guard !session.secondaryAudioShouldBeSilencedHint else { return }
        try? session.setCategory(.ambient)
        #endif
        guard let new = try? AVAudioPlayer(data: data), new.duration > 1 else { none.insert(key); return }
        new.numberOfLoops = -1
        new.volume = 0
        if let place = places[key], Date().timeIntervalSince(place.left) < place.patience, place.at < new.duration - 3 { new.currentTime = place.at }
        guard new.play() else { return }
        new.setVolume(Self.gain, fadeDuration: 2.2)
        player = new
        if new.duration >= ThemeLoop.longest { turnDown(new) }
        if AppInfo.isDriven { print(String(format: "THEME plays %@ from %.1f of %.1f", key, new.currentTime, new.duration)) }
    }

    /// One too long to be made ready: it dies away at its end and comes in again all the same.
    private func turnDown(_ long: AVAudioPlayer) {
        Task { [weak long] in
            while let one = long, one === player {
                let left = one.duration - one.currentTime
                guard left < ThemeLoop.out + 0.5 else { try? await Task.sleep(for: .seconds(min(left - ThemeLoop.out, 20))); continue }
                one.setVolume(0, fadeDuration: max(left - 0.3, 0.1))
                try? await Task.sleep(for: .seconds(left + ThemeLoop.rest))
                guard one === player else { return }
                one.currentTime = 0
                one.setVolume(Self.gain, fadeDuration: ThemeLoop.back)
            }
        }
    }

    private func leave(over seconds: Double, patience: Double) {
        start?.cancel(); start = nil
        guard let old = player, let key else { return }
        player = nil
        places[key] = (old.currentTime, Date(), patience)
        if places.count > 30 { places = places.filter { Date().timeIntervalSince($0.value.left) < $0.value.patience } }
        if AppInfo.isDriven { print(String(format: "THEME leaves at %.1f", old.currentTime)) }
        old.setVolume(0, fadeDuration: seconds)
        let id = ObjectIdentifier(old)
        leaving[id] = old
        Task {
            try? await Task.sleep(for: .seconds(seconds + 0.1))
            leaving[id]?.stop(); leaving[id] = nil
        }
    }

    /// Something is about to play: out of its way, and the sound belongs to the film again.
    func giveWay() {
        #if os(iOS)
        if player != nil || !leaving.isEmpty || AVAudioSession.sharedInstance().category == .ambient { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo) }
        #endif
        guard key != nil else { return }
        leave(over: 0.7, patience: 600)
        key = nil
    }
    func volumeChanged() { player?.setVolume(Self.gain, fadeDuration: 0.1) }
}

/// On the main window: follows the pages.
struct PlaysThemes: ViewModifier {
    @AppStorage("themeMusic") private var isOn = false
    @AppStorage(ThemeMusic.volumeKey) private var volume = ThemeMusic.usualVolume
    private var music: ThemeMusic { .shared }

    func body(content: Content) -> some View {
        let show = isOn && !PlayerModel.shared.isOpen && !music.isAway ? ThemeMusic.subject : nil
        content
            .onChange(of: show.map(ThemeMusic.key), initial: true) { music.follow(show) }
            .onChange(of: volume) { music.volumeChanged() }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in if !AppInfo.isDriven { music.isAway = true } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in music.isAway = false }
            #else
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in music.isAway = true }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in music.isAway = false }
            #endif
            .onDisappear { music.follow(nil) }
    }
}

struct ThemeMusicSettings: View {
    @AppStorage("themeMusic") private var isOn = false
    @AppStorage(ThemeMusic.volumeKey) private var volume = ThemeMusic.usualVolume
    var body: some View {
        PartCard(note: "Plays softly on the pages of films and shows your server has it for.") {
            Switch("Play Theme Music", isOn: $isOn)
            if isOn { PartSlider("Theme Volume", value: $volume, in: ThemeMusic.volumes) { "\(Int(($0 * 100).rounded())) %" }.partSpot("Theme Volume") }
        }
    }
}
