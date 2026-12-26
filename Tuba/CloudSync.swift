import CryptoKit
import Foundation
import Observation

// MARK: - Local Snapshot I/O Bridge

struct CloudLocalStateSnapshot: Sendable {
    var accountID: String
    var googleClientID: String
    var defaultsSnapshot: CloudPreferencesPayload
    var libraryData: LibraryData
    var flowState: FlowState
    var homeQualityState: HomeQualityState
    var spotifyClientID: String?
    var spotifyOAuth: CloudSpotifyOAuthRecord?
    var apiKeys: [String: String]
}

struct CloudLocalCache: Codable, Equatable, Sendable {
    var preferences: CloudPreferencesPayload?
    var library: CloudLibraryPayload?
    var history: CloudHistoryPayload?
    var flow: CloudFlowPayload?
    var credentials: CloudCredentialsPayload?
}

@MainActor
protocol CloudSyncHost: AnyObject, Sendable {
    var currentAccountID: String? { get }
    var isAccountConnected: Bool { get }
    var hasDriveScope: Bool { get }
    var isPrivateMode: Bool { get }
    var googleClientID: String { get }

    func driveAccessToken() async throws -> String
    func notifyDriveScopeRevoked()
    func snapshotLibrary() -> LibraryData
    func applyLibrary(_ data: LibraryData)
    func snapshotFlow() -> FlowState
    func applyFlow(_ state: FlowState)
    func awaitPendingFlow() async
    func snapshotHomeQuality() -> HomeQualityState
    func applyHomeQuality(_ state: HomeQualityState)
    func readSpotifyClientID() -> String?
    func applySpotifyClientID(_ clientID: String)
    func readSpotifyOAuth() -> CloudSpotifyOAuthRecord?
    func applySpotifyOAuth(_ record: CloudSpotifyOAuthRecord)
    func readAPIKeys() -> [String: String]
    func applyAPIKey(_ value: String?, for account: String)
    func refreshPreferencesObservers()
}

extension CloudSyncHost {
    func awaitPendingFlow() async {}
}

// MARK: - Serialized Background Sync Worker

