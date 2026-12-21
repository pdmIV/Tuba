import SwiftUI

struct Poster: View {
    let clip: Clip
    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                if !Clip.valid(clip.id) {
                    Image(systemName: "play.fill").foregroundStyle(.tint).font(.largeTitle)
                } else {
                    AsyncImage(url: clip.thumbnail) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "play.rectangle.fill").foregroundStyle(.tertiary)
                    }
                }
            }.clipped().accessibilityHidden(true)
    }
}

struct ClipActions: View {
    @Environment(Library.self) var store
    @Environment(Playback.self) var p
    let clip: Clip
    var body: some View {
        SaveButton(clip: clip)
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { p.enqueue(clip, first: true) }
        Button("Add to queue", systemImage: "text.badge.plus") { p.enqueue(clip) }
        if !store.data.lists.isEmpty {
            Menu("Add to playlist", systemImage: "music.note.list") {
                ForEach(store.data.lists.keys.sorted(), id: \.self) { key in
                    Button(key) {
                        if store.data.lists[key]?.contains(where: { $0.id == clip.id }) == false {
                            store.data.lists[key]?.append(clip)
                        }
                    }
                }
            }
        }
        if !clip.channelID.isEmpty {
            let following = store.data.follows.contains { $0.channelID == clip.channelID }
            Button(following ? "Unfollow locally" : "Follow on device", systemImage: following ? "person.badge.minus" : "person.badge.plus") {
                store.toggle(clip, in: \.follows)
            }
        }
        ShareLink(item: clip.link)
        Button("Hide from feeds", systemImage: "eye.slash") { store.data.hidden.insert(clip.id)
            if !store.privateMode { store.flow.record(.hide,clip:clip) }
        }
    }
}

struct VideoCard: View {
    @AppStorage("progressRGB") private var progressRGB = Palette.red
    let clip: Clip
    var compact = false
    @Environment(Playback.self) var p
    @Environment(Library.self) var store
    var body: some View {
        let layout = compact ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) :
            AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
            Button { p.play(clip) } label: {
                Poster(clip: clip)
                    .aspectRatio(16/9, contentMode: .fit)
                    .overlay(alignment:.topTrailing) { UnwatchedBadge(clip:clip) }
                    .overlay(alignment: .bottomTrailing) {
                        if !clip.length.isEmpty {
                            Text(clip.length).font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(.white).padding(4).background(.black.opacity(0.78), in: .rect(cornerRadius: 5)).padding(7)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let progress = store.data.progress[clip.id], !store.privateMode {
                            ProgressView(value: progress).tint(Palette.color(progressRGB))
                        }
                    }.clipShape(.rect(cornerRadius: compact ? 10 : 16))
            }.accessibilityLabel("Play " + clip.title).frame(width: compact ? 132 : nil)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Button { p.play(clip) } label: {
                        Text(clip.title).font(compact ? .subheadline.weight(.semibold) : .headline)
                            .multilineTextAlignment(.leading).lineLimit(2)
                    }
                    if !clip.channel.isEmpty {
                        if !clip.channelID.isEmpty {
                            NavigationLink {
                                Browsing(feed: .channel(clip.channelID), owner: clip).navigationTitle(clip.channel)
                            } label: { ChannelIdentity(clip:clip,compact:true) }
                        } else { Text(clip.channel).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    if !clip.metadata.isEmpty { Text(clip.metadata).foregroundStyle(.secondary).lineLimit(1) }
                }.font(.caption)
                Spacer(minLength: 0)
                if clip.id == "fixture" { SaveButton(clip: clip).labelStyle(.iconOnly) }
                else {
                    Menu { ClipActions(clip: clip) } label: { Image(systemName: "ellipsis").frame(width: 32,height: 32) }
                        .accessibilityLabel("Video actions")
                }
            }
        }.buttonStyle(.plain).contextMenu { ClipActions(clip: clip) }
    }
}

