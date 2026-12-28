import SwiftUI

private func sized(_ bytes: Int64) -> String {
    let words = ByteCountFormatter(); words.countStyle = .file; words.allowsNonnumericFormatting = false
    return words.string(fromByteCount: bytes)
}

/// A ring that fills up.
struct FillingRing: View {
    let value: Double
    var width: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.18), lineWidth: width)
            Circle().trim(from: 0, to: max(value, 0.025)).stroke(.primary, style: StrokeStyle(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.5), value: value)
        }
        .padding(width / 2)
    }
}

extension Downloads {
    enum Standing: Equatable { case none, loading(Double), done, failed(String) }

    /// Of a film, an episode, or everything that's wanted of a show or season.
    func standing(_ item: Item) -> Standing {
        if item.kind == .show || item.kind == .season {
            let all = episodes(of: item)
            guard !all.isEmpty else { return pack(item) == nil ? .none : .loading(0) }
            if all.allSatisfy(\.isDone) { return .done }
            if let why = all.compactMap(\.problem).first, all.allSatisfy({ $0.isDone || $0.problem != nil }) { return .failed(why) }
            return .loading(all.reduce(0) { $0 + progress($1) } / Double(all.count))
        }
        guard let d = download(item) else { return .none }
        if d.isDone { return .done }
        return d.problem.map { .failed($0) } ?? .loading(progress(d))
    }

    /// "Paused", "Preparing", "43 % · 1.2 of 4.4 GB".
    func line(_ d: Download) -> String {
        if let problem = d.problem { return problem }
        if packing.contains(d.id) { return L("Almost done") }
        let share = progress(d)
        var bits: [String] = []
        if share > 0 {
            bits.append("\(Int(share * 100)) %")
            if d.converts { bits.append(L("about \(sized(d.total))")) } else { bits.append(L("\(sized(d.bytes + (arriving[d.id] ?? 0))) of \(sized(d.total))")) }
        } else { bits.append(L("Waiting")); if d.total > 0 { bits.append(d.converts ? L("about \(sized(d.total))") : sized(d.total)) } }
        if let trouble = troubles[d.id] { bits.append(trouble) }
        return bits.joined(separator: " · ")
    }

    func askToRemove(_ item: Item) {
        let several = item.kind == .show || item.kind == .season
        let bytes = several ? episodes(of: item).reduce(0) { $0 + $1.bytes } : self[item.id]?.bytes ?? 0
        // Hardly begun, there's nothing to lose.
        if !several, self[item.id]?.isDone != true { remove(item); return }
        Navigator.shared.prompt = .ask(Question(title: item.kind == .season ? "Remove \(item.title) of “\(item.showName)” from this device?" : "Remove “\(item.title)” from this device?",
                                                    message: bytes > 0 ? "That frees \(sized(bytes)). It stays on your server." : "It stays on your server.", verb: "Remove") { self.remove(item) })
    }
}

/// The round button on the page of a film, episode, season or show.
struct DownloadButton: View {
    let item: Item
    var mediaID: String?
    /// A press downloads; once it's there or on its way, a menu opens. The one takes the other's place only when everything has come to rest:
    /// a menu that closes folds back into the button it came from, and that has to be there still.
    @State private var isMenu: Bool
    /// What the menu was about, while it closes.
    @State private var last: Download?
    private var downloads: Downloads { .shared }
    private var several: Bool { item.kind == .show || item.kind == .season }

    init(item: Item, mediaID: String? = nil) {
        self.item = item; self.mediaID = mediaID
        _isMenu = State(initialValue: Downloads.shared.standing(item) != .none)
    }

    var body: some View {
        let standing = downloads.standing(item)
        ZStack {
            if several {
                Menu { PackChoices(item: item) } label: { DownloadSign(standing: standing) }.menuButton()
            } else if isMenu {
                Menu {
                    if let d = downloads.download(item) ?? last { Rows(item: item, isDone: d.isDone, problem: d.problem, size: d.isDone ? d.bytes : d.total).equatable() }
                } label: { DownloadSign(standing: standing) }.menuButton().transition(.identity)
            } else {
                Button { Haptics.tap(); if standing == .none { downloads.add(item, mediaID: mediaID) } } label: { DownloadSign(standing: standing) }.buttonStyle(QuietButton(round: true))
                    .contextMenu { if standing == .none { QualityChoices(item: item, mediaID: mediaID) } }
                    .transition(.identity)
            }
        }
        .glassEffectTransition(.identity)
        .onChange(of: downloads.download(item), initial: true) { _, new in if let new { last = new } }
        .onChange(of: item.id) { last = downloads.download(item); isMenu = downloads.standing(item) != .none }
        .task(id: standing == .none) {
            guard isMenu == (standing == .none) else { return }
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            var still = Transaction(); still.disablesAnimations = true
            withTransaction(still) { isMenu = downloads.standing(item) != .none }
        }
        .tip(tip(standing)).accessibilityLabel(tip(standing))
    }

