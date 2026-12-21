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
import Observation

// FlowNeuro by the Flow Android Client: https://github.com/Flow-Tube/Flow.
// This Swift implementation uses Tuba's own candidate sources and profile store.
struct FlowFeatures:Sendable {
    var topics:[String:Double] = [:]
    let traits:[Double]
    let live:Double
    private static let noise = Set("the and you your are for from this that with how what why when who was has about into part full free episode official shorts short video videos youtube like subscribe channel watch new more link https www com".split(separator:" ").map(String.init))

    var formats = Set<String>()
    var language:String?
    var documentTerms:Set<String> = []
    static func terms(_ input:String) -> [String] {
        let lower = input.lowercased()
        if lower.utf8.allSatisfy({ $0 < 128 }) {
            return lower.utf8.split { !(97...122).contains($0) && !(48...57).contains($0) }.compactMap { bytes in
                guard (3...36).contains(bytes.count),bytes.contains(where:{ $0 >= 97 }) else { return nil }
                let word = String(decoding:bytes,as:UTF8.self)
                return noise.contains(word) ? nil : word
            }
        }
        return lower.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter {
            (3...36).contains($0.count) && !noise.contains($0) && !$0.allSatisfy(\.isNumber)
        }
    }
    init(_ clip:Clip,description:String = "",tags:[String] = [],corpus:FlowCorpus = FlowCorpus()) {
        let table = FlowText.table
        let pieces = table.pieces(clip.title)
        for term in pieces { if let key = FlowText.formatMap[term] { formats.insert(key) } }
        for raw in tags.prefix(15) {
            for term in table.segments(raw) { if let key = FlowText.formatMap[term] { formats.insert(key) } }
        }
        let detected = table.detect(clip.title)
        let parts = table.chunks(clip.title,profile:corpus.languageProfile ?? "en",detected:detected ?? "",pieces:pieces)
        let title = parts.flatMap{$0}
        let owner = table.words(clip.channel).filter { table.channels.contains($0) }
        let lines = description.split(separator:"\n").map { $0.trimmingCharacters(in:.whitespaces).lowercased() }
        language = lines.first(where:{ !$0.isEmpty }).map { table.detect(clip.title+"\n"+$0) } ?? detected
        let clean = lines.filter { line in
            line.count > 15 && !line.contains("http") && !line.hasPrefix("#") && !table.sponsor.contains(where:line.contains)
        }.prefix(5).joined(separator:" ")
        let words = Array(table.words(clean).prefix(15))
        let tagLists = tags.prefix(15).filter { $0.count <= 40 && !table.spam.contains($0.lowercased()) }.map(table.words)
        let confirmed = Set(tagLists.filter { (2...3).contains($0.count) }.map { $0.joined(separator:" ") })
        let context = Set(title + words + owner + tagLists.flatMap{$0})
        var weighted:[String:Double] = [:]
        func add(_ key:String,_ weight:Double) {
            guard !table.never.contains(key),!table.noise.contains(key) else { return }
            weighted[key,default:0] += corpus.weight(key,weight)
        }
        for key in Set(owner) { add(key,0.6) }
        documentTerms.formUnion(title)
        for part in parts {
            var covered = Set<Int>()
            for start in part.indices {
                for length in [3,2] where start+length <= part.count {
                    let range = start..<(start+length)
                    let key = part[range].joined(separator:" ")
                    guard Set(part[range]).count == length else { continue }
                    documentTerms.insert(key)
                    if confirmed.contains(key) || table.phrases.contains(key) || corpus.phrase(key) {
                        weighted[key] = corpus.weight(key,1.2)
                        covered.formUnion(range)
                    }
                }
            }
            for i in part.indices where !covered.contains(i) { add(table.resolve(part[i],context:context),0.5) }
        }
        for word in words { add(table.resolve(word,context:context),0.2) }
        let verified = Set(title + words)
        for list in tagLists {
            let weight = verified.isDisjoint(with:list) ? 0.10 : 0.65
            let phrase = (2...3).contains(list.count)
            if phrase { add(list.joined(separator:" "),weight) }
            for word in list { add(table.resolve(word,context:context),phrase ? weight/2 : weight) }
        }
        if let profile = corpus.profiles[clip.channelID],profile.count >= 3 {
            for (key,w) in profile where weighted[key] == nil { weighted[key] = 0.3*w }
        }
        documentTerms.formUnion(weighted.keys)
        let magnitude = sqrt(weighted.values.reduce(0){$0+$1*$1})
        topics = magnitude > 0 ? weighted.mapValues { $0/magnitude } : [:]
        let seconds = clip.length.split(separator:":").reduce(0.0) { $0*60+(Double($1) ?? 0) }
        live = clip.live == true || clip.length.uppercased() == "LIVE" ? 1 : 0
        let duration = seconds > 0 ? seconds : (live > 0 ? 3600 : 300)
        let lower = clip.title.lowercased()
        let fast = table.fast.filter { lower.contains($0) }.count
        let slow = table.slow.filter { lower.contains($0) }.count
        var pace = clip.short ? 0.85 : 0.5
        if fast > slow { pace = min(0.95,0.6 + Double(fast)/10) }
        if slow > fast { pace = max(0.05,0.4 - Double(slow)/10) }
        let lengths = clip.title.split(whereSeparator:\.isWhitespace).map { $0.utf16.count }.filter { $0 > 1 }
        let mean = lengths.isEmpty ? 4.0 : Double(lengths.reduce(0,+))/Double(lengths.count)
        let chapters = !description.isEmpty && description.matches(of:/\d{1,2}:\d{2}/).count >= 3
        let complexity = min(0.4,Double(clip.title.utf16.count)/80) + min(0.4,mean/8) + (chapters ? 0.2 : 0)
        traits = [min(1,log1p(duration)/log1p(7200.0)),pace,complexity]
    }

