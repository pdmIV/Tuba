import SwiftUI

struct Following: View {
    @Environment(Library.self) var store
    @State private var clips: [Clip] = []
    @State private var failed = 0
    @State private var busy = false
    @State private var filter = "All"
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading, spacing:16) {
                if store.data.follows.isEmpty {
                    ContentUnavailableView("Follow your favorites", systemImage:"person.2", description:Text("Use the menu beside a video to follow its channel on this device."))
                } else {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(store.data.follows, id: \.channelID) { item in
                                NavigationLink {
                                     ChannelView(owner:item)
                                } label: {
                                    VStack {
                                        Poster(clip:item,size:.compact).frame(width:62,height:62).clipShape(Circle())
                                        Text(item.channel).font(.caption).lineLimit(1).frame(width:85)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }.scrollIndicators(.hidden).modifier(FeedScrollFeedback(horizontal:true))
                    Picker("Uploads",selection:$filter) {
                        ForEach(["All","Unwatched","Live"],id:\.self) { Text($0) }
                    }.pickerStyle(.segmented)
                    if busy { ProgressView().frame(maxWidth:.infinity) }
                    if failed > 0 { Text("Couldn’t refresh \(failed) channels. Pull down to retry.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(clips.filter { item in
                        !store.membersOnly.contains(item.id) && !store.data.hidden.contains(item.id) && (filter == "All" ||
                            (filter == "Unwatched" && !store.data.seen(item.id)) ||
                            (filter == "Live" && item.length.uppercased() == "LIVE"))
                    }) { clip in VideoCard(clip:clip) }
                }
            }.padding(.horizontal)
        }.modifier(FeedScrollFeedback()).oledCanvas().navigationTitle("Following").task(id:store.data.follows) { await refresh() }.refreshable { await refresh() }
    }

    func refresh() async {
        busy = true
        defer { busy = false }
        var latest: [Clip] = []
        var errors = 0
        let channels = store.data.follows
        for start in stride(from:0,to:channels.count,by:4) {
            if Task.isCancelled { return }
            await withTaskGroup(of: [Clip]?.self) { group in
                for owner in channels.dropFirst(start).prefix(4) {
                    group.addTask {
                        guard let page = try? await Catalog.shared.page(.channel(owner.channelID)) else { return nil }
                        return page.clips.prefix(12).map { clip in
                            var c = clip
                            c.channel = owner.channel
                            c.channelID = owner.channelID
                            return c
                        }
                    }
                }
                for await batch in group {
                    if let batch { latest += batch } else { errors += 1 }
                }
            }
        }
        guard !Task.isCancelled else { return }
        failed = errors
        var seen = Set<String>()
        clips = latest.compactMap { clip -> (clip:Clip,age:Int)? in
            guard seen.insert(clip.id).inserted else { return nil }
            return (clip,Self.age(clip.detail))
        }.sorted { $0.age < $1.age }.map(\.clip)
    }
    nonisolated static func age(_ detail:String) -> Int {
        let words = detail.lowercased().split(separator:" ")
        for (index,word) in words.enumerated() where index > 0 {
            for (prefix,seconds) in ["second":1,"minute":60,"hour":3600,"day":86400,"week":604800,"month":2592000,"year":31536000] where word.hasPrefix(prefix) {
                return min(9999,max(0,Int(words[index-1]) ?? 1)) * seconds
            }
        }
        return Int.max
    }
}

