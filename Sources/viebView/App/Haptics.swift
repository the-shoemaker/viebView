import SwiftUI

/// Small taps you can feel: on the Mac's trackpad while a finger is on it, and on iPhone. The same thing always feels the same:
///
/// - `tap`: a button does something or a page opens. The app's own buttons do it by themselves (`FeltButton`, `QuietButton`, `PrimaryButton`),
///   and so does every page that opens (`opened`); only what's pressed without being a button has to say so.
/// - `pick`: one of several is chosen, or something turned on, off or over: a tab, a season, a star, the order of a list.
/// - `tick`: passing a position with the finger: along a slider, past a card, over a slot in a list.
/// - `lift` and `drop`: something is picked up, and put down.
/// - `done`: what took a moment has worked.
///
/// The rows of a menu, the system's switches and its bars are the system's: they feel as they do everywhere, and nothing is added to them.
/// And a press is felt once, whatever it sets off.
@MainActor
enum Haptics {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }

    /// Passing a position: a slot in the queue, a star, the end of a slider.
    static func tick() {
        guard !wasPressed else { return }
        // Passing many at once feels like a buzz, not like steps.
        // One that comes too early is felt a little later instead of never.
        let wait = lastTick + 0.045 - ProcessInfo.processInfo.systemUptime
        guard wait > 0 else { return tickNow() }
        guard !isTickWaiting else { return }
        isTickWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { isTickWaiting = false; tickNow() }
    }
    private static func tickNow() {
        lastTick = ProcessInfo.processInfo.systemUptime
        #if os(macOS)
        // The stronger one: the trackpad's "alignment" is hardly felt while the finger moves.
        play(.levelChange)
        #else
        play(.alignment)
        #endif
    }
    private static var isTickWaiting = false
    private static var lastTick: TimeInterval = 0
    /// Picking something up, or pulling far enough for an action.
    static func lift() { if !wasPressed { play(.levelChange) } }
    /// Putting it down.
    static func drop() { if !wasPressed { play(.generic) } }
    /// What was asked for a moment ago has worked.
    static func done() { if !wasPressed { play(.generic) } }
    /// A page has come up. Felt with the press that opened it, also if that was one of the system's own rows, but not a second time when it took a moment.
    static func opened() { if ProcessInfo.processInfo.systemUptime - pressed > 1.5 { tap() } }

    /// A press is felt once: what it sets off right away doesn't knock again.
    private static var wasPressed: Bool { ProcessInfo.processInfo.systemUptime - pressed < 0.12 }
    private static var pressed: TimeInterval = 0

    #if os(macOS)
    private static func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
    /// Buttons click by themselves on a Mac.
    static func tap() { pressed = ProcessInfo.processInfo.systemUptime }
    /// Choosing something from a list, by pressing it.
    static func pick() { tap() }
    #else
    private enum Pattern { case alignment, levelChange, generic }
    private static let selection = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)

    private static func play(_ pattern: Pattern) {
        guard enabled else { return }
        switch pattern {
        case .alignment: selection.selectionChanged(); selection.prepare()
        case .levelChange: medium.impactOccurred(); selection.prepare()
        case .generic: soft.impactOccurred()
        }
    }
    static func tap() {
        guard !wasPressed else { return }
        pressed = ProcessInfo.processInfo.systemUptime
        if enabled { light.impactOccurred(intensity: 0.7) }
    }
    /// Choosing something from a list, by pressing it.
    static func pick() {
        guard !wasPressed else { return }
        pressed = ProcessInfo.processInfo.systemUptime
        play(.alignment)
    }
    #endif
}

/// A button without a look of its own that's felt when it's pressed.
struct FeltButton: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Felt(configuration: configuration).buttonStyle(.plain) }
}

#if os(iOS)
/// What the button does comes first: if that already feels like something, like picking, it stays at that.
private struct Felt: View {
    let configuration: PrimitiveButtonStyleConfiguration
    var body: some View { Button(role: configuration.role) { configuration.trigger(); Haptics.tap() } label: { configuration.label } }
}
private struct FeltLook<Look: ButtonStyle>: PrimitiveButtonStyle {
    let look: Look
    func makeBody(configuration: Configuration) -> some View { Felt(configuration: configuration).buttonStyle(look) }
}
extension View {
    /// In place of the system's `buttonStyle` for these two: every button that looks like this is felt. A menu that looks like one isn't,
    /// see `menuLook`.
    func buttonStyle(_ look: QuietButton) -> some View { buttonStyle(FeltLook(look: look)) }
    func buttonStyle(_ look: PrimaryButton) -> some View { buttonStyle(FeltLook(look: look)) }
    /// The look alone.
    func menuLook<Look: ButtonStyle>(_ look: Look) -> some View { buttonStyle(look) }
}
#else
// Buttons on a Mac click by themselves; the trackpad doesn't knock a second time.
private struct Felt: View {
    let configuration: PrimitiveButtonStyleConfiguration
    var body: some View { Button(role: configuration.role) { Haptics.tap(); configuration.trigger() } label: { configuration.label } }
}
extension View { func menuLook<Look: ButtonStyle>(_ look: Look) -> some View { buttonStyle(look) } }
#endif
