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
        visible && p.playing && !p.loading && !options && !seeking && !voiceOver &&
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
            if visible || voiceOver || p.error != nil || p.loading || p.picture.active {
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
                    Image(systemName:p.playing ? "pause.fill" : "play.fill")
                        .font(.title2).frame(width:54,height:54)
                        .background(.black.opacity(0.56),in:.circle)
                }
                .accessibilityLabel(p.playing ? "Pause" : "Play")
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
                        if let captions {
                            tool("Captions", selected == nil ? "captions.bubble" : "captions.bubble.fill") {
                                selected = selected == nil ? captions.options.first : nil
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
                let time = min(max(0,preview ?? p.elapsed),duration)
                Text(WatchTime.label(time))
                Slider(value:Binding(get:{time},set:{preview = $0}),in:0...duration) { editing in
                    seeking = editing
                    if !editing, let target = preview {
                        p.seek(target)
                        preview = nil
                    }
                }
                .tint(Palette.color(color))
                .accessibilityLabel("Playback position")
                .accessibilityValue(WatchTime.label(time))
                .accessibilityAdjustableAction { direction in p.skip(direction == .increment ? 10 : -10) }
                Text("−" + WatchTime.label(duration - time))
            } else {
                Text(WatchTime.label(p.elapsed))
                Spacer()
            }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.large)
        .onChange(of:p.current?.id) { _,_ in preview = nil; seeking = false }
    }
}

enum WatchTime {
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
