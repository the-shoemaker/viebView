import SwiftUI

/// A list turning into a grid and back in one movement: every picture flies from its place in the one to its place in the other,
/// its title goes along, and what only one of them has comes and goes on the way. For a moment both are there, one over the other.
///
/// The parts say who they are with `.morphs(id, …)`. Several of one side may belong to the same one of the other
/// (a show's days in the history and its season's cover): they come together, or spread out from it.
struct Morphing<First: View, Second: View>: View {
    let showsSecond: Bool
    @ViewBuilder let first: First
    @ViewBuilder let second: Second
    @State private var morph: Morph

    init(_ showsSecond: Bool, @ViewBuilder first: () -> First, @ViewBuilder second: () -> Second) {
        self.showsSecond = showsSecond; self.first = first(); self.second = second()
        _morph = State(initialValue: Morph(showsSecond))
    }

    var body: some View {
        MorphLayout(progress: morph.progress) {
            Group { if morph.isFlying || !morph.isSecond { first.environment(\.morphSide, .first).transition(.identity) } }.frame(maxWidth: .infinity, alignment: .topLeading)
            Group { if morph.isFlying || morph.isSecond { second.environment(\.morphSide, .second).transition(.identity) } }.frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .environment(\.morph, morph)
        .allowsHitTesting(!morph.isFlying)
        .onChange(of: showsSecond) { morph.go(to: showsSecond) }
    }
}

enum MorphSide { case first, second }
enum MorphKind {
    /// Takes on the other's place and size.
    case picture
    /// Goes to where the other's words begin, and turns into them.
    case words
    /// Only one side has it: goes with its picture for a while.
    case follows
}

extension EnvironmentValues {
    @Entry var morph: Morph? = nil
    @Entry var morphSide = MorphSide.first
}

extension View {
    /// A part of a list that turns into a grid. Without an id it only comes and goes. Anywhere else this does nothing.
    func morphs(_ id: String? = nil, _ kind: MorphKind = .follows) -> some View { modifier(MorphPiece(id: id, kind: kind)) }
}

@MainActor @Observable final class Morph {
    private(set) var isSecond: Bool
    private(set) var isFlying = false
    /// The way is known: before, the new side is there but not to be seen yet.
    private(set) var isOnItsWay = false
    /// 0: the first side, 1: the second.
    private(set) var progress: Double
    /// Where each part is at either end.
    private(set) var ways: [UUID: (from: CGRect, to: CGRect)] = [:]
    @ObservationIgnored private var frames: [UUID: (id: String, kind: MorphKind, side: MorphSide, frame: CGRect)] = [:]
    @ObservationIgnored private var flights = 0

    init(_ second: Bool) { isSecond = second; progress = second ? 1 : 0 }

    static var move: Animation { Platform.reduceMotion ? .easeInOut(duration: 0.25) : .spring(response: 0.5, dampingFraction: 0.9) }

    func note(_ piece: UUID, _ id: String, _ kind: MorphKind, _ side: MorphSide, _ frame: CGRect) { if isFlying, !isOnItsWay { frames[piece] = (id, kind, side, frame) } }

    func go(to second: Bool) {
        guard second != isSecond else { return }
        isSecond = second
        flights += 1
        let flight = flights
        // Turned around on the way: back along the same path.
        if isFlying { if isOnItsWay { fly(flight) }; return }
        frames = [:]; ways = [:]
        isFlying = true
        Task {
            // Until the new side has been laid out.
            try? await Task.sleep(for: .milliseconds(34))
            if !Platform.reduceMotion { findWays() }
            isOnItsWay = true
            fly(flights)
        }
    }
    private func fly(_ flight: Int) {
        withAnimation(Self.move, completionCriteria: .logicallyComplete) { progress = isSecond ? 1 : 0 } completion: { [self] in
            guard flight == flights else { return }
            if AppInfo.isDriven { print("MORPH done,", ways.count, "parts") }
            isFlying = false; isOnItsWay = false; ways = [:]; frames = [:]
        }
    }

