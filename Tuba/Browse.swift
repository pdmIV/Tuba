import SwiftUI

struct Poster: View {
    let clip: Clip
    var size:ArtworkCache.Size = .thumbnail
    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                if !Clip.valid(clip.id) {
                    Image(systemName: "play.fill").foregroundStyle(.tint).font(.largeTitle)
                } else {
                    CachedArtwork(url:clip.thumbnail,size:size) {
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
        DownloadButton(clip:clip)
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { p.enqueue(clip, first: true) }
        Button("Add to queue", systemImage: "text.badge.plus") { p.enqueue(clip) }
        if !store.playlists.isEmpty {
            Menu("Add to playlist", systemImage: "music.note.list") {
                ForEach(store.playlists.keys.sorted(), id: \.self) { key in
                    Button(key) {
                        if store.data.lists[key]?.contains(where: { $0.id == clip.id }) == false {
                            store.data.lists[key]?.append(clip)
                        }
                    }
                }
            }
        }
        if !clip.channelID.isEmpty {
            let following = store.followedIDs.contains(clip.channelID)
            Button(following ? "Unfollow locally" : "Follow on device", systemImage: following ? "person.badge.minus" : "person.badge.plus") {
                store.toggle(clip, in: \.follows)
            }
        }
        ShareLink(item: clip.link)
        if !clip.short,store.flow.enabled,!store.privateMode {
            Button("Mark as repetitive",systemImage:"clock.arrow.circlepath") {
                let item = clip
                store.flow.edit { $0.home.cool(item,now:Date()) }
            }
        }
        Button("Hide from feeds", systemImage: "eye.slash") { store.data.hidden.insert(clip.id)
            if !store.privateMode { store.flow.record(.hide,clip:clip) }
        }
    }
}

// Lazy stacks construct offscreen cards ahead of time. Only count sustained
// visibility, and cancel the wait on fast scrolls, navigation or backgrounding.
struct FeedImpression: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    let enabled: Bool
    let record: () -> Void

    func body(content: Content) -> some View {
        let watching = enabled && visible && phase == .active
        content
            .onScrollVisibilityChange(threshold: 0.6) { visible = $0 }
            .task(id: watching) {
                guard watching else { return }
                do { try await Task.sleep(for: .milliseconds(600)) }
                catch { return }
                guard !Task.isCancelled, visible, phase == .active else { return }
                record()
            }
    }
}

struct VideoCard: View {
    @AppStorage("progressRGB") private var progressRGB = Palette.red
    let clip: Clip
    var compact = false
    var preview:HomePreview?
    var visibility:((Bool) -> Void)?
    @Environment(Playback.self) var p
    @Environment(Library.self) var store
    private func playClip() {
        TubaHaptic.buttons.play()
        let saved = store.privateMode ? nil : store.positions[clip.id]
        let offset = clip.live == true ? nil : HomePreview.resolveStartOffset(
            previewTime:preview?.resumeOffset(for:clip.id),
            savedPosition:saved
        )
        p.play(clip,at:offset,preview:preview)
    }
    var body: some View {
        let layout = compact ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) :
            AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
            Button { playClip() } label: {
                Poster(clip: clip,size:compact ? .card : .thumbnail)
                    .aspectRatio(16/9, contentMode: .fit)
                    .overlay {
                        if let preview,preview.active == clip.id,let player = preview.player {
                            HomePreviewPicture(preview:preview,player:player)
                        }
                    }
                    .overlay(alignment:.topTrailing) { UnwatchedBadge(clip:clip) }
                    .overlay(alignment: .bottomTrailing) {
                        if clip.live == true || !clip.length.isEmpty {
                            Text(clip.live == true ? "LIVE" : clip.length).font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(.white).padding(4)
                                .background(clip.live == true ? Color.red : .black.opacity(0.78), in: .rect(cornerRadius: 5)).padding(7)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if clip.live != true,let progress = store.progress[clip.id], !store.privateMode {
                            ProgressView(value: progress).tint(Palette.color(progressRGB))
                        }
                    }.clipShape(.rect(cornerRadius: compact ? 10 : 16))
            }.accessibilityLabel("Play " + clip.title).frame(width: compact ? 132 : nil)
                .onScrollVisibilityChange(threshold:0.75) { visibility?($0) }
                .overlay(alignment:.bottomLeading) {
                    if let preview,preview.active == clip.id,preview.player != nil {
                        Button(preview.muted ? "Unmute preview" : "Mute preview",
                               systemImage:preview.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                            TubaHaptic.buttons.play()
                            preview.muted.toggle()
                        }.labelStyle(.iconOnly).buttonStyle(.plain)
                            .foregroundStyle(.white).frame(width:44,height:44)
                            .background(.black.opacity(0.7),in:Circle()).padding(5)
                    }
                }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Button { playClip() } label: {
                        Text(clip.title).font(compact ? .subheadline.weight(.semibold) : .headline)
                            .multilineTextAlignment(.leading).lineLimit(2)
                    }
                    let channels = clip.channels
                    if channels.count > 1 {
                        CollaboratorDisclosure(channels:channels) { target in
                            if target.channelID.isEmpty {
                                ChannelIdentity(clip:target,compact:true)
                            } else {
                                NavigationLink {
                                    ChannelView(owner:target)
                                } label: {
                                    ChannelIdentity(clip:target,compact:true)
                                        .frame(minHeight:44).contentShape(Rectangle())
                                }
                            }
                        }.id(clip.id)
                    } else if !clip.channel.isEmpty {
                        if !clip.channelID.isEmpty {
                            NavigationLink {
                                ChannelView(owner:clip)
                            } label: { ChannelIdentity(clip:clip,compact:true) }
                        } else { Text(clip.displayChannel).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    let metadata = clip.metadata
                    if !metadata.isEmpty { Text(metadata).foregroundStyle(.secondary).lineLimit(1) }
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

// One tick per horizontal gesture. Vertical feeds repeat while the finger
// is moving. Neither momentum nor programmatic scrolling starts a gesture.
final class ScrollTicks {
    private var anchor:CGFloat?
    private var lastTick:TimeInterval = -.infinity

    func setDragAnchor(_ position:CGFloat?) {
        anchor = position
    }

    func shouldTick(at position:CGFloat,now:TimeInterval,horizontal:Bool = false) -> Bool {
        guard let start = anchor,abs(position-start) >= (horizontal ? 24 : 80),
              now-lastTick >= 0.1 else { return false }
        anchor = horizontal ? nil : position
        lastTick = now
        return true
    }
}

struct FeedScrollFeedback:ViewModifier {
    let horizontal:Bool

    init(horizontal:Bool = false) {
        self.horizontal = horizontal
    }

    @State private var ticks = ScrollTicks()
    @AppStorage(TubaHaptic.scrolling.rawValue) private var scrolling = false
    @AppStorage(TubaHaptic.swipes.rawValue) private var swipes = false

    nonisolated private static func offset(_ g:ScrollGeometry,horizontal:Bool) -> CGFloat {
        let insets = g.contentInsets
        let start = horizontal ? g.contentOffset.x + insets.leading : g.contentOffset.y + insets.top
        let end = horizontal
            ? g.contentSize.width + insets.leading + insets.trailing - g.containerSize.width
            : g.contentSize.height + insets.top + insets.bottom - g.containerSize.height
        return max(0,min(start,end))
    }

    func body(content:Content) -> some View {
        let enabled = horizontal ? swipes : scrolling
        let sideways = horizontal
        return content
            .onScrollGeometryChange(for:CGFloat.self) { geometry in
                enabled ? Self.offset(geometry,horizontal:sideways) : 0
            } action: { _,position in
                if enabled && ticks.shouldTick(at:position,now:ProcessInfo.processInfo.systemUptime,horizontal:sideways) {
                    (sideways ? TubaHaptic.swipes : TubaHaptic.scrolling).play()
                }
            }
            .onScrollPhaseChange { old,phase,context in
                let position = Self.offset(context.geometry,horizontal:sideways)
                // A quick flick can finish before the last geometry callback.
                if enabled && sideways && old == .interacting &&
                    ticks.shouldTick(at:position,now:ProcessInfo.processInfo.systemUptime,horizontal:true) {
                    TubaHaptic.swipes.play()
                }
                ticks.setDragAnchor(enabled && phase == .interacting ? position : nil)
            }
    }
}

private struct FeedOffset:Equatable {
    let y:CGFloat
    let travel:CGFloat

    nonisolated init(_ geometry:ScrollGeometry) {
        let insets = geometry.contentInsets
        let viewport = geometry.containerSize.height - insets.top - insets.bottom
        travel = max(0,geometry.contentSize.height - viewport)
        y = max(0,min(geometry.contentOffset.y + insets.top,travel))
    }
}

// Measure finger travel in screen coordinates. The tab bar changes the feed's
// safe area, so content offset alone cannot reliably indicate a reversal.
final class HomeScroll {
    let ticks = ScrollTicks()
    private var vertical:Bool?
    private var lowest:CGFloat = 0
    private var highest:CGFloat = 0
    private var canHide = false
    private var atTop = true
    private var pendingHide = false

    func resetDrag() {
        vertical = nil
        lowest = 0
        highest = 0
    }

    func settled() {
        pendingHide = false
        ticks.setDragAnchor(nil)
    }

    func reset() {
        resetDrag()
        settled()
    }

    // A short flick can end before the first scroll update. Only act on a
    // pending hide once content has actually moved away from the top.
    func position(y:CGFloat,travel:CGFloat) -> Bool? {
        atTop = y <= 8
        canHide = travel >= 96
        if atTop { return true }
        if pendingHide && canHide {
            pendingHide = false
            return false
        }
        return nil
    }

    func drag(x:CGFloat,y:CGFloat,projected:CGFloat? = nil) -> Bool? {
        if vertical == nil {
            guard max(abs(x),abs(y)) >= 8 else { return nil }
            pendingHide = false
            vertical = abs(y) > abs(x)
        }
        guard vertical == true else { return nil }
        // Measure a reversal from the furthest point, even when the user
        // changes direction without lifting their finger.
        lowest = min(lowest,y)
        highest = max(highest,y)
        let momentum = (projected ?? y) - y
        if y - lowest >= (momentum >= 60 ? 8 : 12) {
            highest = y
            lowest = y
            pendingHide = false
            return true
        }
        if highest - y >= (momentum <= -60 ? 10 : 28) {
            lowest = y
            highest = y
            pendingHide = atTop && canHide
            if !atTop && canHide { return false }
        }
        return nil
    }
}

@Observable private final class PreviewVisibility {
    var ids = Set<String>()
    var idle = true
}

// Observe scroll changes here so they don't rebuild and filter the feed.
private struct PreviewSelection:ViewModifier {
    let rows:[Clip]
    let visibility:PreviewVisibility
    let preview:HomePreview
    let enabled:Bool
    @State private var permitted = ResourcePolicy.shared.allowSpeculativeMedia
    @Environment(\.scenePhase) private var phase
    @Environment(Playback.self) private var playback

    func body(content:Content) -> some View {
        let active = enabled && visibility.idle && phase == .active && playback.current == nil &&
            !TubaApp.testing && permitted
        let target = active ? rows.first {
            visibility.ids.contains($0.id) && !$0.short && $0.live != true && Clip.valid($0.id)
        } : nil
        content.onChange(of:target,initial:true) { _,clip in preview.show(clip) }
            .onReceive(NotificationCenter.default.publisher(for:ResourcePolicy.networkChanged)) { _ in updatePolicy() }
            .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification)) { _ in updatePolicy() }
            .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)) { _ in updatePolicy() }
            .onAppear { updatePolicy() }
    }

