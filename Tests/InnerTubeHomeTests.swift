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
}
