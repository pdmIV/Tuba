@preconcurrency import AVFoundation
import MediaPlayer
import Observation
import YouTubeKit
import UIKit
import OSLog

struct MediaSource: Sendable {
    let url: URL
    let title: String?
    let label: String
    let adaptive: Bool
    var live:Bool?
    var master:AudioPriorityMaster?
    static func isAccessDenial(_ error:Error) -> Bool {
        guard let kit = error as? YouTubeKitError else { return false }
        switch kit {
        case .videoPrivate, .membersOnly, .videoAgeRestricted, .videoRegionBlocked, .videoUnavailable:
            return true
        default: return false
        }
    }

    static func resolve(_ clip: Clip, audio: Bool, alternate: Bool, page: Task<Page?, Never>? = nil) async throws -> Self {
        do { return try await primary(clip, audio:audio, alternate:alternate,needsTitle:page == nil) }
        catch {
            try Task.checkCancellation()
            if isAccessDenial(error) { throw error }
            guard let media = await page?.value?.media, media.id == clip.id else { throw error }
            try Task.checkCancellation()
            return try media.source(audioOnly:audio)
        }
    }
    // The watch request is already running for metadata. Only accept a
    // matching, playable HLS manifest here so a progressive file can't win
    // over adaptive playback. Keep the normal fallback for MP4-only videos.
    static func opening(_ clip:Clip,page:Task<Page?,Never>,
                        pending:Task<MediaSource,Error>? = nil) async throws -> Self {
        defer { pending?.cancel() }
        return try await firstPlayable(page:{
            guard let media = await page.value?.media,!Task.isCancelled else { return nil }
            return watchCandidate(media,for:clip.id)
        },primary:{
            if let pending {
                do { return try await pending.value }
                catch {
                    try Task.checkCancellation()
                    if isAccessDenial(error) { throw error }
                    guard let media = await page.value?.media,media.id == clip.id else { throw error }
                    return try media.source(audioOnly:false)
                }
            }
            return try await resolve(clip,audio:false,alternate:false,page:page)
        })
    }

    static func audioOpening(_ clip:Clip,page:Task<Page?,Never>) async throws -> Self {
        try await firstPlayable(page:{
            guard let media = await page.value?.media,media.id == clip.id,!Task.isCancelled,
                  media.status == "OK",media.live != true else { return nil }
            if let audio = try? media.source(audioOnly:true) { return audio }
            guard let manifest = watchCandidate(media,for:clip.id) else { return nil }
            let indexed = await manifest.prioritizingAudio()
            guard let url = indexed.master?.audioPlaylist(preferred:PreferredLanguage.resolvedCode()) else { return nil }
            return MediaSource(url:url,title:media.title,label:"Audio HLS",adaptive:false,live:false)
        },primary:{
            try await primary(clip,audio:true,alternate:false,needsTitle:false)
        })
    }

    static func watchCandidate(_ media:PublicMedia,for id:String) -> Self? {
        guard media.id == id,media.status == "OK",media.live != true,media.manifest != nil else { return nil }
        return try? media.source(audioOnly:false)
    }

    static func shortTitle(_ id:String) async -> String? {
        let video = YouTube(videoID:id,methods:[.local])
        return (try? await video.metadata)?.title
    }

    static func download(_ clip:Clip) async throws -> MediaSource {
        guard Clip.valid(clip.id),clip.live != true else { throw DownloadError.unsupported }
        let page = Task<Page?,Never> { try? await Catalog.shared.page(.related(clip.id)) }
        defer { page.cancel() }
        return try await withTaskCancellationHandler {
            let source = try await resolve(clip,audio:false,alternate:true,page:page)
            if !source.adaptive && source.live != true { return source }
            if let media = await page.value?.media,media.live != true,let url = media.combined {
                return MediaSource(url:url,title:media.title,label:"MP4",adaptive:false)
            }
            throw DownloadError.unsupported
        } onCancel: { page.cancel() }
    }
    private static func primary(_ clip: Clip, audio: Bool, alternate: Bool,needsTitle:Bool) async throws -> Self {
        #if DEBUG && targetEnvironment(simulator)
        if clip.id == "fixture" || clip.id == "shortA" || clip.id == "shortB" { return try await PlaybackFixture.makeMovie() }
        #endif
        if clip.id == Clip.sample.id {
            return Self(url: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8")!,
                        title: nil, label: "Apple HLS", adaptive: true)
        }
        guard Clip.valid(clip.id) else { throw PlaybackError.unsupported }
        let video = YouTube(videoID: clip.id, methods: [.local])
        try await video.checkAvailability()
        try Task.checkCancellation()
        if audio {
            guard clip.live != true else { throw PlaybackError.unsupported }
            let streams = try await video.streams.filter { $0.isNativelyPlayable }
            try Task.checkCancellation()
            guard let track = streams.filterAudioOnly().highestAudioBitrateStream() else { throw PlaybackError.unsupported }
            try await track.waitUntilAvailable()
            try Task.checkCancellation()
            return Self(url:track.url,title:nil,label:"Audio",adaptive:false,live:false)
        }
        let hls = try? await video.livestreams.first(where: { $0.streamType == .hls })
        try Task.checkCancellation()
        // During watch playback, the parallel page supplies the title.
        let title = needsTitle && !clip.short && clip.channel.isEmpty ? (try? await video.metadata)?.title : nil
        try Task.checkCancellation()
        if let hls,clip.live == true || !alternate {
            return Self(url:hls.url,title:title,label:clip.live == true ? "Live HLS" : "Adaptive HLS",adaptive:true)
        }
        if clip.live == true { throw PlaybackError.unsupported }
        let streams = try await video.streams.filter { $0.isNativelyPlayable }
        try Task.checkCancellation()
        let chosen = streams.filterVideoAndAudio().highestResolutionStream()
        guard let chosen else {
            if let hls { return Self(url: hls.url, title: title, label: "Adaptive HLS", adaptive: true) }
            throw PlaybackError.unsupported
        }
        try await chosen.waitUntilAvailable()
        try Task.checkCancellation()
        let format = chosen.videoResolution.map { "\($0)p" } ?? "Video"
        return Self(url: chosen.url, title: title, label: format, adaptive: false)
    }
}

enum PlaybackError: LocalizedError {
    case unsupported
    case unavailable(String, reason:String? = nil)
    var errorDescription: String? {
        switch self {
        case .unsupported: "No compatible stream is available for this video."
        case .unavailable("LOGIN_REQUIRED", let reason):
            if let reason, reason.localizedCaseInsensitiveContains("not a bot") {
                "YouTube asked to confirm you’re not a bot on this network. Try Web player (if signed in), Open in YouTube, or another network."
            } else if let reason, !reason.isEmpty {
                "YouTube requires sign-in: \(reason)"
            } else {
                "YouTube requires sign-in for this request."
            }
        case .unavailable("LIVE_STREAM_OFFLINE", _): "This livestream hasn’t started or is offline."
        case .unavailable(_, let reason):
            if let reason, !reason.isEmpty {
                "YouTube marked this video unavailable: \(reason)"
            } else {
                "YouTube marked this video unavailable."
            }
        }
    }
}