    /// Nothing in here counts along: with every change the system puts the open menu together anew, and a tap in just that moment was lost.
    private struct Rows: View, Equatable {
        let item: Item, isDone: Bool, problem: String?, size: Int64
        nonisolated static func == (a: Rows, b: Rows) -> Bool { a.item.id == b.item.id && a.isDone == b.isDone && a.problem == b.problem && a.size == b.size }
        var body: some View {
            Text(isDone ? L("On this device · \(sized(size))") : problem ?? (size > 0 ? L("Downloading · \(sized(size))") : L("Downloading")))
            if problem != nil { Button("Try Again", systemImage: "arrow.clockwise") { if let d = Downloads.shared.download(item) { Downloads.shared.retry(d) } } }
            Button(isDone ? "Remove Download…" : "Cancel Download", systemImage: "trash", role: .destructive) { Downloads.shared.askToRemove(item) }
        }
    }

    private func tip(_ s: Downloads.Standing) -> String {
        switch s {
        case .none: several ? L("Download episodes") : L("Download to watch without a connection")
        case .loading(let value): downloads.holdUp ?? L("\(Int(value * 100)) % downloaded")
        case .done: L("On this device")
        case .failed(let why): why
        }
    }
}

/// How it stands. All of its signs are always there and only one is seen, so one gives way to the other instead of jumping out of nothing;
/// the ring keeps how full it was while it goes.
private struct DownloadSign: View {
    let standing: Downloads.Standing
    @State private var filled = 0.0
    private var kind: Int { switch standing { case .none: 0; case .loading: 1; case .done: 2; case .failed: 3 } }
    private var value: Double { if case .loading(let value) = standing { value } else { filled } }

    var body: some View {
        ZStack {
            Image(systemName: "arrow.down").fontWeight(.semibold).modifier(Sign(shown: kind == 0, from: 0.5))
            FillingRing(value: value).frame(width: 19, height: 19).overlay { RoundedRectangle(cornerRadius: 1.5).frame(width: 6, height: 6) }.modifier(Sign(shown: kind == 1, from: 0.7))
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 18, weight: .semibold)).modifier(Sign(shown: kind == 2, from: 0.7))
            Image(systemName: "exclamationmark.arrow.circlepath").fontWeight(.semibold).modifier(Sign(shown: kind == 3, from: 0.7))
        }
        .frame(width: 24, height: 24)
        .onChange(of: standing, initial: true) { _, new in if case .loading(let value) = new { filled = value } }
        // Begun anew, it isn't as full as the last one was.
        .onChange(of: kind) { old, new in if old == 0, new == 1, case .loading(let value) = standing { filled = value } }
    }

    private struct Sign: ViewModifier {
        let shown: Bool, from: CGFloat
        func body(content: Content) -> some View {
            // The one goes first, then the other comes: both half there at once are a smudge.
            content.scaleEffect(shown ? 1 : from).opacity(shown ? 1 : 0)
                .animation(shown ? .smooth(duration: 0.32).delay(0.1) : .easeOut(duration: 0.16), value: shown)
                .accessibilityHidden(!shown)
        }
    }
}

/// Which episodes of a show or season to keep here.
struct PackChoices: View {
    let item: Item
    private var downloads: Downloads { .shared }

    var body: some View {
        let pack = downloads.pack(item), here = downloads.episodes(of: item)
        Section(here.isEmpty ? "Download" : "\(here.filter(\.isDone).count) of \(here.count) here · \(sized(here.reduce(0) { $0 + $1.bytes }))") {
            ForEach([Downloads.Pack.Scope.all, .unwatched], id: \.self) { choice($0, pack) }
        }
        Section("And Keep It That Way") {
            ForEach([1, 3, 5, 10], id: \.self) { choice(.next($0), pack) }
        }
        if !here.isEmpty || pack != nil {
            Button("Remove Downloads…", systemImage: "trash", role: .destructive) { downloads.askToRemove(item) }
        }
    }

