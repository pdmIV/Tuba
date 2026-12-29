import Foundation

enum HomeConnectionError: LocalizedError {
    case wrongAccount, signIn
    var errorDescription: String? {
        switch self {
        case .wrongAccount: "Switch to the channel connected to Tuba, then open YouTube Home."
        case .signIn: "YouTube hasn’t confirmed sign-in yet. If you already approved the prompt, use Google’s “Try another way” or reload verification and try again."
        }
    }
}

enum HomeLogin {
    static func isBlank(_ url: URL?) -> Bool {
        url == nil || url?.absoluteString.lowercased() == "about:blank"
    }

    static func allows(_ url: URL?, interactive: Bool) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        switch host {
        case "www.youtube.com", "m.youtube.com", "youtube.com": return true
        case "accounts.google.com", "accounts.youtube.com", "myaccount.google.com",
             "consent.youtube.com", "consent.google.com", "gds.google.com": return interactive
        case "www.google.com": return interactive && url.path.hasPrefix("/accounts/")
        default: return false
        }
    }

    // Cancelling and reloading YouTube GET navigations programmatically keeps
    // iOS from handing them off to the installed YouTube app as Universal Links.
    static func shouldReloadInWebView(from current: URL?, to target: URL?, method: String?,
                                      linkActivated: Bool, newWindow: Bool) -> Bool {
        guard allows(target, interactive: false),
              (method ?? "GET").uppercased() == "GET" else { return false }
        return linkActivated || newWindow || !allows(current, interactive: false)
    }

    // Google approval and the YouTube session can become available at
    // different times. Retry only pending sign-in, never an account mismatch.
    @MainActor static func verify(delay: Duration = .seconds(2),
                                  read: () async throws -> Data) async throws {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let data = try await read()
                try Task.checkCancellation()
                let page = try InnerTubeHome.parse(data, previous: nil)
                guard !page.clips.isEmpty else { throw CatalogError.noResults }
                return
            } catch HomeConnectionError.signIn where attempt < 2 {
                try await Task.sleep(for: delay)
            }
        }
    }
}

enum HomeMode: String, CaseIterable {
    case hybrid = "Hybrid"
    case youtube = "YouTube"
    case flow = "FlowNeuro"

    static func active(_ choice: HomeMode, feed: Feed, connected: Bool, paused: Bool,
                       personalized: Bool = true) -> HomeMode? {
        guard connected, personalized, !paused else { return nil }
        if feed == .shorts && choice == .youtube { return .youtube }
        return feed == .home ? choice : nil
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
    enum Surface: Hashable, Sendable {
        case home, shorts, shortShelves
    }

    static func errorCode(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let home = error as? HomeConnectionError {
            return home == .wrongAccount ? "wrong-account" : "signed-out"
        }
        if let catalog = error as? CatalogError {
            switch catalog {
            case .noResults: return "empty"
            case .restricted: return "restricted"
            case .incompatible: return "bad-resp"
            }
        }
        if let url = error as? URLError {
            return url.code == .timedOut ? "timeout" : "net-\(url.code.rawValue)"
        }
        return "web-err"
    }

    static func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let home = error as? HomeConnectionError {
            return home == .signIn
        }
        if let catalog = error as? CatalogError {
            return catalog != .noResults
        }
        return true
    }