struct RecentStreams {
    private var entries:[(id:String,source:MediaSource,created:TimeInterval)] = []

    mutating func remember(_ source:MediaSource,id:String,now:TimeInterval) {
        entries.removeAll { $0.id == id || now - $0.created >= 60 }
        guard source.adaptive,source.live != true,source.master != nil else { return }
        entries.append((id,source,now))
        if entries.count > 3 { entries.removeFirst() }
    }

    mutating func take(_ id:String,now:TimeInterval) -> MediaSource? {
        entries.removeAll { now - $0.created >= 60 }
        guard let index = entries.firstIndex(where:{ $0.id == id }) else { return nil }
        return entries.remove(at:index).source
    }
}

@MainActor @Observable
final class Playback {
    private(set) var player = AVPlayer()
    private(set) var shortSlot:ShortSlot?
    private(set) var picture = VideoOutput()
    let shortsCache = ShortCache()
    var fullScreen = false
    private var beforeRotation:(expanded:Bool,fullScreen:Bool)?
    private var landscape = false

    func rotate(toLandscape value:Bool) {
        guard value != landscape else { return }
        landscape = value
        if !value {
            if let previous = beforeRotation {
                fullScreen = previous.fullScreen
                expanded = previous.expanded
            }
            beforeRotation = nil
        } else if let clip = current, !clip.short, !inShorts, shortSession == nil,
                  !picture.active, expanded {
            beforeRotation = (expanded,fullScreen)
            expanded = true
            fullScreen = true
        }
    }

    func minimize() {
        beforeRotation = nil
        expanded = false
        fullScreen = false
    }

    let library: Library
    @ObservationIgnored private weak var account:YouTubeAccount?
    var current: Clip?
    var expanded = false
    var playing = false
    var loading = false
    private(set) var wantsPlayback = false {
        didSet { if !wantsPlayback { releaseStartupWaiters() } }
    }
    private var waitingForData = false
    private(set) var seekTarget:Double?
    private(set) var seekFailed = false
    private(set) var buffered:[ClosedRange<Double>] = []
    @ObservationIgnored private var discussionPulse:AsyncStream<Void>.Continuation?
    @ObservationIgnored private var lastBufferGrowth:TimeInterval?
    var hasRecentBufferGrowth:Bool {
        guard let lastBufferGrowth else { return false }
        return ProcessInfo.processInfo.systemUptime - lastBufferGrowth <= 2
    }

    // Piggyback on the playback clock. A paused player never needs a
    // separate timer to check whether it should fetch more comments.
    func discussionTicks() -> AsyncStream<Void> {
        discussionPulse?.finish()
        let (ticks,pulse) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        discussionPulse = pulse
        return ticks
    }
    var buffering:Bool { !loading && error == nil && (seekTarget != nil || (wantsPlayback && waitingForData)) }
    var error: String?
    var elapsed = 0.0
    private(set) var videoSize:CGSize = .zero
    var duration = 0.0
    private var liveTimeline = false
    var isLive:Bool { current?.live ?? liveTimeline }
    var format = ""
    var adaptive = false
    private(set) var audioOnly = false
    @ObservationIgnored private var audioTimeout:Task<Void,Never>?
    var repeatOne = false
    var inShorts = false
    var shortSession: ShortSession?
    private(set) var boostRestoreRate: Float?
    var autoplay = UserDefaults.standard.bool(forKey: "autoplay") {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") }
    }
    var preferredLanguage = PreferredLanguage.stored() {
        didSet {
            let normalized = PreferredLanguage.normalize(preferredLanguage)
            if preferredLanguage != normalized {
                preferredLanguage = normalized
                return
            }
            PreferredLanguage.setStored(normalized)
            applyLanguagePreference()
        }
    }
    let discussion = DiscussionBuffer()
    var related = Page()
    var chapters:[Chapter] {
        guard related.chapters.isEmpty,let current,!library.privateMode,!isLive else { return related.chapters }
        return library.transcriptInsights.chapters(for:current.id)
    }
    var loadingUpNext = false
    private(set) var previewVideo:URL?
    private(set) var previewSheets:[ScrubSheet] = []
    var upNext:[Clip] {
        related.clips.filter { clip in
            clip.id != current?.id && suggested(clip)
        }
    }
    private func suggested(_ clip:Clip) -> Bool {
        !clip.short && !library.data.hidden.contains(clip.id) && !library.membersOnly.contains(clip.id) && !disliked(clip)
    }
    private func disliked(_ clip:Clip) -> Bool {
        library.data.disliked?.contains(clip.id) == true || account?.ratings[clip.id] == .dislike
    }
    var speed: Float = 1 {
        didSet {
            guard speed != oldValue else { return }
            player.defaultRate = isLive ? 1 : speed
            guard !isLive,wantsPlayback,seekTarget == nil,player.rate > 0 else { return }
            boostRestoreRate = nil
            if !resyncVideo() { player.rate = speed }
        }
    }
    var height = 0 { didSet { applyQuality() } }
    var skipSponsors = UserDefaults.standard.bool(forKey:"sponsors") {
        didSet {
            UserDefaults.standard.set(skipSponsors, forKey:"sponsors")
            loadSegments(current?.id)
        }
    }
    var undoTime: Double?
    @ObservationIgnored private var ranges = [SponsorRange]()
    @ObservationIgnored private var sponsorRequest: Task<Void,Never>?
    @ObservationIgnored private var undoTask: Task<Void,Never>?
    var sleepUntil: Date?
    @ObservationIgnored private var timerTask: Task<Void,Never>?
    @ObservationIgnored private var request: Task<Void,Never>?
    @ObservationIgnored private var watchPage: Task<Page?,Never>?
    @ObservationIgnored private var details: Task<Void,Never>?
    @ObservationIgnored private var suggestions: Task<Void,Never>?
    @ObservationIgnored private var artworkRequest:Task<Void,Never>?
    @ObservationIgnored private var scrubSource:Task<URL?,Never>?
    @ObservationIgnored private var sizeStatus:NSKeyValueObservation?
    @ObservationIgnored private var indexedSource:MediaSource?
    @ObservationIgnored private var recentStreams = RecentStreams()
    @ObservationIgnored private var streamSession:UUID?
    @ObservationIgnored private var displayStatus:NSKeyValueObservation?
    @ObservationIgnored private var startupWaiters:[UUID:AsyncStream<Void>.Continuation] = [:]
    @ObservationIgnored private var startupTime:TimeInterval?
    @ObservationIgnored private var expeditedStart = false
    @ObservationIgnored private var previewLimits = false
    @ObservationIgnored private var startupPath = "cold"
    var startupSamples = StartupSamples()
    private static let startupLog = Logger(subsystem:"io.github.pdmiv.Tuba",category:"Startup")
    private(set) var startupComplete = false

