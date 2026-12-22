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
}
