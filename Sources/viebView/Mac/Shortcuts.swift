import AppKit
import SwiftUI

/// What a key can do in the player.
enum PlayerAction: String, CaseIterable, Identifiable, Codable {
    case playPause, back, ahead, backLong, aheadLong, frameBack, frameAhead, framesBack, framesAhead, volumeUp, volumeDown, mute
    case fullScreen, fillScreen, miniPlayer, returnBack, skipPart, subtitles
    case slower, faster, previousChapter, nextChapter, previousEpisode, nextEpisode
    case chapters, episodes, insights, settings, details
    var id: String { rawValue }

    var title: String {
        switch self {
        case .playPause: L("Play or Pause")
        case .back: L("Back")
        case .ahead: L("Ahead")
        // Shift goes twice as far as the arrow alone, whatever that's set to; Option only five seconds.
        case .backLong: L("Back Twice as Far")
        case .aheadLong: L("Ahead Twice as Far")
        case .frameBack: L("Back One Frame")
        case .frameAhead: L("Ahead One Frame")
        case .framesBack: L("Back 10 Frames")
        case .framesAhead: L("Ahead 10 Frames")
        case .volumeUp: L("Louder")
        case .volumeDown: L("Quieter")
        case .mute: L("Mute")
        case .fullScreen: L("Full Screen")
        case .fillScreen: L("Fill the Screen")
        case .miniPlayer: L("Mini Player")
        case .returnBack: L("Back to Where You Were")
        case .skipPart: L("Skip Intro or Credits")
        case .subtitles: L("Next Subtitles")
        case .slower: L("Slower")
        case .faster: L("Faster")
        case .previousChapter: L("Previous Chapter")
        case .nextChapter: L("Next Chapter")
        case .previousEpisode: L("Previous Episode")
        case .nextEpisode: L("Next Episode")
        case .chapters: L("Show Chapters")
        case .episodes: L("Show Episodes")
        case .insights: L("Insights")
        case .settings: L("Playback Settings")
        case .details: L("Playback Details")
        }
    }

    var standard: Shortcut {
        switch self {
        case .playPause: Shortcut(key: "space")
        case .back: Shortcut(key: "left")
        case .ahead: Shortcut(key: "right")
        case .backLong: Shortcut(key: "left", shift: true)
        case .aheadLong: Shortcut(key: "right", shift: true)
        case .frameBack: Shortcut(key: ",")
        case .frameAhead: Shortcut(key: ".")
        case .framesBack: Shortcut(key: ",", shift: true)
        case .framesAhead: Shortcut(key: ".", shift: true)
        case .volumeUp: Shortcut(key: "up")
        case .volumeDown: Shortcut(key: "down")
        case .mute: Shortcut(key: "m")
        case .fullScreen: Shortcut(key: "f")
        case .fillScreen: Shortcut(key: "z")
        case .miniPlayer: Shortcut(key: "v")
        case .returnBack: Shortcut(key: "r")
        case .skipPart: Shortcut(key: "s")
        case .subtitles: Shortcut(key: "c")
        // Seldom needed, and in the settings panel: no key unless you give them one.
        case .slower, .faster: Shortcut(key: "")
        case .previousChapter: Shortcut(key: "[")
        case .nextChapter: Shortcut(key: "]")
        case .previousEpisode: Shortcut(key: "left", command: true, shift: true)
        case .nextEpisode: Shortcut(key: "right", command: true, shift: true)
        case .chapters: Shortcut(key: "h")
        case .episodes: Shortcut(key: "e")
        case .insights: Shortcut(key: "i")
        case .settings: Shortcut(key: "o")
        case .details: Shortcut(key: "d")
        }
    }
}

/// A key with its modifiers, as the settings show it.
struct Shortcut: Codable, Hashable {
    var key: String
    var command = false, shift = false, option = false, control = false

    init(key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key; self.command = command; self.shift = shift; self.option = option; self.control = control
    }

