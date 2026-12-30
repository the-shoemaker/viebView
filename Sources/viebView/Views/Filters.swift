import SwiftUI

// What films, shows and all else in a list can be filtered by. The filter itself, its button and panel are `PartFilter.swift` in Parts, shared with other apps.
// All of it is answered from the lists this device already has, so it's instant and works without a connection.
//
// Filters are kept on people's devices: never change the id of a group, a field or a choice.

@MainActor enum FilmFilter {
    /// Kept under a name, the same in every list and, with settings on every device, on all of them.
    static let saved = PartSavedFilters { Whose.key("savedFilters") }

    /// Before the first filter is read. These were written this way from the start.
    static func prepare() { PartFilter.written = ["status": .one, "kind": .one, "stars": .one, "decades": .numbers, "hdr": .yes] }

    static var kit: PartFilterKit<Item> {
        let mine = Extras.shared.mine
        return PartFilterKit(groups: groups.filter { mine || $0.id != "stars" }, fields: fields.filter { mine || $0.id != "mine" }, saved: saved,
                             hint: L("For everything else: length, people, formats, dates and more."), felt: Haptics.pick)
    }

    // MARK: Chips

    private static var groups: [PartFilterGroup<Item>] {
        [
            .init("status", L("Watched"), .segments, order: .these(["unwatched", "inProgress", "watched"]), name: { $0 == "watched" ? L("Watched") : $0 == "inProgress" ? L("In Progress") : L("Unwatched") }) { item in
                let isNew = item.kind == .show || item.kind == .season ? item.unwatchedCount > 0 || (item.leafCount ?? 0) == 0 : !item.isWatched && item.progress == nil
                return (isNew ? ["unwatched"] : []) + (item.isUnderway ? ["inProgress"] : []) + (item.isWatched ? ["watched"] : [])
            },
            .init("kind", L("Kind"), .one, order: .these(kinds), name: { kindName($0) }) { [$0.kind.rawValue] },
            .init("stars", L("Your Rating"), .one, order: .these(Mine.Part.allCases.map(\.rawValue)), name: { Mine.Part(rawValue: $0)?.title ?? $0 }, chip: { value in
                switch Mine.Part(rawValue: value) {
                case .rated: L("Rated by You")
                case .unrated: L("Not Rated by You")
                case let part: L("Yours: \(part?.title ?? value)")
                }
            }) { item in Mine.Part.allCases.filter { $0.holds(item) }.map(\.rawValue) },
            .init("genres", L("Genre"), .all, order: .name) { $0.genres },
            .init("decades", L("Decade"), order: .by { $0 > $1 }, name: { L("\($0)s") }) { $0.year.map { [String($0 / 10 * 10)] } ?? [] },
            .init("ratings", L("Age Rating"), order: .by { SortOrder.age($0) < SortOrder.age($1) }, limit: 16) { [$0.contentRating].compactMap { $0 } },
            .init("resolutions", L("Resolution"), order: .these(resolutions)) { [$0.resolutionLabel].compactMap { $0 } },
            .init("hdr", "HDR", beside: "resolutions", name: { _ in "HDR" }) { $0.isHDR ? ["hdr"] : [] },
            .init("countries", L("Country"), limit: 16, shown: 8) { $0.countries },
            .init("studios", L("Studio"), limit: 24, shown: 8) { [$0.studio].compactMap { $0 } },
        ]
    }
    nonisolated private static let resolutions = ["4K", "1080p", "720p", "576p", "SD"]
    nonisolated private static let kinds = [Item.Kind.movie, .show, .season, .episode, .collection, .playlist, .video, .other].map(\.rawValue)
    nonisolated static func kindName(_ kind: String) -> String {
        switch Item.Kind(rawValue: kind) {
        case .movie: L("Films")
        case .show: L("Shows")
        case .season: L("Seasons")
        case .episode: L("Episodes")
        case .collection: L("Collections")
        case .playlist: L("Playlists")
        default: L("Videos")
        }
    }

    // MARK: Rules

