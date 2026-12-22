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

struct FlowSpelling:Codable,Sendable {
    var form:String
    var votes:Int?
    static func surface(_ query:String,forms:[String:Self]) -> String {
        let words = query.components(separatedBy:" ")
        var out:[String] = [], i = 0
        while i < words.count {
            var used = 1, value = words[i]
            for size in stride(from:min(3,words.count-i),through:1,by:-1) {
                if let spelling = forms[words[i..<(i+size)].joined(separator:" ")] {
                    value = spelling.form; used = size; break
                }
            }
            out.append(value)
            i += used
        }
        return out.joined(separator:" ")
    }
}

// The bounded draws used by Kotlin Random(Int) and List.shuffled(random).
struct FlowRandom {
    private var x,y,z,w,v,add:UInt32
    init(_ seed:Int) {
        x = UInt32(truncatingIfNeeded:seed)
        y = seed < 0 ? .max : 0
        z = 0; w = 0; v = ~x
        add = x << 10 ^ y >> 4
        for _ in 0..<64 { _ = draw() }
    }
    private mutating func draw() -> UInt32 {
        let t = x ^ (x >> 2)
        x = y; y = z; z = w; w = v
        v = v ^ (v << 4) ^ t ^ (t << 1)
        add &+= 362437
        return v &+ add
    }
    mutating func nextBit() -> Int { Int(draw() >> 31) }
    mutating func freshness(year:Int) -> String { [String(year - 1),String(year),"new","latest"][Int(draw() >> 30)] }
    mutating func shuffle<T>(_ items:[T]) -> [T] {
        var result = items
        for size in stride(from:items.count,through:2,by:-1) {
            let index:Int
            if size.nonzeroBitCount == 1 { index = Int(draw() >> (32-size.trailingZeroBitCount)) }
            else {
                var bits:Int
                repeat { bits = Int(draw() >> 1) } while bits - bits % size + size - 1 > Int32.max
                index = bits % size
            }
            result.swapAt(size-1,index)
        }
        return result
    }
}

struct FlowGroup:Identifiable,Sendable {
    let id:String
    let topics:[String]
    let mass:Double
}

// InterestChips.kt. Keep the previous mass baseline until a day elapses
// or a cluster changes enough to warrant replacing a visible chip.
struct FlowChip:Codable,Sendable,Equatable {
    let representative,label:String
    let topics:[String]
    var category:String?
    var parts:[FlowChip] = []
    let clusters:[String]
}

extension FlowCorpus {
    func categoryOf(_ group:FlowGroup) -> String? {
        guard let categories = channelCategories,!categories.isEmpty else { return nil }
        var votes:[String:Double] = [:]
        for (id,profile) in profiles {
            guard let values = categories[id]?.counts,let first = values.sortedByWeight.first else { continue }
            let weight = group.topics.reduce(0.0) { $0+profile[$1,default:0] }
            if weight > 0 { votes[first.key,default:0] += weight * Double(first.value)/(Double(values.values.reduce(0,+))+1) }
        }
        guard let best = votes.sortedByWeight.first,best.value >= votes.values.reduce(0,+)*0.6,
              best.key != "people",best.key != "entertainment" else { return nil }
        return best.key
    }

