import SwiftUI

/// Short messages at the bottom that go away by themselves.
struct Notice: View {
    @Bindable private var store = LibraryStore.shared

    var body: some View {
        ZStack {
            if let text = store.notice {
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .glassEffect(.regular, in: .capsule)
                    .onTapGesture { store.notice = nil }
                    // Grows out of its own spot and shrinks back into it.
                    .transition(Platform.reduceMotion ? .opacity : AnyTransition(.blurReplace).combined(with: .scale(scale: 0.72)).combined(with: .opacity))
                    .id(text)
                    #if os(iOS)
                    .padding(.horizontal, 20)
                    #else
                    .padding(.bottom, 104)
                    #endif
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled { store.notice = nil }
                    }
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: store.notice)
    }
}

/// What has to be confirmed before it happens. The same everywhere: what, what it means, and a red button that says it again.
struct Question {
    let title: String, message: String, verb: String
    var destroys = true
    /// A second way to say yes.
    var also: (verb: String, run: @MainActor () -> Void)?
    /// And more, if two aren't enough.
    var more: [(verb: String, run: @MainActor () -> Void)] = []
    let run: @MainActor () -> Void
    init(title: LocalizedStringResource, message: LocalizedStringResource, verb: LocalizedStringResource, destroys: Bool = true, also: (verb: String, run: @MainActor () -> Void)? = nil,
         more: [(verb: String, run: @MainActor () -> Void)] = [], run: @escaping @MainActor () -> Void) {
        self.title = title.text; self.message = message.text; self.verb = verb.text; self.destroys = destroys; self.also = also; self.more = more; self.run = run
    }
}

struct Asks: ViewModifier {
    @Binding var question: Question?
    func body(content: Content) -> some View {
        content.alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { q in
            Button(q.verb, role: q.destroys ? .destructive : nil, action: q.run)
            if let also = q.also { Button(also.verb, role: q.destroys ? .destructive : nil, action: also.run) }
            ForEach(Array(q.more.enumerated()), id: \.offset) { _, one in Button(one.verb, action: one.run) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }
}

extension View {
    func asks(_ question: Binding<Question?>) -> some View { modifier(Asks(question: question)) }
}

/// A button that asks first.
struct AskButton<Label: View>: View {
    let question: Question
    @ViewBuilder let label: Label
    @State private var asked: Question?
    var body: some View { Button(role: .destructive) { asked = question } label: { label }.asks($asked) }
}
extension AskButton where Label == Text {
    init(_ title: LocalizedStringResource, _ question: Question) { self.init(question: question) { Text(title) } }
}

/// The big red ones at the end of a form.
struct DeleteButton: View {
    let title: LocalizedStringResource, question: Question
    var body: some View {
        AskButton(question: question) {
            Text(title).fontWeight(.semibold).foregroundStyle(.red).frame(maxWidth: .infinity)
                #if os(iOS)
                .frame(height: 50)
                #else
                .frame(height: 34)
                #endif
                .background(.red.opacity(0.14), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(FeltButton())
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
    }
}

/// Questions and the Jellyfin sign-in.
struct Prompts: ViewModifier {
    /// Only one place at a time can show them.
    var active = true
    @Bindable private var nav = Navigator.shared

    func body(content: Content) -> some View {
        // Read in the body, so a change is noticed (inside a binding alone it may not be).
        let question: Question? = if active, case .ask(let q) = nav.prompt { q } else { nil }
        let signsIn = active && nav.addsJellyfin, someone = active ? nav.requesting : nil
        content
            .modifier(Asks(question: Binding(get: { question }, set: { if $0 == nil, active { nav.prompt = nil } })))
            .sheet(isPresented: Binding(get: { signsIn }, set: { if !$0, active { nav.addsJellyfin = false } })) { JellyfinSignIn() }
            .sheet(item: Binding(get: { someone }, set: { if $0 == nil, active { nav.requesting = nil } })) { RequestMany(someone: $0) }
    }
}

/// Before the first sign-in, or when no server can be found. Always dark, in the colours of the icon.
struct WelcomeView: View {
    private var store: LibraryStore { .shared }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let size = min(geo.size.width * 0.92, geo.size.height * 0.92)
                Screen().frame(width: size, height: size).position(x: geo.size.width / 2, y: geo.size.height * 0.5)
            }
            VStack(spacing: 10) {
                Text(AppInfo.name).font(.system(size: 36, weight: .bold))
                Text(line).font(.system(size: 16)).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                buttons.padding(.top, 18)
            }
            .contentTransition(.opacity)
            .animation(.smooth(duration: 0.3), value: store.phase)
            .frame(maxWidth: 340)
            .padding(.horizontal, 30)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: [Color(red: 0.115, green: 0.155, blue: 0.215), Color(red: 0.035, green: 0.05, blue: 0.075)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .tint(.white)
        #if os(macOS)
        // Up to the top edge, with only the window buttons on it. The empty item gives the bar the same height as the library's.
        .toolbar { ToolbarItem { Color.clear.frame(width: 1, height: 1) }.sharedBackgroundVisibility(.hidden) }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
    }

    private var line: String {
        switch store.phase {
        case .signedOut, .ready: L("The films and shows on your own server.")
        case .waitingForSignIn: Platform.name == "iOS" ? L("Waiting for your approval…") : L("Approve the sign-in in your browser, then come back here.")
        case .failed(let reason): reason
        case .connecting: L("Connecting to your server…")
        }
    }

    /// The same height in every state, so the record stays where it is.
    @ViewBuilder private var buttons: some View {
        VStack(spacing: 12) {
            switch store.phase {
            case .signedOut:
                Button { store.beginSignIn() } label: { wide("Sign In with Plex") }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                Button { store.joining = .first; Navigator.shared.addsJellyfin = true } label: { wide("Connect to Jellyfin…") }.buttonStyle(QuietButton())
            case .waitingForSignIn:
                ProgressView().controlSize(.small).frame(maxHeight: .infinity)
                Button { store.cancelSignIn() } label: { wide("Cancel") }.buttonStyle(QuietButton())
            case .failed:
                Button { store.start() } label: { wide("Try Again") }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                Button { store.signOut() } label: { wide("Sign Out") }.buttonStyle(QuietButton())
            case .connecting, .ready: ProgressView().controlSize(.small).frame(maxHeight: .infinity)
            }
        }
        .fontWeight(.semibold)
        .frame(height: Platform.name == "iOS" ? 104 : 80)
    }

    private func wide(_ text: LocalizedStringResource) -> some View { Text(text).frame(maxWidth: Platform.name == "iOS" ? .infinity : 200) }
}

/// The ticket of the icon, big, with light gliding over it.
struct Screen: View {
    @State private var glide = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            TicketShape().fill(Color(red: 0.937, green: 0.902, blue: 0.847))
            LinearGradient(stops: [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0.5), location: 0.5), .init(color: .white.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 140).rotationEffect(.degrees(18)).offset(x: glide ? 520 : -520)
                .blendMode(.sourceAtop)
            TicketNotch().fill(Color(red: 0.18, green: 0.22, blue: 0.314))
        }
        .compositingGroup()
        .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.18), radius: scheme == .dark ? 40 : 26, y: scheme == .dark ? 22 : 14)
        .accessibilityHidden(true)
        .onAppear { if !Platform.reduceMotion { withAnimation(.easeInOut(duration: 7).delay(1).repeatForever(autoreverses: false)) { glide = true } } }
    }
}