struct LikedView: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) private var store
    @Environment(Playback.self) private var p
    @State private var loadingMore = false

    var body: some View {
        @Bindable var store = store
        if !account.connected {
            ClipList(name:"Liked",clips:$store.data.liked)
        } else {
            let remote = account.likedVideos
            let remoteIDs = Set(remote.map(\.id))
            let localOnly = store.data.liked.filter { !remoteIDs.contains($0.id) }
            List {
                Group {
                    if !remote.isEmpty {
                        Button("Play all",systemImage:"play.fill") {
                            guard let first = remote.first else { return }
                            p.library.data.queue = Array((remote + localOnly).dropFirst())
                            p.play(first)
                        }
                    }
                    if !remote.isEmpty {
                        Section("YouTube") {
                            ForEach(Array(remote.enumerated()),id:\.element.id) { index,clip in
                                VideoCard(clip:clip,compact:true)
                                    .onAppear {
                                        if index >= remote.count - 3 {
                                            loadMore()
                                        }
                                    }
                            }
                        }
                    }
                    if !localOnly.isEmpty {
                        Section("On this device") {
                            ForEach(localOnly) { clip in
                                VideoCard(clip:clip,compact:true)
                                    .swipeActions {
                                        Button("Remove",role:.destructive) {
                                            store.data.liked.removeAll { $0.id == clip.id }
                                        }
                                    }
                            }
                        }
                    }
                    if loadingMore {
                        ProgressView().frame(maxWidth:.infinity)
                    } else if account.nextLikedPage != nil && !remote.isEmpty {
                        Button("Load more") { loadMore() }.frame(maxWidth:.infinity)
                    }
                }.tubaRowBackground()
            }
            .modifier(FeedScrollFeedback())
            .oledList()
            .listStyle(.plain)
            .navigationTitle("Liked")
            .overlay {
                if remote.isEmpty && localOnly.isEmpty {
                    if account.busy { ProgressView("Loading liked videos…") }
                    else { ContentUnavailableView("No liked videos",systemImage:"hand.thumbsup") }
                }
            }
            .task(id:account.sessionID) {
                if account.likedVideos.isEmpty && !account.busy {
                    await account.loadLiked()
                }
            }
            .refreshable { await account.loadLiked() }
        }
    }

    private func loadMore() {
        guard !loadingMore,let cursor = account.nextLikedPage else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            await account.loadLiked(after:cursor)
        }
    }
}

struct ClipList: View {
    let name: String
    @Binding var clips: [Clip]
    @Environment(Playback.self) var p
    var body: some View {
        List {
            Group {
                if !clips.isEmpty {
                    Button("Play all",systemImage:"play.fill") {
                        guard let first = clips.first else { return }
                        p.library.data.queue = Array(clips.dropFirst())
                        p.play(first)
                    }
                }
                ForEach(clips) { clip in VideoCard(clip:clip,compact:true) }
                    .onDelete { clips.remove(atOffsets:$0) }
                    .onMove { clips.move(fromOffsets:$0,toOffset:$1) }
            }.tubaRowBackground()
        }.modifier(FeedScrollFeedback()).oledList().listStyle(.plain).navigationTitle(name)
            .toolbar { EditButton() }
            .overlay { if clips.isEmpty { ContentUnavailableView("No videos",systemImage:"rectangle.stack") } }
    }
}

struct LibraryView: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) var store
    @Binding var settings: Bool
    @State private var newList = false
    @State private var name = ""
    var body: some View {
        @Bindable var store = store
        List {
            Group {
                if let warning = store.warning { Text(warning).foregroundStyle(.orange) }
                Section {
                    NavigationLink { ClipList(name:"Queue", clips:$store.data.queue) } label: { Label("Queue",systemImage:"text.line.first.and.arrowtriangle.forward") }
                    NavigationLink { ClipList(name:"Watch Later",clips:$store.data.saved) } label: { Label("Watch Later",systemImage:"bookmark") }
                    NavigationLink { LikedView() } label: { Label("Liked",systemImage:"hand.thumbsup") }
                    NavigationLink { Following() } label: { Label("Following",systemImage:"play.rectangle.on.rectangle") }
                    NavigationLink { DownloadsView() } label: { Label("Downloads",systemImage:"arrow.down.circle") }
                    NavigationLink { LibraryHistory() } label: { Label("History",systemImage:"clock.arrow.circlepath") }
                } header: { Text("On this device") }
                Section("YouTube") {
                    AccountLink()
                    if account.connected {
                        if let channel = account.channel {
                            NavigationLink {
                                ChannelView(owner:Clip(id:"",title:channel.snippet.title,channel:channel.snippet.title,channelID:channel.id))
                            } label: { Label("My channel",systemImage:"person.crop.circle") }
                        }
                        NavigationLink { AccountHistory() } label: { Label("YouTube history",systemImage:"clock.arrow.circlepath") }
                    }
                }
                Section("Playlists") {
                    Button("New playlist",systemImage:"plus") { name = ""; newList = true }
                    ForEach(store.data.lists.keys.sorted(),id:\.self) { key in
                        NavigationLink {
                            ClipList(name:key,clips:Binding(get:{store.data.lists[key] ?? []}, set:{store.data.lists[key] = $0}))
                        } label: { Label(key,systemImage:"play.rectangle.on.rectangle") }
                            .swipeActions { Button("Delete",role:.destructive) { store.data.lists[key] = nil } }
                    }
                }
            }.tubaRowBackground()
        }.oledList().navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement:.topBarTrailing) {
                    Button("Settings",systemImage:"gearshape") { settings = true }
                }.sharedBackgroundVisibility(.hidden)
            }
            .alert("New playlist",isPresented:$newList) {
                TextField("Name",text:$name)
                Button("Cancel",role:.cancel) {}
                Button("Create") {
                    let key = name.trimmingCharacters(in:.whitespacesAndNewlines)
                    if !key.isEmpty && store.data.lists[key] == nil { store.data.lists[key] = [] }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || store.data.lists[name] != nil)
            }
    }
}

