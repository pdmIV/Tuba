import Foundation
import Observation
import SwiftData

@Model
final class Shelf {
    var snapshot: Data = Data()
    init() {}
}

struct LibraryData: Codable, Sendable {
    var history: [Clip] = []
    // Retain seen IDs after the 400 detailed resume entries roll off.
    var watchedIDs: Set<String>?
    func seen(_ id:String) -> Bool {
        watchedIDs?.contains(id) ?? history.contains { $0.id == id }
    }
    mutating func markSeen(_ id:String) {
        if watchedIDs == nil { watchedIDs = Set(history.map(\.id)) }
        watchedIDs?.insert(id)
    }
    var saved: [Clip] = []
    var liked: [Clip] = []
    var disliked: Set<String>?
    var follows: [Clip] = []
    var hidden = Set<String>()
    var lists: [String:[Clip]] = [:]
    var position: [String:Double] = [:]
    var progress: [String:Double] = [:]
    var recent: [String] = []
    var home: [Clip] = []
    var homeAccessFiltered:Bool?
    var homeShelves:[HomeShelf]?
    var queue: [Clip] = []

    var cachedHome:Page {
        Page(clips:home,homeShelves:homeShelves ?? [])
    }

    mutating func cacheHome(_ page:Page) {
        home = Array(page.clips.prefix(24))
        let cached = Set(home.map(\.id))
        homeShelves = page.homeShelves.compactMap { shelf in
            guard !cached.isDisjoint(with:shelf.ids) else { return nil }
            // Keep the first four IDs for the dismissal key of an untitled row.
            let ids = shelf.ids.enumerated().compactMap { index,id in
                cached.contains(id) || (shelf.title.isEmpty && index < 4) ? id : nil
            }
            return HomeShelf(title:shelf.title,ids:ids)
        }
        homeAccessFiltered = true
    }

    mutating func remember(_ clip: Clip, at seconds: Double, duration: Double) {
        guard clip.id != Clip.sample.id, seconds.isFinite, seconds >= 0 else { return }
        if seconds > 0 { markSeen(clip.id) }
        history.removeAll { $0.id == clip.id }
        history.insert(clip, at: 0)
        if history.count > 400 {
            let old = history.removeLast()
            position[old.id] = nil
            progress[old.id] = nil
        }
        if clip.live == true {
            position[clip.id] = nil
            progress[clip.id] = nil
            return
        }
        position[clip.id] = seconds
        if duration.isFinite && duration > 0 {
            progress[clip.id] = min(1, seconds / duration)
            if seconds >= duration - 2 || seconds / duration >= 0.98 {
                position[clip.id] = nil
                progress[clip.id] = 1
            }
        }
    }

    @discardableResult
    mutating func mergeRemoteHistory(_ entries:[RemoteWatchEntry]) -> Bool {
        guard !entries.isEmpty else { return false }
        var changed = false
        let existingIDs = Set(history.map(\.id))
        var newlyAdded:[Clip] = []
        for entry in entries.reversed() {
            let clip = entry.clip
            guard clip.id != Clip.sample.id, Clip.valid(clip.id) else { continue }
            if !seen(clip.id) {
                markSeen(clip.id)
                changed = true
            }
            if !existingIDs.contains(clip.id), !newlyAdded.contains(where:{ $0.id == clip.id }) {
                newlyAdded.append(clip)
                changed = true
            }
            guard clip.live != true, let rawPercent = entry.percentWatched,
                  rawPercent.isFinite, rawPercent > 0 else { continue }
            let normalized = min(1, max(0, rawPercent))
            let savedPos = position[clip.id] ?? 0
            let impliedProgress = entry.estimatedDurationSeconds.flatMap { $0 > 0 && savedPos > 0 ? min(1, savedPos / $0) : nil } ?? 0
            let currentProgress = max(progress[clip.id] ?? 0, impliedProgress)
            if currentProgress >= 0.98 { continue }
            if normalized >= 0.98 {
                progress[clip.id] = 1
                position[clip.id] = nil
                changed = true
            } else if normalized > currentProgress + 0.005 {
                progress[clip.id] = normalized
                changed = true
                if let resume = entry.resumeSeconds, resume > savedPos + 2 {
                    position[clip.id] = resume
                }
            }
        }
        for clip in newlyAdded {
            history.insert(clip, at: 0)
            if history.count > 400 {
                let old = history.removeLast()
                position[old.id] = nil
                progress[old.id] = nil
            }
        }
        return changed
    }
}

