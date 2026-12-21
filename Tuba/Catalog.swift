import Foundation

struct Clip: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var title: String
    var channel = ""
    var channelID = ""
    var length = ""
    var detail = ""
    var short = false
    var published: Date?
    var creator:ChannelInfo?
    var live:Bool?
    var category:String?
    var views:Int?
    var likes:Int?
    static func publication(_ raw:String) -> Date? {
        let value = raw.count == 10 ? raw + "T00:00:00Z" : raw
        return try? Date.ISO8601FormatStyle().parse(value)
    }
    var ageLabel:String {
        if let published {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            return formatter.localizedString(for:published,relativeTo:Date())
        }
        return detail.components(separatedBy:" · ").first { $0.contains("ago") } ?? ""
    }
    var metadata:String {
        guard published != nil else { return detail }
        return (detail.components(separatedBy:" · ").filter { !$0.isEmpty && !$0.contains("ago") } + [ageLabel]).joined(separator:" · ")
    }
    var thumbnail: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg") }
    var link: URL { URL(string: "https://youtu.be/\(id)")! }
    static let sample = Clip(id: "sample", title: "Bip Bop", channel: "Apple HLS test stream")
    static func valid(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy {
            switch $0 {
            case 45, 48...57, 65...90, 95, 97...122: true
            default: false
            }
        }
    }
}

struct VideoLink {
    let clip: Clip
    let time: Double?

    init?(_ input: String) {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.contains("://") { raw = "https://" + raw }
        guard let url = URLComponents(string: raw), let host = url.host?.lowercased(),
              ["https","http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        let id: String
        if host == "youtu.be", parts.count == 1 { id = parts[0] }
        else if ["www.youtube.com","youtube.com","m.youtube.com","music.youtube.com"].contains(host) {
            if parts == ["watch"] { id = query("v") ?? "" }
            else if parts.count == 2 && ["shorts","embed","live"].contains(parts[0]) { id = parts[1] }
            else { return nil }
        } else { return nil }
        guard Clip.valid(id) else { return nil }
        clip = Clip(id: id, title: "YouTube video", short: parts.first == "shorts")
        let fragment = url.fragment.flatMap { $0.hasPrefix("t=") ? String($0.dropFirst(2)) : nil }
        let stamp = query("t") ?? query("start") ?? fragment
        time = stamp.flatMap(Self.seconds)
    }

    static func seconds(_ raw: String) -> Double? {
        var total = 0.0, digits = ""
        var previous = 86400.0
        guard !raw.isEmpty, raw.count <= 16 else { return nil }
        for char in raw.lowercased() {
            if char.isASCII && char.isNumber { digits.append(char); continue }
            guard let n = Double(digits), let mult = ["h":3600.0, "m":60.0, "s":1.0][String(char)],
                  mult < previous else { return nil }
            total += n * mult
            digits = ""
            previous = mult
        }
        guard digits.isEmpty || previous > 1 else { return nil }
        total += Double(digits) ?? 0
        return total <= 604800 ? total : nil
    }
}

enum Feed: Hashable, Sendable {
    case home, search(String), channel(String), channelShorts(String), related(String), shorts, live
}

struct Chapter: Identifiable, Sendable {
    let id: Int
    let title: String
}

struct Page: Sendable {
    var description = ""
    var tags:[String] = []
    var media: PublicMedia?
    var chapters: [Chapter] = []
    var owner = ""
    var ownerID = ""
    var creator:ChannelInfo?
    var clips: [Clip] = []
    var token: String?
    var version = ""
    var visitor = ""
    var commentsToken: String?
    var discussion: [DiscussionItem] = []
}

enum CatalogError: LocalizedError {
    case noResults, incompatible, restricted
    var errorDescription: String? {
        switch self {
        case .noResults: "No matching videos found."
        case .incompatible: "YouTube didn’t return a readable feed. Try another search or paste a link."
        case .restricted: "This request is unavailable while signed out or temporarily limited."
        }
    }
}

typealias ObjectMap = [String: Any]

enum FeedParser {
    static func text(_ value: Any?) -> String {
        if let s = value as? String { return s }
        guard let d = value as? ObjectMap else { return "" }
        if let s = (d["simpleText"] ?? d["content"]) as? String { return s }
        return (d["runs"] as? [ObjectMap])?.compactMap { $0["text"] as? String }.joined() ?? ""
    }

    static func first(_ key: String, in value: Any?) -> Any? {
        if let d = value as? ObjectMap {
            if let v = d[key] { return v }
            for k in d.keys.sorted() {
                if let v = first(key, in: d[k]) { return v }
            }
        } else if let a = value as? [Any] {
            for x in a { if let v = first(key, in: x) { return v } }
        }
        return nil
    }

