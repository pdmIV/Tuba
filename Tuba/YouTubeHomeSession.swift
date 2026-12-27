import SwiftUI
import WebKit

// WebKit owns all web credentials. No cookies, OAuth tokens or page scripts
// are imported into the app's public catalog or shared with playback.
@MainActor @Observable
final class YouTubeHomeSession {
    private static let key = "youtubeHomeWebProfile"
    private(set) var identifier: UUID?
    @ObservationIgnored private var readers: [InnerTubeHome.Surface:HomeBrowser] = [:]
    @ObservationIgnored private var historyReader: HomeBrowser?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var reportTask: Task<Void, Never>?
    @ObservationIgnored private var reportTaskID: UUID?
    @ObservationIgnored private var lastHistorySync: Date?

    init() {
        identifier = UserDefaults.standard.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    func connect(_ id: UUID) {
        disconnect()
        identifier = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.key)
    }

    func stopReading(cancelReports: Bool = false) {
        syncTask?.cancel()
        syncTask = nil
        for browser in readers.values { browser.stop() }
        readers.removeAll()
        if cancelReports {
            reportTask?.cancel()
            reportTask = nil
            historyReader?.view.stopLoading()
            historyReader = nil
        } else if reportTask == nil {
            historyReader?.view.stopLoading()
            historyReader = nil
        }
    }

