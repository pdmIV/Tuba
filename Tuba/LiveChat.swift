import Foundation
import SwiftUI

enum LiveChatBadge: String, Hashable, Sendable {
    case owner = "Owner"
    case moderator = "Mod"
    case member = "Member"
    case verified = "Verified"
}

enum LiveChatMode: String, CaseIterable, Hashable, Sendable {
    case live = "Live chat"
    case top = "Top chat"
}

struct LiveChatMessage: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case message, superChat, superSticker, membership, gift
    }

    let id:String
    let author:String
    var authorID = ""
    let text:String
    var header = ""
    var amount = ""
    var timestamp:Date?
    var badges:[LiveChatBadge] = []
    var kind:Kind = .message
}

struct LiveChatBatch: Sendable {
    var messages:[LiveChatMessage] = []
    var deletedIDs:Set<String> = []
    var deletedAuthorIDs:Set<String> = []
    var nextToken:String?
    var clickTrackingParams:String?
    var timeoutMs = 5_000
    var latestTimestampMs:Int64?
    var modeTokens:[LiveChatMode:String] = [:]
    var isReplay = false
}

struct LiveChatInitialPage: Sendable {
    let batch:LiveChatBatch
    let version:String
    let visitor:String
    let apiKey:String?
    var clientNameID:String = "1"
    var clientContext:[String:String] = [:]
    var rawContextJSON:Data? = nil
}

enum LiveChatError: LocalizedError, Sendable {
    case unavailable, noInitialData, missingContinuation, invalidResponse, http(Int), rejected(Int,String), rateLimited(retryAfter:Int?,message:String?), network

    var statusCode:Int? {
        switch self {
        case .http(let status),.rejected(let status,_): status
        case .rateLimited: 429
        default: nil
        }
    }

    var isTerminal:Bool {
        switch self {
        case .unavailable,.http(401),.http(403),.rejected(401,_),.rejected(403,_): true
        default: false
        }
    }

    var shouldFallbackToInitialPage:Bool {
        switch self {
        case .http(400),.rejected(400,_),.missingContinuation,.noInitialData: true
        default: false
        }
    }

    var errorDescription:String? {
        switch self {
        case .unavailable,.noInitialData,.missingContinuation: "Live chat isn’t available for this stream."
        case .invalidResponse: "Tuba couldn’t read the live chat feed."
        case .http(let status): "YouTube declined the live chat request (HTTP \(status))."
        case .rejected(let status,let message): "YouTube declined the live chat request (HTTP \(status): \(message))."
        case .rateLimited(_,let message):
            if let message,!message.isEmpty { "YouTube declined the live chat request (HTTP 429: \(message))." }
            else { "YouTube declined the live chat request (HTTP 429)." }
        case .network: "Couldn’t refresh live chat. Check your connection."
        }
    }

    var shortCode:String {
        switch self {
        case .unavailable: "unavail"
        case .noInitialData: "no-data"
        case .missingContinuation: "no-chat"
        case .invalidResponse: "bad-resp"
        case .http(let status): "http-\(status)"
        case .rejected(let status,_): "http-\(status)"
        case .rateLimited: "http-429"
        case .network: "net"
        }
    }

    func retryDelaySeconds(attempt:Int) -> Int {
        let exponent = min(3,max(0,attempt - 1))
        if case .rateLimited(let retryAfter,_) = self {
            if let retryAfter { return max(2,min(60,retryAfter)) }
            return min(30,5 * (1 << exponent))
        }
        return min(15,3 * (1 << exponent))
    }
}

enum LiveChatParser {
    static let minimumPollMs = 2_000
    static let maximumPollMs = 15_000
    static let defaultPollMs = 5_000

    static func clampTimeout(_ raw:Int?) -> Int {
        max(minimumPollMs,min(raw ?? defaultPollMs,maximumPollMs))
    }

    // Mirrors yt-dlp's exact watch-page path:
    // contents.twoColumnWatchNextResults.conversationBar.liveChatRenderer.continuations[0].reloadContinuationData.continuation
    static func watchReloadToken(in root:ObjectMap) -> String? {
        let twoCol = (root["contents"] as? ObjectMap)?["twoColumnWatchNextResults"] as? ObjectMap
        let renderer = ((twoCol?["conversationBar"] as? ObjectMap)?["liveChatRenderer"]
            ?? (root["conversationBar"] as? ObjectMap)?["liveChatRenderer"]
            ?? FeedParser.first("liveChatRenderer",in:root)) as? ObjectMap
        guard let renderer,renderer["isReplay"] as? Bool != true else { return nil }
        if let entries = renderer["continuations"] as? [ObjectMap],
           let reload = entries.first?["reloadContinuationData"] as? ObjectMap,
           let token = reload["continuation"] as? String,!token.isEmpty {
            return token
        }
        return continuation(in:renderer["continuations"],allowReload:true)?.token
    }

    static func initialToken(in root:ObjectMap) -> String? {
        let twoCol = (root["contents"] as? ObjectMap)?["twoColumnWatchNextResults"] as? ObjectMap
        let candidate = ((twoCol?["conversationBar"] as? ObjectMap)?["liveChatRenderer"]
            ?? (root["conversationBar"] as? ObjectMap)?["liveChatRenderer"]
            ?? FeedParser.first("liveChatRenderer",in:root)) as? ObjectMap
        guard let renderer = candidate,renderer["isReplay"] as? Bool != true else { return nil }
        let modes = modeTokens(in:renderer)
        return modes[.live] ?? modes[.top] ?? continuation(in:renderer["continuations"],allowReload:true)?.token
    }

    static func continuation(in list:Any?,allowReload:Bool = false) -> (token:String,timeoutMs:Int,clickTrackingParams:String?)? {
        guard let entries = list as? [ObjectMap] else { return nil }
        let keys = allowReload
            ? ["invalidationContinuationData","timedContinuationData","reloadContinuationData"]
            : ["invalidationContinuationData","timedContinuationData"]
        for entry in entries {
            for key in keys {
                if let data = entry[key] as? ObjectMap,
                   let token = data["continuation"] as? String,!token.isEmpty {
                    let timeout = data["timeoutMs"] as? Int
                    let tracking = (data["clickTrackingParams"] ?? data["trackingParams"]) as? String
                    return (token,clampTimeout(timeout),tracking)
                }
            }
        }
        return nil
    }

    static func modeTokens(in renderer:Any?) -> [LiveChatMode:String] {
        guard let renderer,
              let menu = FeedParser.first("sortFilterSubMenuRenderer",in:renderer) as? ObjectMap,
              let items = menu["subMenuItems"] as? [ObjectMap] else { return [:] }
        var tokens:[LiveChatMode:String] = [:]
        for item in items {
            let title = FeedParser.text(item["title"]).trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            let token = (FeedParser.first("reloadContinuationData",in:item["continuation"]) as? ObjectMap)?["continuation"] as? String
            guard let token,!token.isEmpty else { continue }
            if title.contains("live chat") { tokens[.live] = token }
            else if title.contains("top chat") { tokens[.top] = token }
        }
        return tokens
    }

    static func messageText(_ value:Any?) -> String {
        if let string = value as? String { return string }
        guard let map = value as? ObjectMap else { return "" }
        if let simple = (map["simpleText"] ?? map["content"]) as? String { return simple }
        guard let runs = map["runs"] as? [ObjectMap] else { return "" }
        return runs.compactMap { run -> String? in
            if let text = run["text"] as? String { return text }
            if let emoji = run["emoji"] as? ObjectMap {
                let isCustom = emoji["isCustomEmoji"] as? Bool == true
                if !isCustom,let id = emoji["emojiId"] as? String,!id.isEmpty { return id }
                if let shortcut = (emoji["shortcuts"] as? [String])?.first,!shortcut.isEmpty { return shortcut }
                if let access = (emoji["accessibility"] as? ObjectMap)?["accessibilityData"] as? ObjectMap,
                   let label = access["label"] as? String,!label.isEmpty { return ":\(label):" }
                return emoji["emojiId"] as? String
            }
            return nil
        }.joined()
    }

    static func parseBadges(_ value:Any?) -> [LiveChatBadge] {
        guard let list = value as? [ObjectMap] else { return [] }
        var result:[LiveChatBadge] = []
        for entry in list {
            guard let badge = entry["liveChatAuthorBadgeRenderer"] as? ObjectMap else { continue }
            let icon = (badge["icon"] as? ObjectMap)?["iconType"] as? String ?? ""
            let tooltip = (badge["tooltip"] as? String ?? "").lowercased()
            let parsed:LiveChatBadge?
            if icon == "OWNER" || tooltip.contains("owner") { parsed = .owner }
            else if icon == "MODERATOR" || tooltip.contains("moderator") { parsed = .moderator }
            else if icon == "VERIFIED" || tooltip.contains("verified") { parsed = .verified }
            else if badge["customThumbnail"] != nil || tooltip.contains("member") { parsed = .member }
            else { parsed = nil }
            if let parsed,!result.contains(parsed) { result.append(parsed) }
        }
        return result
    }

    static func parseDate(_ raw:Any?) -> Date? {
        let string = raw as? String ?? FeedParser.text(raw)
        guard let usec = Double(string),usec.isFinite,usec > 0 else { return nil }
        return Date(timeIntervalSince1970:usec / 1_000_000)
    }

