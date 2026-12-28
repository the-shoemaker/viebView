import SwiftUI

/// The top of Home: three to choose from when you don't know what to watch. In the middle what you were watching, big, with what it
/// is and its buttons on it; to the left something to discover, to the right a pick from your watchlist, smaller and further back.
/// Swipe (or two fingers on a trackpad), or press a side one to bring it to the middle; the one furthest away sinks back out of sight.
/// They don't go round. Each step ticks. The two at the sides change every few hours, or when you ask for another.
/// At the sides a film and a series share a card, half each: you see both at once, and the half you press opens up (see `HeroPair`).
/// Where there are too few of the one, the other has the card to itself. With nothing on the watchlist, films to discover are on the
/// left and series on the right, a whole card each. Whatever there's nothing for is left out, and with nothing at all so is the whole.
struct BigPicture: View {
    /// Everything begun, newest first: the first is the one in the middle.
    let going: [Item]
    let suggested: [Item]
    let start: HomeShelf.HeroStart

    enum Kind: String { case discover, going, watchlist }
    /// `other`: the series below the film, if there are both.
    struct Pick: Identifiable, Equatable {
        let kind: Kind; let item: Item; var other: Item? = nil
        /// The second card with something to discover, on the right in the watchlist's place.
        var isSecond = false
        var id: String { kind.rawValue + (isSecond ? " right" : "") }
        var items: [Item] { [item] + (other.map { [$0] } ?? []) }
    }
    /// Film or series: what an item of the sides is kept under.
    static func place(_ kind: Kind, _ item: Item) -> String { kind.rawValue + (item.kind == .movie ? " film" : " show") }

    @State private var slot = BigPicture.slotNow
    private var watchlist: Watchlist { .shared }
    private var pins: HeroPins { .shared }

    /// A new pair at the sides every three hours.
    static var slotNow: Int { Int(Date().timeIntervalSince1970 / (3 * 3600)) }

    /// Worked out here, once for what's on the page; the band below moves without working it out again.
    private var picks: [Pick] { chosen(pins.saved(slot)) }

    /// What Show Another would bring for each of them: worked out ahead, so its picture can be fetched before it's asked for.
    private func upcoming(_ picks: [Pick]) -> [String: Item] {
        var next: [String: Item] = [:]
        for pick in picks where pick.kind != .going {
            for item in pick.items {
                let place = Self.place(pick.kind, item)
                var saved = pins.saved(slot)
                saved.skipped.append(item.id)
                saved.kept[place] = nil
                // The only one there is: there's no other to show.
                next[place] = chosen(saved).filter { $0.kind == pick.kind }.flatMap(\.items).first { Self.place(pick.kind, $0) == place && $0.id != item.id }
            }
        }
        return next
    }

    private func chosen(_ saved: HeroPins.Saved) -> [Pick] {
        let store = LibraryStore.shared
        let now = going.first
        // Gone from the sides once it's really begun, that is once the server lists it with what you're watching, or seen to the end.
        // A few seconds' look doesn't count: the pick stays where it was.
        let begun = Begun(going)
        func fits(_ item: Item) -> Bool { !item.isWatched && !begun.has(item) && store.isWithinReach(item) }
        let listed = watchlist.entries.compactMap { watchlist.local($0) }.map(store.fresh).filter { $0.progress == nil && $0.posterImage != nil && fits($0) }
        let suggested = suggested.filter { $0.posterImage != nil && fits($0) }

        var taken: Set<String> = []
        func half(_ kind: Kind, film: Bool) -> Item? {
            let there = (kind == .discover ? suggested : listed).filter { ($0.kind == .movie) == film && !taken.contains($0.id) }
            guard !there.isEmpty else { return nil }
            var one: Item?
            if let kept = saved.kept[kind.rawValue + (film ? " film" : " show")].map(store.fresh), fits(kept), !saved.skipped.contains(kept.id), !taken.contains(kept.id) { one = kept }
            let fresh = there.filter { !saved.skipped.contains($0.id) }.prefix(kind == .discover ? 8 : .max)
            if one == nil, !fresh.isEmpty { one = fresh[fresh.index(fresh.startIndex, offsetBy: (kind == .discover ? slot : slot / 2 + 1) % fresh.count)] }
            // Asked for another until there was none left: round again, from the one passed over longest ago.
            if one == nil { one = there.min { (saved.skipped.lastIndex(of: $0.id) ?? 0) < (saved.skipped.lastIndex(of: $1.id) ?? 0) } }
            if let one { taken.insert(one.id) }
            return one
        }
        func side(_ kind: Kind) -> Pick? {
            // Hardly any series, or hardly any films: the same one would be there again and again. The others get the whole card then.
            let all = kind == .discover ? suggested : listed, enough = kind == .discover ? 3 : 2
            let films = all.count { $0.kind == .movie }, shows = all.count - films
            // The film first, the series always below it (on a wide card to its right): each is where you expect it.
            let halves = [films >= enough || shows < enough ? half(kind, film: true) : nil,
                          shows >= enough || films < enough ? half(kind, film: false) : nil].compactMap { $0 }
            return halves.first.map { Pick(kind: kind, item: $0, other: halves.count > 1 ? halves[1] : nil) }
        }
        let middle = now.map { Pick(kind: .going, item: $0) }
        guard listed.isEmpty else { return [side(.discover), middle, side(.watchlist)].compactMap { $0 } }
        // Nothing on the watchlist: films on the left, series on the right.
        return [half(.discover, film: true).map { Pick(kind: .discover, item: $0) }, middle, half(.discover, film: false).map { Pick(kind: .discover, item: $0, isSecond: true) }].compactMap { $0 }
    }

