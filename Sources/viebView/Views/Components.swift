import SwiftUI

extension Double {
    /// 3:07, 1:02:45
    var clock: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let s = Int(self)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    /// 52 min, 1 hr 12 min
    var spoken: String {
        let minutes = Int((self / 60).rounded())
        if minutes < 1 { return L("\(Int(self)) sec") }
        return minutes < 60 ? L("\(minutes) min") : minutes % 60 > 0 ? L("\(minutes / 60) hr \(minutes % 60) min") : L("\(minutes / 60) hr")
    }
}

#if os(macOS)
let rowFont: CGFloat = 13
#else
let rowFont: CGFloat = 15
#endif

/// The text size chosen in iOS, within what the pages have room for. The Mac has no such setting.
enum TextScale {
    #if os(iOS)
    nonisolated(unsafe) private(set) static var now: CGFloat = 1
    /// Read once per change: every text on every page asks for it.
    @MainActor static func update() { now = min(max(UIFontMetrics(forTextStyle: .body).scaledValue(for: 100) / 100, 0.88), 1.3) }
    #else
    static let now: CGFloat = 1
    #endif
}

extension Font {
    static func scaled(size: CGFloat, weight: Font.Weight = .regular) -> Font { .system(size: size * TextScale.now, weight: weight) }
}

/// A toggle you can tell is on. The neutral accent colour would make it grey, as if it were switched off for good.
struct Switch: View {
    let title: String
    @Binding var isOn: Bool
    /// What the settings' search knows it by, where the title alone isn't enough.
    let spot: String
    init(_ title: LocalizedStringResource, isOn: Binding<Bool>, spot: String? = nil) { self.title = title.text; _isOn = isOn; self.spot = spot ?? title.name }
    init(ready title: String, isOn: Binding<Bool>, spot: String) { self.title = title; _isOn = isOn; self.spot = spot }

    var body: some View {
        Toggle(title, isOn: $isOn).partSpot(spot)
    }
}

/// The switch for any toggle that isn't in a menu or in the settings (there `partSwitches` says the colour): green with the neutral accent (which would make on and off the same white), otherwise the accent.
struct AccentSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Tinted(configuration: configuration) }

    private struct Tinted: View {
        let configuration: ToggleStyleConfiguration
        @AppStorage("accent") private var accent = Accent.neutral
        @Environment(\.labelsVisibility) private var labels
        var body: some View {
            if labels == .hidden { button } else {
                // A row like the others on a card.
                PartRow { PartRowText { configuration.label }.accessibilityHidden(true); button.labelsHidden() }
            }
        }
        @ViewBuilder private var button: some View {
            let on = accent == .neutral ? Color.green : accent.color
            #if os(macOS)
            Toggle(configuration).toggleStyle(Look(on: on))
            #else
            Toggle(configuration).toggleStyle(.switch).tint(on)
            #endif
        }
    }

    #if os(macOS)
    /// The system greys out switches in windows that aren't in front, and then on and off look nearly the same. This one stays clear.
    private struct Look: ToggleStyle {
        let on: Color
        @Environment(\.controlSize) private var size
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View {
            let scale: CGFloat = size == .mini ? 0.72 : size == .small ? 0.86 : 1
            Group {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? AnyShapeStyle(on) : AnyShapeStyle(.primary.opacity(0.16)))
                    Capsule().fill(.white).frame(width: 22 * scale, height: 16 * scale).padding(2 * scale)
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                }
                .frame(width: 40 * scale, height: 20 * scale)
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onTapGesture { Haptics.pick(); withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { configuration.isOn.toggle() } }
                .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
            }
        }
    }
    #endif
}

/// Text that leads somewhere: underlined under the pointer.
struct LinkText: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    init(_ text: String, action: @escaping () -> Void) { self.text = text; self.action = action }

    var body: some View {
        Text(text)
            .underline(hovering)
            .lineLimit(1)
            .contentShape(Rectangle())
            .pageHover { hovering = $0 }
            .onTapGesture { Haptics.tap(); action() }
            .modifier(LinkPointer())
            .accessibilityAddTraits(.isLink)
            .accessibilityAction(.default, action)
    }
}

private struct LinkPointer: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.pointerStyle(.link)
        #else
        content
        #endif
    }
}

