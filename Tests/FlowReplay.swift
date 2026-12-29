import Foundation
#if !FLOW_PORTABLE
import XCTest
@testable import Tuba
#endif

private struct Replay:Decodable {
    struct Environment:Decodable { let pin,locale,zone:String; let clock:Double; let seed,slot:Int }
    struct Record:Decodable {
        let id,channelId,title,channelName,description:String
        let duration:Int
        let isShort:Bool
        let tags:[String]
        var clip:Clip { Clip(id:id,title:title,channel:channelName,channelID:channelId,length:String(duration),short:isShort) }
    }
    struct Vector:Decodable {
        let topics:[String:Double]
        let duration,pacing,complexity,isLive:Double
    }
    struct Feature:Decodable { let video:Record; let vector:Vector; let tokens:[String] }
    struct Step:Decodable { let index:Int; let fraction,minutes:Double; let global,recent,shorts:Vector }
    struct Signal:Decodable { let ms:Double; let regular,exit,terminal:String }
    struct Lanes:Decodable {
        let count,size:Int
        let subs:Bool
        let home,shorts,consumed:[String]
        let homeQuota,shortQuota:[String:Int]
    }
    struct Listen:Decodable { let fraction,affinity,appetite,rotation:Double; let plays:Int; let counted:Bool }
    let environment:Environment
    let buckets:[String:[Int]]
    let pickKeys:[String:[String]]
    let stems:[String:[String:String]]
    struct More:Decodable { let attempt,n:Int; let failed:Bool; let outcome,step:String }
    struct Spacing:Decodable { let keys:[String:Set<String>]; let gap,exempt:Int; let order:[String] }
    let pagination:[More]
    let spacing:[Spacing]
    struct Fit:Decodable { let videos:[Record]; let penalties:[Double]; let order:[String] }
    struct Full:Decodable { let lanes:[String:[String]]; let mix,order:[String] }
    let fit:Fit
    let fullPages:[Full]
    let features:[Feature]
    let learning:[Step]
    let persona:String
    let scores:[Double]
    let graphSeeds,shortSeeds:[String]
    let languages:[[String]]
    let tasteGroups:[[String]]
    let tasteTopics:[String]
    let recount:[[String]]
    let seedWeights:[Double]
    let bootstrap:Vector
    let categoryPenalty:[Double]
    let graph:[String:Double]
    let live:[Double?]
    let radio,daily:[[String]]
    let heavy:[String]
    let randomDraws:[Int]
    let embedding,order,rotation,gate,queries,establishedQueries:[String]
    let lanes:[Lanes]
    let signals:[Signal]
    let music:[Listen]
    let musicBackup:String
    struct MusicTaste:Decodable {
        struct Slot:Decodable { let plays:Int; let topGenres:[String] }
        struct Artist:Decodable { let key,name:String; let score:Double; let plays:Int; let liked:Bool }
        let topArtists:[Artist]
        let timeOfDay:[Slot]
        let discoveryAppetite:Double
        let totalPlays,distinctArtists,trackedTracks,onRepeatCount:Int
        let maturity:String
    }
    let musicTaste:MusicTaste
    struct ShortRound:Decodable {
        struct Offer:Decodable { let lane:FlowLane; let id,channel:String }
        let offers:[Offer]
        let ids:[String]
    }
    let shortPager:[ShortRound]
    struct ChipFrame:Decodable {
        struct Baseline:Decodable { let masses:[String:Double]; let computedAt:Int64 }
        let set:Baseline
        let chips:[FlowChip]
    }
    let chipTrace:[ChipFrame]

