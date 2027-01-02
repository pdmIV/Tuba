@preconcurrency import AVFoundation
import SwiftUI

@MainActor @Observable
final class HomePreview {
    struct Handoff {
        let player:AVPlayer
        let output:VideoOutput
        let source:MediaSource
        let ready:Bool
    }
    @ObservationIgnored private var prepared:MediaSource?
    @ObservationIgnored private var preparing:AVPlayer?
    @ObservationIgnored private var resolution:Task<MediaSource,Error>?
    private(set) var output = VideoOutput()
    @ObservationIgnored private var pixelWidth:CGFloat = 960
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

    static func previewSize(pixels:CGFloat,conserve:Bool) -> CGSize {
        let width:CGFloat = conserve || pixels <= 640 ? 640 : (pixels <= 960 ? 960 : 1280)
        return CGSize(width:width,height:width * 9 / 16)
    }

    func sizePreview(_ width:CGFloat) {
        guard width > 0,width.isFinite else { return }
        pixelWidth = width
        if let item = player?.currentItem { limit(item) }
    }

    private func limit(_ item:AVPlayerItem) {
        let conserve = ResourcePolicy.shared.conservePreviews
        item.preferredMaximumResolution = Self.previewSize(pixels:pixelWidth,conserve:conserve)
        item.preferredPeakBitRate = conserve ? 500_000 : 900_000
        item.preferredForwardBufferDuration = conserve ? 2 : 3
    }

    func policyChanged() {
        if !ResourcePolicy.shared.allowSpeculativeMedia { stop() }
        else if let item = player?.currentItem { limit(item) }
    }

    func show(_ clip:Clip?) {
        guard active != clip?.id else { return }
        stop()
        guard let clip else { return }
        active = clip.id
        request = Task { [weak self] in
            do {
                let policy = ResourcePolicy.shared
                try await Task.sleep(for:.milliseconds(policy.conservePreviews ? 950 : 550))
                guard policy.allowSpeculativeMedia else { return }
                var fallbackPage:Page?
                let media:MediaSource
                do {
                    try Task.checkCancellation()
                    let lookup = Task {
                        let source = try await MediaSource.resolve(clip,audio:false,alternate:false)
                        try Task.checkCancellation()
                        return await source.prioritizingAudio()
                    }
                    self?.resolution = lookup
                    media = try await lookup.value
                } catch {
                    try Task.checkCancellation()
                    self?.resolution = nil
                    let loaded = try? await Catalog.shared.page(.related(clip.id))
                    guard let fallback = loaded?.media,fallback.id == clip.id else { throw error }
                    fallbackPage = loaded
                    let source = try fallback.source(audioOnly:false)
                    media = await source.prioritizingAudio()
                }
                guard let self,!Task.isCancelled,self.active == clip.id,media.live != true else { return }
                self.resolution = nil
                self.prepared = media
                let asset = media.master?.asset() ?? AVURLAsset(url:media.url)
                let item = AVPlayerItem(asset:asset)
                self.limit(item)
                let player = AVPlayer(playerItem:item)
                self.preparing = player
                player.allowsExternalPlayback = false
                player.appliesMediaSelectionCriteriaAutomatically = false
                async let loadedAudio = try? asset.loadMediaSelectionGroup(for:.audible)
                async let loadedCaptions = try? asset.loadMediaSelectionGroup(for:.legible)
                let audio = await loadedAudio
                guard !Task.isCancelled,self.preparing === player else { return }
                self.audioGroup = audio
                self.preparing = nil
                self.output.layer.player = player
                self.player = player
                self.applySound()
                player.play()
                let group = await loadedCaptions
                guard !Task.isCancelled,self.player === player else { return }
                if let group,!group.options.isEmpty {
                    self.captions = group
                    self.applySound()
                } else {
                    // Avoid resolving captions for cards the viewer scrolls past.
                    try await Task.sleep(for:.milliseconds(900))
                    guard self.player === player,policy.allowSpeculativeMedia else { return }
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

    nonisolated static func resolveStartOffset(previewTime:Double?,savedPosition:Double?) -> Double? {
        let preview = previewTime.flatMap { $0.isFinite && $0 >= 1 ? $0 : nil }
        let saved = savedPosition.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        switch (preview,saved) {
        case (let p?,let s?): return max(p,s)
        case (let p?,nil): return p
        case (nil,let s?): return s
        case (nil,nil): return nil
        }
    }

    func resumeOffset(for id:String) -> Double? {
        guard active == id,
              let player,
              player.currentItem?.status == .readyToPlay else { return nil }
        return Self.resolveStartOffset(previewTime:player.currentTime().seconds,savedPosition:nil)
    }

    func take(for id:String) -> Handoff? {
        guard active == id,let prepared else { return nil }
        guard let incoming = player ?? preparing,let item = incoming.currentItem,
              item.status != .failed,incoming.status != .failed else { stop(); return nil }
        let ready = item.status == .readyToPlay && output.layer.isReadyForDisplay
        incoming.pause()
        if let captions { item.select(nil,in:captions) }
        let handoff = Handoff(player:incoming,output:output,source:prepared,ready:ready)
        // Transfer the layer and item together before cancelling preview work.
        output = VideoOutput()
        player = nil
        preparing = nil
        stop()
        return handoff
    }

    // A tap during source discovery can join the request the card started.
    func takeResolution(for id:String) -> Task<MediaSource,Error>? {
        guard active == id,let resolution else { return nil }
        self.resolution = nil
        stop()
        return resolution
    }

    func stop() {
        resolution?.cancel()
        resolution = nil
        request?.cancel()
        request = nil
        prepared = nil
        preparing?.replaceCurrentItem(with:nil)
        preparing = nil
        output.layer.player = nil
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

// A sublayer can move into Cinema without tearing down a decoded preview.
private struct PreviewSurface:UIViewRepresentable {
    let output:VideoOutput

    final class Host:UIView {
        weak var video:AVPlayerLayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let video,video.superlayer === layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context:Context) -> Host { Host() }
    func updateUIView(_ host:Host,context:Context) {
        let layer = output.layer
        guard host.video !== layer else { return }
        if host.video?.superlayer === host.layer { host.video?.removeFromSuperlayer() }
        host.video = layer
        host.layer.addSublayer(layer)
        host.setNeedsLayout()
    }
    static func dismantleUIView(_ host:Host,coordinator:()) {
        if host.video?.superlayer === host.layer { host.video?.removeFromSuperlayer() }
    }
}

struct HomePreviewPicture: View {
    @Environment(\.displayScale) private var scale
    let preview:HomePreview
    let player:AVPlayer

    var body:some View {
        PreviewSurface(output:preview.output)
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { width in
                if preview.player === player { preview.sizePreview(width * scale) }
            }
            .overlay(alignment:.bottom) {
                if preview.muted && !preview.cues.isEmpty {
                    TimelineView(.periodic(from:.now,by:0.25)) { _ in
                        let time = player.currentTime().seconds
                        if let text = preview.cues.reversed().lazy.compactMap({ $0.text(at:time) }).first,!text.isEmpty {
                            Text(text).font(.caption.weight(.medium)).foregroundStyle(.white)
                                .multilineTextAlignment(.center).padding(4)
                                .background(.black.opacity(0.8),in:.rect(cornerRadius:4)).padding(.bottom,18)
                        }
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
