import Foundation

enum RelativeDateLabel {
    @MainActor static let abbreviated:RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static let lock = NSLock()
    private nonisolated(unsafe) static let fullFormatter:RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    static func fullString(_ date:Date,relativeTo now:Date = Date()) -> String {
        lock.lock()
        defer { lock.unlock() }
        return fullFormatter.localizedString(for:date,relativeTo:now)
    }
}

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
    func uploadAge(at now:Date) -> Double {
        published.map { now.timeIntervalSince($0) } ?? Double(Following.age(detail))
    }
    func isRecentShort(at now:Date) -> Bool {
        short && live != true && (-86400...31 * 86400).contains(uploadAge(at:now))
    }
    var ageLabel:String {
        if let published { return RelativeDateLabel.fullString(published) }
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
    case home, explore, search(String), channel(String), channelShorts(String), related(String), shorts, shortSearch(String), live
    case channelHome(String), channelStreams(String)
}

struct Chapter: Identifiable, Sendable {
    let id: Int
    let title: String
}

struct ChannelSection: Identifiable, Sendable {
    let id:Int
    let title:String
    let clips:[Clip]
    var links:[ChannelShowcaseLink] = []
}

struct ChannelShowcaseLink: Identifiable, Sendable {
    let id:String
    let title:String
    let url:URL
}

struct Page: Sendable {
    var description = ""
    var tags:[String] = []
    var media: PublicMedia?
    var transcriptParams:String?
    var watchID:String?
    var chapters: [Chapter] = []
    var owner = ""
    var ownerID = ""
    var creator:ChannelInfo?
    var clips: [Clip] = []
    var token: String?
    var endpoint:String?
    var version = ""
    var visitor = ""
    var commentsToken: String?
    var newestCommentsToken:String?
    var liveChatToken:String?
    var liveChatReloadToken:String?
    var innerTubeAPIKey:String?
    var innerTubeContextJSON:Data?
    var discussion: [DiscussionItem] = []
    var banner:URL?
    var sections:[ChannelSection] = []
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
    // Public browse requests carry no membership credentials. Only inspect
    // access markers, never titles or descriptions discussing memberships.
    static func restricted(_ row:ObjectMap) -> Bool {
        var stack: [(item: Any, insideBadge: Bool)] = [(row, false)]
        while let (item, insideBadge) = stack.popLast() {
            if let list = item as? [Any] {
                for child in list.reversed() where child is ObjectMap || child is [Any] {
                    stack.append((child, insideBadge))
                }
                continue
            }
            guard let map = item as? ObjectMap else { continue }
            for (key,value) in map {
                if ["isMembersOnly","isMemberOnly","isSponsorOnly"].contains(key),value as? Bool == true { return true }
                if key == "style" || key == "badgeStyle" || key == "iconType" || key == "imageName" {
                    if let code = value as? String,
                       code.contains("MEMBERS_ONLY") || code.contains("MEMBER_ONLY") ||
                       code == "SPONSORSHIP_STAR" || code == "BADGE_STYLE_TYPE_SPONSORSHIP" { return true }
                }
                let badge = insideBadge || key.localizedCaseInsensitiveContains("badge") ||
                    key == "thumbnailOverlays" || key == "metadataParts"
                if badge && ["label","text","tooltip","content","simpleText","accessibilityText"].contains(key),
                   let label = value as? String {
                    let normalized = label.lowercased().replacingOccurrences(of:"-",with:" ")
                    if normalized == "members only" || normalized == "members first" ||
                        normalized == "channel members only" || normalized.hasPrefix("members only video") { return true }
                }
                if key != "menu" && key != "ownerBadges" && key != "channelThumbnailSupportedRenderers",
                   value is ObjectMap || value is [Any] {
                    stack.append((value, badge))
                }
            }
        }
        return false
    }

