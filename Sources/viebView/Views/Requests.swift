import SwiftUI

// MARK: - Cards and shelves

extension SeerrTitle {
    /// The same title as a library item, so the detail header and posters can show it.
    var asItem: Item {
        var item = Item(kind: kind == .movie ? .movie : .show, ratingKey: "seerr-" + id, key: "", title: title)
        item.thumb = Self.image(poster, wide: false)
        item.art = Self.image(backdrop, wide: true)
        item.year = year
        item.summary = overview
        return item
    }
    var kindName: String { kind == .movie ? L("Film") : L("Show") }
}

extension Seerr {
    /// What this run knows on top of what the server last said.
    func status(of title: SeerrTitle) -> SeerrStatus { asked[title.id].map { max($0, title.status) } ?? title.status }

    /// Opens the Requests settings.
    @MainActor static func openSettings() {
        SettingsPart.requests.open()
    }
}

/// Where it stands, as a small mark on a poster.
struct SeerrBadge: View {
    let status: SeerrStatus
    var body: some View {
        if let label = status.label {
            Label(label, systemImage: status.symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(status.color.opacity(0.9), in: .circle)
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .tip(label)
        }
    }
}

struct SeerrCard: View {
    let title: SeerrTitle
    var line: String?
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var hovering = false
    /// Asking from the card itself: on its way, then done (a tick for a moment).
    @State private var asking = false
    @State private var asked = false
    @State private var posterHeight: CGFloat = 0

    var body: some View {
        let status = Seerr.shared.status(of: title)
        Button { Navigator.shared.open(.request(title)) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Artwork(path: SeerrTitle.image(title.poster, wide: false), pixels: size.width > 180 ? 640 : 400, shape: .rounded(10), symbol: title.kind == .tv ? "tv" : "film")
                    .overlay(alignment: .topTrailing) { SeerrBadge(status: status).padding(7) }
                    .overlay {
                        if hovering && status.isOpen || asking || asked {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.35)).transition(.opacity)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { posterHeight = $0 }
                    .shadow(color: .black.opacity(0.22), radius: 7, y: 4)
                    .scaleEffect(hovering ? 1.02 : 1)
                    .padding(.bottom, 7)
                Text(title.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(line ?? [title.year.map(String.init), title.kindName].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        // The request button lies over the card, not in it: a button inside a button wouldn't take its own clicks.
        .overlay(alignment: .top) {
            if hovering && status.isOpen || asking || asked {
                Button(action: ask) { RequestPill(asking: asking, done: asked ? status : nil) }
                    .buttonStyle(FeltButton())
                    .disabled(asking || asked)
                    .frame(height: posterHeight)
                    .scaleEffect(hovering ? 1.02 : 1)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .tip(title.kind == .tv ? L("Ask for every season") : L("Ask for it"))
            }
        }
        .animation(.smooth(duration: 0.25), value: asking)
        .animation(.smooth(duration: 0.25), value: asked)
        .pageHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .modifier(TestPress(key: "seerr " + title.id) { hovering = true; ask() })
        .tip(title.title)
    }

    private func ask() {
        Haptics.tap()
        asking = true
        Task {
            do {
                try await Seerr.shared.request(title)
                asking = false
                asked = true
                Haptics.done()
                try? await Task.sleep(for: .seconds(1.6))
                asked = false
            } catch {
                asking = false
                LibraryStore.shared.notice = (error as? LocalizedError)?.errorDescription ?? L("The request didn’t go through.")
            }
        }
    }
}

/// The card's request button. Always as wide as its widest word, so nothing jumps while it changes:
/// plus, then a spinner, then the sign of where the request now stands, in its colour.
private struct RequestPill: View {
    let asking: Bool
    /// Once asked: pending or already coming.
    let done: SeerrStatus?

    var body: some View {
        let text = done?.label ?? (asking ? L("Requesting") : L("Request"))
        HStack(spacing: 6) {
            ZStack {
                Image(systemName: done?.symbol ?? "plus")
                    .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer)))
                    .symbolEffect(.bounce, value: done != nil)
                    .opacity(asking ? 0 : 1)
                if asking { ProgressView().controlSize(.mini).tint(.white).transition(.opacity) }
            }
            .frame(width: 16, height: 16)
            ZStack(alignment: .leading) {
                // The widest of them holds the room.
                ForEach([L("Requesting"), L("Requested"), L("Coming"), L("Request")], id: \.self) { Text($0).hidden() }
                Text(text).contentTransition(.opacity).id(text).transition(.opacity)
            }
        }
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
        .padding(.leading, 11).padding(.trailing, 13).frame(height: 30)
        .glassEffect(done.map { .regular.tint($0.color.opacity(0.55)) } ?? .regular.interactive(), in: .capsule)
        .contentShape(.capsule)
        .animation(.smooth(duration: 0.3), value: asking)
        .animation(.smooth(duration: 0.3), value: done)
    }
}

struct SeerrShelf: View {
    let title: String
    let titles: [SeerrTitle]
    var line: (SeerrTitle) -> String? = { _ in nil }
    @AppStorage("posterWidth") private var size = CoverSize.standard
    @State private var row = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLink(title, action: nil).padding(.horizontal, pageMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(titles) { title in
                        SeerrCard(title: title, line: line(title)).frame(width: size.shelf).onAppear {
                            guard let i = titles.firstIndex(where: { $0.id == title.id }) else { return }
                            PicturesAhead.shared.reached(i, of: titles.count, row: row) { SeerrTitle.image(titles[$0].poster, wide: false).map { .init(path: $0, size: size.width > 180 ? 640 : 400) } }
                        }
                    }
                }
                .padding(.horizontal, pageMargin)
                #if os(macOS)
                // Room above for a card that grows under the pointer: the scroll view cuts off whatever leaves it.
                .padding(.top, 10)
                .padding(.bottom, 12)
                #endif
            }
            #if os(iOS)
            .scrollClipDisabled()
            #else
            .padding(.top, -10)
            #endif
        }
    }
}

