import Foundation

// Each level is a grid of timeline thumbnails. Keep the signed URL in memory only.
struct ScrubSheet: Sendable, Equatable {
    let template:String
    let width,height,count,columns,rows,interval:Int
    var capacity:Int { columns*rows }
    var pages:Int { (count+capacity-1)/capacity }

    static func parse(_ spec:String,id:String) -> [Self] {
        guard Clip.valid(id),spec.utf8.count <= 32768 else { return [] }
        let levels = spec.components(separatedBy:"|")
        guard let base = levels.first,base.contains("$N") else { return [] }
        var result = [Self]()
        for (level,raw) in levels.dropFirst().prefix(8).enumerated() {
            let fields = raw.components(separatedBy:"#")
            guard fields.count == 8,
                  let w = Int(fields[0]),(16...320).contains(w),
                  let h = Int(fields[1]),(8...320).contains(h),
                  let count = Int(fields[2]),(1...100000).contains(count),
                  let cols = Int(fields[3]),(1...20).contains(cols),
                  let rows = Int(fields[4]),(1...20).contains(rows),
                  w*h*cols*rows <= 2_000_000,
                  let ms = Int(fields[5]),(0...3600000).contains(ms),
                  count <= cols*rows || (ms > 0 && fields[6].contains("$M")),
                  !fields[7].isEmpty,!fields[7].contains("&") else { continue }
            let template = base.replacingOccurrences(of:"$L",with:String(level))
                .replacingOccurrences(of:"$N",with:fields[6]) + (base.contains("?") ? "&" : "?") + "sigh=" + fields[7]
            let sheet = Self(template:template,width:w,height:h,count:count,columns:cols,rows:rows,interval:ms)
            guard let url = sheet.url(0),url.scheme == "https",let host = url.host,
                  host == "i.ytimg.com" || host == "i9.ytimg.com",
                  url.user == nil,url.password == nil,url.port == nil,url.fragment == nil,
                  url.path.hasPrefix("/sb/"+id+"/") else { continue }
            result.append(sheet)
        }
        return result
    }
    func url(_ page:Int) -> URL? {
        guard (0..<pages).contains(page) else { return nil }
        return URL(string:template.replacingOccurrences(of:"$M",with:String(page)))
    }
    func index(at seconds:Double,duration:Double) -> Int {
        guard duration.isFinite,duration > 0,seconds.isFinite else { return 0 }
        let step = interval > 0 ? Double(interval)/1000 : duration/Double(count)
        return Int(min(Double(count-1),max(0,seconds/step)))
    }
}

// Only accept directly published HTTPS URLs for the requested public item.
// Never persist, log or modify temporary URLs.
struct PublicMedia: Sendable {
    let id: String
    let status: String
    let title: String?
    var reason: String? = nil
    var description: String?
    var category:String?
    var views:Int?
    var tags:[String] = []
    var published: Date?
    var manifest: URL?
    var combined: URL?
    var previewSheets:[ScrubSheet] = []
    var audio: URL?
    var live:Bool?
    var captionTracks:[URL] = []
    var captions:URL? { captionTracks.first }

