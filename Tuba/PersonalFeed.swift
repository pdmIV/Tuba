import Foundation

// Keep the Takeout index separate. A large import should cost one lookup per
// candidate, never a copy of the entire history for each page or badge.
struct WatchIndex:Sendable {
    let local:Set<String>
    let imported:Set<String>

    init(local:Set<String>, imported:Set<String>) {
        self.local = local
        self.imported = imported
    }

    init(_ library:LibraryData, imported:Set<String>) {
        self.local = library.watchedIDs ?? Set(library.history.map(\.id))
        self.imported = imported
    }

    func seen(_ id:String) -> Bool { local.contains(id) || imported.contains(id) }

    func showsNew(_ clip:Clip,paused:Bool) -> Bool {
        !paused && clip != .sample && !seen(clip.id)
    }

    func allows(_ id:String,personal:Bool) -> Bool { !personal || !seen(id) }
}

struct FeedWindow {
    var page = Page()
    var channels:[FeedChannel] = []
    var notice:String?
    var recommendation:FlowResult?
    var fromReserve = false
    var youtubeHome = false
    var youtubeShortShelves = false

    // Commit rows and pagination together. A failed refresh must not consume
    // channel seeds or invalidate the previous continuation.
    mutating func commit(_ incoming:FeedWindow,more:Bool,hasVisibleRows:Bool) -> Bool {
        if !more && incoming.page.clips.isEmpty && hasVisibleRows { return false }
        var next = incoming
        if more {
            var ids = Set(page.clips.map(\.id))
            let additions = incoming.page.clips.filter { ids.insert($0.id).inserted }
            next.page.clips = page.clips + additions
            let added = Set(additions.map(\.id))
            next.page.homeShelves = page.homeShelves + incoming.page.homeShelves.compactMap { shelf in
                let members = shelf.ids.filter { added.contains($0) }
                return members.isEmpty ? nil : HomeShelf(title:shelf.title,ids:members)
            }
            if !incoming.fromReserve && page.token == next.page.token { next.page.token = nil }
        }
        self = next
        return true
    }
}

struct FeedKey: Hashable {
    let session:UUID
    let feed:Feed
    let account:UUID?
    var flow = false
    var discover = false
    var homeMode:HomeMode?
    var homeProfile:UUID?
}

struct FeedChannel:Sendable,Hashable {
    let id:String
    let title:String
}

struct VideoBatch:Decodable {
    struct Item:Decodable {
        struct Snippet:Decodable {
            let channelId:String
            let channelTitle:String
            let title:String?
            let publishedAt:String?
        }
        let id:String
        let snippet:Snippet
    }
    let items:[Item]
}

enum PersonalFeed {
    static func channels(subscriptions:[FeedChannel],liked:[FeedChannel]) -> [FeedChannel] {
        var seen = Set<String>()
        var ordered:[FeedChannel] = []
        for index in 0..<max(subscriptions.count,liked.count) {
            for source in [subscriptions,liked] where index < source.count {
                let item = source[index]
                if item.id.hasPrefix("UC"), seen.insert(item.id).inserted { ordered.append(item) }
            }
        }
        return ordered
    }

    // Retain two high-affinity channels and advance through the remaining
    // subscriptions and likes. Only use IDs still in the current account.
    static func refreshChannels(_ channels:[FeedChannel],remaining:[FeedChannel]) -> [FeedChannel] {
        let pending = Set(remaining.map(\.id))
        let tail = channels.dropFirst(2)
        let current = Dictionary(uniqueKeysWithValues:tail.map { ($0.id,$0) })
        return Array(channels.prefix(2)) + remaining.compactMap { current[$0.id] }
            + tail.filter { !pending.contains($0.id) }
    }

    static func localChannels(_ clips:[Clip]) -> [FeedChannel] {
        var seen = Set<String>()
        return clips.compactMap { clip in
            guard clip.channelID.hasPrefix("UC"),seen.insert(clip.channelID).inserted else { return nil }
            return FeedChannel(id:clip.channelID,title:clip.channel)
        }
    }

    static func rank(_ clips:[Clip],watched:WatchIndex,hidden:Set<String>) -> [Clip] {
        var seen = Set<String>()
        var counts = [String:Int]()
        let unique = clips.filter { !hidden.contains($0.id) && !watched.seen($0.id) && seen.insert($0.id).inserted }
        let scored = unique.enumerated().map { i,clip -> (Clip,Int,Double,Int) in
            let n = counts[clip.channelID,default:0]
            counts[clip.channelID] = n + 1
            let age = clip.published.map { -$0.timeIntervalSinceNow } ?? Double(Following.age(clip.detail))
            return (clip,n,age,i)
        }
        return scored.sorted { ($0.1,$0.2,$0.3) < ($1.1,$1.2,$1.3) }.map { $0.0 }
    }

