import SwiftUI

/// The pages of the settings, in the order they're listed. How they look comes from Parts, the same as in viebTune and the others.
enum SettingsPart: String, CaseIterable, Identifiable {
    case general, accounts, library, requests, next, playback, picture, languages, quality, downloads, keys, appearance, home, pages, sidebar, about
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .general: "General"
        case .accounts: "Accounts"
        case .library: "Servers & Libraries"
        case .requests: "Requests"
        case .next: "Next Up & Skipping"
        case .playback: "Player"
        case .picture: "Picture & Sound"
        case .languages: "Languages & Subtitles"
        case .quality: "Quality"
        case .downloads: "Downloads"
        case .appearance: "Appearance"
        case .pages: "Films & Shows"
        case .sidebar: "Sidebar"
        case .keys: "Keyboard"
        case .home: "Home"
        case .about: "About"
        }
    }
    /// Beside the page on the Mac there's less room than in the list on iPhone.
    @MainActor private var short: LocalizedStringResource {
        guard !Platform.isTouch else { return title }
        return switch self { case .languages: "Languages"; case .next: "Next Up"; case .library: "Servers"; default: title }
    }
    private var symbol: String {
        switch self {
        case .general: "gearshape"
        case .accounts: "person.2"
        case .library: "server.rack"
        case .requests: "tray.and.arrow.down"
        case .next: "forward.end"
        case .playback: "play.circle"
        case .picture: "sparkles.tv"
        case .languages: "captions.bubble"
        case .quality: "dial.high"
        case .downloads: "arrow.down.circle"
        case .appearance: "paintpalette"
        case .pages: "rectangle.grid.3x2"
        case .sidebar: "sidebar.left"
        case .keys: "keyboard"
        case .home: "house"
        case .about: "info.circle"
        }
    }

    /// The app as a whole first, then what you watch with, then how it looks. About is added by `PartSettings`, always last.
    @MainActor static let groups: [[SettingsPart]] = [
        [.general],
        [.accounts, .library, .requests],
        [.next, .playback, .picture, .languages, .quality, .downloads] + (Platform.isTouch ? [] : [.keys]),
        [.appearance, .home, .pages] + (Platform.isTouch ? [] : [.sidebar]),
    ]
    @MainActor static let tabs = groups.map { $0.map { PartTab($0.id, $0.short, $0.symbol) } }
    @MainActor static let nav = PartNav(start: "general", key: "settingsPart") { SettingsEntries.all }

    /// Opens the settings at this page.
    @MainActor func open() {
        #if os(macOS)
        Self.window.show(id)
        #else
        Self.nav.open(id)
        Navigator.shared.showsSettings = true
        #endif
    }

    #if os(macOS)
    @MainActor static let window: PartWindow = {
        let window = PartWindow(title: L("viebView Settings"), nav: nav) { SettingsView() }
        // A test run stays in the background: nobody at this Mac should lose the keyboard to it.
        if AppInfo.isDriven { window.present = { $0.orderFront(nil) } }
        return window
    }()
    static func isSettings(_ window: NSWindow?) -> Bool { window?.identifier?.rawValue == "settings" }
    #endif
}

/// The settings as a whole: a sidebar and its pages on the Mac, a list that leads to them on iPhone and iPad.
struct SettingsView: View {
    /// Closes the sheet first on iPhone.
    var leave: (@escaping @MainActor () -> Void) -> Void = { $0() }
    @AppStorage("look") private var look = Look.system
    @AppStorage("accent") private var accent = Accent.neutral

    var body: some View {
        PartSettings(nav: SettingsPart.nav, groups: SettingsPart.tabs) { SettingsPage(id: $0, leave: leave) }
            // Its own window, so it has to be told. Otherwise everything turns blue once it's in front.
            .tint(accent.color)
            // White or grey switches would look the same on and off.
            .partSwitches(accent == .neutral ? .green : nil)
            .preferredColorScheme(look.scheme)
    }
}

struct SettingsPage: View {
    let id: String
    var leave: (@escaping @MainActor () -> Void) -> Void = { $0() }

