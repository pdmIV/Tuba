import XCTest
@testable import Tuba

final class CommentsTests: XCTestCase {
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
            "textOriginal":"Hi there"
          }
        }}}]}
        """#.utf8)
        let parsedAPI = try DiscussionPage.parse(apiJSON,replies:false)
        XCTAssertEqual(parsedAPI.rows.first?.authorChannelID,"UC3333333333333333333333")
    }
}