    private func choice(_ scope: Downloads.Pack.Scope, _ pack: Downloads.Pack?) -> some View {
        Toggle(scope.title, isOn: Binding(get: { pack?.scope == scope }, set: { _ in downloads.add(item, scope: scope) }))
    }
}

private struct QualityChoices: View {
    let item: Item
    var mediaID: String?
    var body: some View {
        let media = item.media.first { $0.id == mediaID } ?? item.media.first
        ForEach(DownloadQuality.allCases) { q in
            // One the file is smaller than already would be the same as the original.
            if q == .original || media.map({ q.converts($0, seconds: item.seconds) }) ?? true {
                Button { Downloads.shared.add(item, quality: q, mediaID: mediaID) } label: {
                    Text(q.title + (media.map { " · " + (q == .original ? sized(q.estimate($0, seconds: item.seconds)) : L("about \(sized(q.estimate($0, seconds: item.seconds)))")) } ?? ""))
                }
            }
        }
    }
}

/// In the menu of anything that can be downloaded.
struct DownloadMenu: View {
    let item: Item
    private var downloads: Downloads { .shared }
    var body: some View {
        if item.kind == .show || item.kind == .season {
            Menu("Download", systemImage: "arrow.down.circle") { PackChoices(item: item) }
        } else if item.kind == .movie || item.kind == .episode {
            switch downloads.standing(item) {
            case .none:
                Button("Download", systemImage: "arrow.down.circle") { downloads.add(item) }
                Menu("Download As", systemImage: "arrow.down.circle.dotted") { QualityChoices(item: item) }
            case .loading: Button("Cancel Download", systemImage: "xmark.circle") { downloads.remove(item) }
            case .failed: Button("Try Download Again", systemImage: "arrow.clockwise") { downloads.add(item) }
            case .done: Button("Remove Download…", systemImage: "trash", role: .destructive) { downloads.askToRemove(item) }
            }
        }
    }
}

/// Small sign on a picture or beside a title: here, or on its way.
struct DownloadMark: View {
    let item: Item
    var onPicture = true
    @AppStorage("downloadMarks") private var shows = true
    var body: some View {
        let here = Downloads.shared.here.contains(item.id), coming = !here && Downloads.shared.coming.contains(item.id)
        ZStack {
            if shows, here || coming, !LibraryStore.shared.showsDownloads {
                Group {
                    if here { Image(systemName: "arrow.down").font(.system(size: 9.5, weight: .bold)) }
                    else { Coming(id: item.id) }
                }
                .foregroundStyle(onPicture ? .white : .secondary)
                .frame(width: 21, height: 21)
                .background { if onPicture { Circle().fill(.black.opacity(0.5)) } }
                .overlay { if onPicture { Circle().strokeBorder(.white.opacity(here ? 0.28 : 0), lineWidth: 0.5) } }
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                .accessibilityLabel(here ? "Downloaded" : "Downloading")
            }
        }
        .animation(.smooth(duration: 0.3), value: here)
        .animation(.smooth(duration: 0.3), value: coming)
    }
    /// Apart, so only this follows every step.
    private struct Coming: View {
        let id: String
        var body: some View { FillingRing(value: Downloads.shared[id].map(Downloads.shared.progress) ?? 0, width: 2).frame(width: 13, height: 13) }
    }
}

/// How much is on its way, for the sidebar. Only there while something is.
struct DownloadBadge: View {
    private var downloads: Downloads { .shared }
    var body: some View {
        let coming = downloads.coming.count
        ZStack {
            if coming > 0 { Ring(count: coming).transition(.opacity) }
        }
        .animation(.smooth(duration: 0.25), value: coming > 0)
    }
    private struct Ring: View {
        let count: Int
        var body: some View {
            let all = Downloads.shared.unfinished.filter { $0.problem == nil }
            HStack(spacing: 5) {
                if count > 1 { Text("\(count)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary) }
                FillingRing(value: all.isEmpty ? 0 : all.reduce(0) { $0 + Downloads.shared.progress($1) } / Double(all.count), width: 2).frame(width: 14, height: 14)
            }
            .opacity(Downloads.shared.holdUp == nil ? 1 : 0.45)
        }
    }
}

// MARK: - The page

/// Everything on this device and on its way here.
struct DownloadsPage: View {
    private var downloads: Downloads { .shared }
    private var store: LibraryStore { .shared }
    @AppStorage("downloadsOrder") private var order = Order.newest
    @AppStorage("downloadsOpen") private var open = ""
    @AppStorage("posterWidth") private var size = CoverSize.standard

