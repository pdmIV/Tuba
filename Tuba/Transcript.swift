import Foundation

struct CaptionCue: Decodable, Sendable {
    struct Segment: Decodable, Sendable { let utf8:String }

    let tStartMs:Int?
    let dDurationMs:Int?
    let segs:[Segment]?
    private static let network:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration:config)
    }()

    var text:String {
        segs?.map(\.utf8).joined().trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
    }

    static func load(_ url:URL) async throws -> [Self] {
        try await download(URLRequest(url:url))
    }

    static func download(_ source:URLRequest) async throws -> [Self] {
        var request = source
        request.setValue(Catalog.userAgent,forHTTPHeaderField:"User-Agent")
        let (data,response) = try await network.data(for:request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,http.statusCode == 200 else {
            throw TranscriptError.captionHTTP((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try decode(data)
    }

    static func decode(_ data:Data) throws -> [Self] {
        guard !data.isEmpty else { throw TranscriptError.emptyCaptions }
        guard data.count <= 4_000_000,let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else {
            throw TranscriptError.captionFormat
        }
        func number(_ value:Any?) -> Int? { (value as? Int) ?? Int(FeedParser.text(value)) }
        if let events = root["events"] as? [Any] {
            return events.compactMap { event in
                guard let row = event as? ObjectMap,let start = number(row["tStartMs"]),
                      let segments = row["segs"] as? [Any] else { return nil }
                let words = segments.compactMap { ($0 as? ObjectMap)?["utf8"] as? String }
                return Self(tStartMs:start,dDurationMs:number(row["dDurationMs"]),segs:words.map { Segment(utf8:$0) })
            }
        }
        // The watch page's Show transcript panel uses a different response
        // from timedtext. Skip headings and keep segments in display order.
        guard let rows = FeedParser.first("initialSegments",in:root) as? [Any] else {
            throw TranscriptError.captionFormat
        }
        return rows.compactMap { item in
            guard let entry = item as? ObjectMap,
                  let row = (entry["transcriptSegmentRenderer"] ?? entry["transcriptSegmentViewModel"]) as? ObjectMap,
                  let start = number(row["startMs"]),(0...604_800_000).contains(start) else { return nil }
            let duration = number(row["endMs"]).flatMap { $0 >= start ? $0 - start : nil }
            let text = FeedParser.text(row["snippet"] ?? row["text"])
            return Self(tStartMs:start,dDurationMs:duration,segs:[Segment(utf8:text)])
        }
    }

    func text(at seconds:Double) -> String? {
        guard let tStartMs,let dDurationMs,seconds.isFinite,
              seconds * 1000 >= Double(tStartMs),
              seconds * 1000 < Double(tStartMs) + Double(dDurationMs) else { return nil }
        return text
    }
}

struct VideoTranscript: Sendable {
    let text:String

    static func load(id:String,page:Page,
                     fetch:@Sendable (URLRequest) async throws -> [CaptionCue] = CaptionCue.download) async throws -> Self {
        guard Clip.valid(id),page.media.map({ $0.id == id && $0.status == "OK" && $0.live != true }) ?? (page.watchID == id),
              page.watchID == nil || page.watchID == id else { throw TranscriptError.watchPage }
        var requests = (page.media?.captionTracks ?? []).map { URLRequest(url:$0) }
        if let params = page.transcriptParams,!page.version.isEmpty {
            var panel = URLRequest(url:URL(string:"https://www.youtube.com/youtubei/v1/get_transcript?prettyPrint=false")!)
            panel.httpMethod = "POST"
            panel.setValue("application/json",forHTTPHeaderField:"Content-Type")
            panel.setValue("1",forHTTPHeaderField:"X-YouTube-Client-Name")
            panel.setValue(page.version,forHTTPHeaderField:"X-YouTube-Client-Version")
            let client = ["clientName":"WEB","clientVersion":page.version,"hl":"en","visitorData":page.visitor]
            panel.httpBody = try JSONSerialization.data(withJSONObject:["context":["client":client],"params":params] as ObjectMap)
            requests.insert(panel,at:min(1,requests.count))
        }
        var failure:TranscriptError = .noCaptions
        for var request in requests {
            try Task.checkCancellation()
            request.setValue("https://www.youtube.com/watch?v=\(id)",forHTTPHeaderField:"Referer")
            do {
                if let transcript = try await Self(cues:fetch(request)) { return transcript }
                failure = .emptyCaptions
            } catch let error as TranscriptError { failure = error }
            catch { failure = .captionNetwork }
        }
        try Task.checkCancellation()
        throw failure
    }

    init?(cues:[CaptionCue]) {
        var lines = [String]()
        var previous = [Substring]()
        var previousEnd = 0
        for cue in cues {
            guard let start = cue.tStartMs,(0...604_800_000).contains(start) else { continue }
            let words = cue.text.split(whereSeparator:\.isWhitespace)
            guard !words.isEmpty else { continue }
            let limit = min(previous.count,words.count,24)
            // Rolling automatic captions repeat part of the previous caption.
            let overlap = start <= previousEnd && limit > 0 ?
                (1...limit).reversed().first { previous.suffix($0).elementsEqual(words.prefix($0)) } ?? 0 : 0
            if overlap < words.count { lines.append(words.dropFirst(overlap).joined(separator:" ")) }
            previous = Array(words.suffix(24))
            previousEnd = start + min(6_000,max(0,cue.dDurationMs ?? 2_000))
        }
        guard !lines.isEmpty else { return nil }
        text = lines.joined(separator:" ")
    }

    func excerpts(byteLimit:Int) -> (text:String,sampled:Bool) {
        guard text.utf8.count > byteLimit else { return (text,false) }
        guard byteLimit > 0 else { return ("",true) }
        let bytes = Array(text.utf8)
        let separator = "\n[…]\n"
        let separatorSize = separator.utf8.count
        let sections = min(8,max(1,byteLimit/(separatorSize + 4)))
        let size = (byteLimit - (sections - 1) * separatorSize) / sections
        let excerpts = (0..<sections).map { index in
            var start = sections == 1 ? 0 : (bytes.count - size) * index / (sections - 1)
            var end = start + size
            // Cut only at valid UTF-8 boundaries so samples work in any language.
            while start < end && bytes[start] & 0xc0 == 0x80 { start += 1 }
            while end > start && end < bytes.count && bytes[end] & 0xc0 == 0x80 { end -= 1 }
            return String(decoding:bytes[start..<end],as:UTF8.self)
        }
        return (excerpts.joined(separator:separator),true)
    }
}

struct TranscriptSummary: Codable, Sendable {
    let summary:String
    let topics:[String]

    func checked() throws -> Self {
        let clean = String(summary.trimmingCharacters(in:.whitespacesAndNewlines).prefix(900))
        guard !clean.isEmpty else { throw TranscriptError.noSummary }
        var seen = Set<String>()
        let topics = topics.compactMap { topic -> String? in
            let label = String(topic.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60))
            return !label.isEmpty && seen.insert(label.lowercased()).inserted ? label : nil
        }
        return Self(summary:clean,topics:Array(topics.prefix(6)))
    }
}

enum TranscriptError: LocalizedError {
    case watchPage, captionHTTP(Int), emptyCaptions, captionFormat, captionNetwork
    case noCaptions, noSummary, missingKey, invalidKey, keychain, appleUnavailable
    case openAI(Int), invalidEndpoint, compatible(Int)

    var errorDescription:String? {
        switch self {
        case .watchPage: "Tuba couldn't verify the public watch page for this video."
        case .captionHTTP(let status): "YouTube declined the transcript request (HTTP \(status))."
        case .emptyCaptions: "YouTube returned a transcript without any readable text."
        case .captionFormat: "Tuba couldn't read YouTube's transcript format."
        case .captionNetwork: "Couldn't download the transcript from YouTube. Check your connection and try again."
        case .noCaptions: "YouTube didn't list any public captions or transcript for this video."
        case .noSummary: "The model didn’t return a usable summary."
        case .missingKey: "Save an OpenAI API key in Transcript Insights settings."
        case .invalidKey: "Enter a valid API key without spaces."
        case .invalidEndpoint: "Enter a model ID and an HTTPS URL without credentials, query parameters or a fragment."
        case .compatible(401),.compatible(403): "The endpoint rejected the request. Check its API key and model access."
        case .compatible(let status): "The configured endpoint returned HTTP \(status). Check the URL and model ID."
        case .keychain: "Tuba couldn’t access your API key in the device Keychain."
        case .appleUnavailable: "Apple Intelligence isn’t ready on this device."
        case .openAI(401),.openAI(403): "OpenAI rejected this key or it doesn’t have access to the model."
        case .openAI(429): "OpenAI is rate-limiting the request or the project has run out of API credits."
        case .openAI(let status): "OpenAI couldn’t complete the request (HTTP \(status))."
        }
    }
}