/// The app's own mark at the top of About.
struct BigLogo: View {
    // The shape leaves room above and below it.
    var body: some View { Screen().frame(width: 220, height: 220).padding(.vertical, -24).padding(.bottom, 8) }
}

/// Drawn on the icon's own grid of 100, tilted as it is there.
private func iconGrid(_ rect: CGRect) -> CGAffineTransform {
    let k = min(rect.width, rect.height) / 100
    return CGAffineTransform(translationX: -50, y: -50)
        .concatenating(CGAffineTransform(rotationAngle: -12 * .pi / 180))
        .concatenating(CGAffineTransform(scaleX: 0.8, y: 0.8))
        .concatenating(CGAffineTransform(translationX: 50, y: 50))
        .concatenating(CGAffineTransform(scaleX: k, y: k))
        .concatenating(CGAffineTransform(translationX: rect.midX - 50 * k, y: rect.midY - 50 * k))
}

/// The icon's ticket and its stub, with the bites out of their sides and the cut at the top.
struct TicketShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 12, y: 26))
        path.addLine(to: CGPoint(x: 39.3, y: 26))
        path.addLine(to: CGPoint(x: 50, y: 55.44))
        path.addLine(to: CGPoint(x: 60.7, y: 26))
        path.addLine(to: CGPoint(x: 65.6, y: 26))
        path.addLine(to: CGPoint(x: 65.6, y: 74))
        path.addLine(to: CGPoint(x: 12, y: 74))
        path.addLine(to: CGPoint(x: 12, y: 57))
        path.addArc(center: CGPoint(x: 12, y: 50), radius: 7, startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        path.closeSubpath()
        path.move(to: CGPoint(x: 68.8, y: 26))
        path.addLine(to: CGPoint(x: 88, y: 26))
        path.addLine(to: CGPoint(x: 88, y: 43))
        path.addArc(center: CGPoint(x: 88, y: 50), radius: 7, startAngle: .degrees(-90), endAngle: .degrees(-270), clockwise: true)
        path.addLine(to: CGPoint(x: 88, y: 74))
        path.addLine(to: CGPoint(x: 68.8, y: 74))
        path.closeSubpath()
        return path.applying(iconGrid(rect))
    }
}

/// The dark wedge sitting in the ticket's cut.
struct TicketNotch: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in p.addLines([CGPoint(x: 42.5, y: 26), CGPoint(x: 57.5, y: 26), CGPoint(x: 50, y: 50)]); p.closeSubpath() }.applying(iconGrid(rect))
    }
}

struct JellyfinSignIn: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("jellyfinAddress") private var address = ""
    @State private var name = ""
    @State private var password = ""
    @State private var code: String?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("192.168.1.5 or media.example.com"))
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Name", text: $name).textContentType(.username).autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Password", text: $password).textContentType(.password).onSubmit(signIn)
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) }
                    else if let code { Text("Enter **\(code)** under Quick Connect in another Jellyfin app.").font(.body) }
                }
                Section {
                    Button("Use Quick Connect Instead") {
                        run { try await JellyfinAccount.quickConnect(address) { code = $0 } }
                    }
                    .disabled(address.isEmpty || work != nil)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Connect to Jellyfin")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if work != nil { ProgressView().controlSize(.small) } else { Button("Sign In", action: signIn).disabled(address.isEmpty || name.isEmpty) }
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 330)
        #endif
        .onDisappear { work?.cancel() }
    }

    private func signIn() { run { try await JellyfinAccount.signIn(address, name: name, password: password) } }

    private func run(_ ask: @escaping () async throws -> MediaServer) {
        guard work == nil, !address.isEmpty else { return }
        problem = nil; code = nil
        work = Task {
            do {
                let server = try await ask()
                guard !Task.isCancelled else { return }
                dismiss()
                Task { await LibraryStore.shared.add(server) }
            } catch is CancellationError {
            } catch { problem = error.localizedDescription }
            work = nil
        }
    }
}
