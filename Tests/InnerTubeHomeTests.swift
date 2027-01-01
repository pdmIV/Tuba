import XCTest
@testable import Tuba

final class InnerTubeHomeTests: XCTestCase {
    func testHomeRecognizesContainerFamiliesAndLayoutHints() throws {
        let data = Data(#"""
        {"contents":[
          {"richGridRowRenderer":{"contents":[
            {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"First copy"}},
            {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"Standalone"}}]}},
          {"newsCarouselRenderer":{"header":{"headingViewModel":{"primaryText":{"content":"Developing"}}},
            "items":[{"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Second copy"}},
                     {"videoRenderer":{"videoId":"ccccccccccc","title":"Another angle"}}]}},
          {"videoCollectionRenderer":{"layout":{"scrollDirection":"SCROLL_DIRECTION_HORIZONTAL"},
            "titleText":"Local","cards":[
              {"videoRenderer":{"videoId":"ddddddddddd","title":"One"}},
              {"videoRenderer":{"videoId":"eeeeeeeeeee","title":"Two"}},
              {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"nested"}}}}]}},
          {"itemSectionRenderer":{"title":"Ordinary","orientation":"VERTICAL","contents":[
            {"videoRenderer":{"videoId":"fffffffffff","title":"Three"}},
            {"videoRenderer":{"videoId":"ggggggggggg","title":"Four"}}]}}
        ]}
        """#.utf8)
        let page = try InnerTubeHome.parse(data,previous:nil)
        XCTAssertNil(page.token)
        XCTAssertEqual(page.homeShelves.map(\.title),["Developing","Local"])
        XCTAssertEqual(page.clips.count,7)
        let blocks = HomeShelf.layout(page.clips,shelves:page.homeShelves)
        XCTAssertEqual(blocks.map { $0.clips.map(\.title) },
                       [["First copy","Another angle"],["Standalone"],["One","Two"],["Three","Four"]])
        XCTAssertTrue(try FeedParser.parse(data).homeShelves.isEmpty)
    }

    func testWrappedSectionsAndCachedRows() throws {
        let data = Data(#"""
        {"contents":[
          {"richSectionRenderer":{"title":"In focus","content":{"storyBundleViewModel":{"items":[
            {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"A"}},
            {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"B"}}]}}}},
          {"itemSectionRenderer":{"contents":[
            {"videoRenderer":{"videoId":"ccccccccccc","title":"C"}},
            {"videoRenderer":{"videoId":"ddddddddddd","title":"D"}}]}},
          {"itemSectionRenderer":{"header":{"sectionHeaderRenderer":{"title":"Sports"}},"contents":[
            {"videoRenderer":{"videoId":"eeeeeeeeeee","title":"E"}},
            {"videoRenderer":{"videoId":"fffffffffff","title":"F"}}]}}
        ]}
        """#.utf8)
        let page = try InnerTubeHome.parse(data,previous:nil)
        XCTAssertEqual(page.homeShelves.map(\.title),["In focus","Sports"])
        var state = LibraryData()
        state.cacheHome(page)
        let encoded = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(LibraryData.self,from:encoded).cachedHome
        let blocks = HomeShelf.layout(restored.clips,shelves:restored.homeShelves)
        XCTAssertEqual(blocks.map { $0.clips.map(\.title) },[["A","B"],["C","D"],["E","F"]])
        XCTAssertEqual(restored.homeShelves.map(\.key),page.homeShelves.map(\.key))
    }

    func testHomeNestedRowsKeepSeparateHeadingsAndRespectVerticalLists() throws {
        let data = Data(#"""
        {"contents":[
          {"shelfRenderer":{"title":"Uploads","content":{"verticalListRenderer":{"items":[
            {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Standalone"}},
            {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"Standalone too"}}]}}}},
          {"shelfViewModel":{"title":"Container","items":[
            {"richSectionRenderer":{"title":"Local","content":{"trackingParams":"ignored",
              "horizontalListRenderer":{"items":[
                {"videoRenderer":{"videoId":"ccccccccccc","title":"Local news"}},
                {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"local"}}}}]}}}},
            {"collectionViewModel":{"title":"World","layout":{"type":"HORIZONTAL"},"items":[
              {"videoRenderer":{"videoId":"ddddddddddd","title":"World news"}}]}}
          ]}},
          {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"home"}}}}
        ]}
        """#.utf8)
        let page = try InnerTubeHome.parse(data,previous:nil)
        XCTAssertEqual(page.token,"home")
        XCTAssertEqual(page.homeShelves.map(\.title),["Local","World"])
        XCTAssertEqual(page.homeShelves.map(\.ids),[["ccccccccccc"],["ddddddddddd"]])
        XCTAssertEqual(HomeShelf.layout(page.clips,shelves:page.homeShelves).map { $0.clips.count },[2,1,1])
    }

    func testHomeShelvesKeepHeadingsAndSeparateCursors() throws {
        let data = Data(#"""
        {"contents":[
          {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Outside"}},
          {"richSectionRenderer":{"content":{"richShelfRenderer":{
            "title":{"runs":[{"text":"Current events"}]},
            "contents":[
              {"richItemRenderer":{"content":{"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"One"}}}},
              {"videoRenderer":{"videoId":"ccccccccccc","title":"Two"}},
              {"videoRenderer":{"videoId":"ddddddddddd","title":"Private","isMembersOnly":true}},
              {"reelItemRenderer":{"videoId":"eeeeeeeeeee","title":"Short"}}
            ]}}}},
          {"videoRenderer":{"videoId":"fffffffffff","title":"Outside again"}},
          {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"home-next"}}}},
          {"shelfRenderer":{"title":{"simpleText":"Sports"},"content":{"horizontalListRenderer":{"items":[
            {"compactVideoRenderer":{"videoId":"ggggggggggg","title":"Game"}},
            {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"Duplicate"}},
            {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"shelf-next"}}}}
          ]}}}}
        ]}
        """#.utf8)
        let page = try InnerTubeHome.parse(data,previous:nil)
        XCTAssertEqual(page.token,"home-next")
        XCTAssertEqual(page.homeShelves.map(\.title),["Current events","Sports"])
        let blocks = HomeShelf.layout(page.clips,shelves:page.homeShelves)
        XCTAssertEqual(blocks.map { $0.clips.map(\.title) },[["Outside"],["One","Two"],["Outside again"],["Game"]])
        let ranked = page.clips.filter { $0.title != "Game" }.reversed()
        let hybrid = HomeShelf.layout(Array(ranked),shelves:page.homeShelves)
        XCTAssertEqual(hybrid.map { $0.clips.map(\.title) },[["Outside again"],["Two","One"],["Outside"]])
        XCTAssertTrue(try InnerTubeHome.parse(data,previous:nil,surface:.shortShelves).homeShelves.isEmpty)
        XCTAssertTrue(try FeedParser.parse(data).homeShelves.isEmpty)
    }

    func testHomeShelfContinuationAndUndo() throws {
        let data = Data(#"""
        {"responseContext":{"mainAppWebResponseContext":{"loggedOut":false}},
         "onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
           {"horizontalCardListRenderer":{"header":{"richListHeaderRenderer":{"title":{"content":"Latest news"}}},
            "cards":[{"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Repeat"}},
                     {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"New"}}]}}
         ]}}]}
        """#.utf8)
        let more = try InnerTubeHome.parse(data,previous:"next")
        var window = FeedWindow(page:Page(clips:[Clip(id:"aaaaaaaaaaa",title:"Original")],token:"next"))
        XCTAssertTrue(window.commit(FeedWindow(page:more),more:true,hasVisibleRows:true))
        let shelf = try XCTUnwrap(window.page.homeShelves.first)
        XCTAssertEqual(shelf.title,"Latest news")
        XCTAssertEqual(shelf.ids,["bbbbbbbbbbb"])
        XCTAssertEqual(window.page.clips.map(\.title),["Original","New"])
        var hidden = ShelfDismissals()
        let now = Date(timeIntervalSince1970:1_800_000_000)
        hidden.dismiss(shelf.key,now:now)
        let restored = try JSONDecoder().decode(ShelfDismissals.self,from:JSONEncoder().encode(hidden))
        XCTAssertTrue(restored.hidden(HomeShelf(title:" LATEST  news ").key,now:now))
        XCTAssertFalse(restored.hidden(shelf.key,now:now.addingTimeInterval(7*86400)))
        hidden.undo(shelf.key)
        XCTAssertFalse(hidden.hidden(shelf.key,now:now))
    }

    func testModeScopeAndHybridOrder() {
        XCTAssertEqual(HomeMode.active(.hybrid,feed:.home,connected:true,paused:false),.hybrid)
        XCTAssertNil(HomeMode.active(.hybrid,feed:.home,connected:false,paused:false))
        XCTAssertNil(HomeMode.active(.youtube,feed:.home,connected:true,paused:true))
        XCTAssertNil(HomeMode.active(.youtube,feed:.explore,connected:true,paused:false))
        XCTAssertEqual(HomeMode.active(.youtube,feed:.shorts,connected:true,paused:false),.youtube)
        XCTAssertNil(HomeMode.active(.youtube,feed:.shorts,connected:true,paused:true))
        XCTAssertNil(HomeMode.active(.youtube,feed:.shorts,connected:false,paused:false))
        XCTAssertNil(HomeMode.active(.youtube,feed:.shorts,connected:true,paused:false,personalized:false))
        XCTAssertNil(HomeMode.active(.hybrid,feed:.shorts,connected:true,paused:false))
        XCTAssertNil(HomeMode.active(.flow,feed:.shorts,connected:true,paused:false))
        XCTAssertFalse(HomeMode.flow.usesYouTube)
        let clips = (0..<5).map { Clip(id:String($0),title:"Test") }
        let blended = HomeMode.blend(youtube:clips,local:[clips[3],clips[0],clips[2],clips[1]])
        XCTAssertEqual(blended.map(\.id),["0","3","2","1"])
    }

    func testMissingShortTitlesAreNotDisplayed() {
        XCTAssertNil(Clip(id:"a",title:"  Youtube Short ",short:true).shortTitle)
        XCTAssertNil(Clip(id:"a",title:" ",short:true).shortTitle)
        XCTAssertEqual(Clip(id:"a",title:"  A real title ",short:true).shortTitle,"A real title")
    }

    func testSignedShortsKeepYouTubeOrderAndSeparateHome() throws {
        let data = Data(#"""
        {"contents":[
            {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Long"}},
            {"reelItemRenderer":{"videoId":"ccccccccccc","title":"First"}},
            {"reelItemRenderer":{"videoId":"ccccccccccc","title":"Duplicate"}},
            {"shortsLockupViewModel":{"videoId":"bbbbbbbbbbb","title":"Second"}},
            {"reelItemRenderer":{"videoId":"ddddddddddd","title":"Private","isMembersOnly":true}},
            {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next"}}}}
        ],"responseContext":{"mainAppWebResponseContext":{"loggedOut":false}}}
        """#.utf8)
        for surface in [InnerTubeHome.Surface.shorts, .shortShelves] {
            let page = try InnerTubeHome.parse(data,previous:nil,surface:surface)
            XCTAssertEqual(page.clips.map(\.title),["First","Second"])
            XCTAssertTrue(page.clips.allSatisfy(\.short))
            XCTAssertEqual(page.token,"next")
            XCTAssertNil(try InnerTubeHome.parse(data,previous:"next",surface:surface).token)
            let guest = Data(#"{"responseContext":{"mainAppWebResponseContext":{"loggedOut":true}}}"#.utf8)
            XCTAssertThrowsError(try InnerTubeHome.parse(guest,previous:nil,surface:surface))
        }
        XCTAssertEqual(try InnerTubeHome.parse(data,previous:nil).clips.map(\.title),["Long"])
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor func testSequenceMetadataKeepsOrderAndSurvivesQuotaFailure() async {
        let clips = ["bbbbbbbbbbb","aaaaaaaaaaa"].map { Clip(id:$0,title:"YouTube Short",short:true) }
        let account = YouTubeAccount(testResponse:{ request in
            XCTAssertEqual(request.url?.lastPathComponent,"videos")
            return Data(#"""
            {"items":[
                {"id":"aaaaaaaaaaa","snippet":{"title":"Second","channelId":"UC2","channelTitle":"Two"}},
                {"id":"bbbbbbbbbbb","snippet":{"title":"First","channelId":"UC1","channelTitle":"One"}}
            ]}
            """#.utf8)
        })
        let result = await account.describeShorts(clips)
        XCTAssertEqual(result.map(\.title),["First","Second"])
        XCTAssertEqual(result.map(\.channelID),["UC1","UC2"])
        let denied = YouTubeAccount(testResponse:{ _ in throw AccountError.api(403) })
        let fallback = await denied.describeShorts(clips)
        XCTAssertEqual(fallback,clips)
    }
    #endif

    func testInnerTubeOrderAndSessionValidation() throws {
        let data = Data(#"""
        {"responseContext":{"mainAppWebResponseContext":{"loggedOut":false}},
         "contents":[{"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"simpleText":"First"}}},
                     {"adSlotRenderer":{"videoRenderer":{"videoId":"ccccccccccc","title":{"simpleText":"Ad"}}}},
                     {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":{"simpleText":"Second"}}},
                     {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next"}}}}]}
        """#.utf8)
        let page = try InnerTubeHome.parse(data,previous:nil)
        XCTAssertEqual(page.clips.map(\.title),["First","Second"])
        XCTAssertEqual(page.token,"next")
        XCTAssertNil(try InnerTubeHome.parse(data,previous:"next").token)
        let guest = Data(#"{"responseContext":{"mainAppWebResponseContext":{"loggedOut":true}}}"#.utf8)
        XCTAssertThrowsError(try InnerTubeHome.parse(guest,previous:nil))
        XCTAssertThrowsError(try InnerTubeHome.parse(Data("{}".utf8),previous:"next"))
    }

    @MainActor func testFilteredPagesAndFallbackCursorIsolation() async throws {
        let known = Clip(id:"known",title:"Known")
        let fresh = Clip(id:"new",title:"Fresh")
        var calls = [String?]()
        let page = try await InnerTubeHome.load(after:nil,excluding:[known.id],eligible:{ $0.id != "hidden" }) { cursor in
            calls.append(cursor)
            if cursor == nil { return Page(clips:[known,Clip(id:"hidden",title:"Hidden")],token:"web") }
            return Page(clips:[fresh,fresh],token:"web")
        }
        XCTAssertEqual(calls,[nil,"web"])
        XCTAssertEqual(page.clips,[fresh])
        XCTAssertNil(page.token)
        var window = FeedWindow(page:Page(clips:[known],token:"web"),youtubeHome:true)
        let fallback = FeedWindow(page:Page(clips:[known,fresh]),channels:[FeedChannel(id:"channel",title:"Seed")])
        XCTAssertTrue(window.commit(fallback,more:true,hasVisibleRows:true))
        XCTAssertFalse(window.youtubeHome)
        XCTAssertNil(window.page.token)
        XCTAssertEqual(window.page.clips,[known,fresh])
        XCTAssertEqual(window.channels.first?.id,"channel")
    }

    @MainActor func testRepeatedEmptyCursorStopsAndRequestsFallback() async throws {
        var calls = 0
        do {
            _ = try await InnerTubeHome.load(after:"same",excluding:[],eligible:{ _ in true }) { _ in
                calls += 1
                return Page(token:"same")
            }
            XCTFail("Expected fallback")
        } catch CatalogError.noResults {
            XCTAssertEqual(calls,1)
        }
    }

    func testHomeLoginHostAndBlankRules() {
        XCTAssertTrue(HomeLogin.isBlank(nil))
        XCTAssertTrue(HomeLogin.isBlank(URL(string:"about:blank")))
        XCTAssertFalse(HomeLogin.isBlank(URL(string:"https://accounts.google.com/")))

        for url in ["https://www.youtube.com/","HTTPS://m.youtube.com/","https://youtube.com/"] {
            XCTAssertTrue(HomeLogin.allows(URL(string:url),interactive:false),url)
            XCTAssertTrue(HomeLogin.allows(URL(string:url),interactive:true),url)
        }
        for url in ["https://accounts.google.com/v3/signin/challenge/dp",
                    "https://accounts.youtube.com/accounts/SetSID",
                    "https://myaccount.google.com/verification",
                    "https://consent.youtube.com/m",
                    "https://consent.google.com/m",
                    "https://gds.google.com/web/recoveryoptions",
                    "https://www.google.com/accounts/CheckCookie"] {
            XCTAssertTrue(HomeLogin.allows(URL(string:url),interactive:true),url)
            XCTAssertFalse(HomeLogin.allows(URL(string:url),interactive:false),url)
        }
        for url in ["http://accounts.google.com/",
                    "https://accounts.google.com:8443/",
                    "https://user@accounts.google.com/",
                    "https://www.google.com/search?q=youtube",
                    "https://evil.example/accounts.google.com"] {
            XCTAssertFalse(HomeLogin.allows(URL(string:url),interactive:true),url)
        }
    }

    func testYouTubeRedirectReloadsInsideWebView() {
        let google = URL(string:"https://accounts.google.com/v3/signin/challenge/dp")
        let setSID = URL(string:"https://accounts.youtube.com/accounts/SetSID")
        let home = URL(string:"https://www.youtube.com/")
        let mobile = URL(string:"https://m.youtube.com/signin?action_handle_signin=true")

        // Cross-origin post-2FA redirects to YouTube must reload programmatically to avoid Universal Links.
        XCTAssertTrue(HomeLogin.shouldReloadInWebView(from:google,to:home,method:"GET",linkActivated:false,newWindow:false))
        XCTAssertTrue(HomeLogin.shouldReloadInWebView(from:setSID,to:mobile,method:nil,linkActivated:false,newWindow:false))
        XCTAssertTrue(HomeLogin.shouldReloadInWebView(from:home,to:home,method:"GET",linkActivated:true,newWindow:false))
        XCTAssertTrue(HomeLogin.shouldReloadInWebView(from:home,to:home,method:"GET",linkActivated:false,newWindow:true))

        // Normal in-app YouTube transitions, Google auth hops, and POST requests pass through directly.
        XCTAssertFalse(HomeLogin.shouldReloadInWebView(from:home,to:mobile,method:"GET",linkActivated:false,newWindow:false))
        XCTAssertFalse(HomeLogin.shouldReloadInWebView(from:home,to:google,method:"GET",linkActivated:true,newWindow:false))
        XCTAssertFalse(HomeLogin.shouldReloadInWebView(from:google,to:home,method:"POST",linkActivated:false,newWindow:false))
    }

    @MainActor func testHomeLoginVerifyRetriesOnlyPendingSignIn() async throws {
        let valid = Data(#"""
        {"responseContext":{"mainAppWebResponseContext":{"loggedOut":false}},
         "contents":[{"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"simpleText":"Ready"}}}]}
        """#.utf8)
        var attempts = 0
        try await HomeLogin.verify(delay:.zero) {
            attempts += 1
            if attempts < 3 { throw HomeConnectionError.signIn }
            return valid
        }
        XCTAssertEqual(attempts,3)

        attempts = 0
        do {
            try await HomeLogin.verify(delay:.zero) {
                attempts += 1
                throw HomeConnectionError.signIn
            }
            XCTFail("Expected signIn error")
        } catch HomeConnectionError.signIn {
            XCTAssertEqual(attempts,3)
        }

        attempts = 0
        do {
            try await HomeLogin.verify(delay:.zero) {
                attempts += 1
                throw HomeConnectionError.wrongAccount
            }
            XCTFail("Expected wrongAccount error")
        } catch HomeConnectionError.wrongAccount {
            XCTAssertEqual(attempts,1)
        }
    }

    func testContinuationAcceptsOmittedLoggedOutWhenFeedPresent() throws {
        let omittedWithClips = Data(#"""
        {"responseContext":{"mainAppWebResponseContext":{}},
         "onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
           {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"simpleText":"Next video"}}}
         ]}}]}
        """#.utf8)
        let page = try InnerTubeHome.parse(omittedWithClips,previous:"cursor-1")
        XCTAssertEqual(page.clips.map(\.title),["Next video"])

        let omittedEmpty = Data(#"{"responseContext":{"mainAppWebResponseContext":{}}}"#.utf8)
        XCTAssertThrowsError(try InnerTubeHome.parse(omittedEmpty,previous:"cursor-1"))
    }

    func testRetryPolicyAndErrorCodes() {
        XCTAssertFalse(InnerTubeHome.shouldRetry(CancellationError()))
        XCTAssertFalse(InnerTubeHome.shouldRetry(HomeConnectionError.wrongAccount))
        XCTAssertFalse(InnerTubeHome.shouldRetry(CatalogError.noResults))
        XCTAssertTrue(InnerTubeHome.shouldRetry(HomeConnectionError.signIn))
        XCTAssertTrue(InnerTubeHome.shouldRetry(CatalogError.incompatible))
        XCTAssertTrue(InnerTubeHome.shouldRetry(CatalogError.restricted))
        XCTAssertTrue(InnerTubeHome.shouldRetry(URLError(.timedOut)))

        XCTAssertEqual(InnerTubeHome.errorCode(HomeConnectionError.wrongAccount),"wrong-account")
        XCTAssertEqual(InnerTubeHome.errorCode(HomeConnectionError.signIn),"signed-out")
        XCTAssertEqual(InnerTubeHome.errorCode(CatalogError.noResults),"empty")
        XCTAssertEqual(InnerTubeHome.errorCode(CatalogError.restricted),"restricted")
        XCTAssertEqual(InnerTubeHome.errorCode(CatalogError.incompatible),"bad-resp")
        XCTAssertEqual(InnerTubeHome.errorCode(URLError(.timedOut)),"timeout")
    }

    func testYouTubeWatchHistoryParsingAndMerge() throws {
        XCTAssertEqual(YouTubeWatchHistory.parseDurationSeconds("10:19"),619)
        XCTAssertEqual(YouTubeWatchHistory.parseDurationSeconds("1:02:03"),3723)
        XCTAssertNil(YouTubeWatchHistory.parseDurationSeconds("LIVE"))

        let json = Data(#"""
        {"responseContext":{"mainAppWebResponseContext":{"loggedOut":false}},
         "contents":[
           {"videoRenderer":{
             "videoId":"aaaaaaaaaaa",
             "title":{"simpleText":"Legacy progress"},
             "lengthText":{"simpleText":"10:00"},
             "thumbnailOverlays":[{"thumbnailOverlayResumePlaybackRenderer":{"percentDurationWatched":40}}]
           }},
           {"lockupViewModel":{
             "contentId":"bbbbbbbbbbb",
             "metadata":{"lockupMetadataViewModel":{"title":{"content":"Modern progress"}}},
             "contentImage":{"thumbnailViewModel":{"overlays":[
               {"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"20:00"}}]}},
               {"thumbnailOverlayProgressBarViewModel":{"startPercent":99}}
             ]}}
           }},
           {"videoRenderer":{
             "videoId":"ccccccccccc",
             "title":{"simpleText":"Live stream"},
             "badges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_LIVE_NOW"}}],
             "thumbnailOverlays":[{"thumbnailOverlayResumePlaybackRenderer":{"percentDurationWatched":50}}]
           }}
         ]}
        """#.utf8)
        let entries = try YouTubeWatchHistory.parse(json)
        XCTAssertEqual(entries.count,3)
        XCTAssertEqual(entries[0].percentWatched ?? 0,0.4,accuracy:0.001)
        XCTAssertEqual(entries[0].resumeSeconds ?? 0,240,accuracy:0.01)
        XCTAssertEqual(entries[1].percentWatched ?? 0,0.99,accuracy:0.001)
        XCTAssertNil(entries[1].resumeSeconds)

        var data = LibraryData()
        // Pre-seed a more precise local timestamp that shouldn't be rewound by a coarser %.
        data.remember(Clip(id:"aaaaaaaaaaa",title:"Legacy progress"),at:300,duration:600)
        XCTAssertTrue(data.mergeRemoteHistory(entries))
        XCTAssertEqual(data.position["aaaaaaaaaaa"] ?? 0,300,accuracy:0.01)
        XCTAssertEqual(data.progress["aaaaaaaaaaa"] ?? 0,0.5,accuracy:0.01)
        XCTAssertTrue(data.seen("bbbbbbbbbbb"))
        XCTAssertEqual(data.progress["bbbbbbbbbbb"],1)
        XCTAssertNil(data.position["bbbbbbbbbbb"])
        XCTAssertTrue(data.seen("ccccccccccc"))
        XCTAssertNil(data.position["ccccccccccc"])
        XCTAssertNil(data.progress["ccccccccccc"])

        // Re-merging identical entries is a no-op.
        XCTAssertFalse(data.mergeRemoteHistory(entries))

        // Higher local completion (100%) is never rewound by a lower remote percentage.
        let finishedLocal = [RemoteWatchEntry(
            clip:Clip(id:"bbbbbbbbbbb",title:"Modern progress",length:"20:00"),
            percentWatched:0.5,
            estimatedDurationSeconds:1200
        )]
        XCTAssertFalse(data.mergeRemoteHistory(finishedLocal))
        XCTAssertEqual(data.progress["bbbbbbbbbbb"],1)
        XCTAssertNil(data.position["bbbbbbbbbbb"])

        // Higher remote percentage wins over lower local progress.
        let aheadRemote = [RemoteWatchEntry(
            clip:Clip(id:"aaaaaaaaaaa",title:"Legacy progress",length:"10:00"),
            percentWatched:0.75,
            estimatedDurationSeconds:600
        )]
        XCTAssertTrue(data.mergeRemoteHistory(aheadRemote))
        XCTAssertEqual(data.progress["aaaaaaaaaaa"] ?? 0,0.75,accuracy:0.001)
        XCTAssertEqual(data.position["aaaaaaaaaaa"] ?? 0,450,accuracy:0.01)

        // Logged-out response is rejected.
        let guest = Data(#"{"responseContext":{"mainAppWebResponseContext":{"loggedOut":true}}}"#.utf8)
        XCTAssertThrowsError(try YouTubeWatchHistory.parse(guest))

        // Numeric string progress values are also parsed cleanly.
        let stringPct = Data(#"""
        {"responseContext":{"mainAppWebResponseContext":{"loggedOut":false}},
         "contents":[
           {"lockupViewModel":{
             "contentId":"ddddddddddd",
             "metadata":{"lockupMetadataViewModel":{"title":{"content":"String percent"}}},
             "contentImage":{"thumbnailViewModel":{"overlays":[
               {"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"10:00"}}]}},
               {"thumbnailOverlayProgressBarViewModel":{"startPercent":"42.5"}}
             ]}}
           }}
         ]}
        """#.utf8)
        let parsedStringPct = try YouTubeWatchHistory.parse(stringPct)
        XCTAssertEqual(parsedStringPct.first?.percentWatched ?? 0,0.425,accuracy:0.001)
    }

    func testMergeRemoteHistoryInsertsAtCapAndEvictsOldest() {
        var data = LibraryData()
        for index in 0..<400 {
            let id = String(format:"v%010d",index)
            data.history.append(Clip(id:id,title:"Video \(index)"))
            data.position[id] = 30
            data.progress[id] = 0.25
        }
        let fresh = RemoteWatchEntry(
            clip:Clip(id:"newvideo123",title:"New from YouTube",length:"10:00"),
            percentWatched:0.6,
            estimatedDurationSeconds:600
        )
        XCTAssertTrue(data.mergeRemoteHistory([fresh]))
        XCTAssertEqual(data.history.count,400)
        XCTAssertEqual(data.history.first?.id,"newvideo123")
        XCTAssertEqual(data.progress["newvideo123"] ?? 0,0.6,accuracy:0.001)
        XCTAssertEqual(data.position["newvideo123"] ?? 0,360,accuracy:0.01)
        XCTAssertNil(data.position["v0000000399"])
        XCTAssertNil(data.progress["v0000000399"])
    }

    func testYouTubeWatchReporterLifecycle() {
        var reporter = YouTubeWatchReporter()
        reporter.begin(videoID:"abcdefghijk",at:0,cpn:"cpn1234567890abc")

        // Below initial flush threshold (5s).
        XCTAssertNil(reporter.sample(currentTime:4,duration:600))

        // First flush fires at 5s.
        let first = reporter.sample(currentTime:5,duration:600)
        XCTAssertEqual(first,YouTubeWatchReport(
            videoID:"abcdefghijk",cpn:"cpn1234567890abc",
            startTime:0,endTime:5,currentTime:5,duration:600,
            state:.playing,isFinal:false
        ))

        // Periodic flush waits 30s after the first report.
        XCTAssertNil(reporter.sample(currentTime:34,duration:600))
        let second = reporter.sample(currentTime:35,duration:600)
        XCTAssertEqual(second?.startTime,5)
        XCTAssertEqual(second?.endTime,35)
        XCTAssertEqual(second?.isFinal,false)

        // Short pause below 1s is skipped; real segment flushes as final.
        XCTAssertNil(reporter.flush(currentTime:35.5,duration:600,state:.paused))
        let paused = reporter.flush(currentTime:42,duration:600,state:.paused)
        XCTAssertEqual(paused?.startTime,35)
        XCTAssertEqual(paused?.endTime,42)
        XCTAssertEqual(paused?.state,.paused)
        XCTAssertEqual(paused?.isFinal,true)

        // Re-anchor after seek starts a fresh segment.
        reporter.anchor(at:120)
        let afterSeek = reporter.flush(currentTime:130,duration:600,state:.paused)
        XCTAssertEqual(afterSeek?.startTime,120)
        XCTAssertEqual(afterSeek?.endTime,130)

        // Completion marks ended at full duration and is idempotent.
        let ended = reporter.flush(currentTime:592,duration:600,state:.paused)
        XCTAssertEqual(ended?.state,.ended)
        XCTAssertEqual(ended?.endTime,600)
        XCTAssertEqual(ended?.isFinal,true)
        XCTAssertNil(reporter.flush(currentTime:600,duration:600,state:.ended))
    }
}
