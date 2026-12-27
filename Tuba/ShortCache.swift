import AVFoundation
import UIKit

// Only the active item goes into AVPlayer. Adjacent videos share the resolved
// source, AVURLAsset and watch-page request without starting another decoder.
@MainActor
final class ShortCache {
    @MainActor
    final class Entry {
        let created = Date()
        let speculative:Bool
        let page:Task<Page?,Never>
        let source:Task<MediaSource,Error>
        private var asset:AVURLAsset?
        private var item:AVPlayerItem?
        private var warm:Task<Void,Never>?
        private var activated = false

        init(_ clip:Clip, speculative:Bool, warmPlayerItem:Bool = true) {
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
                    return try await MediaSource.resolve(clip,audio:false,alternate:false,page:lookup)
                }
                // For the active Short, race the single watch-page HTML response
                // against YouTubeKit so playback starts after one round-trip.
                return try await firstPlayable(
                    page: {
                        guard let media = await lookup.value?.media, !Task.isCancelled,
                              media.id == clip.id, media.status == "OK" else { return nil }
                        return try? media.source(audioOnly:false)
                    },
                    primary: {
                        try await MediaSource.resolve(clip,audio:false,alternate:false)
                    }
                )
            }
            if speculative && warmPlayerItem {
                preparePlayerItemIfNeeded()
            }
        }
        var needsPlayerItemWarm:Bool {
            speculative && !activated && item == nil && warm == nil
        }
        func preparePlayerItemIfNeeded() {
            guard needsPlayerItemWarm else { return }
            warm = Task(priority:.utility) { [weak self,source] in
                guard let media = try? await source.value, !Task.isCancelled, let self else { return }
                let asset = self.prepared(media)
                guard (try? await asset.load(.isPlayable)) == true,!Task.isCancelled,!self.activated else { return }
                self.item = self.makeItem(asset)
            }
        }
        private func prepared(_ media:MediaSource) -> AVURLAsset {
            if let asset { return asset }
            let value = AVURLAsset(url:media.url)
            asset = value
            return value
        }
        private func makeItem(_ asset:AVURLAsset) -> AVPlayerItem {
            let item = AVPlayerItem(asset:asset)
            item.preferredForwardBufferDuration = 4
            return item
        }
        func takeItem(_ media:MediaSource) -> AVPlayerItem {
            activated = true
            let nextItem = item ?? makeItem(prepared(media))
            item = nil
            return nextItem
        }
        func cancel() {
            warm?.cancel()
            page.cancel()
            source.cancel()
        }
    }

    private var entries:[String:Entry] = [:]
    var cachedIDs:Set<String> { Set(entries.keys) }
    private var adjacent: [Clip] = []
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
        activeID = clips[index].id
        for (id,entry) in entries where !keep.contains(id) || Date().timeIntervalSince(entry.created) > 180 {
            discard(id)
        }
        let next = Array(clips.dropFirst(index + 1).prefix(2))
        if next != adjacent {
            work?.cancel()
            work = nil
            adjacent = next
        }
        // Start resolving the next clips while the current source is loading.
        // The debounce keeps a fast swipe through several clips inexpensive.
        warmNeighbors()
    }

    func current(_ clip:Clip) -> Entry? {
        guard activeID == clip.id,enabled else { return nil }
        if let cached = entries[clip.id] { return cached }
        let entry = Entry(clip,speculative:false)
        entries[clip.id] = entry
        return entry
    }

    func warmNeighbors() {
        let depth = ResourcePolicy.shared.shortsPrefetchCount
        guard enabled, depth > 0, work == nil else { return }
        let targets = Array(adjacent.prefix(depth))
        let needsWork = targets.enumerated().contains { offset, clip in
            guard let existing = entries[clip.id] else { return true }
            return offset == 0 && existing.needsPlayerItemWarm
        }
        guard needsWork else { return }
        work = Task(priority:.utility) { [weak self,targets] in
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            guard let self,!Task.isCancelled else { return }
            let liveDepth = ResourcePolicy.shared.shortsPrefetchCount
            for (offset, clip) in targets.prefix(liveDepth).enumerated() {
                if let existing = self.entries[clip.id] {
                    if offset == 0 { existing.preparePlayerItemIfNeeded() }
                    continue
                }
                self.entries[clip.id] = Entry(clip,speculative:true,warmPlayerItem:offset == 0)
            }
            self.work = nil
        }
    }

    func discard(_ id:String) { entries.removeValue(forKey:id)?.cancel() }

    func trim() {
        work?.cancel()
        work = nil
        adjacent = []
        for id in Array(entries.keys) where id != activeID { discard(id) }
    }
    func clear() {
        activeID = nil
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
