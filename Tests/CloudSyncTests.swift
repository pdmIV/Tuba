import CryptoKit
import Foundation
import XCTest
@testable import Tuba

// MARK: - Deterministic Test Doubles

private final class InMemoryKeychainStore: CloudKeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    private func key(_ service: String, _ account: String) -> String {
        "\(service)|\(account)"
    }

    func read(service: String, account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return items[key(service, account)]
    }

    func write(_ data: Data, service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        items[key(service, account)] = data
    }

    func delete(service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        items.removeValue(forKey: key(service, account))
    }
}

private actor MockDriveClient: CloudDriveClient {
    struct Entry {
        var file: DriveFile
        var content: Data
    }

    private var store: [String: Entry] = [:]
    private var nextID = 1
    var forcedError: CloudError?
    var failOnceError: CloudError?

    func setForcedError(_ error: CloudError?) {
        forcedError = error
    }

    func setFailOnceError(_ error: CloudError?) {
        failOnceError = error
    }

    func allEntries() -> [(DriveFile, Data)] {
        store.values.map { ($0.file, $0.content) }
    }

    func rawData(named name: String) -> Data? {
        store.values.first { $0.file.name == name }?.content
    }

    func seedRaw(name: String, content: Data, appProperties: [String: String] = [:]) -> DriveFile {
        let id = "file_\(nextID)"
        nextID += 1
        let file = DriveFile(id: id, name: name, modifiedTime: Date(), size: content.count, appProperties: appProperties)
        store[id] = Entry(file: file, content: content)
        return file
    }

    private func checkErrors() throws {
        if let err = failOnceError {
            failOnceError = nil
            throw err
        }
        if let err = forcedError {
            throw err
        }
    }

    private var nextList: (@MainActor @Sendable () -> Void)?

    func onNextList(_ action: @escaping @MainActor @Sendable () -> Void) {
        nextList = action
    }

    func listFiles(name: String?, token: String) async throws -> [DriveFile] {
        let action = nextList
        nextList = nil
        await action?()
        try checkErrors()
        return store.values.map(\.file).filter { name == nil || $0.name == name }
    }

    func downloadFile(fileID: String, token: String) async throws -> Data {
        try checkErrors()
        guard let entry = store[fileID] else { throw CloudError.missingFile }
        return entry.content
    }

    func createFile(name: String, content: Data, mimeType: String, appProperties: [String: String], token: String) async throws -> DriveFile {
        try checkErrors()
        let id = "file_\(nextID)"
        nextID += 1
        let file = DriveFile(id: id, name: name, modifiedTime: Date(), size: content.count, appProperties: appProperties)
        store[id] = Entry(file: file, content: content)
        return file
    }

    func updateFile(fileID: String, content: Data, mimeType: String, appProperties: [String: String], token: String) async throws -> DriveFile {
        try checkErrors()
        guard store[fileID] != nil else { throw CloudError.missingFile }
        let file = DriveFile(id: fileID, name: store[fileID]!.file.name, modifiedTime: Date(), size: content.count, appProperties: appProperties)
        store[fileID] = Entry(file: file, content: content)
        return file
    }

    func deleteFile(fileID: String, token: String) async throws {
        try checkErrors()
        store.removeValue(forKey: fileID)
    }
}

@MainActor
private final class MockCloudHost: CloudSyncHost {
    var currentAccountID: String?
    var isAccountConnected: Bool
    var hasDriveScope: Bool
    var isPrivateMode = false
    var googleClientID = "123456-abc.apps.googleusercontent.com"
    var token = "access-token"
    var revokedNotified = false

    var library = LibraryData()
    var flow = FlowState()
    var quality = HomeQualityState()
    var spotifyClientID: String?
    var spotifyOAuth: CloudSpotifyOAuthRecord?
    var apiKeys: [String: String] = [:]
    var prefsRefreshedCount = 0

    init(accountID: String = "UCabcdefghijklmnopqrstuv", connected: Bool = true, hasDrive: Bool = true) {
        currentAccountID = accountID
        isAccountConnected = connected
        hasDriveScope = hasDrive
    }

    func driveAccessToken() async throws -> String {
        guard isAccountConnected else { throw CloudError.notSignedIn }
        guard hasDriveScope else { throw CloudError.driveScopeRequired }
        return token
    }

    func notifyDriveScopeRevoked() {
        revokedNotified = true
        hasDriveScope = false
    }