/// When the song changes, what's about the old one melts into what's about the new one.
struct Melting<Key: Hashable, Content: View>: View {
    let key: Key
    var alignment = Alignment.leading
    /// Pictures only fade.
    var isPicture = false
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: alignment) {
            content.id(key).transition(isPicture || Platform.reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace(.downUp)))
        }
        .animation(.smooth(duration: isPicture ? 0.6 : 0.5), value: key)
    }
}

/// The line under a row. Not while the pointer is on the row, and not while it's lifted.
struct RowLine: View {
    let hidden: Bool
    @Environment(\.isLifted) private var isLifted
    var body: some View { Divider().opacity(hidden || isLifted ? 0 : 0.6).animation(.easeOut(duration: 0.18), value: isLifted) }
}
extension EnvironmentValues {
    /// Held down, with its menu open.
    @Entry var isLifted = false
}

extension View {
    /// Takes the room there is, never more. A list that asks for the width it was laid out for before would stay that wide.
    func measuresWidth(_ tell: @escaping (CGFloat) -> Void) -> some View {
        frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tell($0) }
    }
    /// A context menu. On iPhone what's lifted gets some room around it, or its corners would be cut off while it rises.
    @ViewBuilder func itemMenu<Menu: View>(@ViewBuilder _ menu: () -> Menu) -> some View {
        #if os(iOS)
        LiftedMenu(view: self, menu: menu())
        #else
        contextMenu(menuItems: menu)
        #endif
    }
}

/// Whether a tab's large title has been scrolled away. Kept apart from the page: only the small title reads it,
/// so the page itself isn't drawn again each time it changes (on Home that cost a stutter as the tab bar shrank or grew).
@Observable final class TitlePassed { var value = false }

#if os(iOS)
/// What's lifted gets a solid ground: rows and tiles are see-through, and everything behind them would show.
private struct LiftedMenu<Content: View, Menu: View>: View {
    let view: Content
    let menu: Menu
    @Environment(\.colorScheme) private var scheme
    /// Noted without drawing anything again.
    private final class Size { var width: CGFloat? }
    @State private var size = Size()
    @State private var isLifted = false

    var body: some View {
        view.environment(\.isLifted, isLifted).padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { size.width = $0 }
            .contentShape(.contextMenuPreview, .rect(cornerRadius: 18, style: .continuous))
            .contextMenu { menu } preview: { Lifted(view: view, size: size, scheme: scheme).environment(\.isLifted, true).onAppear { isLifted = true }.onDisappear { isLifted = false } }
            .padding(-8)
    }

    private struct Lifted: View {
        let view: Content, size: Size, scheme: ColorScheme
        var body: some View {
            view.padding(8).frame(width: size.width).background(Color(uiColor: .secondarySystemBackground)).environment(\.colorScheme, scheme)
                // The system's own corners are far rounder than a cover's.
                .contentShape(.contextMenuPreview, .rect(cornerRadius: 18, style: .continuous))
        }
    }
}

/// The menu of a wide dark tile, laid over it. The system's way lifts the view itself, and on the way back it fades the lifted one out
/// before the one on the page is there again: the tile went half dark for a moment, which on something this large is a flicker. Here a
/// picture of it is lifted, and the tile stays where it is underneath all the while. Being on top, this also takes the press.
struct SteadyMenu: UIViewRepresentable {
    struct Entry { let title: String, symbol: String; var section = 0; let run: @MainActor () -> Void }
    var radius: CGFloat = 14
    @Binding var pressed: Bool
    let entries: @MainActor () -> [Entry]
    let press: () -> Void

