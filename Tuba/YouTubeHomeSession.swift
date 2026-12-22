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

@MainActor
private final class HomeBrowser: NSObject, WKNavigationDelegate {
    let view: WKWebView
    let id: UUID
    let interactive: Bool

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
        view.allowsBackForwardNavigationGestures = interactive
    }

    static func clear(_ id: UUID) {
        WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                         modifiedSince: .distantPast, completionHandler: {})
    }

    func openHome() {
        view.load(URLRequest(url: URL(string: "https://www.youtube.com/")!,
                             cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true else { decisionHandler(.allow); return }
        let url = action.request.url
        let host = url?.host?.lowercased() ?? ""
        let youtube = ["www.youtube.com","m.youtube.com","youtube.com"].contains(host)
        let login = ["accounts.google.com","accounts.youtube.com","consent.youtube.com","consent.google.com"].contains(host)
        let allowed = url?.scheme == "https" && (url?.port ?? 443) == 443 && (youtube || (interactive && login))
        decisionHandler(allowed ? .allow : .cancel)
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
                case "unavailable": throw CatalogError.incompatible
                default: return Data(value.utf8)
                }
            } else if view.url != nil && !view.isLoading { throw HomeConnectionError.signIn }
            try await Task.sleep(for: .milliseconds(180))
        }
        throw URLError(.timedOut)
    }
}

private enum HomeConnectionError: LocalizedError {
    case wrongAccount, signIn
    var errorDescription: String? {
        switch self {
        case .wrongAccount: "Switch to the channel connected to Tuba, then open YouTube Home."
        case .signIn: "Sign in on YouTube and return to its Home page before connecting."
        }
    }
}

private struct HomeLoginPage: UIViewRepresentable {
    let browser: HomeBrowser
    func makeUIView(context: Context) -> WKWebView {
        browser.openHome()
        return browser.view
    }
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text("Sign in to YouTube as \(account.channel?.snippet.title ?? "the channel connected to Tuba"). Return to YouTube Home, then tap Connect.")
                    .font(.footnote).padding(.horizontal)
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                HomeLoginPage(browser: browser)
            }
            .navigationTitle("Connect YouTube Home").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { checking = true }.disabled(checking || !account.connected)
                }
                ToolbarItem(placement: .bottomBar) { Button("YouTube Home") { browser.openHome() } }
            }
            .task(id: checking) {
                guard checking else { return }
                guard let session = openingSession, account.sessionID == session else { dismiss(); return }
                defer { checking = false }
                do {
                    let data = try await browser.homeData(channel: account.channel?.id, after: nil)
                    let page = try InnerTubeHome.parse(data, previous: nil)
                    guard !page.clips.isEmpty else { throw CatalogError.noResults }
                    guard !Task.isCancelled, account.connected, account.sessionID == session else { return }
                    account.homeSession.connect(browser.id)
                    saved = true
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
            .onAppear { openingSession = account.sessionID }
            .onChange(of: account.sessionID) { _, _ in dismiss() }
            .onDisappear {
                browser.view.stopLoading()
                if !saved { HomeBrowser.clear(browser.id) }
            }
        }
    }
}
