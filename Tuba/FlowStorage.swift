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

struct FlowArchive:Codable,Sendable {
    var version = 3
    let state:FlowState
    enum Failure:LocalizedError {
        case invalid
        var errorDescription:String? { "This recommendation profile is damaged or uses an unsupported version." }
    }
    static func read(_ data:Data,legacy:Bool = false) throws -> FlowState {
        let decoder = JSONDecoder()
        if legacy { return try decoder.decode(FlowState.self,from:data).checked() }
        let archive = try decoder.decode(Self.self,from:data)
        guard archive.version == 3 else { throw Failure.invalid }
        return try archive.state.checked()
    }
    static func encode(_ state:FlowState) throws -> Data {
        try JSONEncoder().encode(Self(state:state.checked()))
    }
}

extension FlowState {
    func checked() throws -> Self {
        for p in [home,shorts] {
            guard p.times.count == 8,p.timeCounts.count == 8,p.interactions >= 0,p.interactions < 1_000_000_000,
                  p.timeCounts.allSatisfy({ (0...1_000_000_000).contains($0) }),
                  p.impressions.values.allSatisfy({ (0...1_000_000_000).contains($0.count) }) else { throw FlowArchive.Failure.invalid }
            for vector in p.times + [p.general,p.recent] {
                guard vector.traits.count == 3,vector.traits.allSatisfy({ (0...1).contains($0) }),
                      vector.terms.count <= 10000,vector.terms.values.allSatisfy({ (0...1.001).contains($0) })
                else { throw FlowArchive.Failure.invalid }
            }
        }
        if let music,music.buckets.count != 8 { throw FlowArchive.Failure.invalid }
        return self
    }

    mutating func bootstrap(_ clips:[Clip],dated:[String:Date],limit:Int = 2000) {
        var corpus = home.corpus ?? FlowCorpus()
        let snapshot = corpus
        let rate = home.interactions > 50 && home.general.terms.count > 10 ? 0.015 : 0.035
        var counts = [String:Int](), total = 0
        var plays = home.plays ?? []
        var ids = Set(plays.map(\.id))
        for c in clips.prefix(max(0,limit)) where !c.id.isEmpty && !c.title.isEmpty && c.title != c.id {
            guard !Task.isCancelled else { return }
            let channel = c.channelID.isEmpty ? c.channel : c.channelID
            if !corpus.ids.contains(c.id) {
                let f = FlowFeatures(c,corpus:snapshot)
                // Keep learning from larger imports while reducing the weight of highly repeated channels.
                let repeats = channel.isEmpty ? 0 : counts[channel,default:0]
                let channelWeight = min(1,20/Double(max(1,repeats+1)))
                let effective = rate*(1-Double(min(total,500))/500*0.4)*channelWeight
                home.general.update(f,event:.open,amount:effective/0.15,rate:effective,capacity:300,
                                    protected:home.preferences?.preferred ?? [],phraseFirst:false)
                corpus.document(c.id,terms:f.documentTerms)
                if !c.channelID.isEmpty { home.channelScores[c.channelID] = home.channelScores[c.channelID,default:0.5]*0.95+0.05 }
                let topics = f.topics.sortedByWeight.prefix(5).map(\.key)
                for (i,key) in topics.prefix(3).enumerated() {
                    for other in topics.prefix(3).dropFirst(i+1) {
                        let pair = [key,other].sorted().joined(separator:"|")
                        corpus.affinities[pair] = min(1,corpus.affinities[pair,default:0]+0.01)
                    }
                }
                if corpus.evidence == nil { corpus.evidence = [:] }
                for key in Set(topics.map(FlowText.base)) {
                    var e = corpus.evidence?[key] ?? FlowEvidence()
                    e.positiveScore = min(50,e.positiveScore+0.25)
                    e.positiveSignals = min(e.positiveSignals,1000000000)+1
                    if !e.videoIds.contains(c.id) { e.videoIds = Array((e.videoIds+[c.id]).suffix(6)) }
                    if !c.channelID.isEmpty && !e.channelIds.contains(c.channelID) { e.channelIds = Array((e.channelIds+[c.channelID]).suffix(6)) }
                    corpus.evidence?[key] = e
                }
                counts[channel,default:0] += 1
                total += 1
            }
            if !c.channelID.isEmpty && !c.channel.isEmpty { corpus.labels[c.channelID] = c.channel }
            if !c.short,home.preferences?.followRecent != false,plays.count < 400,
               let date = dated[c.id],ids.insert(c.id).inserted,let v = FlowEmbedding.shared?.vector(c.title) {
                plays.append(FlowPlay(id:c.id,at:date,vector:FlowEmbedding.pack(v)))
            }
        }
        if total > 0 {
            home.interactions += min(total,50)
            home.tastes { $0.onboarded = true }
        }
        home.plays = plays
        home.corpus = corpus
    }
}

