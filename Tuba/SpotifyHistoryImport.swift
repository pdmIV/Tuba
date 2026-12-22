import Foundation

enum SpotifyHistoryImportError: LocalizedError {
    case tooLarge, format, empty

    var errorDescription: String? {
        switch self {
        case .tooLarge: "This file is larger than 64 MB. Import one JSON file at a time."
        case .format: "Expected a Spotify Streaming_History_Audio JSON file."
        case .empty: "No music plays over 30 seconds were found in this file."
        }
    }
}

enum SpotifyHistoryImport {
    private struct ExtendedEntry: Decodable {
        let ts: String
        let ms_played: Int
        let master_metadata_track_name: String?
        let master_metadata_album_artist_name: String?
    }

    private struct StandardEntry: Decodable {
        let endTime: String
        let msPlayed: Int
        let trackName: String
        let artistName: String
    }

    static func parse(_ data: Data) throws -> [SpotifyPlayEvent] {
        guard data.count <= 64 * 1024 * 1024 else { throw SpotifyHistoryImportError.tooLarge }
        let decoder = JSONDecoder()
        let iso = ISO8601DateFormatter()
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let extended = try? decoder.decode([ExtendedEntry].self, from: data) {
            let events = extended.compactMap { row -> SpotifyPlayEvent? in
                guard row.ms_played >= 30_000,
                      let artist = row.master_metadata_album_artist_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let track = row.master_metadata_track_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !artist.isEmpty, !track.isEmpty,
                      let date = iso.date(from: row.ts) ?? isoFrac.date(from: row.ts) else { return nil }
                return SpotifyPlayEvent(artist: artist, track: track, playedAt: date, msPlayed: row.ms_played)
            }
            guard !events.isEmpty else { throw SpotifyHistoryImportError.empty }
            return events
        }

        if let standard = try? decoder.decode([StandardEntry].self, from: data) {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyy-MM-dd HH:mm"
            let events = standard.compactMap { row -> SpotifyPlayEvent? in
                guard row.msPlayed >= 30_000,
                      let date = df.date(from: row.endTime) else { return nil }
                let artist = row.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
                let track = row.trackName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !artist.isEmpty, !track.isEmpty else { return nil }
                return SpotifyPlayEvent(artist: artist, track: track, playedAt: date, msPlayed: row.msPlayed)
            }
            guard !events.isEmpty else { throw SpotifyHistoryImportError.empty }
            return events
        }

        throw SpotifyHistoryImportError.format
    }
}
