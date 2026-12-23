import SwiftUI
import AVKit

@main
struct TubaApp: App {
    @AppStorage("accentRGB") private var accent = Palette.red
    @State private var account:YouTubeAccount
    @State private var spotify:SpotifyAccount
    @State private var player: Playback
    @Environment(\.scenePhase) private var scene
    static let testing = ProcessInfo.processInfo.arguments.contains("-fixture") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    init() {
        let account = YouTubeAccount()
        _account = State(initialValue:account)
        _spotify = State(initialValue:SpotifyAccount(ephemeral: Self.testing))
        let library = Library(ephemeral: Self.testing)
        #if DEBUG && targetEnvironment(simulator)
        if Self.testing && ProcessInfo.processInfo.arguments.contains("-history") {
            UserDefaults.standard.set(true,forKey:"showContinue")
            library.data.remember(Clip(id:"fixture",title:"Resume me"),at:15,duration:90)
        }
        #endif
        _player = State(initialValue: Playback(library:library,account:account))
    }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                .environment(player.library)
                .environment(account)
                .environment(spotify)
                .tint(Palette.color(accent))
                .task(id:account.sessionID) {
                    if account.connected && account.channel == nil && !account.busy { await account.refresh() }
                }
                .onChange(of: player.library.privateMode) { _, paused in
                    if paused { account.homeSession.stopReading() }
                    player.historyModeChanged()
                }
                .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    Task { await ArtworkCache.shared.trim() }
                }
                .onChange(of:scene) { _,phase in
                    if phase == .active {
                        account.refreshClientID()
                        spotify.refreshClientID()
                        account.scheduleHistoryRestore()
                    } else {
                        player.endBoost()
                        player.savePosition()
                        player.library.flush()
                        Task { await player.library.flow.flush() }
                    }
                }
        }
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
    @Environment(Library.self) var library
    @AppStorage("hideShorts") private var hideShorts = false
    @AppStorage("theme") private var theme = "Dark"
    @State private var tab = 0
    @State private var homePath = NavigationPath()
    @State private var showHeader = true
    @State private var homeReturn = 0
    @State private var search = false
    @State private var notifications = false
    @State private var returnToShortsGallery = false
    @State private var skipDirectShorts = false
    @AppStorage("directShorts") private var directShorts = false
    @State private var settings = false
    var body: some View {
        @Bindable var p = p
        TabView(selection: Binding(get:{ tab },set:{ selected in
            if selected == 0 && tab == 0 {
                search = false
                homePath = NavigationPath()
                showHeader = true
                homeReturn += 1
            }
            tab = selected
        })) {
            Tab("Home", systemImage: "house.fill", value: 0) {
                NavigationStack(path:$homePath) {
                    Browsing(feed:.home,homeReturn:homeReturn,headerVisibility:{ visible in
                        if visible != showHeader { withAnimation(.easeOut(duration:0.18)) { showHeader = visible } }
                    },allowPreviews:tab == 0 && !search && !notifications && !settings && homePath.isEmpty && p.shortSession == nil)
                        .toolbar(.hidden,for:.navigationBar)
                        .navigationDestination(isPresented:$search) { SearchView() }
                        .navigationDestination(for:ExploreDestination.self) { destination in
                            Group {
                                if destination.feed == ExploreCategory.music.feed { MusicFeed() }
                                else { Browsing(feed:destination.feed).navigationTitle(destination.title) }
                            }.toolbar(.visible,for:.navigationBar)
                        }
                        // Overlay keeps the scroll view's safe area fixed as the header hides.
                        .overlay(alignment:.top) {
                            if showHeader {
                                HStack(spacing:10) {
                                    Spacer()
                                    Button { notifications = true } label: {
                                        ZStack(alignment:.topTrailing) {
                                            homeIcon("Notifications",symbol:"bell")
                                            if library.notifications.unreadCount > 0 {
                                                Circle().fill(.red).frame(width:8,height:8).offset(x:-9,y:9)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                    }
                                    .accessibilityIdentifier("home-notifications")
                                    Button { search = true } label: { homeIcon("Search",symbol:"magnifyingglass") }
                                    Button { settings = true } label: { homeIcon("Settings",symbol:"gearshape") }
                                }.buttonStyle(.plain)
                                .frame(height:56).padding(.horizontal)
                                .transition(.move(edge:.top).combined(with:.opacity))
                            }
                        }
                }.modifier(LegacyMiniPlayerInset())
            }
            if !hideShorts {
                Tab("Shorts", systemImage: "rectangle.portrait.on.rectangle.portrait.fill", value: 1) {
                    NavigationStack { Browsing(feed:.shorts,autoPlayShorts:directShorts && tab == 1 && !skipDirectShorts).navigationTitle("Shorts") }.modifier(LegacyMiniPlayerInset())
                }
            }
            Tab("Music", systemImage: "music.note", value: 2) {
                NavigationStack { MusicFeed() }.modifier(LegacyMiniPlayerInset())
            }
            Tab("Library", systemImage: "square.stack.fill", value: 3) {
                NavigationStack { LibraryView(settings: $settings) }.modifier(LegacyMiniPlayerInset())
            }
        }
        .phoneRotation(p)
        .tabBarMinimizeBehavior(tab == 0 ? .never : .onScrollDown)
        .modifier(PlayerAccessory())
        .fullScreenCover(item:$p.shortSession,onDismiss:{
            if p.inShorts {
                p.close()
                p.inShorts = false
                search = false
                homePath = NavigationPath()
                showHeader = true
                tab = returnToShortsGallery && !hideShorts ? 1 : 0
            }
            returnToShortsGallery = false
        }) { session in
            ShortsPlayer(session:session) {
                returnToShortsGallery = true
                skipDirectShorts = true
            }
        }
        .sheet(isPresented: $notifications) { NotificationsView() }
        .sheet(isPresented: $settings) { Preferences() }
        .fullScreenCover(isPresented: $p.expanded) { WatchView() }
        .preferredColorScheme(theme == "Dark" || theme == "OLED Black" ? .dark : theme == "Light" ? .light : nil)
        .onChange(of: hideShorts) { _, hidden in if hidden && tab == 1 { tab = 0 } }
        .onChange(of:tab) { old,new in if old == 1 && new != 1 { skipDirectShorts = false } }
    }
    private func homeIcon(_ title:String,symbol:String) -> some View {
        Label(title,systemImage:symbol).labelStyle(.iconOnly).font(.title3.weight(.semibold))
            .frame(width:44,height:44).contentShape(Rectangle())
    }
}

private struct PlayerAccessory: ViewModifier {
    @Environment(Playback.self) private var player

    func body(content: Content) -> some View {
        if #available(iOS 26.2, *) {
            // Returning EmptyView alone still leaves a glass capsule on iOS.
            content.tabViewBottomAccessory(isEnabled: player.current != nil) {
                if let clip = player.current { MiniPlayer(clip: clip).environment(player) }
            }
        } else {
            content
        }
    }
}

