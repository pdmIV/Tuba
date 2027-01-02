import SwiftUI
import ImageIO
@preconcurrency import AVFoundation

struct WatchPlayer: View {
    @Environment(Playback.self) private var p
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    let clip: Clip
    @Binding var expanded: Bool
    @Binding var web: Bool
    let controlInsets: EdgeInsets
    var showLiveChatOverlay: Binding<Bool>? = nil
    @State private var frames = ScrubFrames()
    @State private var fillVideo = false
    @State private var visible = true
    @State private var options = false
    @State private var seeking = false
    @State private var timer = 0
    @State private var pull:CGFloat = 0
    @State private var captions: AVMediaSelectionGroup?
    @State private var selected: AVMediaSelectionOption?

    private func reveal() {
        visible = true
        timer += 1
    }
    private func minimize() {
        p.endBoost()
        p.minimize()
    }
    private func resize() {
        reveal()
        withAnimation(reduceMotion ? nil : .easeInOut(duration:0.23)) { expanded.toggle() }
    }
    private var canHide: Bool {
        visible && p.playing && !p.loading && !p.buffering && !p.seekFailed && !options && !seeking && !voiceOver &&
            !p.picture.active && p.error == nil && scene == .active
    }

    var body: some View {
        ZStack {
            Cinema(playback:p,fill:expanded && fillVideo,toggleControls:{
                if visible && !voiceOver { visible = false } else { reveal() }
            }, minimize:minimize,drag:{ distance,reset in
                if reset {
                    withAnimation(reduceMotion ? nil : .smooth(duration:0.2)) { pull = 0 }
                } else { pull = distance }
            })
            .accessibilityHidden(true)
            if p.audioOnly && p.error == nil && !p.loading {
                Poster(clip:clip).opacity(0.5).allowsHitTesting(false)
                Label("Audio only",systemImage:"headphones")
                    .font(.caption.bold()).padding(7).background(.black.opacity(0.6),in:Capsule())
                    .frame(maxHeight:.infinity,alignment:.top).padding(.top,48 + controlInsets.top).allowsHitTesting(false)
            }
            if let message = p.error {
                failure(message)
            } else if p.loading {
                Poster(clip:clip).opacity(0.55).allowsHitTesting(false)
                if p.audioOnly {
                    VStack(spacing:10) {
                        ProgressView().tint(.white)
                        Button("Return to video") { p.toggleAudioOnly() }.buttonStyle(.glass)
                    }
                } else {
                    ProgressView().tint(.white).allowsHitTesting(false)
                }
            } else if p.picture.active {
                Button("Return to video",systemImage:"pip.exit") { TubaHaptic.buttons.play(); p.picture.stop() }.buttonStyle(.glass)
            }
            if visible || voiceOver || p.error != nil || p.loading || p.buffering || p.picture.active {
                controls.transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .background(.black)
        .clipShape(.rect(cornerRadius:min(18,pull * 0.18)))
        .scaleEffect(reduceMotion ? 1 : 1 - min(0.32,pull / 520),anchor:.top)
        .offset(y:reduceMotion ? 0 : pull)
        .onChange(of:p.playing) { _,_ in reveal() }
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            guard expanded,!p.loading,!p.audioOnly,!p.picture.active,p.error == nil else { return }
            let fill = WatchLayout.fillAfterPinch(value.magnification,wasFilled:fillVideo)
            guard fill != fillVideo else { return }
            fillVideo = fill
            TubaHaptic.swipes.play()
        })
        .onGeometryChange(for:Bool.self) { $0.size.width > $0.size.height } action: { _ in
            fillVideo = false
        }
        .onChange(of:expanded) { _,_ in fillVideo = false; pull = 0 }
        .onChange(of:p.picture.active) { _,active in if active { fillVideo = false } }
        .onChange(of:clip.id) { _,_ in fillVideo = false; pull = 0; reveal() }
        .onChange(of:scene) { _,phase in pull = 0; if phase == .active { reveal() } }
        .task(id:canHide ? timer : nil) {
            guard canHide else { return }
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { visible = false }
        }
        .task(id:PreviewKey(id:clip.id,ready:(p.startupComplete || !p.wantsPlayback) && !p.loading && p.duration > 0 && !p.isLive,
                             sheets:p.previewSheets,source:p.previewVideo)) {
            guard !p.audioOnly,p.startupComplete || !p.wantsPlayback,!p.loading,p.duration > 0,!p.isLive,let item = p.player.currentItem else {
                frames.stop()
                return
            }
            await frames.prepare(asset:item.asset,sheets:p.previewSheets,duration:p.duration,
                                 position:p.elapsed,progressive:p.previewVideo)
        }
        .onDisappear { frames.stop() }
        .task(id:p.loading) {
            captions = nil
            selected = nil
            guard !p.loading, let item = p.player.currentItem,
                  let group = try? await item.asset.loadMediaSelectionGroup(for:.legible),
                  !group.options.isEmpty, !Task.isCancelled, item === p.player.currentItem else { return }
            captions = group
            selected = item.currentMediaSelection.selectedMediaOption(in:group)
        }
        .sheet(isPresented:$options) {
            PlayerSettings(captions:captions,selected:$selected)
        }
    }