    var body: some View {
        if let part = SettingsPart(rawValue: id), part != .about {
            PartPage(part.title) {
                switch part {
                case .general: GeneralSettings(leave: leave)
                case .accounts: AccountSettings(leave: leave)
                case .library: SourcesSettings(leave: leave)
                case .requests: RequestSettings()
                case .next: NextSettings()
                case .playback: PlaybackSettings()
                case .picture: PictureSettings()
                case .languages: LanguageSettings()
                case .quality: QualitySettings()
                case .downloads: DownloadSettings()
                case .appearance: AppearanceSettings()
                case .pages: PagesSettings()
                case .home: HomeSettings()
                case .sidebar, .keys, .about:
                    #if os(macOS)
                    if part == .keys { KeySettings() } else { SidebarSettings() }
                    #endif
                }
            }
            .modifier(ShelfSheets(active: part == .home))
            .modifier(SettingsMotion())
        } else {
            #if os(macOS)
            PartAbout(AboutPage.app, page: id, updates: AboutPage.updates)
            #else
            PartAbout(AboutPage.app, page: id)
            #endif
        }
    }
}

/// Whatever a choice adds, removes or shortens, the rest glides to its new place: with any setting at all, so no new one is forgotten.
private struct SettingsMotion: ViewModifier {
    @State private var changes = 0
    func body(content: Content) -> some View {
        content
            // A text that says something else now turns into it.
            .contentTransition(.opacity)
            .animation(.smooth(duration: 0.32), value: changes)
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in if Thread.isMainThread { changes &+= 1 } }
    }
}

// MARK: - Rows

/// A row that does something: with a button at its end on the Mac, the row itself on iPhone and iPad.
struct ActionRow: View {
    let title: LocalizedStringResource, verb: LocalizedStringResource
    var destroys = false
    let run: () -> Void
    init(_ title: LocalizedStringResource, _ verb: LocalizedStringResource, destroys: Bool = false, run: @escaping () -> Void) { self.title = title; self.verb = verb; self.destroys = destroys; self.run = run }
    var body: some View {
        #if os(macOS)
        LabeledContent { Button(role: destroys ? .destructive : nil, action: run) { Text(verb) } } label: { Text(title) }
        #else
        Button(role: destroys ? .destructive : nil, action: run) { Text(title).foregroundStyle(destroys ? Color.red : .primary) }.buttonStyle(PartRowButtonStyle())
        #endif
    }
}

/// The same, and it asks first.
struct AskRow: View {
    let title: LocalizedStringResource, verb: LocalizedStringResource, question: Question
    @State private var asked: Question?
    init(_ title: LocalizedStringResource, _ verb: LocalizedStringResource, _ question: Question) { self.title = title; self.verb = verb; self.question = question }
    var body: some View { ActionRow(title, verb, destroys: true) { asked = question }.asks($asked) }
}

/// The same with a choice.
struct MenuRow<Choices: View>: View {
    let title: LocalizedStringResource, verb: LocalizedStringResource, choices: Choices
    init(_ title: LocalizedStringResource, _ verb: LocalizedStringResource, @ViewBuilder choices: () -> Choices) { self.title = title; self.verb = verb; self.choices = choices() }
    var body: some View {
        #if os(macOS)
        LabeledContent { Menu { choices } label: { Text(verb) }.fixedSize() } label: { Text(title) }
        #else
        Menu { choices } label: {
            HStack { Text(title).multilineTextAlignment(.leading); Spacer(minLength: 0); Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                .frame(minHeight: PartStyle.rowHeight - 14).contentShape(.rect)
        }
        .tint(.primary)
        #endif
    }
}

extension View {
    /// Something to type into, at the end of a row.
    func cardField() -> some View {
        #if os(macOS)
        textFieldStyle(.roundedBorder).multilineTextAlignment(.leading).frame(minWidth: 120, idealWidth: 230, maxWidth: 230).foregroundStyle(.primary)
        #else
        textFieldStyle(.plain).frame(minWidth: 120, idealWidth: 210, maxWidth: 210).foregroundStyle(.primary)
        #endif
    }
}

/// Cards in a dialog, as on the pages of the settings.
struct DialogCards<Cards: View>: View {
    @ViewBuilder let cards: Cards
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PartStyle.gap) { cards }
                .padding(.horizontal, PartStyle.margin).padding(.top, 10).padding(.bottom, 24)
                .frame(maxWidth: PartStyle.column).frame(maxWidth: .infinity)
        }
        .partLands()
        // Also opened from Home, where no settings are around it.
        .environmentObject(SettingsPart.nav)
    }
}