    mutating func refreshChips(_ groups:[FlowGroup],preferred:Set<String>,now:Date) {
        struct Group {
            let key:String
            let members:[FlowGroup]
            let category:String?
            let eligible:Bool
            var mass:Double { members.reduce(0) { $0+$1.mass } }
        }
        func distinct(_ cluster:FlowGroup) -> [[String]] {
            var parts = [[String]](), tokens = [Set<String>]()
            for topic in cluster.topics {
                let words = Set(FlowText.base(topic).components(separatedBy:" "))
                if let i = tokens.firstIndex(where:{ !$0.isDisjoint(with:words) }) {
                    tokens[i].formUnion(words); parts[i].append(topic)
                } else { tokens.append(words); parts.append([topic]) }
            }
            return parts
        }
        let total = groups.reduce(0) { $0+$1.mass }
        let eligible = groups.filter { group in
            guard total > 0,group.mass/total >= 0.08 else { return false }
            let seen = evidence?[group.id]
            return group.topics.count >= 2 || !preferred.isDisjoint(with:group.topics) ||
                   (seen?.watchSignals ?? 0) >= 2 || (seen?.explicitSignals ?? 0) > 0 || (seen?.positiveScore ?? 0) >= 1.2
        }
        var assembled:[Group] = [], themed = Set<String>()
        let categories = Dictionary(grouping:eligible,by:categoryOf)
        for key in categories.keys.compactMap({ $0 }).sorted() {
            let members = categories[key] ?? []
            if members.count >= 2 || members.flatMap(distinct).count >= 3 {
                assembled.append(Group(key:"theme:"+key,members:members,category:key,eligible:true))
                themed.formUnion(members.map(\.id))
            }
        }
        let accepted = Set(eligible.map(\.id))
        for group in groups where !themed.contains(group.id) {
            assembled.append(Group(key:group.id,members:[group],category:nil,eligible:accepted.contains(group.id)))
        }
        assembled.sort { $0.mass > $1.mass }
        let map = Dictionary(uniqueKeysWithValues:assembled.map { ($0.key,$0) })
        let stamp = Int64(now.timeIntervalSince1970*1000)
        let previous = chipMasses ?? [:]
        let age = Double(stamp)-Double(chipsComputedAt ?? 0)
        let stable = !previous.isEmpty && age >= 0 && age < 86400000 && previous.allSatisfy { key,mass in
            guard let group = map[key],mass > 0 else { return false }
            return abs(group.mass-mass)/mass <= 0.30
        }
        var keys = assembled.filter(\.eligible).prefix(4).map(\.key)
        if stable {
            let stored = chips?.map(\.representative) ?? []
            keys = Set(stored) == Set(previous.keys) ? stored : previous.sortedByWeight.map(\.key)
        } else {
            chipMasses = Dictionary(uniqueKeysWithValues:keys.map { ($0,map[$0]!.mass) })
            chipsComputedAt = stamp
        }
        func name(_ topics:[String],representative:String?) -> String {
            let specific = topics.filter { FlowText.table.specificity($0) >= 0.5 }
            let choices = specific.isEmpty ? topics : specific
            var key = choices.first ?? ""
            if let representative {
                if choices.contains(representative) { key = representative }
                var best = 0
                for topic in choices {
                    let e = evidence?[topic]
                    let count = (e?.watchSignals ?? 0)+(e?.explicitSignals ?? 0)
                    if count > best { best = count; key = topic }
                }
            }
            let base = FlowText.base(key)
            return displayForms?[base]?.form ?? (base.contains(where:\.isUppercase) ? base : base.capitalized)
        }
        chips = keys.compactMap { key in
            guard let group = map[key] else { return nil }
            let parts:[FlowChip] = group.category == nil ? [] : group.members.flatMap(distinct).map { topics in
                FlowChip(representative:topics[0],label:name(topics,representative:nil),topics:topics,clusters:[topics[0]])
            }
            let terms = group.members.flatMap(\.topics)
            return FlowChip(representative:key,label:parts.first?.label ?? name(terms,representative:key),
                            topics:terms,category:group.category,parts:parts,clusters:group.members.map(\.id))
        }
    }
}