// MARK: - The Requests page

#if os(iOS)
/// On its own tab, the small title in the bar once the big one has scrolled away. In the search tab the bar's title is "Search".
private struct RequestsTitle: ViewModifier {
    let shown: Bool
    let passed: TitlePassed
    func body(content: Content) -> some View {
        if shown { content.tabTitle(L("Requests"), passed: passed) } else { content }
    }
}
#endif

/// What you asked for, and what there is to ask for.
struct RequestsPage: View {
    /// Inside the iPhone's search tab, under its own title.
    var embedded = false
    private var seerr: Seerr { .shared }
    @State private var shelves: [Seerr.Shelf: [SeerrTitle]] = [:]
    @State private var mine: [SeerrRequest]?
    @State private var problem: String?
    #if os(iOS)
    @State private var passed = TitlePassed()
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if !embedded {
                    #if os(iOS)
                    // As Home's: large on the page, and small in the bar once it has scrolled away.
                    TabTitle(text: L("Requests"), passed: passed).padding(.horizontal, pageMargin).padding(.bottom, -20)
                    #else
                    Text("Requests").font(.system(size: 28, weight: .bold)).padding(.horizontal, pageMargin)
                    #endif
                }
                if !seerr.isLinked {
                    VStack(spacing: 14) {
                        ContentUnavailableView("Ask for What’s Missing", systemImage: "tray.and.arrow.down",
                                               description: Text("Link Seerr to request films and shows that aren’t on your server yet, right from search and here."))
                        Button("Link Seerr…") { Seerr.openSettings() }.buttonStyle(PrimaryButton()).fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    if seerr.needsSignIn {
                        SeerrGateNotice(address: seerr.address ?? "", again: true) { _ in }
                            .padding(14).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14, style: .continuous))
                            .frame(maxWidth: 620).padding(.horizontal, pageMargin).transition(.opacity)
                    } else if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, pageMargin)
                    }
                    if let mine, !mine.isEmpty {
                        SeerrShelf(title: L("Your Requests"), titles: mine.map(\.title)) { title in mine.first { $0.title.id == title.id }?.label }
                    }
                    ForEach(Seerr.Shelf.allCases) { shelf in
                        if let titles = shelves[shelf], !titles.isEmpty { SeerrShelf(title: shelf.title, titles: titles) }
                    }
                    if shelves.isEmpty, problem == nil, !seerr.needsSignIn { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            // Right under the bar: in the search tab its title is the bar's, on its own tab the title is on the page.
            .padding(.top, embedded ? 6 : 4)
            #else
            .padding(.top, pageTopGap + 8)
            #endif
            .padding(.bottom, 28).holdsPlace()
        }
        #if os(iOS)
        .modifier(RequestsTitle(shown: !embedded, passed: passed))
        #endif
        .task(id: "\(seerr.isLinked)|\(seerr.revision)") { await load() }
        // After the card's own animation, the new request joins yours, if that shelf is there already. A new shelf would push everything down: it comes next time.
        .task(id: seerr.requested) {
            guard seerr.requested > 0, mine?.isEmpty == false else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let found = try? await seerr.requests() else { return }
            withAnimation(.smooth(duration: 0.4)) { mine = found }
        }
    }

    private func load() async {
        guard seerr.isLinked else { return }
        problem = nil
        async let requests = try? seerr.requests()
        // Each shelf on its own, all at once: one that fails leaves the others.
        let tasks = Seerr.Shelf.allCases.map { shelf in (shelf, Task { @MainActor in try await seerr.discover(shelf) }) }
        for (shelf, task) in tasks {
            do {
                let titles = try await task.value
                withAnimation(.smooth(duration: 0.3)) { shelves[shelf] = titles }
            } catch { if problem == nil, shelves.isEmpty { problem = error.localizedDescription } }
        }
        let found = await requests
        withAnimation(.smooth(duration: 0.3)) { mine = found }
    }
}

