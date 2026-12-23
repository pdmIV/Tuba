import SwiftUI
import WebKit

// WebKit owns all web credentials. No cookies, OAuth tokens or page scripts
// are imported into the app's public catalog or shared with playback.
@MainActor @Observable
final class YouTubeHomeSession {
    private static let key = "youtubeHomeWebProfile"
    private(set) var identifier: UUID?
    @ObservationIgnored private var reader: HomeBrowser?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var lastHistorySync: Date?

    init() {
        identifier = UserDefaults.standard.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    func connect(_ id: UUID) {
        disconnect()
        identifier = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.key)
    }

    func stopReading() {
        syncTask?.cancel()
        syncTask = nil
        reader?.view.stopLoading()
        reader = nil
    }

    func disconnect() {
        stopReading()
        lastHistorySync = nil
        if let identifier { HomeBrowser.clear(identifier) }
        identifier = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    func syncHistoryIfNeeded(into library: Library, channel: String?, force: Bool = false) {
        guard !library.privateMode, let profile = identifier, syncTask == nil else { return }
        if !force, let lastHistorySync, Date().timeIntervalSince(lastHistorySync) < 180 { return }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        syncTask = Task { [weak self, weak library] in
            defer { self?.syncTask = nil }
            guard let self, let library else { return }
            do {
                let entries = try await self.watchHistory(profile: profile, channel: expected)
                guard !Task.isCancelled, self.identifier == profile, !library.privateMode else { return }
                self.lastHistorySync = Date()
                var updated = library.data
                if updated.mergeRemoteHistory(entries) {
                    library.data = updated
                }
            } catch {
                // Best-effort background sync; never interrupt playback or Home browsing.
            }
        }
    }

    func watchHistory(profile: UUID, channel: String?) async throws -> [RemoteWatchEntry] {
        guard identifier == profile else { throw CancellationError() }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard identifier == profile else { throw CancellationError() }
            let browser: HomeBrowser
            if attempt == 0, let reader, reader.id == profile, reader.isReusable {
                browser = reader
            } else {
                reader?.stop()
                browser = HomeBrowser(id: profile, interactive: false)
                reader = browser
                browser.openHome()
            }
            do {
                let data = try await browser.historyData(channel: expected)
                guard identifier == profile, reader === browser else { throw CancellationError() }
                return try await Task.detached(priority: .utility) {
                    try YouTubeWatchHistory.parse(data)
                }.value
            } catch {
                try Task.checkCancellation()
                guard identifier == profile else { throw CancellationError() }
                lastError = error
                if reader === browser {
                    browser.stop()
                    reader = nil
                }
                guard attempt == 0, InnerTubeHome.shouldRetry(error) else { throw error }
                try await Task.sleep(for: .milliseconds(350))
            }
        }
        throw lastError ?? CatalogError.incompatible
    }

    func page(profile: UUID, channel: String?, after token: String?) async throws -> Page {
        guard identifier == profile else { throw CancellationError() }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard identifier == profile else { throw CancellationError() }
            let browser: HomeBrowser
            if attempt == 0, token != nil, let reader, reader.id == profile, reader.isReusable {
                browser = reader
            } else {
                reader?.stop()
                browser = HomeBrowser(id: profile, interactive: false)
                reader = browser
                browser.openHome()
            }
            do {
                let data = try await browser.homeData(channel: expected, after: token)
                guard identifier == profile, reader === browser else { throw CancellationError() }
                return try await Task.detached(priority: .userInitiated) {
                    try InnerTubeHome.parse(data, previous: token)
                }.value
            } catch {
                try Task.checkCancellation()
                guard identifier == profile else { throw CancellationError() }
                lastError = error
                if reader === browser {
                    browser.stop()
                    reader = nil
                }
                guard attempt == 0, InnerTubeHome.shouldRetry(error) else { throw error }
                try await Task.sleep(for: .milliseconds(350))
            }
        }
        throw lastError ?? CatalogError.incompatible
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
    @ObservationIgnored private var provisionalFailure: Error?
    @ObservationIgnored private var processTerminated = false

