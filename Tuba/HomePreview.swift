@preconcurrency import AVFoundation
import SwiftUI

@MainActor @Observable
final class HomePreview {
    private(set) var active:String?
    private(set) var player:AVPlayer?
    @ObservationIgnored private var request:Task<Void,Never>?
    @ObservationIgnored private var captions:AVMediaSelectionGroup?
    private(set) var cues:[PreviewCue] = []
    var muted = UserDefaults.standard.object(forKey:"muteHomePreviews") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(muted,forKey:"muteHomePreviews")
            applySound()
        }
    }

    func show(_ clip:Clip?) {
        guard active != clip?.id else { return }
        stop()
        guard let clip else { return }
        active = clip.id
        request = Task { [weak self] in
            do {
                try await Task.sleep(for:.milliseconds(550))
                let page = Task<Page?,Never> { try? await Catalog.shared.page(.related(clip.id)) }
                defer { page.cancel() }
                try await withTaskCancellationHandler {
                    let source = try await MediaSource.resolve(clip,audio:false,alternate:false,page:page)
                    guard let self,!Task.isCancelled,source.live != true else { return }
                    let asset = AVURLAsset(url:source.url)
                    let item = AVPlayerItem(asset:asset)
                    item.preferredPeakBitRate = 900_000
                    item.preferredForwardBufferDuration = 3
                    item.forwardPlaybackEndTime = CMTime(seconds:18,preferredTimescale:600)
                    let player = AVPlayer(playerItem:item)
                    player.allowsExternalPlayback = false
                    player.appliesMediaSelectionCriteriaAutomatically = false
                    self.player = player
                    self.applySound()
                    player.play()
                    let group = try? await asset.loadMediaSelectionGroup(for:.legible)
                    guard !Task.isCancelled,self.player === player else { return }
                    if let group,!group.options.isEmpty {
                        self.captions = group
                        self.applySound()
                    } else if let url = await page.value?.media?.captions {
                        let cues = await PreviewCue.load(url)
                        if !Task.isCancelled,self.player === player { self.cues = cues }
                    }
                } onCancel: { page.cancel() }
            } catch {}
        }
    }

    func stop() {
        request?.cancel()
        request = nil
        player?.pause()
        player?.replaceCurrentItem(with:nil)
        player = nil
        active = nil
        captions = nil
        cues = []
    }

    private func applySound() {
        player?.isMuted = muted
        if let captions {
            player?.currentItem?.select(muted ? captions.defaultOption ?? captions.options.first : nil,in:captions)
        }
    }
}

struct PreviewCue: Decodable, Sendable {
    struct Segment: Decodable, Sendable { let utf8:String }
    let tStartMs:Int?
    let dDurationMs:Int?
    let segs:[Segment]?

    static func load(_ url:URL) async -> [Self] {
        struct Transcript:Decodable { let events:[PreviewCue] }
        guard let (data,_) = try? await URLSession.shared.data(from:url),
              let transcript = try? JSONDecoder().decode(Transcript.self,from:data) else { return [] }
        return transcript.events.filter { ($0.tStartMs ?? Int.max) <= 18_000 && $0.segs != nil }
    }
    func text(at seconds:Double) -> String? {
        guard let tStartMs,let dDurationMs,seconds.isFinite,
              seconds * 1000 >= Double(tStartMs),
              seconds * 1000 < Double(tStartMs) + Double(dDurationMs) else { return nil }
        return segs?.map(\.utf8).joined().trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct HomePreviewPicture: View {
    let preview:HomePreview
    let player:AVPlayer

    var body:some View {
        VideoSurface(player:player,opaque:false)
            .overlay(alignment:.bottom) {
                if preview.muted && !preview.cues.isEmpty {
                    TimelineView(.periodic(from:.now,by:0.25)) { _ in
                        if let text = preview.cues.compactMap({ $0.text(at:player.currentTime().seconds) }).last,!text.isEmpty {
                            Text(text).font(.caption.weight(.medium)).foregroundStyle(.white)
                                .multilineTextAlignment(.center).padding(4)
                                .background(.black.opacity(0.8),in:.rect(cornerRadius:4)).padding(.bottom,18)
                        }
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