// Earlier versions lack the explicit visibility switch. Reserve space inside
// the active tab only while a player exists, keeping navigation state intact.
private struct LegacyMiniPlayerInset: ViewModifier {
    @Environment(Playback.self) private var player

    func body(content: Content) -> some View {
        if #available(iOS 26.2, *) {
            content
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if let clip = player.current {
                    MiniPlayer(clip: clip)
                        .frame(minHeight: 52)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }
            }
        }
    }
}

struct MiniPlayer: View {
    let clip: Clip
    @Environment(Playback.self) var p
    @Environment(\.tabViewBottomAccessoryPlacement) var placement
    var body: some View {
        HStack(spacing: 12) {
            Button { p.expanded = true } label: {
                HStack {
                    Poster(clip: clip).frame(width: 55, height: 34).clipShape(.rect(cornerRadius: 7))
                    VStack(alignment: .leading) {
                        Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if placement != .inline {
                            Text(p.error != nil ? "Playback unavailable" : p.buffering ? "Buffering…" : clip.channel)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            if p.loading { ProgressView() }
            else if p.error != nil {
                Button("Retry", systemImage: "arrow.clockwise") { p.play(clip, at: p.elapsed) }
            } else {
                Button(p.wantsPlayback ? "Pause" : "Play",systemImage:p.wantsPlayback ? "pause.fill" : "play.fill") { p.toggle() }
            }
            if placement != .inline && p.nextClip != nil {
                Button("Next", systemImage: "forward.end.fill") { p.next() }
            }
            Button("Close player", systemImage: "xmark") { p.close() }
        }.labelStyle(.iconOnly).buttonStyle(.plain).padding(.horizontal, 14)
    }
}

extension View {
    func phoneRotation(_ playback:Playback) -> some View {
        onGeometryChange(for:Bool.self) { proxy in
            proxy.size.width > proxy.size.height
        } action: { horizontal in
            if UIDevice.current.userInterfaceIdiom == .phone { playback.rotate(toLandscape:horizontal) }
        }
    }
}
