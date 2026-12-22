import Foundation

enum HomeMode: String, CaseIterable {
    case hybrid = "Hybrid"
    case youtube = "YouTube"
    case flow = "FlowNeuro"

    static func active(_ choice: HomeMode, feed: Feed, connected: Bool, paused: Bool) -> HomeMode? {
        feed == .home && connected && !paused ? choice : nil
    }

    var usesYouTube: Bool { self != .flow }

    // Only blend candidates that survived local filtering. Keep discovery
    // additions in contention even when they had no original YouTube rank.
    static func blend(youtube: [Clip], local: [Clip]) -> [Clip] {
        var positions = [String:Int]()
        for (index, clip) in youtube.enumerated() where positions[clip.id] == nil {
            positions[clip.id] = index
        }
        let scored = local.enumerated().map { index, clip in
            (clip: clip, score: 3 * index + 2 * (positions[clip.id] ?? index))
        }
        return scored.sorted { $0.score < $1.score }.map(\.clip)
    }
}

// A continuation belongs to the exact signed-in web profile that returned it.
// Never give it to Catalog's public browse transport.
struct InnerTubeHome {
    static func parse(_ data: Data, previous: String?) throws -> Page {
        guard data.count <= 12_000_000,
              let root = try JSONSerialization.jsonObject(with: data) as? ObjectMap,
              root["error"] == nil else { throw CatalogError.incompatible }
        let context = root["responseContext"] as? ObjectMap
        let web = context?["mainAppWebResponseContext"] as? ObjectMap
        if web?["loggedOut"] as? Bool == true { throw CatalogError.restricted }
        if previous != nil && web?["loggedOut"] as? Bool != false { throw CatalogError.restricted }
        var page = try FeedParser.parse(data)
        page.clips.removeAll { $0.short || $0.musicTrack }
        if page.token == previous || page.token?.isEmpty == true { page.token = nil }
        return page
    }

    @MainActor static func load(after token: String?, excluding known: Set<String>,
                     eligible: (Clip) -> Bool, fetch: (String?) async throws -> Page) async throws -> Page {
        var cursor = token
        var seen = known
        var tokens = Set([token].compactMap { $0 })
        for _ in 0..<3 {
            try Task.checkCancellation()
            var page = try await fetch(cursor)
            try Task.checkCancellation()
            page.clips = page.clips.filter { eligible($0) && seen.insert($0.id).inserted }
            if let next = page.token, !tokens.insert(next).inserted { page.token = nil }
            if !page.clips.isEmpty { return page }
            guard let next = page.token else { break }
            cursor = next
        }
        throw CatalogError.noResults
    }
}