extension FlowProfile {
    func groups(discovery:Bool = false) -> [FlowGroup] {
        var scores:[String:Double] = [:]
        for (topic,score) in general.terms {
            let key = FlowText.base(topic)
            if score < 0.03 { continue }
            if discovery && (FlowText.table.specificity(key) < 0.65 || Self.queryNoise.contains(key) || key.allSatisfy(\.isNumber)) { continue }
            guard key.count >= 2,preferences?.blocked.contains(key) != true else { continue }
            scores[key] = max(scores[key,default:0],score)
        }
        let nodes = scores.sortedByWeight.map(\.key)
        guard !nodes.isEmpty else { return [] }
        var edges:[String:[String:Double]] = [:]
        func add(_ a:String,_ b:String,_ w:Double) {
            guard a != b,w >= 0.02,scores[a] != nil,scores[b] != nil else { return }
            edges[a,default:[:]][b,default:0] += w
            edges[b,default:[:]][a,default:0] += w
        }
        let memory = corpus ?? FlowCorpus()
        for (pair,w) in memory.affinities.sortedByWeight {
            let keys = pair.components(separatedBy:"|")
            if keys.count == 2 { add(keys[0],keys[1],w) }
        }
        for (pair,w) in memory.tagAffinities ?? [:] {
            let keys = pair.components(separatedBy:"|")
            if keys.count == 2 { add(keys[0],keys[1],w) }
        }
        var heads = [String:[String]]()
        for channel in memory.profiles.keys.sorted() {
            let terms = memory.profiles[channel,default:[:]].sortedByWeight.prefix(6)
            heads[channel] = terms.prefix(2).map { FlowText.base($0.key) }
            for (i,t) in terms.enumerated() {
                for u in terms.dropFirst(i+1) { add(FlowText.base(t.key),FlowText.base(u.key),min(t.value,u.value)*0.5) }
            }
        }
        for (a,links) in memory.coWatch {
            for (b,n) in links {
                for x in heads[a] ?? [] { for y in heads[b] ?? [] { add(x,y,Double(n)*0.3) } }
            }
        }
        for items in FlowText.table.categories.values {
            let keys = items.map(FlowText.table.key).filter { scores[$0] != nil }
            for (i,a) in keys.enumerated() { for b in keys.dropFirst(i+1) { add(a,b,0.3) } }
        }
        var labels = Dictionary(uniqueKeysWithValues:nodes.map { ($0,$0) })
        for _ in 0..<5 {
            var changed = false
            for node in nodes {
                let current = labels[node] ?? node
                var votes = [current:scores[node,default:0]*0.5]
                for k in edges[node,default:[:]].keys.sorted() {
                    votes[labels[k] ?? k,default:0] += edges[node]?[k] ?? 0
                }
                if let best = votes.sortedByWeight.first?.key,best != current { labels[node] = best; changed = true }
            }
            if !changed { break }
        }
        let clusters = Dictionary(grouping:nodes) { labels[$0] ?? $0 }
        return clusters.values.map { members in
            FlowGroup(id:members[0],topics:members,mass:members.reduce(0) { $0+scores[$1,default:0] })
        }.sorted { $0.mass == $1.mass ? $0.id < $1.id : $0.mass > $1.mass }
    }

