import XCTest
import MediaPlayer
import UIKit
import SwiftUI
@testable import Tuba

final class TubaTests: XCTestCase {
    func testWatchLayoutAndTimes() {
        for width in [320,390,430] {
            let columns = WatchLayout.columns(.large)
            XCTAssertEqual(columns,5)
            XCTAssertGreaterThanOrEqual((width-32)/columns,44)
        }
        XCTAssertEqual(WatchLayout.columns(.xxxLarge),3)
        XCTAssertEqual(WatchLayout.columns(.accessibility1),2)
        XCTAssertEqual(WatchTime.label(-1),"0:00")
        XCTAssertEqual(WatchTime.label(619.9),"10:19")
        XCTAssertEqual(WatchTime.label(7201),"2:00:01")
    }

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

    func testSignInCallbackAndScope() throws {
        XCTAssertThrowsError(try GoogleAuthorization("bad.apps.googleusercontent.com"))
        let auth = try GoogleAuthorization("1234-test.apps.googleusercontent.com")
        XCTAssertEqual(auth.redirect,"com.googleusercontent.apps.1234-test:/oauth2redirect")
        let launch = try XCTUnwrap(URLComponents(url:auth.startURL(),resolvingAgainstBaseURL:false))
        XCTAssertEqual(launch.host,"accounts.google.com")
        XCTAssertEqual(launch.queryItems?.first { $0.name == "scope" }?.value,GoogleAuthorization.scope)
        XCTAssertEqual(launch.queryItems?.first { $0.name == "code_challenge_method" }?.value,"S256")
        XCTAssertFalse(launch.string?.contains(auth.verifier) ?? true)
        let normal = try XCTUnwrap(URL(string:auth.redirect + "?code=example&state=" + auth.state))
        XCTAssertEqual(try auth.code(from:normal),"example")
        for raw in [auth.redirect+"?code=x&state=bad",auth.redirect+"?error=access_denied&state="+auth.state,
                    "other:/oauth2redirect?code=x&state="+auth.state,normal.absoluteString+"&code=duplicate"] {
            let url = try XCTUnwrap(URL(string:raw))
            XCTAssertThrowsError(try auth.code(from:url))
        }
    }
    func testAccountDestinations() throws {
        let json = #"{"items":[{"id":"subscription","snippet":{"title":"Test","resourceId":{"channelId":"UC_test"}}}],"nextPageToken":"next"}"#
        let page = try JSONDecoder().decode(ChannelPage.self,from:Data(json.utf8))
        XCTAssertEqual(page.items.first?.destination("subscriptions")?.absoluteString,"https://www.youtube.com/channel/UC_test")
        XCTAssertEqual(page.nextPageToken,"next")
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
        <script>var ytInitialPlayerResponse = {"videoDetails":{"videoId":"abcdefghijk","title":"Public video","shortDescription":"Full description"},"playabilityStatus":{"status":"OK"},"streamingData":{"formats":[{"url":"https://cdn.googlevideo.com/video","audioChannels":2,"mimeType":"video/mp4"}],"adaptiveFormats":[{"url":"https://cdn.googlevideo.com/audio","mimeType":"audio/mp4"}]}};</script>
        """#
        let media = try XCTUnwrap(PublicMedia.parse(html,id:id))
        XCTAssertEqual(try media.source(audioOnly:false).url.lastPathComponent,"video")
        XCTAssertEqual(try media.source(audioOnly:true).url.lastPathComponent,"audio")
        XCTAssertEqual(media.description,"Full description")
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