    private struct PreviewKey:Equatable {
        let id:String
        let ready:Bool
        let sheets:[ScrubSheet]
        let source:URL?
    }

    private var controls: some View {
        ZStack {
            if p.error == nil && !p.loading && !p.picture.active {
                LinearGradient(colors:[.black.opacity(0.65),.clear,.black.opacity(0.7)],
                               startPoint:.top,endPoint:.bottom).allowsHitTesting(false)
                Button { TubaHaptic.buttons.play(); p.toggle(); reveal() } label: {
                    Group {
                        if p.buffering { ProgressView().tint(.white) }
                        else { Image(systemName:p.wantsPlayback ? "pause.fill" : "play.fill").font(.title2) }
                    }.frame(width:54,height:54)
                        .background(.black.opacity(0.56),in:.circle)
                }
                .accessibilityLabel(p.wantsPlayback ? "Pause" : "Play")
                .accessibilityValue(p.buffering ? "Buffering" : "")
                .accessibilityActions {
                    if !p.isLive {
                        Button("Back 10 seconds") { p.skip(-10) }
                        Button("Forward 10 seconds") { p.skip(10) }
                    }
                }
            }
            VStack(spacing:0) {
                HStack(spacing:0) {
                    tool("Minimize","chevron.down",minimize)
                    Spacer(minLength:0)
                    if !p.loading && p.error == nil && !p.picture.active {
                        if let showLiveChatOverlay {
                            tool(showLiveChatOverlay.wrappedValue ? "Hide live chat" : "Show live chat",
                                 showLiveChatOverlay.wrappedValue ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.text.bubble.right") {
                                showLiveChatOverlay.wrappedValue.toggle()
                                reveal()
                            }
                        }
                        if let captions {
                            tool("Captions", selected == nil ? "captions.bubble" : "captions.bubble.fill") {
                                selected = selected == nil ? PreferredLanguage.bestCaptionOption(in:captions) : nil
                                p.player.currentItem?.select(selected,in:captions)
                                reveal()
                            }.accessibilityValue(selected?.displayName ?? "Off")
                        }
                        AirPlayPicker().frame(width:44,height:44)
                        if !p.audioOnly && p.picture.possible { tool("Picture in Picture","pip.enter") { p.picture.toggle() } }
                        tool("Playback settings","gearshape") { options = true; reveal() }
                    }
                }
                Spacer(minLength:0)
                if !p.loading && p.error == nil && !p.picture.active {
                    HStack(spacing:10) {
                        TimelineControl(seeking:$seeking,frames:frames)
                        tool(expanded ? "Exit full screen" : "Full screen",
                             expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",resize)
                    }.padding(.leading,8)
                } else if expanded {
                    HStack { Spacer(); tool("Exit full screen","arrow.down.right.and.arrow.up.left",resize) }
                }
            }.padding(.horizontal,6).padding(controlInsets)
        }
        .buttonStyle(.plain)
    }

    private func tool(_ title:String,_ symbol:String,_ action:@escaping () -> Void) -> some View {
        Button(action:{ TubaHaptic.buttons.play(); action() }) {
            Image(systemName:symbol).font(.system(size:18,weight:.semibold))
                .frame(width:44,height:44).contentShape(Rectangle())
                .shadow(color:.black,radius:3)
        }.accessibilityLabel(title)
    }

    private func failure(_ message:String) -> some View {
        VStack(spacing:8) {
            ScrollView {
                Text(message).font(.callout).multilineTextAlignment(.center).padding(.horizontal,12)
                    .frame(maxWidth:.infinity)
            }.scrollBounceBehavior(.basedOnSize)
            HStack {
                Button("Retry",systemImage:"arrow.clockwise") { p.play(clip,at:p.elapsed) }
                if p.audioOnly {
                    Button("Return to video",systemImage:"video") { p.toggleAudioOnly() }
                } else if clip != .sample {
                    Button("Web player",systemImage:"globe") { p.pause(); web = true }
                }
            }.buttonStyle(.glass)
        }.padding(.top,44).padding(.bottom,expanded ? 48 : 12)
    }
}

struct ChapterTimeline:Sendable {
    let chapters:[Chapter]
    let duration:Double

