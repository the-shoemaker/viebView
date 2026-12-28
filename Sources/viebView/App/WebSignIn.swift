import AuthenticationServices

/// Plex's sign-in page inside the app. Approval arrives by asking plex.tv, the page only has to close again.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebSignIn()
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL) {
        let new = ASWebAuthenticationSession(url: url, callbackURLScheme: "glassfin") { [weak self] _, error in
            Task { @MainActor in
                // Closed by hand, not by us.
                if self?.session != nil, (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { LibraryStore.shared.signInPageClosed() }
                self?.session = nil
            }
        }
        new.presentationContextProvider = self
        // Without the browser's cookies: someone already signed in there never gets to the page that approves this app, and a second
        // account would be the first one again.
        new.prefersEphemeralWebBrowserSession = true
        session = new
        new.start()
    }

    func close() {
        let old = session
        session = nil
        old?.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(iOS)
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        #else
        NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        #endif
    }
}
