import Foundation

/// Pure deterministic, idempotent, commutative conflict resolution across Tuba Cloud categories.
enum CloudMerge {
    // MARK: - Deterministic Winner Selection

    /// Returns true if `incoming` wins over `current`. Never relies solely on wall-clock time.
    static func wins(
        revision incRev: Int64, updatedAt incDate: Date, deviceID incDev: String,
        over curRev: Int64, updatedAt curDate: Date, deviceID curDev: String
    ) -> Bool {
        if incRev != curRev { return incRev > curRev }
        if incDate != curDate { return incDate > curDate }
        return incDev > curDev
    }

    // MARK: - Preferences

    static func mergePreferences(
        local: CloudPreferencesPayload,
        remote: CloudPreferencesPayload
    ) -> CloudPreferencesPayload {
        var merged = CloudPreferencesPayload(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            settings: [:]
        )
        let allKeys = Set(local.settings.keys).union(remote.settings.keys)
        for key in allKeys where CloudPreferencesPayload.allowedKeyNames.contains(key) {
            switch (local.settings[key], remote.settings[key]) {
            case (let l?, nil):
                merged.settings[key] = l
            case (nil, let r?):
                merged.settings[key] = r
            case (let l?, let r?):
                // Never allow a fresh install's implicit default to override an explicit remote setting.
                if r.isExplicit && !l.isExplicit {
                    merged.settings[key] = r
                } else if l.isExplicit && !r.isExplicit {
                    merged.settings[key] = l
                } else if wins(
                    revision: r.revision, updatedAt: r.updatedAt, deviceID: r.deviceID,
                    over: l.revision, updatedAt: l.updatedAt, deviceID: l.deviceID
                ) {
                    merged.settings[key] = r
                } else {
                    merged.settings[key] = l
                }
            case (nil, nil):
                break
            }
        }
        return merged
    }

    // MARK: - Library

    private static func mergeRecords<T: Codable & Sendable & Equatable>(
        local: [String: CloudVersionedRecord<T>],
        remote: [String: CloudVersionedRecord<T>]
    ) -> [String: CloudVersionedRecord<T>] {
        var result: [String: CloudVersionedRecord<T>] = [:]
        for key in Set(local.keys).union(remote.keys) {
            switch (local[key], remote[key]) {
            case (let l?, nil):
                result[key] = l
            case (nil, let r?):
                result[key] = r
            case (let l?, let r?):
                let chooseRemote: Bool
                if r.revision != l.revision {
                    chooseRemote = r.revision > l.revision
                } else if r.updatedAt != l.updatedAt {
                    chooseRemote = r.updatedAt > l.updatedAt
                } else if r.deleted != l.deleted {
                    // Deterministic tombstone precedence on exact tie so deletions don't resurrect.
                    chooseRemote = r.deleted
                } else {
                    chooseRemote = r.deviceID > l.deviceID
                }
                result[key] = chooseRemote ? r : l
            case (nil, nil):
                break
            }
        }
        return result
    }