    static func parse(_ data:Data) throws -> LiveChatBatch {
        guard !data.isEmpty,data.count <= 4_000_000,
              let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else {
            throw LiveChatError.invalidResponse
        }
        let contents:ObjectMap
        if let live = (root["continuationContents"] as? ObjectMap)?["liveChatContinuation"] as? ObjectMap {
            contents = live
        } else if let renderer = ((root["contents"] as? ObjectMap)?["liveChatRenderer"]
            ?? (root["conversationBar"] as? ObjectMap)?["liveChatRenderer"]) as? ObjectMap {
            contents = renderer
        } else {
            throw LiveChatError.missingContinuation
        }
        var batch = LiveChatBatch()
        batch.isReplay = contents["isReplay"] as? Bool == true
        if let next = continuation(in:contents["continuations"],allowReload:false)
            ?? continuation(in:contents["continuations"],allowReload:true) {
            batch.nextToken = next.token
            batch.timeoutMs = next.timeoutMs
            batch.clickTrackingParams = next.clickTrackingParams
        }
        batch.modeTokens = modeTokens(in:contents["header"])

        let actions = contents["actions"] as? [ObjectMap] ?? []
        for action in actions {
            if let deleted = action["markChatItemAsDeletedAction"] as? ObjectMap,
               let id = deleted["targetItemId"] as? String,!id.isEmpty {
                batch.deletedIDs.insert(id)
                continue
            }
            if let deleted = action["markChatItemsByAuthorAsDeletedAction"] as? ObjectMap,
               let authorID = deleted["externalChannelId"] as? String,!authorID.isEmpty {
                batch.deletedAuthorIDs.insert(authorID)
                continue
            }
            guard let item = (action["addChatItemAction"] as? ObjectMap)?["item"] as? ObjectMap else { continue }
            if let message = parseItem(item) {
                batch.messages.append(message)
                if let date = message.timestamp {
                    let ms = Int64(date.timeIntervalSince1970 * 1000)
                    batch.latestTimestampMs = max(batch.latestTimestampMs ?? ms,ms)
                }
            }
        }
        return batch
    }

    private static func parseItem(_ item:ObjectMap) -> LiveChatMessage? {
        if let row = item["liveChatTextMessageRenderer"] as? ObjectMap,
           let id = row["id"] as? String,!id.isEmpty {
            let text = messageText(row["message"]).trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let author = FeedParser.text(row["authorName"])
            return LiveChatMessage(
                id:id,
                author:author.isEmpty ? "YouTube" : author,
                authorID:row["authorExternalChannelId"] as? String ?? "",
                text:text,
                timestamp:parseDate(row["timestampUsec"]),
                badges:parseBadges(row["authorBadges"]),
                kind:.message
            )
        }
        if let row = item["liveChatPaidMessageRenderer"] as? ObjectMap,
           let id = row["id"] as? String,!id.isEmpty {
            let author = FeedParser.text(row["authorName"])
            return LiveChatMessage(
                id:id,
                author:author.isEmpty ? "YouTube" : author,
                authorID:row["authorExternalChannelId"] as? String ?? "",
                text:messageText(row["message"]).trimmingCharacters(in:.whitespacesAndNewlines),
                amount:FeedParser.text(row["purchaseAmountText"]),
                timestamp:parseDate(row["timestampUsec"]),
                badges:parseBadges(row["authorBadges"]),
                kind:.superChat
            )
        }
        if let row = item["liveChatPaidStickerRenderer"] as? ObjectMap,
           let id = row["id"] as? String,!id.isEmpty {
            let author = FeedParser.text(row["authorName"])
            let label = ((row["sticker"] as? ObjectMap)?["accessibility"] as? ObjectMap)
                .flatMap { ($0["accessibilityData"] as? ObjectMap)?["label"] as? String } ?? "Sticker"
            return LiveChatMessage(
                id:id,
                author:author.isEmpty ? "YouTube" : author,
                authorID:row["authorExternalChannelId"] as? String ?? "",
                text:label,
                amount:FeedParser.text(row["purchaseAmountText"]),
                timestamp:parseDate(row["timestampUsec"]),
                badges:parseBadges(row["authorBadges"]),
                kind:.superSticker
            )
        }
        if let row = item["liveChatMembershipItemRenderer"] as? ObjectMap,
           let id = row["id"] as? String,!id.isEmpty {
            let author = FeedParser.text(row["authorName"])
            let header = [FeedParser.text(row["headerPrimaryText"]),FeedParser.text(row["headerSubtext"])]
                .filter { !$0.isEmpty }.joined(separator:" · ")
            return LiveChatMessage(
                id:id,
                author:author.isEmpty ? "YouTube" : author,
                authorID:row["authorExternalChannelId"] as? String ?? "",
                text:messageText(row["message"]).trimmingCharacters(in:.whitespacesAndNewlines),
                header:header.isEmpty ? "New member" : header,
                timestamp:parseDate(row["timestampUsec"]),
                badges:parseBadges(row["authorBadges"]),
                kind:.membership
            )
        }
        if let row = item["liveChatSponsorshipsGiftPurchaseAnnouncementRenderer"] as? ObjectMap,
           let id = row["id"] as? String,!id.isEmpty {
            let headerRenderer = (row["header"] as? ObjectMap)?["liveChatSponsorshipsHeaderRenderer"] as? ObjectMap
            let author = FeedParser.text(headerRenderer?["authorName"])
            let header = FeedParser.text(headerRenderer?["primaryText"])
            return LiveChatMessage(
                id:id,
                author:author.isEmpty ? "YouTube" : author,
                authorID:row["authorExternalChannelId"] as? String ?? "",
                text:"",
                header:header.isEmpty ? "Gifted memberships" : header,
                timestamp:parseDate(row["timestampUsec"]),
                badges:parseBadges(headerRenderer?["authorBadges"]),
                kind:.gift
            )
        }
        return nil
    }
}

struct LiveChatState: Sendable {
    static let limit = 250
    static let seenLimit = 5_000
    private(set) var messages:[LiveChatMessage] = []
    private var seen = Set<String>()
    private var seenOrder:[String] = []
    private var seenHead = 0

    mutating func reset() {
        messages = []
        seen = []
        seenOrder = []
        seenHead = 0
    }

    private mutating func recordSeen(_ id:String) -> Bool {
        guard seen.insert(id).inserted else { return false }
        seenOrder.append(id)
        if seen.count > Self.seenLimit {
            let evicted = seenOrder[seenHead]
            seenHead += 1
            seen.remove(evicted)
            if seenHead >= Self.seenLimit / 2 {
                seenOrder.removeFirst(seenHead)
                seenHead = 0
            }
        }
        return true
    }

    mutating func apply(_ batch:LiveChatBatch) {
        if !batch.deletedIDs.isEmpty || !batch.deletedAuthorIDs.isEmpty {
            messages.removeAll {
                batch.deletedIDs.contains($0.id)
                    || (!$0.authorID.isEmpty && batch.deletedAuthorIDs.contains($0.authorID))
            }
        }
        for message in batch.messages where recordSeen(message.id) {
            messages.append(message)
        }
        if messages.count > Self.limit {
            messages.removeFirst(messages.count - Self.limit)
        }
    }
}