    var body: some View {
        let picks = picks
        // Nothing to show: no shelf, and no gap where it would be.
        if !picks.isEmpty {
        HeroBand(picks: picks, upcoming: upcoming(picks), going: going, start: start, slot: slot)
            // What's at the sides stays there, also when the app opens again, until the next pair is due.
            .task(id: picks.flatMap { $0.items.map(\.id) }) { pins.keep(slot: slot, Dictionary(uniqueKeysWithValues: picks.filter { $0.kind != .going }.flatMap { pick in pick.items.map { (Self.place(pick.kind, $0), $0) } })) }
            .task(id: slot) {
                // Wakes for the next pair.
                let next = Double(slot + 1) * 3 * 3600 - Date().timeIntervalSince1970
                try? await Task.sleep(for: .seconds(max(next, 1)))
                slot = Self.slotNow
            }
        }
    }

    static func label(_ pick: Pick) -> String {
        switch pick.kind {
        case .going: pick.item.progress != nil ? L("Continue Watching") : L("Up Next")
        case .discover: L("Picked for You")
        case .watchlist: L("From Your Watchlist")
        }
    }

    /// Plays it: a film, an episode, or for a show where you are in it (from the start, if you haven't begun).
    static func begin(_ item: Item) async {
        Haptics.tap()
        guard item.kind == .show else { Begin.play(item); return }
        guard let episodes = try? await Copies.shared.episodes(ofShow: item.ratingKey, on: item.server), !episodes.isEmpty else { Navigator.shared.open(item); return }
        Begin.play(item, episodes: episodes)
    }
}

/// What the big picture shows at its sides, kept for the three hours they're due, and the ones you asked to see another for.
@MainActor @Observable final class HeroPins {
    static let shared = HeroPins()
    struct Saved: Codable, Equatable {
        var slot = 0
        /// By side and film or series (see `BigPicture.place`).
        var kept: [String: Item] = [:]
        var skipped: [String] = []
    }
    private static var key: String { Whose.key("bigPicture.pins") }
    private static var kept: Saved { AppInfo.isDemo ? Saved() : UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved() }
    func reread() { stored = Self.kept }
    private var stored: Saved = HeroPins.kept {
        didSet { if !AppInfo.isDemo, let data = try? JSONEncoder().encode(stored) { UserDefaults.standard.set(data, forKey: Self.key) } }
    }
    /// A new slot starts with nothing kept.
    func saved(_ slot: Int) -> Saved { stored.slot == slot ? stored : Saved(slot: slot) }
    func keep(slot: Int, _ items: [String: Item]) {
        // What's shown without a connection is only for as long as that lasts.
        guard !LibraryStore.shared.showsDownloads else { return }
        var next = saved(slot)
        next.kept = items
        if next != stored { stored = next }
    }
    /// Another one in its place, and not this one again until the next pair is due.
    func another(_ kind: BigPicture.Kind, instead item: Item, slot: Int) {
        var next = saved(slot)
        next.skipped.append(item.id)
        next.kept[BigPicture.place(kind, item)] = nil
        withAnimation(.smooth(duration: 0.35)) { stored = next }
    }
}

// MARK: - The band

/// The three, side by side, smaller and further back the further from the middle. Only this moves while you swipe.
private struct HeroBand: View {
    let picks: [BigPicture.Pick]
    let upcoming: [String: Item]
    let going: [Item]
    let start: HomeShelf.HeroStart
    let slot: Int

