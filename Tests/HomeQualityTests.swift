import XCTest
@testable import Tuba

final class HomeQualityTests: XCTestCase {
    @MainActor func testBatchedImpressionsFlushAndReset() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { defaults.removePersistentDomain(forName:name) }
        let quality = HomeQuality(storage:defaults)
        let clip = Clip(id:"sample",title:"Title",channelID:"creator")
        for _ in 0..<20 { quality.recordImpression(clip,lane:nil) }
        XCTAssertNil(defaults.data(forKey:"homeQualitySignals"))
        quality.flush()
        XCTAssertEqual(HomeQuality(storage:defaults).state.channels["creator"]?.impressions,20)
        quality.recordImpression(clip,lane:nil)
        quality.reset()
        try await Task.sleep(for:.milliseconds(600))
        XCTAssertNil(defaults.data(forKey:"homeQualitySignals"))
    }

    func testVelocityAndChannelBreakout() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let viral = Clip(id: "viral000001", title: "Viral", channel: "Small", channelID: "UC_s", detail: "120K views · 2 hours ago")
        let old = Clip(id: "old00000002", title: "Old", channel: "Small", channelID: "UC_s", detail: "120K views · 4 years ago")
        let avg = Clip(id: "avg00000003", title: "Avg", channel: "Small", channelID: "UC_s", detail: "2K views · 1 day ago")

        XCTAssertEqual(HomeVelocity.parsedViews(viral) ?? 0, 120_000, accuracy: 1)
        let medians = HomeVelocity.channelMedians([viral, old, avg], now: now)
        let batchMedian = HomeVelocity.median([viral, old, avg].compactMap { HomeVelocity.velocity($0, now: now) })
        let viralBoost = HomeVelocity.boost(viral, channelMedians: medians, batchMedian: batchMedian, now: now)
        let oldBoost = HomeVelocity.boost(old, channelMedians: medians, batchMedian: batchMedian, now: now)
        XCTAssertGreaterThan(viralBoost, oldBoost)
    }

    func testGraphSeedDiversityAndConsensus() {
        let saved1 = Clip(id: "saved000001", title: "Doc 1", channel: "Ch1", channelID: "UC_1")
        let saved2 = Clip(id: "saved000002", title: "Doc 2", channel: "Ch1", channelID: "UC_1")
        let music = Clip(id: "music000001", title: "Song", channel: "Artist - Topic", channelID: "UC_m", category: "Music")
        let liked = Clip(id: "liked000001", title: "Liked", channel: "Ch2", channelID: "UC_2")
        let hist = Clip(id: "hist0000001", title: "Hist", channel: "Ch3", channelID: "UC_3")

        let seeds = HomeGraph.selectSeeds(saved: [saved1, saved2, music], liked: [liked], history: [hist], disliked: [], hidden: [], limit: 4)
        XCTAssertEqual(seeds.map(\.id), ["saved000001", "liked000001", "hist0000001"])

        let a = Clip(id: "cand0000001", title: "Shared", channel: "X", channelID: "UC_x")
        let b = Clip(id: "cand0000002", title: "Single", channel: "Y", channelID: "UC_y")
        let result = HomeGraph.consensus(batches: [[b, a], [a]])
        XCTAssertEqual(result.clips.first?.id, a.id)
        XCTAssertEqual(result.hits[a.id]?.seedCount, 2)
        XCTAssertGreaterThan(result.hits[a.id]?.boost ?? 0, result.hits[b.id]?.boost ?? 0)
    }

    @MainActor func testBanditRegretAndSessionMood() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = HomeQualityState()
        let wood1 = Clip(id: "wood0000001", title: "Building a Japanese woodworking table", channel: "Good", channelID: "UC_good")
        let bait = Clip(id: "bait0000001", title: "You won't believe this trick", channel: "Bait", channelID: "UC_bait")

        for _ in 0..<4 {
            state.recordOutcome(clip: wood1, lane: .related, positive: true, skipped: false, tags: ["woodworking"], now: now)
            state.recordOutcome(clip: bait, lane: .discovery, positive: false, skipped: true, tags: [], now: now)
        }
        XCTAssertGreaterThan(state.laneBoost(.related), state.laneBoost(.discovery))
        XCTAssertGreaterThan(state.channelBoost("UC_good"), state.channelBoost("UC_bait"))

        let wood2 = Clip(id: "wood0000002", title: "Woodworking chisel sharpening guide", channel: "New", channelID: "UC_new")
        let cooking = Clip(id: "cook0000001", title: "Baking sourdough bread", channel: "Chef", channelID: "UC_chef")
        XCTAssertGreaterThan(state.moodBoost(wood2, now: now.addingTimeInterval(600)), state.moodBoost(cooking, now: now.addingTimeInterval(600)))
        // Expires cleanly after the 90-minute window.
        XCTAssertEqual(state.moodBoost(wood2, now: now.addingTimeInterval(6000)), 0)

        let pinned = Clip(id: "pin00000001", title: "Pinned", channel: "P", channelID: "UC_p")
        let ordered = HomeQuality.enhance([pinned, bait, wood2], state: state, consensus: [:], origins: ["bait0000001": .discovery, "wood0000002": .related], now: now.addingTimeInterval(600), preserveTop: 1)
        XCTAssertEqual(ordered.first?.id, pinned.id)
        XCTAssertEqual(ordered[1].id, wood2.id)
    }
}
