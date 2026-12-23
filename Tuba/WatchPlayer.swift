import SwiftUI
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
    @State private var visible = true
    @State private var options = false
    @State private var seeking = false
    @State private var timer = 0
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
            Cinema(playback:p, toggleControls:{
                if visible && !voiceOver { visible = false } else { reveal() }
            }, minimize:minimize)
            .accessibilityHidden(true)
            if let message = p.error {
                failure(message)
            } else if p.loading {
                Poster(clip:clip).opacity(0.55).allowsHitTesting(false)
                ProgressView().tint(.white).allowsHitTesting(false)
            } else if p.picture.active {
                Button("Return to video",systemImage:"pip.exit") { p.picture.stop() }.buttonStyle(.glass)
            }
            if visible || voiceOver || p.error != nil || p.loading || p.buffering || p.picture.active {
                controls.transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .background(.black)
        .clipped()
        .onChange(of:p.playing) { _,_ in reveal() }
        .onChange(of:clip.id) { _,_ in reveal() }
        .onChange(of:scene) { _,phase in if phase == .active { reveal() } }
        .task(id:canHide ? timer : nil) {
            guard canHide else { return }
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { visible = false }
        }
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

    private var controls: some View {
        ZStack {
            if p.error == nil && !p.loading && !p.picture.active {
                LinearGradient(colors:[.black.opacity(0.65),.clear,.black.opacity(0.7)],
                               startPoint:.top,endPoint:.bottom).allowsHitTesting(false)
                Button { p.toggle(); reveal() } label: {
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
                        if p.picture.possible { tool("Picture in Picture","pip.enter") { p.picture.toggle() } }
                        tool("Playback settings","gearshape") { options = true; reveal() }
                    }
                }
                Spacer(minLength:0)
                if !p.loading && p.error == nil && !p.picture.active {
                    HStack(spacing:10) {
                        TimelineControl(seeking:$seeking)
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
        Button(action:action) {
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
                if clip != .sample {
                    Button("Web player",systemImage:"globe") { p.pause(); web = true }
                }
            }.buttonStyle(.glass)
        }.padding(.top,44).padding(.bottom,expanded ? 48 : 12)
    }
}

private struct TimelineControl: View {
    @Environment(Playback.self) private var p
    @AppStorage("progressRGB") private var color = Palette.red
    @Binding var seeking: Bool
    @State private var preview: Double?

    var body: some View {
        let duration = max(0,p.duration)
        Group {
            if p.isLive {
                Button("Live",systemImage:"dot.radiowaves.left.and.right") { p.goLive() }
                    .foregroundStyle(.red).accessibilityLabel("Go live")
                Spacer(minLength:0)
            } else if duration > 0 {
                let time = min(max(0,preview ?? p.seekTarget ?? p.elapsed),duration)
                Text(WatchTime.label(time))
                track(time:time,duration:duration)
                Text("−" + WatchTime.label(duration - time))
            } else {
                Text(WatchTime.label(p.elapsed))
                Spacer()
            }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.large)
        .onChange(of:p.current?.id) { _,_ in preview = nil; seeking = false }
        .onDisappear { seeking = false }
    }

    private func track(time:Double,duration:Double) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let travel = max(1,width-12)
            let x = 6 + travel * CGFloat(time/duration)
            ZStack(alignment:.leading) {
                Capsule().fill(.white.opacity(0.26)).frame(width:travel,height:4).offset(x:6)
                ForEach(Array(p.buffered.enumerated()),id:\.offset) { _,range in
                    let start = min(1,max(0,range.lowerBound/duration))
                    let end = min(1,max(0,range.upperBound/duration))
                    Capsule().fill(.white.opacity(0.45)).frame(width:travel * CGFloat(end-start),height:4)
                        .offset(x:6 + travel * CGFloat(start))
                }
                Capsule().fill(Palette.color(color)).frame(width:x-6,height:4).offset(x:6)
                Circle().fill(.white).frame(width:12,height:12).offset(x:x-6)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                seeking = true
                preview = WatchTime.position(at:value.location.x-6,width:travel,duration:duration)
            }.onEnded { value in
                p.seek(WatchTime.position(at:value.location.x-6,width:travel,duration:duration))
                preview = nil
                seeking = false
            })
            .overlay(alignment:.topLeading) {
                if let preview,let item = p.player.currentItem,let id = p.current?.id {
                    let cardWidth = min(144,max(88,width))
                    let center = min(max(x,cardWidth/2),max(cardWidth/2,width-cardWidth/2))
                    ScrubFrame(asset:item.asset,progressive:p.adaptive || p.audioOnly ? p.previewVideo : nil,
                               time:min(preview,max(0,duration-0.05)),label:WatchTime.label(preview),width:cardWidth) {
                        await p.scrubVideoSource(for:id)
                    }
                        .position(x:center,y:-cardWidth*9/32-14)
                } else if p.seekFailed {
                    Text("Couldn’t seek to that position").font(.caption2).padding(6)
                        .background(.black.opacity(0.82),in:.rect(cornerRadius:6)).offset(y:-23)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height:44)
        .environment(\.layoutDirection,.leftToRight)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(WatchTime.label(time))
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
    let asset:AVAsset
    let progressive:URL?
    let time:Double
    let label:String
    let width:CGFloat
    let alternateSource:@MainActor () async -> URL?
    @State private var frames = ScrubFrames()

    var body:some View {
        let bucket = Int((time*2).rounded(.down))
        VStack(spacing:0) {
            ZStack {
                Color.black
                if let frame = frames.image {
                    Image(decorative:frame,scale:1).resizable().scaledToFit()
                }
            }.frame(width:width,height:width*9/16)
            Text(label).padding(.vertical,4).frame(maxWidth:.infinity).background(.black)
        }
        .frame(width:width)
        .clipShape(.rect(cornerRadius:8))
        .overlay { RoundedRectangle(cornerRadius:8).strokeBorder(.white.opacity(0.26)) }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onChange(of:bucket,initial:true) { _,value in
            frames.show(value,from:asset,progressive:progressive,alternateSource:alternateSource)
        }
        .onChange(of:progressive) { _,url in
            frames.stop()
            frames.show(bucket,from:asset,progressive:url,alternateSource:alternateSource)
        }
        .onDisappear { frames.stop() }
    }
}

@MainActor @Observable
private final class ScrubFrames {
    private(set) var image:CGImage?
    @ObservationIgnored private var cache:[Int:CGImage] = [:]
    @ObservationIgnored private var target:Int?
    @ObservationIgnored private var generator:AVAssetImageGenerator?
    @ObservationIgnored private var pending:Task<Void,Never>?

    func show(_ bucket:Int,from asset:AVAsset,progressive:URL?,alternateSource:@escaping @MainActor () async -> URL?) {
        target = bucket
        if let cached = cache[bucket] { image = cached; return }
        guard pending == nil else { return }
        pending = Task { [weak self] in
            guard let self else { return }
            // One decoder at a time. When the finger moves faster than we can
            // decode, the next request uses its latest position.
            let original = self.makeGenerator(asset)
            var alternate = progressive.map { self.makeGenerator(AVURLAsset(url:$0)) }
            var lookedUpAlternate = alternate != nil
            var last:Int?
            while let target = self.target,target != last,!Task.isCancelled {
                last = target
                if let cached = self.cache[target] { self.image = cached; continue }
                let time = CMTime(seconds:Double(target)/2,preferredTimescale:600)
                let primary = alternate ?? original
                self.generator = primary
                var frame = try? await primary.image(at:time).image
                if frame == nil && !Task.isCancelled {
                    if !lookedUpAlternate {
                        lookedUpAlternate = true
                        if let url = await alternateSource(),!Task.isCancelled {
                            alternate = self.makeGenerator(AVURLAsset(url:url))
                            self.generator = alternate
                            frame = try? await alternate?.image(at:time).image
                        }
                    } else if primary !== original {
                        self.generator = original
                        frame = try? await original.image(at:time).image
                    }
                }
                guard !Task.isCancelled else { return }
                if let frame {
                    if self.cache.count >= 20 { self.cache.removeAll(keepingCapacity:true) }
                    self.cache[target] = frame
                }
                if self.target == target { self.image = frame }
                else if let frame,self.target.flatMap({ self.cache[$0] }) == nil { self.image = frame }
            }
            if !Task.isCancelled { self.pending = nil; self.generator = nil }
        }
    }

    func stop() {
        pending?.cancel()
        generator?.cancelAllCGImageGeneration()
        pending = nil
        generator = nil
        target = nil
        image = nil
        cache.removeAll()
    }

    private func makeGenerator(_ asset:AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:288,height:162)
        let tolerance = CMTime(seconds:0.5,preferredTimescale:600)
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
    @AppStorage("theme") private var rowTheme = "Dark"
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
                                    p.audioOnly.toggle()
                                    p.play(current,at:p.elapsed,show:false)
                                }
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
                }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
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