    @State private var chosen: BigPicture.Pick.ID?
    /// The finger, while it's down. Given back by itself when the gesture ends, also when it's taken away (by the page scrolling,
    /// or a long press for the menu): kept by hand, it stayed where it was then, with all three pushed out of sight.
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.42, dampingFraction: 0.86))) private var finger: CGFloat = 0
    /// Two fingers on a trackpad, which have no such gesture.
    @State private var fingers: CGFloat = 0
    @State private var steps = 0
    @State private var width: CGFloat = 800
    /// Whether a finger just swiped: lifting it then isn't a press, on the card or on its buttons.
    @State private var touch = Touch()

    final class Touch {
        var swiping = false
        var ended = Date.distantPast
        /// Any movement at all, sideways or not: a finger that moved and lifted on a card didn't press it.
        var moved = Date.distantPast
        var isRecent: Bool { swiping || Date().timeIntervalSince(ended) < 0.3 || Date().timeIntervalSince(moved) < 0.3 }
        /// When the band last ticked: swiped fast, it's one step felt at a time, not a buzz.
        var ticked: TimeInterval = 0
    }

    /// A phone holds posters, upright; a wider window wide pictures, which suit it better and don't tower over the page.
    /// On the Mac always those: a page is never that narrow there, and in a small window the picture changed its form while the sidebar slid.
    private var wide: Bool { !Platform.isTouch || width >= 640 }

    /// The one in the middle: big enough for what's written on it and its buttons.
    private var size: CGSize {
        if wide {
            let w = min(max(width * 0.5, 440), 640)
            return CGSize(width: w, height: (w * 9 / 16).rounded())
        }
        let w = min(width * 0.66, 340)
        return CGSize(width: w, height: (w * 1.5).rounded())
    }
    private var step: CGFloat { size.width * (wide ? 0.6 : 0.74) }

    private var current: BigPicture.Pick? {
        let wanted: BigPicture.Kind = switch start { case .discover: .discover; case .watching: .going; case .watchlist: .watchlist }
        return picks.first { $0.id == chosen } ?? picks.first { $0.kind == wanted } ?? picks.first { $0.kind == .going } ?? picks.first
    }

    var body: some View {
        let size = size
        Group {
            if let current {
                band(current: current, size: size)
                    .frame(height: size.height + 30)
                    .frame(maxWidth: .infinity)
            }
        }
        .measuresWidth { width = $0 }
        // The next ones for Show Another, fetched now: asked for, they're there at once instead of after a blank.
        // And what comes into the middle once the one there is taken off.
        .task(id: upcoming.values.map(\.id).sorted() + [wide ? "wide" : "tall", going.dropFirst().first?.id ?? ""]) {
            if let next = going.dropFirst().first { await HeroCard.fetch(next, wide: wide) }
            for item in upcoming.values { await HeroCard.fetch(item, wide: wide || picks.contains { $0.other != nil }) }
        }
    }

    /// How far the band is pulled: past the ends it gives a little, and never more than a card and a bit.
    private func pulled(_ x: CGFloat, at: Int) -> CGFloat {
        guard picks.count > 1, step > 1 else { return 0 }
        let x = (at == 0 && x > 0) || (at == picks.count - 1 && x < 0) ? x * 0.25 : x
        return max(min(x, step * 1.15), -step * 1.15)
    }

    private func band(current: BigPicture.Pick, size: CGSize) -> some View {
        let at = picks.firstIndex(of: current) ?? 0
        let step = step
        let drag = pulled(finger != 0 ? finger : fingers, at: at)
        return GeometryReader { geo in
            ZStack {
                ForEach(Array(picks.enumerated()), id: \.element.id) { i, pick in
                    let place = CGFloat(i - at) + drag / step
                    HeroSlot(place: place, step: step, center: CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)) { place in
                        HeroCard(pick: pick, upcoming: upcoming, all: going, isCurrent: pick.id == current.id, size: size, wide: wide, shade: min(abs(place), 1), outer: place < 0 ? .leading : .trailing, touch: touch, slot: slot) {
                            guard !touch.isRecent else { return }
                            if pick.id == current.id { Haptics.tap(); Navigator.shared.open(pick.item) } else { choose(pick) }
                        }
                    }
                    .zIndex(3 - abs(place))
                    .allowsHitTesting(abs(place) < 1.5)
                    .accessibilityHidden(abs(place) > 1.2)
                }
            }
        }
        .contentShape(Rectangle())
        #if os(iOS)
        // UIKit's pan, sideways only: one going up or down never starts, so the page scrolls from here as from anywhere,
        // and taps and long presses stay what they are.
        .gesture(SidewaysPan { x in
            touch.moved = Date()
            touch.swiping = true
            fingers = x
            tick(pulled(x, at: at), at: at)
        } ended: { x, ahead in
            touch.moved = Date()
            settle(pulled: pulled(x, at: at), ahead: ahead, at: at, current: current)
        })
        #else
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .updating($finger) { value, state, _ in
                    // Sideways only: scrolling the page up and down stays scrolling.
                    if state != 0 || Self.sideways(value.translation) { state = value.translation.width == 0 ? 0.01 : value.translation.width }
                }
                .onChanged { _ in touch.moved = Date() }
                .onEnded { value in
                    touch.moved = Date()
                    guard Self.sideways(value.translation) || steps != 0 else { return }
                    settle(pulled: pulled(value.translation.width, at: at), ahead: value.predictedEndTranslation.width, at: at, current: current)
                }
        )
        #endif
        // Each card passed ticks; the finger lifted or taken away, it's over.
        .onChange(of: finger) { _, x in
            touch.swiping = x != 0
            if x == 0 { touch.ended = Date(); steps = 0; return }
            tick(pulled(x, at: at), at: at)
        }
        #if os(macOS)
        // For looking at it held partway, while developing.
        .onReceive(NotificationCenter.default.publisher(for: .init("viebView.band"))) { note in
            if let by = note.object as? Int { choose(picks[min(max(at + by, 0), picks.count - 1)]) } else { fingers = note.object as? CGFloat ?? 0 }
        }
        // Two fingers sideways on the trackpad move it too, a little stiffer than the page.
        .background {
            TrackpadSwipe { x in
                touch.swiping = true
                fingers = x * 0.7
                aim(pulled(fingers, at: at), at: at)
            } ended: { ahead in
                let was = pulled(fingers, at: at)
                // Where it was felt to click in, it goes; otherwise a quick flick still carries it.
                settle(pulled: was, ahead: steps != 0 ? -CGFloat(steps) * step : ahead * 0.7, at: at, current: current)
            }
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityAdjustableAction { direction in
            let next = min(max(at + (direction == .increment ? 1 : -1), 0), picks.count - 1)
            choose(picks[next])
        }
    }

    private static func sideways(_ t: CGSize) -> Bool { abs(t.width) > abs(t.height) * 1.2 }

    /// A card passed. Only once it's clearly past the halfway mark, and back by as much: a finger resting there doesn't buzz.
    private func tick(_ drag: CGFloat, at: Int) {
        guard step > 1, picks.count > 1 else { return }
        let place = -drag / step
        guard abs(place - CGFloat(steps)) > 0.62 else { return }
        let now = Int(place.rounded())
        // Pulled past the last one, the band gives, but there's nothing there to feel.
        let was = min(max(at + steps, 0), picks.count - 1), next = min(max(at + now, 0), picks.count - 1)
        steps = now
        if next != was { feel() }
    }

    #if os(macOS)
    /// On a trackpad a tap is only felt while the fingers are on it, so the next one clicks in as the fingers go far enough
    /// for it, not once they've lifted; and back out again, a little nearer, if they come back.
    private func aim(_ drag: CGFloat, at: Int) {
        guard step > 1, picks.count > 1 else { return }
        let place = -drag / step
        let now = steps == 0 ? (abs(place) > 0.3 ? (place > 0 ? 1 : -1) : 0) : (place * CGFloat(steps) < 0.18 ? 0 : steps)
        guard now != steps, picks.indices.contains(at + now) else { return }
        steps = now
        feel()
    }
    #endif

    private func feel() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - touch.ticked > 0.09 else { return }
        touch.ticked = now
        Haptics.tick()
    }

    /// Let go: to the next one if it went far or fast enough, or back.
    private func settle(pulled: CGFloat, ahead: CGFloat, at: Int, current: BigPicture.Pick) {
        defer { touch.swiping = false; touch.ended = Date() }
        let move = abs(ahead) > step * 0.3 && abs(pulled) > 4 ? (ahead < 0 ? 1 : -1) : 0
        let next = picks[min(max(at + move, 0), picks.count - 1)]
        // Felt already if the finger took it past; going on to it then, or back, is felt once more.
        if next.id != picks[min(max(at + steps, 0), picks.count - 1)].id { feel() }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { fingers = 0; chosen = next.id }
        steps = 0
    }

    private func choose(_ pick: BigPicture.Pick) {
        guard pick.id != current?.id else { return }
        feel()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { chosen = pick.id }
    }
}

