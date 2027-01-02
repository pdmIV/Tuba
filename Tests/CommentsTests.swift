import XCTest
@testable import Tuba

final class CommentsTests: XCTestCase {
    @MainActor func testArchivePagingSeekingAndRestoringTimestamps() async throws {
        for memory in [true,false] {
            let archive = DiscussionArchive(memory:memory)
            let rows = (0..<200).map { DiscussionItem(id:String($0),author:"A",text:"Untimed") }
            let late = DiscussionItem(id:"late",author:"Jo",text:"🎧 12:30",token:"reply",playbackSeconds:812)
            let pinned = DiscussionItem(id:"pin",author:"B",text:"Read this",isPinned:true)
            _ = try await archive.append(rows)
            let size = try await archive.append([rows[0],late,pinned,late])
            XCTAssertEqual(size.rows,202)
            XCTAssertEqual(size.timed,1)
            XCTAssertGreaterThan(size.bytes,0)
            let first = try await archive.page(after:0)
            let end = try await archive.page(after:200)
            XCTAssertEqual(first.count,100)
            XCTAssertEqual(end.map(\.id),["late","pin"])
            XCTAssertEqual(end[0].timestamps.map(\.seconds),[750])
            XCTAssertEqual(end[0].token,"reply")
            let beginning = try await archive.window(around:0)
            XCTAssertTrue(beginning.contains { $0.isPinned })
            XCTAssertFalse(beginning.contains { $0.id == late.id })
            await archive.releaseWindow()
            let nearby = try await archive.window(around:750)
            XCTAssertEqual(nearby.filter { $0.id == late.id }.count,1)
            let feed = DiscussionStart(discussion:DiscussionPage(rows:nearby))
            XCTAssertEqual(feed.featured(at:812,duration:900)?.id,"late")
        }
    }

    @MainActor func testIdleCacheLimitsAndIsolation() {
        RecentDiscussions.clear()
        defer { RecentDiscussions.clear() }
        let session = UUID()
        func make(_ id:String,_ mode:Bool = false) -> DiscussionEntry {
            let entry = DiscussionEntry(video:id,session:session,privateMode:mode)
            entry.ready = true
            entry.size.bytes = 1024 * 1024
            return entry
        }
        RecentDiscussions.park(make("private",true))
        XCTAssertTrue(RecentDiscussions.entries.isEmpty)
        for n in 0..<11 { RecentDiscussions.park(make(String(n))) }
        XCTAssertEqual(RecentDiscussions.entries.count,10)
        XCTAssertEqual(RecentDiscussions.entries.first?.entry.video,"1")
        let original = RecentDiscussions.take("1",session:session,privateMode:false)
        XCTAssertTrue(original.ready)
        RecentDiscussions.park(original)
        RecentDiscussions.trim(activeBytes:99 * 1024 * 1024)
        XCTAssertEqual(RecentDiscussions.entries.count,1)
        XCTAssertTrue(RecentDiscussions.entries.first?.entry === original)
        XCTAssertFalse(RecentDiscussions.take("1",session:UUID(),privateMode:false).ready)
        XCTAssertFalse(RecentDiscussions.take("1",session:session,privateMode:true).ready)
        RecentDiscussions.trim(at:RecentDiscussions.now + 1801)
        XCTAssertTrue(RecentDiscussions.entries.isEmpty)
    }

    func testUntimedHighlightsStayStableUntilNextInterval() {
        let rows = ["a","b","c"].map { DiscussionItem(id:$0,author:"A",text:"Untimed") }
        let feed = DiscussionStart(discussion:DiscussionPage(rows:rows))
        XCTAssertEqual(feed.featured(at:44,duration:150,rotateFallback:true)?.id,"a")
        XCTAssertEqual(feed.featured(at:45,duration:150,rotateFallback:true)?.id,"b")
        XCTAssertEqual(feed.featured(at:89,duration:150,rotateFallback:true)?.id,"b")
        XCTAssertEqual(feed.featured(at:135,duration:150,rotateFallback:true)?.id,"a")
    }

    func testIncrementalSortPreservesTies() {
        let rows = [12,8,4,8,20,1].enumerated().map { index,likes in
            DiscussionItem(id:String(index),author:"A",text:"Hi",likes:likes,
                           published:Date(timeIntervalSince1970:Double(likes)))
        }
        for sort in DiscussionSort.allCases {
            let first = sort.order(Array(rows.prefix(3)))
            let merged = sort.merging(rows.suffix(3),into:first)
            XCTAssertEqual(merged.map(\.id),sort.order(rows).map(\.id))
        }
    }

    func testBackgroundBatchesFavorRefillsAndRespectReading() {
        func pages(_ elapsed:Double,refill:Bool = false,cellular:Bool = false,short:Bool = false,reading:Bool = false) -> Int {
            DiscussionPacing.pages(elapsed:elapsed,delay:2,refilled:refill,expensive:cellular,
                                   short:short,reading:reading,ahead:10)
        }
        XCTAssertEqual(pages(1,refill:true),0)
        XCTAssertEqual(pages(6),0)
        XCTAssertEqual(pages(6,refill:true),3)
        XCTAssertEqual(pages(10),3)
        XCTAssertEqual(pages(10,refill:true,cellular:true),0)
        XCTAssertEqual(pages(20,refill:true,cellular:true),2)
        XCTAssertEqual(pages(90,short:true),0)
        XCTAssertEqual(pages(2,short:true,reading:true),1)
    }

    func testAdaptivePrefetchPrioritizesPlayback() {
        func delay(_ ahead:Double,reading:Bool = false,cellular:Bool = false,timed:Int = 50) -> Double {
            DiscussionPacing.delay(ahead:ahead,remaining:120,expensive:cellular,short:false,
                reading:reading,count:2000,timed:timed,requestTime:0.2) ?? .infinity
        }
        XCTAssertEqual(delay(1,reading:true),Double.infinity)
        XCTAssertGreaterThan(delay(4),delay(12))
        XCTAssertGreaterThan(delay(12,cellular:true),delay(12))
        XCTAssertGreaterThan(delay(12,timed:0),delay(12))
        XCTAssertLessThan(delay(12,reading:true),delay(12))
    }

    @MainActor func testContinuationCyclesAndPostedRows() async throws {
        let entry = DiscussionEntry(video:"test",session:UUID(),privateMode:true)
        let row = DiscussionItem(id:"a",author:"A",text:"0:10")
        try await entry.accept(DiscussionPage(rows:[row],next:"a"),continuation:nil,cursor:nil)
        try await entry.accept(DiscussionPage(rows:[row],next:"b"),continuation:nil,cursor:"a")
        try await entry.accept(DiscussionPage(rows:[row],next:"a"),continuation:nil,cursor:"b")
        XCTAssertNil(entry.next)
        XCTAssertEqual(entry.count,1)
        var feed = try await entry.window(at:0)
        feed.prepend(DiscussionItem(id:"b",author:"B",text:"0:40"))
        feed.prepend(DiscussionItem(id:"c",author:"C",text:"1:10"))
        feed.append([DiscussionItem(id:"d",author:"D",text:"1:40")],next:nil)
        for (time,id) in [(10.0,"a"),(40.0,"b"),(70.0,"c"),(100.0,"d")] {
            XCTAssertEqual(feed.featured(at:time,duration:120)?.id,id)
        }
    }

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
