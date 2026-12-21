import Foundation
import Observation

// Independent Swift adaptation of the behavior documented at
// https://flow-tube.org/how-it-works. No external inference or model downloads.
struct FlowFeatures:Sendable {
    var topics:[String:Double] = [:]
    let traits:[Double]
    private static let noise = Set("the and you your are for from this that with how what why when who was has about into part full free episode official shorts short video videos youtube like subscribe channel watch new more link https www com".split(separator:" ").map(String.init))

    static func terms(_ input:String) -> [String] {
        input.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter {
            (3...36).contains($0.count) && !noise.contains($0) && !$0.allSatisfy(\.isNumber)
        }
    }
    init(_ clip:Clip,description:String = "",tags:[String] = []) {
        let title = Self.terms(clip.title)
        let channel = Self.terms(clip.channel)
        let clean = description.prefix(1200).split(separator:"\n").filter {
            !$0.localizedCaseInsensitiveContains("sponsor") && !$0.contains("http")
        }.joined(separator:" ")
        let words = Self.terms(clean)
        let seconds = clip.length.split(separator:":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        let duration = seconds > 0 ? seconds : (clip.length.uppercased() == "LIVE" ? 3600 : 300)
        let lower = clip.title.lowercased()
        let fast = ["quick","fast","highlights","montage","trailer","compilation","speedrun","shorts","seconds","rapid","funny","tiktok","fails","top 10","best of"].filter { lower.contains($0) }.count
        let slow = ["interview","relaxing","lecture","meditation","course","podcast","analysis","essay","sleep","discussion","deep dive","documentary","explained","walkthrough","ambient","study"].filter { lower.contains($0) }.count
        var pace = clip.short ? 0.85 : 0.5
        if fast > slow { pace = min(0.95,0.6 + Double(fast)/10) }
        if slow > fast { pace = max(0.05,0.4 - Double(slow)/10) }
        let titleWords = clip.title.split(whereSeparator:\.isWhitespace).filter { $0.count > 1 }
        let mean = titleWords.isEmpty ? 4.0 : Double(titleWords.reduce(0) { $0 + $1.count }) / Double(titleWords.count)
        let chapters = description.prefix(5000).matches(of:/\d{1,2}:\d{2}/).count >= 3
        let complexity = min(0.4,Double(clip.title.count)/80) + min(0.4,mean/8) + (chapters ? 0.2 : 0)
        traits = [min(1,log1p(duration)/log1p(7200.0)),pace,complexity]
        let context = Set(title + words)
        for tag in tags.prefix(15) {
            for word in Self.terms(tag) { topics[word] = context.contains(word) ? 0.65 : 0.1 }
        }
        for word in words.prefix(15) { topics[word] = max(0.2,topics[word] ?? 0) }
        for word in title { topics[word] = max(0.5,topics[word] ?? 0) }
        for word in channel { topics[word] = max(0.6,topics[word] ?? 0) }
        for (a,b) in zip(title,title.dropFirst()) { topics[a + " " + b] = 0.75 }
        let magnitude = sqrt(topics.values.reduce(0) { $0 + $1 * $1 })
        if magnitude > 0 { topics = topics.mapValues { $0 / magnitude } }
    }

    var primary:String? {
        topics.filter { !$0.key.hasPrefix("@") && !$0.key.contains(" ") }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first?.key
    }
}

struct FlowWeights:Codable,Sendable {
    var terms:[String:Double] = [:]
    var traits = [0.5,0.5,0.5]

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
                         capacity:Int,shortTerm:Bool = false,strong:Bool = false) {
        let saturation = shortTerm ? 3.0 : 30.0
        let halfLife = shortTerm ? 25.0 : 600.0
        if amount > 0 {
            let retention = exp2(-amount/halfLife)
            let phrases = features.topics.filter { $0.key.contains(" ") }
            var evidence = terms.mapValues { -log1p(-min($0,0.999999)) * retention }
            for (key,value) in features.topics {
                let covered = phrases.contains { $0.value >= value && $0.key.split(separator:" ").contains(Substring(key)) }
                evidence[key,default:0] += value * amount / saturation * (covered ? 0.5 : 1)
            }
            terms = evidence.mapValues { -expm1(-$0) }.filter { $0.value >= 0.005 || features.topics[$0.key] != nil }
            if strong {
                for (word,_) in features.topics.sorted(by:{ $0.value > $1.value }).prefix(3) {
                    terms[word] = max(0.05,terms[word] ?? 0)
                }
            }
            for i in traits.indices {
                let distance = features.traits[i] - traits[i]
                traits[i] = min(1,max(0,traits[i] + distance * rate * pow(1 - traits[i],2)))
            }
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
            let kept = terms.sorted { $0.value > $1.value }.prefix(capacity)
            terms = Dictionary(uniqueKeysWithValues:kept.map { ($0.key,$0.value) })
        }
    }