    enum Order: String, CaseIterable, Identifiable { case newest, name, size, watched
        var id: String { rawValue }
        var title: String { switch self { case .newest: L("Newest First"); case .name: L("Name"); case .size: L("Size"); case .watched: L("Watched First") } }
    }
    private struct Show: Identifiable { let id: String; let item: Item; let all: [Download]; var bytes: Int64 { all.reduce(0) { $0 + $1.bytes } }; var added: Date { all.map(\.added).max() ?? .distantPast } }

    private var films: [Download] {
        let all = downloads.finished.filter { $0.item.kind != .episode }
        return switch order {
        case .newest: all.sorted { $0.added > $1.added }
        case .name: all.sorted { $0.item.sortKey.localizedStandardCompare($1.item.sortKey) == .orderedAscending }
        case .size: all.sorted { $0.bytes > $1.bytes }
        case .watched: all.sorted { ($0.item.isWatched ? 0 : 1, $0.item.sortKey) < ($1.item.isWatched ? 0 : 1, $1.item.sortKey) }
        }
    }
    private var shows: [Show] {
        let all = Dictionary(grouping: downloads.finished.filter { $0.item.kind == .episode }) { ($0.item.server ?? "") + "/" + ($0.item.grandparentRatingKey ?? $0.item.showName) }.map { key, all -> Show in
            let e = all[0].item
            var show = downloads.shelves[key] ?? Item(kind: .show, ratingKey: e.grandparentRatingKey ?? "", key: "", title: e.showName, thumb: e.showThumb, art: e.showArt, server: e.server, isPartial: true)
            if show.thumb == nil { show.thumb = e.showThumb }
            return Show(id: key, item: show, all: all.sorted { ($0.item.parentIndex ?? 0, $0.item.index ?? 0) < ($1.item.parentIndex ?? 0, $1.item.index ?? 0) })
        }
        return switch order {
        case .newest: all.sorted { $0.added > $1.added }
        case .name: all.sorted { $0.item.sortKey.localizedStandardCompare($1.item.sortKey) == .orderedAscending }
        case .size: all.sorted { $0.bytes > $1.bytes }
        case .watched: all.sorted { a, b in a.all.filter(\.item.isWatched).count > b.all.filter(\.item.isWatched).count }
        }
    }

