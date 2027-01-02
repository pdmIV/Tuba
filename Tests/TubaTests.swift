import XCTest
import MediaPlayer
import AVFoundation
import UIKit
import SwiftUI
@testable import Tuba

final class TubaTests: XCTestCase {
    func testScrubSheets() throws {
        let id = "abcdefghijk"
        let base = "https://i.ytimg.com/sb/abcdefghijk/storyboard3_L$L/$N.jpg?sqp=a%2Bb"
        let spec = base + "|48#27#100#10#10#0#default#rs$low|80#45#205#10#10#2000#M$M#rs$high"
        let payload:ObjectMap = ["videoDetails":["videoId":id],"playabilityStatus":["status":"OK"],
                                 "storyboards":["playerStoryboardSpecRenderer":["spec":spec]]]
        let sheets = try XCTUnwrap(PublicMedia.parse(payload:payload,id:id)?.previewSheets)
        XCTAssertEqual(sheets.count,2)
        let overview = try XCTUnwrap(sheets.first)
        XCTAssertEqual(overview.index(at:205,duration:410),50)
        XCTAssertEqual(overview.index(at:410,duration:410),99)
        let detail = try XCTUnwrap(sheets.last)
        XCTAssertEqual(detail.pages,3)
        XCTAssertEqual(detail.index(at:200,duration:410),100)
        XCTAssertEqual(detail.url(1)?.absoluteString,"https://i.ytimg.com/sb/abcdefghijk/storyboard3_L1/M1.jpg?sqp=a%2Bb&sigh=rs$high")
        XCTAssertNil(detail.url(3))
        XCTAssertTrue(ScrubSheet.parse(spec,id:"zzzzzzzzzzz").isEmpty)
        XCTAssertTrue(ScrubSheet.parse(spec.replacingOccurrences(of:"i.ytimg.com",with:"example.org"),id:id).isEmpty)
        XCTAssertTrue(ScrubSheet.parse(base+"|80#45#100#0#10#2000#M$M#sig",id:id).isEmpty)
    }

    func testChapterSources() throws {
        let chapters = Chapter.fromDescription("0:00 Intro\n01:05 – Setup\n1:02:03 Results (final)")
        XCTAssertEqual(chapters.map(\.id),[0,65,3723])
        XCTAssertEqual(chapters.map(\.title),["Intro","Setup","Results (final)"])
        XCTAssertTrue(Chapter.fromDescription("0:00 Intro\n0:78 Invalid\n1:00 End").isEmpty)
        XCTAssertTrue(Chapter.fromDescription("See 0:00\n0:05 One\n0:10 Two\n1:00 End").isEmpty)
        let root:ObjectMap = ["chapterRenderer":["timeRangeStartMillis":"12000","title":["simpleText":"Setup"]] as ObjectMap]
        let page = try FeedParser.parse(root:root)
        XCTAssertEqual(page.chapters.first?.id,12)
        XCTAssertEqual(page.chapters.first?.title,"Setup")
    }

    func testChapterScrubbing() {
        let chapters = [0,30,30,60,100].map { Chapter(id:$0,title:"Start \($0)") }
        let timeline = ChapterTimeline(chapters,duration:100)
        XCTAssertEqual(timeline.chapters.map(\.id),[0,30,60])
        XCTAssertEqual(timeline.title(at:29.99),"Start 0")
        XCTAssertEqual(timeline.title(at:30),"Start 30")
        XCTAssertEqual(timeline.target(at:56,width:200,holding:nil).time,30)
        XCTAssertNil(timeline.target(at:66,width:200,holding:nil).snap)
        XCTAssertEqual(timeline.target(at:66,width:200,holding:30).snap,30)
        XCTAssertNil(timeline.target(at:68,width:200,holding:30).snap)
        XCTAssertEqual(timeline.target(at:200,width:200,holding:60).time,100)
        let close = ChapterTimeline([Chapter(id:30,title:"A"),Chapter(id:32,title:"B")],duration:100)
        XCTAssertNil(close.title(at:0))
        XCTAssertNil(close.target(at:62,width:200,holding:30).snap)
        let empty = ChapterTimeline([],duration:100)
        XCTAssertEqual(empty.target(at:50,width:200,holding:nil).time,25)
    }

    func testScrollFeedbackRequiresDragDistanceAndCooldown() {
        let scroll = ScrollTicks()
        XCTAssertFalse(scroll.shouldTick(at:300,now:0))
        scroll.setDragAnchor(0)
        XCTAssertFalse(scroll.shouldTick(at:79,now:0))
        XCTAssertTrue(scroll.shouldTick(at:80,now:0))
        XCTAssertFalse(scroll.shouldTick(at:320,now:0.05))
        XCTAssertTrue(scroll.shouldTick(at:330,now:0.15))
        scroll.setDragAnchor(nil)
        XCTAssertFalse(scroll.shouldTick(at:500,now:1))
    }

    func testShelfFeedbackOncePerDragWithoutMomentum() {
        let ticks = ScrollTicks()
        ticks.setDragAnchor(100)
        XCTAssertFalse(ticks.shouldTick(at:120,now:0,horizontal:true))
        XCTAssertTrue(ticks.shouldTick(at:124,now:0.1,horizontal:true))
        XCTAssertFalse(ticks.shouldTick(at:200,now:0.3,horizontal:true))
        ticks.setDragAnchor(200)
        XCTAssertTrue(ticks.shouldTick(at:150,now:0.5,horizontal:true))
    }

    func testWatchLayoutAndTimes() {
        for width in [320,390,430] {
            let columns = WatchLayout.columns(.large)
            XCTAssertEqual(columns,6)
            XCTAssertGreaterThanOrEqual((width-32)/columns,44)
        }
        XCTAssertEqual(WatchLayout.columns(.xxxLarge),3)
        XCTAssertEqual(WatchLayout.columns(.accessibility1),2)
        XCTAssertEqual(WatchTime.label(-1),"0:00")
        XCTAssertEqual(WatchTime.label(619.9),"10:19")
        XCTAssertEqual(WatchTime.label(7201),"2:00:01")
        XCTAssertEqual(WatchTime.position(at:75,width:300,duration:120),30)
        XCTAssertEqual(WatchTime.position(at:-5,width:300,duration:120),0)
        XCTAssertEqual(WatchTime.position(at:400,width:300,duration:120),120)
    }

    @MainActor func testBackgroundArtworkRequest() async throws {
        let image = try XCTUnwrap(UIImage(systemName:"play.fill"))
        let delivered = await Task.detached {
            let artwork = Playback.makeArtwork(image)
            return artwork.image(at:image.size) != nil
        }.value
        XCTAssertTrue(delivered)
    }

    #if DEBUG && targetEnvironment(simulator)
    // The local H.264 fixture is generated on demand. Loading can finish
    // before AVPlayer has published the duration and started its clock.
    @MainActor private func waitForFixture(_ playback:Playback) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(45)
        while clock.now < deadline {
            if let error = playback.error { throw FixtureFailure.startup(error) }
            if playback.player.currentItem?.status == .readyToPlay,
               playback.duration > 20,playback.playing,playback.player.timeControlStatus == .playing { return }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw FixtureFailure.startup("Timed out waiting for playback, duration \(playback.duration), loading \(playback.loading)")
    }

    private enum FixtureFailure:Error { case startup(String), seekTimeout(Double) }

    @MainActor private func waitForSeek(_ playback:Playback) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while let target = playback.seekTarget {
            guard clock.now < deadline else { throw FixtureFailure.seekTimeout(target) }
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertNil(playback.seekTarget)
        XCTAssertFalse(playback.seekFailed)
    }

