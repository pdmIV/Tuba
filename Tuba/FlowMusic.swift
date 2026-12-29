/*
 * Copyright (C) 2025-2026 Flow | A-EDev
 *
 * This file is part of Flow (https://github.com/Flow-Tube/Flow).
 *
 * Flow is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, version 3 of the License.
 *
 * This recommendation algorithm (FlowNeuroEngine) is the intellectual property
 * of the Flow project. Any use of this code in other projects must
 * explicitly credit "Flow Android Client" and link back to the original repository.
 */
// Swift port for Tuba. Flow Android Client https://github.com/Flow-Tube/Flow
import Foundation

extension Clip {
    var artistKey:String { channelID.isEmpty ? channel.trimmingCharacters(in:.whitespaces).lowercased() : channelID }
    var musicTrack:Bool {
        !short && live != true && (category?.lowercased() == "music" || channel.hasSuffix(" - Topic"))
    }
    var flowMusic:Bool {
        let seconds = length.split(separator:":").reduce(0.0) { $0*60+(Double($1) ?? 0) }
        guard seconds <= 480 else { return false }
        if let category,!category.isEmpty { return category.lowercased() == "music" }
        let words = ["music","song","lyrics","remix","lofi","lo-fi","playlist","official audio","official video",
                     "music video","feat","ft.","acoustic","cover","karaoke","instrumental","beat","rap","hip hop",
                     "pop","rock","jazz","classical","edm","mix"]
        let text = (title+" "+channel).lowercased()
        return words.contains { text.contains($0) }
    }

    private static let songVariants:[(phrase:String,tag:String)] = [
        ("slowed + reverb","slowed"),("slowed and reverb","slowed"),("slowed","slowed"),
        ("sped up","spedup"),("speed up","spedup"),("nightcore","nightcore"),
        ("instrumental","instrumental"),("karaoke","karaoke"),("acoustic","acoustic"),
        ("unplugged","acoustic"),("radio edit","radioedit"),("extended","extended"),
        ("orchestral","orchestral"),("remix","remix"),("mashup","mashup"),
        ("cover","cover"),("piano version","piano"),("guitar version","guitar"),
        ("demo","demo"),("live","live")
    ]
    private static let songNoiseSuffixes = [
        "official music video","official lyric video","official lyrics video",
        "official audio","official video","official visualizer","official mv",
        "official track","official lyric","official music","lyric video",
        "lyrics video","music video","full audio","full song","full track",
        "audio track","with lyrics","color coded lyrics","color coded",
        "hd lyrics","single version","album version","radio version",
        "lp version","video version","clean version","explicit version",
        "original mix","clip officiel","video oficial","audio oficial",
        "sub esp","remastered","remaster","explicit","clean","visualizer",
        "visualiser","lyrics","lyric","audio","official","letra","letras",
        "paroles","english","hd video","hq audio","4k video","4k remaster",
        "hd","hq","4k","mv","cc"
    ]
    private static let songSeparators = [" - "," – "," — "," | "," // "]
    private static let bracketRegex = try! NSRegularExpression(pattern:#"[\(\[\{][^\)\]\}]*[\)\]\}]"#)
    private static let featRegex = try! NSRegularExpression(pattern:#"\s+(?:feat\.?|ft\.?|featuring|prod\.?\s*by|prod\.?)\s+.*$"#,options:.caseInsensitive)
    private static let remasterRegex = try! NSRegularExpression(pattern:#"(?:^|\s)(?:(?:19|20)\d{2}\s+)?(?:digital\s+)?remaster(?:ed)?(?:\s+(?:19|20)\d{2})?$"#,options:.caseInsensitive)
    private static let thirdPartyChannelRegex = try! NSRegularExpression(
        pattern:#"(?<![a-z0-9])(?:lyrics?|letras?|paroles|traducid[oa]s?|reuploads?|fan\s*channel|fan\s*page|fan\s*account|nightcore|karaoke|7clouds|unique\s*vibes|latin\s*hype|latinhype|sub\s*esp|audio\s*library|music\s*vault|music\s*hub|best\s*songs|top\s*hits|daily\s*music|chill\s*vibes|slowed|sped\s*up|speed\s*up)(?![a-z0-9])"#,
        options:.caseInsensitive
    )
    private static let lyricTitleRegex = try! NSRegularExpression(
        pattern:#"(?<![a-z0-9])(?:lyrics?|letras?|color\s*coded|sub\s*esp|traducid[oa]s?|paroles)(?![a-z0-9])"#,
        options:.caseInsensitive
    )

    private static func normalizedSongText(_ raw:String) -> String {
        let folded = raw.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of:"&",with:" and ")
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            (CharacterSet.alphanumerics.contains(scalar)) ? Character(scalar) : " "
        }
        return String(cleaned).split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }

    private static func stripFeatureCredit(_ raw:String) -> String {
        let range = NSRange(raw.startIndex...,in:raw)
        return featRegex.stringByReplacingMatches(in:raw,range:range,withTemplate:" ")
    }

    private static func stripSongNoise(_ raw:String) -> String {
        var value = normalizedSongText(stripFeatureCredit(raw))
        var changed = true
        while changed && !value.isEmpty {
            changed = false
            let range = NSRange(value.startIndex...,in:value)
            let trimmed = remasterRegex.stringByReplacingMatches(in:value,range:range,withTemplate:"")
                .trimmingCharacters(in:.whitespacesAndNewlines)
            if trimmed != value {
                value = trimmed
                changed = true
                continue
            }
            for suffix in songNoiseSuffixes {
                if value == suffix { return "" }
                if value.hasSuffix(" " + suffix) {
                    value = String(value.dropLast(suffix.count + 1))
                    changed = true
                }
            }
        }
        return value
    }

    private static func compactArtistKey(_ raw:String) -> String {
        raw.replacingOccurrences(of:" ",with:"")
    }

    private var normalizedMusicChannel:String {
        var value = channel.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in:.whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for suffix in [" - topic"," – topic","- topic","vevo"," official"," music"] where value.hasSuffix(suffix) {
                value = String(value.dropLast(suffix.count)).trimmingCharacters(in:.whitespacesAndNewlines)
                changed = true
            }
        }
        return Self.normalizedSongText(value)
    }