    func compare() -> [String] {
        var failures:[String] = []
        func equal<T:Equatable>(_ label:String,_ got:T,_ expected:T) {
            if got != expected { failures.append("\(label) got \(got), expected \(expected)") }
        }
        func near(_ label:String,_ got:Double,_ expected:Double) {
            if !got.isFinite || abs(got-expected) > 1e-8 { failures.append("\(label) got \(got), expected \(expected)") }
        }
        func vector(_ label:String,_ w:FlowWeights,_ ref:Vector) {
            equal(label+" keys",w.terms.keys.sorted(),ref.topics.keys.sorted())
            for (k,v) in ref.topics { near(label+" "+k,w.terms[k] ?? -1,v) }
            near(label+" duration",w.traits[0],ref.duration)
            near(label+" pace",w.traits[1],ref.pacing)
            near(label+" complexity",w.traits[2],ref.complexity)
            near(label+" live",w.liveAffinity ?? 0,ref.isLive)
        }
        let now = Date(timeIntervalSince1970:environment.clock/1000)
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(identifier:environment.zone)!
        cal.locale = Locale(identifier:environment.locale)
        var chipCorpus = FlowCorpus()
        chipCorpus.profiles = ["A":["piano":1],"B":["guitar":1]]
        chipCorpus.channelCategories = ["A":.init(counts:["music":1],date:now),"B":.init(counts:["music":1],date:now)]
        for (i,step) in chipTrace.enumerated() {
            let group = [FlowGroup(id:"piano",topics:["piano","piano lesson"],mass:0.4+[0,0.2,0.4,0.4][i]),
                         FlowGroup(id:"guitar",topics:["guitar","guitar blues"],mass:0.3),
                         FlowGroup(id:"chess",topics:["chess","chess opening"],mass:0.2),
                         FlowGroup(id:"basketball",topics:["basketball","basketball drills"],mass:0.1)]
            chipCorpus.refreshChips(group,preferred:[],now:now.addingTimeInterval([0,3600,7200,93600][i]))
            equal("stable interest masses \(i)",chipCorpus.chipMasses,step.set.masses)
            equal("chip timestamp \(i)",chipCorpus.chipsComputedAt,step.set.computedAt)
            equal("theme chips \(i)",chipCorpus.chips,step.chips)
        }
        equal("slot",FlowProfile.slot(now,calendar:cal),environment.slot)
        for (zone,expected) in buckets {
            var local = cal
            guard let tz = TimeZone(identifier:zone) else { failures.append("Unknown zone "+zone); continue }
            local.timeZone = tz
            equal("time buckets "+zone,(-48...12).map {
                FlowProfile.slot(now.addingTimeInterval(Double($0)*3600),calendar:local)
            },expected)
        }
        equal("pin",environment.pin,"a1e067b06548c23d0bec569b56c79db8705e15f6")
        let clips = features.map { $0.video.clip }
        for (language,pairs) in stems {
            for (word,expected) in pairs { equal("stem "+language+" "+word,FlowText.table.stem(word,language:language),expected) }
        }
        for (label,keys) in pickKeys { equal("pick "+label,FlowText.table.pickKeys(label),keys) }
        for (v,p) in zip(fit.videos,fit.penalties) {
            near("fit "+v.id,FlowAssembly.fit(v.clip,cap:3600,affinity:["guitar"]),p)
        }
        equal("fit order",FlowAssembly.demote(fit.videos.map(\.clip),cap:3600,affinity:["guitar"]).map(\.id),fit.order)
        for (index,f) in fullPages.enumerated() {
            let yield = index == 0 ? FlowYield() :
                FlowYield(shown:[.subs:300,.related:500,.discovery:300],opened:[.subs:30,.related:90,.discovery:12])
            var pools:FlowAssembly.Pools = [:]
            for lane in FlowYield.lanes {
                let ids = (1...40).map { lane.rawValue + String($0) }
                let limit = yield.limit(lane,lane == .related ? 12 : 15)
                let input = ids.prefix(limit).map { Clip(id:$0,title:"title",channelID:$0,length:"600") }
                equal("full lane "+lane.rawValue,input.map(\.id),f.lanes[lane.rawValue] ?? [])
                pools[lane] = input
            }
            let page = FlowAssembly.home(pools,subs:true,count:200,yield:yield)
            equal("full mix \(index)",page.clips.map(\.id),f.mix)
            let follows = Set(pools[.subs,default:[]].map(\.channelID))
            equal("full order \(index)",FlowAssembly.rhythm(page,subscribed:follows,keep:0,first:true).map(\.id),f.order)
        }
        for p in pagination {
            let action = FlowPagination(cards:p.n,attempt:p.attempt,failed:p.failed)
            equal("outcome \(p.attempt) \(p.n)",action.outcome.rawValue,p.outcome)
            equal("step \(p.attempt) \(p.n)",action.step.rawValue,p.step)
        }
        for s in spacing {
            let rows = FlowAssembly.space(clips,keys:s.keys,gap:s.gap,channels:["B"],subjects:[["a"],["a"]],exempt:s.exempt)
            equal("spacing \(s.gap) \(s.exempt)",rows.map(\.id),s.order)
        }
        for pair in languages {
            equal("language "+pair[0],FlowText.table.detect(pair[0]) ?? "",pair[1])
        }
        for (i,f) in features.enumerated() {
            let v = FlowFeatures(clips[i],description:f.video.description,tags:f.video.tags)
            vector("feature \(i)",FlowWeights(terms:v.topics,traits:v.traits,liveAffinity:v.live),f.vector)
            equal("tokens \(i)",FlowText.table.words(clips[i].title),f.tokens)
            let packed = FlowEmbedding.shared?.vector(clips[i].title).map { FlowEmbedding.pack($0).base64EncodedString().replacingOccurrences(of:"=",with:"") } ?? ""
            equal("embedding \(i)",packed,embedding[i])
        }
        var state = FlowState()
        for (i,e) in learning.enumerated() {
            state.record(.watch(e.fraction,e.minutes),clip:clips[e.index],date:now,calendar:cal)
            vector("step \(i) global",state.home.general,e.global)
            vector("step \(i) recent",state.home.recent,e.recent)
            vector("step \(i) short",state.shorts.general,e.shorts)
        }
        var profile = FlowProfile()
        profile.general = state.home.general; profile.recent = state.home.recent; profile.interactions = learning.count
        equal("persona",profile.persona.rawValue.uppercased().replacingOccurrences(of:" ",with:"_"),persona)
        var rng = FlowRandom(environment.seed)
        equal("random",randomDraws.map { _ in rng.nextBit() },randomDraws)
        equal("early queries",profile.queries(now:now,seed:environment.seed,calendar:cal),queries)
        var established = FlowProfile()
        established.interactions = 340
        established.general.terms = ["guitar":0.8,"linux":0.5,"jazz":0.4,"chess":0.3]
        established.preferences = FlowPreferences(preferred:["guitar","linux"])
        equal("established queries",established.queries(now:now,seed:environment.seed,calendar:cal),establishedQueries)
        equal("taste groups",established.tasteGroups().map(\.topics),tasteGroups)
        equal("learned interests",established.interests,tasteTopics)
        var actual:[String:Double] = [:]
        let ranked = profile.rank(Array(clips.prefix(4)),watched:[],subscribed:[],date:now,calendar:cal,
                                  shortVector:state.shorts.general,trace:{ actual[$0] = $1 })
        for (i,s) in scores.enumerated() { near("score \(i)",actual[clips[i].id] ?? -1,s) }
        equal("order",ranked.map(\.id),order)
        equal("gate",FlowDiversity.gate(clips,["a":FlowImpression(date:now,count:2),"b":FlowImpression(date:now,count:1)],now:now).map(\.id),gate)
        for (i,ms) in [0,60000,1799999,1800000,3600000].enumerated() {
            let last = FlowImpression(date:now,count:2)
            let again = last.countsAgain(at:now.addingTimeInterval(Double(ms)/1000))
            equal("impression \(ms)",again ? ["a","c"] : ["c"],recount[i])
        }
        equal("rotation",FlowDiversity.rotate(["guitar","linux","chess","astronomy","piano"],recent:[["guitar"]]),rotation)
        func outcome(_ event:FlowAction?) -> String {
            if event == .skip { return "SKIPPED" }
            return event == nil ? "NONE" : "WATCHED"
        }
        for s in signals {
            var watch = FlowWatch()
            watch.sample(s.ms/1000)
            equal("regular \(s.ms)",outcome(watch.signal(duration:60,short:false)),s.regular)
            equal("exit \(s.ms)",outcome(watch.signal(duration:60,short:true)),s.exit)
            if s.ms >= 54000 {
                equal("complete",outcome(watch.completeShort(duration:60)),s.terminal)
                equal("loop",outcome(watch.completeShort(duration:60)),"NONE")
                equal("duplicate",outcome(watch.signal(duration:60,short:true)),"NONE")
            }
        }
        let mix = FlowYield(shown:[.subs:200,.related:120,.discovery:100],opened:[.subs:10,.related:20,.discovery:4])
        var pools:FlowAssembly.Pools = [:]
        for (i,c) in clips.enumerated() { pools[FlowLane.shorts[i%4],default:[]].append(c) }
        var pager = FlowShortPager()
        equal("Shorts benchmark length",shortPager.count,30)
        for (i,round) in shortPager.enumerated() {
            for (lane,batch) in Dictionary(grouping:round.offers,by:\.lane) {
                pager.offer(batch.map { Clip(id:$0.id,title:"",channelID:$0.channel,short:true) },lane:lane)
            }
            let page = pager.take(subs:true,cold:false,watched:[],seen:pager.used)
            equal("Shorts page \(i+1)",page.clips.map(\.id),round.ids)
        }
        for (index,l) in lanes.enumerated() {
            let home = FlowAssembly.home([.subs:l.subs ? Array(clips.prefix(3)) : [],.discovery:Array(clips.dropFirst(4)),
                .related:Array(clips.dropFirst().prefix(4))],size:l.size,subs:l.subs,count:l.count,yield:mix)
            let shorts = FlowAssembly.shorts(pools,size:l.size,subs:l.subs,cold:l.count==0,watched:["e"],seen:[],recent:["A"])
            equal("home \(index)",home.clips.map(\.id),l.home)
            equal("shorts \(index)",shorts.clips.map(\.id),l.shorts)
            equal("consumed \(index)",shorts.consumed.sorted(),l.consumed)
            for (key,n) in l.homeQuota { equal("home quota "+key,home.quotas[FlowLane(rawValue:key)!] ?? -1,n) }
            for (key,n) in l.shortQuota { equal("short quota "+key,shorts.quotas[FlowLane(rawValue:key)!] ?? -1,n) }
        }
        var brain = FlowMusic(), previous = 0.0
        let track = Clip(id:"x",title:"",channel:"Artist",channelID:"UCArtist")
        for m in music {
            equal("milestone",brain.listen(track,from:previous,to:m.fraction,genre:"Jazz",now:now,calendar:cal),m.counted)
            equal("plays",brain.plays,m.plays)
            near("affinity",brain.artists["UCArtist"]?.score ?? 0,m.affinity)
            near("rotation",brain.rotation["UCArtist"] ?? 0,m.rotation)
            near("appetite",brain.appetite,m.appetite)
            previous = m.fraction
        }
        let graphInput = (0..<6).map { i in
            FlowSeed(clips[i],source:i == 1 ? .like : i == 4 ? .save : .watch,
                     fraction:[0.35,0,0.69,0.90,0,0.85][i],date:now.addingTimeInterval(Double(-86400*i)))
        }
        for (i,s) in graphInput.enumerated() { near("seed weight",s.weight(now:now,shorts:false),seedWeights[i]) }
        equal("graph seeds",FlowSeed.select(graphInput,limit:4,shorts:false,now:now),graphSeeds)
        let shortInput = (0..<6).map { i in
            FlowSeed(clips[i],source:.watch,fraction:[0.60,0.599,0.95,0.85,0.91,0.70][i],date:now.addingTimeInterval(Double(-86400*i)))
        }
        equal("Shorts seeds",FlowSeed.select(shortInput,limit:3,shorts:true,now:now,cooled:["e"]),shortSeeds)
        var imported = FlowState()
        imported.bootstrap(Array(clips.prefix(4)),dated:[:])
        vector("history",imported.home.general,bootstrap)
        var corpus = FlowCorpus()
        corpus.categoryAffinity = ["gaming":1,"music":19]
        for (i,name) in ["Music","Gaming","People & Blogs","Education"].enumerated() {
            near("category "+name,corpus.categoryFactor(name),categoryPenalty[i])
        }
        let plays = (0..<40).compactMap { i -> FlowPlay? in
            guard let v = FlowEmbedding.shared?.vector(clips[i%3].title) else { return nil }
            return FlowPlay(id:String(i),at:now.addingTimeInterval(-Double(i)*86400),vector:FlowEmbedding.pack(v))
        }
        let interests = FlowLive(plays)
        for (i,value) in live.enumerated() {
            if let value { near("live \(i)",interests.strength(clips[i]) ?? -1,value) }
            else { equal("unreadable \(i)",interests.strength(clips[i]),nil) }
        }
        let songs = ["A","B","A","C","D","A","E"].enumerated().map { i,key in
            Clip(id:"song000000\(i)",title:"song000000\(i)",channel:key,channelID:key,category:"Music")
        }
        var mixes = FlowMusic()
        for (i,n) in [0,1,2,0,3,0].enumerated() {
            mixes.listen(songs[n],to:0.95,genre:n%2 == 0 ? "Jazz" : "Soul",now:now.addingTimeInterval(Double(i*90-600)),calendar:cal)
        }
        mixes.genres = Dictionary(uniqueKeysWithValues:songs.indices.map{ (songs[$0].id,$0%2 == 0 ? "Jazz" : "Soul") })
        equal("co-listens",mixes.graph,graph)
        equal("daily",mixes.daily(now:now).map { $0.map(\.id) },daily)
        equal("heavy",mixes.heavy(now:now).map(\.id),heavy)
        for (i,mode) in FlowMusic.Surface.allCases.enumerated() {
            equal(mode.rawValue,mixes.mix(songs,surface:mode,now:now,calendar:cal).map(\.id),radio[i])
        }
        mixes.favourite("UCNew",display:"New artist",enabled:true)
        do {
            let original = Data(musicBackup.utf8)
            let imported = try FlowExchange.read(original,.music)
            let outbound = try FlowExchange.export(imported,.music)
            let expected = try JSONSerialization.jsonObject(with:original) as? NSDictionary
            let actual = try JSONSerialization.jsonObject(with:outbound) as? NSDictionary
            if expected == nil || expected != actual { failures.append("MusicBrainStorage export changed") }
            for source in [mixes,imported.music ?? FlowMusic()] {
                let shown = source.taste(now:now,calendar:cal)
                equal("artist count",shown.artists.count,musicTaste.distinctArtists)
                equal("artist order",Array(shown.artists.prefix(12)),musicTaste.topArtists.map(\.key))
                for a in musicTaste.topArtists {
                    equal("artist name",shown.names[a.key],a.name)
                    near("artist affinity",source.artists[a.key]?.score ?? -1,a.score)
                    equal("artist plays",source.artists[a.key]?.plays,a.plays)
                    equal("artist liked",source.artists[a.key]?.liked,a.liked)
                }
                equal("music maturity",shown.maturity,musicTaste.maturity)
                equal("tracked tracks",source.history.count,musicTaste.trackedTracks)
                equal("music plays",source.plays,musicTaste.totalPlays)
                equal("on repeat",shown.onRepeat,musicTaste.onRepeatCount)
                equal("rhythm",shown.rhythm,musicTaste.timeOfDay.map(\.plays))
                equal("bucket genres",shown.topGenres,musicTaste.timeOfDay.map(\.topGenres))
                near("music appetite",source.appetite,musicTaste.discoveryAppetite)
            }
        } catch { failures.append("MusicBrainStorage import failed \(error)") }
        return failures
    }
}