/// Where a card is on the band, worked out again on every frame of a move. Left to the animation, each fade went straight
/// from where it was to where it ends, so halfway through a switch the sign and the full story both showed, half there.
private struct HeroSlot<Content: View>: View, Animatable {
    /// 0 in the middle, 1 beside it, 2 beyond; negative to the left.
    var place: CGFloat
    let step: CGFloat
    let center: CGPoint
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { place }
        set { place = newValue }
    }

    var body: some View {
        let near = min(abs(place), 1), far = max(abs(place) - 1, 0)
        let side: CGFloat = place < 0 ? -1 : 1
        // Flat, one behind the other: smaller and lower the further out. The one leaving stays where it is and shrinks behind the one
        // taking its place, solid all the way: faded out, its dark lower half thinned to the page's colour as it went.
        content(place)
            .scaleEffect(1 - 0.2 * near - 0.25 * far)
            // Placed, not just drawn aside: a card only moved by an offset is still pressed where it was, under the middle one.
            .position(x: center.x + side * near * step, y: center.y + 8 * near + 14 * far)
            // Wholly covered by then. Gone, so it doesn't show when the one before it is lifted by its menu.
            .opacity(far > 0.97 ? 0 : 1)
    }
}

// MARK: - A card

/// One on the band. The one in the middle carries what it is and its buttons; the others only their picture.
private struct HeroCard: View {
    let pick: BigPicture.Pick
    /// What Show Another brings.
    let upcoming: [String: Item]
    let all: [Item]
    let isCurrent: Bool
    let size: CGSize
    let wide: Bool
    /// 0 in the middle, 1 at the side.
    let shade: CGFloat
    let outer: HorizontalAlignment
    let touch: HeroBand.Touch
    let slot: Int
    let press: () -> Void
    private var item: Item { pick.item }
    private let radius: CGFloat = 18
    @State private var pressed = false

