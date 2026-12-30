import SwiftUI

/// A poster with what you've seen of it: a bar for where you stopped, a tick when it's done, how many episodes are left.
struct Poster: View {
    let item: Item
    var pixels = 400
    var radius: CGFloat = 10
    var marks = true

    var body: some View {
        Artwork(path: item.posterImage, pixels: pixels, shape: .rounded(radius), symbol: item.kind == .show ? "tv" : "film")
            .overlay { if marks { PosterMarks(item: item, radius: radius) } }
    }
}

/// Progress, ticks and counts on top of a picture.
struct PosterMarks: View {
    let item: Item
    var radius: CGFloat = 10
    var wide = false
    var download = true
    /// Where nothing beside an episode's picture says that you've seen it.
    var ticks = false
    @Environment(\.marksDownloads) private var marksDownloads
    private var extras: Extras { .shared }

    var body: some View {
        ZStack {
            // Watched before and being watched again counts too: there's a place to go back to.
            if let progress = item.progress {
                VStack {
                    Spacer()
                    Capsule().fill(.black.opacity(0.45))
                        .overlay(alignment: .leading) { GeometryReader { geo in Capsule().fill(.white).frame(width: max(4, geo.size.width * progress)) } }
                        .frame(height: wide ? 4 : 3.5)
                        .padding(.horizontal, wide ? 10 : 8).padding(.bottom, wide ? 9 : 8)
                }
                .transition(.opacity)
            }
            if download, marksDownloads, item.kind == .movie || item.kind == .episode {
                DownloadMark(item: item).padding(7).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if item.kind == .movie || item.kind == .show || item.kind == .season || wide, let name = LibraryStore.shared.origin(of: item) {
                OriginMark(name: name).padding(7).padding(.bottom, item.progress != nil ? 9 : 0).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            if extras.watchedMarks {
                VStack {
                    HStack {
                        Spacer()
                        // Plain fills, not glass: glass this small drew solid for its first frames and only then turned see-through.
                        if item.isTicked, item.kind != .episode || !wide || ticks {
                            Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(Circle().fill(.black.opacity(0.5)))
                                .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        } else if item.kind == .show || item.kind == .season, item.unwatchedCount > 0, (item.viewedLeafCount ?? 0) > 0 || item.kind == .season {
                            Text("\(item.unwatchedCount)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 7).frame(minWidth: 21, minHeight: 21)
                                .background(Capsule().fill(.black.opacity(0.5)))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    Spacer()
                }
                .padding(7)
            }
        }
        .animation(.smooth(duration: 0.3), value: item.isTicked)
        .animation(.smooth(duration: 0.3), value: item.progress)
        .allowsHitTesting(false)
    }
}

/// From a server that isn't yours: its first letter, small, in a corner. The name comes under the pointer, and stands on its page.
struct OriginMark: View {
    let name: String
    var body: some View {
        Text(String(name.first { $0.isLetter || $0.isNumber } ?? "?").uppercased()).font(.system(size: 10.5, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            .frame(width: 21, height: 21)
            .background(Circle().fill(.black.opacity(0.5)))
            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
            .accessibilityLabel("On \(name)")
    }
}

/// Poster, title and a line under it. A play button appears under the pointer.
struct Card: View {
    let item: Item
    /// Above the progress bar, when there is one.
    private var badge: CoverBadge { item.progress != nil ? .raised : .corner }
    var subtitle: String?
    /// Who it is in a list that turns into this grid, if not the item itself.
    var flight: String?
    /// Instead of opening its page, when the card stands for more than itself (a day's episodes in History).
    var tap: (() -> Void)? = nil
    /// Instead of its title, and a line more.
    var heading: String?
    var detail: String?
    @State private var hovering = AppInfo.pretendsHover
    @State private var spot = UUID()
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @Environment(\.sortedBy) private var sortedBy
    private var nav: Navigator { .shared }
    private static func pixels(_ size: CoverSize) -> Int { size.width > 180 ? 640 : 400 }
    /// In the size covers have now.
    static func picture(_ item: Item) -> PicturesAhead.Wanted? { picture(item, (UserDefaults.standard.object(forKey: "posterWidth") as? Int).map(CoverSize.init(rawValue:)) ?? .standard) }
    static func picture(_ item: Item, _ size: CoverSize) -> PicturesAhead.Wanted? { item.posterImage.map { .init(path: $0, size: pixels(size)) } }

    var body: some View {
        let line = subtitle ?? facts(item, sortedBy: sortedBy)
        VStack(alignment: .leading, spacing: 2) {
            Poster(item: item, pixels: Self.pixels(size))
                .shadow(color: .black.opacity(0.22), radius: 7, y: 4)
                .overlay {
                    ZStack {
                        if hovering, !CoverSource.isAway(spot) {
                            PlayBadge(badge: badge) { Begin.play(item) }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: CoverSource.isAway(spot))
                }
                .modifier(CoverSource(id: spot, hovering: hovering))
                .morphs(flight ?? item.id, .picture)
                .padding(.bottom, 7)
            // An episode on its own: the show is what you recognise.
            Text(heading ?? (item.kind == .episode && !item.showName.isEmpty ? item.showName : item.title)).font(.system(size: 13, weight: .medium)).lineLimit(1).morphs(flight ?? item.id, .words)
            Text(line.isEmpty ? " " : line).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).contentTransition(.opacity).morphs(flight ?? item.id)
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).morphs(flight ?? item.id) }
        }
        .contentShape(Rectangle())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside }; if tap == nil { PagesAhead.shared.pointer(on: item, inside) } }
        .onTapGesture { Haptics.tap(); if let tap { tap() } else { nav.open(item, from: spot, radius: 10, badge: hovering ? badge : nil) } }
        .modifier(TestPress(key: item.ratingKey) { nav.open(item, from: spot, radius: 10) })
        .itemMenu { ItemMenu(item: item) }
        .tip(item.originalTitle.map { "\(item.title) (\($0))" } ?? item.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { nav.open(item) }
    }
}

/// In test runs a card can be pressed by name, its zoom and all. Otherwise nothing is attached.
struct TestPress: ViewModifier {
    let key: String
    let press: () -> Void
    func body(content: Content) -> some View {
        if AppInfo.isDriven {
            content.onChange(of: Navigator.shared.pressed) { _, new in if new == key { Navigator.shared.pressed = nil; press() } }
        } else { content }
    }
}

/// A wide picture: an episode's still or a film's backdrop. For Continue Watching and episodes.
struct WideCard: View {
    let item: Item
    var width: CGFloat = 300
    /// Among episodes of one season, whose show and season stand above them: the length on the picture, below it which one it is, then its title.
    var inSeason = false
    /// Instead of a page of its own.
    var open: ((Item) -> Void)?
    @State private var hovering = false
    private var nav: Navigator { .shared }
    private static func pixels(_ width: CGFloat) -> Int { width > 340 ? 960 : 640 }
    static func picture(_ item: Item, width: CGFloat) -> PicturesAhead.Wanted? {
        (item.stillImage.flatMap { ImageLoader.shared.isBlank($0) ? nil : $0 } ?? item.stillFallback).map { .init(path: $0, size: pixels(width)) }
    }

    private var title: String { item.kind == .episode && !inSeason ? item.showName : item.kind == .episode ? item.index.map { L("Episode \($0)") } ?? item.title : item.title }
    private var left: String? { item.resumeSeconds.flatMap { item.seconds > 0 ? L("\(Int(((item.seconds - $0) / 60).rounded(.up))) min left") : nil } }
    private var line: String {
        var bits: [String] = []
        if item.kind == .episode {
            if !inSeason { bits.append(contentsOf: [item.episodeLabel].compactMap { $0 }) }
            if !inSeason || item.index != nil { bits.append(item.title) }
        } else if let year = item.year { bits.append(String(year)) }
        if !inSeason, let left { bits.append(left) }
        if let mine = Mine.fact(item) { bits.append(mine) }
        return bits.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Artwork(path: item.stillImage, pixels: Self.pixels(width), shape: .rounded(10), symbol: "play.rectangle", aspect: 16 / 9, fallback: item.stillFallback)
                .overlay { if inSeason, item.seconds > 0 { LengthMark(text: left ?? item.seconds.spoken, raised: item.progress != nil) } }
                .overlay { PosterMarks(item: item, wide: true, ticks: inSeason) }
                .shadow(color: .black.opacity(0.2), radius: 7, y: 4)
                .overlay {
                    if hovering {
                        // The button in the middle plays; anywhere else on the card opens its page.
                        ZStack {
                            Color.black.opacity(0.22).allowsHitTesting(false)
                            Button { Haptics.tap(); Begin.play(item) } label: {
                                Image(systemName: "play.fill").font(.system(size: 18)).frame(width: 46, height: 46).contentShape(Circle())
                            }
                            .buttonStyle(FeltButton())
                            .glassEffect(.regular.interactive(), in: .circle)
                            .tip(item.resumeSeconds != nil ? L("Resume") : L("Play"))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .transition(.opacity)
                    }
                }
                #if os(iOS)
                // No pointer to aim with: the picture plays, the words under it open the page.
                .onTapGesture { Haptics.tap(); Begin.play(item) }
                #endif
                .padding(.bottom, 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: inSeason ? (Platform.isPhone ? 17 : 15.5) : 13, weight: inSeason ? .semibold : .medium)).lineLimit(1)
                Text(line.isEmpty ? " " : line).font(.system(size: inSeason && Platform.isPhone ? 13 : 12)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            #if os(iOS)
            .onTapGesture { Haptics.tap(); if let open { open(item) } else { nav.open(item) } }
            #endif
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside }; if open == nil { PagesAhead.shared.pointer(on: item, inside) } }
        #if os(macOS)
        .onTapGesture { Haptics.tap(); if let open { open(item) } else { nav.open(item) } }
        #endif
        .itemMenu { ItemMenu(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Play") { Begin.play(item) }
        .accessibilityHint("Opens its page")
    }
}

/// How long it is, or how much is left, small in the corner of its picture, on just enough shade to be read.
private struct LengthMark: View {
    let text: String
    /// Above the bar of how far you are.
    let raised: Bool
    var body: some View {
        Text(text).font(.system(size: Platform.isPhone ? 12.5 : 12, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            .padding(.trailing, 10).padding(.bottom, raised ? 18 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .background { LinearGradient(gradient: .eased(.black, [(0, 0.6), (1, 0)]), startPoint: .bottomTrailing, endPoint: .init(x: 0.6, y: 0.4)) }
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .allowsHitTesting(false)
    }
}

/// How wide posters are, everywhere, in points.
struct CoverSize: RawRepresentable, Equatable {
    var rawValue: Int
    #if os(macOS)
    static let range = 96.0...260.0, usual = 150
    #else
    // Three across on a phone held upright.
    static let range = 80.0...180.0, usual = 100
    #endif
    static let standard = CoverSize(rawValue: usual)

    var width: CGFloat { CGFloat(rawValue) }
    var spacing: CGFloat { min(max(width * 0.14, 12), 26) }
    var columns: [GridItem] { [GridItem(.adaptive(minimum: width, maximum: width * 1.45), spacing: spacing, alignment: .top)] }
    var rowSpacing: CGFloat { min(max(width * 0.17, 16), 28) }
    func perRow(_ inner: CGFloat) -> Int { max(1, Int((inner + spacing) / (width + spacing))) }
    /// On shelves, which scroll sideways.
    var shelf: CGFloat { width }
}

/// Small and large posters with a slider between them.
struct CoverSizeSlider: View {
    @AppStorage("posterWidth") private var size = CoverSize.standard

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.grid.3x2.fill").font(.system(size: 13)).foregroundStyle(.secondary)
            Slider(value: Binding(get: { Double(size.rawValue) }, set: { new in
                let new = CoverSize(rawValue: Int((new / 4).rounded()) * 4)
                guard new != size else { return }
                if new.rawValue / 20 != size.rawValue / 20 { Haptics.tick() }
                withAnimation(.smooth(duration: 0.25)) { size = new }
            }), in: CoverSize.range) { Text("Poster Size") }
                .labelsHidden()
                .accessibilityLabel("Poster Size")
            Image(systemName: "rectangle.portrait.fill").font(.system(size: 17)).foregroundStyle(.secondary)
        }
    }
}

/// Sort, filter, and grid or list, at the top right of every library.
struct ArrangeControls: View {
    @Binding var order: Sorting
    let options: [SortOrder]
    var filter: Binding<PartFilter>?
    var items: [Item] = []
    var offersKinds = true
    /// Plays what's shown here in no order.
    var shuffle: (() -> Void)?
    @State private var sizing = false
    private var nav: Navigator { .shared }

    var body: some View {
        let asList = nav.asList
        HStack(spacing: 8) {
            if let shuffle { ShuffleButton(run: shuffle, small: true) }
            if let filter { FilterButton(filter: filter, items: items, offersKinds: offersKinds) }
            SortMenu(sorting: $order, options: options) { if !asList { Divider(); Button("Poster Size…", systemImage: "square.resize") { sizing = true } } }
                .popover(isPresented: $sizing, arrowEdge: Platform.below) { CoverSizeSlider().frame(width: 260).padding(18).presentationCompactAdaptation(.popover) }
            Button { Haptics.pick(); withAnimation(Morph.move) { nav.asList.toggle() } } label: {
                Image(systemName: asList ? "square.grid.2x2" : "list.bullet").contentTransition(.symbolEffect(.replace.downUp))
            }
            .buttonStyle(QuietButton(round: true, small: true))
            .tip(asList ? L("Show as grid") : L("Show as list"))
            .accessibilityLabel(asList ? "Show as grid" : "Show as list")
        }
        // One line, whatever the text size.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// Posters as a grid or a list, whichever you last chose.
struct Covers: View {
    let items: [Item]
    var letters: [LetterSection]?
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var width: CGFloat = 900

    var body: some View {
        Morphing(!Navigator.shared.asList) {
            LazyVStack(spacing: 0) {
                if let letters { ForEach(letters) { part in Section { rows(part.items) } header: { header(part) } } } else { rows(items) }
            }
            .padding(.horizontal, -rowInset)
        } second: {
            // One unbroken grid: headings would leave half-empty rows. The letters at the side still jump to the first of each.
            LazyVGrid(columns: size.columns, alignment: .leading, spacing: size.rowSpacing) {
                let firsts = Dictionary(uniqueKeysWithValues: (letters ?? []).compactMap { part in part.items.first.map { ($0.id, part.letter) } })
                ForEach(items) { item in
                    if let letter = firsts[item.id] { Card(item: item).id("letter-" + letter) } else { Card(item: item) }
                }
            }
        }
        .measuresWidth { width = $0 }
    }

    private func rows(_ items: [Item]) -> some View { ForEach(items) { ItemRow(item: $0, width: width) } }
    private func header(_ part: LetterSection) -> some View {
        Text(part.letter).font(.system(size: 15, weight: .bold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 14).padding(.bottom, 4).padding(.leading, rowInset)
            .morphs()
            .accessibilityAddTraits(.isHeader)
            .id("letter-" + part.letter)
    }
}

struct LetterSection: Identifiable {
    let letter: String
    var items: [Item]
    var id: String { letter }

    /// Nil when the order isn't alphabetical, or the list is short enough to see at a glance.
    static func parts(of items: [Item], by order: SortOrder) -> [LetterSection]? {
        guard order == .title, items.count > (AppInfo.isDemo ? 8 : 30) else { return nil }
        var parts: [LetterSection] = [], places: [String: Int] = [:]
        for item in items {
            let letter = SortOrder.letter(item.sortKey).letter
            if let i = places[letter] { parts[i].items.append(item) } else { places[letter] = parts.count; parts.append(LetterSection(letter: letter, items: [item])) }
        }
        return parts.count > 2 ? parts : nil
    }
}

/// Letters along the edge. Sliding over them jumps through the list and ticks at every letter.
struct LetterIndex: View {
    static let stop = UnitPoint(x: 0.5, y: 0.045)
    #if os(macOS)
    private static let edge: CGFloat = 5, width: CGFloat = 24
    #else
    private static let edge: CGFloat = 0, width: CGFloat = 20
    #endif
    let letters: [String]
    let jump: (String) -> Void
    @State private var current: String?
    @State private var height: CGFloat = 1
    @State private var jumping: Task<Void, Never>?

    var body: some View {
        let step = min(16, height / CGFloat(max(letters.count, 1)))
        let total = step * CGFloat(letters.count)
        ZStack(alignment: .trailing) {
            Color.clear
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { letter in
                    Text(letter).font(.system(size: min(11, step * 0.78), weight: .semibold)).foregroundStyle(current == letter ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(width: 13).padding(.trailing, Self.edge).frame(width: Self.width, height: step, alignment: .trailing)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let letter = letters[min(max(Int(value.location.y / step), 0), letters.count - 1)]
                    guard letter != current else { return }
                    current = letter
                    Haptics.tick()
                    guard jumping == nil else { return }
                    jumping = Task {
                        try? await Task.sleep(for: .milliseconds(40))
                        jumping = nil
                        if let last = current ?? Optional(letter) { jump(last) }
                    }
                }
                .onEnded { _ in withAnimation(.easeOut(duration: 0.25)) { current = nil } })
            .overlay(alignment: .topTrailing) {
                if let current, let i = letters.firstIndex(of: current) {
                    Text(current).font(.system(size: 26, weight: .bold)).frame(width: 54, height: 54).glassEffect(.regular, in: .circle)
                        .offset(x: -34, y: min(max(CGFloat(i) * step + step / 2 - 27, 0), max(total - 54, 0))).transition(.scale(scale: 0.6, anchor: .trailing).combined(with: .opacity)).allowsHitTesting(false)
                }
            }
        }
        .frame(width: Self.width)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = max($0, 1) }
        .accessibilityHidden(true)
    }
}

#if os(macOS)
let rowInset: CGFloat = 10
#else
let rowInset: CGFloat = 0
#endif

struct ItemRow: View {
    let item: Item
    var width: CGFloat = 900
    @State private var hovering = false
    @State private var spot = UUID()
    @Environment(\.sortedBy) private var sortedBy

    private func column(_ text: String?, _ share: CGFloat, trailing: Bool = false) -> some View {
        Text(text ?? "").lineLimit(1).foregroundStyle(.secondary).monospacedDigit().frame(width: width * share, alignment: trailing ? .trailing : .leading)
    }

    var body: some View {
        let told = sortedBy.flatMap { [.title, .released, .random, .mine].contains($0) ? nil : $0.detail(item) }, mine = Mine.fact(item)
        HStack(spacing: 14) {
            Poster(item: item, pixels: 120, radius: 5, marks: false)
                .frame(width: 34, height: 51)
                .overlay {
                    ZStack {
                        if hovering, !CoverSource.isAway(spot) {
                            PlayBadge(badge: .row) { Begin.play(item) }.clipShape(.rect(cornerRadius: 5, style: .continuous)).transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: hovering)
                }
                .modifier(CoverSource(id: spot, hovering: hovering))
                .morphs(item.id, .picture)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).fontWeight(.medium).morphs(item.id, .words)
                if width <= 640 { Text([item.year.map(String.init), item.genres.first, told, mine].compactMap { $0 }.joined(separator: " · ")).font(.system(size: rowFont - 1.5)).foregroundStyle(.secondary).morphs(item.id) }
                else if let original = item.originalTitle, original != item.title { Text(original).font(.system(size: rowFont - 1.5)).foregroundStyle(.secondary).morphs(item.id) }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 14) {
            if width > 640 {
                column(item.year.map(String.init), 0.07)
                column(item.genres.prefix(2).joined(separator: ", "), 0.16)
                column(told ?? (item.kind == .show ? item.leafCount.map { L($0, "\($0) episode", "\($0) episodes") } : item.seconds > 0 ? item.seconds.spoken : nil), 0.13)
                column(item.contentRating, 0.07)
                if Extras.shared.mine { Text(mine ?? "").lineLimit(1).monospacedDigit().contentTransition(.numericText()).frame(width: 42, alignment: .trailing) }
            }
            Color.clear.frame(width: 16, height: 16).overlay {
                if item.isTicked { Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary) }
                else if let p = item.progress { ProgressRing(progress: p).frame(width: 13, height: 13) }
                else if item.kind == .show, item.unwatchedCount > 0, (item.viewedLeafCount ?? 0) > 0 { Text("\(item.unwatchedCount)").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .morphs(item.id)
        }
        .font(.system(size: rowFont))
        .padding(.horizontal, rowInset)
        .frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hovering ? 0.07 : 0)))
        .overlay(alignment: .bottom) { RowLine(hidden: hovering).padding(.leading, 48 + rowInset).padding(.trailing, rowInset).morphs() }
        .contentShape(Rectangle())
        .pageHover { hovering = $0; PagesAhead.shared.pointer(on: item, $0) }
        .onTapGesture { Haptics.tap(); Navigator.shared.open(item, from: spot, radius: 5, badge: hovering ? .row : nil) }
        .itemMenu { ItemMenu(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Navigator.shared.open(item) }
    }
}

/// How far into something you are, as a small ring.
struct ProgressRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: 2)
            Circle().trim(from: 0, to: progress).stroke(.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
        }
    }
}

/// A whole library, sorted and filtered the way you like it.
struct LibraryPage: View {
    let title: String
    let items: [Item]?
    let kind: Item.Kind
    var emptyText = L("Nothing here yet.")
    var symbol: String?
    /// Instead of the usual ones for this kind.
    var options: [SortOrder]?
    /// Under the title: which part of it.
    var tabs: AnyView?
    @AppStorage private var order: Sorting
    @AppStorage private var kept: PartFilter
    /// A shelf opened as a page: many share a name ("Films" of everyone in the cast), and next time it's something else. So its filter goes with the page.
    @State private var passing = PartFilter()
    private let keepsFilter: Bool
    @State private var sorted: [Item] = []
    @State private var letters: [LetterSection]?
    @State private var find = ""

    init(title: String, items: [Item]?, kind: Item.Kind, key: String, emptyText: String = L("Nothing here yet."), sort: SortOrder? = nil, symbol: String? = nil, options: [SortOrder]? = nil, tabs: AnyView? = nil) {
        self.title = title; self.items = items; self.kind = kind; self.emptyText = emptyText
        self.symbol = symbol; self.options = options; self.tabs = tabs
        // Every page keeps its own order, also across restarts: a library by its id, a shelf opened as a page by its name.
        _order = AppStorage(wrappedValue: Sorting(sort ?? .title, reversed: false), key == "shelf" ? "sort.shelf.\(title)" : "sort.\(key)")
        _kept = AppStorage(wrappedValue: PartFilter(), "filter.\(key)")
        keepsFilter = key != "shelf"
    }
    private var filter: PartFilter { keepsFilter ? kept : passing }
    private var filtering: Binding<PartFilter> { keepsFilter ? $kept : $passing }

    var body: some View {
        Group {
            if items == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if items?.isEmpty == true { ContentUnavailableView(emptyText, systemImage: symbol ?? (kind == .show ? "tv" : "film")) }
            else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .firstTextBaseline) {
                                PageHeading(title)
                                Text(count).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
                                Spacer()
                                ArrangeControls(order: $order, options: (options ?? SortOrder.options(for: kind)).filter { $0 != .mine || Extras.shared.mine }, filter: kind != .collection && (items?.count ?? 0) > 1 ? filtering : nil, items: items ?? [], offersKinds: tabs == nil,
                                                shuffle: sorted.contains { [.movie, .show, .episode].contains($0.kind) } && sorted.count > 1 ? { Shuffle.begin(title, sorted) } : nil)
                            }
                            if let tabs { tabs }
                            PartFilterChips(filter: filtering, kit: FilmFilter.kit)
                            if sorted.isEmpty, !find.isEmpty { NothingFound(text: find) }
                            else if sorted.isEmpty, !filter.isEmpty {
                                NothingFits(filter: filtering, kind: keepsFilter ? kind : nil)
                            }
                            Covers(items: sorted, letters: letters).environment(\.sortedBy, order.usable.order)
                                .padding(.trailing, letters != nil && Navigator.shared.asList ? 14 : 0)
                                .padding(.top, 4)
                        }
                        .pagePadding()
                    }
                    .scrollIndicators(letters == nil ? .automatic : .hidden)
                    .overlay(alignment: .trailing) {
                        if let letters { LetterIndex(letters: letters.map(\.letter)) { scroll.scrollTo("letter-" + $0, anchor: LetterIndex.stop) }.padding(.vertical, 24) }
                    }
                }
            }
        }
        .onChange(of: items, initial: true) { arrange() }
        .onChange(of: order) { withAnimation(.smooth(duration: 0.3)) { arrange() } }
        .onChange(of: filter) { withAnimation(.smooth(duration: 0.3)) { arrange() } }
        .onChange(of: find) { arrange() }
        // Switched on or off in the settings, over this page.
        .onChange(of: Extras.shared.mine) { withAnimation(.smooth(duration: 0.3)) { arrange() } }
        .modifier(FindInPage(text: $find, prompt: L("Find in \(title)")))
    }

    private var count: String {
        let all = items?.count ?? 0
        guard all > 0 else { return "" }
        return sorted.count == all ? "\(all)" : L("\(sorted.count) of \(all)")
    }

    private func arrange() {
        sorted = order.sort(filter.apply(items ?? []).found(by: find))
        letters = filter.isEmpty && find.isEmpty ? LetterSection.parts(of: sorted, by: order.usable.order) : nil
    }
}

