import AppKit
import Combine
import Sparkle

/// Looks for new versions on GitHub and installs them, with Sparkle. The switches are on the page About, the welcome asks about the first one.
/// Never in the middle of a film: what the search finds by itself waits until the player is closed, and so does a restart.
@MainActor @Observable
final class Updater: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = Updater()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var watching: Set<AnyCancellable> = []
    /// Found while a film was open: shown once it's closed.
    @ObservationIgnored private var showsLater = false
    /// You pressed "Install and Relaunch" while a film was open.
    @ObservationIgnored private var restart: (() -> Void)?

    private(set) var available: String? { didSet { SettingsPart.nav.dots = available == nil ? [] : ["about"] } }
    private(set) var lastChecked: Date?
    private(set) var isChecking = false
    private(set) var problem: String?
    /// "Check Automatically"
    var looks = false { didSet { if let updater, updater.automaticallyChecksForUpdates != looks { updater.automaticallyChecksForUpdates = looks } } }
    /// "Download and Install Automatically"
    var installs = false { didSet { if let updater, updater.automaticallyDownloadsUpdates != installs { updater.automaticallyDownloadsUpdates = installs } } }

    private var updater: SPUUpdater? { controller?.updater }
    /// Whether this build can update itself: it needs a feed and the key the updates are signed with.
    static let isPossible = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") is String && Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") is String

    /// Before the welcome, which asks whether it may look by itself.
    func start() {
        guard Self.isPossible, controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        looks = controller.updater.automaticallyChecksForUpdates
        installs = controller.updater.automaticallyDownloadsUpdates
        lastChecked = controller.updater.lastUpdateCheckDate
        controller.startUpdater()
        // Sparkle's own window has the second switch too. Asked again when told: what's delivered can be old by then, and writing it back
        // would undo what the welcome has just set.
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).receive(on: RunLoop.main).sink { [weak self, updater = controller.updater] _ in let on = updater.automaticallyChecksForUpdates; if self?.looks != on { self?.looks = on } }.store(in: &watching)
        controller.updater.publisher(for: \.automaticallyDownloadsUpdates).receive(on: RunLoop.main).sink { [weak self, updater = controller.updater] _ in let on = updater.automaticallyDownloadsUpdates; if self?.installs != on { self?.installs = on } }.store(in: &watching)
        controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).sink { [weak self] can in self?.isChecking = !can }.store(in: &watching)
        watchPlayer()
    }

    func check() { controller?.checkForUpdates(nil) }

    private var isWatching: Bool { PlayerModel.shared.isOpen }
    private func watchPlayer() {
        withObservationTracking { _ = PlayerModel.shared.isOpen } onChange: { [weak self] in Task { @MainActor in self?.playerChanged(); self?.watchPlayer() } }
    }
    private func playerChanged() {
        guard !isWatching, showsLater || restart != nil else { return }
        // A moment to come back from the film, or to start the next one.
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard !isWatching else { return }
            if let restart { self.restart = nil; restart() } else if showsLater { showsLater = false; check() }
        }
    }

    // MARK: What Sparkle tells, always on the main thread

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { available = version; lastChecked = Date() }
    }
    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) { MainActor.assumeIsolated { available = nil } }
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        let code = (error as NSError?).map { Int32($0.code) }
        MainActor.assumeIsolated {
            lastChecked = self.updater?.lastUpdateCheckDate
            let fine: [Int32?] = [nil, SUError.noUpdateError.rawValue, SUError.installationCanceledError.rawValue]
            problem = fine.contains(code) ? nil : L("Couldn’t look for updates. Check the connection and try again.")
        }
    }
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        nonisolated(unsafe) let go = installHandler
        return MainActor.assumeIsolated {
            guard isWatching else { return false }
            restart = go
            problem = L("The new version is installed as soon as you close the player.")
            return true
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { !isWatching }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) { if !handleShowingUpdate { showsLater = true } }
    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { showsLater = false }
}
