import CryptoKit
import Foundation
import Observation
import Security

enum SpotifyError: LocalizedError {
    case setup, invalidResponse, denied, session, storage, paused, rateLimited, api(Int)

    var errorDescription: String? {
        switch self {
        case .setup: "Enter a 32-character Spotify Client ID from the Spotify Developer Dashboard."
        case .invalidResponse: "The response didn’t match this Spotify sign-in attempt. Start again."
        case .denied: "Spotify didn’t grant read access. Check your app permissions and try again."
        case .session: "Sign in to Spotify again. Verify your Client ID, redirect URI and Premium status."
        case .storage: "iOS couldn’t access the Keychain. Check the signing profile."
        case .paused: "Resume history in Settings before syncing Spotify tastes into FlowNeuro."
        case .rateLimited: "Spotify rate-limited this request. Wait a moment and try again."
        case .api(403): "Spotify refused access. Confirm your account is allowlisted on your Developer app and has Premium."
        case .api(let code): "Spotify returned an error (HTTP \(code)). Try again later."
        }
    }
}

struct SpotifyAuth: Sendable {
    static let redirectScheme = "tuba-spotify"
    static let redirectURI = "tuba-spotify://callback"
    static let scope = "user-top-read user-read-recently-played user-library-read user-follow-read"

    let client: String
    let verifier: String
    let state: String

    static func validClientID(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: #"^[A-Fa-f0-9]{32}$"#, options: .regularExpression) != nil
    }

    static func urlSafe(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func form(_ fields: [String:String]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let encoded = fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else { throw SpotifyError.storage }
        return urlSafe(Data(bytes))
    }

    init(_ id: String) throws {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validClientID(clean) else { throw SpotifyError.setup }
        client = clean
        verifier = try Self.random()
        state = try Self.random()
    }

    func startURL() throws -> URL {
        var parts = URLComponents(string: "https://accounts.spotify.com/authorize")!
        let digest = SHA256.hash(data: Data(verifier.utf8))
        parts.queryItems = [
            .init(name: "client_id", value: client),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "scope", value: Self.scope),
            .init(name: "state", value: state),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.urlSafe(Data(digest))),
        ]
        guard let url = parts.url else { throw SpotifyError.setup }
        return url
    }

    func code(from url: URL) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == Self.redirectScheme,
              parts.host == "callback",
              parts.path.isEmpty || parts.path == "/",
              parts.fragment == nil,
              let query = parts.queryItems else { throw SpotifyError.invalidResponse }
        func values(_ name: String) -> [String] { query.filter { $0.name == name }.map { $0.value ?? "" } }
        guard values("state") == [state] else { throw SpotifyError.invalidResponse }
        guard values("error").isEmpty else { throw SpotifyError.denied }
        guard values("code").count == 1, let code = values("code").first, !code.isEmpty else { throw SpotifyError.invalidResponse }
        return code
    }
}

private enum SpotifyRefreshKey {
    static func query(_ client: String) -> [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.pdmiv.Tuba.SpotifyOAuth",
         kSecAttrAccount as String: client]
    }
    static func read(_ client: String) throws -> String? {
        var q = query(client)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw SpotifyError.storage }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ value: String, client: String) throws {
        var q = query(client)
        let attributes: [String:Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            q.merge(attributes) { _, new in new }
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw SpotifyError.storage }
        } else if status != errSecSuccess { throw SpotifyError.storage }
    }
    static func remove(_ client: String) throws {
        let status = SecItemDelete(query(client) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SpotifyError.storage }
    }
}

private enum SpotifyClientKey {
    private static var query: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.pdmiv.Tuba.SpotifyOAuthClient",
         kSecAttrAccount as String: Bundle.main.bundleIdentifier ?? "io.github.pdmiv.Tuba",
         kSecAttrSynchronizable as String: true]
    }
    static func read() throws -> String? {
        var fields = query
        fields[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw SpotifyError.storage }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ client: String) throws {
        let value = [kSecValueData as String: Data(client.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SpotifyError.storage }
        var fields = query
        fields[kSecValueData as String] = Data(client.utf8)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let added = SecItemAdd(fields as CFDictionary, nil)
        if added == errSecDuplicateItem,
           SecItemUpdate(query as CFDictionary, value as CFDictionary) == errSecSuccess { return }
        guard added == errSecSuccess else { throw SpotifyError.storage }
    }
}