    var primary:String? {
        var best:(key:String,value:Double)?
        for (word,weight) in topics where !word.hasPrefix("@") && !word.contains(" ") {
            if let best, weight < best.value || (weight == best.value && word >= best.key) { continue }
            best = (word,weight)
        }
        return best?.key
    }

    var dominant:String? {
        topics.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }
}

struct FlowWeights:Codable,Sendable {
    var terms:[String:Double] = [:]
    var traits = [0.5,0.5,0.5]
    var liveAffinity:Double?

    var norm:Double { sqrt(terms.values.reduce(0) { $0 + $1 * $1 }) }

    func mixed(with recent:FlowWeights) -> FlowWeights {
        let a = norm, b = recent.norm
        guard b > 0 else { return self }
        var mix = self
        if a > 0 { mix.terms = terms.mapValues { 0.75 * $0 / a } }
        for (key,value) in recent.terms { mix.terms[key,default:0] += 0.25 * value / b }
        return mix
    }

    // Represent the accumulated evidence for each topic on a logarithmic
    // scale before applying the half-life and returning to the unit interval.
    mutating func update(_ features:FlowFeatures,event:FlowAction,amount:Double,rate:Double,
                         capacity:Int,shortTerm:Bool = false,strong:Bool = false,protected:Set<String> = [],phraseFirst:Bool = true) {
        let saturation = shortTerm ? 3.0 : 30.0
        let halfLife = shortTerm ? 25.0 : 600.0
        if event == .hide { updateShort(features,rate:rate,prune:0.005); return }
        if amount > 0 {
            let retention = exp2(-amount/halfLife)
            let phrases = features.topics.filter { $0.key.contains(" ") }
            var evidence = terms.mapValues { -log1p(-min($0,0.999999)) * retention }
            for (key,value) in features.topics {
                let covered = phraseFirst && phrases.contains { $0.value >= value && $0.key.split(separator:" ").contains(Substring(key)) }
                evidence[key,default:0] += value * amount / saturation * (covered ? 0.5 : 1)
            }
            terms = evidence.mapValues { -expm1(-$0) }.filter { $0.value >= 0.005 || features.topics[$0.key] != nil }
            for (phrase,score) in terms where phrase.contains(" ") {
                for word in FlowText.base(phrase).split(separator:" ").map(String.init) where !protected.contains(word) && score > terms[word,default:0] * 10 {
                    terms.removeValue(forKey:word)
                }
            }
            if strong {
                for (word,_) in features.topics.sorted(by:{ $0.value > $1.value }).prefix(3) {
                    terms[word] = max(0.05,terms[word] ?? 0)
                }
            }
            for i in traits.indices {
                let distance = features.traits[i] - traits[i]
                traits[i] = min(1,max(0,traits[i] + distance * rate * pow(1 - traits[i],2)))
            }
            let live = liveAffinity ?? 0
            liveAffinity = min(1,max(0,live + (features.live - live) * rate * pow(1-live,2)))
        } else {
            for (word,value) in features.topics {
                guard let previous = terms[word] else { continue }
                let updated:Double
                if event == .skip {
                    updated = 1 - (1 - previous) * exp(-0.3 * amount * value / saturation)
                } else {
                    updated = previous + rate * max(0.3,pow(previous,2.5))
                }
                terms[word] = updated < 0.005 ? nil : updated
            }
        }
        if terms.count > capacity {
            let keys = Set(terms.sortedByWeight.prefix(capacity).map(\.key))
            terms = terms.filter { keys.contains($0.key) || protected.contains(FlowText.base($0.key)) }
        }
    }

