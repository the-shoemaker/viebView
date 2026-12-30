import SwiftUI

/// Everyone to choose from: who has watched here, then the others in the Plex Home.
@MainActor struct WatcherChoice: Identifiable, Equatable {
    var watcher: Watcher?
    var user: PlexUser?
    var id: String { user?.id ?? "w" + (watcher?.id ?? "") }
    var name: String { watcher.map { $0.name.isEmpty ? L("You") : $0.name } ?? user?.name ?? "" }
    var picture: URL? { watcher?.picture ?? user?.picture }
    var needsPin: Bool { watcher?.needsPin ?? user?.needsPin ?? false }
    var isMe: Bool { watcher.map(People.shared.isMe) ?? false }

    static var all: [WatcherChoice] { People.shared.all.map { WatcherChoice(watcher: $0) } + People.shared.fromHome.map { WatcherChoice(user: $0) } }

    func choose(pin: String? = nil) {
        if let watcher { LibraryStore.shared.use(watcher, pin: pin) } else if let user { LibraryStore.shared.switchUser(to: user, pin: pin) }
    }
}

/// People who watch with the same account: one Plex Home, or one Jellyfin server.
@MainActor struct WatcherGroup: Identifiable, Equatable {
    var people: [WatcherChoice], title: String
    var id: String { people.first?.id ?? "" }

    static func all() -> [WatcherGroup] {
        let store = LibraryStore.shared
        var groups: [(people: [WatcherChoice], ids: Set<String>, home: [PlexUser], server: MediaServer?)] = []
        for one in WatcherChoice.all {
            if let person = one.watcher, person.homeUser == nil, person.kind == .jellyfin, let server = store.jellyfinServer(of: person) {
                if let i = groups.firstIndex(where: { $0.server?.id == server.id }) { groups[i].people.append(one) } else { groups.append(([one], [], [], server)) }
                continue
            }
            let home = one.watcher.map { $0.kind == .jellyfin ? [] : store.home(of: $0) } ?? store.plexUsers
            let ids = Set(home.map(\.id) + [one.user?.id ?? one.watcher?.homeUser].compactMap { $0 })
            if let i = groups.firstIndex(where: { !$0.ids.isDisjoint(with: ids) }) {
                groups[i].people.append(one); groups[i].ids.formUnion(ids)
                if groups[i].home.count < home.count { groups[i].home = home }
            } else { groups.append(([one], ids, home, nil)) }
        }
        return groups.map { group in
            let owner = group.home.first { $0.isOwner == true }?.name
            let title = group.server.map { "Jellyfin · " + $0.name } ?? (group.home.count > 1 ? owner.map { L("\($0)’s Plex Home") } ?? L("Plex Home") : group.people.first?.watcher?.kind == .jellyfin ? "Jellyfin" : L("Own Plex Account"))
            return WatcherGroup(people: group.people, title: title)
        }
    }
}

/// The picture from the account, or the first letter as long as there's none.
struct WatcherPicture: View {
    let name: String, picture: URL?
    var size: CGFloat = 26
    @State private var loaded: PlatformImage?
    var body: some View {
        ZStack {
            Circle().fill(Self.color(name).gradient)
            Text(name.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .bold, design: .rounded)).foregroundStyle(.white)
            if let image = loaded ?? picture.flatMap({ ImageLoader.shared.cachedPicture($0) }) { Image(platform: image).resizable().scaledToFill().transition(.opacity) }
        }
        .frame(width: size, height: size).clipShape(.circle)
        .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .task(id: picture) {
            loaded = nil
            guard let url = picture, ImageLoader.shared.cachedPicture(url) == nil, let image = await ImageLoader.shared.picture(url) else { return }
            withAnimation(.easeOut(duration: 0.2)) { loaded = image }
        }
        .accessibilityHidden(true)
    }
    /// Always the same for a name, so everyone keeps theirs.
    private static func color(_ name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return Color(hue: Double(sum % 360) / 360, saturation: 0.45, brightness: 0.62)
    }
}

