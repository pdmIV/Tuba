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
        let media = try await MediaSource.resolve(clip,audio:false,alternate:false)
        let asset = AVURLAsset(url:media.url)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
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
}