    mutating func updateShort(_ features:FlowFeatures,rate:Double,prune:Double = 0.03) {
        for (word,w) in terms where features.topics[word] == nil {
            let tier = w >= 0.3 ? 0.998 : (w >= 0.1 ? 0.993 : 0.97)
            let next = w * (rate > 0 ? tier : 1)
            terms[word] = next < prune ? nil : next
        }
        for (word,target) in features.topics {
            let old = terms[word] ?? 0
            let gain = (target - old) * pow(1 - old,2) * (0.5 + min(0.5,old * 2.5))
            terms[word] = min(1,max(0,old + rate * (rate > 0 ? gain : max(0.3,pow(old,2.5)))))
        }
        if rate < 0,(terms.values.max() ?? 0) > terms.values.reduce(0,+)*0.6 {
            terms = terms.mapValues { $0 > 0.5 ? 0.5+($0-0.5)*0.7 : $0 }
        }
        let previousLive = liveAffinity ?? 0
        let liveGain = rate > 0 ? (features.live-previousLive)*pow(1-previousLive,2) : max(0.1,previousLive*0.3)
        liveAffinity = min(1,max(0,previousLive+liveGain*rate))
        for i in traits.indices {
            let gain = rate > 0 ? (features.traits[i]-traits[i]) * pow(1-traits[i],2) : max(0.1,traits[i]*0.3)
            traits[i] = min(1,max(0,traits[i] + gain * rate))
        }
    }

    func match(_ features:FlowFeatures) -> Double {
        match(features,weightNorm:norm,featureNorm:sqrt(features.topics.values.reduce(0) { $0 + $1 * $1 }))
    }

    fileprivate func match(_ features:FlowFeatures,weightNorm:Double,featureNorm:Double) -> Double {
        let traitsScore = zip(traits,features.traits).reduce(0.0) { $0 + (1 - abs($1.0 - $1.1)) * 0.1 }
        guard weightNorm > 0,featureNorm > 0 else { return 0.3 * traitsScore }
        var dot = 0.0
        for (key,value) in features.topics { dot += value * (terms[key] ?? 0) }
        return dot > 0 ? dot / max(1e-12,weightNorm * featureNorm) * 0.7 + traitsScore : 0.3 * traitsScore
    }
}

enum FlowAction:Equatable,Sendable {
    case open, like, hide, search, skip, save
    case watch(Double,Double) // fraction, played minutes

    var weight:Double {
        switch self {
        case .open: 0.03
        case .search: 0.05
        case .like: 0.30
        case .save: 0.22
        case .hide: -0.40
        case .skip: -0.15
        case let .watch(fraction,minutes): 0.15 * fraction + 0.08 * log1p(minutes) / log(61.0)
        }
    }
    var shortWeight:Double {
        switch self {
        case .open: 0.08
        case .search: 0
        case .like: 0.20
        case .save: 0.15
        case .hide: -0.30
        case .skip: -0.12
        case let .watch(fraction,_): 0.10 * fraction
        }
    }
    var fraction:Double {
        if case let .watch(fraction,_) = self { return fraction }
        return 0
    }
}

struct FlowImpression:Codable,Sendable {
    var date:Date
    var count:Int
    func countsAgain(at now:Date) -> Bool { now.timeIntervalSince(date) >= 1800 }
    func penalty(at now:Date,watched:Bool,pool:Int) -> Double {
        let hours = max(0,now.timeIntervalSince(date) / 3600)
        let decay = Int(Double(count) * exp(-0.1 * hours))
        let recent = decay >= 5 ? 0.05 : decay >= 3 ? 0.30 : decay >= 1 ? 0.85 : 1
        let ignored = watched || hours > 48 ? 1 : (count >= 5 ? 0.1 : count >= 3 ? 0.3 : 1)
        let factors:[Double] = [0.05,0.15,0.35,0.6,0.8,0.92,1]
        let index = [2.0,8,24,72,168,336].firstIndex { hours < $0 } ?? 6
        let penalty = factors[index] * (count >= 5 ? 0.7 : count >= 3 ? 0.85 : 1)
        let scarcity = pool < 10 ? 0.4 : pool < 25 ? 0.7 : 1
        return ignored * recent * (1 - scarcity * (1 - penalty))
    }
}

struct FlowSession:Sendable {
    let start:Date
    var count = 0
    var recentTopics:[String] = []

    func isCurrent(at date:Date) -> Bool {
        date.timeIntervalSince(start) <= 7200
    }

    mutating func learn(_ features:FlowFeatures) {
        count += 1
        guard let primary = features.dominant else { return }
        recentTopics.append(primary)
        if recentTopics.count > 30 { recentTopics.removeFirst() }
    }

    func multiplier(for topic:String?,fit:Double) -> Double {
        let repeats = recentTopics.lazy.filter { $0 == topic }.count
        let fatigue = max(0.15,exp(-0.16 * Double(repeats)))
        return min(1.3,fatigue * (count > 20 ? 1 + 0.15 * (1-fit) : 1))
    }
}

enum FlowPersona:String,Codable,Sendable {
    case initiate = "Initiate"
    case audiophile = "Audiophile"
    case livewire = "Livewire"
    case nightOwl = "Night Owl"
    case binger = "Binger"
    case scholar = "Scholar"
    case deepDiver = "Deep Diver"
    case skimmer = "Skimmer"
    case specialist = "Specialist"
    case explorer = "Explorer"

    var title:String { "The \(rawValue)" }

