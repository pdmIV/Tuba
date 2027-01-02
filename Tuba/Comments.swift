import SwiftUI

struct DiscussionItem: Identifiable, Sendable {
    let id:String
    let author:String
    var authorChannelID:String? = nil
    let text:String
    var replies = 0
    var token:String?
    var likes:Int?
    var dislikes:Int?
    var published:Date?
    var playbackSeconds:Double?
    var imageURL:URL?
    var isPinned = false
    var pinnedLabel:String? = nil
    var isHeartedByCreator = false
    let timestamps:[CommentTimestamp]

    init(id:String,author:String,authorChannelID:String? = nil,text:String,replies:Int = 0,token:String? = nil,likes:Int? = nil,
         dislikes:Int? = nil,published:Date? = nil,imageURL:URL? = nil,isPinned:Bool = false,
         pinnedLabel:String? = nil,isHeartedByCreator:Bool = false,playbackSeconds:Double? = nil) {
        self.id = id
        self.author = author
        self.authorChannelID = authorChannelID
        self.text = text
        self.replies = replies
        self.token = token
        self.likes = likes
        self.dislikes = dislikes
        self.published = published
        self.playbackSeconds = playbackSeconds
        self.imageURL = imageURL
        self.isPinned = isPinned
        self.pinnedLabel = pinnedLabel
        self.isHeartedByCreator = isHeartedByCreator
        timestamps = CommentTimestamp.matches(text)
    }

