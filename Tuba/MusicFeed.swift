import SwiftUI

struct MusicFeed: View {
    private typealias Request = MusicRequest
    private struct ResultPage: Sendable {
        let source: Request.Source
        let page: Page
        var relatedID: String? {
            if case .related(let id) = source.feed { return id }
            return nil
        }
        var token: String? { page.version.isEmpty ? nil : page.token }
    }

    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @Environment(SpotifyAccount.self) private var spotify
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var surface = FlowMusic.Surface.quick
    @State private var radioSeed = ""
    private struct Mix {
        var rotation = 0
        var priorShown: [String:Date]?
        var station: FlowMusic.RadioConsensus?
        var pages: [Clip] = []
        var displayed: [Clip]?
        var frozenNow: Date?
        var continuations: [ResultPage] = []
        var pageDepth = 0
        var exhausted = false
    }
    @State private var mixes = MusicRequestCache<Mix>()
    @State private var pendingImpressions = Set<String>()
    @State private var loading: Request?
    @State private var loadingMore = false
    @State private var failed: Request?
    @State private var requestID = UUID()

    private let maxSeedDepth = 6

    private var model: FlowMusic {
        library.privateMode ? FlowMusic() : (library.flow.state.music ?? FlowMusic())
    }

    private var personalActive: Bool { discovery && !library.privateMode }

    private var request: Request {
        Request(surface: surface, personal: personalActive, seed: radioSeed, model: model, privateMode: library.privateMode)
    }

    private func canLoadMore(_ requested: Request) -> Bool {
        guard mixes[requested]?.exhausted != true, !TubaApp.testing else { return false }
        let hasCursors = !(mixes[requested]?.continuations ?? []).isEmpty
        let canRotate = requested.hasSeeds && (mixes[requested]?.pageDepth ?? 0) < maxSeedDepth
        return hasCursors || canRotate
    }