    var symbol:String {
        switch self {
        case .initiate: "sparkles"
        case .audiophile: "headphones"
        case .livewire: "dot.radiowaves.left.and.right"
        case .nightOwl: "moon.stars"
        case .binger: "play.rectangle.on.rectangle"
        case .scholar: "book"
        case .deepDiver: "water.waves"
        case .skimmer: "bolt"
        case .specialist: "scope"
        case .explorer: "safari"
        }
    }

    var summary:String {
        switch self {
        case .initiate: "Your profile is still forming."
        case .audiophile: "Music makes up a large share of your interests."
        case .livewire: "Live broadcasts are a big part of what you watch."
        case .nightOwl: "Your late-night interests are much stronger than your morning ones."
        case .binger: "You watch often and gravitate toward fast-paced videos."
        case .scholar: "You gravitate toward more complex videos."
        case .deepDiver: "You prefer longer videos and in-depth topics."
        case .skimmer: "You prefer short, fast-paced videos."
        case .specialist: "A few interests stand out above the rest."
        case .explorer: "You spread your attention across many interests."
        }
    }
}

struct FlowProfile:Codable,Sendable {
    var progress:[String:Double]?
    var rotations:[String:Date]?
    var seeds:[FlowSeed]?
    var seedTimes:[String:Date]?
    var plays:[FlowPlay]?
    var corpus:FlowCorpus?
    var preferences:FlowPreferences?
    var general = FlowWeights()
    var recent = FlowWeights()
    var times = Array(repeating:FlowWeights(),count:8)
    var timeCounts = Array(repeating:0,count:8)
    var interactions = 0
    var skips = 0
    var finished:[String] = []
    var channelScores:[String:Double] = [:]
    var impressions:[String:FlowImpression] = [:]
    var shortSeen:[String:Date] = [:]
    var lastPersona:FlowPersona?
    var personaStability:Int?
    var interests:[String] {
        general.terms.sortedByWeight.lazy.filter { learned($0.key) }.prefix(12).map(\.key)
    }
    func learned(_ key:String) -> Bool {
        let base = FlowText.base(key)
        return general.terms[key,default:0] >= 0.03 && preferences?.preferred.contains(base) != true &&
            preferences?.blocked.contains(base) != true && FlowText.table.specificity(key) >= 0.3
    }
    func evidence(_ key:String) -> Int {
        guard let e = corpus?.evidence?[key] else { return 0 }
        return min(1_000_000_000,max(0,e.watchSignals)) + min(1_000_000_000,max(0,e.explicitSignals))
    }
    func tasteGroups() -> [FlowGroup] {
        var filtered = self
        filtered.general.terms = general.terms.filter { $0.value >= 0.03 }
        return Array(filtered.groups().compactMap { group -> FlowGroup? in
            let members = group.topics.filter(learned)
            guard !members.isEmpty else { return nil }
            return FlowGroup(id:group.id,topics:members,mass:group.mass)
        }.prefix(8))
    }
    private static let music = Set(["music","song","lyrics","remix","lofi","playlist","official audio"])

    var persona:FlowPersona {
        guard interactions >= 15 else { return .initiate }
        if let lastPersona,(personaStability ?? 0) < 3 { return lastPersona }
        var total = 0.0, music = 0.0, top = 0.0
        for (word,weight) in general.terms {
            total += weight
            top = max(top,weight)
            if Self.music.contains(word) || word.contains("feat") { music += weight }
        }
        if music > 0.4 * total { return .audiophile }
        if (general.liveAffinity ?? 0) > 0.6 { return .livewire }
        let night = times[3].terms.values.reduce(0,+) + times[7].terms.values.reduce(0,+)
        let morning = times[0].terms.values.reduce(0,+) + times[4].terms.values.reduce(0,+)
        if night > 5 && night > 1.5 * morning { return .nightOwl }
        if interactions > 500 && general.traits[1] > 0.65 { return .binger }
        if general.traits[2] > 0.75 { return .scholar }
        if general.traits[0] > 0.70 { return .deepDiver }
        if general.traits[0] < 0.35 && general.traits[1] > 0.60 { return .skimmer }
        guard top > 0 else { return .specialist }
        let breadth = general.terms.values.lazy.filter { $0 >= 0.25 * top }.prefix(5).count
        return breadth < 5 ? .specialist : .explorer
    }
    static func slot(_ date:Date,calendar:Calendar = .current) -> Int {
        let day = calendar.component(.weekday,from:date)
        return (day == 1 || day == 7 ? 4 : 0) + (calendar.component(.hour,from:date) / 6 + 3) % 4
    }
    static func damping(_ count:Int) -> Double { max(0.25,1 / (1 + log1p(Double(count)/50))) }
    func contextWeight(_ slot:Int) -> Double { 0.4 * min(1,Double(timeCounts[slot])/30) }

