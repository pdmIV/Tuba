import SwiftUI
import AVKit
import MetricKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    private static var isPortraitLocked = false

    private static var defaultOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    static var orientationLock: UIInterfaceOrientationMask {
        isPortraitLocked ? .portrait : defaultOrientations
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }

    static func setPortraitLock(_ locked: Bool) {
        guard isPortraitLocked != locked else { return }
        isPortraitLocked = locked
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            if locked {
                windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}

@main
struct TubaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("accentRGB") private var accent = Palette.red
    @State private var account:YouTubeAccount
    @State private var spotify:SpotifyAccount
    @State private var player: Playback
    @State private var cloud: CloudSyncCoordinator
    @State private var cloudHost: AppCloudHost
    @Environment(\.scenePhase) private var scene
    static let testing = ProcessInfo.processInfo.arguments.contains("-fixture") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    init() {
        if !Self.testing { _ = MXMetricManager.shared }
        let account = YouTubeAccount()
        _account = State(initialValue:account)
        let spotify = SpotifyAccount(ephemeral: Self.testing)
        _spotify = State(initialValue:spotify)
        let library = Library(ephemeral: Self.testing)
        #if DEBUG && targetEnvironment(simulator)
        if Self.testing && ProcessInfo.processInfo.arguments.contains("-history") {
            UserDefaults.standard.set(true,forKey:"showContinue")
            library.data.remember(Clip(id:"fixture",title:"Resume me"),at:15,duration:90)
        }
        #endif
        let playback = Playback(library:library,account:account)
        _player = State(initialValue: playback)

        let cloud = CloudSyncCoordinator(ephemeral: Self.testing)
        let host = AppCloudHost(account: account, spotify: spotify, library: library, player: playback)
        cloud.attach(host: host)

        account.onAccountChanged = { [weak cloud] in cloud?.refreshAccountBinding() }
        spotify.onCredentialChanged = { [weak cloud] in cloud?.markDirty(.credentials) }
        library.onLibraryChanged = { [weak cloud] in cloud?.markDirty(.library) }
        library.onHistoryChanged = { [weak cloud] in cloud?.markDirty(.history) }
        library.onHistoryCleared = { [weak cloud] in cloud?.recordHistoryCleared() }
        library.flow.onCloudEvent = { [weak cloud] event in cloud?.recordFlowEvent(event) }
        library.flow.onCloudMutation = { [weak cloud] in cloud?.markDirty(.flowNeuro) }
        library.flow.onCloudReset = { [weak cloud] in cloud?.recordHistoryCleared() }
        library.homeQuality.onImpression = { [weak cloud] in
            // Protect local-only impressions from a stale in-flight snapshot.
            if let cloud, cloud.busy, cloud.preferences.syncFlowNeuro { cloud.markDirty(.flowNeuro) }
        }
        library.homeQuality.onChange = { [weak cloud] in cloud?.markDirty(.flowNeuro) }
        library.transcriptInsights.onCredentialsChanged = { [weak cloud] in cloud?.markDirty(.credentials) }

        _cloud = State(initialValue: cloud)
        _cloudHost = State(initialValue: host)
    }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                .environment(player.library)
                .environment(account)
                .environment(spotify)
                .environment(cloud)
                .tint(Palette.color(accent))
                .task { await player.library.notifications.loadArchive() }
                .task(id:account.sessionID) {
                    if account.connected && account.channel == nil && !account.busy { await account.refresh() }
                    cloud.refreshAccountBinding()
                    if scene == .active {
                        account.homeSession.syncHistoryIfNeeded(into: player.library, channel: account.channel?.id)
                        spotify.syncIfNeeded(into: player.library.flow, privateMode: player.library.privateMode)
                    }
                }
                .onChange(of:account.sessionID) { _,_ in
                    player.discussion.invalidateIfNeeded(account:account,privateMode:player.library.privateMode)
                }
                .onChange(of: account.channel?.id) { _, channelID in
                    cloud.refreshAccountBinding()
                    if scene == .active {
                        account.homeSession.syncHistoryIfNeeded(into: player.library, channel: channelID)
                    }
                }
                .onChange(of: player.library.privateMode) { _, paused in
                    player.discussion.invalidateIfNeeded(account:account,privateMode:paused)
                    if paused {
                        account.homeSession.stopReading(cancelReports: true)
                        spotify.stopAutoSync()
                    }
                    player.historyModeChanged()
                    if !paused && scene == .active {
                        spotify.syncIfNeeded(into: player.library.flow, privateMode: false)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    account.homeSession.stopReading(cancelReports: true)
                    DiscussionBuffer.clearRecent(memoryWarning:true)
                    Task { await ArtworkCache.shared.trim() }
                }
                .onChange(of:scene) { _,phase in
                    if phase == .background { player.enteredBackground() }
                    if phase == .active {
                        player.returnedToForeground()
                        account.refreshClientID()
                        spotify.refreshClientID()
                        account.scheduleHistoryRestore()
                        account.homeSession.syncHistoryIfNeeded(into: player.library, channel: account.channel?.id)
                        spotify.syncIfNeeded(into: player.library.flow, privateMode: player.library.privateMode)
                        cloud.handleForeground()
                    } else {
                        account.homeSession.stopReading()
                        spotify.stopAutoSync()
                        player.endBoost()
                        player.savePosition()
                        player.library.flush()
                        player.library.homeQuality.flush()
                        Task { await player.library.flow.flush() }
                        cloud.flushPendingIfPossible()
                    }
                }
        }
    }
}