    var isTopicChannel:Bool {
        let lower = channel.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        return lower.hasSuffix(" - topic") || lower.hasSuffix(" – topic")
    }

    var isVEVOChannel:Bool {
        channel.lowercased().trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix("vevo")
    }

    var isThirdPartyMusicChannel:Bool {
        if isTopicChannel || officialArtist == true || isVEVOChannel { return false }
        let folded = channel.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX")).lowercased()
        let range = NSRange(folded.startIndex...,in:folded)
        return Self.thirdPartyChannelRegex.firstMatch(in:folded,range:range) != nil
    }

    var hasLyricTitle:Bool {
        let folded = title.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX")).lowercased()
        let range = NSRange(folded.startIndex...,in:folded)
        return Self.lyricTitleRegex.firstMatch(in:folded,range:range) != nil
    }

    func matchesMusicArtist(_ name:String) -> Bool {
        let artist = Self.normalizedSongText(name)
        guard !artist.isEmpty else { return false }
        let compactArtist = Self.compactArtistKey(artist)
        let channelName = normalizedMusicChannel
        if !channelName.isEmpty && Self.compactArtistKey(channelName) == compactArtist { return true }
        if Self.normalizedSongText(channel) == artist { return true }
        // Labels often credit the artist before a dash in the video title.
        let credit = parsedSongParts()
        return credit.hadSeparator && Self.compactArtistKey(credit.artist) == compactArtist
    }

    fileprivate typealias SongParts = (artist:String,song:String,variants:Set<String>,hadSeparator:Bool)

    fileprivate func parsedSongParts() -> SongParts {
        let lowerTitle = title.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX")).lowercased()
        var variants = Set<String>()
        for (phrase,tag) in Self.songVariants {
            let escaped = NSRegularExpression.escapedPattern(for:phrase)
            if lowerTitle.range(of:#"(?<![a-z0-9])"# + escaped + #"(?![a-z0-9])"#,options:.regularExpression) != nil {
                variants.insert(tag)
            }
        }
        let full = NSRange(lowerTitle.startIndex...,in:lowerTitle)
        let stripped = Self.bracketRegex.stringByReplacingMatches(in:lowerTitle,range:full,withTemplate:" ")
        let normChannel = normalizedMusicChannel
        let compactChannel = Self.compactArtistKey(normChannel)

        for separator in Self.songSeparators where stripped.contains(separator) {
            let parts = stripped.components(separatedBy:separator).map(Self.stripSongNoise).filter { !$0.isEmpty }
            if parts.count >= 2 {
                let left = parts[0]
                let right = parts[1]
                if !compactChannel.isEmpty && Self.compactArtistKey(right) == compactChannel &&
                    Self.compactArtistKey(left) != compactChannel {
                    return (right,left,variants,true)
                }
                return (left,right,variants,true)
            }
        }
        return (normChannel,Self.stripSongNoise(stripped),variants,false)
    }

    fileprivate func songVariantSuffix(_ variants:Set<String>) -> String {
        variants.isEmpty ? "" : "|" + variants.sorted().joined(separator:",")
    }

    var songFingerprint:String { songFingerprint(parsedSongParts()) }

    fileprivate func songFingerprint(_ parsed:SongParts) -> String {
        guard !parsed.song.isEmpty else { return "id:\(id)" }
        let compactArtist = Self.compactArtistKey(parsed.artist)
        let variant = songVariantSuffix(parsed.variants)
        return (compactArtist.isEmpty ? "_\(parsed.song)" : "\(compactArtist)|\(parsed.song)") + variant
    }

    fileprivate func swappedSongFingerprint(_ parsed:SongParts) -> String? {
        guard parsed.hadSeparator, !parsed.artist.isEmpty, !parsed.song.isEmpty else { return nil }
        let compactArtist = Self.compactArtistKey(parsed.artist)
        let compactSong = Self.compactArtistKey(parsed.song)
        guard compactArtist != compactSong else { return nil }
        return "\(compactSong)|\(parsed.artist)" + songVariantSuffix(parsed.variants)
    }

    fileprivate func isArtistChannelMatch(parsed:(artist:String,song:String,variants:Set<String>,hadSeparator:Bool),
                                          knownArtists:Set<String>) -> Bool {
        let compactChannel = Self.compactArtistKey(normalizedMusicChannel)
        guard !compactChannel.isEmpty, !isThirdPartyMusicChannel else { return false }
        let compactArtist = Self.compactArtistKey(parsed.artist)
        if parsed.hadSeparator && !compactArtist.isEmpty && compactArtist == compactChannel {
            return true
        }
        if !parsed.hadSeparator && knownArtists.contains(compactChannel) {
            return true
        }
        return false
    }

    func isAuthoritativeMusicPublisher(knownArtists:Set<String> = []) -> Bool {
        if isTopicChannel || officialArtist == true || isVEVOChannel { return true }
        let parsed = parsedSongParts()
        return isArtistChannelMatch(parsed:parsed,knownArtists:knownArtists)
    }

    func musicQualityScore(preferred:Set<String> = [],knownArtists:Set<String> = []) -> Int {
        musicQualityScore(parsedSongParts(),preferred:preferred,knownArtists:knownArtists)
    }