    var body: some View {
        let coming = downloads.unfinished, films = films, shows = shows
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                header(coming)
                if coming.isEmpty, films.isEmpty, shows.isEmpty {
                    ContentUnavailableView("Nothing Downloaded", systemImage: "arrow.down.circle", description: Text(Downloads.auto ? "What you’re in the middle of comes here by itself." : "Films, episodes and whole shows can be downloaded from their pages and menus, to watch without a connection. In Settings, what’s next to watch can come by itself."))
                        .frame(maxWidth: .infinity, minHeight: 340)
                }
                if !coming.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("On Their Way").font(.system(size: 19, weight: .bold))
                        LazyVStack(spacing: 0) { ForEach(coming) { d in ComingRow(id: d.id).id(d.id).transition(.opacity) } }.padding(.horizontal, -rowInset)
                    }
                }
                if !films.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Films").font(.system(size: 19, weight: .bold))
                        LazyVGrid(columns: size.columns, alignment: .leading, spacing: size.rowSpacing) {
                            ForEach(films) { d in Card(item: store.fresh(d.item), subtitle: sized(d.bytes)).transition(.scale(scale: 0.92).combined(with: .opacity)) }
                        }
                    }
                }
                if !shows.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Shows").font(.system(size: 19, weight: .bold))
                        LazyVStack(spacing: 4) { ForEach(shows) { group($0) } }.padding(.horizontal, -rowInset)
                    }
                }
            }
            .animation(.smooth(duration: 0.3), value: order)
            .animation(.smooth(duration: 0.3), value: coming.map(\.id))
            .environment(\.marksDownloads, false)
            .pagePadding()
            .holdsPlace()
        }
        #if os(iOS)
        .toolbar {
            if coming.contains(where: { $0.problem == nil }) {
                ToolbarItem(placement: .topBarTrailing) { Button(downloads.isPaused ? "Go on" : "Pause all", systemImage: downloads.isPaused ? "play.fill" : "pause.fill") { Haptics.tap(); withAnimation(.smooth(duration: 0.25)) { downloads.isPaused.toggle() } }.contentTransition(.symbolEffect(.replace)) }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) { Menu("More", systemImage: "ellipsis") { choices(coming) } }
        }
        #endif
    }

    @ViewBuilder private func choices(_ coming: [Download]) -> some View {
        Picker("Sort By", selection: $order) { ForEach(Order.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline)
        Section {
            if coming.contains(where: { $0.problem != nil }) { Button("Try All Again", systemImage: "arrow.clockwise") { downloads.retryAll() } }
            let seen = downloads.finished.filter { store.fresh($0.item).isWatched }
            Button("Remove Watched…", systemImage: "checkmark.circle", role: .destructive) {
                Navigator.shared.prompt = .ask(Question(title: seen.count == 1 ? "Remove \(seen.count) watched download?" : "Remove \(seen.count) watched downloads?", message: "That frees \(sized(seen.reduce(0) { $0 + $1.bytes })). They stay on your server.", verb: "Remove") { downloads.removeWatched() })
            }.disabled(seen.isEmpty)
            Button("Remove All…", systemImage: "trash", role: .destructive) { DownloadSettings.askToRemoveAll() }.disabled(downloads.list.isEmpty)
        }
        Section { Button("Download Settings…", systemImage: "gearshape") { SettingsPart.downloads.open() } }
    }

    @ViewBuilder private func header(_ coming: [Download]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                PageHeading(L("Downloads"))
                Spacer()
                #if os(macOS)
                if coming.contains(where: { $0.problem == nil }) {
                    Button { Haptics.tap(); withAnimation(.smooth(duration: 0.25)) { downloads.isPaused.toggle() } } label: { Image(systemName: downloads.isPaused ? "play.fill" : "pause.fill").contentTransition(.symbolEffect(.replace)) }
                        .buttonStyle(QuietButton(round: true)).tip(downloads.isPaused ? L("Go on") : L("Pause all")).accessibilityLabel(downloads.isPaused ? "Go on" : "Pause all")
                }
                Menu { choices(coming) } label: { Image(systemName: "ellipsis") }.menuButton().accessibilityLabel("More")
                #endif
            }
            HStack(spacing: 6) {
                Text(overview(coming)).monospacedDigit().contentTransition(.numericText())
            }
            .font(.system(size: Platform.isPhone ? 15 : 13)).foregroundStyle(.secondary)
        }
    }

    private func overview(_ coming: [Download]) -> String {
        var bits: [String] = []
        if downloads.size > 0 { bits.append(L("\(sized(downloads.size)) on this device")) }
        bits.append(L("\(sized(Storage.free)) free"))
        let moving = coming.filter { $0.problem == nil }
        if !moving.isEmpty {
            if let hold = downloads.holdUp { bits.append(hold) }
            else if let speed = downloads.speed, speed > 1000 {
                bits.append(sized(Int64(speed)) + "/s")
                let left = moving.reduce(0.0) { $0 + Double($1.total) * (1 - downloads.progress($1)) } / speed
                if left > 5, left < 200_000 { bits.append(left < 60 ? L("less than a minute left") : L("\(left.spoken) left")) }
            }
        }
        return bits.joined(separator: " · ")
    }

    @ViewBuilder private func group(_ show: Show) -> some View {
        let isOpen = open == show.id
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Artwork(path: show.item.posterImage, pixels: 160, shape: .rounded(6), symbol: "tv").frame(width: 46, height: 69)
                VStack(alignment: .leading, spacing: 3) {
                    Text(show.item.title).font(.system(size: Platform.isPhone ? 16 : 14, weight: .semibold)).lineLimit(1)
                    Text([L(show.all.count, "\(show.all.count) episode", "\(show.all.count) episodes"), sized(show.bytes), kept(show)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: Platform.isPhone ? 13.5 : 12)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 30, height: 30)
            }
            .padding(.vertical, 7).padding(.horizontal, rowInset)
            .contentShape(Rectangle())
            .onTapGesture { Haptics.tap(); withAnimation(.smooth(duration: 0.32)) { open = isOpen ? "" : show.id } }
            .itemMenu { ItemMenu(item: show.item) }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            if isOpen {
                VStack(spacing: 0) { ForEach(show.all) { HereRow(download: $0) } }
                    .padding(.leading, Platform.isPhone ? 0 : 60)
                    .transition(.opacity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(isOpen ? 0.045 : 0)))
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
    }

    private func kept(_ show: Show) -> String? {
        if let pack = downloads.pack(show.item) { return Platform.isPhone ? pack.scope.short : pack.scope.title }
        return show.all.allSatisfy { $0.origin == .auto } ? L("Automatic") : nil
    }
}