    static func parse(_ data: Data) throws -> Page {
        let root = try JSONSerialization.jsonObject(with: data)
        var result = Page()
        var seen = Set<String>()
        var replyTokens = [String:String]()
        let types = ["videoRenderer","compactVideoRenderer","gridVideoRenderer","videoWithContextRenderer",
                     "reelItemRenderer","shortsLockupViewModel","lockupViewModel","playlistVideoRenderer"]
        func walk(_ item: Any, comments: Bool = false) {
            if let array = item as? [Any] {
                for child in array { walk(child, comments: comments) }
                return
            }
            guard let d = item as? ObjectMap else { return }
            if let v = d["videoOwnerRenderer"] as? ObjectMap {
                result.owner = text(v["title"])
                result.creator = ChannelInfo.parse(v)
                result.ownerID = first("browseId", in:v) as? String ?? ""
                return
            }
            if let v = d["chapterRenderer"] as? ObjectMap, let ms = v["timeRangeStartMillis"] as? Int,
               ms >= 0, ms <= 604800000, !result.chapters.contains(where:{ $0.id == ms / 1000 }) {
                result.chapters.append(Chapter(id: ms / 1000, title:text(v["title"])))
                return
            }
            if d.keys.contains(where: { key in
                let k = key.lowercased()
                return k.contains("promoted") || k.contains("advertis") || k.contains("sponsored")
                    || k.hasPrefix("adslot") || k == "addisplayrenderer" || k == "adplacements"
                    || k == "infeedadlayoutrenderer"
            }) { return }
            if let thread = d["commentThreadRenderer"] as? ObjectMap {
                if let id = first("commentId",in:thread["commentViewModel"] ?? thread["comment"]) as? String,
                   let command = first("continuationCommand",in:thread["replies"]) as? ObjectMap,
                   let token = command["token"] as? String { replyTokens[id] = token }
                // Reply cursors belong to the thread, never the main page.
                return
            }
            if let comment = d["commentEntityPayload"] as? ObjectMap,
               let p = comment["properties"] as? ObjectMap {
                let body = text(p["content"])
                let name = text((comment["author"] as? ObjectMap)?["displayName"])
                let id = p["commentId"] as? String ?? comment["key"] as? String ?? UUID().uuidString
                if !body.isEmpty { result.discussion.append(DiscussionItem(id:id,author:name,text:body)) }
                return
            }
            if let c = d["continuationItemRenderer"], let cmd = first("continuationCommand", in: c) as? ObjectMap,
               let token = cmd["token"] as? String {
                if comments { result.commentsToken = result.commentsToken ?? token }
                else { result.token = token }
                return
            }
            for key in types {
                guard let v = d[key] as? ObjectMap else { continue }
                let short = key.contains("shorts") || key.hasPrefix("reel") || first("reelWatchEndpoint", in: v) != nil
                let id = (v["videoId"] ?? v["contentId"] ?? first("videoId", in: v)) as? String ?? ""
                guard Clip.valid(id), !seen.contains(id) else { return }
                let meta = first("lockupMetadataViewModel", in: v) as? ObjectMap
                let rows = first("metadataRows", in: meta) as? [ObjectMap] ?? []
                let lines = rows.map { row in
                    (row["metadataParts"] as? [ObjectMap] ?? []).map { text($0["text"]) }.joined(separator: " · ")
                }
                let by = v["ownerText"] ?? v["shortBylineText"] ?? v["longBylineText"]
                let owner = text(by)
                let channel = owner.isEmpty ? (lines.first ?? "") : owner
                let browse = first("browseId", in: by ?? meta) as? String ?? ""
                let title = text(v["title"] ?? v["headline"] ?? meta?["title"] ?? first("primaryText", in: v))
                guard !title.isEmpty else { return }
                let badge = first("thumbnailBadgeViewModel", in: v) as? ObjectMap
                let length = text(v["lengthText"] ?? badge?["text"])
                let badges = v["badges"] as? [ObjectMap] ?? []
                let overlays = v["thumbnailOverlays"] as? [ObjectMap] ?? []
                let live = badges.contains {
                    ($0["metadataBadgeRenderer"] as? ObjectMap)?["style"] as? String == "BADGE_STYLE_TYPE_LIVE_NOW"
                } || overlays.contains {
                    ($0["thumbnailOverlayTimeStatusRenderer"] as? ObjectMap)?["style"] as? String == "LIVE"
                } || badge?["badgeStyle"] as? String == "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"
                    || length.caseInsensitiveCompare("live") == .orderedSame
                let views = [text(v["viewCountText"]), text(v["publishedTimeText"])].filter { !$0.isEmpty }
                var detail = lines.count > 1 ? lines.dropFirst().joined(separator:" · ") : views.joined(separator: " · ")
                if !detail.contains("ago"),let age = (lines + views).first(where:{ $0.contains("ago") }) {
                    detail = [detail,age].filter { !$0.isEmpty }.joined(separator:" · ")
                }
                let avatar = v["channelThumbnailSupportedRenderers"] ?? v["channelThumbnail"] ?? first("avatarViewModel",in:meta)
                let creator = avatar.map { ChannelInfo.parse($0) }
                seen.insert(id)
                result.clips.append(Clip(id: id, title: title, channel: channel,
                    channelID: browse.hasPrefix("UC") ? browse : "", length:length,detail:detail,
                    short:short && !live,creator:creator,live:live ? true : nil))
                return
            }
            let isComments = comments || (d["targetId"] as? String)?.contains("comment") == true
                || (d["sectionIdentifier"] as? String)?.contains("comment") == true
            for k in d.keys.sorted() where !["trackingParams","header","topbar","sidebar"].contains(k) {
                if let value = d[k] { walk(value, comments: isComments || k.lowercased().contains("comment")) }
            }
        }
        walk(root)
        if result.creator == nil, let header = (root as? ObjectMap)?["header"] as? ObjectMap,
           header["pageHeaderRenderer"] != nil || header["c4TabbedHeaderRenderer"] != nil {
            result.creator = ChannelInfo.header(header)
        }
        for index in result.discussion.indices {
            let id = result.discussion[index].id
            result.discussion[index].token = replyTokens[id]
        }
        result.chapters.sort { $0.id < $1.id }
        return result
    }