private struct LibraryHistory: View {
    enum Format:String,CaseIterable { case all = "All", videos = "Videos", shorts = "Shorts" }

    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @State private var format = Format.all
    @State private var query = ""

    var body:some View {
        let local = library.data.history.filter(matches)
        let localIDs = Set(library.data.history.map(\.id))
        let imported = account.imported.filter { !localIDs.contains($0.id) && matches($0.clip) }
        List {
            Group {
                Picker("Format",selection:$format) {
                    ForEach(Format.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if !local.isEmpty {
                    Section("Watched in Tuba") {
                        ForEach(local) { clip in
                            historyRow(clip)
                                .swipeActions { Button("Remove",role:.destructive) { remove(clip.id) } }
                        }
                    }
                }
                if !imported.isEmpty {
                    Section("Google Takeout") {
                        ForEach(imported) { row in
                            VStack(alignment:.leading,spacing:6) {
                                historyRow(row.clip)
                                Text(row.time.formatted(date:.abbreviated,time:.shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if local.isEmpty && imported.isEmpty {
                    ContentUnavailableView("No matching history",systemImage:"clock.arrow.circlepath")
                }
            }.tubaRowBackground()
        }
        .modifier(FeedScrollFeedback())
        .oledList()
        .navigationTitle("History")
        .searchable(text:$query,prompt:"Search watch history")
    }

    private func matches(_ clip:Clip) -> Bool {
        (format == .all || clip.short == (format == .shorts)) &&
            (query.isEmpty || clip.title.localizedCaseInsensitiveContains(query) || clip.channel.localizedCaseInsensitiveContains(query))
    }
    private func historyRow(_ clip:Clip) -> some View {
        VStack(alignment:.leading,spacing:5) {
            if clip.short { Label("Short",systemImage:"rectangle.portrait").font(.caption).foregroundStyle(.secondary) }
            VideoCard(clip:clip,compact:true)
        }
    }
    private func remove(_ id:String) {
        var data = library.data
        data.history.removeAll { $0.id == id }
        data.position[id] = nil
        data.progress[id] = nil
        data.watchedIDs?.remove(id)
        library.data = data
    }
}

struct Preferences: View {
    @Environment(Playback.self) var player
    @Environment(Library.self) var store
    @Environment(\.dismiss) var dismiss
    @AppStorage("showContinue") private var showContinue = true
    @AppStorage("hideShorts") var hideShorts = false
    @AppStorage("exploreIncludeShorts") private var exploreIncludeShorts = true
    @AppStorage("classicMiniPlayer") private var classicMiniPlayer = false
    @AppStorage("directShorts") private var directShorts = false
    @AppStorage("preloadShorts") private var preloadShorts = true
    @AppStorage("theme") var theme = "Dark"
    @AppStorage("flowNeuro") private var flowNeuro = false
    @State private var confirm = false
    @State private var exportURL: URL?
    @State private var exportError = false
    var body: some View {
        @Bindable var player = player
        @Bindable var store = store
        NavigationStack {
            Form {
                Group {
                    Section("Accounts and sync") {
                        AccountLink()
                        CloudSettingsLink()
                        NavigationLink {
                            AccountHistory()
                        } label: { Label("Import watch-history.json",systemImage:"square.and.arrow.down") }
                            .accessibilityIdentifier("settings-watch-history")
                    }
                    Section("Personalization") {
                        NavigationLink { RecommendationSettings() } label: {
                            Label("Recommendations",systemImage:"sparkles")
                        }
                        NavigationLink {
                            SpotifyView()
                        } label: { Label("Spotify taste",systemImage:"music.note.list") }
                            .accessibilityIdentifier("settings-spotify-taste")
                        if flowNeuro {
                            NavigationLink { FlowTasteView() } label: {
                                let persona = store.flow.state.home.persona
                                Label {
                                    VStack(alignment:.leading,spacing:2) {
                                        Text("Your taste")
                                        Text(persona.title).font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: { Image(systemName:persona.symbol) }
                            }.accessibilityIdentifier("flow-taste")
                        }
                        NavigationLink {
                            TranscriptInsightsSettings()
                        } label: { Label("Transcript Insights",systemImage:"text.bubble") }
                    }
                    Section("Appearance") {
                        Toggle("Show Continue Watching",isOn:$showContinue)
                        Picker("Theme",selection:$theme) { ForEach(["System","Dark","OLED Black","Light"],id:\.self) { Text($0) } }
                        NavigationLink("Colors") { ColorSettings() }
                        NavigationLink("Haptics") { HapticSettings() }
                        Toggle("Use classic mini-player bar",isOn:$classicMiniPlayer)
                    }
                    Section("Feeds and Shorts") {
                        Toggle("Include Shorts in Explore",isOn:$exploreIncludeShorts)
                        Toggle("Hide Shorts tab",isOn:$hideShorts)
                        if !hideShorts {
                            Toggle("Open Shorts full screen",isOn:$directShorts)
                            Toggle("Preload nearby Shorts",isOn:$preloadShorts)
                        }
                    }
                    Section {
                        Picker("Preferred language",selection:$player.preferredLanguage) {
                            ForEach(PreferredLanguage.options) { option in
                                Text(PreferredLanguage.pickerLabel(for:option)).tag(option.code)
                            }
                        }
                        .accessibilityIdentifier("settings-preferred-language")
                        Toggle("Autoplay related videos",isOn:$player.autoplay)
                        Toggle("Skip creator sponsorships",isOn:$player.skipSponsors)
                    } header: { Text("Playback") } footer: {
                        Text("Preferred language applies to video audio tracks, previews, captions and Transcript Insights when available. Tuba plays program streams and skips separate ad entries. Ads embedded in the stream may still play. YouTube can restrict unofficial playback. Optional SponsorBlock sends a four-character hash prefix to sponsor.ajay.app. Pausing history disables lookups.")
                    }
                    Section {
                        Toggle("Pause history and searches",isOn:$store.privateMode)
                        if let exportURL {
                            ShareLink(item:exportURL) { Label("Share library export",systemImage:"square.and.arrow.up") }
                        } else {
                            Button("Prepare library export",systemImage:"square.and.arrow.up") {
                                do {
                                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("Tuba-Library.json")
                                    try JSONEncoder().encode(store.data).write(to:file,options:[.atomic,.completeFileProtection])
                                    exportURL = file
                                } catch { exportError = true }
                            }
                        }
                        if exportError { Text("Couldn’t prepare export. Check available storage.").foregroundStyle(.orange) }
                        Button("Restore hidden videos") {
                            let ids = store.data.hidden
                            store.data.hidden.removeAll()
                            if !store.privateMode {
                                store.flow.edit { profile in
                                    for id in ids { profile.home.suppressedVideos?[id] = nil }
                                }
                            }
                        }.disabled(store.data.hidden.isEmpty)
                        Button("Clear local watch and search history",role:.destructive) { confirm = true }
                    } header: { Text("Privacy and data") } footer: { Text("New means unwatched in Tuba. Clearing history resets these badges. Private mode hides badges and stops saving playback history. YouTube actions still update your account.") }
                    Section("Diagnostics") {
                        NavigationLink {
                            PerformanceView()
                        } label: { Label("Performance",systemImage:"gauge.with.dots.needle.67percent") }
                        .accessibilityIdentifier("settings-performance")
                        Button("Play Apple test stream",systemImage:"waveform") {
                            dismiss()
                            Task { try? await Task.sleep(for:.milliseconds(450)); player.play(.sample) }
                        }
                    }
                    Section("About") {
                        NavigationLink("Open source licenses") { LicensesView() }
                        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
                        LabeledContent("Tuba",value:"\(version) (build \(build))")
                        LabeledContent("Developer",value:"Peter D. Mora IV")
                        Link("GitHub repository",destination:URL(string:"https://github.com/pdmIV/Tuba")!)
                    }
                }.tubaRowBackground()
            }.oledList().navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .onDisappear { if let exportURL { try? FileManager.default.removeItem(at:exportURL) } }
                .confirmationDialog("Clear local history and playback positions?",isPresented:$confirm) {
                    Button("Clear history",role:.destructive) {
                        store.clearHistory()
                        if let exportURL { try? FileManager.default.removeItem(at:exportURL) }
                        exportURL = nil
                    }
                }
        }
    }
}

private struct HapticSettings:View {
    @AppStorage(TubaHaptic.buttons.rawValue) private var buttons = false
    @AppStorage(TubaHaptic.scrolling.rawValue) private var scrolling = false
    @AppStorage(TubaHaptic.swipes.rawValue) private var swipes = false
    @AppStorage(TubaHaptic.chapters.rawValue) private var chapters = false
    @AppStorage(TubaHaptic.strengthKey) private var strength = TubaHaptic.defaultStrength

    var body:some View {
        Form {
            Section {
                Toggle("Buttons and tabs",isOn:$buttons)
                Toggle("Feed scrolling",isOn:$scrolling)
                Toggle("Swipes",isOn:$swipes)
                Toggle("Chapter snapping",isOn:$chapters)
            } footer: {
                Text("Swipe feedback covers Shorts, horizontal rows and swiping down to minimize. Chapter snapping works with feedback off.")
            }
            Section("Strength") {
                HStack {
                    Text("Light")
                    Slider(value:$strength,in:0.2...1,step:0.1,onEditingChanged:{ editing in
                        if !editing { TubaHaptic.preview(strength) }
                    }).accessibilityLabel("Haptic strength")
                    Text("Strong")
                }
                Button("Try feedback") { TubaHaptic.preview(strength) }
            }
        }.navigationTitle("Haptics")
    }
}

private struct RecommendationSettings:View {
    @Environment(YouTubeAccount.self) private var account
    @AppStorage("signedInHomeMode") private var mode = HomeMode.hybrid
    @State private var connectHome = false
    @State private var disconnectHome = false
    @Environment(Library.self) private var library
    @AppStorage("flowNeuro") private var enabled = false
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var confirm = false
    var body:some View {
        Form {
            Group {
                Section {
                    Picker("Signed-in Home", selection:$mode) {
                    ForEach(HomeMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.accessibilityIdentifier("home-mode")
                switch mode {
                case .hybrid: Text("Rank YouTube Home videos with Tuba’s local recommendations.")
                case .youtube: Text("Use YouTube’s recommendations in order for Home and Shorts in For You. Tuba still filters watched, hidden and disliked videos.")
                case .flow: Text("Build Home from subscriptions, liked channels and local recommendations.")
                }
                if account.homeSession.identifier != nil {
                    Label("YouTube Home linked",systemImage:"link")
                    Button("Disconnect YouTube Home",role:.destructive) { disconnectHome = true }
                } else if mode.usesYouTube {
                    if account.connected {
                        Button("Connect YouTube Home") { connectHome = true }
                    } else {
                        Text("Sign in under YouTube account to connect your Home feed.").foregroundStyle(.secondary)
                    }
                }
            } header: { Text("For You") } footer: {
                Text("Hybrid and YouTube use a separate YouTube web sign-in stored on this device. If the feed is unavailable, Tuba falls back to FlowNeuro. Pausing history suspends the web feed.")
            }
            Section {
                Toggle("FlowNeuro",isOn:$enabled)
            } footer: {
                Text("Use Tuba’s on-device adaptation of FlowNeuro on Home and Shorts. It learns from playback, ratings, searches and hidden videos. Pausing history suspends learning and ranking.")
            }
            if enabled {
                Section {
                    Toggle("Discover related videos",isOn:$discovery)
                } footer: {
                    Text("On refresh and when loading more, send selected search terms, video IDs and channel IDs to YouTube for recommendations. Your profile stays on this device.")
                }
                profile("Home",library.flow.state.home)
                profile("Shorts",library.flow.state.shorts)
            }
            Section {
                Button("Reset recommendation profile",role:.destructive) { confirm = true }
                Link("Flow Android Client",destination:URL(string:"https://github.com/Flow-Tube/Flow")!)
            Link("How FlowNeuro works",destination:URL(string:"https://flow-tube.org/how-it-works")!)
            }
            }.tubaRowBackground()
        }
        .oledList()
        .navigationTitle("Recommendations")
        .sheet(isPresented:$connectHome) { HomeConnectionSheet() }
        .confirmationDialog("Clear the YouTube Home web session?",isPresented:$disconnectHome) {
            Button("Disconnect YouTube Home",role:.destructive) { account.homeSession.disconnect() }
        } message: { Text("You’ll stay signed in to your Tuba YouTube account.") }
        .confirmationDialog("Reset video, Shorts and music profiles?",isPresented:$confirm) {
            Button("Reset",role:.destructive) { library.flow.reset() }
        }
    }

    private func profile(_ label:String,_ profile:FlowProfile) -> some View {
        Section(label) {
            LabeledContent("Interactions",value:profile.interactions.formatted())
            if profile.interests.isEmpty { Text("Learning your interests").foregroundStyle(.secondary) }
            else { Text(profile.interests.prefix(6).joined(separator:" · ")).font(.subheadline) }
        }
    }
}