    static func uploads(_ channels:[FeedChannel],shorts:Bool) async -> [Clip] {
        await withTaskGroup(of:(Int,[Clip]).self) { group in
            for (index,channel) in channels.enumerated() {
                group.addTask {
                    guard !Task.isCancelled else { return (index,[]) }
                    let feed:Feed = shorts ? .channelShorts(channel.id) : .channel(channel.id)
                    guard let page = try? await Catalog.shared.page(feed) else { return (index,[]) }
                    let clips = page.clips.filter { $0.short == shorts }.prefix(6).map { video in
                        var clip = video
                        clip.channelID = channel.id
                        clip.channel = channel.title
                        if let creator = page.creator { clip.creator = creator }
                        return clip
                    }
                    return (index,clips)
                }
            }
            var batches = [(Int,[Clip])]()
            for await batch in group { batches.append(batch) }
            return batches.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
    }
}

extension YouTubeAccount {
    func seeds() async throws -> [FeedChannel] {
        var subscriptions = [FeedChannel]()
        var cursor:String?
        repeat {
            var fields = ["part":"snippet","mine":"true","maxResults":"50","order":"relevance",
                          "fields":"nextPageToken,items(id,snippet(title,resourceId(channelId)))"]
            fields["pageToken"] = cursor
            let data = try await api("subscriptions",fields)
            let page = try JSONDecoder().decode(ChannelPage.self,from:data)
            subscriptions += page.items.compactMap { entry in
                guard let id = entry.snippet.resourceId?.channelId else { return nil }
                return FeedChannel(id:id,title:entry.snippet.title)
            }
            if cursor == page.nextPageToken { break }
            cursor = page.nextPageToken
        } while cursor != nil && subscriptions.count < 250
        var liked = [FeedChannel]()
        if let data = try? await api("videos",["part":"snippet","myRating":"like","maxResults":"50",
                                               "fields":"items(id,snippet(channelId,channelTitle))"]),
           let videos = try? JSONDecoder().decode(VideoBatch.self,from:data) {
            for row in videos.items {
                liked.append(FeedChannel(id:row.snippet.channelId,title:row.snippet.channelTitle))
            }
        }
        try Task.checkCancellation()
        return PersonalFeed.channels(subscriptions:subscriptions,liked:liked)
    }

    // Reel sequence entries often provide only an ID. Fetch titles and
    // creators in a single batch, retaining the sequence order on API failure.
    func describeShorts(_ clips:[Clip]) async -> [Clip] {
        let missing = clips.filter { $0.channel.isEmpty || $0.shortTitle == nil }
        guard !missing.isEmpty, !Task.isCancelled,
              let data = try? await api("videos",["part":"snippet","id":missing.prefix(50).map(\.id).joined(separator:","),
                    "fields":"items(id,snippet(channelId,channelTitle,title,publishedAt))"]),
              let videos = try? JSONDecoder().decode(VideoBatch.self,from:data) else { return clips }
        var snippets = [String:VideoBatch.Item.Snippet]()
        for video in videos.items { snippets[video.id] = video.snippet }
        return clips.map { clip in
            guard let item = snippets[clip.id] else { return clip }
            var value = clip
            if let title = item.title, !title.isEmpty { value.title = title }
            value.channelID = item.channelId
            value.channel = item.channelTitle
            if let date = item.publishedAt { value.published = Clip.publication(date) }
            return value
        }
    }

    func dates(_ clips:[Clip],includeRelative:Bool = false) async -> [Clip] {
        let missing = clips.filter { $0.published == nil && $0.live != true && Clip.valid($0.id) && (includeRelative || $0.ageLabel.isEmpty) }
        guard !missing.isEmpty else { return clips }
        var byID = [String:Date]()
        for offset in stride(from:0,to:missing.count,by:50) {
            let ids = missing.dropFirst(offset).prefix(50).map(\.id).joined(separator:",")
            guard !Task.isCancelled,
                  let data = try? await api("videos",["part":"snippet","id":ids,
                        "fields":"items(id,snippet(channelId,channelTitle,publishedAt))"]),
                  let videos = try? JSONDecoder().decode(VideoBatch.self,from:data) else { break }
            for entry in videos.items {
                if let date = entry.snippet.publishedAt { byID[entry.id] = Clip.publication(date) }
            }
        }
        return clips.map { value in
            var clip = value
            if let date = byID[value.id] { clip.published = date }
            return clip
        }
    }
}