struct PageHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        #if os(macOS)
        Text(text).font(.system(size: 30, weight: .bold)).lineLimit(2)
        #else
        Color.clear.frame(width: 0, height: 0).navigationTitle(text).toolbarTitleDisplayMode(.large)
        #endif
    }
}

extension View {
    func pagePadding() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, pageMargin).padding(.top, pageTopGap).padding(.bottom, 28).holdsPlace()
    }
    #if os(iOS)
    func holdsPlace() -> some View { self }
    #endif
}

/// A heading that leads to everything under it.
struct SectionLink: View {
    let title: String
    let action: (() -> Void)?
    @State private var hovering = false
    init(_ title: String, action: (() -> Void)?) { self.title = title; self.action = action }

    var body: some View {
        if let action {
            Button(action: action) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 19, weight: .bold))
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary).offset(x: hovering ? 3 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(FeltButton())
            .pageHover { inside in withAnimation(.smooth(duration: 0.2)) { hovering = inside } }
            .tip(L("Show all"))
        } else {
            Text(title).font(.system(size: 19, weight: .bold)).accessibilityAddTraits(.isHeader)
        }
    }
}

/// Some posters or wide pictures under a heading, scrolling sideways. On Home, film pages and in search results.
struct Shelf: View {
    /// `episodes`: wide too, all of the one show the page is about.
    enum Style { case posters, wide, episodes }
    let title: String
    let items: [Item]
    var all: [Item]?
    var sort = SortOrder.title
    var style = Style.posters
    var subtitle: (Item) -> String? = { _ in nil }
    /// On the heading: how to change this shelf.
    var menu: AnyView?
    /// Where the heading leads, instead of the shelf's own posters on a page.
    var opens: Route?
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var row = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLink(title, action: opens.map { route in { Navigator.shared.open(route) } } ?? ((all ?? items).count > 6 ? { Navigator.shared.open(.covers(title: title, items: all ?? items, sort: sort)) } : nil))
                .contextMenu { if let menu { menu } }
                .padding(.horizontal, pageMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: style == .posters ? 18 : 16) {
                    ForEach(items) { item in
                        Group {
                            switch style {
                            case .posters: Card(item: item, subtitle: subtitle(item)).frame(width: size.shelf)
                            case .wide, .episodes: WideCard(item: item, width: max(240, size.width * 1.9), inSeason: style == .episodes)
                            }
                        }
                        // Taken off, it draws back into itself while the others close up; faded only, they ran through it.
                        .transition(.scale(scale: 0.82).combined(with: .opacity))
                        .onAppear {
                            guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
                            PicturesAhead.shared.reached(i, of: items.count, row: row) { style == .posters ? Card.picture(items[$0], size) : WideCard.picture(items[$0], width: max(240, size.width * 1.9)) }
                        }
                    }
                }
                .padding(.horizontal, pageMargin)
                #if os(macOS)
                .padding(.bottom, 12)
                #endif
            }
            .onDisappear { PicturesAhead.shared.left(row) }
            #if os(iOS)
            .scrollClipDisabled()
            #endif
        }
    }
}