    fileprivate func musicQualityScore(_ parsed:SongParts,preferred:Set<String>,knownArtists:Set<String>) -> Int {
        var score = 0
        let t = title.lowercased()
        let thirdParty = isThirdPartyMusicChannel
        let authoritative = isTopicChannel || officialArtist == true || isVEVOChannel ||
            isArtistChannelMatch(parsed:parsed,knownArtists:knownArtists)
        let trustedPublisher = authoritative || (verifiedChannel == true && !thirdParty)

        if preferred.contains(id) { score += 15 }
        if isTopicChannel { score += 125 }
        else if officialArtist == true { score += 105 }
        else if isVEVOChannel { score += 85 }
        else if authoritative { score += 75 }
        else if verifiedChannel == true && !thirdParty { score += 35 }

        if !thirdParty {
            if t.contains("official audio") { score += trustedPublisher ? 25 : 10 }
            else if t.contains("official music video") || t.contains("official video") { score += trustedPublisher ? 15 : 10 }
        }
        if category?.lowercased() == "music" { score += 20 }
        if hasLyricTitle && !isTopicChannel && officialArtist != true { score -= 45 }
        if thirdParty { score -= 50 }
        return score
    }
}

struct SpotifyPlayEvent: Sendable {
    let artist:String
    let track:String
    let playedAt:Date
    let msPlayed:Int?
}

struct FlowMusic:Codable,Sendable {
    struct Artist:Codable,Sendable {
        var display = ""
        var plays = 0
        var score = 0.0
        var liked = false
        var lastPlayed = Date.distantPast
    }
    struct SeedTrack:Codable,Hashable,Sendable {
        var title:String
        var artist:String
        var plays:Int
        var lastPlayed:Date?
        var artistKey:String { artist.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }
        var query:String { artist.isEmpty ? title : "\(artist) - \(title)" }
    }
    struct SpotifyImportSummary:Codable,Equatable,Sendable {
        var plays:Int
        var artists:Int
        var tracks:Int
        var importedAt:Date
    }
    var artists:[String:Artist] = [:]
    var rotation:[String:Double] = [:]
    var genreAffinity:[String:Double] = [:]
    var buckets = Array(repeating:[String:Double](),count:8)
    var genres:[String:String]?
    var history:[String:[Date]] = [:]
    var tracks:[String:Clip] = [:]
    var seedTracks:[SeedTrack]?
    var spotifyImport:SpotifyImportSummary?
    var graph:[String:Double] = [:]
    var related:[String:[String]]?
    var skips:[String:Int]?
    var skipArtists:[String:String]?
    var skippedAt:[String:Date]?
    var shown:[String:Date]?
    var backfilled:Bool?
    var thumbnails:[String:String]?
    var seen = Set<String>()
    var blocked = Set<String>()
    var dislikes:[String:Date] = [:]
    var lastArtist:String?
    var lastListen:Date?
    var lastDecay:Date?
    var appetite = 0.30
    var plays = 0
    func pair(_ x:String,_ y:String) -> String { [x,y].sorted().joined(separator:"|") }

    struct Taste:Sendable {
        var artists:[String]
        var names:[String:String]
        var onRepeat:Int
        var maturity:String
        var rhythm:[Int]
        var topGenres:[[String]]
    }
    func taste(now:Date,calendar:Calendar = .current) -> Taste {
        let ranked = artists.keys.filter { !blocked.contains($0) }.sorted {
            let a = artists[$0]?.score ?? 0, b = artists[$1]?.score ?? 0
            return a == b ? $0 < $1 : a > b
        }
        var rhythm = Array(repeating:0,count:8), names = [String:String]()
        for clip in tracks.values where !clip.channel.isEmpty && names[clip.artistKey] == nil {
            names[clip.artistKey] = clip.channel
        }
        for (key,artist) in artists where names[key] == nil {
            names[key] = artist.display.isEmpty ? key : artist.display
        }
        var count = 0
        for (id,stamps) in history {
            for stamp in stamps { rhythm[FlowProfile.slot(stamp,calendar:calendar)] += 1 }
            if let track = tracks[id], blocked.contains(track.artistKey) { continue }
            if count < 50 && activation(id,now) > 0 { count += 1 }
        }
        return Taste(artists:ranked,names:names,onRepeat:count,
                     maturity:plays < 15 ? "cold_start" : plays <= 80 ? "warming" : "mature",
                     rhythm:rhythm,topGenres:buckets.map { $0.sortedByWeight.prefix(4).map(\.key) })
    }

    mutating func favourite(_ key:String,display:String,enabled:Bool) {
        guard !key.isEmpty else { return }
        guard enabled else {
            if artists[key]?.plays == 0 { artists[key] = nil }
            return
        }
        blocked.remove(key)
        dislikes[key] = nil
        var artist = artists[key] ?? Artist()
        artist.liked = true
        artist.score = max(artist.score,0.8)
        if !display.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { artist.display = display }
        artists[key] = artist
    }

    private mutating func reconcile(_ key:String,_ display:String) {
        let base = display.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        var candidates = [String]()
        if !base.isEmpty { candidates.append(base) }
        if base.hasSuffix(" - topic") {
            let stripped = String(base.dropLast(8)).trimmingCharacters(in:.whitespacesAndNewlines)
            if !stripped.isEmpty && stripped != base { candidates.append(stripped) }
        }
        guard !candidates.isEmpty,key.utf8.contains(where:{ (65...90).contains($0) }) else { return }
        for old in candidates where old != key {
            if let prior = artists.removeValue(forKey:old) {
                var artist = artists[key] ?? Artist()
                artist.plays += prior.plays
                artist.score = max(artist.score,prior.score)
                artist.lastPlayed = max(artist.lastPlayed,prior.lastPlayed)
                artist.liked = artist.liked || prior.liked
                if artist.display.isEmpty { artist.display = prior.display }
                artists[key] = artist
            }
            if let weight = rotation.removeValue(forKey:old) { rotation[key] = max(rotation[key] ?? 0,weight) }
            if seen.remove(old) != nil { seen.insert(key) }
            if blocked.remove(old) != nil { blocked.insert(key) }
            if let timestamp = dislikes.removeValue(forKey:old) { dislikes[key] = timestamp }
            if let neighbours = related?.removeValue(forKey:old),!neighbours.isEmpty {
                var existing = related?[key] ?? []
                var dedup = Set(existing)
                existing += neighbours.filter { $0 != key && dedup.insert($0).inserted }
                related?[key] = Array(existing.prefix(16))
            }
            for (id,owner) in skipArtists ?? [:] where owner == old { skipArtists?[id] = key }
            for (id,track) in tracks where track.artistKey == old { tracks[id]?.channelID = key }
        }
    }