    mutating func learn(_ event:FlowAction,clip:Clip,features:FlowFeatures,date:Date,calendar:Calendar = .current) {
        if corpus == nil { corpus = FlowCorpus() }
        let priorEvidence = corpus?.evidence
        corpus?.learn(clip,features,event,at:date)
        if event != .search {
            let current = persona
            personaStability = current == lastPersona ? min(10,(personaStability ?? 0) + 1) : 1
            lastPersona = current
        }
        let i = Self.slot(date,calendar:calendar)
        var base = event.weight * (clip.short ? 0.01 : 1)
        if event == .open, let impression = impressions[clip.id] {
            let t = date.timeIntervalSince(impression.date)
            base *= t < 5 ? 1.5 : t < 30 ? 1 : t < 120 ? 0.8 : 0.6
        }
        let amount = base / 0.15
        let rate = base > 0 && event != .search ? base * Self.damping(interactions) : base
        let strong = !clip.short && (event == .like || event == .save || event.fraction >= 0.4 || event == .search)
        let picks = preferences?.preferred ?? []
        general.update(features,event:event,amount:amount,rate:rate,capacity:300,strong:strong,protected:picks)
        if !clip.short && rate > 0 && event != .search {
            for (key,share) in features.topics.sortedByWeight.prefix(5) {
                let topic = FlowText.base(key)
                guard let e = priorEvidence?[topic],e.videoIds.count >= 3,
                      preferences?.blocked.contains(topic) != true else { continue }
                let floor = -expm1(-e.positiveScore*share*0.5/30)
                if floor >= 0.03 { general.terms[key] = max(floor,general.terms[key,default:0]) }
            }
        }
        recent.update(features,event:event,amount:amount,rate:rate,capacity:60,shortTerm:true,protected:picks)
        guard event != .search else { return }
        times[i].update(features,event:event,amount:amount,rate:rate,capacity:100,protected:picks)
        if !clip.short && rate > 0 { timeCounts[i] += 1 }
        if !clip.channelID.isEmpty {
            let prior = channelScores[clip.channelID] ?? 0.5
            channelScores[clip.channelID] = event == .hide ? max(0.01,prior / 2) : prior * 0.95 + (rate > 0 ? 0.05 : 0)
            if channelScores.count > 500 {
                let sorted = channelScores.sorted { $0.value < $1.value }
                let keep = Set((Array(sorted.prefix(50)) + Array(sorted.suffix(200))).map(\.key))
                channelScores = channelScores.filter { keep.contains($0.key) }
            }
        }
        interactions += 1
        if rate > 0 { skips = 0 }
        if !clip.short && event == .skip { skips = min(30,skips + 1) }
        if event.fraction > 0 {
            var fractions = progress ?? [:]
            fractions[clip.id] = max(event.fraction,fractions[clip.id,default:0])
            if fractions.count > 3000 { fractions = fractions.strongest(2500) }
            progress = fractions
        }
        if !clip.short && (event.fraction > 0.85 || event == .like) {
            finished.removeAll { $0 == clip.id }
            finished.insert(clip.id,at:0)
            if finished.count > 500 { finished.removeLast() }
        }
        if clip.short && (event == .skip || event.fraction > 0) {
            shortSeen[clip.id] = date
            if shortSeen.count > 3000 { shortSeen = shortSeen.filter { date.timeIntervalSince($0.value) < 604800 } }
        }
    }

