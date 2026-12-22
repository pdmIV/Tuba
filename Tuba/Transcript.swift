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
        struct Track:Decodable { let events:[CaptionCue] }
        let (data,response) = try await network.data(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,data.count <= 4_000_000,
              let track = try? JSONDecoder().decode(Track.self,from:data) else { throw TranscriptError.noCaptions }
        return track.events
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
    case noCaptions, noSummary, missingKey, invalidKey, keychain, appleUnavailable
    case openAI(Int), invalidEndpoint, compatible(Int)

    var errorDescription:String? {
        switch self {
        case .noCaptions: "YouTube didn’t provide a readable transcript for this video."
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