    init(_ input:[Chapter],duration:Double) {
        self.duration = duration
        // Both sources supply ordered starts. Ignore duplicate and out-of-range markers.
        var valid:[Chapter] = []
        for chapter in input where chapter.id >= 0 && Double(chapter.id) < duration {
            guard chapter.id > (valid.last?.id ?? -1) else { continue }
            let title = chapter.title.trimmingCharacters(in:.whitespacesAndNewlines)
            valid.append(Chapter(id:chapter.id,title:title.isEmpty ? "Chapter \(valid.count+1)" : title))
        }
        chapters = valid
    }

    // A start belongs to its new chapter, even when approaching from the left.
    private func upperBound(_ time:Double) -> Int {
        var low = 0, high = chapters.count
        while low < high {
            let mid = low+(high-low)/2
            if Double(chapters[mid].id) <= time { low = mid+1 } else { high = mid }
        }
        return low
    }

    func title(at time:Double) -> String? {
        let next = upperBound(time)
        return next > 0 ? chapters[next-1].title : nil
    }

    func target(at x:CGFloat,width:CGFloat,holding:Int?) -> (time:Double,snap:Int?) {
        let raw = WatchTime.position(at:x,width:width,duration:duration)
        guard !chapters.isEmpty,width > 0,raw > 0,raw < duration else { return (raw,nil) }
        let next = upperBound(raw)
        for i in [next-1,next] where chapters.indices.contains(i) {
            let start = Double(chapters[i].id)
            guard start > 0 else { continue }
            let before = i == 0 ? 0 : Double(chapters[i-1].id)
            let after = i+1 < chapters.count ? Double(chapters[i+1].id) : duration
            // A wider release zone avoids jitter. Keep space between nearby markers.
            let points = holding == chapters[i].id ? 7.0 : 4.5
            let radius = min(10.0,points*duration/Double(width),min(start-before,after-start)*0.3)
            if abs(raw-start) <= radius { return (start,chapters[i].id) }
        }
        return (raw,nil)
    }
}

private struct ChapterTrackMask:Shape {
    let timeline:ChapterTimeline
    func path(in rect:CGRect) -> Path {
        var path = Path()
        var left = rect.minX
        func segment(to right:CGFloat) {
            guard right > left else { return }
            let radius = min(rect.height/2,(right-left)/2)
            path.addRoundedRect(in:CGRect(x:left,y:rect.minY,width:right-left,height:rect.height),
                                cornerSize:CGSize(width:radius,height:radius))
        }
        for chapter in timeline.chapters where chapter.id > 0 {
            let x = rect.minX + rect.width*CGFloat(Double(chapter.id)/timeline.duration)
            guard x-left >= 3,rect.maxX-x >= 3 else { continue }
            segment(to:x-1)
            left = x+1
        }
        segment(to:rect.maxX)
        return path
    }
}

private struct TimelineControl: View {
    @Environment(\.scenePhase) private var phase
    @Environment(Playback.self) private var p
    @AppStorage("progressRGB") private var color = Palette.red
    @Binding var seeking: Bool
    let frames:ScrubFrames
    @State private var preview: Double?
    @State private var snapped:Int?

    private func liveTime(fallback:Double) -> Double {
        guard preview == nil, p.seekTarget == nil, p.playing, !p.buffering,
              p.player.currentItem?.status == .readyToPlay else { return fallback }
        let time = p.player.currentTime().seconds
        return time.isFinite ? time : fallback
    }

