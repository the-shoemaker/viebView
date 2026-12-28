import SwiftUI

/// What you're watching right now, on whichever device: servers list it only after a few minutes, and when everything was seen before,
/// later still. Shared like the settings, so the others can go on with it at once.
@MainActor @Observable final class JustStarted {
    static let shared = JustStarted()
    private struct Entry: Equatable { var server: String?; var id: String; var at: Double }
    /// By film or show.
    private var entries: [String: Entry] = [:]
    private static let name = "justStarted"
    /// By then the server knows itself, or it was given up.
    private static let lasts = 3 * 3600.0

    private init() { entries = Self.kept }
    private static var kept: [String: Entry] {
        (UserDefaults.standard.dictionary(forKey: Whose.key(name)) as? [String: [String: Any]] ?? [:]).compactMapValues { d in
            guard let id = d["id"] as? String, let at = d["at"] as? Double else { return nil }
            return Entry(server: d["server"] as? String, id: id, at: at)
        }
    }
    func reread() { let new = Self.kept; if new != entries { entries = new } }
    private func save() {
        guard !AppInfo.staysQuiet else { return }
        for (key, _) in entries.sorted(by: { $0.value.at > $1.value.at }).dropFirst(5) { entries[key] = nil }
        UserDefaults.standard.set(entries.mapValues { e -> [String: Any] in var d: [String: Any] = ["id": e.id, "at": e.at.rounded()]; d["server"] = e.server; return d }, forKey: Whose.key(Self.name))
    }

    func began(_ item: Item) {
        guard [.movie, .episode].contains(item.kind) else { return }
        entries[ContinueWatching.key(item)] = Entry(server: item.server, id: item.ratingKey, at: Date().timeIntervalSince1970)
        save()
    }
    /// Watched to the end, taken off by hand, or only looked into for a moment.
    func over(_ item: Item) {
        guard let e = entries[ContinueWatching.key(item)], e.id == item.ratingKey else { return }
        entries[ContinueWatching.key(item)] = nil
        save()
    }
    func forget(_ item: Item) { if entries.removeValue(forKey: ContinueWatching.key(item)) != nil { save() } }

    /// Those that aren't finished, for Continue Watching.
    func items() async -> [Item] {
        let now = Date().timeIntervalSince1970
        var found: [Item] = []
        await withTaskGroup(of: Item?.self) { group in
            for e in entries.values where now - e.at < Self.lasts {
                guard let client = LibraryStore.shared.client(e.server) else { continue }
                group.addTask { try? await client.item(e.id) }
            }
            for await one in group { if let one, let item = dressed(one) { found.append(item) } }
        }
        return found
    }
    /// As it's shown there: being watched, whatever was seen before.
    func dressed(_ item: Item) -> Item? {
        guard let e = entries[ContinueWatching.key(item)], e.id == item.ratingKey, e.server == item.server, Date().timeIntervalSince1970 - e.at < Self.lasts else { return nil }
        let viewed = Double(item.lastViewedAt ?? 0)
        var item = item
        if item.progress == nil {
            // Finished since, in some other app.
            guard viewed < e.at + max(60, item.seconds * 0.5) else { return nil }
            item.viewCount = 0
        }
        item.lastViewedAt = Int(max(viewed, e.at))
        return item
    }
}

/// Plex tells everyone connected what's playing, the moment it starts, stops or moves on. While the app is there to be looked at,
/// viebView listens, and asks for what changed. Where a server doesn't do that, Continue Watching is asked for now and then instead.
@MainActor final class LiveNews {
    static let shared = LiveNews()
    private var lines: [String: Task<Void, Never>] = [:]
    private(set) var live: Set<String> = []
    private var guarding: Task<Void, Never>?
    private var soon: Task<Void, Never>?
    private var askedAt = Date()
    /// What each playback elsewhere was last heard doing.
    private var heard: [String: String] = [:]

    func start() {
        guard guarding == nil else { return }
        guarding = Task {
            while !Task.isCancelled { check(); try? await Task.sleep(for: .seconds(2)) }
        }
    }
    /// The app came to the front.
    func woke() { start(); check(); if Date().timeIntervalSince(askedAt) > 8 { ask() } }