// MARK: - Pages

/// Which libraries on which servers are in the app.
struct SourcesSettings: View {
    private var store: LibraryStore { .shared }
    private var nav: Navigator { .shared }
    /// Closes the sheet first on iPhone.
    var leave: (@escaping @MainActor () -> Void) -> Void = { $0() }

    var body: some View {
        ForEach(store.servers) { server in
            PartCard(server.name + "  ·  " + (server.kind == .plex ? "Plex" : "Jellyfin")) {
                LabeledContent("Status") {
                    if store.checking.contains(server.id) { PartStatus("Connecting…", .busy) }
                    else if store.offlineMode { PartStatus("Offline Mode", .off) }
                    else if store.unreachable.contains(server.id) || store.libraries[server.id] == nil { PartStatus("Can’t Be Reached", .problem) }
                    else { PartStatus("Connected", .good) }
                }
                if let libraries = store.libraries[server.id] {
                    ForEach(libraries) { library in
                        Switch(ready: library.title, isOn: Binding(get: { store.isOn(library, on: server) }, set: { store.set(library, on: server, to: $0) }), spot: "library/" + server.id + "/" + library.id)
                    }
                    if libraries.isEmpty { Text("No films or shows here.").foregroundStyle(.secondary) }
                }
                if server.kind == .jellyfin { AskRow("Sign Out", "Sign Out…", leaving(server)) }
            }
        }
        PartCard {
            if !store.hasPlex { ActionRow("Sign In with Plex", "Sign In…") { leave { store.beginSignIn() } }.partSpot("Sign In with Plex") }
            ActionRow("Add Jellyfin Server", "Add…") { leave { store.joining = .together; nav.addsJellyfin = true; nav.showMain() } }.partSpot("Add Jellyfin Server")
            if let plex = store.servers.first(where: { $0.kind == .plex }), store.hasPlex { AskRow("Sign Out of Plex", "Sign Out…", leaving(plex)).partSpot("Sign Out of Plex") }
            ActionRow("Reload Library", "Reload") { Haptics.tap(); store.reload() }.partSpot("Reload Library")
        }
        .task { await store.lookAround() }
        .task { await store.loadUsers() }
    }

    private func leaving(_ server: MediaServer) -> Question {
        Question(title: server.kind == .jellyfin ? "Sign out of “\(server.name)”?" : "Sign out of Plex?", message: "Your films and shows stay on the server.", verb: "Sign Out") {
            leave { server.kind == .jellyfin ? store.remove(server) : store.signOutOfPlex() }
        }
    }
}

/// The app as a whole, whatever is on.
struct GeneralSettings: View {
    /// Closes the sheet first on iPhone.
    var leave: (@escaping @MainActor () -> Void) -> Void = { $0() }
    @AppStorage("haptics") private var haptics = true
    @AppStorage("showsOutage") private var showsOutage = true

