import SwiftUI

struct RootView: View {
    @AppStorage("look") private var look = Look.system
    @AppStorage("accent") private var accent = Accent.neutral
    @Bindable private var nav = Navigator.shared
    private var store: LibraryStore { .shared }

    private var player: PlayerModel { .shared }

    var body: some View {
        Group {
            if store.isOpen { main.modifier(StaysPut()) } else { WelcomeView().frame(minWidth: 820, minHeight: 520).transition(.opacity) }
        }
        .overlay {
            // Over everything, sidebar and title bar included.
            // Only fading: the picture comes in over black once the player is there (see the curtain).
            if player.isFull || player.isOpen && Flight.shared.holdsBig { PlayerView().ignoresSafeArea().transition(PlayerFade.transition) }
        }
        .overlay { if player.isOpen, player.isMini { MiniPlayer().transition(.opacity) } }
        .overlay(alignment: .top) { NotchFade() }
        .animation(.smooth(duration: 0.38), value: player.isFull)
        .tint(accent.color)
        .animation(.smooth(duration: 0.45), value: store.isOpen)
        .onChange(of: store.isOpen, initial: true) { if store.isOpen { Screens.look() } }
        .preferredColorScheme(store.isOpen ? look.scheme : .dark)
        .overlay(alignment: .bottom) { Notice() }
        .modifier(Prompts())
        .modifier(PlaysThemes())
        .onAppear { store.start(); Screens.start(); NotchStrip.shared.watchPages() }
    }

    private var main: some View {
        NavigationSplitView(columnVisibility: $nav.columns) {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: SidebarEdge.usual, max: 320)
        } detail: {
            Detail()
                // Someone else is watching: their pages fade in where the others were.
                .id(People.shared.current)
                .transition(.opacity.animation(.easeInOut(duration: 0.32)))
                // Pages scroll up and down only. Their pictures reach out past the edges, and the trackpad then pushed the whole page
                // sideways. Rows wider than the window still go sideways, as they should.
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                // How small the window gets, sidebar aside: the system adds that while it's open. Never around the split view itself. There,
                // in a window near that size, the page kept its old width while the sidebar slid open, was cut off, and jumped at the end.
                .frame(minWidth: 620, minHeight: 470)
        }
        // In full screen the toolbar sits in a window of its own above everything, which the player puts out of sight (see `WindowChrome`).
        // Not hidden by SwiftUI: switched back on as the player went small, the whole page was built anew, and flashed by in pieces.
    }
}

/// Under the player nobody sees the page. On the way into full screen and out of it, it was laid out anew for every size the window
/// passed through all the same, and that took a tenth of a second each time, in the middle of the animation. So it keeps its size
/// meanwhile, and takes the new one once the window is there: the film goes on by itself then, whatever else is being worked on.
private struct StaysPut: ViewModifier {
    @State private var size = CGSize.zero
    @State private var held: CGSize?
    @State private var turn = 0
    func body(content: Content) -> some View {
        let center = NotificationCenter.default
        content
            .frame(width: held?.width, height: held?.height)
            // Only then: otherwise it would take the page's smallest size away from the window.
            .frame(minWidth: held.map { _ in 0 }, maxWidth: held.map { _ in .infinity }, minHeight: held.map { _ in 0 }, maxHeight: held.map { _ in .infinity }, alignment: .topLeading)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { if held == nil { size = $0 } }
            .onReceive(center.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in hold() }
            .onReceive(center.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in hold() }
            .onReceive(center.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in release(after: 0.6) }
            .onReceive(center.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in release(after: 0.6) }
            // The page is about to show again: at its right size.
            .onChange(of: PlayerModel.shared.isFull) { if !PlayerModel.shared.isFull { held = nil } }
    }
    private func hold() {
        turn += 1
        guard PlayerModel.shared.isFull, size.width > 0 else { return }
        held = size
        // Should it never arrive.
        release(after: 4)
    }
    private func release(after seconds: Double) {
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if turn == mine { held = nil } }
    }
}

/// The pages beside the sidebar.
/// Not a NavigationStack: that swaps pages without any animation on the Mac and covers whatever is around it.
private struct Detail: View {
    private var nav: Navigator { .shared }

    private struct Opened: Identifiable { let id: String; let route: Route? }
    /// Pages you came through stay alive behind the current one, with their scroll position.
    private var pages: [Opened] {
        let query = nav.search.trimmingCharacters(in: .whitespaces)
        let first = query.isEmpty ? Opened(id: "0 \((nav.section ?? .home).hashValue)", route: nav.section ?? .home) : Opened(id: "search", route: nil)
        return [first] + nav.path.enumerated().map { Opened(id: "\($0 + 1) \($1.hashValue)", route: $1) }
    }

    @ViewBuilder private func page(_ route: Route?) -> some View {
        if let route { PageView(route: route) } else { SearchPage(text: nav.search.trimmingCharacters(in: .whitespaces)) }
    }

    private static let going = Animation.easeOut(duration: 0.13)
    private static let coming = Animation.smooth(duration: 0.3).delay(0.09)