    static func penalty(_ fraction:Double,music:Bool) -> Double {
        if music && fraction > 0.50 { return 1 }
        return fraction > 0.85 ? 0.02 : fraction > 0.50 ? 0.30 : fraction > 0.15 ? 0.70 : 1
    }
    func rank(_ clips:[Clip],watched:Set<String>,subscribed:Set<String>,date:Date = Date(),calendar:Calendar = .current,
              shortVector:FlowWeights = FlowWeights(),progress:[String:Double] = [:],session:FlowSession? = nil,
              subject:(String,String)->Void = { _,_ in },trace:((String,Double)->Void)? = nil) -> [Clip] {
        let bucket = Self.slot(date,calendar:calendar)
        let context = times[bucket]
        let contextWeight = contextWeight(bucket)
        let taste = general.mixed(with:recent)
        let tasteNorm = taste.norm
        let contextNorm = context.norm
        let shortsNorm = shortVector.norm
        let currentSession = session.flatMap { $0.isCurrent(at:date) ? $0 : nil }
        var seen = Set<String>()
        var scored:[(clip:Clip,score:Double,topic:String?,index:Int,age:Double)] = []
        func ramp(_ value:Double) -> Double { min(1,max(0,value)) }
        for (index,clip) in clips.enumerated() where seen.insert(clip.id).inserted {
            guard preferences?.blockedChannels.contains(clip.channelID) != true else { continue }
            let features = FlowFeatures(clip,corpus:corpus ?? FlowCorpus())
            if let prefs = preferences, !prefs.blocked.isDisjoint(with:features.topics.keys.map(FlowText.base)) { continue }
            if let topic = features.dominant { subject(clip.id,topic) }
            let norm = sqrt(features.topics.values.reduce(0) { $0 + $1 * $1 })
            var fit = taste.match(features,weightNorm:tasteNorm,featureNorm:norm)
            if clip.short && !shortVector.terms.isEmpty {
                fit = 0.4 * fit + 0.6 * shortVector.match(features,weightNorm:shortsNorm,featureNorm:norm)
            }
            let time = context.match(features,weightNorm:contextNorm,featureNorm:norm)
            let age = clip.published.map { date.timeIntervalSince($0) } ?? Double(Following.age(clip.detail))
            let x = ramp((fit - 0.08) / 0.1)
            let explore = (1 - fit) * (interactions < 30 ? 1 : x*x*(3 - 2*x))
            var score = fit * (0.8 - contextWeight) + time * contextWeight + 0.2 * explore
            if let corpus,!corpus.affinities.isEmpty {
                let keys = Set(features.topics.keys.map(FlowText.base)).sorted()
                var affinity = 0.0
                for (i,a) in keys.enumerated() {
                    for b in keys.dropFirst(i+1) { affinity += corpus.affinities[a+"|"+b,default:0]*0.05 }
                }
                score += min(0.15,affinity)
            }
            let sub = subscribed.contains(clip.channelID)
            let preferred = preferences?.preferred.isDisjoint(with:features.topics.keys) == false
            let formats = corpus?.formats ?? [:]
            score += 0.04 * (features.formats.compactMap { formats[$0] }.max() ?? 0)
            if sub {
                let multiplier = age < 86400 ? 2.0 : age < 259200 ? 1.5 : age < 1209600 ? 1.2 : 1
                score += min(0.3,(clip.short ? 0.225 : 0.15) * multiplier)
            }
            if let channel = channelScores[clip.channelID] {
                score += 0.05 + 0.95 / (1 + exp(-8 * (channel - 0.35))) - 0.7801
            }
            score += 0.1 * ramp((explore - 0.4)/0.4) * ramp((time - 0.3)/0.4)
            if let views = clip.views,views > 0 {
                if interactions < 30 { score += log10(1+Double(views))*0.005 }
                if views >= 1000,let likes = clip.likes,likes > 0 {
                    let rate = Double(likes)/Double(views)
                    let floor = interactions < 30 ? 0.02 : 0.01
                    if views > (interactions < 30 ? 10000 : 50000),age >= 86400,rate < floor {
                        score *= 0.2+0.8*rate/floor
                    } else { score *= 1+min(rate,0.05) }
                }
            }
            let ageFactor = Self.ageFactor(age,live:clip.live == true)
            score *= (sub || (clip.views ?? 0) >= 5_000_000) ? (1 + ageFactor) / 2 : ageFactor
            if !sub && !preferred { score *= corpus?.categoryFactor(clip.category) ?? 1 }
            score += 0.1 * ramp((fit - 0.5)/0.3) * ramp((abs(general.traits[2] - features.traits[2]) - 0.2)/0.3)
            let fraction = progress[clip.id] ?? (watched.contains(clip.id) ? 0.2 : 0)
            if let currentSession {
                score *= currentSession.multiplier(for:features.dominant,fit:fit)
            }
            if preferred && interactions < 50 { score += 0.15*(1-Double(interactions)/100) }
            score *= Self.penalty(fraction,music:clip.flowMusic)
            if !sub && interactions >= 80 { score *= fit < 0.05 ? 0.15 : fit < 0.1 ? 0.4 : 1 }
            if let display = impressions[clip.id] {
                score *= display.penalty(at:date,watched:watched.contains(clip.id),pool:clips.count)
            }
            if clip.short,let last = shortSeen[clip.id] {
                score *= 0.05 + 0.95 * ramp(date.timeIntervalSince(last)/604800)
            }
            trace?(clip.id,score)
            scored.append((clip,score,features.dominant.map(FlowText.base),index,age))
        }
        scored.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return FlowDiversity.order(scored.map { FlowCandidate(clip:$0.clip,score:$0.score,topic:$0.topic ?? "") })
    }

    static func ageFactor(_ seconds:Double,live:Bool) -> Double {
        if live || seconds < 86_400 { return 1.15 }
        if seconds < 604_800 { return 1.12 }
        if seconds < 2_592_000 { return 1.08 }
        if seconds == Double(Int.max) { return 0.85 }
        if seconds < 31_536_000 { return max(0.75,1 / (1 + 0.08 * floor(seconds / 2_592_000))) }
        return 1 / (1 + 0.35 * floor(seconds / 31_536_000))
    }
}

struct FlowState:Codable,Sendable {
    var home = FlowProfile()
    var shorts = FlowProfile()
    var music:FlowMusic?
    mutating func record(_ event:FlowAction,clip:Clip,description:String = "",tags:[String] = [],date:Date = Date(),calendar:Calendar = .current) {
        let features = FlowFeatures(clip,description:description,tags:tags,corpus:home.corpus ?? FlowCorpus())
        record(event,clip:clip,features:features,date:date,calendar:calendar)
    }

