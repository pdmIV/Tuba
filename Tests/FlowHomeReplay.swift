import Foundation
#if !FLOW_PORTABLE
import XCTest
@testable import Tuba
#endif

struct HomeReplay:Decodable {
    private func matches(_ x:Double,_ y:Double) -> Bool {
        x.isFinite && y.isFinite && abs(x-y) <= 1e-8
    }
    struct Input:Decodable {
        let id,title,channelId,channelName,uploadDate:String
        let duration,views:Int
        let timestamp:Double
        let isShort,isLive:Bool
        let category:String?
        var clip:Clip {
            Clip(id:id,title:title,channel:channelName,channelID:channelId,length:String(duration),detail:uploadDate,
                 short:isShort,published:timestamp == 0 ? nil : Date(timeIntervalSince1970:timestamp/1000),
                 live:isLive,category:category,views:views)
        }
    }
    struct Graph:Decodable {
        let video:Input
        let seedId:String
        let graphRank,seedResultCount,hitCount:Int
        let seedScore:Double
    }
    struct Search:Decodable { let query:String; let videos:[Input] }
    struct Snapshot:Decodable {
        let createdAt:Double
        let subscriptions,watched:[String]
        let subscriptionFeed,memory:[Input]
        let discovery:[Search]
        let related:[Graph]
    }
    struct Vector:Decodable {
        let topics:[String:Double]
        let duration,pacing,complexity,isLive:Double
    }
    let snapshot:Snapshot
    struct Example:Decodable {
        let id,title,channelId,channelName:String
        let tags:[String]
        let duration:Int
    }
    let training:[Example]
    struct Negative:Decodable {
        let patterns:[String:FlowRejection]
        let global,recent,time:Vector
        let channels,videos:[String:Int64]
        let scores:[String:Double]
        let penalties:[Double]
    }
    let negative:[Negative]
    let checkpoints:[String:Vector]
    let scores:[String:Double]
    let features:[String:Vector]
    let chips:[FlowChip]
    let masses:[String:Double]
    let lanes:[String:[String]]
    let order:[String]
    static func run(_ data:Data) throws -> [String] {
        let reference = try JSONDecoder().decode(Self.self,from:data)
        let root = try JSONSerialization.jsonObject(with:data) as! [String:Any]
        let state = try FlowExchange.read(JSONSerialization.data(withJSONObject:root["snapshot"]!),.video)
        return reference.compare(state)+reference.train(state)
    }
    func train(_ expected:FlowState) -> [String] {
        var state = FlowState(), errors:[String] = []
        // NeuroLearningBenchmark uses an empty content store and title searching off.
        state.home.tastes { $0.followRecent = false }
        let date = Date(timeIntervalSince1970:snapshot.createdAt/1000)
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0)!
        func check(_ label:String,_ x:[String:Double],_ y:[String:Double]) {
            let diff = Set(x.keys).union(y.keys).sorted().filter { k in
                guard let a = x[k],let b = y[k] else { return true }
                return !matches(a,b)
            }
            if !diff.isEmpty {
                errors.append(label+" \(diff.count) mismatches "+diff.prefix(4).map { "\($0) \(x[$0] ?? -1) vs \(y[$0] ?? -1)" }.joined(separator:", "))
            }
        }
        var covered = Set<String>()
        for event in training {
            let clip = Clip(id:event.id,title:event.title,channel:event.channelName,channelID:event.channelId,length:String(event.duration))
            let fraction:Float = 0.9
            for action in [FlowAction.open,.watch(Double(fraction),Double(Float(event.duration)*fraction)/60)] {
                let input = FlowFeatures(clip,tags:event.tags,corpus:state.home.corpus ?? FlowCorpus(),learning:true)
                let id = String(state.home.interactions)
                if let target = checkpoints[id] {
                    covered.insert(id)
                    check("training "+id,input.topics,target.topics)
                    let traits = [target.duration,target.pacing,target.complexity,target.isLive]
                    if !zip(input.traits+[input.live],traits).allSatisfy({matches($0,$1)}) {
                        errors.append("training traits "+id)
                    }
                }
                state.record(action,clip:clip,features:input,date:date,calendar:cal)
            }
        }
        let a = state.home,b = expected.home
        if a.interactions != b.interactions || a.timeCounts != b.timeCounts || a.persona != b.persona {
            errors.append("training totals or persona mismatch \(a.interactions) \(a.persona) vs \(b.persona)")
        }
        if covered != Set(checkpoints.keys) { errors.append("skipped training checkpoints") }
        check("global",a.general.terms,b.general.terms)
        check("recent",a.recent.terms,b.recent.terms)
        let slot = FlowProfile.slot(date,calendar:cal)
        check("bucket",a.times[slot].terms,b.times[slot].terms)
        check("channels",a.channelScores,b.channelScores)
        let x = a.corpus ?? FlowCorpus(), y = b.corpus ?? FlowCorpus()
        check("terms",x.frequency.mapValues(Double.init),y.frequency.mapValues(Double.init))
        check("affinities",x.affinities,y.affinities)
        check("tag pairs",x.tagAffinities ?? [:],y.tagAffinities ?? [:])
        check("formats",x.formats,y.formats)
        if x.displayForms?.mapValues(\.form) != y.displayForms?.mapValues(\.form) ||
            x.displayForms?.mapValues({ $0.votes ?? 1 }) != y.displayForms?.mapValues({ $0.votes ?? 1 }) {
            errors.append("display forms \(x.displayForms ?? [:])")
        }
        check("evidence",x.evidence?.mapValues(\.positiveScore) ?? [:],y.evidence?.mapValues(\.positiveScore) ?? [:])
        check("observations",x.evidence?.mapValues { Double($0.watchSignals) } ?? [:],y.evidence?.mapValues { Double($0.watchSignals) } ?? [:])
        if x.documents != y.documents || a.personaStability != b.personaStability { errors.append("profile counters") }
        for (lhs,rhs) in [(a.general,b.general),(a.recent,b.recent),(a.times[slot],b.times[slot])] {
            if !zip(lhs.traits,rhs.traits).allSatisfy({ matches($0,$1) }) { errors.append("learned traits \(lhs.traits) vs \(rhs.traits)") }
        }
        if Set(x.profiles.keys) != Set(y.profiles.keys) { errors.append("channel profile IDs") }
        for key in y.profiles.keys.sorted() { check(key,x.profiles[key] ?? [:],y.profiles[key] ?? [:]) }
        errors += compare(state).map { "trained "+$0 }
        let start = training[0]
        let probe = FlowFeatures(Clip(id:start.id,title:start.title,channel:start.channelName,channelID:start.channelId,
                                      length:String(start.duration)),tags:start.tags,learning:true)
        for (i,frame) in negative.enumerated() {
            let event = training[i]
            let clip = Clip(id:event.id,title:event.title,channel:event.channelName,channelID:event.channelId,length:String(event.duration))
            state.record(.hide,clip:clip,tags:event.tags,date:date,calendar:cal)
            let p = state.home
            check("hide global",p.general.terms,frame.global.topics)
            check("hide recent",p.recent.terms,frame.recent.topics)
            check("hide bucket",p.times[slot].terms,frame.time.topics)
            check("hide channels",p.channelScores,frame.scores)
            if p.rejections != frame.patterns { errors.append("rejection keys \(i) \(p.rejections?.keys.sorted() ?? [])") }
            if p.suppressedChannels?.mapValues({ Int64($0.timeIntervalSince1970*1000) }) != frame.channels ||
                p.suppressedVideos?.mapValues({ Int64($0.timeIntervalSince1970*1000) }) != frame.videos {
                errors.append("suppression \(i)")
            }
            let penalties = [0,15,30,60,90].map { p.rejectionPenalty(probe,now:date.addingTimeInterval(Double($0)*86400)) }
            if penalties != frame.penalties { errors.append("decay \(i) \(penalties)") }
        }
        do {
            let copy = try FlowExchange.read(FlowExchange.export(state,.video),.video)
            if copy.home.rejections != state.home.rejections || copy.home.suppressedVideos != state.home.suppressedVideos ||
                copy.home.suppressedChannels != state.home.suppressedChannels { errors.append("lost rejection memory") }
        } catch { errors.append("restore negative feedback \(error)") }
        return errors
    }
    func compare(_ state:FlowState) -> [String] {
        let now = Date(timeIntervalSince1970:snapshot.createdAt/1000)
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0)!
        let subscribed = Set(snapshot.subscriptions)
        var clips:[Clip] = [],sources:[String:FlowLane] = [:], subjects:[String:Set<String>] = [:]
        var graph:[String:FlowGraphHit] = [:]
        func add(_ v:Input,_ lane:FlowLane,_ tag:String? = nil) {
            guard !snapshot.watched.contains(v.id) else { return }
            clips.append(v.clip)
            sources[v.id] = lane
            if let tag { subjects[v.id] = [tag] }
        }
        for v in snapshot.subscriptionFeed { add(v,.subs) }
        for v in snapshot.memory { add(v,.memory) }
        for q in snapshot.discovery { for v in q.videos { add(v,.discovery,"search:"+q.query) } }
        for g in snapshot.related {
            add(g.video,.related,"seed:"+g.seedId)
            graph[g.video.id] = FlowGraphHit(rank:g.graphRank,count:g.seedResultCount,seed:g.seedScore,hits:g.hitCount)
        }
        var vectors:[String:FlowFeatures] = [:],actual:[String:Double] = [:],rows:[String:[String]] = [:],ids:[String] = []
        let started = ContinuousClock.now
        let rendered = state.assemble(clips,origins:sources,isShort:false,subscribed:subscribed,
            progress:state.home.progress ?? [:],session:nil,previous:[],more:false,now:now,
            subjects:subjects,graph:graph,calendar:cal,observe:{ _,c,f in vectors[c.id]=f },
            score:{ actual[$0]=$1 },assembled:{ pools,pins,page in
                rows["pins"] = pins.map(\.id)
                for lane in [FlowLane.subs,.related,.discovery,.memory] { rows[String(describing:lane)] = pools[lane,default:[]].map(\.id) }
                ids = page.clips.map(\.id)
            })
        #if FLOW_PORTABLE
        if CommandLine.arguments.contains("--quality") {
            let elapsed = started.duration(to:.now)
            let top = Array(rendered.clips.prefix(10))
            let topics = Set(top.compactMap { vectors[$0.id]?.dominant })
            let seen = Set(snapshot.watched)
            let repeats = top.filter { seen.contains($0.id) }.count
            print("Home assembly including tracing",elapsed,"unique topics",topics.count,"repeats",repeats,"of",top.count)
            if let path = ProcessInfo.processInfo.environment["FLOW_LABELS"] {
                do {
                    let labels = try JSONDecoder().decode([String:Int].self,from:Data(contentsOf:URL(fileURLWithPath:path)))
                    let pool = Set(clips.map(\.id))
                    guard pool.allSatisfy({ (-1...3).contains(labels[$0] ?? -2) }) else {
                        return ["Missing or invalid candidate labels"]
                    }
                    func dcg(_ grades:[Int]) -> Double {
                        grades.prefix(10).enumerated().reduce(0.0) { sum,pair in
                            sum + (pow(2.0,Double(max(0,pair.element)))-1)/log2(Double(pair.offset+2))
                        }
                    }
                    let grades = top.map { labels[$0.id] ?? 0 }
                    let ideal = dcg(pool.compactMap { labels[$0] }.sorted(by:>))
                    print("Precision@10",Double(grades.filter { $0 > 0 }.count)/10,
                          "NDCG@10",ideal > 0 ? dcg(grades)/ideal : 0,
                          "skip rate",Double(grades.filter { $0 < 0 }.count)/Double(max(1,grades.count)))
                } catch { return ["Invalid FLOW_LABELS file: \(error)"] }
            }
        }
        #else
        _ = (started,rendered)
        #endif
        var failures:[String] = []
        var corpus = state.home.corpus ?? FlowCorpus()
        corpus.refreshChips(state.home.groups(),preferred:state.home.preferences?.preferred ?? [],now:now)
        if corpus.chips != chips { failures.append("Home chips \(corpus.chips ?? [])") }
        if Set((corpus.chipMasses ?? [:]).keys) != Set(masses.keys) ||
            masses.contains(where:{ !matches(corpus.chipMasses?[$0.key] ?? -1,$0.value) }) {
            failures.append("chip mass \(corpus.chipMasses ?? [:])")
        }
        func compare(_ label:String,_ got:[String],_ expected:[String]) {
            if got != expected { failures.append("Home \(label) got \(got), expected \(expected)") }
        }
        let queries = state.home.queries(now:now,seed:7,calendar:cal)
        compare("queries",queries,snapshot.discovery.map(\.query))
        compare("missing",Array(Set(features.keys).subtracting(vectors.keys)).sorted(),[])
        compare("extra",Array(Set(vectors.keys).subtracting(features.keys)).sorted(),[])
        compare("scored candidates",actual.keys.sorted(),scores.keys.sorted())
        for key in lanes.keys.sorted() { compare(key,rows[key] ?? [],lanes[key]!) }
        compare("order",ids,order)
        for id in scores.keys.sorted() {
            guard let v = vectors[id],let target = features[id],let score = actual[id] else {
                failures.append("missing score or vector for \(id)")
                continue
            }
            if Set(v.topics.keys) != Set(target.topics.keys) {
                compare(id+" terms",v.topics.keys.sorted(),target.topics.keys.sorted())
            } else if let key = target.topics.keys.sorted().first(where:{ !matches(v.topics[$0]!,target.topics[$0]!) }) {
                failures.append("\(id) \(key) \(v.topics[key]!) vs \(target.topics[key]!)")
            }
            let traits = [target.duration,target.pacing,target.complexity,target.isLive]
            if !zip(v.traits+[v.live],traits).allSatisfy({ matches($0,$1) }) { failures.append("\(id) traits \(v.traits) vs \(traits)") }
            if !score.isFinite || abs(score-scores[id]!) > 1e-8 { failures.append("\(id) score \(score) vs \(scores[id]!)") }
        }
        return failures
    }
}
#if !FLOW_PORTABLE
final class HomeReplayTests:XCTestCase {
    func testPinnedHome() throws {
        let file = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"FlowHome",withExtension:"json"))
        for error in try HomeReplay.run(Data(contentsOf:file)) { XCTFail(error) }
    }
}
#endif
