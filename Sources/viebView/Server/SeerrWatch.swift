import Foundation
import SwiftUI
import UserNotifications

/// What happened to your requests lately, newest first: for the bell on Home.
@MainActor @Observable final class RequestNews {
    static let shared = RequestNews()
    struct Entry: Codable, Identifiable, Equatable {
        var id: String { key + "@" + String(Int(at.timeIntervalSince1970)) }
        let key: String, kind: String, tmdb: Int, title: String, poster: String?, status: Int, at: Date
        var seerrTitle: SeerrTitle? {
            SeerrTitle.Kind(rawValue: kind).map { SeerrTitle(kind: $0, tmdb: tmdb, title: title, poster: poster, status: SeerrStatus(rawValue: status) ?? .none) }
        }
    }
    private(set) var entries: [Entry] = (UserDefaults.standard.data(forKey: "seerrNews")).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: "seerrNews") }
    }
    private(set) var seenUntil = UserDefaults.standard.object(forKey: "seerrNewsSeen") as? Date ?? .distantPast {
        didSet { UserDefaults.standard.set(seenUntil, forKey: "seerrNewsSeen") }
    }
    var unseen: Int { entries.filter { $0.at > seenUntil }.count }

    func add(_ title: SeerrTitle, status: SeerrStatus) {
        let entry = Entry(key: title.id, kind: title.kind.rawValue, tmdb: title.tmdb, title: title.title, poster: title.poster, status: status.rawValue, at: Date())
        withAnimation(.smooth(duration: 0.3)) { entries = Array(([entry] + entries.filter { $0.key != title.id }).prefix(30)) }
    }
    func markSeen() { seenUntil = Date() }
}

/// Keeps an eye on what you asked for in Seerr and says so when it has arrived in the library.
/// Looks when the app starts, when you come back to it, and every half hour while it's open.
@MainActor final class SeerrWatch: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SeerrWatch()
    static var isOn: Bool { UserDefaults.standard.object(forKey: "seerrNotify") as? Bool ?? true }

    private var timer: Timer?
    private var lastLook = Date.distantPast
    private var looking = false
    /// What each request was at the last look, by title. Only a change from that is news.
    private var seen: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "seerrSeen") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "seerrSeen") }
    }

    func start() {
        guard timer == nil, !AppInfo.isDemo else { return }
        UNUserNotificationCenter.current().delegate = self
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { _ in MainActor.assumeIsolated { SeerrWatch.shared.look() } }
        look()
    }

    /// Back in the app: a look, if the last one is a while ago.
    func cameBack() { if Date().timeIntervalSince(lastLook) > 5 * 60 { look() } }

    func look() {
        guard Self.isOn, Seerr.shared.isLinked, !looking else { return }
        looking = true
        lastLook = Date()
        Task {
            defer { looking = false }
            guard let requests = try? await Seerr.shared.requests() else { return }
            var before = seen
            let firstTime = before.isEmpty
            for request in requests {
                let id = request.title.id, now = request.title.status
                let was = before[id].flatMap(SeerrStatus.init)
                before[id] = now.rawValue
                // The very first look only learns how things stand.
                guard !firstTime, let was, was != now else { continue }
                if now == .available || now == .partial && was < .partial { RequestNews.shared.add(request.title, status: now) }
                if now == .available { tell(L("\(request.title.title) is here"), L("What you asked for is in your library now."), id: id) }
                else if now == .partial, was < .partial { tell(L("\(request.title.title) is partly here"), L("Some of what you asked for is in your library now."), id: id) }
            }
            seen = before
        }
    }

    private func tell(_ title: String, _ body: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "seerr-" + id, content: content, trigger: nil))
    }

    // Shown even while the app is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
