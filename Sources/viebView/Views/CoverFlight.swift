import SwiftUI

/// The cover you click grows into the page it opens, and shrinks back to its place when you return.
/// Drawn above the pages, because cards are cut off by their shelves and pages load while the cover is already on its way.
#if os(macOS)
@MainActor @Observable
final class CoverFlight {
    static let shared = CoverFlight()

    struct Flight { let key: String, art: FlyingArt, returning: Bool; var rect: CGRect, radius: CGFloat
        /// The play button it had under the pointer fades on the way.
        var badge: CoverBadge?, badgeStrength = 1.0
    }
    private struct Trip { let depth: Int, key: String, art: FlyingArt, source: UUID, radius: CGFloat }

    private(set) var flight: Flight?
    /// While a cover is in the air, its two ends are empty.
    private(set) var hiddenSource: UUID?
    private(set) var hiddenLanding: String?
    /// Where the open pages were opened from.
    private var trips: [Trip] = []

    @ObservationIgnored var area = CGRect.zero
    @ObservationIgnored private var places: [UUID: CGRect] = [:]
    @ObservationIgnored private var landings: [String: CGRect] = [:]
    @ObservationIgnored private var landed: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var arrived = false

    /// Where the poster of every page is: always the same place, so it can fly there before the page has loaded.
    static let width: CGFloat = 220, height: CGFloat = 330, radius: CGFloat = 12, top: CGFloat = 150
    private static let motion = Animation.spring(response: 0.46, dampingFraction: 0.88)

    func tracks(_ source: UUID) -> Bool { trips.contains { $0.source == source } }
    func place(_ source: UUID, _ rect: CGRect?) {
        places[source] = rect
        // The page behind still settled while the cover was on its way back: it follows, instead of landing where the card was a moment ago.
        guard let rect, let flight, flight.returning, hiddenSource == source, let goal, abs(goal.minX - rect.minX) + abs(goal.minY - rect.minY) + abs(goal.width - rect.width) > 1 else { return }
        self.goal = rect
        withAnimation(.smooth(duration: 0.22)) { self.flight?.rect = rect }
    }
    /// Where the cover in the air is going.
    @ObservationIgnored private var goal: CGRect?

    func open(_ route: Route, art: FlyingArt, from source: UUID, radius: CGFloat, badge: CoverBadge? = nil) {
        let nav = Navigator.shared, depth = nav.path.count
        guard let key = route.landing, !Platform.reduceMotion, let place = places[source], place.intersects(area) else { return nav.open(route) }
        nav.open(route)
        guard nav.path.count == depth + 1 else { return }
        trips.removeAll { $0.depth >= depth }
        // A round picture becomes a rounded square on its way.
        let radius = min(radius, place.width / 2, place.height / 2)
        trips.append(Trip(depth: depth, key: key, art: art, source: source, radius: radius))
        hiddenSource = source; hiddenLanding = key
        // The page isn't there yet, but its cover always has the same place.
        let target = CGRect(x: area.minX + pageMargin, y: area.minY + Self.top, width: Self.width, height: Self.height)
        fly(Flight(key: key, art: art, returning: false, rect: place, radius: radius, badge: badge), to: target, radius: Self.radius)
    }

    /// Before the page goes.
    func back(to depth: Int) {
        guard let trip = trips.last(where: { $0.depth == depth }), !Platform.reduceMotion else { return finish() }
        let from = flight.map(\.rect) ?? landings[trip.key]
        // Scrolled away at either end: nothing to fly.
        guard let from, let place = places[trip.source], from.maxY > area.minY + 30, place.intersects(area) else { return finish() }
        hiddenSource = trip.source; hiddenLanding = trip.key
        fly(Flight(key: trip.key, art: trip.art, returning: true, rect: from, radius: Self.radius), to: place, radius: trip.radius)
    }

    /// Another section, or a search: whatever was on its way is gone.
    func pathChanged(_ count: Int) {
        if flight?.returning == true { return }
        if trips.contains(where: { $0.depth >= count }) { trips.removeAll { $0.depth >= count }; finish() }
    }

