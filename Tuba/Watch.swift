import SwiftUI
import AVKit

struct WatchView: View {
    @Environment(Playback.self) var p
    @Environment(Library.self) var library
    @Environment(\.dismiss) var dismiss
    @State private var comments = false
    @State private var queue = false
    @State private var web = false
    var body: some View {
        @Bindable var library = library
        NavigationStack {
            if let clip = p.current {
                VStack(spacing:0) {
                    ZStack {
                        Color.black
                        if p.error == nil {
                            Cinema(player:p.player)
                            if p.loading {
                                Poster(clip:clip).opacity(0.6)
                                ProgressView().tint(.white)
                            }
                        } else {
                            VStack(spacing:14) {
                                Text(p.error ?? "").font(.callout).foregroundStyle(.white).multilineTextAlignment(.center)
                                HStack {
                                    Button("Retry",systemImage:"arrow.clockwise") { p.play(clip, at:p.elapsed) }
                                    if clip != .sample {
                                        Button("Web player",systemImage:"globe") { p.pause(); web = true }
                                    }
                                }.buttonStyle(.glass)
                            }.padding()
                        }
                    }.aspectRatio(16/9, contentMode:.fit).frame(maxWidth:.infinity)
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:15) {
                            if let time = p.undoTime {
                                Button("Sponsor skipped · Undo",systemImage:"arrow.uturn.backward") {
                                    p.undoTime = nil
                                    p.seek(time)
                                }.buttonStyle(.glass)
                            }
                            Text(clip.title).font(.title3.bold()).textSelection(.enabled)
                            if !clip.detail.isEmpty { Text(clip.detail).font(.caption).foregroundStyle(.secondary) }
                            if !clip.channel.isEmpty {
                                HStack {
                                    if !clip.channelID.isEmpty {
                                        NavigationLink {
                                            Browsing(feed:.channel(clip.channelID),owner:clip).navigationTitle(clip.channel)
                                        } label: { Text(clip.channel).font(.headline) }.buttonStyle(.plain)
                                        Spacer()
                                        let followed = library.data.follows.contains { $0.channelID == clip.channelID }
                                        Button(followed ? "Following" : "Follow") { library.toggle(clip, in:\.follows) }
                                            .buttonStyle(.glassProminent)
                                    } else { Text(clip.channel).font(.headline) }
                                }
                            }
                            if clip != .sample { actions(clip) }
                            if !p.related.chapters.isEmpty {
                                DisclosureGroup("Chapters") {
                                    ForEach(p.related.chapters) { chapter in
                                        Button { p.seek(Double(chapter.id)) } label: {
                                            HStack {
                                                Text(String(format:"%d:%02d",chapter.id / 60,chapter.id % 60)).monospacedDigit()
                                                Text(chapter.title).foregroundStyle(.primary)
                                                Spacer()
                                            }.padding(.vertical,6)
                                        }
                                    }
                                }
                            }
                            if let date = p.sleepUntil {
                                Label("Pausing at \(date.formatted(date:.omitted,time:.shortened))",systemImage:"moon.zzz")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                Text("Up next").font(.headline)
                                Spacer()
                                Button("Queue \(library.data.queue.count)",systemImage:"list.bullet") { queue = true }.buttonStyle(.glass)
                            }
                            if let first = library.data.queue.first {
                                Button { p.next() } label: { Label(first.title,systemImage:"forward.end.fill").lineLimit(2) }
                            }
                            ForEach(p.related.clips.filter { !library.data.hidden.contains($0.id) }) { next in
                                VideoCard(clip:next,compact:true)
                            }
                        }.padding()
                    }.id(clip.id)
                }
                .navigationTitle(p.format.isEmpty ? "Now playing" : p.format)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.topBarLeading) { Button("Minimize",systemImage:"chevron.down") { dismiss() } }
                    ToolbarItem(placement:.topBarTrailing) { PlaybackMenu() }
                    ToolbarItem(placement:.topBarTrailing) { Button("Close",systemImage:"xmark") { p.close() } }
                }
                .sheet(isPresented:$web) { WebSheet(clip:clip,seconds:Int(p.elapsed)) }
                .sheet(isPresented:$comments) { CommentsView(clip:clip, source:p.related) }
                .sheet(isPresented:$queue) {
                    NavigationStack {
                        ClipList(name:"Queue", clips:$library.data.queue)
                            .toolbar { ToolbarItem(placement:.topBarLeading) { Button("Done") { queue = false } } }
                    }
                }
            }
        }
    }
    func actions(_ clip: Clip) -> some View {
        let liked = library.data.liked.contains { $0.id == clip.id }
        return ScrollView(.horizontal) {
            HStack {
                Button(liked ? "Liked" : "Like",systemImage:liked ? "hand.thumbsup.fill" : "hand.thumbsup") {
                    library.toggle(clip,in:\.liked)
                }
                SaveButton(clip:clip)
                Button("Comments",systemImage:"bubble.left") { comments = true }
                ShareLink(item:clip.link)
                Button("Web player",systemImage:"globe") { p.pause(); web = true }
                Link(destination:clip.link.appending(queryItems:[.init(name:"t",value:String(Int(p.elapsed)))])) {
                    Label("Open in YouTube",systemImage:"arrow.up.right")
                }
                Menu("More",systemImage:"ellipsis") { ClipActions(clip:clip) }
            }.buttonStyle(.glass).font(.subheadline)
        }.scrollIndicators(.hidden)
    }
}