enum LiveChatClient {
    private static let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration:config)
    }()

    private static func raw(_ request:URLRequest) async throws -> (Data,URLResponse) {
        let result = try await session.data(for:request)
        try Task.checkCancellation()
        return result
    }

    static func requestLanguage(_ code:String) -> String {
        switch PreferredLanguage.normalizeTag(code) {
        case "zh-hans": "zh-CN"
        case "zh-hant": "zh-TW"
        default: code.isEmpty ? "en" : code
        }
    }

    static func retryAfterSeconds(from response:URLResponse) -> Int? {
        guard let raw = (response as? HTTPURLResponse)?.value(forHTTPHeaderField:"Retry-After")?
            .trimmingCharacters(in:.whitespacesAndNewlines),
              let seconds = Int(raw),seconds >= 0 else { return nil }
        return seconds
    }

    private static func httpError(status:Int,data:Data,response:URLResponse) -> LiveChatError {
        let message = errorMessage(from:data)
        if status == 429 {
            return .rateLimited(retryAfter:retryAfterSeconds(from:response),message:message)
        }
        if let message { return .rejected(status,message) }
        return .http(status)
    }

    static func errorMessage(from data:Data) -> String? {
        guard !data.isEmpty,data.count <= 65_536,
              let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
              let error = root["error"] as? ObjectMap,
              let message = error["message"] as? String else { return nil }
        let clean = message.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let reason = (error["errors"] as? [ObjectMap])?.first?["reason"] as? String
        let status = error["status"] as? String
        let extra = [status,reason].compactMap { $0 }.filter { !$0.isEmpty && !clean.contains($0) }
        let combined = extra.isEmpty ? clean : "\(clean) (\(extra.joined(separator:", ")))"
        return String(combined.prefix(200))
    }

    static func htmlField(_ key:String,in html:String) -> String {
        FeedParser.jsonString(forKey:key,in:html)
    }

    private static func isValidHeaderValue(_ value:String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) && $0 != 92 }
    }

    private static func extractClientContext(from html:String) -> [String:String] {
        guard let data = FeedParser.jsonObject(forKey:"INNERTUBE_CONTEXT",in:html),
              let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
              let client = root["client"] as? ObjectMap else { return [:] }
        var result:[String:String] = [:]
        let allowedKeys = [
            "clientName","clientVersion","hl","gl","visitorData",
            "originalUrl","platform","clientFormFactor","timeZone"
        ]
        for key in allowedKeys {
            if let value = client[key] as? String,!value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private static func clientNameID(from html:String) -> String {
        let pattern = "\"INNERTUBE_CONTEXT_CLIENT_NAME\"\\s*:\\s*\"?([0-9]+)\"?"
        guard let match = html.range(of:pattern,options:.regularExpression) else { return "1" }
        let slice = html[match]
        let digits = slice.filter(\.isNumber)
        return digits.isEmpty ? "1" : String(digits)
    }

    static func strictQueryEncode(_ value:String) -> String {
        let allowed = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters:allowed) ?? value
    }

    static func decodeJSStringLiteral(_ raw:String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        var i = raw.startIndex
        while i < raw.endIndex {
            let ch = raw[i]
            if ch == "\\" {
                let next = raw.index(after:i)
                guard next < raw.endIndex else { break }
                let esc = raw[next]
                switch esc {
                case "x":
                    let h1 = raw.index(after:next)
                    let h2 = h1 < raw.endIndex ? raw.index(after:h1) : raw.endIndex
                    if h2 < raw.endIndex {
                        let end = raw.index(after:h2)
                        if let byte = UInt8(raw[h1..<end],radix:16) {
                            result.append(Character(UnicodeScalar(byte)))
                            i = end
                            continue
                        }
                    }
                    result.append(esc)
                    i = raw.index(after:next)
                case "u":
                    let start = raw.index(after:next)
                    guard let end = raw.index(start,offsetBy:4,limitedBy:raw.endIndex),
                          let scalar = UInt32(raw[start..<end],radix:16).flatMap(UnicodeScalar.init) else {
                        result.append(esc)
                        i = raw.index(after:next)
                        continue
                    }
                    result.append(Character(scalar))
                    i = end
                case "n": result.append("\n"); i = raw.index(after:next)
                case "r": result.append("\r"); i = raw.index(after:next)
                case "t": result.append("\t"); i = raw.index(after:next)
                default: result.append(esc); i = raw.index(after:next)
                }
            } else {
                result.append(ch)
                i = raw.index(after:i)
            }
        }
        return result
    }

    static func extractInitialData(from html:String) -> Data? {
        if let direct = FeedParser.scriptObject("ytInitialData",in:html) {
            return direct
        }
        // Newer popout pages sometimes wrap ytInitialData in JSON.parse('...').
        let pattern = #"ytInitialData(?:["']\])?\s*=\s*JSON\.parse\(\s*'"#
        if let match = html.range(of:pattern,options:.regularExpression) {
            var end = match.upperBound
            var escaped = false
            while end < html.endIndex {
                let ch = html[end]
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "'" {
                    let decoded = decodeJSStringLiteral(String(html[match.upperBound..<end]))
                    return Data(decoded.utf8)
                }
                html.formIndex(after:&end)
            }
        }
        return nil
    }

    static func parseInitialPage(html:String) throws -> LiveChatInitialPage {
        guard let data = extractInitialData(from:html) else {
            throw LiveChatError.noInitialData
        }
        let batch = try LiveChatParser.parse(data)
        if batch.isReplay { throw LiveChatError.unavailable }
        let rawContext = FeedParser.jsonObject(forKey:"INNERTUBE_CONTEXT",in:html)
        let context = extractClientContext(from:html)
        let version = context["clientVersion"] ?? htmlField("INNERTUBE_CLIENT_VERSION",in:html)
        let visitor = context["visitorData"] ?? htmlField("VISITOR_DATA",in:html)
        let apiKey = htmlField("INNERTUBE_API_KEY",in:html)
        let nameID = clientNameID(from:html)
        return LiveChatInitialPage(
            batch:batch,
            version:version,
            visitor:visitor,
            apiKey:apiKey.isEmpty ? nil : apiKey,
            clientNameID:nameID,
            clientContext:context,
            rawContextJSON:rawContext
        )
    }

    static func fetchInitialPage(
        videoID:String,
        language:String = PreferredLanguage.resolvedCode(),
        transport:@Sendable (URLRequest) async throws -> (Data,URLResponse) = raw
    ) async throws -> LiveChatInitialPage {
        guard Clip.valid(videoID) else { throw LiveChatError.unavailable }
        let hl = requestLanguage(language)
        guard let url = URL(string:"https://www.youtube.com/live_chat?is_popout=1&v=\(strictQueryEncode(videoID))&hl=\(strictQueryEncode(hl))") else {
            throw LiveChatError.unavailable
        }
        var request = URLRequest(url:url)
        request.setValue(Catalog.userAgent,forHTTPHeaderField:"User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",forHTTPHeaderField:"Accept")
        request.setValue("\(hl),en;q=0.9",forHTTPHeaderField:"Accept-Language")
        request.setValue("https://www.youtube.com/watch?v=\(videoID)",forHTTPHeaderField:"Referer")
        let data:Data
        let response:URLResponse
        do {
            (data,response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LiveChatError.network
        }
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw httpError(status:status,data:data,response:response) }
        guard data.count <= 8_000_000 else { throw LiveChatError.invalidResponse }
        return try parseInitialPage(html:String(decoding:data,as:UTF8.self))
    }

    static func fetchContinuationPage(
        continuation:String,
        videoID:String? = nil,
        language:String = PreferredLanguage.resolvedCode(),
        transport:@Sendable (URLRequest) async throws -> (Data,URLResponse) = raw
    ) async throws -> LiveChatInitialPage {
        guard !continuation.isEmpty else { throw LiveChatError.unavailable }
        let hl = requestLanguage(language)
        // Mirrors yt-dlp: GET https://www.youtube.com/live_chat?continuation=<token>
        guard let url = URL(string:"https://www.youtube.com/live_chat?continuation=\(strictQueryEncode(continuation))") else {
            throw LiveChatError.unavailable
        }
        var request = URLRequest(url:url)
        request.setValue(Catalog.userAgent,forHTTPHeaderField:"User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",forHTTPHeaderField:"Accept")
        request.setValue("\(hl),en;q=0.9",forHTTPHeaderField:"Accept-Language")
        if let videoID,Clip.valid(videoID) {
            request.setValue("https://www.youtube.com/watch?v=\(videoID)",forHTTPHeaderField:"Referer")
        } else {
            request.setValue("https://www.youtube.com",forHTTPHeaderField:"Referer")
        }
        let data:Data
        let response:URLResponse
        do {
            (data,response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LiveChatError.network
        }
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw httpError(status:status,data:data,response:response)
        }
        guard data.count <= 8_000_000 else { throw LiveChatError.invalidResponse }
        return try parseInitialPage(html:String(decoding:data,as:UTF8.self))
    }

    static func fetch(
        continuation:String,
        version:String,
        visitor:String,
        apiKey:String? = nil,
        videoID:String? = nil,
        clientNameID:String = "1",
        clientContext:[String:String] = [:],
        rawContextJSON:Data? = nil,
        clickTrackingParams:String? = nil,
        playerOffsetMs:Int64? = nil,
        language:String = PreferredLanguage.resolvedCode(),
        transport:@Sendable (URLRequest) async throws -> (Data,URLResponse) = raw
    ) async throws -> LiveChatBatch {
        guard !continuation.isEmpty,!version.isEmpty else { throw LiveChatError.unavailable }
        var components = URLComponents(string:"https://www.youtube.com/youtubei/v1/live_chat/get_live_chat")!
        var queryItems = [URLQueryItem(name:"prettyPrint",value:"false")]
        if let apiKey,!apiKey.isEmpty {
            queryItems.append(URLQueryItem(name:"key",value:apiKey))
        }
        components.queryItems = queryItems
        var request = URLRequest(url:components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue(Catalog.userAgent,forHTTPHeaderField:"User-Agent")
        request.setValue("https://www.youtube.com",forHTTPHeaderField:"Origin")
        if let originalURL = clientContext["originalUrl"],originalURL.hasPrefix("https://www.youtube.com/") {
            request.setValue(originalURL,forHTTPHeaderField:"Referer")
        } else if let videoID,Clip.valid(videoID) {
            request.setValue("https://www.youtube.com/watch?v=\(videoID)",forHTTPHeaderField:"Referer")
        } else {
            request.setValue("https://www.youtube.com",forHTTPHeaderField:"Referer")
        }
        request.setValue(clientNameID.isEmpty ? "1" : clientNameID,forHTTPHeaderField:"X-YouTube-Client-Name")
        request.setValue(version,forHTTPHeaderField:"X-YouTube-Client-Version")
        // Mirror yt-dlp: reuse YouTube's full INNERTUBE_CONTEXT from ytcfg when available.
        var context:ObjectMap
        if let rawContextJSON,
           let parsed = try? JSONSerialization.jsonObject(with:rawContextJSON) as? ObjectMap {
            context = parsed
            var client = (parsed["client"] as? ObjectMap) ?? [:]
            if client["clientName"] == nil { client["clientName"] = "WEB" }
            if client["clientVersion"] == nil { client["clientVersion"] = version }
            if let v = client["visitorData"] as? String,!v.isEmpty,!v.contains("\\"),isValidHeaderValue(v) {
                request.setValue(v,forHTTPHeaderField:"X-Goog-Visitor-Id")
            } else if !visitor.isEmpty,!visitor.contains("\\") {
                client["visitorData"] = visitor
                if isValidHeaderValue(visitor) {
                    request.setValue(visitor,forHTTPHeaderField:"X-Goog-Visitor-Id")
                }
            } else {
                client.removeValue(forKey:"visitorData")
            }
            context["client"] = client
        } else {
            var client:[String:Any] = [
                "clientName":"WEB",
                "clientVersion":version,
                "hl":requestLanguage(language)
            ]
            if let gl = clientContext["gl"],!gl.isEmpty {
                client["gl"] = gl
            }
            if !visitor.isEmpty,!visitor.contains("\\") {
                client["visitorData"] = visitor
                if isValidHeaderValue(visitor) {
                    request.setValue(visitor,forHTTPHeaderField:"X-Goog-Visitor-Id")
                }
            }
            context = ["client":client]
        }
        if let clickTrackingParams,!clickTrackingParams.isEmpty {
            context["clickTracking"] = ["clickTrackingParams":clickTrackingParams]
        }
        var payload:ObjectMap = [
            "context":context,
            "continuation":continuation
        ]
        if let playerOffsetMs {
            payload["currentPlayerState"] = ["playerOffsetMs":String(max(0,playerOffsetMs - 5_000))]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject:payload)
        let data:Data
        let response:URLResponse
        do {
            (data,response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LiveChatError.network
        }
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw httpError(status:status,data:data,response:response)
        }
        return try LiveChatParser.parse(data)
    }
}

@MainActor @Observable
final class LiveChatFeed {
    private(set) var clipID:String?
    private(set) var chat = LiveChatState()
    var mode:LiveChatMode = .live {
        didSet {
            guard oldValue != mode,let token = modeTokens[mode] else { return }
            chat.reset()
            activeToken = token
            ended = false
            problem = nil
            restartPolling()
        }
    }
    private(set) var modeTokens:[LiveChatMode:String] = [:]
    private(set) var loading = false
    private(set) var ended = false
    private(set) var problem:String?

    private struct SessionConfig: Sendable {
        var version = ""
        var visitor = ""
        var apiKey:String?
        var clientNameID = "1"
        var clientContext:[String:String] = [:]
        var rawContextJSON:Data?

        var isComplete:Bool {
            !version.isEmpty && apiKey != nil && rawContextJSON != nil
        }

        static func from(watchPage:Page) -> SessionConfig {
            SessionConfig(
                version:watchPage.version,
                visitor:watchPage.visitor,
                apiKey:watchPage.innerTubeAPIKey,
                clientNameID:"1",
                clientContext:[:],
                rawContextJSON:watchPage.innerTubeContextJSON
            )
        }

        static func from(initialPage:LiveChatInitialPage) -> SessionConfig {
            SessionConfig(
                version:initialPage.version,
                visitor:initialPage.visitor,
                apiKey:initialPage.apiKey,
                clientNameID:initialPage.clientNameID,
                clientContext:initialPage.clientContext,
                rawContextJSON:initialPage.rawContextJSON
            )
        }
    }

    @ObservationIgnored private var activeToken:String?
    @ObservationIgnored private var config = SessionConfig()
    @ObservationIgnored private var clickTrackingParams:String?
    @ObservationIgnored private var startTimeMs:Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    @ObservationIgnored private var liveOffsetMs:Int64 = 0
    @ObservationIgnored private var useHTMLPolling = false
    @ObservationIgnored private var currentClip:Clip?
    @ObservationIgnored private var currentSource = Page()
    @ObservationIgnored private var consumers = Set<UUID>()
    @ObservationIgnored private var pollTask:Task<Void,Never>?
    @ObservationIgnored private var generation = UUID()

    func prepare(clip:Clip,source:Page) {
        if clipID != clip.id {
            stopPolling()
            clipID = clip.id
            chat.reset()
            modeTokens = [:]
            mode = .live
            activeToken = nil
            config = SessionConfig()
            clickTrackingParams = nil
            startTimeMs = Int64(Date().timeIntervalSince1970 * 1000)
            liveOffsetMs = 0
            useHTMLPolling = false
            currentSource = Page()
            loading = false
            ended = false
            problem = nil
        }
        currentClip = clip
        if source.liveChatReloadToken != nil || source.liveChatToken != nil || currentSource.liveChatToken == nil {
            currentSource = source
        }
    }

    func setActive(_ active:Bool,consumer:UUID,clip:Clip,source:Page) {
        if active {
            let changedClip = clipID != clip.id
            prepare(clip:clip,source:source)
            let wasEmpty = consumers.isEmpty
            consumers.insert(consumer)
            if wasEmpty || changedClip || pollTask == nil {
                startPolling()
            }
        } else {
            consumers.remove(consumer)
            if consumers.isEmpty {
                stopPolling()
            }
        }
    }

    func updateSource(_ source:Page,for clipID:String) {
        guard self.clipID == clipID else { return }
        if source.liveChatReloadToken != nil || source.liveChatToken != nil { currentSource = source }
    }

    func retry() {
        problem = nil
        ended = false
        restartPolling()
    }

    private func restartPolling() {
        stopPolling()
        if !consumers.isEmpty { startPolling() }
    }

    private func stopPolling() {
        generation = UUID()
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling() {
        guard pollTask == nil,let clip = currentClip else { return }
        let token = generation
        let source = currentSource
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.poll(clip:clip,source:source,generation:token)
            if self.generation == token { self.pollTask = nil }
        }
    }

    private func poll(clip:Clip,source:Page,generation token:UUID) async {
        problem = nil
        ended = false

        if TubaApp.testing && !Clip.valid(clip.id) {
            chat.apply(LiveChatBatch(messages:[
                LiveChatMessage(id:"fixture-1",author:"Tuba",text:"Welcome to the live chat!",badges:[.owner])
            ]))
            return
        }

        var initialDelayMs = 0
        var diagnostics:[String] = []
        if activeToken == nil || config.version.isEmpty {
            loading = true
            startTimeMs = Int64(Date().timeIntervalSince1970 * 1000)
            liveOffsetMs = 0

            // Step 1 (mirrors yt-dlp): obtain the watch-page reloadContinuationData token + ytcfg.
            var watchPage = source
            if watchPage.liveChatReloadToken == nil || watchPage.innerTubeContextJSON == nil {
                if let fetched = try? await Catalog.shared.page(.related(clip.id)) {
                    guard !Task.isCancelled,self.generation == token else { return }
                    watchPage = fetched
                }
            }
            let watchConfig = SessionConfig.from(watchPage:watchPage)
            if !watchConfig.version.isEmpty { config = watchConfig }

            // Step 2 (mirrors yt-dlp frag_index == 1): GET /live_chat?continuation=<reloadToken>
            let initialPage:LiveChatInitialPage?
            if let reloadToken = watchPage.liveChatReloadToken ?? watchPage.liveChatToken {
                do {
                    initialPage = try await LiveChatClient.fetchContinuationPage(continuation:reloadToken,videoID:clip.id)
                } catch is CancellationError {
                    return
                } catch {
                    diagnostics.append("cont-init:\((error as? LiveChatError)?.shortCode ?? "err")")
                    initialPage = nil
                }
            } else {
                initialPage = nil
            }

            let resolvedInitial:LiveChatInitialPage?
            if let initialPage {
                resolvedInitial = initialPage
            } else {
                do {
                    resolvedInitial = try await LiveChatClient.fetchInitialPage(videoID:clip.id)
                } catch is CancellationError {
                    return
                } catch {
                    diagnostics.append("popout:\((error as? LiveChatError)?.shortCode ?? "err")")
                    resolvedInitial = nil
                }
            }

            if let initial = resolvedInitial {
                guard !Task.isCancelled,self.generation == token else { return }
                if !initial.batch.modeTokens.isEmpty { modeTokens = initial.batch.modeTokens }
                chat.apply(initial.batch)
                if let latest = initial.batch.latestTimestampMs {
                    liveOffsetMs = max(0,latest - startTimeMs)
                }
                // Keep session configuration atomic: never mix fields across watch and chat pages.
                let chatConfig = SessionConfig.from(initialPage:initial)
                if !watchConfig.isComplete && (!chatConfig.version.isEmpty || chatConfig.rawContextJSON != nil) {
                    config = chatConfig
                }
                clickTrackingParams = initial.batch.clickTrackingParams
                activeToken = initial.batch.nextToken ?? initial.batch.modeTokens[.live]
                loading = false
                if activeToken == nil && initial.batch.messages.isEmpty {
                    ended = true
                    return
                }
                if activeToken == initial.batch.nextToken,!initial.batch.messages.isEmpty {
                    initialDelayMs = initial.batch.timeoutMs
                }
            } else {
                loading = false
                ended = watchPage.liveChatReloadToken == nil && watchPage.liveChatToken == nil
                if !ended {
                    let detail = diagnostics.isEmpty ? "" : " [\(diagnostics.joined(separator:", "))]"
                    problem = "Live chat unavailable. Try opening YouTube.\(detail)"
                }
                return
            }
        }

        if initialDelayMs > 0 {
            do { try await Task.sleep(for:.milliseconds(initialDelayMs)) } catch { return }
        }

        var failures = 0
        var refreshedSession = false
        while !Task.isCancelled && self.generation == token {
            guard let continuation = activeToken,!config.version.isEmpty || useHTMLPolling else {
                ended = true
                return
            }
            do {
                let batch:LiveChatBatch
                if useHTMLPolling {
                    let page:LiveChatInitialPage
                    do {
                        page = try await LiveChatClient.fetchContinuationPage(
                            continuation:continuation,
                            videoID:clip.id
                        )
                    } catch is CancellationError {
                        return
                    } catch let contError as LiveChatError where contError.shouldFallbackToInitialPage {
                        diagnostics.append("cont:\(contError.shortCode)")
                        page = try await LiveChatClient.fetchInitialPage(videoID:clip.id)
                    }
                    guard !Task.isCancelled,self.generation == token else { return }
                    let updatedConfig = SessionConfig.from(initialPage:page)
                    if !updatedConfig.version.isEmpty { config = updatedConfig }
                    batch = page.batch
                } else {
                    batch = try await LiveChatClient.fetch(
                        continuation:continuation,
                        version:config.version,
                        visitor:config.visitor,
                        apiKey:config.apiKey,
                        videoID:clip.id,
                        clientNameID:config.clientNameID,
                        clientContext:config.clientContext,
                        rawContextJSON:config.rawContextJSON,
                        clickTrackingParams:clickTrackingParams,
                        playerOffsetMs:liveOffsetMs
                    )
                }
                guard !Task.isCancelled,self.generation == token else { return }
                failures = 0
                refreshedSession = false
                problem = nil
                if batch.isReplay {
                    ended = true
                    return
                }
                if !batch.modeTokens.isEmpty && modeTokens.isEmpty {
                    modeTokens = batch.modeTokens
                }
                if let latest = batch.latestTimestampMs {
                    liveOffsetMs = max(0,latest - startTimeMs)
                }
                clickTrackingParams = batch.clickTrackingParams
                chat.apply(batch)
                guard let next = batch.nextToken ?? (useHTMLPolling ? activeToken : nil) else {
                    ended = true
                    return
                }
                activeToken = next
                try await Task.sleep(for:.milliseconds(batch.timeoutMs))
            } catch is CancellationError {
                return
            } catch let error as LiveChatError {
                guard self.generation == token else { return }
                if case .unavailable = error {
                    ended = true
                    return
                }
                if error.isTerminal {
                    let baseMessage = error.errorDescription ?? "Live chat unavailable."
                    problem = diagnostics.isEmpty ? baseMessage : "\(baseMessage) [\(diagnostics.joined(separator:", "))]"
                    return
                }
                var activeError = error
                let isBadRequest = error.statusCode == 400
                // On HTTP 400 from InnerTube JSON POST, switch seamlessly to YouTube's
                // popout HTML continuation endpoint (which never requires InnerTube API context).
                if isBadRequest,!useHTMLPolling {
                    useHTMLPolling = true
                    var allowFreshRetry = true
                    do {
                        let page = try await LiveChatClient.fetchContinuationPage(
                            continuation:continuation,
                            videoID:clip.id
                        )
                        guard !Task.isCancelled,self.generation == token else { return }
                        if !page.batch.modeTokens.isEmpty { modeTokens = page.batch.modeTokens }
                        chat.apply(page.batch)
                        let pageConfig = SessionConfig.from(initialPage:page)
                        if !pageConfig.version.isEmpty { config = pageConfig }
                        if let next = page.batch.nextToken {
                            activeToken = next
                            failures = 0
                            problem = nil
                            try? await Task.sleep(for:.milliseconds(page.batch.timeoutMs))
                            continue
                        }
                    } catch is CancellationError {
                        return
                    } catch let contError as LiveChatError {
                        diagnostics.append("cont:\(contError.shortCode)")
                        if contError.isTerminal {
                            let baseMessage = contError.errorDescription ?? "Live chat unavailable."
                            problem = "\(baseMessage) [\(diagnostics.joined(separator:", "))]"
                            return
                        }
                        if !contError.shouldFallbackToInitialPage {
                            activeError = contError
                            allowFreshRetry = false
                        }
                    } catch {
                        diagnostics.append("cont:err")
                    }
                    if allowFreshRetry,!refreshedSession {
                        refreshedSession = true
                        do {
                            let fresh = try await LiveChatClient.fetchInitialPage(videoID:clip.id)
                            guard !Task.isCancelled,self.generation == token else { return }
                            if !fresh.batch.modeTokens.isEmpty { modeTokens = fresh.batch.modeTokens }
                            chat.apply(fresh.batch)
                            let freshConfig = SessionConfig.from(initialPage:fresh)
                            if !freshConfig.version.isEmpty { config = freshConfig }
                            if let next = fresh.batch.nextToken {
                                activeToken = next
                                failures = 0
                                problem = nil
                                try? await Task.sleep(for:.milliseconds(fresh.batch.timeoutMs))
                                continue
                            }
                        } catch is CancellationError {
                            return
                        } catch {
                            let code = (error as? LiveChatError)?.shortCode ?? "err"
                            diagnostics.append("retry:\(code)")
                        }
                    }
                }
                failures += 1
                let baseMessage = activeError.errorDescription ?? "Live chat unavailable."
                problem = diagnostics.isEmpty ? baseMessage : "\(baseMessage) [\(diagnostics.joined(separator:", "))]"
                if failures >= 3 { return }
                do { try await Task.sleep(for:.seconds(activeError.retryDelaySeconds(attempt:failures))) } catch { return }
            } catch {
                guard self.generation == token else { return }
                failures += 1
                problem = "Couldn’t refresh live chat. Check your connection."
                if failures >= 3 { return }
                do { try await Task.sleep(for:.seconds(min(10,failures * 3))) } catch { return }
            }
        }
    }
}

struct LiveChatScrollMetrics: Equatable, Sendable {
    var contentOffsetY:Double
    var contentHeight:Double
    var containerHeight:Double
    var topInset:Double
    var bottomInset:Double

    var distanceFromBottom:Double {
        let maxOffsetY = max(-topInset,contentHeight + bottomInset - containerHeight)
        return max(0,maxOffsetY - contentOffsetY)
    }
}

struct LiveChatFollowState: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case none, jump, animate
    }

    static let bottomThreshold = 36.0
    static let animatedJumpLimit = 180.0

    private(set) var followLatest = true
    private(set) var isUserScrolling = false
    private(set) var didInitialScroll = false
    private(set) var distanceFromBottom = 0.0
    private var lastOffsetY:Double?
    private var lastContentHeight = 0.0
    private var lastContainerHeight = 0.0

    mutating func userScrollChanged(_ active:Bool) {
        isUserScrolling = active
        if !active && distanceFromBottom <= Self.bottomThreshold {
            followLatest = true
        }
    }

    mutating func geometryChanged(_ metrics:LiveChatScrollMetrics,hasMessages:Bool) -> Action {
        guard metrics.containerHeight > 0 else { return .none }
        let distance = metrics.distanceFromBottom
        let contentChanged = abs(metrics.contentHeight - lastContentHeight) > 0.5
        let containerChanged = abs(metrics.containerHeight - lastContainerHeight) > 0.5
        let movedUp = lastOffsetY.map { metrics.contentOffsetY < $0 - 0.5 } ?? false

        lastOffsetY = metrics.contentOffsetY
        lastContentHeight = metrics.contentHeight
        lastContainerHeight = metrics.containerHeight
        distanceFromBottom = distance

        if distance <= Self.bottomThreshold {
            followLatest = true
        } else if isUserScrolling && movedUp {
            followLatest = false
        }

        guard hasMessages,followLatest,!isUserScrolling,distance > 1 else { return .none }
        guard contentChanged || containerChanged || !didInitialScroll else { return .none }

        if !didInitialScroll || containerChanged || distance > Self.animatedJumpLimit {
            didInitialScroll = true
            return .jump
        }
        return .animate
    }

    mutating func actionForNewMessage(hasMessages:Bool) -> Action {
        guard hasMessages,followLatest,!isUserScrolling else { return .none }
        if !didInitialScroll {
            didInitialScroll = true
            return .jump
        }
        return .animate
    }

    mutating func jumpToLatest() {
        followLatest = true
        didInitialScroll = true
    }

    mutating func reset() {
        followLatest = true
        isUserScrolling = false
        didInitialScroll = false
        distanceFromBottom = 0
        lastOffsetY = nil
        lastContentHeight = 0
        lastContainerHeight = 0
    }
}