    private func updatePolicy() {
        permitted = ResourcePolicy.shared.allowSpeculativeMedia
        preview.policyChanged()
    }
}

// Shelf feedback belongs to this Home profile, independently of video dislikes.
struct ShelfDismissals:Codable {
    private var until:[String:Date] = [:]
    func hidden(_ key:String,now:Date = Date()) -> Bool {
        (until[key] ?? .distantPast) > now
    }
    mutating func dismiss(_ key:String,now:Date = Date()) {
        until = until.filter { $0.value > now }
        until[key] = now.addingTimeInterval(7*86400)
        if until.count > 100,let oldest = until.min(by:{ $0.value < $1.value }) {
            until.removeValue(forKey:oldest.key)
        }
    }
    mutating func undo(_ key:String) { until.removeValue(forKey:key) }
}

private struct FeedBars:ViewModifier {
    let headerVisibility:((Bool) -> Void)?
    var resetID = 0
    var phaseChanged:((ScrollPhase,ScrollPhase,ScrollGeometry) -> Void)?
    @AppStorage(TubaHaptic.scrolling.rawValue) private var scrollFeedback = false
    @State private var scroll = HomeScroll()
    @State private var showTabs = true
    @GestureState private var draggingFeed = false

    func body(content:Content) -> some View {
        content
        .toolbar(showTabs ? .visible : .hidden,for:.tabBar)
        .simultaneousGesture(feedDrag)
        .onChange(of:draggingFeed) { _,active in
            if !active { scroll.resetDrag() }
        }
        .onAppear { restoreBars() }
        .onChange(of:resetID) { _,_ in restoreBars() }
        .onScrollGeometryChange(for:FeedOffset.self) { FeedOffset($0) } action: { _,current in
            if scrollFeedback && scroll.ticks.shouldTick(at:current.y,now:ProcessInfo.processInfo.systemUptime) { TubaHaptic.scrolling.play() }
            setBars(scroll.position(y:current.y,travel:current.travel))
        }
        .onScrollPhaseChange { old,new,context in
            let current = FeedOffset(context.geometry)
            setBars(scroll.position(y:current.y,travel:current.travel))
            if new == .idle { scroll.settled() }
            scroll.ticks.setDragAnchor(new == .interacting && scrollFeedback ? current.y : nil)
            phaseChanged?(old,new,context.geometry)
        }
    }

    private var feedDrag:some Gesture {
        DragGesture(minimumDistance:8,coordinateSpace:.global)
            .updating($draggingFeed) { _,active,_ in active = true }
            .onChanged { value in
                setBars(scroll.drag(x:value.translation.width,y:value.translation.height))
            }
            .onEnded { value in
                setBars(scroll.drag(x:value.translation.width,y:value.translation.height,
                                    projected:value.predictedEndTranslation.height))
                scroll.resetDrag()
            }
    }

    private func setBars(_ visible:Bool?) {
        guard let visible,showTabs != visible else { return }
        showTabs = visible
        headerVisibility?(visible)
    }

    private func restoreBars() {
        scroll.reset()
        showTabs = true
        headerVisibility?(true)
    }
}