actor CloudSyncWorker {
    struct SyncOutcome: Sendable {
        var manifest: CloudManifest
        var cache: CloudLocalCache
        var journal: CloudPendingJournal
        var updatedPreferences: CloudPreferencesPayload?
        var updatedLibrary: CloudLibraryPayload?
        var updatedHistory: CloudHistoryPayload?
        var updatedFlow: CloudFlowPayload?
        var updatedCredentials: CloudCredentialsPayload?
        var needsRecoveryUnlock: Bool
        var skippedCategoriesDueToLock: Set<CloudFileGroup>
        var conflicts: CloudPendingConflict?
    }

    private let drive: any CloudDriveClient
    private let vault: CredentialVault
    private let deviceID: String

    init(drive: any CloudDriveClient, vault: CredentialVault, deviceID: String) {
        self.drive = drive
        self.vault = vault
        self.deviceID = deviceID
    }

    func fetchRemoteManifest(accountHash: String, token: String) async throws -> (manifest: CloudManifest, fileID: String, duplicateIDs: [String])? {
        let files = try await drive.listFiles(name: CloudSchema.manifestFileName, token: token)
        guard !files.isEmpty else { return nil }

        // Handle rare concurrent initial creation duplicates cleanly.
        var decoded: [(file: DriveFile, manifest: CloudManifest)] = []
        for file in files {
            do {
                let data = try await drive.downloadFile(fileID: file.id, token: token)
                let manifest = try CloudJSON.makeDecoder().decode(CloudManifest.self, from: data)
                try manifest.validate(expectedAccountHash: accountHash)
                decoded.append((file, manifest))
            } catch let error as CloudError {
                if case .incompatibleSchema = error { throw error }
                if error == .accountMismatch { throw error }
                // Skip unreadable duplicate if another valid manifest exists.
                continue
            } catch {
                continue
            }
        }
        guard !decoded.isEmpty else {
            throw CloudError.corruptedPayload
        }
        decoded.sort { a, b in
            if a.manifest.revision != b.manifest.revision { return a.manifest.revision > b.manifest.revision }
            if a.manifest.updatedAt != b.manifest.updatedAt { return a.manifest.updatedAt > b.manifest.updatedAt }
            return a.file.id < b.file.id
        }
        let winner = decoded[0]
        let duplicates = decoded.dropFirst().map(\.file.id)
        return (winner.manifest, winner.file.id, duplicates)
    }

    private func withFreshToken<T>(
        token: String,
        tokenProvider: (@Sendable () async throws -> String)?,
        _ op: (String) async throws -> T
    ) async throws -> (value: T, token: String) {
        do {
            return (try await op(token), token)
        } catch CloudError.authExpired {
            guard let tokenProvider else { throw CloudError.authExpired }
            let refreshed = try await tokenProvider()
            return (try await op(refreshed), refreshed)
        }
    }

    func performSync(
        accountHash: String,
        token: String,
        prefs: CloudSyncPreferences,
        journal initialJournal: CloudPendingJournal,
        cache initialCache: CloudLocalCache,
        local: CloudLocalStateSnapshot,
        masterKey: SymmetricKey?,
        forceAll: Bool,
        isPrivateMode: Bool,
        now: Date = Date(),
        tokenProvider: (@Sendable () async throws -> String)? = nil
    ) async throws -> SyncOutcome {
        var journal = initialJournal
        var cache = initialCache
        var activeToken = token
        var updatedPrefs: CloudPreferencesPayload?
        var updatedLibrary: CloudLibraryPayload?
        var updatedHistory: CloudHistoryPayload?
        var updatedFlow: CloudFlowPayload?
        var updatedCredentials: CloudCredentialsPayload?
        var needsRecoveryUnlock = false
        var skippedLocked = Set<CloudFileGroup>()
        var didModifyManifest = false
        var activeKey = masterKey

        // 1. Discover & validate manifest (merge duplicates if any)
        let (remoteInfo, tokenAfterManifest) = try await withFreshToken(
            token: activeToken,
            tokenProvider: tokenProvider
        ) { t in
            try await fetchRemoteManifest(accountHash: accountHash, token: t)
        }
        activeToken = tokenAfterManifest
        var manifest: CloudManifest
        var manifestFileID: String?
        let isInitialRemote = (remoteInfo == nil)

        if let remoteInfo {
            manifest = remoteInfo.manifest
            manifestFileID = remoteInfo.fileID
            // Best-effort cleanup of duplicate manifest files from concurrent initial writes.
            for dupID in remoteInfo.duplicateIDs {
                try? await drive.deleteFile(fileID: dupID, token: activeToken)
            }
        } else {
            manifest = CloudManifest(
                accountHash: accountHash,
                revision: 0,
                createdAt: now,
                updatedAt: now,
                updatedByDeviceID: deviceID,
                googleClientIDMetadata: local.googleClientID.isEmpty ? nil : local.googleClientID
            )
        }

        // Verify local key matches remote wrapped master key if remote archive is encrypted.
        if let remoteWrapped = manifest.wrappedMasterKey {
            if let key = activeKey {
                let localID = CredentialVault.keyID(for: key)
                if localID != remoteWrapped.keyID {
                    // Do NOT silently generate a replacement key when an encrypted archive exists.
                    activeKey = nil
                    needsRecoveryUnlock = true
                }
            } else {
                needsRecoveryUnlock = true
            }
        }

        // Refresh non-secret Google OAuth client ID metadata when present.
        if !local.googleClientID.isEmpty && manifest.googleClientIDMetadata != local.googleClientID {
            manifest.googleClientIDMetadata = local.googleClientID
            didModifyManifest = true
        }

        // 2. Discover all appDataFolder files for duplicate handling.
        let (allRemoteFiles, tokenAfterList) = try await withFreshToken(
            token: activeToken,
            tokenProvider: tokenProvider
        ) { t in
            try await drive.listFiles(name: nil, token: t)
        }
        activeToken = tokenAfterList
        let filesByName = Dictionary(grouping: allRemoteFiles, by: \.name)

        // 3. Preferences (unencrypted)
        if prefs.syncPreferences {
            let group = CloudFileGroup.preferences
            let shouldPush = forceAll || journal.isDirty(group) || isInitialRemote
            let remoteMeta = manifest.metadata(for: group)
            let remoteChanged = remoteMeta.map { $0.revision > (journal.knownRevisions[group.rawValue] ?? 0) } ?? false

            if shouldPush || remoteChanged || (isInitialRemote == false && cache.preferences == nil && remoteMeta != nil) {
                let remotePayload = try await loadUnencryptedGroup(
                    CloudPreferencesPayload.self,
                    group: group,
                    manifest: manifest,
                    files: filesByName[group.fileName] ?? [],
                    token: activeToken
                ) { a, b in CloudMerge.mergePreferences(local: a, remote: b) }

                let merged: CloudPreferencesPayload
                if let remotePayload {
                    merged = CloudMerge.mergePreferences(local: local.defaultsSnapshot, remote: remotePayload)
                } else {
                    merged = local.defaultsSnapshot
                }

                // Upload only if we have local changes or remote lacks the file.
                let needsUpload = (remotePayload == nil && merged.hasExplicitSettings) ||
                    (remotePayload != nil && merged != remotePayload) ||
                    (shouldPush && !isInitialRemote && remotePayload == nil && merged.hasExplicitSettings)
                if needsUpload {
                    let meta = try await uploadGroup(
                        merged,
                        group: group,
                        existingFileID: remoteMeta?.fileID ?? filesByName[group.fileName]?.first?.id,
                        previousRevision: remoteMeta?.revision ?? 0,
                        accountHash: accountHash,
                        token: activeToken,
                        now: now
                    )
                    manifest.setMetadata(meta, for: group)
                    journal.knownRevisions[group.rawValue] = meta.revision
                    if let fid = meta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                    didModifyManifest = true
                } else if let remoteMeta {
                    journal.knownRevisions[group.rawValue] = remoteMeta.revision
                    if let fid = remoteMeta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                }

                // Clean up any duplicate Drive files for this group.
                await cleanupDuplicates(files: filesByName[group.fileName] ?? [], keeping: manifest.metadata(for: group)?.fileID, token: activeToken)

                cache.preferences = merged
                updatedPrefs = merged
                journal.clearDirty(group)
                journal.userModifiedPreferenceKeys.removeAll()
            }
        }

        // 4. Library (unencrypted record-level with tombstones)
        if prefs.syncLibrary {
            let group = CloudFileGroup.library
            let shouldPush = forceAll || journal.isDirty(group) || isInitialRemote
            let remoteMeta = manifest.metadata(for: group)
            let remoteChanged = remoteMeta.map { $0.revision > (journal.knownRevisions[group.rawValue] ?? 0) } ?? false

            if shouldPush || remoteChanged || (cache.library == nil && remoteMeta != nil) {
                let localPayload = CloudLibraryPayload.build(
                    from: local.libraryData,
                    previous: cache.library,
                    deviceID: deviceID,
                    now: now
                )
                let remotePayload = try await loadUnencryptedGroup(
                    CloudLibraryPayload.self,
                    group: group,
                    manifest: manifest,
                    files: filesByName[group.fileName] ?? [],
                    token: activeToken
                ) { a, b in CloudMerge.mergeLibrary(local: a, remote: b) }

                let merged = remotePayload.map { CloudMerge.mergeLibrary(local: localPayload, remote: $0) } ?? localPayload
                let needsUpload = (remotePayload == nil && !merged.isEmpty) ||
                    (remotePayload != nil && merged != remotePayload)

                if needsUpload {
                    let meta = try await uploadGroup(
                        merged,
                        group: group,
                        existingFileID: remoteMeta?.fileID ?? filesByName[group.fileName]?.first?.id,
                        previousRevision: remoteMeta?.revision ?? 0,
                        accountHash: accountHash,
                        token: activeToken,
                        now: now
                    )
                    manifest.setMetadata(meta, for: group)
                    journal.knownRevisions[group.rawValue] = meta.revision
                    if let fid = meta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                    didModifyManifest = true
                } else if let remoteMeta {
                    journal.knownRevisions[group.rawValue] = remoteMeta.revision
                    if let fid = remoteMeta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                }

                await cleanupDuplicates(files: filesByName[group.fileName] ?? [], keeping: manifest.metadata(for: group)?.fileID, token: activeToken)

                cache.library = merged
                updatedLibrary = merged
                journal.clearDirty(group)
            }
        }

        // 5. Watch & Search History (encrypted, opt-in, excluded in private mode)
        if prefs.syncHistory && !isPrivateMode {
            let group = CloudFileGroup.history
            if let key = activeKey {
                let shouldPush = forceAll || journal.isDirty(group) || isInitialRemote
                let remoteMeta = manifest.metadata(for: group)
                let remoteChanged = remoteMeta.map { $0.revision > (journal.knownRevisions[group.rawValue] ?? 0) } ?? false

                if shouldPush || remoteChanged || (cache.history == nil && remoteMeta != nil) {
                    let localPayload = CloudHistoryPayload.build(
                        from: local.libraryData,
                        previous: cache.history,
                        deviceID: deviceID,
                        now: now
                    )
                    let remotePayload = try await loadEncryptedGroup(
                        CloudHistoryPayload.self,
                        group: group,
                        manifest: manifest,
                        files: filesByName[group.fileName] ?? [],
                        accountHash: accountHash,
                        masterKey: key,
                        token: activeToken
                    ) { a, b in CloudMerge.mergeHistory(local: a, remote: b) }

                    let merged = remotePayload.map { CloudMerge.mergeHistory(local: localPayload, remote: $0) } ?? localPayload
                    let hasContent = !merged.entries.isEmpty || !merged.watchedIDs.isEmpty || !merged.recentSearches.isEmpty || merged.clearedAt != nil
                    let needsUpload = (remotePayload == nil && hasContent) ||
                        (remotePayload != nil && merged != remotePayload)

                    if needsUpload {
                        let meta = try await uploadEncryptedGroup(
                            merged,
                            group: group,
                            existingFileID: remoteMeta?.fileID ?? filesByName[group.fileName]?.first?.id,
                            previousRevision: remoteMeta?.revision ?? 0,
                            accountHash: accountHash,
                            masterKey: key,
                            token: activeToken,
                            now: now
                        )
                        manifest.setMetadata(meta, for: group)
                        journal.knownRevisions[group.rawValue] = meta.revision
                        if let fid = meta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                        didModifyManifest = true
                    } else if let remoteMeta {
                        journal.knownRevisions[group.rawValue] = remoteMeta.revision
                        if let fid = remoteMeta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                    }

                    await cleanupDuplicates(files: filesByName[group.fileName] ?? [], keeping: manifest.metadata(for: group)?.fileID, token: activeToken)

                    cache.history = merged
                    updatedHistory = merged
                    journal.clearDirty(group)
                }
            } else {
                skippedLocked.insert(group)
                if manifest.metadata(for: group) != nil || manifest.wrappedMasterKey != nil {
                    needsRecoveryUnlock = true
                }
            }
        }

        // 6. FlowNeuro + Music + HomeQuality (encrypted, excluded in private mode)
        if prefs.syncFlowNeuro && !isPrivateMode {
            let group = CloudFileGroup.flowNeuro
            if let key = activeKey {
                let shouldPush = forceAll || journal.isDirty(group) || !journal.pendingFlowEvents.isEmpty || isInitialRemote
                let remoteMeta = manifest.metadata(for: group)
                let remoteChanged = remoteMeta.map { $0.revision > (journal.knownRevisions[group.rawValue] ?? 0) } ?? false

                if shouldPush || remoteChanged || (cache.flow == nil && remoteMeta != nil) {
                    let pendingEvents = journal.pendingFlowEvents
                    let existingApplied = cache.flow?.appliedEventIDs ?? []
                    let mergedApplied = Array((Set(existingApplied).union(pendingEvents.map(\.id))).sorted().suffix(2000))
                    let localRevision = max(cache.flow?.revision ?? 0, journal.knownRevisions[group.rawValue] ?? 0)
                        + (journal.isDirty(group) || !pendingEvents.isEmpty ? 1 : 0)

                    let localPayload = CloudFlowPayload(
                        schemaVersion: CloudSchema.currentVersion,
                        revision: localRevision,
                        updatedAt: now,
                        deviceID: deviceID,
                        flowState: local.flowState,
                        homeQuality: local.homeQualityState,
                        recentEvents: Array(((cache.flow?.recentEvents ?? []) + pendingEvents).suffix(1000)),
                        appliedEventIDs: mergedApplied,
                        resetAt: cache.flow?.resetAt
                    )

                    let remotePayload = try await loadEncryptedGroup(
                        CloudFlowPayload.self,
                        group: group,
                        manifest: manifest,
                        files: filesByName[group.fileName] ?? [],
                        accountHash: accountHash,
                        masterKey: key,
                        token: activeToken
                    ) { a, b in CloudMerge.mergeFlow(local: a, remote: b, lastSyncedRevision: journal.knownRevisions[group.rawValue] ?? 0) }

                    let merged: CloudFlowPayload
                    if let remotePayload {
                        merged = CloudMerge.mergeFlow(
                            local: localPayload,
                            remote: remotePayload,
                            lastSyncedRevision: journal.knownRevisions[group.rawValue] ?? 0
                        )
                    } else {
                        merged = localPayload
                    }

                    let hasFlowData = merged.flowState.home.interactions > 0 ||
                        merged.flowState.shorts.interactions > 0 ||
                        (merged.flowState.music?.plays ?? 0) > 0 ||
                        !(merged.flowState.music?.artists.isEmpty ?? true) ||
                        !(merged.flowState.music?.seedTracks?.isEmpty ?? true) ||
                        merged.flowState.music?.spotifyImport != nil ||
                        !merged.homeQuality.lanes.isEmpty ||
                        !merged.homeQuality.channels.isEmpty ||
                        merged.resetAt != nil

                    let needsUpload: Bool
                    if let remotePayload {
                        let localMusicChanged = (merged.flowState.music?.plays ?? 0) > (remotePayload.flowState.music?.plays ?? 0) ||
                            merged.flowState.music?.spotifyImport != remotePayload.flowState.music?.spotifyImport
                        needsUpload = journal.isDirty(group) || !pendingEvents.isEmpty || merged.revision > remotePayload.revision || localMusicChanged
                    } else {
                        needsUpload = hasFlowData
                    }

                    if needsUpload {
                        let meta = try await uploadEncryptedGroup(
                            merged,
                            group: group,
                            existingFileID: remoteMeta?.fileID ?? filesByName[group.fileName]?.first?.id,
                            previousRevision: remoteMeta?.revision ?? 0,
                            accountHash: accountHash,
                            masterKey: key,
                            token: activeToken,
                            now: now
                        )
                        manifest.setMetadata(meta, for: group)
                        var committed = merged
                        committed.revision = meta.revision
                        cache.flow = committed
                        updatedFlow = committed
                        journal.knownRevisions[group.rawValue] = meta.revision
                        if let fid = meta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                        didModifyManifest = true
                    } else {
                        if let remoteMeta {
                            journal.knownRevisions[group.rawValue] = remoteMeta.revision
                            if let fid = remoteMeta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                        }
                        cache.flow = merged
                        updatedFlow = merged
                    }

                    await cleanupDuplicates(files: filesByName[group.fileName] ?? [], keeping: manifest.metadata(for: group)?.fileID, token: activeToken)

                    journal.pendingFlowEvents.removeAll()
                    journal.clearDirty(group)
                }
            } else {
                skippedLocked.insert(group)
                if manifest.metadata(for: group) != nil || manifest.wrappedMasterKey != nil {
                    needsRecoveryUnlock = true
                }
            }
        }

        // 7. Encrypted Credentials Vault (API keys + optional Spotify OAuth refresh token)
        if prefs.syncAPIKeys || prefs.syncOAuthCredentials {
            let group = CloudFileGroup.credentials
            if let key = activeKey {
                let shouldPush = forceAll || journal.isDirty(group) || isInitialRemote
                let remoteMeta = manifest.metadata(for: group)
                let remoteChanged = remoteMeta.map { $0.revision > (journal.knownRevisions[group.rawValue] ?? 0) } ?? false

                if shouldPush || remoteChanged || (cache.credentials == nil && remoteMeta != nil) {
                    let localCreds = buildCredentialsPayload(
                        from: local,
                        previous: cache.credentials,
                        includeAPIKeys: prefs.syncAPIKeys,
                        includeOAuth: prefs.syncOAuthCredentials,
                        now: now
                    )
                    let remoteCreds = try await loadEncryptedGroup(
                        CloudCredentialsPayload.self,
                        group: group,
                        manifest: manifest,
                        files: filesByName[group.fileName] ?? [],
                        accountHash: accountHash,
                        masterKey: key,
                        token: activeToken
                    ) { a, b in CloudMerge.mergeCredentials(local: a, remote: b) }

                    let merged = remoteCreds.map { CloudMerge.mergeCredentials(local: localCreds, remote: $0) } ?? localCreds

                    // Defense-in-depth invariant: never upload disallowed Google OAuth secrets.
                    guard !merged.containsDisallowedProviderKeys() else {
                        throw CloudError.corruptedPayload
                    }

                    let hasContent = merged.spotifyClientID != nil ||
                        !merged.apiKeys.isEmpty ||
                        merged.spotifyOAuth != nil
                    let needsUpload = (remoteCreds == nil && hasContent) ||
                        (remoteCreds != nil && merged != remoteCreds)

                    if needsUpload {
                        var toUpload = merged
                        toUpload.revision = (remoteMeta?.revision ?? 0) + 1
                        toUpload.updatedAt = now
                        toUpload.deviceID = deviceID
                        let meta = try await uploadEncryptedGroup(
                            toUpload,
                            group: group,
                            existingFileID: remoteMeta?.fileID ?? filesByName[group.fileName]?.first?.id,
                            previousRevision: remoteMeta?.revision ?? 0,
                            accountHash: accountHash,
                            masterKey: key,
                            token: activeToken,
                            now: now
                        )
                        manifest.setMetadata(meta, for: group)
                        cache.credentials = toUpload
                        updatedCredentials = toUpload
                        journal.knownRevisions[group.rawValue] = meta.revision
                        if let fid = meta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                        didModifyManifest = true
                    } else {
                        if let remoteMeta {
                            journal.knownRevisions[group.rawValue] = remoteMeta.revision
                            if let fid = remoteMeta.fileID { journal.knownFileIDs[group.rawValue] = fid }
                        }
                        cache.credentials = merged
                        updatedCredentials = merged
                    }

                    await cleanupDuplicates(files: filesByName[group.fileName] ?? [], keeping: manifest.metadata(for: group)?.fileID, token: activeToken)
                    journal.clearDirty(group)
                }
            } else {
                skippedLocked.insert(group)
                if manifest.metadata(for: group) != nil || manifest.wrappedMasterKey != nil {
                    needsRecoveryUnlock = true
                }
            }
        }

        // 8. Persist updated manifest
        if didModifyManifest || isInitialRemote {
            manifest.revision += 1
            manifest.updatedAt = now
            manifest.updatedByDeviceID = deviceID
            let encoded = try CloudJSON.makeEncoder().encode(manifest)
            let props = appProperties(category: "manifest", accountHash: accountHash, revision: manifest.revision)
            let savedFile: DriveFile
            if let manifestFileID {
                savedFile = try await drive.updateFile(
                    fileID: manifestFileID,
                    content: encoded,
                    mimeType: "application/json",
                    appProperties: props,
                    token: activeToken
                )
            } else {
                savedFile = try await drive.createFile(
                    name: CloudSchema.manifestFileName,
                    content: encoded,
                    mimeType: "application/json",
                    appProperties: props,
                    token: activeToken
                )
            }
            journal.knownFileIDs["manifest"] = savedFile.id
            journal.lastSyncedManifestRevision = manifest.revision
            journal.initialUploadCompleted = true
        } else {
            journal.lastSyncedManifestRevision = manifest.revision
        }

        journal.lastCheckedAt = now
        if skippedLocked.isEmpty {
            journal.lastSyncedAt = now
        }
        journal.lastFailureMessage = nil
        journal.consecutiveFailures = 0
        journal.nextRetryAt = nil
        journal.knownMasterKeyID = manifest.wrappedMasterKey?.keyID

        return SyncOutcome(
            manifest: manifest,
            cache: cache,
            journal: journal,
            updatedPreferences: updatedPrefs,
            updatedLibrary: updatedLibrary,
            updatedHistory: updatedHistory,
            updatedFlow: updatedFlow,
            updatedCredentials: updatedCredentials,
            needsRecoveryUnlock: needsRecoveryUnlock,
            skippedCategoriesDueToLock: skippedLocked,
            conflicts: nil
        )
    }

    func uploadManifestOnly(_ manifest: CloudManifest, existingFileID: String?, accountHash: String, token: String) async throws -> DriveFile {
        let encoded = try CloudJSON.makeEncoder().encode(manifest)
        let props = appProperties(category: "manifest", accountHash: accountHash, revision: manifest.revision)
        if let existingFileID {
            return try await drive.updateFile(fileID: existingFileID, content: encoded, mimeType: "application/json", appProperties: props, token: token)
        }
        return try await drive.createFile(name: CloudSchema.manifestFileName, content: encoded, mimeType: "application/json", appProperties: props, token: token)
    }

    func deleteGroupFile(group: CloudFileGroup, manifest: inout CloudManifest, manifestFileID: String?, accountHash: String, token: String, now: Date = Date()) async throws {
        let matching = try await drive.listFiles(name: group.fileName, token: token)
        for file in matching {
            try await drive.deleteFile(fileID: file.id, token: token)
        }
        if var meta = manifest.metadata(for: group) {
            meta.fileID = nil
            meta.deletedAt = now
            meta.revision += 1
            meta.updatedAt = now
            meta.updatedByDeviceID = deviceID
            manifest.setMetadata(meta, for: group)
        }
        manifest.revision += 1
        manifest.updatedAt = now
        manifest.updatedByDeviceID = deviceID
        _ = try await uploadManifestOnly(manifest, existingFileID: manifestFileID, accountHash: accountHash, token: token)
    }

    func deleteAllAppData(token: String) async throws {
        let files = try await drive.listFiles(name: nil, token: token)
        for file in files where file.name.hasPrefix("tuba-") {
            try await drive.deleteFile(fileID: file.id, token: token)
        }
    }

    // MARK: - Helpers

    private func buildCredentialsPayload(
        from local: CloudLocalStateSnapshot,
        previous: CloudCredentialsPayload?,
        includeAPIKeys: Bool,
        includeOAuth: Bool,
        now: Date
    ) -> CloudCredentialsPayload {
        var payload = previous ?? CloudCredentialsPayload()
        payload.schemaVersion = CloudSchema.currentVersion

        if includeAPIKeys {
            // Spotify public client ID
            if let clientID = local.spotifyClientID, !clientID.isEmpty {
                if let prev = payload.spotifyClientID, prev.value == clientID, !prev.deleted {
                    // unchanged
                } else {
                    payload.spotifyClientID = CloudVersionedRecord(
                        value: clientID,
                        revision: (payload.spotifyClientID?.revision ?? 0) + 1,
                        updatedAt: now,
                        deviceID: deviceID,
                        deleted: false
                    )
                }
            } else if let prev = payload.spotifyClientID, !prev.deleted {
                payload.spotifyClientID = CloudVersionedRecord(
                    value: nil,
                    revision: prev.revision + 1,
                    updatedAt: now,
                    deviceID: deviceID,
                    deleted: true
                )
            }

            // API keys (OpenAI + compatible endpoints)
            for (account, value) in local.apiKeys where !value.isEmpty {
                let lower = account.lowercased()
                if lower.contains("youtubeoauth") || lower.contains("googleoauth") || lower.contains("driveoauth") { continue }
                if let prev = payload.apiKeys[account], prev.value == value, !prev.deleted { continue }
                payload.apiKeys[account] = CloudAPIKeyRecord(
                    account: account,
                    value: value,
                    revision: (payload.apiKeys[account]?.revision ?? 0) + 1,
                    updatedAt: now,
                    deviceID: deviceID,
                    deleted: false
                )
            }
            for (account, prev) in payload.apiKeys where local.apiKeys[account] == nil && !prev.deleted {
                payload.apiKeys[account] = CloudAPIKeyRecord(
                    account: account,
                    value: nil,
                    revision: prev.revision + 1,
                    updatedAt: now,
                    deviceID: deviceID,
                    deleted: true
                )
            }
        }

        if includeOAuth {
            if let localOAuth = local.spotifyOAuth {
                if let prev = payload.spotifyOAuth {
                    if prev.refreshToken != localOAuth.refreshToken || prev.revoked != localOAuth.revoked || prev.clientID != localOAuth.clientID {
                        var next = localOAuth
                        next.revision = max(prev.revision, localOAuth.revision) + 1
                        next.deviceID = deviceID
                        payload.spotifyOAuth = next
                    }
                } else {
                    var next = localOAuth
                    next.revision = max(1, localOAuth.revision)
                    next.deviceID = deviceID
                    payload.spotifyOAuth = next
                }
            } else if let prev = payload.spotifyOAuth, !prev.revoked {
                var tomb = prev
                tomb.refreshToken = nil
                tomb.revoked = true
                tomb.revision += 1
                tomb.rotatedAt = now
                tomb.deviceID = deviceID
                payload.spotifyOAuth = tomb
            }
        }

        return payload
    }

    private func loadUnencryptedGroup<T: Decodable>(
        _ type: T.Type,
        group: CloudFileGroup,
        manifest: CloudManifest,
        files: [DriveFile],
        token: String,
        merge: (T, T) -> T
    ) async throws -> T? {
        var candidates: [DriveFile] = files
        if candidates.isEmpty, let fid = manifest.metadata(for: group)?.fileID {
            candidates = [DriveFile(id: fid, name: group.fileName)]
        }
        guard !candidates.isEmpty else { return nil }
        var accumulated: T?
        for file in candidates {
            do {
                let data = try await drive.downloadFile(fileID: file.id, token: token)
                let decoded = try CloudJSON.makeDecoder().decode(type, from: data)
                accumulated = accumulated.map { merge($0, decoded) } ?? decoded
            } catch CloudError.missingFile {
                continue
            } catch {
                throw CloudError.corruptedPayload
            }
        }
        return accumulated
    }

    private func loadEncryptedGroup<T: Decodable>(
        _ type: T.Type,
        group: CloudFileGroup,
        manifest: CloudManifest,
        files: [DriveFile],
        accountHash: String,
        masterKey: SymmetricKey,
        token: String,
        merge: (T, T) -> T
    ) async throws -> T? {
        var candidates: [DriveFile] = files
        if candidates.isEmpty, let fid = manifest.metadata(for: group)?.fileID {
            candidates = [DriveFile(id: fid, name: group.fileName)]
        }
        guard !candidates.isEmpty else { return nil }
        var accumulated: T?
        for file in candidates {
            do {
                let data = try await drive.downloadFile(fileID: file.id, token: token)
                let (decoded, _) = try vault.decrypt(
                    type,
                    from: data,
                    expectedCategory: group,
                    accountHash: accountHash,
                    masterKey: masterKey
                )
                accumulated = accumulated.map { merge($0, decoded) } ?? decoded
            } catch CloudError.missingFile {
                continue
            } catch let error as CloudError {
                throw error
            } catch {
                throw CloudError.corruptedPayload
            }
        }
        return accumulated
    }

    private func uploadGroup<T: Encodable>(
        _ value: T,
        group: CloudFileGroup,
        existingFileID: String?,
        previousRevision: Int64,
        accountHash: String,
        token: String,
        now: Date
    ) async throws -> CloudCategoryMetadata {
        let data = try CloudJSON.makeEncoder().encode(value)
        guard data.count <= CloudSchema.maxPayloadBytes else { throw CloudError.payloadTooLarge }
        let revision = previousRevision + 1
        let props = appProperties(category: group.rawValue, accountHash: accountHash, revision: revision)
        let saved: DriveFile
        if let existingFileID {
            do {
                saved = try await drive.updateFile(fileID: existingFileID, content: data, mimeType: "application/json", appProperties: props, token: token)
            } catch CloudError.missingFile {
                saved = try await drive.createFile(name: group.fileName, content: data, mimeType: "application/json", appProperties: props, token: token)
            }
        } else {
            saved = try await drive.createFile(name: group.fileName, content: data, mimeType: "application/json", appProperties: props, token: token)
        }
        return CloudCategoryMetadata(
            fileID: saved.id,
            revision: revision,
            updatedAt: now,
            updatedByDeviceID: deviceID,
            schemaVersion: group.schemaVersion,
            envelopeVersion: nil,
            sha256: CloudAccountIdentity.sha256Hex(data),
            byteSize: data.count,
            keyID: nil,
            deletedAt: nil
        )
    }

    private func uploadEncryptedGroup<T: Encodable>(
        _ value: T,
        group: CloudFileGroup,
        existingFileID: String?,
        previousRevision: Int64,
        accountHash: String,
        masterKey: SymmetricKey,
        token: String,
        now: Date
    ) async throws -> CloudCategoryMetadata {
        let data = try vault.encrypt(
            value,
            category: group,
            schemaVersion: group.schemaVersion,
            accountHash: accountHash,
            masterKey: masterKey,
            now: now
        )
        guard data.count <= CloudSchema.maxPayloadBytes else { throw CloudError.payloadTooLarge }
        let revision = previousRevision + 1
        let props = appProperties(category: group.rawValue, accountHash: accountHash, revision: revision)
        let saved: DriveFile
        if let existingFileID {
            do {
                saved = try await drive.updateFile(fileID: existingFileID, content: data, mimeType: "application/octet-stream", appProperties: props, token: token)
            } catch CloudError.missingFile {
                saved = try await drive.createFile(name: group.fileName, content: data, mimeType: "application/octet-stream", appProperties: props, token: token)
            }
        } else {
            saved = try await drive.createFile(name: group.fileName, content: data, mimeType: "application/octet-stream", appProperties: props, token: token)
        }
        return CloudCategoryMetadata(
            fileID: saved.id,
            revision: revision,
            updatedAt: now,
            updatedByDeviceID: deviceID,
            schemaVersion: group.schemaVersion,
            envelopeVersion: CloudSchema.envelopeVersion,
            sha256: CloudAccountIdentity.sha256Hex(data),
            byteSize: data.count,
            keyID: CredentialVault.keyID(for: masterKey),
            deletedAt: nil
        )
    }

    private func cleanupDuplicates(files: [DriveFile], keeping keepID: String?, token: String) async {
        guard files.count > 1, let keepID else { return }
        for file in files where file.id != keepID {
            try? await drive.deleteFile(fileID: file.id, token: token)
        }
    }

    private func appProperties(category: String, accountHash: String, revision: Int64) -> [String: String] {
        [
            "tubaAccount": String(accountHash.prefix(32)),
            "tubaCategory": category,
            "tubaRevision": String(revision),
            "tubaDevice": String(deviceID.prefix(32)),
        ]
    }
}

