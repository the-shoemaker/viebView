import SwiftUI
import WebKit

/// What gets the app past whatever stands in front of Seerr (Cloudflare Access, Authelia, Authentik, a password on the web server):
/// the browser's cookies and how it named itself, which some passes are tied to, or a service token. Kept on this device only,
/// and only ever shown at the one address it's for.
struct SeerrPass: Codable, Equatable, Sendable {
    /// "https://seerr.example.com:443"
    var origin: String
    var cookies: [String: String] = [:]
    var agent: String?
    /// The web server's own name and password.
    var authorization: String?
    var tokenID: String?
    var tokenSecret: String?

    static func origin(_ url: URL?) -> String? {
        guard let scheme = url?.scheme?.lowercased(), let host = url?.host?.lowercased() else { return nil }
        return "\(scheme)://\(host):\(url?.port ?? (scheme == "https" ? 443 : 80))"
    }

    func sign(_ request: inout URLRequest) {
        if let agent { request.setValue(agent, forHTTPHeaderField: "User-Agent") }
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        if let tokenID, let tokenSecret {
            request.setValue(tokenID, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(tokenSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        guard !cookies.isEmpty else { return }
        // Seerr's own sign-in may be a cookie too: that one stays.
        let own = request.value(forHTTPHeaderField: "Cookie").map { [$0] } ?? []
        request.setValue((own + cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: "; "), forHTTPHeaderField: "Cookie")
    }
}

/// A small browser at Seerr's address, for whatever is in front of it. It's done as soon as Seerr itself answers the app with what the
/// browser was given: asked for, not guessed from the page, so it's all the same whose sign-in page it is, and where Seerr has moved to.
@MainActor @Observable final class GateBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable { case signing, through }
    /// The way in, and the address where Seerr answered: the one it began at, or where that one led.
    struct Way: Sendable { var pass: SeerrPass; var address: String }
    struct Question: Identifiable { let id = UUID(); let host: String; let again: Bool }

    private(set) var phase = Phase.signing
    private(set) var progress = 0.0
    /// Where the page is now: worth seeing before typing a password there.
    private(set) var host: String
    private(set) var failure: String?
    /// "Continue with Google" and the like open one more page, and close it again.
    private(set) var second: WKWebView?
    /// The web server itself asks for a name and password.
    private(set) var question: Question?

    @ObservationIgnored let view: WKWebView
    @ObservationIgnored private let address: URL
    @ObservationIgnored private let quiet: Bool
    @ObservationIgnored private var ended: ((Way?) -> Void)?
    @ObservationIgnored private var answer: CheckedContinuation<URLCredential?, Never>?
    /// WebKit remembers what was typed for as long as the app runs, and doesn't ask again.
    private static var typed: [String: String] = [:]
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    @ObservationIgnored private var resting: Task<Void, Never>?

    /// Kept between times, so the next sign-in may take one click, or none.
    static let store: WKWebsiteDataStore = AppInfo.isDemo ? .nonPersistent() : .default()
    static func forget() { Task { await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) } }

    /// `quiet`: nobody sees it. It gives up at the first page that wants something typed.
    init(_ address: URL, quiet: Bool = false, ended: @escaping (Way?) -> Void) {
        self.address = address; self.quiet = quiet; self.ended = ended
        host = address.host ?? ""
        let setup = WKWebViewConfiguration()
        setup.websiteDataStore = Self.store
        setup.preferences.javaScriptCanOpenWindowsAutomatically = true
        // As Safari calls itself, or some sign-in pages refuse.
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        setup.applicationNameForUserAgent = "Version/\(version.majorVersion).\(version.minorVersion) Safari/605.1.15"
        #else
        setup.applicationNameForUserAgent = "Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1"
        #endif
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 500, height: 700), configuration: setup)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        #if os(macOS)
        // Test runs stay behind everything, and a covered page doesn't draw.
        let sees = Selector(("_setWindowOcclusionDetectionEnabled:"))
        if AppInfo.isDriven, view.responds(to: sees) { typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void; unsafeBitCast(view.method(for: sees), to: Set.self)(view, sees, false) }
        #endif
        watches = [
            view.observe(\.estimatedProgress) { [weak self] _, _ in Task { @MainActor in self?.moved() } },
            // Some pages go on without loading anew.
            view.observe(\.url) { [weak self] _, _ in Task { @MainActor in self?.moved(); await self?.look() } },
        ]
        load()
    }

    func load() { failure = nil; view.load(URLRequest(url: address)) }
    /// Closed, whether it got through or not.
    func stop() {
        watches = []; resting?.cancel()
        reply(nil)
        view.stopLoading(); second?.stopLoading(); second = nil
        let last = ended; ended = nil
        last?(nil)
    }

    private func moved() {
        progress = view.estimatedProgress
        host = (second?.url ?? view.url)?.host ?? address.host ?? ""
    }

    /// Is it Seerr that answers where the page is now, asked by the app with what this page has been given? A sign-in page doesn't.
    private func look() async {
        guard phase == .signing, let here = view.url, let origin = SeerrPass.origin(here), let host = here.host?.lowercased() else { return }
        let agent = (try? await view.evaluateJavaScript("navigator.userAgent")) as? String
        var pass = SeerrPass(origin: origin, agent: agent, authorization: Self.typed[origin])
        for cookie in await Self.store.httpCookieStore.allCookies() {
            let domain = (cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain).lowercased()
            guard host == domain || host.hasSuffix("." + domain), !cookie.isSecure || here.scheme == "https" else { continue }
            // Seerr's own: the app has a sign-in of its own there.
            if cookie.name != "connect.sid" { pass.cookies[cookie.name] = cookie.value }
        }
        // The same place at the address the page ended up at: with "https", with "www.", or under a new name.
        var place = URLComponents(url: address, resolvingAgainstBaseURL: false)
        place?.scheme = here.scheme; place?.host = here.host; place?.port = here.port
        guard let found = place?.string.map(Seerr.tidy), await Seerr.answers(found, pass), phase == .signing, ended != nil else { return }
        phase = .through
        resting?.cancel()
        let last = ended; ended = nil
        last?(Way(pass: pass, address: found))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { resting?.cancel(); failure = nil }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        moved()
        resting?.cancel()
        resting = Task {
            await look()
            // Unseen, and a page that stays: it wants something from you.
            guard quiet, !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { stop() }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failed(error) }
    private func failed(_ error: any Error) {
        // Only gone on to another page.
        let code = (error as NSError).code
        guard code != NSURLErrorCancelled, code != 102, phase == .signing else { return }
        if quiet { stop() } else { failure = error.localizedDescription }
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard !quiet, [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodDefault].contains(space.authenticationMethod) else { return (.performDefaultHandling, nil) }
        reply(nil)
        question = Question(host: space.host, again: challenge.previousFailureCount > 0)
        let typed = await withCheckedContinuation { answer = $0 }
        guard let typed else { return (.cancelAuthenticationChallenge, nil) }
        let plain = space.port == 0 ? nil : URL(string: "\(space.protocol ?? "https")://\(space.host):\(space.port)")
        if let origin = SeerrPass.origin(plain ?? webView.url) { Self.typed[origin] = "Basic " + Data("\(typed.user ?? ""):\(typed.password ?? "")".utf8).base64EncodedString() }
        return (.useCredential, typed)
    }
    func reply(_ credential: URLCredential?) {
        question = nil
        let waiting = answer; answer = nil
        waiting?.resume(returning: credential)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard !quiet else { return nil }
        let new = WKWebView(frame: .zero, configuration: configuration)
        new.navigationDelegate = self; new.uiDelegate = self
        second = new
        return new
    }
    func webViewDidClose(_ webView: WKWebView) { if webView === second { closeSecond() } }
    func closeSecond() { second = nil; moved(); Task { await look() } }

    /// The pass has run out, but the sign-in page may still know you: then going there and back is all it takes, and nobody needs to see it.
    static func renew(_ address: URL) async -> Way? {
        var browser: GateBrowser?
        let pass = await withCheckedContinuation { done in
            let made = GateBrowser(address, quiet: true) { done.resume(returning: $0) }
            browser = made
            Task { [weak made] in try? await Task.sleep(for: .seconds(12)); made?.stop() }
        }
        withExtendedLifetime(browser) {}
        return pass
    }
}