    private static let queryNoise:Set<String> = ["prompt","prompts","prompting","use","used","using","guide","tutorial","tips","tricks","thing","things","stuff","way","ways","type","types","kind","level","sensei","guru","master","pro","official","studio","studios","media","network"]
    func queries(now:Date,depth:Int = 0,seed:Int,calendar:Calendar = .current) -> [String] {
        var rng = FlowRandom(seed)
        let major = groups(discovery:true)
        let limit = persona == .specialist ? 3 : 6
        let core = Set(major.prefix(3).map(\.id))
        let firstSeen = corpus?.evidence?.mapValues { now.timeIntervalSince1970-Double($0.firstSeenAt)/1000 } ?? [:]
        let lasting = major.contains { $0.topics.contains { (firstSeen[$0] ?? 0) >= 259200 } }
        func priority(_ g:FlowGroup) -> Double {
            if lasting && g.topics.allSatisfy({ (firstSeen[$0] ?? .infinity) < 259200 }) { return sqrt(g.mass) }
            let stale = rotations?[g.id].map { min(4,1+now.timeIntervalSince($0)/43200) } ?? 4
            return sqrt(g.mass)*stale
        }
        let ordered = major.sorted { a,b in
            if core.contains(a.id) != core.contains(b.id) { return core.contains(a.id) }
            return priority(a) == priority(b) ? a.id < b.id : priority(a) > priority(b)
        }
        let preferred = preferences?.preferred ?? []
        var tiers = Array(repeating:[String](),count:3)
        var fresh = [String]()
        for (i,g) in ordered.prefix(limit).enumerated() {
            let anchor = g.id
            let score = general.terms.filter { FlowText.base($0.key) == anchor }.values.max() ?? 0
            guard preferred.contains(anchor) || corpus?.evidence?[anchor]?.earns(anchor,mature:interactions > 50) == true || score >= (interactions > 50 ? 0.10 : 0.20) else { continue }
            if score >= 0.4 && fresh.count < 2 { fresh.append(anchor) }
            var query = anchor
            let members = Array(g.topics.dropFirst().filter { $0.split(separator:" ").count < 4 })
            if !members.isEmpty && (depth > 0 || !anchor.contains(" ")) {
                let branch = depth > 0 ? members[depth % members.count] :
                    members.first { $0.components(separatedBy:" ").contains(anchor) } ?? members[0]
                query = branch.components(separatedBy:" ").contains(anchor) ? branch : anchor+" "+branch
            }
            let confidence = (score >= 0.7 ? 0.9 : score >= 0.4 ? 0.75 : score >= 0.2 ? 0.55 : 0.35)
                - (i == 0 ? 0.0 : 0.05) - 0.02*Double(depth)
            tiers[confidence >= 0.7 ? 0 : confidence >= 0.4 ? 1 : 2].append(query)
        }
        // NeuroDiscovery builds trending candidates before deduplication and tier shuffling.
        let yearValue = calendar.component(.year,from:now)
        let year = String(yearValue)
        for (i,base) in fresh.enumerated() {
            let qualifier = i == 0 ? year : rng.freshness(year:yearValue)
            let tokens = Set(FlowText.table.words(base))
            let duplicate = tiers.flatMap{$0}.contains {
                FlowDiversity.overlap(tokens,Set(FlowText.table.words($0))) > 0.4
            }
            if !duplicate { tiers[1].append(base+" "+qualifier) }
        }
        let covered = Set(tiers.flatMap{$0}.flatMap { $0.components(separatedBy:" ") })
        let extra = preferred.subtracting(covered).subtracting(preferences?.blocked ?? []).sorted()
        tiers[1] += rng.shuffle(extra).prefix(3)
        let all = tiers.flatMap { rng.shuffle($0) }
        var candidates = FlowDiversity.rotate(all,recent:corpus?.recentQueries ?? []).map {
            FlowSpelling.surface($0,forms:corpus?.displayForms ?? [:])
        }
        if let staleQueries,!staleQueries.isEmpty {
            let fresh = candidates.filter { query in
                let key = FlowText.table.words(query).sorted().joined(separator:"|")
                guard let stamp = staleQueries[key] else { return true }
                return now.timeIntervalSince(stamp) >= 86400
            }
            if fresh.count >= 3 { candidates = fresh }
        }
        let cooldown = FlowCooldown(cooledSubjects,now:now)
        let awake = candidates.filter { cooldown.subject($0)?.limit != 0 }
        return awake.count >= 3 ? awake : candidates
    }
}

extension FlowText {
    func key(_ word:String) -> String {
        let term = word.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        return stem(term)
    }
}

