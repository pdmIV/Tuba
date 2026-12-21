import SwiftUI

struct MusicFeed: View {
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var surface = FlowMusic.Surface.quick
    @State private var catalog = [Clip]()
    @State private var personalized = [Clip]()
    @State private var busy = false
    @State private var problem = false
    @State private var requestID = UUID()

    private var canDiscover:Bool { discovery && !library.privateMode }

    var body:some View {
        let model = library.privateMode ? FlowMusic() : library.flow.state.music ?? FlowMusic()
        let disliked = library.data.disliked ?? []
        var seen = Set<String>()
        let history = library.privateMode ? [] : library.data.liked + library.data.saved + library.data.history
        let candidates = catalog + (canDiscover ? personalized : [])
        let items = (candidates + model.tracks.values.sorted { $0.id < $1.id } + history.filter(\.musicTrack)).filter {
            !library.data.hidden.contains($0.id) && !disliked.contains($0.id) && account.ratings[$0.id] != .dislike &&
                seen.insert($0.id).inserted
        }
        let tracks = model.mix(items,surface:surface,now:Date())
        return ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                VStack(alignment:.leading,spacing:8) {
                    Image(systemName:"waveform").font(.system(size:30,weight:.medium)).accessibilityHidden(true)
                    Text("In rotation").font(.largeTitle.bold())
                    Text(library.privateMode ? "Explore music" : "A mix shaped by what you listen to")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.86))
                }.foregroundStyle(.white).padding(22).frame(maxWidth:.infinity,alignment:.leading)
                    .background(LinearGradient(colors:[Color.indigo,Color.purple.opacity(0.9),Color.indigo.opacity(0.7)],
                                               startPoint:.topLeading,endPoint:.bottomTrailing),in:.rect(cornerRadius:24))
                Picker("Music mix",selection:$surface) {
                    ForEach(FlowMusic.Surface.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                ForEach(tracks) { VideoCard(clip:$0,compact:true) }
                if busy { ProgressView().frame(maxWidth:.infinity) }
                else if problem {
                    Button("Retry music suggestions",systemImage:"arrow.clockwise") { Task { await refresh() } }
                        .buttonStyle(.glass)
                }
            }.padding(.horizontal).padding(.bottom,24)
        }
        .navigationTitle("Music")
        .oledCanvas()
        .task(id:canDiscover) { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        guard !TubaApp.testing else { return }
        let model = library.flow.state.music ?? FlowMusic()
        let taste = model.taste(now:Date())
        let context = FlowProfile.slot(Date())
        var queries = ["official music videos audio"]
        let discover = canDiscover
        if discover {
            queries += taste.artists.prefix(2).compactMap { taste.names[$0] }.map { String($0.prefix(75)) + " official music" }
            if let genre = taste.topGenres[context].first { queries.append(String(genre.prefix(75)) + " official songs") }
        }
        let id = UUID()
        requestID = id
        busy = true
        defer { if id == requestID { busy = false } }
        let requests = queries
        let result = await withTaskGroup(of:(Int,[Clip]).self) { group in
            for (index,query) in requests.enumerated() {
                group.addTask {
                    let clips = (try? await Catalog.shared.page(.search(query)).clips) ?? []
                    return (index,Array(clips.filter { !$0.short && $0.live != true && ($0.musicTrack || $0.flowMusic) }.prefix(25)))
                }
            }
            var parts = [(Int,[Clip])]()
            for await part in group { parts.append(part) }
            return parts.sorted { $0.0 < $1.0 }
        }
        guard !Task.isCancelled,id == requestID,discover == canDiscover else { return }
        problem = result.allSatisfy { $0.1.isEmpty }
        if let first = result.first,!first.1.isEmpty { catalog = first.1 }
        personalized = result.dropFirst().flatMap(\.1)
    }
}
