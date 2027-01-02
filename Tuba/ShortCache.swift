import AVFoundation
import UIKit
import Observation

// Each Short keeps its player and display layer together through the swipe.
// Only Playback owns audio, time observers, and history for the active slot.
@MainActor @Observable
final class ShortSlot {
    let id:String
    let player:AVPlayer
    let layer:AVPlayerLayer
    private(set) var ready = false
    @ObservationIgnored private var display:NSKeyValueObservation?
    @ObservationIgnored private var status:NSKeyValueObservation?
    @ObservationIgnored private var playerStatus:NSKeyValueObservation?
    @ObservationIgnored private var warming = false
    @ObservationIgnored private var primed = false
    @ObservationIgnored private var cycle = 0

    init(id:String,player:AVPlayer) {
        self.id = id
        self.player = player
        layer = AVPlayerLayer(player:player)
        display = layer.observe(\.isReadyForDisplay,options:[.initial,.new]) { @Sendable [weak self] _,_ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.ready = self.layer.isReadyForDisplay
            }
        }
    }

    func park(item:AVPlayerItem,rewind:Bool) {
        player.isMuted = true
        player.pause()
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        item.preferredForwardBufferDuration = 2
        if player.currentItem !== item { player.replaceCurrentItem(with:item) }
        primed = false
        warming = true
        cycle += 1
        let token = cycle
        if rewind {
            player.seek(to:.zero,toleranceBefore:.zero,toleranceAfter:.zero) { @Sendable [weak self] finished in
                Task { @MainActor [weak self] in
                    if finished,self?.cycle == token { self?.observeReadiness() }
                }
            }
        } else { observeReadiness() }
    }

    private func observeReadiness() {
        guard warming else { return }
        let token = cycle
        status = player.currentItem?.observe(\.status,options:[.initial,.new]) { @Sendable [weak self] _,_ in
            Task { @MainActor [weak self] in
                if self?.cycle == token { self?.prerollIfReady() }
            }
        }
        playerStatus = player.observe(\.status,options:[.initial,.new]) { @Sendable [weak self] _,_ in
            Task { @MainActor [weak self] in
                if self?.cycle == token { self?.prerollIfReady() }
            }
        }
    }

    private func prerollIfReady() {
        guard warming,player.currentItem?.status == .readyToPlay,player.status == .readyToPlay,
              ResourcePolicy.shared.shortsPrefetchCount == 2 else { return }
        status = nil
        playerStatus = nil
        warming = false
        let token = cycle
        player.preroll(atRate:1) { @Sendable [weak self] success in
            Task { @MainActor [weak self] in
                guard let self,self.cycle == token else { return }
                self.primed = success
            }
        }
    }

    func consumePreroll() -> Bool {
        defer { primed = false }
        return primed
    }

    func stopWarming() {
        cycle += 1
        warming = false
        playerStatus = nil
        status = nil
        player.cancelPendingPrerolls()
    }

    func releasePlayer() {
        stopWarming()
        display = nil
        layer.player = nil
        player.pause()
        player.replaceCurrentItem(with:nil)
    }
}

@MainActor @Observable
final class ShortPlayerPool {
    private(set) var standby:[String:ShortSlot] = [:]
    @ObservationIgnored private var idle:[AVPlayer] = []

    func acquire() -> AVPlayer { idle.popLast() ?? AVPlayer() }

    func take(_ id:String) -> ShortSlot? {
        guard let slot = standby.removeValue(forKey:id) else { return nil }
        slot.stopWarming()
        guard let item = slot.player.currentItem,item.status != .failed,slot.player.status != .failed else {
            slot.releasePlayer()
            return nil
        }
        return slot
    }

    func park(_ slot:ShortSlot,item:AVPlayerItem,rewind:Bool) {
        precondition(standby.count < 2 && standby[slot.id] == nil)
        slot.park(item:item,rewind:rewind)
        standby[slot.id] = slot
    }

    func discard(_ id:String) {
        guard let slot = standby.removeValue(forKey:id) else { return }
        slot.releasePlayer()
        if slot.player.status != .failed { idle.append(slot.player) }
    }

    func retain(_ ids:Set<String>) {
        for id in Array(standby.keys) where !ids.contains(id) { discard(id) }
        if ids.isEmpty { idle.removeAll() }
    }
}

@MainActor
final class ShortCache {
    @MainActor
    final class Entry {
        let created = Date()
        let speculative:Bool
        let page:Task<Page?,Never>
        let source:Task<MediaSource,Error>
        private var asset:AVURLAsset?

