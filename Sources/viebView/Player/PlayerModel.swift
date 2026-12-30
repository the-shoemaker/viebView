import AVFoundation
import Observation
import SwiftUI

/// Everything about what's playing: which file and tracks, how it gets here, where you are, and what the controls show.
@MainActor @Observable
final class PlayerModel {
    static let shared = PlayerModel()

    @ObservationIgnored let engine = Engine()

    // MARK: What plays

    private(set) var item: Item? { get { _ = settled; return itemNow } set { itemNow = newValue } }
    private(set) var media: Media?
    private(set) var part: Part?
    /// The player covers the window.
    private(set) var isOpen: Bool { get { _ = settled; return openNow } set { openNow = newValue } }
    /// Small in a corner, so you can look around the app while it plays.
    var isMini: Bool { get { _ = settled; return miniNow } set { miniNow = newValue } }
    /// Open and filling the window.
    var isFull: Bool { isOpen && !isMini }
    private(set) var isPlaying: Bool { get { _ = settled; return playingNow } set { playingNow = newValue } }

    // What's behind the four above. SwiftUI hears of a change just before it's made, and may draw right then: when a reaction to the change
    // before is still due, it's carried out first, and with it all that's waiting. The view then saw the old value and wasn't told again.
    // Closed that way, "no longer playing" and "closed" in one go, the player stayed on the screen, empty, with controls that did nothing.
    // So whoever reads them looks once more when they've really changed.
    private var itemNow: Item? { didSet { if itemNow?.id != oldValue?.id { settle() } } }
    private var openNow = false { didSet { if openNow != oldValue { settle(); PictureInPicture.shared.follow() } } }
    private var miniNow = false {
        didSet {
            guard miniNow != oldValue else { return }
            settle()
            #if os(macOS)
            Flight.shared.changed(toMini: miniNow)
            #else
            PictureInPicture.shared.follow()
            #endif
        }
    }
    private var playingNow = false { didSet { if playingNow != oldValue { settle(); NowPlaying.shared.update(); PictureInPicture.shared.follow() } } }
    private var settled = 0
    @ObservationIgnored private var settles = false
    private func settle() {
        guard !settles else { return }
        settles = true
        DispatchQueue.main.async { MainActor.assumeIsolated { self.settles = false; self.settled &+= 1 } }
    }
    private(set) var isBuffering = false { didSet { if isBuffering != oldValue { PictureInPicture.shared.follow() } } }
    /// Nothing shown yet for this item.
    private(set) var isStarting = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    /// Parts of the film that are here already, as shares of it.
    private(set) var loaded: [ClosedRange<Double>] = []
    private(set) var problem: String?
    private(set) var previews: Previews?
    /// The film's own frames, for the slower drags along the timeline.
    let fine = FineFrames()
    private(set) var chapters: [Chapter] = []
    private(set) var markers: [Marker] = [] { didSet { weighCredits() } }
    /// Something still comes there: between two parts of the credits, or after them.
    private(set) var scenes: [ClosedRange<Double>] = []
    /// From here on there's nothing but credits; infinite when a scene comes at the very end.
    private(set) var ending = Double.infinity
    private func weighCredits() {
        let found = Marker.scenes(in: markers, chapters: chapters, duration: duration)
        if found != scenes { scenes = found }
        ending = Marker.ending(markers, after: found, duration: duration)
    }
    /// The last credits: what comes after them is the next episode.
    func isEnding(_ marker: Marker) -> Bool { marker.kind == .credits && marker.start >= ending - 0.5 && (marker.isFinal || marker.end > duration - 15) }
    /// The film is known to have a scene in or after its credits, but nobody says where.
    private(set) var hidesScene = false
    func pretendHiddenScene() { hidesScene = true }
    /// Width to height of the picture, for placing subtitles on it.
    private(set) var videoAspect: CGFloat = 16 / 9

    // MARK: Tracks

    private(set) var audioTracks: [Stream] = []
    private(set) var subtitleTracks: [Stream] = []
    private(set) var audio: Stream?
    private(set) var subtitle: Stream? { didSet { if subtitle?.id != oldValue?.id { recallDelay() } } }
    /// What's on screen now.
    private(set) var cues: [Cue] = []
    /// Seconds: positive shows them later.
    var subtitleDelay = 0.0 { didSet { if subtitleDelay != oldValue { updateCues(); if !recalling { matching = nil; matchTask?.cancel(); keepDelay() } } } }

    // MARK: Subtitles in step with the voices

    enum Matching: Equatable { case listening(Double), moved(Double), fits, unsure }
    /// Where matching them to the voices is, or how it went.
    private(set) var matching: Matching?
    @ObservationIgnored private var matchTask: Task<Void, Never>?
    @ObservationIgnored private var recalling = false