// MARK: - MainActor Coordinator

@MainActor @Observable
final class CloudSyncCoordinator {
    static let preferenceDebounce: Duration = .seconds(5)
    static let libraryDebounce: Duration = .seconds(5)
    static let historyDebounce: Duration = .seconds(10)
    static let flowDebounce: Duration = .seconds(20)
    static let credentialDebounce: Duration = .seconds(3)
    static let foregroundStaleInterval: TimeInterval = 300

    private(set) var activeAccountHash: String?
    private(set) var preferences = CloudSyncPreferences()
    private(set) var journal = CloudPendingJournal()
    private(set) var phase: CloudSyncPhase = .disabled
    private(set) var lastManifest: CloudManifest?
    private(set) var pendingConflict: CloudPendingConflict?
    private(set) var pendingRecoveryKeyDisplay: String?
    private(set) var lastErrorMessage: String?
    private(set) var vaultUnlocked = false
    private(set) var busy = false

    @ObservationIgnored private weak var host: (any CloudSyncHost)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let drive: any CloudDriveClient
    @ObservationIgnored private let vault: CredentialVault
    @ObservationIgnored private let worker: CloudSyncWorker
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private var cache = CloudLocalCache()
    @ObservationIgnored private var cacheURLOverride: URL?
    @ObservationIgnored private var activeMasterKey: SymmetricKey?
    @ObservationIgnored private var applyingRemote = false
    @ObservationIgnored private var lastPrefFingerprint = ""
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var debounceTasks: [CloudFileGroup: Task<Void, Never>] = [:]
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var activeSyncTask: Task<Void, Never>?
    @ObservationIgnored private var sessionEpoch = 0
    @ObservationIgnored private let ephemeral: Bool

