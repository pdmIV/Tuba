import SwiftUI
import WebKit

// WebKit owns all web credentials. No cookies, OAuth tokens or page scripts
// are imported into the app's public catalog or shared with playback.
@MainActor @Observable
final class YouTubeHomeSession {
    private static let key = "youtubeHomeWebProfile"
    private(set) var identifier: UUID?
    @ObservationIgnored private var reader: HomeBrowser?

    init() {
        identifier = UserDefaults.standard.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    func connect(_ id: UUID) {
        disconnect()
        identifier = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.key)
    }

    func stopReading() {
        reader?.view.stopLoading()
        reader = nil
    }

    func disconnect() {
        stopReading()
        if let identifier { HomeBrowser.clear(identifier) }
        identifier = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    func page(profile: UUID, channel: String?, after token: String?) async throws -> Page {
        guard identifier == profile else { throw CancellationError() }
        let browser: HomeBrowser
        if let reader, token != nil {
            browser = reader
        } else {
            reader?.view.stopLoading()
            browser = HomeBrowser(id: profile, interactive: false)
            reader = browser
            browser.openHome()
        }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        let data = try await browser.homeData(channel: expected, after: token)
        guard identifier == profile, reader === browser else { throw CancellationError() }
        return try await Task.detached(priority: .userInitiated) {
            try InnerTubeHome.parse(data, previous: token)
        }.value
    }
}

@MainActor @Observable
private final class HomeBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    let id: UUID
    let interactive: Bool
    private(set) var popup: WKWebView?
    private(set) var navigationError: String?
    private(set) var verifying = false
    @ObservationIgnored private var manualLoads = [ObjectIdentifier: URL]()
    @ObservationIgnored private var reloadedURLs = [ObjectIdentifier: Set<URL>]()

    init(id: UUID = UUID(), interactive: Bool = true) {
        self.id = id
        self.interactive = interactive
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.mediaTypesRequiringUserActionForPlayback = .all
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        super.init()
        view.navigationDelegate = self
        if interactive { view.uiDelegate = self }
        view.allowsBackForwardNavigationGestures = interactive
    }

