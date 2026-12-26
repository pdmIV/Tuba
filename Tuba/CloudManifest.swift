import CryptoKit
import Foundation

enum CloudSchema {
    static let currentVersion = 1
    static let minCompatibleVersion = 1
    static let envelopeVersion = 1
    static let manifestFileName = "tuba-manifest.json"
    static let maxPayloadBytes = 20 * 1024 * 1024
}

enum CloudCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case preferences
    case library
    case history
    case flowNeuro
    case apiKeys
    case oauthCredentials

    var id: String { rawValue }

    var storageFileName: String {
        switch self {
        case .preferences: "tuba-preferences.json"
        case .library: "tuba-library.json"
        case .history: "tuba-history.enc"
        case .flowNeuro: "tuba-flowneuro.enc"
        case .apiKeys, .oauthCredentials: "tuba-credentials.enc"
        }
    }

    /// Logical Drive file category (apiKeys and oauthCredentials share the encrypted vault file).
    var fileGroup: CloudFileGroup {
        switch self {
        case .preferences: .preferences
        case .library: .library
        case .history: .history
        case .flowNeuro: .flowNeuro
        case .apiKeys, .oauthCredentials: .credentials
        }
    }

    var requiresEncryption: Bool {
        switch self {
        case .preferences, .library: false
        case .history, .flowNeuro, .apiKeys, .oauthCredentials: true
        }
    }

    var defaultEnabled: Bool {
        switch self {
        case .preferences, .library, .flowNeuro: true
        case .history, .apiKeys, .oauthCredentials: false
        }
    }

    var displayName: String {
        switch self {
        case .preferences: "Application preferences"
        case .library: "Local library"
        case .history: "Watch & search history"
        case .flowNeuro: "FlowNeuro intelligence"
        case .apiKeys: "API keys & integrations"
        case .oauthCredentials: "Eligible OAuth credentials"
        }
    }

    var summary: String {
        switch self {
        case .preferences: "Theme, colors, playback, feed, language, Transcript Insights and alert settings."
        case .library: "Watch Later, local likes, dislikes, follows, hidden videos and local playlists."
        case .history: "Encrypted local watch history, progress positions and recent searches (opt-in)."
        case .flowNeuro: "Encrypted video, Shorts, Music (including imported Spotify history) and HomeQuality personalization profiles."
        case .apiKeys: "Encrypted OpenAI, custom server keys and Spotify Client ID (opt-in)."
        case .oauthCredentials: "Encrypted Spotify refresh token only. Google tokens are never synced (opt-in)."
        }
    }
}

enum CloudFileGroup: String, CaseIterable, Codable, Identifiable, Sendable {
    case preferences
    case library
    case history
    case flowNeuro
    case credentials

    var id: String { rawValue }

    var fileName: String {
        switch self {
        case .preferences: "tuba-preferences.json"
        case .library: "tuba-library.json"
        case .history: "tuba-history.enc"
        case .flowNeuro: "tuba-flowneuro.enc"
        case .credentials: "tuba-credentials.enc"
        }
    }

    var isEncrypted: Bool {
        switch self {
        case .preferences, .library: false
        case .history, .flowNeuro, .credentials: true
        }
    }

    var schemaVersion: Int { CloudSchema.currentVersion }
}