    func makeCoordinator() -> Holder { Holder(self) }
    func makeUIView(context: Context) -> Pad {
        let pad = Pad()
        pad.holder = context.coordinator
        pad.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        pad.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Holder.tapped)))
        return pad
    }
    func updateUIView(_ pad: Pad, context: Context) { context.coordinator.now = self }

    final class Pad: UIView {
        weak var holder: Holder?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesBegan(touches, with: event); holder?.now.pressed = true }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesEnded(touches, with: event); holder?.now.pressed = false }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesCancelled(touches, with: event); holder?.now.pressed = false }
    }

    @MainActor final class Holder: NSObject, UIContextMenuInteractionDelegate {
        var now: SteadyMenu
        private var picture: UIImage?
        init(_ now: SteadyMenu) { self.now = now }

        @objc func tapped() { now.pressed = false; now.press() }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            let all = now.entries()
            guard !all.isEmpty else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                UIMenu(children: Dictionary(grouping: all, by: \.section).sorted { $0.key < $1.key }.map { _, some in
                    UIMenu(options: .displayInline, children: some.map { one in UIAction(title: one.title, image: UIImage(systemName: one.symbol)) { _ in one.run() } })
                })
            }
        }
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            guard let pad = interaction.view, let window = pad.window else { return nil }
            // As it is on the page, not as it looks while it's pressed.
            now.pressed = false
            let place = pad.convert(pad.bounds, to: window)
            picture = UIGraphicsImageRenderer(bounds: place).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
            return lifted(pad)
        }
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            interaction.view.flatMap { $0.window == nil ? nil : lifted($0) }
        }
        private func lifted(_ pad: UIView) -> UITargetedPreview? {
            guard let picture else { return nil }
            let look = UIPreviewParameters()
            look.backgroundColor = .clear
            look.visiblePath = UIBezierPath(roundedRect: pad.bounds, cornerRadius: now.radius)
            let view = UIImageView(image: picture)
            view.frame = pad.bounds
            return UITargetedPreview(view: view, parameters: look, target: UIPreviewTarget(container: pad, center: CGPoint(x: pad.bounds.midX, y: pad.bounds.midY)))
        }
    }
}

/// The large title of a tab. Part of the page, so it comes and goes with it; the system's own one can get lost on the way back from another page.
struct TabTitle: View {
    let text: String
    let passed: TitlePassed
    var body: some View {
        Text(text).font(.largeTitle.bold()).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 106 } action: { passed.value = $0 }
    }
}
extension View {
    /// The small one in the bar, once the large one has been scrolled away.
    func tabTitle(_ text: String, passed: TitlePassed) -> some View {
        navigationTitle(text).toolbarTitleDisplayMode(.inline)
            // On an iPad the bar or the sidebar says where you are. The small title got a line of its own there, over the page.
            .toolbar { if Platform.isPhone { ToolbarItem(placement: .principal) { SmallTitle(text: text, passed: passed) } } }
            .toolbar(removing: Platform.isPhone ? nil : .title)
    }
}
private struct SmallTitle: View {
    let text: String
    let passed: TitlePassed
    var body: some View {
        Text(text).font(.headline).opacity(passed.value ? 1 : 0).animation(.easeOut(duration: 0.18), value: passed.value).accessibilityHidden(!passed.value)
    }
}
#endif


/// Slim track that grows under the pointer, like Apple Music's.
extension Color {
    /// Knobs that can't be moved right now. Solid: a see-through one shows the track ending behind it.
    static func restingKnob(_ scheme: ColorScheme) -> Color { Color(white: scheme == .dark ? 0.46 : 0.93) }
}

