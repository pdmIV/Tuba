import Foundation

// MARK: - Encrypted Envelope

struct CloudEncryptedEnvelope: Codable, Equatable, Sendable {
    var version: Int = CloudSchema.envelopeVersion
    var algorithm: String = "AES-256-GCM"
    var keyID: String
    var category: CloudFileGroup
    var schemaVersion: Int
    var accountHash: String
    var nonce: String
    var ciphertext: String
    var createdAt: Date

    /// Canonical Authenticated Associated Data bound to the account, category, key and schema.
    var associatedData: Data {
        Data("tuba-envelope-v\(version)|\(algorithm)|\(keyID)|\(category.rawValue)|s\(schemaVersion)|\(accountHash)".utf8)
    }

    static func makeAAD(
        version: Int,
        algorithm: String,
        keyID: String,
        category: CloudFileGroup,
        schemaVersion: Int,
        accountHash: String
    ) -> Data {
        Data("tuba-envelope-v\(version)|\(algorithm)|\(keyID)|\(category.rawValue)|s\(schemaVersion)|\(accountHash)".utf8)
    }
}

// MARK: - Library Payload (record-level revisions + tombstones)

struct CloudVersionedRecord<T: Codable & Sendable & Equatable>: Codable, Equatable, Sendable {
    var value: T?
    var revision: Int64
    var updatedAt: Date
    var deviceID: String
    var deleted: Bool

    var isTombstone: Bool { deleted || value == nil }
}

struct CloudPlaylistRecord: Codable, Equatable, Sendable {
    var name: String
    var items: [String: CloudVersionedRecord<Clip>] = [:]
    var order: [String] = []
    var revision: Int64
    var updatedAt: Date
    var deviceID: String
    var deleted: Bool
}

struct CloudLibraryPayload: Codable, Equatable, Sendable {
    var schemaVersion: Int = CloudSchema.currentVersion
    var saved: [String: CloudVersionedRecord<Clip>] = [:]
    var savedOrder: [String] = []
    var liked: [String: CloudVersionedRecord<Clip>] = [:]
    var likedOrder: [String] = []
    var disliked: [String: CloudVersionedRecord<Bool>] = [:]
    var follows: [String: CloudVersionedRecord<Clip>] = [:]
    var followsOrder: [String] = []
    var hidden: [String: CloudVersionedRecord<Bool>] = [:]
    var lists: [String: CloudPlaylistRecord] = [:]

    var isEmpty: Bool {
        saved.values.allSatisfy(\.isTombstone) &&
        liked.values.allSatisfy(\.isTombstone) &&
        disliked.values.allSatisfy(\.isTombstone) &&
        follows.values.allSatisfy(\.isTombstone) &&
        hidden.values.allSatisfy(\.isTombstone) &&
        lists.values.allSatisfy(\.deleted)
    }