@MainActor
private final class AppCloudHost: CloudSyncHost {
    private unowned let account: YouTubeAccount
    private unowned let spotify: SpotifyAccount
    private unowned let library: Library
    private unowned let player: Playback

    init(account: YouTubeAccount, spotify: SpotifyAccount, library: Library, player: Playback) {
        self.account = account
        self.spotify = spotify
        self.library = library
        self.player = player
    }

    var currentAccountID: String? { account.channel?.id }
    var isAccountConnected: Bool { account.connected }
    var hasDriveScope: Bool { account.hasDriveScope }
    var isPrivateMode: Bool { library.privateMode }
    var googleClientID: String { account.client }

    func driveAccessToken() async throws -> String {
        try await account.driveAccessToken()
    }

    func notifyDriveScopeRevoked() {
        account.markDriveScopeRevoked()
    }

    func snapshotLibrary() -> LibraryData {
        library.data
    }

    func applyLibrary(_ data: LibraryData) {
        library.applyCloudLibrary(data)
    }

    func snapshotFlow() -> FlowState {
        library.flow.state
    }

    func applyFlow(_ state: FlowState) {
        library.flow.applyCloudState(state)
    }

    func awaitPendingFlow() async {
        await library.flow.drain()
    }

    func snapshotHomeQuality() -> HomeQualityState {
        library.homeQuality.state
    }

    func applyHomeQuality(_ state: HomeQualityState) {
        library.homeQuality.replaceState(state)
    }

    func readSpotifyClientID() -> String? {
        spotify.client.isEmpty ? nil : spotify.client
    }

    func applySpotifyClientID(_ clientID: String) {
        spotify.setClientIDFromCloud(clientID)
    }

    func readSpotifyOAuth() -> CloudSpotifyOAuthRecord? {
        spotify.exportPortableCredential()
    }

    func applySpotifyOAuth(_ record: CloudSpotifyOAuthRecord) {
        spotify.applyPortableCredential(record)
    }

    func readAPIKeys() -> [String: String] {
        library.transcriptInsights.allStoredKeys()
    }

    func applyAPIKey(_ value: String?, for account: String) {
        library.transcriptInsights.applyCloudAPIKey(value, for: account)
    }

    func refreshPreferencesObservers() {
        player.autoplay = UserDefaults.standard.bool(forKey: "autoplay")
        player.skipSponsors = UserDefaults.standard.bool(forKey: "sponsors")
        player.preferredLanguage = PreferredLanguage.stored()
        if let raw = UserDefaults.standard.string(forKey: "transcriptProvider"),
           let provider = TranscriptProvider(rawValue: raw) {
            library.transcriptInsights.provider = provider
        }
        if let dict = UserDefaults.standard.dictionary(forKey: "transcriptEndpoint"),
           let address = dict["address"] as? String,
           let model = dict["model"] as? String,
           let endpoint = try? TranscriptEndpoint(address: address, model: model) {
            try? library.transcriptInsights.saveEndpoint(endpoint)
        }
        library.notifications.reloadFromDefaults()
    }
}