struct SlimSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    var tint: Color = .primary
    var label = ""
    /// Called while dragging (only if `live`) and once at the end.
    var live = false
    /// With a glass knob, where there's room and it should be clear that it's a slider.
    var knob = false
    let onChange: (Double) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var dragging: Double?
    @State private var hovering = false
    /// Resting at an end. A little shaking there isn't arriving again.
    @State private var atEnd = false

    #if os(macOS)
    private static let knobSize = CGSize(width: 24, height: 16)
    #else
    private static let knobSize = CGSize(width: 36, height: 22)
    #endif

    private func fraction(_ v: Double) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? min(max((v - range.lowerBound) / span, 0), 1) : 0
    }

    var body: some View {
        GeometryReader { geo in
            let active = hovering || dragging != nil
            let height: CGFloat = knob ? 6 : active ? 7 : 4
            // The whole knob stays inside.
            let inset: CGFloat = knob ? Self.knobSize.width / 2 : 0, room = max(geo.size.width - 2 * inset, 1)
            let x = inset + room * fraction(dragging ?? value)
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.18))
                Rectangle().fill(tint.opacity(knob && !isEnabled ? 0.3 : active || knob ? 0.95 : 0.7)).frame(width: x)
            }
            .frame(height: height)
            .clipShape(Capsule())
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                if knob {
                    let held = dragging != nil
                    Capsule().fill(isEnabled ? .white.opacity(held ? 0.12 : 1) : .restingKnob(scheme))
                        .frame(width: Self.knobSize.width, height: Self.knobSize.height)
                        .glassEffect(held ? .clear : .identity, in: .capsule)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .scaleEffect(held ? 1.3 : 1)
                        .offset(x: x - inset)
                        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: held)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let v = range.lowerBound + min(max((g.location.x - inset) / room, 0), 1) * (range.upperBound - range.lowerBound)
                    // The ends can be felt.
                    let share = fraction(v)
                    if share == 0 || share == 1 {
                        if !atEnd { atEnd = true; if dragging != nil { Haptics.tick() } }
                    } else if share > 0.06, share < 0.94 { atEnd = false }
                    // Pressed somewhere along it: the bar slides there, as the sound does.
                    if dragging == nil { withAnimation(.smooth(duration: 0.14)) { dragging = v } } else { dragging = v }
                    if live { onChange(v) }
                }
                .onEnded { _ in if let dragging { onChange(dragging) }; dragging = nil; atEnd = false })
        }
        .frame(height: knob ? 22 : 16)
        .pageHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { onChange($0) }), in: range) { Text(label) }
        }
    }
}

/// Length, episodes, ratings: small and quiet, each with its own sign, instead of one long line.
struct Fact: Hashable {
    let symbol: String, text: String
    static func length(_ seconds: Double) -> Fact? { seconds > 0 ? Fact(symbol: "clock", text: seconds.spoken) : nil }
}

struct FactLine: View {
    let facts: [Fact]
    var size: CGFloat = 12.5
    var body: some View {
        HStack(spacing: size * 1.15) {
            ForEach(facts, id: \.symbol) { fact in
                HStack(spacing: size * 0.36) {
                    Image(systemName: fact.symbol).font(.system(size: size * 0.86, weight: .semibold)).foregroundStyle(.primary.opacity(0.7))
                    Text(fact.text).monospacedDigit().contentTransition(.numericText())
                }
                .fixedSize().accessibilityElement(children: .combine)
            }
        }
        .font(.system(size: size, weight: .medium)).foregroundStyle(.primary.opacity(0.85))
        .minimumScaleFactor(0.8)
    }
}

/// "FLAC" in a small frame.
struct FormatBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 2)
            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.secondary.opacity(0.45), lineWidth: 0.8) }
    }
}

/// Loads something for a page and shows progress or the error with a way to try again.
/// Only when it takes a while. Most pages are there before it would be.
private struct LateSpinner: View {
    @State private var visible = false
    var body: some View {
        ProgressView().opacity(visible ? 1 : 0).task { try? await Task.sleep(for: .milliseconds(800)); withAnimation(.easeOut(duration: 0.3)) { visible = true } }
    }
}

struct Loading<Value: Sendable, Content: View>: View {
    let id: AnyHashable
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?
    @State private var problem: String?
    @State private var attempt = 0

    /// Only what the app knew anyway is shown; the rest is on its way.
    @State private var isEarly: Bool

    /// `early`: what there is to show before anything is loaded. Pages that open with it don't have to fill up on the way.
    init(id: AnyHashable, early: Value? = nil, load: @escaping () async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.id = id; self.load = load; self.content = content
        let last = LastSeen.shared[Self.place(id)] as? Value
        _value = State(initialValue: last ?? early)
        _isEarly = State(initialValue: last == nil && early != nil)
    }
    @MainActor private static func place(_ id: AnyHashable) -> AnyHashable { LastSeen.place(id, Value.self) }

