import XCTest
@testable import Tuba

final class SpotifyTests: XCTestCase {
    func testPKCEValidationAndCallback() throws {
        let validID = "0123456789abcdef0123456789abcdef"
        XCTAssertTrue(SpotifyAuth.validClientID(validID))
        XCTAssertFalse(SpotifyAuth.validClientID("too-short"))
        XCTAssertFalse(SpotifyAuth.validClientID("0123456789abcdef0123456789abcdeg"))

        let auth = try SpotifyAuth(validID)
        let start = try XCTUnwrap(URLComponents(url: auth.startURL(), resolvingAgainstBaseURL: false))
        XCTAssertEqual(start.scheme, "https")
        XCTAssertEqual(start.host, "accounts.spotify.com")
        XCTAssertEqual(start.queryItems?.first { $0.name == "redirect_uri" }?.value, "tuba-spotify://callback")
        XCTAssertEqual(start.queryItems?.first { $0.name == "code_challenge_method" }?.value, "S256")
        XCTAssertEqual(start.queryItems?.first { $0.name == "client_id" }?.value, validID)
        let scopes = Set((start.queryItems?.first { $0.name == "scope" }?.value ?? "").split(separator: " ").map(String.init))
        XCTAssertTrue(scopes.isSuperset(of: ["user-top-read", "user-read-recently-played", "user-library-read", "user-follow-read"]))

        let ok = URL(string: "tuba-spotify://callback?code=abc123&state=\(auth.state)")!
        XCTAssertEqual(try auth.code(from: ok), "abc123")
        XCTAssertThrowsError(try auth.code(from: URL(string: "tuba-spotify://callback?code=abc&state=wrong")!))
        XCTAssertThrowsError(try auth.code(from: URL(string: "tuba-spotify://callback?error=access_denied&state=\(auth.state)")!))
        XCTAssertThrowsError(try auth.code(from: URL(string: "other://callback?code=abc&state=\(auth.state)")!))
    }