    var body: some View {
        let activeRequest = request
        let current = model
        let seedArtists = current.seedArtistNames(limit: 12)
        let hasSeeds = !seedArtists.isEmpty || !(current.seedTracks ?? []).isEmpty
        let disliked = library.data.disliked ?? []
        let hidden = library.data.hidden
        let membersOnly = library.membersOnly
        let ratings = account.ratings
        let snapshot = mixes[activeRequest]?.displayed
        let isInitialLoading = snapshot == nil && failed != activeRequest
        let previewLocal: [Clip] = snapshot == nil ? localPreview(current: current, request: activeRequest) : []
        let visibleSource = snapshot ?? previewLocal
        let tracks = visibleSource.filter {
            !membersOnly.contains($0.id) && !hidden.contains($0.id) &&
                !disliked.contains($0.id) && ratings[$0.id] != .dislike
        }
        let moreAvailable = snapshot != nil && canLoadMore(activeRequest)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: surface.symbol).font(.system(size: 30, weight: .medium)).accessibilityHidden(true)
                    Text(surface.rawValue).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(subtitle(for: surface, radioSeed: activeRequest.seed, hasSeeds: hasSeeds && personalActive))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.86))
                }.foregroundStyle(.white).padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: surface.gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: .rect(cornerRadius: 24))

                Picker("Music mix", selection: $surface) {
                    ForEach(FlowMusic.Surface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("music-mix")

                if surface == .radio && personalActive && !seedArtists.isEmpty {
                    radioChipBar(artists: Array(seedArtists.prefix(8)), selection: activeRequest.seed)
                }

                if !hasSeeds && !spotify.connected && !TubaApp.testing {
                    NavigationLink { SpotifyView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "music.note.list").font(.title3).foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Personalize with Spotify").font(.subheadline.weight(.semibold))
                                Text("Connect your account or import streaming history to seed these mixes.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(14).background(.secondary.opacity(0.12), in: .rect(cornerRadius: 16))
                    }.buttonStyle(.plain)
                } else if hasSeeds && !personalActive && !library.privateMode && !TubaApp.testing {
                    NavigationLink { SpotifyView() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles").foregroundStyle(.secondary)
                            Text("Enable taste-based searches to personalize Quick picks, Radio and Discover.")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }.padding(12).background(.secondary.opacity(0.10), in: .rect(cornerRadius: 14))
                    }.buttonStyle(.plain)
                }

                if isInitialLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Finding \(surface.rawValue.lowercased())…")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, tracks.isEmpty ? 20 : 2)
                }

                if !tracks.isEmpty {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, clip in
                        VideoCard(clip: clip, compact: true)
                            .modifier(FeedImpression(enabled: !library.privateMode && !TubaApp.testing && snapshot != nil) {
                                if !library.privateMode { pendingImpressions.insert(clip.id) }
                            })
                            .onAppear {
                                if moreAvailable, loading == nil, !loadingMore,
                                   tracks.count >= 4, index >= tracks.count - 3 {
                                    Task { await loadMore(for: activeRequest) }
                                }
                            }
                    }
                    if loadingMore {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if moreAvailable && loading == nil {
                        Button("Load more") {
                            Task { await loadMore(for: activeRequest) }
                        }.buttonStyle(.glass).frame(maxWidth: .infinity)
                    }
                }

                if failed == activeRequest {
                    Button("Retry music suggestions", systemImage: "arrow.clockwise") {
                        Task { await refresh(activeRequest, force: true) }
                    }.buttonStyle(.glass)
                }
            }.padding(.horizontal).padding(.bottom, 24)
        }
        .modifier(FeedScrollFeedback())
        .navigationTitle("Music")
        .oledCanvas()
        .task(id: pendingImpressions.isEmpty) {
            guard !pendingImpressions.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            flushImpressions()
        }
        .onDisappear { flushImpressions() }
        .onChange(of: library.privateMode) { _, _ in pendingImpressions.removeAll() }
        .task(id: activeRequest) { await refresh(activeRequest) }
        .refreshable {
            await refresh(activeRequest, force: true)
        }
    }

    private func localPreview(current: FlowMusic, request activeRequest: Request) -> [Clip] {
        let history = library.privateMode ? [] : library.data.liked + library.data.saved + library.data.history
        let local = current.tracks.values.sorted { $0.id < $1.id } + history.filter(\.musicTrack)
        let pool: [Clip] = switch activeRequest.surface {
        case .quick: current.heavy(now: Date()) + local
        case .radio:
            activeRequest.seed.isEmpty
                ? current.daily(now: Date()).flatMap { $0 } + local
                : local.filter { $0.matchesMusicArtist(activeRequest.seed) }
        case .discover: local
        }
        var seen = Set<String>()
        return Array(pool.filter { !library.data.hidden.contains($0.id) && seen.insert($0.id).inserted }.prefix(12))
    }

    private func rankSnapshot(
        model snapshotModel: FlowMusic,
        catalog: [Clip],
        history: [Clip],
        request requested: Request,
        shown: [String:Date],
        station: FlowMusic.RadioConsensus,
        now: Date,
        excludingIDs: Set<String> = []
    ) async -> [Clip] {
        let current: FlowMusic = {
            var copy = snapshotModel
            copy.shown = shown
            return copy
        }()
        let surface = requested.surface
        let seed = requested.seed
        return await Task.detached(priority: .userInitiated) { [current, catalog, history, excludingIDs, surface, seed, station, now] in
            var seen = excludingIDs
            let local = current.tracks.values.sorted { $0.id < $1.id } + history.filter(\.musicTrack)
            let candidates: [Clip] = switch surface {
            case .quick:
                excludingIDs.isEmpty ? current.heavy(now: now) + catalog + local : catalog
            case .radio:
                if !excludingIDs.isEmpty { catalog }
                else if seed.isEmpty { catalog + current.daily(now: now).flatMap { $0 } + local }
                else { catalog + local.filter { $0.matchesMusicArtist(seed) } }
            case .discover:
                excludingIDs.isEmpty ? catalog + local : catalog
            }
            let filtered = candidates.filter { seen.insert($0.id).inserted }
            let items = current.deduplicateSongs(filtered)
            let unheard = items.filter { current.history[$0.id]?.isEmpty != false }
            let ranked = current.mix(
                surface == .discover && unheard.count >= 6 ? unheard : items,
                surface: surface,
                now: now,
                radio: station
            )
            let diversified = FlowMusic.diversifyArtists(ranked, surface: surface)
            return current.demoteShownAndSkipped(diversified, surface: surface, now: now)
        }.value
    }

    private func flushImpressions() {
        if !library.privateMode && !pendingImpressions.isEmpty {
            library.flow.recordMusicImpressions(pendingImpressions)
        }
        pendingImpressions.removeAll()
    }

    private func radioChipBar(artists: [String], selection: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                seedChip(title: "Your mix", value: "", active: selection.isEmpty)
                ForEach(artists, id: \.self) { artist in
                    seedChip(title: artist, value: artist, active: selection == artist)
                }
            }
        }.modifier(FeedScrollFeedback(horizontal:true))
    }

    private func seedChip(title: String, value: String, active: Bool) -> some View {
        return Button {
            TubaHaptic.buttons.play()
            radioSeed = value
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(active ? .white : .primary)
                .background(active ? Color.purple : Color.secondary.opacity(0.16), in: .capsule)
        }.buttonStyle(.plain)
    }

    private func subtitle(for surface: FlowMusic.Surface, radioSeed: String, hasSeeds: Bool) -> String {
        switch surface {
        case .quick:
            hasSeeds ? "Picked from your favorite artists, tracks and repeats" : surface.subtitle
        case .radio:
            if !radioSeed.isEmpty { "Songs inspired by \(radioSeed)" }
            else { hasSeeds ? "A balanced mix of your artists and similar sounds" : surface.subtitle }
        case .discover:
            hasSeeds ? "Unheard tracks and artists adjacent to your taste" : surface.subtitle
        }
    }

    private func fetchPages(_ targets: [Request.Source], after cursors: [ResultPage] = []) async -> [ResultPage] {
        await withTaskGroup(of: (Int, ResultPage?).self) { group in
            for (index, source) in targets.enumerated() {
                let previous = cursors.isEmpty ? nil : cursors[index].page
                group.addTask {
                    let page = try? await Catalog.shared.page(source.feed, after: previous)
                    return (index, page.map { ResultPage(source: source, page: $0) })
                }
            }
            var parts = [(Int, ResultPage)]()
            for await (index, result) in group {
                if let result { parts.append((index, result)) }
            }
            return parts.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func musicClips(from fetched: [ResultPage], model current: FlowMusic,
                            station: inout FlowMusic.RadioConsensus) -> [Clip] {
        var seen = Set<String>()
        var clips = [Clip]()
        for result in fetched {
            for clip in result.page.clips.lazy.filter(result.source.accepts).prefix(20) {
                if let seed = result.relatedID { station.record(clip, from: seed) }
                if seen.insert(clip.id).inserted { clips.append(clip) }
            }
        }
        return current.deduplicateSongs(clips)
    }

    private func refresh(_ requested: Request, force: Bool = false) async {
        guard !Task.isCancelled, requested == request else { return }
        mixes.activate(requested, initial: Mix())
        if force { mixes[requested]?.rotation += 1 }
        guard force || mixes[requested]?.displayed == nil else { return }
        if TubaApp.testing {
            let fixture = [Clip(id: "fixture-\(requested.surface)", title: "\(requested.surface.rawValue) fixture", category: "Music")]
            mixes[requested]?.pages = fixture
            mixes[requested]?.displayed = fixture
            return
        }
        let rotation = mixes[requested]?.rotation ?? 0
        let currentModel = model
        let history = library.privateMode ? [] : library.data.liked + library.data.saved + library.data.history
        let targets = requested.sources(model: currentModel, rotation: rotation)
        let blocked = library.membersOnly.union(library.excluded).union(library.disliked)
        let ratings = account.ratings
        @Sendable func chooseSeeds(_ matches:[Clip]) async -> [Clip] {
            await Task.detached(priority:.userInitiated) {
                requested.radioSeeds(model:currentModel, matches:matches, rotation:rotation) {
                    !blocked.contains($0.id) && ratings[$0.id] != .dislike
                }
            }.value
        }
        let id = UUID()
        let loadTime = Date()
        let shownSnapshot = currentModel.shown ?? [:]
        requestID = id
        loading = requested
        loadingMore = false
        failed = nil
        mixes[requested]?.exhausted = false
        defer { if id == requestID { loading = nil } }

        // For Radio, start related fetches for already-known local seeds in parallel
        // with search queries so we don't pay two sequential network round-trips.
        async let search = fetchPages(targets)
        let eagerSeeds: [Clip] = requested.surface == .radio && requested.hasSeeds
            ? await chooseSeeds([])
            : []
        guard !Task.isCancelled, id == requestID, requested == request else { return }
        let eagerRelatedTask: Task<[ResultPage], Never>? = !eagerSeeds.isEmpty
            ? Task { await fetchPages(eagerSeeds.map { Request.Source(feed: .related($0.id)) }) }
            : nil
        defer { eagerRelatedTask?.cancel() }

        var fetched = await search
        guard !Task.isCancelled, id == requestID, requested == request else { return }
        var station = FlowMusic.RadioConsensus()
        let initialClips = musicClips(from: fetched, model: currentModel, station: &station)

        // Commit Stage 1 immediately so songs appear right away.
        var committedDisplayed: [Clip] = []
        var committedIDs = Set<String>()
        if !initialClips.isEmpty {
            let ordered = await rankSnapshot(
                model: currentModel,
                catalog: initialClips,
                history: history,
                request: requested,
                shown: shownSnapshot,
                station: station,
                now: loadTime
            )
            guard !Task.isCancelled, id == requestID, requested == request else { return }
            mixes[requested]?.priorShown = shownSnapshot
            mixes[requested]?.frozenNow = loadTime
            mixes[requested]?.pages = initialClips
            mixes[requested]?.displayed = ordered
            mixes[requested]?.pageDepth = 0
            mixes[requested]?.continuations = fetched.filter { $0.token != nil }
            if requested.surface == .radio { mixes[requested]?.station = station }
            committedDisplayed = ordered
            committedIDs = Set(ordered.map(\.id))
        }

        var combinedClips = initialClips
        if requested.surface == .radio, requested.hasSeeds {
            let related: [ResultPage]
            let seedsUsed: [Clip]
            if let eagerRelatedTask {
                related = await eagerRelatedTask.value
                seedsUsed = eagerSeeds
            } else {
                seedsUsed = await chooseSeeds(initialClips)
                guard !Task.isCancelled, id == requestID, requested == request else { return }
                related = seedsUsed.isEmpty ? [] : await fetchPages(seedsUsed.map { Request.Source(feed: .related($0.id)) })
            }
            guard !Task.isCancelled, id == requestID, requested == request else { return }
            for result in related {
                if !library.privateMode, let seed = seedsUsed.first(where: { $0.id == result.relatedID }) {
                    library.flow.recordRelatedMusic(seed, related: result.page.clips)
                }
            }
            let neighbors = musicClips(from: related, model: currentModel, station: &station)
            fetched += related
            if !neighbors.isEmpty {
                combinedClips = currentModel.deduplicateSongs(initialClips + neighbors)
                let committedSongs = Set(committedDisplayed.map(\.songFingerprint))
                let newNeighbors = neighbors.filter { !committedIDs.contains($0.id) && !committedSongs.contains($0.songFingerprint) }
                if committedDisplayed.isEmpty {
                    let ordered = await rankSnapshot(
                        model: currentModel,
                        catalog: combinedClips,
                        history: history,
                        request: requested,
                        shown: shownSnapshot,
                        station: station,
                        now: loadTime
                    )
                    guard !Task.isCancelled, id == requestID, requested == request else { return }
                    mixes[requested]?.priorShown = shownSnapshot
                    mixes[requested]?.frozenNow = loadTime
                    mixes[requested]?.displayed = ordered
                } else if !newNeighbors.isEmpty {
                    // Append newly arrived related tracks without reordering already-visible rows.
                    let appended = await rankSnapshot(
                        model: currentModel,
                        catalog: newNeighbors,
                        history: [],
                        request: requested,
                        shown: shownSnapshot,
                        station: station,
                        now: loadTime,
                        excludingIDs: committedIDs
                    )
                    guard !Task.isCancelled, id == requestID, requested == request else { return }
                    mixes[requested]?.displayed = committedDisplayed + appended
                }
                mixes[requested]?.pages = combinedClips
                mixes[requested]?.pageDepth = 0
                mixes[requested]?.continuations = fetched.filter { $0.token != nil }
                mixes[requested]?.station = station
            }
        }

        if combinedClips.isEmpty && committedDisplayed.isEmpty {
            failed = requested
        }
    }

    private func loadMore(for requested: Request) async {
        guard !loadingMore, loading == nil, requested == request, mixes[requested]?.exhausted != true, !TubaApp.testing else { return }
        let id = requestID
        loadingMore = true
        defer { if id == requestID { loadingMore = false } }

        let existing = mixes[requested]?.pages ?? []
        let currentDisplayed = mixes[requested]?.displayed ?? []
        var known = Set(existing.map(\.id)).union(currentDisplayed.map(\.id))
        var rawAdded = [Clip]()
        var nextCursors = [ResultPage]()
        let currentModel = model
        var station = mixes[requested]?.station ?? .init()
        let shownSnapshot = mixes[requested]?.priorShown ?? (currentModel.shown ?? [:])
        let loadTime = mixes[requested]?.frozenNow ?? Date()

        let cursors = mixes[requested]?.continuations ?? []
        if !cursors.isEmpty {
            let nextPages = await fetchPages(cursors.map(\.source), after: cursors)
            guard !Task.isCancelled, id == requestID, requested == request else { return }
            for page in nextPages {
                if let token = page.token,
                   !cursors.contains(where: { $0.token == token }) {
                    nextCursors.append(page)
                }
            }
            rawAdded += musicClips(from: nextPages, model: currentModel, station: &station).filter {
                known.insert($0.id).inserted
            }
        }

        var depth = mixes[requested]?.pageDepth ?? 0
        if rawAdded.count < 4, requested.hasSeeds, depth < maxSeedDepth {
            depth += 1
            let nextFeeds = requested.sources(model: currentModel, rotation: mixes[requested]?.rotation ?? 0, depth: depth)
            if !nextFeeds.isEmpty {
                let extraPages = await fetchPages(nextFeeds)
                guard !Task.isCancelled, id == requestID, requested == request else { return }
                nextCursors += extraPages.filter { $0.token != nil }
                rawAdded += musicClips(from: extraPages, model: currentModel, station: &station).filter {
                    known.insert($0.id).inserted
                }
            }
            mixes[requested]?.pageDepth = depth
        }

        if requested.surface == .radio { mixes[requested]?.station = station }
        mixes[requested]?.continuations = nextCursors
        if !rawAdded.isEmpty {
            // Rank only the new batch and append so visible rows never jump or reorder.
            let appended = await rankSnapshot(
                model: currentModel,
                catalog: rawAdded,
                history: [],
                request: requested,
                shown: shownSnapshot,
                station: station,
                now: loadTime,
                excludingIDs: Set(currentDisplayed.map(\.id))
            )
            guard !Task.isCancelled, id == requestID, requested == request else { return }
            let existingIDs = Set(currentDisplayed.map(\.id))
            let existingSongs = Set(currentDisplayed.map(\.songFingerprint))
            let uniqueAppended = appended.filter { !existingIDs.contains($0.id) && !existingSongs.contains($0.songFingerprint) }
            mixes[requested]?.pages = existing + rawAdded
            if !uniqueAppended.isEmpty {
                mixes[requested]?.displayed = currentDisplayed + uniqueAppended
            } else if nextCursors.isEmpty && (!requested.hasSeeds || depth >= maxSeedDepth) {
                mixes[requested]?.exhausted = true
            }
        } else if nextCursors.isEmpty && (!requested.hasSeeds || depth >= maxSeedDepth) {
            mixes[requested]?.exhausted = true
        }
    }
}

private extension FlowMusic.Surface {
    var symbol: String {
        switch self {
        case .quick: "bolt.heart"
        case .radio: "dot.radiowaves.left.and.right"
        case .discover: "sparkles"
        }
    }
    var gradient: [Color] {
        switch self {
        case .quick: [Color.indigo, Color.purple.opacity(0.9), Color.indigo.opacity(0.7)]
        case .radio: [Color.purple, Color.pink.opacity(0.8), Color.indigo.opacity(0.8)]
        case .discover: [Color.teal, Color.indigo.opacity(0.85), Color.blue.opacity(0.75)]
        }
    }
    var subtitle: String {
        switch self {
        case .quick: "Favorites, recent plays and songs worth a repeat"
        case .radio: "A mix of related artists and familiar tracks"
        case .discover: "New releases and artists you haven’t heard here"
        }
    }
}
