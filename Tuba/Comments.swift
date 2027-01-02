import SwiftUI

struct DiscussionItem: Identifiable, Sendable, Codable {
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
    // Ranges belong to the decoded String and must be computed again on read.
    var timestamps:[CommentTimestamp] = []
    private enum CodingKeys:String,CodingKey {
        case id,author,authorChannelID,text,replies,token,likes,dislikes,published,playbackSeconds
        case imageURL,isPinned,pinnedLabel,isHeartedByCreator
    }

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

    private func precedes(_ lhs:DiscussionItem,_ rhs:DiscussionItem) -> Bool {
        switch self {
        case .relevance: false
        case .likes: (lhs.likes ?? -1) > (rhs.likes ?? -1)
        case .recent: (lhs.published ?? .distantPast) > (rhs.published ?? .distantPast)
        }
    }

    func order(_ items:[DiscussionItem]) -> [DiscussionItem] {
        self == .relevance ? items : items.sorted(by:precedes)
    }

    func merging(_ incoming:ArraySlice<DiscussionItem>,into existing:[DiscussionItem]) -> [DiscussionItem] {
        guard !incoming.isEmpty else { return existing }
        let batch = order(Array(incoming))
        var merged = [DiscussionItem]()
        merged.reserveCapacity(existing.count + batch.count)
        var index = 0
        for row in batch {
            while index < existing.count && !precedes(row,existing[index]) {
                merged.append(existing[index])
                index += 1
            }
            merged.append(row)
        }
        merged.append(contentsOf:existing.dropFirst(index))
        return merged
    }
}

struct DiscussionStart: Sendable {
    var discussion:DiscussionPage
    var page:Page?
    var usePublic = false
    var total:Int?
    var loaded:Int?
    // Each position lives in one 20-second bucket. A seek or playback tick
    // visits just the current bucket and its two neighbors.
    private var front = 0
    private var highlights:[Int] = []
    private var moments:[Int:[(time:Double,index:Int)]] = [:]

    init(discussion:DiscussionPage,page:Page? = nil,usePublic:Bool = false,total:Int? = nil) {
        self.discussion = discussion
        self.page = page
        self.usePublic = usePublic
        self.total = total ?? page?.commentCount
        indexRows(from:0)
    }