    var body: some View {
        Group {
            if let value { content(value) }
            else if let problem {
                ContentUnavailableView {
                    Label("Couldn’t Load This", systemImage: "wifi.exclamationmark")
                } description: { Text(problem) } actions: {
                    Button("Try Again") { self.problem = nil; attempt += 1 }
                }
            } else {
                LateSpinner().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: AnyHashable([id, AnyHashable(attempt)])) {
            let opened = ContinuousClock.now, who = People.shared.current
            /// Laying out a whole page takes longer than one picture on the screen. In the middle of its opening animation, that's a stutter:
            /// what isn't there right at the start waits until the page has arrived.
            func arrived(atOnce: Bool) async {
                let since = ContinuousClock.now - opened
                #if os(iOS)
                // Longer on iPhone: when a page fills up while it's still growing, the bar loses its buttons.
                let way = Duration.milliseconds(isEarly ? 450 : 700)
                #else
                let way = Duration.milliseconds(450)
                #endif
                if since < way, !(atOnce && since < .milliseconds(120)) { try? await Task.sleep(for: way - since) }
            }
            let wasEmpty = value == nil || isEarly
            var kept = !wasEmpty && attempt == 0 && LastSeen.shared[Self.place(id)] != nil
            // What we knew last time first, so pages open at once.
            if wasEmpty, let old = try? await AnswerCache.$only.withValue(true, operation: { try await load() }) { await arrived(atOnce: true); guard who == People.shared.current else { return }; show(old); kept = true }
            do {
                let news = AnswerCache.News()
                let new = try await AnswerCache.$news.withValue(news) { try await load() }
                if !kept || !news.nothing { if wasEmpty { await arrived(atOnce: false) }; if !Task.isCancelled, who == People.shared.current { show(new) } }
                problem = nil
            }
            catch is CancellationError {}
            catch let error as URLError where error.code == .cancelled {}
            catch { if value == nil || isEarly { value = nil; isEarly = false; problem = error.localizedDescription } }
        }
    }

    private func show(_ new: Value) {
        LastSeen.shared[Self.place(id)] = new
        // Laid out once, and only what's new fades in. Animated as a whole, all of the page was laid out again for every picture on the screen.
        value = new; isEarly = false
    }
}

/// What the last pages showed. Going back to one of them, it's simply there; what's new follows.
@MainActor final class LastSeen {
    static let shared = LastSeen()
    func clear() { all = [:]; order = [] }
    private var all: [AnyHashable: any Sendable] = [:], order: [AnyHashable] = []
    static func place<Value>(_ id: AnyHashable, _ value: Value.Type) -> AnyHashable {
        AnyHashable([AnyHashable(String(describing: value)), AnyHashable(LibraryStore.shared.anyClient?.serverID), AnyHashable(People.shared.current), id])
    }
    /// Known before its page was ever open. What a page itself showed stays: it's at least as new.
    func expect<Value: Sendable>(_ value: Value, for id: AnyHashable) {
        let place = Self.place(id, Value.self)
        if all[place] == nil { self[place] = value }
    }
    subscript(_ id: AnyHashable) -> (any Sendable)? {
        get { all[id] }
        set {
            order.removeAll { $0 == id }; order.append(id); all[id] = newValue
            if order.count > 60 { all[order.removeFirst()] = nil }
        }
    }
}

extension View {
    /// A tooltip for anything on the pages. None while the full player covers them: macOS showed them through the film.
    func tip(_ text: String) -> some View { modifier(Tip(text: text)) }
}

/// The keys as they are set right now. Yours, if you changed them; nothing for one that's switched off.
@MainActor enum Keys {
    static func label(_ action: String) -> String? {
        #if os(macOS)
        assert(PlayerAction(rawValue: action) != nil, "no such action: \(action)")
        return PlayerAction(rawValue: action).flatMap { Shortcuts.shared.shortcut($0)?.label }
        #else
        return nil
        #endif
    }
}
extension View {
    /// What a button in the player does, with the key for it.
    func help(_ text: String, key: String?) -> some View { modifier(KeyedTip(text: text, action: key)) }
}
private struct KeyedTip: ViewModifier {
    let text: String, action: String?
    func body(content: Content) -> some View {
        let tip = action.flatMap(Keys.label).map { "\(text) (\($0))" } ?? text
        content.help(tip).onChange(of: tip, initial: true) { if AppInfo.isDriven { print("TIP \(tip)") } }
    }
}

private struct Tip: ViewModifier {
    let text: String
    /// Partly under the small player, which a poster's name came up through.
    @State private var underMini = false
    /// Not under the player, nor under the small one. Known from where each is, not from the pointer: switched by the pointer, the tips
    /// changing under the small player took the pointer from it again, and its buttons never came.
    func body(content: Content) -> some View {
        let mini = MiniHover.shared.rect
        content.help(PlayerModel.shared.isFull || underMini ? "" : text)
            .onGeometryChange(for: Bool.self) { proxy in mini.map { proxy.frame(in: .global).intersects($0) } ?? false } action: { underMini = $0 }
    }
}

/// Where the mini player is, while it's there.
@MainActor @Observable final class MiniHover {
    static let shared = MiniHover()
    private(set) var rect: CGRect?
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// Once it has come to rest: told at every step of a drag, every tip on the page was looked at again each time.
    func place(_ new: CGRect?) {
        settling?.cancel()
        guard let new else { rect = nil; return }
        settling = Task {
            try? await Task.sleep(for: .seconds(0.2))
            if !Task.isCancelled, rect != new { rect = new }
        }
    }
}

/// A speaker for a volume from 0 to 1. The speaker itself never moves or changes: each sound wave draws itself out from its middle
/// and goes back into it, and muted, a slash is drawn across. Only plain shapes: a gap cut out with a blend mode was painted
/// as a fat white line instead inside some of the system's glass.
struct SpeakerSign: View {
    let level: Double
    var size: CGFloat = 15
    var weight = Font.Weight.medium