@MainActor @Observable
final class Library {
    let flow:FlowEngine
    let downloads:VideoDownloads
    let transcriptInsights:TranscriptInsights
    let homeQuality:HomeQuality
    let notifications:NotificationCenterStore
    // Some public cards omit the badge. Remember playback denials only for this session.
    var membersOnly = Set<String>()
    private let container: ModelContainer?
    private let shelf: Shelf
    @ObservationIgnored private var pendingSave:Task<Void,Never>?
    @ObservationIgnored private var applyingCloud = false
    @ObservationIgnored var onLibraryChanged: (() -> Void)?
    @ObservationIgnored var onHistoryChanged: (() -> Void)?
    @ObservationIgnored var onHistoryCleared: (() -> Void)?
    // Observable projections share copy-on-write storage with the persisted
    // snapshot. Update only dependencies whose values actually changed.
    private(set) var watched = Set<String>()
    private(set) var excluded = Set<String>()
    private(set) var disliked = Set<String>()
    private(set) var savedIDs = Set<String>()
    private(set) var playlists = [String:[Clip]]()
    private(set) var followedIDs = Set<String>()
    private(set) var progress = [String:Double]()
    private(set) var positions = [String:Double]()
    private(set) var continuing = [Clip]()

    private func project(_ value:LibraryData,previous:LibraryData? = nil) {
        let ids = value.watchedIDs ?? Set(value.history.map(\.id))
        if watched != ids { watched = ids }
        if excluded != value.hidden { excluded = value.hidden }
        if disliked != (value.disliked ?? []) { disliked = value.disliked ?? [] }
        if previous?.saved != value.saved { savedIDs = Set(value.saved.map(\.id)) }
        if previous?.follows != value.follows { followedIDs = Set(value.follows.map(\.channelID)) }
        if playlists != value.lists { playlists = value.lists }
        if progress != value.progress { progress = value.progress }
        let positionChanged = positions != value.position
        if positionChanged || previous?.history != value.history {
            if positionChanged { positions = value.position }
            let next = Array(value.history.lazy.filter { !$0.short && (value.position[$0.id] ?? 0) > 0 }.prefix(8))
            if next != continuing { continuing = next }
        }
    }