struct FlowSeed:Codable,Sendable {
    enum Source:String,Codable,Sendable { case watch,like,save,feed,wantMore }
    let id,title,channel:String
    let source:Source
    let short:Bool
    let duration,fraction:Double
    let date:Date
    init(_ c:Clip,source:Source,fraction:Double,date:Date,seconds:Double? = nil) {
        id = c.id; title = c.title; channel = c.channelID; short = c.short
        self.source = source; self.fraction = fraction; self.date = date
        duration = seconds ?? c.length.split(separator:":").reduce(0.0) { $0*60+(Double($1) ?? 0) }
    }
    func weight(now:Date,shorts:Bool) -> Double {
        let days = floor(now.timeIntervalSince(date)/86400)
        let recency = date.timeIntervalSince1970 <= 0 ? 0.85 :
            days <= 1 ? 1 : days <= 7 ? 0.9 : days <= 30 ? 0.75 : days <= 90 ? 0.55 : 0.4
        let w:Double
        switch source {
        case .wantMore: w = 1.5
        case .like: w = 1.4
        case .save: w = shorts ? 1 : 0.6
        case .feed: w = shorts ? 0.7 : 0.15
        case .watch:
            if shorts { w = fraction >= 0.9 ? 1.2 : 0.8 }
            else if duration > 0 { w = 0.5*fraction+0.5*(1-exp(-duration*fraction/480)) }
            else { w = 1 }
        }
        return w*recency
    }
    func group(scores:[String:Double]) -> String {
        let words = FlowText.table.words(title)
        if let word = words.max(by:{scores[$0,default:0] < scores[$1,default:0]}),scores[word,default:0] >= 0.05 { return word }
        for word in words {
            if let name = FlowSeed.catalog[word] { return name }
        }
        return words.first ?? "misc"
    }
    private static let catalog:[String:String] = {
        var result:[String:String] = [:]
        for name in ["Gaming","Music","Technology","Entertainment","Education","Health & Fitness","Lifestyle","Creative","Science & Nature","News & Current Events"] {
            for t in FlowText.table.categories[name] ?? [] {
                let key = FlowText.table.key(t)
                if result[key] == nil { result[key] = "cat:"+name }
            }
        }
        return result
    }()
    static func select(_ all:[Self],limit:Int,shorts:Bool,now:Date,blocked:Set<String> = [],
                       cooled:Set<String> = [],scores:[String:Double] = [:]) -> [String] {
        let eligible = all.filter { seed in
            guard !seed.id.isEmpty,!blocked.contains(seed.channel),shorts || !seed.short else { return false }
            if seed.source != .watch { return true }
            if shorts { return seed.fraction >= 0.60 }
            return seed.fraction >= 0.70 || (seed.fraction >= 0.35 && seed.duration*seed.fraction >= 180)
        }
        let fresh = eligible.filter { !cooled.contains($0.id) }
        let pool = fresh.count >= (shorts ? limit : 1) ? fresh : eligible
        var best = [String:Double](), order = [Self]()
        for item in pool {
            if best[item.id] == nil { order.append(item) }
            best[item.id] = max(best[item.id,default:0],item.weight(now:now,shorts:shorts))
        }
        let sorted = order.sorted { best[$0.id,default:0] > best[$1.id,default:0] }
        var counts = [String:Int](), ids = [String]()
        for cap in 1...(shorts ? 1 : 2) {
            for item in sorted where !ids.contains(item.id) {
                if ids.count >= limit { return ids }
                let key = shorts ? (item.channel.isEmpty ? item.id : item.channel) : item.group(scores:scores)
                if counts[key,default:0] < cap { counts[key,default:0] += 1; ids.append(item.id) }
            }
        }
        return ids
    }
}

extension FlowProfile {
    mutating func seed(_ event:FlowAction,clip:Clip,date:Date) {
        guard Clip.valid(clip.id) else { return }
        let source:FlowSeed.Source
        var seconds:Double?
        switch event {
        case .like: source = .like
        case .save: source = .save
        case .watch(let fraction,let minutes):
            source = .watch
            if fraction > 0 { seconds = minutes*60/fraction }
        case .hide: seeds?.removeAll { $0.id == clip.id }; return
        default: return
        }
        let item = FlowSeed(clip,source:source,fraction:event.fraction,date:date,seconds:seconds)
        var items = seeds ?? []
        items.removeAll { $0.id == item.id && $0.source == item.source }
        seeds = [item] + items.prefix(199)
    }
}

struct FlowPlan:Sendable {
    var queries:[String] = []
    var novelty:[String:Double] = [:]
    var seed:String?
    var channel:String?
    var neighbour:String?

