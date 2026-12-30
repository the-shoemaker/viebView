import SwiftUI

/// Home's shelf of what you mean to watch. What's on your servers plays and opens as anywhere else;
/// what isn't yet shows Plex's poster and leads to asking for it, when Seerr is linked.
struct WatchlistShelf: View {
    let title: String
    let limit: Int
    var menu: AnyView?
    @AppStorage("posterWidth") private var size = CoverSize.standard
    private var list: Watchlist { .shared }

    var body: some View {
        let entries = Array(list.shown.prefix(limit))
        Group {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    // All of it, as far as it's on your servers.
                    let here = list.shown.compactMap { list.local($0) }.map(LibraryStore.shared.fresh)
                    SectionLink(title, action: list.shown.count > limit || list.shown.count > 6 ? { Navigator.shared.open(.covers(title: title, items: here, sort: .own)) } : nil)
                        .contextMenu { if let menu { menu } }
                        .padding(.horizontal, pageMargin)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 18) {
                            ForEach(entries) { entry in
                                Group {
                                    if let item = list.local(entry) { Card(item: LibraryStore.shared.fresh(item)) }
                                    else { WatchCard(entry: entry) }
                                }
                                .frame(width: size.shelf)
                            }
                        }
                        .padding(.horizontal, pageMargin)
                        #if os(macOS)
                        .padding(.top, 10)
                        .padding(.bottom, 12)
                        #endif
                    }
                    #if os(iOS)
                    .scrollClipDisabled()
                    #else
                    .padding(.top, -10)
                    #endif
                }
                .transition(.opacity)
            } else {
                // Something to hang the look below on, while there's nothing to show.
                Color.clear.frame(height: 0)
            }
        }
        .animation(.smooth(duration: 0.35), value: entries.map(\.id))
        .task { await list.refresh() }
    }
}

/// The whole watchlist: what's on your servers first, as in any library, then what isn't yet.
struct WatchlistPage: View {
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @AppStorage("sort.watchlist") private var order = Sorting(.own, reversed: false)
    @AppStorage("filter.watchlist") private var filter = PartFilter()
    private var list: Watchlist { .shared }
    private static let orders: [SortOrder] = [.own, .title, .released, .added, .audience, .critics, .length, .random]

    var body: some View {
        let store = LibraryStore.shared
        let shown = list.shown, all = shown.compactMap { list.local($0).map(store.fresh) }, missing = shown.filter { list.local($0) == nil }
        let here = order.sort(filter.apply(all))
        // Of what isn't on a server only the name, the kind and the year are known: any other filter leaves it out.
        let known = missing.map(\.item), fitting = Set(filter.apply(known).map(\.id)), away = filter.isEmpty ? missing : missing.filter { fitting.contains($0.item.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline) {
                    PageHeading(L("Watchlist"))
                    if !shown.isEmpty { Text(filter.isEmpty ? "\(shown.count)" : L("\(here.count + away.count) of \(shown.count)")).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText()) }
                    Spacer()
                    if all.count > 1 || known.count > 1 { ArrangeControls(order: $order, options: Self.orders, filter: $filter, items: all + known) }
                }
                if !shown.isEmpty { PartFilterChips(filter: $filter, kit: FilmFilter.kit) }
                if !shown.isEmpty, here.isEmpty, away.isEmpty { NothingFits(filter: $filter) }
                if shown.isEmpty {
                    ContentUnavailableView(store.showsDownloads ? "Nothing of It Downloaded" : "Nothing on Your Watchlist", systemImage: "bookmark",
                                           description: Text(store.showsDownloads ? "Without a connection, only what’s on this device is shown." : list.isAvailable ? "Add films and shows with the bookmark on their page, or in any Plex app." : "Sign in to Plex or add a Jellyfin server to keep a watchlist."))
                        .frame(maxWidth: .infinity, minHeight: 360)
                }
                if !here.isEmpty {
                    Covers(items: here, letters: nil).environment(\.sortedBy, order.order)
                }
                if !away.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Not on Your Server").font(.system(size: 19, weight: .bold))
                        LazyVGrid(columns: size.columns, alignment: .leading, spacing: size.rowSpacing) {
                            ForEach(away) { WatchCard(entry: $0) }
                        }
                    }
                }
            }
            .animation(.smooth(duration: 0.35), value: shown.map(\.id))
            .animation(.smooth(duration: 0.3), value: order)
            .pagePadding()
        }
        .task { await list.refresh() }
    }
}

private extension Watchlist.Entry {
    /// For filters, as far as it's known. Not on a server, it has no rating, no genre and no file.
    var item: Item { var item = Item(kind: kind, ratingKey: "away " + id, key: "", title: title); item.year = year; return item }
}

/// On the watchlist, not on any of your servers.
private struct WatchCard: View {
    let entry: Watchlist.Entry
    @State private var hovering = false
    @State private var looking = false
    @AppStorage("posterWidth") private var size = CoverSize.standard

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Artwork(path: entry.poster, pixels: size.width > 180 ? 640 : 400, shape: .rounded(10), symbol: entry.kind == .show ? "tv" : "film")
                .saturation(0.55)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(.black.opacity(0.4), in: .circle).padding(7)
                }
                .overlay { if looking { ProgressView().controlSize(.small).tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.3)).clipShape(.rect(cornerRadius: 10)) } }
                .shadow(color: .black.opacity(0.22), radius: 7, y: 4)
                .scaleEffect(hovering ? 1.02 : 1)
                .padding(.bottom, 7)
            Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Text(Seerr.shared.isLinked ? "Not on Your Server · Ask" : "Not on Your Server").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .onTapGesture { ask() }
        .tip(Seerr.shared.isLinked ? L("Not on your server yet: ask for it") : L("Not on your server yet"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// Seerr goes by The Movie Database's numbers: found by name and year.
    private func ask() {
        guard Seerr.shared.isLinked else { LibraryStore.shared.notice = L("\(entry.title) isn’t on your server yet."); return }
        guard !looking else { return }
        Haptics.tap()
        looking = true
        Task {
            defer { looking = false }
            let found = (try? await Seerr.shared.search(entry.title)) ?? []
            let kind: SeerrTitle.Kind = entry.kind == .show ? .tv : .movie
            let same = found.filter { $0.kind == kind && $0.title.localizedCaseInsensitiveCompare(entry.title) == .orderedSame }
            if let title = same.first(where: { $0.year == entry.year }) ?? same.first ?? found.first(where: { $0.kind == kind }) {
                Navigator.shared.open(.request(title))
            } else {
                LibraryStore.shared.notice = L("Seerr doesn’t know \(entry.title).")
            }
        }
    }
}

/// On a film's or show's page, beside the other round buttons.
struct WatchlistButton: View {
    let item: Item
    @State private var busy = false
    private var list: Watchlist { .shared }

    var body: some View {
        let on = list.contains(item)
        Button {
            guard !busy else { return }
            busy = true
            Task { await list.toggle(item); busy = false }
        } label: {
            Image(systemName: on ? "bookmark.fill" : "bookmark")
                .font(.system(size: 14, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(QuietButton(round: true))
        .tip(on ? L("Remove from Watchlist") : L("Add to Watchlist"))
        .accessibilityLabel(on ? "Remove from Watchlist" : "Add to Watchlist")
    }
}