        init(_ clip:Clip, speculative:Bool) {
            self.speculative = speculative
            let priority:TaskPriority = speculative ? .utility : .userInitiated
            let lookup = Task<Page?,Never>(priority:priority) {
                guard Clip.valid(clip.id), !Task.isCancelled else { return nil }
                return try? await Catalog.shared.page(.related(clip.id))
            }
            page = lookup
            source = Task(priority:priority) {
                try Task.checkCancellation()
                if speculative {
                    return try await MediaSource.resolve(clip,audio:false,alternate:false,page:lookup).prioritizingAudio()
                }
                // For the active Short, race the single watch-page HTML response
                // against YouTubeKit so playback starts after one round-trip.
                let media:MediaSource = try await firstPlayable(
                    page: {
                        guard let media = await lookup.value?.media, !Task.isCancelled,
                              media.id == clip.id, media.status == "OK" else { return nil }
                        return try? media.source(audioOnly:false)
                    },
                    primary: {
                        try await MediaSource.resolve(clip,audio:false,alternate:false)
                    }
                )
                return await media.prioritizingAudio()
            }
        }
        private func prepared(_ media:MediaSource) -> AVURLAsset {
            if let asset { return asset }
            let value = media.master?.asset() ?? AVURLAsset(url:media.url)
            asset = value
            return value
        }
        private func makeItem(_ asset:AVURLAsset) -> AVPlayerItem {
            let item = AVPlayerItem(asset:asset)
            item.preferredForwardBufferDuration = 4
            return item
        }
        func takeItem(_ media:MediaSource) -> AVPlayerItem {
            makeItem(prepared(media))
        }
        func cancel() {
            page.cancel()
            source.cancel()
        }
    }

    private var entries:[String:Entry] = [:]
    var cachedIDs:Set<String> { Set(entries.keys) }
    let pool = ShortPlayerPool()
    var preferredResolution:CGSize = .zero
    private var neighbors:[Clip] = []
    private var ahead:[Clip] = []
    private var behind:[Clip] = []
    private var direction = 1
    private var lastMove:TimeInterval?
    private var rapid = false
    private var suspended = false
    private var pressured = false
    private var pressureTask:Task<Void,Never>?
    private var adjacent:[Clip] { direction > 0 ? ahead : behind }
    private var activeID:String?
    private var work:Task<Void,Never>?
    var enabled:Bool { UserDefaults.standard.object(forKey:"preloadShorts") as? Bool ?? true }

    static func window(_ clips:[Clip],at index:Int) -> [Clip] {
        [0,1,2,-1,-2].compactMap { offset in
            let position = index + offset
            return clips.indices.contains(position) ? clips[position] : nil
        }
    }

    func move(_ clips:[Clip],at index:Int) {
        guard enabled,clips.indices.contains(index) else { clear(); return }
        let nearby = Self.window(clips,at:index)
        let keep = Set(nearby.map(\.id))
        let changed = activeID != clips[index].id
        if changed {
            let now = ProcessInfo.processInfo.systemUptime
            rapid = lastMove.map { now - $0 < 0.75 } ?? false
            lastMove = now
            direction = clips.indices.contains(index+1) && clips[index+1].id == activeID ? -1 : 1
        }
        activeID = clips[index].id
        for (id,entry) in entries where !keep.contains(id) || Date().timeIntervalSince(entry.created) > 180 {
            discard(id)
        }
        let forward = Array(clips.dropFirst(index+1).prefix(2))
        let backward = Array(clips.prefix(index).suffix(2).reversed())
        if changed || forward != ahead || backward != behind {
            work?.cancel()
            work = nil
            ahead = forward
            behind = backward
            neighbors = [forward.first,backward.first].compactMap { $0 }
            // Preserve the target until Playback has taken it, even on reversal.
            let keepPlayers = Set(neighbors.map(\.id) + [clips[index].id])
            pool.retain(depth == 2 ? keepPlayers : [])
        }
        warmNeighbors()
    }

    private var depth:Int { enabled && !suspended && !pressured ? ResourcePolicy.shared.shortsPrefetchCount : 0 }

    func predict(_ delta:Int) {
        guard delta != direction else { return }
        direction = delta
        work?.cancel()
        work = nil
        warmNeighbors()
    }

    func canPark(_ id:String) -> Bool {
        depth == 2 && id != activeID && entries[id] != nil && neighbors.contains { $0.id == id } &&
            pool.standby[id] == nil && pool.standby.count < 2
    }

    func current(_ clip:Clip) -> Entry? {
        guard activeID == clip.id,enabled else { return nil }
        if let cached = entries[clip.id] { return cached }
        let entry = Entry(clip,speculative:false)
        entries[clip.id] = entry
        return entry
    }