enum TubaHaptic:String {
    case buttons = "haptics.buttons"
    case scrolling = "haptics.scrolling"
    case swipes = "haptics.swipes"
    case chapters = "haptics.chapters"

    static let strengthKey = "haptics.strength"
    static let defaultStrength = 0.7
    @MainActor private static let light = UIImpactFeedbackGenerator(style:.light)
    @MainActor private static let medium = UIImpactFeedbackGenerator(style:.medium)
    @MainActor private static let heavy = UIImpactFeedbackGenerator(style:.heavy)

    @MainActor func play() {
        let settings = UserDefaults.standard
        guard settings.bool(forKey:rawValue) else { return }
        let strength = settings.object(forKey:Self.strengthKey) as? Double ?? Self.defaultStrength
        Self.preview(strength,scale:self == .scrolling ? 0.7 : 1)
    }

    @MainActor static func preview(_ strength:Double,scale:Double = 1) {
        let intensity = min(1,max(0.2,strength*scale))
        let generator = intensity < 0.45 ? light : (intensity < 0.8 ? medium : heavy)
        generator.impactOccurred(intensity:CGFloat(intensity))
        generator.prepare()
    }
}

struct SaveButton: View {
    @Environment(Library.self) var library
    let clip: Clip
    var body: some View {
        let saved = library.savedIDs.contains(clip.id)
        Button { TubaHaptic.buttons.play(); library.toggle(clip, in: \.saved) } label: {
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
    @AppStorage("backgroundRGB") private var backgroundRGB = Palette.unset
    @State private var tab = 0
    @State private var corner = PlayerCorner()
    @State private var homePath = NavigationPath()
    @State private var showHeader = true
    @State private var awaitingHome = !TubaApp.testing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func finishLaunch() {
        guard awaitingHome else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration:0.22)) { awaitingHome = false }
    }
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
            TubaHaptic.buttons.play()
            if selected == 0 && (tab == 0 || search) {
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
                        if visible != showHeader { showHeader = visible }
                    },homeReady:finishLaunch,allowPreviews:tab == 0 && !search && !notifications && !settings && homePath.isEmpty && p.shortSession == nil)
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
                            HStack(spacing:10) {
                                Spacer()
                                Button { TubaHaptic.buttons.play(); notifications = true } label: {
                                    ZStack(alignment:.topTrailing) {
                                        homeIcon("Notifications",symbol:"bell")
                                        if library.notifications.unreadCount > 0 {
                                            Circle().fill(.red).frame(width:8,height:8).offset(x:-9,y:9)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }
                                .accessibilityIdentifier("home-notifications")
                                Button { TubaHaptic.buttons.play(); search = true } label: { homeIcon("Search",symbol:"magnifyingglass") }
                                Button { TubaHaptic.buttons.play(); settings = true } label: { homeIcon("Settings",symbol:"gearshape") }
                            }.buttonStyle(.plain)
                            .frame(height:56).padding(.horizontal)
                            .offset(y:showHeader ? 0 : -56)
                            .opacity(showHeader ? 1 : 0)
                            .allowsHitTesting(showHeader)
                            .accessibilityHidden(!showHeader)
                            .animation(.easeOut(duration:0.18),value:showHeader)
                        }
                }.modifier(MiniPlayerLayout(corner:$corner,selected:tab == 0))
            }
            if !hideShorts {
                Tab("Shorts", systemImage: "rectangle.portrait.on.rectangle.portrait.fill", value: 1) {
                    NavigationStack { Browsing(feed:.shorts,autoPlayShorts:directShorts && tab == 1 && !skipDirectShorts).navigationTitle("Shorts") }.modifier(MiniPlayerLayout(corner:$corner,selected:tab == 1))
                }
            }
            Tab("Music", systemImage: "music.note", value: 2) {
                NavigationStack { MusicFeed() }.modifier(MiniPlayerLayout(corner:$corner,selected:tab == 2))
            }
            Tab("Library", systemImage: "square.stack.fill", value: 3) {
                NavigationStack { LibraryView(settings: $settings) }.modifier(MiniPlayerLayout(corner:$corner,selected:tab == 3))
            }
        }
        .accessibilityHidden(awaitingHome)
        .overlay {
            if awaitingHome {
                LaunchMarkView()
                    .transition(.opacity)
                    .task {
                        // Always let the viewer navigate away from a slow or offline feed.
                        do { try await Task.sleep(for:.seconds(6)) } catch { return }
                        finishLaunch()
                    }
            }
        }
        .phoneRotation(p)
        .tabBarMinimizeBehavior(tab <= 1 ? .never : .onScrollDown)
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
        .preferredColorScheme(Palette.preferredScheme(theme: theme, backgroundRGB: backgroundRGB))
        .onChange(of: hideShorts) { _, hidden in if hidden && tab == 1 { tab = 0 } }
        .onChange(of:tab) { old,new in if old == 1 && new != 1 { skipDirectShorts = false } }
        .onChange(of:lockPortrait,initial:true) { _,locked in
            AppDelegate.setPortraitLock(locked)
        }
    }
    private var lockPortrait:Bool {
        p.shortSession != nil || (p.expanded ? p.current?.short == true : UIDevice.current.userInterfaceIdiom == .phone)
    }
    private func homeIcon(_ title:String,symbol:String) -> some View {
        Label(title,systemImage:symbol).labelStyle(.iconOnly).font(.title3.weight(.semibold))
            .frame(width:44,height:44).contentShape(Rectangle())
    }
}

