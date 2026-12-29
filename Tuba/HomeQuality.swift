import Foundation
import Observation

enum HomeVelocity {
    static func parsedViews(_ clip: Clip) -> Double? {
        if let views = clip.views, views >= 0 { return Double(views) }
        let parts = clip.detail.components(separatedBy: " · ")
        for part in parts {
            let lower = part.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard lower.contains("view") else { continue }
            let token = lower.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            let cleaned = token.replacingOccurrences(of: ",", with: "")
            guard !cleaned.isEmpty else { continue }
            if let suffix = cleaned.last, let scale = ["k": 1_000.0, "m": 1_000_000.0, "b": 1_000_000_000.0][String(suffix)],
               let number = Double(cleaned.dropLast()), number >= 0, number < 1_000_000_000 {
                return number * scale
            }
            if let number = Double(cleaned), number >= 0 { return number }
        }
        return nil
    }

    static func ageHours(_ clip: Clip, now: Date) -> Double? {
        if let published = clip.published {
            return max(1.0, now.timeIntervalSince(published) / 3600.0)
        }
        let seconds = Following.age(clip.detail)
        guard seconds < Int.max else { return nil }
        return max(1.0, Double(seconds) / 3600.0)
    }

    static func velocity(_ clip: Clip, now: Date) -> Double? {
        guard let views = parsedViews(clip), let hours = ageHours(clip, now: now) else { return nil }
        return views / hours
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2.0 : sorted[mid]
    }

    static func channelMedians(_ clips: [Clip], now: Date) -> [String:Double] {
        var groups = [String:[Double]]()
        for clip in clips where !clip.channelID.isEmpty {
            if let v = velocity(clip, now: now) { groups[clip.channelID, default: []].append(v) }
        }
        var result = [String:Double]()
        for (channel, values) in groups where values.count >= 2 {
            result[channel] = median(values)
        }
        return result
    }

    // Combines absolute batch-relative view velocity with channel-relative breakout
    // detection so sleeper hits from smaller creators get surfaced too.
    static func boost(_ clip: Clip, channelMedians: [String:Double], batchMedian: Double, now: Date) -> Double {
        guard let v = velocity(clip, now: now), v > 0 else { return 0 }
        var score = 0.0
        if batchMedian > 0 {
            let ratio = log10(max(0.01, v / batchMedian))
            score += max(-0.08, min(0.14, ratio * 0.08))
        }
        if let channelMedian = channelMedians[clip.channelID], channelMedian > 0 {
            let ratio = log10(max(0.01, v / channelMedian))
            score += max(-0.04, min(0.10, ratio * 0.09))
        }
        return score
    }
}

struct HomeConsensusHit: Sendable {
    let seedCount: Int
    let bestRank: Int
    let totalCount: Int

    var boost: Double {
        let rankScore = totalCount > 0 ? max(0, 1.0 - Double(bestRank) / Double(max(1, totalCount))) : 0
        let multiSeed = seedCount >= 3 ? 0.22 : seedCount == 2 ? 0.14 : 0.04
        return min(0.28, multiSeed + rankScore * 0.06)
    }
}

enum HomeGraph {
    // Picks up to `limit` diverse, high-intent regular-video seeds (Watch Later,
    // liked, and recent history), never repeating the same channel or pulling music/shorts.
    static func selectSeeds(
        saved: [Clip],
        liked: [Clip],
        history: [Clip],
        disliked: Set<String>,
        hidden: Set<String>,
        limit: Int = 4
    ) -> [Clip] {
        var result = [Clip]()
        var seenIDs = Set<String>()
        var seenChannels = Set<String>()
        let ordered = saved + liked + history
        for clip in ordered {
            guard Clip.valid(clip.id), !clip.short, clip.live != true, !clip.musicTrack,
                  !disliked.contains(clip.id), !hidden.contains(clip.id),
                  seenIDs.insert(clip.id).inserted else { continue }
            if !clip.channelID.isEmpty, !seenChannels.insert(clip.channelID).inserted { continue }
            result.append(clip)
            if result.count >= limit { break }
        }
        return result
    }

