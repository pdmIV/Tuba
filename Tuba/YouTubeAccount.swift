import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security

enum AccountError: LocalizedError {
    case upgrade, disabled, setup, invalidResponse, denied, session, storage, accountMismatch, api(Int)
    var errorDescription: String? {
        switch self {
        case .upgrade: "Open Settings → YouTube account → Enable YouTube actions to grant permission."
        case .disabled: "YouTube has disabled comments for this video."
        case .setup: "Enter an iOS OAuth client ID from Google Cloud."
        case .denied: "Google didn’t grant YouTube access. Check the test users and consent screen in Google Cloud."
        case .invalidResponse: "The response didn’t match this sign-in attempt. Start again."
        case .session: "Sign in again. Check the client ID, bundle ID and Google consent settings."
        case .storage: "iOS couldn’t access the Keychain. Check the signing profile."
        case .accountMismatch: "Please authorize Google Drive using the same Google account connected to YouTube."
        case .api(403): "Check that YouTube Data API v3 is enabled and the account granted read access. The project may also be over quota."
        case .api(let code): "YouTube returned an error (\(code)). Pull down to retry."
        }
    }
}

struct GoogleAuthorization {
    static let readScope = "https://www.googleapis.com/auth/youtube.readonly"
    static let scope = "https://www.googleapis.com/auth/youtube.force-ssl"
    static let driveAppDataScope = "https://www.googleapis.com/auth/drive.appdata"
    let client: String
    let scheme: String
    let verifier: String
    let state: String
    var redirect: String { scheme + ":/oauth2redirect" }

    static func valid(_ client: String) -> Bool {
        client.count < 200 && client.range(of:#"^[0-9]+(-[A-Za-z0-9_-]+)?\.apps\.googleusercontent\.com$"#,options:.regularExpression) != nil
    }
    static func urlSafe(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    private static func random() throws -> String {
        var bytes = [UInt8](repeating:0,count:32)
        guard SecRandomCopyBytes(kSecRandomDefault,32,&bytes) == errSecSuccess else { throw AccountError.storage }
        return urlSafe(Data(bytes))
    }
    init(_ id:String) throws {
        guard Self.valid(id) else { throw AccountError.setup }
        client = id
        scheme = id.split(separator:".").reversed().joined(separator:".")
        verifier = try Self.random()
        state = try Self.random()
    }
    func startURL(includeDrive: Bool = false, incremental: Bool = false) throws -> URL {
        var parts = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!
        let digest = SHA256.hash(data:Data(verifier.utf8))
        let requestedScope = includeDrive ? "\(Self.scope) \(Self.driveAppDataScope)" : Self.scope
        var fields = ["client_id":client,"redirect_uri":redirect,"response_type":"code",
                      "scope":requestedScope,"state":state,"code_challenge_method":"S256",
                      "code_challenge":Self.urlSafe(Data(digest)),"prompt": incremental ? "consent" : "select_account consent"]
        if incremental {
            fields["include_granted_scopes"] = "true"
        }
        parts.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = parts.url else { throw AccountError.setup }
        return url
    }
    func code(from url: URL) throws -> String {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.scheme == scheme, parts.host == nil, parts.path == "/oauth2redirect",
              parts.fragment == nil, let query = parts.queryItems else { throw AccountError.invalidResponse }
        func values(_ name:String) -> [String] { query.filter { $0.name == name }.map { $0.value ?? "" } }
        guard values("state") == [state] else { throw AccountError.invalidResponse }
        guard values("error").isEmpty else { throw AccountError.denied }
        guard values("code").count == 1,let code = values("code").first,!code.isEmpty else { throw AccountError.invalidResponse }
        return code
    }
    static func form(_ fields:[String:String]) -> Data {
        let allowed = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return Data(fields.map { key,value in key + "=" + (value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "") }
            .joined(separator:"&").utf8)
    }
}

private enum RefreshKey {
    static func query(_ client:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"io.github.pdmiv.Tuba.YouTubeOAuth",
         kSecAttrAccount as String:client]
    }
    static func read(_ client:String) throws -> String? {
        var q = query(client)
        q[kSecReturnData as String] = true
        var result:CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,let data = result as? Data else { throw AccountError.storage }
        return String(data:data,encoding:.utf8)
    }
    static func write(_ value:String,client:String) throws {
        var q = query(client)
        let attributes:[String:Any] = [kSecValueData as String:Data(value.utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(q as CFDictionary,attributes as CFDictionary)
        if status == errSecItemNotFound {
            q.merge(attributes) { _,new in new }
            guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw AccountError.storage }
        } else if status != errSecSuccess { throw AccountError.storage }
    }
    static func remove(_ client:String) throws {
        let status = SecItemDelete(query(client) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountError.storage }
    }
}

private enum OAuthClientKey {
    // This public configuration can sync. The OAuth grant uses a separate device-only entry.
    private static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"io.github.pdmiv.Tuba.YouTubeOAuthClient",
         kSecAttrAccount as String:Bundle.main.bundleIdentifier ?? "io.github.pdmiv.Tuba",
         kSecAttrSynchronizable as String:true]
    }