    private func findWays() {
        // The first of several: the one furthest up.
        var pictures: [MorphSide: [String: CGRect]] = [:], words = pictures
        for piece in frames.values.sorted(by: { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }) {
            if piece.kind == .picture, pictures[piece.side]?[piece.id] == nil { pictures[piece.side, default: [:]][piece.id] = piece.frame }
            if piece.kind == .words, words[piece.side]?[piece.id] == nil { words[piece.side, default: [:]][piece.id] = piece.frame }
        }
        for (key, piece) in frames {
            let other: MorphSide = piece.side == .first ? .second : .first
            var there: CGRect?
            switch piece.kind {
            case .picture: there = pictures[other]?[piece.id]
            case .words: there = words[other]?[piece.id].map { CGRect(origin: $0.origin, size: piece.frame.size) }
            case .follows:
                if let a = pictures[piece.side]?[piece.id], let b = pictures[other]?[piece.id] { there = piece.frame.offsetBy(dx: (b.minX - a.minX) * 0.5, dy: (b.minY - a.minY) * 0.5) }
            }
            if let there { ways[key] = piece.side == .first ? (piece.frame, there) : (there, piece.frame) }
        }
    }
}

private struct MorphPiece: ViewModifier {
    let id: String?
    let kind: MorphKind
    @Environment(\.morph) private var morph
    @Environment(\.morphSide) private var side
    @State private var key = UUID()

    func body(content: Content) -> some View {
        if let morph {
            let flying = morph.isFlying
            content
                .modifier(MorphMove(progress: morph.progress, way: morph.ways[key], kind: kind, side: side, toSecond: morph.isSecond, isFlying: flying, isOnItsWay: morph.isOnItsWay))
                .onGeometryChange(for: CGRect.self) { flying ? $0.frame(in: .global) : .zero } action: { if let id, $0 != .zero { morph.note(key, id, kind, side, $0) } }
        } else { content }
    }
}

private struct MorphMove: ViewModifier, Animatable {
    var progress: Double
    let way: (from: CGRect, to: CGRect)?
    let kind: MorphKind, side: MorphSide, toSecond: Bool, isFlying: Bool, isOnItsWay: Bool
    var animatableData: Double { get { progress } set { progress = newValue } }

    func body(content: Content) -> some View {
        let shown = opacity, p = progress, way = isFlying ? way : nil, scales = kind == .picture
        content
            .visualEffect { view, proxy in
                let own = proxy.frame(in: .global)
                var dx = 0.0, dy = 0.0, w = 1.0, h = 1.0
                if let way, own.width > 0, own.height > 0 {
                    dx = way.from.minX + (way.to.minX - way.from.minX) * p - own.minX
                    dy = way.from.minY + (way.to.minY - way.from.minY) * p - own.minY
                    if scales {
                        w = (way.from.width + (way.to.width - way.from.width) * p) / own.width
                        h = (way.from.height + (way.to.height - way.from.height) * p) / own.height
                    }
                }
                return view.scaleEffect(x: max(w, 0.01), y: max(h, 0.01), anchor: .topLeading).offset(x: dx, y: dy)
            }
            .opacity(shown)
    }

    private var opacity: Double {
        guard isFlying else { return 1 }
        let coming = (side == .second) == toSecond
        guard isOnItsWay else { return coming ? 0 : 1 }
        // How far along, from 0 to 1, whichever the direction.
        let q = toSecond ? progress : 1 - progress
        func rise(_ a: Double, _ b: Double) -> Double { let t = min(1, max(0, (q - a) / (b - a))); return t * t * (3 - 2 * t) }
        guard way != nil else { return coming ? rise(0.4, 1) : 1 - rise(0, 0.35) }
        switch kind {
        // The second side lies on top: only one of the two may be see-through at a time, or the page would shine through both.
        case .picture: return side == .second ? (coming ? rise(0, 0.3) : 1 - rise(0.05, 0.4)) : coming ? 1 : 1 - rise(0.55, 0.9)
        case .words: return coming ? rise(0.5, 0.92) : 1 - rise(0, 0.25)
        case .follows: return coming ? rise(0.5, 1) : 1 - rise(0, 0.25)
        }
    }
}

/// Both sides over each other from the top, as tall as the one, then the other, and in between on the way.
private struct MorphLayout: Layout {
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        guard sizes.count == 2 else { return sizes.first ?? .zero }
        let p = min(1, max(0, progress))
        // While only one is there, its height is the whole truth.
        let height = sizes[0].height == 0 ? sizes[1].height : sizes[1].height == 0 ? sizes[0].height : sizes[0].height * (1 - p) + sizes[1].height * p
        return CGSize(width: proposal.width ?? max(sizes[0].width, sizes[1].width), height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }
}
