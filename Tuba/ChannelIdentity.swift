import SwiftUI

struct ChannelInfo: Codable,Hashable,Sendable {
    var photo:URL?
    var count:String?
    static func photoURL(_ raw:String?) -> URL? {
        guard let raw,!raw.isEmpty else { return nil }
        let normalized = raw.hasPrefix("//") ? "https:" + raw : raw
        guard let url = URL(string:normalized),url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host.hasSuffix(".ggpht.com") || host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".ytimg.com") else { return nil }
        return url
    }

    func merging(_ incoming:ChannelInfo?) -> ChannelInfo {
        guard let incoming else { return self }
        return ChannelInfo(photo:incoming.photo ?? photo,count:incoming.count ?? count)
    }

    static func header(_ raw:Any) -> Self {
        let avatar = FeedParser.first("avatar",in:raw) ?? FeedParser.first("avatarViewModel",in:raw)
        var info = parse(avatar)
        let count = FeedParser.text(FeedParser.first("subscriberCountText",in:raw))
        if !count.isEmpty { info.count = count }
        if let rows = FeedParser.first("metadataRows",in:raw) as? [ObjectMap] {
            for row in rows {
                for part in row["metadataParts"] as? [ObjectMap] ?? [] {
                    let text = FeedParser.text(part["text"])
                    if text.lowercased().contains("subscriber") { info.count = text }
                }
            }
        }
        return info
    }

    static func parse(_ raw:Any?) -> Self {
        let images = (FeedParser.first("thumbnails",in:raw) ?? FeedParser.first("sources",in:raw)) as? [ObjectMap]
        let photo = images?.compactMap { photoURL($0["url"] as? String) }.last
        let count = FeedParser.text(FeedParser.first("subscriberCountText",in:raw))
        return Self(photo:photo,count:count.isEmpty ? nil : count)
    }
}

private struct ChannelBatch:Decodable {
    struct Row:Decodable {
        struct Snippet:Decodable {
            struct Thumbnail:Decodable { let url:String }
            let thumbnails:[String:Thumbnail]?
        }
        struct Statistics:Decodable {
            let subscriberCount:String?
            let hiddenSubscriberCount:Bool?
        }
        let id:String
        let snippet:Snippet?
        let statistics:Statistics?
        var info:ChannelInfo {
            let thumbs = snippet?.thumbnails
            let photo = ChannelInfo.photoURL((thumbs?["default"] ?? thumbs?["medium"] ?? thumbs?["high"])?.url)
            var count:String?
            if statistics?.hiddenSubscriberCount != true, let raw = statistics?.subscriberCount,let n = Int(raw) {
                count = n.formatted(.number.notation(.compactName)) + (n == 1 ? " subscriber" : " subscribers")
            }
            return ChannelInfo(photo:photo,count:count)
        }
    }
    let items:[Row]
}

// Coalesce channel lookups for visible cards and keep results in memory only.
@MainActor @Observable
final class ChannelDirectory {
    static let shared = ChannelDirectory()
    private(set) var records:[String:ChannelInfo] = [:]
    @ObservationIgnored private var pending = Set<String>()
    @ObservationIgnored private var requested = Set<String>()
    @ObservationIgnored private var worker:Task<Void,Never>?

    @ObservationIgnored private var publicLookups = Set<String>()
    @ObservationIgnored private var activeLookups = 0

    @ObservationIgnored private var insertionOrder:[String] = []
    @ObservationIgnored private var inserted:[String:Date] = [:]

    private func remember(_ id:String) {
        let now = Date()
        if let date = inserted[id] {
            guard now.timeIntervalSince(date) >= 12 * 3600 else { return }
            insertionOrder.removeAll { $0 == id }
            records[id] = nil
            requested.remove(id)
            publicLookups.remove(id)
        }
        inserted[id] = now
        insertionOrder.append(id)
        if insertionOrder.count > 512 {
            let oldest = insertionOrder.removeFirst()
            inserted[oldest] = nil
            records[oldest] = nil
            requested.remove(oldest)
            publicLookups.remove(oldest)
        }
    }

    func request(_ clip:Clip,account:YouTubeAccount,allowPublic:Bool) async {
        let id = clip.channelID
        guard !id.isEmpty else { return }
        remember(id)
        if let info = clip.creator {
            let merged = records[id]?.merging(info) ?? info
            if records[id] != merged { records[id] = merged }
        }
        if let existing = records[id], existing.photo != nil, existing.count != nil { return }
        guard !TubaApp.testing, !requested.contains(id) else { return }
        if !account.connected {
            let needsFetch = records[id]?.photo == nil || records[id]?.count == nil
            guard allowPublic, needsFetch, ResourcePolicy.shared.allowSpeculativeMedia,
                  id.range(of:"^UC[A-Za-z0-9_-]{22}$",options:.regularExpression) != nil else { return }
            // Avoid fetching a channel page for each thumbnail during a fast scroll.
            do {
                try await Task.sleep(for:.milliseconds(850))
                while activeLookups >= 2 { try await Task.sleep(for:.milliseconds(200)) }
                guard !Task.isCancelled,publicLookups.insert(id).inserted else { return }
                activeLookups += 1
                defer { activeLookups -= 1 }
                let page = try await Catalog.shared.page(.channel(id))
                if let info = page.creator {
                    remember(id)
                    records[id] = records[id]?.merging(info) ?? info
                }
            } catch { if Task.isCancelled { publicLookups.remove(id) } }
            return
        }
        pending.insert(id)
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while !pending.isEmpty {
                try? await Task.sleep(for:.milliseconds(120))
                let ids = Array(pending.prefix(50))
                pending.subtract(ids)
                requested.formUnion(ids)
                do {
                    let data = try await account.api("channels",["part":"snippet,statistics",
                        "id":ids.joined(separator:","),"maxResults":"50",
                        "fields":"items(id,snippet(thumbnails),statistics(subscriberCount,hiddenSubscriberCount))"])
                    let response = try JSONDecoder().decode(ChannelBatch.self,from:data)
                    for row in response.items {
                        remember(row.id)
                        records[row.id] = records[row.id]?.merging(row.info) ?? row.info
                    }
                } catch { requested.subtract(ids) }
            }
        }
    }
}

struct ChannelIdentity:View {
    let clip:Clip
    var compact = false
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) private var library
    var body:some View {
        let info = ChannelDirectory.shared.records[clip.channelID]
        let photo = info?.photo ?? clip.creator?.photo
        let count = info?.count ?? clip.creator?.count
        let size:CGFloat = compact ? 26 : 38
        HStack(spacing:compact ? 7 : 10) {
            CachedArtwork(url:photo,size:.avatar) {
                Circle().fill(.secondary.opacity(0.2)).overlay {
                    Text(String(clip.channel.prefix(1)).uppercased()).font(.caption.bold())
                }
            }.frame(width:size,height:size).clipShape(Circle()).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:1) {
                Text(clip.channel).font(compact ? .caption.weight(.medium) : .subheadline.bold()).lineLimit(1)
                if let count { Text(count).font(compact ? .caption2 : .caption).foregroundStyle(.secondary).lineLimit(1) }
            }.multilineTextAlignment(.leading)
        }
        .task(id:clip.channelID + account.sessionID.uuidString) {
            guard !clip.channelID.isEmpty else { return }
            do { try await Task.sleep(for:.milliseconds(120)) } catch { return }
            await ChannelDirectory.shared.request(clip,account:account,allowPublic:!library.privateMode)
        }
    }
}