@MainActor @Observable
private final class LiveChatScrollController {
    @ObservationIgnored private var state = LiveChatFollowState()
    private(set) var followingLatest = true

    var isUserScrolling:Bool { state.isUserScrolling }

    private func sync() {
        if followingLatest != state.followLatest {
            followingLatest = state.followLatest
        }
    }

    func userScrollChanged(_ active:Bool) {
        state.userScrollChanged(active)
        sync()
    }

    func geometryChanged(_ metrics:LiveChatScrollMetrics,hasMessages:Bool) -> LiveChatFollowState.Action {
        let action = state.geometryChanged(metrics,hasMessages:hasMessages)
        sync()
        return action
    }

    func actionForNewMessage(hasMessages:Bool) -> LiveChatFollowState.Action {
        let action = state.actionForNewMessage(hasMessages:hasMessages)
        sync()
        return action
    }

    func jumpToLatest() {
        state.jumpToLatest()
        sync()
    }

    func reset() {
        state.reset()
        sync()
    }
}

private extension LiveChatScrollMetrics {
    init(_ geometry:ScrollGeometry) {
        self.init(
            contentOffsetY:Double(geometry.contentOffset.y),
            contentHeight:Double(geometry.contentSize.height),
            containerHeight:Double(geometry.containerSize.height),
            topInset:Double(geometry.contentInsets.top),
            bottomInset:Double(geometry.contentInsets.bottom)
        )
    }
}

