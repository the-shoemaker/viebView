import SwiftUI

/// Your own stars, apart from what critics and audiences say. Off in the settings, nothing of them shows anywhere, nor counts.
enum Mine {
    /// Asked in places that aren't on the main thread too; what's drawn watches `Extras.shared.mine`.
    static var isOn: Bool { UserDefaults.standard.object(forKey: "showsMyRatings") as? Bool ?? true }

    /// "4.5" out of five. Nothing without a rating, or with them switched off.
    @MainActor static func stars(_ item: Item) -> Double? {
        guard Extras.shared.mine, let rating = item.userRating, rating > 0 else { return nil }
        return rating / 2
    }
    static func text(_ stars: Double) -> String { "★ " + stars.formatted(.number.precision(.fractionLength(0...1))) }
    /// Among the other small facts of a poster or a row.
    @MainActor static func fact(_ item: Item) -> String? { stars(item).map(text) }

    @MainActor static func canRate(_ item: Item) -> Bool {
        Extras.shared.mine && [.movie, .show, .season, .episode].contains(item.kind) && LibraryStore.shared.client(for: item) != nil
    }

    /// For the filter: any, none, or at least so many.
    enum Part: String, CaseIterable, Codable {
        case rated = "Rated", unrated = "Not Rated", five = "★ 5", four = "★ 4 and Up", three = "★ 3 and Up", low = "Below ★ 3"
        var title: String {
            switch self { case .rated: L("Rated"); case .unrated: L("Not Rated"); case .five: "★ 5"; case .four: L("★ 4 and Up"); case .three: L("★ 3 and Up"); case .low: L("Below ★ 3") }
        }
        func holds(_ item: Item) -> Bool {
            let stars = (item.userRating ?? 0) / 2
            return switch self {
            case .rated: stars > 0
            case .unrated: stars <= 0
            case .five: stars >= 5
            case .four: stars >= 4
            case .three: stars >= 3
            case .low: stars > 0 && stars < 3
            }
        }
    }
}

/// Five stars to rate with, on a title's own page. With a pointer each half counts; with a finger the same star again takes half of it
/// away, and once more all of it.
struct MyStars: View {
    let item: Item
    var size: CGFloat = Platform.hasTouch ? 17 : 14
    @State private var hover: Double?
    private var store: LibraryStore { .shared }
    private var now: Double { (item.userRating ?? 0) / 2 }

    private func rate(_ stars: Double) {
        Haptics.pick()
        // Taken away: seen at once, not only when the pointer has gone.
        if stars == 0 { hover = nil }
        store.rate(item, stars: stars)
    }
    private func tap(_ star: Int, half: Bool) {
        let whole = Double(star)
        #if os(macOS)
        let wanted = half ? whole - 0.5 : whole
        rate(wanted == now ? 0 : wanted)
        #else
        rate(now == whole ? whole - 0.5 : now == whole - 0.5 ? 0 : whole)
        #endif
    }

    var body: some View {
        let shown = hover ?? now, width = size + (Platform.hasTouch ? 7 : 4), height: CGFloat = Platform.hasTouch ? 34 : 22
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { i in
                let fill = shown >= Double(i) ? 2 : shown >= Double(i) - 0.5 ? 1 : 0
                Image(systemName: fill == 2 ? "star.fill" : fill == 1 ? "star.leadinghalf.filled" : "star")
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(.primary.opacity(fill > 0 ? (hover == nil ? 0.95 : 0.7) : 0.4))
                    .contentTransition(.symbolEffect(.replace.offUp, options: .speed(1.8)))
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())
                    #if os(macOS)
                    .onContinuousHover { phase in
                        if case .active(let at) = phase {
                            let half = at.x < width / 2 ? Double(i) - 0.5 : Double(i)
                            if hover != half { hover = half }
                        }
                    }
                    #endif
                    .gesture(SpatialTapGesture().onEnded { tap(i, half: $0.location.x < width / 2) })
            }
        }
        .onHover { if !$0 { hover = nil } }
        .tip(now > 0 ? L("Your rating: \(now.formatted()) of 5. Click the same again to remove it.") : L("Rate it"))
        .accessibilityElement()
        .accessibilityLabel("Your Rating")
        .accessibilityValue(now > 0 ? "\(now.formatted()) of 5 stars" : "Not rated")
        .accessibilityAdjustableAction { rate(min(max(now + ($0 == .increment ? 0.5 : -0.5), 0), 5)) }
    }
}