/// Who's watching: one tap changes it. For a PIN the row opens up.
struct WatcherList: View {
    /// With lines between them, as the rows of a card have.
    var lined = false
    /// In the settings: somebody's menu lets go of them. Whether they stay in the list all the same comes with it.
    var remove: ((Watcher, Bool) -> Void)?
    let done: () -> Void
    @State private var groups = WatcherGroup.all()
    @State private var asking: String?
    @State private var pin = ""
    @State private var over: String?
    @FocusState private var typing: Bool
    private var store: LibraryStore { .shared }

    var body: some View {
        let picture: CGFloat = Platform.isTouch ? 38 : 30
        // Who goes together is only said when there's something to tell apart, and in the settings also what a family's list is.
        let names = groups.count > 1 || lined && (groups.first?.people.count ?? 0) > 1
        VStack(alignment: .leading, spacing: 2) {
            ForEach(groups) { group in
            if names {
                VStack(alignment: .leading, spacing: 0) {
                    if lined, group.id != groups.first?.id { Divider().padding(.horizontal, 9).padding(.top, 4) }
                    Text(group.title).font(.system(size: Platform.isTouch ? 13 : 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 9).padding(.top, lined ? 9 : group.id == groups.first?.id ? 2 : 8).padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            ForEach(group.people) { one in
                VStack(spacing: 0) {
                    if lined, one.id != group.people.first?.id { Divider().padding(.leading, 9 + picture + 11).padding(.trailing, 9).padding(.bottom, 2) }
                    Button { choose(one) } label: {
                        HStack(spacing: 11) {
                            WatcherPicture(name: one.name, picture: one.picture, size: picture)
                            Text(one.name).font(.system(size: Platform.isTouch ? 17 : 13.5, weight: one.isMe ? .semibold : .regular)).lineLimit(1)
                            Spacer(minLength: 10)
                            ZStack {
                                if store.switchingTo != nil, store.switchingTo == one.user?.id || store.switchingTo == one.watcher?.homeUser { ProgressView().controlSize(.small) }
                                else if one.isMe { Image(systemName: "checkmark").font(.system(size: Platform.isTouch ? 15 : 12, weight: .bold)) }
                                else if one.needsPin { Image(systemName: "lock.fill").font(.system(size: Platform.isTouch ? 12 : 10)).foregroundStyle(.tertiary) }
                            }.frame(width: 20)
                        }
                        .padding(.horizontal, 9).padding(.vertical, Platform.isTouch ? 8 : 5.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FeltButton())
                    .accessibilityAddTraits(one.isMe ? .isSelected : [])
                    .itemMenu { menu(one, in: group) }
                    if asking == one.id {
                        SecureField("PIN", text: $pin)
                            .textFieldStyle(.plain).multilineTextAlignment(.center).focused($typing)
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .padding(.vertical, 7).background(.primary.opacity(0.08), in: .rect(cornerRadius: 9, style: .continuous))
                            .padding(.horizontal, 9).padding(.bottom, 9)
                            .onChange(of: pin) { if pin.count >= 4 { enter(one) } }
                            .onSubmit { enter(one) }
                            .transition(.opacity)
                    }
                }
                .background(.primary.opacity(asking == one.id ? 0.06 : over == one.id ? 0.08 : 0), in: .rect(cornerRadius: 11, style: .continuous))
                .onHover { over = $0 ? one.id : over == one.id ? nil : over }
            }
            }
        }
        .onChange(of: WatcherChoice.all, initial: true) { groups = WatcherGroup.all() }
        .onChange(of: store.plexUsers) { groups = WatcherGroup.all() }
        .animation(.smooth(duration: 0.25), value: asking)
        .animation(.easeOut(duration: 0.12), value: over)
        .onChange(of: People.shared.current) { done() }
        // A wrong PIN: the message says so, and the field is empty for another try.
        .onChange(of: store.switchingTo) { if store.switchingTo == nil { pin = ""; if asking != nil { typing = true } } }
        .disabled(store.switchingTo != nil)
    }

    /// Only where there's something in it: whoever is watching alone here has nothing to choose.
    @ViewBuilder private func menu(_ one: WatcherChoice, in group: WatcherGroup) -> some View {
        if let remove {
            if !one.isMe { Button { choose(one) } label: { Label(L("Watch as \(one.name)"), systemImage: "play.circle") } }
            if let person = one.watcher, People.shared.all.count > 1 {
                // In the Plex Home of somebody else here: they stay in the list, only what's theirs on this device goes.
                let stays = group.people.contains { $0.watcher != nil && $0.id != one.id }
                Button(role: .destructive) { remove(person, stays) } label: {
                    Label(stays && person.kind != .jellyfin ? L("Reset on This Device…") : L("Remove…"), systemImage: stays && person.kind != .jellyfin ? "arrow.counterclockwise" : "trash")
                }
            }
        }
    }

    private func choose(_ one: WatcherChoice) {
        guard !one.isMe else { done(); return }
        Haptics.tap()
        if one.needsPin { pin = ""; asking = asking == one.id ? nil : one.id; if asking != nil { Task { try? await Task.sleep(for: .milliseconds(60)); typing = true } } }
        else { one.choose() }
    }
    private func enter(_ one: WatcherChoice) { guard !pin.isEmpty, store.switchingTo == nil else { return }; one.choose(pin: pin) }
}

/// What opens from the sidebar and from the picture at the top on the iPhone.
struct WatcherPopover: View {
    @Binding var isOpen: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Who’s Watching?").font(.system(size: Platform.isTouch ? 13 : 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.top, 4)
            WatcherList { isOpen = false }
            Divider().padding(.horizontal, 9).padding(.vertical, 2)
            Button { isOpen = false; Task { try? await Task.sleep(for: .milliseconds(Platform.isTouch ? 350 : 50)); SettingsPart.accounts.open() } } label: {
                Label("Accounts…", systemImage: "person.badge.plus").font(.system(size: Platform.isTouch ? 16 : 13)).padding(.horizontal, 9).padding(.vertical, Platform.isTouch ? 9 : 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(FeltButton())
        }
        .padding(9)
        .frame(width: Platform.isTouch ? 280 : 236)
        .presentationCompactAdaptation(.popover)
    }
}

#if os(macOS)
/// At the bottom of the sidebar: who's watching, and Settings beside it. With nobody to switch to, only Settings.
struct SidebarFooter: View {
    @State private var isOpen = false
    @State private var over = false
    private var people: People { .shared }

    var body: some View {
        HStack(spacing: 4) {
            if people.isShared {
                let me = people.me
                Button { Haptics.tap(); isOpen.toggle() } label: {
                    HStack(spacing: 9) {
                        WatcherPicture(name: me.name, picture: me.picture, size: 24).id(me.id).transition(.scale(scale: 0.6).combined(with: .opacity))
                        Text(me.name.isEmpty ? L("You") : me.name).lineLimit(1).contentTransition(.opacity)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 36)
                    .background(.primary.opacity(isOpen ? 0.1 : over ? 0.06 : 0), in: .rect(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(FeltButton())
                .onHover { over = $0 }
                .tip(L("Who’s watching"))
                .popover(isPresented: $isOpen, arrowEdge: .top) { WatcherPopover(isOpen: $isOpen) }
                .accessibilityLabel("Watching as \(me.name)")
                SettingsLink { Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 36, height: 36).contentShape(Rectangle()) }
                    .buttonStyle(FeltButton()).tip(L("Settings (⌘,)")).accessibilityLabel("Settings")
            } else {
                Button { SettingsPart.window.show() } label: { SideLabel(L("Settings"), "gearshape").padding(.horizontal, 8).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                    .buttonStyle(FeltButton()).tip(L("Servers, playback, languages and looks (⌘,)"))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .animation(.smooth(duration: 0.3), value: people.current)
        .animation(.easeOut(duration: 0.15), value: over)
    }
}
#else
/// The picture of who's watching, beside the gear. Only with someone to switch to.
struct WatcherButton: View {
    @State private var isOpen = false
    var body: some View {
        let me = People.shared.me
        Button { Haptics.tap(); isOpen = true } label: {
            WatcherPicture(name: me.name, picture: me.picture, size: 28).id(me.id).transition(.scale(scale: 0.6).combined(with: .opacity)).frame(width: 46, height: 44).contentShape(Rectangle())
        }
        .animation(.smooth(duration: 0.3), value: me.id)
        .popover(isPresented: $isOpen) { WatcherPopover(isOpen: $isOpen) }
        .onChange(of: Navigator.shared.pressed) { if Navigator.shared.pressed == "who" { isOpen = true } }
        .accessibilityLabel("Watching as \(me.name)")
    }
}
#endif

// MARK: - Settings

extension Navigator {
    /// The Jellyfin sheet belongs to the main window, which may be behind the settings.
    func showMain() {
        #if os(macOS)
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
        #endif
    }
}

/// Who watches here, and whose films and shows are together with yours.
struct AccountSettings: View {
    /// Closes the sheet first on iPhone.
    var leave: (@escaping @MainActor () -> Void) -> Void = { $0() }
    private var people: People { .shared }
    private var store: LibraryStore { .shared }
    private var sync: SettingsSync { .shared }
    @State private var question: Question?

    var body: some View {
        PartCard("Who’s Watching", note: people.all.count > 1
            ? (Platform.isTouch ? "Everyone has their own history, watchlist and Home. Switch with the picture beside the gear. Touch and hold someone to remove them." : "Everyone has their own history, watchlist and Home. Switch at the bottom of the sidebar. Right-click someone to remove them.")
            : (Platform.isTouch ? "Everyone has their own history, watchlist and Home. Switch with the picture beside the gear." : "Everyone has their own history, watchlist and Home. Switch at the bottom of the sidebar.")) {
            WatcherList(lined: true, remove: ask) {}.padding(.horizontal, -8).padding(.vertical, -1).partSpot("People")
            MenuRow("Add Person", "Add") { choices(.someoneElse) }.partSpot("Add Person")
        }
        PartCard("Merged Accounts", note: "Adds a friend’s server, or another account of yours, to your libraries.") {
            ForEach(store.more) { login in
                row(login.name, "Plex · " + login.servers.map(\.name).formatted()) {
                    question = removing("Remove \(login.name)’s films and shows?", "They stay on their server, and can be added again.", "Remove", "together/plex/" + login.id) { store.leave(login, everywhere: $0) }
                }
            }
            ForEach(store.servers.filter { $0.kind == .jellyfin }) { server in
                row(server.name, ["Jellyfin", server.userName].compactMap { $0 }.joined(separator: " · ")) {
                    question = removing("Sign out of “\(server.name)”?", "Its films and shows stay on the server.", "Sign Out", "together/jellyfin/" + server.id) { store.remove(server, everywhere: $0) }
                }
            }
            MenuRow("Merge Another Account", "Add") { choices(.together) }.partSpot("Merge Another Account")
        }
        .asks($question)
        .task { await store.loadUsers() }
        if store.usedServers.count > 1 { together }
        devices
    }

    /// Settings and accounts, the same on all devices.
    @ViewBuilder private var devices: some View {
        let accounts = AccountSync.shared
        PartCard("Your Devices", note: store.server(store.mainServer)?.kind == .plex
            ? "Turn it on on each device. Everything is stored on your own server, on Plex as a private playlist, and accounts only open on devices you allow."
            : "Turn it on on each device. Everything is stored on your own server, and accounts only open on devices you allow.") {
            Switch("Sync Accounts and Settings", isOn: Binding(get: { sync.isOn }, set: { sync.isOn = $0 }))
            if sync.isOn {
                ForEach(accounts.askers) { one in
                    let row = Platform.isPhone ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                    row {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("“\(one.name)” would like your accounts")
                            Text("Code \(one.code)").font(.system(size: Platform.isTouch ? 13 : 11.5)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if !Platform.isPhone { Spacer(minLength: 0) }
                        HStack(spacing: 10) {
                            Button("Not This One") { accounts.answer(one, false) }.buttonStyle(QuietButton(small: true))
                            Button("Allow…") { question = accounts.question(one) }.buttonStyle(PrimaryButton())
                        }
                    }
                }
                switch accounts.state {
                case .none, .open: EmptyView()
                case .waiting(let code):
                    VStack(alignment: .leading, spacing: 7) {
                        HStack { Text("Bring Your Accounts Here"); Spacer(); Text(code).font(.system(size: Platform.isTouch ? 19 : 15, weight: .semibold, design: .rounded)).monospacedDigit() }
                        Text("Open viebView on a device that has them, look under Accounts, and allow this one. It shows the same code.").font(.system(size: Platform.isTouch ? 13 : 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("No Other Device?") {
                            question = Question(title: "Start with the accounts on this device?", message: "The ones kept for your devices can’t be opened without one of them, and are let go. Your settings stay.", verb: "Start Again") { accounts.beginAnew() }
                        }.buttonStyle(QuietButton(small: true))
                    }
                case .refused:
                    HStack { Text("Your accounts weren’t allowed here").foregroundStyle(.secondary); Spacer(); Button("Ask Again") { accounts.askAgain() }.buttonStyle(QuietButton(small: true)) }
                }
                HStack {
                    Text("Last Synced")
                    Spacer()
                    switch sync.state {
                    case .off, .working: ProgressView().controlSize(.small)
                    case .done(let at): Text(PartDate.recent(at)).monospacedDigit().foregroundStyle(.secondary)
                    case .failed(let why): Text(why).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
                WhatsTheSame().partSpot("WhatsTheSame")
            }
        }
        .task { sync.look() }
    }
    private func ask(_ one: Watcher, stays: Bool) {
        let id = store.account(of: one)?.id
        if stays, one.kind != .jellyfin {
            question = removing(one.name.isEmpty ? "Reset this person?" : "Reset \(one.name)?", "Their sign-in and settings on this device go. They stay in this list, because they’re in the same Plex Home. What they’ve seen stays on the server.", "Reset", id) { store.remove(one, everywhere: $0) }
        } else {
            question = removing(one.name.isEmpty ? "Remove this person?" : "Remove \(one.name)?", "They’re signed out on this device. What they’ve seen stays on the server.", "Remove", id) { store.remove(one, everywhere: $0) }
        }
    }
    /// What other devices have too can go there as well.
    private func removing(_ title: LocalizedStringResource, _ message: LocalizedStringResource, _ verb: LocalizedStringResource, _ id: String?, run: @escaping @MainActor (Bool) -> Void) -> Question {
        let shared = id.map(AccountSync.shared.isShared) ?? false
        var question = Question(title: title, message: message, verb: shared ? "\(verb.text) Here" : verb) { run(false) }
        if shared { question.also = (verb: L("\(verb.text) on All Devices"), run: { run(true) }) }
        return question
    }

    /// Several servers: how they go together.
    private var together: some View {
        PartCard("Several Servers", note: "Films and shows on several servers appear once.") {
            PartPicker("Default Server", selection: Binding(get: { store.mainServer ?? "" }, set: { store.defaultServer = $0 })) {
                ForEach(store.usedServers, id: \.self) { id in Text(store.server(id)?.name ?? id).tag(id) }
            }
            .partSpot("Default Server")
            Switch("Combine Libraries", isOn: Binding(get: { store.combines }, set: { store.combines = $0 }))
            if store.combines {
                PartPicker("Preferred Copy", selection: Binding(get: { store.playsFrom }, set: { store.playsFrom = $0 })) {
                    ForEach(Copies.Choice.allCases) { Text($0.title).tag($0) }
                }
                .partSpot("Preferred Copy")
                Switch("Sync Progress Between Servers", isOn: Binding(get: { store.keepsInStep }, set: { store.keepsInStep = $0 }))
            }
        }
    }

    @ViewBuilder private func choices(_ joining: LibraryStore.Joining) -> some View {
        Button("Plex Account…") { leave { store.beginSignIn(joining) } }
        Button("Jellyfin Account…") { leave { store.joining = joining; Navigator.shared.addsJellyfin = true; Navigator.shared.showMain() } }
    }

    private func row(_ title: String, _ detail: String, remove: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.system(size: Platform.isTouch ? 13 : 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Remove", action: remove).buttonStyle(QuietButton(small: true))
        }
    }
}

/// What goes along to other devices, and what stays, side by side. The whole row opens it.
private struct WhatsTheSame: View {
    @State private var isOpen = AppInfo.isDriven && UserDefaults.standard.bool(forKey: "opensLists")
    @State private var over = false

    private static var everywhere: [(String, String)] {
        [("person.2", L("Added accounts")), ("tray.and.arrow.down", "Seerr"), ("house", L("Home and sidebar")), ("pin", L("Pinned libraries")), ("globe", L("Languages")), ("server.rack", L("Which server plays")),
         ("forward.end", L("Skipping and Up Next")), ("shuffle", L("Shuffles you’re in")), ("line.3.horizontal.decrease", L("Saved filters")), ("photo", L("What posters show")), ("paintpalette", L("Accent color")), ("captions.bubble", L("Subtitle delays"))] + (Platform.isTouch ? [] : [("keyboard", L("Keyboard shortcuts"))])
    }
    private static var here: [(String, String)] {
        [("circle.lefthalf.filled", L("Light or dark")), ("textformat.size", L("Poster and subtitle size")), ("sun.max", L("Ambient light")), ("speaker.wave.2", L("Sound and loudness")), ("tv", L("Picture")),
         ("gauge.with.dots.needle.67percent", L("Quality")), ("arrow.down.circle", L("Downloads")), ("bell", L("Notifications"))] + (Platform.isTouch ? [("hand.tap", L("Vibration"))] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { Haptics.tap(); withAnimation(.smooth(duration: 0.32)) { isOpen.toggle() }; if AppInfo.isDriven { print("PEOPLE list open \(isOpen)") } } label: {
                HStack {
                    Text("What’s Synced")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: Platform.isTouch ? 13 : 11, weight: .semibold))
                        .foregroundStyle(over || isOpen ? .primary : .secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                // Up to the edges of the row.
                .padding(.horizontal, PartStyle.inset).frame(minHeight: PartStyle.rowHeight).contentShape(Rectangle())
            }
            .buttonStyle(FeltButton())
            .padding(.horizontal, -PartStyle.inset).padding(.vertical, -7)
            .onHover { over = $0 }
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen {
                HStack(alignment: .top, spacing: Platform.isPhone ? 14 : 28) {
                    column(L("Everywhere"), Self.everywhere)
                    column(L("On Each Device"), Self.here)
                }
                .padding(.top, 14).padding(.bottom, 5)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: over)
    }

    private func column(_ title: String, _ list: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: Platform.isTouch ? 10 : 8) {
            Text(title).font(.system(size: Platform.isTouch ? 13 : 11.5, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(list, id: \.1) { symbol, name in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol).font(.system(size: Platform.isTouch ? 13 : 11.5)).foregroundStyle(.secondary).frame(width: 20)
                    Text(name).font(.system(size: Platform.isTouch ? 14 : 12.5)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