    func disconnect() {
        stopReading(cancelReports: true)
        lastHistorySync = nil
        if let identifier { HomeBrowser.clear(identifier) }
        identifier = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    func syncHistoryIfNeeded(into library: Library, channel: String?, force: Bool = false) {
        guard !library.privateMode, let profile = identifier, syncTask == nil else { return }
        if !force, let lastHistorySync, Date().timeIntervalSince(lastHistorySync) < 30 { return }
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

    func reportWatchProgress(_ report: YouTubeWatchReport, channel: String?, privateMode: Bool) {
        guard !privateMode, let profile = identifier else { return }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        let previous = reportTask
        let token = UUID()
        reportTaskID = token
        reportTask = Task { [weak self] in
            await previous?.value
            defer {
                if self?.reportTaskID == token {
                    self?.reportTask = nil
                    self?.reportTaskID = nil
                }
            }
            guard let self, !Task.isCancelled, self.identifier == profile else { return }
            for attempt in 0..<2 {
                guard !Task.isCancelled, self.identifier == profile else { return }
                let browser: HomeBrowser
                if let existing = self.historyReader, existing.id == profile, existing.isReusable {
                    browser = existing
                } else {
                    self.historyReader?.stop()
                    browser = HomeBrowser(id: profile, interactive: false)
                    self.historyReader = browser
                    browser.openHome()
                }
                do {
                    try await browser.reportWatch(report, channel: expected)
                    return
                } catch {
                    if Task.isCancelled || self.identifier != profile { return }
                    if self.historyReader === browser {
                        browser.stop()
                        self.historyReader = nil
                    }
                    guard attempt == 0, InnerTubeHome.shouldRetry(error) else { return }
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
        }
    }

    func notificationInbox(channel: String?) async throws -> Data {
        guard let profile = identifier else { throw CancellationError() }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard identifier == profile else { throw CancellationError() }
            let browser: HomeBrowser
            if attempt == 0, let existing = historyReader, existing.id == profile, existing.isReusable {
                browser = existing
            } else {
                historyReader?.stop()
                browser = HomeBrowser(id: profile, interactive: false)
                historyReader = browser
                browser.openHome()
            }
            do {
                let data = try await browser.notificationsData(channel: expected)
                guard identifier == profile, historyReader === browser else { throw CancellationError() }
                return data
            } catch {
                try Task.checkCancellation()
                guard identifier == profile else { throw CancellationError() }
                lastError = error
                if historyReader === browser {
                    browser.stop()
                    historyReader = nil
                }
                guard attempt == 0, InnerTubeHome.shouldRetry(error) else { throw error }
                try await Task.sleep(for: .milliseconds(350))
            }
        }
        throw lastError ?? CatalogError.incompatible
    }

    func watchHistory(profile: UUID, channel: String?) async throws -> [RemoteWatchEntry] {
        guard identifier == profile else { throw CancellationError() }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard identifier == profile else { throw CancellationError() }
            let browser: HomeBrowser
            if attempt == 0, let existing = historyReader, existing.id == profile, existing.isReusable {
                browser = existing
            } else {
                historyReader?.stop()
                browser = HomeBrowser(id: profile, interactive: false)
                historyReader = browser
                browser.openHome()
            }
            do {
                let data = try await browser.historyData(channel: expected)
                guard identifier == profile, historyReader === browser else { throw CancellationError() }
                return try await Task.detached(priority: .utility) {
                    try YouTubeWatchHistory.parse(data)
                }.value
            } catch {
                try Task.checkCancellation()
                guard identifier == profile else { throw CancellationError() }
                lastError = error
                if historyReader === browser {
                    browser.stop()
                    historyReader = nil
                }
                guard attempt == 0, InnerTubeHome.shouldRetry(error) else { throw error }
                try await Task.sleep(for: .milliseconds(350))
            }
        }
        throw lastError ?? CatalogError.incompatible
    }

    func page(profile: UUID, channel: String?, after token: String?,
              surface: InnerTubeHome.Surface = .home) async throws -> Page {
        guard identifier == profile else { throw CancellationError() }
        let expected = channel ?? UserDefaults.standard.string(forKey: "youtubeHistoryOwner")
        if surface != .home {
            let other: InnerTubeHome.Surface = surface == .shorts ? .shortShelves : .shorts
            readers.removeValue(forKey:other)?.stop()
        }
        var lastError: Error?
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard identifier == profile else { throw CancellationError() }
            let browser: HomeBrowser
            let reused = attempt == 0 && (token != nil || surface == .shorts || surface == .shortShelves)
                && (readers[surface].map { $0.id == profile && $0.isReusable } ?? false)
            if reused, let reader = readers[surface] {
                browser = reader
            } else {
                readers[surface]?.stop()
                browser = HomeBrowser(id: profile, interactive: false)
                readers[surface] = browser
                browser.openHome()
            }
            do {
                let data = try await browser.homeData(channel: expected, after: token, shorts: surface == .shorts)
                guard identifier == profile, readers[surface] === browser else { throw CancellationError() }
                return try await Task.detached(priority: .userInitiated) {
                    try InnerTubeHome.parse(data, previous: token, surface: surface)
                }.value
            } catch {
                try Task.checkCancellation()
                guard identifier == profile else { throw CancellationError() }
                lastError = error
                if readers[surface] === browser {
                    browser.stop()
                    readers[surface] = nil
                }
                let canRetry = (surface != .shorts || reused) && attempt == 0 && InnerTubeHome.shouldRetry(error)
                guard canRetry else { throw error }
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
    let forceBrowse = shorts || Boolean(browseId);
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
        const shortsDeadline = Date.now() + 12000;
        const remainingMs = () => shorts ? (shortsDeadline - Date.now()) : 10000;
        const request = async (route, fields) => {
            const budget = remainingMs();
            if (shorts && budget <= 500) throw 'timeout';
            const path = '/youtubei/v1/' + route + '?prettyPrint=false'
                + (apiKey ? '&key=' + encodeURIComponent(String(apiKey)) : '');
            const response = await fetch(path, {
                method: 'POST', credentials: 'same-origin', redirect: 'error',
                headers, body: JSON.stringify({context, ...fields}),
                signal: AbortSignal.timeout(Math.max(1000, Math.min(10000, budget)))
            });
            if (response.status === 401 || response.status === 403) throw 'signed-out';
            if (response.status === 429 || response.status >= 500) throw 'retryable';
            if (!response.ok) throw 'unavailable';
            const result = await response.json();
            if (result?.responseContext?.mainAppWebResponseContext?.loggedOut === true) throw 'signed-out';
            if (!result || result.error) throw 'unavailable';
            return result;
        };
        try {
            if (shorts) {
                // Request the Shorts tab, without choosing a local seed. Never
                // return player responses, tracking data or stream URLs to Swift.
                const items = [];
                const add = (id, details, overlay) => {
                    if (!id || details?.isLiveContent || details?.isPrivate || details?.isMembersOnly) return;
                    items.push({reelItemRenderer: {
                        videoId: id, title: details?.title || overlay?.reelTitleText || 'YouTube Short',
                        ownerText: details?.author || '', badges: overlay?.badges
                    }});
                };
                const entryKey = channel || '';
                const fetchEntry = async () => {
                    const guide = await request('guide', {});
                    const queue = [guide];
                    while (queue.length) {
                        const node = queue.pop();
                        if (!node || typeof node !== 'object') continue;
                        const reel = node.reelWatchEndpoint;
                        if (reel && !reel.videoId && reel.params) {
                            const found = {params: reel.params, inputType: reel.inputType || 'REEL_WATCH_INPUT_TYPE_SEEDLESS'};
                            window.__tubaShortsEntry = {key: entryKey, value: found};
                            return found;
                        }
                        for (const child of Object.values(node)) {
                            if (child && typeof child === 'object') queue.push(child);
                        }
                    }
                    throw 'unavailable';
                };
                let sequenceParams = cursor;
                if (!cursor) {
                    const cached = window.__tubaShortsEntry?.key === entryKey ? window.__tubaShortsEntry.value : null;
                    let entry = cached || await fetchEntry();
                    let first;
                    try {
                        first = await request('reel/reel_item_watch', {
                            playerRequest: {videoId: ''}, params: entry.params,
                            inputType: entry.inputType
                        });
                    } catch (err) {
                        if (err === 'signed-out' || !cached) throw err;
                        delete window.__tubaShortsEntry;
                        entry = await fetchEntry();
                        first = await request('reel/reel_item_watch', {
                            playerRequest: {videoId: ''}, params: entry.params,
                            inputType: entry.inputType
                        });
                    }
                    const player = first.playerResponse;
                    if (player?.playabilityStatus?.status === 'OK') {
                        add(player.videoDetails?.videoId, player.videoDetails);
                    }
                    sequenceParams = first.sequenceContinuation;
                }
                if (sequenceParams) {
                    try {
                        const sequence = await request('reel/reel_watch_sequence', {sequenceParams});
                        for (const item of sequence.entries || []) {
                            const reel = item.command?.reelWatchEndpoint;
                            if (!reel || item.adSlotRenderer || item.isAd) continue;
                            add(reel.videoId, reel.unserializedPrefetchData?.videoDetails,
                                reel.overlay?.reelPlayerOverlayRenderer);
                        }
                        const token = sequence.continuationEndpoint?.continuationCommand?.token;
                        if (typeof token === 'string' && token) {
                            items.push({continuationItemRenderer:{continuationEndpoint:{continuationCommand:{token}}}});
                        }
                    } catch (seqError) {
                        if (seqError === 'signed-out' || !items.length) throw seqError;
                        // Keep the eligible initial Short playable and defer the sequence.
                        items.push({continuationItemRenderer:{continuationEndpoint:{continuationCommand:{token: sequenceParams}}}});
                    }
                }
                data = {contents:items};
            } else {
                data = await request('browse', cursor ? {continuation:cursor} : {browseId:browseId || 'FEwhat_to_watch'});
            }
        } catch (error) {
            if (error === 'signed-out') {
                delete window.__tubaShortsEntry;
                return error;
            }
            return error === 'unavailable' || shorts ? 'unavailable' : 'retryable';
        }
        if (!hasFeed(data)) return 'unavailable';
    }
    if (!data || data.responseContext?.mainAppWebResponseContext?.loggedOut === true) return 'signed-out';
    if (!hasFeed(data)) return document.readyState === 'complete' ? 'unavailable' : 'pending';
    return JSON.stringify({contents:data.contents, onResponseReceivedActions:data.onResponseReceivedActions,
        onResponseReceivedEndpoints:data.onResponseReceivedEndpoints, continuationContents:data.continuationContents,
        responseContext:{mainAppWebResponseContext:{loggedOut:data.responseContext?.mainAppWebResponseContext?.loggedOut}}});
    """

    private static let reportWatchScript = """
    if (!['https://www.youtube.com','https://m.youtube.com'].includes(location.origin)
        || location.pathname !== '/') return 'wrong-page';
    const cfg = window.ytcfg;
    if (!cfg?.get || cfg.get('LOGGED_IN') === undefined) return 'pending';
    if (cfg.get('LOGGED_IN') !== true) return document.readyState === 'complete' ? 'signed-out' : 'pending';
    const channel = cfg.get('CHANNEL_ID');
    if (expected && channel && expected !== channel) return 'wrong-account';
    const context = cfg.get('INNERTUBE_CONTEXT');
    if (!context?.client) return 'pending';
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
    const makeHeaders = async () => {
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
        return headers;
    };
    const normalizeStatsURL = (raw) => {
        if (!raw || typeof raw !== 'string') return null;
        try {
            const parsed = new URL(raw, location.origin);
            if (parsed.protocol !== 'https:') return null;
            if (!parsed.pathname.startsWith('/api/stats/')) return null;
            if (!['www.youtube.com','s.youtube.com','youtube.com','m.youtube.com'].includes(parsed.hostname)) return null;
            parsed.protocol = 'https:';
            parsed.host = location.host;
            return parsed;
        } catch {
            return null;
        }
    };
    const sessions = window.__tubaWatchSessions || (window.__tubaWatchSessions = {});
    const sessionKey = videoId + ':' + cpn;
    let entry = sessions[sessionKey];
    if (!entry) {
        const headers = await makeHeaders();
        const apiKey = cfg.get('INNERTUBE_API_KEY');
        const path = apiKey
            ? '/youtubei/v1/player?prettyPrint=false&key=' + encodeURIComponent(String(apiKey))
            : '/youtubei/v1/player?prettyPrint=false';
        let response;
        try {
            response = await fetch(path, {
                method: 'POST', credentials: 'same-origin', redirect: 'error',
                headers,
                body: JSON.stringify({
                    context,
                    videoId,
                    playbackContext: {
                        contentPlaybackContext: { html5Preference: 'HTML5_PREF_WANTS' }
                    }
                }),
                signal: AbortSignal.timeout(10000)
            });
        } catch {
            return 'retryable';
        }
        if (response.status === 401 || response.status === 403) return 'signed-out';
        if (response.status === 429 || response.status >= 500) return 'retryable';
        if (!response.ok) return 'unavailable';
        let data;
        try { data = await response.json(); } catch { return 'retryable'; }
        if (data?.responseContext?.mainAppWebResponseContext?.loggedOut === true) return 'signed-out';
        const tracking = data?.playbackTracking;
        const playbackBase = normalizeStatsURL(tracking?.videostatsPlaybackUrl?.baseUrl);
        const watchtimeBase = normalizeStatsURL(tracking?.videostatsWatchtimeUrl?.baseUrl);
        if (!playbackBase || !watchtimeBase) return 'unavailable';
        const apiLength = Number(data?.videoDetails?.lengthSeconds || 0);
        entry = {
            playbackURL: playbackBase.toString(),
            watchtimeURL: watchtimeBase.toString(),
            length: apiLength > 0 ? apiLength : 0,
            playbackSent: false,
            startedAt: Date.now()
        };
        const keys = Object.keys(sessions);
        if (keys.length > 20) delete sessions[keys[0]];
        sessions[sessionKey] = entry;
    }
    const totalLen = Math.max(Number(duration) || 0, entry.length || 0);
    if (!(totalLen > 0)) return 'unavailable';
    const clamp = (v) => Math.max(0, Math.min(totalLen, Number(v) || 0));
    const cmtVal = clamp(currentTime);
    const stVal = clamp(Math.min(startTime, endTime));
    const etVal = clamp(Math.max(startTime, endTime));
    const rt = Math.max(0, (Date.now() - entry.startedAt) / 1000);
    const clientName = String(context.client.clientName || 'WEB');
    const clientVersion = String(cfg.get('INNERTUBE_CLIENT_VERSION') || context.client.clientVersion || '');
    const applyCommon = (url) => {
        const p = url.searchParams;
        if (!p.get('ns')) p.set('ns', 'yt');
        if (!p.get('el')) p.set('el', 'detailpage');
        p.set('cpn', cpn);
        p.set('ver', '2');
        p.set('cmt', cmtVal.toFixed(3));
        p.set('len', totalLen.toFixed(3));
        p.set('rt', rt.toFixed(3));
        p.set('rtn', (rt + 10).toFixed(3));
        p.set('volume', '100');
        p.set('muted', '0');
        p.set('fmt', '243');
        if (!p.get('docid')) p.set('docid', videoId);
        if (clientName) p.set('c', clientName);
        if (clientVersion) p.set('cver', clientVersion);
    };
    if (!entry.playbackSent) {
        const pb = new URL(entry.playbackURL);
        applyCommon(pb);
        pb.searchParams.set('state', 'playing');
        try {
            const r = await fetch(pb.toString(), {
                method: 'GET', credentials: 'same-origin', redirect: 'error',
                signal: AbortSignal.timeout(10000)
            });
            if (r.status === 401 || r.status === 403) return 'signed-out';
            if (r.status === 429 || r.status >= 500) return 'retryable';
            if (!r.ok) return 'unavailable';
            entry.playbackSent = true;
        } catch {
            return 'retryable';
        }
    }
    const wt = new URL(entry.watchtimeURL);
    applyCommon(wt);
    wt.searchParams.set('st', stVal.toFixed(3));
    wt.searchParams.set('et', etVal.toFixed(3));
    wt.searchParams.set('state', state || 'playing');
    if (isFinal) wt.searchParams.set('final', '1');
    try {
        const r = await fetch(wt.toString(), {
            method: 'GET', credentials: 'same-origin', redirect: 'error',
            signal: AbortSignal.timeout(10000)
        });
        if (r.status === 401 || r.status === 403) return 'signed-out';
        if (r.status === 429 || r.status >= 500) return 'retryable';
        return r.ok ? 'ok' : 'unavailable';
    } catch {
        return 'retryable';
    }
    """

    private static let readNotificationsScript = """
    if (!['https://www.youtube.com','https://m.youtube.com'].includes(location.origin)
        || location.pathname !== '/') return 'wrong-page';
    const cfg = window.ytcfg;
    if (!cfg?.get || cfg.get('LOGGED_IN') === undefined) return 'pending';
    if (cfg.get('LOGGED_IN') !== true) return document.readyState === 'complete' ? 'signed-out' : 'pending';
    const channel = cfg.get('CHANNEL_ID');
    if (expected && channel && expected !== channel) return 'wrong-account';
    const context = cfg.get('INNERTUBE_CONTEXT');
    if (!context?.client) return 'pending';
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
        ? '/youtubei/v1/notification/get_notification_menu?prettyPrint=false&key=' + encodeURIComponent(String(apiKey))
        : '/youtubei/v1/notification/get_notification_menu?prettyPrint=false';
    let response;
    try {
        response = await fetch(path, {
            method: 'POST', credentials: 'same-origin', redirect: 'error',
            headers,
            body: JSON.stringify({
                context,
                notificationsMenuRequestType: 'NOTIFICATIONS_MENU_REQUEST_TYPE_INBOX'
            }),
            signal: AbortSignal.timeout(10000)
        });
    } catch {
        return 'retryable';
    }
    if (response.status === 401 || response.status === 403) return 'signed-out';
    if (response.status === 429 || response.status >= 500) return 'retryable';
    if (!response.ok) return 'unavailable';
    let data;
    try { data = await response.json(); } catch { return 'retryable'; }
    if (data?.responseContext?.mainAppWebResponseContext?.loggedOut === true) return 'signed-out';
    return JSON.stringify(data);
    """

    func notificationsData(channel: String?) async throws -> Data {
        let value = try await executePageScript(
            Self.readNotificationsScript,
            arguments: ["expected": channel ?? ""]
        )
        return Data(value.utf8)
    }

    func homeData(channel: String?, after token: String?, shorts: Bool = false) async throws -> Data {
        try await browseData(channel: channel, after: token, browseID: "", shorts: shorts)
    }

    func historyData(channel: String?) async throws -> Data {
        try await browseData(channel: channel, after: nil, browseID: "FEhistory")
    }

    func reportWatch(_ report: YouTubeWatchReport, channel: String?) async throws {
        let args: [String: Any] = [
            "expected": channel ?? "",
            "videoId": report.videoID,
            "cpn": report.cpn,
            "startTime": report.startTime,
            "endTime": report.endTime,
            "currentTime": report.currentTime,
            "duration": report.duration,
            "state": report.state.rawValue,
            "isFinal": report.isFinal
        ]
        _ = try await executePageScript(Self.reportWatchScript, arguments: args)
    }

    private func browseData(channel: String?, after token: String?, browseID: String, shorts: Bool = false) async throws -> Data {
        let value = try await executePageScript(
            Self.readHome,
            arguments: ["cursor": token ?? "", "expected": channel ?? "", "browseId": browseID, "shorts": shorts]
        )
        return Data(value.utf8)
    }

    private func executePageScript(_ script: String, arguments: [String: Any]) async throws -> String {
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
                        view.callAsyncJavaScript(script,
                                                 arguments: arguments,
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
                    return value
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
