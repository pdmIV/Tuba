import Foundation

// Only accept directly published HTTPS URLs for the requested public item.
// Never persist, log or modify temporary URLs.
struct PublicMedia: Sendable {
    let id: String
    let status: String
    let title: String?
    var description: String?
    var tags:[String] = []
    var published: Date?
    var manifest: URL?
    var combined: URL?
    var audio: URL?

    static func parse(_ html:String, id:String) -> Self? {
        guard Clip.valid(id), let start = html.range(of:"ytInitialPlayerResponse = ")?.upperBound,
              let end = html.range(of:"</script>", range:start..<html.endIndex)?.lowerBound,
              let close = html[start..<end].lastIndex(of:"}"),
              let payload = try? JSONSerialization.jsonObject(with:Data(html[start...close].utf8)) as? ObjectMap,
              let availability = payload["playabilityStatus"] as? ObjectMap,
              let status = availability["status"] as? String else { return nil }
        let details = payload["videoDetails"] as? ObjectMap
        guard status == "OK" else { return Self(id:id,status:status,title:nil) }
        guard details?["videoId"] as? String == id else { return nil }
        var result = Self(id:id,status:status,title:details?["title"] as? String)
        if let micro = (payload["microformat"] as? ObjectMap)?["playerMicroformatRenderer"] as? ObjectMap,
           let raw = (micro["publishDate"] ?? micro["uploadDate"]) as? String {
            result.published = Clip.publication(raw)
        }
        result.tags = details?["keywords"] as? [String] ?? []
        result.description = details?["shortDescription"] as? String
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
        if audioOnly, let audio { return MediaSource(url:audio,title:title,label:"Audio",adaptive:false) }
        if let manifest { return MediaSource(url:manifest,title:title,label:"Adaptive HLS",adaptive:true) }
        if let combined { return MediaSource(url:combined,title:title,label:"MP4",adaptive:false) }
        throw PlaybackError.unsupported
    }
}