    /// Puts the subtitles in step with the voices, from what was heard since the film began. With too little to go by it goes on listening until it's sure.
    func matchSubtitles() {
        guard let chosen = subtitle else { return }
        matchTask?.cancel()
        withAnimation(.smooth(duration: 0.25)) { matching = .listening(0) }
        let began = Date()
        matchTask = Task {
            while !Task.isCancelled, subtitle?.id == chosen.id {
                let lines = (cueStore[chosen.id] ?? []).filter { $0.end.isFinite }.map { (start: $0.start, end: $0.end) }, voices = engine.voices
                let (found, heard) = await Task.detached(priority: .userInitiated) { (voices.delay(for: lines), voices.seconds([])) }.value
                guard !Task.isCancelled, subtitle?.id == chosen.id else { return }
                if let found, found.isSure {
                    let new = (found.delay * 10).rounded() / 10, change = new - subtitleDelay
                    if AppInfo.isDriven { print("MATCHED \(String(format: "%.2f sure %.1f", found.delay, found.sure))") }
                    if abs(change) >= 0.25 { recalling = true; subtitleDelay = new; recalling = false; keepDelay() }
                    withAnimation(.smooth(duration: 0.25)) { matching = abs(change) >= 0.25 ? .moved(change) : .fits }
                    Haptics.done()
                    return
                }
                // Twelve minutes of film and still nothing stands out, or a good while of waiting.
                if heard > 720 || Date().timeIntervalSince(began) > 600 { withAnimation(.smooth(duration: 0.25)) { matching = .unsure }; return }
                withAnimation(.smooth(duration: 0.25)) { matching = .listening(min(0.95, heard / 180)) }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
    func stopMatching() { matchTask?.cancel(); withAnimation(.smooth(duration: 0.25)) { matching = nil } }

    /// Kept for this file and these subtitles: next time they're in step from the start.
    private var delayKey: String? { subtitle.flatMap { s in part.map { "\(item?.server ?? "")/\($0.id)/\(s.id)" } } }
    private func keepDelay() {
        guard let delayKey, !AppInfo.isDemo else { return }
        var all = UserDefaults.standard.dictionary(forKey: "subtitleDelays") as? [String: Double] ?? [:]
        all[delayKey] = abs(subtitleDelay) < 0.05 ? nil : subtitleDelay
        if all.count > 500 { all = Dictionary(uniqueKeysWithValues: all.shuffled().prefix(400).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(all, forKey: "subtitleDelays")
    }
    private func recallDelay() {
        matchTask?.cancel(); matching = nil
        recalling = true
        subtitleDelay = delayKey.flatMap { (UserDefaults.standard.dictionary(forKey: "subtitleDelays") as? [String: Double])?[$0] } ?? 0
        recalling = false
    }
    var subtitleSize = UserDefaults.standard.object(forKey: "subtitleSize") as? Double ?? 1 { didSet { UserDefaults.standard.set(subtitleSize, forKey: "subtitleSize") } }

    // MARK: How it gets here

    enum Mode: Equatable { case direct, converted(Rung) }
    private(set) var mode = Mode.direct
    /// For this film only; the settings hold the usual one.
    var quality = QualityMode.automatic
    /// The Mac can't decode the original, so it's always converted. Or the server won't hand out the file: see `fileRefused`.
    private(set) var mustConvert = false
    /// The server can make smaller versions of this one. Not of a trailer it only passes on.
    private(set) var convertible = true
    /// The server won't send the file itself (some answer every request for it with an error), but it can repackage it:
    /// the same picture and sound, nothing converted.
    private(set) var fileRefused = false
    /// Repackaging didn't work either: then only converting is left.
    @ObservationIgnored private var copyFailed = false
    /// Converted only because nothing else plays here.
    var cannotDecode: Bool { mustConvert && !fileRefused }
    /// The original can be had, as the file or repackaged.
    var hasOriginal: Bool { !mustConvert || (fileRefused && !copyFailed) }
    /// Subtitles drawn into the converted picture.
    private(set) var burned: Stream?
    private(set) var stats = Stats()
    var showsStats = false
    /// The last minute and a half, for the graph in the playback details.
    private(set) var samples: [PlaybackSample] = []
    private func sample() {
        let counts = engine.frameCounts, late = max(0, counts.late - sampledLate)
        sampledLate = counts.late
        var needs = fileKbps
        if case .converted(let rung) = mode { needs = Double(rung.copies ? rung.kbps : rung.totalKbps) }
        let now = Date()
        // In one go: the graph is drawn once per sample.
        samples = samples.drop { now.timeIntervalSince($0.at) > PlaybackSample.span } + [PlaybackSample(at: now, kbps: Throughput.shared.fresh(within: 3).map { $0 / 1000 }, needs: needs * Double(max(speed, 0.25)), ahead: stats.aheadSeconds, late: late, waiting: isBuffering && !isStarting)]
    }
    @ObservationIgnored private var sampledLate = 0

    struct Stats: Equatable {
        var throughput: Double?
        var aheadSeconds = 0.0
        var memorySeconds = 0.0
        var source = ""
        var video = ""
        var audio = ""
        var stalls = 0
        var switches = 0
        var dropped = 0
        var frames = 0
    }

    // MARK: Around the film

    /// Where a jump came from, to go back to if it was a mistake.
    private(set) var returnPoint: Double?
    private(set) var returnShown = false
    @ObservationIgnored private var returnTask: Task<Void, Never>?
    /// The whole show, for the episode list in the player.
    private(set) var episodes: [Item] = []
    /// Stops by itself: after this one, or at a time.
    /// `atTime`: a moment in the film, the end of a chapter.
    enum Sleep: Equatable { case off, afterThis, at(Date), atTime(Double) }
    var sleep = Sleep.off
    /// A card over the picture: the sleep timer went off, or, after several episodes in a row, whether anyone's still watching.
    enum Rest: Equatable { case slept, stillWatching }
    private(set) var rest: Rest?
    /// Episodes started one after the other with nobody touching anything.
    @ObservationIgnored private var autoStarts = 0
    /// What comes after this and what came before: in the show's order, or in the shuffle's.
    private(set) var nextEpisode: Item?
    private(set) var previousEpisode: Item?
    private(set) var shuffle: Shuffle?
    /// Turned off in the player: there to go on with.
    private(set) var pausedShuffle: Shuffle?
    /// Seconds left until the next episode starts by itself.
    private(set) var countdown: Double?
    /// The screen about the next episode: from the credits on (without counting yet), or once this one has ended.
    private(set) var upNextShown = false
    var countdownPaused = false {
        didSet {
            guard oldValue != countdownPaused, countdown != nil else { return }
            if countdownPaused { countdownRest = max(0, countdownEnd?.timeIntervalSinceNow ?? countdownRest); countdownEnd = nil } else { countdownEnd = Date().addingTimeInterval(countdownRest) }
        }
    }
    /// When it's over; nil while it's held.
    private(set) var countdownEnd: Date?
    @ObservationIgnored private var countdownRest = 0.0
    @ObservationIgnored private var countdownTotal = 1.0
    /// How much of it is over, from 0 to 1. The bar asks for every picture: pushed on ten times a second, it went in jerks.
    func counted(at date: Date) -> Double { min(1, max(0, 1 - (countdownEnd?.timeIntervalSince(date) ?? countdownRest) / countdownTotal)) }
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    private(set) var upNextDismissed = false
    /// The intro or credits you're in.
    private(set) var marker: Marker?
    // Not `as? Float`: given on the command line (-volume 0, for quiet test runs) it's text, and counted as full volume.
    var volume: Float = Loudness.remembered() { didSet { setLoudness(); Loudness.remember(volume) } }
    #if os(iOS)
    /// The system's volume, which the buttons at the side change too.
    @ObservationIgnored private var systemVolume: NSKeyValueObservation?
    func setLoudness() { engine.volume = Loudness.gain(at: volume) * Loudness.extra(atSystem: AVAudioSession.sharedInstance().outputVolume) }
    #else
    func setLoudness() { engine.volume = Loudness.gain(at: volume) }
    #endif
    var muted = false { didSet { engine.muted = muted } }
    /// A step louder or quieter, with the keys: the bars showing it glide there. Louder also ends a mute.
    func turn(by step: Float) {
        withAnimation(.smooth(duration: 0.22)) {
            if step > 0 { muted = false }
            // In whole steps: added up as they are, the ends were missed by a hair.
            volume = min(1, max(0, ((volume + step) * 100).rounded() / 100))
        }
    }
    var speed: Float = 1 { didSet { engine.rate = speed; NowPlaying.shared.update(); PictureInPicture.shared.follow() } }
    var notice: String?

    // MARK: Inside

    private struct Plan {
        var input: Engine.Input
        var mode: Mode
        var session: String?
        var file: NetworkFile?
        var stream: HLSStream?
        /// Where the conversion begins in the film.
        var origin: Double?
        /// Which of the film's files, if it lies in several.
        var part = 0
    }
    /// Where each file begins in the film, if it lies in several (a disc in two halves, say). Empty for one, as nearly all are.
    @ObservationIgnored private var partStarts: [Double] = []
    /// The one whose tracks are shown.
    @ObservationIgnored private var partNow = 0
    /// Chosen, but the file playing now doesn't have them: taken up again in the next that does.
    @ObservationIgnored private var missedSound: Stream?
    @ObservationIgnored private var missedWords: Stream?
    @ObservationIgnored private var joinedAt = Date.distantPast
    /// This film's picture is decoded here, not by the hardware.
    @ObservationIgnored private var decodesHere = false
    @ObservationIgnored private var loadedAt = Date.distantPast
    @ObservationIgnored private var active: Plan?
    @ObservationIgnored private var incoming: Plan?
    @ObservationIgnored private var demuxer: Demuxer?
    /// The server's streams by the demuxer's numbering.
    @ObservationIgnored private var byIndex: [Int: Stream] = [:]
    @ObservationIgnored private var cueStore: [String: [Cue]] = [:]
    @ObservationIgnored private var fetchedSubtitles: Set<String> = []
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var session = UUID().uuidString.lowercased()
    /// The second name, for a conversion joined on after the one playing.
    @ObservationIgnored private var otherSession = UUID().uuidString.lowercased()
    /// Conversions the server stopped answering for: never asked for again.
    @ObservationIgnored private var abandoned: Set<String> = []
    @ObservationIgnored private var lastSwitch = Date.distantPast
    @ObservationIgnored private var goodSince: Date?
    @ObservationIgnored private var memory: TrackMemory?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var skippedIntro: Set<Double> = []
    @ObservationIgnored private(set) var startedAt = Date()
    /// Waiting right after a jump is expected, not a stall.
    @ObservationIgnored private var jumpedAt = Date.distantPast
    @ObservationIgnored private var probing = false

    private init() {
        setLoudness()
        #if os(iOS)
        systemVolume = AVAudioSession.sharedInstance().observe(\.outputVolume) { _, _ in Task { @MainActor in PlayerModel.shared.setLoudness() } }
        #endif
        engine.events = { [weak self] event in self?.handle(event) }
        engine.noted = { [past = SkipFinder.shared.past] in past.hear($0, frames: $1, channels: $2, rate: $3, at: $4) }
        NowPlaying.shared.start()
        // Back from another app (or another device): see whether it was watched on elsewhere in the meantime.
        #if os(macOS)
        let active = NSApplication.didBecomeActiveNotification
        #else
        let active = UIApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.addObserver(forName: active, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LibraryStore.shared.cameBack(); SeerrWatch.shared.cameBack(); PlayerModel.shared.cameToFront(); Task { await PlayerModel.shared.catchUp() } }
        }
        #if os(iOS)
        // Before anything is seen of it.
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { PlayerModel.shared.pictureReturns() } }
        #endif
        // Off to another app (or another device): the server hears where this is now, so that one starts right here.
        #if os(macOS)
        let leaving = NSApplication.willResignActiveNotification
        #else
        let leaving = UIApplication.didEnterBackgroundNotification
        #endif
        NotificationCenter.default.addObserver(forName: leaving, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                #if os(iOS)
                PlayerModel.shared.wentAway()
                PlayerModel.shared.pictureLeaves()
                #endif
                SkipFinder.shared.past.save()
                PlayerModel.shared.tellWhereWeAre(); LibraryStore.shared.wentAway()
            }
        }
    }

    #if os(iOS)
    /// The app was left, or the phone locked: a film nobody sees doesn't run on. It stays where the lock screen and the headphones
    /// can start it again, and then goes on without the picture. Picture in Picture goes on; from the mini player that comes by itself, a moment later.
    func wentAway() {
        let defaults = UserDefaults.standard
        guard isOpen, isPlaying || countdown != nil, defaults.object(forKey: "pausesWhenAway") == nil || defaults.bool(forKey: "pausesWhenAway") else { return }
        let pip = PictureInPicture.shared
        guard !pip.isActive, !pip.isComing else { return }
        guard isMini, PictureInPicture.isPossible else { rests(); return }
        let app = UIApplication.shared
        var ticket = UIBackgroundTaskIdentifier.invalid
        ticket = app.beginBackgroundTask { app.endBackgroundTask(ticket) }
        Task {
            for _ in 0..<10 where !pip.isActive && !pip.isComing { try? await Task.sleep(for: .milliseconds(100)) }
            if !pip.isActive, !pip.isComing, app.applicationState == .background { rests(); try? await Task.sleep(for: .seconds(1)) }
            app.endBackgroundTask(ticket)
        }
    }
    /// The picture waits behind a still of itself, which is also what the app switcher shows.
    func pictureLeaves() {
        guard isOpen, active != nil else { return }
        let pip = PictureInPicture.shared
        func leave() {
            guard !pip.isActive, !pip.isComing, !pictureIsAway else { return }
            pictureIsAway = true
            VideoOwner.cover()
            engine.leavesScreen()
        }
        guard isMini, PictureInPicture.isPossible else { leave(); return }
        Task {
            // From the corner it goes on in a window of the system's, if that comes.
            try? await Task.sleep(for: .seconds(1.1))
            if UIApplication.shared.applicationState == .background { leave() }
        }
    }
    func pictureReturns() {
        guard pictureIsAway else { return }
        pictureIsAway = false
        engine.returnsToScreen { [weak self] there in
            guard let self else { return }
            if AppInfo.isDriven { print("PICTURE back from memory \(there)") }
            if !there { isPictureLost = true; bringPictureBack() }
            Task {
                try? await Task.sleep(for: .seconds(0.35))
                for _ in 0..<40 where self.isPictureLost || self.isBuffering { try? await Task.sleep(for: .milliseconds(100)) }
                if !self.pictureIsAway { VideoOwner.uncover() }
            }
        }
    }
    @ObservationIgnored private var pictureIsAway = false
    private func rests() {
        // Between two episodes the next one doesn't begin unseen either.
        stopCount()
        if isPlaying { pause() }
        if AppInfo.isDriven { print("LEFT: paused at \(time.clock)") }
    }
    #endif

    // MARK: Watching on elsewhere

    /// Where we last told the server we are. If it says something else, another device moved on.
    @ObservationIgnored private var toldAt: Double?
    @ObservationIgnored private var pausedSince: Date?
    @ObservationIgnored private var caughtUpAt = Date.distantPast
    @ObservationIgnored private var viewsAtStart = 0
    /// What the server said last time it was asked. Only a change from that is another device: a server that simply
    /// hasn't heard of our latest position yet must not pull us back to an old one.
    @ObservationIgnored private var serverSaw: Double?
    /// The last few positions told: the server may be a report or two behind, which is still us.
    @ObservationIgnored private var toldLately: [Double] = []
    /// Another device went on from here: nothing from this one may overwrite that.
    @ObservationIgnored private var overtaken = false

    /// While paused (or after coming back to the app), asks where the server thinks this is. Picks up there, or in the episode watched since.
    private static let asksInDemo = AppInfo.environment["VIEBVIEW_CATCHUP"] != nil
    func catchUp(force: Bool = false) async {
        guard let item, item.kind != .video, let client, isOpen, !isPlaying, !isStarting, !AppInfo.isDemo || Self.asksInDemo, force || Date().timeIntervalSince(caughtUpAt) > 8 else { return }
        caughtUpAt = Date()
        guard let fresh = try? await client.item(item.ratingKey), self.item?.id == item.id, !isPlaying else { return }
        let theirs = fresh.viewOffset.map { $0 / 1000 }
        let mine = toldAt ?? time
        let ours = theirs.map { at in toldLately.contains { abs($0 - at) < 3 } } ?? false
        let moved = abs((theirs ?? 0) - (serverSaw ?? theirs ?? 0)) > 3 && !ours
        serverSaw = theirs
        if moved, let theirs, theirs > 5, abs(theirs - mine) > 8, abs(theirs - time) > 8 {
            jump(to: theirs, remember: true)
            notice = L("Picked up at \(theirs.clock), where you got to on another device.")
            return
        }
        guard (fresh.viewCount ?? 0) > viewsAtStart, theirs == nil else { return }
        // From some point on the server counts it as watched all by itself. Paused in the credits, that was us and nobody else.
        guard max(toldLately.max() ?? 0, time) < duration * 0.75 else { viewsAtStart = fresh.viewCount ?? viewsAtStart; return }
        // Finished elsewhere. Perhaps already into the next one?
        overtaken = true
        if item.kind == .episode, shuffle == nil, let show = item.showID {
            let going = ((try? await client.continueWatching()) ?? []) + ((try? await client.nextUp()) ?? [])
            if self.item?.id == item.id, !isPlaying, let later = going.first(where: { $0.showID == show && $0.ratingKey != item.ratingKey }) {
                notice = L("You watched on elsewhere: here’s \(later.episodeLabel ?? later.title).")
                // Paused it was, and paused it stays: nothing starts to play because of what another device did.
                play(later, waits: true)
                return
            }
        }
        notice = L("Watched to the end on another device.")
    }

    var client: (any VideoClient)? { copy ?? item.flatMap { LibraryStore.shared.client(for: $0) } }
    /// It plays from this device.
    private(set) var copy: LocalCopy?
    /// The server went away in the middle of it: from here then, even if it's a smaller version.
    @ObservationIgnored private var needsCopy: String?
    /// Playing, or about to go on with the next one.
    var isGoing: Bool { isPlaying || countdown != nil && !countdownPaused && isOver }
    /// It has played to its very end. Not told by the time: picture and sound may end a little before the length a file claims.
    @ObservationIgnored private(set) var isOver = false
    var isConverting: Bool { if case .converted = mode { true } else { false } }
    var remaining: Double { max(0, duration - time) }
    /// "Ends at 22:41", at the current speed.
    var endsAt: String { PartDate.time(Date().addingTimeInterval(remaining / Double(max(speed, 0.25)))) }
    var currentChapter: Chapter? { chapters.last { $0.start <= time + 0.25 } }
    var progress: Double { duration > 0 ? min(1, time / duration) : 0 }

    // MARK: Opening

    /// Plays an item from where you stopped, or from `at`.
    /// `here`: this very copy, though another server may have a better one. `tracks`: these languages, whatever would be chosen otherwise.
    func play(_ item: Item, from at: Double? = nil, mediaID: String? = nil, here: Bool = false, tracks: TrackMemory? = nil, staysMini: Bool = false, goesOn: Bool = false, waits: Bool = false) {
        var item = item
        // Something picked by hand isn't part of the shuffle any more; the next in it, or the same from another server, is.
        // The one before has to know how far it came; put away, it's taken up again with its show.
        if !goesOn { keepShuffle(); shuffle = nil; pausedShuffle = nil }
        if !waits { isFollowing = false }
        ThemeMusic.shared.giveWay()
        noteFinished(before: item)
        shuffleShown = false; pickedUp = false; startsAnew = false
        if !goesOn { pickUpShuffle(with: item) }
        let here = here || mediaID != nil
        // Another server's copy of it may be on this device.
        if !here, !Downloads.shared.isHere(item), item.kind == .movie, let twin = Copies.shared.others(item).first(where: { Downloads.shared.isHere($0) }) { item = LibraryStore.shared.fresh(twin) }
        asked = (item, at, mediaID, here, tracks)
        ContinueWatching.shared.played(item)
        closings += 1
        loadTask?.cancel()
        stopReporting()
        // The last picture is still up while the curtain falls: it keeps its shape until then.
        // And it stays the last picture: a next one that's quick to come would show up in its place.
        let shape = videoAspect, wasOpen = isOpen
        if wasOpen, !isMini { VideoOwner.leaveStill(for: Self.curtainFall + 0.03) }
        reset()
        if wasOpen { videoAspect = shape }
        self.item = item
        if [.movie, .episode].contains(item.kind) { shuffle?.playing(item); keepShuffle() }
        copy = Downloads.shared.copy(for: item, mediaID: mediaID, force: needsCopy == item.id)
        needsCopy = nil
        #if os(iOS)
        VideoOwner.uncover(slowly: false)
        // The phone's player comes up by fading in over black, not sliding up as a sheet would.
        var quiet = Transaction(); quiet.disablesAnimations = true
        withTransaction(quiet) { isOpen = true }
        #else
        isOpen = true
        #endif
        // One after the other, in the corner it stays in the corner.
        if !staysMini, !waits { isMini = false }
        viewsAtStart = item.viewCount ?? 0; overtaken = false; toldAt = nil; pausedSince = nil; serverSaw = nil; toldLately = []
        isStarting = true
        isAnother = true; clears = wasOpen
        firstPicture?.cancel()
        isPlaying = !waits
        startedAt = Date()
        withAnimation(.smooth(duration: 0.3)) {}
        helped = 0; movedAt = nil; triedServers = []
        watchAsking()
        loadTask = Task {
            // One request that gets no answer isn't the server gone: the phone may just have woken up, or changed networks.
            // Look for the server anew and ask again before giving up.
            var answer: Item?
            let isOne = item.kind != .show && item.kind != .season
            if isOne { answer = Ahead.shared.details(item, from: at); if answer == nil { answer = await self.details(of: item) } }
            if answer == nil, !LibraryStore.shared.offlineMode, isOne || LibraryStore.shared.client(for: item) == nil {
                await LibraryStore.shared.reconnect()
                guard !Task.isCancelled else { return }
                if isOne { answer = await self.details(of: item) }
            }
            guard !Task.isCancelled else { return }
            // Its server is gone, but another one has it too.
            if isOne, answer == nil, copy == nil, !Copies.shared.others(item).isEmpty {
                let found = await Copies.shared.details(item)
                guard !Task.isCancelled else { return }
                if let other = Copies.shared.best(of: found, memory: tracks) { answer = other; self.item = other }
            }
            guard var first = copy ?? LibraryStore.shared.client(for: answer ?? item) else { fail(Self.unreachable, waits: true); return }
            var full: Item
            if item.kind == .show || item.kind == .season {
                // A show plays the episode you're up to.
                guard let next = await self.episode(toPlayIn: item, first) else { if !Task.isCancelled { fail(L("There’s nothing to play.")) }; return }
                full = next
            } else if let found = answer {
                // Always asked afresh: the list it came from may be older than what another device did since.
                full = found
                viewsAtStart = max(viewsAtStart, found.viewCount ?? 0)
                serverSaw = found.viewOffset.map { $0 / 1000 } ?? 0
                if at == nil, !AppInfo.isDemo { LibraryStore.shared.forgetLocalProgress(of: item) }
            } else if item.media.first?.parts.first?.streams.isEmpty ?? true || item.isPartial {
                fail(Self.unreachable, waits: true); return
            } else { full = item }
            guard !Task.isCancelled else { return }
            // Asked for the show: only now is it known which of its episodes that is.
            if !goesOn, shuffle == nil, item.kind == .show || item.kind == .season { pickUpShuffle(with: full); shuffle?.playing(full); self.item = full; keepShuffle() }
            let remembered = tracks ?? TrackMemory.recall(full.showID.map { _ in Copies.shared.showKey(full) })
            if copy == nil, !Copies.shared.others(full).isEmpty {
                // On other servers too: the copy that suits best, going on from where you were last, whichever server that was on.
                let all = [full] + (await Copies.shared.details(full)).filter { $0.server != full.server }
                guard !Task.isCancelled else { return }
                let together = Copies.together(all)
                // Going on somewhere in the middle: only in a copy as long as the one it was in. In another cut the same minute is another scene.
                let was = all.first { $0.viewOffset == together.viewOffset } ?? full
                let fitting = (at ?? together.resumeSeconds ?? 0) > 60 ? all.filter { abs($0.seconds - was.seconds) <= max(90, was.seconds * 0.04) } : all
                if !here, let best = Copies.shared.best(of: fitting.filter { !LibraryStore.shared.unreachable.contains($0.server ?? "") }, memory: remembered), best.id != full.id, let other = LibraryStore.shared.client(for: best) {
                    full = best; first = other
                    serverSaw = best.viewOffset.map { $0 / 1000 } ?? 0
                }
                copies = all.filter { $0.id != full.id }
                full.viewOffset = together.viewOffset; full.lastViewedAt = together.lastViewedAt; full.viewCount = together.viewCount
                if AppInfo.isDriven { print("COPIES \(all.map { "\($0.server ?? "")/\($0.ratingKey) \($0.media.first?.label ?? "")" }) plays \(full.id)") }
            }
            self.item = full
            let client: any VideoClient = copy ?? first
            // Trailers that only pass through the server aren't converted either. Without conversions, the version itself has to fit the connection.
            let converts = client.converts && !(full.kind == .video && full.media.first?.part?.key.hasPrefix("/services/") == true)
            convertible = converts
            let fits = converts || full.media.count < 2 ? nil : Throughput.shared.bitsPerSecond.flatMap { bps in full.media.first { Double($0.bitrate ?? 0) * 1000 < bps * 0.7 } }
            let media = full.media.first { $0.id == mediaID } ?? fits ?? full.media.first
            guard let media, let part = media.part else { fail(L("This has no file to play.")); return }
            self.media = media
            self.part = part
            partNow = 0; missedSound = nil; missedWords = nil; decodesHere = false
            let lengths = media.parts.map { ($0.duration ?? 0) / 1000 }
            partStarts = copy == nil && lengths.count > 1 && !lengths.contains { $0 <= 0 } ? lengths.indices.map { lengths[..<$0].reduce(0, +) } : []
            if let w = media.width, let h = media.height, w > 0, h > 0 { take(shape: CGFloat(w) / CGFloat(h)) }
            duration = partStarts.isEmpty ? (media.duration ?? full.duration ?? 0) / 1000 : lengths.reduce(0, +)
            chapters = full.chapters
            markers = SkipFinder.shared.complete(Marker.believable(full.markers, duration: duration) + Marker.named(in: full.chapters, besides: full.markers, duration: duration), of: full, seconds: duration)
            memory = remembered
            prepareTracks(full, part)
            mustConvert = convertible && !Self.canPlay(media, part)
            quality = converts ? QualityMode.setting(Connection.shared.isMobile ? "qualityMobile" : "quality") : .original
            var start = at ?? (startsAnew ? 0 : nil) ?? full.resumeSeconds.map { $0 > duration - 30 ? 0 : max(0, $0 - 2) } ?? 0
            // Back after a while away: a few seconds of what was already seen, to find the thread again.
            if at == nil, !startsAnew, start > 0, let viewed = full.lastViewedAt, Date().timeIntervalSince1970 - Double(viewed) > PlaybackPrefs.breakLength {
                start = max(0, start + 2 - PlaybackPrefs.backAfterBreak)
            }
            time = start
            if AppInfo.isDriven { print(String(format: "START begins loading after %.0f ms", Date().timeIntervalSince(startedAt) * 1000)) }
            begin(at: start)
            loadExtras(full, media, part, client)
            findSkips(full, client)
            startTicking()
        }
    }

    /// Something else than before is about to be loaded.
    @ObservationIgnored private var isAnother = false
    /// And the picture of the one before is still up.
    @ObservationIgnored private var clears = false
    @ObservationIgnored private var firstPicture: Task<Void, Never>?
    /// The curtain opens on the new film, not on the end of the last one: enough is there to play, but its first picture may
    /// still be in the decoder. Not for long, though: some files have no picture, and in the background none is shown.
    private func openCurtain() {
        firstPicture?.cancel()
        let session = closings, since = Date()
        firstPicture = Task {
            while !engine.showsPicture, Date().timeIntervalSince(since) < 1.5 {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
            }
            guard session == closings, isStarting else { return }
            if AppInfo.isDriven { print(String(format: "FIRST PICTURE %@ at %.2f after %.0f ms, there %d", item?.ratingKey ?? "", Date().timeIntervalSince(startedAt), Date().timeIntervalSince(since) * 1000, engine.showsPicture ? 1 : 0)) }
            withAnimation(.smooth(duration: 0.2)) { isStarting = false }
            showShuffle()
            // Others learn right away what's on, whatever the server makes of it. A shuffle tells its own place.
            if let item, shuffle?.isIn(item) != true { JustStarted.shared.began(item); startedHere = (item, Date()) }
        }
    }

    /// How long it takes to go dark between two episodes.
    static let curtainFall = 0.22
    /// The new picture's shape, once the one before is out of sight: taken at once, the last picture grew or shrank into it.
    private func take(shape: CGFloat, turned: Int = 0, followed: Bool = false) {
        // What the file says takes the place of what the server said, also while that one still waits.
        shapeTask?.cancel()
        if !followed { shapeBase = nil }
        let wait = isMini || !isOpen ? 0 : Self.curtainFall + 0.05 - Date().timeIntervalSince(startedAt), session = closings
        guard wait > 0, abs(shape - videoAspect) > 0.001 || turned != AmbientGlow.turned else { videoAspect = shape; engine.turn(turned); return }
        shapeTask = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled, session == closings { videoAspect = shape; engine.turn(turned) }
        }
    }
    @ObservationIgnored private var shapeTask: Task<Void, Never>?

    /// Some films change the size of their pictures partway (recordings switching between 4:3 and 16:9, some conversions): the shape
    /// goes along. Measured against the first picture, whose shape is known to be right, so pixels that aren't square count the same.
    @ObservationIgnored private var shapeBase: (item: String, ratio: CGFloat, aspect: CGFloat)?
    @ObservationIgnored private var shapeSeen: (ratio: CGFloat, times: Int)?
    @ObservationIgnored private var shapeWaits: (item: String, times: Int) = ("", 0)
    private func followShape() {
        guard let id = item?.id, !isStarting, shapeTask == nil || shapeTask?.isCancelled == true || Date().timeIntervalSince(startedAt) > 3,
              Date().timeIntervalSince(startedAt) > 1.5, !PictureInPicture.shared.isActive,
              let buffer = engine.display.sampleBufferRenderer.displayedPixelBuffer() else { return }
        let width = CGFloat(CVPixelBufferGetWidth(buffer)), height = CGFloat(CVPixelBufferGetHeight(buffer))
        guard width > 16, height > 16 else { return }
        var ratio = width / height
        if let pixel = CVBufferCopyAttachment(buffer, kCVImageBufferPixelAspectRatioKey, nil) as? [String: Any],
           let across = (pixel[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String] as? NSNumber)?.doubleValue,
           let down = (pixel[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String] as? NSNumber)?.doubleValue, across > 0, down > 0 { ratio *= across / down }
        // The first picture of this film that has the shape it's known to have: just after another one began, the last picture of the one
        // before may still be on the screen, and taken as the first it made the new one the wrong shape. Pictures that never agree for
        // two seconds are taken as they are (pixels that aren't square without saying so).
        guard let first = shapeBase, first.item == id else {
            let sideways = AmbientGlow.turned % 180 != 0
            if shapeWaits.item != id { shapeWaits = (id, 0) }
            shapeWaits.times += 1
            if abs((sideways ? 1 / ratio : ratio) / videoAspect - 1) < 0.02 || shapeWaits.times > 4 { shapeBase = (id, ratio, videoAspect) }
            shapeSeen = nil; return
        }
        let sideways = AmbientGlow.turned % 180 != 0
        let shape = sideways ? first.aspect * first.ratio / ratio : first.aspect * ratio / first.ratio
        guard abs(shape / videoAspect - 1) > 0.02 else { shapeSeen = nil; return }
        // Twice running, not for one odd picture.
        if let seen = shapeSeen, abs(seen.ratio - ratio) < 0.001 {
            shapeSeen = nil
            if AppInfo.isDriven { print("SHAPE now \(shape), was \(videoAspect): pictures \(Int(width))x\(Int(height))") }
            take(shape: shape, turned: AmbientGlow.turned, followed: true)
        } else { shapeSeen = (ratio, 1) }
    }

    /// Asking what there is to play has an end too: until that's known, nothing else looks after it.
    private func watchAsking() {
        let session = closings
        Task {
            try? await Task.sleep(for: .seconds(40))
            guard session == closings, isStarting, media == nil, problem == nil else { return }
            loadTask?.cancel()
            fail(Self.unreachable, waits: true)
        }
    }

    // MARK: No wait without an end

    /// How often it was helped along since it last played for a while, when the wait last got anywhere, and what had come in by then.
    @ObservationIgnored private var helped = 0
    @ObservationIgnored private var movedAt: Date?
    @ObservationIgnored private var cameIn: Int64 = -1
    @ObservationIgnored private var fullSince: Date?
    /// Whose copy of this one was tried already, so two servers don't hand it back and forth.
    @ObservationIgnored private var triedServers: Set<String> = []
    /// Longer than any server takes that's going to answer. A conversion has to be begun first.
    private var waitLimit: Double {
        if AppInfo.isDriven, UserDefaults.standard.double(forKey: "waitLimit") > 0 { return UserDefaults.standard.double(forKey: "waitLimit") }
        return isConverting ? 24 : 10
    }
    /// Waiting for the film is only waiting while something comes in. Whatever the reason nothing does (a connection that died without
    /// a word, a drive that doesn't answer, a mistake in here), it's helped along, each time a different way: the same again on a
    /// fresh connection, then converted by the server, then from another server. And then it says so, with a button, and goes on trying.
    private func mindTheWait() {
        guard item != nil, media != nil, problem == nil, isBuffering || isStarting, pendingTarget == nil, Platform.isInFront || !Platform.isTouch || PictureInPicture.shared.isActive else {
            movedAt = nil; fullSince = nil
            if helped > 0, problem == nil, !isBuffering, !isStarting, Date().timeIntervalSince(lastSwitch) > 60 { helped = 0; triedServers = [] }
            return
        }
        // A smaller version on its way in counts as much as what it takes over from.
        let now = Date(), received = [active, incoming].reduce(Int64(0)) { $0 + ($1?.file?.received ?? $1?.stream?.received ?? 0) }
        guard let moved = movedAt else { movedAt = now; cameIn = received; fullSince = nil; return }
        // The engine is through with waiting, and only the sign for it is still up.
        if !isStarting, !engine.isBuffering, now.timeIntervalSince(max(moved, loadedAt, jumpedAt)) > 2 {
            Troubles.note("the wait was over already", self)
            movedAt = nil
            withAnimation(.smooth(duration: 0.2)) { isBuffering = false }
            return
        }
        // Plenty has come in, and still nothing plays: then it isn't the connection.
        var plenty = false
        if let file = active?.file { plenty = Double(file.bufferedAhead) > max(50_000_000, fileKbps * 5000) } else if let stream = active?.stream { plenty = stream.secondsAhead > 45 }
        fullSince = plenty ? fullSince ?? now : nil
        if received != cameIn, now.timeIntervalSince(fullSince ?? now) < waitLimit { cameIn = received; movedAt = now; return }
        // Not from when it last tried by itself: trying again and again without end is what this is for.
        guard now.timeIntervalSince(max(moved, jumpedAt)) > waitLimit || now.timeIntervalSince(fullSince ?? now) > waitLimit else { return }
        movedAt = nil; fullSince = nil
        helped += 1
        let what = isStarting ? "it doesn’t start" : "nothing comes in"
        Troubles.note("helped along (\(helped)): \(what), \(received >> 10) KB in", self)
        retryTask?.cancel()
        if copy != nil { if helped < 3 { restart(at: time) } else { fail(L("It doesn’t start.")) }; return }
        switch helped {
        case 1:
            // The conversion the server sits on isn't asked for again.
            if let name = active?.session { giveUp(name) }
            let session = closings
            movedAt = now.addingTimeInterval(3); cameIn = 0
            retryTask = Task {
                _ = await first(within: 5) { await LibraryStore.shared.reconnect(); return true }
                // It may have come back by itself meanwhile, or you've jumped somewhere else.
                guard !Task.isCancelled, session == closings, item != nil, problem == nil, isBuffering || isStarting else { return }
                restart(at: time)
            }
        // Nobody answers: converting wouldn't either, and would stay with the film long after the connection is back.
        case 2 where !isConverting && convertible && !mustConvert && Connection.shared.isOnline && serverAnswers:
            mustConvert = true; convertsForNow = true; fileRefused = true
            if let client, let plan = convertedPlan(client, rung: startingRung() ?? Rung(kbps: 8000, height: 1080), at: time) { use(plan, at: time) } else { restart(at: time) }
        case 2, 3:
            if playOnElsewhere() { return }
            if let name = active?.session { giveUp(name) }
            restart(at: time)
        default:
            quietTries = 3
            fail(isStarting ? L("It doesn’t start. The server may be busy: this goes on by itself as soon as it can.") : L("Nothing comes from the server. This goes on by itself as soon as it can."), waits: true)
        }
    }
    /// The film and the controls say the same, whatever got in between.
    private func keepInStep() {
        guard item != nil, problem == nil, !isStarting, !isBuffering, pendingTarget == nil, media != nil, engine.isAskedToPlay != isPlaying else { stepsApart = 0; return }
        stepsApart += 1
        guard stepsApart > 2 else { return }
        stepsApart = 0
        Troubles.note("out of step: \(isPlaying ? "playing" : "paused") here", self)
        if isPlaying { engine.play() } else { engine.pause() }
    }
    @ObservationIgnored private var stepsApart = 0

    private func episode(toPlayIn show: Item, _ client: any VideoClient) async -> Item? {
        let id = show.kind == .season ? show.ratingKey : show.ratingKey
        let all = (try? await (show.kind == .season ? Copies.shared.episodes(ofSeason: show) : Copies.shared.episodes(ofShow: id, on: show.server))) ?? []
        guard let pick = Rewatch.shared.place(in: all.map(LibraryStore.shared.fresh)) else { return nil }
        // Which one it is was only found out now: it may be here.
        copy = Downloads.shared.copy(for: pick)
        return try? await (copy ?? LibraryStore.shared.client(for: pick) ?? client).item(pick.ratingKey)
    }

    /// Credits said to run to the end may have a scene in them: the little pictures along the timeline show it.
    private func spotScene(_ item: Item, _ media: Media, _ previews: Previews) {
        guard let seconds = (media.duration ?? item.duration).map({ $0 / 1000 }), seconds > 120,
              let credits = markers.filter({ $0.kind == .credits }).max(by: { $0.start < $1.start }), credits.isHeard != true, credits.isSeen != true,
              credits.isFinal || credits.end > seconds - 3, !scenes.contains(where: { $0.upperBound > credits.start }) else { return }
        Task.detached(priority: .utility) {
            let found = SceneSpotter.scene(in: credits, previews: previews, duration: seconds)
            if AppInfo.isDriven { print("SCENE in the credits", found.map { "\($0)" } ?? "none") }
            guard let found else { return }
            await MainActor.run {
                guard self.item?.id == item.id else { return }
                SkipFinder.shared.spotted(item, seconds: seconds, scene: found)
                self.markers = SkipFinder.shared.complete(self.markers, of: item, seconds: seconds)
            }
        }
    }

    private func loadExtras(_ item: Item, _ media: Media, _ part: Part, _ client: any VideoClient) {
        Task {
            let starts = partStarts
            guard starts.count > 1 else {
                if let source = await client.previews(item, media: media, part: part), let found = await Previews.load(source, headers: client.headers), self.item?.id == item.id { previews = found; spotScene(item, media, found) }
                return
            }
            var all: [(Double, Previews)] = []
            for (start, part) in zip(starts, media.parts) {
                guard let source = await client.previews(item, media: media, part: part), let found = await Previews.load(source, headers: client.headers), self.item?.id == item.id else { continue }
                all.append((start, found))
                previews = Previews(joining: all)
            }
        }
        if shuffle != nil { placeNeighbours() }
        if item.kind == .movie, scenes.isEmpty, Seerr.shared.isLinked, let title = Seerr.shared.title(for: item) {
            Task { if await Seerr.shared.hasSceneInCredits(title), self.item?.id == item.id { hidesScene = true } }
        }
        guard item.kind == .episode, let show = item.grandparentRatingKey else { return }
        Task {
            let found = copy == nil ? try? await Copies.shared.episodes(ofShow: show, on: item.server) : try? await client.episodes(ofShow: show)
            guard let all = found, self.item?.id == item.id else { return }
            episodes = all
            shuffle?.add(all.map(LibraryStore.shared.fresh))
            if shuffle == nil { placeNeighbours() }
        }
    }

    /// Either side of what's playing. Specials aren't part of the story: after one comes the next special, after an episode never one.
    private func placeNeighbours() {
        guard let item else { return }
        if shuffle != nil {
            let session = closings
            Task {
                guard var drawn = shuffle else { return }
                await drawn.draw()
                guard session == closings, shuffle != nil, self.item != nil else { return }
                shuffle = drawn
                keepShuffle()
                nextEpisode = drawn.next; previousEpisode = drawn.previous
                if AppInfo.isDriven { print("SHUFFLE next", nextEpisode.map { "\($0.showName) \($0.episodeLabel ?? $0.title)" } ?? "none", "before", previousEpisode.map { $0.episodeLabel ?? $0.title } ?? "none", "left", drawn.count) }
            }
            return
        }
        let line = item.kind == .episode ? Order.line(of: item, in: episodes) : []
        let here = Order.place(of: item, in: line)
        nextEpisode = here.flatMap { $0 + 1 < line.count ? line[$0 + 1] : nil }
        previousEpisode = here.flatMap { $0 > 0 ? line[$0 - 1] : nil }
    }

    // MARK: Shuffle

    /// Starts one, with whatever comes up first.
    func shuffle(_ new: Shuffle) {
        Task {
            var new = new
            await new.draw()
            guard let first = new.next else { LibraryStore.shared.notice = L("There’s nothing left to shuffle."); return }
            shuffle = new; pausedShuffle = nil
            play(first, from: 0, goesOn: true)
        }
    }
    /// While something plays: what comes after it is drawn from these from now on. Nil: back to the usual order.
    func change(shuffle new: Shuffle?) {
        if new == nil { pausedShuffle = shuffle; if let item { KeptShuffles.shared.forget(item) } }
        shuffle = new
        isFollowing = false
        shuffleShown = false
        if let item { shuffle?.playing(item); keepShuffle() }
        nextEpisode = nil; previousEpisode = nil
        placeNeighbours()
    }

    /// The one after this in the show's own order, while it's shuffled.
    var nextInOrder: Item? {
        guard shuffle != nil, let item, item.kind == .episode else { return nil }
        let line = Order.line(of: item, in: episodes)
        return Order.place(of: item, in: line).flatMap { $0 + 1 < line.count ? line[$0 + 1] : nil }
    }
    /// On with that one, and in order from there.
    func playInOrder() {
        guard let next = nextInOrder else { return }
        change(shuffle: nil)
        autoStarts = 0
        play(next, from: 0, staysMini: true, goesOn: true)
    }

    /// Put away with every step, so nothing is lost however the app ends.
    private func keepShuffle() {
        // Only looking on at how far another device is: that one has the say.
        guard !isFollowing, let shuffle, let item, [.movie, .episode].contains(item.kind) else { return }
        KeptShuffles.shared.keep(shuffle, at: item, over: duration > 0 && progress > 0.92)
    }
    /// Resumed: the shuffle it was in goes on, and the bar says so for a moment.
    private func pickUpShuffle(with item: Item) {
        guard [.movie, .episode].contains(item.kind), let kept = KeptShuffles.shared.shuffle(for: item) else { return }
        startsAnew = KeptShuffles.shared.isNew(item)
        shuffle = kept
        pickedUp = true
        if AppInfo.isDriven { print("SHUFFLE picked up:", kept.title, "left", kept.count) }
    }
    /// The shuffle here is as another device left it, and nothing was played in it here since.
    @ObservationIgnored private var isFollowing = false
    /// Another device went on with it. While something plays here, it's this one that counts.
    func shuffleArrived(_ kept: Shuffle.Kept, over: Bool) async {
        guard isOpen, let item, !isPlaying, countdown == nil, [.movie, .episode].contains(item.kind) else { return }
        guard let mine = shuffle else {
            // Paused in a show that was put on shuffle over there.
            guard pausedShuffle == nil, KeptShuffles.shared.holds(item) else { return }
            pickUpShuffle(with: item)
            if shuffle != nil { isFollowing = true; placeNeighbours(); showShuffle() }
            return
        }
        guard mine.session == kept.session else { return }
        let new = Shuffle(kept)
        guard let there = over ? new.next : new.current else { return }
        isFollowing = true
        shuffle = new
        if there.id == item.id || there.server != item.server && Copies.shared.key(there) == Copies.shared.key(item) { placeNeighbours(); return }
        notice = L("You watched on elsewhere: here’s \(there.episodeLabel ?? there.title).")
        play(there, from: over ? 0 : nil, goesOn: true, waits: true)
    }
    func shuffleEnded(_ session: String) {
        guard shuffle?.session == session, !isPlaying else { return }
        shuffle = nil; shuffleShown = false
        placeNeighbours()
    }
    @ObservationIgnored private var pickedUp = false
    @ObservationIgnored private var startsAnew = false
    /// "Shuffle is on", at the button where it's turned off.
    private(set) var shuffleShown = false
    private func showShuffle() {
        guard pickedUp, shuffle != nil, !isMini else { return }
        pickedUp = false
        let session = closings
        PlayerChrome.shared.poke()
        withAnimation(.smooth(duration: 0.35)) { shuffleShown = true }
        Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard session == closings else { return }
            withAnimation(.smooth(duration: 0.35)) { shuffleShown = false }
        }
    }

