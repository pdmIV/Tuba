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

struct ChannelReference: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    var creator: ChannelInfo? = nil

    var ownerClip: Clip {
        Clip(id: "", title: name, channel: name, channelID: id, creator: creator)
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
    var collaborators:[ChannelReference]? = nil
    var live:Bool?
    var category:String?
    var views:Int?
    var likes:Int?
    var officialArtist:Bool? = nil
    var verifiedChannel:Bool? = nil

    var shortTitle:String? {
        let value = title.trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty || value.caseInsensitiveCompare("YouTube Short") == .orderedSame ? nil : value
    }

    var channels:[ChannelReference] {
        var list:[ChannelReference] = []
        var seenIDs = Set<String>()
        var seenNames = Set<String>()
        func append(_ ref:ChannelReference) {
            let trimmed = ref.name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            if !ref.id.isEmpty {
                guard seenIDs.insert(ref.id).inserted else { return }
                seenNames.insert(key)
            } else {
                guard seenNames.insert(key).inserted else { return }
            }
            list.append(ChannelReference(id:ref.id,name:trimmed,creator:ref.creator))
        }
        if !channel.isEmpty {
            append(ChannelReference(id:channelID,name:channel,creator:creator))
        }
        for extra in collaborators ?? [] {
            append(extra)
        }
        return list
    }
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
    // Older cached cards can have the entire compact metadata row as the
    // publisher. Only split a combined label when the suffix looks like stats.
    static func splitByline(_ value:String) -> (name:String,stats:[String]) {
        guard value.contains(" · ") || value.contains(" • ") else { return (value,[]) }
        let parts = value.replacingOccurrences(of:" • ",with:" · ").components(separatedBy:" · ")
        var end = parts.count
        while end > 1 {
            let part = parts[end-1].trimmingCharacters(in:.whitespaces)
            guard part.first?.isNumber == true,
                  part.hasSuffix("ago") || part.hasSuffix("views") || part.hasSuffix("view") ||
                  (part.last.map { "KMB".contains($0) } == true && part.dropLast().allSatisfy({ $0.isNumber || "., ".contains($0) })) ||
                  (end < parts.count && part.allSatisfy({ $0.isNumber || "., ".contains($0) })) else { break }
            end -= 1
        }
        guard end < parts.count else { return (value,[]) }
        return (parts.prefix(end).joined(separator:" · "),Array(parts.dropFirst(end)))
    }

    var displayChannel:String {
        guard (channel.contains(" · ") || channel.contains(" • ")),detail.contains(channel) else { return channel }
        return Self.splitByline(channel).name
    }

    var ageLabel:String {
        if let published { return RelativeDateLabel.fullString(published) }
        return detail.components(separatedBy:" · ").first { $0.contains("ago") } ?? ""
    }
    var metadata:String {
        let name = displayChannel
        var stats = detail
        if name != channel {
            stats = Self.splitByline(channel).stats.joined(separator:" · ")
        } else if !name.isEmpty && stats.hasPrefix(name) {
            let prefix = name + " · "
            if stats == name { stats = "" }
            else if stats.hasPrefix(prefix) { stats.removeFirst(prefix.count) }
        }
        if collaborators?.isEmpty == false,let views,views >= 0,
           stats.isEmpty || stats == ageLabel {
            let label = views.formatted(.number.notation(.compactName)) + (views == 1 ? " view" : " views")
            stats = stats.isEmpty ? label : label + " · " + stats
        }
        guard published != nil else { return stats }
        return (stats.components(separatedBy:" · ").filter { !$0.isEmpty && !$0.contains("ago") } + [ageLabel]).joined(separator:" · ")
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

    // Only accept an ordered chapter list starting at zero. A timestamp
    // mentioned in prose or an isolated link is not a chapter.
    static func fromDescription(_ input:String) -> [Chapter] {
        let separators = CharacterSet(charactersIn:" \t–—-:|•[]()")
        var chapters:[Chapter] = []
        for line in input.prefix(20000).split(whereSeparator:\.isNewline) {
            let row = String(line.drop(while:{ $0.isWhitespace || "•[(-–—".contains($0) }))
            let stamp = row.prefix { $0 == ":" || ($0.isASCII && $0.isNumber) }
            let fields = stamp.split(separator:":",omittingEmptySubsequences:false)
            guard (2...3).contains(fields.count), (1...3).contains(fields[0].count),
                  fields.dropFirst().allSatisfy({ $0.count == 2 && (Int($0) ?? 60) < 60 }),
                  let boundary = row.dropFirst(stamp.count).unicodeScalars.first,
                  separators.contains(boundary) else { continue }
            let seconds = fields.reduce(0) { $0*60 + (Int($1) ?? 0) }
            let name = String(row.dropFirst(stamp.count).drop(while:{
                $0.isWhitespace || "–—-:|•])".contains($0)
            })).trimmingCharacters(in:.whitespaces)
            guard !name.isEmpty,seconds <= 604800 else { continue }
            if let last = chapters.last {
                guard seconds > last.id else { break }
            } else if seconds != 0 { continue }
            chapters.append(Chapter(id:seconds,title:name))
        }
        return chapters.count >= 3 ? chapters : []
    }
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

struct HomeShelf:Codable,Sendable {
    let title:String
    var ids:[String] = []

    // Use the heading rather than opaque tracking or continuation tokens.
    // Unnamed carousels must not all share one dismissal.
    var key:String {
        let name = title.lowercased().split(whereSeparator:\.isWhitespace).joined(separator:" ")
        return name.isEmpty ? "items:" + ids.prefix(4).joined(separator:",") : "title:" + name
    }

    struct Block:Identifiable {
        let shelf:HomeShelf?
        var clips:[Clip]
        var id:String { (shelf == nil ? "grid:" : "row:") + (clips.first?.id ?? "") }
    }

    // The first surviving card anchors the shelf. Preserve the ranked order
    // within it and never restore a video discarded by eligibility or ranking.
    static func layout(_ clips:[Clip],shelves:[HomeShelf]) -> [Block] {
        var membership = [String:Int]()
        for (index,shelf) in shelves.enumerated() {
            for id in shelf.ids where membership[id] == nil { membership[id] = index }
        }
        var blocks = [Block](), positions = [Int:Int]()
        for clip in clips {
            if let index = membership[clip.id] {
                if let position = positions[index] { blocks[position].clips.append(clip) }
                else {
                    positions[index] = blocks.count
                    blocks.append(Block(shelf:shelves[index],clips:[clip]))
                }
            } else if !blocks.isEmpty,blocks[blocks.count-1].shelf == nil {
                let last = blocks.count-1
                blocks[last].clips.append(clip)
            } else { blocks.append(Block(shelf:nil,clips:[clip])) }
        }
        return blocks
    }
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
    var collaborators:[ChannelReference] = []
    var clips: [Clip] = []
    var token: String?
    var endpoint:String?
    var version = ""
    var visitor = ""
    var commentCount:Int?
    var commentsToken: String?
    var newestCommentsToken:String?
    var liveChatToken:String?
    var liveChatReloadToken:String?
    var innerTubeAPIKey:String?
    var innerTubeContextJSON:Data?
    var discussion: [DiscussionItem] = []
    var banner:URL?
    var sections:[ChannelSection] = []
    var homeShelves:[HomeShelf] = []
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

    static func splitCollaboratorNames(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lowered = trimmed.lowercased()
        if lowered.range(of: #"\s+and\s+(\d+\s+)?others?$"#, options: .regularExpression) != nil {
            return []
        }
        let normalized = trimmed
            .replacingOccurrences(of: ", and ", with: "\n")
            .replacingOccurrences(of: " and ", with: "\n")
            .replacingOccurrences(of: ", ", with: "\n")
        let names = normalized.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return names.count >= 2 ? names : []
    }

    static func parseChannels(
        from sources: [Any?],
        fallbackName: String = "",
        fallbackID: String = "",
        fallbackCreator: ChannelInfo? = nil
    ) -> [ChannelReference] {
        var dialogChannels: [ChannelReference] = []
        var runChannels: [ChannelReference] = []
        var stackChannels: [ChannelReference] = []
        var stackAvatars: [ChannelInfo] = []
        var seenDialog = Set<String>()
        var seenRuns = Set<String>()

        for source in sources {
            guard let source else { continue }

            // Collect avatars from avatarStackViewModel so dialog/run entries can reuse them if needed.
            if stackAvatars.isEmpty,
               let stack = first("avatarStackViewModel", in: source) as? ObjectMap,
               let avatars = stack["avatars"] as? [ObjectMap],
               avatars.count >= 2 {
                stackAvatars = avatars.map { ChannelInfo.parse($0) }
            }

            // 1. Collaborator dialog: showDialogCommand -> dialogViewModel -> listViewModel -> listItems
            if dialogChannels.count < 2,
               let dialog = first("showDialogCommand", in: source) as? ObjectMap,
               let list = first("listViewModel", in: dialog) as? ObjectMap,
               let items = list["listItems"] as? [ObjectMap] {
                var parsed: [ChannelReference] = []
                var ids = Set<String>()
                for entry in items {
                    guard let item = entry["listItemViewModel"] as? ObjectMap else { continue }
                    let name = text(item["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let id = (first("browseId", in: item["rendererContext"]) ?? first("browseId", in: item)) as? String ?? ""
                    guard !name.isEmpty, id.hasPrefix("UC"), ids.insert(id).inserted else { continue }
                    var creator = ChannelInfo()
                    for candidate in [
                        item["leadingImage"],
                        item["leadingAccessory"],
                        item["decoratedAvatarViewModel"],
                        item["avatar"],
                        item["leadingAsset"],
                        item["thumbnail"]
                    ] {
                        guard let candidate else { continue }
                        creator = ChannelInfo.parse(candidate).merging(creator)
                        if creator.photo != nil && creator.count != nil { break }
                    }
                    let subtitle = text(item["subtitle"])
                    if creator.count == nil && subtitle.lowercased().contains("subscriber") {
                        creator.count = subtitle
                    }
                    let info = (creator.photo != nil || creator.count != nil) ? creator : nil
                    parsed.append(ChannelReference(id: id, name: name, creator: info))
                }
                if parsed.count >= 2 {
                    for ref in parsed where seenDialog.insert(ref.id).inserted {
                        dialogChannels.append(ref)
                    }
                }
            }

            // 2. Classic runs with multiple channel browseEndpoints (with or without " and " separator)
            if runChannels.count < 2,
               let map = source as? ObjectMap,
               let runs = map["runs"] as? [ObjectMap] {
                var parsed: [ChannelReference] = []
                var ids = Set<String>()
                for run in runs {
                    let name = (run["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let id = (first("browseId", in: run["navigationEndpoint"]) ?? first("browseId", in: run["rendererContext"])) as? String ?? ""
                    guard !name.isEmpty, id.hasPrefix("UC"), ids.insert(id).inserted else { continue }
                    parsed.append(ChannelReference(id: id, name: name))
                }
                if parsed.count >= 2 {
                    for ref in parsed where seenRuns.insert(ref.id).inserted {
                        runChannels.append(ref)
                    }
                }
            }

            // 3. avatarStackViewModel with multiple avatars and a compound label
            if stackChannels.count < 2,
               let stack = first("avatarStackViewModel", in: source) as? ObjectMap,
               let avatars = stack["avatars"] as? [ObjectMap],
               avatars.count >= 2 {
                let names = splitCollaboratorNames(text(stack["text"]))
                if names.count >= 2 {
                    stackChannels = names.enumerated().map { index, name in
                        let creator = index < avatars.count ? ChannelInfo.parse(avatars[index]) : nil
                        let info = creator.flatMap { ($0.photo != nil || $0.count != nil) ? $0 : nil }
                        return ChannelReference(id: "", name: name, creator: info)
                    }
                }
            }
        }

        func backfillAvatars(_ channels: inout [ChannelReference]) {
            if !stackAvatars.isEmpty {
                for index in 0..<min(stackAvatars.count, channels.count) {
                    let merged = stackAvatars[index].merging(channels[index].creator)
                    if merged.photo != nil || merged.count != nil {
                        channels[index].creator = merged
                    }
                }
            }
            if let fallbackCreator, !channels.isEmpty,
               (fallbackID.isEmpty || channels[0].id == fallbackID) {
                let merged = fallbackCreator.merging(channels[0].creator)
                if merged.photo != nil || merged.count != nil {
                    channels[0].creator = merged
                }
            }
        }

        if dialogChannels.count >= 2 {
            backfillAvatars(&dialogChannels)
            return dialogChannels
        }
        if runChannels.count >= 2 {
            backfillAvatars(&runChannels)
            return runChannels
        }
        if stackChannels.count >= 2 { return stackChannels }

        let name = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        return [ChannelReference(id: fallbackID.hasPrefix("UC") ? fallbackID : "", name: name, creator: fallbackCreator)]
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

    private static func ownerVerification(ownerBadges: Any?, channelSources: [Any?]) -> (officialArtist: Bool, verified: Bool) {
        var officialArtist = false
        var verified = false

        func inspectToken(_ raw: String?) {
            guard let raw = raw?.lowercased(), !raw.isEmpty else { return }
            if raw.contains("verified_artist") || raw.contains("official artist") ||
                raw == "audio_badge" || raw == "music_filled" || raw == "music_note" {
                officialArtist = true
                verified = true
            } else if raw.contains("verified") && !raw.contains("unverified") {
                verified = true
            } else if raw == "check_circle_filled" || raw == "check_circle_thick" || raw == "check_circle" {
                verified = true
            }
        }

        func walk(_ node: Any?) {
            guard let node else { return }
            var stack: [Any] = [node]
            while let current = stack.popLast() {
                if let list = current as? [Any] {
                    stack.append(contentsOf: list.reversed())
                } else if let map = current as? ObjectMap {
                    for (key, value) in map where key != "navigationEndpoint" && key != "menu" {
                        if ["style", "iconType", "imageName", "tooltip", "accessibilityText", "label"].contains(key),
                           let str = value as? String {
                            inspectToken(str)
                        } else if value is ObjectMap || value is [Any] {
                            stack.append(value)
                        }
                    }
                }
            }
        }

        walk(ownerBadges)
        for source in channelSources { walk(source) }
        return (officialArtist, verified)
    }

    // A collaborator dialog or avatar stack can share a metadata row with
    // video stats. Only inspect visible text, never the dialog's subscriber counts.
    private static func collaborationStats(_ rows:[[String]],channels:[ChannelReference],
                                           views:String,age:String) -> [String] {
        var count = "", time = ""
        for row in rows {
            for label in row {
                let fields = label.replacingOccurrences(of:" • ",with:" · ").components(separatedBy:" · ")
                for field in fields {
                    let part = field.trimmingCharacters(in:.whitespacesAndNewlines)
                    guard !part.isEmpty,!channels.contains(where:{ $0.name == part }) else { continue }
                    let lower = part.lowercased()
                    if lower.hasSuffix(" ago") || lower == "yesterday" || lower == "just now" {
                        if time.isEmpty { time = part }
                    } else if count.isEmpty {
                        let number = "kmbt".contains(lower.last ?? " ") ? lower.dropLast() : lower[...]
                        let compact = number.first?.isNumber == true &&
                            number.allSatisfy { $0.isNumber || $0.isWhitespace || ".,".contains($0) }
                        if compact || lower.hasSuffix(" views") || lower.hasSuffix(" view") || lower.hasSuffix(" watching") {
                            count = part
                        }
                    }
                }
            }
        }
        // Preserve separate, localized stats rows that do not use English labels.
        if count.isEmpty && time.isEmpty && rows.count > 1 {
            let other = rows.dropFirst().flatMap { $0 }
            if !other.isEmpty { return other }
        }
        return [count.isEmpty ? views : count,time.isEmpty ? age : time].filter { !$0.isEmpty }
    }

    // YouTube uses both renderers and view models, sometimes with a surface
    // prefix. Only inspect the container itself and its header. Searching the
    // whole subtree would turn the main feed into its first nested carousel.
    private static func homeShelfTitle(_ key:String,_ value:Any) -> String? {
        let name = key.lowercased()
        let named = name.contains("carousel") || name.contains("shelf") ||
            name.contains("horizontal")
        guard let node = value as? ObjectMap else {
            return named && value is [Any] ? "" : nil
        }
        let section = key == "richSectionRenderer" || key == "itemSectionRenderer" ||
            key == "sectionViewModel" || key == "collectionViewModel"
        // Inspect only the module and its direct content wrapper. An outer
        // shelf may carry the heading while the child defines its scroll axis.
        var container = node
        var childName = ""
        if (section || named),let content = node["content"] as? ObjectMap {
            let wrappers = content.filter { key,value in
                (key.hasSuffix("Renderer") || key.hasSuffix("ViewModel")) && value is ObjectMap
            }
            if wrappers.count == 1,let entry = wrappers.first,let inner = entry.value as? ObjectMap {
                childName = entry.key.lowercased()
                container = inner
            } else if wrappers.isEmpty {
                container = content
            } else { return nil }
        }
        let cards = container["contents"] ?? container["items"] ?? container["cards"] ?? container["children"]
        guard named || section || cards is [Any] || container["content"] != nil else { return nil }
        guard !name.contains("vertical"),!childName.contains("vertical"),
              !childName.contains("grid"),!childName.contains("section") else { return nil }
        func axis(_ map:ObjectMap) -> String {
            let layout = map["layout"] as? ObjectMap
            let directions:[Any?] = [map["orientation"],map["scrollDirection"],map["layoutType"],map["layout"],
                                     layout?["orientation"],layout?["scrollDirection"],layout?["type"]]
            return directions.compactMap { $0 as? String }.joined(separator:" ").lowercased()
        }
        let direction = axis(container) + ((section || named) && node["content"] != nil ? " " + axis(node) : "")
        guard !direction.contains("vertical"),container["isHorizontal"] as? Bool != false,
              node["isHorizontal"] as? Bool != false else { return nil }
        let horizontal = direction.contains("horizontal") || direction.contains("carousel") ||
            container["isHorizontal"] as? Bool == true || node["isHorizontal"] as? Bool == true ||
            childName.contains("carousel") || childName.contains("horizontal") || childName.contains("shelf")
        guard named || horizontal || section else { return nil }
        // A wrapper around multiple independent rows must not claim every
        // descendant ID or swallow the page's continuation.
        let items = cards as? [ObjectMap] ?? []
        for item in items {
            for child in item.keys {
                let kind = child.lowercased()
                if kind.contains("section") || kind.hasPrefix("richgrid") { return nil }
                guard kind.contains("shelf") || kind.contains("carousel") ||
                      kind.contains("horizontal") || kind.contains("vertical") else { continue }
                // Individual horizontal cards are still children of this row.
                if let nested = item[child] as? ObjectMap,
                   ["items","contents","cards","children","content"].contains(where:{ nested[$0] != nil }) {
                    return nil
                }
            }
        }
        let header = node["header"] ?? container["header"] ?? container["headerRenderer"] ?? container["headerViewModel"]
        let candidates:[Any?] = [node["title"],node["headline"],node["heading"],node["titleText"],
                                  container["title"],container["headline"],container["titleText"],header,
                                  first("title",in:header),first("headline",in:header),
                                  first("titleText",in:header),first("primaryText",in:header)]
        let title = candidates.lazy.map { text($0).trimmingCharacters(in:.whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        if !named && !horizontal {
            // An ordinary grid row is only a responsive layout boundary.
            // Rich sections already delimit a module. Generic sections also
            // need a heading. Never combine multiple nested shelves.
            guard !title.isEmpty || key == "richSectionRenderer",items.count >= 2,
                  !items.contains(where:{ $0["continuationItemRenderer"] != nil }) else { return nil }
        }
        return String(title.prefix(180))
    }

    static func parse(_ data: Data, showcase:Bool = false,home:Bool = false) throws -> Page {
        try parse(root: JSONSerialization.jsonObject(with: data), showcase: showcase,home:home)
    }

    static func parse(root: Any, showcase:Bool = false,home:Bool = false) throws -> Page {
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
        var commentPositions = [String:Double]()
        var pinnedLabels = [String:String]()
        var heartedToolbarKeys = Set<String>()
        var heartedCommentIDs = Set<String>()
        let now = Date()

        // Pre-scan frameworkUpdates entity mutations so toolbar heart states work regardless of tree order.
        if let mutations = ((root as? ObjectMap)?["frameworkUpdates"] as? ObjectMap)
            .flatMap({ $0["entityBatchUpdate"] as? ObjectMap })
            .flatMap({ $0["mutations"] as? [ObjectMap] }) {
            for mutation in mutations {
                let entityKey = mutation["entityKey"] as? String ?? ""
                guard let payload = mutation["payload"] as? ObjectMap,
                      let toolbarState = payload["engagementToolbarStateEntityPayload"] as? ObjectMap else { continue }
                if toolbarState["heartState"] as? String == "TOOLBAR_HEART_STATE_HEARTED" {
                    if !entityKey.isEmpty { heartedToolbarKeys.insert(entityKey) }
                    if let key = toolbarState["key"] as? String,!key.isEmpty { heartedToolbarKeys.insert(key) }
                }
            }
        }
        let types = ["videoRenderer","compactVideoRenderer","gridVideoRenderer","videoWithContextRenderer",
                     "reelItemRenderer","shortsLockupViewModel","lockupViewModel","playlistVideoRenderer","videoViewModel"]
        var groupedIDs = Set<String>()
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
            var stack: [(item: Any, comments: Bool, shelf:Int?)] = [(rootItem, initialComments,nil)]
            outer: while let (item, comments, shelfIndex) = stack.popLast() {
                if let array = item as? [Any] {
                    for child in array.reversed() where child is ObjectMap || child is [Any] {
                        stack.append((child, comments,shelfIndex))
                    }
                    continue
                }
                guard let d = item as? ObjectMap else { continue }
                // The watch teaser and first continuation can carry the video-wide
                // count. Never infer it from reply badges or page sizes.
                if result.commentCount == nil {
                    let header = d["header"] as? ObjectMap
                    if let entry = (d["commentsEntryPointHeaderRenderer"] ?? d["commentsEntryPointHeaderViewModel"]
                        ?? d["commentsHeaderRenderer"] ?? header?["commentsHeaderRenderer"]) as? ObjectMap {
                        for field in ["commentCount","commentsCount","countText","commentCountText"] {
                            guard let raw = entry[field] else { continue }
                            let label = text(raw).split(whereSeparator:{ $0.isWhitespace }).first.map(String.init)
                            if let total = count(raw) ?? count(label),total >= 0 {
                                result.commentCount = total
                                break
                            }
                        }
                    }
                }
                if let v = d["videoOwnerRenderer"] as? ObjectMap {
                    let ownerCreator = ChannelInfo.parse(v)
                    let ownerName = text(v["title"] ?? v["attributedTitle"])
                    let ownerID = first("browseId", in: v) as? String ?? ""
                    let channels = parseChannels(
                        from: [v["title"], v["attributedTitle"], v],
                        fallbackName: ownerName,
                        fallbackID: ownerID,
                        fallbackCreator: ownerCreator
                    )
                    if let primary = channels.first {
                        result.owner = primary.name
                        result.ownerID = primary.id.isEmpty ? (ownerID.hasPrefix("UC") ? ownerID : "") : primary.id
                        result.creator = primary.creator ?? ownerCreator
                        result.collaborators = Array(channels.dropFirst())
                    } else {
                        result.owner = ownerName
                        result.ownerID = ownerID
                        result.creator = ownerCreator
                        result.collaborators = []
                    }
                    continue
                }
                if let v = d["chapterRenderer"] as? ObjectMap {
                    let raw = v["timeRangeStartMillis"]
                    if let ms = (raw as? Int) ?? (raw as? String).flatMap({ Int($0) }),
                       (0...604800000).contains(ms),!result.chapters.contains(where:{ $0.id == ms/1000 }) {
                        result.chapters.append(Chapter(id:ms/1000,title:text(v["title"])))
                    }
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
                        let model = first("commentViewModel",in:thread["commentViewModel"]) as? ObjectMap
                        commentPositions[id] = CommentPosition.seconds(in:model ?? [:]) ?? CommentPosition.seconds(in:thread)
                        if let command = first("continuationCommand",in:thread["replies"]) as? ObjectMap,
                           let token = command["token"] as? String { replyTokens[id] = token }
                        let pinnedText = text(first("pinnedText",in:thread))
                        if !pinnedText.isEmpty {
                            pinnedLabels[id] = pinnedText
                        } else if let badge = first("pinnedCommentBadgeRenderer",in:thread) as? ObjectMap {
                            let label = text(badge["label"])
                            pinnedLabels[id] = label.isEmpty ? "Pinned" : label
                        }
                        if let heart = first("creatorHeart",in:thread) as? ObjectMap,
                           (heart["isHearted"] as? Bool) != false {
                            heartedCommentIDs.insert(id)
                        }
                    }
                    if let comment = thread["comment"], comment is ObjectMap || comment is [Any] {
                        stack.append((comment, true,shelfIndex))
                    }
                    // Reply cursors belong to the thread, never the main page.
                    continue
                }
                if let comment = d["commentRenderer"] as? ObjectMap,let id = comment["commentId"] as? String {
                    let body = text(comment["contentText"])
                    let media = CommentMedia.extract(from:comment)
                    if !body.isEmpty || media != nil {
                        let rawAuthorID = (first("browseId",in:comment["authorEndpoint"]) ?? first("browseId",in:comment["authorText"])) as? String
                        let authorChannelID = rawAuthorID.flatMap { $0.hasPrefix("UC") ? $0 : nil }
                        let badge = first("pinnedCommentBadgeRenderer",in:comment) as? ObjectMap
                        let badgeLabel = badge.map { text($0["label"]) }
                        let pinnedLabel = badgeLabel.map { $0.isEmpty ? "Pinned" : $0 } ?? pinnedLabels[id]
                        let heartMap = first("creatorHeart",in:comment["actionButtons"]) as? ObjectMap
                        let isHearted = (heartMap.map { ($0["isHearted"] as? Bool) != false } ?? false) || heartedCommentIDs.contains(id)
                        result.discussion.append(DiscussionItem(id:id,author:text(comment["authorText"]),authorChannelID:authorChannelID,text:body,
                            replies:count(comment["replyCount"]) ?? 0,likes:count(comment["voteCount"]),
                            dislikes:count(comment["dislikeCount"]),published:commentDate(comment["publishedTimeText"]),
                            imageURL:media,isPinned:pinnedLabel != nil,pinnedLabel:pinnedLabel,isHeartedByCreator:isHearted,
                            playbackSeconds:CommentPosition.seconds(in:comment)))
                    }
                    continue
                }
                if let comment = d["commentEntityPayload"] as? ObjectMap,
                   let p = comment["properties"] as? ObjectMap {
                    let body = text(p["content"])
                    let media = CommentMedia.extract(from:comment)
                    let authorMap = comment["author"] as? ObjectMap
                    let name = text(authorMap?["displayName"])
                    let rawAuthorID = (authorMap?["channelId"] as? String) ?? (first("browseId",in:authorMap) as? String)
                    let authorChannelID = rawAuthorID.flatMap { $0.hasPrefix("UC") ? $0 : nil }
                    let id = p["commentId"] as? String ?? comment["key"] as? String ?? UUID().uuidString
                    let bar = comment["toolbar"] as? ObjectMap
                    let toolbarStateKey = p["toolbarStateKey"] as? String ?? ""
                    let isHearted = (!toolbarStateKey.isEmpty && heartedToolbarKeys.contains(toolbarStateKey))
                        || (bar?["heartState"] as? String == "TOOLBAR_HEART_STATE_HEARTED")
                        || heartedCommentIDs.contains(id)
                    let pinnedLabel = pinnedLabels[id]
                    if !body.isEmpty || media != nil {
                        result.discussion.append(DiscussionItem(id:id,author:name,authorChannelID:authorChannelID,text:body,
                            replies:count(bar?["replyCount"]) ?? 0,
                            likes:count(bar?["likeCountNotliked"] ?? bar?["likeCountNotLiked"] ?? bar?["likeCount"] ?? bar?["likeCountA11y"]),
                            dislikes:count(bar?["dislikeCount"]),published:commentDate(p["publishedTime"]),
                            imageURL:media,isPinned:pinnedLabel != nil,pinnedLabel:pinnedLabel,isHeartedByCreator:isHearted,
                            playbackSeconds:CommentPosition.seconds(in:p) ?? CommentPosition.seconds(in:comment)))
                    }
                    continue
                }
                if let c = d["continuationItemRenderer"], let cmd = first("continuationCommand", in: c) as? ObjectMap,
                   let token = cmd["token"] as? String {
                    if comments { result.commentsToken = result.commentsToken ?? token }
                    else if shelfIndex == nil { result.token = token }
                    continue
                }
                for key in types {
                    guard let v = d[key] as? ObjectMap else { continue }
                    if restricted(v) { continue outer }
                    let short = key.contains("shorts") || key.hasPrefix("reel") || first("reelWatchEndpoint", in: v) != nil ||
                        (first("url",in:v["navigationEndpoint"]) as? String)?.hasPrefix("/shorts/") == true
                    let id = (v["videoId"] ?? v["contentId"] ?? first("videoId", in: v)) as? String ?? ""
                    guard Clip.valid(id) else { continue outer }
                    if seen.contains(id) {
                        // A standalone recommendation can also appear in a later row.
                        // Keep the first card's metadata and give it one shelf owner.
                        if let shelfIndex,groupedIDs.insert(id).inserted {
                            result.homeShelves[shelfIndex].ids.append(id)
                        }
                        continue outer
                    }
                    let meta = (first("lockupMetadataViewModel", in: v) ?? v["metadata"]) as? ObjectMap
                    let rows = first("metadataRows", in: meta) as? [ObjectMap] ?? []
                    let parts = rows.map { row in
                        (row["metadataParts"] as? [ObjectMap] ?? []).map { part in
                            let value = part["text"] ?? (part["avatarStack"] as? ObjectMap).flatMap { first("text", in: $0) }
                            return text(value)
                        }.filter { !$0.isEmpty }
                    }
                    let by = v["ownerText"] ?? v["shortBylineText"] ?? v["longBylineText"]
                    let owner = text(by)
                    let firstRow = parts.first ?? []
                    let byline = Clip.splitByline(firstRow.first ?? "")
                    let rawChannel = owner.isEmpty ? byline.name : owner
                    let browse = first("browseId", in: by ?? meta) as? String ?? ""
                    let avatar = v["channelThumbnailSupportedRenderers"] ?? v["channelThumbnail"] ?? first("avatarViewModel",in:meta)
                    let defaultCreator = avatar.map { ChannelInfo.parse($0) }
                    let parsedChannels = parseChannels(
                        from: [by, meta?["metadata"], meta?["image"], v["avatarStack"]],
                        fallbackName: rawChannel,
                        fallbackID: browse,
                        fallbackCreator: defaultCreator
                    )
                    let primary = parsedChannels.first
                    let channel = primary?.name ?? rawChannel
                    let resolvedBrowse = (primary?.id.hasPrefix("UC") == true ? primary?.id : nil) ?? (browse.hasPrefix("UC") ? browse : "")
                    let creator = primary?.creator ?? defaultCreator
                    let collaborators = parsedChannels.count > 1 ? Array(parsedChannels.dropFirst()) : nil
                    let channelRow: Any? = (owner.isEmpty || firstRow.contains(owner)) ? rows.first : nil
                    let verification = ownerVerification(
                        ownerBadges: v["ownerBadges"],
                        channelSources: [by, channelRow]
                    )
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
                    let viewCount = text(v["viewCountText"] ?? v["shortViewCountText"])
                    let views = [viewCount, text(v["publishedTimeText"])].filter { !$0.isEmpty }
                    // Compact lockups can put publisher, views and age in the same row.
                    // Never copy an entire row just because one part contains the age.
                    var stats:[String]
                    if collaborators != nil {
                        stats = collaborationStats(parts,channels:parsedChannels,views:viewCount,
                                                   age:text(v["publishedTimeText"]))
                    } else {
                        stats = parts.dropFirst().flatMap { $0 }
                        if owner.isEmpty || byline.name == owner {
                            stats = byline.stats + Array(firstRow.dropFirst()) + stats
                        } else {
                            stats = firstRow + stats
                        }
                        if stats.isEmpty {
                            stats = views
                        } else {
                            if stats.allSatisfy({ $0.contains("ago") }),!viewCount.isEmpty {
                                stats.insert(viewCount,at:0)
                            }
                            if !stats.contains(where:{ $0.contains("ago") }),let age = views.first(where:{ $0.contains("ago") }) {
                                stats.append(age)
                            }
                        }
                    }
                    let detail = stats.joined(separator:" · ")
                    seen.insert(id)
                    if let shelfIndex,groupedIDs.insert(id).inserted {
                        result.homeShelves[shelfIndex].ids.append(id)
                    }
                    result.clips.append(Clip(id: id, title: title, channel: channel,
                        channelID: resolvedBrowse, length:length,detail:detail,
                        short:short && !live,creator:creator,collaborators:collaborators,live:live ? true : nil,
                        officialArtist:verification.officialArtist ? true : nil,
                        verifiedChannel:verification.verified ? true : nil))
                    continue outer
                }
                let isComments = comments || (d["targetId"] as? String)?.contains("comment") == true
                    || (d["sectionIdentifier"] as? String)?.contains("comment") == true
                for k in d.keys.sorted().reversed() where !["trackingParams","header","topbar","sidebar"].contains(k) {
                    if let value = d[k], value is ObjectMap || value is [Any] {
                        var group = shelfIndex
                        if home,group == nil,!isComments,!k.lowercased().contains("comment"),
                           let label = homeShelfTitle(k,value) {
                            group = result.homeShelves.count
                            result.homeShelves.append(HomeShelf(title:label))
                        }
                        stack.append((value, isComments || k.lowercased().contains("comment"),group))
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
        if !home,let secondary = first("secondaryResults",in:root),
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
            if let seconds = commentPositions[id] { result.discussion[index].playbackSeconds = seconds }
            if let label = pinnedLabels[id], !result.discussion[index].isPinned {
                result.discussion[index].isPinned = true
                result.discussion[index].pinnedLabel = label
            }
            if heartedCommentIDs.contains(id) {
                result.discussion[index].isHeartedByCreator = true
            }
        }
        result.homeShelves.removeAll { $0.ids.isEmpty }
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

    static func initial(_ html: String,showcase:Bool = false,home:Bool = false) throws -> Page {
        if let data = scriptObject("ytInitialData",in:html),var page = try? parse(data,showcase:showcase,home:home) {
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
        let id: UUID
        let task: Task<Void,Never>
        var listeners: [UUID:CheckedContinuation<Page,Error>]
    }

    private var entries:[String:Entry] = [:]

    func run(key:String,operation:@escaping @Sendable () async throws -> Page) async throws -> Page {
        try Task.checkCancellation()
        let listener = UUID()
        let page:Page = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if entries[key] != nil {
                    entries[key]?.listeners[listener] = continuation
                    return
                }
                let id = UUID()
                let task = Task {
                    let result:Result<Page,Error>
                    do { result = .success(try await operation()) }
                    catch { result = .failure(error) }
                    guard let entry = entries[key], entry.id == id else { return }
                    entries[key] = nil
                    if case .success(let page) = result, let media = page.media, media.id == key {
                        metadata.store(media,related:page.clips)
                    }
                    for waiter in entry.listeners.values { waiter.resume(with:result) }
                }
                entries[key] = Entry(id:id,task:task,listeners:[listener:continuation])
            }
        } onCancel: {
            Task { await self.cancel(listener,for:key) }
        }
        try Task.checkCancellation()
        return page
    }

    private func cancel(_ listener:UUID,for key:String) {
        guard let waiter = entries[key]?.listeners.removeValue(forKey:listener) else { return }
        waiter.resume(throwing:CancellationError())
        if entries[key]?.listeners.isEmpty == true {
            entries.removeValue(forKey:key)?.task.cancel()
        }
    }

    private var metadata = PublicVideoMetadata()
    func cached(_ id:String) -> PublicVideoMetadata.Value? { metadata.value(id) }
}

// Only retain stable fields from the cookie-free public watch request.
// Playback, continuation tokens and explicit refreshes always use a fresh page.
struct PublicVideoMetadata {
    struct Value {
        let fetched:Date
        var published:Date?
        var category:String?
        var tags:[String]
        var live:Bool?
        var related:[Clip]?
    }
    private var values:[String:Value] = [:]
    private var order:[String] = []
    private var relatedOrder:[String] = []
    let capacity:Int

    init(capacity:Int = 512) { self.capacity = max(1,capacity) }

    mutating func store(_ media:PublicMedia,related:[Clip] = [],now:Date = Date()) {
        guard media.status == "OK" else { return }
        if values[media.id] == nil {
            if order.count == capacity {
                let oldest = order.removeFirst()
                values[oldest] = nil
                relatedOrder.removeAll { $0 == oldest }
            }
            order.append(media.id)
        }
        // Keep only complete, small batches of public cards for Home seed lookups.
        relatedOrder.removeAll { $0 == media.id }
        let keep = !related.isEmpty && related.count <= 100
        if keep {
            relatedOrder.append(media.id)
            if relatedOrder.count > 24 { values[relatedOrder.removeFirst()]?.related = nil }
        }
        values[media.id] = Value(fetched:now,published:media.published,category:media.category,
                                 tags:media.tags,live:media.live,related:keep ? related : nil)
    }

    func value(_ id:String,now:Date = Date()) -> Value? {
        guard var entry = values[id] else { return nil }
        let age = now.timeIntervalSince(entry.fetched)
        guard age >= 0, age < 7 * 86400 else { return nil }
        if age >= 86400 { entry.category = nil; entry.tags = [] }
        if age >= 300 { entry.related = nil }
        if age >= 45 { entry.live = nil }
        return entry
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
            page = try FeedParser.parse(data,home:feed == .home || feed == .explore)
            page.version = last.version
            page.visitor = last.visitor
            if comments && page.commentsToken == nil { page.commentsToken = page.token }
        } else {
            let html = String(decoding:data, as:UTF8.self)
            if case .related(let id) = feed {
                let media = PublicMedia.parse(html, id:id)
                try Task.checkCancellation()
                page = (try? FeedParser.initial(html)) ?? Page()
                page.description = media?.description ?? ""
                if page.chapters.isEmpty {
                    page.chapters = Chapter.fromDescription(page.description)
                }
                page.tags = media?.tags ?? []
                page.media = media
            } else {
                let showcase:Bool
                if case .channelHome = feed { showcase = true } else { showcase = false }
                page = try FeedParser.initial(html,showcase:showcase,home:feed == .home || feed == .explore)
                if showcase { page.token = nil }
            }
        }
        try Task.checkCancellation()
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

    func relatedCards(_ id:String,refresh:Bool) async throws -> [Clip] {
        try Task.checkCancellation()
        if !refresh, let cards = await WatchPageCoalescer.shared.cached(id)?.related { return cards }
        return try await page(.related(id)).clips
    }

    private func publicationDate(_ id:String) async -> Date? {
        if let date = await WatchPageCoalescer.shared.cached(id)?.published { return date }
        return try? await page(.related(id)).media?.published
    }

    func recentShorts(_ clips:[Clip],now:Date = Date(),maxCheck:Int = 16,timeout:Duration = .seconds(4),targetCount:Int? = nil) async -> [Clip] {
        var confirmed = clips.filter { $0.isRecentShort(at:now) }.count
        if let targetCount, confirmed >= targetCount {
            return clips.filter { $0.isRecentShort(at:now) }
        }
        let missing = Array(clips.filter { $0.short && $0.uploadAge(at:now) == Double(Int.max) }.prefix(maxCheck))
        // Refill individual slots as they finish. One slow watch page should
        // neither stall a whole batch nor hold up the next swipe indefinitely.
        let dates = await withTaskGroup(of:(String,Date?)?.self,returning:[String:Date].self) { group in
            guard !missing.isEmpty,!Task.isCancelled else { return [:] }
            var found = [String:Date]()
            var pending = missing.makeIterator()
            group.addTask {
                try? await Task.sleep(for:timeout)
                return nil
            }
            for _ in 0..<6 {
                guard let clip = pending.next() else { break }
                group.addTask { (clip.id,await publicationDate(clip.id)) }
            }
            var finished = 0
            for await result in group {
                guard let (id,date) = result,!Task.isCancelled else { break }
                if let date {
                    found[id] = date
                    if (-86400...31 * 86400).contains(now.timeIntervalSince(date)) {
                        confirmed += 1
                    }
                }
                finished += 1
                if finished == missing.count { break }
                if let targetCount, confirmed >= targetCount { break }
                if let clip = pending.next() {
                    group.addTask { (clip.id,await publicationDate(clip.id)) }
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