/// Everything you gave stars, the best first. Films and shows are known from the lists; seasons and episodes are asked for.
struct RatedPage: View {
    enum Part: String, CaseIterable { case all = "All", films = "Films", shows = "Shows", seasons = "Seasons", episodes = "Episodes"
        var title: String { switch self { case .all: L("All"); case .films: L("Films"); case .shows: L("Shows"); case .seasons: L("Seasons"); case .episodes: L("Episodes") } }
        func holds(_ kind: Item.Kind) -> Bool {
            switch self { case .all: true; case .films: kind == .movie; case .shows: kind == .show; case .seasons: kind == .season; case .episodes: kind == .episode }
        }
    }
    /// By server: one that doesn't answer keeps what it had.
    @State private var parts: [String: [Item]] = RatedPage.last[People.shared.current] ?? [:]
    @State private var part = Part.all
    @State private var isLoaded = false
    private static var last: [String: [String: [Item]]] = [:]
    private var store: LibraryStore { .shared }

    /// Everything with stars, once each: the same episode on two servers has them on both.
    static func gather(_ parts: [Item]) -> [Item] {
        let store = LibraryStore.shared
        var seen = Set<String>(), found: [Item] = []
        for source in store.shown {
            for item in store.items(source) ?? [] where (item.userRating ?? 0) > 0 && (item.kind == .movie || item.kind == .show) && seen.insert(item.id).inserted { found.append(item) }
        }
        for item in parts.map(store.fresh) where (item.userRating ?? 0) > 0 && store.client(for: item) != nil {
            let number = item.kind == .episode ? "\(item.parentIndex ?? -1) \(item.index ?? -1)" : "\(item.index ?? -1)"
            if seen.insert(item.showName.isEmpty || item.index == nil ? item.id : "\(item.kind) \(item.showName) \(number)").inserted { found.append(item) }
        }
        return found
    }

    var body: some View {
        let all = Self.gather(parts.sorted { $0.key < $1.key }.flatMap(\.value))
        let there = Part.allCases.filter { part in part == .all || all.contains { part.holds($0.kind) } }
        let chosen = there.contains(part) ? part : .all
        LibraryPage(title: L("Your Ratings"), items: all.isEmpty && !isLoaded ? nil : all.filter { chosen.holds($0.kind) }, kind: .other, key: "rated",
                    emptyText: L("Nothing rated yet. Give a film, show or episode its stars on its page."), sort: .mine, symbol: "star",
                    options: [.mine, .title, .released, .viewed, .critics, .audience, .length, .random],
                    tabs: there.count > 2 ? AnyView(SwitchTabs(options: there.map { ($0, $0.title) }, selection: chosen) { new in withAnimation(.smooth(duration: 0.3)) { part = new } }
                        .frame(maxWidth: CGFloat(there.count) * 100)) : nil)
            .task(id: "\(store.ratedRevision) \(store.libraryRevision) \(store.connected) \(store.unreachable.count) \(store.offlineMode)") {
                var found = parts
                await withTaskGroup(of: (String, [Item]?).self) { group in
                    for id in store.connected { if let client = store.client(id) { group.addTask { (id, try? await client.rated()) } } }
                    for await (id, some) in group { if let some { found[id] = some } }
                }
                for (id, some) in found { found[id] = await store.onlyOn(some) }
                guard !Task.isCancelled else { return }
                Self.last[People.shared.current] = found
                withAnimation(.smooth(duration: 0.3)) { parts = found; isLoaded = true }
            }
    }
}
