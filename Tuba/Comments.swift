import SwiftUI

struct DiscussionItem: Identifiable, Sendable {
    let id:String
    let author:String
    let text:String
    var replies = 0
    var token:String?
    var likes:Int?
    var dislikes:Int?
    var published:Date?
    var imageURL:URL?
    let timestamps:[CommentTimestamp]

    init(id:String,author:String,text:String,replies:Int = 0,token:String? = nil,likes:Int? = nil,
         dislikes:Int? = nil,published:Date? = nil,imageURL:URL? = nil) {
        self.id = id
        self.author = author
        self.text = text
        self.replies = replies
        self.token = token
        self.likes = likes
        self.dislikes = dislikes
        self.published = published
        self.imageURL = imageURL
        timestamps = CommentTimestamp.matches(text)
    }

    func linkedText(thread:Bool = false) -> AttributedString {
        var result = AttributedString()
        var start = text.startIndex
        for stamp in timestamps {
            result += fragment(text[start..<stamp.range.lowerBound],thread:thread)
            var link = AttributedString(String(text[stamp.range]))
            link.link = URL(string:"tuba-comment://time/\(stamp.seconds)")
            result += link
            start = stamp.range.upperBound
        }
        result += fragment(text[start...],thread:thread)
        return result
    }
    private func fragment(_ text:Substring,thread:Bool) -> AttributedString {
        var value = AttributedString(String(text))
        if thread {
            value.link = URL(string:"tuba-comment://thread")
            value.foregroundColor = .primary
        }
        return value
    }
}

struct CommentTimestamp: Sendable {
    let range:Range<String.Index>
    let seconds:Int
    private static let pattern = try! NSRegularExpression(pattern:#"(?<![\w:])(?:[0-9]{1,3}:)?[0-9]{1,3}:[0-5][0-9](?![\w:])"#)
    static func matches(_ text:String) -> [Self] {
        pattern.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
            guard let range = Range(match.range,in:text) else { return nil }
            let parts = text[range].split(separator:":").compactMap { Int($0) }
            guard parts.count != 3 || parts[1] < 60 else { return nil }
            return Self(range:range,seconds:parts.reduce(0) { $0 * 60 + $1 })
        }
    }
}

enum DiscussionSort:String,CaseIterable {
    case relevance = "Relevance", likes = "Likes", recent = "Recency"

    func order(_ items:[DiscussionItem]) -> [DiscussionItem] {
        switch self {
        case .relevance: items
        case .likes: items.sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
        case .recent: items.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        }
    }
}

struct DiscussionStart: Sendable {
    let discussion:DiscussionPage
    var page:Page?
    var usePublic = false

    @MainActor static func load(clip:Clip,source:Page,account:YouTubeAccount,sort:DiscussionSort = .relevance) async throws -> Self {
        if TubaApp.testing && !Clip.valid(clip.id) {
            return Self(discussion:DiscussionPage(rows:[DiscussionItem(id:"thread",author:"Tuba",text:"First comment",replies:1,token:"fixture")]))
        }
        if account.connected {
            do {
                return Self(discussion:try await account.discussion(video:clip.id,parent:nil,cursor:nil,sort:sort))
            } catch AccountError.disabled { throw AccountError.disabled }
            catch { try Task.checkCancellation() }
        }
        var base = source
        if base.commentsToken == nil { base = try await Catalog.shared.page(.related(clip.id)) }
        let next = try await Catalog.shared.page(.related(clip.id),after:base,comments:true)
        if sort == .recent,let token = next.newestCommentsToken,next.commentsToken != token {
            var sorted = next
            sorted.commentsToken = token
            if let result = try? await Catalog.shared.page(.related(clip.id),after:sorted,comments:true),!result.discussion.isEmpty {
                return Self(discussion:DiscussionPage(rows:result.discussion,next:result.commentsToken),page:result,usePublic:true)
            }
        }
        return Self(discussion:DiscussionPage(rows:next.discussion,next:next.commentsToken),page:next,usePublic:true)
    }