struct LiveChatView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    let clip:Clip
    let source:Page
    private let sharedFeed:LiveChatFeed?
    private let detents:Set<PresentationDetent>
    @State private var ownedFeed = LiveChatFeed()
    @State private var consumerID = UUID()

    init(clip:Clip,source:Page,feed:LiveChatFeed? = nil,detents:Set<PresentationDetent> = [.medium,.large]) {
        self.clip = clip
        self.source = source
        sharedFeed = feed
        self.detents = detents
    }

    private var feed:LiveChatFeed { sharedFeed ?? ownedFeed }

    var body:some View {
        let singleDetent = detents.count == 1
        let interactionDetent:PresentationDetent = singleDetent ? (detents.first ?? .medium) : .medium
        NavigationStack {
            LiveChatPanelContent(clip:clip,source:source,feed:feed)
                .navigationTitle("Live chat")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.topBarLeading) {
                        if !feed.ended && feed.problem == nil {
                            Label("Live",systemImage:"circle.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(.red)
                        }
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .onAppear {
            feed.setActive(scenePhase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onChange(of:scenePhase) { _,phase in
            feed.setActive(phase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onChange(of:clip.id) { _,_ in
            feed.setActive(scenePhase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onDisappear {
            feed.setActive(false,consumer:consumerID,clip:clip,source:source)
        }
        .presentationDetents(detents)
        .presentationBackgroundInteraction(.enabled(upThrough:interactionDetent))
        .presentationContentInteraction(singleDetent ? .scrolls : .automatic)
        .presentationDragIndicator(singleDetent ? .visible : .automatic)
    }
}

struct LiveChatInlinePanel: View {
    @Environment(\.scenePhase) private var scenePhase
    let clip:Clip
    let source:Page
    let feed:LiveChatFeed
    let close:() -> Void
    @State private var consumerID = UUID()

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Text("Live chat").font(.headline)
                if !feed.ended && feed.problem == nil {
                    HStack(spacing:4) {
                        Circle().fill(.red).frame(width:6,height:6)
                        Text("Live")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    .padding(.horizontal,7)
                    .padding(.vertical,2)
                    .background(.red.opacity(0.14),in:Capsule())
                }
                Spacer(minLength:0)
                Button("Close live chat",systemImage:"xmark.circle.fill",action:close)
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width:44,height:44)
                    .contentShape(Rectangle())
            }
            .padding(.leading,16)
            .padding(.trailing,6)
            .padding(.vertical,4)
            Divider()
            LiveChatPanelContent(clip:clip,source:source,feed:feed)
        }
        .oledCanvas()
        .onAppear {
            feed.setActive(scenePhase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onChange(of:scenePhase) { _,phase in
            feed.setActive(phase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onChange(of:clip.id) { _,_ in
            feed.setActive(scenePhase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onDisappear {
            feed.setActive(false,consumer:consumerID,clip:clip,source:source)
        }
    }
}

private struct LiveChatPanelContent: View {
    let clip:Clip
    let source:Page
    let feed:LiveChatFeed
    @State private var scroll = LiveChatScrollController()

    private func scrollToBottom(_ proxy:ScrollViewProxy,action:LiveChatFollowState.Action) {
        switch action {
        case .none:
            return
        case .jump:
            proxy.scrollTo("live-chat-bottom",anchor:.bottom)
        case .animate:
            withAnimation(.easeOut(duration:0.18)) {
                proxy.scrollTo("live-chat-bottom",anchor:.bottom)
            }
        }
    }

    var body:some View {
        @Bindable var feed = feed
        let messages = feed.chat.messages
        ScrollViewReader { proxy in
            ScrollView {
                // LiveChatState caps history at 250 lightweight text rows; a non-lazy stack
                // keeps contentSize exact so bottom scrolling never stops short on height estimates.
                VStack(alignment:.leading,spacing:0) {
                    if feed.modeTokens.count > 1 {
                        Picker("Chat mode",selection:$feed.mode) {
                            ForEach(LiveChatMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of:feed.mode) { _,_ in
                            scroll.reset()
                        }
                        .padding(.horizontal,16)
                        .padding(.top,10)
                        .padding(.bottom,8)
                        Divider()
                    }

                    if messages.isEmpty {
                        emptyState
                            .frame(maxWidth:.infinity)
                            .padding(.horizontal,16)
                            .padding(.vertical,24)
                    } else {
                        ForEach(Array(messages.enumerated()),id:\.element.id) { index,message in
                            let highlighted = message.kind != .message
                            let nextHighlighted = index + 1 < messages.count && messages[index + 1].kind != .message
                            LiveChatRow(message:message)
                                .padding(.horizontal,highlighted ? 12 : 16)
                                .padding(.vertical,highlighted ? 4 : 9)
                                .id(message.id)
                            if !highlighted && !nextHighlighted && index + 1 < messages.count {
                                Divider().padding(.leading,54)
                            }
                        }

                        footer
                            .frame(maxWidth:.infinity)
                            .padding(.horizontal,16)
                            .padding(.vertical,14)
                    }

                    Color.clear.frame(height:1)
                        .id("live-chat-bottom")
                }
            }
            .oledCanvas()
            .defaultScrollAnchor(.bottom,for:.initialOffset)
            .defaultScrollAnchor(.bottom,for:.sizeChanges)
            .onScrollPhaseChange { _,phase,_ in
                scroll.userScrollChanged(phase == .interacting || phase == .decelerating)
            }
            .onScrollGeometryChange(for:LiveChatScrollMetrics.self) { geometry in
                LiveChatScrollMetrics(geometry)
            } action: { _,metrics in
                let action = scroll.geometryChanged(metrics,hasMessages:!messages.isEmpty)
                guard action != .none else { return }
                Task { @MainActor in
                    scrollToBottom(proxy,action:action)
                }
            }
            .task(id:messages.last?.id) {
                let hasMessages = messages.last != nil
                guard hasMessages,scroll.followingLatest else { return }
                try? await Task.sleep(for:.milliseconds(16))
                guard !Task.isCancelled else { return }
                let action = scroll.actionForNewMessage(hasMessages:!feed.chat.messages.isEmpty)
                scrollToBottom(proxy,action:action)
            }
            .onChange(of:clip.id) { _,_ in
                scroll.reset()
            }
            .overlay(alignment:.bottom) {
                if !scroll.followingLatest && !messages.isEmpty {
                    Button("Latest messages",systemImage:"arrow.down") {
                        scroll.jumpToLatest()
                        withAnimation(.easeOut(duration:0.2)) {
                            proxy.scrollTo("live-chat-bottom",anchor:.bottom)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.glass)
                    .padding(.bottom,12)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState:some View {
        if feed.loading {
            HStack(spacing:8) {
                ProgressView().controlSize(.small)
                Text("Loading live chat…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if let problem = feed.problem {
            VStack(spacing:8) {
                Text(problem)
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try again") { feed.retry() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                Link("Open live chat in YouTube",destination:clip.link)
                    .font(.caption)
            }
        } else if feed.ended {
            VStack(spacing:8) {
                Image(systemName:"bubble.left.and.text.bubble.right")
                    .font(.title2).foregroundStyle(.tertiary)
                Text("Live chat has ended or is turned off for this stream.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Link("Open live chat in YouTube",destination:clip.link)
                    .font(.caption)
            }
        } else {
            VStack(spacing:8) {
                Image(systemName:"bubble.left.and.text.bubble.right")
                    .font(.title2).foregroundStyle(.tertiary)
                Text("Waiting for live chat messages…")
                    .font(.subheadline).foregroundStyle(.secondary)
                Link("Open live chat in YouTube",destination:clip.link)
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var footer:some View {
        if let problem = feed.problem {
            VStack(spacing:8) {
                Text(problem)
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") { feed.retry() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                Link("Open live chat in YouTube",destination:clip.link)
                    .font(.caption)
            }
        } else if feed.ended {
            VStack(spacing:6) {
                Text("Live chat has ended.")
                    .font(.caption).foregroundStyle(.tertiary)
                Link("Open live chat in YouTube",destination:clip.link)
                    .font(.caption)
            }
        } else {
            Link("Open live chat in YouTube",destination:clip.link)
                .font(.caption)
        }
    }
}

struct LiveChatOverlayInsets: Equatable, Sendable {
    var top:Double
    var leading:Double
    var bottom:Double
    var trailing:Double
}

struct LiveChatOverlayPoint: Equatable, Sendable {
    var x:Double
    var y:Double
}

struct LiveChatOverlaySize: Equatable, Sendable {
    var width:Double
    var height:Double
}

struct LiveChatOverlayRect: Equatable, Sendable {
    var minX:Double
    var minY:Double
    var width:Double
    var height:Double

    var maxX:Double { minX + width }
    var maxY:Double { minY + height }
}

struct LiveChatOverlayLayout: Equatable, Sendable {
    let container:LiveChatOverlaySize
    let safeInsets:LiveChatOverlayInsets

    static let edgeMargin = 6.0
    static let minimumEdgeInset = 8.0
    static let defaultTopPadding = 54.0
    static let defaultBottomPadding = 54.0
    static let defaultTrailingPadding = 10.0
    static let controlOffsetTop = 48.0
    static let controlOffsetBottom = 48.0
    static let controlOffsetTrailing = 8.0
    static let buttonSize = 44.0

    var dragBounds:LiveChatOverlayRect {
        let minX = max(Self.minimumEdgeInset,safeInsets.leading + Self.edgeMargin)
        let minY = max(Self.minimumEdgeInset,safeInsets.top + Self.edgeMargin)
        let maxX = max(minX,container.width - max(Self.minimumEdgeInset,safeInsets.trailing + Self.edgeMargin))
        let maxY = max(minY,container.height - max(Self.minimumEdgeInset,safeInsets.bottom + Self.edgeMargin))
        return LiveChatOverlayRect(minX:minX,minY:minY,width:maxX - minX,height:maxY - minY)
    }

    var defaultPanelFrame:LiveChatOverlayRect {
        let bounds = dragBounds
        let width = min(300.0,max(210.0,container.width * 0.34))
        let top = max(Self.defaultTopPadding,safeInsets.top + Self.controlOffsetTop)
        let bottom = max(Self.defaultBottomPadding,safeInsets.bottom + Self.controlOffsetBottom)
        let trailing = max(Self.defaultTrailingPadding,safeInsets.trailing + Self.controlOffsetTrailing)
        let clampedWidth = min(width,bounds.width)
        let height = max(0.0,container.height - top - bottom)
        let clampedHeight = min(height,bounds.height)
        let origin = clampedOrigin(
            x:container.width - trailing - clampedWidth,
            y:top,
            size:LiveChatOverlaySize(width:clampedWidth,height:clampedHeight)
        )
        return LiveChatOverlayRect(minX:origin.x,minY:origin.y,width:clampedWidth,height:clampedHeight)
    }

    func clampedOrigin(x:Double,y:Double,size:LiveChatOverlaySize) -> LiveChatOverlayPoint {
        let bounds = dragBounds
        let maxOriginX = max(bounds.minX,bounds.maxX - size.width)
        let maxOriginY = max(bounds.minY,bounds.maxY - size.height)
        return LiveChatOverlayPoint(
            x:min(max(bounds.minX,x),maxOriginX),
            y:min(max(bounds.minY,y),maxOriginY)
        )
    }

    func origin(for normalized:LiveChatOverlayPoint,size:LiveChatOverlaySize) -> LiveChatOverlayPoint {
        let bounds = dragBounds
        let travelX = max(0.0,bounds.width - size.width)
        let travelY = max(0.0,bounds.height - size.height)
        return LiveChatOverlayPoint(
            x:bounds.minX + min(max(0.0,normalized.x),1.0) * travelX,
            y:bounds.minY + min(max(0.0,normalized.y),1.0) * travelY
        )
    }

    func normalized(from origin:LiveChatOverlayPoint,size:LiveChatOverlaySize) -> LiveChatOverlayPoint {
        let bounds = dragBounds
        let clamped = clampedOrigin(x:origin.x,y:origin.y,size:size)
        let travelX = max(0.0,bounds.width - size.width)
        let travelY = max(0.0,bounds.height - size.height)
        return LiveChatOverlayPoint(
            x:travelX > 0.001 ? (clamped.x - bounds.minX) / travelX : 1.0,
            y:travelY > 0.001 ? (clamped.y - bounds.minY) / travelY : 0.0
        )
    }

    func panelFrame(normalized:LiveChatOverlayPoint?) -> LiveChatOverlayRect {
        let fallback = defaultPanelFrame
        let size = LiveChatOverlaySize(width:fallback.width,height:fallback.height)
        guard let normalized else { return fallback }
        let origin = origin(for:normalized,size:size)
        return LiveChatOverlayRect(minX:origin.x,minY:origin.y,width:size.width,height:size.height)
    }

    func defaultButtonFrame(relativeTo panel:LiveChatOverlayRect) -> LiveChatOverlayRect {
        let size = LiveChatOverlaySize(width:Self.buttonSize,height:Self.buttonSize)
        // Anchor at the panel header's top-trailing corner where the collapse button sits.
        let targetX = panel.maxX - 10.0 - 14.0 - size.width / 2.0
        let targetY = panel.minY + 20.0 - size.height / 2.0
        let origin = clampedOrigin(x:targetX,y:targetY,size:size)
        return LiveChatOverlayRect(minX:origin.x,minY:origin.y,width:size.width,height:size.height)
    }

    func buttonFrame(normalized:LiveChatOverlayPoint?,panelFrame:LiveChatOverlayRect) -> LiveChatOverlayRect {
        let size = LiveChatOverlaySize(width:Self.buttonSize,height:Self.buttonSize)
        guard let normalized else { return defaultButtonFrame(relativeTo:panelFrame) }
        let origin = origin(for:normalized,size:size)
        return LiveChatOverlayRect(minX:origin.x,minY:origin.y,width:size.width,height:size.height)
    }
}

struct LiveChatOverlay: View {
    private static let coordinateSpace = "live-chat-overlay-space"
    private static let dragThreshold:CGFloat = 6

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("chatOverlayRGB") private var chatOverlayRGB = Palette.unset
    let clip:Clip
    let source:Page
    let feed:LiveChatFeed
    let containerSize:CGSize
    let controlInsets:EdgeInsets
    @Binding var collapsed:Bool
    @Binding var panelPosition:LiveChatOverlayPoint?
    @Binding var buttonPosition:LiveChatOverlayPoint?

    @State private var consumerID = UUID()
    @State private var scroll = LiveChatScrollController()
    @State private var scrollPosition = ScrollPosition(idType:String.self)
    @GestureState private var panelDrag:CGSize?
    @GestureState private var buttonDrag:CGSize?
    @State private var buttonDragStart:CGPoint?
    @State private var buttonDragMoved = false

    private func scrollToBottom(action:LiveChatFollowState.Action) {
        switch action {
        case .none:
            return
        case .jump:
            scrollPosition.scrollTo(edge:.bottom)
        case .animate:
            withAnimation(.easeOut(duration:0.18)) {
                scrollPosition.scrollTo(edge:.bottom)
            }
        }
    }

    private func setCollapsed(_ value:Bool) {
        if !value {
            scroll.reset()
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) {
            collapsed = value
        }
    }

    private func displayedOrigin(
        base:LiveChatOverlayRect,
        translation:CGSize?,
        layout:LiveChatOverlayLayout
    ) -> LiveChatOverlayPoint {
        guard let translation else {
            return LiveChatOverlayPoint(x:base.minX,y:base.minY)
        }
        return layout.clampedOrigin(
            x:base.minX + Double(translation.width),
            y:base.minY + Double(translation.height),
            size:LiveChatOverlaySize(width:base.width,height:base.height)
        )
    }

    private func panelDragGesture(baseFrame:LiveChatOverlayRect,layout:LiveChatOverlayLayout) -> some Gesture {
        DragGesture(minimumDistance:4,coordinateSpace:.named(Self.coordinateSpace))
            .updating($panelDrag) { value,state,_ in
                state = value.translation
            }
            .onEnded { value in
                let size = LiveChatOverlaySize(width:baseFrame.width,height:baseFrame.height)
                let clamped = layout.clampedOrigin(
                    x:baseFrame.minX + Double(value.translation.width),
                    y:baseFrame.minY + Double(value.translation.height),
                    size:size
                )
                panelPosition = layout.normalized(from:clamped,size:size)
            }
    }

    private func buttonDragGesture(baseFrame:LiveChatOverlayRect,layout:LiveChatOverlayLayout) -> some Gesture {
        DragGesture(minimumDistance:0,coordinateSpace:.named(Self.coordinateSpace))
            .updating($buttonDrag) { value,state,_ in
                state = value.translation
            }
            .onChanged { value in
                if buttonDragStart != value.startLocation {
                    buttonDragStart = value.startLocation
                    buttonDragMoved = false
                }
                if hypot(value.translation.width,value.translation.height) >= Self.dragThreshold {
                    buttonDragMoved = true
                }
            }
            .onEnded { value in
                let moved = buttonDragMoved || hypot(value.translation.width,value.translation.height) >= Self.dragThreshold
                buttonDragStart = nil
                buttonDragMoved = false
                if moved {
                    let size = LiveChatOverlaySize(width:baseFrame.width,height:baseFrame.height)
                    let clamped = layout.clampedOrigin(
                        x:baseFrame.minX + Double(value.translation.width),
                        y:baseFrame.minY + Double(value.translation.height),
                        size:size
                    )
                    buttonPosition = layout.normalized(from:clamped,size:size)
                } else {
                    setCollapsed(false)
                }
            }
    }

    private func panelView(baseFrame:LiveChatOverlayRect,layout:LiveChatOverlayLayout) -> some View {
        let origin = displayedOrigin(base:baseFrame,translation:panelDrag,layout:layout)
        let isDragging = panelDrag != nil
        let customOverlay = chatOverlayRGB >= 0
        let tint = customOverlay ? Palette.color(chatOverlayRGB) : Color.black
        let lightTint = customOverlay && Palette.isLight(chatOverlayRGB)
        let ink:Color = lightTint ? .black : .white
        return VStack(spacing:0) {
            HStack(spacing:6) {
                if !feed.ended && feed.problem == nil {
                    Circle().fill(.red).frame(width:7,height:7)
                }
                Text("Live chat").font(.caption.weight(.semibold)).foregroundStyle(ink)
                Spacer(minLength:0)
                Button {
                    setCollapsed(true)
                } label: {
                    Image(systemName:"xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(ink.opacity(0.9))
                        .frame(width:28,height:28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse live chat")
            }
            .padding(.horizontal,10)
            .padding(.top,8)
            .padding(.bottom,4)
            .overlay(alignment:.top) {
                Capsule()
                    .fill(ink.opacity(isDragging ? 0.55 : 0.28))
                    .frame(width:28,height:3)
                    .padding(.top,4)
                    .accessibilityHidden(true)
            }
            .background(tint.opacity(customOverlay ? 0.34 : 0.28))
            .contentShape(Rectangle())
            .gesture(panelDragGesture(baseFrame:baseFrame,layout:layout))

            ScrollView {
                // LiveChatState caps history at 250 lightweight text rows; a non-lazy stack
                // keeps contentSize exact so bottom scrolling never stops short on height estimates.
                VStack(alignment:.leading,spacing:6) {
                    if feed.chat.messages.isEmpty {
                        if feed.loading {
                            ProgressView().tint(ink).padding(.vertical,8)
                                .frame(maxWidth:.infinity)
                        } else if let problem = feed.problem {
                            VStack(alignment:.leading,spacing:4) {
                                Text(problem).font(.caption2).foregroundStyle(ink.opacity(0.85))
                                Button("Retry") { feed.retry() }
                                    .font(.caption2.bold()).foregroundStyle(ink)
                            }
                        } else if feed.ended {
                            Text("Live chat unavailable.")
                                .font(.caption2).foregroundStyle(ink.opacity(0.75))
                        } else {
                            Text("Waiting for messages…")
                                .font(.caption2).foregroundStyle(ink.opacity(0.75))
                        }
                    } else {
                        ForEach(feed.chat.messages) { message in
                            LiveChatRow(message:message,overlay:true,lightOverlay:lightTint).id(message.id)
                        }
                        if let problem = feed.problem {
                            HStack(spacing:6) {
                                Text(problem).font(.caption2).foregroundStyle(ink.opacity(0.8))
                                    .lineLimit(2)
                                Spacer(minLength:0)
                                Button("Retry") { feed.retry() }
                                    .font(.caption2.bold()).foregroundStyle(ink)
                            }
                        }
                    }
                }
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,10)
                .padding(.vertical,6)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($scrollPosition)
            .defaultScrollAnchor(.bottom,for:.initialOffset)
            .defaultScrollAnchor(.bottom,for:.sizeChanges)
            .onScrollPhaseChange { _,phase,_ in
                scroll.userScrollChanged(phase == .interacting || phase == .decelerating)
            }
            .onScrollGeometryChange(for:LiveChatScrollMetrics.self) { geometry in
                LiveChatScrollMetrics(geometry)
            } action: { _,metrics in
                let action = scroll.geometryChanged(metrics,hasMessages:!feed.chat.messages.isEmpty)
                guard action != .none else { return }
                Task { @MainActor in
                    scrollToBottom(action:action)
                }
            }
            .task(id:feed.chat.messages.last?.id) {
                let hasMessages = feed.chat.messages.last != nil
                guard hasMessages,scroll.followingLatest else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                let action = scroll.actionForNewMessage(hasMessages:!feed.chat.messages.isEmpty)
                scrollToBottom(action:action)
            }
            .overlay(alignment:.bottom) {
                if !scroll.followingLatest && !feed.chat.messages.isEmpty {
                    Button {
                        scroll.jumpToLatest()
                        withAnimation(.easeOut(duration:0.2)) {
                            scrollPosition.scrollTo(edge:.bottom)
                        }
                    } label: {
                        Label("Latest",systemImage:"arrow.down")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal,8)
                            .padding(.vertical,4)
                            .background(tint.opacity(0.76),in:Capsule())
                            .foregroundStyle(ink)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom,6)
                }
            }
        }
        .frame(width:baseFrame.width,height:baseFrame.height)
        .background(tint.opacity(customOverlay ? 0.50 : 0.42))
        .clipShape(.rect(cornerRadius:14))
        .overlay {
            RoundedRectangle(cornerRadius:14)
                .strokeBorder(ink.opacity(isDragging ? 0.3 : 0.14),lineWidth:isDragging ? 1 : 0.5)
        }
        .offset(x:origin.x,y:origin.y)
    }

    private func collapsedButton(baseFrame:LiveChatOverlayRect,layout:LiveChatOverlayLayout) -> some View {
        let origin = displayedOrigin(base:baseFrame,translation:buttonDrag,layout:layout)
        let isDragging = buttonDrag != nil && buttonDragMoved
        let isPressed = buttonDrag != nil
        let customOverlay = chatOverlayRGB >= 0
        let tint = customOverlay ? Palette.color(chatOverlayRGB) : Color.black
        let lightTint = customOverlay && Palette.isLight(chatOverlayRGB)
        let ink:Color = lightTint ? .black : .white
        return ZStack {
            Circle()
                .fill(tint.opacity(customOverlay ? 0.62 : 0.52))
            Circle()
                .strokeBorder(ink.opacity(isPressed ? 0.42 : 0.25),lineWidth:0.75)
            Image(systemName:"bubble.left.and.text.bubble.right.fill")
                .font(.system(size:16,weight:.semibold))
                .foregroundStyle(ink)
            if !feed.ended && feed.problem == nil {
                Circle()
                    .fill(.red)
                    .frame(width:7,height:7)
                    .overlay {
                        Circle().strokeBorder(tint.opacity(0.6),lineWidth:1)
                    }
                    .offset(x:12,y:-12)
            }
        }
        .frame(width:40,height:40)
        .opacity(isPressed ? 0.94 : 0.65)
        .scaleEffect(isDragging ? 1.06 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration:0.15),value:isPressed)
        .animation(reduceMotion ? nil : .easeOut(duration:0.15),value:isDragging)
        .frame(width:baseFrame.width,height:baseFrame.height)
        .contentShape(Circle())
        .gesture(buttonDragGesture(baseFrame:baseFrame,layout:layout))
        .offset(x:origin.x,y:origin.y)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Show live chat")
        .accessibilityHint("Opens live chat. Drag to move.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            setCollapsed(false)
        }
    }

    var body:some View {
        let layout = LiveChatOverlayLayout(
            container:LiveChatOverlaySize(width:max(0,Double(containerSize.width)),height:max(0,Double(containerSize.height))),
            safeInsets:LiveChatOverlayInsets(
                top:Double(controlInsets.top),
                leading:Double(controlInsets.leading),
                bottom:Double(controlInsets.bottom),
                trailing:Double(controlInsets.trailing)
            )
        )
        let basePanelFrame = layout.panelFrame(normalized:panelPosition)
        let baseButtonFrame = layout.buttonFrame(normalized:buttonPosition,panelFrame:basePanelFrame)

        ZStack(alignment:.topLeading) {
            if collapsed {
                collapsedButton(baseFrame:baseButtonFrame,layout:layout)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.scale(scale:0.75).combined(with:.opacity))
            } else {
                panelView(baseFrame:basePanelFrame,layout:layout)
                    .transition(.opacity)
            }
        }
        .frame(width:containerSize.width,height:containerSize.height,alignment:.topLeading)
        .coordinateSpace(.named(Self.coordinateSpace))
        .onAppear {
            feed.setActive(scenePhase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onChange(of:scenePhase) { _,phase in
            if phase != .active {
                buttonDragStart = nil
                buttonDragMoved = false
            }
            feed.setActive(phase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onChange(of:clip.id) { _,_ in
            scroll.reset()
            feed.setActive(scenePhase == .active,consumer:consumerID,clip:clip,source:source)
        }
        .onDisappear {
            buttonDragStart = nil
            buttonDragMoved = false
            feed.setActive(false,consumer:consumerID,clip:clip,source:source)
        }
    }
}

struct LiveChatBanner: View {
    let open:() -> Void

    var body:some View {
        Button(action:open) {
            HStack(spacing:8) {
                Label("Live chat",systemImage:"bubble.left.and.text.bubble.right")
                    .font(.subheadline.bold())
                Circle().fill(.red).frame(width:7,height:7)
                Spacer()
                Text("Open")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight:44)
            .padding(.horizontal,12)
            .tubaCardBackground(in:.rect(cornerRadius:14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open live chat")
    }
}

private struct LiveChatRow: View {
    let message:LiveChatMessage
    var overlay = false
    var lightOverlay = false

    private var authorColor:Color {
        if message.badges.contains(.owner) { return overlay && lightOverlay ? .orange : .yellow }
        if message.badges.contains(.moderator) { return overlay && !lightOverlay ? .cyan : .blue }
        if message.badges.contains(.member) { return .green }
        if overlay { return lightOverlay ? .black.opacity(0.75) : .white.opacity(0.82) }
        return .secondary
    }

    private var highlightColor:Color? {
        switch message.kind {
        case .superChat,.superSticker: .orange.opacity(overlay ? 0.34 : 0.16)
        case .membership,.gift: .green.opacity(overlay ? 0.32 : 0.16)
        case .message: nil
        }
    }

    var body:some View {
        if overlay {
            rowBody
                .shadow(color:(lightOverlay ? Color.white : Color.black).opacity(lightOverlay ? 0.45 : 0.85),radius:2,y:1)
                .padding(.vertical,highlightColor == nil ? 1 : 5)
                .padding(.horizontal,highlightColor == nil ? 0 : 7)
                .background {
                    if let highlightColor {
                        RoundedRectangle(cornerRadius:8).fill(highlightColor)
                    }
                }
        } else {
            HStack(alignment:.top,spacing:10) {
                CommentAvatar(name:message.author,size:28)
                rowBody
            }
            .padding(.vertical,highlightColor == nil ? 0 : 8)
            .padding(.horizontal,highlightColor == nil ? 0 : 10)
            .background {
                if let highlightColor {
                    RoundedRectangle(cornerRadius:12).fill(highlightColor)
                }
            }
        }
    }

    private var rowBody:some View {
        let overlayText:Color = lightOverlay ? .black : .white
        return VStack(alignment:.leading,spacing:overlay ? 2 : 3) {
            HStack(spacing:5) {
                Text(message.author)
                    .font(overlay ? Font.caption2.bold() : Font.caption.weight(.semibold))
                    .foregroundStyle(authorColor)
                    .lineLimit(1)
                ForEach(message.badges,id:\.self) { badge in
                    Text(badge.rawValue)
                        .font(.system(size:overlay ? 9 : 10,weight:.semibold))
                        .padding(.horizontal,overlay ? 4 : 5)
                        .padding(.vertical,1)
                        .background(authorColor.opacity(overlay ? 0.28 : 0.2),in:Capsule())
                        .foregroundStyle(authorColor)
                }
                if !message.amount.isEmpty {
                    Text(message.amount)
                        .font(.system(size:overlay ? 9 : 10,weight:.bold))
                        .padding(.horizontal,5)
                        .padding(.vertical,1)
                        .background(.orange.opacity(overlay ? 0.45 : 0.28),in:Capsule())
                        .foregroundStyle(overlay ? overlayText : .primary)
                }
                if !overlay,let timestamp = message.timestamp {
                    Spacer(minLength:0)
                    Text(timestamp.formatted(date:.omitted,time:.shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            if !message.header.isEmpty {
                Text(message.header)
                    .font((overlay ? Font.caption2 : Font.caption).weight(.semibold))
                    .foregroundStyle(overlay ? overlayText.opacity(0.88) : .secondary)
            }
            if !message.text.isEmpty {
                Text(verbatim:message.text)
                    .font(overlay ? .caption : .subheadline)
                    .foregroundStyle(overlay ? overlayText : .primary)
                    .lineSpacing(overlay ? 0 : 2)
                    .textSelection(.enabled)
            }
        }
    }
}