    var body: some View {
        let duration = max(0,p.duration)
        Group {
            if p.isLive {
                Button("Live",systemImage:"dot.radiowaves.left.and.right") { TubaHaptic.buttons.play(); p.goLive() }
                    .foregroundStyle(.red).accessibilityLabel("Go live")
                Spacer(minLength:0)
            } else if duration > 0 {
                let labelTime = min(duration,max(0,preview ?? p.seekTarget ?? p.elapsed))
                let chapters = ChapterTimeline(p.chapters,duration:duration)
                HStack(spacing:10) {
                    Text(WatchTime.label(duration)).hidden()
                        .overlay(alignment:.leading) { Text(WatchTime.label(labelTime)) }
                    TimelineView(.animation(minimumInterval:ResourcePolicy.shared.progressInterval(duration:duration,speed:p.speed),
                                            paused:phase != .active || !p.playing || p.buffering || p.seekTarget != nil || seeking)) { _ in
                        let current = liveTime(fallback:labelTime)
                        track(time:min(max(0,current),duration),duration:duration,chapters:chapters)
                    }
                    Text("−" + WatchTime.label(duration)).hidden()
                        .overlay(alignment:.trailing) { Text("−" + WatchTime.label(duration - labelTime)) }
                }
            } else {
                Text(WatchTime.label(p.elapsed))
                Spacer()
            }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.large)
        .onChange(of:p.current?.id) { _,_ in
            snapped = nil
            preview = nil
            seeking = false
            frames.cancelPending()
        }
        .onChange(of:preview) { _,value in
            if value == nil { frames.cancelPending() }
        }
        .onDisappear {
            snapped = nil
            preview = nil
            seeking = false
            frames.cancelPending()
        }
    }

    private func track(time:Double,duration:Double,chapters:ChapterTimeline) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let travel = max(1,width-12)
            let x = 6 + travel * CGFloat(time/duration)
            ZStack(alignment:.leading) {
                ZStack(alignment:.leading) {
                    Rectangle().fill(.white.opacity(0.3))
                    ForEach(Array(p.buffered.enumerated()),id:\.offset) { _,range in
                        let start = min(1,max(0,range.lowerBound/duration))
                        let end = min(1,max(0,range.upperBound/duration))
                        Rectangle().fill(.white.opacity(0.45)).frame(width:travel * CGFloat(end-start))
                            .offset(x:travel * CGFloat(start))
                    }
                    Rectangle().fill(Palette.color(color)).frame(width:x-6)
                }
                .frame(width:travel,height:seeking ? 6 : 4)
                .mask(ChapterTrackMask(timeline:chapters))
                .offset(x:6)
                Circle().fill(.white).frame(width:12,height:12)
                    .scaleEffect(snapped == nil ? 1 : 1.25).offset(x:x-6)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                seeking = true
                let target = chapters.target(at:value.location.x-6,width:travel,holding:snapped)
                if target.snap != nil && target.snap != snapped { TubaHaptic.chapters.play() }
                snapped = target.snap
                preview = target.time
            }.onEnded { value in
                let target = chapters.target(at:value.location.x-6,width:travel,holding:snapped)
                p.seek(target.time)
                snapped = nil
                preview = nil
                seeking = false
            })
            .overlay(alignment:.bottomLeading) {
                if let preview,let item = p.player.currentItem,let id = p.current?.id {
                    let cardWidth = min(144,max(88,width))
                    let center = min(max(x,cardWidth/2),max(cardWidth/2,width-cardWidth/2))
                    Group {
                        if p.audioOnly {
                            VStack(spacing:2) {
                                if let title = chapters.title(at:preview) { Text(title).lineLimit(2) }
                                Text(WatchTime.label(preview)).monospacedDigit()
                            }
                            .padding(6).frame(width:cardWidth)
                            .background(.black.opacity(0.85),in:.rect(cornerRadius:8))
                        } else {
                            ScrubFrame(frames:frames,asset:item.asset,
                                       progressive:p.adaptive ? p.previewVideo : nil,
                                       preferAlternate:p.adaptive,
                                       time:min(preview,max(0,duration-0.05)),
                                       label:WatchTime.label(preview),
                                       chapter:chapters.title(at:preview),width:cardWidth) {
                                await p.scrubVideoSource(for:id)
                            }
                        }
                    }
                        .fixedSize(horizontal:false,vertical:true)
                        // The whole card grows upward, including wrapped chapter titles.
                        .offset(x:center-cardWidth/2,y:-geometry.size.height-2)
                } else if p.seekFailed {
                    Text("Couldn’t seek to that position").font(.caption2).padding(6)
                        .background(.black.opacity(0.82),in:.rect(cornerRadius:6)).offset(y:-geometry.size.height-2)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height:44)
        .environment(\.layoutDirection,.leftToRight)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue([WatchTime.label(time),chapters.title(at:time)].compactMap { $0 }.joined(separator:", "))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: p.skip(10)
            case .decrement: p.skip(-10)
            @unknown default: break
            }
        }
    }
}