    @discardableResult
    mutating func listen(_ clip:Clip,from:Double = 0,to:Double,liked:Bool = false,genre:String? = nil,now:Date,calendar:Calendar = .current) -> Bool {
        let key = clip.artistKey
        let crossed = [0.15,0.50,0.90].filter { from < $0 && $0 <= to }
        guard !key.isEmpty,liked || !crossed.isEmpty else { return false }
        let days = floor(now.timeIntervalSince(lastDecay ?? now)/86400)
        if days > 0 {
            rotation = rotation.mapValues { $0 * pow(0.85,days) }.filter { $0.value >= 0.02 }
        }
        if lastDecay == nil || days > 0 { lastDecay = now }
        reconcile(key,clip.channel)
        let novel = seen.insert(key).inserted
        var a = artists[key,default:Artist()]
        if !crossed.isEmpty && !clip.channel.isEmpty { a.display = clip.channel }
        a.lastPlayed = now
        for m in crossed {
            let weight = m >= 0.90 ? 1.0 : m >= 0.50 ? 0.70 : 0.35
            a.score += (weight-a.score)*0.15
        }
        let counted = liked || crossed.contains(where:{$0 >= 0.5})
        if counted {
            if liked { a.liked = true; a.score = max(0.8,a.score) }
            a.plays += 1
            plays += 1
            history[clip.id] = Array((history[clip.id,default:[]]+[now]).suffix(8))
            tracks[clip.id] = clip
            rotation[key] = rotation[key,default:0]*0.65+0.35
            appetite = min(0.95,max(0.05,appetite+(0.3-appetite)*0.02+(novel ? 0.03 : 0)))
            if let genre,!genre.isEmpty {
                if genres == nil { genres = [:] }
                genres?[clip.id] = genre
                genreAffinity[genre] = genreAffinity[genre,default:0]*0.85+0.15
                buckets[FlowProfile.slot(now,calendar:calendar)][genre,default:0] += 1
            }
            if !liked,let prior = lastArtist,prior != key,let lastListen,now.timeIntervalSince(lastListen) < 1800 {
                graph[pair(key,prior),default:0] += 1
            }
            lastArtist = key; lastListen = now
            dislikes.removeValue(forKey:key)
        }
        artists[key] = a
        if history.count > 400 {
            let keep = Set(history.sorted { ($0.value.last ?? .distantPast) > ($1.value.last ?? .distantPast) }.prefix(350).map(\.key))
            history = history.filter { keep.contains($0.key) }
            genres = genres?.filter { keep.contains($0.key) }
            tracks = tracks.filter { keep.contains($0.key) }
            thumbnails = thumbnails?.filter { keep.contains($0.key) }
        }
        if artists.count > 600 { artists = Dictionary(uniqueKeysWithValues:artists.sorted { $0.value.score > $1.value.score }.prefix(500).map { ($0.key,$0.value) }) }
        if genreAffinity.count > 200 { genreAffinity = genreAffinity.strongest(200) }
        if seen.count > 3000 { seen = Set(seen.sorted().suffix(2500)) }
        if dislikes.count > 200 { dislikes = dislikes.strongest(200) }
        if rotation.count > 400 { rotation = rotation.strongest(300) }
        if graph.count > 2000 { graph = graph.strongest(1500) }
        return counted
    }
    mutating func dislike(_ id:String,now:Date) {
        guard !id.isEmpty,!blocked.contains(id) else { return }
        if dislikes[id] != nil { block(id); return }
        dislikes[id] = now
        artists[id]?.score *= 0.5
        artists[id]?.liked = false
        rotation[id] = nil
        appetite = max(0.05,appetite-0.03)
    }
    mutating func block(_ id:String) {
        blocked.insert(id)
        dislikes[id] = nil
        rotation[id] = nil
        artists[id]?.liked = false
        artists[id]?.score = 0
    }