    private func check() {
        let store = LibraryStore.shared
        guard store.phase == .ready, !store.offlineMode, Platform.isInFront || AppInfo.isDriven else { hangUp(); return }
        let servers = Set(store.sources.map(\.server))
        for (server, line) in lines where !servers.contains(server) { line.cancel(); lines[server] = nil; live.remove(server) }
        for server in servers where lines[server] == nil { if store.wire(server) is PlexClient { lines[server] = Task { await listen(to: server) } } }
        // Live, it's only for what a message may have missed.
        let every = live.isSuperset(of: servers) ? 180.0 : Connection.shared.isMobile ? 60 : 30
        if Date().timeIntervalSince(askedAt) > every { ask() }
    }
    private func hangUp() {
        for line in lines.values { line.cancel() }
        lines = [:]; live = []; heard = [:]
    }
    private func ask() { askedAt = Date(); LibraryStore.shared.goingMoved() }

    private func listen(to server: String) async {
        var pause = 3.0
        while !Task.isCancelled {
            let since = Date()
            if let client = LibraryStore.shared.wire(server) as? PlexClient { await connect(client, server) }
            guard !Task.isCancelled else { return }
            live.remove(server)
            // One that held for a while was just cut off; one that's turned down again and again isn't for us.
            pause = Date().timeIntervalSince(since) > 60 ? 3 : min(pause * 2, 300)
            try? await Task.sleep(for: .seconds(pause))
        }
    }
    private func connect(_ client: PlexClient, _ server: String) async {
        guard client.baseURL.hasPrefix("http"), let url = URL(string: "ws" + client.baseURL.dropFirst(4) + "/:/websockets/notifications") else { return }
        var request = URLRequest(url: url)
        // It's quiet most of the time: whether it's still there is what the ping is for.
        request.timeoutInterval = 86_400
        for (name, value) in client.headers { request.setValue(value, forHTTPHeaderField: name) }
        let socket = Self.session.webSocketTask(with: request)
        socket.maximumMessageSize = 4 << 20
        socket.resume()
        let pings = Task {
            var wait = 0.0
            while !Task.isCancelled {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                let answered = await Self.ping(socket)
                guard answered else { socket.cancel(with: .goingAway, reason: nil); return }
                if wait == 0, live.insert(server).inserted, AppInfo.isDriven { print("LIVE", "connected") }
                wait = 25
            }
        }
        await withTaskCancellationHandler {
            while let message = try? await socket.receive() {
                switch message {
                case .string(let text): if text.contains("PlaySessionState") { hear(Data(text.utf8), server) }
                case .data(let data): hear(data, server)
                @unknown default: break
                }
            }
        } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
        pings.cancel()
        socket.cancel(with: .goingAway, reason: nil)
    }
    private static let session = URLSession(configuration: .ephemeral)
    private nonisolated static func ping(_ socket: URLSessionWebSocketTask) async -> Bool {
        let once = Once()
        return await withCheckedContinuation { answer in
            socket.sendPing { error in if once.first() { answer.resume(returning: error == nil) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if once.first() { answer.resume(returning: false) } }
        }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
    }

    private func hear(_ data: Data, _ server: String) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let box = root["NotificationContainer"] as? [String: Any],
              box["type"] as? String == "playing", let all = box["PlaySessionStateNotification"] as? [[String: Any]] else { return }
        for one in all {
            guard one["clientIdentifier"] as? String != PlexIdentity.clientID, let id = one["ratingKey"].map({ "\($0)" }) else { continue }
            let playback = server + "/" + (one["sessionKey"].map { "\($0)" } ?? id), state = one["state"] as? String ?? ""
            let doing = id + (state == "buffering" ? "playing" : state)
            if heard[playback] != doing {
                heard[playback] = state == "stopped" ? nil : doing
                if AppInfo.isDriven { print("LIVE", id, state) }
                changed()
            } else if Date().timeIntervalSince(askedAt) > 30 { ask() }
        }
    }
    /// Something started, paused or stopped elsewhere. What the other device notes itself, and what the server makes of it, follows within seconds.
    private func changed() {
        soon?.cancel()
        soon = Task {
            for wait in [1.0, 2, 4, 9] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                SettingsSync.shared.lookNow()
                ask()
            }
        }
    }
}