    var body: some View {
        Group {
            if let other = pick.other {
                HeroPair(pick: pick, halves: [item, other], isCurrent: isCurrent, size: size, wide: wide, shade: shade, touch: touch, press: press) { item in menu(for: item) }
                    .overlay(alignment: .bottom) { if wide { tag } }
                    .background { shadow }
            } else { single }
        }
        .frame(width: size.width, height: size.height)
        // Pressed, the whole card gives a little, its shadow with it.
        .scaleEffect(pressed ? 0.975 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.75), value: pressed)
    }

    /// The shadow of a plain shape: cheap to draw on every frame of a swipe, unlike one of the picture.
    /// Only the one in the middle stands out with it: under the ones at the sides it lay as a dark smear beside the middle one.
    private var shadow: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.black).shadow(color: .black.opacity(0.4 * (1 - shade * 0.8)), radius: 18 - 8 * shade, y: 10 - 6 * shade)
    }

    /// On a phone only a sliver of the ones at the sides shows: the sign wouldn't fit.
    private var tag: some View {
        let arriving = min(max((shade - 0.6) / 0.3, 0), 1)
        return HeroTag(kind: pick.kind).padding(14).frame(maxWidth: .infinity, alignment: outer == .leading ? .leading : .trailing)
            .offset(y: 6 * (1 - arriving)).opacity(arriving).allowsHitTesting(false)
    }

    @ViewBuilder private func menu(for item: Item) -> some View {
        if upcoming[BigPicture.place(pick.kind, item)] != nil {
            Button("Show Another", systemImage: "arrow.triangle.2.circlepath") { showAnother(item) }
            Divider()
        }
        ItemMenu(item: item)
    }

    private var single: some View {
        ZStack(alignment: .bottom) {
            Button(action: press) {
                art
                    // Its hairline just outside: round the corners there'd be none.
                    .padding(-1)
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        // Dark enough at the bottom for the words, whatever the picture, on every card and all the time: fading it
                        // with the swipe let the picture show through more and less under the words as they came and went.
                        LinearGradient(gradient: .eased(.black, [(wide ? 0.15 : 0.3, 0), (wide ? 0.5 : 0.58, 0.55), (1, 0.92)]), startPoint: .top, endPoint: .bottom).padding(-3)
                    }
                    // Dimmed with plain black over the whole square picture: the colours stay as they are (darkening the picture itself crushed them).
                    .overlay { Color.black.opacity(0.42 * shade).padding(-3) }
                    // Made one picture, then cut once. Cut one by one, the half-covered pixels of the round corners let the bright
                    // poster through the darkness as a thin line. For the same reason the darkness reaches out further than the picture.
                    .compositingGroup()
                    .clipShape(.rect(cornerRadius: radius, style: .continuous))
                    .contentShape(.rect(cornerRadius: radius))
            }
            .buttonStyle(Pressed(pressed: $pressed))
            // The sign and the full story fade into each other as the card moves, following the finger, rather than one
            // replacing the other once it's chosen.
            // One goes before the other comes: halfway, with both half there, the words of the two lay over each other as ghosts.
            let leaving = min(max((shade - 0.08) / 0.3, 0), 1)
            if wide { tag }
            // Another title in its place: the words go as a whole and the new ones come, as the pictures do. Line by line, each slid to its new width.
            ZStack(alignment: .bottom) {
                HeroInfo(pick: pick, all: all, width: size.width, wide: wide, touch: touch)
                    .id(item.showID ?? item.ratingKey)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)).animation(.easeOut(duration: 0.3).delay(0.16)), removal: .opacity.animation(.easeOut(duration: 0.16))))
            }
                .padding(wide ? 20 : 16)
                // Faded as one piece: each word's shadow faded on its own, and where they overlapped it went patchy.
                .compositingGroup()
                .offset(y: 10 * leaving)
                .opacity(1 - leaving)
                .allowsHitTesting(isCurrent && shade < 0.3)
                .accessibilityHidden(!isCurrent)
        }
        .frame(width: size.width, height: size.height)
        // Part of what's lifted: outside of it, the black shape stayed behind under the lifted card.
        .background { shadow }
        // The system's own menu, lifting the card as it is: the shared one puts a grey frame round it, made for small covers.
        #if os(iOS)
        .contentShape(.contextMenuPreview, .rect(cornerRadius: radius, style: .continuous))
        #endif
        .contextMenu { menu(for: item) }
        .accessibilityLabel("\(BigPicture.label(pick)): \(item.kind == .episode ? item.showName : item.title)")
        .accessibilityAction(named: "Show Another") { if upcoming[BigPicture.place(pick.kind, item)] != nil { showAnother(item) } }
    }

    /// Swapped once the new picture is at hand (it normally is, fetched ahead), so it never shows blank in between.
    private func showAnother(_ item: Item) {
        Haptics.pick()
        let kind = pick.kind, slot = slot, upcoming = upcoming[BigPicture.place(pick.kind, item)], wide = wide || pick.other != nil
        Task {
            if let upcoming {
                _ = await first(within: 1.5) { await HeroCard.fetch(upcoming, wide: wide); return true }
            }
            HeroPins.shared.another(kind, instead: item, slot: slot)
        }
    }

    /// The picture a card shows, and at what size.
    static func picture(_ item: Item, wide: Bool) -> (path: String?, pixels: Int) {
        wide ? (item.backdropImage ?? item.stillImage, 1280) : ((item.kind == .episode ? asShow(item) : item).posterImage, 780)
    }
    static func fetch(_ item: Item, wide: Bool) async {
        let picture = picture(item, wide: wide)
        if let path = picture.path, ImageLoader.shared.cached(path, size: picture.pixels) == nil { _ = await ImageLoader.shared.image(path, size: picture.pixels) }
    }

    @ViewBuilder private var art: some View {
        let picture = Self.picture(item, wide: wide)
        Artwork(path: picture.path, pixels: picture.pixels, shape: .rounded(0), symbol: item.kind == .movie ? "film" : "tv", aspect: wide ? 16 / 9 : 2 / 3,
                fallback: wide ? (item.kind == .episode ? Self.asShow(item) : item).posterImage : nil)
            // Another one shown in its place fades over the one before.
            .id(item.id)
            .transition(.opacity)
    }

    /// An episode stands on the poster of its show.
    private static func asShow(_ item: Item) -> Item {
        var show = item
        show.kind = .show
        show.thumb = item.showThumb ?? item.thumb
        show.title = item.showName
        return show
    }
}

/// Draws nothing of its own: the card shows being pressed as a whole, so neither the picture fades (showing the one behind) nor
/// shrinks inside a frame of its own shadow.
private struct Pressed: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, now in pressed = now }
    }
}

/// A name that leads to its page: pointed at, it brightens a little; pressed, it dims.
struct TitleLink: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : hovering ? 0.88 : 1)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .animation(.smooth(duration: 0.15), value: configuration.isPressed)
            .animation(.smooth(duration: 0.15), value: hovering)
    }
}