    static func consensus(batches: [[Clip]]) -> (clips: [Clip], hits: [String:HomeConsensusHit]) {
        var byID = [String:Clip]()
        var counts = [String:Int]()
        var bestRanks = [String:Int]()
        var totals = [String:Int]()
        var order = [String]()

        for batch in batches {
            var seenInSeed = Set<String>()
            let total = batch.count
            for (rank, clip) in batch.enumerated() where Clip.valid(clip.id) && !clip.short && clip.live != true {
                guard seenInSeed.insert(clip.id).inserted else { continue }
                if byID[clip.id] == nil {
                    byID[clip.id] = clip
                    order.append(clip.id)
                }
                counts[clip.id, default: 0] += 1
                bestRanks[clip.id] = min(bestRanks[clip.id] ?? Int.max, rank)
                totals[clip.id] = max(totals[clip.id] ?? 0, total)
            }
        }

        var hits = [String:HomeConsensusHit]()
        for id in order {
            hits[id] = HomeConsensusHit(
                seedCount: counts[id] ?? 1,
                bestRank: bestRanks[id] ?? 0,
                totalCount: totals[id] ?? 1
            )
        }
        let sorted = order.sorted { a, b in
            let ha = hits[a]?.boost ?? 0, hb = hits[b]?.boost ?? 0
            return ha == hb ? a < b : ha > hb
        }.compactMap { byID[$0] }
        return (sorted, hits)
    }

    static func fetchRelated(
        seeds: [Clip],
        fetch: @escaping @Sendable (String) async -> [Clip]
    ) async -> (clips: [Clip], hits: [String:HomeConsensusHit]) {
        guard !seeds.isEmpty else { return ([], [:]) }
        let batches = await withTaskGroup(of: [Clip].self) { group in
            for seed in seeds {
                group.addTask { await fetch(seed.id) }
            }
            var all = [[Clip]]()
            for await batch in group where !batch.isEmpty { all.append(batch) }
            return all
        }
        return consensus(batches: batches)
    }
}

struct HomeQualityState: Codable, Sendable {
    struct LaneStats: Codable, Sendable {
        var wins: Double = 0
        var attempts: Double = 0
    }
    struct ChannelStats: Codable, Sendable {
        var impressions: Int = 0
        var clicks: Int = 0
        var completions: Int = 0
        var skips: Int = 0
    }
    struct MoodEntry: Codable, Sendable {
        var terms: [String]
        var date: Date
    }

    var lanes: [String:LaneStats] = [:]
    var channels: [String:ChannelStats] = [:]
    var mood: [MoodEntry] = []

    static let moodWindow: TimeInterval = 90 * 60

    mutating func recordImpression(channelID: String, lane: FlowLane?) {
        if !channelID.isEmpty {
            var stats = channels[channelID, default: ChannelStats()]
            stats.impressions = min(100_000, stats.impressions + 1)
            channels[channelID] = stats
        }
        if let lane {
            var l = lanes[lane.rawValue, default: LaneStats()]
            l.attempts += 0.25
            lanes[lane.rawValue] = l
        }
        trim()
    }

    mutating func recordOutcome(clip: Clip, lane: FlowLane?, positive: Bool, skipped: Bool, tags: [String], now: Date, corpus:FlowCorpus? = nil) {
        if !clip.channelID.isEmpty {
            var stats = channels[clip.channelID, default: ChannelStats()]
            stats.clicks = min(100_000, stats.clicks + 1)
            if positive { stats.completions = min(100_000, stats.completions + 1) }
            if skipped { stats.skips = min(100_000, stats.skips + 1) }
            channels[clip.channelID] = stats
        }
        if let lane {
            var l = lanes[lane.rawValue, default: LaneStats()]
            l.attempts += 1.0
            if positive { l.wins += 1.0 }
            lanes[lane.rawValue] = l
        }
        if positive && !clip.short && clip.live != true && !clip.musicTrack {
            let terms = Self.extractTerms(title: clip.title, tags: tags,corpus:corpus)
            if !terms.isEmpty {
                mood = Array((mood.filter { now.timeIntervalSince($0.date) <= Self.moodWindow } + [MoodEntry(terms: terms, date: now)]).suffix(3))
            }
        }
        trim()
    }