struct Browsing: View {
    @AppStorage("showContinue") private var showContinue = true
    @Environment(YouTubeAccount.self) private var account
    @AppStorage("flowNeuro") private var flowNeuro = false
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var personalized = true
    @State private var channels:[FeedChannel] = []
    @State private var notice:String?
    let feed: Feed
    var owner: Clip?
    var headerVisibility:((Bool) -> Void)?
    var autoPlayShorts = false
    @State private var scrollAnchor = 0
    @State private var launched = false
    @Environment(Library.self) var library
    @Environment(Playback.self) var p
    @State private var page = Page()
    @State private var busy = false
    @State private var message: String?
    @State private var category = "Explore"
    @State private var requestID = UUID()
    private let categories = ["Explore","Music","Gaming","Technology","News","Podcasts","Sports","Live"]
    var source: Feed { feed == .home && category != "Explore" ? .search(category) : feed }
    var flowActive:Bool { flowNeuro && !library.privateMode && (source == .home || source == .shorts) }
    var forYou:Bool { account.connected && personalized && (source == .home || source == .shorts) }
    var visible: [Clip] { page.clips.filter { !library.data.hidden.contains($0.id) } }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if account.connected && (feed == .home || feed == .shorts) {
                    HStack {
                        Picker("Feed",selection:Binding(get:{personalized && category == "Explore"},set:{ value in
                            personalized = value
                            category = "Explore"
                        })) {
                            Text("For You").tag(true)
                            Text("Explore").tag(false)
                        }.pickerStyle(.segmented)
                        Link(destination:URL(string:feed == .shorts ? "https://www.youtube.com/shorts/" : "https://www.youtube.com/")!) {
                            Label("YouTube",systemImage:"arrow.up.right").font(.caption.bold())
                        }.fixedSize()
                    }
                }
                if feed == .home {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(account.connected ? Array(categories.dropFirst()) : categories, id: \.self) { item in
                                Button(item) { category = item }.font(.subheadline.weight(.medium))
                                    .padding(.horizontal,15).padding(.vertical,9)
                                    .foregroundStyle(item == category ? Color(uiColor:.systemBackground) : Color.primary)
                                    .background(item == category ? Color.primary : Color.secondary.opacity(0.13), in: Capsule())
                            }
                        }
                    }.scrollIndicators(.hidden)
                    let ongoing = library.data.history.filter { (library.data.position[$0.id] ?? 0) > 0 }
                    if showContinue && category == "Explore" && !ongoing.isEmpty && !library.privateMode {
                        Text("Continue watching").font(.title3.bold())
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(ongoing.prefix(8)) { clip in VideoCard(clip: clip).frame(width: 225) }
                            }
                        }.scrollIndicators(.hidden)
                    }
                }
                if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                if let owner {
                    HStack {
                        ChannelIdentity(clip:owner)
                        Spacer()
                        ChannelButton(clip:owner)
                    }
                }
                if feed == .shorts {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum: 144), spacing: 12)], spacing: 16) {
                        ForEach(visible) { clip in
                            Button { p.shortSession = ShortSession(clips:visible,initial:clip.id) } label: {
                                Poster(clip: clip).aspectRatio(9/16, contentMode: .fit)
                                    .overlay { LinearGradient(colors:[.clear,.black.opacity(0.86)], startPoint:.center, endPoint:.bottom) }
                                    .overlay(alignment:.bottomLeading) {
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(clip.title).font(.subheadline.bold()).lineLimit(3)
                                            if !clip.ageLabel.isEmpty { Text(clip.ageLabel).font(.caption) }
                                        }.foregroundStyle(.white).multilineTextAlignment(.leading).padding(12)
                                    }.overlay(alignment:.topTrailing) { UnwatchedBadge(clip:clip) }
                                    .clipShape(.rect(cornerRadius: 16))
                            }.accessibilityLabel("Play Short " + clip.title)
                                .onAppear { if !autoPlayShorts { impression(clip) } }
                        }
                    }
                } else {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum: 310), spacing: 18, alignment: .top)], spacing: 22) {
                        ForEach(visible) { clip in
                            VideoCard(clip:clip).onAppear { impression(clip) }
                        }
                    }
                }
                if busy { ProgressView().frame(maxWidth:.infinity) }
                else if let message {
                    VStack(spacing: 12) {
                        Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Try again") { Task { await load() } }.buttonStyle(.glass)
                    }.frame(maxWidth:.infinity)
                } else if (forYou && !channels.isEmpty) || (page.token != nil && !page.version.isEmpty) {
                    Button("Load more") { Task { await load(more: true) } }.buttonStyle(.glass).frame(maxWidth:.infinity)
                } else if visible.isEmpty {
                    ContentUnavailableView("No videos", systemImage:"play.rectangle", description: Text("Try a different search or refresh the feed."))
                }
            }.padding(.horizontal).padding(.bottom,30)
        }
        .oledCanvas()
        .onScrollGeometryChange(for:Int.self) { geometry in
            guard feed == .home else { return 0 }
            let y = geometry.contentOffset.y + geometry.contentInsets.top
            return Int(max(0,min(y,geometry.contentSize.height - geometry.containerSize.height)) / 8)
        } action: { previous,current in
            if current <= 1 { headerVisibility?(true); scrollAnchor = current }
            else if current > previous {
                scrollAnchor = min(previous,scrollAnchor)
                if current - scrollAnchor >= 5 { headerVisibility?(false); scrollAnchor = current }
            } else {
                scrollAnchor = max(previous,scrollAnchor)
                if scrollAnchor - current >= 2 { headerVisibility?(true); scrollAnchor = current }
            }
        }
        .onChange(of:autoPlayShorts,initial:true) { _,active in
            if active { launchFirst() } else { launched = false }
        }
        .onChange(of:page.clips.first?.id) { _,_ in launchFirst() }
        .overlay {
            if autoPlayShorts && !launched && busy {
                ZStack { Color.black.ignoresSafeArea(); ProgressView().tint(.white) }
            }
        }
        .task(id:FeedKey(feed:source,account:forYou ? account.feedID : nil,flow:flowActive,discover:discovery)) { await load() }
        .refreshable { await load() }
    }

    private func impression(_ clip:Clip) {
        guard flowActive, !TubaApp.testing else { return }
        library.flow.expose(clip.id)
    }

    private func launchFirst() {
        guard autoPlayShorts, !launched, p.shortSession == nil, !p.inShorts,
              let first = visible.first else { return }
        launched = true
        p.shortSession = ShortSession(clips:visible,initial:first.id)
    }

    private func ranked(_ input:[Clip],more:Bool) async -> [Clip] {
        guard flowActive else { return input }
        let shorts = source == .shorts
        let snapshot = library.flow.state
        let profile = shorts ? snapshot.shorts : snapshot.home
        let progress = library.data.progress
        let watched = (library.data.watchedIDs ?? Set(library.data.history.map(\.id))).union(account.importedIDs)
        var subscribed = Set(library.data.follows.map(\.channelID))
        subscribed.formUnion(account.subscriptions.compactMap { $0.snippet.resourceId?.channelId })
        var candidates = input
        if !more && discovery && !TubaApp.testing {
            let seed = profile.finished.first ?? library.data.liked.first(where:{ $0.short == shorts })?.id
            let topic = profile.interests.prefix(4).randomElement()
            let extras = await FlowDiscovery.candidates(topic:topic,seed:seed,shorts:shorts)
            candidates += extras
        }
        let hidden = library.data.hidden
        let known = more ? Set(page.clips.map(\.id)) : []
        return await Task.detached(priority:.userInitiated) { [candidates,subscribed] in
            let eligible = candidates.filter { !hidden.contains($0.id) && !known.contains($0.id) }
            return snapshot.home.rank(eligible,watched:watched,subscribed:subscribed,shortVector:snapshot.shorts.general,progress:progress)
        }.value
    }

    func load(more: Bool = false) async {
        let id = UUID()
        requestID = id
        message = nil
        busy = true
        defer { if id == requestID { busy = false } }
        if TubaApp.testing {
            if feed == .shorts {
                page = Page(clips:[Clip(id:"shortA",title:"First Short",short:true),Clip(id:"shortB",title:"Second Short",short:true)])
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-long-home") {
                page = Page(clips:(0..<20).map { Clip(id:"item-\($0)",title:"Movie \($0)",channel:"Tuba") })
                return
            }
            let publicVideo = ProcessInfo.processInfo.arguments.contains("-public-video")
            page = Page(clips: [publicVideo ? Clip(id:"jNQXAC9IVRw",title:"Me at the zoo",channel:"jawed") :
                Clip(id:"fixture",title:"The art of sound",channel:"Tuba", length:"3:12")])
            return
        }
        let request = source
        let personal = forYou
        let session = account.sessionID
        if !more {
            channels = []
            notice = nil
            page = Page(clips: request == .home && !personal ? library.data.home : [])
        }
        do {
            if personal && (!more || !channels.isEmpty) {
                var seeds = channels
                if !more {
                    let local = library.data.follows + library.data.liked
                    let history = library.privateMode ? [] : library.data.history + account.imported.prefix(100).map(\.clip)
                    let fallback = PersonalFeed.localChannels(local + history)
                    do {
                        seeds = try await account.seeds()
                        if seeds.isEmpty { seeds = fallback }
                    } catch {
                        guard !Task.isCancelled, id == requestID, session == account.sessionID else { return }
                        notice = fallback.isEmpty ? "YouTube account unavailable. Showing Explore." :
                            "YouTube account unavailable. Using channels from this device."
                        seeds = fallback
                    }
                }
                var batch:[Clip] = []
                let known = Set(page.clips.map(\.id))
                for _ in 0..<3 where batch.isEmpty && !seeds.isEmpty {
                    let group = Array(seeds.prefix(6))
                    seeds.removeFirst(group.count)
                    let clips = await PersonalFeed.uploads(group,shorts:request == .shorts)
                    try Task.checkCancellation()
                    let fresh = clips.filter { !known.contains($0.id) && !library.data.hidden.contains($0.id) }
                    batch = notice == nil && !library.privateMode ? await account.dates(fresh) : fresh
                }
                guard id == requestID,session == account.sessionID,!Task.isCancelled else { return }
                channels = seeds
                let watched = library.privateMode ? Set<String>() :
                    (library.data.watchedIDs ?? Set(library.data.history.map(\.id))).union(account.importedIDs)
                let ordered = PersonalFeed.rank(batch,watched:watched,hidden:library.data.hidden)
                let rankedBatch = await ranked(ordered,more:more)
                guard id == requestID,session == account.sessionID,!Task.isCancelled else { return }
                page.clips += rankedBatch
                if !page.clips.isEmpty || !channels.isEmpty {
                    if page.clips.isEmpty { notice = "No matching uploads in this batch. Load more channels below." }
                    else if notice?.hasPrefix("No matching uploads") == true { notice = nil }
                    return
                }
                notice = notice ?? "No matching uploads from subscriptions or liked channels. Showing Explore."
            }
            var result = try await Catalog.shared.page(request, after: more ? page : nil)
            if account.connected && !library.privateMode && notice == nil { result.clips = await account.dates(result.clips) }
            result.clips = await ranked(result.clips,more:more)
            guard id == requestID, !Task.isCancelled, session == account.sessionID else { return }
            if let owner {
                for index in result.clips.indices {
                    result.clips[index].channelID = owner.channelID
                    result.clips[index].channel = owner.channel
                }
            }
            if more {
                let previous = Set(page.clips.map(\.id))
                result.clips = page.clips + result.clips.filter { !previous.contains($0.id) }
                if page.token == result.token { result.token = nil }
            }
            page = result
            if request == .home && !flowActive && !account.connected && !more && !result.clips.isEmpty && !library.privateMode {
                library.data.home = Array(result.clips.prefix(24))
            }
        } catch {
            if id == requestID && !Task.isCancelled { message = error.localizedDescription }
        }
    }
}

