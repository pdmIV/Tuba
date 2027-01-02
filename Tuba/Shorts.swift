import SwiftUI
import AVFoundation

struct ShortSession: Identifiable {
    let id = UUID()
    let clips: [Clip]
    let initial: String
    var start: Double = 0
    var metadata:Task<[Clip],Never>?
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

// Move the prepared layer itself between the offscreen preview and the active
// reel. A dismantled preview must never detach the layer from its new host.
private struct ShortLayerSurface:UIViewRepresentable {
    let slot:ShortSlot
    let fill:Bool

    final class Host:UIView {
        weak var video:AVPlayerLayer?
        func detach() {
            if video?.superlayer === layer { video?.removeFromSuperlayer() }
            video = nil
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let video,video.superlayer === layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context:Context) -> Host {
        let host = Host()
        host.clipsToBounds = true
        host.isUserInteractionEnabled = false
        return host
    }
    func updateUIView(_ host:Host,context:Context) {
        let video = slot.layer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if video.superlayer !== host.layer {
            host.detach()
            host.layer.addSublayer(video)
            host.video = video
        }
        video.frame = host.bounds
        video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
    }
    static func dismantleUIView(_ host:Host,coordinator:()) { host.detach() }
}

struct ShortsPlayer: View {
    let session: ShortSession
    let openGallery:() -> Void
    @State private var clips:[Clip]
    @State private var fetching = false
    @State private var retry = false
    @State private var index: Int
    @State private var discussion: Clip?
    @State private var commentBuffer = DiscussionBuffer()
    @Environment(YouTubeAccount.self) private var account
    @State private var webClip: Clip?
    @State private var channelClip: Clip?
    @State private var started = false
    @State private var immersive = true
    @State private var dragOffset: CGFloat = 0
    @State private var transitionOffset: CGFloat = 0
    @State private var transitionDirection = 0
    @State private var transitionOutgoing: Clip?
    @State private var transitionToken = UUID()
    @State private var pageHeight: CGFloat = 0
    @State private var bottomChromeHeight: CGFloat = 76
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

    private static let commentsSheetFraction: CGFloat = 0.62
    private static let commentsSheetDetent: PresentationDetent = .fraction(commentsSheetFraction)