    func featured(at seconds:Double,duration:Double) -> DiscussionItem? {
        let nearby = discussion.rows.enumerated().compactMap { index,row -> (DiscussionItem,Double)? in
            let gap = row.timestamps.lazy.filter { duration <= 0 || Double($0.seconds) <= duration }
                .map { abs(Double($0.seconds) - seconds) }.min() ?? .infinity
            guard gap <= 20 else { return nil }
            return (row,gap + Double(index) * 0.6)
        }
        return nearby.min { $0.1 < $1.1 }?.0 ?? discussion.rows.first
    }
}

struct DiscussionPage: Sendable {
    var rows:[DiscussionItem]
    var next:String?

    private struct Comment:Decodable {
        struct Snippet:Decodable {
            let authorDisplayName:String?
            let textDisplay:String?
            let textOriginal:String?
            let likeCount:Int?
            let dislikeCount:Int?
            let publishedAt:String?
            let imageUrl:String?
        }
        let id:String
        let snippet:Snippet
        var row:DiscussionItem {
            DiscussionItem(id:id,author:snippet.authorDisplayName ?? "YouTube",
                           text:snippet.textOriginal ?? snippet.textDisplay ?? "",likes:snippet.likeCount,
                           dislikes:snippet.dislikeCount,published:snippet.publishedAt.flatMap(Clip.publication),
                           imageURL:CommentMedia.trusted(snippet.imageUrl))
        }
    }
    private struct Thread:Decodable {
        struct Snippet:Decodable { let topLevelComment:Comment; let totalReplyCount:Int? }
        let snippet:Snippet
        var row:DiscussionItem {
            var result = snippet.topLevelComment.row
            result.replies = snippet.totalReplyCount ?? 0
            return result
        }
    }
    private struct Batch<T:Decodable>:Decodable { let items:[T]; let nextPageToken:String? }

    static func parse(_ data:Data,replies:Bool,posted:Bool = false) throws -> Self {
        let decoder = JSONDecoder()
        if replies {
            if posted { return Self(rows:[try decoder.decode(Comment.self,from:data).row]) }
            let page = try decoder.decode(Batch<Comment>.self,from:data)
            return Self(rows:page.items.map(\.row),next:page.nextPageToken)
        }
        if posted { return Self(rows:[try decoder.decode(Thread.self,from:data).row]) }
        let page = try decoder.decode(Batch<Thread>.self,from:data)
        return Self(rows:page.items.map(\.row),next:page.nextPageToken)
    }

    static func payload(video:String,parent:String?,text:String) throws -> Data {
        if let parent {
            return try JSONEncoder().encode(["snippet":["parentId":parent,"textOriginal":text]])
        }
        let snippet:ObjectMap = ["videoId":video,"topLevelComment":["snippet":["textOriginal":text]]]
        return try JSONSerialization.data(withJSONObject:["snippet":snippet])
    }
}

extension YouTubeAccount {
    func discussion(video:String,parent:String?,cursor:String?,sort:DiscussionSort = .relevance) async throws -> DiscussionPage {
        var fields = ["part":"snippet","textFormat":"plainText","maxResults":"30"]
        if let parent { fields["parentId"] = parent }
        else { fields["videoId"] = video; fields["order"] = sort == .recent ? "time" : "relevance" }
        fields["pageToken"] = cursor
        let data = try await api(parent == nil ? "commentThreads" : "comments",fields)
        return try DiscussionPage.parse(data,replies:parent != nil)
    }
    func post(video:String,parent:String?,text:String) async throws -> DiscussionItem {
        let key = "post:" + (parent ?? video)
        guard pending.insert(key).inserted else { throw AccountError.invalidResponse }
        defer { pending.remove(key) }
        let body = try DiscussionPage.payload(video:video,parent:parent,text:text)
        let data = try await api(parent == nil ? "commentThreads" : "comments",["part":"snippet"],method:"POST",body:body)
        let result = try DiscussionPage.parse(data,replies:parent != nil,posted:true)
        guard let row = result.rows.first else { throw AccountError.invalidResponse }
        return row
    }
}