    static func parse(_ html:String, id:String, language:String? = nil) -> Self? {
        guard Clip.valid(id), let data = FeedParser.scriptObject("ytInitialPlayerResponse",in:html),
              let payload = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return nil }
        return parse(payload:payload,id:id,language:language)
    }

    static func parse(payload:ObjectMap, id:String, language:String? = nil) -> Self? {
        guard Clip.valid(id),
              let availability = payload["playabilityStatus"] as? ObjectMap,
              let status = availability["status"] as? String else { return nil }
        let details = payload["videoDetails"] as? ObjectMap
        guard status == "OK" else {
            let rawReason = (availability["reason"] as? String)
                ?? (availability["messages"] as? [String])?.joined(separator:" ")
            let trimmed = rawReason?.trimmingCharacters(in:.whitespacesAndNewlines)
            let reason = trimmed.flatMap { $0.isEmpty ? nil : String($0.prefix(240)) }
            return Self(id:id,status:status,title:nil,reason:reason)
        }
        guard details?["videoId"] as? String == id else { return nil }
        var result = Self(id:id,status:status,title:details?["title"] as? String)
        let preferredLanguage:String = {
            if let language,!language.isEmpty,language != PreferredLanguage.system { return language }
            return PreferredLanguage.resolvedCode()
        }()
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
        if let boards = payload["storyboards"] as? ObjectMap,
           let renderer = boards["playerStoryboardSpecRenderer"] as? ObjectMap,
           let spec = renderer["spec"] as? String {
            result.previewSheets = ScrubSheet.parse(spec,id:id)
        }
        result.category = micro?["category"] as? String
        result.views = (details?["viewCount"] as? String).flatMap(Int.init)
        result.tags = details?["keywords"] as? [String] ?? []
        result.description = details?["shortDescription"] as? String
        if let tracks = FeedParser.first("captionTracks",in:payload["captions"]) as? [ObjectMap] {
            func priority(_ track:ObjectMap) -> Int {
                let code = track["languageCode"] as? String
                let name = FeedParser.text(track["name"])
                let auto = track["kind"] as? String == "asr"
                return PreferredLanguage.trackPriority(.init(
                    tag:code,
                    displayName:name,
                    isOriginal:false,
                    isDubbed:false,
                    isAccessibleDescription:false,
                    isForced:false,
                    isAutoGenerated:auto,
                    isDefault:false
                ),preferred:preferredLanguage)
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
        func audioPriority(_ track:ObjectMap) -> Int {
            let info = track["audioTrack"] as? ObjectMap
            let tag = info?["id"] as? String
            let name = info?["displayName"] as? String ?? ""
            let isDefault = info?["audioIsDefault"] as? Bool ?? false
            return PreferredLanguage.trackPriority(.init(
                tag:tag,
                displayName:name,
                isOriginal:PreferredLanguage.isOriginalName(name),
                isDubbed:PreferredLanguage.isDubbedName(name),
                isAccessibleDescription:false,
                isForced:false,
                isAutoGenerated:false,
                isDefault:isDefault
            ),preferred:preferredLanguage)
        }
        let combined = data["formats"] as? [ObjectMap] ?? []
        let combinedURLs = combined.filter {
            ($0["mimeType"] as? String)?.hasPrefix("video/mp4") == true
                && ($0["audioQuality"] != nil || $0["audioChannels"] != nil)
        }.sorted(by:{ audioPriority($0) < audioPriority($1) })
        for track in combinedURLs {
            if let url = trusted(track["url"]) { result.combined = url; break }
        }
        let adaptive = data["adaptiveFormats"] as? [ObjectMap] ?? []
        let adaptiveAudio = adaptive.filter {
            ($0["mimeType"] as? String)?.hasPrefix("audio/mp4") == true
        }.sorted { lhs,rhs in
            let a = audioPriority(lhs), b = audioPriority(rhs)
            if a != b { return a < b }
            let left = (lhs["averageBitrate"] ?? lhs["bitrate"]) as? Int ?? 0
            let right = (rhs["averageBitrate"] ?? rhs["bitrate"]) as? Int ?? 0
            return left > right
        }
        for track in adaptiveAudio {
            if let url = trusted(track["url"]) { result.audio = url; break }
        }
        return result
    }
    func source(audioOnly:Bool) throws -> MediaSource {
        guard status == "OK" else { throw PlaybackError.unavailable(status,reason:reason) }
        if audioOnly {
            guard live != true,let audio else { throw PlaybackError.unsupported }
            return MediaSource(url:audio,title:title,label:"Audio",adaptive:false)
        }
        if live == true {
            guard let manifest else { throw PlaybackError.unsupported }
            return MediaSource(url:manifest,title:title,label:"Live HLS",adaptive:true,live:true)
        }
        if let manifest { return MediaSource(url:manifest,title:title,label:"Adaptive HLS",adaptive:true,live:live) }
        if let combined { return MediaSource(url:combined,title:title,label:"MP4",adaptive:false,live:live) }
        throw PlaybackError.unsupported
    }
}