extension FlowProfile {
    mutating func tastes(_ edit:(inout FlowPreferences)->Void) {
        var p = preferences ?? FlowPreferences()
        edit(&p)
        preferences = p
    }
    mutating func pick(_ label:String,boost:Bool,weight:Double = 0.5) {
        for key in FlowText.table.pickKeys(label,corpus:corpus) {
            if boost {
                tastes { $0.preferred.insert(key); $0.blocked.remove(key) }
                general.terms[key] = max(weight,general.terms[key,default:0])
            } else { tastes { $0.preferred.remove(key) } }
        }
    }
    mutating func start(_ labels:[String]) {
        if !labels.isEmpty {
            general.terms.removeAll()
            tastes { $0.preferred.removeAll() }
            for (i,label) in labels.enumerated() { pick(label,boost:true,weight:i < 3 ? 0.55 : i < 6 ? 0.4 : 0.3) }
        }
        tastes { $0.onboarded = true }
    }
    mutating func block(_ label:String) {
        let raw = FlowText.table.fold(label)
        let key = FlowText.table.stem(raw.trimmingCharacters(in:.whitespacesAndNewlines),language:corpus?.keyLanguage ?? "en")
        guard !key.isEmpty else { return }
        tastes { $0.preferred.remove(key); $0.blocked.insert(key) }
        func scrub(_ vector:inout FlowWeights) {
            vector.terms = vector.terms.filter {
                let phrase = " " + FlowText.base($0.key) + " "
                return !phrase.contains(" " + key + " ") && !phrase.contains(" " + raw + " ")
            }
        }
        scrub(&general); scrub(&recent)
        for i in times.indices { scrub(&times[i]) }
    }
    mutating func forget(_ id:String) {
        corpus?.channelMemory?[id] = nil
        corpus?.profiles[id] = nil
        corpus?.labels[id] = nil
        corpus?.coWatch[id] = nil
        if let keys = corpus?.coWatch.keys { for key in keys { corpus?.coWatch[key]?[id] = nil } }
        if corpus?.lastStrong == id { corpus?.lastStrong = nil }
    }
    mutating func cool(_ clip:Clip,now:Date) {
        let features = FlowFeatures(clip,corpus:corpus ?? FlowCorpus(),learning:true)
        guard let key = features.dominant.map(FlowText.base),!key.isEmpty else { return }
        var active = (cooledSubjects ?? [:]).filter { now.timeIntervalSince($0.value) < 604800 }
        active[key] = now
        cooledSubjects = active.strongest(40)
    }
}

struct FlowChannelMemory:Codable,Sendable {
    struct Upload:Codable,Sendable {
        var videoId,title,thumbnailUrl,uploadDate:String?
        var durationSec,publishedAt,viewCount:Int64?
    }
    var name:String?
    var lastFetchedAt,rejectedAt,forgottenAt:Int64?
    var uploads:[Upload]?
}