struct CommentsView: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    let clip:Clip
    let source:Page
    var initial:DiscussionStart?
    var focusID:String?
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var rows:[DiscussionItem] = []
    @State private var cursor:String?
    @State private var page:Page?
    @State private var busy = false
    @State private var problem:String?
    @State private var target:DiscussionItem?
    @State private var draft = ""
    @State private var posting = false
    @State private var disabled = false
    @State private var usePublic = false
    @State private var started = false
    @State private var sort = DiscussionSort.relevance
    @State private var posted:[String:[DiscussionItem]] = [:]
    @State private var postError:String?
    @FocusState private var focused:Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                List {
                    Group {
                        Picker("Sort comments",selection:$sort) {
                            ForEach(DiscussionSort.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).disabled(busy || posting)
                        if sort == .likes {
                            Text("Sorted by likes among loaded comments.").font(.footnote).foregroundStyle(.secondary)
                        }
                        if usePublic && account.connected {
                            Text("Showing public comments. YouTube account actions are temporarily unavailable.").font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(sort.order(rows)) { item in
                            ThreadView(clip:clip,item:item,base:page ?? source,usePublic:usePublic,posted:posted[item.id] ?? []) {
                                target = item
                                focused = true
                            }.disabled(posting).id(item.id)
                        }
                        if busy { ProgressView() }
                        else if let problem {
                            Text(problem).foregroundStyle(.secondary)
                            if !disabled { Button("Try again") { Task { await load() } } }
                        } else if cursor != nil {
                            Button("More comments") { Task { await load() } }
                        } else if rows.isEmpty { Text("No comments yet").foregroundStyle(.secondary) }
                        Link("View conversation in YouTube",destination:clip.link)
                    }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
                }
                .onChange(of:rows.count) { old,_ in
                    if old == 0,sort == .relevance,let focusID { reader.scrollTo(focusID,anchor:.top) }
                }
                .oledList()
                .scrollDismissesKeyboard(.interactively)
            }
            .safeAreaInset(edge:.bottom) {
                if account.connected && !disabled && !usePublic {
                    if account.canWrite { composer }
                    else { Text("Enable YouTube actions in Settings to post.").font(.footnote).padding() }
                }
            }
            .navigationTitle("Comments").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(posting) }
            .task(id:sort == .recent) {
                cursor = nil
                rows = []
                page = nil
                started = false
                usePublic = false
                if sort != .recent,let initial {
                    apply(initial)
                    rows = initial.discussion.rows
                    cursor = initial.discussion.next
                } else { await load() }
            }
            .accountProblem($postError)
        }
        .interactiveDismissDisabled(posting)
        .presentationDetents([.medium,.large])
    }

    private var composer: some View {
        VStack(alignment:.leading,spacing:6) {
            if let title = account.channel?.snippet.title { Text("Posting as " + title).font(.caption.bold()).lineLimit(1) }
            if let target {
                HStack {
                    Text("Replying to \(target.author)").font(.caption).lineLimit(1)
                    Spacer()
                    Button("Cancel reply",systemImage:"xmark") { self.target = nil; draft = "" }.labelStyle(.iconOnly)
                }
            }
            HStack(alignment:.bottom) {
                TextField(target == nil ? "Comment on YouTube…" : "Reply on YouTube…",text:$draft,axis:.vertical)
                    .lineLimit(1...5).focused($focused).textFieldStyle(.roundedBorder)
                if posting { ProgressView() }
                else {
                    Button("Post") { Task { await send() } }
                        .buttonStyle(.glassProminent)
                        .disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || draft.count > 10000)
                }
            }
        }.disabled(posting).padding().background(.bar)
    }

    private func send() async {
        let text = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !posting, !text.isEmpty, text.count <= 10000 else { return }
        posting = true
        defer { posting = false }
        do {
            let row = try await account.post(video:clip.id,parent:target?.id,text:text)
            if let target { posted[target.id,default:[]].append(row) }
            else { rows.insert(row,at:0) }
            draft = ""
            target = nil
            focused = false
        } catch { postError = error.localizedDescription }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let result:DiscussionPage
            if !started {
                let first = try await DiscussionStart.load(clip:clip,source:source,account:account,sort:sort)
                try Task.checkCancellation()
                apply(first)
                result = first.discussion
            } else if !usePublic {
                result = try await account.discussion(video:clip.id,parent:nil,cursor:cursor,sort:sort)
            } else {
                guard let base = page,base.commentsToken != nil else { return }
                let next = try await Catalog.shared.page(.related(clip.id),after:base,comments:true)
                try Task.checkCancellation()
                page = next
                result = DiscussionPage(rows:next.discussion,next:next.commentsToken)
            }
            try Task.checkCancellation()
            var seen = Set(rows.map(\.id))
            rows += result.rows.filter { seen.insert($0.id).inserted }
            cursor = cursor == result.next ? nil : result.next
        } catch AccountError.disabled {
            disabled = true
            problem = AccountError.disabled.localizedDescription
        } catch {
            if !Task.isCancelled { problem = "Comments unavailable. Try opening YouTube." }
        }
    }

    private func apply(_ start:DiscussionStart) {
        started = true
        page = start.page
        usePublic = start.usePublic
    }
}