    static func read() throws -> String? {
        var fields = query
        fields[kSecReturnData as String] = true
        var value:CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary,&value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,let data = value as? Data else { throw AccountError.storage }
        return String(data:data,encoding:.utf8)
    }

    static func write(_ client:String) throws {
        let value = [kSecValueData as String:Data(client.utf8)]
        let status = SecItemUpdate(query as CFDictionary,value as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw AccountError.storage }
        var fields = query
        fields[kSecValueData as String] = Data(client.utf8)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let added = SecItemAdd(fields as CFDictionary,nil)
        if added == errSecDuplicateItem,
           SecItemUpdate(query as CFDictionary,value as CFDictionary) == errSecSuccess { return }
        guard added == errSecSuccess else { throw AccountError.storage }
    }
}

struct ChannelPage: Decodable, Sendable {
    struct Entry: Decodable, Identifiable, Sendable {
        struct Snippet: Decodable, Sendable {
            struct Resource: Decodable, Sendable { let channelId: String? }
            let title:String
            let resourceId: Resource?
        }
        let id:String
        let snippet:Snippet
        func destination(_ collection:String) -> URL? {
            let key = snippet.resourceId?.channelId ?? id
            guard !key.isEmpty, key.range(of:"^[A-Za-z0-9_-]+$",options:.regularExpression) != nil else { return nil }
            if collection == "playlists" { return URL(string:"https://www.youtube.com/playlist?list=" + key) }
            return URL(string:"https://www.youtube.com/channel/" + key)
        }
    }
    let items:[Entry]
    let nextPageToken:String?
}

