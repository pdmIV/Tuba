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

enum FlowLane:String,Codable,Sendable,CaseIterable {
    case subs="SUBS", related="RELATED", discovery="DISCOVERY", memory="CHANNEL_MEMORY"
    case neighbours="NEIGHBOURS", explore="EXPLORE", subscriptions="SUBSCRIPTIONS"
    static let home:[Self] = [.subs,.related,.discovery,.memory,.neighbours]
    static let shorts:[Self] = [.related,.explore,.discovery,.subscriptions]
}

struct FlowYield:Codable,Sendable {
    var shown:[FlowLane:Double] = [:]
    var opened:[FlowLane:Double] = [:]
    static let lanes:[FlowLane] = [.subs,.related,.discovery]
    func limit(_ lane:FlowLane,_ base:Int) -> Int { share(lane) > 1 ? base * 2 : base }

    mutating func show(_ lane:FlowLane) {
        guard Self.lanes.contains(lane) else { return }
        let total = shown[lane,default:0] + 1
        let keep = min(1,600 / total)
        shown[lane] = total * keep
        opened[lane,default:0] *= keep
    }
    func share(_ lane:FlowLane) -> Double {
        let total = Self.lanes.reduce(0.0) { $0 + shown[$1,default:0] }
        let clicks = Self.lanes.reduce(0.0) { $0 + opened[$1,default:0] }
        let count = shown[lane,default:0]
        guard total >= 200,clicks >= 12,count >= 60,Self.lanes.contains(lane) else { return 1 }
        let overall = clicks / total
        let rate = (opened[lane,default:0] + 100 * overall) / (count + 100)
        return min(2,max(0.5,pow(rate / overall,2)))
    }
    func quotas(_ defaults:[FlowLane:Int]) -> [FlowLane:Int] {
        let lanes = Self.lanes.filter { defaults[$0,default:0] > 0 }
        guard lanes.count >= 2,lanes.contains(where:{share($0) != 1}) else { return defaults }
        let total = lanes.reduce(0) { $0 + defaults[$1,default:0] }
        var held:[FlowLane:Double] = [:], open = lanes
        func wanted(_ l:FlowLane) -> Double { Double(defaults[l,default:0]) * share(l) }
        func minimum(_ l:FlowLane) -> Double { ceil(Double(defaults[l,default:0]) * 0.5) }
        while !open.isEmpty {
            let scale = (Double(total)-held.values.reduce(0,+)) / open.map(wanted).reduce(0,+)
            let under = open.filter { wanted($0) * scale < minimum($0) }
            if under.isEmpty {
                for l in open { held[l] = wanted(l) * scale }
                break
            }
            for l in under { held[l] = minimum(l) }
            open.removeAll { under.contains($0) }
        }
        var whole = held.mapValues { Int(floor($0 + 1e-9)) }
        func remainder(_ l:FlowLane) -> Double { held[l,default:0] - Double(whole[l,default:0]) }
        let extra = total - whole.values.reduce(0,+)
        for l in lanes.sorted(by:{remainder($0) > remainder($1)}).prefix(max(0,extra)) { whole[l,default:0] += 1 }
        return defaults.merging(whole) { _,b in b }
    }
}

struct FlowPage:Sendable {
    var clips:[Clip] = []
    var sources:[String:FlowLane] = [:]
    var consumed:Set<String> = []
    var quotas:[FlowLane:Int] = [:]
}

// HomeLoadMorePolicy.kt. A failed request must leave its continuation retryable.
struct FlowPagination {
    enum Outcome:String { case appended = "APPENDED", held = "HELD", exhausted = "EXHAUSTED", failed = "FAILED" }
    enum Step:String { case done = "DONE", retry = "RETRY", end = "END_FEED", stop = "STOP_FAILED" }
    static let attempts = 3
    let outcome:Outcome
    let step:Step
    init(cards:Int,attempt:Int,failed:Bool) {
        let last = attempt >= Self.attempts
        if cards >= 4 || (last && cards > 0) { outcome = .appended; step = .done }
        else if cards > 0 { outcome = .held; step = .retry }
        else if failed { outcome = .failed; step = .stop }
        else { outcome = .exhausted; step = last ? .end : .retry }
    }
}

enum FlowAssembly {
    static let markers = ["compilation","satisfying","hour of","hours of","best of","ending explained",
                          "full movie","full episode","marathon","movie recap","series recap","all parts"]
    static func fit(_ c:Clip,cap:Int,affinity:Set<String>) -> Double {
        let seconds = c.length.split(separator:":").reduce(0.0) { $0*60+(Double($1) ?? 0) }
        var penalty = cap > 0 && seconds > Double(cap) ? min(0.6,0.5*(seconds-Double(cap))/Double(cap)) : 0
        let title = c.title.lowercased()
        if markers.contains(where:{title.contains($0)}) && !affinity.contains(where:{title.contains($0)}) {
            penalty += 0.4
        }
        return min(1,penalty)
    }