    init() {}
    init(_ state:FlowState,shorts:Bool,now:Date,depth:Int,random:Int,subscribed:Set<String>) {
        var profile = state.home
        if shorts && !state.shorts.general.terms.isEmpty {
            profile.general = state.shorts.general
            profile.interactions = state.shorts.interactions
        }
        queries = Array(profile.queries(now:now,depth:depth,seed:random).prefix(2))
        let seeds = shorts ? state.shorts : state.home
        let blocked = profile.preferences?.blockedChannels ?? []
        let items = seeds.seeds ?? []
        let saved = Set(items.filter { $0.source == .save }.map(\.id))
        let cooled = Set((seeds.seedTimes ?? [:]).filter { now.timeIntervalSince($0.value) < (saved.contains($0.key) ? 10800 : 21600) }.keys)
        seed = FlowSeed.select(items,limit:1,shorts:shorts,now:now,blocked:blocked,cooled:cooled,scores:profile.general.terms).first
        if seed == nil && items.isEmpty && blocked.isEmpty {
            seed = seeds.finished.first { Clip.valid($0) && !cooled.contains($0) }
        }
        func valid(_ c:String) -> Bool {
            c.hasPrefix("UC") && c.count == 24 && !blocked.contains(c) && !subscribed.contains(c)
                && c.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45 }
        }
        if !shorts {
            let memory = profile.channelScores.sortedByWeight.filter { $0.value > 0.5 && profile.corpus?.labels[$0.key] != nil && valid($0.key) }
            if !memory.isEmpty { channel = memory[depth % memory.count].key }
            if profile.interactions > 50,let key = profile.corpus?.lastStrong {
                neighbour = profile.corpus?.coWatch[key]?.sortedByWeight.first { valid($0.key) && $0.key != channel }?.key
            }
        }
    }
}

struct FlowResult:Sendable {
    var page:FlowPage
    var plan = FlowPlan()
    var shorts = false
    var depth = 0
}

