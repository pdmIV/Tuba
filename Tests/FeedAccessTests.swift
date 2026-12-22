import XCTest
@testable import Tuba

final class FeedAccessTests:XCTestCase {
    func testHomeRefreshPromotesNewRankedItemsAndRotatesSeeds() {
        let clips = (0..<25).map { Clip(id:"card-\($0)",title:"Example") }
        let refreshed = HomeRanking.refreshed(clips,previous:Array(clips.prefix(10)))
        XCTAssertEqual(Array(refreshed.prefix(6)),Array(clips[10..<16]))
        XCTAssertEqual(Array(refreshed.suffix(7)),Array(clips.suffix(7)))
        XCTAssertEqual(Set(refreshed),Set(clips))
        let repeated = HomeRanking.refreshed(clips,previous:clips)
        XCTAssertEqual(Array(repeated.prefix(6)),Array(clips[6..<12]))
        let channels = (0..<16).map { FeedChannel(id:"UC\($0)",title:"Test") }
        let next = PersonalFeed.refreshChannels(channels,remaining:Array(channels.dropFirst(6)))
        XCTAssertEqual(Array(next.prefix(6)),Array(channels.prefix(2)) + Array(channels[6..<10]))
        XCTAssertEqual(Set(next),Set(channels))
        let third = PersonalFeed.refreshChannels(channels,remaining:Array(next.dropFirst(6)))
        XCTAssertEqual(Array(third[2..<6]),Array(channels[10..<14]))
    }

    func testRefreshVariesOrderWithoutReplacingCandidates() {
        let clips = (0..<30).map { Clip(id:"card-\($0)",title:"Example") }
        let now = Date()
        let first = HomeRanking(refresh:101).order(clips,now:now)
        let next = HomeRanking(refresh:202).order(clips,now:now)
        XCTAssertTrue(first != next)
        XCTAssertEqual(Set(first),Set(next))
    }

    func testMembersOnlyCardsAreExcludedAcrossRenderers() throws {
        let data = Data(#"""
        {"items":[
          {"videoRenderer":{"title":"Private","videoId":"aaaaaaaaaaa","badges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_MEMBERS_ONLY"}}]}},
          {"lockupViewModel":{"title":"Private","contentId":"bbbbbbbbbbb","contentImage":{"thumbnailViewModel":{"overlays":[{"thumbnailBadgeViewModel":{"text":"Members only"}}]}}}},
          {"shortsLockupViewModel":{"title":"Private","videoId":"ccccccccccc","badges":[{"label":"Members-only"}]}},
          {"compactVideoRenderer":{"title":"Private","videoId":"ddddddddddd","isMembersOnly":true}},
          {"gridVideoRenderer":{"title":"Members only","videoId":"eeeeeeeeeee","ownerBadges":[{"style":"BADGE_STYLE_TYPE_VERIFIED"}]}},
          {"reelItemRenderer":{"title":"Public","videoId":"fffffffffff"}}
        ]}
        """#.utf8)
        let result = try FeedParser.parse(data)
        XCTAssertEqual(result.clips.map(\.id),["eeeeeeeeeee","fffffffffff"])
    }

    func testShortAgeAndLiveExclusions() {
        let now = Date()
        var clip = Clip(id:"aaaaaaaaaaa",title:"Clip",short:true)
        XCTAssertFalse(clip.isRecentShort(at:now))
        clip.detail = "500 views · 2 days ago"
        XCTAssertTrue(clip.isRecentShort(at:now))
        clip.published = now.addingTimeInterval(-32 * 86400)
        XCTAssertFalse(clip.isRecentShort(at:now))
        clip.published = now
        clip.live = true
        XCTAssertFalse(clip.isRecentShort(at:now))
    }

    func testDeeplyNestedFeedParsesWithoutStackOverflow() throws {
        var json = #"{"videoRenderer":{"title":"Deep","videoId":"aaaaaaaaaaa","badges":[{"metadataBadgeRenderer":{"style":"DEFAULT"}}]}}"#
        for _ in 0..<200 { json = #"{"nested":"# + json + "}" }
        let page = try FeedParser.parse(Data(json.utf8))
        XCTAssertEqual(page.clips.map(\.id),["aaaaaaaaaaa"])
        let object = try JSONSerialization.jsonObject(with:Data(json.utf8))
        XCTAssertEqual(FeedParser.first("videoId",in:object) as? String,"aaaaaaaaaaa")
    }
}
