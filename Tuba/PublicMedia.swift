import Foundation

// Only accept directly published HTTPS URLs for the requested public item.
// Never persist, log or modify temporary URLs.
struct PublicMedia: Sendable {
    let id: String
    let status: String
    let title: String?
    var description: String?
    var category:String?
    var views:Int?
    var tags:[String] = []
    var published: Date?
    var manifest: URL?
    var combined: URL?
    var audio: URL?
    var live:Bool?
    var captionTracks:[URL] = []
    var captions:URL? { captionTracks.first }

    static func parse(_ html:String, id:String) -> Self? {
        guard Clip.valid(id), let data = FeedParser.scriptObject("ytInitialPlayerResponse",in:html),
              let payload = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return nil }
        return parse(payload:payload,id:id)
    }

    static func parse(payload:ObjectMap, id:String) -> Self? {
        guard Clip.valid(id),
              let availability = payload["playabilityStatus"] as? ObjectMap,
              let status = availability["status"] as? String else { return nil }
        let details = payload["videoDetails"] as? ObjectMap
        guard status == "OK" else { return Self(id:id,status:status,title:nil) }
        guard details?["videoId"] as? String == id else { return nil }
        var result = Self(id:id,status:status,title:details?["title"] as? String)
        let micro = (payload["microformat"] as? ObjectMap)?["playerMicroformatRenderer"] as? ObjectMap
        if let raw = (micro?["publishDate"] ?? micro?["uploadDate"]) as? String {
            result.published = Clip.publication(raw)
        }
        let broadcast = micro?["liveBroadcastDetails"] as? ObjectMap
        if let live = (broadcast?["isLiveNow"] ?? details?["isLive"]) as? Bool {
            result.live = live
        } else if broadcast?["endTimestamp"] != nil || details?["isLiveContent"] as? Bool == false {
            result.live = false
        }
        result.category = micro?["category"] as? String
        result.views = (details?["viewCount"] as? String).flatMap(Int.init)
        result.tags = details?["keywords"] as? [String] ?? []
        result.description = details?["shortDescription"] as? String
        if let tracks = FeedParser.first("captionTracks",in:payload["captions"]) as? [ObjectMap] {
            let language = Locale.current.language.languageCode?.identifier
            func priority(_ track:ObjectMap) -> Int {
                let code = track["languageCode"] as? String ?? ""
                let auto = track["kind"] as? String == "asr"
                if let language {
                    if code == language { return auto ? 1 : 0 }
                    if code.hasPrefix(language + "-") { return auto ? 3 : 2 }
                }
                return auto ? 5 : 4
            }
            for track in tracks.sorted(by:{ priority($0) < priority($1) }) {
                guard let raw = track["baseUrl"] as? String,var url = URLComponents(string:raw),
                      url.scheme == "https",["www.youtube.com","youtube.com"].contains(url.host ?? ""),
                      url.path == "/api/timedtext",url.user == nil,url.password == nil,url.port == nil,
                      !(url.queryItems ?? []).contains(where:{ $0.name == "v" && $0.value != id }) else { continue }
                // Keep the signed query bytes intact, including escaped plus signs.
                url.percentEncodedQueryItems = (url.percentEncodedQueryItems ?? []).filter { $0.name != "fmt" } + [.init(name:"fmt",value:"json3")]
                if let address = url.url,!result.captionTracks.contains(address) { result.captionTracks.append(address) }
                if result.captionTracks.count == 3 { break }
            }
        }
        guard let data = payload["streamingData"] as? ObjectMap else { return result }
        func trusted(_ value:Any?) -> URL? {
            guard let raw = value as? String, let url = URL(string:raw), url.scheme == "https",
                  let host = url.host?.lowercased(), host.hasSuffix(".googlevideo.com"),
                  url.user == nil, url.password == nil, url.port == nil else { return nil }
            return url
        }
        result.manifest = trusted(data["hlsManifestUrl"])
        let combined = data["formats"] as? [ObjectMap] ?? []
        for track in combined where (track["mimeType"] as? String)?.hasPrefix("video/mp4") == true {
            guard track["audioQuality"] != nil || track["audioChannels"] != nil else { continue }
            if let url = trusted(track["url"]) { result.combined = url; break }
        }
        let adaptive = data["adaptiveFormats"] as? [ObjectMap] ?? []
        for track in adaptive where (track["mimeType"] as? String)?.hasPrefix("audio/mp4") == true {
            if let url = trusted(track["url"]) { result.audio = url; break }
        }
        return result
    }
    func source(audioOnly:Bool) throws -> MediaSource {
        guard status == "OK" else { throw PlaybackError.unavailable(status) }
        if live == true {
            guard let manifest else { throw PlaybackError.unsupported }
            return MediaSource(url:manifest,title:title,label:"Live HLS",adaptive:true,live:true)
        }
        if audioOnly, let audio { return MediaSource(url:audio,title:title,label:"Audio",adaptive:false) }
        if let manifest { return MediaSource(url:manifest,title:title,label:"Adaptive HLS",adaptive:true,live:live) }
        if let combined { return MediaSource(url:combined,title:title,label:"MP4",adaptive:false,live:live) }
        throw PlaybackError.unsupported
    }
}