    mutating func record(_ event:FlowAction,clip:Clip,features:FlowFeatures,date:Date,calendar:Calendar = .current) {
        if !clip.short { home.seed(event,clip:clip,date:date) }
        if clip.short {
            shorts.seed(event,clip:clip,date:date)
            shorts.general.updateShort(features,rate:event.shortWeight)
            shorts.interactions += 1
            if event.fraction > 0.85 || event == .like {
                shorts.finished.removeAll { $0 == clip.id }
                shorts.finished = Array(([clip.id] + shorts.finished).prefix(500))
            }
        }
        home.learn(event,clip:clip,features:features,date:date,calendar:calendar)
        if event != .hide && event != .search && !clip.short && home.preferences?.followRecent != false,
           let vector = FlowEmbedding.shared?.vector(clip.title) {
            var plays = home.plays ?? []
            plays.removeAll { $0.id == clip.id }
            plays.insert(FlowPlay(id:clip.id,at:date,vector:FlowEmbedding.pack(vector)),at:0)
            home.plays = Array(plays.prefix(400))
        }
        if clip.musicTrack && (event == .like || event == .hide) {
            if music == nil { music = FlowMusic() }
            if event == .like { music?.listen(clip,to:0,liked:true,now:date,calendar:calendar) }
            else { music?.dislike(clip.artistKey,now:date) }
        }
    }
}

struct FlowWatch {
    var peak = 0.0
    var opened = false
    var terminal = false
    var stoppedAt:Double?
    mutating func stop() { stoppedAt = peak }
    mutating func sample(_ position:Double) {
        if position.isFinite {
            if let stoppedAt,position > stoppedAt + 1 { self.stoppedAt = nil }
            peak = max(position,peak)
        }
    }

    mutating func completeShort(duration:Double) -> FlowAction? {
        guard !terminal,duration > 0,peak/duration >= 0.9 else { return nil }
        terminal = true
        return peak < 2 ? .skip : .watch(min(1,peak/duration),min(peak,duration)/60)
    }

    func signal(duration:Double,short:Bool,interrupted:Bool = false) -> FlowAction? {
        guard !terminal,duration > 0,peak > 0 else { return nil }
        let fraction = min(1,peak / duration)
        if fraction >= (short ? 0.6 : 0.2) { return .watch(fraction,min(duration,peak)/60) }
        guard !interrupted,stoppedAt == nil else { return nil }
        if short { return fraction < 0.3 && peak < 15 ? .skip : nil }
        return peak >= 10 ? .skip : nil
    }
}

@MainActor @Observable
final class FlowEngine {
    private(set) var state:FlowState
    @ObservationIgnored private(set) var session:FlowSession?
    private let defaults:UserDefaults?
    @ObservationIgnored private var persistence:Task<Void,Never>?
    @ObservationIgnored private var work:Task<Void,Never>?
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var origins:[String:FlowLane] = [:]
    @ObservationIgnored private var paused = false
    private static let key = "flowProfileV3"
    private static let legacy = "flowProfileV2"
    private(set) var revision = 0
    private(set) var storageError = false
    var enabled:Bool { !paused && !storageError && defaults?.bool(forKey:"flowNeuro") == true }
    init(ephemeral:Bool,storage:UserDefaults = .standard) {
        defaults = ephemeral ? nil : storage
        state = FlowState()
        paused = storage.bool(forKey:"private")
        do {
            if let data = defaults?.data(forKey:Self.key) {
                state = try FlowArchive.read(data)
            } else if let data = defaults?.data(forKey:Self.legacy) {
                state = try FlowArchive.read(data,legacy:true)
                let encoded = try FlowArchive.encode(state)
                defaults?.set(encoded,forKey:Self.key)
                guard let saved = defaults?.data(forKey:Self.key),saved == encoded else { throw FlowArchive.Failure.invalid }
                _ = try FlowArchive.read(saved)
                // Retain the original even after successful readback.
            }
        } catch { storageError = true }
    }
    func pause(_ value:Bool) {
        paused = value
        if value { epoch += 1; work?.cancel(); work = nil; session = nil; origins = [:] }
    }
    func drain() async { await work?.value }

