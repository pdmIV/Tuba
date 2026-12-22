import SwiftUI

struct MusicFeed: View {
    private struct Request:Hashable {
        let surface:FlowMusic.Surface
        let personal:Bool
    }

    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var surface = FlowMusic.Surface.quick
    @State private var pages:[Request:[Clip]] = [:]
    @State private var loading:Request?
    @State private var failed:Request?
    @State private var requestID = UUID()

    private var request:Request { Request(surface:surface,personal:discovery && !library.privateMode) }

    var body:some View {
        let model = library.privateMode ? FlowMusic() : library.flow.state.music ?? FlowMusic()
        let disliked = library.data.disliked ?? []
        var seen = Set<String>()
        let history = library.privateMode ? [] : library.data.liked + library.data.saved + library.data.history
        let now = Date()
        let catalog = pages[request] ?? []
        let local = model.tracks.values.sorted { $0.id < $1.id } + history.filter(\.musicTrack)
        let candidates:[Clip] = switch surface {
        case .quick: model.heavy(now:now) + catalog + local
        case .radio: catalog + model.daily(now:now).flatMap { $0 } + local
        case .discover: catalog + local
        }
        let items = candidates.filter {
            !library.membersOnly.contains($0.id) && !library.data.hidden.contains($0.id) &&
                !disliked.contains($0.id) && account.ratings[$0.id] != .dislike &&
                seen.insert($0.id).inserted
        }
        let unheard = items.filter { model.history[$0.id]?.isEmpty != false }
        let tracks = model.mix(surface == .discover && unheard.count >= 6 ? unheard : items,surface:surface,now:now)
        return ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                VStack(alignment:.leading,spacing:8) {
                    Image(systemName:"waveform").font(.system(size:30,weight:.medium)).accessibilityHidden(true)
                    Text(surface.rawValue).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(surface.subtitle)
                        .font(.subheadline).foregroundStyle(.white.opacity(0.86))
                }.foregroundStyle(.white).padding(22).frame(maxWidth:.infinity,alignment:.leading)
                    .background(LinearGradient(colors:[Color.indigo,Color.purple.opacity(0.9),Color.indigo.opacity(0.7)],
                                               startPoint:.topLeading,endPoint:.bottomTrailing),in:.rect(cornerRadius:24))
                Picker("Music mix",selection:$surface) {
                    ForEach(FlowMusic.Surface.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("music-mix")
                if loading == request && catalog.isEmpty {
                    ProgressView("Finding \(surface.rawValue.lowercased())…").frame(maxWidth:.infinity)
                } else {
                    ForEach(tracks) { VideoCard(clip:$0,compact:true) }
                }
                if failed == request {
                    Button("Retry music suggestions",systemImage:"arrow.clockwise") {
                        Task { await refresh(request,force:true) }
                    }.buttonStyle(.glass)
                }
            }.padding(.horizontal).padding(.bottom,24)
        }
        .navigationTitle("Music")
        .oledCanvas()
        .task(id:request) { await refresh(request) }
        .refreshable { await refresh(request,force:true) }
    }

    private func refresh(_ requested:Request,force:Bool = false) async {
        guard force || pages[requested] == nil else { return }
        if TubaApp.testing {
            pages[requested] = [Clip(id:"fixture-\(requested.surface)",title:"\(requested.surface.rawValue) fixture",category:"Music")]
            return
        }
        var feeds = [Feed.search(requested.surface.catalogQuery)]
        if requested.personal,let model = library.flow.state.music {
            let now = Date()
            let taste = model.taste(now:now)
            let artist = taste.artists.first.flatMap { taste.names[$0] }
            switch requested.surface {
            case .quick:
                if let artist { feeds.append(.search(String(artist.prefix(75)) + " official audio")) }
            case .radio:
                let seed = model.heavy(now:now).first ?? model.tracks.values.filter { !model.blocked.contains($0.artistKey) }
                    .max { (model.history[$0.id]?.last ?? .distantPast) < (model.history[$1.id]?.last ?? .distantPast) }
                if let seed,Clip.valid(seed.id) { feeds.insert(.related(seed.id),at:0) }
                else if let artist { feeds.insert(.search(String(artist.prefix(75)) + " similar artists songs"),at:0) }
            case .discover:
                if let genre = taste.topGenres[FlowProfile.slot(now)].first {
                    feeds.insert(.search("new " + String(genre.prefix(75)) + " official music"),at:0)
                }
            }
        }
        let id = UUID()
        requestID = id
        loading = requested
        failed = nil
        defer { if id == requestID { loading = nil } }
        let result = await withTaskGroup(of:(Int,[Clip]).self) { group in
            for (index,feed) in feeds.enumerated() {
                group.addTask {
                    let clips = (try? await Catalog.shared.page(feed).clips) ?? []
                    return (index,Array(clips.filter { !$0.short && $0.live != true && ($0.musicTrack || $0.flowMusic) }.prefix(25)))
                }
            }
            var parts = [(Int,[Clip])]()
            for await part in group { parts.append(part) }
            return parts.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        guard !Task.isCancelled,id == requestID,requested == request else { return }
        if result.isEmpty { failed = requested }
        else { pages[requested] = result }
    }
}

private extension FlowMusic.Surface {
    var catalogQuery:String {
        switch self {
        case .quick: "popular official music videos"
        case .radio: "radio singles official audio songs"
        case .discover: "new independent music releases official audio"
        }
    }
    var subtitle:String {
        switch self {
        case .quick: "Favorites, recent plays and songs worth a repeat"
        case .radio: "A mix of related artists and familiar tracks"
        case .discover: "New releases and artists you haven’t heard here"
        }
    }
}
