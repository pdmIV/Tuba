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
        private var warm:Task<Void,Never>?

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
                    _ = try? await self.prepared(media).load(.isPlayable)
                }
            }
        }
        func prepared(_ media:MediaSource) -> AVURLAsset {
            if let asset { return asset }
            let value = AVURLAsset(url:media.url)
            asset = value
            return value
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
        work?.cancel()
        let nearby = Self.window(clips,at:index)
        let keep = Set(nearby.map(\.id))
        activeID = clips[index].id
        for (id,entry) in entries where !keep.contains(id) || Date().timeIntervalSince(entry.created) > 180 {
            discard(id)
        }
        adjacent = Array(clips.dropFirst(index + 1).prefix(2))
    }

    func current(_ clip:Clip) -> Entry? {
        guard activeID == clip.id,enabled else { return nil }
        if let cached = entries[clip.id] { return cached }
        let entry = Entry(clip,speculative:false)
        entries[clip.id] = entry
        return entry
    }

    func warmNeighbors() {
        guard enabled,!ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        work?.cancel()
        work = Task(priority:.utility) { [weak self,adjacent] in
            for clip in adjacent {
                do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.entries[clip.id] == nil else { continue }
                let entry = Entry(clip,speculative:true)
                self.entries[clip.id] = entry
                if (try? await entry.source.value) == nil, self.entries[clip.id] === entry {
                    self.discard(clip.id)
                }
            }
        }
    }

    func discard(_ id:String) { entries.removeValue(forKey:id)?.cancel() }

    func trim() {
        work?.cancel()
        adjacent = []
        for id in Array(entries.keys) where id != activeID { discard(id) }
    }
    func clear() {
        activeID = nil
        trim()
    }
}