@MainActor @Observable
final class YouTubeAccount {
    let homeSession = YouTubeHomeSession()
    private struct Token: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
    }
    private(set) var client = ""
    private(set) var connected = false
    private(set) var canWrite = UserDefaults.standard.bool(forKey:"youtubeWriteGrant")
    private(set) var hasDriveScope = UserDefaults.standard.bool(forKey:"youtubeDriveGrant")
    private(set) var sessionID = UUID()
    @ObservationIgnored var onAccountChanged: (() -> Void)?
    @ObservationIgnored var historyRestore:Task<Void,Never>?
    @ObservationIgnored var historyDate:Date?
    var historyCloudAvailable:Bool?
    var imported = [WatchRecord]()
    var importedIDs = Set<String>()
    var feedID = UUID()
    var ratings = [String:VideoRating]()
    var likedVideos: [Clip] = []
    var nextLikedPage: String?
    var memberships = [String:String]()
    var pending = Set<String>()
    @ObservationIgnored private var refreshing: Task<Void,Error>?
    private(set) var busy = false
    var message: String?
    var channel: ChannelPage.Entry?
    var subscriptions: [ChannelPage.Entry] = []
    var playlists: [ChannelPage.Entry] = []
    var next: [String:String] = [:]
    @ObservationIgnored private var access: String?
    @ObservationIgnored private var expiry = Date.distantPast
    @ObservationIgnored private let network = URLSession(configuration:.ephemeral)

    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var testResponse: ((URLRequest) throws -> Data)?
    init(testResponse:@escaping (URLRequest) throws -> Data, write:Bool = true) {
        self.testResponse = testResponse
        connected = true
        canWrite = write
        access = "fixture"
        expiry = .distantFuture
    }
    #endif

    init() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey:"iosOAuthClient") ?? ""
        let grantClient = defaults.string(forKey:"youtubeGrantClient") ?? previous
        let synced = try? OAuthClientKey.read()
        if GoogleAuthorization.valid(grantClient),(try? RefreshKey.read(grantClient)) != nil {
            client = grantClient
        } else {
            client = synced ?? previous
        }
        if GoogleAuthorization.valid(previous),synced != nil || (try? OAuthClientKey.write(previous)) != nil {
            defaults.removeObject(forKey:"iosOAuthClient")
            if client == grantClient { defaults.set(grantClient,forKey:"youtubeGrantClient") }
        }
        if !client.isEmpty { connected = (try? RefreshKey.read(client)) != nil }
        if connected { scheduleHistoryRestore() }
    }
    func refreshClientID() {
        if !connected && !busy,let value = try? OAuthClientKey.read(),GoogleAuthorization.valid(value) { client = value }
    }
    private func exchange(_ fields:[String:String], preserveSessionOnGrant: Bool = false) async throws {
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!,timeoutInterval:20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = GoogleAuthorization.form(fields)
        let session = sessionID
        let (data,response) = try await network.data(for:request)
        guard sessionID == session else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse else { throw AccountError.invalidResponse }
        guard response.statusCode == 200 else {
            if response.statusCode == 400 || response.statusCode == 401 { throw AccountError.session }
            throw AccountError.api(response.statusCode)
        }
        let token = try JSONDecoder().decode(Token.self,from:data)
        let newGrant = fields["grant_type"] == "authorization_code"
        let scopes = token.scope?.split(separator:" ").map(String.init) ?? []
        let write = scopes.contains(GoogleAuthorization.scope) || (token.scope == nil && (newGrant || canWrite))
        let drive = token.scope != nil ? scopes.contains(GoogleAuthorization.driveAppDataScope) : hasDriveScope
        if !write && !scopes.contains(GoogleAuthorization.readScope) && token.scope != nil { throw AccountError.denied }
        if newGrant && !preserveSessionOnGrant {
            guard write,token.refresh_token != nil else { throw AccountError.denied }
        }
        if let value = token.refresh_token { try RefreshKey.write(value,client:client) }
        if newGrant && !preserveSessionOnGrant {
            if UserDefaults.standard.string(forKey:"legacyHistoryChannel") == nil { Self.removeLegacyImport() }
            resetSession()
        }
        UserDefaults.standard.set(client,forKey:"youtubeGrantClient")
        canWrite = write
        UserDefaults.standard.set(write,forKey:"youtubeWriteGrant")
        hasDriveScope = drive
        UserDefaults.standard.set(drive,forKey:"youtubeDriveGrant")
        access = token.access_token
        expiry = Date().addingTimeInterval(TimeInterval(token.expires_in) - 60)
        connected = true
    }
    func connect(id:String, authorize:@MainActor (URL, String) async throws -> URL) async {
        guard !busy, pending.isEmpty else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            let auth = try GoogleAuthorization(id.trimmingCharacters(in:.whitespacesAndNewlines))
            guard !connected || client == auth.client else { throw AccountError.setup }
            try OAuthClientKey.write(auth.client)
            client = auth.client
            let result = try await authorize(auth.startURL(),auth.scheme)
            let code = try auth.code(from:result)
            try await exchange(["client_id":client,"redirect_uri":auth.redirect,"code":code,
                                "code_verifier":auth.verifier,"grant_type":"authorization_code"])
            try await load()
        } catch ASWebAuthenticationSessionError.canceledLogin { return }
        catch { message = error.localizedDescription }
    }
    private func resetSession() {
        homeSession.disconnect()
        sessionID = UUID()
        UserDefaults.standard.removeObject(forKey:"youtubeHistoryOwner")
        historyRestore?.cancel()
        historyRestore = nil
        historyDate = nil
        historyCloudAvailable = nil
        imported = []
        importedIDs = []
        feedID = UUID()
        refreshing?.cancel()
        refreshing = nil
        ratings = [:]
        likedVideos = []
        nextLikedPage = nil
        memberships = [:]
        subscriptions = []; playlists = []; next = [:]; channel = nil
    }

    private func ensureToken() async throws {
        guard connected else { throw AccountError.session }
        if let refreshing { return try await refreshing.value }
        if access != nil && expiry > Date() { return }
        guard let refresh = try RefreshKey.read(client) else { throw AccountError.session }
        let session = sessionID
        let task = Task {
            try Task.checkCancellation()
            try await exchange(["client_id":client,"refresh_token":refresh,"grant_type":"refresh_token"])
        }
        refreshing = task
        defer { if sessionID == session { refreshing = nil } }
        try await task.value
    }

    func api(_ path:String, _ query:[String:String],method:String = "GET", body:Data? = nil) async throws -> Data {
        let session = sessionID
        try await ensureToken()
        try Task.checkCancellation()
        guard session == sessionID, let access, connected else { throw CancellationError() }
        guard method == "GET" || canWrite else { throw AccountError.upgrade }
        var parts = URLComponents(string:"https://www.googleapis.com/youtube/v3")!
        parts.path += "/" + path
        parts.queryItems = query.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = parts.url else { throw AccountError.invalidResponse }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        request.setValue("Bearer " + access,forHTTPHeaderField:"Authorization")
        #if DEBUG && targetEnvironment(simulator)
        if let testResponse { return try testResponse(request) }
        #endif
        let (data,response) = try await network.data(for:request)
        guard session == sessionID, connected else { throw CancellationError() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { expiry = .distantPast; throw AccountError.session }
        if status == 403 && String(decoding:data,as:UTF8.self).contains("commentsDisabled") { throw AccountError.disabled }
        guard (200...299).contains(status) else { throw AccountError.api(status) }
        return data
    }

    func fetch(_ resource:String, page:String? = nil) async throws -> ChannelPage {
        var fields = ["part":"snippet","mine":"true","maxResults":"50",
                      "fields":"nextPageToken,items(id,snippet(title))"]
        if resource == "subscriptions" {
            fields["order"] = "alphabetical"
            fields["fields"] = "nextPageToken,items(id,snippet(title,resourceId(channelId)))"
        }
        fields["pageToken"] = page
        let data = try await api(resource,fields)
        return try JSONDecoder().decode(ChannelPage.self,from:data)
    }
    /// Requests incremental authorization for `drive.appdata` on the currently connected Google account.
    /// Declining Drive access leaves YouTube authentication intact and returns false.
    @discardableResult
    func authorizeDrive(authorize: @MainActor (URL, String) async throws -> URL) async -> Bool {
        guard connected, !busy, pending.isEmpty, GoogleAuthorization.valid(client) else { return false }
        busy = true
        defer { busy = false }
        message = nil
        let previousChannelID = channel?.id
        let previousRefresh = try? RefreshKey.read(client)
        let previousAccess = access
        let previousExpiry = expiry
        let previousDrive = hasDriveScope
        do {
            let auth = try GoogleAuthorization(client)
            let result = try await authorize(auth.startURL(includeDrive: true, incremental: true), auth.scheme)
            let code = try auth.code(from: result)
            try await exchange(
                ["client_id": client, "redirect_uri": auth.redirect, "code": code,
                 "code_verifier": auth.verifier, "grant_type": "authorization_code"],
                preserveSessionOnGrant: true
            )
            // Verify incremental consent stayed on the exact same YouTube/Google account.
            if let expected = previousChannelID, !expected.isEmpty {
                let fetched = try await fetch("channels").items.first
                if let fetched, fetched.id != expected {
                    // Roll back session token to prevent cross-account contamination.
                    if let previousRefresh { try? RefreshKey.write(previousRefresh, client: client) }
                    access = previousAccess
                    expiry = previousExpiry
                    hasDriveScope = previousDrive
                    UserDefaults.standard.set(previousDrive, forKey: "youtubeDriveGrant")
                    throw AccountError.accountMismatch
                }
            }
            if !hasDriveScope {
                message = "Google Drive access wasn’t granted. YouTube continues to work normally."
                return false
            }
            onAccountChanged?()
            return true
        } catch ASWebAuthenticationSessionError.canceledLogin {
            return false
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func driveAccessToken() async throws -> String {
        guard connected else { throw CloudError.notSignedIn }
        guard hasDriveScope else { throw CloudError.driveScopeRequired }
        try await ensureToken()
        guard let access, connected else { throw CloudError.authExpired }
        return access
    }

    func markDriveScopeRevoked() {
        hasDriveScope = false
        UserDefaults.standard.set(false, forKey: "youtubeDriveGrant")
    }

    private func load() async throws {
        channel = try await fetch("channels").items.first
        UserDefaults.standard.set(channel?.id,forKey:"youtubeHistoryOwner")
        scheduleHistoryRestore()
        onAccountChanged?()
        async let savedRatings:Void = loadDislikes()
        async let savedLiked:Void = loadLiked()
        for name in ["subscriptions","playlists"] { try await readPage(name,after:nil) }
        await savedRatings
        await savedLiked
    }
    private func readPage(_ name:String, after cursor:String?) async throws {
        let result = try await fetch(name,page:cursor)
        next[name] = result.nextPageToken
        var items = cursor == nil ? [] : (name == "subscriptions" ? subscriptions : playlists)
        var seen = Set(items.map(\.id))
        items += result.items.filter { seen.insert($0.id).inserted }
        if name == "subscriptions" { subscriptions = items } else { playlists = items }
    }
    func refresh(more:String? = nil) async {
        guard !busy,connected else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            if let more,let cursor = next[more] { try await readPage(more,after:cursor) }
            else { try await load() }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
    func disconnect() async {
        guard !busy, pending.isEmpty else { return }
        busy = true
        defer { busy = false }
        message = nil
        let revoke = (try? RefreshKey.read(client)) ?? access
        do { try RefreshKey.remove(client) } catch { message = error.localizedDescription }
        Self.removeLegacyImport()
        resetSession()
        canWrite = false
        hasDriveScope = false
        UserDefaults.standard.removeObject(forKey:"youtubeWriteGrant")
        UserDefaults.standard.removeObject(forKey:"youtubeDriveGrant")
        UserDefaults.standard.removeObject(forKey:"youtubeGrantClient")
        connected = false
        access = nil
        expiry = .distantPast
        network.configuration.urlCache?.removeAllCachedResponses()
        onAccountChanged?()
        guard let revoke else { return }
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/revoke")!,timeoutInterval:10)
        request.httpMethod = "POST"
        request.httpBody = GoogleAuthorization.form(["token":revoke])
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let response = try? await network.data(for:request)
        if (response?.1 as? HTTPURLResponse)?.statusCode != 200 {
            message = "Couldn’t confirm revocation. Check Google account permissions."
        }
    }
}
