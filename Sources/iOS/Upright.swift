import CoreMotion
import SwiftUI

/// Which way up the player is on a phone. Normally always sideways. With "Watch Upright Too" it goes the way the phone is held;
/// and with the phone's rotation lock on, when nothing turns by itself, a swipe up turns it.
/// iOS doesn't tell an app whether that lock is on. It shows when the phone is held one way and the system goes on saying the other.
@MainActor final class Upright {
    static let shared = Upright()
    static var isAllowed: Bool { UserDefaults.standard.bool(forKey: "playsUpright") && Platform.isHandset }

    enum Lock: String { case unknown, on, off }
    private(set) var lock = Lock.unknown { didSet { if lock != oldValue, AppInfo.isDriven { print("LOCK \(lock.rawValue)") } } }
    /// Which way a swipe has turned it. Nil: the way the phone is held.
    private(set) var chosen: UIInterfaceOrientationMask?
    /// On its way to lying sideways, or there: until then there's nothing to show in the upright shape.
    var expectsSideways: Bool { Self.turns && (!Self.isAllowed || chosen == .landscape) }
    /// Not a folding iPhone that's open: there a film has room whichever way it's held.
    private static var turns: Bool { Platform.isHandset && Room.shared.isSmall }

    private let motion = CMMotionManager()
    private var watching: Task<Void, Never>?
    private var asking: Task<Void, Never>?
    private var askedAt = Date.distantPast

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Upright.shared.deviceTurned() } }
        // The lock is switched in Control Centre, and that takes the front from the app: whatever was known may no longer be true.
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Upright.shared.lock = .unknown } }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if PlayerModel.shared.isFull { Upright.shared.settle() } }
        }
    }

    // MARK: Coming and going

    func enter() {
        guard Platform.isHandset else { return }
        if !Self.isAllowed || lock == .off { chosen = nil }
        settle()
        if Self.isAllowed { watch() }
    }

    func leave() {
        guard Platform.isHandset else { return }
        watching?.cancel(); watching = nil
        asking?.cancel()
        motion.stopAccelerometerUpdates()
        turn(.allButUpsideDown, to: !Self.turns || Self.isAllowed && chosen != .landscape ? nil : .portrait)
    }

    /// Folded or unfolded in the middle of a film.
    func unfolded() { if Platform.isHandset, PlayerModel.shared.isFull { chosen = nil; settle() } }

    /// Up on the picture: the other way round. Only with the lock on: without it, turning the phone does that.
    func swiped() {
        guard Self.turns, Self.isAllowed, lock != .off, let scene else { return }
        chosen = scene.effectiveGeometry.interfaceOrientation.isLandscape ? .portrait : .landscape
        Haptics.tap()
        settle()
    }

    private var scene: UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first }

    /// The way it should be now. Asked in the middle of another change the system sometimes lets it drop: then again.
    private func settle() {
        let wanted: UIInterfaceOrientationMask? = !Self.turns || Self.isAllowed ? chosen : .landscape
        turn(wanted ?? .allButUpsideDown, to: wanted)
        asking?.cancel()
        guard let wanted else { return }
        asking = Task {
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(0.7))
                guard !Task.isCancelled, PlayerModel.shared.isFull, let scene, scene.activationState == .foregroundActive else { return }
                if scene.effectiveGeometry.interfaceOrientation.isLandscape == (wanted == .landscape) { return }
                turn(wanted, to: wanted)
            }
        }
    }

    private func turn(_ allowed: UIInterfaceOrientationMask, to way: UIInterfaceOrientationMask?) {
        guard let scene else { return }
        AppDelegate.orientations = allowed
        var top = scene.windows.first?.rootViewController
        while let at = top { at.setNeedsUpdateOfSupportedInterfaceOrientations(); top = at.presentedViewController }
        if let way { askedAt = Date(); scene.requestGeometryUpdate(.iOS(interfaceOrientations: way)) }
    }

    // MARK: Is it locked?

    /// The system followed the phone: it isn't locked, and from now on the player follows too.
    private func deviceTurned() {
        let now = UIDevice.current.orientation
        guard Self.isAllowed, now.isLandscape || now == .portrait else { return }
        // Right after asking for a turn it may only be the answer to that.
        guard Date().timeIntervalSince(askedAt) > 1.5, now.isLandscape || held == .portrait else { return }
        lock = .off
        if chosen != nil { chosen = nil; asking?.cancel(); if PlayerModel.shared.isFull { turn(.allButUpsideDown, to: nil) } }
    }

    private enum Held { case portrait, sideways }
    /// How it's really held; nil lying flat or somewhere in between.
    private var held: Held? {
        guard let g = motion.accelerometerData?.acceleration, abs(g.z) < 0.8 else { return nil }
        if abs(g.x) > 0.75, abs(g.y) < 0.45 { return .sideways }
        if g.y < -0.6, abs(g.x) < 0.45 { return .portrait }
        return nil
    }

    private func watch() {
        guard motion.isAccelerometerAvailable, watching == nil else { return }
        motion.accelerometerUpdateInterval = 0.2
        motion.startAccelerometerUpdates()
        watching = Task {
            var against = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let says = UIDevice.current.orientation
                // For a good second: turning it takes the system a moment, too.
                against = held == .sideways && says == .portrait || held == .portrait && says.isLandscape ? against + 1 : 0
                if against == 5 { lock = .on }
            }
        }
    }
}
