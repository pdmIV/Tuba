import XCTest
@testable import Tuba

final class FeedAccessTests:XCTestCase {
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
}