    /// Watched to the end (or nearly): with a show you're watching again, that's what keeps your place in it.
    @ObservationIgnored private var noted: String?
    private func noteFinished(before next: Item? = nil) {
        if let (begun, at) = startedHere {
            if begun.id == item?.id, duration > 0, progress > 0.92 { JustStarted.shared.over(begun); startedHere = nil }
            // Only looked into: nothing to go on with.
            else if begun.id != next?.id, Date().timeIntervalSince(at) < 45 { JustStarted.shared.over(begun); startedHere = nil }
        }
        guard let item, item.kind == .episode, shuffle == nil || !(shuffle?.isIn(item) ?? false), item.id != next?.id, duration > 0, progress > 0.92, noted != session else { return }
        noted = session
        Rewatch.shared.finished(item, before: viewsAtStart > 0)
    }

    @ObservationIgnored private var skipSearch: Task<Void, Never>?
    @ObservationIgnored private var skipPace: Pace?
    /// Where the intro and the credits are, if the server didn't say; then the same for the next episode, whose intro may come right at the start.
    /// What's heard from here on belongs to this episode in this language.
    private func notesSound() { SkipFinder.shared.past.begin(item.flatMap { SkipFinder.page($0, audio?.language) }) }
    private func findSkips(_ item: Item, _ client: any VideoClient) {
        skipSearch?.cancel(); skipPace?.cancel()
        guard item.kind != .video else { return }
        // The one before is complete with this.
        notesSound()
        let pace = Pace()
        pace.wait(true)
        skipPace = pace
        let has = markers, language = audio?.language
        skipSearch = Task { [weak self] in
            @MainActor func all() async -> [Item] {
                for _ in 0..<60 { if let found = self?.episodes, !found.isEmpty || Task.isCancelled { return found }; try? await Task.sleep(for: .milliseconds(250)) }
                return self?.episodes ?? []
            }
            await SkipFinder.shared.find(item, has: has, client: client, episodes: all, pace: pace, language: language) { found in
                guard let self, self.item?.id == item.id else { return }
                self.markers = found
                if AppInfo.isDriven { print("SKIPS here", found.map { "\($0.kind.rawValue) \($0.start)-\($0.end) \($0.isFinal)" }, "at", self.time) }
            }
            _ = await all()
            try? await Task.sleep(for: .seconds(15))
            // Shuffled, it may be from another show, with a title sequence of its own to compare.
            guard !Task.isCancelled, let next = self?.nextEpisode, next.showID != nil, next.showID == item.showID, next.server == item.server, let full = try? await client.item(next.ratingKey), !Task.isCancelled else { return }
            let named = Marker.believable(full.markers, duration: full.seconds) + Marker.named(in: full.chapters, besides: full.markers, duration: full.seconds)
            await SkipFinder.shared.find(full, has: named, client: client, episodes: all, pace: pace, language: language, ahead: true) { found in
                if AppInfo.isDriven { print("SKIPS next", found.map { "\($0.kind.rawValue) \($0.start)-\($0.end) \($0.isFinal)" }) }
            }
        }
    }

    /// Reads the film a second time, for exact pictures. Not of a conversion: another place in it would have to be made first.
    private func frameReader() -> FrameReader? {
        guard let item, item.kind != .video, let media, let part, case .direct = mode, partStarts.isEmpty else { return nil }
        let hint = "file." + (part.container ?? media.container ?? "mkv")
        let source: ByteSource? = if let copy { copy.source } else if let file = active?.file, file.length > 0 { PeekFile(beside: file) } else { nil }
        return source.map { FrameReader(source: $0, hint: hint, aspect: videoAspect) }
    }
    /// The drag along the timeline is here, that slow.
    func looksFor(_ seconds: Double, band: Int) { if band > 0 { fine.look(at: seconds, band: band) { frameReader() } } }

    private func reset() {
        fine.close(); isOver = false; heldByMenu = false
        skipSearch?.cancel(); skipSearch = nil; skipPace?.cancel(); skipPace = nil
        for session in [active?.session, incoming?.session].compactMap({ $0 }) { stopConversion(session) }
        active = nil; incoming = nil; demuxer = nil
        byIndex = [:]; cueStore = [:]; fetchedSubtitles = []
        item = nil; media = nil; part = nil; problem = nil; previews = nil; copy = nil; copies = []
        chapters = []; markers = []; hidesScene = false; audioTracks = []; subtitleTracks = []; audio = nil; subtitle = nil; cues = []; burned = nil
        returnPoint = nil; returnShown = false; nextEpisode = nil; previousEpisode = nil; episodes = []; countdown = nil; upNextShown = false; countdownPaused = false; upNextDismissed = false; upNextPinned = false; marker = nil
        videoAspect = 16 / 9; mode = .direct; stats = Stats(); samples = []; sampledLate = 0; engine.resetFrameCounts(); time = 0; duration = 0; loaded = []; isBuffering = false; subtitleDelay = 0; speed = 1
        skippedIntro = []
        rest = nil
        pendingJump?.cancel(); pendingTarget = nil
        fileRefused = false; copyFailed = false; autoRetries = 0; quietTries = 0; retryTask?.cancel()
        session = UUID().uuidString.lowercased(); otherSession = UUID().uuidString.lowercased()
    }

