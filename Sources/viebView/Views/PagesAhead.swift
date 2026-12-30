import SwiftUI

/// What's likely opened next is made ready before it's pressed: the page's details and its pictures. A page that has everything when it
/// opens is laid out once, before it moves, and doesn't fill up on the way. On the Mac and with a pointer on iPad that's what the
/// pointer rests on; everywhere it's what the open page leads to.
@MainActor final class PagesAhead {
    static let shared = PagesAhead()
    private var at: String?, waiting: Task<Void, Never>?
    private var fetched: [String: ContinuousClock.Instant] = [:], running = 0

    /// The pointer came onto a cover or left it. Only passing over many of them asks for nothing.
    func pointer(on item: Item, _ inside: Bool) {
        guard inside else { if at == item.id { at = nil; waiting?.cancel() }; return }
        at = item.id
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .milliseconds(70))
            if !Task.isCancelled { prepare(item) }
        }
    }

    /// The first page of a kind takes longer than any after it: the system has everything on it to set up for the first time, and that
    /// fell into its opening animation. So one of each is laid out once where nobody sees it, while nothing else is going on.
    func warmUp() async {
        guard !isWarm else { return }
        isWarm = true
        try? await Task.sleep(for: .seconds(2.5))
        let items = LibraryStore.shared.sources.flatMap { LibraryStore.shared.items($0) ?? [] }
        for kind in [Item.Kind.movie, .show, .season] {
            var item = kind == .season ? items.first { $0.kind == .show } : items.first { $0.kind == kind }
            if kind == .season { item?.kind = .season; item?.isPartial = true }
            guard let item else { continue }
            // Not in the middle of something: a page on its way, a film.
            while PlayerModel.shared.isOpen || !Navigator.shared.path.isEmpty { try? await Task.sleep(for: .seconds(2)); if Task.isCancelled { return } }
            let began = ContinuousClock.now
            let page = PageView(route: .item(item)).frame(width: 1000, height: 800)
            #if os(macOS)
            let host = NSHostingView(rootView: page)
            host.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
            host.layoutSubtreeIfNeeded()
            #else
            let host = UIHostingController(rootView: page)
            host.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
            host.view.layoutIfNeeded()
            #endif
            if AppInfo.isDriven { print("WARM \(kind) \(ContinuousClock.now - began)") }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }
    private var isWarm = false

    func prepare(_ item: Item) {
        let now = ContinuousClock.now, player = PlayerModel.shared
        guard running < 3, fetched[item.id].map({ now - $0 > .seconds(180) }) ?? true,
              // Not at the cost of anything: mobile data, or a film that needs the connection.
              !LibraryStore.shared.offlineMode, !Connection.shared.isMobile, !player.isOpen || !player.isFull && !player.isBuffering && player.stats.aheadSeconds > 20 else { return }
        if fetched.count > 300 { fetched = [:] }
        fetched[item.id] = now
        running += 1
        Task {
            let began = ContinuousClock.now
            let pictures: [PicturesAhead.Wanted?] = switch item.kind {
            case .show: await ShowPage.ahead(item)
            case .season: await SeasonPage.ahead(item)
            case .movie, .episode: await MoviePage.ahead(item)
            default: []
            }
            await withTaskGroup(of: Void.self) { group in
                for (i, one) in pictures.compactMap({ $0 }).enumerated() where ImageLoader.shared.cached(one.path, size: one.size) == nil {
                    if i >= 4 { await group.next() }
                    group.addTask { _ = await ImageLoader.shared.image(one.path, size: one.size) }
                }
            }
            if AppInfo.isDriven { print("AHEAD \(item.title) ready after", ContinuousClock.now - began) }
            running -= 1
        }
    }
}
