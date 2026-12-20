import SwiftUI
import AVKit

@main
struct TubaApp: App {
    @State private var player: Playback
    @Environment(\.scenePhase) private var scene
    static let testing = ProcessInfo.processInfo.arguments.contains("-fixture") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    init() {
        let library = Library(ephemeral: Self.testing)
        _player = State(initialValue: Playback(library: library))
    }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                .environment(player.library)
                .tint(.red)
                .onChange(of: scene) { _, phase in if phase != .active { player.savePosition() } }
        }
    }
}

struct Cinema: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.updatesNowPlayingInfoCenter = false
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = false
        vc.allowsVideoFrameAnalysis = false
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}

struct SaveButton: View {
    @Environment(Library.self) var library
    let clip: Clip
    var body: some View {
        let saved = library.data.saved.contains { $0.id == clip.id }
        Button { library.toggle(clip, in: \.saved) } label: {
            Label(saved ? "Saved" : "Watch Later", systemImage: saved ? "bookmark.fill" : "bookmark")
        }
        .accessibilityIdentifier((saved ? "saved-" : "save-") + clip.id)
    }
}

struct RootView: View {
    @Environment(Playback.self) var p
    @State private var link = ""
    var body: some View {
        NavigationStack {
            VStack {
                if TubaApp.testing { SaveButton(clip: Clip(id:"fixture", title:"Sample")) }
                TextField("YouTube link", text: $link)
                Button("Play") { if let url = VideoLink(link) { p.play(url.clip, at: url.time) } }
                Button("Test playback") { p.play(.sample) }
                if let clip = p.current {
                    Cinema(player: p.player).aspectRatio(16/9, contentMode: .fit)
                    Text(clip.title)
                    if let error = p.error { Text(error) }
                    SaveButton(clip: clip)
                }
            }.padding().navigationTitle("Tuba")
        }
    }
}
