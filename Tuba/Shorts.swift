import SwiftUI
import AVFoundation

struct ShortSession: Identifiable {
    let id = UUID()
    let clips: [Clip]
    let initial: String
    var start: Double = 0
    var more:(@MainActor () async -> [Clip])? = nil
}

struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    var fill = false
    var opaque = true
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = opaque ? .black : .clear
        view.clipsToBounds = true
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        view.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if view.video.player !== player { view.video.player = player }
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.video.player = nil }
}

struct ShortsPlayer: View {
    let session: ShortSession
    let openGallery:() -> Void
    @State private var clips:[Clip]
    @State private var fetching = false
    @State private var retry = false
    @State private var index: Int
    @State private var discussion: Clip?
    @State private var webClip: Clip?
    @State private var channelClip: Clip?
    @State private var started = false
    @State private var immersive = true
    @Environment(Playback.self) private var p
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var keyWindowInsets:UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where:\.isKeyWindow)?
            .safeAreaInsets ?? .zero
    }

    private static var topSafeArea:CGFloat { keyWindowInsets.top }
    private static var bottomSafeArea:CGFloat { keyWindowInsets.bottom }

    init(session:ShortSession,openGallery:@escaping () -> Void) {
        self.session = session
        self.openGallery = openGallery
        _clips = State(initialValue:session.clips)
        _index = State(initialValue:session.clips.firstIndex { $0.id == session.initial } ?? 0)
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if clips.indices.contains(index) {
                let clip = clips[index]
                // One clipped layer spans the entire display. No neighboring player
                // or poster is rendered, including during bounce and rotation.
                VideoSurface(player:p.player,fill:immersive)
                    .padding(immersive ? .init() : EdgeInsets(top:32,leading:18,bottom:66,trailing:18))
                    .ignoresSafeArea(edges:immersive ? .all : [])
                    .overlay {
                        if p.loading || p.current?.id != clip.id {
                             Color.black.ignoresSafeArea()
                             ProgressView().tint(.white)
                        } else if p.buffering {
                            ProgressView().tint(.white)
                        } else if p.error == nil && !p.wantsPlayback {
                            Image(systemName:"play.fill").font(.title).padding(20).background(.black.opacity(0.5),in:Circle())
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { p.toggle() }
                    .gesture(DragGesture(minimumDistance:25).onEnded { move in
                        guard abs(move.translation.height) > abs(move.translation.width),
                              abs(move.translation.height) > 48 || abs(move.predictedEndTranslation.height) > 130 else { return }
                        advance(move.translation.height < 0 ? 1 : -1)
                    })
                    .accessibilityElement()
                     .accessibilityLabel(p.wantsPlayback ? "Pause Short" : "Play Short")
                    .accessibilityAction { p.toggle() }
                    .accessibilityAdjustableAction { direction in advance(direction == .increment ? 1 : -1) }
                LinearGradient(colors:[.black.opacity(0.33),.clear,.clear,.black.opacity(0.7)],
                               startPoint:.top,endPoint:.bottom).ignoresSafeArea().allowsHitTesting(false)
                if let error = p.error {
                    VStack(spacing:16) {
                        Text(error).multilineTextAlignment(.center)
                        Button("Retry") { p.play(clip,at:0,show:false) }
                        Button("Web player") { p.pause(); webClip = clip }
                    }.padding(32).buttonStyle(.glass)
                }
                VStack(spacing:4) {
                    Spacer(minLength:0)
                    HStack(alignment:.bottom,spacing:10) {
                        VStack(alignment:.leading,spacing:6) {
                            let current = p.current?.id == clip.id ? (p.current ?? clip) : clip
                            let channels = current.channels
                            if channels.count > 1 {
                                VStack(alignment:.leading,spacing:5) {
                                    ForEach(Array(channels.prefix(2).enumerated()),id:\.offset) { _,entry in
                                        let target = entry.ownerClip
                                        HStack(spacing:8) {
                                            if !target.channelID.isEmpty {
                                                Button { channelClip = target } label: {
                                                    ChannelIdentity(clip:target,compact:true).contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("Open \(target.channel) channel")
                                                ChannelButton(clip:target).id(target.channelID).controlSize(.small)
                                            } else {
                                                ChannelIdentity(clip:target,compact:true)
                                            }
                                        }
                                    }
                                    if channels.count > 2 {
                                        Text("+\(channels.count - 2) more").font(.caption2).foregroundStyle(.white.opacity(0.85))
                                    }
                                }
                            } else if !current.channel.isEmpty {
                                if !current.channelID.isEmpty {
                                    Button { channelClip = current } label: {
                                        ChannelIdentity(clip:current).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Open \(current.channel) channel")
                                } else {
                                    ChannelIdentity(clip:current)
                                }
                                if !current.channelID.isEmpty { ChannelButton(clip:current).id(current.channelID).controlSize(.small) }
                            }
                            if !current.ageLabel.isEmpty { Text(current.ageLabel).font(.caption).foregroundStyle(.white.opacity(0.85)) }
                            Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(3)
                                .accessibilityIdentifier("short-title")
                        }.shadow(radius:4)
                        Spacer(minLength:0)
                        VStack(spacing:0) {
                            RatingButton(clip:clip) { liked in
                                Label(liked ? "Unlike" : "Like",systemImage:liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            }.id(clip.id)
                            RatingButton(clip:clip,rating:.dislike) { disliked in
                                Label(disliked ? "Remove dislike" : "Dislike",systemImage:disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                            }.id(clip.id)
                            let isLive = clip.live == true || (p.current?.id == clip.id && p.isLive)
                            Button(isLive ? "Live chat" : "Comments",
                                   systemImage:isLive ? "bubble.left.and.text.bubble.right" : "bubble.left") { discussion = clip }
                            SaveButton(clip:clip)
                            ShareLink(item:clip.link)
                        }.labelStyle(.iconOnly).buttonStyle(ShortActionStyle())
                    }.padding(.leading,14).padding(.trailing,4)
                    if index == clips.count-1 && retry {
                        Button("Try loading more") { Task { await loadMore() } }.buttonStyle(.glass)
                    }
                    ShortProgress().padding(.horizontal,14)
                    HStack(spacing:10) {
                        Button { dismiss() } label: {
                            Label("Home",systemImage:"house.fill").font(.subheadline.weight(.semibold))
                                .frame(minWidth:76,minHeight:26)
                        }.accessibilityIdentifier("shorts-home")
                        Button(immersive ? "Fit video" : "Fill screen",
                               systemImage:immersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                            immersive.toggle()
                        }.labelStyle(.iconOnly).frame(minWidth:36,minHeight:36)
                    }.buttonStyle(.glass)
                }
                .padding(.bottom,immersive ? max(10,Self.bottomSafeArea - 16) : 4)
                .ignoresSafeArea(edges:immersive ? .bottom : [])
            }
        }
        .overlay(alignment:.top) {
            let topInset = Self.topSafeArea
            let topPadding:CGFloat = topInset >= 54 ? 18 : (topInset >= 44 ? 11 : max(6,topInset + 4))
            let sidePadding:CGFloat = topInset >= 44 ? 22 : 12
            HStack(alignment:.center) {
                Button {
                    openGallery()
                    dismiss()
                } label: {
                    Image(systemName:"chevron.left")
                        .font(.system(size:16,weight:.semibold))
                        .frame(width:34,height:34)
                        .background(.black.opacity(0.45),in:Circle())
                        .frame(width:44,height:44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Shorts gallery")
                Spacer(minLength:0)
                if immersive {
                    TimelineView(.everyMinute) { tick in
                        Text(tick.date,format:.dateTime.hour().minute())
                            .font(.system(size:13,weight:.semibold)).monospacedDigit()
                            .padding(.horizontal,8).padding(.vertical,3)
                            .background(.black.opacity(0.45),in:Capsule())
                            .accessibilityIdentifier("shorts-clock")
                    }
                    .allowsHitTesting(false)
                }
            }
            .padding(.leading,immersive ? max(0,sidePadding - 5) : 6)
            .padding(.trailing,sidePadding)
            .padding(.top,immersive ? max(0,topPadding - 11) : 0)
            .ignoresSafeArea(edges:immersive ? .top : [])
        }
        .foregroundStyle(.white).preferredColorScheme(.dark).statusBarHidden(immersive)
        .onAppear {
            guard !started, clips.indices.contains(index) else { return }
            started = true
            p.inShorts = true
            if !library.privateMode { library.flow.expose(clips[index].id) }
            p.shortsCache.move(clips,at:index)
            p.play(clips[index],at:session.start,show:false)
        }
        .task(id:index >= clips.count-4) {
            if index >= clips.count-4 { await loadMore() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
            p.shortsCache.trim()
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
            p.shortsCache.trim()
        }
        .sheet(item:$discussion) { item in
            if item.live == true || (p.current?.id == item.id && p.isLive) {
                LiveChatView(clip:item,source:p.related)
            } else {
                CommentsView(clip:item,source:p.related)
            }
        }
        .sheet(item:$channelClip) { owner in
            NavigationStack {
                ChannelView(owner:owner)
                    .toolbar {
                        ToolbarItem(placement:.topBarTrailing) {
                            Button("Done") { channelClip = nil }
                        }
                    }
            }
            .onChange(of:p.expanded) { _,expanded in
                if expanded {
                    p.inShorts = false
                    channelClip = nil
                    dismiss()
                }
            }
        }
        .sheet(item:$webClip) { clip in WebSheet(clip:clip,seconds:0) }
    }
    private func loadMore() async {
        guard !fetching,let more = session.more else { return }
        fetching = true
        defer { fetching = false }
        let items = await more()
        guard !Task.isCancelled else { return }
        var ids = Set(clips.map(\.id))
        let fresh = items.filter { ids.insert($0.id).inserted }
        clips += fresh
        retry = fresh.isEmpty
        if !fresh.isEmpty {
            p.shortsCache.move(clips,at:index)
            if p.player.currentItem?.status == .readyToPlay { p.shortsCache.warmNeighbors() }
        }
    }

    private func advance(_ delta:Int) {
        let next = index + delta
        guard clips.indices.contains(next) else {
            if next == clips.count && !fetching {
                Task {
                    await loadMore()
                    if index + 1 == next && clips.indices.contains(next) { advance(1) }
                }
            }
            return
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration:0.15)) { index = next }
        if !library.privateMode { library.flow.expose(clips[next].id) }
        p.shortsCache.move(clips,at:next)
        p.play(clips[next],at:0,show:false)
    }
}

private struct ShortProgress:View {
    @Environment(Playback.self) private var p
    @AppStorage("progressRGB") private var progressRGB = Palette.red
    var body:some View {
        let duration = max(0,p.duration)
        // The existing playback clock re-evaluates the resource policy once a second.
        let elapsed = p.elapsed
        TimelineView(.animation(minimumInterval:ResourcePolicy.shared.progressInterval,
                                paused:!p.playing || p.buffering || p.seekTarget != nil || duration <= 0)) { _ in
            let current:Double = {
                guard duration > 0 else { return 0 }
                if let target = p.seekTarget { return min(duration,max(0,target)) }
                if p.playing,p.player.currentItem?.status == .readyToPlay {
                    let t = p.player.currentTime().seconds
                    if t.isFinite { return min(duration,max(0,t)) }
                }
                return min(duration,max(0,elapsed))
            }()
            let fraction = duration > 0 ? CGFloat(current / duration) : 0
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment:.leading) {
                    Capsule().fill(.white.opacity(0.26)).frame(width:width,height:3)
                    Capsule().fill(Palette.color(progressRGB)).frame(width:width * fraction,height:3)
                }
                .frame(maxHeight:.infinity,alignment:.center)
            }
        }
        .frame(height:6)
        .opacity(duration > 0 ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ShortActionStyle:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:21,weight:.semibold))
            .frame(width:46,height:40).contentShape(Rectangle())
            .foregroundStyle(.white).shadow(color:.black.opacity(0.8),radius:3,y:1)
            .scaleEffect(configuration.isPressed ? 0.89 : 1)
    }
}