    /// `waits`: only the connection is missing. It's tried again by itself then, until it works or the player is closed.
    private func fail(_ text: String, waits: Bool = false) {
        // It's on this device: then nobody needs to wait for the server.
        if waits, copy == nil, let item, Downloads.shared.isHere(item) {
            needsCopy = item.id
            play(item, from: time > 0 ? time : nil, staysMini: true, goesOn: true)
            return
        }
        // Another server has it too: on from there, at the same place.
        if waits, time > 0, playOnElsewhere() { return }
        // In the middle of a film most of these are over in a moment: the address changed, the server was busy with something else.
        // So it's looked for anew and gone on a few times before anything's said.
        if waits, time > 0, media != nil, part != nil, quietTries < 3, Platform.isInFront || !Platform.isTouch {
            quietTries += 1
            Troubles.note("quiet try \(quietTries): \(text)", self)
            isStarting = false
            withAnimation(.smooth(duration: 0.2)) { isBuffering = true }
            let session = closings, at = time, wait = [0.4, 1.5, 3][quietTries - 1]
            retryTask?.cancel()
            retryTask = Task {
                try? await Task.sleep(for: .seconds(wait))
                _ = await first(within: 6) { await LibraryStore.shared.reconnect(); return true }
                guard !Task.isCancelled, session == closings, item != nil, problem == nil else { return }
                restart(at: at)
            }
            return
        }
        Troubles.note("shown: \(text)", self)
        problem = text
        if AppInfo.isDriven { print("PROBLEM \(text) waits \(waits)") }
        isStarting = false
        isBuffering = false
        waitsForServer = waits
        troubleTask?.cancel()
        guard waits else { return }
        if troubleSince == nil { troubleSince = Date() }
        let session = closings
        rescues += 1
        let pause = min(4.0 * Double(rescues), 30)
        troubleTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled, session == closings, problem != nil else { return }
                // Asleep or offline, there's nothing to find.
                guard Platform.isInFront, Connection.shared.isOnline else { continue }
                await LibraryStore.shared.reconnect()
                guard !Task.isCancelled, session == closings, problem != nil else { return }
                if serverAnswers { goOn(); return }
            }
        }
    }
    private static var unreachable: String { LibraryStore.shared.outage.playerText ?? L("The server can’t be reached. This goes on by itself as soon as it can.") }
    /// The problem is only the connection: its words follow what's found out about whose fault it is.
    @ObservationIgnored private(set) var waitsForServer = false
    @ObservationIgnored private var troubleTask: Task<Void, Never>?
    @ObservationIgnored private var troubleSince: Date?
    @ObservationIgnored private var rescues = 0
    /// What was asked for, to ask again if its details never came.
    @ObservationIgnored private var asked: (item: Item, at: Double?, mediaID: String?, here: Bool, tracks: TrackMemory?)?
    /// Converted only because the file couldn't be sent, not because it can't be decoded: worth another try with the original.
    @ObservationIgnored private var convertsForNow = false
    @ObservationIgnored private var renewedAt = Date.distantPast
    /// Tries after a problem, before it's shown. Counted afresh once playing has gone well for a while.
    @ObservationIgnored private var autoRetries = 0
    @ObservationIgnored private var quietTries = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var lookedAt = Date.distantPast

    private var serverAnswers: Bool {
        guard client != nil else { return false }
        return item?.server.map { !LibraryStore.shared.unreachable.contains($0) } ?? true
    }

    /// The details of something to play. Nil if the server doesn't say within a few seconds.
    private func details(of item: Item) async -> Item? {
        guard let client = copy ?? LibraryStore.shared.client(for: item) else { return nil }
        return await first(within: 8) { try? await client.item(item.ratingKey) }
    }

    /// After a problem, pressed: finds the server anew, then goes on from here.
    func tryAgain() {
        guard item != nil, problem != nil else { return }
        troubleTask?.cancel()
        withAnimation(.smooth(duration: 0.25)) { problem = nil; isBuffering = true }
        isPlaying = true
        troubleSince = nil
        let session = closings
        Task {
            await LibraryStore.shared.reconnect()
            guard session == closings, problem == nil else { return }
            if serverAnswers { goOn() } else { fail(Self.unreachable, waits: true) }
        }
    }

    /// The server is there (again).
    private func goOn() {
        guard let item else { return }
        if AppInfo.isDriven { print("GOES ON", media == nil ? "from scratch" : "at \(Int(time))") }
        // Much later, it's ready where it was, but doesn't start talking by itself in an empty room.
        if let since = troubleSince, Date().timeIntervalSince(since) > 120 { isPlaying = false }
        waitsForServer = false
        helped = 0; movedAt = nil
        withAnimation(.smooth(duration: 0.25)) { problem = nil; isBuffering = true }
        if media == nil || part == nil {
            // It never got as far as knowing what to play.
            let waits = !isPlaying, trouble = (troubleSince, rescues), wanted = asked ?? (item, nil, nil, false, nil)
            play(wanted.item, from: wanted.at, mediaID: wanted.mediaID, here: wanted.here, tracks: wanted.tracks, staysMini: true, goesOn: true)
            (troubleSince, rescues) = trouble
            if waits { pause() }
            return
        }
        if convertsForNow, let media, let part { convertsForNow = false; fileRefused = false; copyFailed = false; mustConvert = convertible && !Self.canPlay(media, part); if !mustConvert { mode = .direct } }
        restart(at: time)
    }

    /// Hides the player. What you were watching is saved on the server.
    func close() {
        guard isOpen || item != nil else { return }
        loadTask?.cancel()
        if copy == nil, let server = item?.server, quality == .automatic, !mustConvert, time > 60 {
            if isConverting { if let bps = Throughput.shared.bitsPerSecond { Copies.note(server, carries: bps) } } else if stats.stalls == 0 { Copies.note(server, carries: nil) }
        }
        troubleTask?.cancel(); troubleSince = nil; rescues = 0; waitsForServer = false
        autoStarts = 0
        Ahead.shared.letGo()
        if copy == nil, problem == nil, case .direct = mode, let active, let file = active.file, let item, let media, let client, let (part, _, _) = pieces(active.part), let url = client.fileURL(item, media: media, part: part) {
            Kept.shared.keep(file, Kept.key(item, media, part, url))
        }
        stopReporting()
        engine.pause()
        // Long paused, the position was already told; telling it again could undo watching on elsewhere.
        let stale = overtaken || (pausedSince.map { Date().timeIntervalSince($0) > 20 } ?? false)
        keepShuffle()
        if let item, !stale { LibraryStore.shared.played(item, at: time, finished: progress > 0.92); noteFinished() }
        shuffle = nil; pausedShuffle = nil
        #if os(iOS)
        VideoOwner.uncover(slowly: false)
        #endif
        ticker?.invalidate(); ticker = nil
        countdownTask?.cancel(); countdown = nil
        isPlaying = false
        PictureInPicture.shared.stop()
        withAnimation(.smooth(duration: 0.35)) { isOpen = false; isMini = false; upNextShown = false }
        NowPlaying.shared.update()
        // The last picture stays while the player fades; it's emptied after, unless something new has started meanwhile.
        closings += 1
        let closing = closings
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard closing == closings, !isOpen else { return }
            engine.stop()
            SkipFinder.shared.past.begin(nil)
            reset()
        }
    }
    @ObservationIgnored private var closings = 0
    /// Noted as what you're watching, and since when.
    @ObservationIgnored private var startedHere: (item: Item, at: Date)?

    func serverReady() {}
    /// The server has another address now: what's playing goes on from there instead of asking at the old one.
    func serverMoved() {
        guard copy == nil, problem == nil, let item, let media, let part, let client, let active else { return }
        if let file = active.file { if let url = client.fileURL(item, media: media, part: part) { file.move(to: url, headers: client.headers) } }
        // A conversion can't move. While it still comes in it's left alone.
        else if isBuffering, !isStarting, Date().timeIntervalSince(jumpedAt) > 5 { restart(at: time) }
    }
    func connectionReturned() {
        NetworkFile.wakeAll()
        if problem != nil, waitsForServer, serverAnswers { troubleTask?.cancel(); goOn() }
    }
    @ObservationIgnored private var isPictureLost = false
    @ObservationIgnored private var broughtBackAt = Date.distantPast
    private func bringPictureBack() {
        guard isPictureLost, Platform.isInFront || !Platform.isTouch, active != nil, problem == nil else { return }
        // Once every few seconds at most, should it be lost again right away.
        let wait = 3 - Date().timeIntervalSince(broughtBackAt)
        guard wait <= 0 else { Task { try? await Task.sleep(for: .seconds(wait)); bringPictureBack() }; return }
        isPictureLost = false
        broughtBackAt = Date()
        if active?.file != nil, !isSwitching { engine.seek(to: engine.currentTime) } else { restart(at: time) }
    }

    /// The app is in front again: downloads that died while it was away begin anew at once, and a problem is looked at again.
    private func cameToFront() {
        NetworkFile.wakeAll()
        PictureInPicture.shared.cameToFront()
        bringPictureBack()
        guard problem != nil, waitsForServer else { return }
        Task { await LibraryStore.shared.reconnect(); connectionReturned() }
    }

    // MARK: Tracks

    private func prepareTracks(_ item: Item, _ part: Part) {
        audioTracks = part.streams.filter { $0.kind == .audio }
        subtitleTracks = part.streams.filter { $0.kind == .subtitle }
        let picked = TrackChoice.pick(part.streams, countries: item.countries, prefs: .current, memory: memory)
        audio = picked.audio ?? audioTracks.first { $0.isSelected }
        subtitle = picked.subtitle
        if let subtitle { fetchSubtitles(subtitle) }
    }

    // MARK: Several files

    private func partNumber(at time: Double) -> Int { partStarts.lastIndex { $0 <= time + 0.001 } ?? 0 }
    private func partStart(_ n: Int) -> Double { partStarts.indices.contains(n) ? partStarts[n] : 0 }

    /// The same track in another of the film's files: they're the same version, so usually the same place in the list.
    private func twin(of stream: Stream?, in other: Part) -> Stream? {
        guard let stream, let part else { return nil }
        let ours = part.streams.filter { $0.kind == stream.kind }, theirs = other.streams.filter { $0.kind == stream.kind }
        let language = Languages.canonical(stream.language)
        if ours.count == theirs.count, let n = ours.firstIndex(where: { $0.id == stream.id }), Languages.canonical(theirs[n].language) == language { return theirs[n] }
        return theirs.first { Languages.canonical($0.language) == language && $0.isForced == stream.isForced }
    }

    /// What to play of one of the film's files.
    private func pieces(_ n: Int) -> (part: Part, audio: Stream?, subtitle: Stream?)? {
        guard let media, let part else { return nil }
        guard n != partNow, media.parts.indices.contains(n) else { return (part, audio, subtitle) }
        let other = media.parts[n], sounds = other.streams.filter { $0.kind == .audio }
        return (other, twin(of: missedSound ?? audio, in: other) ?? sounds.first { $0.isSelected } ?? sounds.first, twin(of: subtitle ?? missedWords, in: other))
    }

    /// Another of the film's files plays now: its tracks take the place of the ones before.
    private func adopt(_ n: Int) {
        guard n != partNow, let (new, sound, words) = pieces(n) else { return }
        // Read ahead, the last lines of the file before are still to come.
        for old in subtitleTracks { if let next = twin(of: old, in: new), let lines = cueStore[old.id], !lines.isEmpty { cueStore[next.id] = Self.merged(lines, cueStore[next.id] ?? []) } }
        if let old = missedSound ?? audio { missedSound = twin(of: old, in: new) == nil ? old : nil }
        if let old = subtitle ?? missedWords { missedWords = words == nil ? old : nil }
        part = new; partNow = n
        audioTracks = new.streams.filter { $0.kind == .audio }
        subtitleTracks = new.streams.filter { $0.kind == .subtitle }
        audio = sound; subtitle = words
        byIndex = [:]
        if AppInfo.isDriven { print("PART \(n + 1) of \(partStarts.count) at \(time)") }
        if let words { fetchSubtitles(words) }
    }

    private static func merged(_ some: [Cue], _ more: [Cue]) -> [Cue] {
        (some + more).sorted { $0.start < $1.start }.reduce(into: []) { all, cue in
            // The same line may have been read twice.
            if all.suffix(cue.styled == nil ? 6 : 200).contains(where: { $0.isSame(as: cue) }) { return }
            all.append(cue)
        }
    }

    /// Well before one file ends, the next is joined on.
    private func joinNextPart() {
        guard !partStarts.isEmpty, let active, incoming == nil, problem == nil, !isStarting, !isBuffering, let client, partStarts.indices.contains(active.part + 1),
              time > partStarts[active.part + 1] - 40, Date().timeIntervalSince(joinedAt) > 5,
              // After a jump or a new start, not before that has arrived: the engine would join it to what it leaves.
              Date().timeIntervalSince(max(jumpedAt, loadedAt)) > 1.2 else { return }
        joinedAt = Date()
        let start = partStarts[active.part + 1]
        let plan: Plan? = if case .converted(let rung) = mode { convertedPlan(client, rung: rung, at: start, replacing: false) } else { directPlan(client, at: start) }
        guard let plan else { return }
        incoming = plan
        engine.splice(plan.input, at: start)
    }

    /// A jump back, before the next file has begun: it's joined on again later.
    private func leaveNextPart() {
        guard let next = incoming, let active, next.part != active.part else { return }
        engine.cancelSplice()
        if let name = next.session, name != active.session { stopConversion(name) }
        incoming = nil
    }

    /// The Mac decodes the picture itself, so nearly everything plays as it is.
    static func canPlay(_ media: Media, _ part: Part) -> Bool {
        let video = part.streams.first { $0.kind == .video }
        let codec = (video?.codec ?? media.videoCodec ?? "h264").lowercased()
        // Sound none of whose tracks can be decoded here played as a silent film, without a word: the server makes it into some that can.
        let sounds = part.streams.filter { $0.kind == .audio }.map { ($0.codec ?? "").lowercased() }
        if !sounds.isEmpty, sounds.allSatisfy({ sound in Self.silentCodecs.contains { sound.hasPrefix($0) } }) { return false }
        // AV1 without hardware for it is work for the processor: a phone manages it up to full HD and a bit, 4K would drain it.
        if codec == "av1", Platform.isTouch, !VideoFormat.hasAV1, (video?.height ?? media.height ?? 0) > 1440 { return false }
        return VideoFormat.canDecode(codec: codec == "h265" ? "hevc" : codec, doviProfile: video?.dovi == 5 ? 5 : nil)
    }
    /// Sound this build has no decoder for: old camera files, phone recordings, lossless odds and ends.
    private static let silentCodecs = ["adpcm", "amr", "speex", "nellymoser", "wmalossless", "wmavoice", "ape", "wavpack", "dsd", "qdm", "atrac", "gsm", "g72", "truespeech", "ilbc"]

    /// After the demuxer opened the file: tie the server's streams to its numbering, or make up names from the file.
    private func learn(_ demuxer: Demuxer, _ choice: Engine.Choice) {
        self.demuxer = demuxer
        let kinds: [(MediaStream.Kind, Stream.Kind)] = [(.video, .video), (.audio, .audio), (.subtitle, .subtitle)]
        var map: [Int: Stream] = [:]
        let known = part?.streams ?? []
        for (theirs, ours) in kinds {
            let found = demuxer.streams.filter { $0.kind == theirs }
            let listed = known.filter { $0.kind == ours && $0.index != nil }
            for (n, stream) in found.enumerated() {
                if let match = listed.first(where: { $0.index == stream.index }) ?? (listed.count == found.count ? listed[n] : nil) { map[stream.index] = match }
            }
        }
        byIndex = map
        describe(demuxer, choice)
        guard case .direct = active?.mode else { return }
        if known.filter({ $0.kind == .audio }).isEmpty {
            // The server didn't say: the file's own description.
            audioTracks = demuxer.streams.filter { $0.kind == .audio }.map { Self.stream(from: $0) }
            for s in demuxer.streams where s.kind == .audio { byIndex[s.index] = audioTracks.first { $0.index == s.index } }
            if audio == nil { audio = choice.audio.flatMap { byIndex[$0] } }
        }
        if known.filter({ $0.kind == .subtitle }).isEmpty {
            subtitleTracks = demuxer.streams.filter { $0.kind == .subtitle }.map { Self.stream(from: $0) }
            for s in demuxer.streams where s.kind == .subtitle { byIndex[s.index] = subtitleTracks.first { $0.index == s.index } }
            if subtitle == nil {
                subtitle = TrackChoice.pickSubtitle(subtitleTracks, audio: audio, prefs: .current, memory: memory)
            }
        }
    }

    /// What's playing, for the details panel.
    private func describe(_ demuxer: Demuxer, _ choice: Engine.Choice) {
        if let video = demuxer.streams.first(where: { $0.index == choice.video }) {
            // As it's meant to be seen: discs and television store it squeezed, phones on its side.
            if let shape = video.shape { take(shape: shape, turned: video.rotation) }
            stats.video = "\(Media.codecName(video.codec)) \(video.width)×\(video.height)" + (video.hdr.map { " \($0)" } ?? "") + (video.fps > 0 ? String(format: " %.3g fps", video.fps) : "")
        }
        if let a = demuxer.streams.first(where: { $0.index == choice.audio }) {
            stats.audio = "\(Media.codecName(a.codec)) \(Stream.channelName(a.channels)) → \(engine.channels == 2 ? "Stereo" : Stream.channelName(engine.channels))"
        }
    }

    private static func stream(from s: MediaStream) -> Stream {
        Stream(id: "file\(s.index)", kind: s.kind == .audio ? .audio : s.kind == .subtitle ? .subtitle : .video, index: s.index, codec: s.codec, language: s.language,
               title: s.title.isEmpty ? nil : s.title, isDefault: s.isDefault, isForced: s.isForced, isHearingImpaired: s.isHearingImpaired, channels: s.channels > 0 ? s.channels : nil)
    }

    private func demuxerIndex(_ stream: Stream?) -> Int? {
        guard let stream else { return nil }
        return byIndex.first { $0.value.id == stream.id }?.key ?? stream.index
    }

    /// What the engine reads from a file it plays as it is. Runs on the engine's thread.
    nonisolated private static func choose(_ d: Demuxer, audio wanted: Int?) -> Engine.Choice {
        let video = d.streams.first { $0.kind == .video && !$0.codec.isEmpty }?.index
        var audioIndex = wanted.flatMap { i in d.streams.contains { $0.index == i && $0.kind == .audio } ? i : nil }
        if audioIndex == nil {
            // Without the server's word: the file's default, else the first.
            audioIndex = (d.streams.first { $0.kind == .audio && $0.isDefault } ?? d.streams.first { $0.kind == .audio })?.index
        }
        // Every subtitle comes along: switching between them is then instant.
        let subs = d.streams.filter { $0.kind == .subtitle }.map(\.index)
        return Engine.Choice(video: video, audio: audioIndex, subtitles: subs)
    }

    func select(audio new: Stream) {
        guard new != audio else { return }
        audio = new; missedSound = nil
        notesSound()
        remember()
        if let part { Task { await client?.select(part: part, audio: new, subtitle: subtitle) } }
        switch active?.mode {
        case .direct? where isSwitching: restart(at: time); if isPlaying { engine.play() }
        case .direct?: if let d = demuxer { engine.reselect(Self.choose(d, audio: demuxerIndex(new))) }
        case .converted?: restart(at: time)
        case nil: break
        }
    }

    func select(subtitle new: Stream?) {
        guard new != subtitle else { return }
        missedWords = nil
        withAnimation(.smooth(duration: 0.2)) { subtitle = new }
        remember()
        if let new { fetchSubtitles(new) }
        if let part { Task { await client?.select(part: part, audio: audio, subtitle: new) } }
        // A converted picture has the old ones drawn in, unless they come as text beside it.
        if isConverting, burned != nil || needsBurn(new) { restart(at: time) }
        updateCues()
    }

    // MARK: Finding subtitles

    enum FetchError: LocalizedError {
        case notArrived
        var errorDescription: String? { L("The server fetched it, but it hasn’t shown up yet. Try again in a moment.") }
    }

    /// Subtitles the server's providers have for what's playing, best first.
    func findSubtitles(language: String) async throws -> [SubtitleOffer] {
        guard let item, let client else { return [] }
        return try await client.findSubtitles(item, language: language)
    }

    /// Has the server fetch one, then switches to it as soon as it's there beside the file.
    func fetch(_ offer: SubtitleOffer) async throws {
        guard let item, let client, let media, let part else { return }
        let before = Set(subtitleTracks.map(\.id))
        try await client.fetchSubtitle(item, offer)
        // The server needs a moment to download it and put it beside the file.
        for attempt in 0..<10 {
            try await Task.sleep(for: .seconds(attempt == 0 ? 0.5 : 1))
            guard self.item?.ratingKey == item.ratingKey else { return }
            guard let fresh = try? await client.item(item.ratingKey),
                  let newMedia = fresh.media.first(where: { $0.id == media.id }) ?? fresh.media.first,
                  let newPart = newMedia.parts.first(where: { $0.id == part.id }) ?? newMedia.parts.first else { continue }
            let subtitles = newPart.streams.filter { $0.kind == .subtitle }
            guard let new = subtitles.first(where: { !before.contains($0.id) }) else { continue }
            self.media = newMedia; self.part = newPart
            withAnimation(.smooth(duration: 0.25)) { subtitleTracks = subtitles }
            select(subtitle: new)
            return
        }
        throw FetchError.notArrived
    }

    /// Kept for the show's next episodes.
    private func remember() {
        guard let item, let show = item.showID else { return }
        TrackMemory.keep(tracksNow, for: Copies.shared.showKey(item))
        _ = show
    }
    private var tracksNow: TrackMemory { TrackMemory(audio: Languages.canonical(audio?.language), subtitle: Languages.canonical(subtitle?.language), forced: subtitle?.isForced ?? false, sdh: subtitle?.isHearingImpaired ?? false) }

    // MARK: Other servers' copies

    /// The same film or episode on your other servers, with their versions and tracks.
    private(set) var copies: [Item] = []

    /// A track only another copy has: switching to it goes on there, from the same moment.
    struct Elsewhere: Identifiable {
        var copy: Item, stream: Stream, place: String
        var id: String { copy.id + "|" + stream.id }
    }
    /// One for each language that this file doesn't have.
    func elsewhere(_ kind: Stream.Kind) -> [Elsewhere] {
        guard copy == nil, !copies.isEmpty else { return [] }
        var have = Set((kind == .audio ? audioTracks : subtitleTracks).compactMap { Languages.canonical($0.language) }), found: [Elsewhere] = []
        for other in copies {
            let place = LibraryStore.shared.server(other.server)?.name ?? ""
            for stream in other.media.first?.part?.streams ?? [] where stream.kind == kind && !stream.isForced {
                if let code = Languages.canonical(stream.language), have.insert(code).inserted { found.append(Elsewhere(copy: other, stream: stream, place: place)) }
            }
        }
        return found
    }
    func select(_ other: Elsewhere) {
        var tracks = tracksNow
        if other.stream.kind == .audio {
            tracks.audio = Languages.canonical(other.stream.language)
        } else { tracks.subtitle = Languages.canonical(other.stream.language); tracks.forced = false; tracks.sdh = other.stream.isHearingImpaired }
        if item?.showID != nil, let item { TrackMemory.keep(tracks, for: Copies.shared.showKey(item)) }
        play(other.copy, from: time, here: true, tracks: tracks, staysMini: true, goesOn: true)
    }
    /// The next server that has it, as long as this one is gone: at the same place, in the same languages.
    private func playOnElsewhere() -> Bool {
        let store = LibraryStore.shared
        let tried = triedServers.union([item?.server ?? ""])
        guard copy == nil, let item, let other = Copies.shared.best(of: copies.filter { !tried.contains($0.server ?? "") && !store.unreachable.contains($0.server ?? "") && $0.server != item.server && abs($0.seconds - duration) < max(90, duration * 0.04) }, memory: tracksNow) else { return false }
        store.notice = L("“\(store.server(item.server)?.name ?? L("The server"))” can’t be reached. Playing on from “\(store.server(other.server)?.name ?? L("another one"))”.")
        play(other, from: time, here: true, tracks: tracksNow, staysMini: true, goesOn: true)
        triedServers = tried
        return true
    }
    /// Waiting for longer than a hiccup: is this server gone, and another one there? Then it goes on from that one.
    private func goElsewhere() {
        guard let item, let client else { return }
        let session = closings
        Task {
            guard await first(within: 4, { try? await HTTPNow.item(client, item.ratingKey) }) == nil, session == closings, isBuffering || isStarting, self.item?.id == item.id else { return }
            for other in copies where other.server != item.server {
                guard let theirs = LibraryStore.shared.client(for: other), await first(within: 4, { try? await HTTPNow.item(theirs, other.ratingKey) }) != nil else { continue }
                guard session == closings, isBuffering || isStarting, self.item?.id == item.id else { return }
                if playOnElsewhere() { return }
            }
        }
    }
    /// Plays on from another server's copy.
    func change(to other: Item) { play(other, from: time, here: true, tracks: tracksNow, goesOn: true) }

    /// Text subtitles in a file of their own (or ones the server hands out as text): loaded whole.
    private func fetchSubtitles(_ stream: Stream) {
        if !stream.isText, stream.isExternal { fetchPictures(stream); return }
        guard stream.isText, !fetchedSubtitles.contains(stream.id), let item, let media, let client else { return }
        // Inside a file that plays as it is, they arrive with the picture.
        guard stream.isExternal || isConverting || (stream.index == nil) else { return }
        guard let url = client.subtitleURL(item, media: media, stream: stream) else { return }
        fetchedSubtitles.insert(stream.id)
        let headers = client.headers
        // In a file of its own, a styled one still uses the fonts the film brings along.
        let film = demuxer, height = part?.streams.first { $0.kind == .video }?.height
        Task {
            guard let data = try? await HTTP.data("GET", url, headers: headers, timeout: 30) else { fetchedSubtitles.remove(stream.id); return }
            let hint = "subs." + (url.pathExtension.isEmpty ? (stream.codec ?? "srt") : url.pathExtension)
            let language = Languages.canonical(stream.language)
            let found = await Task.detached { SubtitleFile.cues(data, hint: hint, language: language, fonts: film?.fonts, videoHeight: height) }.value
            guard self.item?.id == item.id, !found.isEmpty else { fetchedSubtitles.remove(stream.id); return }
            store(found, for: stream, of: media)
        }
    }

    private func store(_ found: [Cue], for stream: Stream, of media: Media) {
        // Beside one of several files, they count from where that one begins.
        let start = partStart(media.parts.firstIndex { $0.streams.contains { $0.id == stream.id } } ?? 0)
        if start > 0 {
            let moved = found.map { var cue = $0; cue.start += start; cue.end += start; return cue }
            cueStore[stream.id] = Self.merged(cueStore[stream.id] ?? [], moved)
        } else { cueStore[stream.id] = found }
        updateCues()
    }

    /// Subtitles that are pictures, in files of their own: from a Blu-ray (.sup) or a DVD (.idx and .sub).
    private func fetchPictures(_ stream: Stream) {
        guard !fetchedSubtitles.contains(stream.id), let item, let media, let client else { return }
        fetchedSubtitles.insert(stream.id)
        let headers = client.headers, places = client.pictureSubtitles(item, media: media, stream: stream), language = Languages.canonical(stream.language)
        Task {
            func fetch(_ urls: [URL], _ fits: (Data) -> Bool) async -> Data? {
                for url in urls { if let data = try? await HTTP.data("GET", url, headers: headers, timeout: 90), fits(data) { return data } }
                return nil
            }
            let pictures = await fetch(places.pictures) { $0.starts(with: Array("PG".utf8)) || $0.starts(with: [0, 0, 1, 0xBA]) }
            var index: Data?
            if pictures?.starts(with: [0, 0, 1, 0xBA]) == true { index = await fetch(places.index) { $0.count < 8 << 20 && $0.range(of: Data("timestamp:".utf8)) != nil } }
            let found = await Task.detached { () -> [Cue] in
                guard let pictures else { return [] }
                if let index { return SubtitleFile.cues(index: index, pictures: pictures, language: language) }
                return pictures.starts(with: Array("PG".utf8)) ? SubtitleFile.cues(pictures, hint: "subs.sup") : []
            }.value
            guard self.item?.id == item.id else { return }
            guard !found.isEmpty else {
                fetchedSubtitles.remove(stream.id)
                // Not all servers hand these out. They all can draw them into the picture.
                if subtitle?.id == stream.id, burned == nil { notice = L("The server doesn’t hand out this subtitle file. In a lower quality, it can draw it into the picture.") }
                return
            }
            store(found, for: stream, of: media)
        }
    }

    /// Pictures can't come as text; a converted film needs them drawn in.
    private func needsBurn(_ stream: Stream?) -> Bool {
        guard let stream else { return false }
        if !stream.isText { return true }
        guard client?.kind == .plex else { return false }
        // Plex hands out text subtitles only when they're files of their own.
        return !stream.isExternal && cueStore[stream.id] == nil
    }

    private func updateCues() {
        guard let subtitle, burned == nil, let list = cueStore[subtitle.id], !list.isEmpty else { if !cues.isEmpty { cues = [] }; return }
        let now = time - subtitleDelay
        // Sorted by start: look back from the first one that hasn't begun.
        var lo = 0, hi = list.count
        while lo < hi { let mid = (lo + hi) / 2; if list[mid].start <= now { lo = mid + 1 } else { hi = mid } }
        var showing: [Cue] = []
        var i = lo - 1
        // Signs come in dozens at once.
        while i >= 0, lo - i < (list[i].styled == nil ? 40 : 400) {
            let cue = list[i]
            if cue.end > now { showing.append(cue) }
            i -= 1
        }
        showing.sort { $0.start < $1.start }
        if showing.map(\.id) != cues.map(\.id) { cues = showing }
        StyledLayer.prepare(list[lo..<min(lo + 24, list.count)].filter { $0.start < now + 1.5 }.compactMap(\.styled), showing: showing.compactMap(\.styled))
    }

    private func add(_ new: [Cue], for stream: Stream) {
        var list = cueStore[stream.id] ?? []
        for cue in new {
            if cue.text == nil, cue.image == nil, cue.styled == nil {
                // A "clear" for pictures that last until the next one.
                if let last = list.lastIndex(where: { $0.start < cue.start && ($0.end.isInfinite || $0.end > cue.start) }) { list[last].end = cue.start }
                continue
            }
            if list.contains(where: { $0.isSame(as: cue) }) { continue }
            if let last = list.lastIndex(where: { $0.image != nil && $0.end.isInfinite && $0.start < cue.start }), cue.image != nil { list[last].end = cue.start }
            list.append(cue)
        }
        list.sort { $0.start < $1.start }
        cueStore[stream.id] = list
    }

    // MARK: Sources

    private func directPlan(_ client: any VideoClient, at time: Double) -> Plan? {
        let n = partNumber(at: time)
        guard let item, let media, let (part, audio, _) = pieces(n), let url = client.fileURL(item, media: media, part: part) else { return nil }
        if let copy = client as? LocalCopy {
            guard let source = copy.source else { return nil }
            let wanted = demuxerIndex(audio)
            var input = Engine.Input(id: UUID(), source: source, hint: "file." + (part.container ?? media.container ?? "mkv"), startsAt: nil) { d in Self.choose(d, audio: wanted) }
            input.soft = decodesHere
            return Plan(input: input, mode: .direct)
        }
        let file = Kept.shared.file(Kept.key(item, media, part, url), url: url, headers: client.headers) ?? Ahead.shared.file(for: url) ?? NetworkFile(url: url, headers: client.headers)
        let wanted = n == partNow ? demuxerIndex(audio) : audio?.index
        var input = Engine.Input(id: UUID(), source: file, hint: "file." + (part.container ?? media.container ?? url.pathExtension), startsAt: nil) { d in Self.choose(d, audio: wanted) }
        input.from = partStart(n)
        input.soft = decodesHere
        input.seconds = part.duration.map { $0 / 1000 } ?? (partStarts.isEmpty ? duration : 0)
        return Plan(input: input, mode: .direct, file: file, part: n)
    }

    /// `replacing`: it takes the place of what plays now, which is stopped first. Not when the two are joined, one after the other.
    private func convertedPlan(_ client: any VideoClient, rung: Rung, at offset: Double, replacing: Bool = true) -> Plan? {
        let n = partNumber(at: offset)
        guard let item, let media, let (part, audio, subtitle) = pieces(n) else { return nil }
        // The server holds a place for every conversion until long after it's stopped (minutes), and has only a few. So one
        // film keeps to one: a jump asks again under the same name, and the server moves that conversion instead of starting
        // another. Only two joined one after the other need two names, taking turns.
        // One the server got stuck on is given up for a new one.
        if abandoned.contains(self.session) { self.session = UUID().uuidString.lowercased() }
        var session: String
        if replacing { session = [active?.session, incoming?.session].compactMap { $0 }.first { !abandoned.contains($0) } ?? self.session }
        else { session = active?.session == self.session ? otherSession : self.session }
        // A server that keeps its pieces by name would hand out those of the last quality, or the last language: a new name each time.
        let whole = client.listsWholeFilm, begins = partStart(n)
        if whole { session = UUID().uuidString.lowercased() }
        let burn = needsBurn(subtitle) ? subtitle : nil
        var request = ConversionRequest(item: item, media: media, part: part, session: session, offset: max(0, offset - partStart(n)), bitrate: rung.kbps, width: rung.width, height: rung.height, audio: audio, burn: burn)
        request.copyVideo = rung.copies
        guard let url = client.conversion(request) else { return nil }
        let stream = HLSStream(url: url, headers: client.conversionHeaders(session: session), from: whole ? request.offset : 0)
        var input = Self.conversionInput(stream.start(), at: offset)
        if whole { input.begins = { stream.begins.map { begins + $0 } } }
        return Plan(input: input, mode: .converted(rung), session: session, stream: stream, origin: whole ? begins : offset, part: n)
    }

    private static func conversionInput(_ reader: HLSStream.Reader, at startsAt: Double) -> Engine.Input {
        Engine.Input(id: UUID(), source: reader, hint: "conversion.ts", startsAt: startsAt) { d in
            let video = d.streams.first { $0.kind == .video }?.index
            let audio = d.streams.first { $0.kind == .audio }?.index
            return Engine.Choice(video: video, audio: audio, subtitles: [])
        }
    }

    /// A jump within what the conversion has already brought: played from memory, without the server starting over.
    private func jumpWithinConversion(to target: Double) -> Bool {
        guard var plan = active, incoming == nil, partNumber(at: target) == plan.part, let stream = plan.stream, let origin = plan.origin, target >= origin,
              let (reader, begins) = stream.reader(at: target - origin) else { return false }
        plan.input = Self.conversionInput(reader, at: origin + begins)
        active = plan
        if AppInfo.isDriven { print(String(format: "JUMP from memory to %.1f (piece at %.1f)", target, origin + begins)) }
        engine.load(plan.input, at: target)
        return true
    }

    private func giveUp(_ name: String) {
        abandoned.insert(name)
        stopConversion(name)
        if otherSession == name { otherSession = UUID().uuidString.lowercased() }
    }

    /// Tells the server a conversion is no longer wanted.
    private func stopConversion(_ session: String) {
        guard let client else { return }
        Task { await client.stopConversion(session) }
    }

    /// The first source for a film, chosen from what the connection did lately.
    private func begin(at start: Double) {
        guard let client else { return }
        let plan: Plan?
        if let rung = startingRung() { plan = convertedPlan(client, rung: rung, at: start) } else { plan = directPlan(client, at: start) }
        guard let plan else { fail(L("This can’t be played.")); return }
        use(plan, at: start)
    }

    private func use(_ plan: Plan, at start: Double) {
        // What's no longer wanted is put away, unless the new one goes on under its name.
        for old in Set([active?.session, incoming?.session].compactMap { $0 }) where old != plan.session { stopConversion(old) }
        // Under the same name the server moves the conversion: still asked for pieces of the old one, it would move back.
        if let old = active, old.stream !== plan.stream { old.stream?.fetchNoMore() }
        // Loading anew ends a joining on that was under way: waiting for it would hold up choosing the quality for good.
        if incoming != nil { incoming = nil; active?.file?.windUp(); active?.stream?.windUp() }
        adopt(plan.part)
        loadedAt = Date()
        active = plan
        mode = plan.mode
        burned = isConverting ? (needsBurn(subtitle) ? subtitle : nil) : nil
        if isConverting, let subtitle { fetchSubtitles(subtitle) }
        lastSwitch = Date()
        goodSince = nil
        engine.voices.begin(item: item?.id)
        notesSound()
        engine.leveler.begin(item: item.map { ($0.server ?? "") + "/" + $0.ratingKey }, show: item?.showID.map { (item?.server ?? "") + "/" + $0 })
        // Behind the curtain the last film's picture goes. In the corner and in Picture in Picture there's no curtain: it stays until the next one is there.
        engine.load(plan.input, at: start, clears: isAnother && clears && !isMini && !PictureInPicture.shared.isActive)
        isAnother = false
        if isPlaying { engine.play() }
        describeSource()
    }

    /// Another quality of the same file is on its way and doesn't play yet. It was asked for where it should have gone on: after a jump
    /// that's the wrong place, and with another audio track the wrong sound.
    private var isSwitching: Bool { if let incoming, let active { incoming.part == active.part } else { false } }

    /// From the start again at a time, with the current choice of tracks and quality.
    private func restart(at time: Double) {
        guard let client else { fail(Self.unreachable, waits: true); return }
        // Starting over anyway: the connection as it is now decides, not as it was. A quality on its way is begun here right away.
        var target = isSwitching ? incoming?.mode ?? mode : mode
        if case .converted = target, quality == .automatic || mustConvert, Throughput.shared.fresh(within: 30) != nil {
            target = startingRung().map { .converted($0) } ?? .direct
        }
        let plan: Plan?
        switch target {
        case .direct: plan = directPlan(client, at: time)
        case .converted(let rung): plan = convertedPlan(client, rung: rung, at: time)
        }
        if let plan { use(plan, at: time) }
        else if problem == nil { fail(Self.unreachable, waits: true) }
    }

    private var fileKbps: Double {
        if let bitrate = media?.bitrate, bitrate > 0 { return Double(bitrate) }
        if let size = part?.size, duration > 0 { return Double(size) * 8 / 1000 / duration }
        return 8000
    }

    /// Nil: the original.
    private func startingRung() -> Rung? {
        if let copy = fittingCopy(quality) { return copy }
        let steps = Rung.steps(for: media, converting: mustConvert)
        if mustConvert { return pick(steps, under: quality.cap.map(Double.init) ?? Throughput.shared.bitsPerSecond.map { $0 / 1000 * 0.75 } ?? 8000) ?? steps.last ?? Rung(kbps: 4000, height: 720) }
        if quality == .original { return nil }
        if let cap = quality.cap, fileKbps > Double(cap) * 1.1 { return pick(steps, under: Double(cap)) }
        guard quality == .automatic else { return nil }
        // Close by, or no measurement yet: the original, and see.
        if let address = client?.baseURL, LibraryStore.shared.server(item?.server)?.isLocal(address) == true || address.contains("127.0.0.1") {
            if Throughput.shared.bitsPerSecond.map({ $0 / 1000 >= fileKbps * 0.9 }) ?? true { return nil }
        }
        guard let bps = Throughput.shared.bitsPerSecond else { return nil }
        let kbps = bps / 1000
        if kbps >= fileKbps * 1.25 { return nil }
        return pick(steps, under: kbps * 0.8)
    }

    /// The original repackaged by the server, when the file itself isn't handed out and the connection and the chosen quality allow it.
    private func fittingCopy(_ quality: QualityMode) -> Rung? {
        guard fileRefused, !copyFailed else { return nil }
        if let cap = quality.cap, fileKbps > Double(cap) * 1.1 { return nil }
        if quality == .automatic, let bps = Throughput.shared.bitsPerSecond, bps / 1000 < fileKbps * 1.1 {
            let local = client.map { address in LibraryStore.shared.server(item?.server)?.isLocal(address.baseURL) == true } ?? false
            if !local { return nil }
        }
        let height = max(media?.height ?? 0, (media?.width ?? 0) * 9 / 16)
        return Rung(kbps: Int(fileKbps), height: height > 0 ? height : 1080, copies: true)
    }

    private func pick(_ steps: [Rung], under kbps: Double) -> Rung? {
        steps.first { Double($0.totalKbps) <= kbps } ?? steps.last
    }

    private func describeSource() {
        if let copy {
            stats.source = [L("On this device"), copy.download.converts ? copy.download.quality.title : nil, Rung.rate(Int(fileKbps))].compactMap { $0 }.joined(separator: " · ")
            return
        }
        switch mode {
        case .direct: stats.source = L("Original · \(Rung.rate(Int(fileKbps)))")
        case .converted(let rung) where rung.copies: stats.source = L("Original, repackaged by the server · \(Rung.rate(rung.kbps))")
        case .converted(let rung): stats.source = [L("Converted"), rung.label, burned != nil ? L("subtitles drawn in") : nil].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// Chosen in the player.
    func setQuality(_ new: QualityMode) {
        quality = new
        lastSwitch = .distantPast
        let target: Mode
        if let copy = fittingCopy(new) {
            target = .converted(copy)
        } else if mustConvert {
            let steps = Rung.steps(for: media, converting: mustConvert)
            target = .converted(pick(steps, under: Double(new.cap ?? 40000)) ?? steps.last ?? Rung(kbps: 4000, height: 720))
        } else if let cap = new.cap, fileKbps > Double(cap) * 1.1 {
            target = .converted(pick(Rung.steps(for: media, converting: mustConvert), under: Double(cap)) ?? Rung(kbps: cap, height: 720))
        } else if new == .original || fileKbps <= Double(new.cap ?? .max) * 1.1 {
            target = .direct
        } else { target = mode }
        if target != (incoming?.mode ?? mode) { switchTo(target, urgent: false) }
    }

    // MARK: Automatic quality

    /// Twice a second: is the connection keeping up? Switches down before the picture would stop, and back up when there's room.
    private func adapt() {
        active?.stream?.look(); incoming?.stream?.look()
        if isStarting { settledAt = Date(); adaptWhileStarting(); return }
        guard let active, problem == nil, let client else { return }
        let bps = Throughput.shared.bitsPerSecond
        stats.throughput = bps
        let counts = engine.frameCounts
        stats.frames = counts.given; stats.dropped = counts.late
        let memory = engine.readyAhead
        stats.memorySeconds = memory
        let coming = intake(active)
        if incoming != nil { stats.aheadSeconds = memory + (active.stream?.secondsAhead ?? 0); mindTheSwitch(); return }
        let since = Date().timeIntervalSince(max(lastSwitch, settledAt))
        switch active.mode {
        case .direct:
            guard let file = active.file else { return }
            let byteRate = fileKbps * 1000 / 8
            let ahead = memory + Double(file.bufferedAhead) / byteRate
            stats.aheadSeconds = ahead
            if file.isComplete { return }
            guard quality == .automatic, !mustConvert else { return }
            let kbps = (bps ?? 0) / 1000
            // Enough to last to the end at this speed?
            let lasts = kbps > 0 ? ahead / max(0.001, 1 - kbps / fileKbps) : ahead
            let keepsUp = kbps >= fileKbps * 1.08 || lasts >= remaining + 10
            if keepsUp { goodSince = goodSince ?? Date(); return }
            goodSince = nil
            // Plenty in hand still: let the measurement settle.
            let danger = ahead < 25 || (isBuffering && Date().timeIntervalSince(startedAt) > 4)
            guard danger, since > 6 || isBuffering else { return }
            guard bps != nil || isBuffering else { return }
            // Nothing measured for a while says nothing good about the line now.
            let now = Throughput.shared.fresh(within: 8) == nil ? min(kbps, 2500) : kbps
            let rung = pick(Rung.steps(for: media, converting: mustConvert), under: max(now * 0.8, 300)) ?? Rung(kbps: 1500, height: 576)
            switchTo(.converted(rung), urgent: ahead < 12 || isBuffering)
        case .converted(let rung):
            let ahead = memory + (active.stream?.secondsAhead ?? 0)
            stats.aheadSeconds = ahead
            guard quality != .original || mustConvert else { return }
            let kbps = (bps ?? 0) / 1000, needs = Double(rung.totalKbps)
            let cap = Double(quality.cap ?? .max)
            let steps = Rung.steps(for: media, converting: mustConvert).filter { Double($0.kbps) <= cap }
            // More film comes in than is played: a small buffer grows by itself, whatever led to it.
            let grows = coming.map { $0 > 1.1 * Double(max(1, speed)) } ?? false
            // The line has room, so it's the server that takes its time: that has to show clearly first.
            let hasRoom = kbps > needs * 1.4 && Throughput.shared.fresh(within: 10) != nil && coming.map { $0 > 0.9 } ?? (since < 10)
            // Stopped, and the piece it waits for is nearly here: quicker than anything begun anew.
            if isBuffering, Throughput.shared.fresh() != nil, let next = active.stream?.secondsToNext, next < 2.5 { return }
            // Falling behind: one step down, or more if the connection fell a lot.
            if ahead < 12, since > 8, kbps > 0, kbps < needs, !grows {
                if let lower = pick(steps, under: kbps * 0.8), lower.kbps < rung.kbps { stepDown(from: rung, to: lower, urgent: ahead < 6) }
                return
            }
            // A buffer this low, or a stop, and it isn't getting better: this step is too much right now. For the line, or for the server.
            // One that hasn't brought anything yet is still being begun: another would only have to begin too.
            if !grows, !hasRoom, (ahead < 2.5 && since > 6) || (isBuffering && since > 4 && Date().timeIntervalSince(jumpedAt) > 3),
               active.stream?.arrivedSeconds != nil || since > 15,
               let lower = (kbps > 0 && kbps < needs * 1.1 ? pick(steps, under: kbps * 0.8) : nil).flatMap({ $0.kbps < rung.kbps ? $0 : nil }) ?? steps.first(where: { $0.kbps < rung.kbps }) {
                stepDown(from: rung, to: lower, urgent: true)
                return
            }
            // Plenty in hand and nothing loading to measure by: look whether the connection got better.
            if ahead > 45, !probing, Throughput.shared.fresh(within: 20) == nil, !mustConvert || (steps.first?.kbps ?? 0) > rung.kbps,
               let item, let media, let part, let url = client.fileURL(item, media: media, part: part) {
                probing = true
                let size = Int64(part.size ?? 0), headers = client.headers
                Task {
                    await Throughput.shared.probe(url, headers: headers, at: size > 8 << 20 ? Int64.random(in: 0..<(size - (4 << 20))) : 0)
                    try? await Task.sleep(for: .seconds(20))
                    probing = false
                }
            }
            guard ahead > 12, kbps > 0 else { goodSince = nil; return }
            goodSince = goodSince ?? Date()
            // Far more room than needed (three times the original's rate): no reason to wait long.
            let roomy = kbps >= fileKbps * 3
            guard let good = goodSince, Date().timeIntervalSince(good) > (roomy ? 4 : 6), since > (roomy ? 8 : 12) else { return }
            // Room for the original?
            if ahead > 20 {
                if !mustConvert, quality == .automatic || fileKbps <= cap * 1.1, kbps >= fileKbps * 1.3 { switchTo(.direct, urgent: false); return }
                if !rung.copies, kbps >= fileKbps * 1.3, let copy = fittingCopy(quality) { switchTo(.converted(copy), urgent: false); return }
            }
            // Nothing beats the original.
            if rung.copies { return }
            // The more is in hand, the closer to what the line carries: if it turns out too much, there's time to go back.
            let share = ahead > 40 ? 0.92 : ahead > 20 ? 0.87 : 0.78
            let fits = steps.filter { step in tooMuch[step.kbps].map { Date().timeIntervalSince($0) > 120 || kbps > Double(step.totalKbps) * 1.6 } ?? true }
            if let higher = fits.first(where: { Double($0.totalKbps) <= kbps * share }), higher.kbps * 10 >= rung.kbps * 13 { switchTo(.converted(higher), urgent: false) }
        }
        _ = client
    }

    /// The first picture came: what the start took doesn't count against what it plays.
    @ObservationIgnored private var settledAt = Date.distantPast
    /// Steps that turned out too much for the line, and when: not tried again right away.
    @ObservationIgnored private var tooMuch: [Int: Date] = [:]
    private func stepDown(from rung: Rung, to lower: Rung, urgent: Bool) {
        tooMuch[rung.kbps] = Date()
        switchTo(.converted(lower), urgent: urgent)
    }

    /// Seconds of film that came in per second, over the last few. Nil while a conversion has only just begun.
    private func intake(_ plan: Plan) -> Double? {
        guard let stream = plan.stream else { return nil }
        if arrivalsOf != ObjectIdentifier(stream) { arrivalsOf = ObjectIdentifier(stream); arrivals = [] }
        guard let seconds = stream.arrivedSeconds else { return nil }
        let now = Date()
        arrivals.append((now, seconds))
        arrivals.removeAll { now.timeIntervalSince($0.at) > 6.2 }
        guard let first = arrivals.first, now.timeIntervalSince(first.at) > 2 else { return nil }
        return (seconds - first.seconds) / now.timeIntervalSince(first.at)
    }
    @ObservationIgnored private var arrivals: [(at: Date, seconds: Double)] = []
    @ObservationIgnored private var arrivalsOf: ObjectIdentifier?

    /// The new quality is on its way, and by now the line shows whether it carries it: if not, a smaller one is asked for instead of waiting.
    private func mindTheSwitch() {
        guard let incoming, let active, incoming.part == active.part, !engine.isPrepared, Date().timeIntervalSince(lastSwitch) > 2.5,
              let bps = Throughput.shared.fresh(within: 3) else { return }
        let kbps = bps / 1000
        switch incoming.mode {
        case .converted(let rung):
            guard !rung.copies, quality != .original || mustConvert, kbps < Double(rung.totalKbps) * 0.75, (incoming.stream?.share ?? 1) < 0.5,
                  let lower = pick(Rung.steps(for: media, converting: mustConvert), under: max(kbps * 0.8, 300)), lower.kbps < rung.kbps else { return }
            tooMuch[rung.kbps] = Date()
            incoming.stream?.fetchNoMore()
            if client?.listsWholeFilm == true, let name = incoming.session { stopConversion(name) }
            switchTo(.converted(lower), urgent: true)
        case .direct:
            // Up to the original, and then the line fell: what plays now goes on instead.
            guard quality == .automatic, kbps < fileKbps * 0.9, engine.readyAhead + (active.stream?.secondsAhead ?? 0) < 8 else { return }
            if AppInfo.isDriven { print("switch taken back at \(time), measured \(kbps)") }
            engine.cancelSplice()
            self.incoming = nil
            lastSwitch = Date()
            stayHere()
        }
    }

    /// The other quality didn't come: what plays now loads on. If it had already stopped for the other one, it's read again from here.
    private func stayHere() {
        active?.file?.windUp(); active?.stream?.windUp()
        guard engine.wasCutShort else { return }
        if case .direct = mode { engine.seek(to: time) } else if !jumpWithinConversion(to: time) { restart(at: time) }
        if isPlaying { engine.play() }
    }

    /// The first seconds show the connection can't carry what was begun: change before the first
    /// picture, instead of playing a moment and then waiting.
    private func adaptWhileStarting() {
        guard let active, incoming == nil, problem == nil, quality != .original || mustConvert, let bps = Throughput.shared.fresh() else { return }
        let kbps = bps / 1000
        let rung: Rung?
        switch active.mode {
        case .direct:
            guard let file = active.file, !file.isComplete, quality == .automatic, !mustConvert, Date().timeIntervalSince(startedAt) > 1.2, kbps < fileKbps * 0.85 else { return }
            // Unless enough of it is already here to keep going while the rest comes.
            let have = Double(file.bufferedAhead) / (fileKbps * 1000 / 8)
            if have >= remaining * (1 - kbps / fileKbps) { return }
            // The first second of a download runs fast (the network's buffers fill): so more caution than later.
            rung = pick(Rung.steps(for: media, converting: mustConvert), under: max(kbps * 0.65, 300)) ?? Rung(kbps: 1500, height: 576)
        case .converted(let now):
            // Chosen by what the line did last time. If its first piece is nearly here, that's still the quickest.
            guard Date().timeIntervalSince(lastSwitch) > 2.5, kbps < Double(now.totalKbps) * 0.6, (active.stream?.share ?? 1) < 0.4,
                  let lower = pick(Rung.steps(for: media, converting: mustConvert), under: max(kbps * 0.7, 300)), lower.kbps < now.kbps else { return }
            rung = lower
        }
        guard let rung else { return }
        beginAgain(.converted(rung))
    }

    /// Before the first picture, or with nothing loaded yet after a jump, nothing plays that could go on meanwhile: the other quality takes its place at once.
    private func beginAgain(_ target: Mode) {
        guard let client else { return }
        stats.switches += 1
        if AppInfo.environment["VIEBVIEW_SHOW"] != nil { print("early switch → \(target) at \(time) measured \((Throughput.shared.bitsPerSecond ?? 0) / 1000)") }
        let plan: Plan? = if case .converted(let rung) = target { convertedPlan(client, rung: rung, at: time) } else { directPlan(client, at: time) }
        guard let plan else { return }
        use(plan, at: time)
    }

    /// Joins the new source on without a pause where possible: the old one keeps playing until the new one is there.
    private func switchTo(_ target: Mode, urgent: Bool) {
        guard let client, let active else { return }
        if isStarting || engine.isOpening && isBuffering { beginAgain(target); return }
        // Where the new one should begin: where what's already here ends. Earlier, it would only bring what's never shown.
        let joint = time + engine.readyAhead
        // So near the end of one of several files, the next brings the new quality. And at the very end everything's here.
        if partStarts.indices.contains(active.part + 1), max(time + 8, joint + 2) > partStarts[active.part + 1] { return }
        if joint > duration - 3, engine.readyAhead > 0 { return }
        lastSwitch = Date()
        goodSince = nil
        stats.switches += 1
        if AppInfo.environment["VIEBVIEW_SHOW"] != nil { print("switch → \(target) urgent \(urgent) at \(time) ready \(engine.readyAhead) measured \((Throughput.shared.bitsPerSecond ?? 0) / 1000)") }
        let plan: Plan?
        switch target {
        case .direct: plan = directPlan(client, at: joint)
        case .converted(let rung): plan = convertedPlan(client, rung: rung, at: joint, replacing: false)
        }
        guard let plan else { return }
        if case .direct = target, case .direct = active.mode { return }
        incoming = plan
        // The old source fetches only up to the joint (and a little more, in case): the new one gets the whole connection.
        active.file?.windDown(keeping: Int64(3 * fileKbps * 1000 / 8), holds: urgent)
        active.stream?.windDown(until: joint - (active.origin ?? active.input.startsAt ?? 0) + (urgent ? 0 : 0.5), now: urgent)
        engine.splice(plan.input, at: joint)
    }

    // MARK: Engine

    private func handle(_ event: Engine.Event) {
        switch event {
        case .opened(let id, let demuxer, let choice):
            guard id == active?.input.id else { return }
            if AppInfo.isDriven, isStarting { print(String(format: "START file opened after %.0f ms", Date().timeIntervalSince(startedAt) * 1000)) }
            learn(demuxer, choice)
            if duration <= 0 { duration = demuxer.duration }
            if chapters.isEmpty, partStarts.isEmpty, case .direct = mode { chapters = demuxer.chapters.map { Chapter(title: $0.title, start: $0.start, end: $0.end) } }
            weighCredits()
        case .buffering(let on):
            // The engine winding down after the player was closed.
            guard isOpen || !on else { return }
            withAnimation(.smooth(duration: 0.2)) {
                isBuffering = on
            }
            if AppInfo.isDriven, isStarting { print(String(format: "START buffering %d after %.0f ms", on ? 1 : 0, Date().timeIntervalSince(startedAt) * 1000)) }
            if isStarting { if on { firstPicture?.cancel() } else if !isAnother { openCurtain() } }
            if !on { troubleSince = nil; rescues = 0 }
            if on, !isStarting, Date().timeIntervalSince(jumpedAt) > 3 { stats.stalls += 1 }
            report(on ? .buffering : isPlaying ? .playing : .paused)
        case .cues(let id, let index, let found):
            guard id == active?.input.id, let stream = byIndex[index] else { return }
            add(found, for: stream)
            if stream.id == subtitle?.id { updateCues() }
        case .pictureLost:
            isPictureLost = true
            bringPictureBack()
        case .failed(let id, let reason, let decoding):
            if AppInfo.isDriven { print("FAILED \(reason) decoding \(decoding) active \(id == active?.input.id) mode \(mode)") }
            // Put away, an app may not decode pictures: that says nothing about the film.
            if decoding, !Platform.isInFront, Platform.isTouch { isPictureLost = true; return }
            if id == incoming?.input.id {
                // The other quality didn't start: stay with what plays.
                if AppInfo.isDriven { print("the other quality didn't start: \(reason)") }
                if let name = incoming?.session, name != active?.session { stopConversion(name) }
                incoming = nil
                stayHere()
                return
            }
            guard id == active?.input.id else { return }
            Troubles.note("\(decoding ? "decoding" : "source"): \(reason)", self)
            // Turned away, asking again under the same name is turned away too for as long as the server remembers it.
            if !decoding, active?.stream?.isRefused == true, let name = active?.session { giveUp(name) }
            if !decoding, active?.stream?.isGone == true, Date().timeIntervalSince(renewedAt) > 30 {
                // Paused for long, the server tidied the conversion away: a new one from here.
                renewedAt = Date()
                restart(at: time)
                return
            }
            // The server took the request and went silent on it: that conversion is given up, a new one asked for at once.
            if !decoding, let stuck = active?.stream, stuck.isStuck, let name = active?.session {
                giveUp(name)
                if AppInfo.isDriven { print("STUCK: new conversion instead of \(name.prefix(8))") }
                restart(at: time)
                return
            }
            // Nobody answers: converting wouldn't either.
            if !decoding, active?.file?.isLost ?? active?.stream?.isLost ?? false { fail(Self.unreachable, waits: true); return }
            if decoding, case .direct = mode, !decodesHere {
                // The hardware doesn't take it (4:4:4, some old profiles): decoded here instead. Only if that doesn't work either, the server is asked.
                decodesHere = true
                if AppInfo.isDriven { print("SOFT from \(time)") }
                restart(at: time)
                if isPlaying { engine.play() }
                return
            }
            if case .direct = mode, !mustConvert, convertible {
                // The original didn't work out: the server converts it instead. Its converter reads files the server won't hand out,
                // say from a drive it can't serve right now, and decodes what this Mac can't. If only the file was refused, it
                // repackages it: the same picture and sound, as quickly as the file would have come.
                mustConvert = true
                convertsForNow = !decoding
                fileRefused = !decoding
                if decoding { notice = L("This Mac can’t decode this video, so the server converts it.") }
                // A conversion already on its way takes over by itself.
                if let plan = incoming, case .converted = plan.mode { return }
                let rung = startingRung() ?? Rung(kbps: 8000, height: 1080)
                if let client, let plan = convertedPlan(client, rung: rung, at: time) { use(plan, at: time) }
                return
            }
            if case .converted(let rung) = mode, rung.copies {
                // The server couldn't repackage it either: a real conversion then.
                copyFailed = true
                notice = L("The server couldn’t send the original, so it converts it.")
                let next = startingRung() ?? Rung(kbps: 8000, height: 1080)
                if let client, let plan = convertedPlan(client, rung: next, at: time) { use(plan, at: time) }
                return
            }
            // Many problems pass: tried again a few times, a little later each time, before saying so.
            if autoRetries < 3 {
                autoRetries += 1
                let wait = [1.0, 2.5, 5.0][autoRetries - 1], session = closings, at = time
                if AppInfo.isDriven { print("RETRY \(autoRetries) in \(wait) s after: \(reason)") }
                withAnimation(.smooth(duration: 0.2)) { isBuffering = true }
                retryTask?.cancel()
                retryTask = Task {
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled, session == closings, item != nil, problem == nil else { return }
                    if !serverAnswers { await LibraryStore.shared.reconnect() }
                    guard !Task.isCancelled, session == closings, item != nil, problem == nil else { return }
                    restart(at: at)
                }
                return
            }
            fail(reason)
        case .spliced(let id, let demuxer, let choice):
            describe(demuxer, choice)
            guard let plan = incoming, plan.input.id == id else { return }
            if let session = active?.session, session != plan.session { stopConversion(session) }
            adopt(plan.part)
            active = plan
            incoming = nil
            // From here on it has to show whether it keeps up.
            lastSwitch = Date()
            withAnimation(.smooth(duration: 0.3)) { mode = plan.mode; problem = nil }
            burned = isConverting ? (needsBurn(subtitle) ? subtitle : nil) : nil
            if isConverting, let subtitle { fetchSubtitles(subtitle) }
            describeSource()
        case .ended:
            ended()
        }
    }

    private func ended() {
        // Only one of its files, and the next didn't get joined on in time.
        if let active, partStarts.indices.contains(active.part + 1) { restart(at: partStarts[active.part + 1] + 0.01); return }
        if let item { LibraryStore.shared.played(item, at: duration, finished: true) }
        time = duration; isOver = true
        noteFinished()
        report(.stopped)
        isPlaying = false
        engine.pause()
        if sleep != .off, sleep == .afterThis || isChapterSleep { sleep = .off; goToSleep(); return }
        // Back to the page the trailer was on.
        if item?.kind == .video { close(); return }
        guard nextEpisode != nil else { closeAtEnd(); return }
        // Put away to see the credits: now they're over, and what comes next is asked again. Only at the very end, put away, it stays away.
        if upNextDismissed { upNextDismissed = false; upNextPinned = false }
        if PlaybackPrefs.autoplayNext, PlaybackPrefs.upNextSeconds <= 0 { playNextByItself(); return }
        withAnimation(.smooth(duration: 0.45)) { upNextShown = true }
        if PlaybackPrefs.autoplayNext, countdown == nil { startCountdown() }
    }

    /// Nothing comes after it: a film, or the last episode there is. Back to where you were, once the last picture has been there for a moment.
    /// Come here by a jump, not while you can still go back from it; and not from under an open menu, or a hand on the timeline.
    private func closeAtEnd() {
        let ending = item?.id
        let words = shuffle?.onlyUnwatched == true ? L("That was the last one you hadn’t seen.") : nil
        endTask?.cancel()
        endTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            while let self, !Task.isCancelled, item?.id == ending, !isPlaying, isOpen, isOver {
                if returnShown || PlayerChrome.shared.panel != nil || PlayerChrome.shared.scrubbing { try? await Task.sleep(for: .milliseconds(300)); continue }
                // Told already that it's been watched: not a second time.
                pausedSince = .distantPast
                close()
                if let words { LibraryStore.shared.notice = words }
                return
            }
        }
    }
    @ObservationIgnored private var endTask: Task<Void, Never>?

    // MARK: Time

    private func startTicking() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { PlayerModel.shared.tick() } }
        // Some slack lets the system group wake-ups.
        ticker?.tolerance = 0.05
        // Also while the mouse is held down somewhere: the film plays on, and so do its time and its subtitles.
        if let ticker { RunLoop.main.add(ticker, forMode: .common) }
    }

    private var tickCount = 0
    @ObservationIgnored private var waitingSince: Date?
    private func tick() {
        // Waiting for longer than a hiccup: the server may be somewhere else by now. Looked for while the old address is still being tried.
        if autoRetries + quietTries > 0, !isBuffering, problem == nil, Date().timeIntervalSince(lastSwitch) > 30 { autoRetries = 0; quietTries = 0 }
        if item != nil, problem == nil, isBuffering || isStarting {
            if waitingSince == nil { waitingSince = Date() }
            if let since = waitingSince, Date().timeIntervalSince(since) > 6, Date().timeIntervalSince(lookedAt) > 20 {
                lookedAt = Date()
                if copy == nil, !copies.isEmpty, Connection.shared.isOnline { goElsewhere() }
                Task { await LibraryStore.shared.reconnect() }
            }
        } else { waitingSince = nil }
        mindTheWait()
        keepInStep()
        guard item != nil, !isStarting || !isBuffering else { return }
        tickCount += 1
        let now = engine.currentTime
        // A jump that's still to be asked of the server: the time shown is where it goes.
        if pendingTarget == nil, abs(now - time) > 0.01 { time = now }
        updateCues()
        if tickCount % 2 == 0 {
            adapt()
            sample()
            followShape()
            if copy != nil { if loaded != [0...1] { loaded = [0...1] } }
            else if let file = active?.file, duration > 0 { let shares = loadedParts(of: file); if shares != loaded { loaded = shares } }
            else if let stream = active?.stream, duration > 0, case .converted = mode {
                let from = time / duration, to = min(1, (time + engine.readyAhead + stream.secondsAhead) / duration)
                loaded = [from...max(from, to)]
            }
        }
        joinNextPart()
        skipPace?.wait(isStarting || isBuffering || engine.readyAhead < 2)
        updateMarker()
        if sleep != .afterThis { updateUpNext() } else if upNextShown { upNextShown = false }
        // Also when it's paused already: the card says the timer went off, and it doesn't wait to pause the film once it's played on.
        switch sleep {
        case .at(let when) where Date() >= when: goToSleep()
        case .atTime(let end) where time >= end - Self.sleepFade * Double(speed) && end < duration - 1: goToSleep()
        default: break
        }
        // Paused, it has been said once; saying it again would overwrite what another device does meanwhile.
        if isPlaying || isBuffering { pausedSince = nil; if Date().timeIntervalSince(lastReport) > 10 { report(isBuffering ? .buffering : .playing) } }
        else {
            if pausedSince == nil { pausedSince = Date() }
            if Date().timeIntervalSince(caughtUpAt) > 30, Date().timeIntervalSince(pausedSince ?? Date()) > 20 { Task { await catchUp() } }
        }
    }

    /// What's here of the file. That's counted in bytes, which run a little ahead of or behind the time (a quiet scene takes fewer):
    /// the part being played began just after the playhead then, with a gap between. What plays is here, so it reaches from the playhead on.
    private func loadedParts(of file: NetworkFile) -> [ClosedRange<Double>] {
        var parts = file.loadedShares, reads = file.readShare
        if let n = active?.part, partStarts.indices.contains(n), duration > 0 {
            // Of one of several files: its own stretch of the film.
            let from = partStarts[n] / duration, share = ((partStarts.indices.contains(n + 1) ? partStarts[n + 1] : duration) - partStarts[n]) / duration
            parts = parts.map { from + $0.lowerBound * share ... from + $0.upperBound * share }
            reads = reads.map { from + $0 * share }
        }
        guard let reading = reads, let i = parts.firstIndex(where: { $0.lowerBound <= reading && reading <= $0.upperBound }) else { return parts }
        let here = min(1, time / duration), decoded = min(1, (time + engine.readyAhead) / duration)
        parts[i] = min(parts[i].lowerBound, here)...max(parts[i].upperBound, decoded, here)
        // Two that overlap now would show twice as bright.
        return parts.reduce(into: []) { all, next in
            if let last = all.last, next.lowerBound <= last.upperBound { all[all.count - 1] = last.lowerBound...max(last.upperBound, next.upperBound) } else { all.append(next) }
        }
    }

    /// The credits bring the next episode by themselves, and with it its own buttons. Otherwise there's a button like for any other part.
    private var announcesNext: Bool { nextEpisode != nil && PlaybackPrefs.upNextAtCredits && !upNextDismissed && !upNextPinned }
    private func updateMarker() {
        // The button is a moment early, so it's all there the moment the part begins.
        let lead = isPlaying ? Self.markerLead * Double(speed) : 0, at = time + lead
        let found = markers.first { $0.kind != .credits && $0.start <= at && time < $0.end - 1 } ?? markers.first { $0.kind == .credits && $0.start <= at && time < $0.end - 1 && (!isEnding($0) || !announcesNext) }
        let mode = found.map { PlaybackPrefs.skip(for: $0.kind) } ?? .button
        // Off: no button at all.
        let shown = mode == .off ? nil : found
        if shown != marker {
            if AppInfo.isDriven, let shown { print(String(format: "MARKER %@ from %.2f shown at %.3f", shown.kind.rawValue, shown.start, engine.currentTime)) }
            withAnimation(.smooth(duration: shown == nil ? 0.3 : 0.2)) { marker = shown }
        }
        wakeForMarker()
        // Each part skips by itself only once: going back into it on purpose lets it play.
        // The final credits are left to the next episode's announcement, which also knows if you wanted to see them.
        if let found, found.start <= time, mode == .automatic, !PlayerChrome.shared.scrubbing, !isEnding(found), !skippedIntro.contains(found.start), !isStarting, Date().timeIntervalSince(jumpedAt) > 1 {
            skippedIntro.insert(found.start)
            glide(to: skipTarget(found))
        }
    }

    private static let markerLead = 0.15
    /// The clock ticks four times a second: the next part's button doesn't wait for it.
    @ObservationIgnored private var markerWake: Task<Void, Never>?
    private func wakeForMarker() {
        guard isPlaying, markerWake == nil, speed > 0 else { return }
        let lead = Self.markerLead * Double(speed)
        guard let next = markers.map(\.start).filter({ $0 - lead > time }).min() else { return }
        let wait = (next - lead - time) / Double(speed)
        guard wait < 0.35 else { return }
        markerWake = Task {
            try? await Task.sleep(for: .seconds(wait))
            markerWake = nil
            guard !Task.isCancelled, isPlaying else { return }
            if pendingTarget == nil { time = engine.currentTime }
            updateMarker()
        }
    }

    /// Skipping a part: the picture dips to black and comes back already there, instead of cutting.
    @ObservationIgnored private var gliding: Task<Void, Never>?
    private(set) var dimmed = false
    func glide(to target: Double) {
        gliding?.cancel()
        if Platform.reduceMotion { jump(to: target, remember: false); return }
        withAnimation(.easeIn(duration: 0.18)) { dimmed = true }
        gliding = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(190))
            guard !Task.isCancelled else { return }
            // No way back is offered: it would only lead to the part that was skipped.
            jump(to: target, remember: false)
            // Until the first picture from there is up.
            for _ in 0..<20 where isBuffering { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .milliseconds(80))
            withAnimation(.easeOut(duration: 0.35)) { dimmed = false }
        }
    }

    /// From the final credits (or the last 30 seconds) of an episode with another after it: the next one is announced, the picture moves aside.
    /// Counting down starts with known credits, otherwise when this one has really ended.
    @ObservationIgnored private var readied: String?
    @ObservationIgnored private var readiedPicture: String?
    private func updateUpNext() {
        // Gone back into the story while it counted: that's no longer about what comes next. Left counting, the next episode
        // would have come in the middle of it, and until then the space bar only ever stopped the count and not the film.
        if countdown != nil, !upNextPinned, !isOver, time < min(ending, duration) - 1.5, engine.currentTime < min(ending, duration) - 1.5 {
            endCount()
            withAnimation(.smooth(duration: 0.4)) { upNextShown = false }
        }
        // Not while you're looking for a spot: the timeline would be taken out of your hand.
        guard nextEpisode != nil, !upNextDismissed, !upNextPinned, duration > 60, countdown == nil, !PlayerChrome.shared.scrubbing else { return }
        // Not while there's still a scene to come.
        let credits = min(ending, duration)
        let inCredits = time >= credits && time < duration - 0.5
        // The next one's picture is there when it's announced.
        if time > credits - 20, let next = nextEpisode, readied != next.id {
            readied = next.id
            // And the start of the next episode itself, so it can begin without waiting.
            if case .direct = mode { Ahead.shared.ready(next, direct: copy == nil) } else { Ahead.shared.ready(next, direct: false) }
        }
        if time > credits - 20, let next = nextEpisode, let path = next.stillImage ?? next.backdropImage, readiedPicture != next.id {
            readiedPicture = next.id
            Task { _ = await ImageLoader.shared.image(path, size: 1280) }
        }
        if inCredits, PlaybackPrefs.creditsSkip == .automatic, PlaybackPrefs.autoplayNext, isPlaying { playNextByItself(); return }
        let shows = inCredits && PlaybackPrefs.upNextAtCredits
        if shows != upNextShown, isPlaying || !shows {
            withAnimation(.smooth(duration: 0.45)) { upNextShown = shows }
            // Where the credits are known, the count begins with them: waiting for their end, the card stood there for a minute or more
            // (in the small player too, where it isn't even seen). Not where they're only guessed at: what's left may still be the story.
            if shows, PlaybackPrefs.autoplayNext, PlaybackPrefs.upNextSeconds > 0, markers.contains(where: { isEnding($0) && $0.start <= time + 1 }) { startCountdown() }
        }
    }

    /// While a menu about what comes next is open, the count waits: it would have started in the middle of reading.
    func holdCount(_ on: Bool) {
        menuOpen = on
        if on, countdown != nil, !countdownPaused { countdownPaused = true; heldByMenu = true }
        else if !on, heldByMenu { heldByMenu = false; if countdown != nil { countdownPaused = false } }
    }
    @ObservationIgnored private var heldByMenu = false
    @ObservationIgnored private var menuOpen = false
    /// Stopped for another reason meanwhile: closing the menu doesn't set it going again.
    func stopCount() { heldByMenu = false; if countdown != nil { countdownPaused = true } }
    private func endCount() { heldByMenu = false; countdownTask?.cancel(); countdown = nil; countdownPaused = false }

    private func startCountdown() {
        countdownTask?.cancel()
        countdownPaused = false
        let total = PlaybackPrefs.upNextSeconds
        countdownTotal = max(total, 0.1); countdownRest = total
        countdownEnd = Date().addingTimeInterval(total)
        withAnimation(.smooth(duration: 0.3)) { countdown = total }
        // It ended under an open menu.
        if menuOpen { countdownPaused = true; heldByMenu = true }
        countdownTask = Task { @MainActor in
            while !Task.isCancelled, let shown = countdown {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                guard let end = countdownEnd else { continue }
                let left = end.timeIntervalSinceNow
                if left <= 0 { countdown = 0; playNextByItself(); return }
                // What's written changes once a second, and nothing else on the page with it.
                if left.rounded(.up) != shown.rounded(.up) { withAnimation(.smooth(duration: 0.25)) { countdown = left.rounded(.up) } }
            }
        }
    }

    /// For the development checks: as if the hardware had given up on the picture.
    func pretendDecodingFailed() { if let id = active?.input.id { handle(.failed(id, "pretended", decoding: true)) } }

    /// For the development checks: the screen between episodes, now.
    @ObservationIgnored private var upNextPinned = false
    func previewUpNext(counting: Bool) {
        guard nextEpisode != nil else { print("no next episode"); return }
        upNextDismissed = false
        upNextPinned = true
        withAnimation(.smooth(duration: 0.45)) { upNextShown = true }
        if counting { startCountdown(); countdownPaused = true }
    }

    func dismissUpNext() {
        countdownTask?.cancel()
        upNextPinned = false
        withAnimation(.smooth(duration: 0.4)) { upNextDismissed = true; countdown = nil; upNextShown = false }
    }
    func playNext() { autoStarts = 0; if let next = nextEpisode { play(next, from: 0, staysMini: true, goesOn: true) } }

    /// The next episode with nobody asking for it just now. After a few of those in a row, first the question whether anyone's still there.
    private func playNextByItself() {
        // Nothing to go on with after all (the shuffle was changed meanwhile): then nothing is counted either.
        guard let next = nextEpisode else { endCount(); withAnimation(.smooth(duration: 0.4)) { upNextShown = false }; return }
        if PlaybackPrefs.askStillWatching, autoStarts >= PlaybackPrefs.stillWatchingAfter {
            countdownTask?.cancel(); countdown = nil
            if isPlaying { pause() }
            withAnimation(.smooth(duration: 1.1)) { rest = .stillWatching }
            return
        }
        let count = autoStarts + 1
        play(next, from: 0, staysMini: true, goesOn: true)
        autoStarts = count
    }

    static let sleepFade = 3.5
    private var isChapterSleep: Bool { if case .atTime = sleep { true } else { false } }

    /// The sleep timer is up: paused (if it wasn't already), and a card says so.
    private func goToSleep() {
        sleep = .off
        // Not a stop but a going away: the sound sinks for a few seconds while the picture darkens.
        if isPlaying { pause(over: Self.sleepFade) }
        withAnimation(.smooth(duration: 1.8)) { rest = .slept }
    }

    /// From the card: on with the film, or with the next episode.
    func wakeUp() {
        let was = rest
        autoStarts = 0
        withAnimation(.smooth(duration: 0.5)) { rest = nil }
        if was == .stillWatching, nextEpisode != nil, upNextShown || duration - time < 60 { play(nextEpisode!, from: 0, staysMini: true, goesOn: true) } else { resume() }
    }
    /// For the development checks: the card, now.
    func showRestForTesting(_ kind: Rest) { if isPlaying { pause() }; withAnimation(.smooth(duration: 1.1)) { rest = kind } }
    /// For the development checks: as if that many episodes had already started by themselves.
    func pretendAutoStarts(_ count: Int) { autoStarts = count }

    /// The card goes; everything stays as it is.
    func dismissRest() {
        guard rest != nil else { return }
        autoStarts = 0
        withAnimation(.smooth(duration: 0.4)) { rest = nil }
    }

    /// The chapters from here: for the sleep timer.
    var chapterEnds: (this: Double, next: Double?, third: Double?)? {
        guard chapters.count > 1, let i = chapters.lastIndex(where: { $0.start <= time + 0.5 }) else { return nil }
        let chapters = chapters, duration = duration
        let end = { (k: Int) -> Double? in k < chapters.count ? min(chapters[k].end, duration) : nil }
        return (end(i) ?? duration, end(i + 1), end(i + 3))
    }
    /// A little way into an episode, back to its start (with the way back offered); at its start, the one before.
    func playPrevious() {
        if time > 10 { jump(to: 0, remember: true); return }
        if let previous = previousEpisode { play(previous, from: 0, staysMini: true, goesOn: true) }
    }

    // MARK: Controls

    func togglePlay() {
        autoStarts = 0
        if rest != nil { wakeUp(); return }
        // The film is over, and only what comes next is still to be stopped.
        if countdown != nil, !isPlaying, isOver { countdownPaused.toggle(); return }
        // The credits still roll while it counts: both stop, and both go on.
        if isPlaying { countHeld = countdown != nil && countdownPaused && !heldByMenu; pause() }
        else { if countdown != nil, !countHeld { countdownPaused = false }; resume() }
    }
    /// The count was stopped by its own button before the film was paused: it stays stopped when that goes on.
    @ObservationIgnored private var countHeld = false

    func resume() {
        guard item != nil else { return }
        #if os(iOS)
        // From the lock screen, after having been put to sleep: the sound is ours again, and what was being fetched begins anew.
        if !Platform.isInFront { try? AVAudioSession.sharedInstance().setActive(true); NetworkFile.wakeAll() }
        #endif
        if problem != nil { tryAgain(); return }
        // Going on by any other way than the card's own button (headphones, the lock screen): it's answered all the same.
        if rest != nil { withAnimation(.smooth(duration: 0.5)) { rest = nil } }
        if let since = pausedSince, Date().timeIntervalSince(since) > 20 {
            pausedSince = nil
            let longBreak = Date().timeIntervalSince(since) > PlaybackPrefs.breakLength
            let back = longBreak && PlaybackPrefs.backAfterBreak > 0
            // While paused, the server is asked every half minute anyway. Only after a sleep is that answer old: then it's asked first.
            if AppInfo.isDemo || Date().timeIntervalSince(caughtUpAt) < 45 {
                if back { jump(to: time - PlaybackPrefs.backAfterBreak, remember: false) }
                resume()
                return
            }
            Task {
                let before = time
                // Asked, but not waited for long: without an answer, pressing play did nothing for a minute.
                _ = await first(within: 1) { await self.catchUp(force: true); return true }
                // Paused a long while (and not moved on elsewhere meanwhile): a few seconds back, to find the thread again.
                if back, abs(time - before) < 1, self.item != nil { jump(to: time - PlaybackPrefs.backAfterBreak, remember: false) }
                if self.item != nil, !isPlaying { resume() }
            }
            return
        }
        if engine.currentTime >= duration - 0.3, duration > 0 { jump(to: 0, remember: false) }
        isPlaying = true
        engine.play()
        if isFollowing { isFollowing = false; if let item { shuffle?.playing(item); keepShuffle() } }
        report(.playing)
    }

    func pause(atOnce: Bool = false, over seconds: Double? = nil) {
        // Between two episodes, it's the next one that shouldn't begin.
        stopCount()
        isPlaying = false
        engine.pause(atOnce: atOnce, over: seconds)
        report(.paused)
    }

    /// Every jump of more than a moment can be taken back for a while.
    func jump(to target: Double, remember: Bool = true) {
        guard item != nil else { return }
        autoStarts = 0
        let target = min(max(0, target), max(0, duration - 0.5))
        let from = time
        jumpedAt = Date(); isOver = false
        if remember, abs(target - from) >= 1.5 {
            returnPoint = returnShown ? returnPoint ?? from : from
            showReturn()
        }
        time = target
        // Back before the credits: when they come again, so does the next episode.
        if target < min(ending, duration) - 1 || target < duration - 60 { upNextDismissed = false }
        if case .converted = mode { leaveNextPart() }
        if case .converted = mode, pendingTarget == nil, jumpWithinConversion(to: target) {
            // Already fetched: from memory, at once.
        } else if case .converted = mode {
            // The server starts the conversion again from there. Several jumps in a row (the arrow keys pressed again and again) ask
            // it once, for where they end: asked over and over, the server got stuck on it.
            let soon = Date().timeIntervalSince(restartedForJumpAt) < 1.5
            pendingJump?.cancel()
            if !soon, pendingTarget == nil {
                restartedForJumpAt = Date()
                restart(at: target)
            } else {
                pendingTarget = target
                engine.pause()
                withAnimation(.smooth(duration: 0.2)) { isBuffering = true }
                let session = closings
                pendingJump = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled, session == closings, let at = pendingTarget else { return }
                    pendingTarget = nil
                    restartedForJumpAt = Date()
                    restart(at: at)
                    if isPlaying { engine.play() }
                }
                updateCues()
                return
            }
        } else if let active, partNumber(at: target) != active.part || isSwitching {
            restart(at: target)
        } else {
            leaveNextPart()
            engine.seek(to: target)
        }
        if isPlaying { engine.play() }
        updateCues()
        PictureInPicture.shared.follow()
        report(isPlaying ? .playing : .paused)
    }
    /// Jumps waiting to be asked of the server together.
    @ObservationIgnored private var pendingJump: Task<Void, Never>?
    @ObservationIgnored private var pendingTarget: Double?
    @ObservationIgnored private var restartedForJumpAt = Date.distantPast

    /// Small steps (arrow keys, the skip buttons, a double tap) don't bring the return button: another step the other
    /// way undoes them. It's for the big moves: the slider, chapters, back to the start.
    func skip(_ seconds: Double) { jump(to: (pendingTarget ?? time) + seconds, remember: false) }

    /// One frame on or back (or several), standing still.
    func step(_ frames: Int) {
        guard item != nil, !isStarting, problem == nil, !upNextShown, frames != 0 else { return }
        if isPlaying { pause() }
        // A conversion can't be read again further back: it's started again from there.
        if frames < 0, case .converted = mode { jump(to: engine.frameTime(frames), remember: false); return }
        engine.step(frames)
        time = engine.currentTime
        updateCues()
    }

    private func showReturn() {
        returnUntil = Date().addingTimeInterval(PlaybackPrefs.returnSeconds)
        withAnimation(.smooth(duration: 0.3)) { returnShown = true }
        returnTask?.cancel()
        returnTask = Task {
            try? await Task.sleep(for: .seconds(PlaybackPrefs.returnSeconds))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.4)) { returnShown = false }
            try? await Task.sleep(for: .seconds(0.5))
            if !returnShown { returnPoint = nil }
        }
    }

    /// When the way back goes away; every jump starts it again.
    private(set) var returnUntil = Date.distantPast

    /// The pill's own clock ran out. The model's should have too; this makes sure it never stays for good.
    func returnRanOut() {
        guard returnShown, Date() >= returnUntil.addingTimeInterval(-0.1) else { return }
        withAnimation(.smooth(duration: 0.4)) { returnShown = false }
    }

    /// Back to where the last big jump came from.
    func returnBack() {
        guard let point = returnPoint else { return }
        jumpedAt = Date(); isOver = false
        time = point
        leaveNextPart()
        if case .converted = mode { if !jumpWithinConversion(to: point) { restart(at: point) } }
        else if let active, partNumber(at: point) != active.part || isSwitching { restart(at: point) }
        else { engine.seek(to: point) }
        if isPlaying { engine.play() }
        updateCues()
        // A moment of "you're there now", then it goes: no way back from the way back, that would only be a slip.
        returnTask?.cancel()
        withAnimation(.smooth(duration: 0.25)) { returned = point }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            guard returned == point else { return }
            withAnimation(.smooth(duration: 0.4)) { returnShown = false }
            try? await Task.sleep(for: .seconds(0.45))
            if returned == point { returned = nil; returnPoint = nil }
        }
    }
    /// Just went back (or forward) to this point.
    private(set) var returned: Double?

    /// The skip button just pressed, by any means (a click, Return, the menu, a shortcut): it stays for its little answer, then goes.
    struct SkipPress: Equatable { let id: Int; let marker: Marker; let title: String }
    private(set) var skipPress: SkipPress?
    /// The part whose button was just pressed and has gone.
    private(set) var skipGone: Marker?
    private var skipPresses = 0

    func skipTitle(_ marker: Marker) -> String {
        switch marker.kind {
        case .intro: L("Skip Intro")
        case .recap: L("Skip Recap")
        case .commercial: L("Skip Ad")
        case .preview: L("Skip Preview")
        case .credits: nextEpisode != nil && isEnding(marker) ? (nextEpisode?.kind == .movie ? L("Next Film") : L("Next Episode")) : sceneAfter(marker) != nil ? L("Skip to Scene") : L("Skip Credits")
        }
    }

    func skipMarker() {
        guard let marker, skipPress == nil else { return }
        skipPresses += 1
        let press = SkipPress(id: skipPresses, marker: marker, title: skipTitle(marker))
        skipPress = press
        Task {
            try? await Task.sleep(for: .seconds(0.46))
            guard skipPress == press else { return }
            // Gone for good, though the film may still be on its way out of that part.
            skipGone = marker
            skipPress = nil
            try? await Task.sleep(for: .seconds(3))
            if skipGone == marker, skipPress == nil { skipGone = nil }
        }
        if nextEpisode != nil, isEnding(marker) {
            // The curtain takes the button with it: a moment for its answer first.
            let from = item?.id
            Task {
                try? await Task.sleep(for: .seconds(0.24))
                if item?.id == from, isOpen { playNext() }
            }
            return
        }
        skippedIntro.insert(marker.start)
        glide(to: skipTarget(marker))
    }
    /// A scene that begins before the credits are over, or right where they end: the skip goes to it.
    func sceneAfter(_ marker: Marker) -> ClosedRange<Double>? {
        guard marker.kind == .credits else { return nil }
        return scenes.first { $0.lowerBound > max(time, marker.start) + 1 && $0.lowerBound < marker.end + 2 }
    }
    /// Where skipping a part lands. At a scene, a second before it: the dip to black and back takes a moment, and its beginning
    /// was lost in it, or skipped altogether where the server's credits reach a little into the scene.
    private func skipTarget(_ marker: Marker) -> Double {
        guard let scene = sceneAfter(marker) else { return marker.end }
        return max(time, scene.lowerBound - 1)
    }

    func chapter(_ step: Int) {
        guard !chapters.isEmpty else { return }
        let current = chapters.lastIndex { $0.start <= time + 0.5 } ?? 0
        // Back within the first seconds of a chapter goes to the one before, otherwise to its start.
        let target = step < 0 && time - chapters[current].start > 3 ? current : current + step
        guard chapters.indices.contains(target) else { if step > 0 { jump(to: duration - 1) }; return }
        jump(to: chapters[target].start)
    }

    // MARK: Telling the server

    /// Says the position now, unless it's what was said already: a paused player repeating itself would undo another device.
    func tellWhereWeAre() {
        guard item != nil, !isStarting, !overtaken, duration > 0 else { return }
        if isPlaying || isBuffering || abs(time - (toldAt ?? -100)) > 1 { report(isPlaying ? .playing : .paused) }
        if !isPlaying { caughtUpAt = .distantPast }
    }

    private func report(_ state: PlaybackReport.State) {
        NowPlaying.shared.update()
        guard let item, item.kind != .video, let client, duration > 0, !AppInfo.staysQuiet, !overtaken || state == .playing else { return }
        if state == .playing { overtaken = false }
        lastReport = Date()
        toldAt = time
        toldLately = (toldLately + [time]).suffix(4)
        let report = PlaybackReport(item: item, state: state, position: time, duration: duration, session: active?.session ?? session, media: media, audio: audio, subtitle: subtitle, converting: isConverting)
        Task { await client.report(report) }
    }

    private func stopReporting() {
        guard item != nil, !isStarting || time > 0, !overtaken, pausedSince.map({ Date().timeIntervalSince($0) <= 20 }) ?? true else { return }
        report(.stopped)
    }
}