    static func initial(_ html: String) throws -> Page {
        for marker in ["var ytInitialData = ", "window[\"ytInitialData\"] = ", "ytInitialData = "] {
            guard let start = html.range(of: marker)?.upperBound,
                  let end = html.range(of: "</script>", range: start..<html.endIndex)?.lowerBound,
                  let close = html[start..<end].lastIndex(of: "}") else { continue }
            if var page = try? parse(Data(html[start...close].utf8)) {
                func field(_ key: String) -> String {
                    guard let r = html.range(of: "\"\(key)\":\"") else { return "" }
                    return String(html[r.upperBound...].prefix(while: { $0 != "\"" }).prefix(2048))
                }
                page.version = field("INNERTUBE_CLIENT_VERSION")
                page.visitor = field("VISITOR_DATA")
                return page
            }
        }
        throw CatalogError.incompatible
    }
}

struct Catalog: Sendable {
    static let shared = Catalog()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    func page(_ feed: Feed, after previous: Page? = nil, comments: Bool = false) async throws -> Page {
        var url = URLComponents(string: "https://www.youtube.com")!
        var endpoint = "browse"
        var query = [URLQueryItem(name: "hl", value: "en")]
        switch feed {
        case .home: url.path = "/"
        case .live:
            url.path = "/results"
            endpoint = "search"
            query += [.init(name:"search_query",value:"live"),.init(name:"sp",value:"EgJAAQ==")]
        case .channelShorts(let id): url.path = "/channel/\(id)/shorts"
        case .channel(let id): url.path = "/channel/\(id)/videos"
        case .related(let id):
            url.path = "/watch"; endpoint = "next"; query.append(.init(name: "v", value: id))
        case .search(let term):
            url.path = "/results"; endpoint = "search"; query.append(.init(name: "search_query", value: term))
        case .shorts:
            url.path = "/results"; endpoint = "search"; query.append(.init(name: "search_query", value: "#shorts"))
        }
        url.queryItems = query
        guard let address = url.url else { throw CatalogError.incompatible }
        var request = URLRequest(url: address)
        if let last = previous {
            guard let token = comments ? last.commentsToken : last.token, !last.version.isEmpty else { throw CatalogError.noResults }
            request.url = URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false")
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let client = ["clientName":"WEB","clientVersion":last.version,"hl":"en","visitorData":last.visitor]
            request.httpBody = try JSONSerialization.data(withJSONObject: ["context":["client":client],"continuation":token] as ObjectMap)
        }
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data,response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CatalogError.restricted }
        var page: Page
        if let last = previous {
            page = try FeedParser.parse(data)
            page.version = last.version
            page.visitor = last.visitor
            if comments && page.commentsToken == nil { page.commentsToken = page.token }
        } else {
            let html = String(decoding:data, as:UTF8.self)
            if case .related(let id) = feed {
                let media = PublicMedia.parse(html, id:id)
                page = (try? FeedParser.initial(html)) ?? Page()
                page.description = media?.description ?? ""
                page.tags = media?.tags ?? []
                page.media = media
            } else { page = try FeedParser.initial(html) }
        }
        if feed == .home && page.clips.isEmpty { return try await self.page(.search("popular videos this week")) }
        if feed == .shorts { page.clips = page.clips.filter(\.short) }
        if feed == .live { page.clips = page.clips.filter { $0.live == true } }
        return page
    }
}