    init?(_ event: NSEvent) {
        let special: [UInt16: String] = [49: "space", 123: "left", 124: "right", 126: "up", 125: "down", 36: "return", 48: "tab", 51: "delete", 116: "pageup", 121: "pagedown", 115: "home", 119: "end"]
        if let name = special[event.keyCode] { key = name }
        // The key by itself, and shift as shift: on every keyboard ⇧, is that, whether it types ";" or "<".
        else if let c = (event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers)?.lowercased(), !c.isEmpty, c != "\u{1b}" { key = c }
        else { return nil }
        let flags = event.modifierFlags
        command = flags.contains(.command); option = flags.contains(.option); control = flags.contains(.control)
        shift = flags.contains(.shift)
    }

    /// What was pressed, as keys used to be kept (and still are, if you chose them then): the character with shift, without saying so.
    static func typed(_ event: NSEvent) -> Shortcut? {
        guard var s = Shortcut(event), s.shift, s.key.count == 1, let c = event.charactersIgnoringModifiers?.lowercased(), !c.isEmpty else { return nil }
        s.key = c; s.shift = false
        return s
    }

    var label: String {
        let names = ["space": L("Space"), "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "tab": "⇥", "delete": "⌫", "pageup": "⇞", "pagedown": "⇟", "home": "↖", "end": "↘"]
        return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + (names[key] ?? key.uppercased())
    }
}

/// Your keys for the player, kept between launches. What you haven't changed is standard.
@MainActor @Observable
final class Shortcuts {
    static let shared = Shortcuts()
    private(set) var custom: [String: Shortcut] = (UserDefaults.standard.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode([String: Shortcut].self, from: $0) }) ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: "shortcuts") }
    }
    /// Actions switched off: they keep their key for when they're switched on again.
    private(set) var off: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "shortcutsOff") ?? []) {
        didSet { UserDefaults.standard.set(Array(off).sorted(), forKey: "shortcutsOff") }
    }
    /// Changed on another Mac.
    func reread() {
        let keys = UserDefaults.standard.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode([String: Shortcut].self, from: $0) } ?? [:]
        if keys != custom { custom = keys }
        let silent = Set(UserDefaults.standard.stringArray(forKey: "shortcutsOff") ?? [])
        if silent != off { off = silent }
    }
    /// Actions you've taken the key away from.
    private static let none = Shortcut(key: "")

    /// The key that works now: none while switched off.
    func shortcut(_ action: PlayerAction) -> Shortcut? { isOn(action) ? key(action) : nil }
    /// The key it has, on or off.
    func key(_ action: PlayerAction) -> Shortcut? {
        let s = custom[action.rawValue] ?? action.standard
        return s.key.isEmpty ? nil : s
    }
    func isOn(_ action: PlayerAction) -> Bool { !off.contains(action.rawValue) }
    func setOn(_ action: PlayerAction, _ on: Bool) { if on { off.remove(action.rawValue) } else { off.insert(action.rawValue) } }
    func isStandard(_ action: PlayerAction) -> Bool { custom[action.rawValue] == nil || custom[action.rawValue] == action.standard }

    func action(for event: NSEvent) -> PlayerAction? {
        guard let pressed = Shortcut(event) else { return nil }
        for keys in [pressed, Shortcut.typed(event)].compactMap({ $0 }) {
            let all = PlayerAction.allCases.filter { shortcut($0) == keys }
            // One you chose goes before one that happens to have the same key as standard.
            if let action = all.first(where: { custom[$0.rawValue] != nil }) ?? all.first { return action }
        }
        return nil
    }
    /// Which other action has this key now.
    func owner(of key: Shortcut, besides action: PlayerAction) -> PlayerAction? {
        PlayerAction.allCases.first { $0 != action && self.key($0) == key }
    }
    /// Another action with the same key loses it.
    func set(_ action: PlayerAction, _ new: Shortcut?) {
        if let new { for other in PlayerAction.allCases where other != action && key(other) == new { custom[other.rawValue] = Self.none } }
        if new == action.standard { custom[action.rawValue] = nil } else { custom[action.rawValue] = new ?? Self.none }
    }
    var isStandard: Bool { custom.isEmpty && off.isEmpty }
    func reset() { custom = [:]; off = [] }
}

