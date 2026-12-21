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
        let duration = seconds > 0 ? min(1,seconds/1800) : (clip.short ? 0.03 : 0.4)
        let pace = clip.short ? 1.0 : min(1,Double(title.count)/15 + (1-duration)*0.25)
        let density = Double(title.filter { $0.count >= 7 }.count)/Double(max(1,title.count))
        traits = [duration,pace,density]
        let context = Set(title + words)
        for tag in tags.prefix(20) {
            for word in Self.terms(tag) { topics[word] = context.contains(word) ? 0.65 : 0.1 }
        }
        for word in words.prefix(30) { topics[word] = max(0.2,topics[word] ?? 0) }
        for word in title { topics[word] = max(0.5,topics[word] ?? 0) }
        for word in channel { topics[word] = max(0.6,topics[word] ?? 0) }
        for (a,b) in zip(title,title.dropFirst()) { topics[a + " " + b] = 0.75 }
        if !clip.channelID.isEmpty { topics["@" + clip.channelID] = 0.85 }
    }

    var primary:String? {
        topics.filter { !$0.key.hasPrefix("@") && !$0.key.contains(" ") }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first?.key
    }
}

struct FlowWeights:Codable,Sendable {
    var terms:[String:Double] = [:]
    var traits = [0.5,0.5,0.5]

    mutating func adjust(_ features:FlowFeatures,by change:Double,decay:Bool) {
        if decay {
            for (key,current) in terms where features.topics[key] == nil {
                let next = current * (0.93 + 0.065 * abs(current))
                terms[key] = abs(next) < 0.03 ? nil : next
            }
        }
        for (key,weight) in features.topics {
            terms[key] = min(1,max(-1,(terms[key] ?? 0) + change * weight))
        }
        for i in traits.indices {
            traits[i] = max(0,min(1,traits[i] + change * (features.traits[i] - traits[i])))
        }
        if terms.count > 500 {
            terms = Dictionary(uniqueKeysWithValues:terms.sorted { abs($0.value) > abs($1.value) }.prefix(400).map { ($0.key,$0.value) })
        }
    }

    func match(_ features:FlowFeatures) -> Double {
        var sum = 0.0, norm = 0.0
        for (key,value) in features.topics {
            sum += value * (terms[key] ?? 0)
            norm += value * value
        }
        let topic = max(0,min(1,0.5 + sum / max(1,sqrt(norm))))
        let traitsScore = zip(traits,features.traits).reduce(0.0) { $0 + (1 - abs($1.0 - $1.1)) * 0.1 }
        return topic * 0.7 + traitsScore
    }
}

enum FlowAction {
    case open, like, hide, search, skip, watch, finish
    var strength:Double {
        switch self {
        case .open: 0.05
        case .search: 0.12
        case .like: 0.5
        case .hide: -0.7
        case .skip: -0.12
        case .watch: 0.18
        case .finish: 0.28
        }
    }
}

struct FlowProfile:Codable,Sendable {
    var general = FlowWeights()
    var times = Array(repeating:FlowWeights(),count:8)
    var interactions = 0
    var skips = 0
    var finished:[String] = []
    var avoided:[String:Date] = [:]
    var novelty:Double { min(0.7,0.2 + 0.05 * Double(skips)) }
    var interests:[String] {
        general.terms.filter { !$0.key.hasPrefix("@") && $0.value > 0.03 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(12).map(\.key)
    }
    static func slot(_ date:Date,calendar:Calendar = .current) -> Int {
        (calendar.isDateInWeekend(date) ? 4 : 0) + calendar.component(.hour,from:date)/6
    }
    mutating func learn(_ event:FlowAction,clip:Clip,features:FlowFeatures,date:Date,scale:Double = 1) {
        let rate = max(0.25,1 - Double(interactions) * 0.75 / 950)
        var change = event.strength * rate * scale
        if event == .finish { change *= 1 + features.traits[0] }
        let positive = event == .watch || event == .finish || event == .like
        let decay = positive && scale == 1
        general.adjust(features,by:change,decay:decay)
        times[Self.slot(date)].adjust(features,by:change,decay:decay)
        guard scale == 1 else { return }
        interactions += 1
        if positive { skips = 0; avoided[clip.id] = nil }
        if event == .skip {
            skips = min(10,skips + 1)
            let hours = avoided[clip.id] == nil ? 6.0 : 60.0
            avoided[clip.id] = date.addingTimeInterval(hours * 3600)
            avoided = avoided.filter { $0.value > date.addingTimeInterval(-259200) }
        }
        if event == .finish {
            finished.removeAll { $0 == clip.id }
            finished.insert(clip.id,at:0)
            if finished.count > 500 { finished.removeLast() }
        }
    }

    func rank(_ clips:[Clip],watched:Set<String>,subscribed:Set<String>,date:Date = Date()) -> [Clip] {
        let slot = times[Self.slot(date)]
        let done = Set(finished)
        var seen = Set<String>()
        var scored:[(clip:Clip,score:Double,topic:String?,index:Int,age:Double)] = []
        for (index,clip) in clips.enumerated() where seen.insert(clip.id).inserted {
            if let until = avoided[clip.id],until > date { continue }
            let features = FlowFeatures(clip)
            let fit = general.match(features)
            let time = slot.match(features)
            let age = clip.published.map { date.timeIntervalSince($0) } ?? Double(Following.age(clip.detail))
            let fresh = age < 259200 ? 1.0 : (age < 2592000 ? 0.6 : 0.3)
            let explore = 0.65 * (1 - fit) + fresh * 0.35
            var score = (fit + time) * (1 - novelty) / 2 + explore * novelty
            if watched.contains(clip.id) { score *= 0.5 }
            if done.contains(clip.id) && features.topics["music"] == nil { score *= 0.02 }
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
        if clip.short { shorts.learn(event,clip:clip,features:features,date:date) }
        home.learn(event,clip:clip,features:features,date:date,scale:clip.short ? 0.01 : 1)
    }
}

struct FlowWatch {
    var seconds = 0.0
    var opened = false
    var watched = false
    var finished = false
    mutating func tick(_ delta:Double,duration:Double) -> [FlowAction] {
        guard delta.isFinite,delta > 0,delta < 4 else { return [] }
        seconds += delta
        var events:[FlowAction] = []
        if !opened { opened = true; events.append(.open) }
        if duration > 0 && seconds >= duration * 0.2 && !watched { watched = true; events.append(.watch) }
        if duration > 0 && seconds >= duration * 0.85 && !finished { finished = true; events.append(.finish) }
        return events
    }
    var skipped:Bool { seconds >= 10 && !watched }
}

@MainActor @Observable
final class FlowEngine {
    private(set) var state:FlowState
    private let defaults:UserDefaults?
    private var key:String { "flowProfileV1" }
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
        if let data = try? JSONEncoder().encode(state) { defaults?.set(data,forKey:key) }
    }
    func reset() { state = FlowState(); defaults?.removeObject(forKey:key) }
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