struct Browsing: View {
    @AppStorage("showContinue") private var showContinue = true
    @AppStorage("exploreIncludeShorts") private var exploreIncludeShorts = true
    @Environment(YouTubeAccount.self) private var account
    @AppStorage("flowNeuro") private var flowNeuro = false
    @AppStorage("flowDiscovery") private var discovery = false
    @AppStorage("signedInHomeMode") private var homeMode = HomeMode.hybrid
    @State private var personalized = true
    @State private var window = FeedWindow()
    @AppStorage("homeShelfDismissalsV1") private var dismissedData = Data()
    @State private var privateDismissals = ShelfDismissals()
    @State private var undoShelf:String?
    private var dismissals:ShelfDismissals {
        if library.privateMode { return privateDismissals }
        return (try? JSONDecoder().decode(ShelfDismissals.self,from:dismissedData)) ?? ShelfDismissals()
    }
    private func shelfKey(_ shelf:HomeShelf) -> String {
        let scope = account.channel?.id ?? key.homeProfile?.uuidString ?? "local"
        return scope + "|" + shelf.key
    }
    private func setShelfHidden(_ hidden:Bool,key:String) {
        var next = dismissals
        if hidden { next.dismiss(key) } else { next.undo(key) }
        withAnimation(.easeInOut(duration:0.2)) {
            if library.privateMode { privateDismissals = next }
            else if let data = try? JSONEncoder().encode(next) { dismissedData = data }
            undoShelf = hidden ? key : nil
        }
    }
    private func dismissedIDs(_ page:Page) -> Set<String> {
        guard feed == .home,!page.homeShelves.isEmpty else { return [] }
        let state = dismissals
        return Set(page.homeShelves.filter { state.hidden(shelfKey($0)) }.flatMap(\.ids))
    }
    @State private var loadedKey:FeedKey?
    private var page:Page { window.page }
    private var hasReserve:Bool {
        flowActive && source == .shorts && window.recommendation?.page.reserve?.hasItems == true
    }
    private var canLoadMore:Bool {
        if window.youtubeHome { return page.token != nil }
        return hasReserve || (forYou && !window.channels.isEmpty) || (page.token != nil && !page.version.isEmpty)
    }
    let feed: Feed
    var owner: Clip?
    var homeReturn = 0
    var headerVisibility:((Bool) -> Void)?
    var homeReady:(() -> Void)?
    var autoPlayShorts = false
    var allowPreviews = false
    var channelHeader:ChannelHeader?
    var onChannelPage:((Page) -> Void)?
    @State private var preview = HomePreview()
    @State private var visibility = PreviewVisibility()
    @State private var homeImpressions = Set<String>()
    @State private var barsReset = 0
    @State private var position = ScrollPosition(idType:String.self)
    @State private var pullUp = false
    @State private var launched = false
    @Environment(Library.self) var library
    @Environment(Playback.self) var p
    @State private var busy = false
    @State private var message: String?
    @State private var requestID = UUID()
    @State private var refreshSeed:UInt64 = 0
    @State private var discoveryTask:Task<[(FlowLane,[Clip])],Never>?
    @State private var shortMetadataTask:Task<[Clip],Never>?
    private var suggestedTopics:[String] {
        guard flowNeuro,discovery,!library.privateMode,library.flow.enabled else { return [] }
        var seen = Set(ExploreCategory.allCases.map(\.rawValue) + ["Explore"])
        return (library.flow.state.home.corpus?.chips ?? []).compactMap { chip in
            let label = chip.category?.capitalized ?? chip.label
            return !label.isEmpty && label.count <= 100 && seen.insert(label).inserted ? label : nil
        }
    }
    var source: Feed {
        feed == .home && !personalized ? .explore : feed
    }
    var flowActive:Bool { flowNeuro && !library.privateMode && (source == .home || source == .shorts) }
    var forYou:Bool { account.connected && personalized && ((source == .home && !library.privateMode) || source == .shorts) }
    private var key:FeedKey {
        let mode = HomeMode.active(homeMode,feed:source,connected:account.connected,paused:library.privateMode,personalized:personalized)
        // A background history import changes feedID. Keep an open Shorts
        // continuation attached to the signed-in session through that update.
        let identity = source == .shorts ? account.sessionID : account.feedID
        return FeedKey(session:account.sessionID,feed:source,account:forYou ? identity : nil,
                       flow:flowActive,discover:discovery,homeMode:mode,
                       homeProfile:mode?.usesYouTube == true ? account.homeSession.identifier : nil)
    }
    private var history:WatchIndex { WatchIndex(local:library.watched,imported:account.importedIDs) }
    private var usesRatingFilter:Bool { feed == .home || feed == .shorts || channelHeader?.tab == .recommended }
    var visible:[Clip] {
        let hidden = library.excluded.union(dismissedIDs(page))
        let members = library.membersOnly
        let disliked = library.disliked
        let ratings = account.ratings
        let excludeShorts = source == .explore && !exploreIncludeShorts
        let watched = forYou ? history : nil
        let filterRatings = usesRatingFilter
        return page.clips.filter {
            (!excludeShorts || !$0.short) && !hidden.contains($0.id) && !members.contains($0.id) &&
            (!filterRatings || (!disliked.contains($0.id) && ratings[$0.id] != .dislike)) &&
            watched?.seen($0.id) != true
        }
    }
    var body: some View {
        let rows = visible
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if feed == .home || (feed == .shorts && account.connected) {
                    Picker("Feed",selection:$personalized) {
                        Text("For You").tag(true)
                        Text("Explore").tag(false)
                    }.pickerStyle(.segmented)
                }
                if feed == .home {
                    if !personalized { ExploreGrid(suggested:suggestedTopics) }
                    let ongoing = library.continuing
                    if showContinue && !ongoing.isEmpty && !library.privateMode {
                        Text("Continue watching").font(.title3.bold())
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(ongoing) { clip in VideoCard(clip: clip).frame(width: 225) }
                            }
                        }.scrollIndicators(.hidden).modifier(FeedScrollFeedback(horizontal:true))
                    }
                }
                if let notice = window.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                if let channelHeader { channelHeader }
                if !page.sections.isEmpty, case .channelHome = feed {
                    ForEach(page.sections) { section in
                        let ids = Set(section.clips.map(\.id))
                        let clips = rows.filter { ids.contains($0.id) }
                        if !clips.isEmpty || !section.links.isEmpty {
                            Text(section.title).font(.title3.bold())
                            ForEach(clips) { VideoCard(clip:$0,compact:true) }
                            ForEach(section.links) { item in
                                Link(destination:item.url) { Label(item.title,systemImage:"list.and.film") }
                            }
                        }
                    }
                } else if feed == .shorts {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum: 144), spacing: 12)], spacing: 16) {
                        ForEach(rows) { clip in
                            Button {
                                TubaHaptic.buttons.play()
                                p.prepareShorts(rows,initial:clip.id)
                                p.shortSession = shortSession(rows,initial:clip.id)
                            } label: {
                                Poster(clip: clip).aspectRatio(9/16, contentMode: .fit)
                                    .overlay { LinearGradient(colors:[.clear,.black.opacity(0.86)], startPoint:.center, endPoint:.bottom) }
                                    .overlay(alignment:.bottomLeading) {
                                        VStack(alignment:.leading,spacing:4) {
                                            if let title = clip.shortTitle { Text(title).font(.subheadline.bold()).lineLimit(3) }
                                            let age = clip.ageLabel
                                            if !age.isEmpty { Text(age).font(.caption) }
                                        }.foregroundStyle(.white).multilineTextAlignment(.leading).padding(12)
                                    }.overlay(alignment:.topTrailing) { UnwatchedBadge(clip:clip) }
                                    .clipShape(.rect(cornerRadius: 16))
                            }.accessibilityLabel("Play Short " + (clip.shortTitle ?? clip.channel))
                                .modifier(FeedImpression(enabled: flowActive && !autoPlayShorts) { impression(clip) })
                        }
                    }
                } else {
                    feedBlocks(rows)
                }
                if busy { ProgressView().frame(maxWidth:.infinity) }
                else if let message {
                    VStack(spacing: 12) {
                        Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Try again") { Task { await load() } }.buttonStyle(.glass)
                    }.frame(maxWidth:.infinity)
                }
                if !busy && canLoadMore {
                    Button("Load more") { Task { await load(more: true) } }.buttonStyle(.glass).frame(maxWidth:.infinity)
                } else if rows.isEmpty && !page.sections.contains(where:{ !$0.links.isEmpty }) && !busy && message == nil {
                    ContentUnavailableView("No videos", systemImage:"play.rectangle", description: Text("Try a different search or refresh the feed."))
                }
                if feed == .home && !rows.isEmpty && !busy {
                    Label("Pull up to refresh",systemImage:"arrow.up")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity)
                }
            }.padding(.horizontal).padding(.bottom,30)
        }
        .oledCanvas()
        .safeAreaInset(edge:.bottom) {
            if let undoShelf {
                HStack {
                    Text("Shelf hidden for 7 days").font(.subheadline)
                    Spacer()
                    Button("Undo") { TubaHaptic.buttons.play(); setShelfHidden(false,key:undoShelf) }.bold()
                }
                .padding(.horizontal,16).padding(.vertical,12)
                .background(.regularMaterial,in:.rect(cornerRadius:18)).padding(.horizontal)
                .task(id:undoShelf) {
                    do { try await Task.sleep(for:.seconds(7)) } catch { return }
                    if self.undoShelf == undoShelf { self.undoShelf = nil }
                }
            }
        }
        .onChange(of:library.privateMode) { _,_ in privateDismissals = ShelfDismissals(); undoShelf = nil }
        .contentMargins(.top,headerVisibility != nil ? 60 : 0,for:.scrollContent)
        .scrollPosition($position)
        .modifier(FeedBars(headerVisibility:headerVisibility,resetID:barsReset,phaseChanged:scrollPhase))
        .onChange(of:personalized) { _,_ in
            if feed == .home { returnToStart() }
        }
        .onChange(of:homeReturn) { _,_ in returnToStart() }

        .task(id:pullUp) {
            guard pullUp else { return }
            defer { pullUp = false }
            guard !busy else { return }
            await load(returnToTop:true)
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
        .onChange(of:key) { _,_ in undoShelf = nil; discoveryTask?.cancel(); shortMetadataTask?.cancel() }
        .onChange(of:feed) { _,_ in if channelHeader != nil { returnToStart() } }
        .modifier(PreviewSelection(rows:rows,visibility:visibility,preview:preview,enabled:allowPreviews && !busy))
        .onDisappear {
            discoveryTask?.cancel()
            if p.shortSession == nil { shortMetadataTask?.cancel() }
            preview.stop()
        }
        .task(id:key) {
            if loadedKey != key || visible.isEmpty { await load() }
        }
        .refreshable {
            let task = Task { await load() }
            await task.value
        }
    }

    private func scrollPhase(_ old:ScrollPhase,_ new:ScrollPhase,_ geometry:ScrollGeometry) {
        visibility.idle = new == .idle
        // Require a deliberate drag past the end, never momentum alone.
        guard feed == .home,old == .interacting,new == .idle || new == .decelerating,!busy else { return }
        let insets = geometry.contentInsets
        let bottom = max(-insets.top,geometry.contentSize.height + insets.bottom - geometry.containerSize.height)
        if geometry.contentOffset.y - bottom >= 64 { pullUp = true }
    }

    private func returnToStart() {
        barsReset &+= 1
        position.scrollTo(edge:.top)
    }

    @ViewBuilder private func feedBlocks(_ rows:[Clip]) -> some View {
        let shelves = feed == .home ? page.homeShelves : []
        let blocks = shelves.isEmpty ? [HomeShelf.Block(shelf:nil,clips:rows)] : HomeShelf.layout(rows,shelves:shelves)
        let tail = blocks.last?.id ?? ""
        ForEach(blocks) { block in
            if let shelf = block.shelf {
                shelfRow(shelf,clips:block.clips)
                    .onAppear { if block.id == tail { loadTail() } }
            } else {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:310),spacing:18,alignment:.top)],spacing:22) {
                    ForEach(Array(block.clips.enumerated()),id:\.element.id) { index,clip in
                        VideoCard(clip:clip,preview:feed == .home ? preview : nil,visibility:feed == .home ? { shown in
                            if shown { visibility.ids.insert(clip.id) } else { visibility.ids.remove(clip.id) }
                        } : nil)
                        .modifier(FeedImpression(enabled:source == .home && !library.privateMode) { impression(clip) })
                        .onAppear {
                            if block.id == tail,rows.count >= 4,index >= block.clips.count-3 { loadTail() }
                        }
                        .onDisappear { if feed == .home { visibility.ids.remove(clip.id) } }
                    }
                }
            }
        }
    }

    private func loadTail() {
        guard feed == .home,canLoadMore,!busy,message == nil else { return }
        Task { await load(more:true) }
    }

    private func shelfRow(_ shelf:HomeShelf,clips:[Clip]) -> some View {
        let title = shelf.title.isEmpty ? "More videos" : shelf.title
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:10) {
                Text(title).font(.headline).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer(minLength:0)
                Button { TubaHaptic.buttons.play(); setShelfHidden(true,key:shelfKey(shelf)) } label: {
                    Label("Not interested",systemImage:"minus.circle")
                        .font(.caption.weight(.semibold)).fixedSize(horizontal:true,vertical:false)
                        .frame(minHeight:44)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Not interested in " + title)
                .accessibilityHint("Hides this shelf in Tuba for seven days")
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment:.top,spacing:12) {
                    ForEach(clips) { clip in
                        VideoCard(clip:clip).frame(width:232)
                            .modifier(FeedImpression(enabled:source == .home && !library.privateMode) { impression(clip) })
                    }
                }.scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
            .modifier(FeedScrollFeedback(horizontal:true))
        }
    }

    private func impression(_ clip:Clip) {
        guard !library.privateMode, !TubaApp.testing else { return }
        if flowActive { library.flow.expose(clip.id) }
        if source == .home, homeImpressions.insert(clip.id).inserted {
            library.homeQuality.recordImpression(clip, lane: library.flow.origin(for:clip.id))
        }
    }

    private func launchFirst() {
        guard autoPlayShorts, !launched, p.shortSession == nil, !p.inShorts,
              let first = visible.first else { return }
        launched = true
        p.prepareShorts(visible,initial:first.id)
        p.shortSession = shortSession(visible,initial:first.id)
    }

    private func shortSession(_ clips:[Clip],initial:String) -> ShortSession {
        let origin = key
        return ShortSession(clips:clips,initial:initial,metadata:shortMetadataTask,more:{
            guard key == origin,!busy,canLoadMore else { return [] }
            let before = page.clips.count
            await load(more:true)
            guard key == origin,!Task.isCancelled else { return [] }
            let ids = Set(page.clips.dropFirst(before).map(\.id))
            return visible.filter { ids.contains($0.id) }
        })
    }

    private func ranked(_ input:[Clip],more:Bool,bufferOnly:Bool = false) async -> FlowResult {
        let personal = forYou, shorts = source == .shorts
        let known = more ? Set(page.clips.map(\.id)) : []
        let now = Date()
        let recommended = channelHeader?.tab == .recommended
        let homeRanking = feed == .home || recommended ? HomeRanking(refresh:more ? 0 : refreshSeed) : nil
        let watched = history, hidden = library.data.hidden.union(library.membersOnly)
        let disliked = library.data.disliked ?? [], ratings = account.ratings, filterRatings = usesRatingFilter
        let excludeShorts = source == .explore && !exploreIncludeShorts
        func eligible(_ clip:Clip) -> Bool {
            (!shorts || clip.isRecentShort(at:now)) && (!excludeShorts || !clip.short) && !hidden.contains(clip.id) &&
                (!filterRatings || (!disliked.contains(clip.id) && ratings[clip.id] != .dislike)) &&
                !known.contains(clip.id) && watched.allows(clip.id,personal:personal)
        }
        if recommended && library.flow.enabled {
            let profile = library.flow.state.home, items = input.filter(eligible)
            let historyIDs = Set(items.filter { watched.seen($0.id) }.map(\.id))
            let clips = await Task.detached(priority:.userInitiated) {
                profile.rank(items,watched:historyIDs,subscribed:[],date:now,homeRanking:homeRanking)
            }.value
            return FlowResult(page:FlowPage(clips:clips))
        }
        guard flowActive && library.flow.enabled else {
            let items = input.filter(eligible)
            if personal && source == .home && !library.privateMode {
                // With learning off, use FlowNeuro's cold-start ranker without
                // accessing a saved profile or creating new learning events.
                let subscriptions = Set(account.subscriptions.compactMap { $0.snippet.resourceId?.channelId })
                let ordered = await Task.detached(priority:.userInitiated) {
                    FlowProfile().rank(items,watched:[],subscribed:subscriptions,date:now,homeRanking:homeRanking)
                }.value
                return FlowResult(page:FlowPage(clips:ordered))
            }
            return FlowResult(page:FlowPage(clips:homeRanking?.order(items,now:now) ?? items))
        }
        let request = key
        let snapshot = library.flow.state, session = library.flow.session
        let continuing = showContinue && !shorts ?
            Set(library.data.history.filter { !$0.short && (library.data.position[$0.id] ?? 0) > 0 }.map(\.id)) : []
        let previous = page.clips, depth = more ? (window.recommendation?.depth ?? 0)+1 : 0
        let subscribed = Set(library.data.follows.map(\.channelID))
            .union(account.subscriptions.compactMap { $0.snippet.resourceId?.channelId })
        let reserve = more && shorts ? window.recommendation?.page.reserve : nil
        let suppressed = Set((reserve?.pools.values.flatMap { $0 } ?? []).filter { !eligible($0) }.map(\.id))
        var plan = FlowPlan()
        var candidates = input.filter(eligible)
        var origins:[String:FlowLane] = [:]
        var subjects:[String:Set<String>] = [:]
        var graph:[String:FlowGraphHit] = [:]
        if discovery && !bufferOnly && !TubaApp.testing && !Task.isCancelled {
            plan = await Task.detached {
                FlowPlan(snapshot,shorts:shorts,now:now,depth:depth,random:Int.random(in:0...2147483647),subscribed:subscribed)
            }.value
            guard key == request,library.flow.enabled,!Task.isCancelled else { return FlowResult(page:FlowPage()) }
            if let reserve {
                let quotas = FlowAssembly.quotas(16,shorts:true,subs:!subscribed.isEmpty,established:snapshot.shorts.interactions >= 10)
                if !reserve.needs(.discovery,quota:quotas) { plan.queries = [] }
                if !reserve.needs(.related,quota:quotas) { plan.seed = nil }
            }
            var included = Set(candidates.map(\.id))
            let task = Task { [plan] in
                await FlowDiscovery.candidates(plan,shorts:shorts) { feed in
                    let clips = try await Catalog.shared.page(feed).clips
                    return shorts ? await Catalog.shared.recentShorts(clips,now:now) : clips
                }
            }
            discoveryTask?.cancel()
            discoveryTask = task
            let batches = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !task.isCancelled,key == request else { return FlowResult(page:FlowPage()) }
            var searches = plan.queries.filter { !$0.isEmpty && $0.count <= 100 }.makeIterator()
            for (lane,clips) in batches {
                let query = lane == .discovery ? searches.next() : nil
                if let query,clips.count >= 5 {
                    let fresh = clips.filter { clip in
                        guard let stamp = snapshot.home.impressions[clip.id] else { return true }
                        return now.timeIntervalSince(stamp.date) >= (stamp.count >= 2 ? 216000 : 21600)
                    }
                    plan.novelty[query] = Double(fresh.count)/Double(clips.count)
                }
                let topic = lane == .discovery ? query.map { "search:"+$0 } :
                    (lane == .related ? plan.seed.map { "seed:"+$0 } : nil)
                for (i,clip) in clips.enumerated() where eligible(clip) && included.insert(clip.id).inserted {
                    if lane == .related { graph[clip.id] = FlowGraphHit(rank:i,count:clips.count) }
                    origins[clip.id] = lane
                    if let topic { subjects[clip.id] = [topic] }
                    candidates.append(clip)
                }
            }
        }
        guard !Task.isCancelled else { return FlowResult(page:FlowPage()) }
        // Account and Takeout exclusions stay above this boundary. Only the engine's own
        // observations affect its watch penalties and exclusions.
        let ranked = await Task.detached(priority:.userInitiated) { [candidates,origins,subjects,graph] in
            snapshot.assemble(candidates,origins:origins,isShort:shorts,subscribed:subscribed,
                progress:snapshot.home.progress ?? [:],session:session,previous:previous,more:more,now:now,
                 continuing:continuing,subjects:subjects,reserve:reserve,suppressed:suppressed,graph:graph,homeRanking:homeRanking)
        }.value
        return FlowResult(page:ranked,plan:plan,shorts:shorts,depth:depth)
    }

    func load(more:Bool = false,returnToTop:Bool = false) async {
        let id = UUID()
        let requested = key
        let request = requested.feed
        let personal = requested.account != nil
        if more && (busy || loadedKey != requested) { return }
        if !more { refreshSeed = loadedKey == requested ? UInt64.random(in:1...UInt64.max) : 0 }
        #if DEBUG
        let started = ContinuousClock.now
        let stage = more ? "next page" : (loadedKey == requested ? "refresh" : "initial")
        #endif
        discoveryTask?.cancel()
        if !more { shortMetadataTask?.cancel(); shortMetadataTask = nil }
        requestID = id
        message = nil
        busy = true
        defer {
            if id == requestID {
                busy = false
                if !Task.isCancelled && !more { homeReady?() }
            }
        }
        if let old = loadedKey,old.feed != request || old.session != requested.session ||
            old.homeMode != requested.homeMode || old.homeProfile != requested.homeProfile ||
            old.flow != requested.flow || (old.discover && !requested.discover) ||
            (old.account == nil) != (requested.account == nil) {
            window = FeedWindow()
            loadedKey = nil
        }
        if !more && page.clips.isEmpty && request == .home && !account.connected && !flowActive && !library.privateMode {
            window = FeedWindow(page:library.data.cachedHome)
            loadedKey = requested
        }
        // A cold iCloud history restore can poll for five seconds. Shorts already
        // recheck the latest watch index before committing and displaying rows.
        // Home can fetch concurrently with history restoration. Recheck before display.
        if personal && request != .shorts && request != .home { await account.historyRestore?.value }
        guard !Task.isCancelled,id == requestID,requested == key else { return }
        let previousRows = visible
        if !previousRows.isEmpty { homeReady?() }
        let previousIDs = Set(previousRows.prefix(30).map(\.id))
        var relatedTask:Task<(clips:[Clip],hits:[String:HomeConsensusHit]),Never>?
        defer { relatedTask?.cancel() }
        if request == .home && !more && !library.privateMode && !TubaApp.testing
            && !(requested.homeMode == .youtube && requested.homeProfile != nil) {
            let liked = account.connected ? account.likedVideos + library.data.liked : library.data.liked
            let seeds = HomeGraph.selectSeeds(
                saved:library.data.saved,
                liked:liked,
                history:library.data.history,
                disliked:library.data.disliked ?? [],
                hidden:library.data.hidden,
                limit:3
            )
            if !seeds.isEmpty {
                let refresh = refreshSeed != 0
                relatedTask = Task {
                    await HomeGraph.fetchRelated(seeds:seeds) { seedID in
                        (try? await Catalog.shared.relatedCards(seedID,refresh:refresh)) ?? []
                    }
                }
            }
        }
        do {
            var result = try await fetch(request,personal:personal,more:more,previousIDs:previousIDs)
            guard !Task.isCancelled,id == requestID,requested == key else { return }
            let preserveOrder = result.youtubeHome && requested.homeMode == .youtube
            if request == .home,!preserveOrder,!library.privateMode,!TubaApp.testing {
                var sources = result.recommendation?.page.sources ?? [:]
                try await applyHomeQuality(&result.page,more:more,personal:personal,sources:&sources,prefetchedRelated:relatedTask)
                result.recommendation?.page.sources = sources
                guard !Task.isCancelled,id == requestID,requested == key else { return }
            } else {
                relatedTask?.cancel()
            }
            if personal && request == .home {
                await account.historyRestore?.value
                guard !Task.isCancelled,id == requestID,requested == key else { return }
            }
            // A video may have started playing while the network request was in flight.
            let watched = history
            let hidden = library.data.hidden
            result.page.clips.removeAll {
                hidden.contains($0.id) || library.membersOnly.contains($0.id) || !watched.allows($0.id,personal:personal) ||
                    (usesRatingFilter && (library.data.disliked?.contains($0.id) == true || account.ratings[$0.id] == .dislike))
            }
            if feed == .home,!preserveOrder,!more,refreshSeed != 0 {
                var refreshed = HomeRanking.refreshed(result.page.clips,previous:previousRows)
                if let firstPrevious = previousRows.first?.id,refreshed.first?.id == firstPrevious,refreshed.count > 1 {
                    let fresh = refreshed.filter { !previousIDs.contains($0.id) }
                    let rest = refreshed.filter { previousIDs.contains($0.id) }
                    if !fresh.isEmpty {
                        refreshed = fresh + rest
                    } else {
                        let pivot = min(6,refreshed.count / 2)
                        refreshed = Array(refreshed.dropFirst(pivot) + refreshed.prefix(pivot))
                    }
                }
                result.page.clips = refreshed
                result.recommendation?.page.clips = result.page.clips
            }
            if result.recommendation != nil {
                let visibleIDs = Set(result.page.clips.map(\.id))
                result.recommendation?.page.clips = result.page.clips
                let sources = result.recommendation?.page.sources.filter { visibleIDs.contains($0.key) } ?? [:]
                result.recommendation?.page.sources = sources
            }
            let hasRows = !previousRows.isEmpty
            guard window.commit(result,more:more,hasVisibleRows:hasRows) else {
                message = "No new videos found. Your current feed is still available."
                return
            }
            if flowActive,let recommendation = result.recommendation { library.flow.commit(recommendation) }
            if !more { homeImpressions.removeAll() }
            loadedKey = requested
            if request == .shorts && !more && result.youtubeHome {
                enrichLinkedShortsIfNeeded(result.page.clips,requested:requested)
            }
            if !more { onChannelPage?(result.page) }
            #if DEBUG
            if request == .home && !result.page.clips.isEmpty && !library.privateMode {
                print("Home \(stage) data ready after \(started.duration(to:.now))")
            }
            #endif
            if returnToTop && !result.page.clips.isEmpty { returnToStart() }
            if request == .home && !flowActive && !account.connected && !more && !result.page.clips.isEmpty && !library.privateMode && !TubaApp.testing {
                library.data.cacheHome(result.page)
            }
        } catch {
            if id == requestID && !Task.isCancelled && requested == key { message = error.localizedDescription }
        }
    }

    private func fetch(_ request:Feed,personal:Bool,more:Bool,previousIDs:Set<String> = []) async throws -> FeedWindow {
        if TubaApp.testing {
            let args = ProcessInfo.processInfo.arguments
            if feed == .shorts {
                return FeedWindow(page:Page(clips:[Clip(id:"shortA",title:"First Short",short:true),Clip(id:"shortB",title:"Second Short",short:true)]))
            }
            if feed == .home && args.contains("-collaborators") {
                let guests = ["Brass","Strings","Percussion"].map { ChannelReference(id:"",name:$0) }
                let clip = Clip(id:"fixture",title:"Orchestra",channel:"Winds",detail:"321K · 17h ago",collaborators:guests)
                return FeedWindow(page:Page(clips:[clip]))
            }
            if args.contains("-long-home") {
                let prefix = page.clips.isEmpty ? "Movie" : "Refreshed"
                return FeedWindow(page:Page(clips:(0..<20).map { Clip(id:"\(prefix)-\($0)",title:"\(prefix) \($0)",channel:"Tuba") }))
            }
            let publicVideo = args.contains("-public-video")
            return FeedWindow(page:Page(clips:[publicVideo ? Clip(id:"jNQXAC9IVRw",title:"Me at the zoo",channel:"jawed") :
                Clip(id:"fixture",title:"The art of sound",channel:"Tuba",length:"3:12")]))
        }

        let requested = key
        if let mode = requested.homeMode, mode.usesYouTube, !more || window.youtubeHome {
            var failureCode:String?
            if let profile = requested.homeProfile {
                do {
                    let known = more ? Set(page.clips.map(\.id)) : []
                    let watched = history
                    let blocked = library.data.hidden.union(library.membersOnly).union(library.data.disliked ?? [])
                    let ratings = account.ratings
                    func linkedPage(_ surface:InnerTubeHome.Surface, after token:String?) async throws -> Page {
                        try await InnerTubeHome.load(after:token,excluding:known) { clip in
                            !watched.seen(clip.id) && !blocked.contains(clip.id) && ratings[clip.id] != .dislike
                        } fetch: { cursor in
                            guard key == requested else { throw CancellationError() }
                            var batch = try await account.homeSession.page(profile:profile,channel:account.channel?.id,
                                                                      after:cursor,surface:surface,
                                                                      firstShortOnly:autoPlayShorts && !more && surface == .shorts)
                            if surface == .home {
                                let muted = dismissedIDs(batch)
                                batch.clips.removeAll { muted.contains($0.id) }
                            }
                            return batch
                        }
                    }
                    let token = more ? page.token : nil
                    if request == .shorts {
                        var shelves = more && window.youtubeShortShelves
                        var result:Page
                        do {
                            result = try await linkedPage(shelves ? .shortShelves : .shorts,after:token)
                        } catch {
                            try Task.checkCancellation()
                            guard key == requested, !(error is CancellationError) else { throw CancellationError() }
                            guard !shelves, !(error is HomeConnectionError), (error as? CatalogError) != .restricted else { throw error }
                            // A reel sequence token is never a Home browse token.
                            shelves = true
                            result = try await linkedPage(.shortShelves,after:nil)
                        }
                        guard key == requested else { throw CancellationError() }
                        if more {
                            result.clips = await account.describeShorts(result.clips)
                            try Task.checkCancellation()
                            guard key == requested else { throw CancellationError() }
                        }
                        return FeedWindow(page:result,notice:shelves ? "Showing Shorts from your YouTube Home." : nil,
                                          youtubeHome:true,youtubeShortShelves:shelves)
                    }
                    var result = try await linkedPage(.home,after:token)
                    guard key == requested else { throw CancellationError() }
                    if mode == .youtube { return FeedWindow(page:result,youtubeHome:true) }
                    var recommendation = await ranked(result.clips,more:more)
                    guard !recommendation.page.clips.isEmpty else { throw CatalogError.noResults }
                    result.clips = HomeMode.blend(youtube:result.clips,local:recommendation.page.clips)
                    recommendation.page.clips = result.clips
                    return FeedWindow(page:result,recommendation:recommendation,youtubeHome:true)
                } catch {
                    try Task.checkCancellation()
                    guard key == requested else { throw CancellationError() }
                    if error is CancellationError { throw error }
                    // Never silently splice Explore into an active YouTube Shorts session.
                    if request == .shorts && more { throw error }
                    failureCode = InnerTubeHome.errorCode(error)
                }
            }
            // A web cursor cannot be used with the public catalog or the local channel pager.
            var local = try await fetchLocal(request,personal:personal,more:false,previousIDs:previousIDs)
            let reason:String
            if requested.homeProfile == nil {
                reason = "Connect YouTube Home in Settings → Recommendations."
            } else if let failureCode {
                reason = "YouTube Home unavailable [\(failureCode)]. Refresh to retry."
            } else {
                reason = "YouTube Home unavailable. Refresh to retry."
            }
            let fallback = request == .shorts ? "Using local Shorts. " : "Using FlowNeuro. "
            local.notice = [fallback + reason,local.notice].compactMap { $0 }.joined(separator:" ")
            return local
        }
        return try await fetchLocal(request,personal:personal,more:more,previousIDs:previousIDs)
    }

    private func fetchLocal(_ request:Feed,personal:Bool,more:Bool,previousIDs:Set<String>) async throws -> FeedWindow {
        let pagingHome = more && request == .home && flowActive && library.flow.enabled
        var notice = more ? window.notice : nil
        var remainingShortChannels = [FeedChannel]()
        if more,hasReserve,let last = window.recommendation,let pager = last.page.reserve {
            let exhausted = window.channels.isEmpty && (page.token == nil || page.version.isEmpty)
            let lane:FlowLane = personal && !window.channels.isEmpty ? .subscriptions : .explore
            if exhausted || !pager.needs(lane,quota:last.page.quotas) {
                let result = await ranked([],more:true,bufferOnly:exhausted)
                try Task.checkCancellation()
                if exhausted || !result.page.clips.isEmpty {
                    var buffered = page
                    buffered.clips = result.page.clips
                    return FeedWindow(page:buffered,channels:window.channels,notice:notice,recommendation:result,fromReserve:true)
                }
            }
        }
        if personal && (!more || !window.channels.isEmpty) {
            var seeds = window.channels
            if !more {
                let local = library.data.follows + library.data.liked
                let prior = library.privateMode ? [] : library.data.history + account.imported.prefix(100).map(\.clip)
                let fallback = PersonalFeed.localChannels(local + prior)
                do {
                    seeds = try await account.seeds()
                    if seeds.isEmpty { seeds = fallback }
                } catch {
                    try Task.checkCancellation()
                    notice = fallback.isEmpty ? "YouTube account unavailable. Showing Explore." :
                        "YouTube account unavailable. Using channels from this device."
                    seeds = fallback
                }
                if request == .home,refreshSeed != 0 {
                    seeds = PersonalFeed.refreshChannels(seeds,remaining:window.channels)
                }
            }
            let known = more ? Set(page.clips.map(\.id)) : []
            var batch:[Clip] = []
            for attempt in 1...FlowPagination.attempts {
                guard !seeds.isEmpty else { break }
                let group = Array(seeds.prefix(6))
                seeds.removeFirst(group.count)
                let clips = await PersonalFeed.uploads(group,shorts:request == .shorts)
                try Task.checkCancellation()
                let watched = history
                let hidden = library.data.hidden
                let fresh = clips.filter { !known.contains($0.id) && !hidden.contains($0.id) && !watched.seen($0.id) }
                let dated = notice == nil && !library.privateMode ? await account.dates(fresh,includeRelative:request == .shorts) : fresh
                batch += request == .shorts ? await Catalog.shared.recentShorts(
                    dated,
                    maxCheck:!more && autoPlayShorts ? 8 : 16,
                    timeout:!more && autoPlayShorts ? .seconds(2) : .seconds(3),
                    targetCount:!more && autoPlayShorts ? 4 : (!more ? 8 : nil)
                ) : dated
                if pagingHome {
                    if FlowPagination(cards:batch.count,attempt:attempt,failed:false).step != .retry { break }
                } else if !more && request == .home && refreshSeed != 0 {
                    if batch.filter({ !previousIDs.contains($0.id) }).count >= 6 { break }
                } else if request == .shorts ? batch.count >= (!more && autoPlayShorts ? 2 : 8) : !batch.isEmpty { break }
            }
            try Task.checkCancellation()
            let ordered = PersonalFeed.rank(batch,watched:history,hidden:library.data.hidden)
            let recommendation = await ranked(ordered,more:more)
            let rankedBatch = recommendation.page.clips
            if !rankedBatch.isEmpty || more || (!seeds.isEmpty && request != .shorts) {
                if rankedBatch.isEmpty && !seeds.isEmpty { notice = "No unseen uploads here. Load more channels below." }
                else if notice?.hasPrefix("No unseen uploads") == true { notice = nil }
                var result = more ? page : Page()
                result.clips = rankedBatch
                return FeedWindow(page:result,channels:seeds,notice:notice,recommendation:recommendation,fromReserve:more)
            }
            if request == .shorts { remainingShortChannels = seeds }
            notice = notice ?? "No unseen uploads from subscriptions or liked channels. Showing Explore."
        }
        var result:Page
        do {
            result = try await Catalog.shared.page(request,after:more ? page : nil)
        } catch {
            try Task.checkCancellation()
            guard more,hasReserve else { throw error }
            // A failed refill must not discard playable reels or use up the cursor.
            let retained = await ranked([],more:true,bufferOnly:true)
            guard !retained.page.clips.isEmpty else { throw error }
            var buffered = page
            buffered.clips = retained.page.clips
            return FeedWindow(page:buffered,channels:window.channels,notice:notice,
                              recommendation:retained,fromReserve:true)
        }
        // When the public first page repeats, mix in one continuation.
        // A failed continuation still leaves a usable first page.
        if feed == .home,!more,refreshSeed != 0 {
            let old = Set(page.clips.map(\.id)).union(previousIDs)
            let cursor = !window.youtubeHome && page.token != nil && !page.version.isEmpty ? page : result
            if result.clips.prefix(18).filter({ !old.contains($0.id) }).count < 12,
               cursor.token != nil,!cursor.version.isEmpty,
               let extra = try? await Catalog.shared.page(request,after:cursor) {
                var ids = Set(result.clips.map(\.id))
                let additions = extra.clips.filter { ids.insert($0.id).inserted }
                if !additions.isEmpty {
                    let unseen = (additions + result.clips).filter { !old.contains($0.id) }
                    let prior = (result.clips + additions).filter { old.contains($0.id) }
                    result.clips = unseen + prior
                    let addedIDs = Set(additions.map(\.id))
                    result.homeShelves += extra.homeShelves.compactMap { shelf in
                        let members = shelf.ids.filter { addedIDs.contains($0) }
                        return members.isEmpty ? nil : HomeShelf(title:shelf.title,ids:members)
                    }
                    result.token = extra.token == cursor.token ? nil : extra.token
                    result.version = extra.version
                    result.visitor = extra.visitor
                    result.endpoint = extra.endpoint
                }
            }
            try Task.checkCancellation()
        }
        if pagingHome {
            // Keep small, answered batches together. Commit the cursor only with the rows.
            var known = Set(page.clips.map(\.id))
            var tokens = Set([page.token].compactMap { $0 })
            var held:[Clip] = []
            var heldShelves:[HomeShelf] = []
            for attempt in 1...FlowPagination.attempts {
                try Task.checkCancellation()
                heldShelves += result.homeShelves
                let index = history, hidden = library.data.hidden
                for c in result.clips where !c.short && !hidden.contains(c.id) &&
                    index.allows(c.id,personal:personal) && known.insert(c.id).inserted { held.append(c) }
                if let token = result.token,!tokens.insert(token).inserted { result.token = nil }
                let policy = FlowPagination(cards:held.count,attempt:attempt,failed:false)
                if policy.step == .end { result.token = nil }
                guard policy.step == .retry,result.token != nil,!result.version.isEmpty else { break }
                result = try await Catalog.shared.page(request,after:result)
            }
            result.clips = held
            result.homeShelves = heldShelves
        }
        if account.connected && !library.privateMode && notice == nil {
            result.clips = await account.dates(result.clips,includeRelative:request == .shorts)
        }
        if request == .shorts {
            result.clips = await Catalog.shared.recentShorts(
                result.clips,
                maxCheck:!more && autoPlayShorts ? 8 : 16,
                timeout:!more && autoPlayShorts ? .seconds(2) : .seconds(3),
                targetCount:!more && autoPlayShorts ? 4 : (!more ? 8 : nil)
            )
        }
        try Task.checkCancellation()
        let recommendation = await ranked(result.clips,more:more)
        result.clips = recommendation.page.clips
        if let owner {
            let featured = request == .channelHome(owner.channelID)
            for index in result.clips.indices {
                let isCollab = !(result.clips[index].collaborators ?? []).isEmpty
                if !isCollab && (!featured || result.clips[index].channelID == owner.channelID) {
                    result.clips[index].channelID = owner.channelID
                    result.clips[index].channel = owner.channel
                    result.clips[index].creator = result.creator ?? owner.creator
                }
            }
        }
        return FeedWindow(page:result,channels:remainingShortChannels,notice:notice,recommendation:recommendation)
    }

    private func enrichLinkedShortsIfNeeded(_ clips:[Clip],requested:FeedKey) {
        let needsMetadata = clips.contains { $0.channel.isEmpty || $0.shortTitle == nil }
        guard needsMetadata,!TubaApp.testing else { return }
        shortMetadataTask?.cancel()
        shortMetadataTask = Task {
            let enriched = await account.describeShorts(clips)
            guard !Task.isCancelled,loadedKey == requested,key == requested else { return [] }
            var byID = [String:Clip]()
            for clip in enriched where !clip.channel.isEmpty || clip.shortTitle != nil {
                byID[clip.id] = clip
            }
            guard !byID.isEmpty else { return [] }
            var updated = window.page.clips
            var changed = false
            for index in updated.indices {
                guard let replacement = byID[updated[index].id],
                      updated[index].channel.isEmpty || updated[index].shortTitle == nil else { continue }
                updated[index] = replacement
                changed = true
            }
            if changed { window.page.clips = updated }
            return enriched
        }
    }

    private func applyHomeQuality(
        _ target:inout Page,
        more:Bool,
        personal:Bool,
        sources:inout [String:FlowLane],
        prefetchedRelated:Task<(clips:[Clip],hits:[String:HomeConsensusHit]),Never>? = nil
    ) async throws {
        let qualityState = library.homeQuality.state
        var origins = sources
        var consensusHits = [String:HomeConsensusHit]()
        if !more {
            let related:(clips:[Clip],hits:[String:HomeConsensusHit])?
            if let prefetchedRelated {
                // A task group would wait for slow network children on exit.
                let stream = AsyncStream<(clips:[Clip],hits:[String:HomeConsensusHit])> { continuation in
                    let receiver = Task {
                        let value = await prefetchedRelated.value
                        continuation.yield(value)
                        continuation.finish()
                    }
                    let timeout = Task {
                        do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                        continuation.finish()
                        prefetchedRelated.cancel()
                    }
                    continuation.onTermination = { _ in receiver.cancel(); timeout.cancel() }
                }
                var iterator = stream.makeAsyncIterator()
                related = await iterator.next()
            } else {
                let liked = account.connected ? account.likedVideos + library.data.liked : library.data.liked
                let seeds = HomeGraph.selectSeeds(
                    saved:library.data.saved,
                    liked:liked,
                    history:library.data.history,
                    disliked:library.data.disliked ?? [],
                    hidden:library.data.hidden,
                    limit:3
                )
                if !seeds.isEmpty {
                    let refresh = refreshSeed != 0
                    related = await HomeGraph.fetchRelated(seeds:seeds) { seedID in
                        (try? await Catalog.shared.relatedCards(seedID,refresh:refresh)) ?? []
                    }
                } else {
                    related = nil
                }
            }
            if let related {
                try Task.checkCancellation()
                consensusHits = related.hits
                let watched = history, hidden = library.data.hidden.union(library.membersOnly)
                let disliked = library.data.disliked ?? [], ratings = account.ratings
                var existing = Set(target.clips.map(\.id))
                let profile = flowActive && library.flow.enabled ? library.flow.state.home : nil
                let now = Date()
                let cooldown = FlowCooldown(profile?.cooledSubjects,now:now,corpus:profile?.corpus)
                let injected = related.clips.filter { clip in
                    (consensusHits[clip.id]?.seedCount ?? 0) >= 2 &&
                        !clip.musicTrack &&
                        profile?.allowsRecommendation(clip,now:now) != false &&
                        cooldown.subject(clip.title)?.limit != 0 &&
                        !hidden.contains(clip.id) &&
                        !disliked.contains(clip.id) &&
                        ratings[clip.id] != .dislike &&
                        watched.allows(clip.id,personal:personal) &&
                        existing.insert(clip.id).inserted
                }.prefix(6)
                target.clips += injected
                for clip in injected { origins[clip.id] = .related }
                sources = origins
            }
        }
        target.clips = HomeQuality.enhance(
            target.clips,
            state:qualityState,
            consensus:consensusHits,
            origins:origins,
            now:Date(),
            preserveTop:more ? 0 : 2,corpus:flowActive ? library.flow.state.home.corpus : nil
        )
    }
}