enum CloudAccountIdentity {
    /// Non-reversible account binding hash used in manifests and AEAD associated data.
    static func hash(_ accountID: String) -> String {
        let digest = SHA256.hash(data: Data("tuba-account-v1:\(accountID)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct CloudCategoryMetadata: Codable, Equatable, Sendable {
    var fileID: String?
    var revision: Int64
    var updatedAt: Date
    var updatedByDeviceID: String
    var schemaVersion: Int
    var envelopeVersion: Int?
    var sha256: String
    var byteSize: Int
    var keyID: String?
    var deletedAt: Date?
}

struct CloudWrappedMasterKey: Codable, Equatable, Sendable {
    var version: Int = CloudSchema.envelopeVersion
    var algorithm: String = "AES-256-GCM"
    var kdf: String = "HKDF-SHA256"
    var keyID: String
    var accountHash: String
    var salt: String
    var nonce: String
    var ciphertext: String
    var createdAt: Date
}

struct CloudManifest: Codable, Equatable, Sendable {
    var schemaVersion: Int = CloudSchema.currentVersion
    var minCompatibleSchemaVersion: Int = CloudSchema.minCompatibleVersion
    var accountHash: String
    var revision: Int64 = 0
    var createdAt: Date
    var updatedAt: Date
    var updatedByDeviceID: String
    /// Public Google iOS OAuth client ID stored as non-secret configuration metadata only.
    var googleClientIDMetadata: String?
    /// Wrapped master encryption key. Plaintext recovery key and master key are never uploaded.
    var wrappedMasterKey: CloudWrappedMasterKey?
    var categories: [String: CloudCategoryMetadata] = [:]

    func metadata(for group: CloudFileGroup) -> CloudCategoryMetadata? {
        categories[group.rawValue]
    }

    mutating func setMetadata(_ meta: CloudCategoryMetadata, for group: CloudFileGroup) {
        categories[group.rawValue] = meta
    }

    var isCompatible: Bool {
        minCompatibleSchemaVersion <= CloudSchema.currentVersion
    }

    func validate(expectedAccountHash: String) throws {
        guard isCompatible else {
            throw CloudError.incompatibleSchema(remoteVersion: schemaVersion, minSupported: minCompatibleSchemaVersion)
        }
        guard accountHash == expectedAccountHash else {
            throw CloudError.accountMismatch
        }
    }
}

struct CloudSyncPreferences: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var syncPreferences: Bool = true
    var syncLibrary: Bool = true
    var syncHistory: Bool = false
    var syncFlowNeuro: Bool = true
    var syncAPIKeys: Bool = false
    var syncOAuthCredentials: Bool = false

    func isEnabled(_ category: CloudCategory) -> Bool {
        switch category {
        case .preferences: syncPreferences
        case .library: syncLibrary
        case .history: syncHistory
        case .flowNeuro: syncFlowNeuro
        case .apiKeys: syncAPIKeys
        case .oauthCredentials: syncOAuthCredentials
        }
    }

    mutating func setEnabled(_ value: Bool, for category: CloudCategory) {
        switch category {
        case .preferences: syncPreferences = value
        case .library: syncLibrary = value
        case .history: syncHistory = value
        case .flowNeuro: syncFlowNeuro = value
        case .apiKeys: syncAPIKeys = value
        case .oauthCredentials: syncOAuthCredentials = value
        }
    }

    var hasEncryptedCategoryEnabled: Bool {
        syncHistory || syncFlowNeuro || syncAPIKeys || syncOAuthCredentials
    }
}

struct CloudPendingJournal: Codable, Equatable, Sendable {
    var dirtyGroups: Set<String> = []
    var lastSyncedManifestRevision: Int64 = 0
    var lastSyncedAt: Date?
    var lastCheckedAt: Date?
    var knownRevisions: [String: Int64] = [:]
    var knownFileIDs: [String: String] = [:]
    var userModifiedPreferenceKeys: Set<String> = []
    var pendingFlowEvents: [FlowCloudEvent] = []
    var lastFailureMessage: String?
    var consecutiveFailures: Int = 0
    var nextRetryAt: Date?
    var dismissedConflictPrompt: Bool = false
    var initialUploadCompleted: Bool = false
    var knownMasterKeyID: String?

    func isDirty(_ group: CloudFileGroup) -> Bool {
        dirtyGroups.contains(group.rawValue)
    }

    mutating func markDirty(_ group: CloudFileGroup) {
        dirtyGroups.insert(group.rawValue)
    }

    mutating func clearDirty(_ group: CloudFileGroup) {
        dirtyGroups.remove(group.rawValue)
    }
}

enum CloudError: LocalizedError, Equatable, Sendable {
    case notSignedIn
    case accountUnavailable
    case driveScopeRequired
    case driveScopeRevoked
    case authExpired
    case offline
    case rateLimited(retryAfter: TimeInterval?)
    case timeout
    case serverError(Int)
    case api(Int)
    case invalidResponse
    case missingFile
    case corruptedPayload
    case incompatibleSchema(remoteVersion: Int, minSupported: Int)
    case accountMismatch
    case vaultLocked
    case recoveryKeyRequired
    case invalidRecoveryKey
    case vaultMismatch
    case keychainError
    case encryptionFailed
    case decryptionFailed
    case payloadTooLarge
    case cancelled
    case accountSwitched

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Sign in to your YouTube account to use Tuba Cloud."
        case .accountUnavailable: "Couldn’t determine your Google/YouTube account identifier yet. Refresh your account and retry."
        case .driveScopeRequired: "Authorize application-specific Google Drive access to enable Tuba Cloud."
        case .driveScopeRevoked: "Google Drive permission was revoked. Reauthorize Tuba Cloud to resume syncing."
        case .authExpired: "Your Google sign-in session expired. Sign in again to resume syncing."
        case .offline: "You’re offline. Local changes are saved and will sync automatically when connected."
        case .rateLimited: "Google Drive rate-limited this request. Tuba will retry automatically."
        case .timeout: "Google Drive timed out. Local changes are kept for retry."
        case .serverError(let code): "Google Drive is temporarily unavailable (HTTP \(code))."
        case .api(let code): "Google Drive returned an error (HTTP \(code))."
        case .invalidResponse: "Received an unexpected response from Google Drive."
        case .missingFile: "A cloud file could not be found in Google Drive appDataFolder."
        case .corruptedPayload: "Cloud data failed validation and was not applied."
        case .incompatibleSchema(let remote, _): "Your cloud archive uses a newer schema (v\(remote)). Update Tuba before syncing. Existing cloud data was preserved."
        case .accountMismatch: "Cloud data belongs to a different Google account and was not applied."
        case .vaultLocked: "Unlock your encrypted vault with your recovery key to sync or restore protected data."
        case .recoveryKeyRequired: "Enter your recovery key to unlock encrypted cloud data."
        case .invalidRecoveryKey: "That recovery key couldn’t unlock the cloud vault. Check every character and try again."
        case .vaultMismatch: "This device’s encryption key doesn’t match the cloud archive. Enter your recovery key or explicitly reset the vault."
        case .keychainError: "iOS couldn’t access the Keychain for Tuba Cloud encryption keys."
        case .encryptionFailed: "Couldn’t encrypt outgoing cloud data."
        case .decryptionFailed: "Couldn’t authenticate or decrypt cloud data."
        case .payloadTooLarge: "A cloud payload exceeded the safe size limit."
        case .cancelled: "Sync was cancelled."
        case .accountSwitched: "The active Google account changed during sync."
        }
    }

