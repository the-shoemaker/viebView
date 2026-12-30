import AVFoundation
import CVideo
import CoreAudio
import CoreMedia
import Foundation
import QuartzCore

/// Plays one video: reads packets on a thread of its own, hands them to the Mac's hardware decoder and audio
/// renderer, and keeps both on one clock.
///
/// Two buffers stand between the network and the screen: the file's read-ahead on disk (minutes) and the decoded audio
/// and compressed video here (seconds). When they run dry the clock stops and waits for enough to come in again, instead
/// of stuttering on. A new source (another quality) can take over without a pause: it's opened while the old one keeps
/// playing, and the two are joined at a keyframe.
final class Engine: @unchecked Sendable {
    // MARK: What it plays

    struct Choice: Sendable { var video: Int?; var audio: Int?; var subtitles: [Int] }
    struct Input: Sendable {
        let id: UUID
        let source: ByteSource
        let hint: String
        /// Where the stream's first keyframe lies in the film: nil for the original file, whose own clock counts.
        let startsAt: Double?
        /// Where the file itself begins in the film: a film may lie in several, one after the other.
        var from = 0.0
        /// How long it really is, if known.
        var seconds = 0.0
        /// The hardware didn't get on with it: decoded here instead.
        var soft = false
        /// The same, for a conversion that only knows where it begins once the server has said.
        var begins: (@Sendable () -> Double?)?
        let choose: @Sendable (Demuxer) -> Choice
        var beginning: Double { begins?() ?? startsAt ?? 0 }
    }

    enum Event {
        case opened(UUID, Demuxer, Choice)
        case buffering(Bool)
        case cues(UUID, stream: Int, [Cue])
        case failed(UUID, String, decoding: Bool)
        /// The system took the picture away (the app was put away, say); the film has to be read again from where it is.
        case pictureLost
        case spliced(UUID, Demuxer, Choice)
        case ended
    }

    let display = AVSampleBufferDisplayLayer()
    private let audio = AVSampleBufferAudioRenderer()
    private let sync = AVSampleBufferRenderSynchronizer()
    var events: (@MainActor (Event) -> Void)?

    /// Channels of the sound it makes: 2, 6 or 8.
    let channels: Int
    static let rate = 48_000

    private let cond = NSCondition()
    private let renderQueue = DispatchQueue(label: "viebview.render", qos: .userInteractive)
    private var thread: Thread?
    private var monitor: DispatchSourceTimer?
    /// The watch looks 25 times a second while something plays or loads, twice a second otherwise: paused or empty, there's nothing to catch in time.
    private var watchesClosely = true

    // MARK: Shared state (cond)

    private enum Command { case load(Input, Double), seek(Double), reselect(Choice), stop }
    private var pending: Command?
    private var generation = 0
    private var stopped = false

    private var videoQueue: [CMSampleBuffer] = []
    private var audioQueue: [CMSampleBuffer] = []
    /// Handed over and perhaps not heard yet.
    private var givenAudio: [CMSampleBuffer] = []
    /// Faster than normal: what makes the sound ready for it, and for which speed it's handed over now (1: as it is).
    private var quick: QuickSpeech?
    private var soundSpeed: Float = 1
    private var speedChanges = 0
    private var videoQueuedBytes = 0
    /// The same film once more, for the strip beside a Mac's camera: that's a window of its own, and a layer can't be in two.
    private var second: AVSampleBufferDisplayLayer?
    /// It can only begin at a whole picture.
    private var secondBegun = false
    /// Handed over, from the last whole picture before now: with these the second one is there at once.
    private var givenVideo: [CMSampleBuffer] = [], givenVideoBytes = 0
    #if os(iOS)
    private var keepsVideo = true
    #else
    private var keepsVideo = false
    #endif
    /// Nobody sees the picture, and nothing can be decoded: the app is in the background.
    private var isAway = false
    /// Pictures handed to the screen, and of those the ones that came too late to be shown (the renderer drops them).
    private var framesGiven = 0, framesLate = 0
    var frameCounts: (given: Int, late: Int) { cond.withLock { (framesGiven, framesLate) } }
    func resetFrameCounts() { cond.withLock { framesGiven = 0; framesLate = 0 } }
    /// Latest time the screen and the speakers have something for.
    private var videoEnd = -Double.infinity, audioEnd = -Double.infinity
    private var hasVideo = false, hasAudio = false
    private var endOfStream = false
    private var wantsPlay = false
    private var speed: Float = 1
    private(set) var isBuffering = true
    private var stalls = 0
    /// The sound is eased in and out, never cut: at play and pause, and either side of waiting for data.
    /// The volume heard is the chosen one times this.
    private var gain: Float = 1
    private var chosenVolume: Float = 1
    private var fades = 0
    /// A jump waiting for the sound to go down first, and which one is the latest.
    private var queuedJump: (() -> Void)?
    private var jumps = 0
    /// Where that jump goes: the clock already tells it, so a second press counts on from there.
    private var queuedTime: Double?
    /// Data is about to run out: the sound is already going down, before the clock stops.
    private var stallFading = false
    private var loadedOnce = false
    /// Enough to begin with is here, but the next piece of a conversion wouldn't be in time: since when it's waited for.
    private var holdsSince: Double?
    private var pumpScheduled = false
    /// The renderers call back when they want more.
    private var requestsVideo = false, requestsAudio = false

    // Decoded here
    private let softQueue = DispatchQueue(label: "viebview.soft", qos: .userInteractive)
    private static let softKey = "viebview.soft" as CFString
    private var softRunning = false
    /// The decoder at work, as long as it may still hold pictures back.
    private var softNow: SoftVideo?
    /// Decoded up to here.
    private var softEnd = -Double.infinity
    /// The last packets it got, and whether they're to be seen.
    private var softShown: [(pts: Double, hidden: Bool)] = []
    /// Packets since a picture last came out.
    private var softFruitless = 0
    /// Where the clock should start once enough is there.
    private var startAt: Double?
    private var reportedEnd = false
    private var reportedDecodeFailure = false
    private var reportedPictureLost = false

    // Frame by frame
    /// When each frame read so far is shown, in order: a step is exactly one of them, whatever the frame rate.
    private var frameTimes: [Double] = []
    /// The frame it was told to stand on. The picture may still be on its way there.
    private var stepTarget: Double?
    /// Reading again from further back for a step; more steps meanwhile only move the target.
    private var stepSeeking = false
    /// Steps asked for while the film is still coming to a stop.
    private var stepsWaiting = 0

    // Splicing in another source
    private var prepared: Stream?
    private var spliceTarget: Double?
    private var preparing: Input?
    private var oldStop: Double?

    // MARK: Feeder thread only

    private final class Stream {
        let input: Input
        let demuxer: Demuxer
        let choice: Choice
        var video: VideoFormat?
        var audio: AudioDecoder?
        var soft: SoftVideo?
        var subtitles: [Int: SubtitleDecoder] = [:]
        /// Added to the stream's times to get the film's.
        var offset: Double
        var mapped: Bool
        /// Frames and sound before this aren't shown or heard (after a jump, or where another source took over).
        var dropBefore: Double?
        /// Read ahead while waiting to be joined on.
        var early: [(stream: Int, pts: Double, dts: Double, duration: Double, keyframe: Bool, data: Data)] = []
        var firstKeyframe: Double?
        let train: SoundTrain
        /// After a jump: pictures before the first whole one can't be decoded. Counts the ones left out.
        var needsWhole: Int? = 0

        init(input: Input, demuxer: Demuxer, choice: Choice, channels: Int, dialogue: Double) {
            self.input = input; self.demuxer = demuxer; self.choice = choice
            offset = input.startsAt == nil ? input.from - demuxer.startTime : 0
            train = SoundTrain(channels: channels, rate: Engine.rate)
            mapped = input.startsAt == nil
            demuxer.enableOnly(Set([choice.video, choice.audio].compactMap { $0} + choice.subtitles))
            if let v = choice.video { let format = VideoFormat(demuxer.raw(v), soft: input.soft); video = format; if format.codec == .soft { soft = SoftVideo(demuxer, stream: v, fields: demuxer.raw(v).isInterlaced != 0, format: format) } }
            if let a = choice.audio { audio = AudioDecoder(demuxer, stream: a, channels: channels, rate: Engine.rate, dialogue: dialogue) }
            for s in choice.subtitles { subtitles[s] = SubtitleDecoder(demuxer, stream: s) }
        }
    }
    private var current: Stream?
    private var audioFormat: CMAudioFormatDescription?
    var dialogue = 1.0
    /// Evens out loudness from one film or episode to the next.
    let leveler = Leveler()
    /// For the sound as it's read, and once more for what was made ready for a higher speed (that has its level already).
    private let limit = SoundLimit(), quickLimit = SoundLimit()
    /// Remembers where there were voices, to put subtitles in step with them.
    let voices = VoiceMatch()
    /// Somebody else who listens along, with every piece of sound of the film once: samples, frames, channels, rate, and where it is.
    var noted: ((UnsafeBufferPointer<Float>, Int, Int, Int, Double) -> Void)?