/// What happens at an intro or the credits.
enum SkipMode: String, CaseIterable, Identifiable {
    case automatic, button, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: L("Skip Automatically")
        case .button: L("Show a Button")
        case .off: L("Don’t Skip")
        }
    }
}

/// Settings the player reads.
enum PlaybackPrefs {
    /// After this many episodes in a row with nobody touching anything, the next one waits for a yes.
    static var askStillWatching: Bool { UserDefaults.standard.bool(forKey: "askStillWatching") }
    static var stillWatchingAfter: Int { max(1, UserDefaults.standard.object(forKey: "stillWatchingAfter") as? Int ?? 3) }
    /// HDR films in HDR, on screens that show it. Off, the system tone-maps them to an ordinary picture.
    static var hdr: Bool { UserDefaults.standard.object(forKey: "hdrVideo") as? Bool ?? true }
    static var autoplayNext: Bool { UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true }
    /// How long the screen between episodes counts down. Zero goes straight on.
    static var upNextSeconds: Double { UserDefaults.standard.object(forKey: "upNextSeconds") as? Double ?? 8 }
    /// The next episode is announced as soon as the credits start, the picture moving aside.
    static var upNextAtCredits: Bool { UserDefaults.standard.object(forKey: "upNextAtCredits") as? Bool ?? true }
    /// Intros and ads; recaps; and credits. Before there were three choices, skipping intros was a switch.
    static var introSkip: SkipMode { UserDefaults.standard.string(forKey: "introSkip").flatMap(SkipMode.init) ?? (UserDefaults.standard.bool(forKey: "skipIntros") ? .automatic : .button) }
    static var creditsSkip: SkipMode { UserDefaults.standard.string(forKey: "creditsSkip").flatMap(SkipMode.init) ?? .button }
    /// What came before, told again. As the intros, until it's chosen by itself.
    static var recapSkip: SkipMode { UserDefaults.standard.string(forKey: "recapSkip").flatMap(SkipMode.init) ?? introSkip }
    static func skip(for kind: Marker.Kind) -> SkipMode { kind == .credits ? creditsSkip : kind == .recap ? recapSkip : introSkip }
    /// After a break this long, paused or closed, playing on starts a few seconds back.
    static let breakLength: Double = 180
    static var backAfterBreak: Double { UserDefaults.standard.object(forKey: "backAfterBreak") as? Double ?? 5 }
    static var returnSeconds: Double { UserDefaults.standard.object(forKey: "returnSeconds") as? Double ?? 8 }
    /// Back a little, to hear a line again; ahead further, to get past a scene.
    static var skipBack: Double { UserDefaults.standard.object(forKey: "skipBack") as? Double ?? 15 }
    static var skipAhead: Double { UserDefaults.standard.object(forKey: "skipAhead") as? Double ?? 30 }
    /// Each has a symbol of its own.
    static let backChoices: [Double] = [5, 10, 15, 30, 45, 60]
    static let aheadChoices: [Double] = [10, 15, 30, 45, 60, 90]
}

/// What the work comes back with, or nil after that many seconds. The work itself isn't waited for then: a request in flight
/// can't always be called off, and a task group would sit there until it's done.
@MainActor func first<T: Sendable>(within seconds: Double, _ work: @escaping @MainActor () async -> T?) async -> T? {
    await withCheckedContinuation { (done: CheckedContinuation<T?, Never>) in
        var waiting: CheckedContinuation<T?, Never>? = done
        func finish(_ value: T?) { waiting?.resume(returning: value); waiting = nil }
        Task { @MainActor in finish(await work()) }
        Task { @MainActor in try? await Task.sleep(for: .seconds(seconds)); finish(nil) }
    }
}