    func linkedText(thread:Bool = false,highlight:Color? = nil) -> AttributedString {
        var result = AttributedString()
        var start = text.startIndex
        for stamp in timestamps {
            result += fragment(text[start..<stamp.range.lowerBound],thread:thread)
            var link = AttributedString(String(text[stamp.range]))
            link.link = URL(string:"tuba-comment://time/\(stamp.seconds)")
            if let highlight { link.foregroundColor = highlight }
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

// Only accept explicit offsets attached to this comment. Publication dates,
// arbitrary nested links and generic timestamp fields aren't playback positions.
enum CommentPosition {
    private enum Key:String,CodingKey,CaseIterable {
        case videoOffsetTimeMsec, videoOffsetMs, playbackTimeMs, videoTimestampMs
        case videoOffsetSeconds, playbackTimeSeconds, videoTimestampSeconds

        func seconds(_ value:Double) -> Double? {
            guard value.isFinite,value >= 0 else { return nil }
            return rawValue.hasSuffix("Seconds") ? value : value / 1000
        }
    }

    static func seconds(in fields:ObjectMap) -> Double? {
        for key in Key.allCases {
            guard let raw = fields[key.rawValue] else { continue }
            let value:Double?
            if let string = raw as? String { value = Double(string) }
            else if let number = raw as? NSNumber,String(cString:number.objCType) != "c" { value = number.doubleValue }
            else { continue }
            if let value,let seconds = key.seconds(value) { return seconds }
        }
        return nil
    }

    static func seconds(from decoder:Decoder) -> Double? {
        guard let fields = try? decoder.container(keyedBy:Key.self) else { return nil }
        for key in fields.allKeys {
            let value = (try? fields.decode(Double.self,forKey:key))
                ?? (try? fields.decode(String.self,forKey:key)).flatMap(Double.init)
            if let value,let seconds = key.seconds(value) { return seconds }
        }
        return nil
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
    var discussion:DiscussionPage
    var page:Page?
    var usePublic = false
    var total:Int?
    // Each position lives in one 20-second bucket. A seek or playback tick
    // visits just the current bucket and its two neighbors.
    private var moments:[Int:[(time:Double,index:Int)]] = [:]

    init(discussion:DiscussionPage,page:Page? = nil,usePublic:Bool = false,total:Int? = nil) {
        self.discussion = discussion
        self.page = page
        self.usePublic = usePublic
        self.total = total ?? page?.commentCount
        indexRows(from:0)
    }

    private mutating func indexRows(from first:Int) {
        for index in first..<discussion.rows.count {
            let row = discussion.rows[index]
            if let time = row.playbackSeconds,time.isFinite,time >= 0,time < 1e9 {
                moments[Int(time / 20),default:[]].append((time,index))
            }
            for stamp in row.timestamps {
                moments[stamp.seconds / 20,default:[]].append((Double(stamp.seconds),index))
            }
        }
    }

    mutating func append(_ rows:[DiscussionItem],next:String?) {
        let first = discussion.rows.count
        discussion.rows.append(contentsOf:rows)
        discussion.next = next
        indexRows(from:first)
    }

    mutating func prepend(_ row:DiscussionItem) {
        discussion.rows.insert(row,at:0)
        moments.removeAll(keepingCapacity:true)
        indexRows(from:0)
    }

    var countLabel:String? {
        if let total { return total.formatted(.number.notation(.compactName)) }
        return discussion.rows.isEmpty ? nil : "\(discussion.rows.count.formatted()) loaded"
    }

    @MainActor static func load(clip:Clip,source:Page,account:YouTubeAccount,sort:DiscussionSort = .relevance) async throws -> Self {
        if TubaApp.testing && !Clip.valid(clip.id) {
            return Self(discussion:DiscussionPage(rows:[DiscussionItem(id:"thread",author:"Tuba",text:"First comment",replies:1,token:"fixture")]))
        }
        if account.connected {
            do {
                var apiPage = try await account.discussion(video:clip.id,parent:nil,cursor:nil,sort:sort)
                var total = source.commentCount
                // YouTube Data API v3 omits pinned and creator-heart metadata; enrich best-effort from the public page.
                if sort == .relevance {
                    var base = source
                    if base.commentsToken == nil {
                        base = (try? await Catalog.shared.page(.related(clip.id))) ?? base
                    }
                    total = total ?? base.commentCount
                    if base.commentsToken != nil,
                       let publicPage = try? await Catalog.shared.page(.related(clip.id),after:base,comments:true) {
                        total = total ?? publicPage.commentCount
                        apiPage.enrichMetadata(from:publicPage.discussion,floatPinned:true)
                    }
                }
                if total == nil,sort == .relevance,!Task.isCancelled {
                    total = try? await account.videoCommentCount(clip.id)
                }
                return Self(discussion:apiPage,total:total)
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
                return Self(discussion:DiscussionPage(rows:result.discussion,next:result.commentsToken),page:result,usePublic:true,total:next.commentCount ?? base.commentCount)
            }
        }
        return Self(discussion:DiscussionPage(rows:next.discussion,next:next.commentsToken),page:next,usePublic:true,total:next.commentCount ?? base.commentCount)
    }

    func featured(at seconds:Double,duration:Double,keeping currentID:String? = nil) -> DiscussionItem? {
        guard seconds.isFinite,seconds >= 0,seconds < 1e9 else { return discussion.rows.first }
        let bucket = Int(seconds / 20)
        var winner:Int?
        var best = Double.infinity
        for key in (bucket - 1)...(bucket + 1) {
            guard let entries = moments[key] else { continue }
            for (time,index) in entries {
                let gap = abs(time - seconds)
                guard gap <= 20,duration <= 0 || time <= duration else { continue }
                let row = discussion.rows[index]
                var score = gap + min(3,Double(index) * 0.15)
                score -= min(2,log10(Double(max(0,row.likes ?? 0)) + 1))
                if row.isPinned || row.isHeartedByCreator { score -= 1 }
                if row.id == currentID { score -= 2 }
                if score < best || (score == best && index < (winner ?? Int.max)) {
                    best = score
                    winner = index
                }
            }
        }
        return winner.map { discussion.rows[$0] } ?? discussion.rows.first
    }
}

struct DiscussionPage: Sendable {
    var rows:[DiscussionItem]
    var next:String?

    private struct Comment:Decodable {
        struct Snippet:Decodable {
            struct AuthorChannel:Decodable { let value:String? }
            let authorDisplayName:String?
            let authorChannelId:AuthorChannel?
            let textDisplay:String?
            let textOriginal:String?
            let likeCount:Int?
            let dislikeCount:Int?
            let publishedAt:String?
            let imageUrl:String?
        }
        let id:String
        let snippet:Snippet
        let playbackSeconds:Double?
        private enum CodingKeys:CodingKey { case id,snippet }
        init(from decoder:Decoder) throws {
            let fields = try decoder.container(keyedBy:CodingKeys.self)
            id = try fields.decode(String.self,forKey:.id)
            let payload = try fields.superDecoder(forKey:.snippet)
            snippet = try Snippet(from:payload)
            playbackSeconds = CommentPosition.seconds(from:payload)
        }
        var row:DiscussionItem {
            let channelID = snippet.authorChannelId?.value.flatMap { $0.hasPrefix("UC") ? $0 : nil }
            return DiscussionItem(id:id,author:snippet.authorDisplayName ?? "YouTube",authorChannelID:channelID,
                                  text:snippet.textOriginal ?? snippet.textDisplay ?? "",likes:snippet.likeCount,
                                  dislikes:snippet.dislikeCount,published:snippet.publishedAt.flatMap(Clip.publication),
                                  imageURL:CommentMedia.trusted(snippet.imageUrl),playbackSeconds:playbackSeconds)
        }
    }

    mutating func enrichMetadata(from publicRows:[DiscussionItem],floatPinned:Bool = false) {
        let meta = Dictionary(publicRows.compactMap { row -> (String,DiscussionItem)? in
            guard row.isPinned || row.isHeartedByCreator || row.authorChannelID != nil || row.playbackSeconds != nil else { return nil }
            return (row.id,row)
        },uniquingKeysWith:{ first,_ in first })
        guard !meta.isEmpty else { return }
        for index in rows.indices {
            guard let source = meta[rows[index].id] else { continue }
            if rows[index].authorChannelID == nil { rows[index].authorChannelID = source.authorChannelID }
            if rows[index].playbackSeconds == nil { rows[index].playbackSeconds = source.playbackSeconds }
            if source.isPinned {
                rows[index].isPinned = true
                rows[index].pinnedLabel = source.pinnedLabel ?? rows[index].pinnedLabel ?? "Pinned"
            }
            if source.isHeartedByCreator {
                rows[index].isHeartedByCreator = true
            }
        }
        if floatPinned,let pinnedIndex = rows.firstIndex(where:\.isPinned),pinnedIndex > 0 {
            let pinned = rows.remove(at:pinnedIndex)
            rows.insert(pinned,at:0)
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

    @concurrent static func decodePage(_ data:Data,replies:Bool) async throws -> Self {
        try Task.checkCancellation()
        return try parse(data,replies:replies)
    }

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
    func videoCommentCount(_ id:String) async throws -> Int? {
        let data = try await api("videos",["part":"statistics","id":id,"fields":"items(statistics/commentCount)"])
        let root = try JSONSerialization.jsonObject(with:data) as? ObjectMap
        let first = (root?["items"] as? [ObjectMap])?.first
        let statistics = first?["statistics"] as? ObjectMap
        return (statistics?["commentCount"] as? String).flatMap { Int($0) }
    }

    func discussion(video:String,parent:String?,cursor:String?,sort:DiscussionSort = .relevance) async throws -> DiscussionPage {
        var fields = ["part":"snippet","textFormat":"plainText","maxResults":parent == nil ? "100" : "30"]
        if let parent { fields["parentId"] = parent }
        else { fields["videoId"] = video; fields["order"] = sort == .recent ? "time" : "relevance" }
        fields["pageToken"] = cursor
        let data = try await api(parent == nil ? "commentThreads" : "comments",fields)
        try Task.checkCancellation()
        return try await DiscussionPage.decodePage(data,replies:parent != nil)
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

struct DiscussionFeedState: Sendable {
    var rows:[DiscussionItem] = []
    var cursor:String?

    mutating func append(_ page:DiscussionPage) -> Int {
        var seen = Set(rows.map(\.id))
        let fresh = page.rows.filter { seen.insert($0.id).inserted }
        rows += fresh
        if let next = page.next,next != cursor,!fresh.isEmpty {
            cursor = next
        } else {
            cursor = nil
        }
        return fresh.count
    }

    mutating func reset() {
        rows = []
        cursor = nil
    }
}

// One relevance feed per active video/account. Scrolling and playback share
// in-flight requests, but background work never instantiates any media views.
@MainActor @Observable
final class DiscussionBuffer {
    private var video:String?
    private var session:UUID?
    private var snapshot:DiscussionStart?
    @ObservationIgnored private var ids = Set<String>()
    @ObservationIgnored private var visited = Set<String>()
    @ObservationIgnored private var pending:Task<DiscussionStart,Error>?

    func value(for id:String,account:YouTubeAccount) -> DiscussionStart? {
        video == id && session == account.sessionID ? snapshot : nil
    }

    func reset() {
        pending?.cancel()
        pending = nil
        snapshot = nil
        ids.removeAll()
        visited.removeAll()
        video = nil
        session = nil
    }

    func load(clip:Clip,source:Page,account:YouTubeAccount,after cursor:String?) async throws -> DiscussionStart {
        try Task.checkCancellation()
        if video != clip.id || session != account.sessionID {
            reset()
            video = clip.id
            session = account.sessionID
        }
        if let snapshot,cursor == nil || cursor != snapshot.discussion.next { return snapshot }
        if let pending { return try await pending.value }
        let task = Task<DiscussionStart,Error> { [self] in
            try Task.checkCancellation()
            if let cursor,snapshot != nil {
                let batch:DiscussionPage
                var continuation:Page?
                if snapshot?.usePublic == true,let base = snapshot?.page {
                    let page = try await Catalog.shared.page(.related(clip.id),after:base,comments:true)
                    continuation = page
                    batch = DiscussionPage(rows:page.discussion,next:page.commentsToken)
                } else {
                    batch = try await account.discussion(video:clip.id,parent:nil,cursor:cursor)
                }
                try Task.checkCancellation()
                guard session == account.sessionID,video == clip.id else { throw CancellationError() }
                // Commit only after success so retries can reuse the same cursor.
                visited.insert(cursor)
                let fresh = batch.rows.filter { ids.insert($0.id).inserted }
                let next:String? = batch.next.flatMap { visited.contains($0) || $0.isEmpty ? nil : $0 }
                snapshot?.page = continuation
                if snapshot?.total == nil { snapshot?.total = continuation?.commentCount }
                snapshot?.append(fresh,next:next)
            } else {
                let first = try await DiscussionStart.load(clip:clip,source:source,account:account)
                try Task.checkCancellation()
                guard session == account.sessionID,video == clip.id else { throw CancellationError() }
                ids = Set(first.discussion.rows.map(\.id))
                snapshot = first
            }
            guard let snapshot else { throw CancellationError() }
            return snapshot
        }
        pending = task
        defer { if pending == task { pending = nil } }
        return try await task.value
    }

    func record(_ row:DiscussionItem,for id:String,account:YouTubeAccount) {
        guard video == id,session == account.sessionID else { return }
        if ids.insert(row.id).inserted { snapshot?.prepend(row) }
    }

    func prefetch(clip:Clip,player:Playback,account:YouTubeAccount) async {
        guard !Task.isCancelled else { return }
        if video != clip.id || session != account.sessionID || player.isLive { reset() }
        guard Clip.valid(clip.id),!player.isLive else { return }
        let policy = ResourcePolicy.shared
        do {
            if clip.short {
                // Don't compete with the first frame or short-lived swipes.
                repeat {
                    try await Task.sleep(for:.seconds(4))
                    guard player.current?.id == clip.id,!player.isLive else { return }
                } while !policy.allowSpeculativeMedia || !player.playing || player.buffering
            }
            let source = await player.discussionSource(for:clip.id)
            try Task.checkCancellation()
            guard player.current?.id == clip.id,!player.isLive else { return }
            _ = try await load(clip:clip,source:source,account:account,after:nil)
            while snapshot?.discussion.next != nil {
                // Slow down on cellular, on Shorts, and for very large discussions.
                // Explicit scrolling still joins or starts the next request immediately.
                let delay = policy.isExpensiveNetwork || clip.short ? 8 : (ids.count >= 5000 ? 5 : 2)
                try await Task.sleep(for:.seconds(delay))
                guard player.current?.id == clip.id,!player.isLive,session == account.sessionID,
                      let cursor = snapshot?.discussion.next else { return }
                guard player.playing,!player.buffering,policy.allowSpeculativeMedia,
                      UIApplication.shared.applicationState == .active else { continue }
                _ = try await load(clip:clip,source:source,account:account,after:cursor)
            }
        } catch {
            // Leave the last good cursor available for an explicit scroll/retry.
        }
    }
}

struct CommentsView: View {
    let clip:Clip
    let source:Page
    let buffer:DiscussionBuffer
    var focusID:String?
    var detents:Set<PresentationDetent> = [.medium,.large]
    @Environment(\.dismiss) private var dismiss
    @State private var posting = false

    var body: some View {
        let singleDetent = detents.count == 1
        let interactionDetent:PresentationDetent = singleDetent ? (detents.first ?? .medium) : .medium
        NavigationStack {
            CommentsPanelContent(clip:clip,source:source,buffer:buffer,focusID:focusID,
                                 inline:false,translucent:true,posting:$posting,onTimestampSeek:{ dismiss() })
                .navigationTitle("Comments").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() }.disabled(posting) }
                .toolbarBackground(.hidden,for:.navigationBar)
        }
        .interactiveDismissDisabled(posting)
        .presentationDetents(detents)
        .presentationBackgroundInteraction(.enabled(upThrough:interactionDetent))
        .presentationContentInteraction(singleDetent ? .scrolls : .automatic)
        .presentationDragIndicator(singleDetent ? .visible : .automatic)
        .presentationBackground {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color(.systemBackground).opacity(0.24)
            }
        }
    }
}

struct CommentsInlinePanel: View {
    let clip:Clip
    let source:Page
    let buffer:DiscussionBuffer
    var focusID:String?
    let close:() -> Void
    @State private var posting = false
    @State private var loadedCount = 0
    @Environment(YouTubeAccount.self) private var account

    private var countLabel:String? {
        if let total = buffer.value(for:clip.id,account:account)?.total ?? source.commentCount {
            return total.formatted(.number.notation(.compactName))
        }
        return loadedCount > 0 ? "\(loadedCount.formatted()) loaded" : nil
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Text("Comments").font(.headline)
                if let countLabel {
                    Text(countLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal,7)
                        .padding(.vertical,2)
                        .background(.quaternary,in:Capsule())
                }
                Spacer(minLength:0)
                Button("Close comments",systemImage:"xmark.circle.fill",action:close)
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width:44,height:44)
                    .contentShape(Rectangle())
                    .disabled(posting)
            }
            .padding(.leading,16)
            .padding(.trailing,6)
            .padding(.vertical,4)
            Divider()
            CommentsPanelContent(clip:clip,source:source,buffer:buffer,focusID:focusID,
                                 inline:true,posting:$posting,onCountChange:{ loadedCount = $0 })
        }
        .oledCanvas()
    }
}

private struct CommentsPanelContent: View {
    let clip:Clip
    let source:Page
    let buffer:DiscussionBuffer
    var focusID:String?
    var inline:Bool
    var translucent:Bool = false
    @Binding var posting:Bool
    var onTimestampSeek:(() -> Void)? = nil
    var onCountChange:((Int) -> Void)? = nil

    @Environment(YouTubeAccount.self) private var account
    @Environment(Playback.self) private var playback
    @State private var state = DiscussionFeedState()
    @State private var page:Page?
    @State private var busy = false
    @State private var problem:String?
    @State private var target:DiscussionItem?
    @State private var draft = ""
    @State private var disabled = false
    @State private var usePublic = false
    @State private var started = false
    @State private var sort = DiscussionSort.relevance
    @State private var posted:[String:[DiscussionItem]] = [:]
    @State private var postError:String?
    @State private var scrolledToFocus = false
    @FocusState private var focused:Bool

    private var ordered:[DiscussionItem] { sort.order(state.rows) }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    controlsHeader
                        .padding(.horizontal,16)
                        .padding(.top,10)
                        .padding(.bottom,8)
                    Divider()

                    ForEach(ordered.enumerated(),id:\.element.id) { index,item in
                        ThreadView(clip:clip,item:item,base:page ?? source,usePublic:usePublic,
                                   posted:posted[item.id] ?? [],onTimestampSeek:onTimestampSeek) {
                            target = item
                            focused = true
                        }
                        .padding(.horizontal,16)
                        .padding(.vertical,10)
                        .disabled(posting)
                        .id(item.id)
                        .onAppear {
                            if index >= max(0,state.rows.count - 3) {
                                triggerLoadMore()
                            }
                        }
                        Divider().padding(.leading,58)
                    }

                    footer
                        .frame(maxWidth:.infinity)
                        .padding(.horizontal,16)
                        .padding(.vertical,16)
                }
            }
            .modifier(FeedScrollFeedback())
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(translucent ? .hidden : .automatic)
            .modifier(CommentsCanvasModifier(translucent:translucent))
            .onChange(of:state.rows.count) { _,count in
                onCountChange?(count)
                if !scrolledToFocus,count > 0,sort == .relevance,let focusID {
                    scrolledToFocus = true
                    withAnimation(.easeOut(duration:0.2)) {
                        reader.scrollTo(focusID,anchor:.top)
                    }
                }
            }
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
            if account.connected && !disabled && !usePublic {
                if account.canWrite { composer }
                else {
                    HStack(spacing:8) {
                        Image(systemName:"info.circle").foregroundStyle(.secondary)
                        Text("Enable YouTube actions in Settings to post.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer(minLength:0)
                    }
                    .padding(.horizontal,16)
                    .padding(.vertical,10)
                    .modifier(CommentsChromeBackground(translucent:translucent))
                    .overlay(alignment:.top) { Divider() }
                }
            }
        }
        .task(id:sort == .recent) {
            state.reset()
            onCountChange?(0)
            page = nil
            started = false
            usePublic = false
            problem = nil
            scrolledToFocus = false
            await load()
        }
        .onChange(of:buffer.value(for:clip.id,account:account)?.discussion.rows.count) { _,_ in
            // Append only. Leave a visible likes/recency sort untouched.
            guard started,!busy,sort == .relevance,let latest = buffer.value(for:clip.id,account:account) else { return }
            merge(latest)
        }
        .onChange(of:sort) { previous,sort in
            if previous == .likes,sort == .relevance,let latest = buffer.value(for:clip.id,account:account) { merge(latest) }
        }
        .accountProblem($postError)
    }

    private var controlsHeader: some View {
        VStack(alignment:.leading,spacing:8) {
            Picker("Sort comments",selection:$sort) {
                ForEach(DiscussionSort.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(busy || posting)

            if sort == .likes {
                Text("Sorted by likes among loaded comments.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if usePublic && account.connected {
                Text("Showing public comments. YouTube account actions are temporarily unavailable.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if busy {
            HStack(spacing:8) {
                ProgressView().controlSize(.small)
                Text(state.rows.isEmpty ? "Loading comments…" : "Loading more comments…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if let problem {
            VStack(spacing:8) {
                Text(problem).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if !disabled {
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
            }
        } else if state.cursor != nil {
            ProgressView()
                .controlSize(.small)
                .task(id:state.cursor) { await load() }
        } else if state.rows.isEmpty {
            VStack(spacing:8) {
                Image(systemName:"bubble.left.and.bubble.right")
                    .font(.title2).foregroundStyle(.tertiary)
                Text("No comments yet").font(.subheadline).foregroundStyle(.secondary)
                Link("View conversation in YouTube",destination:clip.link)
                    .font(.caption)
            }
            .padding(.vertical,16)
        } else {
            VStack(spacing:6) {
                Text("End of loaded comments").font(.caption).foregroundStyle(.tertiary)
                Link("View conversation in YouTube",destination:clip.link)
                    .font(.caption)
            }
        }
    }

    private var composer: some View {
        VStack(alignment:.leading,spacing:6) {
            if let target {
                HStack(spacing:6) {
                    Image(systemName:"arrowshape.turn.up.left.fill").font(.caption2).foregroundStyle(.secondary)
                    Text("Replying to \(target.author)").font(.caption.weight(.medium)).lineLimit(1)
                    Spacer()
                    Button("Cancel reply",systemImage:"xmark.circle.fill") {
                        self.target = nil
                        draft = ""
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal,10)
                .padding(.vertical,5)
                .background(.quaternary,in:.rect(cornerRadius:8))
            } else if focused,let title = account.channel?.snippet.title {
                Text("Posting as " + title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(alignment:.bottom,spacing:8) {
                if let title = account.channel?.snippet.title,!title.isEmpty {
                    CommentAvatar(name:title,size:30)
                        .padding(.bottom,4)
                }
                TextField(target == nil ? "Add a comment…" : "Add a reply…",text:$draft,axis:.vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .padding(.horizontal,12)
                    .padding(.vertical,8)
                    .tubaCardBackground(in:.rect(cornerRadius:18),composer:true)
                if posting {
                    ProgressView()
                        .frame(width:34,height:34)
                } else {
                    let trimmed = draft.trimmingCharacters(in:.whitespacesAndNewlines)
                    let valid = !trimmed.isEmpty && draft.count <= 10_000
                    Button { Task { await send() } } label: {
                        Image(systemName:"arrow.up.circle.fill")
                            .font(.system(size:30))
                            .foregroundStyle(valid ? Color.accentColor : Color.secondary.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .disabled(!valid)
                    .accessibilityLabel(target == nil ? "Post comment" : "Post reply")
                    .padding(.bottom,2)
                }
            }
            if draft.count >= 9_000 {
                Text("\(draft.count) / 10,000")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(draft.count > 10_000 ? .red : .secondary)
                    .frame(maxWidth:.infinity,alignment:.trailing)
            }
        }
        .disabled(posting)
        .padding(.horizontal,12)
        .padding(.vertical,10)
        .modifier(CommentsChromeBackground(translucent:translucent))
        .overlay(alignment:.top) { Divider() }
    }

    private func triggerLoadMore() {
        guard !busy,started,state.cursor != nil,problem == nil else { return }
        Task { await load() }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !posting, !text.isEmpty, text.count <= 10_000 else { return }
        posting = true
        defer { posting = false }
        do {
            let position = playback.current?.id == clip.id ? playback.elapsed : nil
            var row = try await account.post(video:clip.id,parent:target?.id,text:text)
            if let target { posted[target.id,default:[]].append(row) }
            else {
                row.playbackSeconds = row.playbackSeconds ?? position
                state.rows.insert(row,at:0)
                buffer.record(row,for:clip.id,account:account)
                onCountChange?(state.rows.count)
            }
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
            if sort != .recent {
                let latest = try await buffer.load(clip:clip,source:source,account:account,after:state.cursor)
                try Task.checkCancellation()
                merge(latest)
                return
            }
            let result:DiscussionPage
            if !started {
                let first = try await DiscussionStart.load(clip:clip,source:source,account:account,sort:sort)
                try Task.checkCancellation()
                apply(first)
                result = first.discussion
            } else if !usePublic {
                guard let cursor = state.cursor else { return }
                result = try await account.discussion(video:clip.id,parent:nil,cursor:cursor,sort:sort)
            } else {
                guard let base = page,base.commentsToken != nil else { return }
                let next = try await Catalog.shared.page(.related(clip.id),after:base,comments:true)
                try Task.checkCancellation()
                page = next
                result = DiscussionPage(rows:next.discussion,next:next.commentsToken)
            }
            try Task.checkCancellation()
            _ = state.append(result)
            onCountChange?(state.rows.count)
        } catch AccountError.disabled {
            disabled = true
            problem = AccountError.disabled.localizedDescription
        } catch {
            if !Task.isCancelled {
                problem = state.rows.isEmpty
                    ? "Comments unavailable. Try opening YouTube."
                    : "Couldn’t load more comments."
            }
        }
    }

    private func merge(_ start:DiscussionStart) {
        apply(start)
        state.rows = start.discussion.rows
        state.cursor = start.discussion.next
        onCountChange?(state.rows.count)
    }

    private func apply(_ start:DiscussionStart) {
        started = true
        page = start.page
        usePublic = start.usePublic
    }
}

private struct CommentsCanvasModifier: ViewModifier {
    let translucent:Bool
    func body(content:Content) -> some View {
        if translucent {
            content.background(.clear)
        } else {
            content.oledCanvas()
        }
    }
}

private struct CommentsChromeBackground: ViewModifier {
    let translucent:Bool
    func body(content:Content) -> some View {
        if translucent {
            content.background(.ultraThinMaterial)
        } else {
            content.background(.bar)
        }
    }
}

struct CommentAvatar: View {
    let name:String
    var size:CGFloat = 32

    private static let palette:[Color] = [.blue,.indigo,.purple,.pink,.orange,.teal,.green,.mint]

    private var tint:Color {
        let hash = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return Self.palette[abs(hash) % Self.palette.count]
    }

    private var initial:String {
        let clean = name.trimmingCharacters(in:CharacterSet(charactersIn:"@ ").union(.whitespacesAndNewlines))
        return String(clean.prefix(1)).uppercased()
    }

    var body:some View {
        Circle()
            .fill(tint.opacity(0.22))
            .frame(width:size,height:size)
            .overlay {
                Text(initial.isEmpty ? "?" : initial)
                    .font(.system(size:size * 0.42,weight:.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }
}

private struct ThreadView: View {
    let clip:Clip
    let item:DiscussionItem
    let base:Page
    let usePublic:Bool
    let posted:[DiscussionItem]
    var onTimestampSeek:(() -> Void)? = nil
    let reply:() -> Void
    @AppStorage("timestampRGB") private var timestampRGB = Palette.red
    @Environment(YouTubeAccount.self) private var account
    @Environment(Playback.self) private var playback
    @State private var expanded = false
    @State private var rows:[DiscussionItem] = []
    @State private var cursor:String?
    @State private var started = false
    @State private var busy = false
    @State private var problem:String?

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            comment(item,avatarSize:32)
            HStack(spacing:16) {
                if account.connected && account.canWrite && !usePublic {
                    Button("Reply",action:reply)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if item.replies > 0 || item.token != nil || !posted.isEmpty {
                    let count = item.replies + posted.count
                    Button {
                        withAnimation(.easeOut(duration:0.18)) { expanded.toggle() }
                        if expanded && !started { Task { await load() } }
                    } label: {
                        HStack(spacing:4) {
                            Image(systemName:expanded ? "chevron.up" : "chevron.down")
                                .font(.caption2.bold())
                            Text(expanded ? "Hide replies" : count == 0 ? "Show replies" : count == 1 ? "1 reply" : "\(count) replies")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .buttonStyle(.borderless)
            .padding(.leading,42)

            if expanded {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(posted) { comment($0,avatarSize:24) }
                    ForEach(rows.filter { row in !posted.contains { $0.id == row.id } }) { comment($0,avatarSize:24) }
                    if busy { ProgressView().controlSize(.small) }
                    else if let problem {
                        HStack(spacing:8) {
                            Text(problem).font(.caption).foregroundStyle(.secondary)
                            Button("Retry") { Task { await load() } }.font(.caption.bold()).buttonStyle(.borderless)
                        }
                    } else if cursor != nil {
                        Button("Load more replies") { Task { await load() } }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .buttonStyle(.borderless)
                    } else if rows.isEmpty && posted.isEmpty {
                        Text("No visible replies").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading,14)
                .overlay(alignment:.leading) {
                    Rectangle().fill(.quaternary).frame(width:2).padding(.vertical,2)
                }
                .padding(.leading,42)
            }
        }
        .onChange(of:posted.count) { _,_ in
            expanded = true
            if !started && item.replies > 0 { Task { await load() } }
        }
    }

    private func relativeAge(_ date:Date) -> String {
        RelativeDateLabel.abbreviated.localizedString(for:date,relativeTo:Date())
    }

    private func comment(_ row:DiscussionItem,avatarSize:CGFloat) -> some View {
        HStack(alignment:.top,spacing:10) {
            CommentAvatar(name:row.author,size:avatarSize)
            VStack(alignment:.leading,spacing:4) {
                if row.isPinned {
                    Label(row.pinnedLabel ?? "Pinned",systemImage:"pin.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing:6) {
                    if let channelID = row.authorChannelID,channelID.hasPrefix("UC") {
                        NavigationLink {
                            ChannelView(owner:Clip(id:"",title:row.author,channel:row.author,channelID:channelID))
                        } label: {
                            Text(row.author)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens \(row.author) channel")
                    } else {
                        Text(row.author)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let published = row.published {
                        Text(relativeAge(published))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength:0)
                }
                if !row.text.isEmpty {
                    let highlight = Palette.color(timestampRGB)
                    Text(row.linkedText(highlight:highlight))
                        .font(.subheadline)
                        .lineSpacing(2)
                        .tint(highlight)
                        .textSelection(.enabled)
                        .environment(\.openURL,OpenURLAction { url in
                            guard url.scheme == "tuba-comment",url.host == "time",
                                  let seconds = Double(url.lastPathComponent),playback.current?.id == clip.id else { return .discarded }
                            playback.seek(seconds)
                            onTimestampSeek?()
                            return .handled
                        })
                }
                if let imageURL = row.imageURL {
                    CommentImageView(url:imageURL)
                        .padding(.vertical,2)
                }
                HStack(spacing:14) {
                    if let likes = row.likes {
                        Label(likes.formatted(.number.notation(.compactName)),systemImage:"hand.thumbsup")
                            .accessibilityLabel("\(likes) likes")
                    } else {
                        Label("—",systemImage:"hand.thumbsup")
                            .accessibilityLabel("Like count unavailable")
                    }
                    if let dislikes = row.dislikes {
                        Label(dislikes.formatted(.number.notation(.compactName)),systemImage:"hand.thumbsdown")
                            .accessibilityLabel("\(dislikes) dislikes")
                    }
                    if row.isHeartedByCreator {
                        HStack(spacing:3) {
                            Image(systemName:"heart.fill")
                                .foregroundStyle(.red)
                            Text("Creator")
                        }
                        .accessibilityElement(children:.ignore)
                        .accessibilityLabel("Liked by creator")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top,1)
            }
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