    private func milestone(_ stage:String) {
        guard let startupTime else { return }
        let ms = Int((ProcessInfo.processInfo.systemUptime - startupTime) * 1000)
        let path = startupPath
        if stage == "frame-ready",!library.privateMode {
            startupSamples.record(path:path,milliseconds:ms)
        }
        Self.startupLog.info("Playback \(path,privacy:.public) \(stage,privacy:.public) \(ms) ms")
    }
    @ObservationIgnored private var itemStatus: NSKeyValueObservation?
    @ObservationIgnored private var bufferStatus:NSKeyValueObservation?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var clock: Any?
    @ObservationIgnored private var playerEpoch = UUID()
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var backgroundGeneration:UUID?
    @ObservationIgnored private var seekID:UUID?
    @ObservationIgnored private var startOffset = 0.0
    @ObservationIgnored private var retried = false
    @ObservationIgnored private var wantsResume = false
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var lesson = FlowWatch()
    @ObservationIgnored private var watchReporter = YouTubeWatchReporter()
    @ObservationIgnored private var lastSave = 0.0

    init(library: Library,account:YouTubeAccount? = nil) {
        self.library = library
        self.account = account
        configurePlayer()
        observePlayer()
        observeNotifications()
        commands()
    }

    private func configurePlayer() {
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.allowsExternalPlayback = true
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true
        player.isMuted = false
        setLanguageCriteria()
    }

    // Stop the old audio clock before handing control to the incoming player.
    // A parked item never changes players, so it keeps its decoder and buffer.
    private func switchSurface(to clip:Clip,allowPool:Bool,previewPlayer:AVPlayer?) -> AVPlayerItem? {
        let incoming = allowPool ? shortsCache.pool.take(clip.id) : nil
        let previous = shortSlot
        shortSlot = nil
        let keepPrevious = allowPool && previous?.id != clip.id &&
            previous.map { shortsCache.canPark($0.id) } == true &&
            player.currentItem?.status == .readyToPlay && !isLive
        if incoming != nil || keepPrevious || previewPlayer != nil {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            if let clock { player.removeTimeObserver(clock); self.clock = nil }
            player.isMuted = true
            playing = false
            if keepPrevious,let previous,let item = player.currentItem {
                shortsCache.pool.park(previous,item:item,rewind:true)
            } else {
                previous?.releasePlayer()
                player.replaceCurrentItem(with:nil)
            }
            player = previewPlayer ?? incoming?.player ?? shortsCache.pool.acquire()
            player.appliesMediaSelectionCriteriaAutomatically = true
            configurePlayer()
            observePlayer()
        } else {
            previous?.releasePlayer()
            player.replaceCurrentItem(with:nil)
        }
        if inShorts && clip.short {
            shortSlot = incoming ?? ShortSlot(id:clip.id,player:player)
        }
        return incoming?.player.currentItem
    }
    func prepareShorts(_ clips:[Clip],initial:String) {
        guard shortsCache.enabled,let index = clips.firstIndex(where:{ $0.id == initial }) else { return }
        shortsCache.move(clips,at:index)
        _ = shortsCache.current(clips[index])
    }
    func toggleAudioOnly() {
        guard let current,!inShorts,!isLive,!picture.active else { return }
        let time = player.currentTime().seconds
        let position = seekTarget ?? (time.isFinite && !loading && error == nil ? time : elapsed)
        let resume = wantsPlayback || error != nil
        audioOnly.toggle()
        play(current,at:position,show:false)
        if !resume { pause() }
    }