/// The little sign on a picture at the side: what it is.
private struct HeroTag: View {
    let kind: BigPicture.Kind
    var body: some View {
        let (text, symbol) = switch kind {
        case .discover: (L("Discover"), "sparkles")
        case .going: (L("Continue"), "play.fill")
        case .watchlist: (L("Watchlist"), "bookmark.fill")
        }
        // Frosted like the card's round button, not a black patch stuck on the picture.
        Label(text, systemImage: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(.white.opacity(0.16), in: .capsule)
            .overlay { Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
    }
}

/// On the card in the middle: what it is, how far you are, and the buttons.
private struct HeroInfo: View {
    let pick: BigPicture.Pick
    let all: [Item]
    let width: CGFloat
    /// On a wide picture the words keep to the left and the play button doesn't stretch across.
    let wide: Bool
    let touch: HeroBand.Touch
    private var item: Item { pick.item }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(BigPicture.label(pick), systemImage: pick.kind == .going ? "play.circle.fill" : pick.kind == .discover ? "sparkles" : "bookmark.fill")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            // The name leads to its page: the show's for an episode.
            Button {
                guard !touch.isRecent else { return }
                Haptics.tap()
                if item.kind == .episode { Navigator.shared.openShow(of: item) } else { Navigator.shared.open(item) }
            } label: {
                Text(item.kind == .episode ? item.showName : item.title)
                    .font(.system(size: width < 300 ? 22 : 25, weight: .bold)).tracking(-0.3).foregroundStyle(.white)
                    .lineLimit(2).minimumScaleFactor(0.85).multilineTextAlignment(.leading)
            }
            .buttonStyle(TitleLink())
            if !facts.isEmpty {
                Text(facts).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            }
            // As wide as the two buttons together, so the line and the time left end where they do.
            VStack(alignment: .leading, spacing: 5) {
                if let progress = item.progress {
                    HStack(spacing: 8) {
                        Capsule().fill(.white.opacity(0.28)).frame(height: 4)
                            .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(.white).frame(width: g.size.width * progress) } }
                        Text("\(Int(((item.seconds - (item.resumeSeconds ?? 0)) / 60).rounded(.up))) min left").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85)).monospacedDigit().fixedSize()
                    }
                    .frame(height: 14)
                    .padding(.top, 2)
                }
                HeroButtons(pick: pick, item: item, all: all, wide: wide, touch: touch).padding(.top, 8)
            }
            .fixedSize(horizontal: wide, vertical: false)
        }
        .frame(maxWidth: wide ? width * 0.66 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
    }

    private var facts: String {
        if item.kind == .episode { return [item.episodeLabel, item.title].compactMap { $0 }.joined(separator: " · ") }
        return [item.year.map(String.init), item.genres.first, item.kind == .show ? item.leafCount.map { L($0, "\($0) episode", "\($0) episodes") } : item.seconds > 0 ? item.seconds.spoken : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Play, and where there's more of the kind.
private struct HeroButtons: View {
    let pick: BigPicture.Pick
    let item: Item
    var all: [Item] = []
    let wide: Bool
    let touch: HeroBand.Touch

    var body: some View {
        HStack(spacing: 8) {
            // A swipe that starts on a button doesn't press it.
            Button { guard !touch.isRecent else { return }; Haptics.tap(); Task { await BigPicture.begin(item) } } label: {
                PlayLabel(title: item.progress != nil ? L("Resume") : L("Play"), symbol: "play.fill").frame(maxWidth: wide ? nil : .infinity).frame(minWidth: wide ? 150 : nil)
            }
            .buttonStyle(HeroButton()).fontWeight(.semibold)
            Button { guard !touch.isRecent else { return }; Haptics.tap(); Navigator.shared.open(more) } label: { Image(systemName: moreSymbol).font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40) }
                .buttonStyle(.plain).foregroundStyle(.white)
                .background(.white.opacity(0.18), in: .circle)
                .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5) }
                .contentShape(.circle)
                .tip(moreTitle).accessibilityLabel(moreTitle)
        }
    }

    private var more: Route {
        switch pick.kind {
        case .discover: .discover
        case .watchlist: .watchlist
        case .going: .covers(title: L("Continue Watching"), items: all, sort: .own)
        }
    }
    private var moreTitle: String { pick.kind == .discover ? L("More to Discover") : pick.kind == .watchlist ? L("Your Watchlist") : L("All in Progress") }
    private var moreSymbol: String { pick.kind == .discover ? "sparkles" : pick.kind == .watchlist ? "bookmark" : "list.bullet" }
}

// MARK: - A film and a series on one card

/// Half each: side by side on a wide card, one above the other on an upright one. Press a half and it opens up with its buttons, the other
/// stays beside it as a strip to change your mind with; press the open one's picture for its page. Swiped away, they're halves again.
private struct HeroPair<Choices: View>: View {
    let pick: BigPicture.Pick
    let halves: [Item]
    let isCurrent: Bool
    let size: CGSize
    let wide: Bool
    /// 0 in the middle, 1 at the side.
    let shade: CGFloat
    let touch: HeroBand.Touch
    let press: () -> Void
    @ViewBuilder let choices: (Item) -> Choices
    /// Film or series, not which: another one shown in its place stays open.
    @State private var open: Bool?
    static var motion: Animation { .spring(response: 0.48, dampingFraction: 0.9) }

    private func isOpen(_ item: Item) -> Bool { open == (item.kind == .movie) }

    var body: some View {
        HeroHalves(first: isOpen(halves[0]) ? 1 : 0, second: halves.count > 1 && isOpen(halves[1]) ? 1 : 0, size: size, wide: wide) { place in
            ZStack(alignment: .topLeading) {
                // By film and series, so one that's replaced fades over the one before in its place.
                ForEach(Array(halves.enumerated()), id: \.element.kind) { i, item in
                    let frame = place.frame(i)
                    half(item, place: place, at: i).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                }
                // Dimmed with plain black over the whole, as the other cards are, and cut once.
                Color.black.opacity(0.42 * shade).padding(-3).allowsHitTesting(false)
                sign(place)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .background(.black)
        .compositingGroup()
        .clipShape(.rect(cornerRadius: HeroHalves<EmptyView>.radius, style: .continuous))
        .onChange(of: isCurrent) { _, now in if !now { withAnimation(Self.motion) { open = nil } } }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .init("viebView.half"))) { note in
            if isCurrent { withAnimation(Self.motion) { open = (note.object as? String).map { $0 == "film" } } }
        }
        #endif
        .accessibilityElement(children: .contain).accessibilityLabel(BigPicture.label(pick))
    }

    /// What the card is. On a wide one over the half opened up: it doesn't fit on the strip. It doesn't travel there across the line
    /// between the two, it goes at the one place and comes at the other.
    @ViewBuilder private func sign(_ place: HeroHalves<EmptyView>.Place) -> some View {
        let there = wide ? HeroHalves<EmptyView>.seen(place.second) : 0
        let label = Label(BigPicture.label(pick), systemImage: pick.kind == .discover ? "sparkles" : "bookmark.fill")
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            .shadow(color: .black.opacity(0.5), radius: 5, y: 1)
            .padding(wide ? 18 : 15).fixedSize()
            .allowsHitTesting(false).accessibilityHidden(true)
        label.opacity((wide ? HeroHalves<EmptyView>.seen(1 - place.second) : 1) * (1 - leaving))
        if there > 0 { label.offset(x: place.frame(1).minX).opacity(there * (1 - leaving)) }
    }

    /// The words go first, before the card is far on its way.
    private var leaving: CGFloat { min(max((shade - 0.08) / 0.3, 0), 1) }

