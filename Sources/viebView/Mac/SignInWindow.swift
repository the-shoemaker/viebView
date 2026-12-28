import SwiftUI
import WebKit

/// Plex's sign-in page in a window of the app's own. The system's way to show such a page goes through your browser, and some (Firefox and its relatives) don't take part: then nothing opened.
/// Nobody is signed in here yet, so another account can be added.
@MainActor @Observable final class SignInWindow: NSObject, NSWindowDelegate {
    static let shared = SignInWindow()
    enum Page: Equatable { case loading, open(URL), failed(String) }
    private(set) var page = Page.loading
    /// "Continue with Google" and the like open one more page, and close it again.
    var second: WKWebView?
    @ObservationIgnored private var window: NSWindow?

    var isOpen: Bool { window != nil }

    /// At once, before Plex has answered: a click that does nothing for two seconds looks broken.
    func show(_ new: Page) {
        page = new
        guard window == nil else { return }
        let made = NSWindow(contentViewController: NSHostingController(rootView: SignInPage()))
        made.title = L("Sign In with Plex")
        made.styleMask = [.titled, .closable, .resizable]
        made.setContentSize(NSSize(width: 500, height: 720))
        made.isReleasedWhenClosed = false
        made.delegate = self
        // In the middle of the window you're in.
        if let near = NSApp.keyWindow ?? NSApp.mainWindow {
            made.setFrameOrigin(NSPoint(x: near.frame.midX - made.frame.width / 2, y: near.frame.midY - made.frame.height / 2))
            if let screen = near.screen { made.setFrame(made.constrainFrameRect(made.frame, to: screen), display: false) }
        } else { made.center() }
        window = made
        if AppInfo.isDriven { made.orderBack(nil) } else { NSApp.activate(); made.makeKeyAndOrderFront(nil) }
    }
    func close() {
        let old = window
        window = nil; second = nil
        old?.delegate = nil; old?.close()
    }
    /// By hand, perhaps right after approving.
    func windowWillClose(_ notification: Notification) {
        window = nil; second = nil
        LibraryStore.shared.signInPageClosed()
    }
}

private struct SignInPage: View {
    private var it: SignInWindow { .shared }
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch it.page {
                case .loading: ProgressView().controlSize(.small)
                case .failed(let why):
                    VStack(spacing: 14) {
                        Text(why).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Button("Try Again") { LibraryStore.shared.beginSignIn(LibraryStore.shared.joining) }.buttonStyle(PrimaryButton())
                    }.padding(40)
                case .open(let url):
                    WebPage(url: url)
                    if let second = it.second { WebPage(url: nil, made: second).background(.background).transition(.opacity) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if case .open(let url) = it.page {
                Divider()
                HStack(spacing: 8) {
                    Text("Signing in another way? Paste the link into a private window of your browser.").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(copied ? "Copied" : "Copy Link") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        copied = true
                    }.buttonStyle(QuietButton(small: true))
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .frame(minWidth: 420, minHeight: 560)
        .animation(.smooth(duration: 0.25), value: it.second)
    }
}

private struct WebPage: NSViewRepresentable {
    let url: URL?
    var made: WKWebView?

    func makeCoordinator() -> Guide { Guide() }
    func makeNSView(context: Context) -> WKWebView {
        if let made { made.uiDelegate = context.coordinator; return made }
        let setup = WKWebViewConfiguration()
        // Forgotten when the window closes.
        setup.websiteDataStore = .nonPersistent()
        setup.preferences.javaScriptCanOpenWindowsAutomatically = true
        // As Safari calls itself, or some sign-in pages refuse.
        setup.applicationNameForUserAgent = "Version/27.0 Safari/605.1.15"
        let view = WKWebView(frame: .zero, configuration: setup)
        view.uiDelegate = context.coordinator
        // Test runs stay behind everything, and a covered page doesn't draw.
        let sees = Selector(("_setWindowOcclusionDetectionEnabled:"))
        if AppInfo.isDriven, view.responds(to: sees) { typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void; unsafeBitCast(view.method(for: sees), to: Set.self)(view, sees, false) }
        if let url { view.load(URLRequest(url: url)) }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}

    final class Guide: NSObject, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let new = WKWebView(frame: .zero, configuration: configuration)
            SignInWindow.shared.second = new
            return new
        }
        func webViewDidClose(_ webView: WKWebView) { if SignInWindow.shared.second === webView { SignInWindow.shared.second = nil } }
    }
}