    static func text(_ value: Any?) -> String {
        if let s = value as? String { return s }
        guard let d = value as? ObjectMap else { return "" }
        if let s = (d["simpleText"] ?? d["content"]) as? String { return s }
        return (d["runs"] as? [ObjectMap])?.compactMap { $0["text"] as? String }.joined() ?? ""
    }

    static func first(_ key: String, in value: Any?) -> Any? {
        guard let value else { return nil }
        var stack: [Any] = [value]
        while let current = stack.popLast() {
            if let d = current as? ObjectMap {
                if let v = d[key] { return v }
                for k in d.keys.sorted().reversed() {
                    if let v = d[k], v is ObjectMap || v is [Any] { stack.append(v) }
                }
            } else if let a = current as? [Any] {
                for x in a.reversed() where x is ObjectMap || x is [Any] { stack.append(x) }
            }
        }
        return nil
    }

    static func parse(_ data: Data, showcase:Bool = false) throws -> Page {
        let root = try JSONSerialization.jsonObject(with: data)
        var result = Page()
        if let watch = root as? ObjectMap,let panels = watch["engagementPanels"] {
            let current = watch["currentVideoEndpoint"] as? ObjectMap
            result.watchID = (current?["watchEndpoint"] as? ObjectMap)?["videoId"] as? String
            if let endpoint = first("getTranscriptEndpoint",in:panels) as? ObjectMap,
               let params = endpoint["params"] as? String,!params.isEmpty {
                result.transcriptParams = params
            }
        }
        if let watch = root as? ObjectMap {
            result.liveChatToken = LiveChatParser.initialToken(in:watch)
            result.liveChatReloadToken = LiveChatParser.watchReloadToken(in:watch)
        }
        var seen = Set<String>()
        var replyTokens = [String:String]()
        var threadIDs = [String]()
        let now = Date()
        let types = ["videoRenderer","compactVideoRenderer","gridVideoRenderer","videoWithContextRenderer",
                     "reelItemRenderer","shortsLockupViewModel","lockupViewModel","playlistVideoRenderer","videoViewModel"]
        func count(_ value:Any?) -> Int? {
            if let value = value as? Int { return value >= 0 ? value : nil }
            let label = text(value).trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
            if let suffix = label.last,let unit = ["K":1_000.0,"M":1_000_000.0,"B":1_000_000_000.0][String(suffix)],
               let value = Double(label.dropLast()),value >= 0,value < 1_000_000_000 {
                return Int(value * unit)
            }
            return Int(label.replacingOccurrences(of:",",with:""))
        }
        func commentDate(_ value:Any?) -> Date? {
            let label = text(value)
            if let date = Clip.publication(label) { return date }
            if label.localizedCaseInsensitiveContains("just now") { return now }
            let age = Following.age(label)
            return age == Int.max ? nil : now.addingTimeInterval(-Double(age))
        }
        func showcaseLinks(_ root:Any) -> [ChannelShowcaseLink] {
            var links = [ChannelShowcaseLink]()
            var stack: [Any] = [root]
            outer: while let item = stack.popLast() {
                if let array = item as? [Any] {
                    for child in array.reversed() where child is ObjectMap || child is [Any] {
                        stack.append(child)
                    }
                    continue
                }
                guard let map = item as? ObjectMap else { continue }
                for key in ["gridChannelRenderer","channelRenderer"] {
                    if let row = map[key] as? ObjectMap,let id = row["channelId"] as? String,
                       id.range(of:#"^UC[A-Za-z0-9_-]{22}$"#,options:.regularExpression) != nil,
                       let url = URL(string:"https://www.youtube.com/channel/" + id) {
                        let title = text(row["title"])
                        if !title.isEmpty {
                            links.append(ChannelShowcaseLink(id:id,title:title,url:url))
                            continue outer
                        }
                    }
                }
                for key in ["gridPlaylistRenderer","playlistRenderer","compactPlaylistRenderer","lockupViewModel"] {
                    guard let row = map[key] as? ObjectMap,let id = (row["playlistId"] ?? row["contentId"]) as? String,
                          !Clip.valid(id),id.range(of:#"^[A-Za-z0-9_-]{2,100}$"#,options:.regularExpression) != nil,
                          let url = URL(string:"https://www.youtube.com/playlist?list=" + id),
                          row["playlistId"] != nil || (row["contentType"] as? String)?.contains("PLAYLIST") == true else { continue }
                    let title = text(row["title"] ?? first("title",in:row["metadata"]))
                    if !title.isEmpty {
                        links.append(ChannelShowcaseLink(id:id,title:title,url:url))
                        continue outer
                    }
                }
                for key in map.keys.sorted().reversed() {
                    if let value = map[key], value is ObjectMap || value is [Any] { stack.append(value) }
                }
            }
            return links
        }
        func walk(_ rootItem: Any, comments initialComments: Bool = false) {
            var stack: [(item: Any, comments: Bool)] = [(rootItem, initialComments)]
            outer: while let (item, comments) = stack.popLast() {
                if let array = item as? [Any] {
                    for child in array.reversed() where child is ObjectMap || child is [Any] {
                        stack.append((child, comments))
                    }
                    continue
                }
                guard let d = item as? ObjectMap else { continue }
                if let v = d["videoOwnerRenderer"] as? ObjectMap {
                    result.owner = text(v["title"])
                    result.creator = ChannelInfo.parse(v)
                    result.ownerID = first("browseId", in:v) as? String ?? ""
                    continue
                }
                if let v = d["chapterRenderer"] as? ObjectMap, let ms = v["timeRangeStartMillis"] as? Int,
                   ms >= 0, ms <= 604800000, !result.chapters.contains(where:{ $0.id == ms / 1000 }) {
                    result.chapters.append(Chapter(id: ms / 1000, title:text(v["title"])))
                    continue
                }
                if d.keys.contains(where: { key in
                    let k = key.lowercased()
                    return k.contains("promoted") || k.contains("advertis") || k.contains("sponsored")
                        || k.hasPrefix("adslot") || k == "addisplayrenderer" || k == "adplacements"
                        || k == "infeedadlayoutrenderer"
                }) { continue }
                if let options = d["sortFilterSubMenuRenderer"] as? ObjectMap,
                   let items = options["subMenuItems"] as? [ObjectMap] {
                    for option in items where text(option["title"]).localizedCaseInsensitiveContains("newest") {
                        result.newestCommentsToken = (first("continuationCommand",in:option) as? ObjectMap)?["token"] as? String
                    }
                    continue
                }
                if let thread = d["commentThreadRenderer"] as? ObjectMap {
                    if let id = first("commentId",in:thread["commentViewModel"] ?? thread["comment"]) as? String {
                        threadIDs.append(id)
                        if let command = first("continuationCommand",in:thread["replies"]) as? ObjectMap,
                           let token = command["token"] as? String { replyTokens[id] = token }
                    }
                    if let comment = thread["comment"], comment is ObjectMap || comment is [Any] {
                        stack.append((comment, true))
                    }
                    // Reply cursors belong to the thread, never the main page.
                    continue
                }
                if let comment = d["commentRenderer"] as? ObjectMap,let id = comment["commentId"] as? String {
                    let body = text(comment["contentText"])
                    let media = CommentMedia.extract(from:comment)
                    if !body.isEmpty || media != nil {
                        result.discussion.append(DiscussionItem(id:id,author:text(comment["authorText"]),text:body,
                            replies:count(comment["replyCount"]) ?? 0,likes:count(comment["voteCount"]),
                            dislikes:count(comment["dislikeCount"]),published:commentDate(comment["publishedTimeText"]),
                            imageURL:media))
                    }
                    continue
                }
                if let comment = d["commentEntityPayload"] as? ObjectMap,
                   let p = comment["properties"] as? ObjectMap {
                    let body = text(p["content"])
                    let media = CommentMedia.extract(from:comment)
                    let name = text((comment["author"] as? ObjectMap)?["displayName"])
                    let id = p["commentId"] as? String ?? comment["key"] as? String ?? UUID().uuidString
                    let bar = comment["toolbar"] as? ObjectMap
                    if !body.isEmpty || media != nil {
                        result.discussion.append(DiscussionItem(id:id,author:name,text:body,
                            replies:count(bar?["replyCount"]) ?? 0,
                            likes:count(bar?["likeCountNotliked"] ?? bar?["likeCountNotLiked"] ?? bar?["likeCount"] ?? bar?["likeCountA11y"]),
                            dislikes:count(bar?["dislikeCount"]),published:commentDate(p["publishedTime"]),
                            imageURL:media))
                    }
                    continue
                }
                if let c = d["continuationItemRenderer"], let cmd = first("continuationCommand", in: c) as? ObjectMap,
                   let token = cmd["token"] as? String {
                    if comments { result.commentsToken = result.commentsToken ?? token }
                    else { result.token = token }
                    continue
                }
                for key in types {
                    guard let v = d[key] as? ObjectMap else { continue }
                    if restricted(v) { continue outer }
                    let short = key.contains("shorts") || key.hasPrefix("reel") || first("reelWatchEndpoint", in: v) != nil ||
                        (first("url",in:v["navigationEndpoint"]) as? String)?.hasPrefix("/shorts/") == true
                    let id = (v["videoId"] ?? v["contentId"] ?? first("videoId", in: v)) as? String ?? ""
                    guard Clip.valid(id), !seen.contains(id) else { continue outer }
                    let meta = (first("lockupMetadataViewModel", in: v) ?? v["metadata"]) as? ObjectMap
                    let rows = first("metadataRows", in: meta) as? [ObjectMap] ?? []
                    let lines = rows.map { row in
                        (row["metadataParts"] as? [ObjectMap] ?? []).map { text($0["text"]) }.joined(separator: " · ")
                    }
                    let by = v["ownerText"] ?? v["shortBylineText"] ?? v["longBylineText"]
                    let owner = text(by)
                    let channel = owner.isEmpty ? (lines.first ?? "") : owner
                    let browse = first("browseId", in: by ?? meta) as? String ?? ""
                    let title = text(v["title"] ?? v["headline"] ?? meta?["title"] ?? first("primaryText", in: v))
                    guard !title.isEmpty else { continue outer }
                    let badge = (first("thumbnailBadgeViewModel", in: v) ?? first("thumbnailOverlayBadgeViewModel",in:v)) as? ObjectMap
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
                    continue outer
                }
                let isComments = comments || (d["targetId"] as? String)?.contains("comment") == true
                    || (d["sectionIdentifier"] as? String)?.contains("comment") == true
                for k in d.keys.sorted().reversed() where !["trackingParams","header","topbar","sidebar"].contains(k) {
                    if let value = d[k], value is ObjectMap || value is [Any] {
                        stack.append((value, isComments || k.lowercased().contains("comment")))
                    }
                }
            }
        }
        if let header = (root as? ObjectMap)?["header"] as? ObjectMap {
            if let banner = first("banner",in:header) ?? first("imageBannerViewModel",in:header) {
                result.banner = ChannelInfo.parse(banner).photo
            }
            result.owner = text(first("title",in:header))
        }
        if let tabs = (first("twoColumnBrowseResultsRenderer",in:root) as? ObjectMap)?["tabs"] as? [ObjectMap],
           let selected = tabs.compactMap({ $0["tabRenderer"] as? ObjectMap }).first(where:{ $0["selected"] as? Bool == true }),
           let content = selected["content"] {
            let layout = content as? ObjectMap
            let sections = (layout?["sectionListRenderer"] ?? layout?["richGridRenderer"]) as? ObjectMap
            if showcase,let items = sections?["contents"] as? [Any] {
                var pending = [Clip]()
                func section(_ item:Any) {
                    let map = item as? ObjectMap
                    if let group = map?["itemSectionRenderer"] as? ObjectMap,let contents = group["contents"] as? [Any] {
                        contents.forEach(section)
                        return
                    }
                    let start = result.clips.count
                    walk(item)
                    let clips = Array(result.clips.dropFirst(start))
                    let shelf = first("shelfRenderer",in:item) ?? first("richShelfRenderer",in:item)
                        ?? first("reelShelfRenderer",in:item) ?? first("channelFeaturedContentRenderer",in:item)
                    let title = text(first("title",in:shelf))
                    var linkIDs = Set<String>()
                    let links = showcaseLinks(item).filter { linkIDs.insert($0.id).inserted }
                    if shelf == nil && links.isEmpty {
                        pending += clips
                        return
                    }
                    if !pending.isEmpty {
                        result.sections.append(ChannelSection(id:result.sections.count,title:"Featured",clips:pending))
                        pending = []
                    }
                    if !clips.isEmpty || !links.isEmpty {
                        result.sections.append(ChannelSection(id:result.sections.count,
                            title:title.isEmpty ? "Featured" : title,clips:clips,links:links))
                    }
                }
                for item in items {
                    section(item)
                }
                if !pending.isEmpty { result.sections.append(ChannelSection(id:result.sections.count,title:"Featured",clips:pending)) }
            } else { walk(content) }
        } else { walk(root) }
        if let secondary = first("secondaryResults",in:root),
           let item = first("continuationItemRenderer",in:secondary),
           let command = first("continuationCommand",in:item) as? ObjectMap,let token = command["token"] as? String {
            result.token = token
        }
        if result.creator == nil, let header = (root as? ObjectMap)?["header"] as? ObjectMap,
           header["pageHeaderRenderer"] != nil || header["c4TabbedHeaderRenderer"] != nil {
            result.creator = ChannelInfo.header(header)
        }
        var commentIDs = Set<String>()
        result.discussion = result.discussion.filter { commentIDs.insert($0.id).inserted }
        if !threadIDs.isEmpty {
            let order = Dictionary(threadIDs.enumerated().map { ($0.element,$0.offset) },uniquingKeysWith:min)
            result.discussion.sort { order[$0.id,default:Int.max] < order[$1.id,default:Int.max] }
        }
        for index in result.discussion.indices {
            let id = result.discussion[index].id
            result.discussion[index].token = replyTokens[id]
        }
        result.chapters.sort { $0.id < $1.id }
        return result
    }

    // A script can contain more assignments after the object. Ignore braces
    // inside quoted JSON strings and stop at the first complete object.
    static func scriptObject(_ name:String,in html:String) -> Data? {
        let pattern = #"\b"# + name + #"(?:["']\])?\s*=\s*\{"#
        guard let match = html.range(of:pattern,options:.regularExpression) else { return nil }
        let start = html.index(before:match.upperBound)
        var depth = 0, quoted = false, escaped = false
        let bytes = html.utf8
        var i = start
        while i < bytes.endIndex {
            let byte = bytes[i]
            if escaped { escaped = false }
            else if quoted && byte == 92 { escaped = true }
            else if byte == 34 { quoted.toggle() }
            else if !quoted && byte == 123 { depth += 1 }
            else if !quoted && byte == 125 {
                depth -= 1
                if depth == 0 { return Data(bytes[start...i]) }
            }
            bytes.formIndex(after:&i)
        }
        return nil
    }

    static func jsonString(forKey key:String,in html:String) -> String {
        let pattern = "\"\(key)\"\\s*:\\s*\""
        guard let r = html.range(of:pattern,options:.regularExpression) else { return "" }
        var end = r.upperBound
        var escaped = false
        var count = 0
        while end < html.endIndex && count < 4096 {
            let ch = html[end]
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" {
                let raw = String(html[r.upperBound..<end])
                let quoted = "\"\(raw)\""
                if let decoded = try? JSONDecoder().decode(String.self,from:Data(quoted.utf8)) {
                    return String(decoded.prefix(2048))
                }
                return String(raw.prefix(2048))
            }
            html.formIndex(after:&end)
            count += 1
        }
        return ""
    }

    static func jsonObject(forKey key:String,in html:String) -> Data? {
        let pattern = "\"\(key)\"\\s*:\\s*\\{"
        guard let match = html.range(of:pattern,options:.regularExpression) else { return nil }
        let start = html.index(before:match.upperBound)
        var depth = 0, quoted = false, escaped = false
        let bytes = html.utf8
        var i = start
        while i < bytes.endIndex {
            let byte = bytes[i]
            if escaped { escaped = false }
            else if quoted && byte == 92 { escaped = true }
            else if byte == 34 { quoted.toggle() }
            else if !quoted && byte == 123 { depth += 1 }
            else if !quoted && byte == 125 {
                depth -= 1
                if depth == 0 { return Data(bytes[start...i]) }
            }
            bytes.formIndex(after:&i)
        }
        return nil
    }

    static func initial(_ html: String,showcase:Bool = false) throws -> Page {
        if let data = scriptObject("ytInitialData",in:html),var page = try? parse(data,showcase:showcase) {
            page.version = jsonString(forKey:"INNERTUBE_CLIENT_VERSION",in:html)
            page.visitor = jsonString(forKey:"VISITOR_DATA",in:html)
            let apiKey = jsonString(forKey:"INNERTUBE_API_KEY",in:html)
            if !apiKey.isEmpty { page.innerTubeAPIKey = apiKey }
            page.innerTubeContextJSON = jsonObject(forKey:"INNERTUBE_CONTEXT",in:html)
            return page
        }
        throw CatalogError.incompatible
    }
}

actor WatchPageCoalescer {
    static let shared = WatchPageCoalescer()

    private struct Entry {
        let id = UUID()
        let task:Task<Page,Error>
        var listeners:Set<UUID>
    }

    private var entries:[String:Entry] = [:]

    func run(key:String,operation:@escaping @Sendable () async throws -> Page) async throws -> Page {
        try Task.checkCancellation()
        let listener = UUID()
        let entryID:UUID
        let task:Task<Page,Error>
        if var existing = entries[key] {
            existing.listeners.insert(listener)
            entries[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let created = Task<Page,Error> { try await operation() }
            let entry = Entry(task:created,listeners:[listener])
            entries[key] = entry
            entryID = entry.id
            task = created
        }
        return try await withTaskCancellationHandler {
            do {
                let page = try await task.value
                removeListener(listener,for:key,entryID:entryID,completed:true)
                try Task.checkCancellation()
                return page
            } catch {
                removeListener(listener,for:key,entryID:entryID,completed:true)
                throw error
            }
        } onCancel: {
            Task { await self.removeListener(listener,for:key,entryID:entryID,completed:false) }
        }
    }

    private func removeListener(_ listener:UUID,for key:String,entryID:UUID,completed:Bool) {
        guard var entry = entries[key],entry.id == entryID else { return }
        if completed {
            entries[key] = nil
            return
        }
        entry.listeners.remove(listener)
        if entry.listeners.isEmpty {
            entries[key] = nil
            entry.task.cancel()
        } else {
            entries[key] = entry
        }
    }
}

struct Catalog: Sendable {
    static let shared = Catalog()
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15"
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    func page(_ feed: Feed, after previous: Page? = nil, comments: Bool = false) async throws -> Page {
        if case .related(let id) = feed, previous == nil {
            return try await WatchPageCoalescer.shared.run(key:id) {
                try await fetchPage(feed,after:nil,comments:comments)
            }
        }
        return try await fetchPage(feed,after:previous,comments:comments)
    }

    private func fetchPage(_ feed: Feed, after previous: Page? = nil, comments: Bool = false) async throws -> Page {
        var url = URLComponents(string: "https://www.youtube.com")!
        var endpoint = "browse"
        var query = [URLQueryItem(name: "hl", value: "en")]
        switch feed {
        case .home,.explore: url.path = "/"
        case .live:
            url.path = "/results"
            endpoint = "search"
            query += [.init(name:"search_query",value:"live"),.init(name:"sp",value:"EgJAAQ==")]
        case .channelShorts(let id): url.path = "/channel/\(id)/shorts"
        case .channel(let id): url.path = "/channel/\(id)/videos"
        case .channelHome(let id): url.path = "/channel/\(id)/featured"
        case .channelStreams(let id): url.path = "/channel/\(id)/streams"
        case .related(let id):
            url.path = "/watch"; endpoint = "next"; query.append(.init(name: "v", value: id))
        case .search(let term):
            url.path = "/results"; endpoint = "search"; query.append(.init(name: "search_query", value: term))
        case .shorts, .shortSearch:
            let term:String
            if case .shortSearch(let topic) = feed { term = topic + " #shorts" }
            else { term = "#shorts" }
            url.path = "/results"
            endpoint = "search"
            query += [.init(name:"search_query",value:term),.init(name:"sp",value:"EgIIBA==")]
        }
        url.queryItems = query
        guard let address = url.url else { throw CatalogError.incompatible }
        var request = URLRequest(url: address)
        if let last = previous {
            guard let token = comments ? last.commentsToken : last.token, !last.version.isEmpty else { throw CatalogError.noResults }
            request.url = URL(string: "https://www.youtube.com/youtubei/v1/\(last.endpoint ?? endpoint)?prettyPrint=false")
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let client = ["clientName":"WEB","clientVersion":last.version,"hl":"en","visitorData":last.visitor]
            request.httpBody = try JSONSerialization.data(withJSONObject: ["context":["client":client],"continuation":token] as ObjectMap)
        }
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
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
            } else {
                let showcase:Bool
                if case .channelHome = feed { showcase = true } else { showcase = false }
                page = try FeedParser.initial(html,showcase:showcase)
                if showcase { page.token = nil }
            }
        }
        page.endpoint = previous?.endpoint ?? endpoint
        if (feed == .home || feed == .explore) && page.clips.isEmpty && previous == nil {
            return try await self.page(.search("popular videos this week"))
        }
        switch feed {
        case .shorts,.shortSearch:
            let now = Date()
            page.clips = page.clips.filter { $0.short && ($0.uploadAge(at:now) == Double(Int.max) || $0.isRecentShort(at:now)) }
        default: break
        }
        if feed == .live { page.clips = page.clips.filter { $0.live == true } }
        return page
    }