    static func demote(_ ranked:[Clip],cap:Int,affinity:Set<String>) -> [Clip] {
        guard ranked.count > 1 else { return ranked }
        let n = Double(ranked.count)
        return ranked.enumerated().map { index,c in
            (c,(1-Double(index)/n)-0.6*fit(c,cap:cap,affinity:affinity))
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func rhythm(_ page:FlowPage,subscribed:Set<String>,keep:Int,first:Bool) -> [Clip] {
        let rest = page.clips.dropFirst(keep)
        var subs = rest.filter { subscribed.contains($0.channelID) }[...]
        let others = rest.filter { !subscribed.contains($0.channelID) }
        guard !subs.isEmpty,!others.isEmpty else { return page.clips }
        let order:[FlowLane?] = [.related,.discovery,.memory,.neighbours,.subs,nil]
        var lanes = order.map { lane in others.filter { page.sources[$0.id] == lane }[...] }
        var out = Array(page.clips.prefix(keep)), turn = 0, subsNext = keep == 0
        while lanes.contains(where:{!$0.isEmpty}) {
            if subsNext && !subs.isEmpty {
                let left = lanes.reduce(0) { $0 + $1.count }
                let count = min(subs.count,subs.count*2 > left ? 2 : 1)
                out += subs.prefix(count)
                subs.removeFirst(count)
            } else {
                while lanes[turn % lanes.count].isEmpty { turn += 1 }
                let i = turn % lanes.count
                out += lanes[i].prefix(2)
                lanes[i].removeFirst(min(2,lanes[i].count))
                turn += 1
            }
            subsNext.toggle()
        }
        out += subs.prefix(first ? max(0,30-out.count) : subs.count)
        return out
    }

    // HomeSubjectSpacing.kt. Use a bounded lookahead before relaxing the subject rule,
    // then the channel gap. No item is lost when the entire pool shares one subject.
    static func space(_ input:[Clip],keys:[String:Set<String>],gap:Int,
                      channels:[String],subjects:[Set<String>],exempt:Int) -> [Clip] {
        guard input.count > 1 else { return input }
        var queue = input, output:[Clip] = []
        var recent = Array(channels.suffix(gap)), tail = Array(subjects.suffix(2))
        func free(_ clip:Clip) -> Bool { clip.channelID.isEmpty || !recent.contains(clip.channelID) }
        while !queue.isEmpty {
            let fit = queue.prefix(12).firstIndex { clip in
                guard free(clip) else { return false }
                if output.count < exempt || tail.count < 2 { return true }
                return !(keys[clip.id] ?? []).contains { key in tail.allSatisfy { $0.contains(key) } }
            }
            let item = queue.remove(at:fit ?? queue.firstIndex(where:free) ?? 0)
            output.append(item)
            if !item.channelID.isEmpty {
                recent.append(item.channelID)
                if recent.count > gap { recent.removeFirst() }
            }
            tail.append(keys[item.id] ?? [])
            if tail.count > 2 { tail.removeFirst() }
        }
        return output
    }

    typealias Pools = [FlowLane:[Clip]]
    static func quotas(_ size:Int,shorts:Bool,subs:Bool,established:Bool,neighbours:Bool = false) -> [FlowLane:Int] {
        let n = Double(max(0,size))
        if shorts {
            let r = Int(n * (established ? (subs ? 0.35 : 0.40) : (subs ? 0.10 : 0.15)))
            let d = Int(n * (subs ? 0.20 : (established ? 0.25 : 0.30)))
            let s = subs ? Int(n * (established ? 0.15 : 0.30)) : 0
            return [.related:r,.explore:Int(n)-r-d-s,.discovery:d,.subscriptions:s]
        }
        let s = subs ? Int(n * (established ? 0.40 : 0.35)) : 0
        let r = Int(n * (!subs ? 0.35 : established ? 0.25 : 0.30))
        let d = Int(n * (subs ? 0.25 : 0.45))
        let left = Int(n)-r-s-d
        let a = neighbours && established ? min(left/2,Int(n*0.10)) : 0
        return [.subs:s,.related:r,.discovery:d,.memory:left-a,.neighbours:a]
    }

    static func home(_ pools:Pools,size:Int = 40,subs:Bool,count:Int,yield:FlowYield,
                     pins:[Clip] = [],onScreen:Set<String> = [],weak:[Clip] = [],passed:[Clip] = []) -> FlowPage {
        var result = FlowPage(), channels:[String:Int] = [:], added:[FlowLane:Int] = [:]
        let singles = Set(((pools[.memory] ?? []) + (pools[.neighbours] ?? [])).map(\.channelID))
        let fresh = Set((pins + pools.values.flatMap{$0}).map(\.id)).subtracting(onScreen)
        if fresh.count >= size/2 { result.consumed = onScreen }
        func add(_ c:Clip,_ lane:FlowLane,_ cap:Int) -> Bool {
            let id = c.channelID
            if !id.isEmpty && channels[id,default:0] >= cap { return false }
            guard result.consumed.insert(c.id).inserted else { return false }
            result.clips.append(c)
            result.sources[c.id] = lane
            if !id.isEmpty { channels[id,default:0] += 1 }
            return true
        }
        for c in pins { _ = add(c,.subs,2) }
        result.quotas = yield.quotas(quotas(size-result.clips.count,shorts:false,subs:subs,established:count>50,neighbours:pools[.neighbours]?.isEmpty == false))
        let scarcity = [FlowLane.related,.discovery,.subs].sorted { yield.share($0) > yield.share($1) }
        var queues = pools
        for limit in 1...2 {
            var deferred:Pools = [:], offsets:[FlowLane:Int] = [:]
            func take(_ lane:FlowLane,scan:Bool) -> Bool {
                let queue = queues[lane,default:[]]
                while offsets[lane,default:0] < queue.count {
                    let c = queue[offsets[lane,default:0]]
                    offsets[lane,default:0] += 1
                    if add(c,lane,singles.contains(c.channelID) ? 1 : limit) {
                        added[lane,default:0] += 1
                        return true
                    }
                    if limit == 1 && !result.consumed.contains(c.id) { deferred[lane,default:[]].append(c) }
                    if !scan { break }
                }
                return false
            }
            while result.clips.count < size {
                var progressed = false
                for l in FlowLane.home where result.clips.count < size && added[l,default:0] < result.quotas[l,default:0] {
                    if take(l,scan:false) { progressed = true }
                }
                if !progressed && !scarcity.contains(where:{take($0,scan:true)}) { break }
            }
            queues = deferred
        }
        for (items,target) in [(weak,size),(passed,size/2)] {
            for c in items where result.clips.count < target {
                _ = add(c,FlowLane.home.first { pools[$0]?.contains(c) == true } ?? .discovery,2)
            }
        }
        return result
    }

    static func shorts(_ pools:Pools,size:Int,subs:Bool,cold:Bool,watched:Set<String>,seen:Set<String>,
                       used:Set<String> = [],recent:[String] = []) -> FlowPage {
        var result = FlowPage()
        result.quotas = quotas(size,shorts:true,subs:subs,established:!cold)
        var queues = pools.mapValues { clips in clips.filter {
            if used.contains($0.id) || watched.contains($0.id) { result.consumed.insert($0.id); return false }
            return true
        }}
        let eligible = queues.values.flatMap{$0}
        if eligible.count >= 25 && eligible.filter({ !seen.contains($0.id) }).count >= 10 {
            queues = queues.mapValues { list in list.filter {
                if seen.contains($0.id) { result.consumed.insert($0.id); return false }
                return true
            }}
        }
        var channels = Set<String>(), counts:[FlowLane:Int] = [:], offsets:[FlowLane:Int] = [:]
        var selected = [Clip]()
        func take(_ l:FlowLane) -> Bool {
            let list = queues[l,default:[]]
            while offsets[l,default:0] < list.count {
                let c = list[offsets[l,default:0]]
                offsets[l,default:0] += 1
                if !c.channelID.isEmpty && channels.contains(c.channelID) { continue }
                guard result.consumed.insert(c.id).inserted else { continue }
                channels.insert(c.channelID)
                result.sources[c.id] = l
                counts[l,default:0] += 1
                selected.append(c)
                return true
            }
            return false
        }
        while selected.count < size {
            var progressed = false
            for l in FlowLane.shorts where selected.count < size && counts[l,default:0] < result.quotas[l,default:0] {
                if take(l) { progressed = true }
            }
            if !progressed && !FlowLane.shorts.contains(where:take) { break }
        }
        var previous = Array(recent.suffix(2))
        while !selected.isEmpty {
            let i = selected.firstIndex { $0.channelID.isEmpty || !previous.suffix(2).contains($0.channelID) } ?? 0
            let c = selected.remove(at:i)
            result.clips.append(c)
            if !c.channelID.isEmpty { previous.append(c.channelID) }
        }
        return result
    }
}