private struct ScrubFrame: View {
    let frames:ScrubFrames
    let asset:AVAsset
    let progressive:URL?
    let preferAlternate:Bool
    let time:Double
    let label:String
    let chapter:String?
    let width:CGFloat
    let alternateSource:@MainActor () async -> URL?

    var body:some View {
        let bucket = Int((time*2).rounded(.down))
        VStack(spacing:0) {
            ZStack {
                Color.black
                if let frame = frames.image {
                    Image(decorative:frame,scale:1).resizable().scaledToFit()
                }
            }.frame(width:width,height:width*9/16)
            VStack(spacing:2) {
                if let chapter {
                    Text(chapter).font(.caption.weight(.semibold)).lineLimit(2)
                        .multilineTextAlignment(.center).padding(.horizontal,6)
                }
                Text(label).foregroundStyle(.white.opacity(0.9))
            }.padding(.vertical,4).frame(maxWidth:.infinity).background(.black)
        }
        .frame(width:width)
        .clipShape(.rect(cornerRadius:8))
        .overlay { RoundedRectangle(cornerRadius:8).strokeBorder(.white.opacity(0.26)) }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onChange(of:bucket,initial:true) { _,value in
            frames.show(value,from:asset,progressive:progressive,preferAlternate:preferAlternate,alternateSource:alternateSource)
        }
        .onChange(of:progressive) { _,url in
            frames.show(bucket,from:asset,progressive:url,preferAlternate:preferAlternate,alternateSource:alternateSource)
        }
    }
}