    mutating func updateShort(_ features:FlowFeatures,rate:Double) {
        if rate > 0 {
            for (word,w) in terms where features.topics[word] == nil {
                let factor = w >= 0.3 ? 0.998 : (w >= 0.1 ? 0.993 : 0.97)
                terms[word] = w * factor < 0.03 ? nil : w * factor
            }
        }
        for (word,target) in features.topics {
            let old = terms[word] ?? 0
            let gain = (target - old) * pow(1 - old,2) * (0.5 + min(0.5,old * 2.5))
            terms[word] = min(1,max(0,old + rate * (rate > 0 ? gain : max(0.3,pow(old,2.5)))))
        }
        for i in traits.indices {
            let gain = rate > 0 ? (features.traits[i]-traits[i]) * pow(1-traits[i],2) : max(0.1,traits[i]*0.3)
            traits[i] = min(1,max(0,traits[i] + gain * rate))
        }
    }

    func match(_ features:FlowFeatures) -> Double {
        var sum = 0.0, norm = 0.0
        for (key,value) in features.topics {
            sum += value * (terms[key] ?? 0)
            norm += value * value
        }
        let topic = sum / max(1e-12,self.norm * sqrt(norm))
        let traitsScore = zip(traits,features.traits).reduce(0.0) { $0 + (1 - abs($1.0 - $1.1)) * 0.1 }
        return sum > 0 ? topic * 0.7 + traitsScore : 0.3 * traitsScore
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

struct FlowProfile:Codable,Sendable {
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
    var interests:[String] {
        general.terms.filter { $0.value > 0.005 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(12).map(\.key)
    }
    static func slot(_ date:Date,calendar:Calendar = .current) -> Int {
        let day = calendar.component(.weekday,from:date)
        return (day == 1 || day == 7 ? 4 : 0) + (calendar.component(.hour,from:date) / 6 + 3) % 4
    }
    static func damping(_ count:Int) -> Double { max(0.25,1 / (1 + log1p(Double(count)/50))) }
    func contextWeight(_ slot:Int) -> Double { 0.4 * min(1,Double(timeCounts[slot])/30) }

    mutating func learn(_ event:FlowAction,clip:Clip,features:FlowFeatures,date:Date) {
        let i = Self.slot(date)
        var base = event.weight * (clip.short ? 0.01 : 1)
        if event == .open, let impression = impressions[clip.id] {
            let t = date.timeIntervalSince(impression.date)
            base *= t < 5 ? 1.5 : t < 30 ? 1 : t < 120 ? 0.8 : 0.6
        }
        let amount = base / 0.15
        let rate = base > 0 && event != .search ? base * Self.damping(interactions) : base
        let strong = !clip.short && (event == .like || event == .save || event.fraction >= 0.4 || event == .search)
        general.update(features,event:event,amount:amount,rate:rate,capacity:300,strong:strong)
        recent.update(features,event:event,amount:amount,rate:rate,capacity:60,shortTerm:true)
        guard event != .search else { return }
        times[i].update(features,event:event,amount:amount,rate:rate,capacity:100)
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
        if event.fraction > 0.85 || event == .like {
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
    func rank(_ clips:[Clip],watched:Set<String>,subscribed:Set<String>,date:Date = Date(),
              shortVector:FlowWeights = FlowWeights(),progress:[String:Double] = [:]) -> [Clip] {
        let bucket = Self.slot(date)
        let context = times[bucket]
        let contextWeight = contextWeight(bucket)
        let taste = general.mixed(with:recent)
        var seen = Set<String>()
        var scored:[(clip:Clip,score:Double,topic:String?,index:Int,age:Double)] = []
        func ramp(_ value:Double) -> Double { min(1,max(0,value)) }
        for (index,clip) in clips.enumerated() where seen.insert(clip.id).inserted {
            let features = FlowFeatures(clip)
            var fit = taste.match(features)
            if clip.short && !shortVector.terms.isEmpty { fit = 0.4 * fit + 0.6 * shortVector.match(features) }
            let time = context.match(features)
            let age = clip.published.map { date.timeIntervalSince($0) } ?? Double(Following.age(clip.detail))
            let x = ramp((fit - 0.08) / 0.1)
            let explore = (1 - fit) * (interactions < 30 ? 1 : x*x*(3 - 2*x))
            var score = fit * (0.8 - contextWeight) + time * contextWeight + 0.2 * explore
            let sub = subscribed.contains(clip.channelID)
            if sub {
                let multiplier = age < 86400 ? 2.0 : age < 259200 ? 1.5 : age < 1209600 ? 1.2 : 1
                score += min(0.3,(clip.short ? 0.225 : 0.15) * multiplier)
            }
            if let channel = channelScores[clip.channelID] {
                score += 0.05 + 0.95 / (1 + exp(-8 * (channel - 0.35))) - 0.7801
            }
            score += 0.1 * ramp((explore - 0.4)/0.4) * ramp((time - 0.3)/0.4)
            score += 0.1 * ramp((fit - 0.5)/0.3) * ramp((abs(general.traits[2] - features.traits[2]) - 0.2)/0.3)
            let fraction = progress[clip.id] ?? (watched.contains(clip.id) ? 0.2 : 0)
            score *= Self.penalty(fraction,music:features.topics["music"] != nil)
            if !sub && interactions >= 80 { score *= fit < 0.05 ? 0.15 : fit < 0.1 ? 0.4 : 1 }
            if let display = impressions[clip.id] {
                score *= display.penalty(at:date,watched:watched.contains(clip.id),pool:clips.count)
            }
            if clip.short,let last = shortSeen[clip.id] {
                score *= 0.05 + 0.95 * ramp(date.timeIntervalSince(last)/604800)
            }
            scored.append((clip,score,features.primary,index,age))
        }
        scored.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        let pins = scored.filter { !$0.clip.short && $0.age <= 259200 &&
            subscribed.contains($0.clip.channelID) && !watched.contains($0.clip.id) }.prefix(2)
        var result:[Clip] = [], deferred:[Clip] = []
        var channels = [String:Int](), topics = [String:Int]()
        seen.removeAll()
        for item in Array(pins) + scored where seen.insert(item.clip.id).inserted {
            let channel = item.clip.channelID
            if (!channel.isEmpty && channels[channel,default:0] >= (result.count < 20 ? 1 : 2)) ||
                (item.topic.map { topics[$0,default:0] >= 4 } ?? false) {
                deferred.append(item.clip)
                continue
            }
            if let topic = item.topic { topics[topic,default:0] += 1 }
            channels[channel,default:0] += 1
            result.append(item.clip)
        }
        return result + deferred
    }
}

struct FlowState:Codable,Sendable {
    var home = FlowProfile()
    var shorts = FlowProfile()
    mutating func record(_ event:FlowAction,clip:Clip,description:String = "",tags:[String] = [],date:Date = Date()) {
        let features = FlowFeatures(clip,description:description,tags:tags)
        if clip.short {
            shorts.general.updateShort(features,rate:event.shortWeight)
            shorts.interactions += 1
            if event.fraction > 0.85 || event == .like {
                shorts.finished.removeAll { $0 == clip.id }
                shorts.finished = Array(([clip.id] + shorts.finished).prefix(500))
            }
        }
        home.learn(event,clip:clip,features:features,date:date)
    }
}

struct FlowWatch {
    var peak = 0.0
    var opened = false
    mutating func sample(_ position:Double) {
        if position.isFinite { peak = max(position,peak) }
    }

    func signal(duration:Double,short:Bool,interrupted:Bool = false) -> FlowAction? {
        guard duration > 0,peak > 0 else { return nil }
        let fraction = min(1,peak / duration)
        if fraction >= (short ? 0.6 : 0.2) { return .watch(fraction,min(duration,peak)/60) }
        guard !interrupted else { return nil }
        if short { return fraction < 0.3 && peak < 15 ? .skip : nil }
        return peak >= 10 ? .skip : nil
    }
}

@MainActor @Observable
final class FlowEngine {
    private(set) var state:FlowState
    private let defaults:UserDefaults?
    @ObservationIgnored private var persistence:Task<Void,Never>?
    private var key:String { "flowProfileV2" }
    var enabled:Bool { defaults?.bool(forKey:"flowNeuro") == true }
    init(ephemeral:Bool) {
        defaults = ephemeral ? nil : .standard
        state = FlowState()
        if let data = defaults?.data(forKey:key), let stored = try? JSONDecoder().decode(FlowState.self,from:data) {
            state = stored
        }
    }
    func record(_ event:FlowAction,clip:Clip,description:String = "",tags:[String] = []) {
        guard enabled else { return }
        state.record(event,clip:clip,description:description,tags:tags)
        persist()
    }
    func expose(_ id:String) {
        guard enabled else { return }
        let now = Date()
        let last = state.home.impressions[id]
        if let last,now.timeIntervalSince(last.date) < 60 { return }
        state.home.impressions[id] = FlowImpression(date:now,count:(last?.count ?? 0) + 1)
        if state.home.impressions.count > 3000 {
            let latest = state.home.impressions.sorted { $0.value.date > $1.value.date }.prefix(2500)
            state.home.impressions = Dictionary(uniqueKeysWithValues:latest.map { ($0.key,$0.value) })
        }
        persist()
    }
    private func persist() {
        persistence?.cancel()
        persistence = Task { [state,weak self] in
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            let data = await Task.detached(priority:.utility) { try? JSONEncoder().encode(state) }.value
            guard !Task.isCancelled,let self, let data else { return }
            defaults?.set(data,forKey:key)
        }
    }
    func reset() { persistence?.cancel(); state = FlowState(); defaults?.removeObject(forKey:key) }
}
enum FlowDiscovery {
    static func candidates(topic:String?,seed:String?,shorts:Bool) async -> [Clip] {
        await withTaskGroup(of:[Clip].self) { group in
            var feeds:[Feed] = []
            if let seed, Clip.valid(seed) { feeds.append(.related(seed)) }
            if let topic { feeds.append(.search(shorts ? topic + " #shorts" : topic)) }
            for feed in feeds {
                group.addTask {
                    guard let page = try? await Catalog.shared.page(feed) else { return [] }
                    return Array(page.clips.filter { $0.short == shorts }.prefix(10))
                }
            }
            var items:[Clip] = []
            for await clips in group { items += clips }
            return items
        }
    }
}
