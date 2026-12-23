import XCTest
@testable import Tuba

final class InnerTubeHomeTests: XCTestCase {
    func testModeScopeAndHybridOrder() {
        XCTAssertEqual(HomeMode.active(.hybrid,feed:.home,connected:true,paused:false),.hybrid)
        XCTAssertNil(HomeMode.active(.hybrid,feed:.home,connected:false,paused:false))
        XCTAssertNil(HomeMode.active(.youtube,feed:.home,connected:true,paused:true))
        XCTAssertNil(HomeMode.active(.youtube,feed:.explore,connected:true,paused:false))
        XCTAssertNil(HomeMode.active(.youtube,feed:.shorts,connected:true,paused:false))
        XCTAssertFalse(HomeMode.flow.usesYouTube)
        let clips = (0..<5).map { Clip(id:String($0),title:"Test") }
        let blended = HomeMode.blend(youtube:clips,local:[clips[3],clips[0],clips[2],clips[1]])
        XCTAssertEqual(blended.map(\.id),["0","3","2","1"])
    }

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
    }
}