    static func parse(_ data: Data, previous: String?, surface: Surface = .home) throws -> Page {
        guard data.count <= 12_000_000,
              let root = try JSONSerialization.jsonObject(with: data) as? ObjectMap,
              root["error"] == nil else { throw CatalogError.incompatible }
        let context = root["responseContext"] as? ObjectMap
        let web = context?["mainAppWebResponseContext"] as? ObjectMap
        if web?["loggedOut"] as? Bool == true { throw CatalogError.restricted }
        var page = try FeedParser.parse(root: root,home:surface == .home)
        switch surface {
        case .home: page.clips.removeAll { $0.short || $0.musicTrack }
        case .shorts, .shortShelves:
            // Keep music Shorts and older picks in YouTube's original order.
            page.clips.removeAll { !$0.short || $0.live == true }
        }
        if page.token == previous || page.token?.isEmpty == true { page.token = nil }
        // Protobuf responses may omit loggedOut when false. Reject missing loggedOut
        // on continuations only when the payload lacks authenticated feed content.
        if previous != nil && web?["loggedOut"] as? Bool != false {
            guard context != nil, !page.clips.isEmpty || page.token != nil else {
                throw CatalogError.restricted
            }
        }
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

struct YouTubeWatchReport: Equatable, Sendable {
    enum State: String, Sendable {
        case playing, paused, ended
    }

    let videoID: String
    let cpn: String
    let startTime: Double
    let endTime: Double
    let currentTime: Double
    let duration: Double
    let state: State
    let isFinal: Bool
}

struct YouTubeWatchReporter: Sendable {
    static let initialFlushSeconds = 5.0
    static let periodicFlushSeconds = 30.0
    static let minimumSegmentSeconds = 1.0

    private(set) var videoID: String?
    private(set) var cpn = ""
    private(set) var segmentStart: Double?
    private(set) var lastReportedEnd: Double?
    private(set) var sentAny = false
    private(set) var sentEnded = false

    private static let cpnAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    static func makeCPN() -> String {
        String((0..<16).map { _ in cpnAlphabet.randomElement()! })
    }

    mutating func begin(videoID: String, at seconds: Double, cpn: String = makeCPN()) {
        self.videoID = videoID
        self.cpn = cpn
        segmentStart = seconds.isFinite ? max(0, seconds) : 0
        lastReportedEnd = nil
        sentAny = false
        sentEnded = false
    }

    mutating func reset() {
        videoID = nil
        cpn = ""
        segmentStart = nil
        lastReportedEnd = nil
        sentAny = false
        sentEnded = false
    }

    mutating func anchor(at seconds: Double) {
        guard videoID != nil, seconds.isFinite else { return }
        segmentStart = max(0, seconds)
        sentEnded = false
    }

    mutating func sample(currentTime: Double, duration: Double) -> YouTubeWatchReport? {
        guard let videoID, duration.isFinite, duration > 0, currentTime.isFinite else { return nil }
        let clamped = min(duration, max(0, currentTime))
        guard let start = segmentStart else {
            segmentStart = clamped
            return nil
        }
        let delta = clamped - start
        let threshold = sentAny ? Self.periodicFlushSeconds : Self.initialFlushSeconds
        guard delta >= threshold else { return nil }
        segmentStart = clamped
        lastReportedEnd = clamped
        sentAny = true
        return YouTubeWatchReport(
            videoID: videoID,
            cpn: cpn,
            startTime: start,
            endTime: clamped,
            currentTime: clamped,
            duration: duration,
            state: .playing,
            isFinal: false
        )
    }

    mutating func flush(
        currentTime: Double,
        duration: Double,
        state: YouTubeWatchReport.State
    ) -> YouTubeWatchReport? {
        guard let videoID, duration.isFinite, duration > 0, currentTime.isFinite else { return nil }
        let clamped = min(duration, max(0, currentTime))
        let isEnded = state == .ended || clamped / duration >= 0.98
        if isEnded && sentEnded { return nil }
        let start = min(clamped, segmentStart ?? clamped)
        let delta = clamped - start
        guard isEnded || delta >= Self.minimumSegmentSeconds else { return nil }
        let reportedEnd = isEnded ? duration : clamped
        let reportedState: YouTubeWatchReport.State = isEnded ? .ended : state
        segmentStart = reportedEnd
        lastReportedEnd = reportedEnd
        sentAny = true
        if isEnded { sentEnded = true }
        return YouTubeWatchReport(
            videoID: videoID,
            cpn: cpn,
            startTime: start,
            endTime: reportedEnd,
            currentTime: reportedEnd,
            duration: duration,
            state: reportedState,
            isFinal: true
        )
    }
}

struct RemoteWatchEntry: Sendable, Equatable {
    let clip: Clip
    let percentWatched: Double?
    var estimatedDurationSeconds: Double?

    var resumeSeconds: Double? {
        guard clip.live != true,
              let percentWatched, percentWatched.isFinite,
              percentWatched > 0, percentWatched < 0.98,
              let duration = estimatedDurationSeconds, duration.isFinite, duration > 0 else { return nil }
        return duration * percentWatched
    }
}

enum YouTubeWatchHistory {
    static func parseDurationSeconds(_ length: String) -> Double? {
        let parts = length.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":").compactMap { Double($0) }
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    static func parse(_ data: Data) throws -> [RemoteWatchEntry] {
        guard data.count <= 12_000_000,
              let root = try JSONSerialization.jsonObject(with: data) as? ObjectMap,
              root["error"] == nil else { throw CatalogError.incompatible }
        let context = root["responseContext"] as? ObjectMap
        let web = context?["mainAppWebResponseContext"] as? ObjectMap
        if web?["loggedOut"] as? Bool == true { throw CatalogError.restricted }

        let page = try FeedParser.parse(data)
        let percents = resumePercents(in: root)
        var seen = Set<String>()
        var entries: [RemoteWatchEntry] = []
        for clip in page.clips where Clip.valid(clip.id) && seen.insert(clip.id).inserted {
            let pct = percents[clip.id]
            entries.append(RemoteWatchEntry(
                clip: clip,
                percentWatched: pct,
                estimatedDurationSeconds: parseDurationSeconds(clip.length)
            ))
        }
        return entries
    }

    private static func resumePercents(in root: Any) -> [String: Double] {
        let types: Set<String> = [
            "videoRenderer", "compactVideoRenderer", "gridVideoRenderer",
            "videoWithContextRenderer", "reelItemRenderer", "shortsLockupViewModel",
            "lockupViewModel", "playlistVideoRenderer", "videoViewModel"
        ]
        var result: [String: Double] = [:]
        var stack: [Any] = [root]
        while let current = stack.popLast() {
            if let array = current as? [Any] {
                for child in array.reversed() where child is ObjectMap || child is [Any] {
                    stack.append(child)
                }
                continue
            }
            guard let map = current as? ObjectMap else { continue }
            var matchedRenderer = false
            for (key, value) in map where types.contains(key) {
                guard let row = value as? ObjectMap else { continue }
                matchedRenderer = true
                let id = (row["videoId"] ?? row["contentId"] ?? FeedParser.first("videoId", in: row)) as? String ?? ""
                guard Clip.valid(id), result[id] == nil else { continue }
                if let raw = extractPercent(in: row) {
                    result[id] = min(1, max(0, raw / 100.0))
                }
            }
            if matchedRenderer { continue }
            for key in map.keys.sorted().reversed() where !["trackingParams", "header", "topbar", "sidebar"].contains(key) {
                if let value = map[key], value is ObjectMap || value is [Any] {
                    stack.append(value)
                }
            }
        }
        return result
    }

    private static func numericPercent(_ value: Any?) -> Double? {
        if let n = value as? Double, n.isFinite { return n }
        if let n = value as? Int { return Double(n) }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
            return d
        }
        return nil
    }

    private static func extractPercent(in row: ObjectMap) -> Double? {
        if let legacy = FeedParser.first("thumbnailOverlayResumePlaybackRenderer", in: row) as? ObjectMap,
           let value = numericPercent(legacy["percentDurationWatched"]) {
            return value
        }
        if let bar = FeedParser.first("thumbnailOverlayProgressBarViewModel", in: row) as? ObjectMap,
           let value = numericPercent(bar["startPercent"]) {
            return value
        }
        return nil
    }
}