    static func build(
        from library: LibraryData,
        previous: CloudLibraryPayload?,
        deviceID: String,
        now: Date = Date()
    ) -> CloudLibraryPayload {
        var payload = previous ?? CloudLibraryPayload()
        payload.schemaVersion = CloudSchema.currentVersion

        func syncClips(
            _ clips: [Clip],
            existing: [String: CloudVersionedRecord<Clip>],
            key: (Clip) -> String
        ) -> ([String: CloudVersionedRecord<Clip>], [String]) {
            var map = existing
            var currentIDs = Set<String>()
            var order: [String] = []
            for clip in clips {
                let id = key(clip)
                guard !id.isEmpty else { continue }
                if currentIDs.insert(id).inserted { order.append(id) }
                if let prev = map[id] {
                    if prev.isTombstone || prev.value != clip {
                        map[id] = CloudVersionedRecord(value: clip, revision: prev.revision + 1, updatedAt: now, deviceID: deviceID, deleted: false)
                    }
                } else {
                    map[id] = CloudVersionedRecord(value: clip, revision: 1, updatedAt: now, deviceID: deviceID, deleted: false)
                }
            }
            for (id, prev) in map where !currentIDs.contains(id) && !prev.isTombstone {
                map[id] = CloudVersionedRecord(value: nil, revision: prev.revision + 1, updatedAt: now, deviceID: deviceID, deleted: true)
            }
            return (map, order)
        }

        func syncFlags(_ flags: Set<String>, existing: [String: CloudVersionedRecord<Bool>]) -> [String: CloudVersionedRecord<Bool>] {
            var map = existing
            for id in flags where !id.isEmpty {
                if let prev = map[id] {
                    if prev.isTombstone || prev.value != true {
                        map[id] = CloudVersionedRecord(value: true, revision: prev.revision + 1, updatedAt: now, deviceID: deviceID, deleted: false)
                    }
                } else {
                    map[id] = CloudVersionedRecord(value: true, revision: 1, updatedAt: now, deviceID: deviceID, deleted: false)
                }
            }
            for (id, prev) in map where !flags.contains(id) && !prev.isTombstone {
                map[id] = CloudVersionedRecord(value: nil, revision: prev.revision + 1, updatedAt: now, deviceID: deviceID, deleted: true)
            }
            return map
        }

        (payload.saved, payload.savedOrder) = syncClips(library.saved, existing: payload.saved) { $0.id }
        (payload.liked, payload.likedOrder) = syncClips(library.liked, existing: payload.liked) { $0.id }
        (payload.follows, payload.followsOrder) = syncClips(library.follows, existing: payload.follows) { $0.channelID.isEmpty ? $0.id : $0.channelID }
        payload.disliked = syncFlags(library.disliked ?? [], existing: payload.disliked)
        payload.hidden = syncFlags(library.hidden, existing: payload.hidden)

        var lists = payload.lists
        for (name, clips) in library.lists {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let prev = lists[trimmed]
            let (items, order) = syncClips(clips, existing: prev?.items ?? [:]) { $0.id }
            let changed = prev == nil || prev?.deleted == true || prev?.items != items || prev?.order != order
            lists[trimmed] = CloudPlaylistRecord(
                name: trimmed,
                items: items,
                order: order,
                revision: changed ? (prev?.revision ?? 0) + 1 : (prev?.revision ?? 1),
                updatedAt: changed ? now : (prev?.updatedAt ?? now),
                deviceID: changed ? deviceID : (prev?.deviceID ?? deviceID),
                deleted: false
            )
        }
        for (name, prev) in lists where library.lists[name] == nil && !prev.deleted {
            var tombstone = prev
            tombstone.deleted = true
            tombstone.revision += 1
            tombstone.updatedAt = now
            tombstone.deviceID = deviceID
            lists[name] = tombstone
        }
        payload.lists = lists
        return payload
    }

    func apply(into library: inout LibraryData) {
        func orderedClips(map: [String: CloudVersionedRecord<Clip>], order: [String]) -> [Clip] {
            var seen = Set<String>()
            var result: [Clip] = []
            for id in order {
                guard seen.insert(id).inserted, let rec = map[id], !rec.isTombstone, let clip = rec.value else { continue }
                result.append(clip)
            }
            let leftovers = map.keys.filter { !seen.contains($0) }.sorted()
            for id in leftovers {
                guard let rec = map[id], !rec.isTombstone, let clip = rec.value else { continue }
                result.append(clip)
            }
            return result
        }

        library.saved = orderedClips(map: saved, order: savedOrder)
        library.liked = orderedClips(map: liked, order: likedOrder)
        library.follows = orderedClips(map: follows, order: followsOrder)
        library.disliked = Set(disliked.compactMap { $0.value.isTombstone ? nil : $0.key })
        library.hidden = Set(hidden.compactMap { $0.value.isTombstone ? nil : $0.key })

        var rebuiltLists: [String: [Clip]] = [:]
        for (name, list) in lists where !list.deleted {
            rebuiltLists[name] = orderedClips(map: list.items, order: list.order)
        }
        library.lists = rebuiltLists
    }
}

// MARK: - Encrypted History Payload

struct CloudHistoryEntry: Codable, Equatable, Sendable {
    var clip: Clip
    var position: Double?
    var progress: Double?
    var watchedAt: Date
    var eventID: String
    var deleted: Bool = false
}

struct CloudSearchEntry: Codable, Equatable, Sendable {
    var term: String
    var searchedAt: Date
}

struct CloudHistoryPayload: Codable, Equatable, Sendable {
    var schemaVersion: Int = CloudSchema.currentVersion
    var entries: [String: CloudHistoryEntry] = [:]
    var watchedIDs: Set<String> = []
    var recentSearches: [CloudSearchEntry] = []
    var clearedAt: Date?