@MainActor @Observable
final class SpotifyAccount {
    private struct Token: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
    }
    private struct TopArtists: Decodable {
        struct Item: Decodable { let name: String }
        let items: [Item]
    }
    private struct TopTracks: Decodable {
        struct Item: Decodable {
            struct Artist: Decodable { let name: String }
            let name: String
            let artists: [Artist]
        }
        let items: [Item]
    }
    private struct RecentlyPlayed: Decodable {
        struct Entry: Decodable {
            struct Track: Decodable {
                struct Artist: Decodable { let name: String }
                let name: String
                let artists: [Artist]
            }
            let track: Track
            let played_at: String
        }
        let items: [Entry]
    }
    private struct SavedTracks: Decodable {
        struct Entry: Decodable {
            struct Track: Decodable {
                struct Artist: Decodable { let name: String }
                let name: String
                let artists: [Artist]
            }
            let added_at: String
            let track: Track?
        }
        let items: [Entry]
        let next: String?
    }
    private struct FollowedArtists: Decodable {
        struct Page: Decodable {
            struct Item: Decodable { let name: String }
            struct Cursors: Decodable { let after: String? }
            let items: [Item]
            let cursors: Cursors?
            let next: String?
        }
        let artists: Page
    }

    nonisolated static let autoSyncInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let retryBackoffInterval: TimeInterval = 60 * 60

    nonisolated static func shouldAutoSync(
        connected: Bool,
        busy: Bool,
        privateMode: Bool,
        lastSync: Date?,
        lastAttempt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard connected, !busy, !privateMode else { return false }
        if let lastAttempt {
            let sinceAttempt = now.timeIntervalSince(lastAttempt)
            if sinceAttempt >= 0 && sinceAttempt < retryBackoffInterval { return false }
        }
        guard let lastSync else { return true }
        return now.timeIntervalSince(lastSync) >= autoSyncInterval
    }

    private(set) var client = ""
    private(set) var connected = false
    private(set) var busy = false
    private(set) var lastSync: Date?
    private(set) var syncedArtists = 0
    private(set) var syncedTracks = 0
    private(set) var syncedPlays = 0
    var message: String?

    @ObservationIgnored var onCredentialChanged: (() -> Void)?
    @ObservationIgnored private var access: String?
    @ObservationIgnored private var expiry = Date.distantPast
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var autoSyncTask: Task<Void, Never>?
    @ObservationIgnored private var lastAutoSyncAttempt: Date?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    init(ephemeral: Bool = false) {
        defaults = ephemeral ? nil : .standard
        guard let defaults else { return }
        let stored = defaults.string(forKey: "spotifyGrantClient") ?? ""
        let synced = try? SpotifyClientKey.read()
        if SpotifyAuth.validClientID(stored), (try? SpotifyRefreshKey.read(stored)) != nil {
            client = stored
            connected = true
        } else if let synced, SpotifyAuth.validClientID(synced) {
            client = synced
            connected = (try? SpotifyRefreshKey.read(synced)) != nil
        }
        let ts = defaults.double(forKey: "spotifyLastSync")
        if ts > 0 { lastSync = Date(timeIntervalSince1970: ts) }
        syncedArtists = defaults.integer(forKey: "spotifySyncedArtists")
        syncedTracks = defaults.integer(forKey: "spotifySyncedTracks")
        syncedPlays = defaults.integer(forKey: "spotifySyncedPlays")
    }

    func refreshClientID() {
        guard !connected && !busy, let value = try? SpotifyClientKey.read(), SpotifyAuth.validClientID(value) else { return }
        client = value
    }

    func setClientIDFromCloud(_ id: String) {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SpotifyAuth.validClientID(clean) else { return }
        if !connected || client == clean {
            client = clean
            try? SpotifyClientKey.write(clean)
        }
    }

    func exportPortableCredential(deviceID: String = CloudDeviceIdentity.current()) -> CloudSpotifyOAuthRecord? {
        guard connected, SpotifyAuth.validClientID(client),
              let refresh = try? SpotifyRefreshKey.read(client), !refresh.isEmpty else {
            return nil
        }
        let issued = defaults?.double(forKey: "spotifyTokenIssuedAt") ?? 0
        let rotated = defaults?.double(forKey: "spotifyTokenRotatedAt") ?? 0
        let rev = Int64(defaults?.integer(forKey: "spotifyTokenRevision") ?? 1)
        let now = Date()
        let issuedDate = issued > 0 ? Date(timeIntervalSince1970: issued) : now
        let rotatedDate = rotated > 0 ? Date(timeIntervalSince1970: rotated) : issuedDate
        let cursor = defaults.flatMap { d -> TimeInterval? in
            let v = d.double(forKey: "spotifyLastPlayedCursor")
            return v > 0 ? v : nil
        }
        return CloudSpotifyOAuthRecord(
            clientID: client,
            refreshToken: refresh,
            revision: max(1, rev),
            issuedAt: issuedDate,
            rotatedAt: rotatedDate,
            deviceID: deviceID,
            revoked: false,
            lastSyncedCursor: cursor
        )
    }

    func applyPortableCredential(_ record: CloudSpotifyOAuthRecord) {
        guard !busy else { return }
        let localRev = Int64(defaults?.integer(forKey: "spotifyTokenRevision") ?? 0)
        guard record.revision >= localRev else { return }
        if record.revoked {
            if connected && client == record.clientID && record.revision > localRev {
                disconnect(notifyCloud: false)
            }
            return
        }
        guard SpotifyAuth.validClientID(record.clientID),
              let refresh = record.refreshToken, !refresh.isEmpty else { return }
        // Don't overwrite the same or newer local token.
        let localToken = try? SpotifyRefreshKey.read(record.clientID)
        if localToken == refresh && localRev == record.revision { return }
        do {
            try SpotifyRefreshKey.write(refresh, client: record.clientID)
            try? SpotifyClientKey.write(record.clientID)
            client = record.clientID
            connected = true
            access = nil
            expiry = .distantPast
            defaults?.set(record.clientID, forKey: "spotifyGrantClient")
            defaults?.set(record.issuedAt.timeIntervalSince1970, forKey: "spotifyTokenIssuedAt")
            defaults?.set(record.rotatedAt.timeIntervalSince1970, forKey: "spotifyTokenRotatedAt")
            defaults?.set(Int(record.revision), forKey: "spotifyTokenRevision")
            if let cursor = record.lastSyncedCursor,
               cursor > (defaults?.double(forKey: "spotifyLastPlayedCursor") ?? 0) {
                defaults?.set(cursor, forKey: "spotifyLastPlayedCursor")
            }
        } catch {
            message = SpotifyError.storage.errorDescription
        }
    }

    func connect(
        id: String,
        flow: FlowEngine,
        privateMode: Bool,
        authorize: @MainActor (URL, String) async throws -> URL
    ) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let auth = try SpotifyAuth(id)
            client = auth.client
            try? SpotifyClientKey.write(auth.client)
            let callback = try await authorize(try auth.startURL(), SpotifyAuth.redirectScheme)
            let code = try auth.code(from: callback)
            try await exchange([
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": SpotifyAuth.redirectURI,
                "client_id": auth.client,
                "code_verifier": auth.verifier,
            ])
            defaults?.set(auth.client, forKey: "spotifyGrantClient")
            if !privateMode {
                try await performSync(into: flow)
            }
        } catch let error as SpotifyError {
            message = error.errorDescription
        } catch is CancellationError {
        } catch {
            let ns = error as NSError
            if ns.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && ns.code == 1 { return }
            message = "Couldn’t complete Spotify sign-in. Check your connection and try again."
        }
    }

    func sync(into flow: FlowEngine, privateMode: Bool) async {
        guard connected, !busy else { return }
        guard !privateMode else {
            message = SpotifyError.paused.errorDescription
            return
        }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await performSync(into: flow)
        } catch let error as SpotifyError {
            message = error.errorDescription
        } catch is CancellationError {
        } catch {
            message = "Couldn’t reach Spotify right now. Check your connection and try again."
        }
    }

    func syncIfNeeded(into flow: FlowEngine, privateMode: Bool, now: Date = Date()) {
        guard autoSyncTask == nil,
              flow.canEditMusic,
              Self.shouldAutoSync(
                  connected: connected,
                  busy: busy,
                  privateMode: privateMode,
                  lastSync: lastSync,
                  lastAttempt: lastAutoSyncAttempt,
                  now: now
              ) else { return }
        lastAutoSyncAttempt = now
        autoSyncTask = Task { [weak self, weak flow] in
            defer { self?.autoSyncTask = nil }
            guard let self, let flow, self.connected, !self.busy else { return }
            self.busy = true
            defer { self.busy = false }
            do {
                try await self.performSync(into: flow)
                self.message = nil
            } catch SpotifyError.session {
                self.message = SpotifyError.session.errorDescription
            } catch {
                // Best-effort daily background sync; retry after backoff on transient failures.
            }
        }
    }

    func stopAutoSync() {
        autoSyncTask?.cancel()
        autoSyncTask = nil
    }

    func disconnect(notifyCloud: Bool = true) {
        stopAutoSync()
        lastAutoSyncAttempt = nil
        sessionID = UUID()
        if !client.isEmpty { try? SpotifyRefreshKey.remove(client) }
        access = nil
        expiry = .distantPast
        connected = false
        message = nil
        lastSync = nil
        syncedArtists = 0
        syncedTracks = 0
        syncedPlays = 0
        defaults?.removeObject(forKey: "spotifyGrantClient")
        defaults?.removeObject(forKey: "spotifyLastSync")
        defaults?.removeObject(forKey: "spotifyLastPlayedCursor")
        defaults?.removeObject(forKey: "spotifySyncedArtists")
        defaults?.removeObject(forKey: "spotifySyncedTracks")
        defaults?.removeObject(forKey: "spotifySyncedPlays")
        defaults?.removeObject(forKey: "spotifyTokenIssuedAt")
        defaults?.removeObject(forKey: "spotifyTokenRotatedAt")
        defaults?.removeObject(forKey: "spotifyTokenRevision")
        if notifyCloud { onCredentialChanged?() }
    }

    private func exchange(_ fields: [String:String]) async throws {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = SpotifyAuth.form(fields)
        let session = sessionID
        let (data, response) = try await network.data(for: request)
        guard sessionID == session else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw SpotifyError.invalidResponse }
        guard http.statusCode == 200 else {
            if http.statusCode == 400 || http.statusCode == 401 { throw SpotifyError.session }
            if http.statusCode == 429 { throw SpotifyError.rateLimited }
            throw SpotifyError.api(http.statusCode)
        }
        let token = try JSONDecoder().decode(Token.self, from: data)
        let isNew = fields["grant_type"] == "authorization_code"
        if isNew, token.refresh_token == nil { throw SpotifyError.denied }
        let now = Date()
        if let refresh = token.refresh_token {
            try SpotifyRefreshKey.write(refresh, client: client)
            let nextRev = (defaults?.integer(forKey: "spotifyTokenRevision") ?? 0) + 1
            if isNew || (defaults?.double(forKey: "spotifyTokenIssuedAt") ?? 0) == 0 {
                defaults?.set(now.timeIntervalSince1970, forKey: "spotifyTokenIssuedAt")
            }
            defaults?.set(now.timeIntervalSince1970, forKey: "spotifyTokenRotatedAt")
            defaults?.set(nextRev, forKey: "spotifyTokenRevision")
            onCredentialChanged?()
        }
        access = token.access_token
        expiry = now.addingTimeInterval(TimeInterval(max(60, token.expires_in - 60)))
        connected = true
    }

    private func ensureToken() async throws -> String {
        if let access, Date() < expiry { return access }
        guard let refresh = try SpotifyRefreshKey.read(client) else {
            connected = false
            throw SpotifyError.session
        }
        try await exchange([
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": client,
        ])
        guard let access else { throw SpotifyError.session }
        return access
    }

    private func fetch<T: Decodable>(_ path: String, token: String) async throws -> T {
        guard let url = URL(string: "https://api.spotify.com/v1/" + path) else { throw SpotifyError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let session = sessionID
        let (data, response) = try await network.data(for: request)
        guard sessionID == session else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw SpotifyError.invalidResponse }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { throw SpotifyError.session }
            if http.statusCode == 429 { throw SpotifyError.rateLimited }
            throw SpotifyError.api(http.statusCode)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func performSync(into flow: FlowEngine) async throws {
        guard flow.canEditMusic else {
            throw flow.storageError ? SpotifyError.storage : SpotifyError.paused
        }
        let session = sessionID
        let token = try await ensureToken()
        let now = Date()
        let ranges: [(term: String, top: Double, floor: Double)] = [
            ("short_term", 0.88, 0.55),
            ("medium_term", 0.80, 0.45),
            ("long_term", 0.72, 0.35),
        ]

        var artistEntries = [(name: String, weight: Double, lastPlayed: Date?)]()
        var trackSeeds = [FlowMusic.SeedTrack]()
        var primaryError: SpotifyError?

        for range in ranges {
            do {
                let page: TopArtists = try await fetch("me/top/artists?time_range=\(range.term)&limit=50", token: token)
                let total = max(1, page.items.count)
                for (index, item) in page.items.enumerated() {
                    let fraction = 1.0 - Double(index) / Double(total)
                    let weight = range.floor + (range.top - range.floor) * fraction
                    artistEntries.append((item.name, weight, nil))
                }
            } catch let error as SpotifyError {
                primaryError = primaryError ?? error
            }
        }

        for range in ["short_term", "medium_term"] {
            do {
                let page: TopTracks = try await fetch("me/top/tracks?time_range=\(range)&limit=50", token: token)
                for (index, item) in page.items.enumerated() {
                    guard let artist = item.artists.first?.name, !artist.isEmpty, !item.name.isEmpty else { continue }
                    let scoreBoost = range == "short_term" ? max(1, 3 - index / 17) : max(1, 2 - index / 25)
                    trackSeeds.append(FlowMusic.SeedTrack(title: item.name, artist: artist, plays: scoreBoost, lastPlayed: now))
                }
            } catch let error as SpotifyError {
                primaryError = primaryError ?? error
            }
        }

        // Followed artists (up to 4 pages / 200 artists) signal deliberate taste even when idle.
        var afterCursor: String?
        let queryAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        for _ in 0..<4 {
            var path = "me/following?type=artist&limit=50"
            if let afterCursor, let encoded = afterCursor.addingPercentEncoding(withAllowedCharacters: queryAllowed) {
                path += "&after=" + encoded
            }
            do {
                let page: FollowedArtists = try await fetch(path, token: token)
                for item in page.artists.items where !item.name.isEmpty {
                    artistEntries.append((item.name, 0.62, nil))
                }
                guard page.artists.next != nil, let nextAfter = page.artists.cursors?.after, !nextAfter.isEmpty else { break }
                afterCursor = nextAfter
            } catch let error as SpotifyError {
                primaryError = primaryError ?? error
                break
            }
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallback = ISO8601DateFormatter()

        // Saved / liked tracks (up to 3 pages / 150 newest saves).
        for pageIndex in 0..<3 {
            let offset = pageIndex * 50
            do {
                let saved: SavedTracks = try await fetch("me/tracks?limit=50&offset=\(offset)", token: token)
                for (index, entry) in saved.items.enumerated() {
                    guard let track = entry.track,
                          let artist = track.artists.first?.name, !artist.isEmpty, !track.name.isEmpty else { continue }
                    let addedAt = formatter.date(from: entry.added_at) ?? fallback.date(from: entry.added_at)
                    let overall = Double(offset + index) / 150.0
                    let weight = 0.55 - 0.17 * min(1.0, overall)
                    artistEntries.append((artist, weight, addedAt))
                    trackSeeds.append(FlowMusic.SeedTrack(title: track.name, artist: artist, plays: 1, lastPlayed: addedAt))
                }
                guard saved.next != nil, saved.items.count == 50 else { break }
            } catch let error as SpotifyError {
                primaryError = primaryError ?? error
                break
            }
        }

        var recentEvents = [SpotifyPlayEvent]()
        let cursor = defaults.flatMap { d -> Date? in
            let v = d.double(forKey: "spotifyLastPlayedCursor")
            return v > 0 ? Date(timeIntervalSince1970: v) : nil
        }
        do {
            let recent: RecentlyPlayed = try await fetch("me/player/recently-played?limit=50", token: token)
            for entry in recent.items {
                guard let artist = entry.track.artists.first?.name else { continue }
                let playedAt = formatter.date(from: entry.played_at) ?? fallback.date(from: entry.played_at)
                guard let playedAt else { continue }
                if let cursor, playedAt <= cursor { continue }
                recentEvents.append(SpotifyPlayEvent(artist: artist, track: entry.track.name, playedAt: playedAt, msPlayed: nil))
            }
        } catch let error as SpotifyError {
            primaryError = primaryError ?? error
        }

        if artistEntries.isEmpty && trackSeeds.isEmpty && recentEvents.isEmpty, let primaryError {
            throw primaryError
        }

        let capturedArtists = artistEntries
        let capturedTracks = trackSeeds
        let capturedEvents = recentEvents
        guard sessionID == session, !Task.isCancelled else { throw CancellationError() }
        guard flow.canEditMusic else {
            throw flow.storageError ? SpotifyError.storage : SpotifyError.paused
        }
        flow.editMusic { state in
            if state.music == nil { state.music = FlowMusic() }
            state.music?.mergeSpotifyArtists(capturedArtists, now: now)
            if !capturedTracks.isEmpty {
                var map = Dictionary(uniqueKeysWithValues: (state.music?.seedTracks ?? []).map {
                    ("\($0.artistKey)\t\($0.title.lowercased())", $0)
                })
                for seed in capturedTracks {
                    let key = "\(seed.artistKey)\t\(seed.title.lowercased())"
                    if var existing = map[key] {
                        existing.plays = max(existing.plays, seed.plays)
                        if let date = seed.lastPlayed, date > (existing.lastPlayed ?? .distantPast) {
                            existing.lastPlayed = date
                        }
                        map[key] = existing
                    } else {
                        map[key] = seed
                    }
                }
                state.music?.seedTracks = Array(map.values.sorted { a, b in
                    if a.plays != b.plays { return a.plays > b.plays }
                    return (a.lastPlayed ?? .distantPast) > (b.lastPlayed ?? .distantPast)
                }.prefix(200))
            }
            if !capturedEvents.isEmpty {
                state.music?.mergeSpotifyPlays(capturedEvents, now: now)
            }
        }
        await flow.drain()
        guard sessionID == session, !Task.isCancelled else { throw CancellationError() }

        if let newest = recentEvents.map(\.playedAt).max() {
            defaults?.set(newest.timeIntervalSince1970, forKey: "spotifyLastPlayedCursor")
        }
        let uniqueArtists = Set(artistEntries.map { $0.name.lowercased() } + capturedTracks.map(\.artistKey) + capturedEvents.map { $0.artist.lowercased() }).count
        let uniqueTracks = Set(capturedTracks.map { "\($0.artistKey)\t\($0.title.lowercased())" } + capturedEvents.map { "\($0.artist.lowercased())\t\($0.track.lowercased())" }).count
        lastSync = now
        syncedArtists = uniqueArtists
        syncedTracks = uniqueTracks
        syncedPlays += recentEvents.count
        defaults?.set(now.timeIntervalSince1970, forKey: "spotifyLastSync")
        defaults?.set(syncedArtists, forKey: "spotifySyncedArtists")
        defaults?.set(syncedTracks, forKey: "spotifySyncedTracks")
        defaults?.set(syncedPlays, forKey: "spotifySyncedPlays")
    }
}
