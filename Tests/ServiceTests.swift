import XCTest
import AVFoundation
@testable import Tuba

// Run separately so service outages are visible without masking deterministic failures.
final class ServiceTests: XCTestCase {
    func testPublicSearch() async throws {
        let page = try await Catalog.shared.page(.search("NASA"))
        XCTAssertFalse(page.clips.isEmpty)
        XCTAssertTrue(page.clips.contains { !$0.channelID.isEmpty })
    }
    func testPublicVideo() async throws {
        let clip = Clip(id:"jNQXAC9IVRw",title:"Me at the zoo",channel:"jawed")
        let page = Task { try? await Catalog.shared.page(.related(clip.id)) }
        let media = try await MediaSource.resolve(clip,audio:false,alternate:false,page:page)
        let asset = AVURLAsset(url:media.url)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        if media.adaptive {
            let item = AVPlayerItem(asset:asset)
            let player = AVPlayer(playerItem:item)
            defer { player.pause() }
            player.isMuted = true
            player.play()
            for _ in 0..<60 where item.status != .failed {
                if item.currentTime().seconds > 0.25 { return }
                try await Task.sleep(for:.milliseconds(250))
            }
            XCTFail("HLS playback did not advance")
            return
        }
        let video = try await asset.loadTracks(withMediaType:.video)
        let audio = try await asset.loadTracks(withMediaType:.audio)
        XCTAssertFalse(video.isEmpty)
        XCTAssertFalse(audio.isEmpty)
    }
    func testAppleSample() async throws {
        let media = try await MediaSource.resolve(.sample,audio:false,alternate:false)
        let playable = try await AVURLAsset(url:media.url).load(.isPlayable)
        XCTAssertTrue(playable)
    }
    func testPublicTranscript() async throws {
        let transcript = try await VideoTranscript.loadFromPlayer(id:"jNQXAC9IVRw")
        XCTAssertFalse(transcript.text.isEmpty)
    }
}
