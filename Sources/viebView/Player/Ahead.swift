import Foundation

/// What plays next, begun before it's asked for: once the next episode is announced, its details are fetched and the start of its file
/// loads, a few megabytes, so it can begin at once. Kept for a few minutes; what isn't taken by then is let go.
@MainActor final class Ahead {
    static let shared = Ahead()
    private struct Waiting { var item: Item; var file: NetworkFile?; var url: URL?; var at: Date }
    private var waiting: Waiting?
    private var task: Task<Void, Never>?
    /// Enough for the file's beginning and the first seconds of most episodes; little enough not to matter if it's never played.
    private static let bytes: Int64 = 24 << 20
    private static let lasts: TimeInterval = 300

    /// `direct`: what plays now is the file itself; a conversion is started anew anyway.
    func ready(_ next: Item, direct: Bool) {
        if let waiting, waiting.item.id == next.id, Date().timeIntervalSince(waiting.at) < Self.lasts { return }
        letGo()
        guard Downloads.shared.copy(for: next) == nil, let client = LibraryStore.shared.client(for: next) else { return }
        waiting = Waiting(item: next, at: Date())
        task = Task {
            guard let full = try? await client.item(next.ratingKey), !Task.isCancelled, waiting?.item.id == next.id else { return }
            waiting?.item = full
            guard direct, let media = full.media.first, media.parts.count == 1, let part = media.part, let url = client.fileURL(full, media: media, part: part) else { return }
            let file = NetworkFile(url: url, headers: client.headers)
            file.windDown(keeping: Self.bytes)
            waiting?.file = file; waiting?.url = url
            if AppInfo.isDriven { print("AHEAD loading", full.episodeLabel ?? full.title) }
            // Not taken in time: let go.
            try? await Task.sleep(for: .seconds(Self.lasts))
            if !Task.isCancelled, waiting?.item.id == next.id { letGo() }
        }
    }

    /// Its details, if it's played from the start: where you got to may have changed since, the rest hasn't.
    func details(_ item: Item, from at: Double?) -> Item? {
        guard at == 0, let waiting, waiting.item.id == item.id, waiting.item.media.first != nil, Date().timeIntervalSince(waiting.at) < Self.lasts else { return nil }
        return waiting.item
    }
    /// The file, begun already, for whoever plays it now.
    func file(for url: URL) -> NetworkFile? {
        // One that has failed already is no use: asked for anew.
        guard let waiting, waiting.url.map(PartAccess.plain) == PartAccess.plain(url), let file = waiting.file, file.failure == nil, Date().timeIntervalSince(waiting.at) < Self.lasts else { return nil }
        self.waiting?.file = nil
        task?.cancel()
        file.windUp()
        if AppInfo.isDriven { print("AHEAD taken", waiting.item.episodeLabel ?? waiting.item.title) }
        return file
    }
    func letGo() {
        task?.cancel(); task = nil
        waiting?.file?.cancel()
        waiting = nil
    }
}