extension FlowState {
    func assemble(_ candidates:[Clip],origins:[String:FlowLane],isShort:Bool,subscribed:Set<String>,
                  progress:[String:Double],session:FlowSession?,previous:[Clip],more:Bool,now:Date,
                  continuing:Set<String> = [],subjects:[String:Set<String>] = [:],
                  reserve:FlowShortPager? = nil,suppressed:Set<String> = [],
                  graph:[String:FlowGraphHit] = [:],calendar:Calendar = .current,
                  homeRanking:HomeRanking? = nil,
                  observe:((FlowLane,Clip,FlowFeatures)->Void)? = nil,
                  score:((String,Double)->Void)? = nil,
                  assembled:((FlowAssembly.Pools,[Clip],FlowPage)->Void)? = nil) -> FlowPage {
        let prior = Set(previous.map(\.id))
        // V2 finished also includes likes. A like alone is a seed, not proof of completion.
        let watched = Set(progress.filter { $0.value >= (isShort ? 0.9 : 0.85) }.keys)
        let input = candidates.filter { c in
            guard c.short == isShort,!watched.contains(c.id),(!more || !prior.contains(c.id)) else { return false }
            if isShort { return true }
            if continuing.contains(c.id) { return false }
            if c.live == true { return true }
            if !c.length.isEmpty && !c.length.contains(where:{ $0.isNumber && $0 != "0" }) { return false }
            if subscribed.contains(c.channelID) { return true }
            let age = c.published.map { now.timeIntervalSince($0) } ?? Double(Following.age(c.detail))
            return age == Double(Int.max) || (0...31536000).contains(age)
        }
        let valid = isShort ? input : FlowDiversity.gate(input,home.impressions,now:now)
        var pools:FlowAssembly.Pools = [:]
        for clip in valid {
            let fallback:FlowLane = subscribed.contains(clip.channelID) ? (isShort ? .subscriptions : .subs) :
                (isShort ? .explore : .discovery)
            pools[origins[clip.id] ?? fallback,default:[]].append(clip)
        }
        var weak:[Clip] = [], passed:[Clip] = []
        var keys = subjects
        var topics = [String:[String:Double]]()
        let rawSubscriptions = pools[.subs] ?? []
        let live = FlowLive(!isShort && home.preferences?.followRecent != false ? home.plays ?? [] : [])
        var scores = [String:Double]()
        for lane in isShort ? FlowLane.shorts : FlowLane.home {
            guard let raw = pools[lane] else { continue }
            // The upstream pager ranks titled subscription and discovery batches only.
            if isShort && (lane == .related || lane == .explore || raw.count < 2) { continue }
            let floor = !isShort && (lane == .related || lane == .neighbours || lane == .discovery)
            let ranked = home.rank(raw,watched:watched,subscribed:subscribed,date:now,calendar:calendar,shortVector:shorts.general,
                                      progress:progress,session:session,relevant:floor,homeRanking:homeRanking,inspect:{ c,f in
                                         observe?(lane,c,f)
                                         if !isShort {
                                             topics[c.id] = f.topics
                                             if let topic = f.dominant { keys[c.id,default:[]].insert("topic:"+topic) }
                                         }
                                     },trace:score)
            if (lane == .subs || lane == .discovery) && !isShort && live.weighted.count >= 40 {
                pools[lane] = ranked.filter { c in
                    guard let score = live.strength(c) else { return true }
                    scores[c.id] = score
                    if score < 0.3 { passed.append(c); return false }
                    if score < 0.5 { weak.append(c); return false }
                    return true
                }
            } else { pools[lane] = ranked }
        }
        if isShort {
            let seen = Set(home.shortSeen.filter { now.timeIntervalSince($0.value) < 604800 }.keys)
            var pager = more ? reserve ?? FlowShortPager() : FlowShortPager()
            if more {
                pager.used.formUnion(prior)
                if reserve == nil { pager.recent = Array(previous.map(\.channelID).filter { !$0.isEmpty }.suffix(2)) }
            }
            for (lane,list) in pools { pager.offer(list,lane:lane) }
            var page = pager.take(subs:!subscribed.isEmpty,cold:shorts.interactions < 10,
                                  watched:watched,seen:seen) { clip in
                if suppressed.contains(clip.id) || home.excludes(clip,now:now) { return false }
                guard let prefs = home.preferences else { return true }
                if prefs.blockedChannels.contains(clip.channelID) { return false }
                if prefs.blocked.isEmpty { return true }
                let features = FlowFeatures(clip,corpus:home.corpus ?? FlowCorpus())
                return prefs.blocked.isDisjoint(with:features.topics.keys.map(FlowText.base))
            }
            page.reserve = pager
            return page
        }
        if !scores.isEmpty {
            let sorted = scores.filter { $0.value >= 0.3 }.sortedByWeight
            var nearest = [String:Double]()
            for (i,e) in sorted.enumerated() { nearest[e.key] = Double(i)/Double(sorted.count) }
            for lane in [FlowLane.subs,.discovery] {
                let items = pools[lane] ?? []
                guard items.count > 1 else { continue }
                let n = Double(items.count)
                pools[lane] = items.enumerated().map { index,clip in
                    (clip,Double(index)/n+(nearest[clip.id] ?? 0.5))
                }.sorted { $0.1 < $1.1 }.map(\.0)
            }
        }
        let mix = home.corpus?.lanes ?? FlowYield()
        let cap:Int
        switch home.persona {
        case .deepDiver,.scholar,.binger,.audiophile: cap = 0
        case .skimmer: cap = 1500
        default: cap = 3600
        }
        let affinity = Set((home.corpus?.affinities ?? [:]).filter { $0.value > 0 }.keys).union(home.preferences?.preferred ?? [])
        let share = FlowInterestShare(home.groups())
        for lane in [FlowLane.related,.discovery,.memory,.neighbours] {
            guard let items = pools[lane] else { continue }
            let ordered = lane == .related ? FlowGraphHit.boost(items,graph) : items
            var ranked = FlowAssembly.demote(ordered,cap:cap,affinity:affinity)
            if lane == .memory || lane == .neighbours {
                var seen = Set<String>()
                ranked = Array(ranked.filter { seen.insert($0.channelID).inserted }.prefix(lane == .memory ? 6 : 4))
            } else {
                ranked = share.interleave(ranked,topics:topics)
                let limit = mix.limit(lane,lane == .related ? 12 : 15)
                ranked = lane == .related ? Array(ranked.prefix(limit)) : FlowInterestShare.spread(ranked,subjects:subjects,limit:limit)
            }
            pools[lane] = ranked
        }
        var channels = Set<String>()
        // Fresh uploads bypass rank's diversity pass. Reapply explicit exclusions and live tiers.
        let fresh = rawSubscriptions.filter { clip in
            guard topics[clip.id] != nil,scores[clip.id,default:1] >= 0.5 else { return false }
            let age = clip.published.map { now.timeIntervalSince($0) } ?? Double(Following.age(clip.detail))
            return (0...259200).contains(age) && (home.impressions[clip.id]?.count ?? 0) < 3
        }.sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
        let freshSlots = subscribed.count >= 120 ? 5 : subscribed.count >= 40 ? 4 : subscribed.count >= 5 ? 3 : 2
        let distinct = fresh.filter { channels.insert($0.channelID.isEmpty ? $0.id : $0.channelID).inserted }
        func shown(_ clip:Clip) -> Bool {
            guard let last = home.impressions[clip.id] else { return false }
            return now.timeIntervalSince(last.date) < (last.count >= 2 ? 216000 : 21600)
        }
        let cooldown = FlowCooldown(home.cooledSubjects,now:now)
        let unseen = distinct.filter { !shown($0) && cooldown.subject($0.title)?.limit != 0 }.prefix(freshSlots)
        let seen = distinct.filter(shown).prefix(freshSlots)
        let taken = Set((unseen + seen).map(\.id))
        let subs = pools[.subs,default:[]].filter { !taken.contains($0.id) }.prefix(mix.limit(.subs,15))
        pools[.subs] = Array(unseen.dropFirst(2)) + Array(subs.prefix(3)) + Array(seen) + Array(subs.dropFirst(3))
        let pins = unseen.prefix(2)
        func nearer(_ a:Clip,_ b:Clip) -> Bool { scores[a.id,default:0] > scores[b.id,default:0] }
        var page = FlowAssembly.home(pools,subs:!subscribed.isEmpty,count:home.interactions,yield:mix,
            pins:Array(pins),onScreen:prior,weak:weak.sorted(by:nearer),passed:passed.sorted(by:nearer),cooldown:cooldown)
        // Public catalog results do not come from a learned query. Keep them
        // available if all discovery lanes were empty or below the relevance floor.
        if page.clips.isEmpty {
            let catalog = valid.filter { origins[$0.id] == nil && !subscribed.contains($0.channelID) }
            if !catalog.isEmpty {
                pools[.discovery] = home.rank(catalog,watched:watched,subscribed:subscribed,date:now,
                     calendar:calendar,shortVector:shorts.general,progress:progress,session:session,homeRanking:homeRanking)
                page = FlowAssembly.home(pools,subs:!subscribed.isEmpty,count:home.interactions,yield:mix,onScreen:prior,cooldown:cooldown)
            }
        }
        assembled?(pools,Array(pins),page)
        let laidOut = FlowAssembly.rhythm(page,subscribed:subscribed,keep:pins.count,first:!more)
        let tail = more ? Array(previous.suffix(10)) : []
        let recent:[Set<String>] = tail.suffix(2).map { c in
            guard let t = FlowFeatures(c,corpus:home.corpus ?? FlowCorpus()).dominant else { return [] }
            return ["topic:"+t]
        }
        page.clips = FlowAssembly.space(laidOut,keys:keys,gap:10,channels:tail.map(\.channelID),subjects:recent,exempt:pins.count)
        return page
    }