// Flow's two JSON documents have independent versions. Only transfer recommendation data.
enum FlowExchange {
    enum Kind:String,CaseIterable,Identifiable,Sendable {
        case video = "Video", music = "Music"
        var id:String { rawValue }
    }
    private static let slots = ["WEEKDAY_MORNING","WEEKDAY_AFTERNOON","WEEKDAY_EVENING","WEEKDAY_NIGHT",
                                "WEEKEND_MORNING","WEEKEND_AFTERNOON","WEEKEND_EVENING","WEEKEND_NIGHT"]
    private static let musicSlots = slots.map { $0.lowercased().split(separator:"_").map { $0.capitalized }.joined() }
    private static func ms(_ d:Date) -> Int64 { Int64(max(0,min(253402300799000,d.timeIntervalSince1970*1000))) }
    private static func date(_ n:Int64) -> Date { Date(timeIntervalSince1970:Double(n)/1000) }
    private static func vector(_ w:FlowWeights) -> [String:Any] {
        ["topics":w.terms,"duration":w.traits[0],"pacing":w.traits[1],"complexity":w.traits[2],"isLive":w.liveAffinity ?? 0]
    }
    static func export(_ state:FlowState,_ kind:Kind) throws -> Data {
        let p = state.home, c = p.corpus ?? FlowCorpus(), settings = p.preferences ?? FlowPreferences()
        var obj:[String:Any]
        if kind == .video {
            obj = ["schemaVersion":21,"global":vector(p.general),"recentVector":vector(p.recent),
                   "shortsVector":vector(state.shorts.general),"channelScores":p.channelScores,
                   "interactions":p.interactions,"consecutiveSkips":p.skips,"personaStability":p.personaStability ?? 0,
                   "blockedChannels":settings.blockedChannels.sorted(),"preferredTopics":settings.preferred.sorted(),
                   "blockedTopics":settings.blocked.sorted(),"hasCompletedOnboarding":settings.onboarded,
                   "timeBucketCounts":Dictionary(uniqueKeysWithValues:zip(slots,p.timeCounts)).filter { $0.value != 0 },
                   "timeVectors":Dictionary(uniqueKeysWithValues:zip(slots,p.times.map(vector))),
                   "idfWordFrequency":c.frequency,"idfTotalDocuments":c.documents,"channelTopicProfiles":c.profiles,
                   "watchHistoryMap":p.progress ?? [:],"seenShortsHistory":p.shortSeen.mapValues(ms),
                   "topicAffinities":c.affinities,"recentQueryTokens":c.recentQueries.map{$0.sorted()},"formatAffinity":c.formats]
            if let evidence = c.evidence {
                obj["topicEvidence"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(evidence))
            }
            obj["categoryAffinity"] = c.categoryAffinity
            obj["languageProfile"] = c.languageProfile
            obj["keyLanguage"] = c.keyLanguage
            obj["tagAffinities"] = c.tagAffinities
            if let forms = c.displayForms { obj["displayForms"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(forms)) }
            obj["languageVotes"] = c.languageVotes
            obj["feedHistory"] = p.impressions.mapValues { ["lastShown":ms($0.date),"showCount":Int64($0.count)] }
            obj["lastPersona"] = p.lastPersona?.rawValue.uppercased().replacingOccurrences(of:" ",with:"_")
            obj["clusterRotation"] = p.rotations?.mapValues(ms)
            obj["recentRelatedSeeds"] = p.seedTimes?.mapValues(ms)
            obj["recentShortsSeeds"] = state.shorts.seedTimes?.mapValues(ms)
            obj["suppressedVideoIds"] = p.suppressedVideos?.mapValues(ms)
            obj["suppressedChannels"] = p.suppressedChannels?.mapValues(ms)
            obj["cooledSubjects"] = p.cooledSubjects?.mapValues(ms)
            obj["staleQueries"] = p.staleQueries?.mapValues(ms)
            obj["interestChipMasses"] = c.chipMasses
            obj["interestChipsComputedAt"] = c.chipsComputedAt
            obj["channelMemoryClearedAt"] = c.memoryClearedAt
            var memory = c.channelMemory ?? [:]
            for (id,label) in c.labels { memory[id,default:FlowChannelMemory()].name = label }
            obj["channelMemory"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(memory))
            if let patterns = p.rejections {
                obj["rejectionPatterns"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(patterns))
            }
        } else {
            let m = state.music ?? FlowMusic()
            obj = ["schemaVersion":1,"genreAffinity":m.genreAffinity,"trackPlays":m.history.mapValues{$0.map(ms)},
                   "recentRotation":m.rotation,"artistCooc":m.graph,"seenArtists":m.seen.sorted(),
                   "blockedArtists":m.blocked.sorted(),"dislikedArtists":m.dislikes.mapValues(ms),
                   "artistRelated":m.related ?? [:],"backfilled":m.backfilled ?? false,
                   "timeBuckets":Dictionary(uniqueKeysWithValues:zip(musicSlots,m.buckets)).filter { !$0.value.isEmpty },
                   "totalPlays":m.plays,"discoveryAppetite":m.appetite,"lastRotationDecay":m.lastDecay.map(ms) ?? 0]
            obj["artistAffinity"] = m.artists.mapValues { a -> [String:Any] in
                ["plays":a.plays,"score":a.score,"lastPlayed":ms(a.lastPlayed),"liked":a.liked,"display":a.display]
            }
            if let seeds = m.seedTracks,!seeds.isEmpty {
                obj["seedTracks"] = seeds.map { track in
                    ["title":track.title,"artist":track.artist,"plays":track.plays,
                     "lastPlayed":track.lastPlayed.map(ms) ?? 0] as [String:Any]
                }
            }
            obj["trackMeta"] = m.tracks.mapValues {
                ["title":$0.title,"artist":$0.channel,"artistKey":$0.artistKey,"thumbnail":m.thumbnails?[$0.id] ?? $0.thumbnail?.absoluteString ?? ""]
            }
        }
        return try JSONSerialization.data(withJSONObject:obj,options:[.sortedKeys])
    }