    // UCB-style bounded adjustment for each lane based on actual watch/like satisfaction.
    func laneBoost(_ lane: FlowLane?) -> Double {
        guard let lane, let stats = lanes[lane.rawValue], stats.attempts >= 2 else { return 0 }
        let total = lanes.values.reduce(0.0) { $0 + $1.attempts }
        let mean = (stats.wins + 1.0) / (stats.attempts + 2.0)
        let explore = 0.08 * sqrt(log(max(2.0, total + 1.0)) / (stats.attempts + 1.0))
        return max(-0.08, min(0.14, (mean - 0.5) * 0.18 + explore))
    }

    // Balances proxy CTR (ignoring a channel repeatedly) and regret (clicking then leaving early).
    func channelBoost(_ channelID: String) -> Double {
        guard !channelID.isEmpty, let stats = channels[channelID] else { return 0 }
        var score = 0.0
        if stats.clicks >= 2 {
            let satisfaction = Double(stats.completions) / Double(stats.clicks)
            let regret = Double(stats.skips) / Double(stats.clicks)
            score += (satisfaction - 0.5) * 0.12 - regret * 0.14
        }
        if stats.impressions >= 8 {
            let ctr = Double(stats.clicks) / Double(stats.impressions)
            if ctr < 0.05 { score -= 0.06 }
        }
        return max(-0.18, min(0.12, score))
    }

    // Short-lived boost aligned to the last 2–3 non-skipped videos watched within 90 minutes.
    func moodBoost(_ clip: Clip, now: Date,corpus:FlowCorpus? = nil) -> Double {
        let active = mood.filter { now.timeIntervalSince($0.date) <= Self.moodWindow && now >= $0.date }
        guard !active.isEmpty else { return 0 }
        let clipTerms = Set(Self.extractTerms(title: clip.title, tags: [],corpus:corpus))
        guard !clipTerms.isEmpty else { return 0 }
        var weights = [String:Double]()
        for (index, entry) in active.enumerated() {
            let age = now.timeIntervalSince(entry.date) / Self.moodWindow
            let recency = max(0.25, 1.0 - age) * (index == active.count - 1 ? 1.0 : 0.75)
            for term in entry.terms { weights[term, default: 0] = max(weights[term] ?? 0, recency) }
        }
        let overlap = clipTerms.reduce(0.0) { $0 + (weights[$1] ?? 0) }
        guard overlap > 0 else { return 0 }
        return min(0.20, overlap * 0.07)
    }

    static func extractTerms(title: String, tags: [String],corpus:FlowCorpus? = nil) -> [String] {
        var terms = [String]()
        var seen = Set<String>()
        for word in FlowText.table.words(title,corpus:corpus) where word.count >= 3 {
            if seen.insert(word).inserted { terms.append(word) }
        }
        for tag in tags.prefix(10) {
            for word in FlowText.table.words(tag,corpus:corpus) where word.count >= 3 {
                if seen.insert(word).inserted { terms.append(word) }
            }
        }
        return Array(terms.prefix(20))
    }

    private mutating func trim() {
        if channels.count > 400 {
            let keep = Set(channels.sorted { ($0.value.clicks * 3 + $0.value.impressions) > ($1.value.clicks * 3 + $1.value.impressions) }.prefix(300).map(\.key))
            channels = channels.filter { keep.contains($0.key) }
        }
        if lanes.count > 20 {
            lanes = Dictionary(uniqueKeysWithValues: lanes.sorted { $0.value.attempts > $1.value.attempts }.prefix(16).map { ($0.key, $0.value) })
        }
    }
}