struct SearchView: View {
    @Environment(Library.self) var store
    @Environment(Playback.self) var p
    @State private var text = ""
    @State private var submitted = ""
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showField = true

    private func searchVisibility(_ visible:Bool) {
        if !visible { focused = false }
        showField = visible
    }

    var body: some View {
        Group {
            if submitted.isEmpty {
                List {
                    if !store.privateMode && !store.data.recent.isEmpty {
                        Section("Recent searches") {
                            ForEach(store.data.recent.filter { text.isEmpty || $0.localizedCaseInsensitiveContains(text) }, id:\.self) { term in
                                Button { submit(term) } label: { Label(term, systemImage:"clock") }
                                    .foregroundStyle(.primary)
                            }
                        }.tubaRowBackground()
                    }
                }.oledList()
                .contentMargins(.top,60,for:.scrollContent)
                .modifier(FeedBars(headerVisibility:searchVisibility))
            } else {
                Browsing(feed:.search(submitted),headerVisibility:searchVisibility).id(submitted)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .oledCanvas()
        .overlay(alignment:.top) {
            searchField
                .offset(y:showField || reduceMotion ? 0 : -60)
                .opacity(showField ? 1 : 0)
                .allowsHitTesting(showField)
                .accessibilityHidden(!showField)
                .animation(reduceMotion ? nil : .easeOut(duration:0.18),value:showField)
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden,for:.navigationBar)
        .onAppear { if !TubaApp.testing && submitted.isEmpty { focused = true } }
        .onChange(of:text) { _,value in
            if value.isEmpty { submitted = "" }
        }
    }

    private var searchField:some View {
        HStack(spacing:0) {
            Button {
                if text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { focused = true }
                else { submit(text) }
            } label: {
                Image(systemName:"magnifyingglass").frame(width:44,height:44).contentShape(Rectangle())
            }
            .accessibilityLabel("Submit search")
            TextField("Search or paste a YouTube link",text:$text)
                .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
                .submitLabel(.search).onSubmit { submit(text) }
                .accessibilityIdentifier("search-query")
            if text.isEmpty {
                PasteButton(payloadType:String.self) { values in
                    if let value = values.first { submit(value) }
                }.labelStyle(.iconOnly).frame(width:44,height:44)
            } else {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("Clear search")
            }
        }
        .buttonStyle(.plain)
        .background(.thinMaterial,in:Capsule())
        .padding(.horizontal,16).padding(.vertical,8)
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