    func warmNeighbors() {
        guard depth > 0,work == nil else { return }
        let ordered = adjacent.isEmpty ? Array(neighbors.prefix(1)) : adjacent
        guard let next = ordered.first else { return }
        // The previous player is parked by Playback. Never spin up another
        // decoder in the opposite direction just to fill an empty slot.
        let settling = rapid
        let missing = ordered.prefix(depth).contains { entries[$0.id] == nil }
        guard missing || (depth == 2 && pool.standby[next.id] == nil) else { return }
        work = Task(priority:.utility) { [weak self] in
            // Don't start decoders for every reel passed during a fast fling.
            do { try await Task.sleep(for:.milliseconds(settling ? 320 : 100)) } catch { return }
            guard let self,!Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.work = nil } }
            guard self.depth > 0 else { return }
            let entry = self.resolve(next)
            guard self.depth == 2 else { return }
            // Resolve one further URL only after the user settles on this Short.
            let lookahead = Task { @MainActor [weak self] in
                do { try await Task.sleep(for:.milliseconds(settling ? 1800 : 950)) } catch { return }
                guard let self,!Task.isCancelled,self.depth == 2,
                      self.adjacent.first?.id == next.id else { return }
                if let later = ordered.dropFirst().first { _ = self.resolve(later) }
            }
            await withTaskCancellationHandler {
                await self.prepare(next,entry:entry)
                await lookahead.value
            } onCancel: { lookahead.cancel() }
        }
    }

    private func resolve(_ clip:Clip) -> Entry {
        if let entry = entries[clip.id] { return entry }
        let entry = Entry(clip,speculative:true)
        entries[clip.id] = entry
        return entry
    }

    private func prepare(_ clip:Clip,entry:Entry) async {
        guard canPark(clip.id),let source = try? await entry.source.value,
              !Task.isCancelled,source.live != true,entries[clip.id] === entry,canPark(clip.id) else { return }
        let slot = ShortSlot(id:clip.id,player:pool.acquire())
        let item = entry.takeItem(source)
        item.preferredMaximumResolution = preferredResolution
        let languages = PreferredLanguage.fallbackLanguages(for:PreferredLanguage.stored())
        slot.player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages:languages,preferredMediaCharacteristics:nil),forMediaCharacteristic:.audible)
        pool.park(slot,item:item,rewind:false)
    }

    func discard(_ id:String) {
        pool.discard(id)
        entries.removeValue(forKey:id)?.cancel()
    }

    func playbackPressure(waiting:Bool) {
        pressureTask?.cancel()
        guard waiting != pressured else { return }
        // Ignore brief startup waits. Give the active stream a quiet period
        // after a stall before resuming neighboring downloads.
        pressureTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(waiting ? 350 : 5000)) } catch { return }
            guard let self,!Task.isCancelled else { return }
            self.pressured = waiting
            if waiting { self.trim() } else { self.warmNeighbors() }
        }
    }

    func updatePolicy() {
        if depth < 2 { trim() }
        warmNeighbors()
    }

    func suspend(_ value:Bool) {
        suspended = value
        if value { trim() } else { warmNeighbors() }
    }

    func trim() {
        work?.cancel()
        work = nil
        pool.retain([])
        for id in Array(entries.keys) where id != activeID { discard(id) }
    }
    func clear() {
        pressureTask?.cancel()
        pressured = false
        activeID = nil
        lastMove = nil
        rapid = false
        ahead = []
        behind = []
        neighbors = []
        suspended = false
        trim()
    }
}

// A task group would join a losing SDK request even after cancellation.
// The shared page itself belongs to Entry and is still needed for details.
func firstPlayable<Source:Sendable>(
    page:@escaping @Sendable () async -> Source?,
    primary:@escaping @Sendable () async throws -> Source
) async throws -> Source {
    try Task.checkCancellation()
    let (results,writer) = AsyncStream<Result<Source?,Error>>.makeStream()
    let html = Task<Void,Never> { writer.yield(.success(await page())) }
    let sdk = Task {
        do { writer.yield(.success(try await primary())) }
        catch { writer.yield(.failure(error)) }
    }
    defer {
        writer.finish()
        html.cancel()
        sdk.cancel()
    }
    var failure:Error = PlaybackError.unsupported
    var count = 0
    for await result in results {
        try Task.checkCancellation()
        switch result {
        case .success(let source?): return source
        case .success(nil): break
        case .failure(let error):
            if MediaSource.isAccessDenial(error) { throw error }
            failure = error
        }
        count += 1
        if count == 2 { break }
    }
    try Task.checkCancellation()
    throw failure
}
