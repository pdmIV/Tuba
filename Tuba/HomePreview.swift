@preconcurrency import AVFoundation
import SwiftUI

@MainActor @Observable
final class HomePreview {
    private(set) var active:String?
    private(set) var player:AVPlayer?
    @ObservationIgnored private var request:Task<Void,Never>?
    @ObservationIgnored private var audioGroup:AVMediaSelectionGroup?
    @ObservationIgnored private var captions:AVMediaSelectionGroup?
    private(set) var cues:[CaptionCue] = []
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
                var fallbackPage:Page?
                let source:MediaSource
                do {
                    source = try await MediaSource.resolve(clip,audio:false,alternate:false)
                } catch {
                    try Task.checkCancellation()
                    let loaded = try? await Catalog.shared.page(.related(clip.id))
                    guard let media = loaded?.media,media.id == clip.id else { throw error }
                    fallbackPage = loaded
                    source = try media.source(audioOnly:false)
                }
                guard let self,!Task.isCancelled,source.live != true else { return }
                let asset = AVURLAsset(url:source.url)
                let item = AVPlayerItem(asset:asset)
                item.preferredPeakBitRate = 900_000
                item.preferredForwardBufferDuration = 3
                let player = AVPlayer(playerItem:item)
                player.allowsExternalPlayback = false
                player.appliesMediaSelectionCriteriaAutomatically = false
                async let loadedAudio = try? asset.loadMediaSelectionGroup(for:.audible)
                async let loadedCaptions = try? asset.loadMediaSelectionGroup(for:.legible)
                if let audio = await loadedAudio,!audio.options.isEmpty {
                    guard !Task.isCancelled else { return }
                    self.audioGroup = audio
                    if let option = PreferredLanguage.bestAudioOption(in:audio) {
                        item.select(option,in:audio)
                    }
                }
                guard !Task.isCancelled else { return }
                self.player = player
                self.applySound()
                player.play()
                let group = await loadedCaptions
                guard !Task.isCancelled,self.player === player else { return }
                if let group,!group.options.isEmpty {
                    self.captions = group
                    self.applySound()
                } else {
                    if fallbackPage == nil {
                        fallbackPage = try? await Catalog.shared.page(.related(clip.id))
                    }
                    if let url = fallbackPage?.media?.captions {
                        let cues = (try? await CaptionCue.load(url)) ?? []
                        if !Task.isCancelled,self.player === player { self.cues = cues }
                    }
                }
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
        audioGroup = nil
        captions = nil
        cues = []
    }

    private func applySound() {
        player?.isMuted = muted
        if let audioGroup,let option = PreferredLanguage.bestAudioOption(in:audioGroup) {
            player?.currentItem?.select(option,in:audioGroup)
        }
        if let captions {
            let preferredCaption = PreferredLanguage.bestCaptionOption(in:captions)
            player?.currentItem?.select(muted ? preferredCaption : nil,in:captions)
        }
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