// MARK: - One title

/// A film or show in Seerr: what it is, where it stands, and the button to ask for it. Shows can be asked for season by season.
struct RequestPage: View {
    let start: SeerrTitle
    private var seerr: Seerr { .shared }
    @State private var details: SeerrDetails?
    @State private var chosen: Set<Int> = []
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        let title = details?.title ?? start
        let status = seerr.status(of: title)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                DetailHeader(item: title.asItem, title: title.title, line: line(title), badges: []) { buttons(title, status) }
                    .padding(.horizontal, pageMargin)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(.red).padding(.horizontal, pageMargin)
                }
                if let overview = title.overview {
                    VStack(alignment: .leading, spacing: 8) {
                        if let tagline = details?.tagline { Text(tagline).font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary) }
                        Text(overview).font(.system(size: 14)).lineSpacing(3).frame(maxWidth: 720, alignment: .leading)
                    }
                    .padding(.horizontal, pageMargin)
                }
                if title.kind == .tv, let seasons = details?.seasons, !seasons.isEmpty { seasonList(title, seasons) }
            }
            .padding(.bottom, 32)
            .background(alignment: .top) { Backdrop(path: SeerrTitle.image(title.backdrop, wide: true)).ignoresSafeArea(edges: .top) }
            .holdsPlace()
        }
        .task(id: "\(start.id)|\(seerr.revision)|\(seerr.requested)") { await load() }
    }

    private func line(_ title: SeerrTitle) -> [String] {
        var parts = [title.year.map(String.init), title.kindName].compactMap { $0 }
        if title.kind == .tv, let n = details?.seasons.count, n > 0 { parts.append(L(n, "\(n) Season", "\(n) Seasons")) }
        else if let minutes = details?.runtime, minutes > 0 { parts.append(Double(minutes * 60).spoken) }
        parts += (details?.genres ?? []).prefix(2)
        if let rating = details?.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts
    }

    @ViewBuilder private func buttons(_ title: SeerrTitle, _ status: SeerrStatus) -> some View {
        if working {
            ProgressView().controlSize(.small).frame(width: 84)
        } else if title.kind == .movie {
            if status.isOpen {
                Button { ask(title, seasons: nil) } label: { PlayLabel(title: L("Request"), symbol: "plus") }
                    .buttonStyle(PrimaryButton()).fontWeight(.semibold)
            } else { state(status) }
        } else {
            let open = (details?.seasons ?? []).filter { $0.status.isOpen }.map(\.number)
            if !open.isEmpty {
                let picked = chosen.intersection(open)
                Button { ask(title, seasons: picked.sorted()) } label: {
                    PlayLabel(title: picked.count == open.count ? (open.count == (details?.seasons.count ?? 0) ? L("Request All Seasons") : L("Request Missing Seasons")) : picked.count == 1 ? L("Request 1 Season") : L("Request \(picked.count) Seasons"), symbol: "plus")
                }
                .buttonStyle(PrimaryButton()).fontWeight(.semibold).disabled(picked.isEmpty).opacity(picked.isEmpty ? 0.5 : 1)
            } else if details != nil { state(status) }
        }
        if let key = details?.plexRatingKey, status >= .partial {
            Button { open(key) } label: { PlayLabel(title: L("Open in Library"), symbol: "film.stack") }
                .buttonStyle(QuietButton()).fontWeight(.semibold)
        }
    }

    private func state(_ status: SeerrStatus) -> some View {
        Label(status.label ?? L("Requested"), systemImage: status.symbol)
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(status.color)
            .padding(.horizontal, 14)
            #if os(macOS)
            .frame(height: 34)
            #else
            .frame(height: 46)
            #endif
            .glassEffect(.regular, in: .capsule)
    }

    private func seasonList(_ title: SeerrTitle, _ seasons: [SeerrSeason]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Seasons").font(.system(size: 19, weight: .bold))
                Spacer()
                let open = seasons.filter { $0.status.isOpen }.map(\.number)
                if open.count > 1 {
                    Button(chosen.isSuperset(of: open) ? "Choose None" : "Choose All") {
                        Haptics.pick()
                        withAnimation(.smooth(duration: 0.2)) { chosen = chosen.isSuperset(of: open) ? [] : Set(open) }
                    }
                    .buttonStyle(QuietButton(small: true))
                }
            }
            VStack(spacing: 0) {
                ForEach(seasons) { season in
                    let status = season.status
                    Button {
                        guard status.isOpen else { return }
                        Haptics.pick()
                        withAnimation(.smooth(duration: 0.15)) { if chosen.remove(season.number) == nil { chosen.insert(season.number) } }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: !status.isOpen ? status.symbol : chosen.contains(season.number) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18)).foregroundStyle(!status.isOpen ? status.color : chosen.contains(season.number) ? Color.primary : Color.secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(season.name).font(.system(size: 14, weight: .semibold))
                                if season.episodes > 0 { Text(season.episodes == 1 ? "1 episode" : "\(season.episodes) episodes").font(.system(size: 12)).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if let label = status.label, status != .none { Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(status.color) }
                        }
                        .padding(.vertical, 10).padding(.horizontal, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FeltButton())
                    if season.id != seasons.last?.id { Divider().padding(.leading, 50) }
                }
            }
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
            .frame(maxWidth: 620)
        }
        .padding(.horizontal, pageMargin)
    }

    private func load() async {
        do {
            let found = try await seerr.details(start)
            withAnimation(.smooth(duration: 0.25)) {
                // At first every season you can still ask for is chosen.
                if details == nil { chosen = Set(found.seasons.filter { $0.status.isOpen }.map(\.number)) }
                details = found; problem = nil
            }
        } catch { problem = error.localizedDescription }
    }

    private func ask(_ title: SeerrTitle, seasons: [Int]?) {
        working = true; problem = nil
        Task {
            defer { working = false }
            do {
                try await seerr.request(title, seasons: seasons)
                Haptics.done()
                LibraryStore.shared.notice = seasons.map { $0.count == 1 ? L("Season \($0[0]) of \(title.title) requested.") : L("\($0.count) seasons of \(title.title) requested.") } ?? L("\(title.title) requested.")
            } catch { problem = error.localizedDescription }
        }
    }

    private func open(_ key: String) {
        Task {
            let store = LibraryStore.shared
            if let item = store.sources.flatMap({ store.items($0) ?? [] }).first(where: { $0.ratingKey == key }) { Navigator.shared.open(item); return }
            guard let item = try? await store.anyClient?.item(key) else { return }
            if await store.onlyOn([item]).isEmpty { store.notice = L("“\(item.title)” is in a library that’s switched off.") } else { Navigator.shared.open(item) }
        }
    }
}

