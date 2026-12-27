import Foundation

// Only search inputs belong in the task identity. Recording impressions and
// learning related artists both update Flow's revision during a successful load.
struct MusicRequest: Hashable, Sendable {
    let privateMode: Bool
    let surface: FlowMusic.Surface
    let personal: Bool
    let seed: String
    let artists: [String]
    let tracks: [FlowMusic.SeedTrack]

    init(surface: FlowMusic.Surface, personal: Bool, seed: String, model: FlowMusic, privateMode: Bool = false) {
        self.privateMode = privateMode
        let personal = personal && !privateMode
        self.surface = surface
        self.personal = personal
        let names = personal ? model.seedArtistNames(limit: 24) : []
        artists = names
        self.seed = surface == .radio && names.prefix(8).contains(seed) ? seed : ""
        tracks = personal ? model.seedTrackQueries(limit: 24) : []
    }

    var hasSeeds: Bool { !artists.isEmpty || !tracks.isEmpty }

    struct Source: Sendable {
        let feed: Feed
        var artist: String?

        func accepts(_ clip: Clip) -> Bool {
            guard !clip.short, clip.live != true, clip.musicTrack || clip.flowMusic else { return false }
            return artist.map { clip.matchesMusicArtist($0) } ?? true
        }
    }

    private func radioArtists(rotation: Int) -> [String] {
        if !seed.isEmpty { return [seed] }
        let names = artists.isEmpty ? tracks.map(\.artist) : artists
        return (0..<min(3, names.count)).map { names[(rotation * 3 + $0) % names.count] }
    }

    // Give each chosen artist one slot before filling gaps with additional songs.
    // A selected artist chip constrains every seed, including fallback uploads.
    func radioSeeds(model: FlowMusic, matches: [Clip], rotation: Int, now: Date = Date(),
                    allowed: (Clip) -> Bool = { _ in true }) -> [Clip] {
        guard surface == .radio, personal, hasSeeds else { return [] }
        let names = radioArtists(rotation: rotation)
        var scores: [(clip: Clip, score: Double)] = model.tracks.values.map { ($0, model.activation($0.id, now)) }
        scores.sort { a, b in
            if a.score == b.score { return a.clip.id < b.clip.id }
            return a.score > b.score
        }
        let local = scores.map(\.clip)
        let candidates = (local + matches).filter { clip in
            Clip.valid(clip.id) && !clip.short && clip.live != true && (clip.musicTrack || clip.flowMusic)
                && !model.blocked.contains(clip.artistKey) && allowed(clip)
                && (model.dislikes[clip.artistKey].map { now.timeIntervalSince($0) >= 1_209_600 } ?? true)
        }
        let preferred = Set(model.history.keys).union(model.tracks.keys)
        let knownArtists = Set(artists.map {
            $0.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                .lowercased()
                .replacingOccurrences(of: "&", with: " and ")
                .unicodeScalars
                .filter { CharacterSet.alphanumerics.contains($0) }
                .map(String.init)
                .joined()
        })
        // One score per matching candidate, even if it matches multiple artists.
        var groups = Array(repeating: [(clip:Clip, score:Int)](), count:names.count)
        for clip in candidates {
            let matched = names.indices.filter { clip.matchesMusicArtist(names[$0]) }
            guard !matched.isEmpty else { continue }
            let score = clip.musicQualityScore(preferred:preferred,knownArtists:knownArtists)
            for index in matched { groups[index].append((clip,score)) }
        }
        let pools = groups.map { group in
            // Swift's stable sort preserves candidate order for ties.
            let songs = group.sorted { $0.score > $1.score }.map(\.clip)
            let start = rotation % max(1, songs.count)
            return Array(songs.dropFirst(start) + songs.prefix(start))
        }
        var picks = [Clip]()
        var ids = Set<String>(), songs = Set<String>()
        while picks.count < 3 {
            let before = picks.count
            for pool in pools {
                if let pick = pool.first(where: { !ids.contains($0.id) && !songs.contains($0.songFingerprint) }) {
                    picks.append(pick)
                    ids.insert(pick.id)
                    songs.insert(pick.songFingerprint)
                    if picks.count == 3 { break }
                }
            }
            if picks.count == before { break }
        }
        return picks
    }

    func sources(model: FlowMusic, rotation: Int, depth: Int = 0, now: Date = Date()) -> [Source] {
        guard hasSeeds else {
            guard depth == 0 else { return [] }
            let query = switch surface {
            case .quick: "popular official music videos"
            case .radio: "top songs official audio"
            case .discover: "new independent music releases official audio"
            }
            return [Source(feed: .search(query))]
        }

        let offset = rotation + depth
        func rotate<T>(_ items: [T], by start: Int, count: Int) -> [T] {
            (0..<min(count, items.count)).map { items[(start + $0) % items.count] }
        }
        var results = [Source]()
        func search(_ artist: String, title: String = "") {
            let text = title.isEmpty ? artist : "\(artist) \(title)"
            let feed = Feed.search(String(text.prefix(75)) + " official audio")
            if !results.contains(where: { $0.feed == feed }) {
                results.append(Source(feed: feed, artist: artist))
            }
        }
        let names = artists.isEmpty ? tracks.map(\.artist) : artists
        switch surface {
        case .quick:
            for track in rotate(tracks, by: offset * 2, count: 2) {
                search(track.artist, title: track.title)
            }
            for name in rotate(names, by: offset, count: 3 - results.count) { search(name) }
        case .radio:
            let anchors = radioArtists(rotation: offset)
            for name in anchors {
                let songs = tracks.filter { $0.artist.caseInsensitiveCompare(name) == .orderedSame }
                let pick = rotate(songs, by: offset, count: 1).first
                search(name, title: pick?.title ?? "")
                if results.count == 3 { break }
            }
            if results.count < 3, let name = anchors.first {
                search(name)
                if results.count < 3,
                   let neighbor = rotate(model.relatedArtists(for: name), by: offset, count: 1).first {
                    search(neighbor)
                }
            }
        case .discover:
            if depth == 0, let genre = model.taste(now: now).topGenres[FlowProfile.slot(now)].first {
                results.append(Source(feed: .search("new " + String(genre.prefix(70)) + " official music")))
            }
            for name in rotate(names, by: offset * 2 + 1, count: 3 - results.count) {
                let neighbors = model.relatedArtists(for: name, limit: 4)
                search(rotate(neighbors, by: offset, count: 1).first ?? name)
            }
        }
        return results
    }
}

// All data for one mix is evicted together. Only activation changes recency,
// so SwiftUI body reads never mutate the cache.
struct MusicRequestCache<Value> {
    private var order: [MusicRequest] = []
    private var entries: [MusicRequest:Value] = [:]
    private let capacity: Int

    init(capacity:Int = 6) { self.capacity = max(1,capacity) }

    mutating func activate(_ key:MusicRequest, initial:@autoclosure () -> Value) {
        if order.last?.privateMode != key.privateMode {
            entries.removeAll()
            order.removeAll()
        }
        order.removeAll { $0 == key }
        order.append(key)
        if order.count > capacity { entries.removeValue(forKey:order.removeFirst()) }
        if entries[key] == nil { entries[key] = initial() }
    }

    subscript(_ key:MusicRequest) -> Value? {
        get { entries[key] }
        set {
            guard entries[key] != nil else { return }
            entries[key] = newValue
        }
    }
}