@MainActor @Observable
final class HomeQuality {
    private static let storageKey = "homeQualitySignals"
    private let defaults: UserDefaults?
    private(set) var state = HomeQualityState()
    @ObservationIgnored private var pendingSave: Task<Void,Never>?
    @ObservationIgnored var onImpression: (() -> Void)?
    @ObservationIgnored var onChange: (() -> Void)?

    init(ephemeral: Bool = false, storage: UserDefaults = .standard) {
        defaults = ephemeral ? nil : storage
        if let data = defaults?.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(HomeQualityState.self, from: data) {
            state = decoded
        }
    }

    func recordImpression(_ clip: Clip, lane: FlowLane?) {
        state.recordImpression(channelID: clip.channelID, lane: lane)
        save()
        onImpression?()
    }

    func recordOutcome(clip: Clip, lane: FlowLane?, positive: Bool, skipped: Bool, tags: [String] = [], now: Date = Date(), corpus:FlowCorpus? = nil) {
        guard !clip.short, clip.live != true, !clip.musicTrack else { return }
        var next = state
        next.recordOutcome(clip: clip, lane: lane, positive: positive, skipped: skipped, tags: tags, now: now,corpus:corpus)
        state = next
        save()
        onChange?()
    }

    func replaceState(_ next: HomeQualityState) {
        state = next
        save()
    }

    func reset() {
        pendingSave?.cancel()
        pendingSave = nil
        state = HomeQualityState()
        defaults?.removeObject(forKey: Self.storageKey)
        onChange?()
    }

    @ObservationIgnored private var revision = 0

    // Batch from the first mutation so continuous scrolling cannot starve writes.
    private func save() {
        revision &+= 1
        guard defaults != nil, pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self else { return }
            let version = self.revision
            let snapshot = self.state
            let data = await Task.detached(priority: .utility) {
                try? JSONEncoder().encode(snapshot)
            }.value
            guard !Task.isCancelled else { return }
            self.pendingSave = nil
            if let data { self.defaults?.set(data, forKey: Self.storageKey) }
            if self.revision != version { self.save() }
        }
    }

    func flush() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        guard let defaults, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    // Gentle additive re-ranking on top of FlowNeuro's order, preserving top pins
    // and never dropping items.
    static func enhance(
        _ clips: [Clip],
        state: HomeQualityState,
        consensus: [String:HomeConsensusHit],
        origins: [String:FlowLane],
        now: Date = Date(),
        preserveTop: Int = 2, corpus:FlowCorpus? = nil
    ) -> [Clip] {
        guard clips.count > preserveTop + 1 else { return clips }
        let pinned = Array(clips.prefix(preserveTop))
        let rest = Array(clips.dropFirst(preserveTop))
        let channelMedians = HomeVelocity.channelMedians(rest, now: now)
        let batchMedian = HomeVelocity.median(rest.compactMap { HomeVelocity.velocity($0, now: now) })
        let n = max(20.0, Double(rest.count))
        let scored = rest.enumerated().map { index, clip -> (Clip, Double, Int) in
            let base = 1.0 - Double(index) / n
            let vBoost = HomeVelocity.boost(clip, channelMedians: channelMedians, batchMedian: batchMedian, now: now)
            let gBoost = consensus[clip.id]?.boost ?? 0
            let lBoost = state.laneBoost(origins[clip.id])
            let cBoost = state.channelBoost(clip.channelID)
            let mBoost = state.moodBoost(clip, now: now,corpus:corpus)
            return (clip, base + vBoost + gBoost + lBoost + cBoost + mBoost, index)
        }
        return pinned + scored.sorted { ($0.1, -$0.2) > ($1.1, -$1.2) }.map(\.0)
    }
}