    // Each operation starts with the previous committed snapshot, including impressions.
    private func enqueue(_ change:@escaping @Sendable (inout FlowState,inout FlowSession?)->Void) {
        guard enabled else { return }
        let previous = work, generation = epoch
        work = Task { [weak self] in
            await previous?.value
            guard let self,epoch == generation,enabled,!Task.isCancelled else { return }
            let result = await Task.detached(priority:.utility) { [state,session] in
                var next = state, context = session
                change(&next,&context)
                return (next,context)
            }.value
            guard epoch == generation,enabled,!Task.isCancelled else { return }
            state = result.0
            revision &+= 1
            session = result.1
            persist()
        }
    }
    func edit(_ change:@escaping @Sendable (inout FlowState)->Void) {
        enqueue { state,_ in change(&state) }
    }
    func record(_ event:FlowAction,clip:Clip,description:String = "",tags:[String] = []) {
        let now = Date(), lane = origins[clip.id]
        enqueue { state,session in
            let features = FlowFeatures(clip,description:description,tags:tags,corpus:state.home.corpus ?? FlowCorpus())
            state.record(event,clip:clip,features:features,date:now)
            if event == .open,let lane,FlowYield.lanes.contains(lane) {
                state.home.corpus?.lanes.opened[lane,default:0] += 1
            }
            if event != .search {
                if session?.isCurrent(at:now) != true { session = FlowSession(start:now) }
                session?.learn(features)
            }
        }
    }
    func listen(_ clip:Clip,fraction:Double,tags:[String]) {
        guard clip.musicTrack,fraction >= 0.15 else { return }
        let now = Date()
        edit { state in
            if state.music == nil { state.music = FlowMusic() }
            let music = Set((FlowText.table.categories["Music"] ?? []).map { $0.lowercased() })
            let genre = tags.map { $0.lowercased() }.first { $0 != "music" && music.contains($0) }
            state.music?.listen(clip,to:min(1,fraction),genre:genre,now:now)
        }
    }
    func commit(_ result:FlowResult) {
        guard enabled else { return }
        if origins.count > 1200 { origins.removeAll() }
        origins.merge(result.page.sources) { _,new in new }
        let plan = result.plan, isShort = result.shorts, now = Date()
        guard !plan.queries.isEmpty || plan.seed != nil else { return }
        edit { $0.remember(plan,shorts:isShort,now:now) }
    }
    func expose(_ id:String) {
        let now = Date(), lane = origins[id]
        if state.home.impressions[id]?.countsAgain(at:now) == false { return }
        edit { state in
            let last = state.home.impressions[id]
            if last?.countsAgain(at:now) == false { return }
            if let lane {
                if state.home.corpus == nil { state.home.corpus = FlowCorpus() }
                state.home.corpus?.lanes.show(lane)
            }
            state.home.impressions[id] = FlowImpression(date:now,count:(last?.count ?? 0) + 1)
            if state.home.impressions.count > 3000 { state.home.impressions = state.home.impressions
                .sorted { $0.value.date > $1.value.date }.prefix(2500).reduce(into:[:]) { $0[$1.key] = $1.value } }
        }
    }
    private func persist() {
        persistence?.cancel()
        persistence = Task { [state,weak self] in
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            let data = await Task.detached(priority:.utility) { try? FlowArchive.encode(state) }.value
            guard !Task.isCancelled,let self else { return }
            guard let data else { storageError = true; return }
            defaults?.set(data,forKey:Self.key)
        }
    }
    func flush() async { await drain(); await persistence?.value }
    func replace(_ kind:FlowExchange.Kind,with incoming:FlowState) {
        guard !paused else { return }
        enqueue { state,session in
            if kind == .music { state.music = incoming.music }
            else { state.home = incoming.home; state.shorts = incoming.shorts; session = nil }
        }
    }
    func reset() {
        epoch += 1
        work?.cancel(); work = nil; persistence?.cancel()
        state = FlowState(); session = nil; origins = [:]; revision &+= 1
        defaults?.removeObject(forKey:Self.key)
        defaults?.removeObject(forKey:Self.legacy)
        storageError = false
    }
}

enum FlowDiscovery {
    static func candidates(_ plan:FlowPlan,shorts:Bool,fetch:@escaping @Sendable (Feed) async throws -> [Clip]) async -> [(FlowLane,[Clip])] {
        var sources:[(FlowLane,Feed)] = []
        if let seed = plan.seed { sources.append((.related,.related(seed))) }
        for topic in plan.queries where !topic.isEmpty && topic.count <= 100 {
            sources.append((.discovery,.search(shorts ? topic+" #shorts" : topic)))
        }
        if let channel = plan.channel { sources.append((.memory,.channel(channel))) }
        if let neighbour = plan.neighbour { sources.append((.neighbours,.channel(neighbour))) }
        let requests = sources
        return await withTaskGroup(of:(Int,[Clip]).self) { group in
            @Sendable func request(_ i:Int) async -> (Int,[Clip]) {
                guard !Task.isCancelled,let clips = try? await fetch(requests[i].1) else { return (i,[]) }
                return (i,Array(clips.filter { $0.short == shorts }.prefix(20)))
            }
            guard !requests.isEmpty else { return [] }
            group.addTask {
                try? await Task.sleep(for:.seconds(4))
                return (-1,[])
            }
            var next = min(3,requests.count)
            for i in 0..<next { group.addTask { await request(i) } }
            var batches:[Int:[Clip]] = [:]
            for await (i,items) in group {
                if i < 0 || Task.isCancelled { break }
                batches[i] = items
                if next < requests.count {
                    let j = next
                    next += 1
                    group.addTask { await request(j) }
                }
                if batches.count == requests.count { break }
            }
            group.cancelAll()
            return requests.indices.map { (requests[$0].0,batches[$0] ?? []) }
        }
    }
}
