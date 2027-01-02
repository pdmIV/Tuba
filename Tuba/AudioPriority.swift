import Foundation
import AVFoundation
import UniformTypeIdentifiers

// Keep AVPlayer's video ABR ladder and one synchronized playback clock.
// Only the multivariant index is served locally. Child playlists and segments
// use their original, signed HTTPS URLs and AVFoundation's normal networking.
final class AudioPriorityMaster:NSObject,AVAssetResourceLoaderDelegate,@unchecked Sendable {
    private let data:Data
    private let address = URL(string:"tuba-hls://local/\(UUID().uuidString)/master.m3u8")!
    private static let queue = DispatchQueue(label:"tuba.hls.master")

    init(_ data:Data) { self.data = data; super.init() }

    func asset() -> AVURLAsset {
        let asset = AVURLAsset(url:address)
        asset.resourceLoader.setDelegate(self,queue:Self.queue)
        return asset
    }

    func resourceLoader(_ resourceLoader:AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request:AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == address else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = UTType(filenameExtension:"m3u8")?.identifier ?? "public.m3u-playlist"
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        if let read = request.dataRequest {
            let offset = read.currentOffset
            guard offset >= 0,offset <= Int64(data.count) else {
                request.finishLoading(with:URLError(.badServerResponse))
                return true
            }
            let start = Int(offset)
            let length = read.requestsAllDataToEndOfResource ? data.count-start :
                min(data.count-start,max(0,read.requestedLength-Int(offset-read.requestedOffset)))
            read.respond(with:data.subdata(in:start..<(start+length)))
        }
        request.finishLoading()
        return true
    }

    static func trusted(_ value:String) -> Bool {
        guard let url = URL(string:value),url.scheme == "https",
              let host = url.host?.lowercased(),host.hasSuffix(".googlevideo.com"),
              url.user == nil,url.password == nil,url.port == nil else { return false }
        return true
    }

    // Split only unquoted commas (not codec lists, names or URL parameters).
    private static func attributes(_ line:String) -> [String:String] {
        guard let colon = line.firstIndex(of:":") else { return [:] }
        var quoted = false
        let fields = line[line.index(after:colon)...].split { c in
            if c == "\"" { quoted.toggle() }
            return !quoted && c == ","
        }
        var result:[String:String] = [:]
        for field in fields {
            let pair = field.split(separator:"=",maxSplits:1)
            guard pair.count == 2 else { continue }
            result[String(pair[0])] = String(pair[1]).trimmingCharacters(in:CharacterSet(charactersIn:"\""))
        }
        return result
    }

    private static func tier(_ uri:String) -> Int? {
        guard let url = URL(string:uri) else { return nil }
        let parts = url.pathComponents
        var tag = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "itag" }?.value
        if let i = parts.firstIndex(of:"itag"),i+1 < parts.count { tag = parts[i+1] }
        switch tag {
        case "139","233": return 0
        case "140","234": return 1
        default: return nil
        }
    }

    static func rewrite(_ input:String,keepValidatedOriginal:Bool = false) -> String? {
        guard input.hasPrefix("#EXTM3U"),input.contains("#EXT-X-STREAM-INF:"),
              !input.contains("#EXT-X-KEY:"),
              !input.contains("#EXT-X-SESSION-KEY:"),!input.contains("#EXT-X-DEFINE:"),
              !input.contains("#EXT-X-CONTENT-STEERING:") else { return nil }
        var lines = input.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n")
        var groups:[String:[Int:[String]]] = [:]
        var codecs:[String:String] = [:]
        var variants:[(Int,[String:String])] = []
        for (i,line) in lines.enumerated() where !line.isEmpty {
            if !line.hasPrefix("#") {
                guard trusted(line) else { return nil }
                continue
            }
            guard line.hasPrefix("#EXT-X-STREAM-INF:") || line.contains("URI=") ||
                  line.hasPrefix("#EXT-X-MEDIA:") else { continue }
            let fields = attributes(line)
            if line.contains("URI=") {
                guard let uri = fields["URI"],trusted(uri) else { return nil }
            }
            if line.hasPrefix("#EXT-X-MEDIA:"),fields["TYPE"] == "AUDIO" {
                guard let id = fields["GROUP-ID"],let uri = fields["URI"],let quality = tier(uri) else { return nil }
                // Match the entire set of languages, roles, names and channel
                // layouts. Never exchange a dub or audio description for a bitrate.
                let identity = ["LANGUAGE","ASSOC-LANGUAGE","NAME","DEFAULT","AUTOSELECT","CHARACTERISTICS","CHANNELS"]
                    .map { fields[$0] ?? "" }.joined(separator:"\u{1f}")
                groups[id,default:[:]][quality,default:[]].append(identity)
            } else if line.hasPrefix("#EXT-X-STREAM-INF:"),let id = fields["AUDIO"],
                      let codec = fields["CODECS"]?.split(separator:",").first(where:{ $0.hasPrefix("mp4a.") }) {
                if let prior = codecs[id],prior != String(codec) { return nil }
                codecs[id] = String(codec)
                if fields["RESOLUTION"] != nil { variants.append((i,fields)) }
            }
        }
        var changed = false
        for (i,fields) in variants {
            guard let low = fields["AUDIO"],let source = groups[low],source.count == 1,
                  let tracks = source[0],let oldCodec = codecs[low],
                  let high = groups.keys.sorted().first(where:{ key in
                      groups[key]?.count == 1 && groups[key]?[1]?.sorted() == tracks.sorted() && codecs[key] != nil
                  }),let newCodec = codecs[high],let bandwidth = fields["BANDWIDTH"],
                  let rate = Int(bandwidth),(1...1_000_000_000).contains(rate) else { continue }
            var line = lines[i].replacingOccurrences(of:"AUDIO=\"\(low)\"",with:"AUDIO=\"\(high)\"")
            guard line != lines[i] else { continue }
            line = line.replacingOccurrences(of:oldCodec,with:newCodec)
            // Account for the higher audio payload when AVPlayer budgets video.
            for key in ["BANDWIDTH","AVERAGE-BANDWIDTH"] {
                guard let raw = fields[key],let value = Int(raw),(1...1_000_000_000).contains(value) else { continue }
                line = line.replacingOccurrences(of:"([:,])\(key)=\(raw)(?=,|$)",
                    with:"$1\(key)=\(value+96_000)",options:.regularExpression)
            }
            lines[i] = line
            changed = true
        }
        // AVPlayer can use the fetched bytes even when the audio ladder was
        // already optimal. Relative child URLs still require the remote base.
        if changed { return lines.joined(separator:"\n") }
        return keepValidatedOriginal ? input : nil
    }
}

extension MediaSource {
    func prioritizingAudio() async -> MediaSource {
        guard adaptive,live != true,master == nil,AudioPriorityMaster.trusted(url.absoluteString),
              !Task.isCancelled else { return self }
        let request = URLRequest(url:url,timeoutInterval:1.5)
        guard let (data,response) = try? await URLSession.shared.data(for:request),
              !Task.isCancelled,(response as? HTTPURLResponse)?.statusCode == 200,
              let final = response.url,AudioPriorityMaster.trusted(final.absoluteString),
              data.count <= 2_000_000,let original = String(data:data,encoding:.utf8),
              let edited = AudioPriorityMaster.rewrite(original,keepValidatedOriginal:true) else { return self }
        var copy = self
        copy.master = AudioPriorityMaster(Data(edited.utf8))
        return copy
    }
}