    var body: some View {
        let pages = pages, player = PlayerModel.shared.isFull
        let shift: CGFloat = Platform.reduceMotion ? 0 : 22
        // Two fingers taking you back: the page stays where it is, backdrop and all (moved aside, it bared an empty strip), and only dims a little.
        let swipe = min(SwipeBack.shared.progress, 1.3) * 0.14
        ZStack {
            // Another section: one quick fade out, then the new one fades in. Crossing over, a bright backdrop stood over the new page and both slid.
            ZStack {
                ForEach(Array(pages.enumerated()), id: \.element.id) { i, opened in
                    let isTop = i == pages.count - 1
                    page(opened.route)
                        .environment(\.isTopPage, isTop)
                        .environment(\.isInFront, isTop && !player)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(isTop ? 1 : 0)
                        .modifier(Slide(x: isTop ? 0 : -shift).ignoredByLayout())
                        .overlay { if isTop, swipe > 0 { Color.black.opacity(swipe).ignoresSafeArea().allowsHitTesting(false) } }
                        // One after the other, not both at once: crossing over, two pages of text and pictures lay over each other half way.
                        // The one going is gone quickly; the one coming follows a moment later.
                        .animation(isTop ? Self.coming : Self.going, value: isTop)
                        .allowsHitTesting(isTop)
                        .accessibilityHidden(!isTop)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .modifier(active: Slide(x: i == 0 ? 0 : shift).ignoredByLayout(), identity: Slide(x: 0).ignoredByLayout())).animation(Self.coming),
                            removal: .opacity.combined(with: .modifier(active: Slide(x: i == 0 ? 0 : shift * 0.5).ignoredByLayout(), identity: Slide(x: 0).ignoredByLayout())).animation(Self.going)))
                }
            }
            .animation(.smooth(duration: 0.36), value: pages.map(\.id))
            .id(nav.section)
            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.24).delay(0.1)), removal: .opacity.animation(.easeOut(duration: 0.12))))
        }
        .animation(.easeOut(duration: 0.24), value: nav.section)
        .contentShape(BesideSidebar())
        .overlay { CoverFlightLayer() }
        .overlay(alignment: .leading) { SwipeBackSign() }
        .scrollEdgeEffectStyle(.soft, for: .all)
        // Whatever a page would like to have: it never makes itself wider than the window.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar {
            // Always there, so it can fade instead of popping in.
            ToolbarItem(placement: .navigation) { BackButton(shown: !nav.path.isEmpty) }.sharedBackgroundVisibility(.hidden)
            // Real toolbar buttons: macOS keeps clicks in the title bar from reaching anything else.
            if let finder = nav.finder { ToolbarItem(placement: .primaryAction) { FindField(finder: finder).id(finder.id) } }
            // On Home: what arrived of what you asked for.
            if Seerr.shared.isLinked, nav.path.isEmpty, nav.section == nil || nav.section == .home {
                ToolbarItem(placement: .primaryAction) { NewsBell() }
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

/// Moves a page without its layout noticing. Otherwise the shelves make room for the sidebar anew on the way and end up scrolled.
private struct Slide: GeometryEffect {
    var x: CGFloat
    var animatableData: CGFloat { get { x } set { x = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: x, y: 0)) }
}

/// Covers pass under the sidebar, but there they can't be hovered or clicked.
private struct BesideSidebar: Shape {
    func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX, y: rect.minY - 300, width: rect.width + 600, height: rect.height + 600)) }
}

private struct BackButton: View {
    let shown: Bool
    var body: some View {
        Button { Haptics.tap(); Navigator.shared.back() } label: {
            Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.6)
        .offset(x: shown ? 0 : 10)
        .animation(.spring(response: 0.34, dampingFraction: 0.8), value: shown)
        .disabled(!shown)
        .accessibilityHidden(!shown)
        .tip(L("Back (⌘[)"))
        .accessibilityLabel("Back")
        // Over the page, not against the edge of the sidebar.
        .padding(.leading, 12)
    }
}

/// The bell on Home, with a dot for what's new: what arrived of your requests, and the way to all of them.
private struct NewsBell: View {
    @State private var open = false
    @State private var seenBefore = Date.distantFuture
    private var news: RequestNews { .shared }

    var body: some View {
        let unseen = news.unseen
        Button { seenBefore = news.seenUntil; open = true; news.markSeen() } label: {
            Image(systemName: unseen > 0 ? "bell.badge" : "bell")
                .symbolRenderingMode(unseen > 0 ? .palette : .monochrome)
                .foregroundStyle(unseen > 0 ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary), .primary)
                .contentTransition(.symbolEffect(.replace))
        }
        .tip(unseen > 0 ? L("Requests: \(unseen) new") : L("Requests"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Requests").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 8).padding(.bottom, 4)
                if news.entries.isEmpty {
                    Text("When something you asked for arrives in your library, it shows here.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.vertical, 6)
                }
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(news.entries) { entry in
                            Button { open = false; if let title = entry.seerrTitle { Navigator.shared.open(.request(title)) } } label: {
                                HStack(spacing: 10) {
                                    Artwork(path: SeerrTitle.image(entry.poster, wide: false), pixels: 120, shape: .rounded(5), symbol: entry.kind == "tv" ? "tv" : "film").frame(width: 30, height: 45)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                        Text((entry.status == SeerrStatus.available.rawValue ? L("In your library") : L("Partly in your library")) + " · " + entry.at.formatted(.relative(presentation: .named)))
                                            .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    if entry.at > seenBefore { Circle().fill(.red).frame(width: 7, height: 7) }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .modifier(FadesAtTop())
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
                Divider().padding(.vertical, 4)
                Button { open = false; Navigator.shared.choose(.requests) } label: {
                    Label("All Requests", systemImage: "tray.and.arrow.down").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .frame(width: 300)
        }
    }
}
