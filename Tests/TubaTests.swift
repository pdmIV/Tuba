import XCTest
@testable import Tuba

final class TubaTests: XCTestCase {
    func testURLs() {
        XCTAssertEqual(VideoLink("https://youtu.be/abcDEF-123_?t=1h3m4s")?.time, 3784)
        XCTAssertEqual(VideoLink("m.youtube.com/watch?v=abcDEF-123_&start=38")?.time, 38)
        XCTAssertEqual(VideoLink("https://youtube.com/shorts/abcDEF-123_#t=20")?.clip.short, true)
        XCTAssertNil(VideoLink("https://youtube.com.example.com/watch?v=abcDEF-123_"))
        XCTAssertNil(VideoLink("https://youtu.be/abcDEF-123_!"))
        XCTAssertNil(VideoLink("https://youtu.be/abcDEF-123_/more"))
        XCTAssertNil(VideoLink.seconds("3m2h"))
        XCTAssertNil(VideoLink.seconds("-10"))
    }
    func testAdFilterAndPage() throws {
        let source = #"""
        <script>var ytInitialData = {"items":[
          {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"runs":[{"text":"First"}]}}},
          {"adSlotRenderer":{"videoRenderer":{"videoId":"bbbbbbbbbbb","title":"Paid"}}},
          {"promotedVideoRenderer":{"videoRenderer":{"videoId":"ccccccccccc","title":"Promoted"}}},
          {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Duplicate"}},
          {"lockupViewModel":{"contentId":"ddddddddddd","metadata":{"lockupMetadataViewModel":{"title":{"content":"Music 🎵"}}}}},
          {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"more"}}}}
        ]};</script>
        """#
        let page = try FeedParser.initial(source)
        XCTAssertEqual(page.clips.map(\.title), ["First","Music 🎵"])
        XCTAssertEqual(page.token, "more")
        XCTAssertThrowsError(try FeedParser.initial("<html>Unavailable</html>"))
    }
    func testSponsorBounds() {
        let range = SponsorRange(segment:[2,10],category:"sponsor",actionType:"skip")
        XCTAssertFalse(range.contains(0,duration:100))
        XCTAssertTrue(range.contains(2,duration:100))
        XCTAssertFalse(range.contains(10,duration:100))
        XCTAssertFalse(range.contains(5,duration:9))
        XCTAssertFalse(SponsorRange(segment:[],category:"sponsor",actionType:"skip").contains(4,duration:50))
    }
    func testProgress() throws {
        let clip = Clip(id: "abcDEF-123_", title: "First")
        var data = LibraryData()
        data.remember(clip, at: 55, duration: 100)
        XCTAssertEqual(data.position[clip.id], 55)
        data.remember(clip, at: 99, duration: 100)
        XCTAssertNil(data.position[clip.id])
        XCTAssertEqual(data.history.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(data)).history, [clip])
    }
}