    func snapshotLibrary() -> LibraryData { library }
    func applyLibrary(_ data: LibraryData) { library = data }
    func snapshotFlow() -> FlowState { flow }
    func applyFlow(_ state: FlowState) { flow = state }
    func snapshotHomeQuality() -> HomeQualityState { quality }
    func applyHomeQuality(_ state: HomeQualityState) { quality = state }
    func readSpotifyClientID() -> String? { spotifyClientID }
    func applySpotifyClientID(_ clientID: String) { spotifyClientID = clientID }
    func readSpotifyOAuth() -> CloudSpotifyOAuthRecord? { spotifyOAuth }
    func applySpotifyOAuth(_ record: CloudSpotifyOAuthRecord) { spotifyOAuth = record }
    func readAPIKeys() -> [String: String] { apiKeys }
    func applyAPIKey(_ value: String?, for account: String) {
        if let value { apiKeys[account] = value } else { apiKeys.removeValue(forKey: account) }
    }
    func refreshPreferencesObservers() { prefsRefreshedCount += 1 }
}

// MARK: - Tests

final class CloudSyncTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "io.github.pdmiv.Tuba.CloudTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    // MARK: OAuth & Drive Request Construction

    func testOAuthScopeHandling() throws {
        let auth = try GoogleAuthorization("123456-test.apps.googleusercontent.com")
        let baseURL = try auth.startURL()
        let baseComponents = try XCTUnwrap(URLComponents(url: baseURL, resolvingAgainstBaseURL: false))
        let baseScope = baseComponents.queryItems?.first { $0.name == "scope" }?.value
        XCTAssertEqual(baseScope, GoogleAuthorization.scope)
        XCTAssertNil(baseComponents.queryItems?.first { $0.name == "include_granted_scopes" })

        let driveURL = try auth.startURL(includeDrive: true, incremental: true)
        let driveComponents = try XCTUnwrap(URLComponents(url: driveURL, resolvingAgainstBaseURL: false))
        let driveScope = driveComponents.queryItems?.first { $0.name == "scope" }?.value ?? ""
        XCTAssertTrue(driveScope.contains(GoogleAuthorization.scope))
        XCTAssertTrue(driveScope.contains(GoogleAuthorization.driveAppDataScope))
        XCTAssertFalse(driveScope.contains("https://www.googleapis.com/auth/drive\""))
        XCTAssertEqual(driveComponents.queryItems?.first { $0.name == "include_granted_scopes" }?.value, "true")
    }

    func testDriveRequestConstructionAndAppDataScope() throws {
        let listReq = try GoogleDriveAPI.listRequest(name: "tuba-manifest.json", token: "tok123")
        XCTAssertEqual(listReq.httpMethod, "GET")
        XCTAssertEqual(listReq.value(forHTTPHeaderField: "Authorization"), "Bearer tok123")
        let listURL = try XCTUnwrap(listReq.url)
        let listParts = try XCTUnwrap(URLComponents(url: listURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(listParts.queryItems?.first { $0.name == "spaces" }?.value, "appDataFolder")
        XCTAssertTrue(listParts.queryItems?.first { $0.name == "q" }?.value?.contains("tuba-manifest.json") == true)

        let dlReq = try GoogleDriveAPI.downloadRequest(fileID: "abc_123-XYZ", token: "tok123")
        XCTAssertTrue(dlReq.url?.absoluteString.contains("alt=media") == true)

        let createReq = try GoogleDriveAPI.createRequest(
            name: "tuba-preferences.json",
            content: Data("{}".utf8),
            mimeType: "application/json",
            appProperties: ["tubaCategory": "preferences"],
            token: "tok123"
        )
        XCTAssertEqual(createReq.httpMethod, "POST")
        let bodyText = String(decoding: try XCTUnwrap(createReq.httpBody), as: UTF8.self)
        XCTAssertTrue(bodyText.contains("appDataFolder"))
        XCTAssertTrue(bodyText.contains("tuba-preferences.json"))

        let updateReq = try GoogleDriveAPI.updateRequest(
            fileID: "file_42",
            content: Data("{}".utf8),
            mimeType: "application/json",
            appProperties: ["tubaRevision": "2"],
            token: "tok123"
        )
        XCTAssertEqual(updateReq.httpMethod, "PATCH")

        let delReq = try GoogleDriveAPI.deleteRequest(fileID: "file_42", token: "tok123")
        XCTAssertEqual(delReq.httpMethod, "DELETE")
    }

    func testDriveErrorClassification() {
        XCTAssertEqual(GoogleDriveAPI.classifyError(statusCode: 401, body: Data(), headers: [:]), .authExpired)
        XCTAssertEqual(
            GoogleDriveAPI.classifyError(statusCode: 403, body: Data("ACCESS_TOKEN_SCOPE_INSUFFICIENT".utf8), headers: [:]),
            .driveScopeRevoked
        )
        XCTAssertEqual(
            GoogleDriveAPI.classifyError(statusCode: 429, body: Data(), headers: ["Retry-After": "12"]),
            .rateLimited(retryAfter: 12)
        )
        XCTAssertEqual(GoogleDriveAPI.classifyError(statusCode: 404, body: Data(), headers: [:]), .missingFile)
        XCTAssertEqual(GoogleDriveAPI.classifyError(statusCode: 503, body: Data(), headers: [:]), .serverError(503))
        XCTAssertTrue(CloudError.offline.isRetryable)
        XCTAssertTrue(CloudError.serverError(500).isRetryable)
        XCTAssertFalse(CloudError.incompatibleSchema(remoteVersion: 9, minSupported: 9).isRetryable)
    }

    // MARK: Crypto Vault & Recovery Key

    func testRecoveryKeyRoundTripAndChecksum() throws {
        var secret = Data(count: 32)
        for i in 0..<32 { secret[i] = UInt8(i * 7 + 3) }
        let formatted = RecoveryKeyFormat.encode(secret: secret)
        XCTAssertEqual(formatted.filter { $0 == "-" }.count, 10)
        XCTAssertEqual(RecoveryKeyFormat.decode(formatted), secret)
        XCTAssertEqual(RecoveryKeyFormat.decode(formatted.lowercased().replacingOccurrences(of: "-", with: " ")), secret)

        // Mutating one character must fail checksum validation.
        var chars = Array(formatted)
        chars[0] = chars[0] == "A" ? "B" : "A"
        XCTAssertNil(RecoveryKeyFormat.decode(String(chars)))
    }

    func testVaultEncryptDecryptAndTamperRejection() throws {
        let kc = InMemoryKeychainStore()
        let vault = CredentialVault(keychain: kc)
        let hash = CloudAccountIdentity.hash("UCaccountA")
        let otherHash = CloudAccountIdentity.hash("UCaccountB")
        let created = try vault.createNewVault(accountHash: hash)

        let payload = CloudCredentialsPayload(
            revision: 1,
            updatedAt: Date(),
            deviceID: "dev1",
            spotifyClientID: CloudVersionedRecord(value: "0123456789abcdef0123456789abcdef", revision: 1, updatedAt: Date(), deviceID: "dev1", deleted: false),
            apiKeys: ["OpenAI": CloudAPIKeyRecord(account: "OpenAI", value: "sk-super-secret-value-123", revision: 1, updatedAt: Date(), deviceID: "dev1", deleted: false)]
        )

        let enc1 = try vault.encrypt(payload, category: .credentials, accountHash: hash, masterKey: created.masterKey)
        let enc2 = try vault.encrypt(payload, category: .credentials, accountHash: hash, masterKey: created.masterKey)
        XCTAssertNotEqual(enc1, enc2, "Each encryption must use a unique nonce")

        // Ensure zero plaintext secret leakage in ciphertext envelope.
        let rawString = String(decoding: enc1, as: UTF8.self)
        XCTAssertFalse(rawString.contains("sk-super-secret-value-123"))
        XCTAssertFalse(rawString.contains("0123456789abcdef0123456789abcdef"))

        // Round-trip decrypt.
        let (decrypted, _) = try vault.decrypt(CloudCredentialsPayload.self, from: enc1, expectedCategory: .credentials, accountHash: hash, masterKey: created.masterKey)
        XCTAssertEqual(decrypted.apiKeys["OpenAI"]?.value, "sk-super-secret-value-123")

        // Wrong category AAD must fail.
        XCTAssertThrowsError(
            try vault.decrypt(CloudCredentialsPayload.self, from: enc1, expectedCategory: .history, accountHash: hash, masterKey: created.masterKey)
        )

        // Wrong account binding must fail.
        XCTAssertThrowsError(
            try vault.decrypt(CloudCredentialsPayload.self, from: enc1, expectedCategory: .credentials, accountHash: otherHash, masterKey: created.masterKey)
        )

        // Corrupted envelope must fail.
        var tampered = enc1
        tampered[tampered.count - 5] ^= 0xFF
        XCTAssertThrowsError(
            try vault.decrypt(CloudCredentialsPayload.self, from: tampered, expectedCategory: .credentials, accountHash: hash, masterKey: created.masterKey)
        )

        // Cross-device unlock using recovery key works on a fresh Keychain.
        let freshVault = CredentialVault(keychain: InMemoryKeychainStore())
        let unlocked = try freshVault.unlockVault(recoveryKey: created.recoveryKey, wrapped: created.wrapped, accountHash: hash)
        let (restored, _) = try freshVault.decrypt(CloudCredentialsPayload.self, from: enc1, expectedCategory: .credentials, accountHash: hash, masterKey: unlocked)
        XCTAssertEqual(restored.apiKeys["OpenAI"]?.value, "sk-super-secret-value-123")

        // Wrong recovery key must fail.
        let other = try freshVault.createNewVault(accountHash: otherHash)
        XCTAssertThrowsError(
            try freshVault.unlockVault(recoveryKey: other.recoveryKey, wrapped: created.wrapped, accountHash: hash, persist: false)
        )
    }

    // MARK: Preference Serialization & Merge

    func testPreferencesAllowlistExcludesSensitiveAndRuntimeKeys() {
        let defaults = makeDefaults()
        defaults.set("OLED Black", forKey: "theme")
        defaults.set(0x16BCD6, forKey: "accentRGB")
        defaults.set(0x0B132B, forKey: "backgroundRGB")
        defaults.set(0x1C2541, forKey: "surfaceRGB")
        defaults.set(0xFF8A32, forKey: "badgeRGB")
        defaults.set(0x16181D, forKey: "chatOverlayRGB")
        defaults.set(true, forKey: "autoplay")
        defaults.set(true, forKey: "classicMiniPlayer")
        // Disallowed keys that must never enter preferences payload:
        defaults.set(true, forKey: "private")
        defaults.set(true, forKey: "youtubeWriteGrant")
        defaults.set(true, forKey: "youtubeDriveGrant")
        defaults.set("secret-should-never-sync", forKey: "iosOAuthClient")
        defaults.set(Data("flow".utf8), forKey: "flowProfileV3")

        let snapshot = CloudPreferencesPayload.readLocal(
            from: defaults,
            previous: nil,
            deviceID: "devA",
            treatAllNonDefaultAsExplicit: true
        )
        XCTAssertEqual(snapshot.settings["theme"]?.value, .string("OLED Black"))
        XCTAssertEqual(snapshot.settings["accentRGB"]?.value, .int(0x16BCD6))
        XCTAssertEqual(snapshot.settings["backgroundRGB"]?.value, .int(0x0B132B))
        XCTAssertEqual(snapshot.settings["surfaceRGB"]?.value, .int(0x1C2541))
        XCTAssertEqual(snapshot.settings["badgeRGB"]?.value, .int(0xFF8A32))
        XCTAssertEqual(snapshot.settings["chatOverlayRGB"]?.value, .int(0x16181D))
        XCTAssertEqual(snapshot.settings["autoplay"]?.value, .bool(true))
        XCTAssertEqual(snapshot.settings["classicMiniPlayer"]?.value, .bool(true))
        XCTAssertNil(snapshot.settings["private"])
        XCTAssertNil(snapshot.settings["youtubeWriteGrant"])
        XCTAssertNil(snapshot.settings["youtubeDriveGrant"])
        XCTAssertNil(snapshot.settings["iosOAuthClient"])
        XCTAssertNil(snapshot.settings["flowProfileV3"])
    }

    func testFreshInstallDefaultsDoNotOverwriteExplicitRemotePreferences() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let remote = CloudPreferencesPayload(settings: [
            "theme": CloudSettingEntry(value: .string("OLED Black"), revision: 2, updatedAt: t, deviceID: "devA", isExplicit: true),
            "autoplay": CloudSettingEntry(value: .bool(true), revision: 1, updatedAt: t, deviceID: "devA", isExplicit: true),
        ])
        let freshLocal = CloudPreferencesPayload(settings: [
            "theme": CloudSettingEntry(value: .string("Dark"), revision: 99, updatedAt: t.addingTimeInterval(500), deviceID: "devB", isExplicit: false),
            "autoplay": CloudSettingEntry(value: .bool(false), revision: 99, updatedAt: t.addingTimeInterval(500), deviceID: "devB", isExplicit: false),
        ])
        let merged = CloudMerge.mergePreferences(local: freshLocal, remote: remote)
        XCTAssertEqual(merged.settings["theme"]?.value, .string("OLED Black"))
        XCTAssertEqual(merged.settings["autoplay"]?.value, .bool(true))
    }

    // MARK: Library Merge & Deletion Propagation

    func testLibraryMergeConcurrentEditsAndDeletionPropagation() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(10)
        let c1 = Clip(id: "vid1", title: "Video 1", channel: "Ch1", channelID: "UC1")
        let c2 = Clip(id: "vid2", title: "Video 2", channel: "Ch2", channelID: "UC2")
        let c3 = Clip(id: "vid3", title: "Video 3", channel: "Ch3", channelID: "UC3")

        var libA = LibraryData()
        libA.saved = [c1, c2]
        libA.lists = ["Favorites": [c1]]
        let basePayload = CloudLibraryPayload.build(from: libA, previous: nil, deviceID: "devA", now: t0)

        // Device A deletes vid1 and adds vid3 to Favorites.
        var devALib = libA
        devALib.saved = [c2]
        devALib.lists = ["Favorites": [c1, c3]]
        let payloadA = CloudLibraryPayload.build(from: devALib, previous: basePayload, deviceID: "devA", now: t1)

        // Device B concurrently adds vid3 to Watch Later and vid2 to Favorites (does NOT touch vid1).
        var devBLib = libA
        devBLib.saved = [c1, c2, c3]
        devBLib.lists = ["Favorites": [c1, c2]]
        let payloadB = CloudLibraryPayload.build(from: devBLib, previous: basePayload, deviceID: "devB", now: t1)

        let merged = CloudMerge.mergeLibrary(local: payloadA, remote: payloadB)
        var applied = LibraryData()
        merged.apply(into: &applied)

        // vid1 MUST stay deleted (tombstone propagated), while c2 and c3 remain saved!
        XCTAssertFalse(applied.saved.contains { $0.id == "vid1" })
        XCTAssertTrue(applied.saved.contains { $0.id == "vid2" })
        XCTAssertTrue(applied.saved.contains { $0.id == "vid3" })

        // Playlist membership merges additions from both devices.
        let favIDs = Set((applied.lists["Favorites"] ?? []).map(\.id))
        XCTAssertEqual(favIDs, Set(["vid1", "vid2", "vid3"]))
    }

    // MARK: FlowNeuro & Music Deduplication

    func testFlowNeuroMergePreventsDuplicateEventDoubleCounting() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clip = Clip(id: "dQw4w9WgXcQ", title: "Swift Concurrency Deep Dive", channel: "Tech", channelID: "UCtech123456789012345678")
        let evt = FlowCloudEvent(
            id: "evt_unique_1",
            kind: .like,
            clip: clip,
            deviceID: "devA",
            timestamp: now
        )
        var baseState = FlowState()
        evt.apply(to: &baseState)
        let baselineInteractions = baseState.home.interactions

        let payloadA = CloudFlowPayload(
            revision: 1,
            updatedAt: now,
            deviceID: "devA",
            flowState: baseState,
            homeQuality: HomeQualityState(),
            recentEvents: [evt],
            appliedEventIDs: [evt.id]
        )
        let payloadB = CloudFlowPayload(
            revision: 1,
            updatedAt: now,
            deviceID: "devB",
            flowState: baseState,
            homeQuality: HomeQualityState(),
            recentEvents: [evt],
            appliedEventIDs: []
        )

        let merged = CloudMerge.mergeFlow(local: payloadA, remote: payloadB, lastSyncedRevision: 0)
        XCTAssertEqual(merged.flowState.home.interactions, baselineInteractions, "Duplicate event ID must not be replayed twice")

        // Distinct concurrent event on the secondary device must still be replayed once.
        let clip2 = Clip(id: "M7lc1UVf-VE", title: "YouTube Data API Overview", channel: "Google", channelID: "UCgoogle1234567890123456")
        let evt2 = FlowCloudEvent(
            id: "evt_unique_2",
            kind: .like,
            clip: clip2,
            deviceID: "devB",
            timestamp: now.addingTimeInterval(5)
        )
        var stateB = baseState
        evt2.apply(to: &stateB)
        let concurrentB = CloudFlowPayload(
            revision: 1,
            updatedAt: now.addingTimeInterval(5),
            deviceID: "devB",
            flowState: stateB,
            homeQuality: HomeQualityState(),
            recentEvents: [evt, evt2],
            appliedEventIDs: [evt.id, evt2.id]
        )
        let clip3 = Clip(id: "aqz-KE-bpKQ", title: "Big Buck Bunny", channel: "Blender", channelID: "UCblender123456789012345")
        let evt3 = FlowCloudEvent(
            id: "evt_unique_3",
            kind: .like,
            clip: clip3,
            deviceID: "devA",
            timestamp: now.addingTimeInterval(6)
        )
        var stateA = baseState
        evt3.apply(to: &stateA)
        let concurrentA = CloudFlowPayload(
            revision: 1,
            updatedAt: now.addingTimeInterval(6),
            deviceID: "devA",
            flowState: stateA,
            homeQuality: HomeQualityState(),
            recentEvents: [evt, evt3],
            appliedEventIDs: [evt.id, evt3.id]
        )
        let mergedConcurrent = CloudMerge.mergeFlow(local: concurrentA, remote: concurrentB, lastSyncedRevision: 0)
        XCTAssertEqual(mergedConcurrent.flowState.home.interactions, baselineInteractions + 2, "Both distinct concurrent events should be represented exactly once")
        XCTAssertEqual(Set(mergedConcurrent.appliedEventIDs), Set([evt.id, evt2.id, evt3.id]))
    }

    func testMusicHistoryMergeDeduplicatesTimestamps() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        var m1 = FlowMusic()
        let song = Clip(id: "song1", title: "Track One", channel: "Artist - Topic", channelID: "UCartist1", category: "Music")
        m1.tracks["song1"] = song
        m1.history["song1"] = [t]
        m1.blocked = ["blockedA"]

        var m2 = FlowMusic()
        m2.tracks["song1"] = song
        m2.history["song1"] = [t, t.addingTimeInterval(3600)]
        m2.blocked = ["blockedB"]

        let p1 = CloudFlowPayload(revision: 2, updatedAt: t, deviceID: "devA", flowState: FlowState(music: m1), homeQuality: HomeQualityState())
        let p2 = CloudFlowPayload(revision: 1, updatedAt: t, deviceID: "devB", flowState: FlowState(music: m2), homeQuality: HomeQualityState())
        let merged = CloudMerge.mergeFlow(local: p1, remote: p2, lastSyncedRevision: 0)
        XCTAssertEqual(merged.flowState.music?.history["song1"]?.count, 2)
        XCTAssertEqual(merged.flowState.music?.blocked, Set(["blockedA", "blockedB"]))
    }

    func testSpotifyExtendedHistoryMergePreservesImportedProfileWithConcurrentEvents() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)

        var imported = FlowMusic()
        imported.mergeSpotifyPlays([
            SpotifyPlayEvent(artist: "Fleetwood Mac", track: "Dreams", playedAt: t.addingTimeInterval(-300), msPlayed: 250_000),
            SpotifyPlayEvent(artist: "Tame Impala", track: "Let It Happen", playedAt: t.addingTimeInterval(-60), msPlayed: 240_000),
        ], now: t)
        imported.spotifyImport = FlowMusic.SpotifyImportSummary(plays: 2, artists: 2, tracks: 2, importedAt: t)

        var remoteMusic = FlowMusic()
        let song = Clip(id: "musicclip01", title: "Track One", channel: "Other Artist - Topic", channelID: "UCother", category: "Music")
        remoteMusic.listen(song, to: 0.9, now: t.addingTimeInterval(-120))

        let localPayload = CloudFlowPayload(
            revision: 1,
            updatedAt: t,
            deviceID: "devA",
            flowState: FlowState(music: imported),
            homeQuality: HomeQualityState()
        )
        let concurrentEvent = FlowCloudEvent(
            id: "evt-music-listen",
            kind: .musicListen,
            clip: song,
            fraction: 0.9,
            deviceID: "devB",
            timestamp: t
        )
        let remotePayload = CloudFlowPayload(
            revision: 5,
            updatedAt: t,
            deviceID: "devB",
            flowState: FlowState(music: remoteMusic),
            homeQuality: HomeQualityState(),
            recentEvents: [concurrentEvent],
            appliedEventIDs: [concurrentEvent.id]
        )

        // Even with remote at a higher revision, merge preserves imported Spotify artists, seed tracks, graph, rotation, plays, and import summary.
        let merged = CloudMerge.mergeFlow(local: localPayload, remote: remotePayload, lastSyncedRevision: 0)
        XCTAssertNotNil(merged.flowState.music?.artists["fleetwood mac"])
        XCTAssertNotNil(merged.flowState.music?.artists["tame impala"])
        XCTAssertEqual(merged.flowState.music?.seedTracks?.count, 2)
        XCTAssertEqual(merged.flowState.music?.graph[imported.pair("fleetwood mac", "tame impala")], 1)
        XCTAssertEqual(merged.flowState.music?.plays, 2)
        XCTAssertEqual(merged.flowState.music?.spotifyImport, imported.spotifyImport)
        XCTAssertNotNil(merged.flowState.music?.artists["UCother"])

        // Reverse direction when local has the concurrent .musicListen event and remote holds the Spotify import.
        let mergedRev = CloudMerge.mergeFlow(local: remotePayload, remote: localPayload, lastSyncedRevision: 0)
        XCTAssertNotNil(mergedRev.flowState.music?.artists["fleetwood mac"])
        XCTAssertEqual(mergedRev.flowState.music?.spotifyImport, imported.spotifyImport)
        XCTAssertEqual(mergedRev.flowState.music?.graph[imported.pair("fleetwood mac", "tame impala")], 1)

        // Same import summary re-merged does not double-count.
        let idempotent = CloudMerge.mergeFlow(local: merged, remote: localPayload, lastSyncedRevision: merged.revision)
        XCTAssertEqual(idempotent.flowState.music?.plays, 2)
        XCTAssertEqual(idempotent.flowState.music?.spotifyImport?.plays, 2)
    }

    // MARK: End-to-End Sync, Fresh Reinstall Restoration & Account Isolation

    @MainActor
    func testEditsDuringSyncRemainLocalAndPending() async throws {
        let drive = MockDriveClient()
        let host = MockCloudHost(accountID:"UCconcurrent",hasDrive:false)
        let cloud = CloudSyncCoordinator(drive:drive,keychain:InMemoryKeychainStore(),
                                         defaults:makeDefaults(),deviceID:"dev",ephemeral:true)
        cloud.attach(host:host)
        cloud.setEnabled(true)
        host.hasDriveScope = true
        _ = try await cloud.setupNewVault()
        let clip = Clip(id:"new",title:"Saved during sync")
        host.flow.record(.like,clip:clip)
        cloud.recordFlowEvent(FlowCloudEvent(id:"before",kind:.like,clip:clip,deviceID:"dev",timestamp:Date()))
        await drive.onNextList {
            host.library.saved = [clip]
            cloud.markDirty(.library)
            host.flow.record(.save,clip:clip)
            cloud.recordFlowEvent(FlowCloudEvent(id:"during",kind:.save,clip:clip,deviceID:"dev",timestamp:Date()))
        }
        await cloud.syncNow(force:true)
        XCTAssertEqual(host.library.saved,[clip])
        XCTAssertTrue(cloud.journal.isDirty(.library))
        XCTAssertTrue(cloud.journal.isDirty(.flowNeuro))
        XCTAssertEqual(cloud.journal.pendingFlowEvents.map(\.id),["during"])
        await cloud.syncNow(force:true)
        XCTAssertTrue(cloud.journal.pendingFlowEvents.isEmpty)
        XCTAssertEqual(host.library.saved,[clip])
    }

    @MainActor
    func testEndToEndBackupAndFreshInstallRestore() async throws {
        let drive = MockDriveClient()
        let kcA = InMemoryKeychainStore()
        let defaultsA = makeDefaults()
        defaultsA.set("OLED Black", forKey: "theme")
        defaultsA.set(0x3DBC73, forKey: "accentRGB")
        defaultsA.set(true, forKey: "flowNeuro")

        let hostA = MockCloudHost(accountID: "UCaccount_one_1234567890")
        let savedClip = Clip(id: "saved1", title: "Saved Video", channel: "Creator", channelID: "UCcreator1")
        hostA.library.saved = [savedClip]
        hostA.library.history = [savedClip]
        hostA.library.recent = ["swift concurrency"]
        hostA.library.watchedIDs = ["saved1"]
        hostA.apiKeys = ["OpenAI": "sk-test-openai-key-987"]
        hostA.spotifyClientID = "abcdef0123456789abcdef0123456789"
        hostA.spotifyOAuth = CloudSpotifyOAuthRecord(
            clientID: "abcdef0123456789abcdef0123456789",
            refreshToken: "spotify-refresh-secret-xyz",
            revision: 1,
            issuedAt: Date(),
            rotatedAt: Date(),
            deviceID: "devA",
            revoked: false
        )
        hostA.flow.record(.like, clip: savedClip)

        let cloudA = CloudSyncCoordinator(drive: drive, keychain: kcA, defaults: defaultsA, deviceID: "devA", ephemeral: true)
        cloudA.attach(host: hostA)
        cloudA.setEnabled(true)
        cloudA.setCategoryEnabled(true, for: .history)
        cloudA.setCategoryEnabled(true, for: .apiKeys)
        cloudA.setCategoryEnabled(true, for: .oauthCredentials)
        let recoveryKey = try await cloudA.setupNewVault()
        await cloudA.syncNow(force: true)

        // Verify zero plaintext credentials landed in Google Drive.
        for (_, data) in await drive.allEntries() {
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("sk-test-openai-key-987"))
            XCTAssertFalse(text.contains("spotify-refresh-secret-xyz"))
            XCTAssertFalse(text.contains(recoveryKey))
        }

        // Simulate fresh install on Device B.
        let kcB = InMemoryKeychainStore()
        let defaultsB = makeDefaults()
        let hostB = MockCloudHost(accountID: "UCaccount_one_1234567890")
        let cloudB = CloudSyncCoordinator(drive: drive, keychain: kcB, defaults: defaultsB, deviceID: "devB", ephemeral: true)
        cloudB.attach(host: hostB)
        cloudB.setEnabled(true)
        cloudB.setCategoryEnabled(true, for: .history)
        cloudB.setCategoryEnabled(true, for: .apiKeys)
        cloudB.setCategoryEnabled(true, for: .oauthCredentials)
        await cloudB.syncNow(force: true)

        // Before unlocking vault: non-sensitive prefs & library restore, encrypted vault prompts unlock.
        XCTAssertEqual(defaultsB.string(forKey: "theme"), "OLED Black")
        XCTAssertEqual(defaultsB.integer(forKey: "accentRGB"), 0x3DBC73)
        XCTAssertEqual(hostB.library.saved, [savedClip])
        XCTAssertEqual(cloudB.phase, .needsRecoveryKeyUnlock)
        XCTAssertNil(hostB.apiKeys["OpenAI"])

        // Unlock with recovery key -> encrypted history, FlowNeuro, API keys and Spotify OAuth restore!
        try await cloudB.unlockWithRecoveryKey(recoveryKey)
        XCTAssertEqual(cloudB.phase, .idle)
        XCTAssertEqual(hostB.apiKeys["OpenAI"], "sk-test-openai-key-987")
        XCTAssertEqual(hostB.spotifyClientID, "abcdef0123456789abcdef0123456789")
        XCTAssertEqual(hostB.spotifyOAuth?.refreshToken, "spotify-refresh-secret-xyz")
        XCTAssertEqual(hostB.library.history, [savedClip])
        XCTAssertEqual(hostB.library.recent, ["swift concurrency"])
        XCTAssertEqual(hostB.flow.home.interactions, hostA.flow.home.interactions)
    }

    @MainActor
    func testIncompatibleSchemaPreservesRemoteArchive() async throws {
        let drive = MockDriveClient()
        let accountID = "UCfuture_schema_account"
        let futureManifest = CloudManifest(
            schemaVersion: 99,
            minCompatibleSchemaVersion: 99,
            accountHash: CloudAccountIdentity.hash(accountID),
            revision: 5,
            createdAt: Date(),
            updatedAt: Date(),
            updatedByDeviceID: "futureDev"
        )
        let data = try CloudJSON.makeEncoder().encode(futureManifest)
        _ = await drive.seedRaw(name: CloudSchema.manifestFileName, content: data)

        let host = MockCloudHost(accountID: accountID)
        let cloud = CloudSyncCoordinator(drive: drive, keychain: InMemoryKeychainStore(), defaults: makeDefaults(), deviceID: "oldDev", ephemeral: true)
        cloud.attach(host: host)
        cloud.setEnabled(true)
        await cloud.syncNow(force: true)

        XCTAssertEqual(cloud.phase, .incompatibleSchema(99))
        // Remote manifest must remain untouched at revision 5.
        let rawManifest = await drive.rawData(named: CloudSchema.manifestFileName)
        let stillRaw = try XCTUnwrap(rawManifest)
        let stillManifest = try CloudJSON.makeDecoder().decode(CloudManifest.self, from: stillRaw)
        XCTAssertEqual(stillManifest.revision, 5)
        XCTAssertEqual(stillManifest.schemaVersion, 99)
    }

    @MainActor
    func testAccountSwitchingIsolatesKeysAndPendingChanges() async throws {
        let drive = MockDriveClient()
        let kc = InMemoryKeychainStore()
        let defaults = makeDefaults()
        let host = MockCloudHost(accountID: "UCaccount_alpha")
        let cloud = CloudSyncCoordinator(drive: drive, keychain: kc, defaults: defaults, deviceID: "dev1", ephemeral: true)
        cloud.attach(host: host)
        cloud.setEnabled(true)
        let hashA = try XCTUnwrap(cloud.activeAccountHash)
        cloud.markDirty(.library)
        XCTAssertEqual(cloud.pendingChangeCount, 1)

        // Switch to Account B.
        host.currentAccountID = "UCaccount_beta"
        cloud.refreshAccountBinding()
        let hashB = try XCTUnwrap(cloud.activeAccountHash)
        XCTAssertNotEqual(hashA, hashB)
        XCTAssertEqual(cloud.pendingChangeCount, 0)
        XCTAssertFalse(cloud.preferences.enabled)
        XCTAssertFalse(cloud.vaultUnlocked)

        // Switching back preserves Account A's isolated pending journal.
        host.currentAccountID = "UCaccount_alpha"
        cloud.refreshAccountBinding()
        XCTAssertEqual(cloud.pendingChangeCount, 1)
    }

    @MainActor
    func testPrivateModeExcludesHistoryAndFlowEvents() async throws {
        let drive = MockDriveClient()
        let host = MockCloudHost(accountID: "UCprivate_test")
        host.isPrivateMode = true
        let cloud = CloudSyncCoordinator(drive: drive, keychain: InMemoryKeychainStore(), defaults: makeDefaults(), deviceID: "dev1", ephemeral: true)
        cloud.attach(host: host)
        cloud.setEnabled(true)
        cloud.setCategoryEnabled(true, for: .history)
        let clip = Clip(id: "priv1", title: "Private Video")
        cloud.recordFlowEvent(FlowCloudEvent(id: "e1", kind: .like, clip: clip, deviceID: "dev1", timestamp: Date()))
        cloud.markDirty(.history)
        XCTAssertEqual(cloud.pendingChangeCount, 0)
    }

    func testDisallowedGoogleOAuthKeyIsFlagged() {
        let bad = CloudCredentialsPayload(apiKeys: [
            "io.github.pdmiv.Tuba.YouTubeOAuth": CloudAPIKeyRecord(account: "YouTubeOAuth", value: "tok", revision: 1, updatedAt: Date(), deviceID: "d", deleted: false)
        ])
        XCTAssertTrue(bad.containsDisallowedProviderKeys())
    }

    @MainActor
    func testLibraryPositionAndProgressMarkHistoryDirty() {
        let library = Library(ephemeral: true)
        let previousPrivate = library.privateMode
        defer { library.privateMode = previousPrivate }
        library.privateMode = false
        var notifications = 0
        library.onHistoryChanged = { notifications += 1 }

        var positionOnly = library.data
        positionOnly.position["vid1"] = 42
        library.data = positionOnly
        XCTAssertEqual(notifications, 1)

        var progressOnly = library.data
        progressOnly.progress["vid1"] = 0.5
        library.data = progressOnly
        XCTAssertEqual(notifications, 2)

        library.privateMode = true
        var privateUpdate = library.data
        privateUpdate.position["vid1"] = 99
        library.data = privateUpdate
        XCTAssertEqual(notifications, 2)
    }
}