    /// Pending count shown in Settings status UI.
    var pendingChangeCount: Int {
        journal.dirtyGroups.count + (journal.pendingFlowEvents.isEmpty ? 0 : 1)
    }

    var lastSyncedAt: Date? { journal.lastSyncedAt }
    var hasRemoteEncryptedArchive: Bool { lastManifest?.wrappedMasterKey != nil }

    init(
        drive: any CloudDriveClient = GoogleDriveAPI(),
        keychain: any CloudKeychainStore = SystemCloudKeychainStore(),
        defaults: UserDefaults = .standard,
        deviceID: String? = nil,
        cacheURL: URL? = nil,
        ephemeral: Bool = false
    ) {
        self.drive = drive
        self.vault = CredentialVault(keychain: keychain)
        self.defaults = defaults
        let resolvedDevice = deviceID ?? CloudDeviceIdentity.current(defaults: defaults)
        self.deviceID = resolvedDevice
        self.worker = CloudSyncWorker(drive: drive, vault: self.vault, deviceID: resolvedDevice)
        self.cacheURLOverride = cacheURL
        self.ephemeral = ephemeral
        self.lastPrefFingerprint = CloudPreferencesPayload.fingerprint(of: defaults)
    }

    deinit {
        if let observer = defaultsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func attach(host: any CloudSyncHost) {
        self.host = host
        startObservingDefaults()
        refreshAccountBinding()
    }

    // MARK: - Account Lifecycle & Isolation

    /// Call whenever YouTube sign-in state or resolved channel ID changes.
    func refreshAccountBinding() {
        guard let host else { return }
        guard host.isAccountConnected, let accountID = host.currentAccountID, !accountID.isEmpty else {
            disconnectSession()
            return
        }
        let nextHash = CloudAccountIdentity.hash(accountID)
        if activeAccountHash == nextHash {
            updateIdlePhase()
            return
        }
        // Switching accounts: strictly isolate previous account's pending ops, master key & cache.
        cancelAllTasks()
        sessionEpoch &+= 1
        activeMasterKey = nil
        vaultUnlocked = false
        lastManifest = nil
        pendingConflict = nil
        pendingRecoveryKeyDisplay = nil
        lastErrorMessage = nil
        activeAccountHash = nextHash
        preferences = loadPreferences(for: nextHash)
        journal = loadJournal(for: nextHash)
        cache = loadCache(for: nextHash)

        // Attempt to load this account's Keychain master key only (never cross-account).
        if let key = try? vault.loadMasterKey(accountHash: nextHash) {
            activeMasterKey = key
            vaultUnlocked = true
        }

        lastPrefFingerprint = CloudPreferencesPayload.fingerprint(of: defaults)
        updateIdlePhase()
    }

    /// Stops active cloud session without deleting remote cloud data or local library data.
    func disconnectSession() {
        cancelAllTasks()
        sessionEpoch &+= 1
        activeAccountHash = nil
        activeMasterKey = nil
        vaultUnlocked = false
        lastManifest = nil
        pendingConflict = nil
        pendingRecoveryKeyDisplay = nil
        lastErrorMessage = nil
        cache = CloudLocalCache()
        preferences = CloudSyncPreferences()
        journal = CloudPendingJournal()
        phase = (host?.isAccountConnected == true) ? .idle : .signedOut
    }

    func setEnabled(_ enabled: Bool) {
        guard let accountHash = activeAccountHash else {
            phase = .signedOut
            return
        }
        preferences.enabled = enabled
        savePreferences(preferences, for: accountHash)
        if !enabled {
            cancelAllTasks()
            phase = .disabled
            return
        }
        updateIdlePhase()
        if host?.hasDriveScope == true {
            Task { await syncNow(force: true) }
        }
    }

    func setCategoryEnabled(_ value: Bool, for category: CloudCategory) {
        guard let accountHash = activeAccountHash else { return }
        preferences.setEnabled(value, for: category)
        savePreferences(preferences, for: accountHash)
        if value && preferences.enabled {
            markDirty(category.fileGroup)
            if category.requiresEncryption && !vaultUnlocked && lastManifest?.wrappedMasterKey == nil {
                phase = .needsRecoveryKeySetup
            } else {
                scheduleDebouncedSync(for: category.fileGroup)
            }
        }
    }

    // MARK: - Vault & Recovery Key Management

    /// Creates a new 256-bit master key and returns the high-entropy recovery key for one-time user backup.
    func setupNewVault() async throws -> String {
        if let existing = activeSyncTask { await existing.value }
        guard let host, let accountHash = activeAccountHash else { throw CloudError.notSignedIn }
        guard host.hasDriveScope else { throw CloudError.driveScopeRequired }
        // Refuse to silently replace an existing encrypted remote archive.
        if lastManifest?.wrappedMasterKey != nil {
            throw CloudError.vaultMismatch
        }
        let created = try vault.createNewVault(accountHash: accountHash)
        activeMasterKey = created.masterKey
        vaultUnlocked = true
        pendingRecoveryKeyDisplay = created.recoveryKey

        // Immediately publish wrapped master key in manifest so other devices can discover it.
        let token = try await host.driveAccessToken()
        let remoteInfo = try await worker.fetchRemoteManifest(accountHash: accountHash, token: token)
        if let existing = remoteInfo?.manifest, existing.wrappedMasterKey != nil {
            lastManifest = existing
            // Roll back local key to avoid overwriting existing archive!
            try? vault.removeMasterKey(accountHash: accountHash)
            activeMasterKey = nil
            vaultUnlocked = false
            pendingRecoveryKeyDisplay = nil
            phase = .needsRecoveryKeyUnlock
            throw CloudError.vaultMismatch
        }
        var manifest = remoteInfo?.manifest ?? CloudManifest(
            accountHash: accountHash,
            revision: 0,
            createdAt: Date(),
            updatedAt: Date(),
            updatedByDeviceID: deviceID,
            googleClientIDMetadata: host.googleClientID.isEmpty ? nil : host.googleClientID
        )
        manifest.wrappedMasterKey = created.wrapped
        manifest.revision += 1
        manifest.updatedAt = Date()
        manifest.updatedByDeviceID = deviceID
        _ = try await worker.uploadManifestOnly(
            manifest,
            existingFileID: remoteInfo?.fileID,
            accountHash: accountHash,
            token: token
        )
        lastManifest = manifest
        journal.knownMasterKeyID = created.wrapped.keyID
        saveJournal(journal, for: accountHash)
        updateIdlePhase()
        return created.recoveryKey
    }

    func dismissRecoveryKeyDisplay() {
        pendingRecoveryKeyDisplay = nil
    }

    /// Unlocks an existing cloud archive with the user's recovery key and restores encrypted categories.
    func unlockWithRecoveryKey(_ keyText: String) async throws {
        if let existing = activeSyncTask { await existing.value }
        guard let host, let accountHash = activeAccountHash else { throw CloudError.notSignedIn }
        let token = try await host.driveAccessToken()
        let remoteInfo = try await worker.fetchRemoteManifest(accountHash: accountHash, token: token)
        guard let manifest = remoteInfo?.manifest, let wrapped = manifest.wrappedMasterKey else {
            throw CloudError.missingFile
        }
        let masterKey = try vault.unlockVault(
            recoveryKey: keyText,
            wrapped: wrapped,
            accountHash: accountHash,
            persist: true
        )
        activeMasterKey = masterKey
        vaultUnlocked = true
        lastManifest = manifest
        lastErrorMessage = nil
        journal.knownMasterKeyID = wrapped.keyID
        saveJournal(journal, for: accountHash)
        await syncNow(force: true)
    }

    /// Rotates the recovery key while keeping the existing master key and encrypted data intact.
    func rotateRecoveryKey() async throws -> String {
        if let existing = activeSyncTask { await existing.value }
        guard let host, let accountHash = activeAccountHash else { throw CloudError.notSignedIn }
        guard vaultUnlocked, activeMasterKey != nil else { throw CloudError.vaultLocked }
        let rotated = try vault.rotateRecoveryKey(accountHash: accountHash)
        let token = try await host.driveAccessToken()
        let remoteInfo = try await worker.fetchRemoteManifest(accountHash: accountHash, token: token)
        guard var manifest = remoteInfo?.manifest ?? lastManifest else { throw CloudError.missingFile }
        manifest.wrappedMasterKey = rotated.wrapped
        manifest.revision += 1
        manifest.updatedAt = Date()
        manifest.updatedByDeviceID = deviceID
        _ = try await worker.uploadManifestOnly(
            manifest,
            existingFileID: remoteInfo?.fileID,
            accountHash: accountHash,
            token: token
        )
        lastManifest = manifest
        pendingRecoveryKeyDisplay = rotated.recoveryKey
        return rotated.recoveryKey
    }

    /// Explicitly confirmed destructive reset of the encrypted vault.
    func resetEncryptedVault() async throws -> String {
        if let existing = activeSyncTask { await existing.value }
        guard let host, let accountHash = activeAccountHash else { throw CloudError.notSignedIn }
        let token = try await host.driveAccessToken()
        let remoteInfo = try await worker.fetchRemoteManifest(accountHash: accountHash, token: token)
        var manifest = remoteInfo?.manifest ?? CloudManifest(
            accountHash: accountHash,
            revision: 0,
            createdAt: Date(),
            updatedAt: Date(),
            updatedByDeviceID: deviceID
        )
        // Delete existing encrypted files that belong to the old key.
        for group in [CloudFileGroup.history, .flowNeuro, .credentials] {
            try? await worker.deleteGroupFile(
                group: group,
                manifest: &manifest,
                manifestFileID: remoteInfo?.fileID,
                accountHash: accountHash,
                token: token
            )
            journal.knownRevisions[group.rawValue] = nil
            journal.knownFileIDs[group.rawValue] = nil
            if group == .history { cache.history = nil }
            if group == .flowNeuro { cache.flow = nil }
            if group == .credentials { cache.credentials = nil }
        }
        try? vault.removeMasterKey(accountHash: accountHash)
        let created = try vault.createNewVault(accountHash: accountHash)
        activeMasterKey = created.masterKey
        vaultUnlocked = true
        pendingRecoveryKeyDisplay = created.recoveryKey
        manifest.wrappedMasterKey = created.wrapped
        manifest.revision += 1
        manifest.updatedAt = Date()
        manifest.updatedByDeviceID = deviceID
        _ = try await worker.uploadManifestOnly(
            manifest,
            existingFileID: remoteInfo?.fileID,
            accountHash: accountHash,
            token: token
        )
        lastManifest = manifest
        journal.knownMasterKeyID = created.wrapped.keyID
        if preferences.syncHistory { journal.markDirty(.history) }
        if preferences.syncFlowNeuro { journal.markDirty(.flowNeuro) }
        if preferences.syncAPIKeys || preferences.syncOAuthCredentials { journal.markDirty(.credentials) }
        saveJournal(journal, for: accountHash)
        saveCache(cache, for: accountHash)
        updateIdlePhase()
        return created.recoveryKey
    }

    // MARK: - Dirty Marking & Debounced Scheduling

    func markDirty(_ group: CloudFileGroup) {
        guard !applyingRemote, let accountHash = activeAccountHash else { return }
        if host?.isPrivateMode == true && (group == .history || group == .flowNeuro) { return }
        journal.markDirty(group)
        saveJournal(journal, for: accountHash)
        guard preferences.enabled, host?.hasDriveScope == true else { return }
        scheduleDebouncedSync(for: group)
    }

    func recordFlowEvent(_ event: FlowCloudEvent) {
        guard !applyingRemote, host?.isPrivateMode != true, let accountHash = activeAccountHash else { return }
        guard preferences.syncFlowNeuro else { return }
        if !journal.pendingFlowEvents.contains(where: { $0.id == event.id }) {
            journal.pendingFlowEvents.append(event)
            if journal.pendingFlowEvents.count > 500 {
                journal.pendingFlowEvents = Array(journal.pendingFlowEvents.suffix(500))
            }
        }
        journal.markDirty(.flowNeuro)
        saveJournal(journal, for: accountHash)
        guard preferences.enabled, host?.hasDriveScope == true else { return }
        scheduleDebouncedSync(for: .flowNeuro)
    }

    func recordHistoryCleared(at date: Date = Date()) {
        guard !applyingRemote, let accountHash = activeAccountHash else { return }
        if var history = cache.history {
            history.clearedAt = date
            history.entries = [:]
            history.watchedIDs = []
            history.recentSearches = []
            cache.history = history
        } else {
            cache.history = CloudHistoryPayload(clearedAt: date)
        }
        if var flow = cache.flow {
            flow.resetAt = date
            flow.recentEvents = []
            cache.flow = flow
        } else {
            cache.flow = CloudFlowPayload(
                updatedAt: date,
                deviceID: deviceID,
                flowState: FlowState(),
                homeQuality: HomeQualityState(),
                resetAt: date
            )
        }
        journal.pendingFlowEvents.removeAll()
        if preferences.syncHistory { journal.markDirty(.history) }
        if preferences.syncFlowNeuro { journal.markDirty(.flowNeuro) }
        saveCache(cache, for: accountHash)
        saveJournal(journal, for: accountHash)
        if preferences.enabled, host?.hasDriveScope == true {
            scheduleDebouncedSync(for: .history)
            scheduleDebouncedSync(for: .flowNeuro)
        }
    }

    func handleForeground() {
        refreshAccountBinding()
        guard preferences.enabled, host?.isAccountConnected == true, host?.hasDriveScope == true else { return }
        if let last = journal.lastCheckedAt, Date().timeIntervalSince(last) < Self.foregroundStaleInterval, journal.dirtyGroups.isEmpty {
            return
        }
        Task { await syncNow(force: false) }
    }

    func flushPendingIfPossible() {
        guard preferences.enabled, host?.hasDriveScope == true, !journal.dirtyGroups.isEmpty else { return }
        Task { await syncNow(force: false) }
    }

    // MARK: - Sync Execution

    func syncNow(force: Bool = true) async {
        if let existing = activeSyncTask {
            await existing.value
            if !force { return }
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runSync(force: force)
        }
        activeSyncTask = task
        await task.value
        activeSyncTask = nil
    }

    private func runSync(force: Bool) async {
        guard let host else { return }
        guard host.isAccountConnected, let accountID = host.currentAccountID, !accountID.isEmpty else {
            phase = .signedOut
            return
        }
        guard preferences.enabled else {
            phase = .disabled
            return
        }
        guard host.hasDriveScope else {
            phase = .needsAuthorization
            return
        }
        let accountHash = CloudAccountIdentity.hash(accountID)
        guard activeAccountHash == accountHash else {
            refreshAccountBinding()
            return
        }
        if !force, let retryAt = journal.nextRetryAt, retryAt > Date() {
            return
        }

        // First-time encrypted setup check (only block if remote archive doesn't exist either).
        let epoch = sessionEpoch
        busy = true
        retryTask?.cancel()
        retryTask = nil
        phase = .syncing("Checking Google Drive…")
        defer { busy = false }

        do {
            let token = try await host.driveAccessToken()
            await host.awaitPendingFlow()
            guard sessionEpoch == epoch, activeAccountHash == accountHash else { return }

            let localSnapshot = captureLocalSnapshot(accountID: accountID)
            phase = .syncing("Synchronizing…")

            let outcome = try await worker.performSync(
                accountHash: accountHash,
                token: token,
                prefs: preferences,
                journal: journal,
                cache: cache,
                local: localSnapshot,
                masterKey: activeMasterKey,
                forceAll: force,
                isPrivateMode: host.isPrivateMode,
                tokenProvider: { @Sendable [weak host] in
                    guard let host else { throw CloudError.notSignedIn }
                    return try await host.driveAccessToken()
                }
            )

            // Ensure account didn't change mid-flight!
            guard sessionEpoch == epoch, activeAccountHash == accountHash else {
                throw CloudError.accountSwitched
            }

            applyOutcome(outcome, accountHash: accountHash)
        } catch let error as CloudError {
            handleSyncError(error, accountHash: accountHash, epoch: epoch)
        } catch {
            handleSyncError(.offline, accountHash: accountHash, epoch: epoch)
        }
    }

    private func captureLocalSnapshot(accountID: String) -> CloudLocalStateSnapshot {
        guard let host else {
            return CloudLocalStateSnapshot(
                accountID: accountID,
                googleClientID: "",
                defaultsSnapshot: CloudPreferencesPayload(),
                libraryData: LibraryData(),
                flowState: FlowState(),
                homeQualityState: HomeQualityState(),
                spotifyClientID: nil,
                spotifyOAuth: nil,
                apiKeys: [:]
            )
        }
        let prefSnapshot = CloudPreferencesPayload.readLocal(
            from: defaults,
            previous: cache.preferences,
            deviceID: deviceID,
            explicitKeys: journal.userModifiedPreferenceKeys,
            treatAllNonDefaultAsExplicit: !journal.initialUploadCompleted
        )
        return CloudLocalStateSnapshot(
            accountID: accountID,
            googleClientID: host.googleClientID,
            defaultsSnapshot: prefSnapshot,
            libraryData: host.snapshotLibrary(),
            flowState: host.snapshotFlow(),
            homeQualityState: host.snapshotHomeQuality(),
            spotifyClientID: host.readSpotifyClientID(),
            spotifyOAuth: host.readSpotifyOAuth(),
            apiKeys: host.readAPIKeys()
        )
    }

    private func applyOutcome(_ outcome: CloudSyncWorker.SyncOutcome, accountHash: String) {
        guard let host else { return }
        applyingRemote = true
        defer {
            applyingRemote = false
            lastPrefFingerprint = CloudPreferencesPayload.fingerprint(of: defaults)
        }

        lastManifest = outcome.manifest
        cache = outcome.cache
        journal = outcome.journal

        if let prefsPayload = outcome.updatedPreferences {
            let changed = prefsPayload.apply(to: defaults)
            if !changed.isEmpty { host.refreshPreferencesObservers() }
        }

        if outcome.updatedLibrary != nil || outcome.updatedHistory != nil {
            var mergedLib = host.snapshotLibrary()
            if let libPayload = outcome.updatedLibrary {
                libPayload.apply(into: &mergedLib)
            }
            if let historyPayload = outcome.updatedHistory, preferences.syncHistory, !host.isPrivateMode {
                historyPayload.apply(into: &mergedLib)
            }
            host.applyLibrary(mergedLib)
        }

        if let flowPayload = outcome.updatedFlow, preferences.syncFlowNeuro, !host.isPrivateMode {
            host.applyFlow(flowPayload.flowState)
            host.applyHomeQuality(flowPayload.homeQuality)
        }

        if let credsPayload = outcome.updatedCredentials {
            if preferences.syncAPIKeys {
                if let spotifyClient = credsPayload.spotifyClientID, !spotifyClient.isTombstone, let id = spotifyClient.value {
                    host.applySpotifyClientID(id)
                }
                for (account, record) in credsPayload.apiKeys {
                    if record.deleted {
                        host.applyAPIKey(nil, for: account)
                    } else if let value = record.value {
                        host.applyAPIKey(value, for: account)
                    }
                }
            }
            if preferences.syncOAuthCredentials, let oauth = credsPayload.spotifyOAuth {
                host.applySpotifyOAuth(oauth)
            }
        }

        saveCache(cache, for: accountHash)
        saveJournal(journal, for: accountHash)
        lastErrorMessage = nil

        if outcome.needsRecoveryUnlock {
            phase = .needsRecoveryKeyUnlock
        } else if !outcome.skippedCategoriesDueToLock.isEmpty && preferences.hasEncryptedCategoryEnabled && !vaultUnlocked {
            phase = .needsRecoveryKeySetup
        } else {
            phase = .idle
        }
    }

    private func handleSyncError(_ error: CloudError, accountHash: String, epoch: Int) {
        guard sessionEpoch == epoch, activeAccountHash == accountHash else { return }
        if error == .cancelled || error == .accountSwitched { return }

        lastErrorMessage = error.errorDescription
        journal.lastFailureMessage = error.errorDescription

        switch error {
        case .incompatibleSchema(let version, _):
            phase = .incompatibleSchema(version)
        case .driveScopeRevoked:
            host?.notifyDriveScopeRevoked()
            phase = .needsAuthorization
        case .driveScopeRequired:
            phase = .needsAuthorization
        case .authExpired:
            phase = .error(error.errorDescription ?? "Sign in again.")
        case .vaultLocked, .recoveryKeyRequired, .vaultMismatch:
            phase = .needsRecoveryKeyUnlock
        case .offline:
            phase = .offline
            scheduleRetry(error: error, accountHash: accountHash)
        case .rateLimited, .timeout, .serverError:
            phase = .error(error.errorDescription ?? "Temporary error.")
            scheduleRetry(error: error, accountHash: accountHash)
        default:
            phase = .error(error.errorDescription ?? "Sync failed.")
        }
        saveJournal(journal, for: accountHash)
    }

    private func scheduleRetry(error: CloudError, accountHash: String) {
        guard !ephemeral else { return }
        journal.consecutiveFailures = min(10, journal.consecutiveFailures + 1)
        let delay: TimeInterval
        if case .rateLimited(let retryAfter?) = error {
            delay = retryAfter
        } else {
            let base = min(300.0, pow(2.0, Double(journal.consecutiveFailures)) * 5.0)
            let jitter = Double.random(in: 0...(base * 0.25))
            delay = base + jitter
        }
        journal.nextRetryAt = Date().addingTimeInterval(delay)
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.activeAccountHash == accountHash, self.preferences.enabled else { return }
            await self.syncNow(force: false)
        }
    }