    var body: some View {
        PartCard {
            Switch("Haptic Feedback", isOn: $haptics)
            Switch("Warn When a Server Is Unreachable", isOn: $showsOutage)
        }
        PartPermissions("Permissions", Screens.permissions)
        PartCard {
            ActionRow("Show Welcome Again", "Show…") { leave { Screens.welcomeAgain() } }.partSpot("Show Welcome Again")
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage("look") private var look = Look.system
    @AppStorage("accent") private var accent = Accent.neutral

    var body: some View {
        PartCard {
            PartPicker("Theme", selection: $look) { ForEach(Look.allCases) { Text($0.title).tag($0) } }.partSpot("Theme")
            LabeledContent("Accent Color") {
                HStack(spacing: 7) {
                    ForEach(Accent.allCases) { option in
                        Button { accent = option } label: {
                            Circle().fill(option.color).frame(width: 19, height: 19)
                                .overlay { if accent == option { Circle().fill(.background).frame(width: 7, height: 7) } }
                        }
                        .buttonStyle(FeltButton())
                        .accessibilityLabel(option.title)
                        .accessibilityAddTraits(accent == option ? .isSelected : [])
                    }
                }
            }
            .partSpot("Accent Color")
        }
        PartCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("Poster Size")
                CoverSizeSlider()
            }
            .padding(.vertical, 6)
            .partSpot("Poster Size")
        }
    }
}

struct PagesSettings: View {
    @AppStorage("internetTrailers") private var internetTrailers = true
    var body: some View {
        PartCard("Show on Posters") {
            Switch("Critic and Audience Ratings", isOn: Extras.binding(\.ratings))
            Switch("Year", isOn: Extras.binding(\.year))
            Switch("Watched Marks and Episode Counts", isOn: Extras.binding(\.watchedMarks))
            Switch("4K, HDR and Atmos Badges", isOn: Extras.binding(\.formats))
        }
        PartCard(note: "Stars you give to films, shows, seasons and episodes, to sort and filter by, with a page of everything you rated. They stay on your server.") {
            Switch("Your Ratings", isOn: Extras.binding(\.mine))
        }
        PartCard {
            Switch("Blur Unwatched Episodes", isOn: Extras.binding(\.hideSpoilers))
        }
        PartCard(note: LibraryStore.shared.hasPlex ? nil : "Needs a Plex account.") {
            Switch("Online Trailers", isOn: $internetTrailers)
        }
        ThemeMusicSettings()
    }
}

/// What comes after what: parts that are skipped, the next episode, and what stays in Continue Watching.
struct NextSettings: View {
    @AppStorage("autoplayNext") private var autoplay = true
    @AppStorage("findsSkips") private var findsSkips = true
    @AppStorage("introSkip") private var introSkip = PlaybackPrefs.introSkip
    @AppStorage("recapSkip") private var recapSkip = PlaybackPrefs.recapSkip
    @AppStorage("creditsSkip") private var creditsSkip = PlaybackPrefs.creditsSkip
    @AppStorage("upNextSeconds") private var upNextSeconds = PlaybackPrefs.upNextSeconds
    @AppStorage("upNextAtCredits") private var upNextAtCredits = true
    @AppStorage("askStillWatching") private var askStillWatching = false
    @AppStorage("stillWatchingAfter") private var stillWatchingAfter = 3

    var body: some View {
        PartCard("Next Episode") {
            Switch("Autoplay Next Episode", isOn: $autoplay)
            if autoplay {
                PartSlider("Countdown", value: $upNextSeconds, in: 0...15, step: 1) { $0 == 0 ? String(localized: "none.countdown", defaultValue: "None") : L("\(Int($0)) s") }.partSpot("Countdown")
            }
            Switch("Show Next Episode During Credits", isOn: $upNextAtCredits)
            if autoplay {
                Switch("Ask If You’re Still Watching", isOn: $askStillWatching)
                if askStillWatching {
                    PartPicker("Ask After", selection: $stillWatchingAfter) { ForEach([2, 3, 4, 5, 6], id: \.self) { Text("\($0) Episodes").tag($0) } }.partSpot("Ask After")
                }
            }
        }
        PartCard("Skipping", note: "What neither the server nor the file marks is found by its sound: intros and credits by comparing two episodes, not on mobile data, and recaps by comparing with episodes you’ve watched on this device.") {
            PartPicker("Intros", selection: $introSkip) { ForEach(SkipMode.allCases) { Text($0.title).tag($0) } }.partSpot("Intros")
            PartPicker("Recaps", selection: $recapSkip) { ForEach(SkipMode.allCases) { Text($0.title).tag($0) } }.partSpot("Recaps")
            PartPicker("Credits", selection: $creditsSkip) { ForEach(SkipMode.allCases) { Text($0.title).tag($0) } }.partSpot("Credits")
            if introSkip != .off || creditsSkip != .off || recapSkip != .off { Switch("Detect What Isn’t Marked", isOn: $findsSkips) }
        }
        ContinueWatchingSettings()
    }
}