@MainActor private func transcriptLearningTests(video:Clip,other:Clip,check:(Bool,String) -> Void) async {
    let suite = "FlowTranscript."+UUID().uuidString
    let insightsStorage = UserDefaults(suiteName:suite)!
    defer { insightsStorage.removePersistentDomain(forName:suite) }
    insightsStorage.set(true,forKey:"flowNeuro")
    let learning = FlowEngine(ephemeral:false,storage:insightsStorage) { id in
        id == video.id || id == other.id ? ["jazz","Jazz","jazz guitar"] : []
    }
    let tags = Array(repeating:"piano",count:15)
    let baseline = FlowFeatures(video,tags:tags,learning:true)
    let enriched = FlowFeatures(video,tags:tags,transcriptTopics:["jazz","Jazz"],learning:true)
    check(enriched.topics["jazz"] != nil && baseline.topics["jazz"] == nil &&
          enriched.tagKeys == baseline.tagKeys && enriched.formats == baseline.formats,"independent caption topics")
    check(enriched.topics == FlowFeatures(video,tags:tags,transcriptTopics:["jazz"],learning:true).topics,
          "caption topic deduplication")
    learning.record(.like,clip:video,tags:tags)
    await learning.drain()
    let jazz = FlowFeatures(Clip(id:"xyzxy123456",title:"Jazz"))
    check(learning.state.home.interactions == 1 && learning.state.home.general.match(jazz) > FlowWeights().match(jazz),
          "caption learning changes candidate match without an extra event")
    let candidates = [Clip(id:"other123456",title:"Golf"),Clip(id:"music123456",title:"Jazz")]
    let ranked = learning.state.home.rank(candidates,watched:[],subscribed:[])
    check(ranked.first?.title == "Jazz","caption-only topic promotes the related recommendation")
    learning.record(.watch(1,0.25),clip:other)
    await learning.drain()
    check(learning.state.shorts.interactions == 1 && learning.state.shorts.general.terms["jazz",default:0] > 0,
          "Shorts learn transcript topics")
    learning.reset()
    final class Captions { var topics:[String] = [] }
    let captions = Captions()
    let late = FlowEngine(ephemeral:false,storage:insightsStorage) { _ in captions.topics }
    late.record(.watch(1,0.25),clip:other)
    await late.drain()
    let originalTerms = late.state.shorts.general.terms
    captions.topics = ["Jazz"]
    late.transcriptReady(for:video.id)
    await late.drain()
    check(late.state.shorts.general.terms == originalTerms,"late transcript must match video")
    late.transcriptReady(for:other.id)
    late.transcriptReady(for:other.id)
    await late.drain()
    let enrichedTerms = late.state.shorts.general.terms
    check(enrichedTerms["jazz",default:0] > 0 && originalTerms.allSatisfy { enrichedTerms[$0.key] == $0.value }
          && late.state.shorts.interactions == 1 && late.state.home.interactions == 1,"late Short topics without replay")
    captions.topics = []
    late.record(.save,clip:video)
    await late.drain()
    let prior = late.state.home.general.terms
    captions.topics = ["Violin"]
    late.transcriptReady(for:video.id)
    await late.drain()
    check(late.state.home.general.terms.count > prior.count && late.state.home.interactions == 2 &&
          prior.allSatisfy { late.state.home.general.terms[$0.key] == $0.value },"late Home topics without replay")
    captions.topics = []
    late.record(.like,clip:video)
    await late.drain()
    let beforePause = late.state.home.general.terms
    late.pause(true)
    captions.topics = ["Telescope"]
    late.pause(false)
    late.transcriptReady(for:video.id)
    await late.drain()
    check(beforePause == late.state.home.general.terms,"pause discards pending transcript feedback")
    late.reset()
}

