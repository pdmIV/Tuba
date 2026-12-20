import XCTest
import MediaPlayer
import UIKit
@testable import Tuba

final class TubaTests: XCTestCase {
    @MainActor func testBackgroundArtworkRequest() async throws {
        let image = try XCTUnwrap(UIImage(systemName:"play.fill"))
        let delivered = await Task.detached {
            let artwork = Playback.makeArtwork(image)
            return artwork.image(at:image.size) != nil
        }.value
        XCTAssertTrue(delivered)
    }

    @MainActor func testTapAndHoldPlayback() async throws {
        let p = Playback(library:Library(ephemeral:true))
        defer { p.close() }
        p.speed = 1.25
        p.play(Clip(id:"fixture",title:"Gesture test"))
        for _ in 0..<150 {
            if p.playing && p.duration > 0 { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertTrue(p.playing)
        let before = p.elapsed
        p.skip(10)
        XCTAssertEqual(p.elapsed - before,10,accuracy:1.5)
        XCTAssertTrue(p.beginBoost())
        XCTAssertEqual(p.player.rate,2)
        p.endBoost()
        XCTAssertEqual(p.player.rate,1.25)
        p.pause()
        XCTAssertFalse(p.beginBoost())
        XCTAssertEqual(p.player.rate,0)
    }

    @MainActor func testAccentRoundTrip() {
        for value in [0,Palette.red,0x13DA84,0xFFFFFF] {
            XCTAssertEqual(Palette.encode(Palette.color(value)),value)
        }
    }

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
    func testPublicFormats() throws {
        let id = "abcdefghijk"
        let html = #"""
        <script>var ytInitialPlayerResponse = {"videoDetails":{"videoId":"abcdefghijk","title":"Public video"},"playabilityStatus":{"status":"OK"},"streamingData":{"formats":[{"url":"https://cdn.googlevideo.com/video","audioChannels":2,"mimeType":"video/mp4"}],"adaptiveFormats":[{"url":"https://cdn.googlevideo.com/audio","mimeType":"audio/mp4"}]}};</script>
        """#
        let media = try XCTUnwrap(PublicMedia.parse(html,id:id))
        XCTAssertEqual(try media.source(audioOnly:false).url.lastPathComponent,"video")
        XCTAssertEqual(try media.source(audioOnly:true).url.lastPathComponent,"audio")
        XCTAssertNil(PublicMedia.parse(html,id:"zzzzzzzzzzz"))
        let invalid = html.replacingOccurrences(of:"cdn.googlevideo.com",with:"cdn.googlevideo.com.example.org")
        XCTAssertThrowsError(try PublicMedia.parse(invalid,id:id)?.source(audioOnly:false))
        let restricted = html.replacingOccurrences(of:"OK",with:"LOGIN_REQUIRED")
        XCTAssertThrowsError(try PublicMedia.parse(restricted,id:id)?.source(audioOnly:false))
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