@MainActor @Observable
private final class ScrubFrames {
    @ObservationIgnored private var overview:(ScrubSheet,CGImage)?
    @ObservationIgnored private var detail:ScrubSheet?
    @ObservationIgnored private var pages:[Int:CGImage] = [:]
    @ObservationIgnored private var pageOrder:[Int] = []
    @ObservationIgnored private var pageRequest:Task<Void,Never>?
    @ObservationIgnored private var requestedPage:Int?
    @ObservationIgnored private var duration = 0.0
    @ObservationIgnored private var warmGenerator:AVAssetImageGenerator?
    private static let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 5
        return URLSession(configuration:config)
    }()

    nonisolated private static func decode(_ data:Data,sheet:ScrubSheet) -> CGImage? {
        guard data.count <= 3_000_000,
              let src = CGImageSourceCreateWithData(data as CFData,nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,w == sheet.width*sheet.columns,
              let h = props[kCGImagePropertyPixelHeight] as? Int,h > 0,h <= sheet.height*sheet.rows else { return nil }
        return CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
    }
    private static func fetch(_ sheet:ScrubSheet,_ page:Int) async -> CGImage? {
        guard let url = sheet.url(page),!Task.isCancelled,
              let (data,response) = try? await session.data(from:url),
              (response as? HTTPURLResponse)?.statusCode == 200,!Task.isCancelled else { return nil }
        return await Task.detached(priority:.utility) { decode(data,sheet:sheet) }.value
    }
    private func bind(_ asset:AVAsset) {
        if cachedAsset !== asset {
            stop()
            cachedAsset = asset
            originalGenerator = makeGenerator(asset)
        }
    }
    func prepare(asset:AVAsset,sheets:[ScrubSheet],duration:Double,position:Double,progressive:URL?) async {
        bind(asset)
        self.duration = duration
        let policy = ResourcePolicy.shared
        let levels = sheets.sorted { $0.width < $1.width }
        detail = levels.first { $0.interval > 0 && $0.width >= 80 } ?? levels.last
        if let target { requestPage(target) }
        guard policy.allowSpeculativeMedia else { return }
        if let coarse = levels.first(where:{ $0.pages == 1 }),overview == nil,
           let image = await Self.fetch(coarse,0) {
            guard !Task.isCancelled,cachedAsset === asset else { return }
            overview = (coarse,image)
            refreshTile()
        }
        guard !Task.isCancelled,cachedAsset === asset,!policy.isExpensiveNetwork else { return }
        if let detail,detail != overview?.0 {
            let page = detail.index(at:position,duration:duration)/detail.capacity
            if page < detail.pages,pages[page] == nil,target == nil,policy.allowSpeculativeMedia,
               let frame = await Self.fetch(detail,page),!Task.isCancelled,cachedAsset === asset {
                rememberPage(frame,page)
                refreshTile()
            }
        }
        // A local or already-resolved MP4 provides a fallback when sheets are missing.
        guard overview == nil,pages.isEmpty,!Task.isCancelled,target == nil,
              let url = progressive ?? (asset as? AVURLAsset)?.url,
              url.isFileURL || progressive != nil || url.pathExtension.lowercased() == "mp4" else { return }
        guard position < duration,cachedAsset === asset,policy.allowSpeculativeMedia else { return }
        let bucket = Int(position*2)
        guard cache[bucket] == nil else { return }
        let generator = makeGenerator(AVURLAsset(url:url))
        warmGenerator = generator
        defer { if warmGenerator === generator { warmGenerator = nil } }
        if let frame = try? await generator.image(at:CMTime(seconds:position,preferredTimescale:600)).image,
           !Task.isCancelled,cachedAsset === asset { store(frame,for:bucket) }
    }
    private func rememberPage(_ frame:CGImage,_ page:Int) {
        pages[page] = frame
        pageOrder.removeAll { $0 == page }
        pageOrder.append(page)
        if pageOrder.count > 4 { pages.removeValue(forKey:pageOrder.removeFirst()) }
    }
    private func tile(_ bucket:Int) -> CGImage? {
        func crop(_ sheet:ScrubSheet,_ image:CGImage) -> CGImage? {
            let index = sheet.index(at:Double(bucket)/2,duration:duration)%sheet.capacity
            let x = index%sheet.columns*sheet.width, y = index/sheet.columns*sheet.height
            guard y+sheet.height <= image.height else { return nil }
            return image.cropping(to:CGRect(x:x,y:y,width:sheet.width,height:sheet.height))
        }
        if let detail {
            let page = detail.index(at:Double(bucket)/2,duration:duration)/detail.capacity
            if let frame = pages[page],let result = crop(detail,frame) { return result }
        }
        if let (sheet,frame) = overview { return crop(sheet,frame) }
        return nil
    }
    private func refreshTile() {
        if let target,cache[target] == nil,let preview = tile(target) { image = preview }
    }
    private func requestPage(_ bucket:Int) {
        guard let detail,detail != overview?.0 else { return }
        let page = detail.index(at:Double(bucket)/2,duration:duration)/detail.capacity
        guard pages[page] == nil,page != requestedPage else { return }
        pageRequest?.cancel()
        requestedPage = page
        pageRequest = Task { [weak self] in
            if let frame = await Self.fetch(detail,page),!Task.isCancelled {
                self?.rememberPage(frame,page)
                self?.refreshTile()
            }
            if !Task.isCancelled { self?.requestedPage = nil }
        }
    }
    private(set) var image:CGImage?
    @ObservationIgnored private var cache:[Int:CGImage] = [:]
    @ObservationIgnored private var cacheOrder:[Int] = []
    @ObservationIgnored private let maxCacheEntries = 64
    @ObservationIgnored private var target:Int?
    @ObservationIgnored private var cachedAsset:AVAsset?
    @ObservationIgnored private var cachedProgressive:URL?
    @ObservationIgnored private var originalGenerator:AVAssetImageGenerator?
    @ObservationIgnored private var alternateGenerator:AVAssetImageGenerator?
    @ObservationIgnored private var activeGenerator:AVAssetImageGenerator?
    @ObservationIgnored private var lookedUpAlternate = false
    @ObservationIgnored private var pending:Task<Void,Never>?

    private func touch(_ bucket:Int) {
        if let index = cacheOrder.firstIndex(of:bucket) {
            cacheOrder.remove(at:index)
        }
        cacheOrder.append(bucket)
    }

    private func store(_ frame:CGImage,for bucket:Int) {
        if cache[bucket] == nil && cacheOrder.count >= maxCacheEntries,
           let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            cache.removeValue(forKey:oldest)
        }
        cache[bucket] = frame
        touch(bucket)
    }

    private func nearestCached(to bucket:Int,within distance:Int = 8) -> CGImage? {
        var best:(gap:Int,image:CGImage)?
        for key in cacheOrder.reversed() {
            let gap = abs(key - bucket)
            guard gap <= distance,let img = cache[key] else { continue }
            if let current = best {
                if gap < current.gap { best = (gap,img) }
            } else {
                best = (gap,img)
            }
            if gap == 0 { break }
        }
        return best?.image
    }

    func show(_ bucket:Int,from asset:AVAsset,progressive:URL?,preferAlternate:Bool,
              alternateSource:@escaping @MainActor () async -> URL?) {
        bind(asset)
        if let progressive,cachedProgressive != progressive {
            alternateGenerator?.cancelAllCGImageGeneration()
            cachedProgressive = progressive
            alternateGenerator = makeGenerator(AVURLAsset(url:progressive))
            lookedUpAlternate = true
        }
        target = bucket
        if let cached = cache[bucket] {
            touch(bucket)
            image = cached
            return
        }
        image = tile(bucket) ?? nearestCached(to:bucket)
        requestPage(bucket)
        guard pending == nil else { return }
        pending = Task { [weak self] in
            guard let self else { return }
            // Keep one decoder and reuse generators across drags so the MP4 index
            // and connection stay warm. Prefer progressive MP4 for HLS/audio-only
            // streams instead of stalling on an HLS image-generation failure first.
            var last:Int?
            while let target = self.target,target != last,!Task.isCancelled {
                last = target
                if self.tile(target) != nil {
                    try? await Task.sleep(for:.milliseconds(120))
                    guard !Task.isCancelled,self.target == target else { continue }
                }
                if let cached = self.cache[target] {
                    self.touch(target)
                    self.image = cached
                    continue
                }
                if preferAlternate && self.alternateGenerator == nil && !self.lookedUpAlternate {
                    self.lookedUpAlternate = true
                    if let url = await alternateSource(),!Task.isCancelled {
                        self.cachedProgressive = url
                        self.alternateGenerator = self.makeGenerator(AVURLAsset(url:url))
                    }
                }
                guard !Task.isCancelled else { return }
                let time = CMTime(seconds:Double(target)/2,preferredTimescale:600)
                guard let primary = self.alternateGenerator ?? self.originalGenerator else { break }
                self.activeGenerator = primary
                var frame = try? await primary.image(at:time).image
                if frame == nil && !Task.isCancelled {
                    if !self.lookedUpAlternate {
                        self.lookedUpAlternate = true
                        if let url = await alternateSource(),!Task.isCancelled {
                            self.cachedProgressive = url
                            let alt = self.makeGenerator(AVURLAsset(url:url))
                            self.alternateGenerator = alt
                            self.activeGenerator = alt
                            frame = try? await alt.image(at:time).image
                        }
                    } else if let original = self.originalGenerator,primary !== original {
                        self.activeGenerator = original
                        frame = try? await original.image(at:time).image
                    }
                }
                guard !Task.isCancelled else { return }
                if let frame {
                    self.store(frame,for:target)
                }
                if self.target == target {
                    if let frame { self.image = frame }
                } else if let current = self.target,self.cache[current] == nil {
                    self.image = self.tile(current) ?? self.nearestCached(to:current)
                }
            }
            if !Task.isCancelled {
                self.pending = nil
                self.activeGenerator = nil
            }
        }
    }

    func cancelPending() {
        pageRequest?.cancel(); pageRequest = nil; requestedPage = nil
        pending?.cancel()
        activeGenerator?.cancelAllCGImageGeneration()
        pending = nil
        activeGenerator = nil
        target = nil
        image = nil
    }

    func stop() {
        cancelPending()
        warmGenerator?.cancelAllCGImageGeneration(); warmGenerator = nil
        overview = nil; detail = nil; pages.removeAll(); pageOrder.removeAll(); duration = 0
        originalGenerator?.cancelAllCGImageGeneration()
        alternateGenerator?.cancelAllCGImageGeneration()
        originalGenerator = nil
        alternateGenerator = nil
        cachedAsset = nil
        cachedProgressive = nil
        lookedUpAlternate = false
        image = nil
        cache.removeAll()
        cacheOrder.removeAll()
    }

    private func makeGenerator(_ asset:AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:240,height:135)
        let tolerance = CMTime(seconds:2,preferredTimescale:600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return generator
    }
}