@MainActor private func routeTests() async throws -> [String] {
    var errors:[String] = []
    func check(_ test:Bool,_ name:String) { if !test { errors.append(name) } }
    let suite = "FlowReplay."+UUID().uuidString
    let storage = UserDefaults(suiteName:suite)!
    defer { storage.removePersistentDomain(forName:suite) }
    storage.set(true,forKey:"flowNeuro")
    var legacy = FlowState()
    legacy.home.general.terms = ["chess":0.6]
    legacy.home.interactions = 101
    let original = try JSONEncoder().encode(legacy)
    storage.set(original,forKey:"flowProfileV2")
    let engine = FlowEngine(ephemeral:false,storage:storage)
    check(engine.enabled && storage.data(forKey:"flowProfileV2") == original,"preserve v2")
    check(engine.state.home.interactions == 101 && storage.data(forKey:"flowProfileV3") != nil,"migrate")
    let video = Clip(id:"abcde123456",title:"Orbital",channel:"Artist",channelID:"UCArtist",category:"Music")
    let other = Clip(id:"abcd1234567",title:"Coffee roasting",channelID:"UC2",short:true)
    await transcriptLearningTests(video:video,other:other,check:check)
    engine.pause(true)
    engine.recordMusicImpressions([video.id])
    engine.record(.open,clip:video)
    engine.expose(video.id)
    engine.listen(video,fraction:1,tags:[])
    engine.edit { $0.home.start(["guitar"]) }
    await engine.flush()
    check(engine.state.home.interactions == 101 && engine.state.home.impressions.isEmpty && engine.state.music == nil &&
          engine.state.home.general.terms == legacy.home.general.terms,"private events")
    engine.pause(false)
    engine.edit { $0.bootstrap([video,other],dated:[video.id:Date()]) }
    await engine.drain()
    check(engine.state.home.interactions == 103 && engine.state.home.finished.isEmpty && engine.state.home.progress == nil &&
          engine.state.home.corpus?.documents == 2 && engine.state.home.plays?.count == 1,"history without fake watches")
    engine.expose(video.id); engine.expose(video.id)
    engine.record(.open,clip:video)
    engine.record(.watch(0.5,1),clip:video)
    engine.record(.like,clip:video)
    engine.record(.save,clip:video)
    engine.record(.search,clip:Clip(id:"search",title:"music theory"))
    engine.record(.skip,clip:other)
    engine.record(.hide,clip:other)
    engine.listen(video,fraction:0.95,tags:["Jazz"])
    await engine.flush()
    let restored = FlowEngine(ephemeral:false,storage:storage)
    let state = restored.state
    check(state.home.interactions == 109 && state.shorts.interactions == 2 && state.home.impressions[video.id]?.count == 1,"event queue + relaunch")
    check(state.music?.plays == 2 && state.music?.genreAffinity["jazz"] != nil,"separate music events")
    check(state.music?.shown?.isEmpty != false,"unseen songs have no impressions")
    let visibleAt = Date()
    restored.recordMusicImpressions([video.id],now:visibleAt)
    await restored.drain()
    restored.recordMusicImpressions([video.id],now:visibleAt.addingTimeInterval(10))
    await restored.drain()
    check(restored.state.music?.shown == [video.id:visibleAt] && restored.state.music?.plays == 2,
          "music visibility counts once without adding plays")
    for kind in FlowExchange.Kind.allCases {
        let export = try FlowExchange.export(state,kind)
        let copy = try FlowExchange.read(export,kind)
        if kind == .video {
            check(copy.home.general.terms == state.home.general.terms && copy.home.timeCounts == state.home.timeCounts &&
                  copy.shorts.general.terms == state.shorts.general.terms && copy.music == nil,"video backup")
        } else { check(copy.music?.plays == state.music?.plays && copy.music?.tracks[video.id] != nil && copy.home.interactions == 0,"music backup") }
        check((try? FlowExchange.read(Data("{}".utf8),kind)) == nil,"reject malformed backup")
    }
    var profile = FlowProfile()
    profile.start(["Guitar","Linux","Jazz","Chess"])
    check(profile.general.terms["chess"] == 0.4,"onboarding order")
    profile.pick("Chess",boost:true)
    check(profile.general.terms["chess"] == 0.5,"boost")
    profile.pick("Chess",boost:false)
    check(profile.preferences?.preferred.contains("chess") == false,"undo")
    profile.block("Chess")
    check(profile.general.terms["chess"] == nil && profile.rank([Clip(id:"b",title:"Chess")],watched:[],subscribed:[]).isEmpty,"block")
    let cold = FlowState()
    let fixed = Date(timeIntervalSince1970:1767618000)
    let shorts = (0..<38).map { Clip(id:"s\($0)",title:"Short \($0)",channelID:"UC\($0)",short:true) }
    let opening = cold.assemble(shorts,origins:[:],isShort:true,subscribed:[],progress:[:],session:nil,previous:[],more:false,now:fixed)
    let buffered = cold.assemble([],origins:[:],isShort:true,subscribed:[],progress:[:],session:nil,previous:opening.clips,more:true,
                                 now:fixed,reserve:opening.reserve,suppressed:["s16"])
    check(opening.clips.count == 16 && buffered.clips.map(\.id) == Array(shorts[17...32]).map(\.id),"resume Shorts reserve after hiding")
    var feedback = FlowState()
    feedback.home.cooledSubjects = ["guitar":fixed]
    let items = [Clip(id:"1",title:"Guitar blues"),Clip(id:"2",title:"Guitar lesson"),Clip(id:"3",title:"Piano")]
    for (seconds,count) in [(0,1),(302400,1),(302401,2),(604800,3)] {
        let mode = FlowCooldown(feedback.home.cooledSubjects,now:fixed.addingTimeInterval(Double(seconds)))
        let result = FlowAssembly.home([.discovery:items],subs:false,count:0,yield:FlowYield(),cooldown:mode)
        check(result.clips.count == count,"temporary cooldown \(seconds)")
    }
    var discoveryPlan = FlowPlan()
    discoveryPlan.novelty = ["guitar":0.39,"piano":0.40]
    feedback.remember(discoveryPlan,shorts:true,now:fixed)
    let persisted = try FlowExchange.read(FlowExchange.export(feedback,.video),.video)
    check(persisted.home.staleQueries == ["guitar":fixed] && persisted.home.cooledSubjects == ["guitar":fixed],"query and subject expiry state")
    for short in [true,false] {
        let candidates = (0..<38).map { Clip(id:String($0),title:"Title \($0)",channelID:"UC\($0)",short:short) }
        let first = cold.assemble(Array(candidates.prefix(15)),origins:[:],isShort:short,subscribed:[],progress:[:],session:nil,previous:[],more:false,now:Date())
        let next = cold.assemble(candidates,origins:[:],isShort:short,subscribed:[],progress:[:],session:nil,previous:first.clips,more:true,now:Date())
        check(!first.clips.isEmpty && !next.clips.isEmpty && Set(first.clips.map(\.id)).isDisjoint(with:next.clips.map(\.id)),"pagination \(short)")
    }
    var plan = FlowPlan()
    plan.seed = video.id
    plan.queries = ["jazz","guitar"]
    plan.channel = "UCArtist"
    let results = await FlowDiscovery.candidates(plan,shorts:true) { feed in
        switch feed {
        case .related:
            try await Task.sleep(for:.milliseconds(15))
            return [video,other]
        case .shortSearch("jazz"): throw FlowArchive.Failure.invalid
        case .shortSearch("guitar"): return [other]
        default: return []
        }
    }
    check(results.map(\.0) == [.related,.discovery,.discovery,.memory] &&
          results.map { $0.1.count } == [1,0,1,0],"partial failure and stable source order")
    let retry = await FlowDiscovery.candidates(plan,shorts:true) { _ in [other] }
    check(retry.allSatisfy { $0.1.count == 1 } && retry.count == 4,"retry")
    let tokenizer = FlowText.table
    for (alias,canonical) in tokenizer.expressions where FlowText.formatMap[canonical] == nil {
        check(tokenizer.words(alias) == [canonical],"expression "+alias)
    }
    check(tokenizer.words("C++ C# Node.js") == ["c++","c#","node.js"],"technical terms")
    check(tokenizer.words("Call | of Duty") != ["call of duty"],"phrase boundary")
    var blockedProfile = FlowProfile()
    blockedProfile.general.terms = ["art":0.5,"earth":0.6,"martial":0.4]
    blockedProfile.block("art")
    check(blockedProfile.general.terms.count == 2 && blockedProfile.general.terms["art"] == nil,"token block")
    blockedProfile.tastes { $0.blockedChannels.insert(video.channelID) }
    check(!blockedProfile.allowsRecommendation(video,now:Date()),"consensus block")
    var musicHistory = FlowMusic()
    let stamp = Date()
    musicHistory.skip(video,now:stamp)
    check(musicHistory.skipArtists?[video.id] == video.artistKey && musicHistory.tracks.isEmpty,"early artist skip")
    check(FlowMusic.extractGenres(tags:["RnB","Hip-Hop"],title:"DnB") == ["r&b","hip hop","drum and bass"],"genre aliases")
    var coverage = FlowWatch()
    coverage.anchor(540)
    coverage.sample(550,rate:2)
    coverage.anchor(545)
    coverage.sample(555)
    check(coverage.peak == 15 && coverage.activeSeconds == 15 && coverage.signal(duration:600,short:false) == .skip,"unique coverage after resume")
    var watch = FlowWatch()
    watch.sample(12); watch.stop()
    check(watch.signal(duration:100,short:false) == nil,"interruption")
    watch.sample(60); watch.sample(1)
    check(watch.signal(duration:100,short:false) == .watch(0.6,1),"peak after seek")
    var prior = FlowState()
    prior.record(.like,clip:video)
    check(abs((prior.home.general.terms["orbit"] ?? 0)-0.06449301496838222) < 1e-10,"orbital signal")
    prior.record(.like,clip:other)
    check((prior.shorts.general.terms["coffee"] ?? 0) > 0.03 && (prior.home.general.terms["coffee"] ?? 1) < 0.01,"Shorts signal")
    check(FlowFeatures.terms("The café 日本語 ４３２１") == ["café","日本語"],"unicode terms")
    restored.replace(.music,with:FlowState())
    await restored.drain()
    check(restored.state.music == nil && restored.state.home.interactions == 109,"music reset")
    restored.record(.like,clip:video)
    restored.reset()
    await restored.flush()
    check(storage.data(forKey:"flowProfileV2") == nil && storage.data(forKey:"flowProfileV3") == nil && restored.state.home.interactions == 0,"reset pending work")
    storage.set(Data("{}".utf8),forKey:"flowProfileV3")
    let damaged = FlowEngine(ephemeral:false,storage:storage)
    check(damaged.storageError && !damaged.enabled,"protect corrupt profiles")
    return errors
}
#if FLOW_PORTABLE
@main enum ReplayMain {
    @MainActor static func main() async throws {
        let replay = try JSONDecoder().decode(Replay.self,from:Data(contentsOf:URL(fileURLWithPath:"Tests/FlowReference.json")))
        var failures = replay.compare()
        let home = try Data(contentsOf:URL(fileURLWithPath:"Tests/FlowHome.json"))
        failures += try HomeReplay.run(home)
        failures += try await routeTests()
        if CommandLine.arguments.contains("--exchange") {
            // Only synthetic reference inputs ever leave the portable runner.
            let tree = try JSONSerialization.jsonObject(with:home) as! [String:Any]
            let brain = try FlowExchange.read(JSONSerialization.data(withJSONObject:tree["snapshot"]!),.video)
            let music = try FlowExchange.read(Data(replay.musicBackup.utf8),.music)
            try FlowExchange.export(brain,.video).write(to:URL(fileURLWithPath:".build/swift-video.json"))
            try FlowExchange.export(music,.music).write(to:URL(fileURLWithPath:".build/swift-music.json"))
        }
        for failure in failures.prefix(24) { print(failure) }
        print("Flow replay discrepancies: \(failures.count)")
        if !failures.isEmpty { exit(1) }
        if CommandLine.arguments.contains("--music-bench") {
            let pool = (0..<256).map { i in
                Clip(id:"track\(i)",title:"Artist \(i % 32) - Song \(i % 128) (Official Audio)",
                     channel:"Artist \(i % 32) - Topic",category:"Music")
            }
            let music = FlowMusic()
            let winners = music.deduplicateSongs(pool)
            var count = 0
            let elapsed = ContinuousClock().measure {
                for _ in 0..<5 { count += music.deduplicateSongs(pool).count }
            }
            print("Music deduplication, 5 x 256 candidates in \(elapsed), \(count) results")
            print(winners.map(\.id).joined(separator:","))
        }
        if CommandLine.arguments.contains("--bench") {
            var profile = FlowProfile()
            profile.general.terms = ["guitar":0.8,"linux":0.5,"jazz":0.4,"chess":0.3]
            profile.interactions = 340
            let date = Date(timeIntervalSince1970:replay.environment.clock/1000)
            let items = (0..<512).map { i -> Clip in
                let c = replay.features[i % replay.features.count].video.clip
                return Clip(id:"clip\(i)",title:c.title+" \(i)",channelID:"channel\(i%100)",length:c.length,short:c.short)
            }
            var total = 0
            let elapsed = ContinuousClock().measure {
                for _ in 0..<100 {
                    total += profile.rank(items,watched:[],subscribed:[],date:date).count
                }
            }
            print("Warm ranking, 100 x 512 candidates in \(elapsed), \(total) results")
        }
    }
}
#else
final class FlowReplayTests:XCTestCase {
    @MainActor func testRoutes() async throws {
        for error in try await routeTests() { XCTFail(error) }
    }
    func testReference() throws {
        let file = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"FlowReference",withExtension:"json"))
        let trace = try JSONDecoder().decode(Replay.self,from:Data(contentsOf:file))
        for error in trace.compare() { XCTFail(error) }
    }
}
#endif