/// One that's still coming. It follows its download by itself, so the page around it stays still.
private struct ComingRow: View {
    let id: String
    @State private var hovering = false
    private var downloads: Downloads { .shared }

    var body: some View {
        if let d = downloads[id] {
            HStack(spacing: 14) {
                Artwork(path: d.item.kind == .episode ? d.item.stillImage : d.item.backdropImage ?? d.item.posterImage, pixels: 240, shape: .rounded(6), symbol: "film", aspect: 16 / 9, fallback: d.item.stillFallback)
                    .frame(width: 92, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(d.item.kind == .episode ? "\(d.item.showName) · \(d.item.episodeLabel ?? d.item.title)" : d.item.title).font(.system(size: Platform.isPhone ? 16 : 14, weight: .semibold)).lineLimit(1)
                    Text(downloads.line(d)).font(.system(size: Platform.isPhone ? 13.5 : 12)).foregroundStyle(d.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).monospacedDigit().lineLimit(2)
                    if d.problem == nil {
                        Capsule().fill(.primary.opacity(0.14)).frame(height: 3.5)
                            .overlay(alignment: .leading) { GeometryReader { geo in Capsule().fill(.primary.opacity(0.85)).frame(width: geo.size.width * downloads.progress(d)).animation(.smooth(duration: 0.5), value: downloads.progress(d)) } }
                    }
                }
                if d.problem != nil {
                    Button { Haptics.tap(); downloads.retry(d) } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(QuietButton(round: true, small: true)).tip(L("Try again")).accessibilityLabel(L("Try again"))
                }
                Button { Haptics.tap(); downloads.remove(d.item) } label: { Image(systemName: "xmark") }.buttonStyle(QuietButton(round: true, small: true)).tip(L("Cancel")).accessibilityLabel(L("Cancel"))
            }
            .padding(.vertical, 7).padding(.horizontal, rowInset)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
            .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
            .itemMenu {
                Button("Download First", systemImage: "arrow.up.to.line") { downloads.first(d) }
                ItemMenu(item: d.item)
            }
        }
    }
}

/// An episode that's here.
private struct HereRow: View {
    let download: Download
    @State private var hovering = false
    var body: some View {
        let item = LibraryStore.shared.fresh(download.item)
        HStack(spacing: 12) {
            Artwork(path: item.stillImage, pixels: 240, shape: .rounded(6), symbol: "play.rectangle", aspect: 16 / 9, fallback: item.stillFallback)
                .overlay { PosterMarks(item: item, radius: 6, wide: true, download: false) }
                .frame(width: 92, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: Platform.isPhone ? 15 : 13.5, weight: .medium)).lineLimit(1)
                Text([item.episodeLabel, item.isTicked ? L("Watched") : nil, sized(download.bytes), download.converts ? download.quality.title : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: Platform.isPhone ? 13 : 12)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { Haptics.tap(); Downloads.shared.remove(download.item) } label: { Image(systemName: "trash").font(.system(size: Platform.isPhone ? 15 : 13)).frame(width: 32, height: 32).contentShape(Rectangle()) }
                .buttonStyle(FeltButton()).foregroundStyle(.secondary).opacity(hovering || Platform.hasTouch ? 1 : 0).tip(L("Remove from this device")).accessibilityLabel(L("Remove \(item.title)"))
        }
        .padding(.vertical, 6).padding(.horizontal, rowInset)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(hovering ? 0.05 : 0)))
        .contentShape(Rectangle())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .onTapGesture { Haptics.tap(); Begin.play(item) }
        .itemMenu { ItemMenu(item: item) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityHint("Plays")
    }
}

// MARK: - Settings