    static func clear(_ id: UUID) {
        WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                         modifiedSince: .distantPast, completionHandler: {})
    }

    func openHome() {
        closePopup()
        navigationError = nil
        let url = URL(string: "https://www.youtube.com/")!
        let key = ObjectIdentifier(view)
        reloadedURLs[key] = nil
        manualLoads[key] = url
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
    }

    func closePopup() {
        if let popup {
            let key = ObjectIdentifier(popup)
            manualLoads[key] = nil
            reloadedURLs[key] = nil
            popup.stopLoading()
        }
        popup = nil
        navigationError = nil
        verifying = HomeLogin.allows(view.url, interactive: true) && !HomeLogin.allows(view.url, interactive: false)
    }

    func stop() {
        if let popup {
            let key = ObjectIdentifier(popup)
            manualLoads[key] = nil
            reloadedURLs[key] = nil
            popup.stopLoading()
        }
        popup = nil
        let key = ObjectIdentifier(view)
        manualLoads[key] = nil
        reloadedURLs[key] = nil
        view.stopLoading()
    }

    func reloadVerification() {
        let current = popup ?? view
        guard HomeLogin.allows(current.url, interactive: true) else { return }
        navigationError = nil
        current.reload()
    }

    // Keep the initiating page alive when Google opens a verification window.
    // WebKit supplies the child configuration, including the same data store.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard interactive, webView === view, popup == nil,
              HomeLogin.allows(webView.url, interactive: true),
              HomeLogin.isBlank(action.request.url) || HomeLogin.allows(action.request.url, interactive: true) else { return nil }
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        popup = child
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popup { closePopup() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
        let url = action.request.url
        let sourceKey = ObjectIdentifier(webView)
        if let url, manualLoads[sourceKey] == url {
            manualLoads[sourceKey] = nil
            decisionHandler(.allow)
            return
        }
        let blankPopup = interactive && HomeLogin.isBlank(url) &&
            (webView === popup || (webView === view && popup == nil && action.targetFrame == nil))
        let allowed = blankPopup || HomeLogin.allows(url, interactive: interactive)
        guard allowed else {
            if interactive && webView === (popup ?? view) {
                navigationError = "Tuba blocked a redirect to \(url?.host ?? "an unsupported destination")."
            }
            decisionHandler(.cancel)
            return
        }
        if interactive, let url,
           HomeLogin.shouldReloadInWebView(from: webView.url, to: url, method: action.request.httpMethod,
                                           linkActivated: action.navigationType == .linkActivated,
                                           newWindow: action.targetFrame == nil),
           reloadedURLs[sourceKey]?.contains(url) != true {
            reloadedURLs[sourceKey, default: []].insert(url)
            let request = action.request
            let newWindow = action.targetFrame == nil
            let target = newWindow ? view : webView
            decisionHandler(.cancel)
            Task { @MainActor [weak self, weak target] in
                guard let self, let target else { return }
                if target === self.view && self.popup != nil && newWindow {
                    self.closePopup()
                }
                self.manualLoads[ObjectIdentifier(target)] = url
                target.load(request)
            }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard interactive, webView === (popup ?? view) else { return }
        navigationError = nil
        let isYouTube = HomeLogin.allows(webView.url, interactive: false)
        verifying = !isYouTube
        if isYouTube { reloadedURLs[ObjectIdentifier(webView)] = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if interactive && webView === (popup ?? view) && (error as NSError).code != NSURLErrorCancelled && navigationError == nil {
            navigationError = "The sign-in page couldn’t load. Check your connection and retry."
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if interactive && webView === (popup ?? view) && (error as NSError).code != NSURLErrorCancelled && navigationError == nil {
            navigationError = "The sign-in page couldn’t load. Check your connection and retry."
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if interactive && webView === (popup ?? view) {
            navigationError = "The sign-in page stopped. Reload it to resume verification."
        }
    }

    func verifyHome(channel: String?) async throws {
        try await HomeLogin.verify {
            let probe = HomeBrowser(id: id, interactive: false)
            defer { probe.view.stopLoading() }
            probe.openHome()
            return try await probe.homeData(channel: channel, after: nil)
        }
    }

    // YouTube embeds its initial InnerTube response in the signed-in Home page.
    // Only return feed data, never the web client's configuration or credentials.
    private static let readHome = """
    if (!['https://www.youtube.com','https://m.youtube.com'].includes(location.origin)
        || location.pathname !== '/') return 'wrong-page';
    const cfg = window.ytcfg;
    if (!cfg?.get || cfg.get('LOGGED_IN') === undefined) return 'pending';
    if (cfg.get('LOGGED_IN') !== true) return 'signed-out';
    const channel = cfg.get('CHANNEL_ID');
    if (expected && channel && expected !== channel) return 'wrong-account';
    let data = window.ytInitialData;
    if (!cursor && !data && document.readyState === 'loading') return 'pending';
    if (cursor || !data) {
        const context = cfg.get('INNERTUBE_CONTEXT');
        if (!context?.client) return 'pending';
        const body = cursor ? {context, continuation: cursor} : {context, browseId: 'FEwhat_to_watch'};
        const response = await fetch('/youtubei/v1/browse?prettyPrint=false', {
            method: 'POST', credentials: 'same-origin', redirect: 'error',
            headers: {'Content-Type':'application/json'}, body: JSON.stringify(body),
            signal: AbortSignal.timeout(8000)
        });
        if (!response.ok) return 'unavailable';
        data = await response.json();
        if (data?.responseContext?.mainAppWebResponseContext?.loggedOut !== false) return 'signed-out';
    }
    if (!data || data.responseContext?.mainAppWebResponseContext?.loggedOut === true) return 'signed-out';
    return JSON.stringify({contents:data.contents, onResponseReceivedActions:data.onResponseReceivedActions,
        onResponseReceivedEndpoints:data.onResponseReceivedEndpoints, continuationContents:data.continuationContents,
        responseContext:{mainAppWebResponseContext:{loggedOut:data.responseContext?.mainAppWebResponseContext?.loggedOut}}});
    """

    func homeData(channel: String?, after token: String?) async throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if view.url?.path == "/" && (!view.isLoading || view.estimatedProgress >= 0.5) {
                let value: String = try await withCheckedThrowingContinuation { continuation in
                    view.callAsyncJavaScript(Self.readHome, arguments: ["cursor": token ?? "", "expected": channel ?? ""],
                                             in: nil, in: .page) { result in
                        continuation.resume(with: result.map { $0 as? String ?? "unavailable" })
                    }
                }
                switch value {
                case "pending": break
                case "wrong-account": throw HomeConnectionError.wrongAccount
                case "signed-out", "wrong-page": throw HomeConnectionError.signIn
                case "": throw CatalogError.incompatible
                case "unavailable": throw CatalogError.incompatible
                default: return Data(value.utf8)
                }
            } else if view.url != nil && !view.isLoading { throw HomeConnectionError.signIn }
            try await Task.sleep(for: .milliseconds(180))
        }
        throw URLError(.timedOut)
    }
}

private struct HomeLoginPage: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct HomeConnectionSheet: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var browser = HomeBrowser()
    @State private var checking = false
    @State private var error: String?
    @State private var saved = false
    @State private var openingSession: UUID?
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text(browser.verifying
                     ? "Finish Google’s verification. If you already approved it on another device, tap Reload verification or return to YouTube Home, then tap Connect."
                     : "Sign in to YouTube as \(account.channel?.snippet.title ?? "the channel connected to Tuba"). Return to YouTube Home, then tap Connect.")
                    .font(.footnote).padding(.horizontal)
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                if let navigationError = browser.navigationError, navigationError != error {
                    Text(navigationError).font(.footnote).foregroundStyle(.red).padding(.horizontal)
                }
                ZStack {
                    HomeLoginPage(view: browser.view)
                    if let popup = browser.popup {
                        HomeLoginPage(view: popup)
                    }
                }
            }
            .navigationTitle("Connect YouTube Home").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { checking = true }.disabled(checking || !account.connected)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("YouTube Home") { error = nil; browser.openHome() }
                    if browser.verifying {
                        Button("Reload verification") { error = nil; browser.reloadVerification() }
                    }
                    if browser.popup != nil {
                        Button("Close window") { error = nil; browser.closePopup() }
                    }
                }
            }
            .task(id: checking) {
                guard checking else { return }
                guard let session = openingSession, account.sessionID == session else { dismiss(); return }
                error = nil
                defer { checking = false }
                do {
                    try await browser.verifyHome(channel: account.channel?.id)
                    guard !Task.isCancelled, account.connected, account.sessionID == session else { return }
                    account.homeSession.connect(browser.id)
                    saved = true
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
            .onAppear {
                openingSession = account.sessionID
                if !loaded {
                    loaded = true
                    browser.openHome()
                }
            }
            .onChange(of: account.sessionID) { _, _ in dismiss() }
            .onDisappear {
                browser.stop()
                if !saved { HomeBrowser.clear(browser.id) }
            }
        }
    }
}
