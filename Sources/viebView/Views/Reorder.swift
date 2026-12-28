import SwiftUI

/// Rows of one height that can be sorted by a handle, as in viebOmatics. They only move up and down, and never out of the list.
struct ReorderList<Entry: Identifiable, Row: View>: View {
    let entries: [Entry]
    let rowHeight: CGFloat
    /// From one place to another, both counted in the list as it is before the move.
    let move: (_ from: Int, _ to: Int) -> Void
    @ViewBuilder let row: (Entry) -> Row
    var editing = true
    /// The row draws its handle itself, at its end, and is a thing of its own with a shape: nothing is put beside or behind it.
    var onRow = false

    private struct Drag { let id: Entry.ID, from: Int; var way: CGFloat, target: Int }
    @State private var drag: Drag?
    /// Falls back by itself when the system takes the touch away.
    @GestureState private var holding = false
    /// Put back with Escape while still held: nothing more until it's let go.
    @State private var cancelled = false
    /// Let go and on its way into its place: still over the others until it's there.
    @State private var landing: Entry.ID?

    private func top(_ i: Int, _ id: Entry.ID) -> CGFloat {
        guard let drag else { return CGFloat(i) * rowHeight }
        if id == drag.id { return lifted(drag) }
        let others = i > drag.from ? i - 1 : i
        return CGFloat(others >= drag.target ? others + 1 : others) * rowHeight
    }
    /// A little give at both ends instead of a hard stop.
    private func lifted(_ drag: Drag) -> CGFloat {
        let y = CGFloat(drag.from) * rowHeight + drag.way, end = CGFloat(entries.count - 1) * rowHeight
        return y < 0 ? max(y * 0.15, -8) : y > end ? end + min((y - end) * 0.15, 8) : y
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear.frame(height: CGFloat(entries.count) * rowHeight)
            ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                let up = drag?.id == entry.id
                Group {
                    if onRow {
                        row(entry).overlay(alignment: .trailing) { handle(entry, i).frame(width: 72, height: rowHeight) }
                            .shadow(color: .black.opacity(up ? 0.38 : 0), radius: 14, y: 7)
                    } else {
                        HStack(spacing: 0) {
                            row(entry)
                            Image(systemName: "line.3.horizontal").font(.system(size: 15)).foregroundStyle(.tertiary)
                                .frame(width: 52, height: rowHeight).overlay { handle(entry, i) }
                        }
                        .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial).shadow(color: .black.opacity(0.25), radius: 10, y: 4).padding(.horizontal, 4).opacity(up ? 1 : 0) }
                        .overlay(alignment: .bottom) { if i < entries.count - 1 { Divider().padding(.leading, 52).padding(.trailing, PartStyle.inset).opacity(drag == nil ? 1 : 0) } }
                    }
                }
                .frame(height: rowHeight)
                .scaleEffect(up && onRow ? 1.025 : 1)
                .offset(y: top(i, entry.id))
                .zIndex(up ? 2 : landing == entry.id ? 1 : 0)
                .animation(up ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: top(i, entry.id))
                .transition(.opacity)
                .accessibilityAction(named: "Move Up") { if i > 0 { move(i, i - 1) } }
                .accessibilityAction(named: "Move Down") { if i < entries.count - 1 { move(i, i + 1) } }
            }
        }
        .onChange(of: holding) { if !holding { drop() } }
    }

    /// Where it's taken hold of: larger than what's drawn.
    @ViewBuilder private func handle(_ entry: Entry, _ i: Int) -> some View {
        #if os(iOS)
        // The system's own kind of touch, which the list's scrolling has to wait for. With SwiftUI's the two raced each other: now the
        // row moved, now the page, and sometimes the page took over halfway and the row fell back.
        Color.clear.contentShape(Rectangle())
            .gesture(HandleTouch(isOn: editing, began: { lift(entry, i) }, moved: { carry(entry, by: $0) }, ended: { drop() }))
            .allowsHitTesting(editing)
            .accessibilityHidden(true)
        #else
        Color.clear.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($holding) { _, holding, _ in holding = true }
                .onChanged { value in if drag == nil, !cancelled { lift(entry, i) }; carry(entry, by: value.translation.height) }, isEnabled: editing)
            .pointerStyle(.grabIdle)
            .accessibilityHidden(true)
        #endif
    }

    private func lift(_ entry: Entry, _ i: Int) {
        guard drag == nil, !cancelled else { return }
        DragCancel.shared.began(putBack)
        Haptics.lift()
        landing = nil
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { drag = Drag(id: entry.id, from: i, way: 0, target: i) }
    }
    private func carry(_ entry: Entry, by way: CGFloat) {
        guard !cancelled, var now = drag, now.id == entry.id else { return }
        now.way = way
        let exact = lifted(now) / rowHeight
        // Clearly past the middle, or two neighbours would keep swapping on the line between them.
        if abs(exact - CGFloat(now.target)) > 0.6 { now.target = min(max(Int(exact.rounded()), 0), entries.count - 1); Haptics.tick() }
        // The one held follows the finger as it is; the others have their own spring.
        var still = Transaction(); still.disablesAnimations = false
        withTransaction(still) { drag = now }
    }

    /// Escape: all back where it was.
    private func putBack() {
        guard drag != nil else { return }
        cancelled = true
        land(drag?.id)
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { drag = nil }
        Haptics.tick()
    }

    private func drop() {
        DragCancel.shared.ended()
        cancelled = false
        guard let done = drag else { return }
        land(done.id)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
            drag = nil
            if done.target != done.from { move(done.from, done.target) }
        }
        Haptics.drop()
    }
    private func land(_ id: Entry.ID?) {
        landing = id
        Task { try? await Task.sleep(for: .milliseconds(420)); if landing == id { landing = nil } }
    }
}

#if os(iOS)
/// A finger on a handle: from the moment it touches, up and down only, and nobody else gets it meanwhile.
private struct HandleTouch: UIGestureRecognizerRepresentable {
    let isOn: Bool
    let began: () -> Void, moved: (CGFloat) -> Void, ended: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start: CGFloat = 0
        func gestureRecognizer(_ one: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ one: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.04
        press.allowableMovement = .greatestFiniteMagnitude
        press.delegate = context.coordinator
        return press
    }
    func updateUIGestureRecognizer(_ press: UILongPressGestureRecognizer, context: Context) { if press.isEnabled != isOn { press.isEnabled = isOn } }
    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let y = press.location(in: nil).y
        switch press.state {
        case .began: context.coordinator.start = y; began()
        case .changed: moved(y - context.coordinator.start)
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }
}
#endif
