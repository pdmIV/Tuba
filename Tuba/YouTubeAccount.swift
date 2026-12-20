import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import Security

enum AccountError: LocalizedError {
    case setup, invalidResponse, denied, session, storage, api(Int)
    var errorDescription: String? {
        switch self {
        case .setup: "Enter an iOS OAuth client ID from Google Cloud."
        case .denied: "Google didn’t grant read access. Check the test users and consent screen in Google Cloud."
        case .invalidResponse: "The response didn’t match this sign-in attempt. Start again."
        case .session: "Sign in again. Check the client ID, bundle ID and Google consent settings."
        case .storage: "iOS couldn’t access the Keychain. Check the signing profile."
        case .api(403): "Check that YouTube Data API v3 is enabled and the account granted read access. The project may also be over quota."
        case .api(let code): "YouTube returned an error (\(code)). Pull down to retry."
        }
    }
}

struct GoogleAuthorization {
    static let scope = "https://www.googleapis.com/auth/youtube.readonly"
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
    func startURL() throws -> URL {
        var parts = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!
        let digest = SHA256.hash(data:Data(verifier.utf8))
        let fields = ["client_id":client,"redirect_uri":redirect,"response_type":"code",
                      "scope":Self.scope,"state":state,"code_challenge_method":"S256",
                      "code_challenge":Self.urlSafe(Data(digest)),"prompt":"select_account consent"]
        parts.queryItems = fields.map { URLQueryItem(name:$0.key,value:$0.value) }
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
    private struct Token: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
    }
    private(set) var client = UserDefaults.standard.string(forKey:"iosOAuthClient") ?? ""
    private(set) var connected = false
    private(set) var busy = false
    var message: String?
    var channel: ChannelPage.Entry?
    var subscriptions: [ChannelPage.Entry] = []
    var playlists: [ChannelPage.Entry] = []
    var next: [String:String] = [:]
    @ObservationIgnored private var access: String?
    @ObservationIgnored private var expiry = Date.distantPast
    @ObservationIgnored private let network = URLSession(configuration:.ephemeral)

    init() {
        if !client.isEmpty { connected = (try? RefreshKey.read(client)) != nil }
    }
    private func exchange(_ fields:[String:String]) async throws {
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!,timeoutInterval:20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = GoogleAuthorization.form(fields)
        let (data,response) = try await network.data(for:request)
        guard let response = response as? HTTPURLResponse else { throw AccountError.invalidResponse }
        guard response.statusCode == 200 else {
            if response.statusCode == 400 || response.statusCode == 401 { throw AccountError.session }
            throw AccountError.api(response.statusCode)
        }
        let token = try JSONDecoder().decode(Token.self,from:data)
        if let scopes = token.scope, !scopes.split(separator:" ").contains(Substring(GoogleAuthorization.scope)) {
            throw AccountError.denied
        }
        if let value = token.refresh_token { try RefreshKey.write(value,client:client) }
        access = token.access_token
        expiry = Date().addingTimeInterval(TimeInterval(token.expires_in) - 60)
        connected = true
    }
    func connect(id:String, browser:WebAuthenticationSession) async {
        guard !busy, !connected else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            let auth = try GoogleAuthorization(id.trimmingCharacters(in:.whitespacesAndNewlines))
            client = auth.client
            UserDefaults.standard.set(client,forKey:"iosOAuthClient")
            let result = try await browser.authenticate(using:auth.startURL(),callback:.customScheme(auth.scheme))
            let code = try auth.code(from:result)
            try await exchange(["client_id":client,"redirect_uri":auth.redirect,"code":code,
                                "code_verifier":auth.verifier,"grant_type":"authorization_code"])
            try await load()
        } catch ASWebAuthenticationSessionError.canceledLogin { return }
        catch { message = error.localizedDescription }
    }
    private func fetch(_ resource:String, page:String? = nil) async throws -> ChannelPage {
        if access == nil || expiry <= Date() {
            guard let refresh = try RefreshKey.read(client) else { throw AccountError.session }
            try await exchange(["client_id":client,"refresh_token":refresh,"grant_type":"refresh_token"])
        }
        guard let access, ["channels","subscriptions","playlists"].contains(resource) else { throw AccountError.session }
        var parts = URLComponents(string:"https://www.googleapis.com/youtube/v3/" + resource)!
        var fields = ["part":"snippet","mine":"true","maxResults":"50",
                      "fields":"nextPageToken,items(id,snippet(title))"]
        if resource == "subscriptions" {
            fields["order"] = "alphabetical"
            fields["fields"] = "nextPageToken,items(id,snippet(title,resourceId(channelId)))"
        }
        fields["pageToken"] = page
        parts.queryItems = fields.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = parts.url else { throw AccountError.invalidResponse }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)
        request.setValue("Bearer " + access,forHTTPHeaderField:"Authorization")
        let (data,response) = try await network.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { expiry = .distantPast; throw AccountError.session }
        guard status == 200 else { throw AccountError.api(status) }
        return try JSONDecoder().decode(ChannelPage.self,from:data)
    }
    private func load() async throws {
        channel = try await fetch("channels").items.first
        for name in ["subscriptions","playlists"] { try await readPage(name,after:nil) }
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
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        let revoke = (try? RefreshKey.read(client)) ?? access
        do { try RefreshKey.remove(client) } catch { message = error.localizedDescription }
        connected = false
        access = nil
        expiry = .distantPast
        subscriptions = []; playlists = []; next = [:]; channel = nil
        network.configuration.urlCache?.removeAllCachedResponses()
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