struct SearchView: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @Environment(Library.self) var store
    @Environment(Playback.self) var p
    @State private var text = ""
    @State private var submitted = ""
    @FocusState private var focused: Bool
    var body: some View {
        Group {
            if submitted.isEmpty {
                List {
                    Group {
                        Section {
                            HStack {
                                TextField("Search or paste a YouTube link", text: $text)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
                                    .submitLabel(.search).onSubmit { submit(text) }
                                if !text.isEmpty {
                                    Button("Go", systemImage:"arrow.up.circle.fill") { submit(text) }.labelStyle(.iconOnly)
                                } else {
                                    PasteButton(payloadType: String.self) { values in
                                        if let value = values.first { submit(value) }
                                    }.labelStyle(.iconOnly)
                                }
                            }
                        }
                        if !store.privateMode && !store.data.recent.isEmpty {
                            Section("Recent searches") {
                                ForEach(store.data.recent.filter { text.isEmpty || $0.localizedCaseInsensitiveContains(text) }, id:\.self) { term in
                                    Button { submit(term) } label: { Label(term, systemImage: "clock.arrow.circlepath") }
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
                }.oledList().onAppear { if !TubaApp.testing { focused = true } }
            } else {
                Browsing(feed: .search(submitted)).id(submitted)
                    .toolbar {
                        ToolbarItem(placement:.topBarLeading) {
                            Button("New search", systemImage:"chevron.backward") { submitted = "" }
                        }
                    }
            }
        }.navigationTitle(submitted.isEmpty ? "Search" : submitted)
    }
    func submit(_ raw: String) {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        focused = false
        if let link = VideoLink(term) { text = ""; p.play(link.clip, at: link.time); return }
        if !store.privateMode {
            store.flow.record(.search,clip:Clip(id:"search",title:term))
            store.data.recent = Array(([term] + store.data.recent.filter { $0 != term }).prefix(12))
        }
        text = term
        submitted = term
    }
}