struct KeySettings: View {
    private var keys: Shortcuts { .shared }
    @State private var recording: PlayerAction?
    /// The key pressed while recording, until return keeps it.
    @State private var pending: Shortcut?
    @State private var monitor: Any?
    /// A click on the key being recorded stops it there, and mustn't start it again.
    @State private var stopped: (action: PlayerAction, at: Date)?

    var body: some View {
        PartCard(note: "Click a key, press the new one, then ↩ to keep it.") {
            ForEach(PlayerAction.allCases) { action in
                ShortcutRow(action: action, recording: recording == action, pending: recording == action ? pending : nil) {
                    if let stopped, stopped.action == action, Date().timeIntervalSince(stopped.at) < 0.5 { self.stopped = nil; return }
                    if recording == action { stop() } else { record(action) }
                }
            }
        }
        PartCard(note: "Esc leaves full screen, ⌘W closes the player.") {
            AskRow("Back to Standard", "Reset…", Question(title: "Use the standard keys again?", message: "All your own keys are forgotten, and every action is switched on.", verb: "Back to Standard") { keys.reset() }).disabled(keys.isStandard)
        }
        .onDisappear { stop() }
    }

    private func record(_ action: PlayerAction) {
        stop()
        recording = action
        pending = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated {
                // A click anywhere else leaves it as it was.
                if event.type == .leftMouseDown { stopped = (action, Date()); stop(); return event }
                switch event.keyCode {
                case 53: stop()                                                  // esc: as it was
                case 36, 76:                                                     // return: keep what was pressed
                    if let pending { keys.set(action, pending); Haptics.tick() }
                    stop()
                default:
                    if let s = Shortcut(event), s.key != "return" { pending = s }
                }
                return nil
            }
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; recording = nil; pending = nil
    }
}

/// One action: its key (click to change), and on hover, take it away or go back to the standard one; the switch turns it off without forgetting it.
private struct ShortcutRow: View {
    let action: PlayerAction
    let recording: Bool
    let pending: Shortcut?
    let tap: () -> Void
    @State private var hovering = false
    private var keys: Shortcuts { .shared }

    var body: some View {
        let on = keys.isOn(action), key = keys.key(action)
        LabeledContent {
            HStack(spacing: 6) {
                if recording, let pending, let owner = keys.owner(of: pending, besides: action) {
                    Text("Takes it from \(owner.title)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                if hovering, !recording {
                    if !keys.isStandard(action) {
                        small("arrow.counterclockwise", help: action.standard.key.isEmpty ? L("Back to the standard: no key") : L("Back to the standard key, \(action.standard.label)")) { keys.set(action, action.standard) }
                    }
                    if key != nil {
                        small("xmark.circle.fill", help: L("No key for this")) { keys.set(action, nil) }
                    }
                }
                Button(action: tap) {
                    Text(label(key))
                        .font(.system(size: 12, weight: .medium)).monospacedDigit()
                        .foregroundStyle(recording ? AnyShapeStyle(.tint) : key == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .frame(minWidth: 96).frame(height: 24)
                        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 7, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(recording ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(PartStyle.outline))) }
                }
                .buttonStyle(.plain)
                .opacity(on ? 1 : 0.4)
                .tip(recording ? L("Press the new key, then ↩ to keep it, Esc to leave it") : L("Click to change"))
                Toggle(action.title, isOn: Binding(get: { on }, set: { keys.setOn(action, $0) })).labelsHidden().toggleStyle(AccentSwitch())
                    .tip(on ? L("Switch this key off") : L("Switch this key on"))
            }
        } label: {
            Text(action.title).foregroundStyle(on ? .primary : .secondary)
        }
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering = inside } }
        .partSpot("key/" + action.rawValue)
    }

    private func label(_ key: Shortcut?) -> String {
        if recording { return pending.map { $0.label + "  ↩" } ?? L("Press a key…") }
        return key?.label ?? L("None")
    }

    private func small(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 20, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.plain).tip(help).transition(.opacity)
    }
}