struct DownloadSettings: View {
    private var downloads: Downloads { .shared }
    private var store: LibraryStore { .shared }
    @AppStorage("downloadQuality") private var quality = DownloadQuality.original
    @AppStorage("downloadsOnMobile") private var mobile = false
    @AppStorage("playsSmallDownloads") private var small = false
    @AppStorage("autoDownload") private var auto = false
    @AppStorage("autoEpisodes") private var episodes = 3
    @AppStorage("autoMovies") private var movies = true
    @AppStorage("autoLimitGB") private var limit = 20
    @AppStorage("downloadsKeepWatched") private var keep = 1.0
    @AppStorage("downloadsRemovePicked") private var removesPicked = false
    @AppStorage("downloadsNotify") private var notify = Downloads.Notify.picked
    @AppStorage("showsOutage") private var badge = true
    @AppStorage("downloadMarks") private var marks = true

    static func askToRemoveAll() {
        Navigator.shared.prompt = .ask(Question(title: "Remove all downloads?", message: "That frees \(sized(Downloads.shared.size)). Everything stays on your server.", verb: "Remove All") { Downloads.shared.removeAll() })
    }

    var body: some View {
        PartCard {
            LabeledContent("Used by Downloads", value: sized(downloads.size)).partSpot("Used by Downloads")
            LabeledContent("Free Space", value: sized(Storage.free)).partSpot("Free Space")
            if !downloads.list.isEmpty {
                AskRow("Remove All Downloads", "Remove…", Question(title: "Remove all downloads?", message: "That frees \(sized(downloads.size)). Everything stays on your server.", verb: "Remove All") { downloads.removeAll() }).partSpot("Remove All Downloads")
            }
        }
        PartCard(note: quality != .original ? "Only one language and your subtitles. viebView has to stay open while the server makes the smaller version." : nil) {
            PartPicker("Download Quality", selection: $quality) { ForEach(DownloadQuality.allCases) { q in Text(q == .original ? q.title : "\(q.title) · \(q.detail)").tag(q) } }.partSpot("Download Quality")
            Switch(Platform.isTouch ? "Download on Mobile Data" : "Download on Mobile Hotspots", isOn: $mobile).onChange(of: mobile) { downloads.circumstancesChanged() }
            if quality != .original { Switch("Play Downloads Even When Online", isOn: $small) }
        }
        PartCard(note: auto ? "For shows in Continue Watching." : nil) {
            Switch("Download Next Episodes Automatically", isOn: $auto.animation(.smooth(duration: 0.3)))
            if auto {
                PartPicker("Episodes Ahead", selection: $episodes) { ForEach([1, 2, 3, 4, 5, 8, 10], id: \.self) { Text("\($0)").tag($0) } }.partSpot("Episodes Ahead")
                Switch("Include Films in Progress", isOn: $movies)
                PartPicker("Storage Limit", selection: $limit) { ForEach([5, 10, 20, 50, 100, 200, 500], id: \.self) { Text("\($0) GB").tag($0) } }.partSpot("Storage Limit")
            }
        }
        PartCard {
            PartPicker("Delete After Watching", selection: $keep) {
                Text("Right Away").tag(0.0)
                Text("After 1 Day").tag(1.0); Text("After 3 Days").tag(3.0); Text("After 1 Week").tag(7.0); Text("After 1 Month").tag(30.0)
                Text("Never").tag(-1.0)
            }
            .partSpot("Delete After Watching")
            if keep >= 0 { Switch("Include Manual Downloads", isOn: $removesPicked) }
        }
        PartCard {
            PartPicker("Notify When Finished", selection: $notify) { ForEach(Downloads.Notify.allCases) { Text($0.title).tag($0) } }.partSpot("Notify When Finished")
                .onChange(of: notify) { if notify != .off { Screens.askForNotices(.downloads, switched: true) } }
        }
        PartCard("Offline", note: "Offline Mode only shows downloads and never connects. Your progress is synced afterwards.") {
            Switch("Offline Mode", isOn: Binding(get: { store.offlineMode }, set: { store.offlineMode = $0 }))
            Switch("Offline Badge", isOn: $badge)
            Switch("Mark Downloaded Items", isOn: $marks)
        }
        .onChange(of: "\(auto) \(episodes) \(movies) \(limit) \(keep) \(removesPicked)") { downloads.plan(after: 2) }
    }
}