private struct ThreadView: View {
    let clip:Clip
    let item:DiscussionItem
    let base:Page
    let usePublic:Bool
    let posted:[DiscussionItem]
    let reply:() -> Void
    @Environment(YouTubeAccount.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false
    @State private var rows:[DiscussionItem] = []
    @State private var cursor:String?
    @State private var started = false
    @State private var busy = false
    @State private var problem:String?

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            comment(item)
            HStack {
                if account.connected && account.canWrite && !usePublic {
                    Button("Reply",action:reply)
                }
                if item.replies > 0 || item.token != nil || !posted.isEmpty {
                    let count = item.replies + posted.count
                    Button(expanded ? "Hide replies" : count == 0 ? "Show replies" : count == 1 ? "1 reply" : "\(count) replies") {
                        expanded.toggle()
                        if expanded && !started { Task { await load() } }
                    }
                }
            }.font(.subheadline.bold()).buttonStyle(.borderless)
            if expanded {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(posted) { comment($0) }
                    ForEach(rows.filter { row in !posted.contains { $0.id == row.id } }) { comment($0) }
                    if busy { ProgressView() }
                    else if let problem {
                        Text(problem).font(.caption)
                        Button("Retry replies") { Task { await load() } }.buttonStyle(.borderless)
                    } else if cursor != nil {
                        Button("More replies") { Task { await load() } }.buttonStyle(.borderless)
                    } else if rows.isEmpty && posted.isEmpty { Text("No visible replies").font(.caption) }
                }.padding(.leading,18)
            }
        }.padding(.vertical,6)
        .onChange(of:posted.count) { _,_ in
            expanded = true
            if !started && item.replies > 0 { Task { await load() } }
        }
    }
    private func comment(_ row:DiscussionItem) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(row.author).font(.caption.bold()).foregroundStyle(.secondary)
            if !row.text.isEmpty {
                Text(row.linkedText()).font(.callout)
                    .environment(\.openURL,OpenURLAction { url in
                        guard url.scheme == "tuba-comment",url.host == "time",
                              let seconds = Double(url.lastPathComponent),playback.current?.id == clip.id else { return .discarded }
                        playback.seek(seconds)
                        dismiss()
                        return .handled
                    })
            }
            if let imageURL = row.imageURL {
                CommentImageView(url:imageURL)
                    .padding(.vertical,2)
            }
            HStack(spacing:14) {
                Label(row.likes?.formatted() ?? "—",systemImage:"hand.thumbsup")
                    .accessibilityLabel(row.likes.map { "\($0) likes" } ?? "Like count unavailable")
                Label(row.dislikes?.formatted() ?? "—",systemImage:"hand.thumbsdown")
                    .accessibilityLabel(row.dislikes.map { "\($0) dislikes" } ?? "Dislike count unavailable")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
    private func load() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let result:DiscussionPage
            if TubaApp.testing && item.token == "fixture" {
                result = DiscussionPage(rows:[DiscussionItem(id:"reply",author:"Tuba",text:"First reply")])
            } else if account.connected && !usePublic {
                result = try await account.discussion(video:clip.id,parent:item.id,cursor:cursor)
            } else {
                var previous = base
                previous.commentsToken = cursor ?? item.token
                let next = try await Catalog.shared.page(.related(clip.id),after:previous,comments:true)
                result = DiscussionPage(rows:next.discussion,next:next.commentsToken)
            }
            var seen = Set(rows.map(\.id))
            rows += result.rows.filter { seen.insert($0.id).inserted }
            started = true
            cursor = cursor == result.next ? nil : result.next
        } catch { problem = error.localizedDescription }
    }
}