    func land(_ key: String, _ rect: CGRect?) {
        if rect == nil { landed[key] = nil } else if landed[key] == nil { landed[key] = .now }
        landings[key] = rect
        guard rect != nil, arrived, let flight, !flight.returning, flight.key == key else { return }
        settleOnceVisible(key)
    }

    /// A page that has just loaded is still fading in. Until it's there, the flying picture stays.
    private func settleOnceVisible(_ key: String) {
        let left = .milliseconds(280) - (ContinuousClock.now - (landed[key] ?? .now))
        guard left > .zero else { return settle() }
        let now = number
        Task { try? await Task.sleep(for: left); if now == number { settle() } }
    }

    private func fly(_ new: Flight, to rect: CGRect, radius: CGFloat) {
        number += 1
        goal = rect
        arrived = false
        flight = new
        let now = number
        Task {
            // Seen once where it starts.
            try? await Task.sleep(for: .milliseconds(16))
            guard now == number else { return }
            withAnimation(.easeOut(duration: 0.26)) { flight?.badgeStrength = 0 }
            withAnimation(Self.motion, completionCriteria: .logicallyComplete) { flight?.rect = rect; flight?.radius = radius } completion: { [self] in
                guard now == number else { return }
                arrived = true
                if new.returning { settle() } else if landings[new.key] != nil { settleOnceVisible(new.key) }
            }
            try? await Task.sleep(for: .seconds(6))
            if now == number { finish() }
        }
    }

    private func settle() {
        guard let flight else { return }
        if !flight.returning, let place = landings[flight.key], abs(place.minX - flight.rect.minX) + abs(place.minY - flight.rect.minY) > 1, place.intersects(area) {
            let now = number
            return withAnimation(.smooth(duration: 0.2)) { self.flight?.rect = place } completion: { [self] in if now == number { finish() } }
        }
        finish()
    }

    private func finish() {
        number += 1
        flight = nil; hiddenSource = nil; hiddenLanding = nil
        trips.removeAll { $0.depth >= Navigator.shared.path.count }
    }
}

