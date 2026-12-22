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
                return try await MediaSource.resolve(clip,audio:false,alternate:false,page:lookup)
            }
            if speculative {
                warm = Task(priority:.utility) { [weak self,source] in
                    guard let media = try? await source.value, !Task.isCancelled, let self else { return }
                    let asset = self.prepared(media)
                    guard (try? await asset.load(.isPlayable)) == true,!Task.isCancelled,!self.activated else { return }
                    self.item = self.makeItem(asset)
                }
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
        guard enabled,!ProcessInfo.processInfo.isLowPowerModeEnabled,work == nil,
              adjacent.contains(where:{ entries[$0.id] == nil }) else { return }
        work = Task(priority:.utility) { [weak self,adjacent] in
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            guard let self,!Task.isCancelled else { return }
            for clip in adjacent {
                guard self.entries[clip.id] == nil else { continue }
                self.entries[clip.id] = Entry(clip,speculative:true)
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