// MARK: - Settings

struct RequestSettings: View {
    private var seerr: Seerr { .shared }
    @AppStorage("seerrAddress") private var address = ""
    @State private var method = Seerr.Method.plex
    @State private var name = ""
    @State private var secret = ""
    @State private var working = false
    @State private var problem: String?
    /// Something is in front of Seerr there: that comes first.
    @State private var gate: String?
    @State private var tokenID = ""
    @State private var tokenSecret = ""
    @State private var showsToken = false
    @AppStorage("seerrNotify") private var notify = true
    @AppStorage("requestsTab") private var requestsTab = true

    var body: some View {
        if seerr.isLinked {
            if seerr.needsSignIn { PartCard { SeerrGateNotice(address: seerr.address ?? "", again: true) { _ in }.padding(.vertical, 6); token(for: seerr.address ?? "") {} } }
            PartCard {
                LabeledContent("Status") { if seerr.needsSignIn { PartStatus("Sign-In Needed", .problem) } else { PartStatus("Linked", .good) } }
                LabeledContent("Signed In As", value: seerr.userName ?? "")
                LabeledContent("Address", value: seerr.address ?? "").partSpot("Address")
                LabeledContent("Signed In With", value: label(seerr.method ?? .key))
            }
            #if os(iOS)
            PartCard {
                Switch("Show Requests Tab", isOn: $requestsTab)
            }
            #endif
            PartCard(note: "Checked while viebView is open.") {
                Switch("Notify When a Request Arrives", isOn: $notify)
                    .onChange(of: notify) { _, on in if on { Screens.askForNotices(.requests, switched: true); SeerrWatch.shared.look() } }
            }
            PartCard {
                PartAction("Unlink Seerr", "Unlink", destroys: true) { withAnimation(.smooth(duration: 0.25)) { seerr.unlink() } }.partSpot("Unlink Seerr")
                if AccountSync.shared.isShared("requests") { PartAction("Unlink on All Devices", "Unlink", destroys: true) { withAnimation(.smooth(duration: 0.25)) { seerr.unlink(everywhere: true) } } }
            }
        } else {
            if let gate { PartCard { SeerrGateNotice(address: gate) { address = $0; link() }.padding(.vertical, 6); token(for: gate) { link() } } }
            PartCard("Seerr", note: problem == nil ? hint : nil) {
                LabeledContent("Address") {
                    TextField("Address", text: $address, prompt: Text(verbatim: "requests.example.com"))
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled().cardField()
                        .onChange(of: address) { gate = nil }
                }
                .partSpot("Address")
                PartPicker("Sign In With", selection: $method) {
                    ForEach(Seerr.Method.allCases) { Text(label($0)).tag($0) }
                }
                .partSpot("Sign In With")
                switch method {
                case .plex: EmptyView()
                case .jellyfin:
                    LabeledContent("Name") {
                        TextField("Name", text: $name).textContentType(.username).autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .cardField()
                    }
                    LabeledContent("Password") { SecureField("Password", text: $secret).textContentType(.password).cardField() }
                case .key:
                    LabeledContent("API Key") { SecureField("API Key", text: $secret).cardField() }
                }
                if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            PartCard {
                HStack(spacing: 12) {
                    PartAction("Link Seerr", "Link") { link() }
                    if working { ProgressView().controlSize(.small) }
                }
                .disabled(working || address.trimmingCharacters(in: .whitespaces).isEmpty || (method == .key && secret.isEmpty) || (method == .jellyfin && name.isEmpty) || (method == .plex && LibraryStore.shared.plexAccountToken == nil))
            }
        }
    }

    private var hint: LocalizedStringResource {
        switch method {
        case .plex: LibraryStore.shared.plexAccountToken == nil ? "Sign in to Plex in Servers first." : "Requests are made with your Plex account."
        case .jellyfin: "The name and password you use in Seerr."
        case .key: "In Seerr under Settings → General. Requests are made as its admin."
        }
    }

    /// For those who'd rather give Cloudflare a token than sign in every so often.
    private func token(for address: String, through: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(showsToken ? "Hide Service Token" : "Use a Cloudflare Service Token Instead") { withAnimation(.smooth(duration: 0.25)) { showsToken.toggle() } }
                .buttonStyle(FeltButton()).foregroundStyle(.tint)
            if showsToken {
                Text("It never asks again. Made in Cloudflare under Zero Trust → Access → Service Auth, and allowed in the policy for Seerr’s address.")
                TextField("Client ID", text: $tokenID).autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("Client Secret", text: $tokenSecret)
                Button("Use Token") {
                    working = true; problem = nil
                    Task {
                        do { try await seerr.useToken(id: tokenID, secret: tokenSecret, for: address); tokenSecret = ""; working = false; through() }
                        catch { problem = error.localizedDescription; working = false }
                    }
                }
                .disabled(working || tokenID.isEmpty || tokenSecret.isEmpty)
                if let problem { Text(problem).foregroundStyle(.red) }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func label(_ method: Seerr.Method) -> String {
        switch method {
        case .plex: L("Plex Account")
        case .jellyfin: L("Jellyfin Account")
        case .key: "API Key"
        }
    }

    private func link() {
        working = true; problem = nil
        Task {
            defer { working = false }
            do {
                try await seerr.link(address: address, method: method, name: name, secret: secret)
                secret = ""; gate = nil
            } catch Seerr.Problem.gate {
                // Everything typed stays: signing in there is all that's left, then it links by itself.
                withAnimation(.smooth(duration: 0.3)) { gate = try? Seerr.normalized(address) }
            } catch { problem = error.localizedDescription }
        }
    }
}

// MARK: - Everything of someone's

/// What someone worked on and isn't in your libraries, to tick and ask for in one go.
struct RequestMany: View {
    let someone: Navigator.Someone
    @Environment(\.dismiss) private var dismiss
    private var seerr: Seerr { .shared }
    @State private var about: SeerrPerson?
    /// Fixed once it's known: what has been asked for stays in the list, with its sign, instead of the list shrinking under your finger.
    @State private var all: [SeerrCredit]?
    /// "Acting", "Directing"; nothing: all of it.
    @State private var part: String?
    @State private var chosen: Set<String> = []
    @State private var problem: String?
    @State private var sending: Task<Void, Never>?
    @State private var sent = 0
    @State private var of = 0
    @State private var path: [Int] = []

    /// What can still be asked for, newest first. Talk shows and films about them, in which they're only themselves, aren't meant.
    static func missing(_ credits: [SeerrCredit], _ department: String?) -> [SeerrCredit] {
        let library = PersonPage.library
        return credits.filter { credit in
            guard credit.department != "Appearances", department == nil || credit.department == department, library[credit.title.id] == nil else { return false }
            let status = Seerr.shared.status(of: credit.title)
            return status == .none || status == .deleted
        }
    }

    var body: some View {
        DialogStack(path: $path, title: { _ in someone.person.name }, cancel: { sending?.cancel(); dismiss() }, confirm: { _ in confirm }) { _ in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let all {
                        if all.isEmpty {
                            ContentUnavailableView(about == nil ? "Not Found" : "Nothing Missing", systemImage: about == nil ? "person.slash" : "checkmark.circle",
                                                   description: Text(about == nil ? "Seerr doesn’t know \(someone.person.name)." : "Everything with \(someone.person.name) is in your libraries or on its way."))
                                .frame(maxWidth: .infinity, minHeight: 280)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("What isn’t in your libraries yet. Shows are requested with every season.").font(.system(size: Platform.isPhone ? 14 : 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                parts(all)
                            }
                            list(L("Films"), titles.filter { $0.title.kind == .movie })
                            list(L("Shows"), titles.filter { $0.title.kind == .tv })
                        }
                    } else if problem == nil {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 280)
                    }
                    if all == nil, let problem {
                        ContentUnavailableView("Seerr Can’t Be Reached", systemImage: "exclamationmark.triangle", description: Text(problem)).frame(maxWidth: .infinity, minHeight: 280)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
                .allowsHitTesting(sending == nil)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if sending != nil || all != nil && problem != nil { state.transition(.opacity.combined(with: .offset(y: 8))) } }
            .animation(.smooth(duration: 0.25), value: sending == nil)
            .animation(.smooth(duration: 0.25), value: problem)
        }
        #if os(macOS)
        .frame(width: 520, height: 620)
        #endif
        .interactiveDismissDisabled(sending != nil)
        .task { await load() }
    }

    /// One line per title, also if they wrote and directed it.
    private var titles: [SeerrCredit] {
        var seen = Set<String>()
        return (all ?? []).filter { (part == nil || $0.department == part) && seen.insert($0.title.id).inserted }
    }
    private var ticked: [SeerrTitle] { titles.map(\.title).filter { chosen.contains($0.id) && isOpen($0) } }
    private func isOpen(_ title: SeerrTitle) -> Bool { let s = seerr.status(of: title); return s == .none || s == .deleted }

    private var confirm: (title: String, run: () -> Void)? {
        let n = ticked.count
        guard sending == nil, n > 0 else { return nil }
        // At the top of a phone's sheet the long one leaves no room for the name.
        return (Platform.isPhone ? L("Request \(n)") : L(n, "Request \(n) Title", "Request \(n) Titles"), send)
    }

    @ViewBuilder private func parts(_ all: [SeerrCredit]) -> some View {
        let main = about?.department ?? ""
        let names: [String] = Set(all.map(\.department)).sorted { (a: String, b: String) -> Bool in
            if a == main || b == main { return a == main }
            return SeerrPerson.title(a) < SeerrPerson.title(b)
        }
        if names.count > 1 {
            Menu {
                Picker("As", selection: Binding(get: { part }, set: { new in withAnimation(.smooth(duration: 0.25)) { part = new; tickAll() } })) {
                    ForEach(names, id: \.self) { Text(SeerrPerson.title($0)).tag(Optional($0)) }
                    Text("Everything They Did").tag(String?.none)
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Text(part.map(SeerrPerson.title) ?? L("Everything They Did")).contentTransition(.opacity)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .font(.system(size: Platform.isPhone ? 15 : 13, weight: .medium))
            }
            .menuIndicator(.hidden).menuLook(QuietButton(small: true)).fixedSize()
        }
    }

    @ViewBuilder private func list(_ heading: String, _ credits: [SeerrCredit]) -> some View {
        if !credits.isEmpty {
            let ids = Set(credits.map(\.title).filter(isOpen).map(\.id)), on = !ids.isEmpty && chosen.isSuperset(of: ids)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(heading).font(.system(size: 17, weight: .bold))
                    Text("\(credits.count)").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button(on ? "Choose None" : "Choose All") { Haptics.pick(); withAnimation(.smooth(duration: 0.2)) { if on { chosen.subtract(ids) } else { chosen.formUnion(ids) } } }
                        .buttonStyle(QuietButton(small: true)).disabled(ids.isEmpty)
                }
                LazyVStack(spacing: 0) {
                    ForEach(credits, id: \.title.id) { credit in
                        RequestLine(credit: credit, status: seerr.status(of: credit.title), on: chosen.contains(credit.title.id)) {
                            Haptics.pick()
                            withAnimation(.smooth(duration: 0.15)) { if chosen.remove(credit.title.id) == nil { chosen.insert(credit.title.id) } }
                        }
                        if credit.title.id != credits.last?.title.id { Divider().padding(.leading, 98) }
                    }
                }
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
            }
        }
    }

    /// How far it is, or what went wrong.
    private var state: some View {
        HStack(spacing: 10) {
            if sending != nil {
                FillingRing(value: of > 0 ? Double(sent) / Double(of) : 0).frame(width: 18, height: 18)
                Text("Requested \(sent) of \(of)").monospacedDigit().contentTransition(.numericText())
            } else if let problem {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(problem).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13.5, weight: .medium))
        .padding(.horizontal, 16).padding(.vertical, 11)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private func tickAll() { chosen = Set(titles.map(\.title).filter(isOpen).map(\.id)) }

    private func load() async {
        do {
            let found = try await PersonPage.who(someone.person.name, making: PersonPage.listed(someone.person.name, on: someone.server))
            about = found
            let missing = Self.missing(found?.credits ?? [], nil).sorted { ($0.title.year ?? 9999, $0.title.title) > ($1.title.year ?? 9999, $1.title.title) }
            // What they're known for to begin with, not every film they once produced.
            part = found?.department.flatMap { main in missing.contains { $0.department == main } ? main : nil }
            withAnimation(.smooth(duration: 0.25)) { all = missing; tickAll() }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    /// One after the other: Seerr looks each of them up, and all at once would be too much for a small server.
    private func send() {
        let titles = ticked
        problem = nil; sent = 0; of = titles.count
        sending = Task {
            var failed = 0, why: String?
            for title in titles {
                guard !Task.isCancelled else { break }
                do {
                    try await seerr.request(title, oneOfMany: true)
                    withAnimation(.smooth(duration: 0.25)) { sent += 1 }
                } catch {
                    guard !Task.isCancelled else { break }
                    failed += 1; why = error.localizedDescription
                    // One can go wrong. Several: a limit is reached, or it's gone.
                    if failed >= 3 { break }
                }
            }
            if sent > 0 { seerr.wasAsked() }
            sending = nil
            guard !Task.isCancelled else { return }
            if let why { problem = sent > 0 ? L("Requested \(sent) of \(of).") + " " + why : why; return }
            Haptics.done()
            LibraryStore.shared.notice = L(sent, "\(sent) title requested.", "\(sent) titles requested.")
            dismiss()
        }
    }
}

private struct RequestLine: View {
    let credit: SeerrCredit
    let status: SeerrStatus
    let on: Bool
    let press: () -> Void

    var body: some View {
        let open = status == .none || status == .deleted, title = credit.title
        Button { if open { press() } } label: {
            HStack(spacing: 12) {
                Image(systemName: !open ? status.symbol : on ? "checkmark.circle.fill" : "circle").contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 19)).foregroundStyle(!open ? status.color : on ? Color.primary : Color.secondary).frame(width: 24)
                Artwork(path: SeerrTitle.image(title.poster, wide: false), pixels: 120, shape: .rounded(5), symbol: title.kind == .tv ? "tv" : "film").frame(width: 36, height: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.title).font(.system(size: Platform.isPhone ? 15.5 : 13.5, weight: .semibold)).lineLimit(2)
                    Text(line).font(.system(size: Platform.isPhone ? 13 : 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if !open, let label = status.label { Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(status.color).transition(.opacity) }
            }
            .padding(.vertical, 8).padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(FeltButton())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var line: String {
        let roles = credit.roles.prefix(2).joined(separator: ", ")
        return [credit.title.year.map(String.init) ?? L("Soon"), roles.isEmpty ? nil : credit.department == "Acting" ? L("as \(roles)") : roles].compactMap { $0 }.joined(separator: " · ")
    }
}