    private func watchAudioStartup(_ token:UUID) {
        audioTimeout?.cancel()
        audioTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            guard let self,self.generation == token,self.audioOnly,!self.startupComplete,self.error == nil,
                  self.loading || self.seekTarget != nil || self.wantsPlayback else { return }
            self.elapsed = self.seekTarget ?? self.elapsed
            self.generation = UUID()
            self.request?.cancel()
            self.resetTimeline()
            self.player.pause()
            self.player.replaceCurrentItem(with:nil)
            self.playing = false
            self.loading = false
            self.wantsPlayback = false
            self.error = "Audio timed out. Retry or return to video."
        }
    }

    func play(_ clip: Clip, at offset: Double? = nil, show: Bool = true, retry: Bool = false,preview:HomePreview? = nil) {
        if show && clip.short && !expanded && !inShorts {
            prepareShorts([clip],initial:clip.id)
            shortSession = ShortSession(clips:[clip],initial:clip.id,start:offset ?? 0)
            return
        }
        if clip.live == true || clip == .sample { audioOnly = false }
        let audio = audioOnly && !inShorts
        let autoStart = !audio || !retry || wantsPlayback
        let rendition = audio && !retry && current?.id == clip.id
            ? indexedSource?.master?.audioPlaylist(preferred:PreferredLanguage.resolvedCode(for:preferredLanguage)) : nil
        let began = ProcessInfo.processInfo.systemUptime
        if !retry { startupTime = began }
        startupComplete = false
        releaseStartupWaiters()
        endBoost()
        if retry || error != nil {
            shortsCache.discard(clip.id)
            _ = recentStreams.take(clip.id,now:began)
        }
        let cached = inShorts && !retry ? shortsCache.current(clip) : nil
        if !retry {
            if current?.id != clip.id {
                flushWatchProgress(state: .paused)
                finishLesson()
                if inShorts && cached == nil { watchPage?.cancel() }
            }
            savePosition()
        }
        request?.cancel()
        let token = UUID()
        generation = token
        // Falling back to the untouched HLS index should still allow the
        // existing alternate-source retry if the native stream also fails.
        retried = retry && indexedSource == nil
        wantsResume = false
        player.pause()
        playing = false
        resetTimeline()
        if audio { watchAudioStartup(token) }
        var original = retry && !audio ? indexedSource : nil
        original?.master = nil
        indexedSource = nil
        let localFile = library.downloads.file(for:clip.id)
        if !inShorts || !clip.short { shortsCache.clear() }
        if localFile != nil { shortsCache.pool.discard(clip.id) }
        let regular = !retry && !inShorts && !clip.short && !audioOnly && clip.live != true &&
            localFile == nil && Clip.valid(clip.id)
        let handoff = regular && current == nil && !picture.active ? preview?.take(for:clip.id) : nil
        if let handoff { picture = handoff.output }
        let session = account?.sessionID
        if streamSession != session || library.privateMode {
            recentStreams = RecentStreams()
            streamSession = session
        }
        let reusable = regular && !library.privateMode && handoff == nil
            ? recentStreams.take(clip.id,now:began) : nil
        let pending = regular && current == nil && handoff == nil && reusable == nil
            ? preview?.takeResolution(for:clip.id) : nil
        if retry { startupPath = "retry" }
        else if localFile != nil { startupPath = "local" }
        else if let handoff { startupPath = handoff.ready ? "preview" : "preview-source" }
        else if pending != nil { startupPath = "preview-lookup" }
        else if reusable != nil { startupPath = "recent" }
        else { startupPath = inShorts ? "short" : "cold" }
        let promoted = switchSurface(to:clip,allowPool:cached != nil && localFile == nil,previewPlayer:handoff?.player)
        if current?.id != clip.id || retry || error != nil {
            if !inShorts { watchPage?.cancel() }
            watchPage = nil
            details?.cancel()
            suggestions?.cancel()
            loadingUpNext = Clip.valid(clip.id) && !clip.short
            loadSegments(clip.id)
            related = Page()
            previewVideo = nil
            previewSheets = []
            artwork = nil
            if Clip.valid(clip.id) { loadDetails(clip,cached:cached?.page,deferPage:handoff != nil || reusable != nil || localFile != nil) }
        }
        if current?.id != clip.id { discussion.reset() }
        current = clip
        error = nil
        format = ""
        adaptive = false
        liveTimeline = false
        loading = true
        wantsPlayback = autoStart
        duration = 0
        let start = offset ?? (library.privateMode ? nil : library.data.position[clip.id]) ?? 0
        startOffset = clip.live != true && start.isFinite ? max(0,start) : 0
        lesson.anchor(startOffset)
        elapsed = startOffset
        lastSave = startOffset
        if !retry && clip.id != Clip.sample.id && Clip.valid(clip.id) && clip.live != true && !clip.short {
            watchReporter.begin(videoID: clip.id, at: startOffset)
        } else if !retry {
            watchReporter.reset()
        }
        if show {
            expanded = true
            if landscape && !clip.short && beforeRotation == nil {
                beforeRotation = (true,fullScreen)
                fullScreen = true
            }
        }
        nowPlaying()
        request = Task { [weak self] in
            guard let self,!Task.isCancelled else { pending?.cancel(); return }
            do {
                var media:MediaSource
                var prepared:AVPlayerItem?
                if let local = localFile {
                    media = MediaSource(url:local,title:nil,label:audio ? "Downloaded audio" : "Downloaded MP4",adaptive:false,live:false)
                    if audio {
                        let asset = AVURLAsset(url:local)
                        let composition = AVMutableComposition()
                        guard let track = try await asset.loadTracks(withMediaType:.audio).first,
                              let output = composition.addMutableTrack(withMediaType:.audio,preferredTrackID:kCMPersistentTrackID_Invalid)
                        else { throw PlaybackError.unsupported }
                        let range = try await track.load(.timeRange)
                        try output.insertTimeRange(range,of:track,at:.zero)
                        prepared = AVPlayerItem(asset:composition)
                    }
                } else if let rendition {
                    media = MediaSource(url:rendition,title:nil,label:"Audio HLS",adaptive:false,live:false)
                } else if let original {
                    media = original
                } else if let handoff {
                    media = handoff.source
                    prepared = handoff.player.currentItem
                } else if let reusable {
                    media = reusable
                } else if let cached {
                    do {
                        let source = try await cached.source.value
                        try Task.checkCancellation()
                        prepared = promoted ?? cached.takeItem(source)
                        media = source
                    } catch {
                        try Task.checkCancellation()
                        shortsCache.discard(clip.id)
                        guard cached.speculative else { throw error }
                        media = try await MediaSource.resolve(clip,audio:false,alternate:false,page:watchPage)
                    }
                } else if audio,!retry,let watchPage {
                    media = try await MediaSource.audioOpening(clip,page:watchPage)
                } else if regular,let watchPage {
                    media = try await MediaSource.opening(clip,page:watchPage,pending:pending)
                } else {
                    media = try await MediaSource.resolve(clip, audio:audio,alternate:retry,page:watchPage)
                }
                guard token == generation,!Task.isCancelled else { return }
                milestone("source")
                if prepared == nil && handoff == nil && !retry && !isLive && (!audioOnly || inShorts) {
                    media = await media.prioritizingAudio()
                }
                guard token == generation, !Task.isCancelled else { return }
                // AVAssetResourceLoader keeps a weak delegate. Retain the index
                // until this item leaves playback, with the original URL for retry.
                milestone("manifest")
                if regular,reusable == nil,!isLive,!library.privateMode,session == account?.sessionID {
                    recentStreams.remember(media,id:clip.id,now:began)
                }
                indexedSource = media.master == nil ? nil : media
                if let title = media.title { current?.title = title }
                if let live = media.live { current?.live = live }
                format = media.label
                adaptive = media.adaptive
                let item = prepared ?? AVPlayerItem(asset:media.master?.asset() ?? AVURLAsset(url:media.url))
                if !media.url.isFileURL && !isLive {
                    item.preferredForwardBufferDuration = inShorts ? 4 : 3
                }
                if handoff != nil {
                    if abs(item.currentTime().seconds - startOffset) < 0.25 { startOffset = 0 }
                    // Keep a decoded preview stable through the transition. A
                    // different resume point needs fresh segments at full quality.
                    previewLimits = handoff?.ready == true && startOffset == 0 && height == 0 && wantsPlayback
                    if !previewLimits { item.preferredPeakBitRate = 0 }
                }
                observeItem(item,token:token)
                if player.currentItem !== item { player.replaceCurrentItem(with:item) }
                if !previewLimits { applyQuality() }
                measureFirstFrame(token:token)
                if inShorts { shortsCache.warmNeighbors() }
                // AVPlayer's language criteria are already set. Resolve the more
                // specific track match in parallel with item preparation.
                await selectPreferredAudio(on:item,token:token)
            } catch {
                guard token == generation, !Task.isCancelled else { return }
                loading = false
                wantsPlayback = false
                if let kit = error as? YouTubeKitError,case .membersOnly = kit,!library.privateMode {
                    library.membersOnly.insert(clip.id)
                }
                if let e = error as? URLError, e.code == .timedOut { self.error = "YouTube timed out. Try again." }
                else if let kit = error as? YouTubeKitError, let message = kit.errorDescription { self.error = message }
                else if error is PlaybackError { self.error = error.localizedDescription }
                else { self.error = "Couldn’t open this stream. It may require sign-in or be unavailable." }
            }
        }
    }
    private func measureFirstFrame(token:UUID) {
        guard (!audioOnly || inShorts),expanded || inShorts else { return }
        let layer = shortSlot?.layer ?? picture.layer
        displayStatus = layer.observe(\.isReadyForDisplay,options:[.initial,.new]) { @Sendable [weak self] _,_ in
            Task { @MainActor [weak self] in
                guard let self,self.generation == token else { return }
                self.recordFrameIfReady()
            }
        }
    }

    func recordFrameIfReady() {
        guard displayStatus != nil,!loading,seekTarget == nil,
              shortSlot != nil || picture.mounted,player.currentItem?.status == .readyToPlay else { return }
        let surface = shortSlot?.layer ?? picture.layer
        guard surface.player === player,surface.isReadyForDisplay else { return }
        milestone("frame-ready")
        displayStatus?.invalidate()
        displayStatus = nil
    }

    private func releaseStartupWaiters() {
        for waiter in startupWaiters.values { waiter.finish() }
        startupWaiters.removeAll()
    }

    // Optional work yields to playback. A paused player should still expose
    // metadata, comments and scrub previews without requiring a resume.
    func waitForStartup(_ id:String) async throws {
        while current?.id == id && !startupComplete && wantsPlayback && error == nil {
            try Task.checkCancellation()
            let key = UUID()
            let (events,continuation) = AsyncStream<Void>.makeStream()
            startupWaiters[key] = continuation
            defer { startupWaiters[key] = nil }
            for await _ in events { }
        }
        try Task.checkCancellation()
        guard current?.id == id else { throw CancellationError() }
    }

    private func loadDetails(_ clip:Clip,cached:Task<Page?,Never>?,deferPage:Bool) {
        let page = cached ?? Task<Page?,Never> { [weak self] in
            if deferPage {
                do { try await self?.waitForStartup(clip.id) } catch { return nil }
            }
            guard !Task.isCancelled else { return nil }
            return try? await Catalog.shared.page(.related(clip.id))
        }
        watchPage = page
        artworkRequest?.cancel()
        artworkRequest = Task { [weak self] in
            do { try await self?.waitForStartup(clip.id) } catch { return }
            if let url = clip.thumbnail,let image = await ArtworkCache.shared.image(for:url),
               !Task.isCancelled,self?.current?.id == clip.id {
                self?.artwork = Self.makeArtwork(image)
                self?.nowPlaying()
            }
        }
        details = Task { [weak self] in
            if let meta = await WatchPageCoalescer.shared.cached(clip.id),
               !Task.isCancelled, self?.current?.id == clip.id {
                if let date = meta.published { self?.current?.published = date }
                if clip.live == nil, let live = meta.live { self?.current?.live = live }
                if self?.related.tags.isEmpty == true { self?.related.tags = meta.tags }
                if let category = meta.category { self?.current?.category = category }
            }
            do { try await self?.waitForStartup(clip.id) } catch { return }
            if var result = await page.value, !Task.isCancelled, self?.current?.id == clip.id {
                if let category = result.media?.category { self?.current?.category = category }
                if let views = result.media?.views { self?.current?.views = views }
                if let date = result.media?.published { self?.current?.published = date }
                if let title = result.media?.title { self?.current?.title = title }
                if let live = result.media?.live { self?.current?.live = live }
                self?.previewVideo = result.media?.combined
                self?.previewSheets = result.media?.previewSheets ?? []
                result.media = nil
                result.clips.removeAll { $0.id == clip.id }
                if !result.owner.isEmpty && result.ownerID.hasPrefix("UC") {
                    let previousCreator = self?.current?.creator
                    let previousCollaborators = self?.current?.collaborators ?? []
                    self?.current?.channel = result.owner
                    self?.current?.channelID = result.ownerID
                    if let creator = result.creator {
                        self?.current?.creator = previousCreator?.merging(creator) ?? creator
                    }
                    if result.collaborators.isEmpty {
                        self?.current?.collaborators = nil
                    } else {
                        self?.current?.collaborators = result.collaborators.map { incoming in
                            let match = previousCollaborators.first { prev in
                                (!prev.id.isEmpty && prev.id == incoming.id)
                                    || prev.name.caseInsensitiveCompare(incoming.name) == .orderedSame
                            }
                            let merged = match?.creator?.merging(incoming.creator) ?? incoming.creator
                            return ChannelReference(id:incoming.id,name:incoming.name,creator:merged)
                        }
                    }
                }
                self?.related = result
                if let active = self?.current,active.id == clip.id,active.musicTrack {
                    self?.library.flow.recordRelatedMusic(active,related:result.clips)
                }
                self?.nowPlaying()
            }
            guard let self,!Task.isCancelled,self.current?.id == clip.id else { return }
            if (clip.short && self.current?.shortTitle == nil) ||
                (!clip.short && clip.channel.isEmpty && self.current?.title == clip.title && self.related.owner.isEmpty) {
                // If neither the reel nor the public watch page provided a title,
                // recover it without blocking stream resolution or a later swipe.
                if let title = await MediaSource.shortTitle(clip.id),!Task.isCancelled,
                   self.current?.id == clip.id,(!clip.short || self.current?.shortTitle == nil) {
                    self.current?.title = title
                    self.nowPlaying()
                }
            }
            if self.loadingUpNext && self.upNext.isEmpty { self.retryUpNext(self.current ?? clip) }
            else { self.loadingUpNext = false }
        }
    }
    func discussionSource(for id:String) async -> Page {
        guard current?.id == id else { return Page() }
        if related.commentsToken != nil { return related }
        return await watchPage?.value ?? related
    }
    func transcriptSource(for id:String) -> Task<Page?,Never>? {
        current?.id == id ? watchPage : nil
    }
    func scrubVideoSource(for id:String) async -> URL? {
        guard let clip = current,clip.id == id,Clip.valid(id),!isLive,adaptive || audioOnly else { return nil }
        if let previewVideo { return previewVideo }
        if let scrubSource { return await scrubSource.value }
        let page = watchPage
        let task = Task<URL?,Never> {
            if let url = await page?.value?.media?.combined { return url }
            guard !Task.isCancelled,
                  let source = try? await MediaSource.resolve(clip,audio:false,alternate:true,page:page),
                  !source.adaptive,source.live != true else { return nil }
            return source.url
        }
        scrubSource = task
        return await task.value
    }
    func retryUpNext(_ clip:Clip) {
        suggestions?.cancel()
        loadingUpNext = true
        let previous = related
        suggestions = Task { [weak self] in
            @MainActor func usable(_ rows:[Clip]) -> [Clip] {
                guard let self else { return [] }
                return rows.filter { $0.id != clip.id && self.suggested($0) }
            }
            var rows = [Clip]()
            if previous.token != nil && !previous.version.isEmpty,
               let page = try? await Catalog.shared.page(.related(clip.id),after:previous) {
                rows = usable(page.clips)
            }
            if rows.isEmpty,!Task.isCancelled,clip.channelID.hasPrefix("UC"),
               let page = try? await Catalog.shared.page(.channel(clip.channelID)) {
                rows = usable(page.clips).map { value in
                    var item = value
                    item.channel = clip.channel
                    item.channelID = clip.channelID
                    item.creator = page.creator ?? clip.creator
                    return item
                }
            }
            if rows.isEmpty,!Task.isCancelled {
                let title = clip.title == "YouTube video" ? "" : clip.title
                let query = String([clip.channel,title].filter { !$0.isEmpty }.joined(separator:" ").prefix(100))
                if !query.isEmpty,let page = try? await Catalog.shared.page(.search(query)) { rows = usable(page.clips) }
            }
            guard let self,!Task.isCancelled,self.current?.id == clip.id else { return }
            self.related.clips = Array(rows.prefix(20))
            self.loadingUpNext = false
            self.nowPlaying()
        }
    }
    func resume() {
        guard current != nil,error == nil || player.currentItem?.status == .readyToPlay else { return }
        wantsPlayback = true
        guard !loading,seekTarget == nil,player.currentItem?.status == .readyToPlay else { return }
        if !isLive,duration > 0,elapsed >= duration - 0.25 {
            seek(0)
            return
        }
        startAtCurrentPosition()
    }
    // A contiguous range covering the playhead is required. Summing ranges
    // across a seek gap can make a nearly empty buffer look full.
    nonisolated static func hasStartupBuffer(_ ranges:[ClosedRange<Double>],at time:Double,
                                             speed:Float,preview:Bool) -> Bool {
        guard time.isFinite,time >= 0,speed.isFinite,speed > 0 else { return false }
        let required = (preview ? 1.0 : 2.0) * max(1,Double(speed))
        return ranges.contains { $0.contains(time) && $0.upperBound - time >= required }
    }

    private func expediteBufferedStart() {
        guard !startupComplete,!expeditedStart,!loading,wantsPlayback,error == nil,
              !inShorts,!isLive,!audioOnly,seekTarget == nil,!seekFailed,
              !player.isExternalPlaybackActive,player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              player.reasonForWaitingToPlay == .toMinimizeStalls,
              let item = player.currentItem,item.status == .readyToPlay,!item.isPlaybackBufferEmpty,
              Self.hasStartupBuffer(buffered,at:item.currentTime().seconds,speed:speed,preview:previewLimits)
        else { return }
        expeditedStart = true
        player.playImmediately(atRate:speed)
    }

    private func startAtCurrentPosition() {
        guard wantsPlayback,seekTarget == nil,player.currentItem?.status == .readyToPlay else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
            error = nil
            player.defaultRate = isLive ? 1 : speed
            if inShorts,shortSlot?.consumePreroll() == true,!isLive,speed == 1 {
                player.playImmediately(atRate:1)
            } else {
                player.play()
            }
        } catch { loading = false; wantsPlayback = false; self.error = "Couldn’t activate audio output." }
    }
    func beginBoost() -> Bool {
        guard boostRestoreRate == nil,seekTarget == nil, player.currentItem?.status == .readyToPlay,
              player.rate > 0, !inShorts, !isLive else { return false }
        boostRestoreRate = player.rate
        player.rate = 2
        nowPlaying()
        return true
    }
    func endBoost() {
        guard let previous = boostRestoreRate else { return }
        boostRestoreRate = nil
        if player.rate > 0 { player.rate = previous }
        nowPlaying()
    }
    func skip(_ amount: Double) {
        guard player.currentItem?.status == .readyToPlay, duration > 0 else { return }
        let now = player.currentTime().seconds
        seek((seekTarget ?? (now.isFinite ? now : elapsed)) + amount)
    }
    func pause() {
        endBoost()
        wantsResume = false
        wantsPlayback = false
        player.pause()
        flushWatchProgress(state: .paused)
        savePosition()
        nowPlaying()
    }
    func toggle() {
        if wantsPlayback { pause() } else { resume() }
    }
    func enteredBackground() {
        backgroundGeneration = current == nil ? nil : generation
    }
    func returnedToForeground() {
        let sameItem = backgroundGeneration == generation
        backgroundGeneration = nil
        guard sameItem,wantsPlayback,player.timeControlStatus == .playing else { return }
        resyncVideo()
    }
    // Re-prime both tracks on the same item clock, never the one-second UI sample.
    @discardableResult
    func resyncVideo() -> Bool {
        guard current != nil,!isLive,!audioOnly,!picture.active,!player.isExternalPlaybackActive,
              !loading,error == nil,seekTarget == nil,player.currentItem?.status == .readyToPlay else { return false }
        let position = player.currentTime().seconds
        guard position.isFinite,position >= 0,duration > position + 0.25 else { return false }
        seek(position)
        return true
    }
    func seek(_ seconds: Double) {
        guard current != nil,seconds.isFinite,!isLive else { return }
        let target = max(0,duration > 0 ? min(seconds,duration) : seconds)
        guard !loading,player.currentItem?.status == .readyToPlay else {
            if loading {
                startOffset = target
                watchReporter.anchor(at: target)
            }
            return
        }
        // Pause transport only. User intent may change while the seek is in flight.
        if seekTarget == nil {
            let actual = player.currentTime().seconds
            if actual.isFinite {
                elapsed = max(0,actual)
                lesson.sample(elapsed,rate:Double(player.rate > 0 ? player.rate : speed))
            }
            flushWatchProgress(state: .paused)
        }
        boostRestoreRate = nil
        player.pause()
        lesson.anchor(target)
        watchReporter.anchor(at: target)
        let id = UUID()
        seekID = id
        seekTarget = target
        seekFailed = false
        player.seek(to:CMTime(seconds:target,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { @Sendable [weak self] finished in
            Task { @MainActor in
                guard let self,self.seekID == id else { return }
                self.seekID = nil
                self.seekTarget = nil
                let actual = self.player.currentTime().seconds
                if actual.isFinite { self.elapsed = max(0,actual) }
                else if finished { self.elapsed = target }
                self.lesson.anchor(self.elapsed)
                self.watchReporter.anchor(at:self.elapsed)
                self.seekFailed = !finished
                if finished,self.duration > 0,self.elapsed >= self.duration,self.wantsPlayback {
                    self.pause()
                    return
                }
                if finished { self.savePosition() }
                // Superseded completions returned above. Respect pause/interruption
                // even when the user changed intent after the seek began.
                self.recordFrameIfReady()
                if self.wantsPlayback { self.startAtCurrentPosition() }
                self.nowPlaying()
            }
        }
    }
    private func resetTimeline() {
        audioTimeout?.cancel()
        audioTimeout = nil
        expeditedStart = false
        previewLimits = false
        displayStatus?.invalidate()
        displayStatus = nil
        seekID = nil
        seekTarget = nil
        seekFailed = false
        waitingForData = false
        buffered = []
        lastBufferGrowth = nil
        scrubSource?.cancel()
        scrubSource = nil
        sizeStatus?.invalidate()
        sizeStatus = nil
        videoSize = .zero
        itemStatus?.invalidate()
        itemStatus = nil
        bufferStatus?.invalidate()
        bufferStatus = nil
        player.currentItem?.cancelPendingSeeks()
    }
    func goLive() {
        guard isLive,let item = player.currentItem,item.status == .readyToPlay else { return }
        player.seek(to:.positiveInfinity)
        if !wantsPlayback { resume() }
    }
    func enqueue(_ clip: Clip, first: Bool = false) {
        var list = library.data.queue.filter { $0.id != clip.id }
        list.insert(clip, at: first ? 0 : list.count)
        library.data.queue = list
        nowPlaying()
    }
    var nextClip: Clip? { inShorts ? nil : (library.data.queue.first ?? (autoplay ? upNext.first : nil)) }
    func next() {
        guard let clip = nextClip else { return }
        library.data.queue.removeAll { $0.id == clip.id }
        play(clip, at: 0, show: false)
    }
    private func completeShortIfNeeded() {
        guard let current,current.short,!isLive,!disliked(current),let event = lesson.completeShort(duration:duration) else { return }
        library.flow.record(event,clip:current,description:related.description,tags:related.tags)
    }

    private func finishLesson() {
        defer { lesson = FlowWatch() }
        guard let current, current != .sample, !library.privateMode,!disliked(current) else { return }
        if seekTarget == nil,player.currentItem?.status == .readyToPlay {
            lesson.sample(player.currentTime().seconds,rate:Double(speed))
        }
        if !isLive,duration > 0 {
            let interrupted = error != nil || loading || duration < 30
            library.flow.listen(current,fraction:lesson.peak/duration,tags:related.tags,interrupted:interrupted)
        }
        guard library.flow.enabled else { return }
        if !isLive,let event = lesson.signal(duration:duration,short:current.short,interrupted:error != nil || loading) {
            library.flow.record(event,clip:current,description:related.description,tags:related.tags)
            let isWatch:Bool
            if case .watch = event { isWatch = true } else { isWatch = false }
            let isSkip:Bool
            if case .skip = event { isSkip = true } else { isSkip = false }
            if isWatch || isSkip {
                library.homeQuality.recordOutcome(
                    clip:current,
                    lane:library.flow.origin(for:current.id),
                    positive:isWatch,
                    skipped:isSkip,
                    tags:related.tags,corpus:library.flow.state.home.corpus
                )
            }
        }
    }
    func close() {
        flushWatchProgress(state: .paused)
        finishLesson()
        beforeRotation = nil
        fullScreen = false
        shortsCache.clear()
        indexedSource = nil
        shortSlot?.layer.player = nil
        shortSlot = nil
        picture.stop()
        audioOnly = false
        pause()
        watchReporter.reset()
        generation = UUID()
        request?.cancel(); artworkRequest?.cancel(); details?.cancel(); suggestions?.cancel(); watchPage?.cancel(); watchPage = nil
        loadingUpNext = false
        loadSegments(nil)
        resetTimeline()
        player.replaceCurrentItem(with: nil)
        previewSheets = []; previewVideo = nil
        discussion.reset()
        discussionPulse?.finish()
        discussionPulse = nil
        current = nil; expanded = false; loading = false; playing = false
        setSleep(0)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func loadSegments(_ id: String?) {
        sponsorRequest?.cancel()
        undoTask?.cancel()
        ranges = []
        undoTime = nil
        guard let id, skipSponsors, !library.privateMode else { return }
        sponsorRequest = Task { [weak self] in
            let matches = await SponsorRange.lookup(id)
            guard !Task.isCancelled, self?.current?.id == id else { return }
            self?.ranges = matches
        }
    }
    func historyModeChanged() {
        recentStreams = RecentStreams()
        lesson = FlowWatch()
        if library.privateMode {
            watchReporter.reset()
        } else if let current, current != .sample, Clip.valid(current.id), !isLive, !current.short {
            watchReporter.begin(videoID: current.id, at: elapsed)
        }
        loadSegments(current?.id)
    }
    private func sampleWatchProgress() {
        guard !library.privateMode, !isLive, duration > 0, let current, !current.short,
              let account, account.homeSession.identifier != nil,
              let report = watchReporter.sample(currentTime: elapsed, duration: duration) else { return }
        account.homeSession.reportWatchProgress(report, channel: account.channel?.id, privateMode: library.privateMode)
    }
    private func flushWatchProgress(state: YouTubeWatchReport.State) {
        guard !library.privateMode, !isLive, duration > 0, let current, !current.short,
              let account, account.homeSession.identifier != nil,
              let report = watchReporter.flush(currentTime: elapsed, duration: duration, state: state) else { return }
        account.homeSession.reportWatchProgress(report, channel: account.channel?.id, privateMode: library.privateMode)
    }
    private func checkSponsors() {
        guard playing, skipSponsors, !library.privateMode, !isLive, duration > 0,
              let index = ranges.firstIndex(where: { $0.contains(elapsed, duration:duration) }) else { return }
        let range = ranges.remove(at:index)
        undoTime = range.segment[0]
        seek(range.segment[1])
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(for:.seconds(8))
            if !Task.isCancelled { self?.undoTime = nil }
        }
    }
    func setSleep(_ minutes: Int) {
        timerTask?.cancel()
        sleepUntil = minutes > 0 ? Date().addingTimeInterval(Double(minutes * 60)) : nil
        guard minutes > 0 else { return }
        timerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { self?.pause(); self?.sleepUntil = nil }
        }
    }
    private func applyQuality() {
        if previewLimits {
            previewLimits = false
            player.currentItem?.preferredPeakBitRate = 0
        }
        let resolution:CGSize = height > 0 ?
            CGSize(width: CGFloat(height) * 16 / 9, height: CGFloat(height)) : .zero
        player.currentItem?.preferredMaximumResolution = resolution
        shortsCache.preferredResolution = resolution
    }
    private func setLanguageCriteria() {
        let criteria = AVPlayerMediaSelectionCriteria(
            preferredLanguages: PreferredLanguage.fallbackLanguages(for: preferredLanguage),
            preferredMediaCharacteristics: nil
        )
        player.setMediaSelectionCriteria(criteria, forMediaCharacteristic: .audible)
    }
    private func applyLanguagePreference() {
        setLanguageCriteria()
        if let item = player.currentItem {
            let token = generation
            Task { @MainActor [weak self] in
                await self?.selectPreferredAudio(on:item,token:token)
            }
        }
    }
    private func selectPreferredAudio(on item: AVPlayerItem, token: UUID) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for:.audible),
              !group.options.isEmpty,generation == token,item === player.currentItem,
              let option = PreferredLanguage.bestAudioOption(in:group,setting:preferredLanguage),
              item.currentMediaSelection.selectedMediaOption(in:group) != option else { return }
        item.select(option,in:group)
    }
    func savePosition() {
        guard let current,!library.privateMode,!loading,seekTarget == nil,player.currentItem?.status == .readyToPlay,
              elapsed > 0 || library.data.position[current.id] != nil else { return }
        lastSave = elapsed
        var entry = current
        if isLive {
            entry.live = true
            if library.data.history.first == entry { return }
        }
        library.data.remember(entry, at: elapsed, duration: duration)
    }
    private func failed() {
        guard let current else { return }
        if !retried { play(current,at:seekTarget ?? elapsed,show:false,retry:true) }
        else {
            resetTimeline()
            wantsPlayback = false
            loading = false
            error = "This stream stopped responding. Retry or open it in YouTube."
        }
    }
    // MediaPlayer can request this image on a private queue. Capturing a
    // main-actor-isolated closure there can trap under Swift 6.
    nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private func observeItem(_ item: AVPlayerItem, token: UUID) {
        // HLS can supply its display dimensions after the item becomes ready.
        sizeStatus = item.observe(\.presentationSize,options:[.initial,.new]) { @Sendable [weak self] item,_ in
            Task { @MainActor [weak self] in
                guard let self,self.generation == token,item === self.player.currentItem else { return }
                let size = item.presentationSize
                guard size.width > 0,size.height > 0,size.width.isFinite,size.height.isFinite,
                      size != self.videoSize else { return }
                self.videoSize = size
            }
        }
        itemStatus = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, item === self.player.currentItem else { return }
                switch item.status {
                case .failed:
                    self.failed()
                case .readyToPlay:
                    guard self.loading else { return }
                    self.milestone("item-ready")
                    self.loading = false
                    if self.inShorts { self.shortsCache.warmNeighbors() }
                    self.updateTimeline(item)
                    if self.startOffset > 0 && !self.isLive { self.seek(self.startOffset) }
                    self.startOffset = 0
                    self.recordFrameIfReady()
                    if self.wantsPlayback { self.resume() }
                    self.nowPlaying()
                default: break
                }
            }
        }
        bufferStatus = item.observe(\.loadedTimeRanges,options:[.initial,.new]) { @Sendable [weak self] item,_ in
            Task { @MainActor in
                guard let self,self.generation == token,item === self.player.currentItem else { return }
                let ranges = item.loadedTimeRanges.compactMap { value -> ClosedRange<Double>? in
                    let range = value.timeRangeValue
                    let start = range.start.seconds, end = range.end.seconds
                    guard start.isFinite,end.isFinite,end > start else { return nil }
                    return start...end
                }
                if self.buffered != ranges {
                    if let end = ranges.last?.upperBound,end > (self.buffered.last?.upperBound ?? 0) {
                        self.lastBufferGrowth = ProcessInfo.processInfo.systemUptime
                    }
                    self.buffered = ranges
                    if !self.startupComplete { self.expediteBufferedStart() }
                }
            }
        }
    }

    private func updateTimeline(_ item:AVPlayerItem) {
        let time = item.duration
        let seconds = time.seconds
        let rolling = adaptive && current?.id != Clip.sample.id && time.isIndefinite && !item.seekableTimeRanges.isEmpty
        if liveTimeline != rolling { liveTimeline = rolling }
        if isLive && item.preferredForwardBufferDuration != 0 { item.preferredForwardBufferDuration = 0 }
        if isLive && player.defaultRate != 1 {
            endBoost()
            player.defaultRate = 1
            if player.rate > 0 { player.rate = 1 }
        }
        let updated = !isLive && seconds.isFinite && seconds > 0 ? seconds : 0
        if duration != updated { duration = updated }
    }

    private func observePlayer() {
        let epoch = UUID()
        playerEpoch = epoch
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in
                guard let self,self.playerEpoch == epoch else { return }
                let status = self.player.timeControlStatus
                self.waitingForData = status == .waitingToPlayAtSpecifiedRate
                if self.inShorts {
                    self.shortsCache.playbackPressure(waiting:self.waitingForData && self.wantsPlayback)
                }
                let playing = status == .playing
                if self.playing != playing { self.playing = playing }
                if status == .paused { self.endBoost() }
                if self.playing {
                    self.loading = false
                    if !self.startupComplete,let item = self.player.currentItem,item.status == .readyToPlay {
                        self.startupComplete = true
                        self.audioTimeout?.cancel()
                        self.audioTimeout = nil
                        self.releaseStartupWaiters()
                        self.milestone("playing")
                        if self.previewLimits { self.applyQuality() }
                        if !self.inShorts,!self.isLive,item.preferredForwardBufferDuration == 3 {
                            item.preferredForwardBufferDuration = 12
                        }
                    }
                }
                if self.waitingForData { self.expediteBufferedStart() }
                if !self.playing { self.savePosition() }
                self.nowPlaying()
            }
        })
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self,self.playerEpoch == epoch,!self.loading,let item = self.player.currentItem,item.status == .readyToPlay,self.seekTarget == nil else { return }
                let t = item.currentTime().seconds
                if t.isFinite {
                    if self.playing, let clip = self.current, clip != .sample && !self.library.privateMode {
                        if t > 0 && !self.library.data.seen(clip.id) { self.library.data.markSeen(clip.id) }
                        self.lesson.sample(t,rate:Double(self.player.rate))
                        if self.library.flow.enabled && !self.disliked(clip) {
                            self.completeShortIfNeeded()
                            if !self.lesson.opened && !clip.short {
                                self.lesson.opened = true
                                self.library.flow.record(.open,clip:clip,description:self.related.description,tags:self.related.tags)
                            }
                        }
                    }
                    self.elapsed = max(0,t)
                    if self.playing {
                        self.sampleWatchProgress()
                        if self.expanded || self.inShorts { self.discussionPulse?.yield(()) }
                    }
                }
                self.updateTimeline(item)
                self.checkSponsors()
                if abs(self.elapsed - self.lastSave) >= 10 { self.savePosition(); self.nowPlaying() }
            }
        }
    }

    private func observeNotifications() {
        let center = NotificationCenter.default
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { @Sendable [weak self] event in
                guard let item = event.object as? AVPlayerItem else { return }
                Task { @MainActor in
                    guard let self, item === self.player.currentItem else { return }
                    if name == AVPlayerItem.failedToPlayToEndTimeNotification { self.failed(); return }
                    guard self.seekTarget == nil,self.wantsPlayback else { return }
                    if self.duration > 0 {
                        self.elapsed = self.duration
                        if self.library.flow.enabled && !self.library.privateMode { self.lesson.sample(self.duration,rate:Double(self.speed)); self.completeShortIfNeeded() }
                    }
                    self.flushWatchProgress(state: .ended)
                    self.savePosition()
                    self.endBoost()
                    if (self.inShorts || self.repeatOne) && !self.isLive { self.seek(0) }
                    else if self.nextClip != nil { self.next() }
                    else { self.pause() }
                }
            })
        }
        notifications.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { @Sendable [weak self] n in
            let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let flags = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    self.lesson.stop()
                    self.endBoost()
                    self.wantsResume = self.wantsPlayback
                    self.wantsPlayback = false
                    self.player.pause()
                } else if self.wantsResume && AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume) {
                    self.wantsResume = false
                    self.resume()
                }
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { @Sendable [weak self] n in
            if n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.pause() }
            }
        })
    }
    private func commands() {
        let rc = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (Playback) -> Void) {
            command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
                return .success
            }
        }
        bind(rc.playCommand) { $0.resume() }
        bind(rc.pauseCommand) { $0.pause() }
        bind(rc.togglePlayPauseCommand) { $0.toggle() }
        bind(rc.nextTrackCommand) { $0.next() }
        rc.skipBackwardCommand.preferredIntervals = [10]
        rc.skipForwardCommand.preferredIntervals = [10]
        bind(rc.skipBackwardCommand) { $0.seek($0.elapsed - 10) }
        bind(rc.skipForwardCommand) { $0.seek($0.elapsed + 10) }
        rc.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let value = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(value) }
            return .success
        }
    }
    private func nowPlaying() {
        guard let current else { return }
        var info: [String:Any] = [MPMediaItemPropertyTitle:current.title, MPMediaItemPropertyArtist:current.channel,
            MPNowPlayingInfoPropertyPlaybackRate:player.rate]
        if isLive { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        else {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
            if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        }
        info[MPMediaItemPropertyArtwork] = artwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        let remote = MPRemoteCommandCenter.shared()
        remote.nextTrackCommand.isEnabled = nextClip != nil
        remote.skipBackwardCommand.isEnabled = !isLive
        remote.skipForwardCommand.isEnabled = !isLive
        remote.changePlaybackPositionCommand.isEnabled = !isLive
    }
}