    private struct Vector:Decodable {
        var topics:[String:Double]?
        var duration,pacing,complexity,isLive:Double?
        var value:FlowWeights { FlowWeights(terms:topics ?? [:],traits:[duration ?? 0.5,pacing ?? 0.5,complexity ?? 0.5],liveAffinity:isLive) }
    }
    private struct Entry:Decodable { var lastShown:Int64?; var showCount:Int? }
    private struct Video:Decodable {
        let schemaVersion:Int?, global:Vector
        var recentVector,shortsVector:Vector?
        var categoryAffinity,channelScores,topicAffinities,formatAffinity,watchHistoryMap:[String:Double]?
        var interactions,consecutiveSkips,idfTotalDocuments,personaStability:Int?
        var blockedChannels,preferredTopics,blockedTopics:Set<String>?
        var hasCompletedOnboarding:Bool?
        var timeBucketCounts,idfWordFrequency:[String:Int]?
        var timeVectors:[String:Vector]?
        var channelTopicProfiles:[String:[String:Double]]?
        var clusterRotation,recentRelatedSeeds,recentShortsSeeds,seenShortsHistory:[String:Int64]?
        var suppressedVideoIds,suppressedChannels:[String:Int64]?
        var cooledSubjects,staleQueries:[String:Int64]?
        var channelMemory:[String:FlowChannelMemory]?
        var interestChipMasses:[String:Double]?
        var interestChipsComputedAt,channelMemoryClearedAt:Int64?
        var rejectionPatterns:[String:FlowRejection]?
        var recentQueryTokens:[Set<String>]?
        var topicEvidence:[String:FlowEvidence]?
        var languageProfile:String?
        var keyLanguage:String?
        var displayForms:[String:FlowSpelling]?
        var tagAffinities:[String:Double]?
        var languageVotes:[String:Int]?
        var feedHistory:[String:Entry]?
        var lastPersona:String?
    }
    private struct Music:Decodable {
        struct Artist:Decodable { var display:String?; var score:Double?; var plays:Int?; var lastPlayed:Int64?; var liked:Bool? }
        struct Track:Decodable { var title,artist,artistKey,thumbnail:String? }
        let schemaVersion:Int, artistAffinity:[String:Artist]
        var trackMeta:[String:Track]?
        var totalPlays:Int?
        var discoveryAppetite:Double?
        var trackPlays:[String:[Int64]]?
        var recentRotation,artistCooc,genreAffinity:[String:Double]?
        var artistRelated:[String:[String]]?
        var backfilled:Bool?
        var timeBuckets:[String:[String:Double]]?
        var seenArtists,blockedArtists:Set<String>?
        var lastRotationDecay:Int64?
        var dislikedArtists:[String:Int64]?
        struct SeedTrack:Decodable { var title,artist:String; var plays:Int?; var lastPlayed:Int64? }
        var seedTracks:[SeedTrack]?
    }
    static func read(_ data:Data,_ kind:Kind) throws -> FlowState {
        guard data.count <= 16*1024*1024 else { throw FlowArchive.Failure.invalid }
        var state = FlowState()
        if kind == .video {
            struct Snapshot:Decodable { let format:String; let brain:Video }
            let decoder = JSONDecoder()
            let v:Video
            if let wrapper = try? decoder.decode(Snapshot.self,from:data),wrapper.format == "flow-home-snapshot/1" {
                v = wrapper.brain
                guard (v.schemaVersion ?? 21) == 21 else { throw FlowArchive.Failure.invalid }
            } else {
                v = try decoder.decode(Video.self,from:data)
                guard v.schemaVersion == 21 else { throw FlowArchive.Failure.invalid }
            }
            var p = FlowProfile(), c = FlowCorpus()
            p.general = v.global.value
            p.recent = v.recentVector?.value ?? FlowWeights()
            state.shorts.general = v.shortsVector?.value ?? FlowWeights()
            p.times = slots.map { v.timeVectors?[$0]?.value ?? FlowWeights() }
            p.timeCounts = slots.map { v.timeBucketCounts?[$0] ?? 0 }
            p.interactions = v.interactions ?? 0
            p.skips = min(30,max(0,v.consecutiveSkips ?? 0))
            p.personaStability = min(10,max(0,v.personaStability ?? 0))
            if let name = v.lastPersona { p.lastPersona = FlowPersona(rawValue:name.replacingOccurrences(of:"_",with:" ").capitalized) }
            p.progress = v.watchHistoryMap
            p.finished = Array((p.progress ?? [:]).sortedByWeight.filter { $0.value > 0.85 }.prefix(500).map(\.key))
            p.shortSeen = (v.seenShortsHistory ?? [:]).mapValues(date)
            p.suppressedVideos = v.suppressedVideoIds?.mapValues(date)
            p.suppressedChannels = v.suppressedChannels?.mapValues(date)
            p.cooledSubjects = v.cooledSubjects?.mapValues(date)
            p.staleQueries = v.staleQueries?.mapValues(date)
            c.chipMasses = v.interestChipMasses
            c.chipsComputedAt = v.interestChipsComputedAt
            c.channelMemory = v.channelMemory
            c.memoryClearedAt = v.channelMemoryClearedAt
            c.labels = (v.channelMemory ?? [:]).compactMapValues { entry in
                guard (entry.forgottenAt ?? 0) == 0,(entry.rejectedAt ?? 0) == 0,
                      let name = entry.name,!name.isEmpty else { return nil }
                return name
            }
            p.rejections = v.rejectionPatterns
            p.rotations = v.clusterRotation?.mapValues(date)
            p.seedTimes = v.recentRelatedSeeds?.mapValues(date)
            state.shorts.seedTimes = v.recentShortsSeeds?.mapValues(date)
            p.channelScores = v.channelScores ?? [:]
            p.preferences = FlowPreferences(preferred:v.preferredTopics ?? [],blocked:v.blockedTopics ?? [],
                blockedChannels:v.blockedChannels ?? [],onboarded:v.hasCompletedOnboarding ?? false)
            p.impressions = (v.feedHistory ?? [:]).mapValues { FlowImpression(date:date($0.lastShown ?? 0),count:$0.showCount ?? 0) }
            c.documents = min(1000000000,max(0,v.idfTotalDocuments ?? 0))
            c.frequency = (v.idfWordFrequency ?? [:]).filter { (0...1000000000).contains($0.value) }
            c.evidence = v.topicEvidence
            c.affinities = v.topicAffinities ?? [:]
            c.categoryAffinity = v.categoryAffinity
            c.languageProfile = v.languageProfile
            c.keyLanguage = v.keyLanguage
            c.displayForms = v.displayForms
            c.tagAffinities = v.tagAffinities
            c.languageVotes = v.languageVotes?.filter { (0..<200).contains($0.value) }
            c.formats = v.formatAffinity ?? [:]
            c.profiles = v.channelTopicProfiles ?? [:]
            c.recentQueries = v.recentQueryTokens ?? []
            p.corpus = c
            state.home = p
        } else {
            let v = try JSONDecoder().decode(Music.self,from:data)
            guard v.schemaVersion == 1 else { throw FlowArchive.Failure.invalid }
            var m = FlowMusic()
            m.artists = v.artistAffinity.mapValues {
                .init(display:$0.display ?? "",plays:min(1000000000,$0.plays ?? 0),score:$0.score ?? 0,
                      liked:$0.liked ?? false,lastPlayed:date($0.lastPlayed ?? 0))
            }
            for (id,t) in v.trackMeta ?? [:] where Clip.valid(id) {
                m.tracks[id] = Clip(id:id,title:t.title ?? id,channel:t.artist ?? "",channelID:t.artistKey ?? "",category:"Music")
            }
            m.history = (v.trackPlays ?? [:]).mapValues { $0.map(date) }
            m.graph = v.artistCooc ?? [:]
            m.related = v.artistRelated
            m.backfilled = v.backfilled
            m.thumbnails = v.trackMeta?.compactMapValues(\.thumbnail)
            m.plays = min(1000000000,max(0,v.totalPlays ?? 0))
            m.appetite = min(0.95,max(0.05,v.discoveryAppetite ?? 0.3))
            m.genreAffinity = v.genreAffinity ?? [:]
            m.rotation = v.recentRotation ?? [:]
            m.buckets = musicSlots.map { v.timeBuckets?[$0] ?? [:] }
            m.seen = v.seenArtists ?? []
            m.blocked = v.blockedArtists ?? []
            m.dislikes = (v.dislikedArtists ?? [:]).mapValues(date)
            m.lastDecay = v.lastRotationDecay.map(date)
            if let seeds = v.seedTracks,!seeds.isEmpty {
                m.seedTracks = Array(seeds.prefix(200).map {
                    FlowMusic.SeedTrack(title:$0.title,artist:$0.artist,plays:max(0,min(1_000_000,$0.plays ?? 0)),
                                        lastPlayed:$0.lastPlayed.flatMap { $0 > 0 ? date($0) : nil })
                })
            }
            state.music = m
        }
        return try state.checked()
    }
}