    private func resolvedArtistKey(for rawName:String) -> String {
        let lower = rawName.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return "" }
        if artists[lower] != nil { return lower }
        if let match = artists.first(where:{ entry in
            var display = entry.value.display.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            if display.hasSuffix(" - topic") { display = String(display.dropLast(8)) }
            return display == lower
        }) {
            return match.key
        }
        return lower
    }

    mutating func mergeSpotifyArtists(_ entries:[(name:String,weight:Double,lastPlayed:Date?)],now:Date = Date()) {
        for entry in entries {
            let clean = entry.name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let key = resolvedArtistKey(for:clean)
            guard !key.isEmpty,!blocked.contains(key) else { continue }
            var artist = artists[key,default:Artist()]
            if artist.display.isEmpty { artist.display = clean }
            let w = min(0.95,max(0.1,entry.weight))
            artist.score = max(artist.score,w)
            if let date = entry.lastPlayed,date > artist.lastPlayed { artist.lastPlayed = date }
            if w >= 0.4 { seen.insert(key) }
            artists[key] = artist
        }
        if artists.count > 600 {
            artists = Dictionary(uniqueKeysWithValues:artists.sorted { $0.value.score > $1.value.score }.prefix(500).map { ($0.key,$0.value) })
        }
        if seen.count > 3000 { seen = Set(seen.sorted().suffix(2500)) }
    }

    @discardableResult
    mutating func mergeSpotifyPlays(_ events:[SpotifyPlayEvent],now:Date = Date()) -> (plays:Int,artists:Int,tracks:Int) {
        let valid = events.filter { event in
            let artist = event.artist.trimmingCharacters(in:.whitespacesAndNewlines)
            let track = event.track.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !artist.isEmpty,!track.isEmpty else { return false }
            if let ms = event.msPlayed,ms < 30_000 { return false }
            return event.playedAt.timeIntervalSince1970 > 0
        }.sorted { $0.playedAt < $1.playedAt }
        guard !valid.isEmpty else { return (0,0,0) }

        var displayIndex = [String:String]()
        displayIndex.reserveCapacity(artists.count)
        for (key,artist) in artists {
            var display = artist.display.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            if display.hasSuffix(" - topic") {
                display = String(display.dropLast(8)).trimmingCharacters(in:.whitespacesAndNewlines)
            }
            if !display.isEmpty && displayIndex[display] == nil {
                displayIndex[display] = key
            }
        }
        var aggregated = Dictionary(uniqueKeysWithValues:(seedTracks ?? []).map { item in
            ("\(item.artistKey)\t\(item.title.lowercased())",item)
        })
        var touchedArtists = Set<String>()
        var touchedTracks = Set<String>()
        var priorKey:String?
        var priorDate:Date?

        for event in valid {
            let artistName = event.artist.trimmingCharacters(in:.whitespacesAndNewlines)
            let trackName = event.track.trimmingCharacters(in:.whitespacesAndNewlines)
            let lower = artistName.lowercased()
            let key = artists[lower] != nil ? lower : (displayIndex[lower] ?? lower)
            guard !key.isEmpty,!blocked.contains(key) else { continue }
            var artist = artists[key,default:Artist()]
            if artist.display.isEmpty { artist.display = artistName }
            artist.plays += 1
            let ageDays = max(0,now.timeIntervalSince(event.playedAt)/86400)
            let boost = ageDays <= 30 ? 0.10 : ageDays <= 180 ? 0.06 : 0.03
            artist.score = min(0.95,max(artist.score,0.20) + (0.95 - max(artist.score,0.20)) * boost)
            if event.playedAt > artist.lastPlayed { artist.lastPlayed = event.playedAt }
            artists[key] = artist
            seen.insert(key)
            touchedArtists.insert(key)
            plays += 1

            let recency = pow(0.85,ageDays)
            if recency >= 0.02 {
                rotation[key] = min(1.0,rotation[key,default:0] + 0.35 * recency)
            }
            if let prev = priorKey,prev != key,let prevDate = priorDate,
               event.playedAt.timeIntervalSince(prevDate) < 1800,
               event.playedAt >= prevDate {
                graph[pair(key,prev),default:0] += 1
            }
            priorKey = key
            priorDate = event.playedAt

            let trackID = "\(artistName.lowercased())\t\(trackName.lowercased())"
            touchedTracks.insert(trackID)
            var seed = aggregated[trackID] ?? SeedTrack(title:trackName,artist:artistName,plays:0,lastPlayed:nil)
            seed.plays += 1
            if let existing = seed.lastPlayed {
                if event.playedAt > existing { seed.lastPlayed = event.playedAt }
            } else { seed.lastPlayed = event.playedAt }
            aggregated[trackID] = seed
        }

        seedTracks = Array(aggregated.values.sorted { a,b in
            if a.plays != b.plays { return a.plays > b.plays }
            return (a.lastPlayed ?? .distantPast) > (b.lastPlayed ?? .distantPast)
        }.prefix(200))

        if artists.count > 600 {
            artists = Dictionary(uniqueKeysWithValues:artists.sorted { $0.value.score > $1.value.score }.prefix(500).map { ($0.key,$0.value) })
        }
        if rotation.count > 400 { rotation = rotation.strongest(300) }
        if graph.count > 2000 { graph = graph.strongest(1500) }
        if seen.count > 3000 { seen = Set(seen.sorted().suffix(2500)) }
        return (valid.count,touchedArtists.count,touchedTracks.count)
    }

    func seedArtistNames(limit:Int = 20) -> [String] {
        var result = [String]()
        var seenNames = Set<String>()
        let ranked = artists.filter { !blocked.contains($0.key) && $0.value.score > 0.1 }
            .sorted { a,b in a.value.score == b.value.score ? a.key < b.key : a.value.score > b.value.score }
        for (key,artist) in ranked {
            let candidate = artist.display.trimmingCharacters(in:.whitespacesAndNewlines)
            let label = candidate.isEmpty ? (key.hasPrefix("UC") ? "" : key) : candidate
            guard !label.isEmpty,seenNames.insert(label.lowercased()).inserted else { continue }
            result.append(label)
            if result.count == limit { break }
        }
        return result
    }

    func seedTrackQueries(limit:Int = 20) -> [SeedTrack] {
        Array((seedTracks ?? []).filter { track in
            !track.title.isEmpty && !track.artist.isEmpty && !blocked.contains(resolvedArtistKey(for:track.artist))
        }.prefix(limit))
    }

    private func knownArtistSet() -> Set<String> {
        var known = Set<String>()
        func add(_ raw:String) {
            let lower = raw.folding(options:.diacriticInsensitive,locale:Locale(identifier:"en_US_POSIX"))
                .lowercased()
                .trimmingCharacters(in:.whitespacesAndNewlines)
            guard !lower.isEmpty else { return }
            var stripped = lower
            for suffix in [" - topic"," – topic","- topic","vevo"," official"," music"] where stripped.hasSuffix(suffix) {
                stripped = String(stripped.dropLast(suffix.count)).trimmingCharacters(in:.whitespacesAndNewlines)
            }
            let compact = stripped.replacingOccurrences(of:"&",with:" and ")
                .unicodeScalars
                .filter { CharacterSet.alphanumerics.contains($0) }
                .map(Character.init)
            let key = String(compact)
            if !key.isEmpty { known.insert(key) }
        }
        for (key,artist) in artists where !blocked.contains(key) {
            if !artist.display.isEmpty { add(artist.display) }
            else if !key.hasPrefix("UC") { add(key) }
        }
        for seed in seedTracks ?? [] {
            add(seed.artist)
        }
        return known
    }

    // Collapse duplicate uploads of the same song (including swapped "Song - Artist"
    // titles and bare-title third-party reuploads), keeping the most authoritative
    // publisher at the earliest position so recommendation order stays intact.
    func deduplicateSongs(_ clips:[Clip]) -> [Clip] {
        let preferred = Set(history.keys).union(tracks.keys)
        let knownArtists = knownArtistSet()
        var order = [String]()
        var aliases = [String:String]()
        var best = [String:(clip:Clip,parsed:Clip.SongParts,score:Int,views:Double)]()
        for clip in clips {
            let parsed = clip.parsedSongParts()
            let rawKey = clip.songFingerprint(parsed)
            let swapped = clip.swappedSongFingerprint(parsed)
            let key = best[rawKey] != nil ? rawKey
                : aliases[rawKey]
                ?? swapped.flatMap { best[$0] != nil ? $0 : aliases[$0] }
                ?? rawKey
            let score = clip.musicQualityScore(parsed,preferred:preferred,knownArtists:knownArtists)
            let views = HomeVelocity.parsedViews(clip) ?? 0
            if let existing = best[key] {
                let betterScore = score > existing.score
                let betterViews = score == existing.score && views > existing.views
                if betterScore || betterViews { best[key] = (clip,parsed,score,views) }
            } else {
                order.append(key)
                best[key] = (clip,parsed,score,views)
            }
            if let swapped, swapped != key, aliases[swapped] == nil {
                aliases[swapped] = key
            }
        }
        let winners = order.compactMap { best[$0] }
        var authoritativeSongs = Set<String>()
        for (clip,parsed,_,_) in winners where !parsed.song.isEmpty {
            if clip.isTopicChannel || clip.officialArtist == true || clip.isVEVOChannel ||
                clip.isArtistChannelMatch(parsed:parsed,knownArtists:knownArtists) {
                authoritativeSongs.insert(parsed.song + clip.songVariantSuffix(parsed.variants))
            }
        }
        return winners.compactMap { clip, parsed, _, _ in
            if !authoritativeSongs.isEmpty, !parsed.hadSeparator, !parsed.song.isEmpty,
               clip.isThirdPartyMusicChannel,
               authoritativeSongs.contains(parsed.song + clip.songVariantSuffix(parsed.variants)) { return nil }
            return clip
        }
    }

    // Spread repeated artists across a feed without discarding tracks from small pools.
    static func diversifyArtists(_ clips:[Clip],surface:Surface) -> [Clip] {
        let cap:Int = switch surface {
        case .discover: 1
        case .radio: 2
        case .quick: 3
        }
        var counts = [String:Int]()
        var primary = [Clip]()
        var overflow = [Clip]()
        for clip in clips {
            let key = clip.artistKey
            let count = key.isEmpty ? 0 : counts[key,default:0]
            if key.isEmpty || count < cap {
                primary.append(clip)
                if !key.isEmpty { counts[key] = count + 1 }
            } else {
                overflow.append(clip)
            }
        }
        return primary + overflow
    }

    // Record adjacent music artists returned by YouTube's related endpoint.
    mutating func recordRelated(for seed:Clip,related clips:[Clip]) {
        let rawSeed = seed.channel.trimmingCharacters(in:.whitespacesAndNewlines)
        let seedKey = resolvedArtistKey(for:rawSeed.lowercased().hasSuffix(" - topic") ? String(rawSeed.dropLast(8)) : rawSeed)
        let anchor = !seedKey.isEmpty ? seedKey : seed.artistKey
        guard !anchor.isEmpty,!blocked.contains(anchor) else { return }
        var map = related ?? [:]
        var list = map[anchor] ?? []
        var existing = Set(list)
        for clip in clips where !clip.short && clip.live != true && (clip.musicTrack || clip.flowMusic) {
            var name = clip.channel.trimmingCharacters(in:.whitespacesAndNewlines)
            if name.lowercased().hasSuffix(" - topic") { name = String(name.dropLast(8)).trimmingCharacters(in:.whitespacesAndNewlines) }
            guard !name.isEmpty else { continue }
            let key = resolvedArtistKey(for:name)
            guard !key.isEmpty,key != anchor,!blocked.contains(key),existing.insert(name).inserted else { continue }
            if !list.contains(where:{ $0.caseInsensitiveCompare(name) == .orderedSame }) {
                list.append(name)
            }
            if list.count >= 16 { break }
        }
        guard !list.isEmpty else { return }
        map[anchor] = list
        if map.count > 400 {
            let keep = Set(map.keys.sorted().suffix(350))
            map = map.filter { keep.contains($0.key) }
        }
        related = map
    }

    func relatedArtists(for seedName:String,limit:Int = 8) -> [String] {
        guard let map = related,!map.isEmpty else { return [] }
        let key = resolvedArtistKey(for:seedName)
        var results = [String]()
        var dedup = Set<String>([seedName.lowercased()])
        for name in map[key] ?? [] {
            let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !clean.isEmpty,!blocked.contains(resolvedArtistKey(for:clean)),
                  dedup.insert(clean.lowercased()).inserted else { continue }
            results.append(clean)
            if results.count >= limit { break }
        }
        return results
    }

    // Soft negative signal for early skips (never blocks an artist).
    mutating func skip(_ clip:Clip,now:Date) {
        let key = clip.artistKey
        guard !key.isEmpty,!blocked.contains(key) else { return }
        let recent = (skippedAt ?? [:]).filter { now.timeIntervalSince($0.value) < 14*86400 }
        var counts = (skips ?? [:]).filter { recent[$0.key] != nil }
        var owners = skipArtists ?? [:]
        owners[clip.id] = key
        var dates = recent
        dates[clip.id] = now
        counts[clip.id] = min(100,(counts[clip.id] ?? 0) + 1)
        if counts.count > 400 {
            counts = Dictionary(uniqueKeysWithValues:counts.sorted { $0.value > $1.value }.prefix(300).map { ($0.key,$0.value) })
        }
        skips = counts
        skippedAt = dates.filter { counts[$0.key] != nil }
        skipArtists = owners.filter { counts[$0.key] != nil }
        let artistSkips = counts.filter { id,_ in owners[id] == key }.values.reduce(0,+)
        if let weight = rotation[key] {
            rotation[key] = max(0.02,weight * 0.80)
        }
        if artistSkips >= 2,var artist = artists[key],!artist.liked {
            artist.score = min(artist.score,max(0.15,artist.score * 0.92))
            artists[key] = artist
        }
        if let last = lastListen,now.timeIntervalSince(last) < 120,lastArtist == key {
            appetite = min(0.95,appetite + 0.02)
        }
    }

    mutating func markShown(_ ids:[String],now:Date) {
        guard !ids.isEmpty else { return }
        var map = shown ?? [:]
        for id in ids { map[id] = now }
        if map.count > 400 {
            let keep = Set(map.sorted { $0.value > $1.value }.prefix(300).map(\.key))
            map = map.filter { keep.contains($0.key) }
        }
        shown = map
    }

    // Push recently shown or skipped tracks behind fresher picks in Radio/Discover
    // without removing them from small pools.
    func demoteShownAndSkipped(_ clips:[Clip],surface:Surface,now:Date) -> [Clip] {
        guard surface != .quick else { return clips }
        let recentCutoff:TimeInterval = surface == .discover ? 14_400 : 7_200
        var fresh = [Clip]()
        var repeated = [Clip]()
        for clip in clips {
            let recentlyShown = shown?[clip.id].map { now.timeIntervalSince($0) < recentCutoff } ?? false
            let wasSkipped = skippedAt?[clip.id].map { now.timeIntervalSince($0) < 14*86400 } ?? ((skips?[clip.id] ?? 0) >= 1)
            if recentlyShown || wasSkipped { repeated.append(clip) }
            else { fresh.append(clip) }
        }
        return fresh + repeated
    }

    mutating func recordExtraGenres(_ genres:[String],now:Date,calendar:Calendar = .current) {
        let slot = FlowProfile.slot(now,calendar:calendar)
        for genre in genres where !genre.isEmpty {
            genreAffinity[genre] = genreAffinity[genre,default:0] * 0.90 + 0.10
            buckets[slot][genre,default:0] += 0.5
        }
        if genreAffinity.count > 200 { genreAffinity = genreAffinity.strongest(200) }
    }

    private static let genreAliases = ["hip-hop":"hip hop","hiphop":"hip hop","rnb":"r&b","rhythm and blues":"r&b",
        "lofi":"lo-fi","lo fi":"lo-fi","dnb":"drum and bass","drum & bass":"drum and bass","retrowave":"synthwave"]
    private static let genreList = (FlowText.table.categories["Music"] ?? []).map { $0.lowercased() }
        .filter { $0 != "music" && $0.count >= 3 } + ["drum and bass","synthwave"]
    private static let genreSet = Set(genreList)
    private static let genrePatterns:[(String,NSRegularExpression)] = (genreList + genreAliases.keys.sorted()).compactMap { name in
        let pattern = #"(?<![a-z0-9])"# + NSRegularExpression.escapedPattern(for:name) + #"(?![a-z0-9])"#
        guard let regex = try? NSRegularExpression(pattern:pattern) else { return nil }
        return (genreAliases[name] ?? name,regex)
    }
    static func extractGenres(tags:[String],title:String) -> [String] {
        var found = [String]()
        var seen = Set<String>()
        for tag in tags {
            let raw = tag.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            let clean = genreAliases[raw] ?? raw
            if genreSet.contains(clean),seen.insert(clean).inserted {
                found.append(clean)
                if found.count >= 3 { return found }
            }
        }
        let lowerTitle = title.lowercased()
        let range = NSRange(lowerTitle.startIndex...,in:lowerTitle)
        for (genre,regex) in genrePatterns where !seen.contains(genre) {
            if regex.firstMatch(in:lowerTitle,range:range) != nil {
                seen.insert(genre)
                found.append(genre)
                if found.count >= 3 { break }
            }
        }
        return found
    }

    func activation(_ id:String,_ now:Date) -> Double {
        let sum = history[id,default:[]].reduce(0.0) { $0+pow(max(0.05,now.timeIntervalSince($1)/3600),-0.5) }
        return log(max(1,sum))
    }
    func heavy(now:Date) -> [Clip] {
        let weights = Dictionary(uniqueKeysWithValues:history.keys.map { ($0,activation($0,now)) })
        return history.keys.compactMap { tracks[$0] }.filter { !blocked.contains($0.artistKey) && weights[$0.id,default:0] > 0 }
            .sorted { a,b in
                let x = weights[a.id,default:0], y = weights[b.id,default:0]
                return x == y ? a.id < b.id : x > y
            }
    }
    func rediscover(now:Date) -> [Clip] {
        let candidates = artists.filter { k,a in
            a.plays >= 3 && a.score >= 0.25 && a.lastPlayed.timeIntervalSince1970 > 0 &&
                now.timeIntervalSince(a.lastPlayed) > 1814400 && !blocked.contains(k) &&
                (dislikes[k].map { now.timeIntervalSince($0) >= 1209600 } ?? true)
        }
        let byArtist = Dictionary(grouping:tracks.values.filter { history[$0.id]?.isEmpty == false },by:\.artistKey)
        return candidates.sorted { $0.value.score > $1.value.score }.compactMap { key,_ in
            byArtist[key]?.max { a,b in
                let x = history[a.id,default:[]], y = history[b.id,default:[]]
                return x.count == y.count ? (x.max() ?? .distantPast) < (y.max() ?? .distantPast) : x.count < y.count
            }
        }
    }
    func daily(now:Date) -> [[Clip]] {
        guard !graph.isEmpty,!tracks.isEmpty else { return [] }
        let groups = Dictionary(grouping:tracks.values,by:\.artistKey)
        let top = artists.mapValues(\.score).sortedByWeight.prefix(25).map(\.key).filter { groups[$0] != nil && !blocked.contains($0) }
        var mixes = [[Clip]](), used = Set<String>()
        for anchor in top where mixes.count < 8 && used.insert(anchor).inserted {
            let neighbours = top.filter { !used.contains($0) && graph[pair($0,anchor),default:0] >= 1 }
                .sorted { graph[pair($0,anchor),default:0] > graph[pair($1,anchor),default:0] }.prefix(4)
            guard !neighbours.isEmpty else { continue }
            used.formUnion(neighbours)
            let seeds = ([anchor]+neighbours).prefix(4).compactMap { key in
                groups[key]?.sorted { $0.id < $1.id }.max { activation($0.id,now) < activation($1.id,now) }
            }
            if !seeds.isEmpty { mixes.append(seeds) }
        }
        return mixes
    }

    enum Surface:String,CaseIterable { case quick = "Quick picks", radio = "Radio", discover = "Discover" }
    // Count each source song at most once, even across continuation pages
    // and multiple uploads. These votes live only for the current station.
    struct RadioConsensus:Sendable {
        private var songs:[String:Set<String>] = [:]
        private var artists:[String:Set<String>] = [:]
        private var fingerprints:[String:String] = [:]

        mutating func record(_ clip:Clip,from seed:String) {
            let song = clip.songFingerprint
            fingerprints[clip.id] = song
            songs[song,default:[]].insert(seed)
            if !clip.artistKey.isEmpty { artists[clip.artistKey,default:[]].insert(seed) }
        }

        func bonus(_ clip:Clip) -> Double {
            let songCount = fingerprints[clip.id].flatMap { songs[$0]?.count } ?? 0
            let artistCount = artists[clip.artistKey]?.count ?? 0
            return 0.12 * Double(max(0,songCount-1)) + 0.05 * Double(max(0,artistCount-1))
        }
    }

    func mix(_ input:[Clip],surface:Surface,now:Date,calendar:Calendar = .current,radio:RadioConsensus = .init()) -> [Clip] {
        let anchors = artists.sorted { $0.value.score > $1.value.score }.prefix(12).map(\.key)
        let target = surface == .quick ? 0.15 : min(0.95,max(0.05,(surface == .radio ? 0.35 : 0.75)+(appetite-0.3)*0.5))
        var affinities = [String:Double]()
        func affinity(_ key:String) -> Double {
            if let cached = affinities[key] { return cached }
            let n = anchors.map { graph[pair(key,$0),default:0] }.max() ?? 0
            affinities[key] = n/(1+n)
            return n/(1+n)
        }
        func cooled(_ c:Clip) -> Bool { dislikes[c.artistKey].map { now.timeIntervalSince($0) < 1209600 } ?? false }
        let bucket = buckets[FlowProfile.slot(now,calendar:calendar)]
        let total = bucket.values.reduce(0,+)
        func proximity(_ c:Clip) -> Double { min(1,max(0,genreAffinity[genres?[c.id] ?? "",default:0])) }
        func adjacent(_ c:Clip) -> Bool { affinity(c.artistKey) > 0 || proximity(c) > 0.1 }
        let knownArtists = knownArtistSet()
        func publisherBias(_ c:Clip) -> Double {
            var bias = 0.0
            if c.isThirdPartyMusicChannel { bias -= 0.35 }
            else if c.isTopicChannel { bias += 0.14 }
            else if c.officialArtist == true || c.isVEVOChannel { bias += 0.12 }
            else if c.isAuthoritativeMusicPublisher(knownArtists:knownArtists) { bias += 0.10 }
            else if c.verifiedChannel == true { bias += 0.05 }
            if c.hasLyricTitle && !c.isTopicChannel && c.officialArtist != true { bias -= 0.18 }
            return max(-0.40,bias)
        }
        func score(_ c:Clip) -> Double {
            let key = c.artistKey
            let familiar = artists[key]?.score ?? 0
            let prox = proximity(c), context = bucket[genres?[c.id] ?? "",default:0]/(total+8)
            let a = activation(c.id,now), act = a/(1+a), rot = rotation[key,default:0], co = affinity(key)
            let novel = key.isEmpty || seen.contains(key) ? 0.0 : appetite
            let pub = publisherBias(c)
            switch surface {
            case .quick: return 0.50*familiar+0.35*act+0.25*rot+0.15*co+0.05*novel+0.10*prox+0.15*context+pub
            case .radio: return 0.35*familiar+0.20*act+0.20*rot+0.25*co+0.25*novel+0.15*prox+0.20*context+radio.bonus(c)+pub
            case .discover: return 0.15*familiar+0.05*act+0.10*rot+0.20*co+0.60*novel+0.20*prox+0.08*context+pub
            }
        }
        let allowed = input.filter { !blocked.contains($0.artistKey) }
        let scored:[(offset:Int,clip:Clip,score:Double)] = allowed.enumerated().map { offset,clip in
            (offset,clip,score(clip))
        }
        let ordered = scored.sorted { a,b in
            a.score == b.score ? a.offset < b.offset : a.score > b.score
        }.map(\.clip)
        let primary = ordered.filter { !cooled($0) }
        var familiar = primary.filter { seen.contains($0.artistKey) || $0.artistKey.isEmpty }[...]
        var new = primary.filter { !seen.contains($0.artistKey) && !$0.artistKey.isEmpty }.sorted { adjacent($0) && !adjacent($1) }[...]
        var mixed = [Clip](), novel = 0.0
        while !familiar.isEmpty || !new.isEmpty {
            if !new.isEmpty && (familiar.isEmpty || (novel+0.5)/Double(mixed.count+1) < target) {
                mixed.append(new.removeFirst()); novel += 1
            } else { mixed.append(familiar.removeFirst()) }
        }
        var out:[Clip] = []
        var remaining = mixed[...]
        while !remaining.isEmpty {
            let recent = out.suffix(surface == .radio ? 1 : 2)
            let pick = remaining.firstIndex { c in
                c.artistKey.isEmpty || recent.count < (surface == .radio ? 1 : 2) || recent.contains { $0.artistKey != c.artistKey }
            } ?? remaining.startIndex
            if pick == remaining.startIndex { out.append(remaining.removeFirst()) }
            else { out.append(remaining.remove(at:pick)) }
        }
        return out + ordered.filter(cooled)
    }
}