/// How the player is handled.
struct PlaybackSettings: View {
    @AppStorage("swipeZones") private var swipeZones = true
    @AppStorage("pausesWhenAway") private var pausesWhenAway = true
    @AppStorage("playsUpright") private var playsUpright = false
    @AppStorage("hidesWhenPaused") private var hidesWhenPaused = true
    @AppStorage("skipBack") private var skipBack = 15.0
    @AppStorage("skipAhead") private var skipAhead = 30.0
    static func spoken(_ seconds: Double) -> String {
        seconds >= 60 && seconds.truncatingRemainder(dividingBy: 60) == 0 ? L(Int(seconds / 60), "1 minute", "\(Int(seconds / 60)) minutes") : L("\(Int(seconds)) seconds")
    }
    @AppStorage("returnSeconds") private var returnSeconds = 8.0
    @AppStorage("backAfterBreak") private var backAfterBreak = 5.0

    var body: some View {
        PartCard(note: backAfterBreak > 0 ? "Rewinds after a break of more than three minutes." : nil) {
            PartPicker("Skip Back", selection: $skipBack) { ForEach(PlaybackPrefs.backChoices, id: \.self) { Text(Self.spoken($0)).tag($0) } }.partSpot("Skip Back")
            PartPicker("Skip Ahead", selection: $skipAhead) { ForEach(PlaybackPrefs.aheadChoices, id: \.self) { Text(Self.spoken($0)).tag($0) } }.partSpot("Skip Ahead")
            PartPicker("Undo Button After Skipping", selection: $returnSeconds) {
                Text("Off").tag(0.0)
                ForEach([5.0, 8, 12, 20], id: \.self) { Text("For \(Int($0)) seconds").tag($0) }
            }
            .partSpot("Undo Button After Skipping")
            PartPicker("Rewind When Resuming", selection: $backAfterBreak) {
                Text("Off").tag(0.0)
                ForEach([3.0, 5, 10, 15], id: \.self) { Text(Self.spoken($0)).tag($0) }
            }
            .partSpot("Rewind When Resuming")
        }
        PartCard {
            Switch("Hide Controls While Paused", isOn: $hidesWhenPaused)
        }
        #if os(iOS)
        PartCard(note: "The mini player keeps playing in Picture in Picture.") {
            Switch("Pause When Leaving the App", isOn: $pausesWhenAway)
        }
        if Platform.isHandset {
            PartCard(note: playsUpright ? "With rotation lock on, swipe up on the picture to turn it." : nil) {
                Switch("Allow Portrait", isOn: $playsUpright)
            }
        }
        PartCard(note: "Brightness on the left edge, volume on the right.") {
            Switch("Swipe for Brightness and Volume", isOn: $swipeZones)
        }
        #endif
    }
}

/// What it looks and sounds like.
struct PictureSettings: View {
    @AppStorage("ambient") private var ambient = true
    @AppStorage("levelsLoudness") private var levelsLoudness = true
    @AppStorage("videoUnderNotch") private var underNotch = false
    @AppStorage("hdrVideo") private var hdr = true
    @AppStorage("surround") private var surround = true

    var body: some View {
        PartCard("Picture") {
            Switch("Glow in the Black Bars", isOn: $ambient)
            #if os(macOS)
            Switch("Use the Notch Area in Full Screen", isOn: $underNotch)
            #endif
            Switch(.ready("HDR"), isOn: $hdr, spot: "HDR")
                .onChange(of: hdr) { PlayerModel.shared.engine.applyDynamicRange() }
        }
        PartCard("Sound", note: "Normalize Volume keeps films and episodes about equally loud.") {
            Switch("Surround Sound", isOn: $surround)
            Switch("Normalize Volume", isOn: $levelsLoudness)
        }
    }
}