    // MARK: - Data Management

    func restoreFromCloud() async {
        await syncNow(force: true)
    }

    func deleteCloudCategory(_ group: CloudFileGroup) async throws {
        guard let host, let accountHash = activeAccountHash else { throw CloudError.notSignedIn }
        let token = try await host.driveAccessToken()
        let remoteInfo = try await worker.fetchRemoteManifest(accountHash: accountHash, token: token)
        guard var manifest = remoteInfo?.manifest else { return }
        try await worker.deleteGroupFile(
            group: group,
            manifest: &manifest,
            manifestFileID: remoteInfo?.fileID,
            accountHash: accountHash,
            token: token
        )
        lastManifest = manifest
        journal.knownRevisions[group.rawValue] = nil
        journal.knownFileIDs[group.rawValue] = nil
        journal.clearDirty(group)
        switch group {
        case .preferences: cache.preferences = nil
        case .library: cache.library = nil
        case .history: cache.history = nil
        case .flowNeuro: cache.flow = nil
        case .credentials: cache.credentials = nil
        }
        saveCache(cache, for: accountHash)
        saveJournal(journal, for: accountHash)
    }

    func deleteAllCloudData() async throws {
        guard let host, let accountHash = activeAccountHash else { throw CloudError.notSignedIn }
        cancelAllTasks()
        let token = try await host.driveAccessToken()
        try await worker.deleteAllAppData(token: token)
        try? vault.removeMasterKey(accountHash: accountHash)
        activeMasterKey = nil
        vaultUnlocked = false
        lastManifest = nil
        pendingRecoveryKeyDisplay = nil
        cache = CloudLocalCache()
        journal = CloudPendingJournal()
        preferences.enabled = false
        savePreferences(preferences, for: accountHash)
        saveJournal(journal, for: accountHash)
        saveCache(cache, for: accountHash)
        phase = .disabled
    }