    mutating func remember(_ plan:FlowPlan,shorts isShort:Bool,now:Date) {
        if !plan.novelty.isEmpty {
            var stale = (home.staleQueries ?? [:]).filter { now.timeIntervalSince($0.value) <= 86400 }
            for (query,ratio) in plan.novelty {
                let key = FlowText.table.words(query).sorted().joined(separator:"|")
                if !key.isEmpty { stale[key] = ratio < 0.4 ? now : nil }
            }
            home.staleQueries = stale.strongest(40)
        }
        if !plan.queries.isEmpty {
            if home.corpus == nil { home.corpus = FlowCorpus() }
            var recent = home.corpus?.recentQueries ?? []
            var rotation = home.rotations ?? [:]
            for q in plan.queries {
                let tokens = FlowText.table.words(q)
                if !tokens.isEmpty { recent.insert(Set(tokens),at:0) }
                if let first = tokens.first { rotation[first] = now }
            }
            home.corpus?.recentQueries = Array(recent.prefix(20))
            home.rotations = rotation.strongest(300)
        }
        if let seed = plan.seed {
            var times = (isShort ? shorts.seedTimes : home.seedTimes) ?? [:]
            times[seed] = now
            if isShort { shorts.seedTimes = times.strongest(100) } else { home.seedTimes = times.strongest(100) }
        }
    }
}
