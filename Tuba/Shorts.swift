import SwiftUI
import AVFoundation

struct ShortSession: Identifiable {
    let id = UUID()
    let clips: [Clip]
    let initial: String
    var start: Double = 0
}

private struct ShortSurface: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = .black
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
    @State private var index: Int
    @State private var discussion: Clip?
    @State private var webClip: Clip?
    @State private var fill = true
    @State private var started = false
    @AppStorage("progressRGB") private var progressRGB = Palette.red
    @Environment(Playback.self) private var p
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(session: ShortSession) {
        self.session = session
        _index = State(initialValue:session.clips.firstIndex { $0.id == session.initial } ?? 0)
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if session.clips.indices.contains(index) {
                let clip = session.clips[index]
                // One clipped layer spans the entire display. No neighboring player
                // or poster is rendered, including during bounce and rotation.
                ShortSurface(player:p.player,fill:fill)
                    .ignoresSafeArea()
                    .overlay {
                        if p.loading || p.current?.id != clip.id {
                            Color.black.ignoresSafeArea()
                            ProgressView().tint(.white)
                        } else if p.error == nil && !p.playing {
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
                    .accessibilityLabel(p.playing ? "Pause Short" : "Play Short")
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
                VStack(spacing:16) {
                    HStack {
                        Button(fill ? "Fit video" : "Fill screen", systemImage:fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { fill.toggle() }
                        Spacer()
                        Button("Close Shorts",systemImage:"xmark") { dismiss() }
                    }
                    Spacer()
                    HStack(alignment:.bottom,spacing:16) {
                        VStack(alignment:.leading,spacing:8) {
                            let current = p.current?.id == clip.id ? (p.current ?? clip) : clip
                            if !current.channel.isEmpty { Text(current.channel).font(.headline).lineLimit(1) }
                            if !current.channelID.isEmpty { ChannelButton(clip:current).id(current.channelID).controlSize(.small) }
                            if !current.ageLabel.isEmpty { Text(current.ageLabel).font(.caption).foregroundStyle(.white.opacity(0.85)) }
                            Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(3)
                                .accessibilityIdentifier("short-title")
                        }.shadow(radius:4)
                        Spacer(minLength:0)
                        VStack(spacing:16) {
                            RatingButton(clip:clip) { liked in
                                Label(liked ? "Unlike" : "Like",systemImage:liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            }.id(clip.id)
                            Button("Comments",systemImage:"bubble.left") { discussion = clip }
                            SaveButton(clip:clip)
                            ShareLink(item:clip.link)
                        }
                    }
                    if p.duration > 0 {
                        ProgressView(value:min(1,max(0,p.elapsed/p.duration))).tint(Palette.color(progressRGB))
                    }
                }.labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding(.horizontal).padding(.vertical,6)
            }
        }
        .foregroundStyle(.white).preferredColorScheme(.dark).statusBarHidden(true)
        .onAppear {
            guard !started, session.clips.indices.contains(index) else { return }
            started = true
            p.inShorts = true
            p.play(session.clips[index],at:session.start,show:false)
        }
        .sheet(item:$discussion) { item in CommentsView(clip:item,source:p.related) }
        .sheet(item:$webClip) { clip in WebSheet(clip:clip,seconds:0) }
    }
    private func advance(_ delta:Int) {
        let next = index + delta
        guard session.clips.indices.contains(next) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration:0.15)) { index = next }
        p.play(session.clips[next],at:0,show:false)
    }
}