    static func build(
        from library: LibraryData,
        previous: CloudHistoryPayload?,
        deviceID: String,
        now: Date = Date()
    ) -> CloudHistoryPayload {
        var payload = CloudHistoryPayload(
            schemaVersion: CloudSchema.currentVersion,
            entries: previous?.entries ?? [:],
            watchedIDs: previous?.watchedIDs ?? [],
            recentSearches: [],
            clearedAt: previous?.clearedAt
        )

        let activeLocalIDs = Set(library.history.map(\.id))
        for clip in library.history where !clip.id.isEmpty && clip.id != Clip.sample.id {
            let pos = library.position[clip.id]
            let prog = library.progress[clip.id]
            if let prev = payload.entries[clip.id], !prev.deleted,
               prev.position == pos, prev.progress == prog, prev.clip == clip {
                continue
            }
            payload.entries[clip.id] = CloudHistoryEntry(
                clip: clip,
                position: pos,
                progress: prog,
                watchedAt: now,
                eventID: "\(deviceID):\(clip.id):\(Int64(now.timeIntervalSince1970 * 1000))",
                deleted: false
            )
            payload.watchedIDs.insert(clip.id)
        }

        // Propagate deletions for entries previously synced that are now absent from local history
        // (only when they aren't simply pushed off the 400-entry window by watchedIDs).
        for (id, prev) in payload.entries where !prev.deleted && !activeLocalIDs.contains(id) {
            if library.watchedIDs?.contains(id) != true {
                var tomb = prev
                tomb.deleted = true
                tomb.watchedAt = now
                payload.entries[id] = tomb
                payload.watchedIDs.remove(id)
            }
        }

        if let localWatched = library.watchedIDs {
            payload.watchedIDs.formUnion(localWatched.filter { !$0.isEmpty && $0 != Clip.sample.id })
        }

        var prevSearchMap = Dictionary(uniqueKeysWithValues: (previous?.recentSearches ?? []).map { ($0.term, $0.searchedAt) })
        var builtSearches: [CloudSearchEntry] = []
        for (index, term) in library.recent.prefix(12).enumerated() where !term.isEmpty {
            let date = prevSearchMap.removeValue(forKey: term) ?? now.addingTimeInterval(-Double(index) * 0.001)
            builtSearches.append(CloudSearchEntry(term: term, searchedAt: date))
        }
        payload.recentSearches = builtSearches
        return payload
    }

    func apply(into library: inout LibraryData) {
        let active = entries.values.filter { !$0.deleted }.sorted { $0.watchedAt > $1.watchedAt }
        let capped = Array(active.prefix(400))
        library.history = capped.map(\.clip)
        var positions: [String: Double] = [:]
        var progresses: [String: Double] = [:]
        for entry in capped where entry.clip.live != true {
            if let pos = entry.position, pos.isFinite, pos >= 0 { positions[entry.clip.id] = pos }
            if let prog = entry.progress, prog.isFinite, prog >= 0 { progresses[entry.clip.id] = min(1, prog) }
        }
        library.position = positions
        library.progress = progresses
        var seen = watchedIDs
        seen.formUnion(library.history.map(\.id))
        for (id, entry) in entries where entry.deleted {
            seen.remove(id)
        }
        library.watchedIDs = seen
        library.recent = Array(recentSearches.sorted { $0.searchedAt > $1.searchedAt }.map(\.term).prefix(12))
    }
}

// MARK: - Encrypted FlowNeuro + HomeQuality Payload

struct FlowCloudEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case open, like, hide, search, skip, save, watch
        case musicListen, musicSkip, musicImpression
        case topicBoost, topicBlock, channelForget, videoCooldown
    }

    var id: String
    var kind: Kind
    var clip: Clip?
    var fraction: Double?
    var minutes: Double?
    var genres: [String]?
    var label: String?
    var channelID: String?
    var deviceID: String
    var timestamp: Date

    static func deterministicID(kind: Kind, target: String, deviceID: String, timestamp: Date) -> String {
        let bucket = Int64(timestamp.timeIntervalSince1970 * 1000)
        return CloudAccountIdentity.sha256Hex(Data("\(kind.rawValue)|\(target)|\(deviceID)|\(bucket)".utf8)).prefix(24).description
    }

    func apply(to state: inout FlowState) {
        switch kind {
        case .open:
            guard let clip else { return }
            state.record(.open, clip: clip, date: timestamp)
        case .like:
            guard let clip else { return }
            state.record(.like, clip: clip, date: timestamp)
        case .hide:
            guard let clip else { return }
            state.record(.hide, clip: clip, date: timestamp)
        case .search:
            guard let clip else { return }
            state.record(.search, clip: clip, date: timestamp)
        case .skip:
            guard let clip else { return }
            state.record(.skip, clip: clip, date: timestamp)
        case .save:
            guard let clip else { return }
            state.record(.save, clip: clip, date: timestamp)
        case .watch:
            guard let clip else { return }
            state.record(.watch(fraction ?? 0.5, minutes ?? 1), clip: clip, date: timestamp)
        case .musicListen:
            guard let clip, clip.musicTrack else { return }
            if state.music == nil { state.music = FlowMusic() }
            let list = genres ?? []
            state.music?.listen(clip, to: min(1, fraction ?? 0.5), genre: list.first, now: timestamp)
            if list.count > 1 {
                state.music?.recordExtraGenres(Array(list.dropFirst()), now: timestamp)
            }
        case .musicSkip:
            guard let clip, clip.musicTrack else { return }
            if state.music == nil { state.music = FlowMusic() }
            state.music?.skip(clip, now: timestamp)
        case .musicImpression:
            guard let clip else { return }
            if state.music == nil { state.music = FlowMusic() }
            state.music?.markShown([clip.id], now: timestamp)
        case .topicBoost:
            guard let label else { return }
            state.home.pick(label, boost: true)
        case .topicBlock:
            guard let label else { return }
            state.home.block(label)
        case .channelForget:
            guard let channelID else { return }
            state.home.forget(channelID)
        case .videoCooldown:
            guard let clip else { return }
            state.home.cool(clip, now: timestamp)
        }
    }
}

