import SwiftUI

struct WatchView: View {
    @Environment(Playback.self) private var p
    @Environment(Library.self) private var library
    @State private var fullScreen = false
    @State private var web = false
    @State private var details = false
    @State private var queue = false
    @State private var comments = false
    @State private var playlists = false

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            if let clip = p.current {
                GeometryReader { proxy in
                    let size = proxy.size
                    let wide = size.width > size.height && size.width >= 640
                    let layout = wide ? AnyLayout(HStackLayout(spacing:0)) : AnyLayout(VStackLayout(spacing:0))
                    let width = wide ? size.width - max(290,size.width * 0.38) : size.width
                    layout {
                        WatchPlayer(clip:clip,expanded:$fullScreen,web:$web)
                            .frame(width:fullScreen ? size.width : width,
                                   height:fullScreen || wide ? size.height : min(width * 9 / 16,size.height * 0.55))
                        content(clip)
                            .frame(width:fullScreen ? 0 : (wide ? size.width-width : size.width),
                                   height:fullScreen ? 0 : nil)
                            .clipped().accessibilityHidden(fullScreen)
                    }
                }
                .background { if fullScreen { Color.black.ignoresSafeArea() } }
                .statusBarHidden(fullScreen)
                .persistentSystemOverlays(fullScreen ? .hidden : .automatic)
                .toolbar(.hidden,for:.navigationBar)
                .sheet(isPresented:$web) { WebSheet(clip:clip,seconds:Int(p.elapsed)) }
                .sheet(isPresented:$comments) { CommentsView(clip:clip,source:p.related).id(clip.id) }
                .sheet(isPresented:$details) { VideoDetails(clip:clip) }
                .sheet(isPresented:$playlists) { PlaylistPicker(clip:clip) }
                .sheet(isPresented:$queue) {
                    NavigationStack {
                        ClipList(name:"Queue",clips:$library.data.queue)
                            .toolbar { ToolbarItem(placement:.topBarLeading) { Button("Done") { queue = false } } }
                    }
                }
            }
        }
    }

    private func content(_ clip:Clip) -> some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                if let time = p.undoTime {
                    Button("Sponsor skipped · Undo",systemImage:"arrow.uturn.backward") {
                        p.undoTime = nil
                        p.seek(time)
                    }.buttonStyle(.glass)
                }
                Button { details = true } label: {
                    HStack(alignment:.top,spacing:8) {
                        VStack(alignment:.leading,spacing:4) {
                            Text(clip.title).font(.headline).lineLimit(2)
                            if !clip.detail.isEmpty {
                                Text(clip.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.multilineTextAlignment(.leading)
                        Spacer(minLength:0)
                        Image(systemName:"chevron.down").font(.caption.bold()).foregroundStyle(.secondary).padding(.top,5)
                    }.frame(minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("Show video details and chapters")
                .accessibilityIdentifier("watch-title")
                if !clip.channel.isEmpty { channel(clip) }
                if clip != .sample { actions(clip) }
                else { Button("Close player",systemImage:"xmark") { p.close() } }
                if let date = p.sleepUntil {
                    Label("Pausing at \(date.formatted(date:.omitted,time:.shortened))",systemImage:"moon.zzz")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                UpNext(queue:$queue)
            }.padding(.horizontal,16).padding(.vertical,12)
        }.id(clip.id)
    }

    private func channel(_ clip:Clip) -> some View {
        HStack(spacing:10) {
            if clip.channelID.isEmpty { Text(clip.channel).font(.subheadline.bold()).lineLimit(2) }
            else {
                NavigationLink {
                    Browsing(feed:.channel(clip.channelID),owner:clip).navigationTitle(clip.channel)
                } label: {
                    Text(clip.channel).font(.subheadline.bold()).lineLimit(2).multilineTextAlignment(.leading)
                        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                let followed = library.data.follows.contains { $0.channelID == clip.channelID }
                Button(followed ? "Following" : "Follow") { library.toggle(clip,in:\.follows) }
                    .buttonStyle(.glass).tint(followed ? Color.accentColor : Color.primary)
                    .font(.subheadline.weight(.semibold)).layoutPriority(1)
                    .accessibilityHint("Updates Following on this device")
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    private func actions(_ clip:Clip) -> some View {
        let liked = library.data.liked.contains { $0.id == clip.id }
        let saved = library.data.saved.contains { $0.id == clip.id }
        let count = WatchLayout.columns(typeSize)
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:44),spacing:0),count:count),spacing:10) {
            Button { library.toggle(clip,in:\.liked) } label: {
                action(liked ? "Liked" : "Like",liked ? "hand.thumbsup.fill" : "hand.thumbsup",active:liked)
            }
            Button { comments = true } label: { action("Comments","bubble.left") }
            ShareLink(item:clip.link) { action("Share","square.and.arrow.up") }
            Button { library.toggle(clip,in:\.saved) } label: {
                action(saved ? "Saved" : "Save",saved ? "bookmark.fill" : "bookmark",active:saved)
            }
            .accessibilityHint("Toggle Watch Later")
            .contextMenu { playlistButton }
            Menu {
                Button("Play next",systemImage:"text.line.first.and.arrowtriangle.forward") { p.enqueue(clip,first:true) }
                Button("Add to queue",systemImage:"text.badge.plus") { p.enqueue(clip) }
                playlistButton
                Divider()
                Button("Web player",systemImage:"globe") { p.pause(); web = true }
                Link(destination:clip.link.appending(queryItems:[.init(name:"t",value:String(Int(p.elapsed)))])) {
                    Label("Open in YouTube",systemImage:"arrow.up.right")
                }
                Divider()
                Button("Close player",systemImage:"xmark",role:.destructive) { p.close() }
            } label: { action("More","ellipsis") }
        }.buttonStyle(.plain)
    }

    private var playlistButton: some View {
        Button("Add to playlist",systemImage:"music.note.list") { playlists = true }
    }
    private func action(_ title:String,_ image:String,active:Bool = false) -> some View {
        VStack(spacing:5) {
            Image(systemName:image).font(.system(size:19,weight:.medium)).frame(height:23)
            Text(title).font(.caption2.weight(.medium))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .frame(maxWidth:.infinity,minHeight:48)
        .contentShape(Rectangle()).accessibilityElement(children:.ignore).accessibilityLabel(title)
    }
}

enum WatchLayout {
    static func columns(_ size:DynamicTypeSize) -> Int {
        if size.isAccessibilitySize { return size >= .accessibility3 ? 1 : 2 }
        return size > .large ? 3 : 5
    }
}

private struct UpNext: View {
    @Environment(Playback.self) private var p
    @Environment(Library.self) private var library
    @Binding var queue: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        @Bindable var p = p
        let items = library.data.queue
        let layout = typeSize > .large ? AnyLayout(VStackLayout(alignment:.leading,spacing:6)) :
            AnyLayout(HStackLayout(spacing:8))
        layout {
            Text("Up next").font(.headline)
            if typeSize <= .large { Spacer(minLength:0) }
            if !items.isEmpty {
                Button { queue = true } label: {
                    Label("Queue \(items.count)",systemImage:"list.bullet")
                        .font(.caption.bold()).frame(minHeight:44)
                }.accessibilityLabel("Queue \(items.count)")
            }
            Toggle("Autoplay",isOn:$p.autoplay).font(.caption).controlSize(.small).fixedSize()
        }
        if let first = items.first {
            Button { p.next() } label: {
                Label(first.title,systemImage:"forward.end.fill").lineLimit(2)
                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).multilineTextAlignment(.leading)
            }
        }
        ForEach(p.related.clips.filter { !library.data.hidden.contains($0.id) && $0.id != items.first?.id }) {
            VideoCard(clip:$0,compact:true)
        }
    }
}

private struct VideoDetails: View {
    @Environment(Playback.self) private var p
    @Environment(\.dismiss) private var dismiss
    let clip: Clip
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(clip.title).font(.headline).textSelection(.enabled)
                    if !clip.detail.isEmpty { Text(clip.detail).font(.caption).foregroundStyle(.secondary) }
                    if !p.related.description.isEmpty {
                        Text(p.related.description).font(.callout).textSelection(.enabled)
                    }
                }
                if !p.related.chapters.isEmpty {
                    Section("Chapters") {
                        ForEach(p.related.chapters) { chapter in
                            Button {
                                p.seek(Double(chapter.id))
                                dismiss()
                            } label: {
                                HStack {
                                    Text(WatchTime.label(Double(chapter.id))).monospacedDigit()
                                    Text(chapter.title).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
                Section("Playback") { PlaybackDetails() }
            }
            .navigationTitle("Video details").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }.presentationDetents([.medium,.large])
    }
}

private struct PlaylistPicker: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let clip: Clip
    @State private var name = ""
    var body: some View {
        let key = name.trimmingCharacters(in:.whitespacesAndNewlines)
        NavigationStack {
            List {
                HStack {
                    TextField("New playlist",text:$name)
                    Button("Create") {
                        library.data.lists[key] = [clip]
                        dismiss()
                    }.disabled(key.isEmpty || library.data.lists[key] != nil)
                }
                ForEach(library.data.lists.keys.sorted(),id:\.self) { list in
                    let included = library.data.lists[list]?.contains { $0.id == clip.id } == true
                    Button {
                        library.data.lists[list]?.append(clip)
                        dismiss()
                    } label: {
                        HStack {
                            Text(list)
                            Spacer()
                            if included { Image(systemName:"checkmark") }
                        }
                    }.disabled(included)
                }
            }
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }.presentationDetents([.medium,.large])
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