    var isRetryable: Bool {
        switch self {
        case .offline, .rateLimited, .timeout, .serverError: true
        default: false
        }
    }
}

enum CloudSyncPhase: Equatable, Sendable {
    case disabled
    case signedOut
    case needsAuthorization
    case needsRecoveryKeySetup
    case needsRecoveryKeyUnlock
    case idle
    case syncing(String)
    case offline
    case incompatibleSchema(Int)
    case error(String)

    var label: String {
        switch self {
        case .disabled: "Disabled"
        case .signedOut: "Sign in to YouTube required"
        case .needsAuthorization: "Drive authorization required"
        case .needsRecoveryKeySetup: "Recovery key setup required"
        case .needsRecoveryKeyUnlock: "Recovery key required"
        case .idle: "Up to date"
        case .syncing(let detail): detail
        case .offline: "Offline"
        case .incompatibleSchema(let v): "Update required (schema v\(v))"
        case .error: "Sync paused"
        }
    }
}

struct CloudPendingConflict: Equatable, Sendable {
    let remoteManifest: CloudManifest
    let hasRemoteCredentials: Bool
    let hasLocalCredentials: Bool
    let hasLocalData: Bool
    let message: String
}

enum CloudDeviceIdentity {
    private static let key = "tubaCloudDeviceID"

    static func current(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        defaults.set(generated, forKey: key)
        return generated
    }
}

enum CloudJSON {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