struct CloudFlowPayload: Codable, Equatable, Sendable {
    var schemaVersion: Int = CloudSchema.currentVersion
    var revision: Int64 = 0
    var updatedAt: Date
    var deviceID: String
    /// Full FlowState snapshot (home, shorts, music, historySeed).
    var flowState: FlowState
    /// HomeQuality signals (lanes, channels, mood).
    var homeQuality: HomeQualityState
    /// Bounded idempotent event log for concurrent multi-device replay without score distortion.
    var recentEvents: [FlowCloudEvent] = []
    /// Bounded deduplication set of event IDs already baked into `flowState`.
    var appliedEventIDs: [String] = []
    var resetAt: Date?

    static func == (lhs: CloudFlowPayload, rhs: CloudFlowPayload) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion &&
        lhs.revision == rhs.revision &&
        lhs.deviceID == rhs.deviceID &&
        lhs.appliedEventIDs == rhs.appliedEventIDs &&
        lhs.recentEvents == rhs.recentEvents &&
        lhs.resetAt == rhs.resetAt &&
        lhs.flowState.home.interactions == rhs.flowState.home.interactions &&
        lhs.flowState.shorts.interactions == rhs.flowState.shorts.interactions &&
        lhs.flowState.music?.plays == rhs.flowState.music?.plays
    }
}

// MARK: - Encrypted Credential Vault Payload

struct CloudAPIKeyRecord: Codable, Equatable, Sendable {
    /// Key identifier: "OpenAI" or "Compatible:<url>"
    var account: String
    /// Plaintext ONLY inside the AES-256-GCM encrypted envelope. Never written plaintext to Drive or logs.
    var value: String?
    var revision: Int64
    var updatedAt: Date
    var deviceID: String
    var deleted: Bool
}

struct CloudSpotifyOAuthRecord: Codable, Equatable, Sendable {
    var clientID: String
    /// Refresh token only — short-lived access tokens are never synced.
    var refreshToken: String?
    var revision: Int64
    var issuedAt: Date
    var rotatedAt: Date
    var deviceID: String
    var revoked: Bool
    var lastSyncedCursor: TimeInterval?

    /// Spotify Personal-tier refresh tokens expire after 180 days.
    var estimatedExpiryDate: Date {
        issuedAt.addingTimeInterval(180 * 86_400)
    }
}

struct CloudCredentialsPayload: Codable, Equatable, Sendable {
    var schemaVersion: Int = CloudSchema.currentVersion
    var revision: Int64 = 0
    var updatedAt: Date = .distantPast
    var deviceID: String = ""
    /// Public Spotify Client ID (encrypted alongside keys for consistency).
    var spotifyClientID: CloudVersionedRecord<String>?
    /// API keys (OpenAI and OpenAI-compatible bearer keys).
    var apiKeys: [String: CloudAPIKeyRecord] = [:]
    /// Optional Spotify OAuth refresh token (explicit opt-in only). Google OAuth tokens are NEVER stored here.
    var spotifyOAuth: CloudSpotifyOAuthRecord?

    /// Explicitly guarantees Google OAuth credentials can never be serialized in this payload.
    func containsDisallowedProviderKeys() -> Bool {
        apiKeys.keys.contains { lower in
            let k = lower.lowercased()
            return k.contains("youtubeoauth") || k.contains("googleoauth") || k.contains("driveoauth")
        }
    }
}