    private func tap(_ item: Item) {
        guard isCurrent else { press(); return }
        guard !touch.isRecent else { return }
        Haptics.tap()
        if isOpen(item) { Navigator.shared.open(item) } else { withAnimation(Self.motion) { open = item.kind == .movie } }
    }

    private enum Words { case half, strip, whole }

    private func half(_ item: Item, place: HeroHalves<EmptyView>.Place, at i: Int) -> some View {
        let opened = isOpen(item), frame = place.frame(i)
        let whole = i == 0 ? place.first : place.second, strip = i == 0 ? place.second : place.first
        return ZStack(alignment: .bottomLeading) {
            Button { tap(item) } label: {
                picture(item)
                    .frame(width: frame.width, height: frame.height)
                    .overlay {
                        LinearGradient(gradient: .eased(.black, [(wide ? 0.3 : 0.2, 0), (wide ? 0.62 : 0.6, 0.5), (1, 0.9)]), startPoint: .top, endPoint: .bottom).padding(-3)
                        // Under the line that says what the card is.
                        if i == 0 || wide { LinearGradient(gradient: .eased(.black, [(0, 0.55), (wide ? 0.25 : 0.4, 0)]), startPoint: .top, endPoint: .bottom).padding(-3) }
                    }
                    .clipped().contentShape(.rect)
            }
            .buttonStyle(HalfPressed())
            // Each way of writing it is laid out for the size the half ends up with, and only seen near it. Laid out for every size in between,
            // the lines broke anew on the way, and the buttons were cut off by the edge that was still moving.
            if wide {
                words(item, .half, at: i, place, amount: 1 - whole - strip)
                words(item, .strip, at: i, place, amount: strip)
                words(item, .whole, at: i, place, amount: whole)
            } else { upright(item, at: i, whole: whole, strip: strip) }
        }
        .frame(width: frame.width, height: frame.height, alignment: .bottomLeading).clipped()
        #if os(iOS)
        // Lifted out of the card, a half has corners all round.
        .contentShape(.contextMenuPreview, .rect(cornerRadius: HeroHalves<EmptyView>.radius, style: .continuous))
        #endif
        .contextMenu { choices(item) }
        .accessibilityElement(children: opened ? .contain : .ignore)
        .accessibilityLabel([item.kind == .movie ? L("Film") : L("Show"), item.title, facts(item, all: true)].joined(separator: ", "))
        .accessibilityAddTraits(.isButton).accessibilityAction { tap(item) }
    }