    // MARK: - UserDefaults Observation (Explicit Allowlist Only)

    private func startObservingDefaults() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkForPreferenceChanges()
            }
        }
    }

    private func checkForPreferenceChanges() {
        guard !applyingRemote else { return }
        let current = CloudPreferencesPayload.fingerprint(of: defaults)
        guard current != lastPrefFingerprint else { return }
        lastPrefFingerprint = current
        guard let accountHash = activeAccountHash else { return }
        // Identify which allowlisted keys actually differed from last synced cache.
        for key in CloudPreferencesPayload.Key.allCases {
            let nowVal = CloudPreferencesPayload.readValue(for: key, from: defaults)
            let prevVal = cache.preferences?.settings[key.rawValue]?.value ?? key.defaultValue
            if nowVal != prevVal {
                journal.userModifiedPreferenceKeys.insert(key.rawValue)
            }
        }
        if !journal.userModifiedPreferenceKeys.isEmpty {
            journal.markDirty(.preferences)
            saveJournal(journal, for: accountHash)
            if preferences.enabled && preferences.syncPreferences && host?.hasDriveScope == true {
                scheduleDebouncedSync(for: .preferences)
            }
        }
    }

    private func scheduleDebouncedSync(for group: CloudFileGroup) {
        guard !ephemeral else { return }
        debounceTasks[group]?.cancel()
        let delay: Duration = switch group {
        case .preferences: Self.preferenceDebounce
        case .library: Self.libraryDebounce
        case .history: Self.historyDebounce
        case .flowNeuro: Self.flowDebounce
        case .credentials: Self.credentialDebounce
        }
        debounceTasks[group] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.preferences.enabled else { return }
            await self.syncNow(force: false)
        }
    }

    private func cancelAllTasks() {
        for task in debounceTasks.values { task.cancel() }
        debounceTasks.removeAll()
        retryTask?.cancel()
        retryTask = nil
        activeSyncTask?.cancel()
        activeSyncTask = nil
    }

    private func updateIdlePhase() {
        guard let host else {
            phase = .disabled
            return
        }
        if !host.isAccountConnected {
            phase = .signedOut
        } else if !preferences.enabled {
            phase = .disabled
        } else if !host.hasDriveScope {
            phase = .needsAuthorization
        } else if lastManifest?.wrappedMasterKey != nil && !vaultUnlocked {
            phase = .needsRecoveryKeyUnlock
        } else if preferences.hasEncryptedCategoryEnabled && !vaultUnlocked {
            phase = .needsRecoveryKeySetup
        } else {
            phase = .idle
        }
    }

    // MARK: - Per-Account Local Persistence

    private func prefsKey(_ hash: String) -> String { "tubaCloudPrefs.\(hash)" }
    private func journalKey(_ hash: String) -> String { "tubaCloudJournal.\(hash)" }

    private func loadPreferences(for hash: String) -> CloudSyncPreferences {
        guard let data = defaults.data(forKey: prefsKey(hash)),
              let decoded = try? CloudJSON.makeDecoder().decode(CloudSyncPreferences.self, from: data) else {
            return CloudSyncPreferences()
        }
        return decoded
    }

    private func savePreferences(_ prefs: CloudSyncPreferences, for hash: String) {
        if let data = try? CloudJSON.makeEncoder().encode(prefs) {
            defaults.set(data, forKey: prefsKey(hash))
        }
    }

    private func loadJournal(for hash: String) -> CloudPendingJournal {
        guard let data = defaults.data(forKey: journalKey(hash)),
              let decoded = try? CloudJSON.makeDecoder().decode(CloudPendingJournal.self, from: data) else {
            return CloudPendingJournal()
        }
        return decoded
    }

    private func saveJournal(_ journal: CloudPendingJournal, for hash: String) {
        if let data = try? CloudJSON.makeEncoder().encode(journal) {
            defaults.set(data, forKey: journalKey(hash))
        }
    }

    private func cacheFileURL(for hash: String) -> URL {
        if let override = cacheURLOverride { return override }
        return URL.applicationSupportDirectory
            .appending(path: "TubaCloud")
            .appending(path: "\(hash).json")
    }

    private func loadCache(for hash: String) -> CloudLocalCache {
        guard !ephemeral else { return CloudLocalCache() }
        let url = cacheFileURL(for: hash)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? CloudJSON.makeDecoder().decode(CloudLocalCache.self, from: data) else {
            return CloudLocalCache()
        }
        return decoded
    }

    private func saveCache(_ cache: CloudLocalCache, for hash: String) {
        guard !ephemeral else { return }
        let url = cacheFileURL(for: hash)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try CloudJSON.makeEncoder().encode(cache)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            var target = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try target.setResourceValues(values)
        } catch {
            // Non-fatal: cache is rebuilt from remote + local on next sync.
        }
    }
}