    var isReusable: Bool {
        !processTerminated && provisionalFailure == nil && view.url?.path == "/"
    }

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
        provisionalFailure = nil
        processTerminated = false
        let url = URL(string: "https://www.youtube.com/")!
        let key = ObjectIdentifier(view)
        reloadedURLs[key] = nil
        manualLoads[key] = url
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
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
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        if !interactive && webView === view {
            provisionalFailure = error
        } else if interactive && webView === (popup ?? view) && navigationError == nil {
            navigationError = "The sign-in page couldn’t load. Check your connection and retry."
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        if !interactive && webView === view {
            provisionalFailure = error
        } else if interactive && webView === (popup ?? view) && navigationError == nil {
            navigationError = "The sign-in page couldn’t load. Check your connection and retry."
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if !interactive && webView === view {
            processTerminated = true
        } else if interactive && webView === (popup ?? view) {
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
    // Auth headers (SAPISIDHASH) are computed strictly inside WebKit so cookies
    // never leave the browser. Only return feed data, never credentials or config.
    private static let readHome = """
    if (!['https://www.youtube.com','https://m.youtube.com'].includes(location.origin)
        || location.pathname !== '/') return 'wrong-page';
    const cfg = window.ytcfg;
    if (!cfg?.get || cfg.get('LOGGED_IN') === undefined) return 'pending';
    if (cfg.get('LOGGED_IN') !== true) return document.readyState === 'complete' ? 'signed-out' : 'pending';
    const channel = cfg.get('CHANNEL_ID');
    if (expected && channel && expected !== channel) return 'wrong-account';
    const hasFeed = (payload) => Boolean(
        payload && (payload.contents || payload.onResponseReceivedActions
            || payload.onResponseReceivedEndpoints || payload.continuationContents)
    );
    const getCookie = (name) => {
        const prefix = name + '=';
        for (const part of document.cookie.split(';')) {
            const item = part.trim();
            if (item.startsWith(prefix)) {
                try { return decodeURIComponent(item.slice(prefix.length)); }
                catch { return item.slice(prefix.length); }
            }
        }
        return '';
    };
    const makeAuth = async (origin) => {
        const sapisid = getCookie('SAPISID') || getCookie('__Secure-3PAPISID') || getCookie('__Secure-1PAPISID');
        if (!sapisid || !crypto?.subtle) return null;
        const ts = Math.floor(Date.now() / 1000);
        const sign = async (value) => {
            const buf = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(`${ts} ${value} ${origin}`));
            const hex = Array.from(new Uint8Array(buf), b => b.toString(16).padStart(2, '0')).join('');
            return `${ts}_${hex}`;
        };
        const parts = [`SAPISIDHASH ${await sign(sapisid)}`];
        const s1 = getCookie('__Secure-1PAPISID');
        if (s1) parts.push(`SAPISID1PHASH ${await sign(s1)}`);
        const s3 = getCookie('__Secure-3PAPISID');
        if (s3) parts.push(`SAPISID3PHASH ${await sign(s3)}`);
        return parts.join(' ');
    };
    let forceBrowse = Boolean(browseId);
    let data = forceBrowse ? null : window.ytInitialData;
    if (!cursor && !forceBrowse && !hasFeed(data) && document.readyState !== 'complete') return 'pending';
    if (cursor || forceBrowse || !hasFeed(data)) {
        const context = cfg.get('INNERTUBE_CONTEXT');
        if (!context?.client) return 'pending';
        const headers = { 'Content-Type': 'application/json', 'X-Origin': location.origin };
        const clientName = cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME');
        if (clientName !== undefined && clientName !== null && clientName !== '') {
            headers['X-YouTube-Client-Name'] = String(clientName);
        }
        const clientVersion = cfg.get('INNERTUBE_CLIENT_VERSION') || context.client.clientVersion;
        if (clientVersion) headers['X-YouTube-Client-Version'] = String(clientVersion);
        const visitor = cfg.get('VISITOR_DATA') || context.client.visitorData;
        if (visitor) headers['X-Goog-Visitor-Id'] = String(visitor);
        const authUser = cfg.get('SESSION_INDEX');
        headers['X-Goog-AuthUser'] = (authUser !== undefined && authUser !== null && authUser !== '') ? String(authUser) : '0';
        const delegated = cfg.get('DELEGATED_SESSION_ID');
        if (delegated) headers['X-Goog-PageId'] = String(delegated);
        const auth = await makeAuth(location.origin);
        if (auth) headers['Authorization'] = auth;
        const apiKey = cfg.get('INNERTUBE_API_KEY');
        const path = apiKey
            ? '/youtubei/v1/browse?prettyPrint=false&key=' + encodeURIComponent(String(apiKey))
            : '/youtubei/v1/browse?prettyPrint=false';
        const body = cursor ? {context, continuation: cursor} : {context, browseId: browseId || 'FEwhat_to_watch'};
        let response;
        try {
            response = await fetch(path, {
                method: 'POST', credentials: 'same-origin', redirect: 'error',
                headers, body: JSON.stringify(body),
                signal: AbortSignal.timeout(10000)
            });
        } catch {
            return 'retryable';
        }
        if (response.status === 401 || response.status === 403) return 'signed-out';
        if (response.status === 429 || response.status >= 500) return 'retryable';
        if (!response.ok) return 'unavailable';
        try { data = await response.json(); } catch { return 'retryable'; }
        if (data?.error) return 'unavailable';
        if (data?.responseContext?.mainAppWebResponseContext?.loggedOut === true) return 'signed-out';
        if (!hasFeed(data)) return 'unavailable';
    }
    if (!data || data.responseContext?.mainAppWebResponseContext?.loggedOut === true) return 'signed-out';
    if (!hasFeed(data)) return document.readyState === 'complete' ? 'unavailable' : 'pending';
    return JSON.stringify({contents:data.contents, onResponseReceivedActions:data.onResponseReceivedActions,
        onResponseReceivedEndpoints:data.onResponseReceivedEndpoints, continuationContents:data.continuationContents,
        responseContext:{mainAppWebResponseContext:{loggedOut:data.responseContext?.mainAppWebResponseContext?.loggedOut}}});
    """

    func homeData(channel: String?, after token: String?) async throws -> Data {
        try await browseData(channel: channel, after: token, browseID: "")
    }

    func historyData(channel: String?) async throws -> Data {
        try await browseData(channel: channel, after: nil, browseID: "FEhistory")
    }

    private func browseData(channel: String?, after token: String?, browseID: String) async throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: .seconds(16))
        var signedOutCount = 0
        var wrongPageCount = 0
        var transientErrors = 0
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if processTerminated {
                throw URLError(.networkConnectionLost)
            }
            if let failure = provisionalFailure {
                throw failure
            }
            if view.url?.path == "/" && (!view.isLoading || view.estimatedProgress >= 0.5) {
                let value: String
                do {
                    value = try await withCheckedThrowingContinuation { continuation in
                        view.callAsyncJavaScript(Self.readHome,
                                                 arguments: ["cursor": token ?? "", "expected": channel ?? "", "browseId": browseID],
                                                 in: nil, in: .page) { result in
                            continuation.resume(with: result.map { $0 as? String ?? "unavailable" })
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    transientErrors += 1
                    if transientErrors >= 3 { throw error }
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                transientErrors = 0
                switch value {
                case "pending", "retryable":
                    signedOutCount = 0
                    wrongPageCount = 0
                case "wrong-account":
                    throw HomeConnectionError.wrongAccount
                case "signed-out":
                    wrongPageCount = 0
                    if !view.isLoading {
                        signedOutCount += 1
                        if signedOutCount >= 3 { throw HomeConnectionError.signIn }
                    }
                case "wrong-page":
                    signedOutCount = 0
                    if !view.isLoading {
                        wrongPageCount += 1
                        if wrongPageCount >= 3 { throw HomeConnectionError.signIn }
                    }
                case "", "unavailable":
                    throw CatalogError.incompatible
                default:
                    return Data(value.utf8)
                }
            } else if view.url != nil && !view.isLoading {
                wrongPageCount += 1
                if wrongPageCount >= 3 { throw HomeConnectionError.signIn }
            }
            try await Task.sleep(for: .milliseconds(200))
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
    @Environment(Library.self) private var library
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
                    account.homeSession.syncHistoryIfNeeded(into: library, channel: account.channel?.id, force: true)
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