    private static var fields: [PartFilterField<Item>] {
        let about = L("About It"), people = L("People"), you = L("You"), file = L("File")
        return [
            .text("title", L("Title"), section: about, hint: L("Word in the title"), suggests: false) { item in
                [item.title, item.originalTitle, item.kind == .episode || item.kind == .season ? item.showName : nil].compactMap { $0 }
            },
            .choice("kind", L("Kind"), section: about, order: .these(kinds), name: { kindName($0) }) { [$0.kind.rawValue] },
            .choice("genre", L("Genre"), section: about) { $0.genres },
            .number("year", L("Year"), section: about, usual: 2000) { $0.year.map(Double.init) },
            .date("released", L("Released"), section: about) { $0.released.flatMap(SortOrder.date) },
            .number("length", L("Duration"), section: about, unit: L("min."), usual: 120, step: 5, starts: .atMost) { $0.seconds > 0 ? ($0.seconds / 60).rounded() : nil },
            .choice("age", L("Age Rating"), section: about, order: .by { SortOrder.age($0) < SortOrder.age($1) }) { [$0.contentRating].compactMap { $0 } },
            .number("critics", L("Critic Rating"), section: about, usual: 7, step: 0.5) { $0.rating },
            .number("audience", L("Audience Rating"), section: about, usual: 7, step: 0.5) { $0.audienceRating },
            .choice("studio", L("Studio"), section: about) { [$0.studio].compactMap { $0 } },
            .choice("country", L("Country"), section: about) { $0.countries },
            .number("episodes", L("Episodes"), section: about, usual: 10) { $0.leafCount.map(Double.init) },

            .text("actor", L("Cast"), section: people) { $0.cast.map(\.name) },
            .text("director", L("Director"), section: people) { $0.directors },
            .text("writer", L("Writer"), section: people) { $0.writers },

            .flag("watched", L("Watched"), section: you, offered: { _ in true }) { $0.isWatched },
            .flag("progress", L("In Progress"), section: you) { $0.isUnderway },
            .date("viewed", L("Last Watched"), section: you, isNeverOld: true) { $0.lastViewedAt.map(day) },
            .number("plays", L("Plays"), section: you, usual: 1, offered: { ($0.viewCount ?? 0) > 0 }) { Double($0.viewCount ?? 0) },
            .number("unwatched", L("Unwatched Episodes"), section: you, usual: 1) { $0.leafCount == nil ? nil : Double($0.unwatchedCount) },
            .number("mine", L("Your Rating"), section: you, unit: "★", usual: 4, step: 0.5, range: 0.5...5) { ($0.userRating ?? 0) > 0 ? $0.userRating! / 2 : nil },
            .flag("favorite", L("Favourite"), section: you, offered: { $0.isFavorite != nil }) { $0.isFavorite == true },
            .flag("watchlist", L("On Watchlist"), section: you, offered: { _ in true }, gather: { items in
                let wanted = Set(items.filter(Watchlist.shared.contains).map(\.id))
                return { wanted.contains($0.id) }
            }),
            .flag("downloaded", L("Downloaded"), section: you, offered: { [.movie, .show, .season, .episode].contains($0.kind) }, gather: { _ in
                // An episode that's here counts for its season and its show.
                let here = Set(Downloads.shared.finished.flatMap { d in [d.id] + [d.item.grandparentRatingKey, d.item.parentRatingKey].compactMap { $0 }.map { (d.item.server ?? "") + "/" + $0 } })
                return { here.contains($0.id) }
            }),
            .date("added", L("Added"), section: you) { $0.addedAt.map(day) },
            .choice("server", L("Server"), section: you, gather: { items in
                let names = Dictionary(uniqueKeysWithValues: Set(items.compactMap(\.server)).compactMap { id in LibraryStore.shared.server(id).map { (id, $0.name) } })
                return { [$0.server.flatMap { names[$0] }].compactMap { $0 } }
            }),

            // Every version of a film counts: with one in 4K, it's there in 4K.
            .choice("resolution", L("Resolution"), section: file, order: .these(resolutions)) { $0.media.compactMap(\.resolutionLabel) },
            .flag("hdr", "HDR", section: file) { $0.isHDR },
            .choice("video", L("Video Format"), section: file, order: .common) { $0.media.compactMap { $0.videoCodec.map(Media.codecName) } },
            .choice("audio", L("Audio Format"), section: file, order: .common) { $0.media.compactMap { $0.audioCodec.map(Media.codecName) } },
            .choice("channels", L("Channels"), section: file, order: .common) { $0.media.compactMap { $0.audioChannels.map(Stream.channelName) } },
            .number("bitrate", L("Bitrate"), section: file, unit: "Mbps", usual: 10) { $0.media.compactMap(\.bitrate).max().map { Double($0) / 1000 } },
            .number("size", L("File Size"), section: file, unit: "GB", usual: 10, starts: .atMost) { item in
                item.media.compactMap { m in m.parts.isEmpty || m.parts.contains { $0.size == nil } ? nil : m.parts.reduce(0) { $0 + Double($1.size ?? 0) } }.max().map { $0 / 1e9 }
            },
        ]
    }
    nonisolated private static func day(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }
}

extension Item {
    /// Begun and not finished, a show too.
    var isUnderway: Bool { kind == .show || kind == .season ? (viewedLeafCount ?? 0) > 0 && unwatchedCount > 0 : progress != nil }
    var isHDR: Bool { media.contains { $0.hdr != nil } }
}

extension PartFilter {
    @MainActor var isEmpty: Bool { !FilmFilter.kit.isOn(self) }
    @MainActor func apply(_ items: [Item]) -> [Item] { FilmFilter.kit.apply(self, items) }
}

// MARK: - On screen

/// The filter button, as the others beside it look.
struct FilterButton: View {
    @Binding var filter: PartFilter
    let items: [Item]
    /// Not where tabs above the list already do that.
    var offersKinds = true
    @State private var open = false

    var body: some View {
        PartFilterButton(filter: $filter, items: items, kit: FilmFilter.kit, hidden: offersKinds ? [] : ["kind"], isOpen: $open)
            .buttonStyle(QuietButton(round: Platform.isTouch, small: true))
            #if DEV
            .onChange(of: Navigator.shared.pressed) { _, what in if what == "Filter" { open.toggle(); Navigator.shared.pressed = nil } }
            #endif
    }
}

/// Everything filtered away.
struct NothingFits: View {
    @Binding var filter: PartFilter
    var kind: Item.Kind?
    var body: some View {
        PartFilterEmpty(filter: $filter, text: kind == .show ? L("No show here fits all those filters.") : kind == .movie ? L("No film here fits all those filters.") : nil)
    }
}