struct PlayerCorner: Equatable {
    var right = true
    var bottom = true

    func center(in bounds:CGRect,size:CGSize,translation:CGSize = .zero) -> CGPoint {
        func coordinate(_ origin:CGFloat,_ length:CGFloat,_ extent:CGFloat,_ far:Bool,_ delta:CGFloat) -> CGFloat {
            let inset = min(length / 2,extent / 2 + 10)
            return origin + min(length - inset,max(inset,(far ? length - inset : inset) + delta))
        }
        return CGPoint(x:coordinate(bounds.minX,bounds.width,size.width,right,translation.width),
                       y:coordinate(bounds.minY,bounds.height,size.height,bottom,translation.height))
    }
}

private struct PlayerControlStyle: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.frame(width:44,height:44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct MiniPlayerLayout: ViewModifier {
    @Binding var corner:PlayerCorner
    let selected:Bool
    @AppStorage("classicMiniPlayer") private var classic = false
    @Environment(Playback.self) private var p

    func body(content:Content) -> some View {
        let visible = selected && !p.expanded && !p.inShorts && p.shortSession == nil && !p.picture.active
        ZStack {
            content.safeAreaInset(edge:.bottom,spacing:0) {
                if visible,classic,let clip = p.current {
                    ClassicMiniPlayer(clip:clip)
                        .frame(minHeight:52)
                        .glassEffect(.regular,in:Capsule())
                        .padding(.horizontal,16)
                        .padding(.bottom,6)
                }
            }
            if visible,!classic,let clip = p.current {
                FloatingPlayer(corner:$corner,clip:clip)
            }
        }
    }
}

private struct ClassicMiniPlayer: View {
    let clip: Clip
    @Environment(Playback.self) var p
    var body: some View {
        HStack(spacing: 12) {
            Button { TubaHaptic.buttons.play(); p.expanded = true } label: {
                HStack {
                    Poster(clip: clip,size:.compact).frame(width: 55, height: 34).clipShape(.rect(cornerRadius: 7))
                    VStack(alignment: .leading) {
                        Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(p.error != nil ? "Playback unavailable" : p.buffering ? "Buffering…" : clip.channel)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .accessibilityLabel("Expand player")
            .accessibilityValue(clip.title)
            .accessibilityIdentifier("classic-mini-player")
            if p.loading { ProgressView() }
            else if p.error != nil {
                Button("Retry", systemImage: "arrow.clockwise") { p.play(clip, at: p.elapsed) }
            } else {
                Button(p.wantsPlayback ? "Pause" : "Play",systemImage:p.wantsPlayback ? "pause.fill" : "play.fill") { TubaHaptic.buttons.play(); p.toggle() }
            }
            if p.nextClip != nil {
                Button("Next", systemImage: "forward.end.fill") { TubaHaptic.buttons.play(); p.next() }
            }
            Button("Close player", systemImage: "xmark") { TubaHaptic.buttons.play(); p.close() }
        }.labelStyle(.iconOnly).buttonStyle(.plain).padding(.horizontal, 14)
    }
}

private struct FloatingPlayer: View {
    @Binding var corner:PlayerCorner
    let clip:Clip
    @Environment(Playback.self) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag = CGSize.zero

    var body:some View {
        // As a sibling of the navigation stack this reader gets the tab's
        // usable area. Applying the tab bar inset again leaves an extra gap.
        GeometryReader { proxy in
            let bounds = CGRect(origin:.zero,size:proxy.size)
            let width = min(300,max(154,bounds.width * 0.48),max(0,bounds.width - 20))
            let size = CGSize(width:width,height:width * 9 / 16)
            tile(clip,bounds:bounds,size:size)
                .frame(width:size.width,height:size.height)
                .clipShape(.rect(cornerRadius:12))
                .shadow(color:.black.opacity(0.35),radius:9,y:3)
                .contentShape(Rectangle())
                .position(corner.center(in:bounds,size:size,translation:drag))
                .animation(reduceMotion ? nil : .snappy(duration:0.25),value:drag == .zero)
        }
    }

    private func expand() {
        TubaHaptic.buttons.play()
        p.expanded = true
    }

    private func tile(_ clip:Clip,bounds:CGRect,size:CGSize) -> some View {
        let move = DragGesture(minimumDistance:6,coordinateSpace:.global)
            .updating($drag) { value,state,_ in state = value.translation }
            .onEnded { value in
                let point = corner.center(in:bounds,size:size,translation:value.predictedEndTranslation)
                let next = PlayerCorner(right:point.x >= bounds.midX,bottom:point.y >= bounds.midY)
                if next != corner { TubaHaptic.swipes.play() }
                corner = next
            }

        return ZStack(alignment:.top) {
            ZStack {
                Color.black
                if p.audioOnly || p.error != nil {
                    Poster(clip:clip,size:.compact)
                } else {
                    VideoSurface(player:p.player).allowsHitTesting(false)
                }
                LinearGradient(colors:[.black.opacity(0.55),.clear],startPoint:.top,endPoint:.center)
                if p.loading || p.buffering { ProgressView().tint(.white) }
            }.contentShape(Rectangle())
            // Once a drag wins, releasing it cannot also activate the video.
            .gesture(move.exclusively(before:TapGesture().onEnded { _ in expand() }))
            .accessibilityElement(children:.ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Expand player")
            .accessibilityValue(clip.title)
            .accessibilityAction { expand() }
            HStack {
                if p.error != nil {
                    Button("Retry",systemImage:"arrow.clockwise") { p.play(clip,at:p.elapsed) }
                        .highPriorityGesture(move)
                } else {
                    Button(p.wantsPlayback ? "Pause" : "Play",systemImage:p.wantsPlayback ? "pause.fill" : "play.fill") {
                        TubaHaptic.buttons.play()
                        p.toggle()
                    }
                    .highPriorityGesture(move)
                    .contextMenu {
                        if p.nextClip != nil { Button("Next",systemImage:"forward.end.fill") { p.next() } }
                    }
                }
                Spacer()
                Button("Close player",systemImage:"xmark") { TubaHaptic.buttons.play(); p.close() }
                    .highPriorityGesture(move)
            }.labelStyle(.iconOnly).font(.title3.bold()).buttonStyle(PlayerControlStyle()).shadow(radius:3)
        }.buttonStyle(.plain).foregroundStyle(.white)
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