    /// On an upright card a half is always as wide, so the words stay where they are and only the title grows or shrinks, as a picture of itself:
    /// its lines never break anew. It makes room below for the buttons, which come once it's out of their way.
    private func upright(_ item: Item, at i: Int, whole: CGFloat, strip: CGFloat) -> some View {
        let opened = isOpen(item), inner = size.width - 30
        return ZStack(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                // On the upper strip there's only room for the line that says what the card is.
                Text(item.kind == .movie ? "Film" : "Show").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    .opacity(i == 0 ? 1 - min(strip * 2.5, 1) : 1)
                Button { tap(item) } label: {
                    Shrunk(scale: (20 + 4 * whole - 3 * strip) / 24, width: inner) {
                        Text(item.title).font(.system(size: 24, weight: .bold)).tracking(-0.2).foregroundStyle(.white)
                            .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.leading)
                            .scaleEffect((20 + 4 * whole - 3 * strip) / 24, anchor: .topLeading)
                    }
                }
                .buttonStyle(TitleLink())
                Text(facts(item, all: true)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            }
            .padding(.bottom, 50 * whole)
            .allowsHitTesting(opened && isCurrent && shade < 0.3)
            // They come in their own time, rising a little into place once the words are nearly out of their way, and go at once.
            // Tied to how far the half is open, they were all there within three or four frames.
            HeroButtons(pick: pick, item: item, wide: wide, touch: touch).compositingGroup()
                .opacity(opened ? 1 : 0).offset(y: opened ? 0 : 12)
                .animation(opened ? .easeInOut(duration: 0.4).delay(0.16) : .easeOut(duration: 0.14), value: opened)
                .allowsHitTesting(opened && isCurrent && shade < 0.3).accessibilityHidden(!opened)
        }
        .frame(width: inner, alignment: .bottomLeading)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
        .padding(15)
        .compositingGroup()
        .offset(y: 10 * leaving).opacity(1 - leaving)
    }

    @ViewBuilder private func words(_ item: Item, _ form: Words, at i: Int, _ place: HeroHalves<EmptyView>.Place, amount: CGFloat) -> some View {
        let seen = HeroHalves<EmptyView>.seen(amount)
        if seen > 0 {
            let opened = form == .whole
            let width = wide ? place.length(form == .half ? 0.5 : form == .whole ? place.most : 1 - place.most) : size.width
            VStack(alignment: .leading, spacing: 2) {
                // On the upper strip there's only room for the line that says what the card is.
                if wide || form != .strip || i > 0 { Text(item.kind == .movie ? "Film" : "Show").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75)) }
                Button { tap(item) } label: {
                    Text(item.title).font(.system(size: opened ? 24 : wide ? 19 : 20, weight: .bold)).tracking(-0.2).foregroundStyle(.white)
                        .lineLimit(form == .strip && !wide ? 1 : 2).minimumScaleFactor(0.8).multilineTextAlignment(.leading)
                }
                .buttonStyle(TitleLink())
                Text(facts(item, all: opened)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                if opened { HeroButtons(pick: pick, item: item, wide: wide, touch: touch).padding(.top, 9) }
            }
            .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
            .padding(wide ? 18 : 15)
            .frame(width: width, alignment: .leading)
            // Faded as one piece, and rising the last little bit into place.
            .compositingGroup()
            .offset(y: 10 * leaving + (opened ? 8 * (1 - seen) : 0)).opacity(seen * (1 - leaving))
            // The words belong to the picture's press; only the buttons take their own.
            .allowsHitTesting(opened && isOpen(item) && isCurrent && shade < 0.3)
        }
    }

    /// The scene, which bears being cut in half: a poster loses its title or its faces. As large as it has to be to fill the half opened up,
    /// so opening only uncovers more of it on a wide card.
    @ViewBuilder private func picture(_ item: Item) -> some View {
        let art = HeroCard.picture(item, wide: true)
        let path = art.path ?? item.posterImage
        Color.clear.overlay {
            Artwork(path: path, pixels: art.pixels, shape: .rounded(0), symbol: item.kind == .movie ? "film" : "tv", aspect: art.path == nil ? 2 / 3 : 16 / 9, fallback: item.posterImage)
                .aspectRatio(art.path == nil ? 2 / 3 : 16 / 9, contentMode: .fill)
                .id(item.id).transition(.opacity)
        }
    }

    /// How long it takes comes first: that often decides it.
    private func facts(_ item: Item, all: Bool) -> String {
        let time = item.seconds > 0 ? item.kind == .movie ? item.seconds.spoken : L("\(item.seconds.spoken) each") : nil
        let episodes = item.kind == .show ? item.leafCount.map { L($0, "\($0) episode", "\($0) episodes") } : nil
        return ([time, episodes, item.genres.first] + (all ? [item.year.map(String.init)] : [])).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Where the two halves are, worked out again on every frame of a move from how far each is opened up: all that's on them follows from
/// that, the pictures, the line between them and which words are there, and nothing goes its own way.
private struct HeroHalves<Content: View>: View, Animatable {
    /// 0 not at all, 1 wholly. While one gives way to the other, neither passes through the state in which both are even.
    var first: CGFloat, second: CGFloat
    let size: CGSize
    let wide: Bool
    @ViewBuilder let content: (HeroHalves<EmptyView>.Place) -> Content

    static var radius: CGFloat { 18 }
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(first, second) }
        set { first = newValue.first; second = newValue.second }
    }
    /// One form goes before the other comes: with both half there, their words lay over each other as ghosts.
    static func seen(_ amount: CGFloat) -> CGFloat { let x = min(max((amount - 0.5) / 0.42, 0), 1); return x * x * (3 - 2 * x) }

    struct Place {
        let first: CGFloat, second: CGFloat, size: CGSize, wide: Bool
        let gap: CGFloat = 2
        /// Of the card, for the half that's opened up.
        var most: CGFloat { wide ? 0.7 : 0.68 }
        private var all: CGFloat { (wide ? size.width : size.height) - gap }
        func length(_ share: CGFloat) -> CGFloat { all * share }
        func frame(_ i: Int) -> CGRect {
            let one = length(min(max(0.5 + (most - 0.5) * (first - second), 0.1), 0.9)), start = i == 0 ? 0 : one + gap, long = i == 0 ? one : all - one
            return wide ? CGRect(x: start, y: 0, width: long, height: size.height) : CGRect(x: 0, y: start, width: size.width, height: long)
        }
    }
    var body: some View { content(.init(first: first, second: second, size: size, wide: wide)) }
}

/// Laid out at its own width, and taking up only as much room as it's drawn at.
private struct Shrunk: Layout {
    let scale: CGFloat, width: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let full = subviews.first?.sizeThatFits(.init(width: width, height: nil)) ?? .zero
        return CGSize(width: full.width * scale, height: full.height * scale)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: width, height: nil))
    }
}

/// Dims a little while it's pressed.
private struct HalfPressed: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.overlay { Color.black.opacity(configuration.isPressed ? 0.18 : 0).allowsHitTesting(false) }.animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

#if os(macOS)
/// Two fingers sideways over the band. It watches the trackpad only while the pointer is over it, and only takes gestures that start
/// sideways: up and down still scrolls the page.
private struct TrackpadSwipe: NSViewRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    @Environment(\.isTopPage) private var isTop

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.changed = changed; view.ended = ended; view.isFront = isTop }

    final class Watcher: NSView {
        var isFront = true
        var changed: (CGFloat) -> Void = { _ in }
        var ended: (CGFloat) -> Void = { _ in }
        private var monitor: Any?
        private enum Way { case undecided, sideways, other }
        private var way = Way.other
        private var x: CGFloat = 0, y: CGFloat = 0, last: CGFloat = 0, swallowsMomentum = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.look(at: event) ?? event }
            }
        }

        private func look(at event: NSEvent) -> NSEvent? {
            // Not while its page lies hidden behind another, nor while two fingers are taking you back, or gliding on after it.
            guard event.window === window, event.hasPreciseScrollingDeltas, isFront, !SwipeBack.shared.holds(event) else { return event }
            // The glide after the fingers lift belongs to a swipe that was ours.
            if !event.momentumPhase.isEmpty { return swallowsMomentum ? nil : event }
            if event.phase.contains(.began) {
                swallowsMomentum = false
                way = bounds.contains(convert(event.locationInWindow, from: nil)) ? .undecided : .other
                x = 0; y = 0; last = 0
            }
            switch way {
            case .other: return event
            case .undecided:
                x += event.scrollingDeltaX; y += event.scrollingDeltaY
                guard hypot(x, y) >= 4 else { return event }
                way = abs(x) > abs(y) * 1.2 ? .sideways : .other
                return way == .sideways ? nil : event
            case .sideways:
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    way = .other; swallowsMomentum = true
                    ended(x + last * 12)
                    return nil
                }
                x += event.scrollingDeltaX; last = event.scrollingDeltaX
                changed(x)
                return nil
            }
        }
    }
}
#endif