extension ItemMenu {
    /// Your stars, and Jellyfin's heart, which is something of its own.
    @ViewBuilder func rating(_ item: Item) -> some View {
        let store = LibraryStore.shared
        if store.client(for: item)?.kind == .jellyfin {
            let on = item.isFavorite == true
            Button(on ? "Remove from Favourites" : "Add to Favourites", systemImage: on ? "heart.slash" : "heart") { store.favor(item, !on) }
        }
        if Mine.canRate(item) {
            let stars = Mine.stars(item) ?? 0
            Menu(stars > 0 ? "Your Rating: \(Mine.text(stars))" : "Rate", systemImage: stars > 0 ? "star.fill" : "star") {
                ForEach((1...5).reversed(), id: \.self) { n in
                    Toggle(String(repeating: "★", count: n) + String(repeating: "☆", count: 5 - n), isOn: Binding(get: { stars == Double(n) }, set: { _ in store.rate(item, stars: Double(n)) }))
                }
                if stars > 0 { Divider(); Button("Remove Rating", systemImage: "star.slash") { store.rate(item, stars: 0) } }
            }
        }
    }
}

/// What right-clicking or holding a film, show, season or episode offers.
struct ItemMenu: View {
    let item: Item
    private var store: LibraryStore { .shared }

    var body: some View {
        // In sections of what belongs together, each with its symbol; the rarer things in submenus.
        Group { sections(store.fresh(item)) }.labelStyle(.titleAndIcon)
    }