    var data = LibraryData() { didSet {
        project(data,previous:oldValue)
        scheduleSave()
        guard !applyingCloud else { return }
        if oldValue.saved != data.saved || oldValue.liked != data.liked ||
            oldValue.disliked != data.disliked || oldValue.follows != data.follows ||
            oldValue.hidden != data.hidden || oldValue.lists != data.lists {
            onLibraryChanged?()
        }
        if !privateMode && (oldValue.history != data.history || oldValue.watchedIDs != data.watchedIDs ||
            oldValue.recent != data.recent || oldValue.position != data.position || oldValue.progress != data.progress) {
            onHistoryChanged?()
        }
    } }
    var warning: String?
    var privateMode = UserDefaults.standard.bool(forKey: "private") {
        didSet {
            flow.pause(privateMode)
            if privateMode { transcriptInsights.invalidateAnalysis() }
            UserDefaults.standard.set(privateMode,forKey:"private")
        }
    }
    init(ephemeral: Bool = false) {
        let insights = TranscriptInsights(ephemeral:ephemeral)
        transcriptInsights = insights
        let engine = FlowEngine(ephemeral:ephemeral) { id in
            insights.provider == .off ? nil : (insights.summary(for:id)?.result.topics ?? [])
        }
        flow = engine
        insights.onSummarySaved = { [weak engine] id in engine?.transcriptReady(for:id) }
        downloads = VideoDownloads(ephemeral:ephemeral)
        homeQuality = HomeQuality(ephemeral:ephemeral)
        notifications = NotificationCenterStore(ephemeral:ephemeral,deferArchive:true)
        do {
            let container = try ModelContainer(for:Shelf.self,configurations:ModelConfiguration(
                isStoredInMemoryOnly:ephemeral,cloudKitDatabase:.none))
            let existing = try container.mainContext.fetch(FetchDescriptor<Shelf>()).first
            let current = existing ?? Shelf()
            if existing == nil { container.mainContext.insert(current) }
            var state = current.snapshot.isEmpty ? LibraryData() : try JSONDecoder().decode(LibraryData.self, from: current.snapshot)
            // Old cached cards lack the badges needed to check membership access.
            if state.homeAccessFiltered != true { state.home = []; state.homeShelves = nil }
            if state.watchedIDs == nil { state.watchedIDs = Set(state.history.map(\.id)) }
            self.container = container
            self.shelf = current
            self.data = state
            project(state)
        } catch {
            self.container = nil
            self.shelf = Shelf()
            warning = "Library unavailable. Changes are temporary until storage is restored."
        }
    }
    // Playback can update several fields in one turn. Encode a single snapshot
    // off the UI thread, keeping SwiftData access on its main context.
    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled,let self else { return }
            let snapshot = self.data
            let bytes = await Task.detached(priority:.utility) {
                try? JSONEncoder().encode(snapshot)
            }.value
            guard !Task.isCancelled else { return }
            self.pendingSave = nil
            self.store(bytes)
        }
    }
    func flush() {
        guard let pendingSave else { return }
        pendingSave.cancel()
        self.pendingSave = nil
        store(try? JSONEncoder().encode(data))
    }
    private func store(_ bytes:Data?) {
        guard let context = container?.mainContext else { return }
        guard let bytes else { warning = "Couldn’t encode your library."; return }
        do {
            shelf.snapshot = bytes
            try context.save()
        } catch { warning = "Couldn’t save your library. Check device storage." }
    }
    func toggle(_ clip: Clip, in key: WritableKeyPath<LibraryData,[Clip]>) {
        let follows = key == \LibraryData.follows
        var items = data[keyPath:key]
        if let i = items.firstIndex(where: { follows ? $0.channelID == clip.channelID : $0.id == clip.id }) {
            items.remove(at: i)
        } else {
            items.insert(clip, at:0)
            if key == \LibraryData.saved && !privateMode {
                flow.record(.save,clip:clip)
                homeQuality.recordOutcome(clip:clip,lane:flow.origin(for:clip.id),positive:true,skipped:false)
            }
        }
        data[keyPath:key] = items
    }
    func rate(_ clip:Clip,rating:VideoRating) {
        var updated = data
        updated.liked.removeAll { $0.id == clip.id }
        var disliked = updated.disliked ?? []
        disliked.remove(clip.id)
        if rating == .like { updated.liked.insert(clip,at:0) }
        if rating == .dislike { disliked.insert(clip.id) }
        updated.disliked = disliked
        data = updated
    }
    func applyCloudLibrary(_ incoming: LibraryData) {
        applyingCloud = true
        defer { applyingCloud = false }
        data = incoming
    }

    func clearHistory() {
        flow.reset()
        homeQuality.reset()
        transcriptInsights.clearSummaries()
        var d = data
        d.watchedIDs = []; d.history = []; d.progress = [:]; d.position = [:]; d.recent = []
        data = d
        onHistoryCleared?()
    }
}