    init() {
        channels = Self.outputChannels()
        audio.audioTimePitchAlgorithm = .timeDomain
        sync.addRenderer(audio)
        sync.addRenderer(display.sampleBufferRenderer)
        sync.delaysRateChangeUntilHasSufficientMediaData = false
        display.videoGravity = .resizeAspect
        // Clear around the picture: the views it sits in are black, and the light in the bars shines through from below.
        display.backgroundColor = nil
        display.preventsDisplaySleepDuringVideoPlayback = true
        applyDynamicRange()
        makeAudioFormat()
        NotificationCenter.default.addObserver(forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: audio, queue: nil) { [weak self] note in
            self?.soundWasDropped(from: (note.userInfo?[AVSampleBufferAudioRendererFlushTimeKey] as? NSValue)?.timeValue)
        }
        // Asked for only while there's something to hand over: otherwise the renderers call back without pause.
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "viebView feeder"
        thread.qualityOfService = .userInitiated
        thread.start()
        self.thread = thread
        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.04, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.watch() }
        timer.resume()
        monitor = timer
    }

    func shutdown() {
        cond.withLock {
            stopped = true
            current?.input.source.interrupt(); current?.input.source.cancel()
            preparing?.source.cancel(); prepared?.input.source.cancel()
            cond.broadcast()
        }
        monitor?.cancel()
        renderQueue.async { [display, audio, sync] in
            sync.rate = 0
            display.sampleBufferRenderer.stopRequestingMediaData(); audio.stopRequestingMediaData()
            display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil); audio.flush()
        }
        closeSecond()
    }

    private static func outputChannels() -> Int {
        if UserDefaults.standard.object(forKey: "surround") != nil, !UserDefaults.standard.bool(forKey: "surround") { return 2 }
        #if os(iOS)
        // AirPlay to a receiver, or headphones with spatial audio, take as many as the route has.
        let count = AVAudioSession.sharedInstance().maximumOutputNumberOfChannels
        return count >= 8 ? 8 : count >= 6 ? 6 : 2
        #else
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return 2 }
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 2 }
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, list) == noErr else { return 2 }
        let buffers = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
        let count = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        return count >= 8 ? 8 : count >= 6 ? 6 : 2
        #endif
    }

    private func makeAudioFormat() {
        var asbd = AudioStreamBasicDescription(mSampleRate: Float64(Self.rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 8 ? kAudioChannelLayoutTag_WAVE_7_1 : channels == 6 ? kAudioChannelLayoutTag_WAVE_5_1_A : kAudioChannelLayoutTag_Stereo
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
    }

    // MARK: Controls

    /// Starts over with something new, at a time in the film.
    /// The source being opened by `run(.load)`, before it becomes `current`.
    private var opening: Input?
    /// Asked for while it was still opening: where to begin after all, and with which tracks. There's nothing yet to jump in;
    /// a jump then broke off the opening, and nothing ever came.
    private var openAt: Double?, openWith: Choice?
    /// Call with `cond` held. True: it's still on its way in, and begins there instead.
    private func redirectsLocked(to time: Double) -> Bool {
        if case .load(let input, _)? = pending { pending = .load(input, time) } else if opening != nil { openAt = time } else { return false }
        resetLocked(at: time)
        return true
    }

    /// `clears`: something else than before, so the last picture goes too instead of waiting for the next one.
    func load(_ input: Input, at time: Double, clears: Bool = false) {
        quietThen(to: time) { [self] in cond.withLock {
            generation += 1
            current?.input.source.interrupt()
            // One still opening is done for good: its reads would hold the reader (and the connection) for nothing.
            opening?.source.cancel(); opening = nil; openAt = nil; openWith = nil
            preparing?.source.cancel(); preparing = nil
            prepared?.input.source.cancel(); prepared = nil; spliceTarget = nil; oldStop = nil
            pending = .load(input, time)
            frameTimes = []
            resetLocked(at: time, clears: clears)
            cond.broadcast()
        } }
    }

    /// Nothing plays any more; the picture goes.
    func stop() {
        cond.withLock {
            // A jump still waiting for the sound to go down isn't made after all.
            queuedJump = nil; queuedTime = nil; jumps += 1
            generation += 1
            current?.input.source.interrupt(); current?.input.source.cancel()
            opening?.source.cancel(); opening = nil; openAt = nil; openWith = nil
            preparing?.source.cancel(); preparing = nil
            prepared?.input.source.cancel(); prepared = nil; spliceTarget = nil; oldStop = nil
            pending = .stop
            wantsPlay = false
            resetLocked(at: 0)
            cond.broadcast()
        }
        renderQueue.async { [self] in
            display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            let second = cond.withLock { second }
            second?.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            Self.goBlack([display, second])
        }
    }

    /// Turned on its side in the file: put upright.
    @MainActor func turn(_ degrees: Int) {
        AmbientGlow.turned = degrees
        guard degrees != turned else { return }
        turned = degrees
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for layer in [display, second].compactMap({ $0 }) { Self.turn(layer, degrees) }
        CATransaction.commit()
    }
    private var turned = 0
    private static func turn(_ layer: CALayer, _ degrees: Int) {
        let frame = layer.frame
        // The Mac counts from the bottom: there the other way round is clockwise.
        #if os(macOS)
        let angle = -CGFloat(degrees) * .pi / 180
        #else
        let angle = CGFloat(degrees) * .pi / 180
        #endif
        layer.setAffineTransform(degrees == 0 ? .identity : CGAffineTransform(rotationAngle: angle))
        layer.frame = frame
    }

    // MARK: The same picture a second time

    /// Whether a second picture may be wanted soon.
    func keepVideo(_ on: Bool) { cond.withLock { if on != keepsVideo { keepsVideo = on; if !on { givenVideo = []; givenVideoBytes = 0 } } } }

    /// HDR shown as HDR where the screen can, or made into an ordinary picture by the system itself (Apple's own tone mapping,
    /// as in the TV app), when that's switched off in the settings.
    func applyDynamicRange() {
        let range = Self.dynamicRange
        for layer in [display, second].compactMap({ $0 }) where layer.preferredDynamicRange != range { layer.preferredDynamicRange = range }
    }
    static var dynamicRange: CALayer.DynamicRange {
        if let forced = UserDefaults.standard.string(forKey: "testRange") { return CALayer.DynamicRange(rawValue: forced) }
        return PlaybackPrefs.hdr ? .high : .standard
    }

    /// Another layer showing the same frames at the same moments, by the same clock.
    func openSecond() -> AVSampleBufferDisplayLayer {
        let layer = AVSampleBufferDisplayLayer()
        layer.preferredDynamicRange = Self.dynamicRange
        layer.videoGravity = .resizeAspectFill
        layer.backgroundColor = nil
        layer.preventsDisplaySleepDuringVideoPlayback = false
        if turned != 0 { Self.turn(layer, turned) }
        renderQueue.async { [self] in
            cond.withLock {
                sync.addRenderer(layer.sampleBufferRenderer)
                second = layer
                let now = sync.currentTime().seconds
                secondBegun = !givenVideo.isEmpty
                // What's over already is only decoded, so it doesn't race through it. The frame of now is shown.
                let shown = givenVideo.map { CMSampleBufferGetPresentationTimeStamp($0).seconds }.filter { $0 <= now }.max() ?? now
                for sample in givenVideo { if let copy = Self.copy(sample, hidden: CMSampleBufferGetPresentationTimeStamp(sample).seconds < shown - 0.0005) { layer.sampleBufferRenderer.enqueue(copy) } }
                if AppInfo.isDriven { print("SECOND picture, begun with \(givenVideo.count) frames") }
            }
        }
        return layer
    }
    func closeSecond() {
        renderQueue.async { [self] in
            cond.withLock {
                guard let layer = second else { return }
                second = nil; secondBegun = false
                sync.removeRenderer(layer.sampleBufferRenderer, at: .invalid, completionHandler: nil)
            }
        }
    }

    private static func isWhole(_ sample: CMSampleBuffer) -> Bool {
        guard let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]], let first = all.first else { return true }
        return first[kCMSampleAttachmentKey_NotSync] as? Bool != true
    }
    private static func copy(_ sample: CMSampleBuffer, hidden: Bool) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(), copy: CMSampleBuffer?
        guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr,
              CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr, let copy else { return nil }
        // The copy has its own attachments, so hiding it doesn't hide the other.
        if let from = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]], let first = from.first,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(copy, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            for key in [kCMSampleAttachmentKey_NotSync, kCMSampleAttachmentKey_DoNotDisplay] where first[key] as? Bool == true {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        if hidden { hide(copy) }
        return copy
    }

    // MARK: In the background

    /// iOS takes the decoder away from an app that's put away, and with it the pictures the next ones build on. What was handed over by
    /// then came out as a mess of blocks on the way back, until it was noticed and loaded anew. So nothing is handed over meanwhile.
    func leavesScreen() {
        renderQueue.async { [self] in
            cond.withLock {
                guard current != nil, !isAway else { return }
                isAway = true
                requestsVideo = false
                display.sampleBufferRenderer.stopRequestingMediaData()
                display.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
                if AppInfo.isDriven { print("AWAY with \(givenVideo.count) frames, \(givenVideoBytes >> 10) KB") }
            }
        }
    }
    /// Begins again at the last whole picture before now, from memory. Everything up to now is only decoded. False: it has to be loaded.
    func returnsToScreen(_ done: @escaping @MainActor (Bool) -> Void) {
        renderQueue.async { [self] in
            let there = cond.withLock {
                guard isAway else { return true }
                isAway = false
                defer { schedulePumpLocked() }
                // On its way somewhere else already.
                guard current != nil, pending == nil, !videoQueue.isEmpty || !givenVideo.isEmpty else { return pending != nil || isBuffering }
                guard let first = givenVideo.first, Self.isWhole(first) else { return videoQueue.first.map(Self.isWhole) ?? false }
                let renderer = display.sampleBufferRenderer
                renderer.flush(removingDisplayedImage: false, completionHandler: nil)
                reportedPictureLost = false
                let now = startAt ?? sync.currentTime().seconds
                let shown = givenVideo.filter { !Self.isHidden($0) }.map { CMSampleBufferGetPresentationTimeStamp($0).seconds }.filter { $0 <= now + 0.0005 }.max() ?? now
                for sample in givenVideo {
                    let early = CMSampleBufferGetPresentationTimeStamp(sample).seconds < shown - 0.0005
                    // One from the own decoder is finished: no use showing it late.
                    if early, CMSampleBufferGetImageBuffer(sample) != nil { continue }
                    if let copy = Self.copy(sample, hidden: early) { renderer.enqueue(copy) }
                }
                if AppInfo.isDriven { print(String(format: "BACK at %.2f with %d frames from %.2f", now, givenVideo.count, CMSampleBufferGetPresentationTimeStamp(first).seconds)) }
                return true
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(there) } }
        }
    }

    /// Call with `cond` held, for each frame handed to the screen.
    private func giveSecondLocked(_ sample: CMSampleBuffer) {
        guard keepsVideo || second != nil else { return }
        let whole = Self.isWhole(sample)
        if keepsVideo, whole || !givenVideo.isEmpty {
            givenVideo.append(sample)
            givenVideoBytes += CMSampleBufferGetTotalSampleSize(sample)
            if whole {
                let now = sync.currentTime().seconds
                if let keep = givenVideo.lastIndex(where: { CMSampleBufferGetPresentationTimeStamp($0).seconds <= now && Self.isWhole($0) }), keep > 0 {
                    givenVideoBytes -= givenVideo[..<keep].reduce(0) { $0 + CMSampleBufferGetTotalSampleSize($1) }
                    givenVideo.removeFirst(keep)
                }
            }
            // A film with whole pictures very far apart: then the second one waits for the next.
            if givenVideoBytes > 300 << 20 { givenVideo = []; givenVideoBytes = 0 }
        }
        guard let second else { return }
        if second.sampleBufferRenderer.status == .failed || second.sampleBufferRenderer.requiresFlushToResumeDecoding { second.sampleBufferRenderer.flush(); secondBegun = false }
        if whole { secondBegun = true }
        if secondBegun, let copy = Self.copy(sample, hidden: false) { second.sampleBufferRenderer.enqueue(copy) }
    }

    /// To an exact time. Only for the original file: a conversion is started anew instead.
    func seek(to time: Double) {
        quietThen(to: time) { [self] in
            cond.withLock {
                if redirectsLocked(to: time) { return }
                generation += 1
                // What was to take over was asked for from another place: waited for, nothing ever came.
                if let other = preparing ?? prepared?.input {
                    other.source.cancel()
                    preparing = nil; prepared = nil; spliceTarget = nil; oldStop = nil
                    report(.failed(other.id, "a jump came first", decoding: false))
                }
                current?.input.source.interrupt()
                pending = .seek(time)
                resetLocked(at: time)
                cond.broadcast()
            }
        }
    }

    /// While sound is playing, a jump (in the film, or to another one) first takes it down in a few hundredths of a second
    /// instead of cutting it off mid-word; it comes back up softly where the jump lands. Jumps in quick succession: only the last.
    private func quietThen(to time: Double, _ work: @escaping () -> Void) {
        cond.lock()
        jumps += 1
        let token = jumps
        guard sync.rate != 0, gain > 0.05, !isBuffering else {
            queuedJump = nil; queuedTime = nil
            cond.unlock()
            work()
            return
        }
        queuedJump = work
        queuedTime = time
        fadeLocked(to: 0, over: 0.08)
        cond.unlock()
        renderQueue.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            guard let self else { return }
            let run: (() -> Void)? = self.cond.withLock {
                guard token == self.jumps, let queued = self.queuedJump else { return nil }
                self.queuedJump = nil; self.queuedTime = nil
                return queued
            }
            run?()
        }
    }

    /// Another audio track or other subtitles: read again from where we are.
    /// Like a jump, the sound first goes down softly and comes back up in the new language, instead of cutting mid-word.
    func reselect(_ choice: Choice) {
        let now = currentTime
        quietThen(to: now) { [self] in
            // On from where the sound went quiet, not from when it was asked.
            let at = currentTime
            cond.withLock {
                if redirectsLocked(to: at) { openWith = choice; return }
                generation += 1
                current?.input.source.interrupt()
                pending = .reselect(choice)
                resetLocked(at: at)
                cond.broadcast()
            }
        }
    }

    private static func goBlack(_ layers: [AVSampleBufferDisplayLayer?]) {
        for case let layer? in layers { if let black = black() { layer.sampleBufferRenderer.enqueue(black) } }
    }
    /// So small that no film is mistaken for it.
    private static let blackSize = 16
    private static func black() -> CMSampleBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, blackSize, blackSize, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let made, CVPixelBufferLockBaseAddress(made, []) == kCVReturnSuccess else { return nil }
        if let base = CVPixelBufferGetBaseAddress(made) {
            var black: UInt32 = 0xFF00_0000
            memset_pattern4(base, &black, CVPixelBufferGetDataSize(made))
        }
        CVPixelBufferUnlockBaseAddress(made, [])
        guard let sample = sample(SoftVideo.Frame(buffer: made, pts: 0, duration: 0)) else { return nil }
        if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] { all.first?[kCMSampleAttachmentKey_DisplayImmediately] = true }
        return sample
    }
    /// Whether a picture of the film is up, not the black one between two.
    var showsPicture: Bool { display.sampleBufferRenderer.displayedPixelBuffer().map { CVPixelBufferGetWidth($0) > Self.blackSize } ?? false }

    private func resetLocked(at time: Double, clears: Bool = false) {
        videoQueue = []; audioQueue = []; givenAudio = []; quick = nil; videoQueuedBytes = 0
        givenVideo = []; givenVideoBytes = 0; secondBegun = false
        stepTarget = nil; stepSeeking = false; stepsWaiting = 0
        videoEnd = -.infinity; audioEnd = -.infinity; softEnd = -.infinity; softShown = []
        endOfStream = false; reportedEnd = false; reportedPictureLost = false; reportedDecodeFailure = false
        startAt = time
        setBuffering(true)
        watchCloselyLocked(true)
        renderQueue.async { [display, audio, sync, second] in
            sync.setRate(0, time: CMTime(seconds: time, preferredTimescale: 90000))
            display.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
            second?.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
            // Asked to take the picture away, the renderer still brings one that was on its way: the end of the last film stood
            // there until the next one's first picture was decoded. A black one of its own takes its place for certain.
            if clears { Self.goBlack([display, second]) }
            audio.flush()
        }
    }

    /// Joins another source on at about `time`, while this one plays on.
    func splice(_ input: Input, at time: Double) {
        cond.withLock {
            preparing?.source.cancel()
            prepared?.input.source.cancel(); prepared = nil
            preparing = input
            spliceTarget = time
            // Read to its end already: the new one goes on from there. So does one that takes the place of another on its way.
            if endOfStream, !reportedEnd { oldStop = max(videoEnd, audioEnd); endOfStream = false }
            cond.broadcast()
        }
        let generation = cond.withLock { self.generation }
        Thread.detachNewThread { [weak self] in self?.prepare(input, at: time, generation: generation) }
    }

    func cancelSplice() {
        cond.withLock {
            preparing?.source.cancel(); preparing = nil
            prepared?.input.source.cancel(); prepared = nil
            spliceTarget = nil; cutShort = oldStop != nil; oldStop = nil
            cond.broadcast()
        }
    }
    /// Still opening what it was given, with nothing to play yet.
    var isOpening: Bool { cond.withLock { current == nil || pending != nil } }
    /// The other source is open and waits for this one to end.
    var isPrepared: Bool { cond.withLock { prepared != nil } }
    private var cutShort = false
    /// The other source didn't come, and this one had already stopped for it: it has to be read again from where it is.
    var wasCutShort: Bool { cond.withLock { let was = cutShort; cutShort = false; return was } }
    var isSplicing: Bool { cond.withLock { preparing != nil || prepared != nil } }

    /// Stands still on the frame so many further on, or back. One further on it's there already and only the clock moves;
    /// back, it's read again from the last whole picture before it (only from the original file).
    func step(_ frames: Int) {
        cond.lock()
        defer { cond.unlock() }
        guard current != nil, hasVideo else { return }
        wantsPlay = false
        if sync.rate != 0, stepTarget == nil {
            // The sound goes down first, quickly; then all the steps asked for by then at once.
            stepsWaiting += frames
            guard stepsWaiting == frames else { return }
            stopsBy = CACurrentMediaTime() + 0.2
            fadeLocked(to: 0, over: 0.05) { [weak self] in
                guard let self else { return }
                self.sync.rate = 0
                let all = self.cond.withLock { let all = self.wantsPlay ? 0 : self.stepsWaiting; self.stepsWaiting = 0; return all }
                if all != 0 { self.step(all) }
            }
            return
        }
        let shown = stepTarget ?? startAt ?? sync.currentTime().seconds
        var target = max(0, frameTimeLocked(frames, from: shown))
        if frames > 0, endOfStream, let last = frameTimes.last { target = min(target, max(last, shown)) }
        let original = current?.input.startsAt == nil
        if !isBuffering, !stepSeeking, target >= sync.currentTime().seconds - 0.0001, target < videoEnd - 0.001 {
            stepTarget = target
            // With the clock standing still nothing more is decoded, and after a few steps the picture stayed where it was. So it ticks for a moment, and twice more in case that came too early.
            let at = CMTime(seconds: target + 0.0002, preferredTimescale: 90000)
            for (rate, wait) in [(Float(0.001), 0.0), (0, 0.012), (0.001, 0.06), (0, 0.072), (0.001, 0.15), (0, 0.162)] {
                renderQueue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self else { return }
                    self.cond.withLock { if self.stepTarget == target, !self.stepSeeking { self.sync.setRate(rate, time: at) } }
                }
            }
        } else if original {
            if stepSeeking { stepTarget = target } else { stepSeekLocked(to: target) }
        }
    }

    private func stepSeekLocked(to target: Double) {
        generation += 1
        current?.input.source.interrupt()
        pending = .seek(target)
        resetLocked(at: target)
        stepTarget = target
        stepSeeking = true
        cond.broadcast()
    }

    /// Where a step so many frames on (or back) goes.
    func frameTime(_ frames: Int) -> Double {
        let now = currentTime
        return cond.withLock { max(0, frameTimeLocked(frames, from: now)) }
    }

    private func frameTimeLocked(_ frames: Int, from start: Double) -> Double {
        /// The last frame shown at that time.
        func index(_ t: Double) -> Int { var low = 0, high = frameTimes.count; while low < high { let mid = (low + high) / 2; if frameTimes[mid] <= t + 0.0006 { low = mid + 1 } else { high = mid } }; return low - 1 }
        let here = index(start), way = frames < 0 ? -1 : 1
        // For where nothing has been read yet: as far apart as the ones around here.
        let around = zip(frameTimes[max(0, here - 12)..<min(frameTimes.count, max(0, here) + 12)], frameTimes[max(0, here - 12)..<min(frameTimes.count, max(0, here) + 12)].dropFirst()).map { $1 - $0 }.filter { $0 < 0.25 }.sorted()
        let gap = around.isEmpty ? 1.0 / 24 : around[around.count / 2]
        var t = here >= 0 && start - frameTimes[here] < 0.25 ? frameTimes[here] : start, known = true
        for _ in 0..<abs(frames) {
            let next = index(t) + way
            if known, frameTimes.indices.contains(next), abs(frameTimes[next] - t) < 0.25 { t = frameTimes[next] } else { t += gap * Double(way); known = false }
        }
        // Worked out, not known: a little into the frame, so rounding doesn't end up on the one before.
        return known ? t : t + gap * 0.3
    }

    private func noteFrameLocked(_ t: Double) {
        var low = 0, high = frameTimes.count
        while low < high { let mid = (low + high) / 2; if frameTimes[mid] < t - 0.0005 { low = mid + 1 } else { high = mid } }
        if low < frameTimes.count, abs(frameTimes[low] - t) <= 0.0005 { return }
        frameTimes.insert(t, at: low)
        // A few minutes' worth, around where it's being read.
        if frameTimes.count > 9000 { if low > 4500 { frameTimes.removeFirst(2000) } else { frameTimes.removeLast(2000) } }
    }

    func play() {
        cond.withLock {
            // Steps further back than where it's reading now: from there.
            if stepSeeking, let target = stepTarget, let startAt, abs(target - startAt) > 0.0005 { stepSeekLocked(to: target) }
            stepTarget = nil; stepSeeking = false; stepsWaiting = 0
            wantsPlay = true; watchCloselyLocked(true); applyRateLocked()
        }
    }
    /// `atOnce`: silent this instant instead of easing out.
    func pause(atOnce: Bool = false, over seconds: Double? = nil) { cond.withLock { wantsPlay = false; if atOnce { setGainLocked(0) }; if let seconds { stopFade = seconds }; applyRateLocked() } }

    /// Takes the sound to `target` (of the chosen volume) over a moment, eased, then calls `done`. Call with `cond` held.
    private func fadeLocked(to target: Float, over seconds: Double, done: (() -> Void)? = nil) {
        fades += 1
        let token = fades, from = gain
        // By the clock, not by counting steps: each comes a little late, and together they made every fade longer than meant.
        let start = CACurrentMediaTime()
        func step() {
            cond.lock()
            guard token == fades else { cond.unlock(); return }
            let t = Float(min(1, (CACurrentMediaTime() - start) / max(seconds, 0.001)))
            // Even to the ear, which hears the square of it: straight down, all of the fall was heard in the last moment.
            let level = from.squareRoot() + (target.squareRoot() - from.squareRoot()) * t * t * (3 - 2 * t)
            gain = t >= 1 ? target : level * level
            applyVolumeLocked()
            cond.unlock()
            if t < 1 { renderQueue.asyncAfter(deadline: .now() + .milliseconds(7), qos: .userInteractive, flags: .enforceQoS) { step() } } else { done?() }
        }
        renderQueue.async { step() }
    }

    /// Straight to a level, ending any fade. Call with `cond` held.
    private func setGainLocked(_ value: Float) {
        fades += 1
        gain = value
        applyVolumeLocked()
    }
    var rate: Float {
        get { cond.withLock { speed } }
        set {
            cond.withLock {
                guard newValue != speed else { return }
                speed = newValue
                guard max(1, newValue) != soundSpeed else { return applyRateLocked() }
                // The sound is made ready anew for this speed: down, the change, and up again. Of several presses only the last counts.
                speedChanges += 1
                let change = speedChanges, playing = sync.rate != 0 && gain > 0.05
                if playing { fadeLocked(to: 0, over: 0.06) }
                renderQueue.asyncAfter(deadline: .now() + (playing ? 0.07 : 0)) { [weak self] in
                    guard let self else { return }
                    self.cond.withLock { if change == self.speedChanges { self.changeSoundSpeedLocked() } }
                }
            }
        }
    }

    /// Call on the render queue.
    private func changeSoundSpeedLocked() {
        soundSpeed = max(1, speed)
        giveSoundAgainLocked(from: sync.currentTime().seconds)
        // Faster, it's been made ready already and only runs like a tape. Slower, the system keeps the pitch.
        audio.audioTimePitchAlgorithm = soundSpeed > 1 ? .varispeed : .timeDomain
        if sync.rate != 0 { setGainLocked(0) }
        applyRateLocked()
    }
    /// Where the volume is going; what's heard glides there.
    var volume: Float {
        get { cond.withLock { volumeGoal } }
        set { cond.withLock { volumeGoal = newValue; glideVolumeLocked() } }
    }
    /// Muting and unmuting glide too, only quicker: the sound dips away rather than being cut.
    var muted: Bool {
        get { cond.withLock { muteGoal } }
        set { cond.withLock { muteGoal = newValue; if !newValue { audio.isMuted = false }; glideVolumeLocked() } }
    }
    private var volumeGoal: Float = 1, muteGoal = false, unmuted: Float = 1, glides = 0
    private func applyVolumeLocked() { audio.volume = chosenVolume * gain * unmuted }
    /// A jump in volume, from a click somewhere along the bar, is heard as a short slide; while dragging, each step is small anyway.
    private func glideVolumeLocked() {
        glides += 1
        let token = glides, fromVolume = chosenVolume, fromMute = unmuted, toMute: Float = muteGoal ? 0 : 1
        // Nothing heard: no need to wait.
        let seconds = sync.rate == 0 ? 0.001 : abs(fromMute - toMute) > 0.01 ? 0.14 : 0.12
        let start = CACurrentMediaTime()
        func step() {
            cond.lock()
            guard token == glides else { cond.unlock(); return }
            let t = Float(min(1, (CACurrentMediaTime() - start) / seconds)), eased = t * t * (3 - 2 * t)
            // Even to the ear, which hears the square of it.
            func between(_ a: Float, _ b: Float) -> Float { let s = a.squareRoot() + (b.squareRoot() - a.squareRoot()) * eased; return s * s }
            chosenVolume = t >= 1 ? volumeGoal : between(fromVolume, volumeGoal)
            unmuted = t >= 1 ? toMute : between(fromMute, toMute)
            applyVolumeLocked()
            if AppInfo.isDriven, UserDefaults.standard.bool(forKey: "showsVolume") { print(String(format: "VOLUME %.3f chosen %.3f unmuted %.3f", CACurrentMediaTime().truncatingRemainder(dividingBy: 100), chosenVolume, unmuted)) }
            if t >= 1, muteGoal { audio.isMuted = true }
            cond.unlock()
            if t < 1 { renderQueue.asyncAfter(deadline: .now() + .milliseconds(7), qos: .userInteractive, flags: .enforceQoS) { step() } }
        }
        renderQueue.async { step() }
    }

    /// How long the sound takes to go the next time it stops.
    private var stopFade = 0.12
    /// Whether the clock should be running, from what was asked for last.
    private var shouldRunLocked: Bool { wantsPlay && !isBuffering }
    /// By when a stop is over at the latest, and since when the clock has stood still though it should run.
    private var stopsBy = 0.0, idleSince: Double?, nudges = 0
    /// Call on the render queue. Whatever became of the fade before it: asked to stop, the clock stops.
    private func stopClock() {
        cond.withLock { if !shouldRunLocked, stepTarget == nil, sync.rate != 0 { sync.rate = 0 } }
    }

    private func applyRateLocked() {
        if shouldRunLocked {
            // Starting: from silence, rising quickly. Only a change of speed: as it was.
            if sync.rate == 0 { setGainLocked(0) }
            // Decided there and then: paused again before its turn came, it must not start after all.
            renderQueue.async { [weak self] in
                guard let self else { return }
                cond.withLock { if self.shouldRunLocked, self.sync.rate != self.speed { self.sync.rate = self.speed } }
            }
            // Not while a jump waits for the sound to go down: it would bring back what's about to be left.
            if gain < 1, queuedJump == nil { fadeLocked(to: 1, over: 0.22) }
        } else if sync.rate != 0 {
            // Stopping: the sound goes down, as quickly as it can without a click, then the clock stops (unless playing was asked for again meanwhile).
            let asked = CACurrentMediaTime()
            let over = stopFade
            stopFade = 0.12
            stopsBy = asked + over + 0.1
            fadeLocked(to: 0, over: over) { [weak self] in
                if AppInfo.isDriven { print(String(format: "STOPPED %.0f ms after asked", (CACurrentMediaTime() - asked) * 1000)) }
                self?.stopClock()
            }
            // Another fade may take that one's place, and then its end never came: the film played on with everything saying it was paused.
            renderQueue.asyncAfter(deadline: .now() + over + 0.1) { [weak self] in
                guard let self, cond.withLock({ self.stopsBy <= CACurrentMediaTime() + 0.02 }) else { return }
                stopClock()
            }
        }
    }

    var currentTime: Double {
        if let queued = cond.withLock({ queuedTime ?? stepTarget }) { return queued }
        let t = sync.currentTime().seconds
        return t.isFinite ? t : cond.withLock { startAt ?? 0 }
    }
    /// Seconds ready beyond the current time, in memory.
    var readyAhead: Double { let now = currentTime; return cond.withLock { max(0, availableEnd - now) } }

    private var availableEnd: Double {
        switch (hasVideo, hasAudio) {
        // At the end one of them is often shorter: the film goes on to the end of the other. In the middle too, one can have a hole
        // (or stop for good): then the clock doesn't wait for what isn't in the file.
        case (true, true): endOfStream ? max(videoEnd, audioEnd) : min(end(videoEnd), end(audioEnd))
        case (true, false): videoEnd
        case (false, true): audioEnd
        default: -.infinity
        }
    }

    /// How far a track counts as there: read this far past it, nothing more of it can be expected before that.
    private func end(_ track: Double) -> Double { max(track, max(videoEnd, audioEnd) - 8) }

    // MARK: The clock waits for data

    private func setBuffering(_ on: Bool) {
        holdsSince = nil
        guard isBuffering != on else { return }
        isBuffering = on
        let handler = events
        DispatchQueue.main.async { MainActor.assumeIsolated { handler?(.buffering(on)) } }
    }

    /// Whether the clock can start. A conversion comes in pieces of a few seconds: begun with only one there and the next too late, the
    /// picture would stop again right away. So on a slow line it begins a moment later, and after a stop as soon as the next is sure to be in time.
    private func hasEnoughLocked(_ ahead: Double, needed: Double, fast: Double) -> Bool {
        guard !stepSeeking, wantsPlay, ahead > 0, let supply = (current?.input.source as? HLSStream.Reader)?.supply else { return ahead >= needed }
        let lasts = max(ahead, supply.here) / fast
        if ahead < needed { return ahead >= 2 * fast && supply.next < lasts - 1 }
        guard supply.next > lasts - 0.4 else { return true }
        let now = CACurrentMediaTime(), since = holdsSince ?? now
        holdsSince = since
        return now - since > 2.5
    }

    /// Every few hundredths of a second: stop the clock before it runs past what's there, start it once enough is in.
    private func watchCloselyLocked(_ close: Bool) {
        guard close != watchesClosely else { return }
        watchesClosely = close
        if close { monitor?.schedule(deadline: .now() + 0.01, repeating: 0.04, leeway: .milliseconds(5)) }
        else { monitor?.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(200)) }
    }

    private func watch() {
        let now = sync.currentTime().seconds
        cond.lock()
        defer { cond.unlock() }
        watchCloselyLocked(pending != nil || (current != nil && (wantsPlay || isBuffering || stallFading)))
        let renderer = display.sampleBufferRenderer
        let interrupted = renderer.status == .failed && (renderer.error as? NSError)?.code == -11847 // AVErrorOperationInterrupted, which the Mac has no name for
        if isAway { schedulePumpLocked() }
        if isAway {} else if interrupted || renderer.requiresFlushToResumeDecoding {
            if !reportedPictureLost, current != nil {
                reportedPictureLost = true
                let handler = events
                DispatchQueue.main.async { MainActor.assumeIsolated { handler?(.pictureLost) } }
            }
        } else if renderer.status == .failed, !reportedDecodeFailure, let id = current?.input.id {
            reportedDecodeFailure = true
            let reason = display.sampleBufferRenderer.error?.localizedDescription ?? L("The video can’t be decoded.")
            let handler = events
            DispatchQueue.main.async { MainActor.assumeIsolated { handler?(.failed(id, reason, decoding: true)) } }
        }
        keepsWordLocked()
        guard pending == nil, current != nil else { return }
        let ahead = availableEnd - (startAt ?? now)
        if isBuffering {
            // In seconds of film: faster, the same wait in real time needs more of it.
            let fast = Double(max(1, speed))
            // Only to look at one frame, that one is enough.
            let needed = stepSeeking ? 0.1 : loadedOnce ? min((1.5 + Double(stalls) * 2) * fast, 12 * fast) : 0.6 * fast
            if endOfStream || hasEnoughLocked(ahead, needed: needed, fast: fast), softIsReadyLocked(for: startAt ?? now) {
                let start = startAt ?? now
                startAt = nil
                loadedOnce = true
                setBuffering(false)
                let rate: Float = wantsPlay ? speed : 0
                stallFading = false
                setGainLocked(0)
                sync.setRate(rate, time: CMTime(seconds: start, preferredTimescale: 90000))
                if rate > 0 { fadeLocked(to: 1, over: 0.3) }
                if stepSeeking {
                    stepSeeking = false
                    // Stepped on meanwhile.
                    if let target = stepTarget, abs(target - start) > 0.0005 { stepSeekLocked(to: target) }
                }
            }
        } else if !endOfStream, availableEnd - now < 0.08, wantsPlay {
            stalls += 1
            startAt = now
            stallFading = false
            setBuffering(true)
            setGainLocked(0)
            sync.rate = 0
        } else if !endOfStream, wantsPlay, !stallFading, availableEnd - now < 0.08 + 0.22 * Double(speed) {
            // About to run dry: the sound eases out over what's left, so the stop isn't a cut.
            stallFading = true
            fadeLocked(to: 0, over: 0.2)
        } else if stallFading, availableEnd - now > 0.8 || !wantsPlay {
            // It came in time after all. Paused meanwhile, the sound is on its way down for that, and stays there.
            stallFading = false
            if wantsPlay { fadeLocked(to: 1, over: 0.25) }
        } else if endOfStream, !reportedEnd, wantsPlay, stepTarget == nil, videoQueue.isEmpty, audioQueue.isEmpty, now >= availableEnd - 0.05 {
            reportedEnd = true
            let handler = events
            DispatchQueue.main.async { MainActor.assumeIsolated { handler?(.ended) } }
        }
        startSoftLocked()
        // Waiting for the old source to finish its part while the new one is ready: if the old one has run dry, join now. Before it stops,
        // if the new one has what comes next.
        if let next = prepared, oldStop == nil, isBuffering ? ahead < 0.5 : ahead < 1.2 * Double(max(1, speed)) && (next.firstKeyframe ?? .infinity) <= min(videoEnd, audioEnd) + 0.05 {
            oldStop = max(videoEnd, audioEnd, now)
            // It may be waiting for bytes that aren't wanted any more.
            current?.input.source.interrupt()
            cond.broadcast()
        }
    }

    /// The clock does what was asked for last, whatever got in between: a stop that got lost is made up for, and so is a start.
    /// Call on the render queue with `cond` held.
    private func keepsWordLocked() {
        let clock = CACurrentMediaTime()
        // The sound's own machinery gave up (another output, the system's sound server restarted): emptied, it takes sound again.
        if audio.status == .failed, clock - soundFixedAt > 3 {
            soundFixedAt = clock
            if AppInfo.isDriven { print("SOUND failed: \(audio.error?.localizedDescription ?? "?")") }
            giveSoundAgainLocked(from: startAt ?? sync.currentTime().seconds)
        }
        guard current != nil, pending == nil, stepTarget == nil, queuedJump == nil else { idleSince = nil; return }
        if !shouldRunLocked {
            idleSince = nil
            if sync.rate != 0, !wantsPlay, clock > stopsBy {
                if AppInfo.isDriven { print("CLOCK ran on though paused: stopped") }
                sync.rate = 0
            }
        } else if sync.rate == 0 {
            guard let since = idleSince else { idleSince = clock; return }
            // A few times, further and further apart: the system may have its reasons (a call).
            guard clock - since > 0.3 * Double(1 << min(nudges, 5)) else { return }
            idleSince = nil; nudges += 1
            if AppInfo.isDriven { print("CLOCK stood though playing: started") }
            sync.rate = speed
            fadeLocked(to: 1, over: 0.22)
        } else { idleSince = nil; nudges = 0 }
    }
    private var soundFixedAt = 0.0
    /// Whether it was told to play, for whoever has to agree with it.
    var isAskedToPlay: Bool { cond.withLock { wantsPlay } }
    /// For the development checks: as if a stop had got lost on the way.
    func runOnForTesting() { renderQueue.async { [self] in cond.withLock { fades += 1; sync.rate = speed } } }

    // MARK: Handing samples over

    /// Other headphones, or none: the system may throw away the sound it was given for the old ones, up to half a minute of it.
    /// It's given again from where it's needed, or the film would go on without a sound until new one came.
    func dropSoundForTesting() {
        renderQueue.async { [audio] in audio.flush(); NotificationCenter.default.post(name: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: audio) }
    }
    private func soundWasDropped(from time: CMTime?) {
        renderQueue.async { [self] in
            cond.withLock {
                let from = time.map(\.seconds).flatMap { $0.isFinite ? $0 : nil } ?? sync.currentTime().seconds
                giveSoundAgainLocked(from: from)
            }
        }
    }
    /// Throws away what the renderer has and hands it over once more. Call on the render queue.
    private func giveSoundAgainLocked(from: Double) {
        let again = givenAudio.filter { CMSampleBufferGetPresentationTimeStamp($0).seconds + CMSampleBufferGetDuration($0).seconds > from }
        audio.flush()
        givenAudio = []; quick = nil
        audioQueue = again + audioQueue
        if AppInfo.isDriven { print(String(format: "SOUND given again from %.2f for %g×: %d pieces, %.1f s", from, soundSpeed, again.count, again.reduce(0) { $0 + CMSampleBufferGetDuration($1).seconds })) }
        schedulePumpLocked()
    }

    /// Hands one piece of sound over, as it is or made ready for a higher speed.
    private func giveLocked(_ sample: CMSampleBuffer) {
        givenAudio.append(sample)
        guard soundSpeed > 1 else { handOver(sample); return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        // Not where the last one ended (another source, or a hole in the film's sound): that's the end of one and the start of another.
        if let expected = quick?.expected, abs(expected - time) > 0.002 { finishQuickLocked() }
        if quick == nil { quick = QuickSpeech(rate: Double(soundSpeed), channels: channels, sampleRate: Double(Self.rate)) }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var length = 0, bytes: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &bytes) == noErr, let bytes else { return }
        let ready = bytes.withMemoryRebound(to: Float.self, capacity: length / 4) { quick?.feed(UnsafeBufferPointer(start: $0, count: length / 4), at: time) }
        if let ready { enqueueLocked(ready) }
    }
    private func enqueueLocked(_ ready: (sound: [Float], time: Double)) {
        if let sample = ready.sound.withUnsafeBufferPointer({ audioSample($0, frames: ready.sound.count / channels, pts: ready.time, limit: quickLimit, gain: 1) }) { handOver(sample) }
    }
    private func handOver(_ sample: CMSampleBuffer) {
        audio.enqueue(sample)
        // Test runs can keep what the speakers are given: the time, the number of frames, then the sound.
        guard AppInfo.isDriven, let file = Self.soundLog, let data = try? CMSampleBufferGetDataBuffer(sample)?.dataBytes() else { return }
        withUnsafeBytes(of: CMSampleBufferGetPresentationTimeStamp(sample).seconds) { file.write(Data($0)) }
        withUnsafeBytes(of: (Float(soundSpeed), Int32(CMSampleBufferGetNumSamples(sample)))) { file.write(Data($0)) }
        file.write(data)
    }
    private static let soundLog: FileHandle? = AppInfo.environment["VIEBVIEW_SOUNDLOG"].flatMap { FileManager.default.createFile(atPath: $0, contents: nil) ? FileHandle(forWritingAtPath: $0) : nil }
    private func finishQuickLocked() {
        if let rest = quick?.finish() { enqueueLocked(rest) }
        quick = nil
    }

    private func pump() {
        cond.lock()
        pumpScheduled = false
        let renderer = display.sampleBufferRenderer
        startSoftLocked()
        // Only heard: the pictures go by unseen, but the last ones are kept for the way back.
        func isWanted() -> Bool { isAway ? sync.rate != 0 && videoQueue.first.map { CMSampleBufferGetPresentationTimeStamp($0).seconds < sync.currentTime().seconds + 2 } ?? false : renderer.isReadyForMoreMediaData }
        while !softIsNextLocked, !videoQueue.isEmpty, isWanted() {
            let sample = videoQueue.removeFirst()
            videoQueuedBytes -= CMSampleBufferGetTotalSampleSize(sample)
            framesGiven += 1
            if sync.rate > 0, !isAway, CMSampleBufferGetPresentationTimeStamp(sample).seconds < sync.currentTime().seconds - 0.05 { framesLate += 1 }
            if !isAway { renderer.enqueue(sample) }
            giveSecondLocked(sample)
        }
        var handed = 0.0
        while audio.isReadyForMoreMediaData, !audioQueue.isEmpty {
            // Making it ready takes a moment: a few seconds at a time, so nothing else has to wait for it.
            if soundSpeed > 1, handed > 3 { schedulePumpLocked(); break }
            let sample = audioQueue.removeFirst()
            handed += CMSampleBufferGetDuration(sample).seconds
            giveLocked(sample)
        }
        if endOfStream, audioQueue.isEmpty, quick != nil { finishQuickLocked() }
        // What was heard already needn't be kept.
        if givenAudio.count > 64 {
            let now = sync.currentTime().seconds
            if let keep = givenAudio.firstIndex(where: { CMSampleBufferGetPresentationTimeStamp($0).seconds + CMSampleBufferGetDuration($0).seconds > now - 0.5 }), keep > 32 { givenAudio.removeFirst(keep) }
        }
        // Nothing left to give: stop asking until there is.
        if requestsVideo, videoQueue.isEmpty || softIsNextLocked || isAway { requestsVideo = false; renderer.stopRequestingMediaData() }
        if requestsAudio, audioQueue.isEmpty { requestsAudio = false; audio.stopRequestingMediaData() }
        cond.broadcast()
        cond.unlock()
    }

    private func schedulePumpLocked() {
        if !requestsVideo, !videoQueue.isEmpty, !softIsNextLocked, !isAway {
            requestsVideo = true
            display.sampleBufferRenderer.requestMediaDataWhenReady(on: renderQueue) { [weak self] in self?.pump() }
        }
        if !requestsAudio, !audioQueue.isEmpty {
            requestsAudio = true
            audio.requestMediaDataWhenReady(on: renderQueue) { [weak self] in self?.pump() }
        }
        guard !pumpScheduled else { return }
        pumpScheduled = true
        renderQueue.async { [weak self] in self?.pump() }
    }

    // MARK: Decoding here

    private static func soft(_ sample: CMSampleBuffer) -> SoftVideo? { CMGetAttachment(sample, key: softKey, attachmentModeOut: nil) as? SoftVideo }

    /// The next picture to be handed over has to come out of the own decoder first.
    private var softIsNextLocked: Bool { softNow != nil || videoQueue.first.flatMap(Self.soft) != nil }

    private func softIsReadyLocked(for time: Double) -> Bool {
        guard softIsNextLocked, reportedDecodeFailure == false else { return true }
        return softEnd > time + 0.04 || (endOfStream && videoQueue.isEmpty)
    }

    /// Pictures are large: only those of the next moment are decoded, the rest waits packed as it came.
    private var softHasWorkLocked: Bool {
        guard !stopped else { return false }
        guard let first = videoQueue.first else { return softNow != nil && endOfStream }
        guard let soft = Self.soft(first) else { return softNow != nil }
        if let softNow, softNow !== soft { return true }
        let now = startAt ?? sync.currentTime().seconds
        let size = CMVideoFormatDescriptionGetDimensions(CMSampleBufferGetFormatDescription(first)!)
        return softEnd < now + (Int(size.width) * Int(size.height) > 2_400_000 ? 0.3 : 0.6) * Double(max(1, speed))
    }

    private func startSoftLocked() {
        guard !softRunning, softHasWorkLocked else { return }
        softRunning = true
        softQueue.async { [weak self] in self?.runSoft() }
    }

    private func runSoft() {
        while true {
            cond.lock()
            guard softHasWorkLocked else {
                softRunning = false
                // What comes after it goes the usual way.
                if !videoQueue.isEmpty, !softIsNextLocked { schedulePumpLocked() }
                cond.unlock()
                return
            }
            let generation = generation
            var frames: [SoftVideo.Frame]
            if let first = videoQueue.first, let soft = Self.soft(first), softNow == nil || softNow === soft {
                videoQueue.removeFirst()
                videoQueuedBytes -= CMSampleBufferGetTotalSampleSize(first)
                softNow = soft
                softShown.append((CMSampleBufferGetPresentationTimeStamp(first).seconds, Self.isHidden(first)))
                if softShown.count > 80 { softShown.removeFirst(16) }
                softFruitless += 1
                cond.unlock()
                if soft.generation != generation { soft.flush(); soft.generation = generation }
                frames = soft.decode(first)
            } else if let soft = softNow {
                softNow = nil
                cond.unlock()
                frames = soft.generation == generation ? soft.drain() : []
                soft.generation = -1
            } else { softRunning = false; cond.unlock(); return }

            cond.lock()
            guard self.generation == generation else { cond.unlock(); continue }
            if !frames.isEmpty { softFruitless = 0 }
            if softFruitless > 260, !reportedDecodeFailure, let id = current?.input.id {
                reportedDecodeFailure = true
                let handler = events
                DispatchQueue.main.async { MainActor.assumeIsolated { handler?(.failed(id, L("The video can’t be decoded."), decoding: true)) } }
            }
            for frame in frames { softEnd = max(softEnd, frame.pts + max(frame.duration, 0.01)) }
            // A picture made of the second half lies between two packets: it's seen if the one before it is.
            frames.removeAll { frame in softShown.filter { $0.pts <= frame.pts + 0.0006 }.max { $0.pts < $1.pts }?.hidden ?? false }
            cond.unlock()
            let ready = frames.compactMap(Self.sample)
            guard !ready.isEmpty else { continue }
            renderQueue.async { [self] in
                cond.lock()
                defer { cond.unlock() }
                guard self.generation == generation else { return }
                for sample in ready {
                    framesGiven += 1
                    if sync.rate > 0, CMSampleBufferGetPresentationTimeStamp(sample).seconds < sync.currentTime().seconds - 0.05 { framesLate += 1 }
                    if !isAway { display.sampleBufferRenderer.enqueue(sample) }
                    giveSecondLocked(sample)
                }
            }
        }
    }

    private static func sample(_ frame: SoftVideo.Frame) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame.buffer, formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: frame.duration > 0 ? CMTime(seconds: frame.duration, preferredTimescale: 90000) : .invalid,
                                        presentationTimeStamp: CMTime(seconds: frame.pts, preferredTimescale: 90000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    private static func isHidden(_ sample: CMSampleBuffer) -> Bool {
        guard let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]], let first = all.first else { return false }
        return first[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
    }

    private var isFullLocked: Bool {
        let now = sync.currentTime().seconds
        let videoAhead = hasVideo ? end(videoEnd) - now : 0, audioAhead = hasAudio ? end(audioEnd) - now : 0
        // Read ahead the same time in real time at any speed (within the memory limits below).
        let reach = 25 * Double(max(1, speed))
        return (videoAhead > reach || videoQueuedBytes > 220 << 20 || !hasVideo) && (audioAhead > reach || !hasAudio)
            || videoQueuedBytes > 400 << 20 || audioQueue.count > 4000
    }

    // MARK: The feeder

    private func loop() {
        while true {
            cond.lock()
            if stopped { cond.unlock(); return }
            if let command = pending {
                pending = nil
                // Without a gap: a jump in between has to find it opening.
                if case .load(let input, _) = command { opening = input }
                let generation = generation
                cond.unlock()
                run(command, generation: generation)
                continue
            }
            // A new source is ready and the old one has given what it should: join.
            if let next = prepared, let stop = oldStop ?? (current == nil ? -Double.infinity : nil) {
                prepared = nil; preparing = nil; spliceTarget = nil; oldStop = nil
                let generation = generation
                cond.unlock()
                join(next, at: stop, generation: generation)
                continue
            }
            if current == nil || endOfStream || isFullLocked || (oldStop != nil && prepared == nil && preparing != nil) {
                cond.wait(until: Date().addingTimeInterval(0.1))
                cond.unlock()
                continue
            }
            let generation = generation
            cond.unlock()
            readOne(generation: generation)
        }
    }

    private func run(_ command: Command, generation: Int) {
        switch command {
        case .load(let input, let time):
            current?.input.source.cancel()
            current = nil
            reportedDecodeFailure = false
            input.source.resume()
            guard cond.withLock({ () -> Bool in if self.generation == generation, !stopped { opening = input; return true }; return false }) else { input.source.cancel(); return }
            guard var stream = open(input, generation: generation) else {
                cond.withLock { if opening?.id == input.id { opening = nil; openAt = nil; openWith = nil } }
                return
            }
            // In one go: from here on a jump finds it as what's playing.
            var begin = time
            guard cond.withLock({ () -> Bool in
                guard self.generation == generation, !stopped else { return false }
                begin = openAt ?? time
                if let choice = openWith { stream = Stream(input: input, demuxer: stream.demuxer, choice: choice, channels: channels, dialogue: dialogue) }
                opening = nil; openAt = nil; openWith = nil
                current = stream
                return true
            }) else { stream.input.source.cancel(); return }
            if stream.mapped { position(stream, at: begin) } else { stream.dropBefore = begin }
            started(stream, generation: generation)
        case .stop:
            current = nil
            cond.withLock { hasVideo = false; hasAudio = false }
        case .seek(let time):
            guard let stream = current else { return }
            stream.input.source.resume()
            position(stream, at: time)
        case .reselect(let choice):
            guard let old = current else { return }
            old.input.source.resume()
            let now = cond.withLock { startAt } ?? 0
            let stream = Stream(input: old.input, demuxer: old.demuxer, choice: choice, channels: channels, dialogue: dialogue)
            stream.offset = old.offset; stream.mapped = old.mapped
            current = stream
            position(stream, at: now)
            started(stream, generation: generation)
        }
    }

    private func started(_ stream: Stream, generation: Int) {
        cond.withLock {
            hasVideo = stream.video != nil; hasAudio = stream.audio != nil
            // While the file was opened there was nothing to watch, and the watch went back to twice a second: the film was
            // ready long before anyone looked, up to half a second later.
            watchesClosely = false
            watchCloselyLocked(true)
            let handler = events, id = stream.input.id, demuxer = stream.demuxer, choice = stream.choice
            DispatchQueue.main.async { MainActor.assumeIsolated { handler?(.opened(id, demuxer, choice)) } }
        }
    }

    private func position(_ stream: Stream, at time: Double) {
        _ = stream.demuxer.seek(max(0, time - stream.input.from - 0.01))
        stream.audio?.flush()
        stream.train.reset()
        stream.needsWhole = 0
        stream.dropBefore = time
    }

    private func isCurrent(_ generation: Int) -> Bool { cond.withLock { self.generation == generation && !stopped } }

    /// Opens and chooses streams. Blocks on the network.
    private func open(_ input: Input, generation: Int) -> Stream? {
        input.source.resume()
        guard isCurrent(generation) else { input.source.cancel(); return nil }
        do {
            let demuxer = try Demuxer(source: input.source, hint: input.hint)
            if input.seconds > 0 { demuxer.expect(input.seconds) }
            let choice = input.choose(demuxer)
            return Stream(input: input, demuxer: demuxer, choice: choice, channels: channels, dialogue: dialogue)
        } catch Demuxer.Failure.interrupted {
            return nil
        } catch {
            guard isCurrent(generation) else { return nil }
            let reason = (error as? Demuxer.Failure).flatMap { if case .source(let r) = $0 { r } else { nil } } ?? L("The file can’t be read.")
            report(.failed(input.id, reason, decoding: false))
            return nil
        }
    }

    private func report(_ event: Event) {
        let handler = events
        DispatchQueue.main.async { MainActor.assumeIsolated { handler?(event) } }
    }

    private func readOne(generation: Int) {
        guard let stream = current else { return }
        let packet: Demuxer.Packet?
        do { packet = try stream.demuxer.read() }
        catch Demuxer.Failure.interrupted { return }
        catch {
            guard isCurrent(generation) else { return }
            // While another source is on its way, that one simply takes over.
            if cond.withLock({ preparing != nil || prepared != nil }) { cond.withLock { oldStop = max(videoEnd, audioEnd, sync.currentTime().seconds); cond.broadcast() }; return }
            let reason = stream.input.source.failure ?? L("The connection to the server was lost.")
            report(.failed(stream.input.id, reason, decoding: false))
            cond.withLock { endOfStream = true }
            return
        }
        guard let packet else {
            stream.train.finish { data, frames, place in giveSound(data, frames, at: place, generation: generation) }
            cond.withLock {
                if preparing != nil || prepared != nil { oldStop = max(videoEnd, audioEnd); cond.broadcast() } else { endOfStream = true }
                schedulePumpLocked()
            }
            return
        }
        // While a new source is being prepared, the old one goes up to the keyframe where the new one will begin.
        if packet.stream == stream.choice.video, packet.keyframe, let target = cond.withLock({ spliceTarget }), cond.withLock({ oldStop == nil }) {
            let at = (packet.pts.isNaN ? packet.dts : packet.pts) + stream.offset
            if at >= target - 0.05 {
                cond.withLock { oldStop = at; cond.broadcast() }
                return
            }
        }
        route(packet, of: stream, generation: generation)
    }

    private func route(_ packet: Demuxer.Packet, of stream: Stream, generation: Int) {
        if !stream.mapped {
            // A conversion starts at its own zero: its first keyframe is where it was asked to begin.
            guard packet.stream == stream.choice.video || stream.choice.video == nil, packet.keyframe || stream.choice.video == nil else { return }
            let first = packet.pts.isNaN ? packet.dts : packet.pts
            stream.offset = stream.input.beginning - first
            stream.mapped = true
        }
        let pts = (packet.pts.isNaN ? packet.dts : packet.pts) + stream.offset
        let dts = (packet.dts.isNaN ? packet.pts : packet.dts) + stream.offset
        if packet.stream == stream.choice.video, let format = stream.video {
            if let left = stream.needsWhole {
                // Some films hardly ever say which pictures are whole: not waited for forever.
                if !packet.keyframe, left < 400 { stream.needsWhole = left + 1; return }
                stream.needsWhole = nil
            }
            guard let data = format.sampleData(packet), let description = format.description else { return }
            let hidden = stream.dropBefore.map { pts + max(packet.duration, 0.001) <= $0 } ?? false
            guard let sample = Self.videoSample(data, description, pts: pts, dts: dts, duration: packet.duration, keyframe: packet.keyframe, hidden: hidden) else { return }
            if let soft = stream.soft { CMSetAttachment(sample, key: Self.softKey, value: soft, attachmentMode: kCMAttachmentMode_ShouldNotPropagate) }
            cond.withLock {
                guard self.generation == generation else { return }
                videoQueue.append(sample)
                noteFrameLocked(pts)
                videoQueuedBytes += data.count
                if !hidden { videoEnd = max(videoEnd, pts + max(packet.duration, 0.02)) }
                schedulePumpLocked()
            }
        } else if packet.stream == stream.choice.audio, let decoder = stream.audio {
            decoder.send(packet)
            decoder.receive { data, frames, start in
                var data = data, frames = frames
                var place = Int64(((start + stream.offset) * Double(Self.rate)).rounded())
                if let drop = stream.dropBefore.map({ Int64(($0 * Double(Self.rate)).rounded()) }), place < drop {
                    let skip = Int(min(Int64(frames), drop - place))
                    if skip >= frames { return }
                    data = UnsafeBufferPointer(rebasing: data[(skip * channels)...])
                    frames -= skip; place = drop
                }
                stream.train.add(data, frames: frames, at: place) { giveSound($0, $1, at: $2, generation: generation) }
            }
        } else if let decoder = stream.subtitles[packet.stream], let cues = decoder.decode(packet, base: -stream.offset) {
            report(.cues(stream.input.id, stream: packet.stream, cues))
        }
    }

    private func giveSound(_ data: UnsafeBufferPointer<Float>, _ frames: Int, at place: Int64, generation: Int) {
        let start = Double(place) / Double(Self.rate)
        leveler.measure(data, frames: frames, channels: channels, rate: Self.rate)
        voices.hear(data, frames: frames, channels: channels, rate: Self.rate, at: start)
        noted?(data, frames, channels, Self.rate, start)
        guard let sample = audioSample(data, frames: frames, pts: start, limit: limit, gain: leveler.factor) else { return }
        cond.withLock {
            guard self.generation == generation else { return }
            audioQueue.append(sample)
            audioEnd = max(audioEnd, start + Double(frames) / Double(Self.rate))
            schedulePumpLocked()
        }
    }

    // MARK: Another source taking over

    private func prepare(_ input: Input, at time: Double, generation: Int) {
        guard let stream = open(input, generation: generation) else {
            cond.withLock { if preparing?.id == input.id { preparing = nil; spliceTarget = nil; cutShort = oldStop != nil; oldStop = nil; cond.broadcast() } }
            return
        }
        if input.startsAt == nil { position(stream, at: time) }
        // Read up to the first keyframe, so the place where it begins is known.
        var tries = 0
        while tries < 4000 {
            guard cond.withLock({ preparing?.id == input.id && !stopped }) else { input.source.cancel(); return }
            guard let packet = try? stream.demuxer.read() else { break }
            tries += 1
            let isVideo = packet.stream == stream.choice.video
            if stream.firstKeyframe == nil {
                guard isVideo ? packet.keyframe : stream.choice.video == nil else { continue }
                if !stream.mapped { stream.offset = (input.begins?() ?? time) - (packet.pts.isNaN ? packet.dts : packet.pts); stream.mapped = true }
                stream.firstKeyframe = (packet.pts.isNaN ? packet.dts : packet.pts) + stream.offset
            }
            stream.early.append((packet.stream, packet.pts, packet.dts, packet.duration, packet.keyframe, Data(packet.data)))
            if stream.early.count > 12 { break }
        }
        guard stream.firstKeyframe != nil else {
            cond.withLock { if preparing?.id == input.id { preparing = nil; spliceTarget = nil; cutShort = oldStop != nil; oldStop = nil; cond.broadcast() } }
            input.source.cancel()
            report(.failed(input.id, L("The other quality couldn’t be started."), decoding: false))
            return
        }
        cond.withLock {
            guard preparing?.id == input.id, self.generation == generation else { input.source.cancel(); return }
            prepared = stream
            cond.broadcast()
        }
    }

    private func join(_ next: Stream, at stop: Double, generation: Int) {
        let begin = max(stop, next.firstKeyframe ?? stop)
        let old = current
        current = next
        // A lighter stream is here: the waits it needs start short again.
        cond.withLock { stalls = 0; frameTimes = [] }
        next.dropBefore = begin
        old?.train.finish { data, frames, place in giveSound(data, frames, at: place, generation: generation) }
        cond.withLock {
            guard self.generation == generation else { return }
            // What the old one has waiting beyond the joint isn't shown.
            for sample in videoQueue where CMSampleBufferGetPresentationTimeStamp(sample).seconds >= begin { Self.hide(sample) }
            audioQueue.removeAll { CMSampleBufferGetPresentationTimeStamp($0).seconds >= begin }
            if let last = audioQueue.last, let cut = Self.cut(last, at: begin) { audioQueue[audioQueue.count - 1] = cut }
            audioEnd = min(audioEnd, begin); videoEnd = min(videoEnd, begin)
            hasVideo = next.video != nil; hasAudio = next.audio != nil
        }
        // Said before: a line of subtitles among the first packets belongs to the new one.
        report(.spliced(next.input.id, next.demuxer, next.choice))
        report(.opened(next.input.id, next.demuxer, next.choice))
        // The packets it read while waiting.
        for p in next.early {
            p.data.withUnsafeBytes { raw in
                let buffer = raw.bindMemory(to: UInt8.self)
                var c = GFPacket()
                c.stream = Int32(p.stream); c.pts = p.pts; c.dts = p.dts; c.duration = p.duration; c.keyframe = p.keyframe ? 1 : 0
                c.data = buffer.baseAddress; c.size = Int32(buffer.count); c.position = -1
                let packet = Demuxer.Packet(stream: p.stream, pts: p.pts, dts: p.dts, duration: p.duration, keyframe: p.keyframe, data: buffer, position: -1, newExtradata: nil, raw: c)
                route(packet, of: next, generation: generation)
            }
        }
        next.early = []
        old?.input.source.cancel()
    }

    // MARK: Samples

    static func videoSample(_ data: Data, _ format: CMVideoFormatDescription, pts: Double, dts: Double, duration: Double, keyframe: Bool, hidden: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block else { return nil }
        data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        var timing = CMSampleTimingInfo(duration: duration > 0 ? CMTime(seconds: duration, preferredTimescale: 90000) : .invalid,
                                        presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 90000),
                                        decodeTimeStamp: dts.isFinite ? CMTime(seconds: dts, preferredTimescale: 90000) : .invalid)
        var size = data.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if !keyframe { CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()) }
            if hidden { CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()) }
        }
        return sample
    }

    /// The part of a piece of sound before that time. Nil if it ends by then anyway.
    private static func cut(_ sample: CMSampleBuffer, at time: Double) -> CMSampleBuffer? {
        let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds, count = CMSampleBufferGetNumSamples(sample)
        let keep = Int(((time - start) * Double(rate)).rounded())
        guard keep > 0, keep < count else { return nil }
        var part: CMSampleBuffer?
        CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: sample, sampleRange: CFRange(location: 0, length: keep), sampleBufferOut: &part)
        return part
    }

    private static func hide(_ sample: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 else { return }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }

    private func audioSample(_ data: UnsafeBufferPointer<Float>, frames: Int, pts: Double, limit: SoundLimit, gain: Float) -> CMSampleBuffer? {
        guard let audioFormat, frames > 0 else { return nil }
        let bytes = frames * channels * 4
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block else { return nil }
        CMBlockBufferReplaceDataBytes(with: data.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var pointer: UnsafeMutablePointer<CChar>?
        if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &pointer) == noErr, let pointer {
            pointer.withMemoryRebound(to: Float.self, capacity: frames * channels) { limit.apply($0, frames: frames, channels: channels, gain: gain) }
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: audioFormat, sampleCount: frames,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue((pts * Double(Self.rate)).rounded()), timescale: CMTimeScale(Self.rate)),
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }
}