/// The cover in the air.
struct CoverFlightLayer: View {
    private var flights: CoverFlight { .shared }
    var body: some View {
        GeometryReader { geo in
            let area = geo.frame(in: .global)
            if let flight = flights.flight {
                Group {
                    switch flight.art {
                    case .cover(let path): Artwork(path: path, pixels: 640, shape: .rounded(0), aspect: flight.rect.width / max(flight.rect.height, 1))
                    }
                }
                    .overlay { if let badge = flight.badge { PlayBadge(badge: badge).opacity(flight.badgeStrength) } }
                    .clipShape(.rect(cornerRadius: flight.radius, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 9)
                    .frame(width: flight.rect.width, height: flight.rect.height)
                    .position(x: flight.rect.midX - area.minX, y: flight.rect.midY - area.minY)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flights.area = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A cover that can take off. Its place is only followed while it matters.
struct CoverSource: ViewModifier {
    let id: UUID
    let hovering: Bool
    @MainActor static func isAway(_ id: UUID) -> Bool { CoverFlight.shared.hiddenSource == id }
    private var flights: CoverFlight { .shared }
    func body(content: Content) -> some View {
        content
            .opacity(flights.hiddenSource == id ? 0 : 1)
            .background {
                if hovering || AppInfo.isDemo || flights.tracks(id) {
                    GeometryReader { geo in Color.clear.onChange(of: geo.frame(in: .global), initial: true) { _, rect in flights.place(id, rect) } }
                }
            }
            .onDisappear { flights.place(id, nil) }
    }
}

struct CoverLanding: ViewModifier {
    let key: String?
    var isTile = false
    private var flights: CoverFlight { .shared }
    func body(content: Content) -> some View {
        content
            .opacity(key != nil && flights.hiddenLanding == key ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if let key { flights.land(key, $0) } }
            // Turned to another episode: the cover it came with has no place here any more, and the page just fades on the way back.
            .onChange(of: key) { old, _ in if let old { flights.land(old, nil) } }
            .onDisappear { if let key { flights.land(key, nil) } }
    }
}
/// On the Mac only the cover flies; the page is already there.
struct AfterCover: ViewModifier { func body(content: Content) -> some View { content } }
#else
/// On iPhone the system does it: pages zoom out of what you pressed.
struct CoverSource: ViewModifier {
    let id: UUID
    let hovering: Bool
    static func isAway(_ id: UUID) -> Bool { false }
    @Environment(\.zoomSpace) private var space
    func body(content: Content) -> some View {
        if let space { content.matchedTransitionSource(id: id, in: space) } else { content }
    }
}
struct CoverLanding: ViewModifier {
    let key: String?
    var isTile = false
    @Environment(CoverZoom.Arrival.self) private var arrival: CoverZoom.Arrival?
    func body(content: Content) -> some View { content.background { if !isTile { CoverZoom.MarkView(arrival: arrival).accessibilityHidden(true) } } }
}
/// What's around a large cover. While the cover is on its way the page is only partly there, cut off at the side it comes from:
/// so it travels alone, and the rest appears once it has arrived.
struct AfterCover: ViewModifier {
    @Environment(CoverZoom.Arrival.self) private var arrival: CoverZoom.Arrival?
    func body(content: Content) -> some View {
        let away = arrival?.isTravelling == true
        // Its own animation, not the one of the moment it changed: a part laid out anew just then (the header, once it knows its width) could stay hidden.
        content.opacity(away ? 0 : 1).animation(.easeOut(duration: away ? 0.1 : 0.28), value: away)
    }
}
struct ZoomIn: ViewModifier {
    let route: Route
    @State private var arrival = CoverZoom.Arrival()
    @Environment(\.zoomSpace) private var space
    func body(content: Content) -> some View {
        Group { if let space, let source = Navigator.shared.zooms[route] { content.navigationTransition(.zoom(sourceID: source, in: space)) } else { content } }
            .environment(arrival)
    }
}
extension EnvironmentValues { @Entry var zoomSpace: Namespace.ID? }
#endif

/// The play button on a cover under the pointer: in the corner, on a round picture's middle, or over a small one in a list.
/// `raised`: in the corner, but above a progress bar along the bottom.
enum CoverBadge { case corner, raised, middle, row }

struct PlayBadge: View {
    let badge: CoverBadge
    var play: () -> Void = {}
    var body: some View {
        if badge == .row {
            Button(action: play) {
                Image(systemName: "play.fill").font(.system(size: 13)).foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.45))
            }
            .buttonStyle(FeltButton()).accessibilityLabel("Play")
        } else {
            Color.black.opacity(0.22).allowsHitTesting(false)
                .overlay(alignment: badge == .middle ? .center : .bottomLeading) {
                    Button(action: play) { Image(systemName: "play.fill").font(.system(size: 14)).frame(width: 20, height: 20) }
                        .buttonStyle(.glass).buttonBorderShape(.circle).padding(10).padding(.bottom, badge == .raised ? 10 : 0).tip(L("Play"))
                }
        }
    }
}

/// What flies: a poster.
enum FlyingArt { case cover(String?) }

extension Route {
    /// Pages with a picture at the top, by what's in them.
    var landing: String? {
        switch self {
        case .item(let item) where item.kind != .episode: item.id
        case .collection(let item): item.id
        default: nil
        }
    }
}

extension Navigator {
    func open(_ item: Item, from source: UUID, radius: CGFloat, badge: CoverBadge? = nil) { if let route = Route(item) { open(route, art: .cover(item.posterImage), from: source, radius: radius, badge: badge) } }

    /// The picture that was pressed grows into the page.
    func open(_ route: Route, art: FlyingArt, from source: UUID, radius: CGFloat, badge: CoverBadge? = nil) {
        #if os(macOS)
        CoverFlight.shared.open(route, art: art, from: source, radius: radius, badge: badge)
        #else
        zooms[route] = source
        open(route)
        #endif
    }
}