    var body: some View {
        let silent = level <= 0, low = level < 0.4
        let line = StrokeStyle(lineWidth: size * 0.09, lineCap: .round)
        ZStack(alignment: .leading) {
            Image(systemName: "speaker.fill").font(.system(size: size, weight: weight))
                .mask { Slash(drawn: silent ? 1 : 0, em: size, gap: 0.21).fill(style: FillStyle(eoFill: true)) }
            Wave(middle: 1.013, half: 0.177, depth: 0.053, drawn: silent ? 0 : 1, em: size).stroke(style: line).opacity(silent ? 0 : 1)
            Wave(middle: 1.236, half: 0.307, depth: 0.092, drawn: low ? 0 : 1, em: size).stroke(style: line).opacity(low ? 0 : 1)
            Slash(drawn: silent ? 1 : 0, em: size).stroke(style: line).opacity(silent ? 1 : 0)
        }
        // As big as the system's speaker with two waves, whatever shows.
        .frame(width: size * 1.39, height: size * 1.03, alignment: .leading)
        .animation(.smooth(duration: 0.24), value: silent)
        .animation(.smooth(duration: 0.24), value: low)
    }

    // All measures are parts of the font size (em), taken from the system's symbols.

    /// An arc like a ")": its middle so far from the left, reaching half that far up and down, its ends so far back.
    private struct Wave: Shape {
        let middle: CGFloat, half: CGFloat, depth: CGFloat
        var drawn: CGFloat
        let em: CGFloat
        var animatableData: CGFloat { get { drawn } set { drawn = newValue } }

        func path(in rect: CGRect) -> Path {
            let radius = (half * half + depth * depth) / (2 * depth), reach = asin(half / radius) * min(max(drawn, 0), 1)
            return Path { $0.addArc(center: CGPoint(x: rect.minX + (middle - radius) * em, y: rect.midY), radius: radius * em, startAngle: .radians(-reach), endAngle: .radians(reach), clockwise: false) }
        }
    }

    /// From the speaker's top left across it, as far as it's drawn. With a gap: everything but a strip that wide along it.
    private struct Slash: Shape {
        var drawn: CGFloat
        let em: CGFloat
        var gap: CGFloat?
        var animatableData: CGFloat { get { drawn } set { drawn = newValue } }

