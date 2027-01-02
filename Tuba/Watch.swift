import SwiftUI

@MainActor @Observable
final class WatchPull {
    var distance: CGFloat = 0
}

// Only the outer transform needs to observe each pan update.
private struct WatchPullOffset: ViewModifier {
    let pull: WatchPull

    func body(content: Content) -> some View {
        content.offset(y: pull.distance)
    }
}

struct WatchView: View {
    @State private var pull = WatchPull()
    @Environment(Playback.self) private var p
    @Environment(\.displayScale) private var displayScale
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.openURL) private var openURL

    @State private var web = false
    @State private var details = false
    @State private var queue = false
    @State private var comments = false
    private var discussion:DiscussionBuffer { p.discussion }
    @State private var focusComment:String?
    @State private var playlists = false
    @State private var liveChat = LiveChatFeed()
    @AppStorage("showLiveChatOverlay") private var showLiveChatOverlay = true
    @State private var liveChatCollapsed = false
    @State private var liveChatPanelPosition:LiveChatOverlayPoint?
    @State private var liveChatButtonPosition:LiveChatOverlayPoint?

    private var liveChatOverlayVisible:Binding<Bool> {
        Binding(
            get:{ showLiveChatOverlay && !liveChatCollapsed },
            set:{ visible in
                if visible {
                    liveChatCollapsed = false
                    showLiveChatOverlay = true
                } else {
                    showLiveChatOverlay = false
                }
            }
        )
    }

    var body: some View {
        @Bindable var library = library
        @Bindable var p = p
        let fullScreen = p.fullScreen
        NavigationStack {
            if let clip = p.current {
                GeometryReader { safeArea in
                    GeometryReader { proxy in
                        let size = proxy.size
                        let isLandscape = size.width > size.height
                        let canOverlayChat = p.isLive && Clip.valid(clip.id) && isLandscape
                        let sideBySide = !fullScreen && isLandscape && size.width >= 640
                        let layout = sideBySide ? AnyLayout(HStackLayout(spacing:0)) : AnyLayout(VStackLayout(spacing:0))
                        let width = sideBySide ? size.width - max(290,size.width * 0.38) : size.width
                        let playerHeight = fullScreen || sideBySide ? size.height :
                            WatchLayout.inlineHeight(in:size,video:p.videoSize,scale:displayScale)
                        let controlInsets = fullScreen ? safeArea.safeAreaInsets : EdgeInsets()
                        layout {
                            ZStack(alignment:.topLeading) {
                                WatchPlayer(clip:clip,expanded:$p.fullScreen,web:$web,
                                            controlInsets:controlInsets,pull:pull,
                                            showLiveChatOverlay:canOverlayChat ? liveChatOverlayVisible : nil)
                                if canOverlayChat && showLiveChatOverlay && !p.picture.active && p.error == nil {
                                    LiveChatOverlay(
                                        clip:clip,
                                        source:p.related,
                                        feed:liveChat,
                                        containerSize:CGSize(width:width,height:playerHeight),
                                        controlInsets:controlInsets,
                                        collapsed:$liveChatCollapsed,
                                        panelPosition:$liveChatPanelPosition,
                                        buttonPosition:$liveChatButtonPosition
                                    )
                                    .transition(.opacity)
                                }
                            }
                            .frame(width:width,height:playerHeight)
                            let paneWidth = fullScreen ? 0 : (sideBySide ? size.width-width : size.width)
                            Group {
                                if comments && p.isLive && Clip.valid(clip.id) {
                                    LiveChatInlinePanel(clip:clip,source:p.related,feed:liveChat) {
                                        withAnimation(.easeOut(duration:0.2)) {
                                            comments = false
                                            focusComment = nil
                                        }
                                    }
                                    .id(clip.id)
                                    .transition(.opacity)
                                } else if comments && !p.isLive && clip != .sample {
                                    CommentsInlinePanel(
                                        clip:clip,
                                        source:p.related,
                                        buffer:discussion,
                                        focusID:focusComment
                                    ) {
                                        withAnimation(.easeOut(duration:0.2)) {
                                            comments = false
                                            focusComment = nil
                                        }
                                    }
                                    .id(commentKey(clip))
                                    .transition(.opacity)
                                } else {
                                    content(clip)
                                }
                            }
                            .frame(width:paneWidth,height:fullScreen ? 0 : nil)
                            .clipped().accessibilityHidden(fullScreen)
                        }
                    }
                    .ignoresSafeArea(.container,edges:fullScreen ? .all : [])
                }
                .task(id:commentKey(clip)) {
                    await discussion.prefetch(clip:clip,player:p,account:account)
                }
                .phoneRotation(p)
                .oledCanvas()
                .background { if fullScreen { Color.black.ignoresSafeArea() } }
                .statusBarHidden(fullScreen)
                .persistentSystemOverlays(fullScreen ? .hidden : .automatic)
                .toolbar(.hidden,for:.navigationBar)
                .sheet(isPresented:$web) { WebSheet(clip:clip,seconds:p.isLive ? 0 : Int(p.elapsed)) }
                .onChange(of:clip.id) { _,_ in
                    comments = false
                    focusComment = nil
                }
                .onChange(of:p.related.liveChatToken) { _,_ in
                    liveChat.updateSource(p.related,for:clip.id)
                }
                .sheet(isPresented:$details) { VideoDetails(clip:clip) }
                .sheet(isPresented:$playlists) { PlaylistPicker(clip:clip) }
                .sheet(isPresented:$queue) {
                    NavigationStack {
                        ClipList(name:"Queue",clips:$library.data.queue)
                            .toolbar { ToolbarItem(placement:.topBarLeading) { Button("Done") { queue = false } } }
                    }
                }
            }
        }
        .modifier(WatchPullOffset(pull:pull))
        .presentationBackground(.clear)
    }

    private func content(_ clip:Clip) -> some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                if let time = p.undoTime {
                    Button("Sponsor skipped · Undo",systemImage:"arrow.uturn.backward") {
                        p.undoTime = nil
                        p.seek(time)
                    }.buttonStyle(.glass)
                }
                Button { TubaHaptic.buttons.play(); details = true } label: {
                    HStack(alignment:.top,spacing:8) {
                        VStack(alignment:.leading,spacing:4) {
                            Text(clip.title).font(.headline).lineLimit(2)
                            if !clip.metadata.isEmpty {
                                Text(clip.metadata).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.multilineTextAlignment(.leading)
                        Spacer(minLength:0)
                        Image(systemName:"chevron.down").font(.caption.bold()).foregroundStyle(.secondary).padding(.top,5)
                    }.frame(minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("Show video details and chapters")
                .accessibilityIdentifier("watch-title")
                if !clip.channel.isEmpty || clip.collaborators?.isEmpty == false { channel(clip) }
                if clip != .sample { actions(clip) }
                else { Button("Close player",systemImage:"xmark") { p.close() } }
                if p.isLive && Clip.valid(clip.id) {
                    LiveChatBanner {
                        withAnimation(.easeOut(duration:0.2)) {
                            focusComment = nil
                            comments = true
                        }
                    }
                } else if clip != .sample {
                    FeaturedComment(videoID:clip.id,buffer:discussion) { id in
                        focusComment = id
                        comments = true
                    }
                }
                if let date = p.sleepUntil {
                    Label("Pausing at \(date.formatted(date:.omitted,time:.shortened))",systemImage:"moon.zzz")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if library.downloads.waiting.contains(where:{ $0.id == clip.id }) {
                    ProgressView("Downloading…").font(.caption)
                }
                Divider()
                UpNext(queue:$queue)
            }.padding(.horizontal,16).padding(.vertical,12)
        }.modifier(FeedScrollFeedback()).id(clip.id)
    }

    private func commentKey(_ clip:Clip) -> String { clip.id + account.sessionID.uuidString + (p.isLive ? "-live" : "") + (library.privateMode ? "-private" : "") }

    @ViewBuilder private func channel(_ clip:Clip) -> some View {
        let channels = clip.channels
        if channels.count > 1 {
            CollaboratorDisclosure(channels:channels) { target in
                channelRow(target)
            }.id(clip.id)
        } else if !clip.channel.isEmpty {
            channelRow(clip)
        } else if let only = channels.first {
            channelRow(only.ownerClip)
        }
    }

    private func channelRow(_ target:Clip) -> some View {
        HStack(spacing:10) {
            if target.channelID.isEmpty {
                ChannelIdentity(clip:target)
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
            } else {
                NavigationLink {
                    ChannelView(owner:target)
                } label: {
                    ChannelIdentity(clip:target)
                        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                ChannelButton(clip:target).id(target.channelID).layoutPriority(1)
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    private func actions(_ clip:Clip) -> some View {
        let saved = library.savedIDs.contains(clip.id)
        let count = WatchLayout.columns(typeSize)
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:44),spacing:0),count:count),spacing:10) {
            RatingButton(clip:clip) { liked in
                action(liked ? "Liked" : "Like",liked ? "hand.thumbsup.fill" : "hand.thumbsup",active:liked)
            }
            RatingButton(clip:clip,rating:.dislike) { disliked in
                action(disliked ? "Disliked" : "Dislike",disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",active:disliked)
            }
            Button {
                TubaHaptic.buttons.play()
                focusComment = nil
                withAnimation(.easeOut(duration:0.2)) { comments.toggle() }
            } label: {
                action(p.isLive ? "Live chat" : "Comments",
                       p.isLive ? "bubble.left.and.text.bubble.right" : (comments ? "bubble.left.fill" : "bubble.left"),
                       active:comments)
            }
            ShareLink(item:clip.link) { action("Share","square.and.arrow.up") }
            Button { TubaHaptic.buttons.play(); library.toggle(clip,in:\.saved) } label: {
                action(saved ? "Saved" : "Save",saved ? "bookmark.fill" : "bookmark",active:saved)
            }
            .accessibilityHint("Toggle Watch Later")
            .contextMenu { playlistButton }
            Menu {
                Button("Play next",systemImage:"text.line.first.and.arrowtriangle.forward") { p.enqueue(clip,first:true) }
                Button("Add to queue",systemImage:"text.badge.plus") { p.enqueue(clip) }
                playlistButton
                DownloadButton(clip:clip)
                Divider()
                Button("Web player",systemImage:"globe") { p.pause(); web = true }
                Button("Open in YouTube",systemImage:"arrow.up.right") {
                    openURL(p.isLive ? clip.link : clip.link.appending(queryItems:[.init(name:"t",value:String(Int(p.elapsed)))]))
                }
                Divider()
                Button("Close player",systemImage:"xmark",role:.destructive) { p.close() }
            } label: { action("More","ellipsis") }
        }.buttonStyle(.plain)
    }

    private var playlistButton: some View {
        Button("Add to playlist",systemImage:"music.note.list") { playlists = true }
    }
    private func action(_ title:String,_ image:String,active:Bool = false) -> some View {
        VStack(spacing:5) {
            Image(systemName:image).font(.system(size:19,weight:.medium)).frame(height:23)
            Text(title).font(.caption2.weight(.medium))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .frame(maxWidth:.infinity,minHeight:48)
        .contentShape(Rectangle()).accessibilityElement(children:.ignore).accessibilityLabel(title)
    }
}

private struct FeaturedComment: View {
    @AppStorage("timestampRGB") private var timestampRGB = Palette.red
    @Environment(Playback.self) private var playback
    @State private var selectedID:String?
    @State private var recent:[String] = []
    @Environment(YouTubeAccount.self) private var account
    let videoID:String
    let buffer:DiscussionBuffer
    let open:(String) -> Void

    var body:some View {
        if let discussion = buffer.value(for:videoID,account:account),
           let row = discussion.featured(at:playback.elapsed,duration:playback.duration,keeping:selectedID,recent:recent,rotateFallback:true) {
            VStack(alignment:.leading,spacing:7) {
                Button { TubaHaptic.buttons.play(); open(row.id) } label: {
                    HStack {
                        Text("Comments").font(.subheadline.bold())
                        if let count = discussion.countLabel {
                            Text(count).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName:"chevron.right").font(.caption)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { TubaHaptic.buttons.play(); open(row.id) } label: {
                    HStack {
                        Text(row.author).fontWeight(.semibold)
                        Spacer()
                        if row.imageURL != nil { Image(systemName:"photo").accessibilityLabel("GIF or image") }
                        if let likes = row.likes { Label(likes.formatted(),systemImage:"hand.thumbsup") }
                        if let dislikes = row.dislikes { Label(dislikes.formatted(),systemImage:"hand.thumbsdown") }
                    }.font(.caption).lineLimit(1).foregroundStyle(.secondary).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if !row.text.isEmpty {
                    let highlight = Palette.color(timestampRGB)
                    Text(row.linkedText(thread:true,highlight:highlight)).font(.callout).lineLimit(3,reservesSpace:true)
                        .tint(highlight)
                        .environment(\.openURL,OpenURLAction { url in
                            if url.host == "thread" { open(row.id); return .handled }
                            if url.host == "time",let seconds = Double(url.lastPathComponent) {
                                playback.seek(seconds)
                                return .handled
                            }
                            return .discarded
                        })
                } else if row.imageURL != nil {
                    Button { TubaHaptic.buttons.play(); open(row.id) } label: {
                        Text("GIF / Image").font(.callout).lineLimit(3,reservesSpace:true).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
            }.padding(12).tubaCardBackground(in:.rect(cornerRadius:14))
                .task(id:DiscussionBuffer.anchor(playback.elapsed)) {
                    await buffer.reposition(video:videoID,at:DiscussionBuffer.anchor(playback.elapsed))
                }
                .onChange(of:row.id,initial:true) { _,id in
                    if let previous = selectedID,previous != id {
                        recent = Array(([previous] + recent.filter { $0 != previous }).prefix(6))
                    }
                    selectedID = id
                }
        }
    }
}

enum WatchLayout {
    static func inlineHeight(in container:CGSize,video:CGSize,scale:CGFloat) -> CGFloat {
        let aspect:CGFloat = video.width > 0 && video.height > 0 ? video.width / video.height : 16 / 9
        // Round up so pixel alignment cannot leave a hairline down either side.
        // Limit tall videos to leave room for the watch page below the player.
        let pixels = max(1,scale)
        return min(ceil(container.width / aspect * pixels) / pixels,container.height * 0.75)
    }

    static func fillAfterPinch(_ magnification:CGFloat,wasFilled:Bool) -> Bool {
        if magnification >= 1.08 { return true }
        if magnification <= 0.92 { return false }
        return wasFilled
    }

    static func columns(_ size:DynamicTypeSize) -> Int {
        if size.isAccessibilitySize { return size >= .accessibility3 ? 1 : 2 }
        return size > .large ? 3 : 6
    }
}

private struct UpNext: View {
    @Environment(Playback.self) private var p
    @Environment(Library.self) private var library
    @Binding var queue: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        @Bindable var p = p
        let items = library.data.queue
        let layout = typeSize > .large ? AnyLayout(VStackLayout(alignment:.leading,spacing:6)) :
            AnyLayout(HStackLayout(spacing:8))
        layout {
            Text("Up next").font(.headline)
            if typeSize <= .large { Spacer(minLength:0) }
            if !items.isEmpty {
                Button { TubaHaptic.buttons.play(); queue = true } label: {
                    Label("Queue \(items.count)",systemImage:"list.bullet")
                        .font(.caption.bold()).frame(minHeight:44)
                }.accessibilityLabel("Queue \(items.count)")
            }
            Toggle("Autoplay",isOn:$p.autoplay).font(.caption).controlSize(.small).fixedSize()
        }
        if let first = items.first {
            Button { TubaHaptic.buttons.play(); p.next() } label: {
                Label(first.title,systemImage:"forward.end.fill").lineLimit(2)
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).multilineTextAlignment(.leading)
            }
        }
        ForEach(p.upNext.filter { $0.id != items.first?.id }) {
            VideoCard(clip:$0,compact:true)
        }
        if p.upNext.isEmpty {
            if p.loadingUpNext { ProgressView().frame(maxWidth:.infinity) }
            else if let clip = p.current, Clip.valid(clip.id) {
                Button("Retry suggestions",systemImage:"arrow.clockwise") { p.retryUpNext(clip) }
                    .font(.subheadline).buttonStyle(.glass)
            }
        }
    }
}

private struct VideoDetails: View {
    @Environment(Playback.self) private var p
    @Environment(\.dismiss) private var dismiss
    let clip: Clip
    var body: some View {
        NavigationStack {
            List {
                Group {
                    if p.chapters.isEmpty && Clip.valid(clip.id) && !p.isLive && !p.library.privateMode {
                        ChapterRequestSection(clip:clip)
                    }
                    Section {
                        Text(clip.title).font(.headline).textSelection(.enabled)
                        if !clip.metadata.isEmpty { Text(clip.metadata).font(.caption).foregroundStyle(.secondary) }
                        if !p.related.description.isEmpty {
                            Text(p.related.description).font(.callout).textSelection(.enabled)
                        }
                    }
                    if !p.chapters.isEmpty {
                        Section(p.related.chapters.isEmpty ? "AI chapters" : "Chapters") {
                            ForEach(p.chapters) { chapter in
                                Button {
                                    TubaHaptic.buttons.play()
                                    p.seek(Double(chapter.id))
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(WatchTime.label(Double(chapter.id))).monospacedDigit()
                                        Text(chapter.title).foregroundStyle(.primary)
                                    }
                                }
                            }
                            if p.related.chapters.isEmpty {
                                Button("Remove AI chapters",role:.destructive) {
                                    p.library.transcriptInsights.removeChapters(for:clip.id)
                                }
                            }
                        }
                    }
                    Section("Playback") { PlaybackDetails() }
                    if Clip.valid(clip.id) && !p.isLive { TranscriptInsightSection(clip:clip) }
                }.tubaRowBackground()
            }
            .oledList()
            .navigationTitle("Video details").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }.presentationDetents([.medium,.large])
    }
}

private struct PlaylistPicker: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let clip: Clip
    @State private var name = ""
    var body: some View {
        let key = name.trimmingCharacters(in:.whitespacesAndNewlines)
        NavigationStack {
            List {
                Group {
                    HStack {
                        TextField("New playlist",text:$name)
                        Button("Create") {
                            library.data.lists[key] = [clip]
                            if !library.privateMode { library.flow.record(.save,clip:clip) }
                            dismiss()
                        }.disabled(key.isEmpty || library.data.lists[key] != nil)
                    }
                    ForEach(library.data.lists.keys.sorted(),id:\.self) { list in
                        let included = library.data.lists[list]?.contains { $0.id == clip.id } == true
                        Button {
                            library.data.lists[list]?.append(clip)
                            if !library.privateMode { library.flow.record(.save,clip:clip) }
                            dismiss()
                        } label: {
                            HStack {
                                Text(list)
                                Spacer()
                                if included { Image(systemName:"checkmark") }
                            }
                        }.disabled(included)
                    }
                }.tubaRowBackground()
            }
            .oledList()
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }.presentationDetents([.medium,.large])
    }
}