    func recentShorts(_ clips:[Clip],now:Date = Date()) async -> [Clip] {
        let missing = Array(clips.filter { $0.short && $0.uploadAge(at:now) == Double(Int.max) }.prefix(16))
        // Refill individual slots as they finish. One slow watch page should
        // neither stall a whole batch nor hold up the next swipe indefinitely.
        let dates = await withTaskGroup(of:(String,Date?)?.self,returning:[String:Date].self) { group in
            guard !missing.isEmpty,!Task.isCancelled else { return [:] }
            var found = [String:Date]()
            var pending = missing.makeIterator()
            group.addTask {
                try? await Task.sleep(for:.seconds(4))
                return nil
            }
            for _ in 0..<4 {
                guard let clip = pending.next() else { break }
                group.addTask { (clip.id,try? await page(.related(clip.id)).media?.published) }
            }
            var finished = 0
            for await result in group {
                guard let (id,date) = result,!Task.isCancelled else { break }
                found[id] = date
                finished += 1
                if finished == missing.count { break }
                if let clip = pending.next() {
                    group.addTask { (clip.id,try? await page(.related(clip.id)).media?.published) }
                }
            }
            group.cancelAll()
            return found
        }
        guard !Task.isCancelled else { return [] }
        return clips.compactMap { value in
            var clip = value
            if let date = dates[clip.id] { clip.published = date }
            return clip.isRecentShort(at:now) ? clip : nil
        }
    }
}
