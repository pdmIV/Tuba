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
    var artists:[String:Artist] = [:]
    var rotation:[String:Double] = [:]
    var genreAffinity:[String:Double] = [:]
    var buckets = Array(repeating:[String:Double](),count:8)
    var genres:[String:String]?
    var history:[String:[Date]] = [:]
    var tracks:[String:Clip] = [:]
    var seedTracks:[SeedTrack]?
    var graph:[String:Double] = [:]
    var related:[String:[String]]?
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
        let old = display.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard !old.isEmpty,old != key,key.utf8.contains(where:{ (65...90).contains($0) }) else { return }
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
        for (id,track) in tracks where track.artistKey == old { tracks[id]?.channelID = key }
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
            let key = resolvedArtistKey(for:artistName)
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

    func activation(_ id:String,_ now:Date) -> Double {
        let sum = history[id,default:[]].reduce(0.0) { $0+pow(max(0.05,now.timeIntervalSince($1)/3600),-0.5) }
        return log(max(1,sum))
    }
    func heavy(now:Date) -> [Clip] {
        history.keys.compactMap { tracks[$0] }.filter { !blocked.contains($0.artistKey) && activation($0.id,now) > 0 }
            .sorted { a,b in
                let x = activation(a.id,now), y = activation(b.id,now)
                return x == y ? a.id < b.id : x > y
            }
    }
    func rediscover(now:Date) -> [Clip] {
        let candidates = artists.filter { k,a in
            a.plays >= 3 && a.score >= 0.25 && a.lastPlayed.timeIntervalSince1970 > 0 &&
                now.timeIntervalSince(a.lastPlayed) > 1814400 && !blocked.contains(k) &&
                (dislikes[k].map { now.timeIntervalSince($0) >= 1209600 } ?? true)
        }
        return candidates.sorted { $0.value.score > $1.value.score }.compactMap { key,_ in
            tracks.values.filter { $0.artistKey == key && history[$0.id]?.isEmpty == false }.max { a,b in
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
    func mix(_ input:[Clip],surface:Surface,now:Date,calendar:Calendar = .current) -> [Clip] {
        let anchors = artists.sorted { $0.value.score > $1.value.score }.prefix(12).map(\.key)
        let target = surface == .quick ? 0.15 : min(0.95,max(0.05,(surface == .radio ? 0.35 : 0.75)+(appetite-0.3)*0.5))
        func affinity(_ key:String) -> Double {
            let n = anchors.map { graph[pair(key,$0),default:0] }.max() ?? 0
            return n/(1+n)
        }
        func cooled(_ c:Clip) -> Bool { dislikes[c.artistKey].map { now.timeIntervalSince($0) < 1209600 } ?? false }
        let bucket = buckets[FlowProfile.slot(now,calendar:calendar)]
        let total = bucket.values.reduce(0,+)
        func proximity(_ c:Clip) -> Double { min(1,max(0,genreAffinity[genres?[c.id] ?? "",default:0])) }
        func adjacent(_ c:Clip) -> Bool { affinity(c.artistKey) > 0 || proximity(c) > 0.1 }
        func score(_ c:Clip) -> Double {
            let key = c.artistKey
            let familiar = artists[key]?.score ?? 0
            let prox = proximity(c), context = bucket[genres?[c.id] ?? "",default:0]/(total+8)
            let a = activation(c.id,now), act = a/(1+a), rot = rotation[key,default:0], co = affinity(key)
            let novel = key.isEmpty || seen.contains(key) ? 0.0 : appetite
            switch surface {
            case .quick: return 0.50*familiar+0.35*act+0.25*rot+0.15*co+0.05*novel+0.10*prox+0.15*context
            case .radio: return 0.35*familiar+0.20*act+0.20*rot+0.25*co+0.25*novel+0.15*prox+0.20*context
            case .discover: return 0.15*familiar+0.05*act+0.10*rot+0.20*co+0.60*novel+0.20*prox+0.08*context
            }
        }
        let ordered = input.filter { !blocked.contains($0.artistKey) }.map { ($0,score($0)) }.sorted { $0.1 > $1.1 }.map { $0.0 }
        let primary = ordered.filter { !cooled($0) }
        var familiar = primary.filter { seen.contains($0.artistKey) || $0.artistKey.isEmpty }
        var new = primary.filter { !seen.contains($0.artistKey) && !$0.artistKey.isEmpty }.sorted { adjacent($0) && !adjacent($1) }
        var mixed = [Clip](), novel = 0.0
        while !familiar.isEmpty || !new.isEmpty {
            if !new.isEmpty && (familiar.isEmpty || (novel+0.5)/Double(mixed.count+1) < target) {
                mixed.append(new.removeFirst()); novel += 1
            } else { mixed.append(familiar.removeFirst()) }
        }
        var out:[Clip] = []
        while !mixed.isEmpty {
            let recent = out.suffix(surface == .radio ? 1 : 2)
            let pick = mixed.firstIndex { c in
                c.artistKey.isEmpty || recent.count < (surface == .radio ? 1 : 2) || recent.contains { $0.artistKey != c.artistKey }
            } ?? 0
            out.append(mixed.remove(at:pick))
        }
        return out + ordered.filter(cooled)
    }
}