    @MainActor func testPreviewTransferSurvivesCardRemoval() async throws {
        guard ResourcePolicy.shared.allowSpeculativeMedia else { throw XCTSkip("Previews disabled") }
        let card = HomePreview()
        defer { card.stop() }
        card.show(Clip(id:"fixture",title:"Preview"))
        let deadline = ContinuousClock.now + .seconds(45)
        while card.player == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(20))
        }
        let player = try XCTUnwrap(card.player)
        let item = try XCTUnwrap(player.currentItem)
        let layer = card.output.layer
        XCTAssertNil(card.take(for:"other"))
        let handoff = try XCTUnwrap(card.take(for:"fixture"))
        card.stop()
        XCTAssertNil(card.player)
        XCTAssertTrue(handoff.player === player)
        XCTAssertTrue(handoff.player.currentItem === item)
        XCTAssertTrue(handoff.output.layer === layer)
        XCTAssertTrue(layer.player === player)
        XCTAssertNil(card.take(for:"fixture"))
    }

    @MainActor func testSeekSpeedAndForegroundClock() async throws {
        let p = Playback(library:Library(ephemeral:true))
        defer { p.close() }
        p.play(Clip(id:"fixture",title:"Clock test"),at:5,show:false)
        try await waitForFixture(p)
        XCTAssertGreaterThanOrEqual(p.player.currentTime().seconds,4.9)
        p.seek(8)
        p.seek(14)
        p.speed = 1.5
        XCTAssertTrue(p.wantsPlayback)
        XCTAssertEqual(p.player.rate,0)
        p.pause()
        try await waitForSeek(p)
        XCTAssertEqual(p.player.currentTime().seconds,14,accuracy:0.1)
        XCTAssertEqual(p.player.rate,0)
        p.enteredBackground()
        p.returnedToForeground()
        XCTAssertNil(p.seekTarget)
        p.resume()
        try await waitForFixture(p)
        XCTAssertEqual(p.player.rate,1.5)
        p.enteredBackground()
        p.elapsed = 3 // a stale UI tick must never rewind the actual timeline
        p.returnedToForeground()
        XCTAssertGreaterThan(try XCTUnwrap(p.seekTarget),13)
        try await waitForSeek(p)
        try await waitForFixture(p)
        p.speed = 1.25
        try await waitForSeek(p)
        try await waitForFixture(p)
        XCTAssertEqual(p.player.rate,1.25)
        XCTAssertGreaterThan(p.player.currentTime().seconds,13)
        XCTAssertTrue(p.resyncVideo())
        p.close()
        await Task.yield()
        XCTAssertNil(p.player.currentItem)
        XCTAssertFalse(p.wantsPlayback)
    }

    @MainActor func testTapAndHoldPlayback() async throws {
        let p = Playback(library:Library(ephemeral:true))
        defer { p.close() }
        p.speed = 1.25
        p.play(Clip(id:"fixture",title:"Gesture test"))
        try await waitForFixture(p)
        XCTAssertTrue(p.playing)
        let before = p.player.currentTime().seconds
        p.skip(10)
        XCTAssertEqual(try XCTUnwrap(p.seekTarget),before + 10,accuracy:1.5)
        XCTAssertFalse(p.beginBoost())
        try await waitForSeek(p)
        try await waitForFixture(p)
        XCTAssertEqual(p.elapsed - before,10,accuracy:1.5)
        XCTAssertTrue(p.beginBoost())
        XCTAssertEqual(p.player.rate,2)
        p.endBoost()
        XCTAssertEqual(p.player.rate,1.25)
        p.pause()
        XCTAssertFalse(p.beginBoost())
        XCTAssertEqual(p.player.rate,0)
    }
    #endif

    @MainActor func testAccentRoundTrip() {
        for value in [0,Palette.red,0x13DA84,0xFFFFFF] {
            XCTAssertEqual(Palette.encode(Palette.color(value)),value)
        }
        XCTAssertTrue(Palette.isLight(0xF5EFE6))
        XCTAssertFalse(Palette.isLight(0x0B132B))
        XCTAssertEqual(Palette.contrastingTextRGB(for:0xFFFFFF),0x000000)
        XCTAssertEqual(Palette.contrastingTextRGB(for:0x000000),0xFFFFFF)
        XCTAssertNil(Palette.effectiveBackgroundRGB(theme:"Dark",backgroundRGB:Palette.unset))
        XCTAssertEqual(Palette.effectiveBackgroundRGB(theme:"OLED Black",backgroundRGB:Palette.unset),0x000000)
        XCTAssertEqual(Palette.effectiveBackgroundRGB(theme:"Dark",backgroundRGB:0x0B132B),0x0B132B)
        XCTAssertNil(Palette.effectiveSurfaceRGB(theme:"Dark",backgroundRGB:Palette.unset,surfaceRGB:Palette.unset))
        XCTAssertEqual(Palette.effectiveSurfaceRGB(theme:"OLED Black",backgroundRGB:Palette.unset,surfaceRGB:Palette.unset),0x000000)
        XCTAssertEqual(Palette.effectiveSurfaceRGB(theme:"Dark",backgroundRGB:0x0B132B,surfaceRGB:0x1C2541),0x1C2541)
        XCTAssertGreaterThan(Palette.luminance(Palette.derivedSurfaceRGB(for:0x0B132B)),Palette.luminance(0x0B132B))
        XCTAssertLessThan(Palette.luminance(Palette.derivedSurfaceRGB(for:0xF5EFE6)),Palette.luminance(0xF5EFE6))
        XCTAssertEqual(Palette.preferredScheme(theme:"Dark",backgroundRGB:0xF5EFE6),.light)
        XCTAssertEqual(Palette.preferredScheme(theme:"Light",backgroundRGB:0x0B132B),.dark)
        XCTAssertNil(Palette.preferredScheme(theme:"System",backgroundRGB:Palette.unset))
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
    func testStartupBufferRequiresContiguousPlaybackTime() {
        XCTAssertFalse(Playback.hasStartupBuffer([],at:0,speed:1,preview:true))
        XCTAssertFalse(Playback.hasStartupBuffer([0...1,2...12],at:0,speed:1,preview:false))
        XCTAssertFalse(Playback.hasStartupBuffer([0...10],at:8,speed:2,preview:false))
        XCTAssertTrue(Playback.hasStartupBuffer([0...10],at:8,speed:2,preview:true))
        XCTAssertTrue(Playback.hasStartupBuffer([0...10],at:6,speed:2,preview:false))
        XCTAssertFalse(Playback.hasStartupBuffer([0...10],at:.nan,speed:1,preview:true))
    }

    func testOpeningReusesInFlightPreviewSource() async throws {
        let url = try XCTUnwrap(URL(string:"https://cdn.googlevideo.com/master.m3u8"))
        let source = MediaSource(url:url,title:nil,label:"HLS",adaptive:true)
        let pending = Task<MediaSource,Error> { source }
        let page = Task<Page?,Never> { nil }
        let opened = try await MediaSource.opening(Clip(id:"abcdefghijk",title:"Sample"),page:page,pending:pending)
        XCTAssertEqual(opened.url,url)
    }

    func testWatchCandidateRequiresMatchingPlayableAdaptiveVideo() throws {
        let url = try XCTUnwrap(URL(string:"https://cdn.googlevideo.com/master.m3u8"))
        var media = PublicMedia(id:"abcdefghijk",status:"OK",title:"Sample")
        media.combined = url
        XCTAssertNil(MediaSource.watchCandidate(media,for:media.id))
        media.manifest = url
        XCTAssertEqual(MediaSource.watchCandidate(media,for:media.id)?.url,url)
        XCTAssertNil(MediaSource.watchCandidate(media,for:"anotherClip"))
        media.live = true
        XCTAssertNil(MediaSource.watchCandidate(media,for:media.id))
        let denied = PublicMedia(id:media.id,status:"ERROR",title:nil,manifest:url)
        XCTAssertNil(MediaSource.watchCandidate(denied,for:media.id))
    }

    func testRecentStreamsExpireAndNeverCacheLiveOrUnpreparedSources() throws {
        var cache = RecentStreams()
        let url = try XCTUnwrap(URL(string:"https://cdn.googlevideo.com/master.m3u8"))
        var source = MediaSource(url:url,title:nil,label:"HLS",adaptive:true)
        cache.remember(source,id:"native",now:0)
        XCTAssertNil(cache.take("native",now:1))
        source.master = AudioPriorityMaster(Data())
        source.live = true
        cache.remember(source,id:"live",now:1)
        XCTAssertNil(cache.take("live",now:2))
        source.live = false
        for id in ["a","b","c","d"] { cache.remember(source,id:id,now:3) }
        XCTAssertNil(cache.take("a",now:4))
        XCTAssertEqual(cache.take("b",now:62)?.url,url)
        XCTAssertNil(cache.take("b",now:62))
        XCTAssertNil(cache.take("c",now:63))
    }

    func testAudioPriorityKeepsLowResolutionVideoAndSignedURLs() throws {
        let index = #"""
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="lo",LANGUAGE="en",NAME="English, original",DEFAULT=YES,CHANNELS="2",URI="https://cdn.googlevideo.com/itag/233/low.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="hi",LANGUAGE="en",NAME="English, original",DEFAULT=YES,CHANNELS="2",URI="https://cdn.googlevideo.com/high.m3u8?itag=234&sig=a%2Bb"
        #EXT-X-STREAM-INF:BANDWIDTH=400000,AVERAGE-BANDWIDTH=300000,RESOLUTION=426x240,CODECS="avc1.42E01E,mp4a.40.5",AUDIO="lo"
        https://cdn.googlevideo.com/240.m3u8?sig=x%2By
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="hi"
        https://cdn.googlevideo.com/1080.m3u8
        """#
        let result = try XCTUnwrap(AudioPriorityMaster.rewrite(index))
        XCTAssertTrue(result.contains(#"BANDWIDTH=496000,AVERAGE-BANDWIDTH=396000,RESOLUTION=426x240,CODECS="avc1.42E01E,mp4a.40.2",AUDIO="hi""#))
        XCTAssertTrue(result.contains("BANDWIDTH=3000000"))
        XCTAssertTrue(result.contains("240.m3u8?sig=x%2By"))
        XCTAssertTrue(result.contains("high.m3u8?itag=234&sig=a%2Bb"))
        XCTAssertNil(AudioPriorityMaster.rewrite(result))
        XCTAssertEqual(AudioPriorityMaster.rewrite(result,keepValidatedOriginal:true),result)
        let relative = result.replacingOccurrences(of:"https://cdn.googlevideo.com/240.m3u8",with:"240.m3u8")
        XCTAssertNil(AudioPriorityMaster.rewrite(relative,keepValidatedOriginal:true))
        for (before,after) in [
            (#"GROUP-ID="hi",LANGUAGE="en""#,#"GROUP-ID="hi",LANGUAGE="es""#),
            (#"GROUP-ID="hi""#,#"GROUP-ID="hi",CHARACTERISTICS="public.accessibility.describes-video""#),
            ("itag=234","itag=999"),
            ("https://cdn.googlevideo.com/240.m3u8","240.m3u8"),
            ("#EXTM3U","#EXTM3U\n#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES")
        ] {
            XCTAssertNil(AudioPriorityMaster.rewrite(index.replacingOccurrences(of:before,with:after)))
        }
    }

    func testAudioOnlyNeverFallsBackToVideo() throws {
        let url = try XCTUnwrap(URL(string:"https://cdn.googlevideo.com/v.m3u8"))
        var media = PublicMedia(id:"abcdefghijk",status:"OK",title:"Sample",manifest:url)
        media.combined = url
        XCTAssertThrowsError(try media.source(audioOnly:true))
        XCTAssertTrue(try media.source(audioOnly:false).adaptive)
        media.live = true
        XCTAssertThrowsError(try media.source(audioOnly:true))
    }

    func testAudioRenditionMatchesLanguageAndQuality() {
        let manifest = #"""
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="en",NAME="English",URI="https://cdn.googlevideo.com/itag/233/low"
        #EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="es",NAME="Spanish",URI="https://cdn.googlevideo.com/itag/234/spanish"
        #EXT-X-MEDIA:TYPE=AUDIO,LANGUAGE="en",NAME="English",URI="https://cdn.googlevideo.com/itag/234/high"
        """#
        let index = AudioPriorityMaster(Data(manifest.utf8))
        XCTAssertEqual(index.audioPlaylist(preferred:"en")?.lastPathComponent,"high")
        XCTAssertEqual(index.audioPlaylist(preferred:"es")?.lastPathComponent,"spanish")
        let bad = manifest.replacingOccurrences(of:"cdn.googlevideo.com",with:"cdn.googlevideo.com.example.org")
        XCTAssertNil(AudioPriorityMaster(Data(bad.utf8)).audioPlaylist(preferred:"en"))
    }

    func testMinimizeRequiresDeliberateDownwardTravel() {
        XCTAssertFalse(MinimizeDrag.commits(distance:25,velocity:1800,height:220))
        XCTAssertFalse(MinimizeDrag.commits(distance:70,velocity:0,height:220))
        XCTAssertTrue(MinimizeDrag.commits(distance:70,velocity:500,height:220))
        XCTAssertTrue(MinimizeDrag.commits(distance:160,velocity:0,height:850))
        XCTAssertFalse(MinimizeDrag.commits(distance:160,velocity:-500,height:850))
    }

    func testAudioOnlyPrefersHigherBitrateWithinLanguage() throws {
        let html = #"""
        <script>var ytInitialPlayerResponse = {"videoDetails":{"videoId":"abcdefghijk","title":"Video"},"playabilityStatus":{"status":"OK"},"streamingData":{"adaptiveFormats":[{"url":"https://cdn.googlevideo.com/low","mimeType":"audio/mp4","bitrate":48000},{"url":"https://cdn.googlevideo.com/high","mimeType":"audio/mp4","averageBitrate":128000}]}};</script>
        """#
        let media = try XCTUnwrap(PublicMedia.parse(html,id:"abcdefghijk"))
        XCTAssertEqual(try media.source(audioOnly:true).url.lastPathComponent,"high")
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

        let botCheckHTML = #"""
        <script>var ytInitialPlayerResponse = {"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you're not a bot"}};</script>
        """#
        let botMedia = try XCTUnwrap(PublicMedia.parse(botCheckHTML,id:id))
        XCTAssertEqual(botMedia.reason,"Sign in to confirm you're not a bot")
        do {
            _ = try botMedia.source(audioOnly:false)
            XCTFail("Expected unavailable error")
        } catch let error as PlaybackError {
            XCTAssertTrue(error.errorDescription?.contains("not a bot") == true)
        }

        let processingHTML = #"""
        <script>var ytInitialPlayerResponse = {"playabilityStatus":{"status":"UNPLAYABLE","messages":["This video is still processing."]}};</script>
        """#
        let processingMedia = try XCTUnwrap(PublicMedia.parse(processingHTML,id:id))
        XCTAssertEqual(processingMedia.reason,"This video is still processing.")
        XCTAssertEqual(PlaybackError.unavailable("LOGIN_REQUIRED").errorDescription,"YouTube requires sign-in for this request.")
    }

    func testHomePreviewResolveStartOffset() {
        XCTAssertNil(HomePreview.resolveStartOffset(previewTime:nil,savedPosition:nil))
        XCTAssertNil(HomePreview.resolveStartOffset(previewTime:0.4,savedPosition:0))
        XCTAssertEqual(HomePreview.resolveStartOffset(previewTime:12.5,savedPosition:nil),12.5)
        XCTAssertEqual(HomePreview.resolveStartOffset(previewTime:nil,savedPosition:45),45)
        XCTAssertEqual(HomePreview.resolveStartOffset(previewTime:4,savedPosition:300),300)
        XCTAssertEqual(HomePreview.resolveStartOffset(previewTime:45,savedPosition:20),45)
        XCTAssertNil(HomePreview.resolveStartOffset(previewTime:.nan,savedPosition:-1))
    }

    func testLiveBroadcastAndReplay() throws {
        let feed = #"{"items":[{"videoRenderer":{"videoId":"abcdefghijk","title":"On air","badges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_LIVE_NOW"}}]}},{"lockupViewModel":{"contentId":"12345678901","metadata":{"lockupMetadataViewModel":{"title":"Also live"}},"image":{"thumbnailBadgeViewModel":{"text":"LIVE"}}}},{"videoRenderer":{"videoId":"aaaaaaaaaaa","title":"Replay","lengthText":"5:00"}}]}"#
        let clips = try FeedParser.parse(Data(feed.utf8)).clips
        XCTAssertEqual(clips.map(\.live),[true,true,nil])
        XCTAssertEqual(clips.map(\.short),[false,false,false])

        let page = #"""
        <script>ytInitialPlayerResponse = {"videoDetails":{"videoId":"abcdefghijk","title":"On air","isLiveContent":true},"playabilityStatus":{"status":"OK"},"microformat":{"playerMicroformatRenderer":{"liveBroadcastDetails":{"isLiveNow":true}}},"streamingData":{"hlsManifestUrl":"https://live.googlevideo.com/live.m3u8"}};</script>
        """#
        let live = try XCTUnwrap(PublicMedia.parse(page,id:"abcdefghijk"))
        let source = try live.source(audioOnly:false)
        XCTAssertEqual(source.live,true)
        XCTAssertTrue(source.adaptive)
        let replay = try XCTUnwrap(PublicMedia.parse(page.replacingOccurrences(of:"\"isLiveNow\":true",with:"\"isLiveNow\":false"),id:"abcdefghijk"))
        XCTAssertEqual(try replay.source(audioOnly:false).live,false)

        var library = LibraryData()
        let broadcast = try XCTUnwrap(clips.first)
        library.remember(broadcast,at:120,duration:0)
        XCTAssertTrue(library.seen(broadcast.id))
        XCTAssertNil(library.position[broadcast.id])
        XCTAssertNil(library.progress[broadcast.id])
    }

    func testHistoryImportAndBadges() throws {
        let data = Data("""
        [{"title":"Watched Older","titleUrl":"https://www.youtube.com/watch?v=abcdefghijk","time":"2026-01-01T12:13:00Z"},
         {"title":"Watched Newer","titleUrl":"https://www.youtube.com/watch?v=abcdefghijk","time":"2026-02-01T12:13:00.105Z","subtitles":[{"name":"Test Channel"}]},
         null,
         {"titleUrl":42,"time":"2026-01-10T12:13:00Z"},
         {"titleUrl":"https://www.youtube.com/shorts/aaaaaaaaaaa","time":"2026-01-10T12:13:00Z","subtitles":{}},
         {"titleUrl":"https://example.com/watch?v=nononononon","time":"2026-03-02T11:15:05Z"}]
        """.utf8)
        let rows = try Takeout.parse(data)
        XCTAssertEqual(rows.count,2)
        XCTAssertEqual(rows.first?.clip.title,"Newer")
        XCTAssertEqual(rows.first?.clip.channel,"Test Channel")
        XCTAssertEqual(rows.last?.clip.short,true)
        XCTAssertThrowsError(try Takeout.parse(Data("[]".utf8)))
        XCTAssertThrowsError(try Takeout.parse(Data("{}".utf8)))
        var local = LibraryData()
        local.history = [rows[0].clip]
        XCTAssertTrue(local.seen("abcdefghijk"))
        XCTAssertFalse(local.seen("aaaaaaaaaaa"))
        for n in 0..<410 { local.remember(Clip(id:String(n),title:"Video"),at:2,duration:30) }
        XCTAssertEqual(local.history.count,400)
        XCTAssertTrue(local.seen("abcdefghijk"))
    }

    func testTakeoutRoundTripBadgeAndRecommendationExclusions() throws {
        let json = Data("""
        [{"titleUrl":"https://www.youtube.com/watch?v=abcdefghijk&list=foo","time":"2026-04-13T20:04:03.123Z"},
         {"titleUrl":"https://www.youtube.com/shorts/12345678901","time":"2026-04-12T20:04:03Z"},
         {"titleUrl":"https://youtu.be/abcdefghijk","time":"2026-01-01T20:04:03Z"}]
        """.utf8)
        let directory = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let source = directory.appending(path:"watch-history.json")
        let target = directory.appending(path:"snapshot.json")
        try json.write(to:source)
        try Takeout.store(Takeout.read(source),target:target)
        let restored = try JSONDecoder().decode([WatchRecord].self,from:Data(contentsOf:target))
        XCTAssertEqual(restored.map(\.id),["abcdefghijk","12345678901"])
        var library = LibraryData()
        library.markSeen("local")
        let index = WatchIndex(library,imported:Set(restored.map(\.id)))
        let clips = [Clip(id:"abcdefghijk",title:"Renamed",short:true),
                     Clip(id:"12345678901",title:"Watch URL"),
                     Clip(id:"local",title:"Played in Tuba"),
                     Clip(id:"never",title:"Not watched")]
        for clip in clips.dropLast() {
            XCTAssertFalse(index.showsNew(clip,paused:false))
            XCTAssertFalse(index.allows(clip.id,personal:true))
            XCTAssertTrue(index.allows(clip.id,personal:false))
        }
        XCTAssertTrue(index.showsNew(clips[3],paused:false))
        XCTAssertFalse(index.showsNew(clips[3],paused:true))
        XCTAssertEqual(PersonalFeed.rank(clips,watched:index,hidden:[]),[clips[3]])
        let eligible = clips.filter { index.allows($0.id,personal:true) }
        XCTAssertEqual(FlowState().home.rank(eligible,watched:[],subscribed:[]),[clips[3]])
        XCTAssertFalse(library.seen("abcdefghijk"))
    }

    func testRefreshKeepsRowsAndContinuationUntilReplacement() {
        let first = Clip(id:"first",title:"Original")
        let next = Clip(id:"next",title:"Replacement")
        let channel = FeedChannel(id:"UC1",title:"Source")
        var current = FeedWindow(page:Page(clips:[first],token:"cursor"),channels:[channel])
        XCTAssertFalse(current.commit(FeedWindow(),more:false,hasVisibleRows:true))
        XCTAssertEqual(current.page.clips,[first])
        XCTAssertEqual(current.page.token,"cursor")
        XCTAssertEqual(current.channels,[channel])
        let batch = FeedWindow(page:Page(clips:[first,next],token:"cursor"))
        XCTAssertTrue(current.commit(batch,more:true,hasVisibleRows:true))
        XCTAssertEqual(current.page.clips,[first,next])
        XCTAssertNil(current.page.token)
        XCTAssertTrue(current.commit(FeedWindow(page:Page(clips:[next])),more:false,hasVisibleRows:true))
        XCTAssertEqual(current.page.clips,[next])
        XCTAssertTrue(current.channels.isEmpty)
    }

    func testFeedFlickCanFinishBeforeFirstGeometryUpdate() {
        let scroll = HomeScroll()
        XCTAssertEqual(scroll.position(y:0,travel:2000),true)
        XCTAssertNil(scroll.drag(x:1,y:-14))
        XCTAssertNil(scroll.drag(x:1,y:-14,projected:-180))
        scroll.resetDrag()
        XCTAssertEqual(scroll.position(y:40,travel:2000),false)
        XCTAssertNil(scroll.position(y:100,travel:2000))
        XCTAssertEqual(scroll.drag(x:0,y:9,projected:140),true)
    }

    func testFeedReversesDuringSameDragWithoutFollowingLayoutChanges() {
        let scroll = HomeScroll()
        XCTAssertNil(scroll.position(y:300,travel:2000))
        XCTAssertNil(scroll.drag(x:1,y:-18))
        XCTAssertEqual(scroll.drag(x:1,y:-28),false)
        XCTAssertNil(scroll.position(y:245,travel:1920))
        XCTAssertNil(scroll.drag(x:2,y:-50))
        XCTAssertNil(scroll.drag(x:2,y:-42))
        XCTAssertEqual(scroll.drag(x:2,y:-38),true)
        XCTAssertNil(scroll.position(y:325,travel:2000))
        XCTAssertEqual(scroll.drag(x:0,y:-66),false)
        scroll.resetDrag()
        XCTAssertNil(scroll.position(y:1920,travel:1920))
        XCTAssertNil(scroll.position(y:1850,travel:1920))
        XCTAssertEqual(scroll.position(y:0,travel:2000),true)
    }

    func testFeedCancelledFlickCannotHideOnLaterLayoutChange() {
        let scroll = HomeScroll()
        XCTAssertEqual(scroll.position(y:0,travel:1000),true)
        XCTAssertNil(scroll.drag(x:0,y:0))
        XCTAssertNil(scroll.drag(x:0,y:-31))
        scroll.resetDrag()
        scroll.settled()
        XCTAssertNil(scroll.position(y:50,travel:900))
        XCTAssertEqual(scroll.drag(x:0,y:-30),false)
        scroll.resetDrag()
        XCTAssertEqual(scroll.drag(x:0,y:15),true)
    }

    func testFeedIgnoresHorizontalShelvesAndShortContent() {
        let scroll = HomeScroll()
        XCTAssertNil(scroll.position(y:80,travel:500))
        XCTAssertNil(scroll.drag(x:16,y:-3))
        XCTAssertNil(scroll.drag(x:110,y:-60,projected:-160))
        scroll.resetDrag()
        XCTAssertNil(scroll.position(y:25,travel:35))
        XCTAssertNil(scroll.drag(x:0,y:-60))
        scroll.reset()
        XCTAssertNil(scroll.position(y:500,travel:500))
        XCTAssertEqual(scroll.drag(x:1,y:13),true)
    }

    func testShortsDragAndFlick() {
        XCTAssertEqual(ReelSwipe.step(x:1,y:-56,projected:-60,height:900),1)
        XCTAssertEqual(ReelSwipe.step(x:1,y:18,projected:115,height:900),-1)
        XCTAssertEqual(ReelSwipe.step(x:1,y:18,projected:-115,height:900),0)
        XCTAssertEqual(ReelSwipe.step(x:50,y:30,projected:150,height:900),0)
        XCTAssertEqual(ReelSwipe.step(x:0,y:8,projected:150,height:900),0)
        XCTAssertEqual(ReelSwipe.offset(-123,height:900,canMove:true),-123)
        XCTAssertEqual(ReelSwipe.offset(950,height:900,canMove:true),900)
        XCTAssertLessThan(abs(ReelSwipe.offset(-250,height:900,canMove:false)),100)
    }

    func testPersonalization() {
        let a = FeedChannel(id:"UC_A",title:"A")
        let b = FeedChannel(id:"UC_B",title:"B")
        let c = FeedChannel(id:"UC_C",title:"C")
        XCTAssertEqual(PersonalFeed.channels(subscriptions:[a,c],liked:[b,a]),[a,b,c])
        let first = Clip(id:"video1",title:"One",channelID:a.id,detail:"2 days ago")
        let second = Clip(id:"video2",title:"Two",channelID:b.id,detail:"1 day ago")
        let third = Clip(id:"video3",title:"Three",channelID:c.id,detail:"2 hours ago")
        let watched = WatchIndex(LibraryData(),imported:["video2"])
        XCTAssertEqual(PersonalFeed.rank([first,first,second,third],watched:watched,hidden:["video3"]),[first])
        XCTAssertEqual(PersonalFeed.rank([first,second],watched:WatchIndex(LibraryData(),imported:[]),hidden:[]),[second,first])
        XCTAssertEqual(third.ageLabel,"2 hours ago")
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor func testAccountActionsWithoutNetwork() async throws {
        let video = Clip(id:"abcdefghijk",title:"Example",channelID:"UC_abc")
        var calls:[URLRequest] = []
        let account = YouTubeAccount(testResponse:{ request in
            calls.append(request)
            switch request.url?.lastPathComponent {
            case "rate": return Data()
            case "subscriptions":
                if request.httpMethod == "DELETE" { return Data() }
                return Data(#"{"id":"subscription-id","snippet":{"title":"Channel","resourceId":{"channelId":"UC_abc"}}}"#.utf8)
            case "comments":
                return Data(#"{"id":"posted","snippet":{"authorDisplayName":"Tuba","textOriginal":"Test reply"}}"#.utf8)
            default: throw AccountError.invalidResponse
            }
        })
        try await account.rate(video,rating:.like)
        XCTAssertEqual(account.ratings[video.id],.like)
        XCTAssertEqual(account.likedVideos.map(\.id),[video.id])
        try await account.rate(video,rating:.dislike)
        XCTAssertEqual(account.ratings[video.id],.dislike)
        XCTAssertTrue(account.likedVideos.isEmpty)
        try await account.rate(video,rating:.none)
        XCTAssertEqual(account.ratings[video.id],VideoRating.none)
        XCTAssertTrue(account.likedVideos.isEmpty)
        try await account.subscribe(video,remove:false)
        XCTAssertEqual(account.memberships[video.channelID],"subscription-id")
        try await account.subscribe(video,remove:true)
        XCTAssertTrue(account.subscriptions.isEmpty)
        let reply = try await account.post(video:video.id,parent:"thread",text:"Test reply")
        XCTAssertEqual(reply.id,"posted")
        XCTAssertEqual(calls.map { $0.httpMethod ?? "" },["POST","POST","POST","POST","DELETE","POST"])
        XCTAssertTrue(calls.allSatisfy { $0.url?.host == "www.googleapis.com" })
        XCTAssertTrue(calls[0].url?.query?.contains("rating=like") == true)
        XCTAssertTrue(calls[1].url?.query?.contains("rating=dislike") == true)
        XCTAssertTrue(calls[2].url?.query?.contains("rating=none") == true)
        XCTAssertTrue(calls[4].url?.query?.contains("id=subscription-id") == true)
        let payload = try JSONSerialization.jsonObject(with:XCTUnwrap(calls[3].httpBody))
        XCTAssertEqual(FeedParser.first("channelId",in:payload) as? String,"UC_abc")
        let denied = YouTubeAccount(testResponse:{ _ in throw AccountError.api(403) })
        do { try await denied.rate(video,rating:.like); XCTFail("Failed like saved") }
        catch AccountError.api(403) {}
        XCTAssertTrue(denied.pending.isEmpty)
        XCTAssertNil(denied.ratings[video.id])
        let readOnly = YouTubeAccount(testResponse:{ _ in XCTFail("Read-only write"); return Data() },write:false)
        do { _ = try await readOnly.post(video:video.id,parent:nil,text:"Test"); XCTFail("Read-only post") }
        catch AccountError.upgrade {}
    }

    @MainActor func testLoadLikedVideosAndDuration() async {
        XCTAssertEqual(YouTubeAccount.formatDuration("PT3M5S"),"3:05")
        XCTAssertEqual(YouTubeAccount.formatDuration("PT1H02M09S"),"1:02:09")
        XCTAssertEqual(YouTubeAccount.formatDuration("PT42S"),"0:42")
        let account = YouTubeAccount(testResponse:{ request in
            if request.url?.query?.contains("pageToken=next") == true {
                return Data(#"{"items":[{"id":"bbbbbbbbbbb","snippet":{"title":"Second","channelId":"UC_two","channelTitle":"Two","publishedAt":"2026-12-01T00:00:00Z"},"contentDetails":{"duration":"PT1H1M1S"}}]}"#.utf8)
            }
            return Data(#"{"nextPageToken":"next","items":[{"id":"aaaaaaaaaaa","snippet":{"title":"First","channelId":"UC_one","channelTitle":"One","publishedAt":"2026-12-02T00:00:00Z"},"contentDetails":{"duration":"PT4M09S"}}]}"#.utf8)
        })
        await account.loadLiked()
        XCTAssertEqual(account.likedVideos.map(\.id),["aaaaaaaaaaa"])
        XCTAssertEqual(account.likedVideos.first?.length,"4:09")
        XCTAssertEqual(account.nextLikedPage,"next")
        XCTAssertEqual(account.ratings["aaaaaaaaaaa"],.like)
        await account.loadLiked(after:"next")
        XCTAssertEqual(account.likedVideos.map(\.id),["aaaaaaaaaaa","bbbbbbbbbbb"])
        XCTAssertEqual(account.likedVideos.last?.length,"1:01:01")
        XCTAssertNil(account.nextLikedPage)
    }
    #endif

    func testThreadAndReplyRequests() throws {
        XCTAssertEqual(GoogleAuthorization.scope,"https://www.googleapis.com/auth/youtube.force-ssl")
        let thread = #"{"items":[{"id":"thread","snippet":{"topLevelComment":{"id":"parent","snippet":{"authorDisplayName":"Alex","textDisplay":"Hello"}},"totalReplyCount":8}}],"nextPageToken":"page2"}"#
        let batch = try DiscussionPage.parse(Data(thread.utf8),replies:false)
        XCTAssertEqual(batch.next,"page2")
        XCTAssertEqual(batch.rows.first?.id,"parent")
        XCTAssertEqual(batch.rows.first?.replies,8)
        let reply = #"{"items":[{"id":"answer","snippet":{"authorDisplayName":"Joe","textDisplay":"Hello back"}}],"nextPageToken":"more"}"#
        let answers = try DiscussionPage.parse(Data(reply.utf8),replies:true)
        XCTAssertEqual(answers.rows.first?.text,"Hello back")
        XCTAssertEqual(answers.next,"more")
        let body = try DiscussionPage.payload(video:"abcdefghijk",parent:"parent",text:"Thanks!")
        let obj = try JSONDecoder().decode([String:[String:String]].self,from:body)
        XCTAssertEqual(obj["snippet"],["parentId":"parent","textOriginal":"Thanks!"])
        let top = try DiscussionPage.payload(video:"abcdefghijk",parent:nil,text:"Hello")
        let json = try JSONSerialization.jsonObject(with:top)
        XCTAssertEqual(FeedParser.first("videoId",in:json) as? String,"abcdefghijk")
        XCTAssertEqual(FeedParser.first("textOriginal",in:json) as? String,"Hello")
    }

    func testPublicReplyCursor() throws {
        let data = Data("""
        [{"commentThreadRenderer":{"commentViewModel":{"commentId":"abc"},"replies":{"continuationCommand":{"token":"replies"}}}},
         {"commentEntityPayload":{"properties":{"commentId":"abc","content":{"content":"Hello"}}}},
         {"continuationItemRenderer":{"continuationCommand":{"token":"next"}}}]
        """.utf8)
        let page = try FeedParser.parse(data)
        XCTAssertEqual(page.discussion.first?.token,"replies")
        XCTAssertEqual(page.token,"next")
    }

    func testFeaturedCommentUsesNearbyTimestamp() throws {
        let top = DiscussionItem(id:"first",author:"Alex",text:"My favorite part was 1:05",likes:5)
        let later = DiscussionItem(id:"second",author:"Jo",text:"See 1:02:03. Ignore 3:99 and x1:04.",likes:12)
        let start = DiscussionStart(discussion:DiscussionPage(rows:[top,later]))
        XCTAssertEqual(later.timestamps.map(\.seconds),[3723])
        XCTAssertEqual(start.featured(at:300,duration:4000)?.id,top.id)
        XCTAssertEqual(start.featured(at:3720,duration:4000)?.id,later.id)
        XCTAssertEqual(DiscussionSort.likes.order([top,later]).map(\.id),[later.id,top.id])
        XCTAssertTrue(later.linkedText().runs.contains { $0.link?.lastPathComponent == "3723" })
        let custom = Palette.color(0x3DBC73)
        let styled = later.linkedText(highlight:custom)
        XCTAssertTrue(styled.runs.contains { $0.link?.lastPathComponent == "3723" && $0.foregroundColor == custom })
        XCTAssertTrue(styled.runs.contains { $0.link == nil && $0.foregroundColor != custom })
    }

    func testCommentMediaParsingAndValidation() throws {
        XCTAssertNotNil(CommentMedia.trusted("https://lh3.googleusercontent.com/abc"))
        XCTAssertNotNil(CommentMedia.trusted("https://media.tenor.com/xyz/tenor.gif"))
        XCTAssertNil(CommentMedia.trusted("http://media.tenor.com/xyz/tenor.gif"))
        XCTAssertNil(CommentMedia.trusted("https://evil.example.com/pixel.gif"))
        XCTAssertNil(CommentMedia.trusted("https://user@media.tenor.com/pixel.gif"))

        let apiThread = Data(#"""
        {"items":[{"snippet":{"totalReplyCount":0,"topLevelComment":{"id":"c1","snippet":{"authorDisplayName":"Sam","textOriginal":"","imageUrl":"https://lh3.googleusercontent.com/gif1"}}}}]}
        """#.utf8)
        let parsedAPI = try DiscussionPage.parse(apiThread,replies:false)
        XCTAssertEqual(parsedAPI.rows.first?.imageURL?.absoluteString,"https://lh3.googleusercontent.com/gif1")

        let publicComments = Data(#"""
        {"items":[
          {"commentEntityPayload":{"author":{"displayName":"Alex","avatarThumbnailUrl":"https://yt3.ggpht.com/avatar"},"properties":{"commentId":"e1","content":{"content":"Nice"}},"toolbar":{}}},
          {"commentEntityPayload":{"author":{"displayName":"Jo"},"properties":{"commentId":"e2","content":{"content":""},"imageAttachment":{"image":{"sources":[{"url":"https://media.tenor.com/small.gif","width":120},{"url":"https://media.tenor.com/large.gif","width":480}]}}},"toolbar":{}}},
          {"commentRenderer":{"commentId":"r1","authorText":{"simpleText":"Pat"},"contentText":{"simpleText":""},"backstageAttachment":{"backstageImageRenderer":{"image":{"thumbnails":[{"url":"https://yt3.ggpht.com/pic.gif","width":320}]}}}}}
        ]}
        """#.utf8)
        let page = try FeedParser.parse(publicComments)
        XCTAssertEqual(page.discussion.count,3)
        XCTAssertNil(page.discussion[0].imageURL)
        XCTAssertEqual(page.discussion[1].imageURL?.absoluteString,"https://media.tenor.com/large.gif")
        XCTAssertEqual(page.discussion[2].imageURL?.absoluteString,"https://yt3.ggpht.com/pic.gif")
    }

    func testHomeRecencyIsABoostNotAChronologicalSort() {
        let now = Date(timeIntervalSince1970:1_800_000_000)
        let old = Clip(id:"old",title:"Old",published:now.addingTimeInterval(-90 * 86400))
        let topical = Clip(id:"topic",title:"Topical",published:now.addingTimeInterval(-7 * 86400))
        let recent = Clip(id:"recent",title:"Recent",published:now.addingTimeInterval(-3600))
        let soon = Clip(id:"soon",title:"New",published:now.addingTimeInterval(-60))
        let ranking = HomeRanking(refresh:0)
        XCTAssertEqual(ranking.order([old,recent],now:now).map(\.id),["recent","old"])
        XCTAssertEqual(ranking.order([topical,old,recent,soon],now:now).first?.id,"topic")
    }

    func testTranscriptDeduplicatesRollingCaptionsAndSamplesAcrossVideo() throws {
        let cues = [
            CaptionCue(tStartMs:0,dDurationMs:2_000,segs:[.init(utf8:"Intro to the topic")]),
            CaptionCue(tStartMs:1_000,dDurationMs:2_000,segs:[.init(utf8:"the topic begins here")]),
            CaptionCue(tStartMs:8_000,dDurationMs:2_000,segs:[.init(utf8:String(repeating:" 猫と犬",count:120))]),
            CaptionCue(tStartMs:15_000,dDurationMs:2_000,segs:[.init(utf8:"Closing remarks")])
        ]
        let value = try XCTUnwrap(VideoTranscript(cues:cues))
        XCTAssertTrue(value.text.hasPrefix("Intro to the topic begins here"))
        XCTAssertFalse(value.excerpts(byteLimit:3_000).sampled)
        let sample = value.excerpts(byteLimit:240)
        XCTAssertTrue(sample.sampled)
        XCTAssertLessThanOrEqual(sample.text.utf8.count,240)
        XCTAssertTrue(sample.text.hasPrefix("Intro"))
        XCTAssertTrue(sample.text.hasSuffix("Closing remarks"))
        XCTAssertFalse(sample.text.contains("\u{fffd}"))
    }

    func testTranscriptMeterUsesReportedTokensAndCachedRates() throws {
        let data = Data(#"{"status":"incomplete","usage":{"input_tokens":1000,"output_tokens":300,"input_tokens_details":{"cached_tokens":200,"cache_write_tokens":100}}}"#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(OpenAITranscript.Response.self,from:data)
        XCTAssertThrowsError(try result.summary())
        let usage = try XCTUnwrap(result.usage)
        var meter = TranscriptUsageMeter()
        meter.record(usage)
        XCTAssertEqual(meter.totalTokens,1300)
        XCTAssertEqual(meter.costNanodollars,234_500)
        let credit = TranscriptCredit(starting:10,recordedSpend:meter.costNanodollars)
        XCTAssertEqual(credit.used(meter),0)
        meter.record(usage)
        XCTAssertEqual(credit.used(meter),0.0002345,accuracy:0.000000001)
    }

    func testMiniPlayerRespectsSafeBoundsAndClampsDrag() {
        let bounds = CGRect(x:0,y:60,width:400,height:700)
        let size = CGSize(width:192,height:108)
        let corner = PlayerCorner()
        XCTAssertEqual(corner.center(in:bounds,size:size),CGPoint(x:294,y:696))
        XCTAssertEqual(corner.center(in:bounds,size:size,translation:CGSize(width:-800,height:-900)),
                       CGPoint(x:106,y:124))
        XCTAssertEqual(PlayerCorner(right:false,bottom:true).center(in:bounds,size:size),CGPoint(x:106,y:696))
        XCTAssertEqual(PlayerCorner(right:true,bottom:false).center(in:bounds,size:size),CGPoint(x:294,y:124))
    }

    @MainActor func testRotationRestoresMode() {
        let p = Playback(library:Library(ephemeral:true))
        p.current = Clip(id:"a",title:"Movie")
        p.playing = true
        for (expanded,full) in [(false,false),(true,false),(true,true)] {
            p.expanded = expanded
            p.fullScreen = full
            p.rotate(toLandscape:true)
            XCTAssertEqual(p.fullScreen,expanded)
            XCTAssertEqual(p.expanded,expanded)
            p.rotate(toLandscape:false)
            XCTAssertEqual(p.fullScreen,full)
            XCTAssertEqual(p.expanded,expanded)
        }
        p.current?.short = true
        p.expanded = false
        p.fullScreen = false
        p.rotate(toLandscape:true)
        XCTAssertFalse(p.fullScreen)
    }

    @MainActor func testShortWindow() {
        let list = (0...8).map { Clip(id:String($0),title:"Short",short:true) }
        XCTAssertEqual(ShortCache.window(list,at:3).map(\.id),["3","4","5","2","1"])
        XCTAssertEqual(ShortCache.window(list,at:0).count,3)
        XCTAssertEqual(ShortCache.window(list,at:8).count,3)
    }

    @MainActor func testBackSwipeReusesPreparedSource() async throws {
        let cache = ShortCache()
        defer { cache.clear() }
        let clips = [Clip(id:"shortA",title:"A",short:true),Clip(id:"shortB",title:"B",short:true)]
        cache.move(clips,at:0)
        let first = try XCTUnwrap(cache.current(clips[0]))
        let source = try await first.source.value
        let firstItem = first.takeItem(source)
        cache.move(clips,at:1)
        _ = cache.current(clips[1])
        cache.move(clips,at:0)
        let reused = try XCTUnwrap(cache.current(clips[0]))
        XCTAssertTrue(reused === first)
        let replayItem = reused.takeItem(source)
        XCTAssertTrue(replayItem.asset === firstItem.asset)
        XCTAssertFalse(replayItem === firstItem)
        cache.trim()
        XCTAssertEqual(cache.cachedIDs,["shortA"])
        cache.clear()
        XCTAssertTrue(cache.cachedIDs.isEmpty)
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor func testShortPoolPromotesBufferedItemAndReusesPreviousPlayer() async throws {
        let playback = Playback(library:Library(ephemeral:true))
        let cache = playback.shortsCache
        defer { playback.close() }
        guard cache.enabled,ResourcePolicy.shared.shortsPrefetchCount == 2 else {
            throw XCTSkip("Standby decoders disabled by device policy")
        }
        let clips = [Clip(id:"shortA",title:"A",short:true),Clip(id:"shortB",title:"B",short:true)]
        playback.inShorts = true
        cache.move(clips,at:0)
        playback.play(clips[0],at:0,show:false)
        try await waitForFixture(playback)
        let first = playback.player
        let firstItem = try XCTUnwrap(first.currentItem)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while cache.pool.standby["shortB"]?.player.currentItem?.status != .readyToPlay,
              clock.now < deadline {
            try await Task.sleep(for:.milliseconds(25))
        }
        let next = try XCTUnwrap(cache.pool.standby["shortB"])
        let nextItem = try XCTUnwrap(next.player.currentItem)
        XCTAssertEqual(nextItem.status,.readyToPlay)
        XCTAssertTrue(next.player.isMuted)
        XCTAssertEqual(next.player.rate,0)
        XCTAssertFalse(playback.library.data.seen("shortB"))

        cache.move(clips,at:1)
        playback.play(clips[1],at:0,show:false)
        XCTAssertTrue(playback.player === next.player)
        XCTAssertTrue(playback.player.currentItem === nextItem)
        XCTAssertTrue(playback.shortSlot?.layer === next.layer)
        XCTAssertFalse(playback.player.isMuted)
        XCTAssertTrue(first.isMuted)
        XCTAssertEqual(first.rate,0)
        try await waitForFixture(playback)

        cache.move(clips,at:0)
        playback.play(clips[0],at:0,show:false)
        XCTAssertTrue(playback.player === first)
        XCTAssertTrue(first.currentItem === firstItem)
        XCTAssertTrue(next.player.isMuted)
        try await waitForFixture(playback)
        cache.suspend(true)
        XCTAssertTrue(cache.pool.standby.isEmpty)
        XCTAssertNil(next.player.currentItem)
        XCTAssertTrue(first.currentItem === firstItem)
    }

    @MainActor func testPausedSeekUsesLatestRequestedPosition() async throws {
        let playback = Playback(library:Library(ephemeral:true))
        defer { playback.close() }
        playback.play(Clip(id:"fixture",title:"Seek fixture"),show:false)
        try await waitForFixture(playback)
        XCTAssertNil(playback.error)
        XCTAssertGreaterThan(playback.duration,20)
        playback.pause()
        playback.seek(9)
        playback.seek(21)
        try await waitForSeek(playback)
        XCTAssertFalse(playback.wantsPlayback)
        XCTAssertEqual(playback.player.currentTime().seconds,21,accuracy:0.1)
        XCTAssertEqual(playback.elapsed,21,accuracy:0.1)
    }
    #endif

    func testFlowBootstrapHonorsHistoryLimit() throws {
        let clips = [Clip(id:"alpha",title:"Orbital mechanics"),
                     Clip(id:"bravo",title:"Coffee roasting"),
                     Clip(id:"charlie",title:"Medieval pottery")]
        var profile = FlowState()
        profile.bootstrap(clips,dated:[:],limit:2)
        XCTAssertEqual(profile.home.corpus?.ids,Set(["alpha","bravo"]))
        profile.bootstrap(clips,dated:[:],limit:3)
        XCTAssertEqual(profile.home.corpus?.ids,Set(["alpha","bravo","charlie"]))
    }

    func testShortsReserveKeepsCursorAndRefreshIsAtomic() throws {
        let items = (0..<38).map { Clip(id:"short\($0)",title:"Short",channelID:"UC\($0)",short:true) }
        var pager = FlowShortPager()
        pager.offer(items,lane:.explore)
        var first = pager.take(subs:false,cold:true,watched:[],seen:[])
        first.reserve = pager
        var current = FeedWindow(page:Page(clips:first.clips,token:"next"),recommendation:FlowResult(page:first,shorts:true))
        XCTAssertFalse(current.commit(FeedWindow(),more:false,hasVisibleRows:true))
        var retained = try XCTUnwrap(current.recommendation?.page.reserve)
        var second = retained.take(subs:false,cold:true,watched:["short16"],seen:[])
        second.reserve = retained
        let buffered = FeedWindow(page:Page(clips:second.clips,token:"next"),recommendation:FlowResult(page:second,shorts:true),fromReserve:true)
        XCTAssertTrue(current.commit(buffered,more:true,hasVisibleRows:true))
        XCTAssertEqual(current.page.token,"next")
        XCTAssertEqual(current.page.clips.count,32)
        XCTAssertFalse(current.page.clips.contains { $0.id == "short16" })
        XCTAssertTrue(current.commit(FeedWindow(page:Page(clips:[items[0]])),more:false,hasVisibleRows:true))
        XCTAssertNil(current.recommendation?.page.reserve)
    }

    func testIndexedRejectionsPreserveThresholdsAndDecay() {
        let now = Date(timeIntervalSince1970:5_184_000)
        var profile = FlowProfile()
        var features = FlowFeatures(Clip(id:"test",title:"Sample"))
        features.topics = ["orbit":0.9,"engine":0.8]
        features.topicOrder = ["orbit","engine"]
        profile.rejections = ["~orbit":FlowRejection(count:1,lastRejectedAt:5_184_000_000)]
        XCTAssertEqual(profile.rejectionPenalty(features,now:now),1)
        profile.rejections?["orbit|engine"] = FlowRejection(count:4,lastRejectedAt:2_592_000_000)
        XCTAssertEqual(profile.rejectionPenalty(features,now:now),0.2)
        profile.rejections?["engine"] = FlowRejection(count:3,lastRejectedAt:5_184_000_000)
        XCTAssertEqual(profile.rejectionPenalty(features,now:now),0.05)
        XCTAssertEqual(FlowDiversity.overlap(["x","y"],["y","z"]),1.0/3.0,accuracy:1e-10)
    }

    @MainActor func testBoundedStartupSamplesAndPreviewQuality() {
        var samples = StartupSamples()
        for ms in 0...50 { samples.record(path:"cold",milliseconds:ms) }
        XCTAssertEqual(samples.times["cold"]?.count,50)
        XCTAssertEqual(samples.median("cold"),25)
        XCTAssertNil(samples.median("preview"))
        XCTAssertEqual(HomePreview.previewSize(pixels:1200,conserve:true).height,360)
        XCTAssertEqual(HomePreview.previewSize(pixels:1200,conserve:false).height,720)
        XCTAssertEqual(HomePreview.previewSize(pixels:700,conserve:false).height,540)
        XCTAssertGreaterThanOrEqual(ResourcePolicy.shared.progressInterval(duration:1200,speed:1),0.25)
    }

    func testFlowProfile() throws {
        let clip = Clip(id:"a",title:"Orbital rockets",channelID:"UC1")
        let other = Clip(id:"b",title:"Coffee roasting",channelID:"UC2")
        var state = FlowState()
        let now = Date()
        state.record(.like,clip:clip,date:now)
        XCTAssertEqual(state.home.rank([other,clip],watched:[],subscribed:[],date:now).first?.id,"a")
        var short = other
        short.short = true
        state.record(.like,clip:short,date:now)
        XCTAssertEqual(state.shorts.interactions,1)
        XCTAssertEqual(state.home.interactions,2)
        XCTAssertLessThan(state.home.general.terms["coffee"] ?? 1,0.01)
        XCTAssertGreaterThan(state.shorts.general.terms["coffee"] ?? 0,0.03)
        for _ in 0..<10 { state.record(.skip,clip:clip,date:now) }
        let restored = try JSONDecoder().decode(FlowState.self,from:JSONEncoder().encode(state))
        XCTAssertEqual(restored.home.skips,10)
        XCTAssertEqual(restored.home.general.terms,state.home.general.terms)
    }

    func testFlowWatchClassification() {
        func classify(_ seconds:Double,_ duration:Double,_ short:Bool) -> FlowAction? {
            var watch = FlowWatch()
            watch.sample(seconds)
            return watch.signal(duration:duration,short:short)
        }
        XCTAssertNil(classify(9.9,100,false))
        XCTAssertEqual(classify(10,100,false),.skip)
        XCTAssertEqual(classify(20,100,false),.watch(0.2,20.0/60))
        XCTAssertEqual(classify(5,20,true),.skip)
        XCTAssertNil(classify(6,20,true))
        XCTAssertNil(classify(15,90,true))
        XCTAssertEqual(classify(12,20,true),.watch(0.6,0.2))
        XCTAssertEqual(FlowAction.watch(1,60).weight,0.23,accuracy:1e-10)
        XCTAssertEqual(FlowAction.watch(0.6,0.2).shortWeight,0.06,accuracy:1e-10)
    }

    func testTasteBadgeProgressAndPinning() throws {
        var state = FlowState()
        let empty = TasteCollection(state)
        XCTAssertEqual(empty.total,18)
        XCTAssertEqual(empty.medals,0)
        XCTAssertEqual(empty.closest?.id,"curator")
        let legacy = #"{"preferred":["art"],"blocked":[],"blockedChannels":[],"onboarded":true,"followRecent":true}"#
        state.home.preferences = try JSONDecoder().decode(FlowPreferences.self,from:Data(legacy.utf8))
        XCTAssertNil(state.home.preferences?.featuredBadge)
        let original = state.home.persona
        state.home.tastes { $0.featuredBadge = "curator" }
        XCTAssertEqual(TasteCollection(state).featured?.medal,"Bronze")
        XCTAssertEqual(TasteCollection(state).featured?.next,5)
        XCTAssertEqual(TasteCollection(state).featured?.remaining,4)
        state.home.tastes { $0.preferred = Set((0..<5).map { "topic\($0)" }) }
        let restored = try JSONDecoder().decode(FlowState.self,from:JSONEncoder().encode(state))
        XCTAssertEqual(TasteCollection(restored).featured?.medal,"Silver")
        XCTAssertEqual(restored.home.persona,original)
        state.home.tastes { $0.preferred.removeAll() }
        XCTAssertNil(TasteCollection(state).featured)
        XCTAssertEqual(TasteCollection(state).medals,0)
    }

    func testTasteBadgeCollectionAcrossProfiles() throws {
        var state = FlowState()
        state.home.channelScores = ["a":0.7,"b":0.8,"c":0.6,"d":0.5]
        state.home.tastes { $0.blockedChannels.insert("c") }
        XCTAssertEqual(TasteCollection(state).medals,0)
        state.home.tastes { $0.blockedChannels.removeAll() }
        XCTAssertEqual(TasteCollection(state).medals,1)
        state.home.finished = (0..<100).map { "video\($0)" }
        state.shorts.finished = (0..<100).map { "short\($0)" }
        state.home.tastes { $0.featuredBadge = "mix" }
        XCTAssertNil(TasteCollection(state).featured)
        var music = FlowMusic()
        for i in 0..<50 { music.history["track\(i)"] = [Date()] }
        state.music = music
        state.home.channelScores = Dictionary(uniqueKeysWithValues:(0..<50).map { ("channel\($0)",0.7) })
        state.home.tastes { $0.preferred = Set((0..<10).map { "topic\($0)" }) }
        let complete = TasteCollection(state)
        XCTAssertEqual(complete.featured?.medal,"Gold")
        XCTAssertEqual(complete.medals,complete.total)
        XCTAssertNil(complete.closest)
        state.music = nil
        XCTAssertNil(TasteCollection(state).featured)
        XCTAssertEqual(TasteCollection(state).medals,12)
    }

    func testFlowPersonaAndOlderProfiles() throws {
        var profile = FlowProfile()
        XCTAssertEqual(profile.persona,.initiate)
        profile.interactions = 15
        profile.general.terms = ["music":0.5,"rock":0.2,"folk":0.2]
        XCTAssertEqual(profile.persona,.audiophile)
        profile.general.terms = ["rock":0.5,"folk":0.2]
        profile.general.liveAffinity = 0.7
        XCTAssertEqual(profile.persona,.livewire)
        profile.lastPersona = .audiophile
        profile.personaStability = 2
        XCTAssertEqual(profile.persona,.audiophile)
        profile.personaStability = 3
        XCTAssertEqual(profile.persona,.livewire)

        let stored = #"{"terms":{"space":0.25},"traits":[0.5,0.5,0.5]}"#
        let olderVector = try JSONDecoder().decode(FlowWeights.self,from:Data(stored.utf8))
        XCTAssertEqual(olderVector.terms["space"],0.25)
        XCTAssertNil(olderVector.liveAffinity)
        XCTAssertEqual(FlowProfile.ageFactor(200,live:false),1.15)
        XCTAssertEqual(FlowProfile.ageFactor(86_400,live:false),1.12)
        XCTAssertEqual(FlowProfile.ageFactor(Double(Int.max),live:false),0.85)
    }

    func testFlowVectorReferenceValues() {
        XCTAssertEqual(FlowFeatures.terms("The QUICK-release 4321 RC300"),["quick","release","rc300"])
        XCTAssertEqual(FlowFeatures.terms("The café 日本語 ４３２１"),["café","日本語"])
        let clip = Clip(id:"a",title:"Orbital")
        let v = FlowFeatures(clip)
        var state = FlowState()
        let now = Date()
        state.record(.like,clip:clip,date:now)
        let bucket = FlowProfile.slot(now)
        // Single-topic like represents two full-watch units of evidence.
        XCTAssertEqual(state.home.general.terms["orbit"] ?? 0,0.06449301496838222,accuracy:1e-10)
        XCTAssertEqual(state.home.recent.terms["orbit"] ?? 0,0.48658288096740798,accuracy:1e-10)
        XCTAssertEqual(state.home.contextWeight(bucket),0.4/30,accuracy:1e-10)
        XCTAssertEqual(FlowProfile.damping(0),1)
        XCTAssertEqual(FlowProfile.damping(1000),0.25)
        XCTAssertEqual(FlowProfile.penalty(0.85,music:false),0.30)
        XCTAssertEqual(FlowProfile.penalty(0.86,music:false),0.02)
        XCTAssertEqual(FlowProfile.penalty(0.86,music:true),1)
        XCTAssertEqual(FlowWeights(terms:v.topics,traits:v.traits).match(v),1,accuracy:1e-10)
        XCTAssertEqual(FlowWeights(terms:["unrelated":1],traits:v.traits).match(v),0.09,accuracy:1e-10)
        state.record(.skip,clip:clip,date:now)
        XCTAssertEqual(state.home.general.terms["orbit"] ?? 0,1-exp(-1.7/30),accuracy:1e-10)
    }

    func testSinglePublisherCompactMetadata() throws {
        func parse(_ rows:[[String]]) throws -> Clip {
            let metadata = rows.map { row in
                ["metadataParts":row.map { ["text":["content":$0]] }]
            }
            let lockup:ObjectMap = ["contentId":"abcdefghijk","metadata":[
                "lockupMetadataViewModel":["title":["content":"Gaming laptop"],
                    "metadata":["contentMetadataViewModel":["metadataRows":metadata]]] as ObjectMap
            ]]
            return try XCTUnwrap(FeedParser.parse(root:["lockupViewModel":lockup]).clips.first)
        }
        let combined = "cephacore · 28K · 8h ago"
        for rows in [[["cephacore","28K","8h ago"]],[[combined]],[["cephacore"],["28K","8h ago"]]] {
            let clip = try parse(rows)
            XCTAssertEqual(clip.channel,"cephacore")
            XCTAssertEqual(clip.channels.map(\.name),["cephacore"])
            XCTAssertEqual(clip.metadata,"28K · 8h ago")
            XCTAssertEqual(clip.ageLabel,"8h ago")
        }
        let cached = Clip(id:"abcdefghijk",title:"Gaming laptop",channel:combined,detail:combined)
        XCTAssertEqual(cached.displayChannel,"cephacore")
        XCTAssertEqual(cached.metadata,"28K · 8h ago")
        let dotted = try parse([["Music · Studio","20 views","1 hour ago"]])
        XCTAssertEqual(dotted.channel,"Music · Studio")
        XCTAssertEqual(dotted.metadata,"20 views · 1 hour ago")
    }

    func testChannelPhotoAndSubscribers() throws {
        let json = #"{"videoOwnerRenderer":{"title":{"simpleText":"Creator"},"subscriberCountText":{"simpleText":"45K subscribers"},"thumbnail":{"thumbnails":[{"url":"https://yt3.ggpht.com/photo"}]}}}"#
        let page = try FeedParser.parse(Data(json.utf8))
        XCTAssertEqual(page.creator?.count,"45K subscribers")
        XCTAssertEqual(page.creator?.photo?.host,"yt3.ggpht.com")
        XCTAssertNil(ChannelInfo.photoURL("https://example.com/photo"))
        let header = #"{"header":{"pageHeaderRenderer":{"avatar":{"sources":[{"url":"https://yt3.ggpht.com/avatar"}]},"metadataRows":[{"metadataParts":[{"text":{"content":"17K subscribers"}}]}]}}}"#
        let channel = try FeedParser.parse(Data(header.utf8))
        XCTAssertEqual(channel.creator?.count,"17K subscribers")
        XCTAssertEqual(channel.creator?.photo?.lastPathComponent,"avatar")
    }

    func testCollaboratorChannelsParsing() throws {
        // 1. Classic ownerText runs (both with " and " and adjacent without separator)
        let runsJSON = #"""
        {"videoRenderer":{
          "videoId":"aaaaaaaaaaa",
          "title":{"simpleText":"Collab video"},
          "ownerText":{"runs":[
            {"text":"Alpha","navigationEndpoint":{"browseEndpoint":{"browseId":"UC1111111111111111111111"}}},
            {"text":" and "},
            {"text":"Beta","navigationEndpoint":{"browseEndpoint":{"browseId":"UC2222222222222222222222"}}}
          ]}
        }}
        """#
        let runsClip = try XCTUnwrap(FeedParser.parse(Data(runsJSON.utf8)).clips.first)
        XCTAssertEqual(runsClip.channel,"Alpha")
        XCTAssertEqual(runsClip.channelID,"UC1111111111111111111111")
        XCTAssertEqual(runsClip.channels.map(\.name),["Alpha","Beta"])
        XCTAssertEqual(runsClip.channels.map(\.id),["UC1111111111111111111111","UC2222222222222222222222"])

        let adjacentJSON = #"""
        {"videoRenderer":{
          "videoId":"bbbbbbbbbbb",
          "title":{"simpleText":"Adjacent collab"},
          "ownerText":{"runs":[
            {"text":"First","navigationEndpoint":{"browseEndpoint":{"browseId":"UC1111111111111111111111"}}},
            {"text":"Second","navigationEndpoint":{"browseEndpoint":{"browseId":"UC2222222222222222222222"}}}
          ]}
        }}
        """#
        let adjacentClip = try XCTUnwrap(FeedParser.parse(Data(adjacentJSON.utf8)).clips.first)
        XCTAssertEqual(adjacentClip.channels.map(\.name),["First","Second"])

        // 2. Modern lockupViewModel with showDialogCommand -> listItemViewModel
        let dialogJSON = #"""
        {"lockupViewModel":{
          "contentId":"ccccccccccc",
          "metadata":{"lockupMetadataViewModel":{
            "title":{"content":"Dialog collab"},
            "metadata":{"contentMetadataViewModel":{"metadataRows":[
              {"metadataParts":[{"text":{
                "content":"Creator A and Creator B",
                "commandRuns":[{"onTap":{"innertubeCommand":{"showDialogCommand":{
                  "panelLoadingStrategy":{"inlineContent":{"dialogViewModel":{
                    "customContent":{"listViewModel":{"listItems":[
                      {"listItemViewModel":{
                        "title":{"content":"Creator A"},
                        "subtitle":{"content":"120K subscribers"},
                        "leadingImage":{"sources":[{"url":"https://yt3.ggpht.com/a"}]},
                        "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UCaaaaaaaaaaaaaaaaaaaaaa"}}}}}
                      }},
                      {"listItemViewModel":{
                        "title":{"content":"Creator B"},
                        "subtitle":{"content":"45K subscribers"},
                        "leadingImage":{"sources":[{"url":"https://yt3.ggpht.com/b"}]},
                        "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UCbbbbbbbbbbbbbbbbbbbbbb"}}}}}
                      }}
                    ]}}
                  }}}
                }}}}]
              }}]},
              {"metadataParts":[{"text":{"content":"99K views"}},{"text":{"content":"2 days ago"}}]}
            ]}}
          }}
        }}
        """#
        let dialogClip = try XCTUnwrap(FeedParser.parse(Data(dialogJSON.utf8)).clips.first)
        XCTAssertEqual(dialogClip.metadata,"99K views · 2 days ago")
        XCTAssertEqual(dialogClip.channel,"Creator A")
        XCTAssertEqual(dialogClip.channels.map(\.name),["Creator A","Creator B"])
        XCTAssertEqual(dialogClip.channels.map(\.id),["UCaaaaaaaaaaaaaaaaaaaaaa","UCbbbbbbbbbbbbbbbbbbbbbb"])
        XCTAssertEqual(dialogClip.channels[0].creator?.count,"120K subscribers")
        XCTAssertEqual(dialogClip.channels[1].creator?.photo?.lastPathComponent,"b")

        // 3. Watch page videoOwnerRenderer with showDialogCommand
        let ownerJSON = #"""
        {"videoOwnerRenderer":{
          "title":{"simpleText":"Creator A and Creator B"},
          "navigationEndpoint":{"showDialogCommand":{"panelLoadingStrategy":{"inlineContent":{"dialogViewModel":{
            "customContent":{"listViewModel":{"listItems":[
              {"listItemViewModel":{
                "title":{"content":"Creator A"},
                "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UCaaaaaaaaaaaaaaaaaaaaaa"}}}}}
              }},
              {"listItemViewModel":{
                "title":{"content":"Creator B"},
                "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UCbbbbbbbbbbbbbbbbbbbbbb"}}}}}
              }}
            ]}}
          }}}}}
        }}
        """#
        let ownerPage = try FeedParser.parse(Data(ownerJSON.utf8))
        XCTAssertEqual(ownerPage.owner,"Creator A")
        XCTAssertEqual(ownerPage.ownerID,"UCaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(ownerPage.collaborators.map(\.name),["Creator B"])

        // 4. avatarStackViewModel with compound label vs "and N others"
        let stackJSON = #"""
        {"lockupViewModel":{
          "contentId":"ddddddddddd",
          "metadata":{"lockupMetadataViewModel":{
            "title":{"content":"Stack collab"},
            "metadata":{"contentMetadataViewModel":{"metadataRows":[
              {"metadataParts":[{"avatarStack":{"avatarStackViewModel":{
                "avatars":[
                  {"avatarViewModel":{"image":{"sources":[{"url":"https://yt3.ggpht.com/x"}]}}},
                  {"avatarViewModel":{"image":{"sources":[{"url":"https://yt3.ggpht.com/y"}]}}}
                ],
                "text":{"content":"One and Two"}
              }}}]}
            ]}}
          }}
        }}
        """#
        let stackClip = try XCTUnwrap(FeedParser.parse(Data(stackJSON.utf8)).clips.first)
        // Compact Home can place the avatar stack, byline and stats in one row.
        func compact(_ labels:[String],fallback:String = "") throws -> Clip {
            let stack:ObjectMap = ["avatars":[ObjectMap(),ObjectMap()],"text":["content":"One and Two"]]
            var parts:[ObjectMap] = [["avatarStack":["avatarStackViewModel":stack]]]
            for label in labels { parts.append(["text":["content":label]]) }
            let model:ObjectMap = ["metadataRows":[["metadataParts":parts]]]
            let meta:ObjectMap = ["title":["content":"Compact"],"metadata":["contentMetadataViewModel":model]]
            let lockup:ObjectMap = ["contentId":"abcdefghijk","metadata":["lockupMetadataViewModel":meta],
                                    "shortViewCountText":fallback]
            return try XCTUnwrap(FeedParser.parse(root:["lockupViewModel":lockup],home:true).clips.first)
        }
        let compactClip = try compact(["One and Two","321K","17h ago"])
        XCTAssertEqual(compactClip.channels.count,2)
        XCTAssertEqual(compactClip.metadata,"321K · 17h ago")
        XCTAssertEqual(compactClip.ageLabel,"17h ago")
        XCTAssertEqual(try compact(["321K • 17h ago"]).metadata,"321K · 17h ago")
        XCTAssertEqual(try compact(["17h ago"],fallback:"42K views").metadata,"42K views · 17h ago")
        var stored = stackClip
        stored.views = 42
        stored.detail = "17h ago"
        XCTAssertEqual(stored.metadata,"42 views · 17h ago")
        XCTAssertEqual(stackClip.channel,"One")
        XCTAssertEqual(stackClip.channels.map(\.name),["One","Two"])
        XCTAssertEqual(stackClip.channels.map(\.id),["",""])
        XCTAssertEqual(FeedParser.splitCollaboratorNames("Alpha and 2 others"),[])

        // 5. Single channel named "Hall and Oates" is never split
        let singleJSON = #"""
        {"videoRenderer":{
          "videoId":"eeeeeeeeeee",
          "title":{"simpleText":"Live song"},
          "ownerText":{"runs":[{"text":"Hall and Oates","navigationEndpoint":{"browseEndpoint":{"browseId":"UC9999999999999999999999"}}}]}
        }}
        """#
        let singleClip = try XCTUnwrap(FeedParser.parse(Data(singleJSON.utf8)).clips.first)
        XCTAssertEqual(singleClip.channel,"Hall and Oates")
        XCTAssertNil(singleClip.collaborators)
        XCTAssertEqual(singleClip.channels.count,1)

        // 6. Backwards-compatible decoding without collaborators key
        let legacyData = Data(#"{"id":"abcDEF-123_","title":"Legacy","channel":"Solo","channelID":"UC1","length":"","detail":"","short":false}"#.utf8)
        let decoded = try JSONDecoder().decode(Clip.self,from:legacyData)
        XCTAssertNil(decoded.collaborators)
        XCTAssertEqual(decoded.channels.map(\.name),["Solo"])

        // 7. leadingAccessory avatars, protocol-relative URLs, and avatarStack backfill
        let accessoryJSON = #"""
        {"lockupViewModel":{
          "contentId":"fffffffffff",
          "metadata":{"lockupMetadataViewModel":{
            "title":{"content":"Accessory collab"},
            "metadata":{"contentMetadataViewModel":{"metadataRows":[
              {"metadataParts":[
                {"avatarStack":{"avatarStackViewModel":{
                  "avatars":[
                    {"avatarViewModel":{"image":{"sources":[{"url":"//yt3.ggpht.com/s1"}]}}},
                    {"avatarViewModel":{"image":{"sources":[{"url":"https://yt3.ggpht.com/s2"}]}}}
                  ],
                  "text":{"content":"One and Two"}
                }}},
                {"text":{
                  "content":"One and Two",
                  "commandRuns":[{"onTap":{"innertubeCommand":{"showDialogCommand":{
                    "panelLoadingStrategy":{"inlineContent":{"dialogViewModel":{
                      "customContent":{"listViewModel":{"listItems":[
                        {"listItemViewModel":{
                          "title":{"content":"One"},
                          "subtitle":{"content":"10K subscribers"},
                          "leadingAccessory":{"avatarViewModel":{"image":{"sources":[{"url":"//yt3.ggpht.com/acc1"}]}}},
                          "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UC1111111111111111111111"}}}}}
                        }},
                        {"listItemViewModel":{
                          "title":{"content":"Two"},
                          "subtitle":{"content":"20K subscribers"},
                          "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UC2222222222222222222222"}}}}}
                        }}
                      ]}}
                    }}}
                  }}}}]
                }}
              ]}
            ]}}
          }}
        }}
        """#
        let accessoryClip = try XCTUnwrap(FeedParser.parse(Data(accessoryJSON.utf8)).clips.first)
        XCTAssertEqual(accessoryClip.channels[0].creator?.photo?.absoluteString,"https://yt3.ggpht.com/acc1")
        XCTAssertEqual(accessoryClip.channels[1].creator?.photo?.absoluteString,"https://yt3.ggpht.com/s2")
        XCTAssertEqual(accessoryClip.channels[1].creator?.count,"20K subscribers")

        // 8. Merging ChannelInfo never drops a valid photo or count
        let withPhoto = ChannelInfo(photo:URL(string:"https://yt3.ggpht.com/keep"),count:nil)
        let withCount = ChannelInfo(photo:nil,count:"50K subscribers")
        XCTAssertEqual(withPhoto.merging(withCount).photo?.absoluteString,"https://yt3.ggpht.com/keep")
        XCTAssertEqual(withPhoto.merging(withCount).count,"50K subscribers")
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