enum WatchTime {
    static func position(at x:CGFloat,width:CGFloat,duration:Double) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(1,max(0,x/width))) * duration
    }

    static func label(_ value:Double) -> String {
        let s = Int(max(0,min(value,Double(Int32.max))))
        if s >= 3600 { return String(format:"%d:%02d:%02d",s/3600,s/60%60,s%60) }
        return String(format:"%d:%02d",s/60,s%60)
    }
}

private struct PlayerSettings: View {
    @Environment(Playback.self) private var p
    @Environment(\.dismiss) private var dismiss
    let captions: AVMediaSelectionGroup?
    @Binding var selected: AVMediaSelectionOption?
    var body: some View {
        @Bindable var p = p
        NavigationStack {
            Form {
                Group {
                    Section {
                        if p.adaptive {
                            Picker("Maximum quality",selection:$p.height) {
                                ForEach([0,360,480,720,1080,1440,2160],id:\.self) { value in
                                    Text(value == 0 ? "Automatic" : "\(value)p").tag(value)
                                }
                            }
                        }
                        if !p.isLive {
                            Picker("Playback speed",selection:$p.speed) {
                                ForEach([Float(0.5),0.75,1,1.25,1.5,1.75,2],id:\.self) { rate in
                                    Text("\(rate.formatted())×").tag(rate)
                                }
                            }
                        }
                        if let captions {
                            Picker("Captions",selection:Binding(get:{selected},set:{ option in
                                selected = option
                                p.player.currentItem?.select(option,in:captions)
                            })) {
                                Text("Off").tag(nil as AVMediaSelectionOption?)
                                ForEach(captions.options,id:\.self) { option in
                                    Text(option.displayName).tag(Optional(option))
                                }
                            }
                        }
                    }
                    Section {
                        if !p.isLive {
                            if let current = p.current, current != .sample {
                                Button(p.audioOnly ? "Return to video" : "Audio only",systemImage:"headphones") {
                                    dismiss()
                                    p.toggleAudioOnly()
                                }.disabled(p.picture.active)
                            }
                            if !p.audioOnly {
                                Button("Resync audio and video",systemImage:"arrow.triangle.2.circlepath") {
                                    if p.resyncVideo() { dismiss() }
                                }
                                .disabled(p.loading || p.seekTarget != nil || p.picture.active || p.duration <= 0)
                            }
                            Toggle("Repeat video",isOn:$p.repeatOne)
                        }
                        Menu {
                            ForEach([5,15,30,45,60],id:\.self) { minutes in
                                Button("\(minutes) min") { p.setSleep(minutes) }
                            }
                            Button("Off") { p.setSleep(0) }
                        } label: {
                            LabeledContent("Sleep timer",value:p.sleepUntil?.formatted(date:.omitted,time:.shortened) ?? "Off")
                        }
                    }
                    DisclosureGroup("Details") { PlaybackDetails() }
                }.tubaRowBackground()
            }
            .oledList()
            .navigationTitle("Playback settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }.presentationDetents([.medium,.large])
    }
}

struct PlaybackDetails: View {
    @Environment(Playback.self) private var p
    var body: some View {
        if !p.format.isEmpty {
            LabeledContent("Format",value:p.format)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("Format, " + p.format)
                .accessibilityIdentifier("playback-format")
        }
        if p.duration > 0 { LabeledContent("Duration",value:WatchTime.label(p.duration)) }
        LabeledContent("Speed",value:(p.isLive ? 1 : p.speed).formatted() + "×")
    }
}