struct PlaybackMenu: View {
    @Environment(Playback.self) var p
    var body: some View {
        @Bindable var p = p
        Menu {
            Picker("Speed", selection:$p.speed) {
                ForEach([Float(0.5),0.75,1,1.25,1.5,1.75,2],id:\.self) { rate in
                    Text("\(rate.formatted())×").tag(rate)
                }
            }.pickerStyle(.menu)
            if p.adaptive {
                Picker("Maximum quality", selection:$p.height) {
                    ForEach([0,360,480,720,1080,1440,2160],id:\.self) { value in
                        Text(value == 0 ? "Automatic" : "\(value)p").tag(value)
                    }
                }.pickerStyle(.menu)
            }
            if let current = p.current, current != .sample {
                Button(p.audioOnly ? "Return to video" : "Audio only",systemImage:"headphones") {
                    p.audioOnly.toggle()
                    p.play(current, at:p.elapsed, show:false)
                }
            }
            Toggle("Repeat video",isOn:$p.repeatOne)
            Toggle("Autoplay",isOn:$p.autoplay)
            Menu("Sleep timer",systemImage:"moon.zzz") {
                ForEach([5,15,30,45,60],id:\.self) { minutes in Button("\(minutes) min") { p.setSleep(minutes) } }
                Button("Off") { p.setSleep(0) }
            }
            Button("Back 10 seconds",systemImage:"gobackward.10") { p.seek(p.elapsed - 10) }
            Button("Forward 10 seconds",systemImage:"goforward.10") { p.seek(p.elapsed + 10) }
        } label: { Image(systemName:"slider.horizontal.3") }.accessibilityLabel("Playback options")
    }
}

struct CommentsView: View {
    let clip: Clip
    let source: Page
    @State private var page: Page?
    @State private var rows: [String] = []
    @State private var busy = false
    @State private var unavailable = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(rows.indices,id:\.self) { i in
                    let parts = rows[i].split(separator:"\n",maxSplits:1,omittingEmptySubsequences:false)
                    VStack(alignment:.leading,spacing:6) {
                        Text(String(parts.first ?? "")).font(.caption.bold()).foregroundStyle(.secondary)
                        Text(String(parts.last ?? "")).font(.callout).textSelection(.enabled)
                    }.padding(.vertical,6)
                }
                if busy { ProgressView() }
                else if unavailable { Text("Comments are unavailable in Tuba for this video.").foregroundStyle(.secondary) }
                else if page?.commentsToken != nil { Button("More comments") { Task { await load() } } }
                Link("View conversation in YouTube",destination:clip.link)
            }.navigationTitle("Comments").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .task { if rows.isEmpty { await load() } }
        }.presentationDetents([.medium,.large])
    }
    func load() async {
        busy = true
        defer { busy = false }
        do {
            var base = page ?? source
            if base.commentsToken == nil { base = try await Catalog.shared.page(.related(clip.id)) }
            let next = try await Catalog.shared.page(.related(clip.id),after:base,comments:true)
            rows.append(contentsOf: next.comments)
            page = next
            unavailable = next.comments.isEmpty
        } catch { unavailable = true }
    }
}

struct ShortsPlayer: View {
    let clips: [Clip]
    let initial: String
    @State private var id: String?
    @State private var webClip: Clip?
    @Environment(Playback.self) var p
    @Environment(\.dismiss) var dismiss
    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing:0) {
                ForEach(clips) { clip in
                    ZStack {
                        Color.black
                        if id == clip.id && p.current?.id == id {
                            Cinema(player:p.player)
                            if p.loading { ProgressView().tint(.white) }
                            if let error = p.error {
                                VStack {
                                    Text(error).foregroundStyle(.white).multilineTextAlignment(.center)
                                    Button("Retry") { p.play(clip,at:0,show:false) }.buttonStyle(.glass)
                                    Button("Web player") { p.pause(); webClip = clip }.buttonStyle(.glass)
                                }.padding()
                            }
                        } else { Poster(clip:clip) }
                    }.overlay(alignment:.bottomLeading) {
                        Text(clip.title).font(.headline).lineLimit(2).foregroundStyle(.white).shadow(radius:4)
                            .padding().padding(.bottom,80).allowsHitTesting(false)
                    }.containerRelativeFrame([.horizontal,.vertical]).id(clip.id)
                }
            }.scrollTargetLayout()
        }.scrollPosition(id:$id).scrollTargetBehavior(.paging).scrollIndicators(.hidden)
            .background(.black).overlay(alignment:.topTrailing) {
                Button("Close",systemImage:"xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(.glass).padding()
            }.onAppear { id = initial }
            .onChange(of:id) { _, new in
                if let clip = clips.first(where:{ $0.id == new }) { p.play(clip,at:0,show:false) }
            }.sheet(item:$webClip) { clip in WebSheet(clip:clip,seconds:0) }
            .onDisappear { if webClip == nil { p.close() } }
    }
}
