import MediaPlayer
#if os(iOS)
import AVFAudio
#else
import CoreAudio
#endif

/// Tells the system what plays, and listens to it. An AirPod taken out of the ear arrives as a "pause" for whichever app is
/// the one playing: without saying that's us, it never came. Headphones gone altogether are noticed here as well.
@MainActor
final class NowPlaying {
    static let shared = NowPlaying()
    private var player: PlayerModel { .shared }
    private var poster: (path: String, art: MPMediaItemArtwork)?
    private var fetching: String?

    // MARK: Hearing from it

    /// Once, as the player is made.
    func start() {
        guard AppInfo.showsNowPlaying, !AppInfo.staysQuiet else { return }
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerModel) -> Void) {
            command.addTarget { _ in
                MainActor.assumeIsolated {
                    guard PlayerModel.shared.isOpen else { return .noActionableNowPlayingItem }
                    action(.shared)
                    return .success
                }
            }
        }
        // Only a change is passed on: pausing what's paused would tell the server an old position again.
        on(center.playCommand) { if !$0.isPlaying || $0.problem != nil { Self.goOn($0) } }
        on(center.pauseCommand) { if $0.isPlaying { $0.pause() } else { $0.stopCount() } }
        on(center.togglePlayPauseCommand) { player in
            if player.isPlaying { player.pause() } else if player.countdown != nil, !player.countdownPaused { player.stopCount() } else { Self.goOn(player) }
        }
        watchOutput()
    }

    /// Between episodes the countdown goes on; playing there would start the one just finished over again.
    private static func goOn(_ player: PlayerModel) {
        if player.countdown != nil, player.isOver { player.countdownPaused = false } else { player.countdownPaused = false; player.resume() }
    }

    /// What it was heard on is gone: silent at once, so nothing is blared from the speakers, and paused.
    func headphonesGone() {
        guard player.isOpen else { return }
        // Between episodes, the next one doesn't start out loud either.
        player.stopCount()
        if player.isPlaying { player.pause(atOnce: true) }
    }

    #if os(iOS)
    private var interrupted = false

    private func watchOutput() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .oldDeviceUnavailable { MainActor.assumeIsolated { NowPlaying.shared.headphonesGone() } }
        }
        // Calls, Siri and other apps; headphones that go away can be told this way, too.
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let reason = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { NowPlaying.shared.interruption(type, gone: reason == .routeDisconnected, resumes: options.contains(.shouldResume)) }
        }
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?, gone: Bool, resumes: Bool) {
        if type == .began {
            if gone { interrupted = false; headphonesGone(); return }
            guard player.isOpen, player.isPlaying else { return }
            interrupted = true
            player.pause(atOnce: true)
        } else if type == .ended, interrupted {
            interrupted = false
            guard resumes, player.isOpen, !player.isPlaying else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            player.resume()
        }
    }
    #else
    private var output = AudioDeviceID(0)

    private func watchOutput() {
        output = Self.currentOutput()
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated { NowPlaying.shared.outputChanged() }
        }
    }

    /// Choosing other speakers plays on there. Only if the one before went away was it unplugged, or put in its case.
    private func outputChanged() {
        let before = output
        output = Self.currentOutput()
        // Somebody else's headphones, to a test run.
        guard before != 0, before != output, !AppInfo.isDriven else { return }
        Task {
            // The sound can move over a moment before the old one is off the list.
            for wait in [0, 250, 750, 1000] {
                if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
                // Back already, after a short dropout.
                if output == before { return }
                if !Self.exists(before) { headphonesGone(); return }
            }
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private static func currentOutput() -> AudioDeviceID {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size), address = address(kAudioHardwarePropertyDefaultOutputDevice)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr ? device : 0
    }
    private static func exists(_ device: AudioDeviceID) -> Bool {
        var alive = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size), address = address(kAudioDevicePropertyDeviceIsAlive)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
    }
    #endif

    // MARK: Telling it

    func update() {
        // A test run leaves the media keys with whatever is really playing.
        guard AppInfo.showsNowPlaying, !AppInfo.staysQuiet else { return }
        let center = MPNowPlayingInfoCenter.default()
        guard player.isOpen else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        // From one episode to the next there's nothing for a moment: what was there stays until then.
        guard let item = player.item else { return }
        let runs = player.isPlaying && !player.isBuffering && !player.isStarting
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.time,
            MPNowPlayingInfoPropertyPlaybackRate: runs ? Double(player.speed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if item.kind == .episode { info[MPMediaItemPropertyArtist] = [item.showName, item.episodeLabel].compactMap { $0 }.joined(separator: " · ") }
        if let path = item.posterImage {
            if let poster, poster.path == path { info[MPMediaItemPropertyArtwork] = poster.art } else { fetch(path) }
        }
        center.nowPlayingInfo = info
        center.playbackState = player.isPlaying ? .playing : .paused
    }

    private func fetch(_ path: String) {
        guard fetching != path else { return }
        fetching = path
        Task {
            let image = await ImageLoader.shared.image(path, size: 600)
            if fetching == path { fetching = nil }
            guard let image, player.item?.posterImage == path else { return }
            poster = (path, Self.artwork(image))
            update()
        }
    }

    /// The system asks for the picture on a queue of its own, so this can't belong to the main actor.
    private nonisolated static func artwork(_ image: PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