    func testHistoryImportExtendedAndStandard() throws {
        let extended = Data(#"""
        [
          {"ts":"2026-12-01T12:00:00Z","ms_played":180000,"master_metadata_track_name":"Let It Happen","master_metadata_album_artist_name":"Tame Impala"},
          {"ts":"2026-12-01T12:05:00Z","ms_played":5000,"master_metadata_track_name":"Skip Me","master_metadata_album_artist_name":"Artist"},
          {"ts":"2026-12-01T12:10:00Z","ms_played":300000,"master_metadata_track_name":null,"master_metadata_album_artist_name":null}
        ]
        """#.utf8)
        let parsedExtended = try SpotifyHistoryImport.parse(extended)
        XCTAssertEqual(parsedExtended.count, 1)
        XCTAssertEqual(parsedExtended[0].artist, "Tame Impala")
        XCTAssertEqual(parsedExtended[0].track, "Let It Happen")

        let standard = Data(#"""
        [
          {"endTime":"2026-12-01 14:30","msPlayed":210000,"trackName":"Borderline","artistName":"Tame Impala"},
          {"endTime":"2026-12-01 14:31","msPlayed":10000,"trackName":"Short Skip","artistName":"Other"}
        ]
        """#.utf8)
        let parsedStandard = try SpotifyHistoryImport.parse(standard)
        XCTAssertEqual(parsedStandard.count, 1)
        XCTAssertEqual(parsedStandard[0].track, "Borderline")

        // Modern Spotify extended export (ip_addr, audiobook_* fields, no username), plus UTF-8 BOM, malformed rows, float ms_played, and ReadMe timestamp format.
        var modernWithBOM = Data([0xEF, 0xBB, 0xBF])
        modernWithBOM.append(Data(#"""
        [
          {
            "ts" : "2018-10-17T15:50:06Z",
            "platform" : "Windows 10 (10.0.17134; x64; AppX)",
            "ms_played" : 36050,
            "conn_country" : "US",
            "ip_addr" : "151.188.97.170",
            "master_metadata_track_name" : "Dreams - 2004 Remaster",
            "master_metadata_album_artist_name" : "Fleetwood Mac",
            "master_metadata_album_album_name" : "Rumours",
            "spotify_track_uri" : "spotify:track:0ofHAoxe9vBkTCp2UQIavz",
            "episode_name" : null,
            "episode_show_name" : null,
            "spotify_episode_uri" : null,
            "audiobook_title" : null,
            "audiobook_uri" : null,
            "audiobook_chapter_uri" : null,
            "audiobook_chapter_title" : null,
            "reason_start" : "playbtn",
            "reason_end" : "endplay",
            "shuffle" : false,
            "skipped" : false,
            "offline" : false,
            "offline_timestamp" : null,
            "incognito_mode" : false
          },
          null,
          {"ts": 42, "ms_played": "bad"},
          {"ts": "2018-10-17 15:56:31", "ms_played": 158180.0, "master_metadata_track_name": "Second Hand News - 2004 Remaster", "master_metadata_album_artist_name": "Fleetwood Mac"},
          {"ts": "2018-10-17T15:50:28Z", "ms_played": 20930, "master_metadata_track_name": "Never Going Back Again - 2004 Remaster", "master_metadata_album_artist_name": "Fleetwood Mac"}
        ]
        """#.utf8))
        let parsedModern = try SpotifyHistoryImport.parse(modernWithBOM)
        XCTAssertEqual(parsedModern.map(\.track), ["Dreams - 2004 Remaster", "Second Hand News - 2004 Remaster"])
        XCTAssertEqual(parsedModern[1].msPlayed, 158_180)

        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "Streaming_History_Audio_2018_0.json")
        try modernWithBOM.write(to: file)
        XCTAssertEqual(try SpotifyHistoryImport.read(file).count, 2)

        let videoOnly = Data(#"""
        [{"ts":"2026-01-01T12:00:00Z","ms_played":180000,"master_metadata_track_name":null,"master_metadata_album_artist_name":null,"episode_name":"Show Episode"}]
        """#.utf8)
        XCTAssertThrowsError(try SpotifyHistoryImport.parse(videoOnly)) { error in
            XCTAssertEqual(error as? SpotifyHistoryImportError, .empty)
        }
        XCTAssertThrowsError(try SpotifyHistoryImport.parse(Data("[]".utf8))) { error in
            XCTAssertEqual(error as? SpotifyHistoryImportError, .empty)
        }
        XCTAssertThrowsError(try SpotifyHistoryImport.parse(Data(#"[{"foo":"bar"}]"#.utf8))) { error in
            XCTAssertEqual(error as? SpotifyHistoryImportError, .format)
        }
        XCTAssertThrowsError(try SpotifyHistoryImport.parse(Data("{}".utf8))) { error in
            XCTAssertEqual(error as? SpotifyHistoryImportError, .format)
        }
    }

    func testFlowMusicMergesSpotifyAndTopicChannel() throws {
        var music = FlowMusic()
        let topicID = "UC_tameimpala_topic"
        music.artists[topicID] = .init(display: "Tame Impala - Topic", plays: 2, score: 0.4, liked: false, lastPlayed: .distantPast)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        music.mergeSpotifyArtists([
            (name: "Tame Impala", weight: 0.85, lastPlayed: now),
            (name: "Khruangbin", weight: 0.75, lastPlayed: now),
        ], now: now)
        // Reconciled into existing Topic channel ID instead of duplicating.
        XCTAssertEqual(music.artists.count, 2)
        XCTAssertEqual(music.artists[topicID]?.score ?? 0, 0.85, accuracy: 0.001)

        let events = [
            SpotifyPlayEvent(artist: "Tame Impala", track: "Let It Happen", playedAt: now.addingTimeInterval(-600), msPlayed: 240_000),
            SpotifyPlayEvent(artist: "Khruangbin", track: "Time", playedAt: now.addingTimeInterval(-300), msPlayed: 200_000),
            SpotifyPlayEvent(artist: "Skipped", track: "Nope", playedAt: now, msPlayed: 5_000),
        ]
        let summary = music.mergeSpotifyPlays(events, now: now)
        XCTAssertEqual(summary.plays, 2)
        XCTAssertEqual(music.graph[music.pair(topicID, "khruangbin")], 1)
        XCTAssertEqual(music.seedTrackQueries().count, 2)
        XCTAssertEqual(music.seedArtistNames().count, 2)

        // Archive round-trip preserves seedTracks.
        var state = FlowState()
        state.music = music
        let encoded = try FlowExchange.export(state, .music)
        let decoded = try FlowExchange.read(encoded, .music)
        XCTAssertEqual(decoded.music?.seedTracks?.count, 2)
    }

    func testSongDeduplicationPrefersOfficialAndKeepsVariants() {
        let lyric = Clip(id: "lyric000001", title: "Tame Impala - Let It Happen (Lyrics)", channel: "7clouds", category: "Music")
        let video = Clip(id: "video000002", title: "Tame Impala - Let It Happen (Official Video)", channel: "Tame Impala", category: "Music")
        let topic = Clip(id: "topic000003", title: "Let It Happen", channel: "Tame Impala - Topic", category: "Music")
        let swapped = Clip(id: "swap0000004", title: "Let It Happen - Tame Impala [HD]", channel: "Tame Impala", category: "Music")
        let remix = Clip(id: "remix000005", title: "Tame Impala - Let It Happen (Soulwax Remix)", channel: "Tame Impala - Topic", category: "Music")
        let live = Clip(id: "live0000006", title: "Let It Happen (Live at Glastonbury)", channel: "Tame Impala", category: "Music")
        let other = Clip(id: "other000007", title: "Home", channel: "LCD Soundsystem - Topic", category: "Music")
        let sameTitle = Clip(id: "other000008", title: "Home", channel: "Edward Sharpe - Topic", category: "Music")

        XCTAssertEqual(lyric.songFingerprint, topic.songFingerprint)
        XCTAssertEqual(video.songFingerprint, topic.songFingerprint)
        XCTAssertEqual(swapped.songFingerprint, topic.songFingerprint)
        XCTAssertNotEqual(remix.songFingerprint, topic.songFingerprint)
        XCTAssertNotEqual(live.songFingerprint, topic.songFingerprint)
        XCTAssertNotEqual(other.songFingerprint, sameTitle.songFingerprint)

        let deduped = FlowMusic().deduplicateSongs([lyric, video, topic, swapped, remix, live, other, sameTitle])
        // Topic upload wins the shared fingerprint at the first position, while variants and different artists stay.
        XCTAssertEqual(deduped.map(\.id), ["topic000003", "remix000005", "live0000006", "other000007", "other000008"])

        let repeated = [
            Clip(id: "a1", title: "One", channel: "Artist A", channelID: "UC_a"),
            Clip(id: "a2", title: "Two", channel: "Artist A", channelID: "UC_a"),
            Clip(id: "a3", title: "Three", channel: "Artist A", channelID: "UC_a"),
            Clip(id: "b1", title: "Four", channel: "Artist B", channelID: "UC_b"),
        ]
        XCTAssertEqual(FlowMusic.diversifyArtists(repeated, surface: .discover).map(\.id), ["a1", "b1", "a2", "a3"])
        XCTAssertEqual(FlowMusic.diversifyArtists(repeated, surface: .radio).map(\.id), ["a1", "a2", "b1", "a3"])
    }

    func testMusicRelatedGraphSkipImpressionAndDynamicYear() {
        var rng2026 = FlowRandom(42)
        var rng2027 = FlowRandom(42)
        let seen2026 = (0..<12).map { _ in rng2026.freshness(year: 2026) }
        let seen2027 = (0..<12).map { _ in rng2027.freshness(year: 2027) }
        XCTAssertTrue(seen2026.allSatisfy { ["2025", "2026", "new", "latest"].contains($0) })
        XCTAssertTrue(seen2027.allSatisfy { ["2026", "2027", "new", "latest"].contains($0) })

        var music = FlowMusic()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Reconcile Topic display string into UC channel ID.
        music.artists["tame impala"] = .init(display: "Tame Impala", plays: 3, score: 0.7, liked: false, lastPlayed: now)
        let topicClip = Clip(id: "topictrack1", title: "Let It Happen", channel: "Tame Impala - Topic", channelID: "UC_tame", category: "Music")
        music.listen(topicClip, to: 0.9, now: now)
        XCTAssertNil(music.artists["tame impala"])
        XCTAssertNotNil(music.artists["UC_tame"])

        // Related graph learns adjacent artists from related clips and strips "- Topic".
        let neighbour = Clip(id: "neighbr0001", title: "White Gloves", channel: "Khruangbin - Topic", channelID: "UC_khru", category: "Music")
        music.recordRelated(for: topicClip, related: [neighbour])
        XCTAssertEqual(music.relatedArtists(for: "Tame Impala"), ["Khruangbin"])

        // Skip and recently-shown tracks demote behind fresher picks in Radio/Discover.
        let fresh = Clip(id: "freshtrck01", title: "New Song", channel: "Parcels - Topic", channelID: "UC_parc", category: "Music")
        music.skip(neighbour, now: now)
        music.markShown([topicClip.id], now: now)
        let ordered = music.demoteShownAndSkipped([topicClip, neighbour, fresh], surface: .discover, now: now)
        XCTAssertEqual(ordered.first?.id, fresh.id)
        XCTAssertEqual(music.demoteShownAndSkipped([topicClip, neighbour, fresh], surface: .quick, now: now).map(\.id), [topicClip.id, neighbour.id, fresh.id])

        // Multi-genre extraction checks both tags and title.
        let genres = FlowMusic.extractGenres(tags: ["music", "Jazz"], title: "Ambient Acoustic Session")
        XCTAssertTrue(genres.contains("jazz"))
        XCTAssertTrue(genres.count <= 3)
    }

    func testAutoSyncSchedulingAndBackoff() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Never synced -> should sync immediately when connected and not paused/busy.
        XCTAssertTrue(SpotifyAccount.shouldAutoSync(
            connected: true, busy: false, privateMode: false, lastSync: nil, lastAttempt: nil, now: now
        ))

        // Disabled states never auto-sync.
        XCTAssertFalse(SpotifyAccount.shouldAutoSync(
            connected: false, busy: false, privateMode: false, lastSync: nil, lastAttempt: nil, now: now
        ))
        XCTAssertFalse(SpotifyAccount.shouldAutoSync(
            connected: true, busy: true, privateMode: false, lastSync: nil, lastAttempt: nil, now: now
        ))
        XCTAssertFalse(SpotifyAccount.shouldAutoSync(
            connected: true, busy: false, privateMode: true, lastSync: nil, lastAttempt: nil, now: now
        ))

        // Synced less than 24 hours ago -> wait.
        XCTAssertFalse(SpotifyAccount.shouldAutoSync(
            connected: true, busy: false, privateMode: false,
            lastSync: now.addingTimeInterval(-(SpotifyAccount.autoSyncInterval - 1)),
            lastAttempt: nil, now: now
        ))

        // Synced 24+ hours ago -> due for daily sync.
        XCTAssertTrue(SpotifyAccount.shouldAutoSync(
            connected: true, busy: false, privateMode: false,
            lastSync: now.addingTimeInterval(-SpotifyAccount.autoSyncInterval),
            lastAttempt: nil, now: now
        ))

        // Failed attempt within backoff window suppresses retries; after backoff retries.
        XCTAssertFalse(SpotifyAccount.shouldAutoSync(
            connected: true, busy: false, privateMode: false,
            lastSync: now.addingTimeInterval(-SpotifyAccount.autoSyncInterval),
            lastAttempt: now.addingTimeInterval(-(SpotifyAccount.retryBackoffInterval - 1)),
            now: now
        ))
        XCTAssertTrue(SpotifyAccount.shouldAutoSync(
            connected: true, busy: false, privateMode: false,
            lastSync: now.addingTimeInterval(-SpotifyAccount.autoSyncInterval),
            lastAttempt: now.addingTimeInterval(-SpotifyAccount.retryBackoffInterval),
            now: now
        ))
    }

    @MainActor
    func testFlowEditMusicWorksWhenFlowNeuroIsDisabled() async throws {
        let suiteName = "io.github.pdmiv.Tuba.SpotifyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "flowNeuro")

        let engine = FlowEngine(ephemeral: false, storage: defaults)
        XCTAssertFalse(engine.enabled)
        XCTAssertTrue(engine.canEditMusic)

        engine.editMusic { state in
            if state.music == nil { state.music = FlowMusic() }
            state.music?.mergeSpotifyArtists([(name: "Khruangbin", weight: 0.85, lastPlayed: Date())])
        }
        await engine.drain()

        XCTAssertEqual(engine.state.music?.seedArtistNames(), ["Khruangbin"])
        XCTAssertGreaterThan(engine.revision, 0)
    }
}