        func path(in rect: CGRect) -> Path {
            let from = CGPoint(x: rect.minX + 0.075 * em, y: rect.midY - 0.4 * em), way = 0.84 * em * min(max(drawn, 0), 1)
            let line = Path { $0.move(to: from); $0.addLine(to: CGPoint(x: from.x + way, y: from.y + way)) }
            guard let gap else { return line }
            var rest = Path(rect.insetBy(dx: -em, dy: -em))
            if drawn > 0.001 { rest.addPath(line.strokedPath(StrokeStyle(lineWidth: gap * em, lineCap: .round))) }
            return rest
        }
    }
}

extension Gradient {
    /// One colour at the given (place, strength) points, as a single soft curve through them. Straight from one to the next, every
    /// point where the slope changes is seen as an edge, most of all where a shade ends.
    static func eased(_ color: Color, _ points: [(at: Double, strength: Double)]) -> Gradient {
        guard points.count > 1, let first = points.first, let last = points.last else { return Gradient(colors: [color]) }
        let steps = zip(points, points.dropFirst()).map { ($1.strength - $0.strength) / max($1.at - $0.at, 0.0001) }
        // Level at both ends; in between as steep as its two sides allow without overshooting.
        let slopes = points.indices.map { i -> Double in
            guard i > 0, i < points.count - 1, steps[i - 1] * steps[i] > 0 else { return 0 }
            return 2 * steps[i - 1] * steps[i] / (steps[i - 1] + steps[i])
        }
        let stops = (0...24).map { n -> Stop in
            let x = first.at + (last.at - first.at) * Double(n) / 24
            let i = min(points.lastIndex { $0.at <= x } ?? 0, points.count - 2)
            let a = points[i], b = points[i + 1], width = max(b.at - a.at, 0.0001), t = min(max((x - a.at) / width, 0), 1)
            let t2 = t * t, t3 = t2 * t
            let y = (2 * t3 - 3 * t2 + 1) * a.strength + (t3 - 2 * t2 + t) * width * slopes[i] + (3 * t2 - 2 * t3) * b.strength + (t3 - t2) * width * slopes[i + 1]
            return Stop(color: color.opacity(min(max(y, 0), 1)), location: x)
        }
        return Gradient(stops: stops)
    }
}

// MARK: - Play and pause

/// Play and pause: one shrinks away into a blur while the other grows out of it. Both at once and at one pace, whatever the
/// button around them does (the system's own switch was held up by the press).
struct PlayPauseSign: View {
    let playing: Bool
    var size: CGFloat = 19
    var bold = false
    var body: some View {
        ZStack {
            sign("play.fill", shown: !playing)
            sign("pause.fill", shown: playing)
        }
        .font(.system(size: size, weight: bold ? .semibold : .regular))
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: playing)
        .accessibilityHidden(true)
    }
    private func sign(_ name: String, shown: Bool) -> some View {
        Image(systemName: name).scaleEffect(shown ? 1 : 0.45).blur(radius: shown ? 0 : size * 0.16).opacity(shown ? 1 : 0)
    }
}

/// Says when a server can't be reached, and whether that's this device or the server. Click for the details. Can be turned off in Settings.
struct OutageBadge: View {
    /// Around it, only while it shows.
    var margin = EdgeInsets()
    @AppStorage("showsOutage") private var shows = true
    @State private var explains = false
    private var store: LibraryStore { .shared }

    var body: some View {
        let outage = store.outage
        ZStack {
            if shows, outage != .none {
                Button { Haptics.tap(); explains.toggle() } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Self.color(outage)).frame(width: 7, height: 7)
                        Text(outage.title).font(.system(size: Platform.isPhone ? 14 : 12, weight: .semibold)).lineLimit(1).fixedSize()
                            .contentTransition(.opacity)
                    }
                    .padding(.horizontal, Platform.isPhone ? 14 : 10)
                    .frame(height: Platform.isPhone ? 44 : 26)
                    .contentShape(Capsule())
                }
                .buttonStyle(FeltButton())
                .foregroundStyle(.primary)
                .glassEffect(.regular.interactive(), in: .capsule)
                .popover(isPresented: $explains) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(outage.explanation).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        if store.offlineMode { Button("Turn Off Offline Mode") { Haptics.tap(); explains = false; store.offlineMode = false }.buttonStyle(QuietButton(small: true)) }
                        else if Downloads.shared.hasAny, store.showsDownloads { Text("You see what’s downloaded.").font(.system(size: 13)).foregroundStyle(.secondary) }
                    }
                        .frame(width: 250, alignment: .leading).padding(14)
                        .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel(outage.title)
                .accessibilityHint(outage.explanation)
                .padding(margin)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: shows && outage != .none)
        .animation(.smooth(duration: 0.25), value: outage)
    }

    /// Yours in orange, the server's in red.
    private static func color(_ outage: LibraryStore.Outage) -> Color {
        switch outage {
        case .none: .clear
        case .chosen: .secondary
        case .device, .internet: .orange
        case .server: .red
        }
    }
}
