import SwiftUI

struct MusicFeed: View {
    private struct Request: Hashable {
        let surface: FlowMusic.Surface
        let personal: Bool
        let seed: String
        let revision: Int
        let salt: Int
    }

    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @Environment(SpotifyAccount.self) private var spotify
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var surface = FlowMusic.Surface.quick
    @State private var radioSeed = ""
    @State private var refreshSalt = 0
    @State private var pages: [Request:[Clip]] = [:]
    @State private var continuations: [Request:[Page]] = [:]
    @State private var pageDepth: [Request:Int] = [:]
    @State private var exhausted: Set<Request> = []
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
        let activeSeed = surface == .radio ? radioSeed : ""
        return Request(
            surface: surface,
            personal: personalActive,
            seed: activeSeed,
            revision: personalActive ? library.flow.revision : 0,
            salt: refreshSalt
        )
    }

    private func canLoadMore(_ requested: Request, hasSeeds: Bool) -> Bool {
        guard !exhausted.contains(requested), !TubaApp.testing else { return false }
        let hasCursors = !(continuations[requested] ?? []).isEmpty
        let canRotate = requested.personal && hasSeeds && (pageDepth[requested] ?? 0) < maxSeedDepth
        return hasCursors || canRotate
    }

    var body: some View {
        let current = model
        let seedArtists = current.seedArtistNames(limit: 12)
        let hasSeeds = !seedArtists.isEmpty || !(current.seedTracks ?? []).isEmpty
        let disliked = library.data.disliked ?? []
        var seen = Set<String>()
        let history = library.privateMode ? [] : library.data.liked + library.data.saved + library.data.history
        let now = Date()
        let catalog = pages[request] ?? []
        let local = current.tracks.values.sorted { $0.id < $1.id } + history.filter(\.musicTrack)
        let candidates: [Clip] = switch surface {
        case .quick: current.heavy(now: now) + catalog + local
        case .radio: catalog + current.daily(now: now).flatMap { $0 } + local
        case .discover: catalog + local
        }
        let items = current.deduplicateSongs(candidates.filter {
            !library.membersOnly.contains($0.id) && !library.data.hidden.contains($0.id) &&
                !disliked.contains($0.id) && account.ratings[$0.id] != .dislike &&
                seen.insert($0.id).inserted
        })
        let unheard = items.filter { current.history[$0.id]?.isEmpty != false }
        let ranked = current.mix(surface == .discover && unheard.count >= 6 ? unheard : items, surface: surface, now: now)
        let diversified = FlowMusic.diversifyArtists(ranked, surface: surface)
        let tracks = current.demoteShownAndSkipped(diversified, surface: surface, now: now)
        let activeRequest = request
        let moreAvailable = canLoadMore(activeRequest, hasSeeds: hasSeeds)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: surface.symbol).font(.system(size: 30, weight: .medium)).accessibilityHidden(true)
                    Text(surface.rawValue).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(subtitle(for: surface, radioSeed: radioSeed, hasSeeds: hasSeeds && personalActive))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.86))
                }.foregroundStyle(.white).padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: surface.gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: .rect(cornerRadius: 24))

                Picker("Music mix", selection: $surface) {
                    ForEach(FlowMusic.Surface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("music-mix")

                if surface == .radio && personalActive && !seedArtists.isEmpty {
                    radioChipBar(artists: Array(seedArtists.prefix(8)))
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

                if loading == activeRequest && catalog.isEmpty {
                    ProgressView("Finding \(surface.rawValue.lowercased())…").frame(maxWidth: .infinity)
                } else {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, clip in
                        VideoCard(clip: clip, compact: true)
                            .onAppear {
                                if moreAvailable, loading == nil, !loadingMore,
                                   tracks.count >= 4, index >= tracks.count - 3 {
                                    Task { await loadMore(for: activeRequest, hasSeeds: hasSeeds) }
                                }
                            }
                    }
                    if loadingMore {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if moreAvailable && !tracks.isEmpty && loading == nil {
                        Button("Load more") {
                            Task { await loadMore(for: activeRequest, hasSeeds: hasSeeds) }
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
        .navigationTitle("Music")
        .oledCanvas()
        .task(id: request) { await refresh(request) }
        .refreshable {
            let nextSalt = refreshSalt &+ 1
            refreshSalt = nextSalt
            let next = Request(
                surface: surface,
                personal: personalActive,
                seed: surface == .radio ? radioSeed : "",
                revision: personalActive ? library.flow.revision : 0,
                salt: nextSalt
            )
            let task = Task { await refresh(next, force: true) }
            await task.value
        }
    }

    private func radioChipBar(artists: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                seedChip(title: "Your mix", value: "")
                ForEach(artists, id: \.self) { artist in
                    seedChip(title: artist, value: artist)
                }
            }
        }
    }

    private func seedChip(title: String, value: String) -> some View {
        let active = radioSeed == value
        return Button {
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

    private func rotated<T>(_ items: [T], count: Int, offset: Int) -> [T] {
        guard !items.isEmpty, count > 0 else { return [] }
        let take = min(count, items.count)
        let start = abs(offset) % items.count
        return (0..<take).map { items[(start + $0) % items.count] }
    }

    private func feeds(for requested: Request, depth: Int = 0) -> [Feed] {
        guard requested.personal, let current = library.flow.state.music else {
            return depth == 0 ? [.search(requested.surface.catalogQuery)] : []
        }
        let now = Date()
        let taste = current.taste(now: now)
        let artists = current.seedArtistNames(limit: 24)
        let seedTracks = current.seedTrackQueries(limit: 24)
        guard !artists.isEmpty || !seedTracks.isEmpty else {
            return depth == 0 ? [.search(requested.surface.catalogQuery)] : []
        }

        let offsetBase = requested.salt + depth
        var queries = [Feed]()
        switch requested.surface {
        case .quick:
            let picks = rotated(seedTracks, count: 2, offset: offsetBase * 2)
            for track in picks {
                queries.append(.search(String("\(track.artist) \(track.title)".prefix(75)) + " official audio"))
            }
            let artistPick = rotated(artists, count: max(1, 3 - queries.count), offset: offsetBase)
            for artist in artistPick {
                queries.append(.search(String(artist.prefix(75)) + " official audio"))
            }
        case .radio:
            if !requested.seed.isEmpty {
                if depth == 0 {
                    let target = requested.seed.lowercased()
                    if let local = current.tracks.values.first(where: {
                        !current.blocked.contains($0.artistKey) &&
                            $0.channel.lowercased().contains(target) &&
                            Clip.valid($0.id)
                    }) {
                        queries.append(.related(local.id))
                    }
                    queries.append(.search(String(requested.seed.prefix(70)) + " similar artists songs"))
                    queries.append(.search(String(requested.seed.prefix(75)) + " official audio"))
                } else {
                    queries.append(.search(String(requested.seed.prefix(70)) + " radio mix songs"))
                }
            } else {
                if depth == 0 {
                    let localSeed = current.heavy(now: now).first ?? current.tracks.values
                        .filter { !current.blocked.contains($0.artistKey) }
                        .max { (current.history[$0.id]?.last ?? .distantPast) < (current.history[$1.id]?.last ?? .distantPast) }
                    if let localSeed, Clip.valid(localSeed.id) {
                        queries.append(.related(localSeed.id))
                    }
                }
                for artist in rotated(artists, count: queries.isEmpty ? 3 : 2, offset: offsetBase * 2) {
                    queries.append(.search(String(artist.prefix(70)) + " similar artists songs"))
                }
            }
        case .discover:
            if depth == 0, let genre = taste.topGenres[FlowProfile.slot(now)].first {
                queries.append(.search("new " + String(genre.prefix(70)) + " official music"))
            }
            let start = offsetBase * 2 + 1
            let anchors = rotated(artists, count: 2, offset: start)
            for anchor in anchors {
                let neighbours = current.relatedArtists(for: anchor, limit: 4)
                if let neighbour = rotated(neighbours, count: 1, offset: offsetBase).first {
                    queries.append(.search(String(neighbour.prefix(70)) + " official audio"))
                } else {
                    queries.append(.search("artists like " + String(anchor.prefix(65)) + " official audio"))
                }
            }
            if queries.count < 3, let extra = rotated(artists, count: 1, offset: start + 2).first {
                queries.append(.search("artists like " + String(extra.prefix(65)) + " official audio"))
            }
        }
        return queries.isEmpty && depth == 0 ? [.search(requested.surface.catalogQuery)] : queries
    }

    private func fetchPages(_ targets: [Feed]) async -> [Page] {
        await withTaskGroup(of: (Int, Feed, Page?).self) { group in
            for (index, feed) in targets.enumerated() {
                group.addTask { (index, feed, try? await Catalog.shared.page(feed)) }
            }
            var parts = [(Int, Feed, Page)]()
            for await (index, feed, page) in group {
                if let page { parts.append((index, feed, page)) }
            }
            let ordered = parts.sorted { $0.0 < $1.0 }
            for (_, feed, page) in ordered {
                if !library.privateMode, case .related(let seedID) = feed,
                   let seed = library.flow.state.music?.tracks[seedID] {
                    library.flow.recordRelatedMusic(seed, related: page.clips)
                }
            }
            return ordered.map(\.2)
        }
    }

    private func fetchContinuations(_ cursors: [Page]) async -> [Page] {
        await withTaskGroup(of: (Int, Page?).self) { group in
            for (index, previous) in cursors.prefix(3).enumerated() {
                group.addTask { (index, try? await Catalog.shared.page(.home, after: previous)) }
            }
            var parts = [(Int, Page)]()
            for await (index, page) in group {
                if let page { parts.append((index, page)) }
            }
            return parts.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func musicClips(from fetched: [Page], model current: FlowMusic) -> [Clip] {
        var seen = Set<String>()
        let filtered = fetched.flatMap { page in
            page.clips.filter { !$0.short && $0.live != true && ($0.musicTrack || $0.flowMusic) }.prefix(20)
        }.filter { seen.insert($0.id).inserted }
        return current.deduplicateSongs(filtered)
    }

    private func refresh(_ requested: Request, force: Bool = false) async {
        guard force || pages[requested] == nil else { return }
        if TubaApp.testing {
            pages[requested] = [Clip(id: "fixture-\(requested.surface)", title: "\(requested.surface.rawValue) fixture", category: "Music")]
            return
        }
        let targets = feeds(for: requested, depth: 0)
        let id = UUID()
        requestID = id
        loading = requested
        loadingMore = false
        failed = nil
        exhausted.remove(requested)
        defer { if id == requestID { loading = nil } }
        let fetched = await fetchPages(targets)
        guard !Task.isCancelled, id == requestID, requested == request else { return }
        let clips = musicClips(from: fetched, model: model)
        if clips.isEmpty {
            failed = requested
        } else {
            pages[requested] = clips
            pageDepth[requested] = 0
            continuations[requested] = fetched.filter { $0.token != nil && !$0.version.isEmpty }
            if !library.privateMode {
                let ids = Array(clips.prefix(12).map(\.id))
                let now = Date()
                library.flow.edit { state in
                    if state.music == nil { state.music = FlowMusic() }
                    state.music?.markShown(ids, now: now)
                }
            }
        }
    }

    private func loadMore(for requested: Request, hasSeeds: Bool) async {
        guard !loadingMore, loading == nil, requested == request, !exhausted.contains(requested), !TubaApp.testing else { return }
        let id = requestID
        loadingMore = true
        defer { if id == requestID { loadingMore = false } }

        let existing = pages[requested] ?? []
        var known = Set(existing.map(\.id))
        var knownSongs = Set(existing.map(\.songFingerprint))
        var added = [Clip]()
        var nextCursors = [Page]()
        let currentModel = model

        let cursors = continuations[requested] ?? []
        if !cursors.isEmpty {
            let nextPages = await fetchContinuations(cursors)
            guard !Task.isCancelled, id == requestID, requested == request else { return }
            for page in nextPages {
                if let token = page.token, !page.version.isEmpty,
                   !cursors.contains(where: { $0.token == token }) {
                    nextCursors.append(page)
                }
            }
            added += musicClips(from: nextPages, model: currentModel).filter {
                known.insert($0.id).inserted && knownSongs.insert($0.songFingerprint).inserted
            }
        }

        var depth = pageDepth[requested] ?? 0
        if added.count < 4, requested.personal, hasSeeds, depth < maxSeedDepth {
            depth += 1
            let nextFeeds = feeds(for: requested, depth: depth)
            if !nextFeeds.isEmpty {
                let extraPages = await fetchPages(nextFeeds)
                guard !Task.isCancelled, id == requestID, requested == request else { return }
                nextCursors += extraPages.filter { $0.token != nil && !$0.version.isEmpty }
                added += musicClips(from: extraPages, model: currentModel).filter {
                    known.insert($0.id).inserted && knownSongs.insert($0.songFingerprint).inserted
                }
            }
            pageDepth[requested] = depth
        }

        continuations[requested] = nextCursors
        if !added.isEmpty {
            pages[requested] = existing + added
        } else if nextCursors.isEmpty && (!requested.personal || !hasSeeds || depth >= maxSeedDepth) {
            exhausted.insert(requested)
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
    var catalogQuery: String {
        switch self {
        case .quick: "popular official music videos"
        case .radio: "radio singles official audio songs"
        case .discover: "new independent music releases official audio"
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
