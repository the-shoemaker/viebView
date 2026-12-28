import BackgroundTasks
import SwiftUI

/// Time in the background. Originals need none, the system fetches them by itself; a smaller version comes piece by piece as the server
/// makes it, and for that the app has to run.
@MainActor final class ConversionTime {
    static let shared = ConversionTime()
    private static let bundle = Bundle.main.bundleIdentifier ?? "ch.nsbmedia.viebview"
    private static var converting: String { bundle + ".converting" }
    private static var looking: String { bundle + ".looking" }
    private static var night: String { bundle + ".night" }

    private var task: BGContinuedProcessingTask?
    private var asked = false
    private var short = UIBackgroundTaskIdentifier.invalid

    /// Before the app has finished launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: converting, using: .main) { task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                shared.task = task
                task.expirationHandler = { Task { @MainActor in shared.expired() } }
                shared.update()
            }
        }
        // Now and then, when the system thinks it's a good moment: what's next to watch, and what still has to come.
        for id in [looking, night] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
                nonisolated(unsafe) let task = task
                MainActor.assumeIsolated {
                    shared.schedule()
                    let long = id == night
                    let work = Task {
                        Downloads.shared.start()
                        Downloads.shared.plan(after: 0)
                        try? await Task.sleep(for: .seconds(20))
                        while long, !Task.isCancelled, Downloads.shared.holdUp == nil, Downloads.shared.unfinished.contains(where: { $0.converts && $0.problem == nil }) { try? await Task.sleep(for: .seconds(5)) }
                        task.setTaskCompleted(success: true)
                    }
                    task.expirationHandler = { work.cancel(); Task { @MainActor in Downloads.shared.outOfTime() } }
                }
            }
        }
    }

    func schedule() {
        guard !Downloads.shared.packs.isEmpty || Downloads.auto || !Downloads.shared.unfinished.isEmpty else { return }
        let look = BGAppRefreshTaskRequest(identifier: Self.looking)
        look.earliestBeginDate = Date().addingTimeInterval(3 * 3600)
        try? BGTaskScheduler.shared.submit(look)
        let night = BGProcessingTaskRequest(identifier: Self.night)
        night.requiresNetworkConnectivity = true
        night.requiresExternalPower = true
        try? BGTaskScheduler.shared.submit(night)
    }

    /// Asked for while the app is in front: it then goes on when you leave it, with its progress where the system shows it.
    func begin() {
        guard task == nil, !asked, UIApplication.shared.applicationState == .active else { return }
        asked = true
        let request = BGContinuedProcessingTaskRequest(identifier: Self.converting, title: L("Downloading"), subtitle: L("A smaller version is on its way"))
        request.strategy = .queue
        do { try BGTaskScheduler.shared.submit(request) } catch { asked = false; print("no background time: \(error)") }
    }

    func update() {
        guard let task else { return }
        let all = Downloads.shared.unfinished.filter { $0.converts && $0.problem == nil }
        guard let first = all.first(where: { $0.secondsDone > 0 }) ?? all.first else { return }
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = Int64(Downloads.shared.progress(first) * 1000)
        task.updateTitle(first.item.kind == .episode ? first.item.showName : first.item.title, subtitle: (first.item.episodeLabel.map { $0 + " · " } ?? "") + "\(Int(Downloads.shared.progress(first) * 100)) %" + (all.count > 1 ? ", " + L("\(all.count - 1) more") : ""))
    }

    func end(_ success: Bool) {
        asked = false
        task?.setTaskCompleted(success: success)
        task = nil
        release()
    }

    private func expired() { Downloads.shared.outOfTime(); end(false) }

    /// Leaving the app without that: the usual half minute, so the piece on its way still arrives.
    func leftFront() {
        schedule()
        guard task == nil, short == .invalid, Downloads.shared.unfinished.contains(where: { $0.converts && $0.problem == nil }) else { return }
        short = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { Downloads.shared.outOfTime(); ConversionTime.shared.release() } }
    }
    func cameBack() { release(); Downloads.shared.wake() }
    private func release() { guard short != .invalid else { return }; UIApplication.shared.endBackgroundTask(short); short = .invalid }
}