    private var commentsOpen: Bool { discussion != nil }
    private var totalOffset: CGFloat { commentsOpen ? 0 : (dragOffset + transitionOffset) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if clips.indices.contains(index) {
                let clip = clips[index]
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let height = max(1, geometry.size.height)
                    let offset = totalOffset
                    ZStack {
                        // Stage adjacent frames offscreen before the finger moves.
                        // Their AVPlayerLayers follow the swipe into the active reel.
                        if !commentsOpen {
                            if let outgoing = transitionOutgoing, transitionDirection != 0 {
                                ShortReelPreview(clip: outgoing, fill: immersive, bottomPadding: bottomChromeHeight)
                                    .frame(width: width, height: height)
                                    .clipped()
                                    .offset(y: offset - CGFloat(transitionDirection) * height)
                            } else {
                                neighborPreview(1,width:width,height:height,offset:offset)
                                neighborPreview(-1,width:width,height:height,offset:offset)
                            }
                        }
                        activeReel(clip: clip, width: width, height: height)
                            .offset(y: offset)
                    }
                    .frame(width: width, height: height)
                    .clipped()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 4) {
                        if index == clips.count - 1 && retry {
                            Button("Try loading more") { Task { await loadMore() } }.buttonStyle(.glass)
                        }
                        HStack(spacing: 10) {
                            Button { TubaHaptic.buttons.play(); dismiss() } label: {
                                Label("Home", systemImage: "house.fill").font(.subheadline.weight(.semibold))
                                    .frame(minWidth: 76, minHeight: 26)
                            }.accessibilityIdentifier("shorts-home")
                            Button(immersive ? "Fit video" : "Fill screen",
                                   systemImage: immersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                                TubaHaptic.buttons.play()
                                immersive.toggle()
                            }.labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 36)
                        }.buttonStyle(.glass)
                        .padding(.bottom, max(2, Self.bottomSafeArea - 14))
                        ShortProgress().padding(.horizontal, Self.bottomSafeArea > 0 ? 36 : 8)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomChromeHeight = $0 }
                    .opacity(commentsOpen ? 0 : 1)
                    .allowsHitTesting(!commentsOpen)
                }
                // Measure the fixed controls and reels in the same coordinate space.
                .ignoresSafeArea(edges: (immersive || commentsOpen) ? .all : .bottom)
            }
        }
        .overlay(alignment:.top) {
            let topInset = Self.topSafeArea
            let topPadding:CGFloat = topInset >= 54 ? 18 : (topInset >= 44 ? 11 : max(6,topInset + 4))
            let sidePadding:CGFloat = topInset >= 44 ? 22 : 12
            HStack(alignment:.center) {
                Button {
                    TubaHaptic.buttons.play()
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
            .opacity(commentsOpen ? 0 : 1)
            .allowsHitTesting(!commentsOpen)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: commentsOpen)
        .onChange(of: commentsOpen) { _, open in
            if open {
                transitionToken = UUID()
                transitionOutgoing = nil
                transitionDirection = 0
                transitionOffset = 0
                dragOffset = 0
            }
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
        .task {
            // Opening the cover snapshots the gallery before its metadata batch finishes.
            guard let updates = await session.metadata?.value, !Task.isCancelled else { return }
            let byID = Dictionary(updates.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
            for i in clips.indices {
                guard let update = byID[clips[i].id] else { continue }
                if clips[i].shortTitle == nil, let title = update.shortTitle {
                    clips[i].title = title
                    if p.current?.id == update.id,p.current?.shortTitle == nil { p.current?.title = title }
                }
                if clips[i].channel.isEmpty {
                    clips[i].channel = update.channel
                    clips[i].channelID = update.channelID
                }
            }
        }
        .onChange(of:p.current) { _,current in
            guard let current, clips.indices.contains(index),current.id == clips[index].id,
                  let title = current.shortTitle, clips[index].title != title else { return }
            clips[index].title = title
        }
        .task(id:index >= clips.count-4) {
            if index >= clips.count-4 { await loadMore() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
            p.shortsCache.trim()
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
            p.shortsCache.suspend(true)
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
            p.shortsCache.suspend(false)
        }
        .onReceive(NotificationCenter.default.publisher(for:ResourcePolicy.networkChanged)) { _ in
            p.shortsCache.updatePolicy()
        }
        .onReceive(NotificationCenter.default.publisher(for:ProcessInfo.thermalStateDidChangeNotification)) { _ in
            p.shortsCache.updatePolicy()
        }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in
            p.shortsCache.updatePolicy()
        }
        .task(id:(p.current?.id ?? "") + account.sessionID.uuidString + (library.privateMode ? "-private" : "")) {
            guard let clip = p.current,clips.indices.contains(index),clips[index].id == clip.id else { return }
            await commentBuffer.prefetch(clip:clip,player:p,account:account)
        }
        .onDisappear { commentBuffer.reset(); p.shortsCache.clear() }
        .sheet(item:$discussion) { item in
            if item.live == true || (p.current?.id == item.id && p.isLive) {
                LiveChatView(clip:item,source:p.related,detents:[Self.commentsSheetDetent])
            } else {
                CommentsView(clip:item,source:p.related,buffer:commentBuffer,detents:[Self.commentsSheetDetent])
                    .id(account.sessionID.uuidString + (library.privateMode ? "-private" : ""))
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

    @ViewBuilder
    private func neighborPreview(_ delta:Int,width:CGFloat,height:CGFloat,offset:CGFloat) -> some View {
        if clips.indices.contains(index+delta) {
            let neighbor = clips[index+delta]
            let slot = p.shortsCache.pool.standby[neighbor.id]
            if slot != nil || dragOffset * CGFloat(delta) < -0.5 {
                ShortReelPreview(clip:neighbor,fill:immersive,bottomPadding:bottomChromeHeight,slot:slot)
                    .frame(width:width,height:height)
                    .clipped().accessibilityHidden(true).allowsHitTesting(false)
                    .offset(y:CGFloat(delta)*height + offset)
            }
        }
    }

    @ViewBuilder
    private func activeReel(clip: Clip, width: CGFloat, height: CGFloat) -> some View {
        let topClearance: CGFloat = commentsOpen ? max(12, Self.topSafeArea + 6) : 0
        let bottomClearance: CGFloat = commentsOpen ? (height * Self.commentsSheetFraction + 10) : 0
        let mediaHeight = max(96, height - topClearance - bottomClearance)
        let mediaWidth = commentsOpen ? min(width - 32, mediaHeight * (9.0 / 16.0)) : width
        let mediaPadding = (!commentsOpen && !immersive)
            ? EdgeInsets(top: 32, leading: 18, bottom: 66, trailing: 18)
            : EdgeInsets()
        ZStack {
            ZStack {
                let slot = p.shortSlot
                let ready = slot?.id == clip.id && slot?.ready == true
                if let slot,slot.id == clip.id {
                    ShortLayerSurface(slot:slot,fill:!commentsOpen && immersive)
                } else if p.current?.id == clip.id {
                    VideoSurface(player:p.player,fill:!commentsOpen && immersive)
                }
                if !ready && (slot != nil || p.loading || p.current?.id != clip.id) {
                    ShortReelBackdrop(clip:clip,fill:!commentsOpen && immersive)
                }
                if p.error == nil && (p.buffering || (!ready && (slot != nil || p.loading))) {
                    DelayedShortSpinner().id(clip.id)
                } else if p.error == nil && !p.wantsPlayback {
                    Image(systemName: "play.fill").font(.title).padding(20).background(.black.opacity(0.5), in: Circle())
                }
            }
            .padding(mediaPadding)
            .frame(width: mediaWidth, height: mediaHeight)
            .clipShape(.rect(cornerRadius: commentsOpen ? 14 : 0))
            .padding(.top, topClearance)
            .frame(width: width, height: height, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { TubaHaptic.buttons.play(); p.toggle() }
            .accessibilityElement()
            .accessibilityLabel(p.wantsPlayback ? "Pause Short" : "Play Short")
            .accessibilityAction { TubaHaptic.buttons.play(); p.toggle() }
            .accessibilityAdjustableAction { direction in
                guard !commentsOpen else { return }
                advance(direction == .increment ? 1 : -1)
            }
            LinearGradient(colors: [.black.opacity(0.33), .clear, .clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(commentsOpen ? 0 : 1)
                .allowsHitTesting(false)
            if let error = p.error, !commentsOpen {
                VStack(spacing: 16) {
                    Text(error).multilineTextAlignment(.center)
                    Button("Retry") { p.play(clip, at: 0, show: false) }
                    Button("Web player") { p.pause(); webClip = clip }
                }.padding(32).buttonStyle(.glass)
            }
            VStack(spacing: 4) {
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        let current = p.current?.id == clip.id ? (p.current ?? clip) : clip
                        let channels = current.channels
                        if channels.count > 1 {
                            CollaboratorDisclosure(channels:channels,onShort:true) { target in
                                HStack(spacing: 8) {
                                    if !target.channelID.isEmpty {
                                        Button { TubaHaptic.buttons.play(); channelClip = target } label: {
                                            ChannelIdentity(clip: target, compact: true).contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Open \(target.channel) channel")
                                        ChannelButton(clip: target).id(target.channelID).controlSize(.small)
                                    } else {
                                        ChannelIdentity(clip: target, compact: true)
                                    }
                                }
                            }.id(current.id)
                        } else if !current.channel.isEmpty {
                            if !current.channelID.isEmpty {
                                Button { TubaHaptic.buttons.play(); channelClip = current } label: {
                                    ChannelIdentity(clip: current).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Open \(current.channel) channel")
                            } else {
                                ChannelIdentity(clip: current)
                            }
                            if !current.channelID.isEmpty { ChannelButton(clip: current).id(current.channelID).controlSize(.small) }
                        }
                        if !current.ageLabel.isEmpty { Text(current.ageLabel).font(.caption).foregroundStyle(.white.opacity(0.85)) }
                        if let title = current.shortTitle ?? clip.shortTitle {
                            Text(title).font(.subheadline.weight(.semibold)).lineLimit(3)
                                .accessibilityIdentifier("short-title")
                        }
                    }.shadow(radius: 4)
                    Spacer(minLength: 0)
                    VStack(spacing: 0) {
                        RatingButton(clip: clip) { liked in
                            Label(liked ? "Unlike" : "Like", systemImage: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        }.id(clip.id)
                        RatingButton(clip: clip, rating: .dislike) { disliked in
                            Label(disliked ? "Remove dislike" : "Dislike", systemImage: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        }.id(clip.id)
                        let isLive = clip.live == true || (p.current?.id == clip.id && p.isLive)
                        Button(isLive ? "Live chat" : "Comments",
                               systemImage: isLive ? "bubble.left.and.text.bubble.right" : "bubble.left") { TubaHaptic.buttons.play(); discussion = clip }
                        SaveButton(clip: clip)
                        ShareLink(item: clip.link)
                    }.labelStyle(.iconOnly).buttonStyle(ShortActionStyle())
                }.padding(.leading, 14).padding(.trailing, 4)
            }
            .padding(.bottom, bottomChromeHeight + 18)
            .opacity(commentsOpen ? 0 : 1)
            .allowsHitTesting(!commentsOpen)
        }
        .frame(width: width, height: height)
        .clipped()
        .simultaneousGesture(reelDragGesture(height: height))
    }

    private func reelDragGesture(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { move in
                guard !commentsOpen else { return }
                guard abs(move.translation.height) > abs(move.translation.width) else { return }
                let raw = move.translation.height
                if abs(raw) > 20 { p.shortsCache.predict(raw < 0 ? 1 : -1) }
                let canMove = raw < 0 ? index < clips.count - 1 : index > 0
                let damped: CGFloat
                if canMove {
                    damped = min(height, max(-height, raw))
                } else {
                    let sign: CGFloat = raw < 0 ? -1 : 1
                    damped = sign * (1 - 1 / (abs(raw) / 140 + 1)) * 90
                }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    if transitionDirection != 0 || transitionOutgoing != nil {
                        transitionToken = UUID()
                        transitionOutgoing = nil
                        transitionDirection = 0
                        transitionOffset = 0
                    }
                    dragOffset = damped
                }
            }
            .onEnded { move in
                guard !commentsOpen else { return }
                let raw = move.translation.height
                let predicted = move.predictedEndTranslation.height
                let releasedOffset = dragOffset
                let threshold = min(96, height * 0.14)
                guard abs(raw) > abs(move.translation.width),
                      abs(raw) > threshold || abs(predicted) > 160,
                      raw != 0 else {
                    snapBack()
                    return
                }
                let delta = raw < 0 ? 1 : -1
                if clips.indices.contains(index + delta) {
                    TubaHaptic.swipes.play()
                    advance(delta, fromDragOffset: releasedOffset, height: height)
                } else {
                    snapBack()
                    if delta == 1 && index == clips.count - 1 && !fetching {
                        let next = index + 1
                        Task {
                            await loadMore()
                            if index + 1 == next && clips.indices.contains(next) {
                                TubaHaptic.swipes.play()
                                advance(1, height: height)
                            }
                        }
                    }
                }
            }
    }

    private func snapBack() {
        guard dragOffset != 0 else { return }
        if reduceMotion {
            dragOffset = 0
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                dragOffset = 0
            }
        }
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

    private func advance(_ delta:Int, fromDragOffset startOffset: CGFloat = 0, height: CGFloat? = nil) {
        let next = index + delta
        guard clips.indices.contains(next) else {
            if next == clips.count && !fetching {
                Task {
                    await loadMore()
                    if index + 1 == next && clips.indices.contains(next) { advance(1, height: height) }
                }
            }
            return
        }
        let span = max(1, height ?? pageHeight)
        if reduceMotion || span <= 1 {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                transitionToken = UUID()
                transitionOutgoing = nil
                transitionDirection = 0
                dragOffset = 0
                transitionOffset = 0
                index = next
            }
        } else {
            let outgoing = clips[index]
            let token = UUID()
            transitionToken = token
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                transitionOutgoing = outgoing
                transitionDirection = delta
                dragOffset = 0
                transitionOffset = CGFloat(delta) * span + startOffset
                index = next
            }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.88), completionCriteria: .logicallyComplete) {
                transitionOffset = 0
            } completion: {
                guard transitionToken == token else { return }
                transitionOutgoing = nil
                transitionDirection = 0
            }
        }
        if !library.privateMode { library.flow.expose(clips[next].id) }
        p.shortsCache.move(clips,at:next)
        p.play(clips[next],at:0,show:false)
    }
}

private struct DelayedShortSpinner:View {
    @State private var visible = false
    var body:some View {
        ProgressView().tint(.white).opacity(visible ? 1 : 0)
            .task {
                do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
                visible = true
            }
    }
}

private struct ShortReelBackdrop: View {
    let clip: Clip
    let fill: Bool
    var body: some View {
        Rectangle().fill(.black)
            .overlay {
                if Clip.valid(clip.id) {
                    CachedArtwork(url: clip.thumbnail, size: .thumbnail, mode: fill ? .fill : .fit) {
                        Color.black
                    }
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ShortReelPreview: View {
    let clip: Clip
    let fill: Bool
    let bottomPadding: CGFloat
    var slot:ShortSlot? = nil
    var body: some View {
        ZStack {
            ZStack {
                if let slot { ShortLayerSurface(slot:slot,fill:fill) }
                if slot?.ready != true { ShortReelBackdrop(clip:clip,fill:fill) }
            }
                .padding(fill ? .init() : EdgeInsets(top: 32, leading: 18, bottom: 66, trailing: 18))
            LinearGradient(colors: [.black.opacity(0.33), .clear, .clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 4) {
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !clip.channel.isEmpty {
                            ChannelIdentity(clip: clip)
                        }
                        if !clip.ageLabel.isEmpty {
                            Text(clip.ageLabel).font(.caption).foregroundStyle(.white.opacity(0.85))
                        }
                        if let title = clip.shortTitle {
                            Text(title).font(.subheadline.weight(.semibold)).lineLimit(3)
                        }
                    }.shadow(radius: 4)
                    Spacer(minLength: 0)
                }.padding(.leading, 14).padding(.trailing, 56)
            }
            .padding(.bottom, bottomPadding + 18)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ShortProgress:View {
    @Environment(\.scenePhase) private var phase
    @Environment(Playback.self) private var p
    @AppStorage("progressRGB") private var progressRGB = Palette.red
    var body:some View {
        let duration = max(0,p.duration)
        // The existing playback clock re-evaluates the resource policy once a second.
        let elapsed = p.elapsed
        TimelineView(.animation(minimumInterval:ResourcePolicy.shared.progressInterval(duration:duration,speed:p.speed),
                                paused:phase != .active || !p.playing || p.buffering || p.seekTarget != nil || duration <= 0)) { _ in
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
