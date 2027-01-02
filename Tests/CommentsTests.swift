import XCTest
@testable import Tuba

final class CommentsTests: XCTestCase {
    func testVideoTotalsAreIndependentOfThreadCount() throws {
        let entry = Data(#"{"commentsEntryPointHeaderRenderer":{"commentCount":{"simpleText":"2.7K"}}}"#.utf8)
        XCTAssertEqual(try FeedParser.parse(entry).commentCount,2700)
        let continuation = Data(#"{"header":{"commentsHeaderRenderer":{"countText":{"runs":[{"text":"2,729"},{"text":" Comments"}]}}}}"#.utf8)
        XCTAssertEqual(try FeedParser.parse(continuation).commentCount,2729)
        let replies = Data(#"{"commentRenderer":{"commentId":"x","replyCount":45,"contentText":"Hi"}}"#.utf8)
        XCTAssertNil(try FeedParser.parse(replies).commentCount)
    }

    func testPlaybackIndexAcrossPagesSeeksAndPosts() {
        let top = DiscussionItem(id:"top",author:"A",text:"Hello")
        var feed = DiscussionStart(discussion:DiscussionPage(rows:[top]),total:2700)
        for page in 0..<25 {
            let batch = (0..<100).map { DiscussionItem(id:"\(page)-\($0)",author:"B",text:"Untimed") }
            feed.append(batch,next:"next")
        }
        feed.append([DiscussionItem(id:"later",author:"J",text:"1:00 and 40:00")],next:nil)
        XCTAssertEqual(feed.featured(at:2401,duration:3000)?.id,"later")
        XCTAssertEqual(feed.featured(at:40,duration:3000)?.id,"later")
        XCTAssertEqual(feed.featured(at:39,duration:3000)?.id,"top")
        feed.prepend(DiscussionItem(id:"post",author:"Me",text:"Now",playbackSeconds:100.5))
        XCTAssertEqual(feed.featured(at:100,duration:3000)?.id,"post")
        XCTAssertEqual(feed.featured(at:60,duration:3000)?.id,"later")
        XCTAssertEqual(feed.total,2700)
        XCTAssertEqual(feed.discussion.rows.count,2503)
    }

    func testPlaybackPositionParsingAndEnrichment() throws {
        let data = Data(#"""
        {"contents":[
          {"commentRenderer":{"commentId":"old","contentText":"Hi","videoOffsetTimeMsec":"64500"}},
          {"commentEntityPayload":{"properties":{"commentId":"new","content":"Now","playbackTimeSeconds":90}}},
          {"commentRenderer":{"commentId":"date","contentText":"Hello","publishedTimeText":"2025-01-20",
             "timestamp":123,"videoOffsetMs":false,"link":{"videoTimestampSeconds":7}}}
        ]}
        """#.utf8)
        let rows = try FeedParser.parse(data).discussion
        XCTAssertEqual(rows.count,3)
        XCTAssertEqual(rows.first { $0.id == "old" }?.playbackSeconds,64.5)
        XCTAssertEqual(rows.first { $0.id == "new" }?.playbackSeconds,90)
        XCTAssertNil(rows.first { $0.id == "date" }?.playbackSeconds)
        XCTAssertNil(CommentPosition.seconds(in:["videoOffsetMs":-1]))
        XCTAssertNil(CommentPosition.seconds(in:["videoTimestampSeconds":"nan"]))
        var page = DiscussionPage(rows:[DiscussionItem(id:"new",author:"A",text:"API")])
        page.enrichMetadata(from:rows)
        XCTAssertEqual(page.rows.first?.playbackSeconds,90)
        XCTAssertEqual(page.rows.first?.text,"API")
    }

    func testFeaturedCommentBalancesTimingRankAndStability() {
        let top = DiscussionItem(id:"top",author:"A",text:"1:30",likes:100)
        let rows = (1...90).map { DiscussionItem(id:String($0),author:"B",text:"No time") }
        let precise = DiscussionItem(id:"precise",author:"C",text:"Now",playbackSeconds:100)
        let other = DiscussionItem(id:"other",author:"D",text:"1:41",likes:8)
        let feed = DiscussionStart(discussion:DiscussionPage(rows:[top] + rows + [precise,other]))
        XCTAssertEqual(feed.featured(at:99,duration:300)?.id,"precise")
        XCTAssertEqual(feed.featured(at:101,duration:300,keeping:"precise")?.id,"precise")
        XCTAssertEqual(feed.featured(at:108,duration:300)?.id,"other")
        XCTAssertEqual(feed.featured(at:99,duration:95)?.id,"top")
        XCTAssertEqual(feed.featured(at:150,duration:300)?.id,"top")
    }

    func testDiscussionFeedStateDeduplicatesAndAdvancesCursor() {
        var state = DiscussionFeedState()
        let first = DiscussionPage(rows:[
            DiscussionItem(id:"a",author:"Alice",text:"First"),
            DiscussionItem(id:"b",author:"Bob",text:"Second")
        ],next:"cursor-1")
        XCTAssertEqual(state.append(first),2)
        XCTAssertEqual(state.rows.map(\.id),["a","b"])
        XCTAssertEqual(state.cursor,"cursor-1")

        let second = DiscussionPage(rows:[
            DiscussionItem(id:"b",author:"Bob",text:"Duplicate"),
            DiscussionItem(id:"c",author:"Carol",text:"Third")
        ],next:"cursor-2")
        XCTAssertEqual(state.append(second),1)
        XCTAssertEqual(state.rows.map(\.id),["a","b","c"])
        XCTAssertEqual(state.cursor,"cursor-2")

        // A page containing only duplicates stops pagination to prevent loops.
        let repeatPage = DiscussionPage(rows:[
            DiscussionItem(id:"c",author:"Carol",text:"Duplicate")
        ],next:"cursor-3")
        XCTAssertEqual(state.append(repeatPage),0)
        XCTAssertNil(state.cursor)
    }

    func testDiscussionFeedStateStopsWhenCursorRepeatsOrEnds() {
        var state = DiscussionFeedState()
        _ = state.append(DiscussionPage(rows:[DiscussionItem(id:"a",author:"A",text:"One")],next:"same"))
        XCTAssertEqual(state.cursor,"same")

        _ = state.append(DiscussionPage(rows:[DiscussionItem(id:"b",author:"B",text:"Two")],next:"same"))
        XCTAssertNil(state.cursor)

        state.reset()
        XCTAssertTrue(state.rows.isEmpty)
        XCTAssertNil(state.cursor)
    }

    func testCommentChannelIDPinnedAndCreatorHeartParsingAndEnrichment() throws {
        // Legacy commentRenderer with authorEndpoint, pinnedCommentBadgeRenderer, and creatorHeart
        let legacyJSON = Data(#"""
        {"commentThreadRenderer":{
          "comment":{"commentRenderer":{
            "commentId":"c_legacy",
            "authorText":{"simpleText":"Alice"},
            "authorEndpoint":{"browseEndpoint":{"browseId":"UC1111111111111111111111"}},
            "contentText":{"simpleText":"Hello!"},
            "pinnedCommentBadge":{"pinnedCommentBadgeRenderer":{"label":{"simpleText":"Pinned by Creator"}}},
            "actionButtons":{"commentActionButtonsRenderer":{"creatorHeart":{"creatorHeartRenderer":{"isHearted":true}}}}
          }}
        }}
        """#.utf8)
        let legacy = try XCTUnwrap(FeedParser.parse(legacyJSON).discussion.first)
        XCTAssertEqual(legacy.authorChannelID,"UC1111111111111111111111")
        XCTAssertTrue(legacy.isPinned)
        XCTAssertEqual(legacy.pinnedLabel,"Pinned by Creator")
        XCTAssertTrue(legacy.isHeartedByCreator)

        // Modern commentEntityPayload + engagementToolbarStateEntityPayload mutation + pinnedText
        let modernJSON = Data(#"""
        {
          "contents":{"commentThreadRenderer":{
            "commentViewModel":{"commentViewModel":{"commentId":"c_mod","pinnedText":"Pinned by @Host"}}
          }},
          "frameworkUpdates":{"entityBatchUpdate":{"mutations":[
            {"entityKey":"ts_1","payload":{"engagementToolbarStateEntityPayload":{
              "key":"ts_1","heartState":"TOOLBAR_HEART_STATE_HEARTED"
            }}},
            {"entityKey":"cm_1","payload":{"commentEntityPayload":{
              "properties":{"commentId":"c_mod","content":{"content":"Great video"},"toolbarStateKey":"ts_1"},
              "author":{"displayName":"@Bob","channelId":"UC2222222222222222222222"},
              "toolbar":{"likeCountNotliked":"12"}
            }}}
          ]}}
        }
        """#.utf8)
        let modern = try XCTUnwrap(FeedParser.parse(modernJSON).discussion.first)
        XCTAssertEqual(modern.authorChannelID,"UC2222222222222222222222")
        XCTAssertTrue(modern.isPinned)
        XCTAssertEqual(modern.pinnedLabel,"Pinned by @Host")
        XCTAssertTrue(modern.isHeartedByCreator)

        // API enrichment preserves API text/order while adopting pinned/hearted flags and floating pinned comment
        var apiPage = DiscussionPage(rows:[
            DiscussionItem(id:"c_other",author:"Other",text:"First from API"),
            DiscussionItem(id:"c_mod",author:"@Bob",text:"Great video from API")
        ])
        apiPage.enrichMetadata(from:[modern],floatPinned:true)
        XCTAssertEqual(apiPage.rows.map(\.id),["c_mod","c_other"])
        XCTAssertTrue(apiPage.rows[0].isPinned)
        XCTAssertEqual(apiPage.rows[0].pinnedLabel,"Pinned by @Host")
        XCTAssertTrue(apiPage.rows[0].isHeartedByCreator)
        XCTAssertEqual(apiPage.rows[0].authorChannelID,"UC2222222222222222222222")

        // Data API comment parser reads authorChannelId
        let apiJSON = Data(#"""
        {"items":[{"id":"t1","snippet":{"totalReplyCount":0,"topLevelComment":{
          "id":"c_api","snippet":{
            "authorDisplayName":"Carol",
            "authorChannelId":{"value":"UC3333333333333333333333"},
            "textOriginal":"Hi there","videoOffsetTimeMsec":"89200"
          }
        }}}]}
        """#.utf8)
        let parsedAPI = try DiscussionPage.parse(apiJSON,replies:false)
        XCTAssertEqual(parsedAPI.rows.first?.playbackSeconds,89.2)
        XCTAssertEqual(parsedAPI.rows.first?.authorChannelID,"UC3333333333333333333333")
    }
}