    private static func mergeOrder(
        primary: [String],
        secondary: [String],
        activeRecords: [String: CloudVersionedRecord<Clip>]
    ) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for id in primary + secondary {
            guard let rec = activeRecords[id], !rec.isTombstone, seen.insert(id).inserted else { continue }
            merged.append(id)
        }
        return merged
    }

    static func mergeLibrary(
        local: CloudLibraryPayload,
        remote: CloudLibraryPayload
    ) -> CloudLibraryPayload {
        let saved = mergeRecords(local: local.saved, remote: remote.saved)
        let liked = mergeRecords(local: local.liked, remote: remote.liked)
        let follows = mergeRecords(local: local.follows, remote: remote.follows)
        let disliked = mergeRecords(local: local.disliked, remote: remote.disliked)
        let hidden = mergeRecords(local: local.hidden, remote: remote.hidden)

        var lists: [String: CloudPlaylistRecord] = [:]
        for name in Set(local.lists.keys).union(remote.lists.keys) {
            switch (local.lists[name], remote.lists[name]) {
            case (let l?, nil):
                lists[name] = l
            case (nil, let r?):
                lists[name] = r
            case (let l?, let r?):
                let remoteWins = wins(
                    revision: r.revision, updatedAt: r.updatedAt, deviceID: r.deviceID,
                    over: l.revision, updatedAt: l.updatedAt, deviceID: l.deviceID
                ) || (r.revision == l.revision && r.updatedAt == l.updatedAt && r.deleted && !l.deleted)

                // If both playlists are alive, merge membership record-by-record so additions on both devices survive.
                if !l.deleted && !r.deleted {
                    let mergedItems = mergeRecords(local: l.items, remote: r.items)
                    let mergedOrder = mergeOrder(
                        primary: remoteWins ? r.order : l.order,
                        secondary: remoteWins ? l.order : r.order,
                        activeRecords: mergedItems
                    )
                    lists[name] = CloudPlaylistRecord(
                        name: name,
                        items: mergedItems,
                        order: mergedOrder,
                        revision: max(l.revision, r.revision),
                        updatedAt: max(l.updatedAt, r.updatedAt),
                        deviceID: remoteWins ? r.deviceID : l.deviceID,
                        deleted: false
                    )
                } else {
                    lists[name] = remoteWins ? r : l
                }
            case (nil, nil):
                break
            }
        }

        return CloudLibraryPayload(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            saved: saved,
            savedOrder: mergeOrder(primary: local.savedOrder, secondary: remote.savedOrder, activeRecords: saved),
            liked: liked,
            likedOrder: mergeOrder(primary: local.likedOrder, secondary: remote.likedOrder, activeRecords: liked),
            disliked: disliked,
            follows: follows,
            followsOrder: mergeOrder(primary: local.followsOrder, secondary: remote.followsOrder, activeRecords: follows),
            hidden: hidden,
            lists: lists
        )
    }

    // MARK: - Watch & Search History

    static func mergeHistory(
        local: CloudHistoryPayload,
        remote: CloudHistoryPayload
    ) -> CloudHistoryPayload {
        // Honour explicit history clears across devices.
        let clearedAt: Date? = [local.clearedAt, remote.clearedAt].compactMap { $0 }.max()

        var entries: [String: CloudHistoryEntry] = [:]
        for id in Set(local.entries.keys).union(remote.entries.keys) {
            let l = local.entries[id].flatMap { entry -> CloudHistoryEntry? in
                if let clearedAt, entry.watchedAt < clearedAt { return nil }
                return entry
            }
            let r = remote.entries[id].flatMap { entry -> CloudHistoryEntry? in
                if let clearedAt, entry.watchedAt < clearedAt { return nil }
                return entry
            }
            switch (l, r) {
            case (let a?, nil): entries[id] = a
            case (nil, let b?): entries[id] = b
            case (let a?, let b?):
                if a.eventID == b.eventID {
                    entries[id] = a.deleted ? a : b
                } else if b.watchedAt > a.watchedAt {
                    entries[id] = b
                } else if a.watchedAt > b.watchedAt {
                    entries[id] = a
                } else if b.deleted != a.deleted {
                    entries[id] = b.deleted ? b : a
                } else {
                    entries[id] = (b.progress ?? 0) >= (a.progress ?? 0) ? b : a
                }
            case (nil, nil): break
            }
        }

        // Trim tombstones only beyond a generous window; cap active entries to 400 inside apply().
        var watched = Set<String>()
        if clearedAt == nil {
            watched.formUnion(local.watchedIDs)
            watched.formUnion(remote.watchedIDs)
        } else {
            // Only keep IDs backed by post-clear entries when a clear timestamp exists.
            for (id, entry) in entries where !entry.deleted {
                watched.insert(id)
            }
        }
        for (id, entry) in entries where entry.deleted {
            watched.remove(id)
        }

        var searchMap: [String: Date] = [:]
        for entry in local.recentSearches + remote.recentSearches {
            if let clearedAt, entry.searchedAt < clearedAt { continue }
            if let existing = searchMap[entry.term] {
                if entry.searchedAt > existing { searchMap[entry.term] = entry.searchedAt }
            } else {
                searchMap[entry.term] = entry.searchedAt
            }
        }
        let searches = searchMap
            .map { CloudSearchEntry(term: $0.key, searchedAt: $0.value) }
            .sorted { $0.searchedAt > $1.searchedAt }
            .prefix(12)

        return CloudHistoryPayload(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            entries: entries,
            watchedIDs: watched,
            recentSearches: Array(searches),
            clearedAt: clearedAt
        )
    }

    // MARK: - FlowNeuro + Music + HomeQuality

    /// Merges two FlowNeuro payloads using idempotent event replay and safe sufficient-statistics merging.
    /// Avoids naively averaging or summing derived recommendation scores that would distort weights.
    static func mergeFlow(
        local: CloudFlowPayload,
        remote: CloudFlowPayload,
        lastSyncedRevision: Int64
    ) -> CloudFlowPayload {
        // Honour explicit profile reset if one side reset more recently than the other's data.
        if let rReset = remote.resetAt, local.resetAt.map({ rReset > $0 }) ?? true {
            if local.updatedAt <= rReset { return remote }
        }
        if let lReset = local.resetAt, remote.resetAt.map({ lReset > $0 }) ?? true {
            if remote.updatedAt <= lReset { return local }
        }

        // Choose base snapshot deterministically:
        // If remote strictly advanced beyond our last synced revision and we have no local event delta, adopt remote directly.
        let remoteIsNewerBase: Bool = {
            if remote.revision > local.revision { return true }
            if local.revision > remote.revision { return false }
            let lScore = local.flowState.home.interactions + local.flowState.shorts.interactions + (local.flowState.music?.plays ?? 0)
            let rScore = remote.flowState.home.interactions + remote.flowState.shorts.interactions + (remote.flowState.music?.plays ?? 0)
            if rScore != lScore { return rScore > lScore }
            if remote.updatedAt != local.updatedAt { return remote.updatedAt > local.updatedAt }
            return remote.deviceID > local.deviceID
        }()

        let base = remoteIsNewerBase ? remote : local
        let other = remoteIsNewerBase ? local : remote

        var mergedState = base.flowState
        var appliedSet = Set(base.appliedEventIDs)
        var appliedOrder = base.appliedEventIDs
        // Treat events already present in `base.recentEvents` as seen too so a payload
        // missing an ID from `appliedEventIDs` can never double-apply the same event.
        var seenByBase = appliedSet.union(base.recentEvents.map(\.id))

        // Replay only unseen, deduplicated events from the secondary side onto the base snapshot.
        let unseenEvents = other.recentEvents
            .filter { seenByBase.insert($0.id).inserted }
            .sorted { a, b in
                if a.timestamp != b.timestamp { return a.timestamp < b.timestamp }
                return a.id < b.id
            }

        for event in unseenEvents {
            event.apply(to: &mergedState)
            if appliedSet.insert(event.id).inserted {
                appliedOrder.append(event.id)
            }
        }

        // Merge commutative/idempotent profile preferences and suppression sets (never lose a block/hide/seen).
        mergeProfileMetadata(target: &mergedState.home, source: other.flowState.home)
        mergeProfileMetadata(target: &mergedState.shorts, source: other.flowState.shorts)

        // Merge music profile safely (deduplicated play timestamps, imported Spotify history,
        // seed tracks, artists, co-occurrence graph, rotation, blocks, related artists, impressions).
        if let otherMusic = other.flowState.music {
            if var targetMusic = mergedState.music {
                mergeMusicMetadata(target: &targetMusic, source: otherMusic)
                mergedState.music = targetMusic
            } else {
                mergedState.music = otherMusic
            }
        }

        // Merge historySeed if missing on base.
        if mergedState.historySeed == nil { mergedState.historySeed = other.flowState.historySeed }

        // Merge HomeQuality monotonic counters safely (avoid doubling derived boosts).
        let mergedQuality = mergeHomeQuality(base: base.homeQuality, other: other.homeQuality)

        // Merge event log deduplicated by event ID, bounded to latest 1000 events.
        var eventByID: [String: FlowCloudEvent] = [:]
        for e in base.recentEvents + other.recentEvents {
            if eventByID[e.id] == nil { eventByID[e.id] = e }
        }
        let mergedEvents = eventByID.values
            .sorted { a, b in a.timestamp == b.timestamp ? a.id < b.id : a.timestamp < b.timestamp }
            .suffix(1000)

        // Merge applied IDs bounded to 2000 most recent.
        for id in other.appliedEventIDs where appliedSet.insert(id).inserted {
            appliedOrder.append(id)
        }
        let boundedApplied = Array(appliedOrder.suffix(2000))

        let nextRevision = max(local.revision, remote.revision, lastSyncedRevision)
        return CloudFlowPayload(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            revision: nextRevision,
            updatedAt: max(local.updatedAt, remote.updatedAt),
            deviceID: remoteIsNewerBase ? remote.deviceID : local.deviceID,
            flowState: mergedState,
            homeQuality: mergedQuality,
            recentEvents: Array(mergedEvents),
            appliedEventIDs: boundedApplied,
            resetAt: [local.resetAt, remote.resetAt].compactMap { $0 }.max()
        )
    }

    private static func mergeProfileMetadata(target: inout FlowProfile, source: FlowProfile) {
        if let srcPrefs = source.preferences {
            var dst = target.preferences ?? FlowPreferences()
            dst.preferred.formUnion(srcPrefs.preferred)
            dst.blocked.formUnion(srcPrefs.blocked)
            dst.preferred.subtract(dst.blocked)
            dst.blockedChannels.formUnion(srcPrefs.blockedChannels)
            dst.onboarded = dst.onboarded || srcPrefs.onboarded
            target.preferences = dst
        }

        // Merge progress map by max completion fraction.
        if let srcProg = source.progress, !srcProg.isEmpty {
            var dst = target.progress ?? [:]
            for (id, value) in srcProg {
                dst[id] = max(dst[id] ?? 0, value)
            }
            if dst.count > 3000 { dst = dst.strongest(2500) }
            target.progress = dst
        }

        // Merge seen shorts & suppression maps by max timestamp.
        for (id, date) in source.shortSeen {
            if date > (target.shortSeen[id] ?? .distantPast) { target.shortSeen[id] = date }
        }
        if let srcSup = source.suppressedVideos {
            var dst = target.suppressedVideos ?? [:]
            for (id, date) in srcSup where date > (dst[id] ?? .distantPast) { dst[id] = date }
            target.suppressedVideos = dst.strongest(5000)
        }
        if let srcCh = source.suppressedChannels {
            var dst = target.suppressedChannels ?? [:]
            for (id, date) in srcCh where date > (dst[id] ?? .distantPast) { dst[id] = date }
            target.suppressedChannels = dst
        }
        if let srcCool = source.cooledSubjects {
            var dst = target.cooledSubjects ?? [:]
            for (id, date) in srcCool where date > (dst[id] ?? .distantPast) { dst[id] = date }
            target.cooledSubjects = dst.strongest(40)
        }

        // Deduplicated impression merge (keep newest date and max count per video).
        for (id, imp) in source.impressions {
            if let existing = target.impressions[id] {
                target.impressions[id] = FlowImpression(
                    date: max(existing.date, imp.date),
                    count: max(existing.count, imp.count)
                )
            } else {
                target.impressions[id] = imp
            }
        }
    }

    private static func mergeMusicMetadata(
        target: inout FlowMusic,
        source: FlowMusic
    ) {
        // Always union blocks & seen sets.
        target.blocked.formUnion(source.blocked)
        target.seen.formUnion(source.seen)

        // Merge dislikes by newest timestamp.
        for (artist, date) in source.dislikes {
            if date > (target.dislikes[artist] ?? .distantPast) { target.dislikes[artist] = date }
        }

        // Merge track metadata & deduplicated play timestamps (keyed to second precision).
        for (id, clip) in source.tracks where target.tracks[id] == nil {
            target.tracks[id] = clip
        }
        for (id, stamps) in source.history {
            var existing = target.history[id] ?? []
            var seenSeconds = Set(existing.map { Int64($0.timeIntervalSince1970) })
            for stamp in stamps {
                let sec = Int64(stamp.timeIntervalSince1970)
                if seenSeconds.insert(sec).inserted {
                    existing.append(stamp)
                }
            }
            target.history[id] = Array(existing.sorted().suffix(8))
        }

        // Merge seedTracks deduplicated by artistKey + lowercased title.
        if let srcSeeds = source.seedTracks, !srcSeeds.isEmpty {
            var map = Dictionary(uniqueKeysWithValues: (target.seedTracks ?? []).map {
                ("\($0.artistKey)\t\($0.title.lowercased())", $0)
            })
            for seed in srcSeeds {
                let key = "\(seed.artistKey)\t\(seed.title.lowercased())"
                if var existing = map[key] {
                    existing.plays = max(existing.plays, seed.plays)
                    if let d = seed.lastPlayed, d > (existing.lastPlayed ?? .distantPast) { existing.lastPlayed = d }
                    map[key] = existing
                } else {
                    map[key] = seed
                }
            }
            target.seedTracks = Array(map.values.sorted { a, b in
                if a.plays != b.plays { return a.plays > b.plays }
                return (a.lastPlayed ?? .distantPast) > (b.lastPlayed ?? .distantPast)
            }.prefix(200))
        }

        // Merge related artists map (union, bounded to 16 per artist).
        if let srcRelated = source.related {
            var map = target.related ?? [:]
            for (anchor, list) in srcRelated {
                var existing = map[anchor] ?? []
                var dedup = Set(existing.map { $0.lowercased() })
                for name in list where dedup.insert(name.lowercased()).inserted {
                    existing.append(name)
                    if existing.count >= 16 { break }
                }
                map[anchor] = existing
            }
            target.related = map
        }

        // Always merge artist records with monotonic max/union so imported Spotify artists
        // survive even when concurrent music listen/skip events were also replayed.
        for blockedKey in source.blocked where target.artists[blockedKey] != nil {
            target.artists[blockedKey]?.score = 0
            target.artists[blockedKey]?.liked = false
        }
        for (key, srcArtist) in source.artists {
            if target.blocked.contains(key) {
                var blockedArtist = target.artists[key] ?? srcArtist
                blockedArtist.score = 0
                blockedArtist.liked = false
                target.artists[key] = blockedArtist
                continue
            }
            if var dst = target.artists[key] {
                dst.plays = max(dst.plays, srcArtist.plays)
                dst.score = max(dst.score, srcArtist.score)
                dst.liked = dst.liked || srcArtist.liked
                dst.lastPlayed = max(dst.lastPlayed, srcArtist.lastPlayed)
                if dst.display.isEmpty { dst.display = srcArtist.display }
                target.artists[key] = dst
            } else {
                target.artists[key] = srcArtist
            }
        }

        // Merge co-occurrence graph and rotation weights built from listens and Spotify history.
        for (edge, weight) in source.graph {
            target.graph[edge] = max(target.graph[edge] ?? 0, weight)
        }
        for (key, weight) in source.rotation where !target.blocked.contains(key) {
            target.rotation[key] = max(target.rotation[key] ?? 0, weight)
        }
        target.rotation = target.rotation.filter { !target.blocked.contains($0.key) }
        target.plays = max(target.plays, source.plays)

        // Merge Spotify Extended History import summary deterministically.
        if let srcImport = source.spotifyImport {
            if let dstImport = target.spotifyImport {
                if srcImport.importedAt > dstImport.importedAt {
                    target.spotifyImport = srcImport
                } else if srcImport.importedAt == dstImport.importedAt {
                    target.spotifyImport = FlowMusic.SpotifyImportSummary(
                        plays: max(dstImport.plays, srcImport.plays),
                        artists: max(dstImport.artists, srcImport.artists),
                        tracks: max(dstImport.tracks, srcImport.tracks),
                        importedAt: dstImport.importedAt
                    )
                }
            } else {
                target.spotifyImport = srcImport
            }
        }

        // Respect FlowMusic's bounded storage caps after merging.
        if target.artists.count > 600 {
            target.artists = Dictionary(uniqueKeysWithValues: target.artists.sorted { $0.value.score > $1.value.score }.prefix(500).map { ($0.key, $0.value) })
        }
        if target.rotation.count > 400 { target.rotation = target.rotation.strongest(300) }
        if target.graph.count > 2000 { target.graph = target.graph.strongest(1500) }
        if target.seen.count > 3000 { target.seen = Set(target.seen.sorted().suffix(2500)) }

        // Merge impressions & skips by max.
        if let srcShown = source.shown {
            var dst = target.shown ?? [:]
            for (id, date) in srcShown where date > (dst[id] ?? .distantPast) { dst[id] = date }
            target.shown = dst
        }
        if let srcSkips = source.skips {
            var dst = target.skips ?? [:]
            for (id, count) in srcSkips { dst[id] = max(dst[id] ?? 0, count) }
            target.skips = dst
        }
    }

    private static func mergeHomeQuality(base: HomeQualityState, other: HomeQualityState) -> HomeQualityState {
        var lanes = base.lanes
        for (key, src) in other.lanes {
            if var dst = lanes[key] {
                dst.wins = max(dst.wins, src.wins)
                dst.attempts = max(dst.attempts, src.attempts)
                lanes[key] = dst
            } else {
                lanes[key] = src
            }
        }

        var channels = base.channels
        for (key, src) in other.channels {
            if var dst = channels[key] {
                dst.impressions = max(dst.impressions, src.impressions)
                dst.clicks = max(dst.clicks, src.clicks)
                dst.completions = max(dst.completions, src.completions)
                dst.skips = max(dst.skips, src.skips)
                channels[key] = dst
            } else {
                channels[key] = src
            }
        }

        // Mood entries are short-lived (90 min), merge newest unique entries.
        var moodSeen = Set<String>()
        let combinedMood = (base.mood + other.mood)
            .sorted { $0.date > $1.date }
            .filter { moodSeen.insert("\($0.terms.joined(separator: ","))|\(Int64($0.date.timeIntervalSince1970))").inserted }
            .prefix(3)

        return HomeQualityState(
            lanes: lanes,
            channels: channels,
            mood: Array(combinedMood)
        )
    }

    // MARK: - Credentials Vault

    static func mergeCredentials(
        local: CloudCredentialsPayload,
        remote: CloudCredentialsPayload
    ) -> CloudCredentialsPayload {
        var merged = CloudCredentialsPayload(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            revision: max(local.revision, remote.revision),
            updatedAt: max(local.updatedAt, remote.updatedAt),
            deviceID: local.updatedAt >= remote.updatedAt ? local.deviceID : remote.deviceID
        )

        // Spotify public Client ID (record-level LWW).
        switch (local.spotifyClientID, remote.spotifyClientID) {
        case (let l?, nil): merged.spotifyClientID = l
        case (nil, let r?): merged.spotifyClientID = r
        case (let l?, let r?):
            let remoteWins = wins(
                revision: r.revision, updatedAt: r.updatedAt, deviceID: r.deviceID,
                over: l.revision, updatedAt: l.updatedAt, deviceID: l.deviceID
            )
            merged.spotifyClientID = remoteWins ? r : l
        case (nil, nil): break
        }

        // API keys (explicit record-level revision + tombstone handling).
        for account in Set(local.apiKeys.keys).union(remote.apiKeys.keys) {
            let k = account.lowercased()
            // Defense in depth: never carry Google/YouTube/Drive OAuth tokens into credentials vault.
            if k.contains("youtubeoauth") || k.contains("googleoauth") || k.contains("driveoauth") { continue }
            switch (local.apiKeys[account], remote.apiKeys[account]) {
            case (let l?, nil): merged.apiKeys[account] = l
            case (nil, let r?): merged.apiKeys[account] = r
            case (let l?, let r?):
                let remoteWins = wins(
                    revision: r.revision, updatedAt: r.updatedAt, deviceID: r.deviceID,
                    over: l.revision, updatedAt: l.updatedAt, deviceID: l.deviceID
                ) || (r.revision == l.revision && r.updatedAt == l.updatedAt && r.deleted && !l.deleted)
                merged.apiKeys[account] = remoteWins ? r : l
            case (nil, nil): break
            }
        }

        // Spotify OAuth refresh token: provider-aware rotation conflict resolution.
        // The most recently rotated revision wins to respect token rotation chains.
        switch (local.spotifyOAuth, remote.spotifyOAuth) {
        case (let l?, nil): merged.spotifyOAuth = l
        case (nil, let r?): merged.spotifyOAuth = r
        case (let l?, let r?):
            let remoteWins: Bool
            if r.revision != l.revision {
                remoteWins = r.revision > l.revision
            } else if r.rotatedAt != l.rotatedAt {
                remoteWins = r.rotatedAt > l.rotatedAt
            } else if r.revoked != l.revoked {
                remoteWins = r.revoked
            } else {
                remoteWins = r.deviceID > l.deviceID
            }
            merged.spotifyOAuth = remoteWins ? r : l
        case (nil, nil): break
        }

        return merged
    }
}