    private mutating func indexRows(from first:Int,end:Int? = nil) {
        for position in first..<(end ?? discussion.rows.count) {
            let row = discussion.rows[position]
            let index = position - front
            if position < 24,row.timestamps.isEmpty,row.playbackSeconds == nil {
                if index < 0 { highlights.insert(index,at:0) }
                else { highlights.append(index) }
            }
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
        front += 1
        indexRows(from:0,end:1)
    }

    var countLabel:String? {
        if let total { return total.formatted(.number.notation(.compactName)) }
        let count = loaded ?? discussion.rows.count
        return count == 0 ? nil : "\(count.formatted()) loaded"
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

    func featured(at seconds:Double,duration:Double,keeping currentID:String? = nil,recent:[String] = [],rotateFallback:Bool = false) -> DiscussionItem? {
        guard seconds.isFinite,seconds >= 0,seconds < 1e9 else { return discussion.rows.first }
        let bucket = Int(seconds / 20)
        var winner:Int?
        var best = Double.infinity
        for key in (bucket - 1)...(bucket + 1) {
            guard let entries = moments[key] else { continue }
            for (time,keyIndex) in entries {
                let index = keyIndex + front
                let gap = abs(time - seconds)
                guard gap <= 20,duration <= 0 || time <= duration else { continue }
                let row = discussion.rows[index]
                var score = gap + min(3,Double(index) * 0.15)
                score -= min(2,log10(Double(max(0,row.likes ?? 0)) + 1))
                if row.isPinned || row.isHeartedByCreator { score -= 1 }
                if row.id == currentID { score -= 2 }
                else if recent.contains(row.id) { score += 4 }
                if score < best || (score == best && index < (winner ?? Int.max)) {
                    best = score
                    winner = index
                }
            }
        }
        if let winner { return discussion.rows[winner] }
        // Anchor untimed highlights to playback, so pauses keep the same text
        // and the same seek always lands on the same highlight.
        if rotateFallback,seconds >= 45,!highlights.isEmpty {
            return discussion.rows[highlights[Int(seconds / 45) % highlights.count] + front]
        }
        return discussion.rows.first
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

    private var seen = Set<String>()

    mutating func insert(_ row:DiscussionItem) {
        if seen.insert(row.id).inserted { rows.insert(row,at:0) }
    }

    mutating func append(_ page:DiscussionPage,allowOverlap:Bool = false) -> Int {
        let fresh = page.rows.filter { seen.insert($0.id).inserted }
        rows += fresh
        if let next = page.next,next != cursor,allowOverlap || !fresh.isEmpty {
            cursor = next
        } else {
            cursor = nil
        }
        return fresh.count
    }

    mutating func reset() {
        rows = []
        seen.removeAll()
        cursor = nil
    }
}

struct DiscussionPacing {
    // Cluster sequential continuations near a media buffer refill when possible.
    // With a full buffer, a deadline still allows progress between refills.
    static func pages(elapsed:Double,delay:Double,refilled:Bool,expensive:Bool,
                      short:Bool,reading:Bool,ahead:Double?) -> Int {
        guard elapsed >= delay else { return 0 }
        if reading { return 1 }
        if short { return 0 }
        let interval = max(expensive ? 20.0 : 6.0,delay * 2)
        guard elapsed >= interval && (refilled || elapsed >= interval + (expensive ? 12 : 4)) else { return 0 }
        return (ahead ?? 0) >= 8 && !expensive ? 3 : 2
    }

    static func delay(ahead:Double?,remaining:Double,expensive:Bool,short:Bool,reading:Bool,
                      count:Int,timed:Int,requestTime:Double) -> Double? {
        if let ahead,ahead < min(remaining,short ? 1 : 3) { return nil }
        let density = Double(timed) / Double(max(1,count))
        var seconds = reading ? 0.75 : (count < 500 ? 1.5 : 3.0)
        if !reading && count >= 1000 && density < 0.01 { seconds *= 2 }
        if !reading && count >= 5000 { seconds *= 2 }
        if (ahead ?? 10) < 6 { seconds *= 2 }
        if expensive || short { seconds = max(seconds,reading ? 4 : 10) }
        return max(seconds,min(30,requestTime * 2))
    }
}

@MainActor
final class DiscussionEntry {
    let video:String
    let session:UUID
    let privateMode:Bool
    let archive:DiscussionArchive
    var size = DiscussionArchive.Size()
    var visited = Set<String>()
    var page:Page?
    var usePublic = false
    var total:Int?
    var next:String?
    var ready = false
    var posted:[DiscussionItem] = []
    var overflow:[DiscussionItem] = []
    var storageFailed = false
    var lastRequest:Double = 0
    var count:Int { size.rows + overflow.count }
    var canPrefetch:Bool {
        !storageFailed && size.bytes < (privateMode ? 6 : 96) * 1024 * 1024
    }

    init(video:String,session:UUID,privateMode:Bool) {
        self.video = video
        self.session = session
        self.privateMode = privateMode
        archive = DiscussionArchive(memory:privateMode)
    }

    func matches(_ id:String,_ account:YouTubeAccount,_ mode:Bool) -> Bool {
        video == id && session == account.sessionID && privateMode == mode
    }

    func accept(_ batch:DiscussionPage,continuation:Page?,cursor:String?) async throws {
        if !storageFailed {
            do { size = try await archive.append(batch.rows) }
            catch is CancellationError { throw CancellationError() }
            catch { storageFailed = true }
        }
        // If the scratch volume fills, keep the current page and switch to
        // explicit scrolling. Previously committed pages remain readable.
        if storageFailed { overflow.append(contentsOf:batch.rows) }
        if let cursor { visited.insert(cursor) }
        next = batch.next.flatMap { $0.isEmpty || visited.contains($0) ? nil : $0 }
        if let continuation {
            total = total ?? continuation.commentCount
            page = Page(endpoint:continuation.endpoint,version:continuation.version,
                        visitor:continuation.visitor,commentsToken:next)
        }
        ready = true
    }

    func rows(after offset:Int) async throws -> [DiscussionItem] {
        if offset < size.rows { return try await archive.page(after:offset) }
        return Array(overflow.dropFirst(offset - size.rows).prefix(100))
    }

    func window(at seconds:Int) async throws -> DiscussionStart {
        var rows = size.rows > 0 ? try await archive.window(around:seconds) : []
        rows.append(contentsOf:overflow.prefix(100))
        var seen = Set<String>()
        rows = (posted + rows).filter { seen.insert($0.id).inserted }
        var result = DiscussionStart(discussion:DiscussionPage(rows:rows,next:next),page:page,usePublic:usePublic,total:total)
        result.loaded = count + posted.count
        return result
    }
}

// Idle entries retain only the continuation and their temporary database.
@MainActor
enum RecentDiscussions {
    private(set) static var entries:[(entry:DiscussionEntry,expires:TimeInterval)] = []
    private static var expiry:Task<Void,Never>?
    static var now:TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func trim(activeBytes:Int = 0,slots:Int = 10,at time:TimeInterval? = nil) {
        let cutoff = time ?? now
        entries.removeAll { $0.expires <= cutoff }
        var bytes = entries.reduce(activeBytes) { $0 + $1.entry.size.bytes }
        while !entries.isEmpty && (entries.count > slots || bytes > 100 * 1024 * 1024) {
            bytes -= entries.removeFirst().entry.size.bytes
        }
    }

    static func park(_ entry:DiscussionEntry) {
        guard entry.ready,!entry.privateMode,!entry.storageFailed else { return }
        entries.removeAll { $0.entry.video == entry.video && $0.entry.session == entry.session }
        Task { await entry.archive.releaseWindow() }
        entries.append((entry,now + 1800))
        trim()
        if expiry == nil {
            expiry = Task {
                while let deadline = entries.first?.expires {
                    do { try await Task.sleep(for:.seconds(max(0,deadline - now))) } catch { return }
                    trim()
                }
                expiry = nil
            }
        }
    }

    static func take(_ id:String,session:UUID,privateMode:Bool) -> DiscussionEntry {
        trim()
        if !privateMode,let i = entries.firstIndex(where:{ $0.entry.video == id && $0.entry.session == session }) {
            return entries.remove(at:i).entry
        }
        trim(slots:9)
        return DiscussionEntry(video:id,session:session,privateMode:privateMode)
    }

    static func clear() {
        expiry?.cancel()
        expiry = nil
        entries.removeAll()
    }
}

@MainActor @Observable
final class DiscussionBuffer {
    private var entry:DiscussionEntry?
    private var snapshot:DiscussionStart?
    @ObservationIgnored private var pending:Task<Void,Error>?
    @ObservationIgnored private var windowID = UUID()
    @ObservationIgnored private var position = 0
    @ObservationIgnored private var readingUntil:TimeInterval = 0
    private static var cooldown:TimeInterval = 0

    static func clearRecent(memoryWarning:Bool = false) {
        RecentDiscussions.clear()
        if memoryWarning { cooldown = RecentDiscussions.now + 60 }
    }

    func value(for id:String,account:YouTubeAccount) -> DiscussionStart? {
        entry?.video == id && entry?.session == account.sessionID ? snapshot : nil
    }

    func reset(retain:Bool = true) {
        pending?.cancel()
        pending = nil
        windowID = UUID()
        if retain,let entry { RecentDiscussions.park(entry) }
        entry = nil
        snapshot = nil
        readingUntil = 0
        position = 0
    }

    func invalidateIfNeeded(account:YouTubeAccount,privateMode:Bool) {
        if let entry,!entry.matches(entry.video,account,privateMode) { reset(retain:false) }
        Self.clearRecent()
    }

    private func activate(_ clip:Clip,account:YouTubeAccount,player:Playback) throws -> DiscussionEntry {
        try Task.checkCancellation()
        guard player.current?.id == clip.id,!player.isLive else { throw CancellationError() }
        let mode = player.library.privateMode
        if let entry,entry.matches(clip.id,account,mode) { return entry }
        reset(retain:entry?.session == account.sessionID && entry?.privateMode == mode)
        let active = RecentDiscussions.take(clip.id,session:account.sessionID,privateMode:mode)
        entry = active
        position = Self.anchor(player.elapsed)
        return active
    }

    static func anchor(_ seconds:Double) -> Int {
        guard seconds.isFinite,seconds >= 0,seconds < 1e9 else { return 0 }
        return Int(seconds / 15) * 15
    }

    func reposition(video:String,at anchor:Int) async {
        guard let entry,entry.video == video,position != anchor else { return }
        position = anchor
        if entry.ready { try? await refresh(entry) }
    }

    private func refresh(_ active:DiscussionEntry) async throws {
        guard entry === active else { throw CancellationError() }
        let ticket = UUID()
        windowID = ticket
        let result = try await active.window(at:position)
        guard entry === active,windowID == ticket else { return }
        snapshot = result
    }

    private func fetch(_ active:DiscussionEntry,clip:Clip,source:Page,account:YouTubeAccount,player:Playback,updateWindow:Bool = true) async throws {
        try Task.checkCancellation()
        guard active === entry else { throw CancellationError() }
        if let pending { return try await pending.value }
        let task = Task<Void,Error> { [self] in
            let began = RecentDiscussions.now
            let cursor = active.next
            let batch:DiscussionPage
            let continuation:Page?
            if !active.ready {
                let first = try await DiscussionStart.load(clip:clip,source:source,account:account)
                batch = first.discussion
                continuation = first.page
                active.total = first.total
                active.usePublic = first.usePublic
            } else if let cursor {
                if active.usePublic,let base = active.page {
                    let page = try await Catalog.shared.page(.related(clip.id),after:base,comments:true)
                    batch = DiscussionPage(rows:page.discussion,next:page.commentsToken)
                    continuation = page
                } else {
                    batch = try await account.discussion(video:clip.id,parent:nil,cursor:cursor)
                    continuation = nil
                }
            } else { return }
            try Task.checkCancellation()
            guard active === entry,active.matches(clip.id,account,player.library.privateMode) else { throw CancellationError() }
            active.lastRequest = RecentDiscussions.now - began
            try await active.accept(batch,continuation:continuation,cursor:cursor)
            try Task.checkCancellation()
            guard active === entry else { throw CancellationError() }
            RecentDiscussions.trim(activeBytes:active.size.bytes,slots:9)
            position = Self.anchor(player.elapsed)
            if updateWindow { try await refresh(active) }
        }
        pending = task
        defer { if pending == task { pending = nil } }
        try await task.value
    }

    // A reader consumes locally cached pages before requesting more from YouTube.
    func read(clip:Clip,source:Page,account:YouTubeAccount,player:Playback,offset:Int,focus:String?) async throws -> (DiscussionStart,Int) {
        let active = try activate(clip,account:account,player:player)
        readingUntil = RecentDiscussions.now + 20
        if !active.ready || (offset >= active.count && active.next != nil) {
            try await fetch(active,clip:clip,source:source,account:account,player:player)
        }
        if snapshot == nil { try await refresh(active) }
        var rows = try await active.rows(after:offset)
        try Task.checkCancellation()
        guard active === entry,active.matches(clip.id,account,player.library.privateMode) else { throw CancellationError() }
        let end = offset + rows.count
        if offset == 0 {
            rows.insert(contentsOf:active.posted,at:0)
            if let focus,!rows.contains(where:{ $0.id == focus }),
               let featured = snapshot?.discussion.rows.first(where:{ $0.id == focus }) {
                rows.insert(featured,at:0)
            }
        }
        let next = end < active.count ? "cached-\(end)" : active.next
        return (DiscussionStart(discussion:DiscussionPage(rows:rows,next:next),page:active.page,
                                usePublic:active.usePublic,total:active.total),end)
    }

    func record(_ row:DiscussionItem,for id:String,account:YouTubeAccount) {
        guard let entry,entry.video == id,entry.session == account.sessionID else { return }
        entry.posted.insert(row,at:0)
        snapshot?.prepend(row)
        snapshot?.loaded = entry.count + entry.posted.count
    }

    func prefetch(clip:Clip,player:Playback,account:YouTubeAccount) async {
        guard !Task.isCancelled else { return }
        if player.isLive || !Clip.valid(clip.id) { reset(); return }
        let policy = ResourcePolicy.shared
        do {
            let active = try activate(clip,account:account,player:player)
            if active.ready { try await refresh(active) }
            if clip.short && !active.ready {
                let settled = RecentDiscussions.now + 4
                for await _ in player.discussionTicks() {
                    guard active === entry,player.current?.id == clip.id,!player.isLive else { return }
                    if active.ready || (RecentDiscussions.now >= settled && policy.allowSpeculativeMedia &&
                       player.playing && !player.buffering && UIApplication.shared.applicationState == .active) { break }
                }
                try Task.checkCancellation()
                guard active === entry,player.current?.id == clip.id else { return }
            }
            if !active.ready {
                try await player.waitForStartup(clip.id)
                guard active === entry,player.error == nil else { return }
                let source = await player.discussionSource(for:clip.id)
                try Task.checkCancellation()
                guard active === entry,player.current?.id == clip.id,!player.isLive else { return }
                if !active.ready { try await fetch(active,clip:clip,source:source,account:account,player:player) }
            }
            guard active.next != nil,active.canPrefetch,!Task.isCancelled else { return }
            var last = RecentDiscussions.now
            for await _ in player.discussionTicks() {
                guard !Task.isCancelled,active === entry,active.matches(clip.id,account,player.library.privateMode),
                      player.current?.id == clip.id,!player.isLive,active.next != nil,active.canPrefetch else { return }
                let now = RecentDiscussions.now
                let reading = now < readingUntil
                if clip.short && !reading { continue }
                guard now >= Self.cooldown,player.playing,!player.buffering,!player.loading,
                      policy.allowSpeculativeMedia,UIApplication.shared.applicationState == .active else { continue }
                let time = player.elapsed
                let range = player.buffered.first { $0.contains(time) }
                if range == nil && !player.buffered.isEmpty { continue }
                let rate = max(0.1,Double(player.speed))
                let ahead = range.map { ($0.upperBound - time) / rate }
                let remaining = player.duration > 0 ? (player.duration - time) / rate : .infinity
                guard let delay = DiscussionPacing.delay(ahead:ahead,remaining:remaining,
                    expensive:policy.isExpensiveNetwork,short:clip.short,reading:reading,
                    count:active.count,timed:active.size.timed,requestTime:active.lastRequest) else { continue }
                let pages = DiscussionPacing.pages(elapsed:now-last,delay:delay,refilled:player.hasRecentBufferGrowth,
                    expensive:policy.isExpensiveNetwork,short:clip.short,reading:reading,ahead:ahead)
                guard pages > 0 else { continue }
                for index in 0..<pages {
                    guard active === entry,active.next != nil,active.canPrefetch,player.playing,!player.buffering,
                          player.current?.id == clip.id,policy.allowSpeculativeMedia,
                          UIApplication.shared.applicationState == .active else { break }
                    if index > 0 && (active.lastRequest > 1.5 || RecentDiscussions.now < readingUntil) { break }
                    try await fetch(active,clip:clip,source:Page(),account:account,player:player,updateWindow:false)
                }
                try await refresh(active)
                last = RecentDiscussions.now
                if active.next == nil || !active.canPrefetch { return }
            }
        } catch {
            // Publish completed pages even if a later request in the batch failed.
            if !Task.isCancelled,let active = entry,active.ready,player.current?.id == clip.id,
               active.matches(clip.id,account,player.library.privateMode) {
                try? await refresh(active)
            }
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
        let count = max(loadedCount,buffer.value(for:clip.id,account:account)?.loaded ?? 0)
        return count > 0 ? "\(count.formatted()) loaded" : nil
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
    @State private var offset = 0
    @State private var sortedRows:[DiscussionItem] = []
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

    private var ordered:[DiscussionItem] { sort == .relevance ? state.rows : sortedRows }

    private func updateOrder(appended:Int? = nil) {
        if sort == .relevance { sortedRows = [] }
        else if let appended,sortedRows.count + appended == state.rows.count {
            sortedRows = sort.merging(state.rows.suffix(appended),into:sortedRows)
        } else { sortedRows = sort.order(state.rows) }
    }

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
            offset = 0
            sortedRows = []
            onCountChange?(0)
            page = nil
            started = false
            usePublic = false
            problem = nil
            scrolledToFocus = false
            await load()
        }
        .onChange(of:sort) { _,_ in updateOrder() }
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
                state.insert(row)
                updateOrder()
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
                let (latest,end) = try await buffer.read(clip:clip,source:source,account:account,
                                                         player:playback,offset:offset,focus:focusID)
                try Task.checkCancellation()
                apply(latest)
                offset = end
                let added = state.append(latest.discussion,allowOverlap:true)
                updateOrder(appended:added)
                onCountChange?(state.rows.count)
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
            let added = state.append(result)
            updateOrder(appended:added)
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