/// The browser as a sheet, over the settings or the Requests page.
struct SeerrGate: View {
    let address: String
    /// Past it, with the pass already kept: where Seerr answered.
    let through: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var browser: GateBrowser?
    @State private var name = ""
    @State private var password = ""

    var body: some View {
        frame
            .task {
                guard browser == nil, let url = URL(string: address) else { return }
                browser = GateBrowser(url) { way in
                    guard let way else { return }
                    Haptics.tap()
                    Task {
                        // Long enough to read that it worked. What opened this goes away once it's taken: only after the sheet.
                        try? await Task.sleep(for: .seconds(0.8)); dismiss()
                        try? await Task.sleep(for: .seconds(0.35))
                        Seerr.shared.signedIn(way, from: address); through(way.address)
                    }
                }
            }
            .onDisappear { browser?.stop() }
            .alert(browser?.question?.again == true ? "Name or Password Is Wrong" : "Sign In", isPresented: Binding(get: { browser?.question != nil }, set: { if !$0 { browser?.reply(nil) } })) {
                TextField("Name", text: $name).textContentType(.username)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("Password", text: $password).textContentType(.password)
                Button("Sign In") { browser?.reply(URLCredential(user: name, password: password, persistence: .forSession)); password = "" }
                Button("Cancel", role: .cancel) { browser?.reply(nil) }
            } message: { Text(browser?.question.map { "\($0.host) asks for a name and password." } ?? "The server asks for a name and password.") }
    }

