import Foundation

enum SpotifyHistoryImportError: LocalizedError {
    case tooLarge, format, empty

    var errorDescription: String? {
        switch self {
        case .tooLarge: "This file is larger than 64 MB."
        case .format: "Expected a Spotify Streaming_History_Audio JSON file."
        case .empty: "No music plays over 30 seconds were found in this file."
        }
    }
}

enum SpotifyHistoryImport {
    static let maxFileSize = 64 * 1024 * 1024

    private static func decodeMilliseconds<K: CodingKey>(
        from fields: KeyedDecodingContainer<K>?,
        forKey key: K
    ) -> Int? {
        if let intValue = try? fields?.decode(Int.self, forKey: key) {
            return intValue
        }
        if let doubleValue = try? fields?.decode(Double.self, forKey: key),
           doubleValue.isFinite, doubleValue >= 0, doubleValue < 9_000_000_000_000_000 {
            return Int(doubleValue)
        }
        return nil
    }

    private struct ExtendedEntry: Decodable {
        private enum CodingKeys: String, CodingKey {
            case ts, ms_played, master_metadata_track_name, master_metadata_album_artist_name, spotify_track_uri
        }

        let ts: String?
        let msPlayed: Int?
        let trackName: String?
        let artistName: String?
        let hasExtendedKey: Bool

        init(from decoder: Decoder) {
            // A malformed row or optional metadata field shouldn't reject the export.
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            ts = try? fields?.decode(String.self, forKey: .ts)
            msPlayed = SpotifyHistoryImport.decodeMilliseconds(from: fields, forKey: .ms_played)
            trackName = try? fields?.decode(String.self, forKey: .master_metadata_track_name)
            artistName = try? fields?.decode(String.self, forKey: .master_metadata_album_artist_name)
            hasExtendedKey = fields.map {
                $0.contains(.ts) || $0.contains(.ms_played) ||
                $0.contains(.master_metadata_track_name) ||
                $0.contains(.master_metadata_album_artist_name) ||
                $0.contains(.spotify_track_uri)
            } ?? false
        }
    }

    private struct StandardEntry: Decodable {
        private enum CodingKeys: String, CodingKey {
            case endTime, msPlayed, trackName, artistName
        }

        let endTime: String?
        let msPlayed: Int?
        let trackName: String?
        let artistName: String?
        let hasStandardKey: Bool

        init(from decoder: Decoder) {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            endTime = try? fields?.decode(String.self, forKey: .endTime)
            msPlayed = SpotifyHistoryImport.decodeMilliseconds(from: fields, forKey: .msPlayed)
            trackName = try? fields?.decode(String.self, forKey: .trackName)
            artistName = try? fields?.decode(String.self, forKey: .artistName)
            hasStandardKey = fields.map {
                $0.contains(.endTime) || $0.contains(.msPlayed) ||
                $0.contains(.trackName) || $0.contains(.artistName)
            } ?? false
        }
    }

    private static func utcFormatter(_ format: String) -> DateFormatter {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = format
        return df
    }

    static func read(_ url: URL) throws -> [SpotifyPlayEvent] {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxFileSize else { throw SpotifyHistoryImportError.tooLarge }
        return try parse(Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func parse(_ data: Data) throws -> [SpotifyPlayEvent] {
        guard data.count <= maxFileSize else { throw SpotifyHistoryImportError.tooLarge }
        let payload = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        let decoder = JSONDecoder()

        if let extended = try? decoder.decode([ExtendedEntry?].self, from: payload) {
            if extended.isEmpty { throw SpotifyHistoryImportError.empty }
            if extended.contains(where: { $0?.hasExtendedKey == true }) {
                let iso = ISO8601DateFormatter()
                let isoFrac = ISO8601DateFormatter()
                isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let spaceDate = utcFormatter("yyyy-MM-dd HH:mm:ss")
                let naiveISO = utcFormatter("yyyy-MM-dd'T'HH:mm:ss")

                let events = extended.compactMap { row -> SpotifyPlayEvent? in
                    guard let row,
                          let ms = row.msPlayed, ms >= 30_000,
                          let stamp = row.ts?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let artist = row.artistName?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let track = row.trackName?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !artist.isEmpty, !track.isEmpty,
                          let date = iso.date(from: stamp)
                            ?? isoFrac.date(from: stamp)
                            ?? spaceDate.date(from: stamp)
                            ?? naiveISO.date(from: stamp) else { return nil }
                    return SpotifyPlayEvent(artist: artist, track: track, playedAt: date, msPlayed: ms)
                }
                guard !events.isEmpty else { throw SpotifyHistoryImportError.empty }
                return events
            }
        }

        if let standard = try? decoder.decode([StandardEntry?].self, from: payload),
           standard.contains(where: { $0?.hasStandardKey == true }) {
            let minuteDate = utcFormatter("yyyy-MM-dd HH:mm")
            let secondDate = utcFormatter("yyyy-MM-dd HH:mm:ss")
            let events = standard.compactMap { row -> SpotifyPlayEvent? in
                guard let row,
                      let ms = row.msPlayed, ms >= 30_000,
                      let stamp = row.endTime?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let date = minuteDate.date(from: stamp) ?? secondDate.date(from: stamp),
                      let artist = row.artistName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let track = row.trackName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !artist.isEmpty, !track.isEmpty else { return nil }
                return SpotifyPlayEvent(artist: artist, track: track, playedAt: date, msPlayed: ms)
            }
            guard !events.isEmpty else { throw SpotifyHistoryImportError.empty }
            return events
        }

        throw SpotifyHistoryImportError.format
    }
}