    /// Watching something again that you've seen, or part of it.
    @ViewBuilder private func restart(_ item: Item) -> some View {
        switch item.kind {
        case .show where item.isWatched || (item.viewedLeafCount ?? 0) > 0:
            again("Restart Show", L("From the first episode, all as new")) { Begin.restart(item) }
        case .season where item.isWatched || (item.viewedLeafCount ?? 0) > 0:
            again("Restart Season", L("From its first episode, all as new")) { Begin.restart(item) }
            again("Restart Show", L("From the first episode, all as new")) { Begin.restart(item, whole: true) }
        case .episode where item.isWatched && !Order.isSpecial(item):
            again("Restart from Here", L("This one and all after it as new")) { Begin.restart(item) }
            again("Restart Show", L("From the first episode, all as new")) { Begin.restart(item, whole: true) }
        default: EmptyView()
        }
    }
    private func again(_ title: LocalizedStringResource, _ detail: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label { Text(title); Text(detail) } icon: { Image(systemName: "arrow.counterclockwise") } }
    }

    /// From that server's copy. An episode's is found by its number there.
    private static func play(_ item: Item, from one: Item) {
        if one.server == item.server || item.kind == .movie { PlayerModel.shared.play(one, from: item.resumeSeconds, here: true); return }
        Task {
            if item.kind == .show { PlayerModel.shared.play(one, here: true); return }
            guard let found = await Copies.shared.find(item).first(where: { $0.server == one.server }) else {
                LibraryStore.shared.notice = LibraryStore.shared.server(one.server).map { item.kind == .season ? L("“\($0.name)” doesn’t have this season.") : L("“\($0.name)” doesn’t have this episode.") } ?? L("That server doesn’t have it."); return
            }
            PlayerModel.shared.play(found, from: item.resumeSeconds, here: true)
        }
    }

    @ViewBuilder private func sections(_ item: Item) -> some View {
        let here = Navigator.shared.path.last.map { if case .item(let open) = $0 { open.id == item.id } else { false } } ?? false
        if item.kind == .collection { Section { Button("Shuffle", systemImage: "shuffle") { Shuffle.begin(item) } } }
        if item.kind != .collection {
            Section {
                if let resume = item.resumeSeconds {
                    Button("Resume from \(resume.clock)", systemImage: "play.fill") { Begin.play(item) }
                    Button("Play from Beginning", systemImage: "arrow.counterclockwise") { Begin.play(item, from: 0) }
                } else if item.kind == .episode, item.isWatched, !Order.isSpecial(item) {
                    // Seen already: what playing it would ask is answered here.
                    Button("Play", systemImage: "play.fill") { Begin.just(item) }
                } else if item.kind != .movie, item.kind != .episode, item.isWatched {
                    // All of it seen: there's no next episode, only once more.
                } else {
                    Button(item.kind == .show || item.kind == .season ? "Play Next Episode" : "Play", systemImage: "play.fill") { Begin.play(item) }
                }
                restart(item)
                if item.kind == .show || item.kind == .season { Button("Shuffle", systemImage: "shuffle") { Shuffle.begin(item) } }
            }
            Section("Progress") {
                // Partly seen, either way makes sense: both are there. A whole season or show is asked about first.
                // The same for one you've seen and are in the middle of again.
                let partly = (item.kind == .show || item.kind == .season) ? !item.isWatched && (item.viewedLeafCount ?? 0) > 0 : item.progress != nil
                if !item.isTicked {
                    Button("Mark as Watched", systemImage: "checkmark.circle") { WatchedChange.ask(item, true) }
                }
                if item.isTicked || partly {
                    Button("Mark as Unwatched", systemImage: "circle.dashed") { WatchedChange.ask(item, false) }
                }
                if item.kind == .episode, item.showID != nil {
                    // Where you are in the show, in one go: everything before seen, everything after not.
                    Menu("Set Place in Show", systemImage: "list.number") {
                        Button("Watched Up to Here", systemImage: "checkmark.circle.fill") { store.setWatched(upTo: item, including: true) }
                        Button("Continue from Here", systemImage: "play.circle") { store.setWatched(upTo: item, including: false) }
                        Button("Unwatched from Here On", systemImage: "circle.dashed") { store.unwatch(from: item) }
                    }
                }
                if ContinueWatching.shared.contains(item) {
                    Button("Remove from Continue Watching", systemImage: "minus.circle") { ContinueWatching.shared.remove(item) }
                }
            }
            Section("Yours") {
                if Watchlist.shared.canHold(item) {
                    let on = Watchlist.shared.contains(item)
                    let show = item.kind == .episode || item.kind == .season
                    Button(on ? (show ? "Remove Show from Watchlist" : "Remove from Watchlist") : (show ? "Add Show to Watchlist" : "Add to Watchlist"),
                           systemImage: on ? "bookmark.slash" : "bookmark") { Task { await Watchlist.shared.toggle(item) } }
                }
                rating(item)
            }
        }
        let elsewhere = Copies.shared.others(item)
        if !elsewhere.isEmpty {
            Section {
                Menu("Play From", systemImage: "server.rack") {
                    ForEach(([item] + elsewhere).sorted { store.order(of: $0.server) < store.order(of: $1.server) }) { one in
                        let label = item.kind == .movie ? one.media.first?.label : nil
                        Button { Self.play(item, from: one) } label: { Text(store.server(one.server)?.name ?? L("Server")); if let label { Text(label) } }
                    }
                }
            }
        }
        if [.movie, .show, .season, .episode].contains(item.kind) { Section { DownloadMenu(item: item) } }
        let opens = [.movie, .show, .season, .episode].contains(item.kind) && !here
        if opens || item.kind == .episode || item.kind == .season || Seerr.shared.isLinked && Seerr.shared.title(for: item) != nil {
            Section("Go To") {
                if opens {
                    Button(item.kind == .episode ? "Episode Info" : item.kind == .season ? "Season" : item.kind == .show ? "Show" : "Film Info", systemImage: "info.circle") { Navigator.shared.open(item) }
                }
                if item.kind == .episode, let season = item.parentRatingKey {
                    Button(item.parentIndex.map(Item.season) ?? L("Season"), systemImage: "square.stack") {
                        var s = Item(kind: .season, ratingKey: season, key: "", title: item.parentIndex.map(Item.season) ?? L("Season"), art: item.showArt, server: item.server, isPartial: true)
                        s.index = item.parentIndex; s.parentTitle = item.showName; s.parentRatingKey = item.showID; s.showThumb = item.showThumb
                        Navigator.shared.open(.item(s))
                    }
                }
                if item.kind == .episode || item.kind == .season {
                    Button(item.showName.isEmpty ? L("Show") : item.showName, systemImage: "tv") { Navigator.shared.openShow(of: item) }
                }
                if Seerr.shared.isLinked, let title = Seerr.shared.title(for: item) {
                    Button(item.kind == .show ? "Request Missing Seasons…" : "Seerr…", systemImage: "tray.and.arrow.down") { Navigator.shared.open(.request(title)) }
                }
            }
        }
        Section {
            Menu("More", systemImage: "ellipsis.circle") {
                if let url = store.client(for: item)?.webURL(item) {
                    Button(store.client(for: item)?.kind == .jellyfin ? "Open in Jellyfin" : "Open in Plex Web", systemImage: "safari") { Platform.open(url) }
                }
                Button("Copy Title", systemImage: "doc.on.doc") { Platform.copy(item.kind == .episode ? "\(item.showName) · \(item.episodeLabel ?? "") · \(item.title)" : item.year.map { "\(item.title) (\($0))" } ?? item.title) }
                Divider()
                Button("Refresh Information", systemImage: "arrow.clockwise") { store.refresh(item) }
                if item.kind != .collection { Button("Analyze File", systemImage: "waveform.badge.magnifyingglass") { store.refresh(item, analyze: true) } }
            }
        }
    }
}


/// Marking as watched or not. A whole season or show changes many episodes at once, so it asks first.
@MainActor enum WatchedChange {
    static func ask(_ item: Item, _ seen: Bool) {
        let store = LibraryStore.shared
        guard item.kind == .show || item.kind == .season else { store.setWatched(item, seen); return }
        let count = item.leafCount ?? 0
        let what = item.kind == .show ? "“\(item.title)”" : L("\(item.title) of “\(item.showName)”")
        Navigator.shared.prompt = .ask(Question(
            title: count > 1 ? seen ? "Mark all \(count) episodes of \(what) as watched?" : "Mark all \(count) episodes of \(what) as unwatched?"
                : seen ? "Mark every episode of \(what) as watched?" : "Mark every episode of \(what) as unwatched?",
            message: seen ? "Where you stopped in any of them is forgotten." : "They show as new, and where you stopped in any of them is forgotten.",
            verb: seen ? "Mark as Watched" : "Mark as Unwatched") {
            store.setWatched(item, seen)
        })
    }
}