    private var host: String { browser?.host ?? URL(string: address)?.host ?? address }

    @ViewBuilder private var frame: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign In to Reach Seerr").font(.headline)
                    Text(host).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).contentTransition(.opacity).animation(.smooth(duration: 0.2), value: host)
                }
                Spacer(minLength: 12)
                Button { browser?.load() } label: { Image(systemName: "arrow.clockwise").accessibilityLabel("Load Again") }.buttonStyle(QuietButton(small: true)).tip(L("Load the page again"))
                Button("Cancel") { dismiss() }.buttonStyle(QuietButton(small: true)).keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider().overlay(alignment: .top) { line }
            page
        }
        .frame(width: 540, height: 680)
        #else
        NavigationStack {
            page
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) { line }
                .navigationTitle(host)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("Load Again", systemImage: "arrow.clockwise") { browser?.load() } }
                }
        }
        .interactiveDismissDisabled()
        #endif
    }

    private var line: some View {
        let progress = browser?.progress ?? 0
        return GeometryReader { space in
            Rectangle().fill(.tint).frame(width: space.size.width * progress)
        }
        .frame(height: 2)
        .opacity(progress > 0 && progress < 1 ? 1 : 0)
        .animation(.smooth(duration: 0.25), value: progress)
        .accessibilityHidden(true)
    }

    private var page: some View {
        ZStack {
            if let browser {
                GatePage(view: browser.view)
                if let second = browser.second { GatePage(view: second).id(ObjectIdentifier(second)).background(.background).transition(.opacity) }
                if let failure = browser.failure {
                    VStack(spacing: 14) {
                        Text(failure).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Button("Try Again") { browser.load() }.buttonStyle(PrimaryButton())
                    }
                    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if browser?.phase == .through {
                Label("You’re through", systemImage: "checkmark.circle.fill").font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 26).transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if browser?.second != nil { Button("Back to the First Page") { browser?.closeSecond() }.buttonStyle(QuietButton(small: true)).padding(14) }
        }
        .animation(.smooth(duration: 0.25), value: browser?.phase)
        .animation(.smooth(duration: 0.25), value: browser?.second)
    }
}

#if os(macOS)
private struct GatePage: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct GatePage: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif

/// "A sign-in page is in front of Seerr", with the button that opens it.
struct SeerrGateNotice: View {
    let address: String
    /// The first time, while linking, or again, because the pass ran out.
    var again = false
    let through: (String) -> Void
    @State private var opens = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.system(size: 20)).foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(again ? "Sign In to Reach Seerr Again" : "A Sign-In Page Is in Front of Seerr").font(.system(size: 13.5, weight: .semibold))
                Text(again ? "The pass for the page in front of it has run out." : "Cloudflare or something like it. Sign in there once, and viebView keeps the pass.")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Sign In…") { opens = true }.buttonStyle(PrimaryButton()).fixedSize()
        }
        .sheet(isPresented: $opens) { SeerrGate(address: address, through: through) }
        .onChange(of: Seerr.shared.opensGate) { _, on in if on { Seerr.shared.opensGate = false; opens = true } }
    }
}

extension GateBrowser {
    /// Test runs: goes there and presses the link that lets you in.
    static func press(_ address: String?) async {
        guard let address, let url = URL(string: address) else { print("GATE no address"); return }
        var browser: GateBrowser?
        let way = await withCheckedContinuation { (done: CheckedContinuation<Way?, Never>) in
            let made = GateBrowser(url) { done.resume(returning: $0) }
            browser = made
            Task {
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard made.phase == .signing else { return }
                    if let title = (try? await made.view.evaluateJavaScript("document.title")) as? String, (try? await made.view.evaluateJavaScript("document.getElementById('go') != null")) as? Bool == true {
                        print("GATE page", title, "at", made.host)
                        _ = try? await made.view.evaluateJavaScript("document.getElementById('go').click()")
                    }
                }
                made.stop()
            }
        }
        withExtendedLifetime(browser) {}
        print("GATE through", way != nil, "at", way?.address ?? "-", "cookies", way?.pass.cookies.keys.sorted() ?? [])
        if let way { Seerr.shared.signedIn(way, from: address) }
    }
}