/// The languages you understand, in order, and when subtitles should appear.
struct LanguageSettings: View {
    @AppStorage("subtitleSize") private var size = 1.0
    @AppStorage(StyledLayer.key) private var styles = true
    @State private var prefs = LanguagePrefs.current

    var body: some View {
        PartCard("Languages You Understand", note: prefs.spoken.count > 1 ? "In order of preference." : nil) {
            ForEach(Array(prefs.spoken.enumerated()), id: \.element) { i, code in
                HStack(spacing: 10) {
                    Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).monospacedDigit().frame(width: 18, height: 18).background(Circle().fill(.primary.opacity(0.08)))
                    Text(Languages.name(code) ?? code)
                    if i == 0 { Text("Main").font(.system(size: 11)).foregroundStyle(.secondary) }
                    Spacer()
                    // With one language there's nothing to order or remove.
                    if prefs.spoken.count > 1 {
                        Button { move(i, by: -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(i == 0).tip(L("Higher"))
                        Button { move(i, by: 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(i == prefs.spoken.count - 1).tip(L("Lower"))
                        Button { change { $0.spoken.remove(at: i) } } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.borderless).tip(L("Remove"))
                    }
                }
            }
            MenuRow("Add Language", "Add") {
                ForEach(Languages.choices.filter { !prefs.spoken.contains($0) }, id: \.self) { code in
                    Button(Languages.name(code) ?? code) { change { $0.spoken.append(code) } }
                }
            }
            .partSpot("Add Language")
        }
        PartCard {
            PartPicker("Audio", selection: Binding(get: { prefs.audio }, set: { a in change { $0.audio = a } })) { ForEach(LanguagePrefs.Audio.allCases) { Text($0.title).tag($0) } }.partSpot("Audio")
        }
        PartCard(note: "Some files, mostly of anime, give their subtitles fonts, colours and places of their own.") {
            PartPicker("Subtitles", selection: Binding(get: { prefs.subtitles }, set: { s in change { $0.subtitles = s } })) { ForEach(LanguagePrefs.Subtitles.allCases) { Text($0.title).tag($0) } }.partSpot("Subtitles")
            PartPicker("Subtitle Size", selection: $size) {
                Text("Small").tag(0.8); Text("Medium").tag(1.0); Text("Large").tag(1.25); Text("Very Large").tag(1.5)
            }
            .partSpot("Subtitle Size")
            Switch("Use the File’s Own Style", isOn: $styles)
            Switch("Prefer Hard-of-Hearing Subtitles", isOn: Binding(get: { prefs.preferSDH }, set: { on in change { $0.preferSDH = on } }))
        }
    }

    private func move(_ i: Int, by step: Int) { Haptics.pick(); change { $0.spoken.swapAt(i, i + step) } }
    private func change(_ edit: (inout LanguagePrefs) -> Void) {
        withAnimation(.smooth(duration: 0.3)) { edit(&prefs) }
        LanguagePrefs.current = prefs
    }
}

struct QualitySettings: View {
    @AppStorage("quality") private var quality = "auto"
    @AppStorage("qualityMobile") private var mobile = "auto"

    var body: some View {
        PartCard("Streaming", note: "Automatic plays the original and only goes lower when your connection can’t keep up.") {
            picker("Wi-Fi and Ethernet", $quality)
            picker("Mobile Data", $mobile)
        }
    }

    private func picker(_ title: LocalizedStringResource, _ value: Binding<String>) -> some View {
        PartPicker(title, selection: value) {
            Text("Automatic").tag("auto")
            Text("Original").tag("original")
            ForEach(QualityMode.limits, id: \.self) { Text(verbatim: "\(QualityMode.feel($0)) · \(Rung.rate($0)), \(QualityMode.amount($0))").tag("\($0)") }
        }
        .partSpot(title.name)
    }
}
