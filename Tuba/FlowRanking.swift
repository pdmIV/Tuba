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
#if canImport(Accelerate)
import Accelerate
#endif

struct HomeRanking:Sendable {
    let refresh:UInt64

    private func freshness(_ age:Double) -> Double {
        guard age >= -86400 else { return 0 }
        return exp(-max(0,age) / (7 * 86400))
    }
    private func variation(_ id:String) -> Double {
        guard refresh != 0 else { return 0 }
        var hash = refresh
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        hash ^= hash >> 33
        hash = hash &* 0xff51afd7ed558ccd
        hash ^= hash >> 33
        return Double(hash % 1000) / 999 - 0.5
    }
    func multiplier(_ clip:Clip,age:Double) -> Double {
        1 + 0.10 * freshness(age) + 0.12 * variation(clip.id)
    }
    // Only promote within the strongest results and retain model order
    // within each group. A small pool can still rotate its first screen.
    static func refreshed(_ ranked:[Clip],previous:[Clip]) -> [Clip] {
        guard !previous.isEmpty,ranked.count > 1 else { return ranked }
        let old = Set(previous.map(\.id))
        let top = Set(previous.prefix(min(6,max(1,ranked.count / 2))).map(\.id))
        let pool = ranked.prefix(18)
        let fresh = pool.filter { !old.contains($0.id) }
        let alternatives = pool.filter { old.contains($0.id) && !top.contains($0.id) }
        let promoted = (fresh + alternatives).prefix(6)
        let ids = Set(promoted.map(\.id))
        return Array(promoted) + ranked.filter { !ids.contains($0.id) }
    }
    func order(_ clips:[Clip],now:Date) -> [Clip] {
        clips.enumerated().map { index,clip in
            (clip,Double(index) - 2 * freshness(clip.uploadAge(at:now)) + 5 * variation(clip.id),index)
        }.sorted { ($0.1,$0.2) < ($1.1,$1.2) }.map(\.0)
    }
}

struct FlowPreferences:Codable,Sendable {
    var preferred = Set<String>()
    var blocked = Set<String>()
    var blockedChannels = Set<String>()
    var onboarded = false
    var followRecent = true
    var featuredBadge: String?
}
struct FlowCandidate {
    let clip:Clip
    let score:Double
    let topic:String
    var unrelated = false
    var weights:[String:Double] = [:]
}
enum FlowDiversity {
    static func gate(_ input:[Clip],_ history:[String:FlowImpression],now:Date) -> [Clip] {
        let first = input.filter { clip in
            guard let e = history[clip.id] else { return true }
            return e.count < 2 || now.timeIntervalSince(e.date) >= 216000
        }
        guard first.count >= 25 else { return first }
        let kept = first.filter { clip in
            guard let e = history[clip.id] else { return true }
            return now.timeIntervalSince(e.date) >= 21600
        }
        return kept.count < 10 ? first : kept
    }
    static func rotate(_ queries:[String],recent:[Set<String>],corpus:FlowCorpus? = nil) -> [String] {
        let fresh = queries.filter { q in
            let terms = Set(FlowText.table.words(q,corpus:corpus))
            return !recent.contains { overlap($0,terms) > 0.4 }
        }
        return fresh.count >= 4 ? fresh : fresh + queries.filter { !fresh.contains($0) }
    }
    static func overlap(_ a:Set<String>,_ b:Set<String>) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        let (small,large) = a.count <= b.count ? (a,b) : (b,a)
        var common = 0
        for token in small where large.contains(token) { common += 1 }
        return Double(common)/Double(a.count+b.count-common)
    }
    static func order(_ input:[FlowCandidate],extraSlots:Int = 0,dropUnrelated:Bool = false,corpus:FlowCorpus? = nil) -> [Clip] {
        let distinct = Set(input.map(\.topic).filter { !$0.isEmpty }).count
        let limit = distinct <= 2 ? 6 : distinct <= 4 ? 4 : 3
        let slots = (distinct <= 4 ? 2 : 1) + extraSlots
        let peak = input.first?.score ?? 0
        var totals:[String:Double] = [:]
        for c in input {
            for (key,value) in c.weights { totals[FlowText.base(key),default:0] += value }
        }
        let top = Set(totals.sortedByWeight.prefix(3).map(\.key))
        var out:[Clip] = [], deferred:[Clip] = [], relaxed:[Clip] = []
        var titles:[String:Set<String>] = [:], topics:[String:Int] = [:]
        var explored = 0
        func tokens(_ title:String) -> Set<String> {
            if let hit = titles[title] { return hit }
            let words = Set(FlowText.table.words(title,corpus:corpus))
            titles[title] = words
            return words
        }
        func similar(_ clip:Clip,_ threshold:Double) -> Bool {
            let words = tokens(clip.title)
            return out.suffix(5).contains { overlap(words,tokens($0.title)) > threshold }
        }
        for c in input {
            if dropUnrelated && c.unrelated { continue }
            if out.count >= 20 { relaxed.append(c.clip); continue }
            let extra = !c.topic.isEmpty && !top.contains(c.topic) && explored < slots && peak > 0 && c.score >= peak*0.3
            if !c.unrelated && !out.contains(where:{$0.channelID == c.clip.channelID}) &&
                topics[c.topic,default:0] < limit+(extra ? 1 : 0) && !similar(c.clip,0.55) {
                out.append(c.clip)
                if !c.topic.isEmpty { topics[c.topic,default:0] += 1 }
                if extra { explored += 1 }
            } else if peak > 0 && c.score > peak*0.8 { deferred.append(c.clip) }
            else { relaxed.append(c.clip) }
        }
        for (group,window) in [(deferred,7),(relaxed,5)] {
            for c in group where out.suffix(window).filter({$0.channelID == c.channelID}).count < 2 && !similar(c,0.6) {
                out.append(c)
            }
        }
        return out
    }
}

// The live-interest model is independent of the player's livestream flag.
struct FlowEmbedding:Sendable {
    let rows:[String:Int]
    let scores:[Double]
    let bytes:[UInt8]
    let scales:[Float]
    let longest:Int
    let initialLengths:[Unicode.Scalar:Int]
    let unknown:Double
    static let shared:Self? = {
        #if FLOW_PORTABLE
        let url = URL(fileURLWithPath:"Tuba/FlowEmbedding.json")
        #else
        guard let url = Bundle.main.url(forResource:"FlowEmbedding",withExtension:"json") else { return nil }
        #endif
        guard let data = try? Data(contentsOf:url),let assets = try? JSONDecoder().decode([String:Data].self,from:data),
              let tsv = assets["pieces.tsv"],let table = assets["table.int4"],let scale = assets["scales.f32"],scale.count == 512 else { return nil }
        var rows:[String:Int] = [:], scores:[Double] = [], longest = 1
        var lengths = [Unicode.Scalar:Int]()
        for line in String(decoding:tsv,as:UTF8.self).split(separator:"\n") {
            guard let tab = line.lastIndex(of:"\t"),let score = Double(line[line.index(after:tab)...]) else { continue }
            let piece = String(line[..<tab])
            rows[piece] = scores.count
            scores.append(score)
            longest = max(longest,piece.unicodeScalars.count)
            if let first = piece.unicodeScalars.first {
                lengths[first] = max(lengths[first,default:0],piece.unicodeScalars.count)
            }
        }
        guard let low = scores.min(),table.count == scores.count * 64 else { return nil }
        let scales = scale.withUnsafeBytes { raw in
            (0..<128).map { Float(bitPattern:UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:4*$0,as:UInt32.self))) }
        }
        return Self(rows:rows,scores:scores,bytes:Array(table),scales:scales,longest:longest,initialLengths:lengths,unknown:low-10)
    }()
    private static let vectors = FlowMemo<[Float]?>(1024)
    private static let decoded = FlowMemo<[Float]?>(512)
    static func clearCaches() { vectors.clear(); decoded.clear() }
    func vector(_ title:String) -> [Float]? {
        guard title.utf8.count <= 512 else { return compute(title) }
        return Self.vectors.get(title) { compute(title) }
    }
    private func compute(_ title:String) -> [Float]? {
        var points:[Unicode.Scalar] = [], inside = false
        for p in title.precomposedStringWithCompatibilityMapping.unicodeScalars {
            switch p.properties.generalCategory {
            case .spaceSeparator,.lineSeparator,.paragraphSeparator,.control,.format: inside = false; continue
            default: break
            }
            if !inside { points.append("▁"); inside = true }
            points.append(p)
        }
        let n = points.count
        guard n > 0 else { return nil }
        var best = Array(repeating:-Double.infinity,count:n+1)
        var back = Array(repeating:0,count:n+1), row = Array(repeating:-1,count:n+1)
        best[0] = 0
        for start in points.indices {
            var piece = "", single = false
            let bound = points[start].isASCII ? (initialLengths[points[start]] ?? 1) : longest
            for i in start..<min(n,start+bound) {
                piece.unicodeScalars.append(points[i])
                guard let found = rows[piece] else { continue }
                if i == start { single = true }
                let score = best[start]+scores[found]
                if score > best[i+1] { best[i+1] = score; back[i+1] = start; row[i+1] = found }
            }
            if !single && best[start]+unknown > best[start+1] {
                best[start+1] = best[start]+unknown; back[start+1] = start; row[start+1] = -1
            }
        }
        var sums = Array(repeating:0,count:128), end = n, count = 0
        while end > 0 {
            let r = row[end]
            end = back[end]
            guard r >= 0 else { continue }
            count += 1
            for i in 0..<64 {
                let pair = Int(bytes[64*r+i])
                sums[2*i] += (pair>>4)-8
                sums[2*i+1] += (pair&15)-8
            }
        }
        guard count > 0 else { return nil }
        let vector = sums.indices.map { Float(sums[$0])*scales[$0]/Float(count) }
        let length = Float(sqrt(vector.reduce(0.0) { $0 + Double($1*$1) }))
        return length > 0 ? vector.map { $0/length } : nil
    }
    static func pack(_ v:[Float]) -> Data {
        Data(v.map { UInt8(bitPattern:Int8(max(-127,min(127,floor($0*127+0.5))))) })
    }
    static func unpack(_ data:Data) -> [Float]? {
        guard data.count == 128 else { return nil }
        return decoded.get(data.base64EncodedString()) { decodeVector(data) }
    }
    private static func decodeVector(_ data:Data) -> [Float]? {
        let values = data.map { Float(Int8(bitPattern:$0)) }
        let length = Float(sqrt(values.reduce(0.0){$0+Double($1*$1)}))
        return length > 0 ? values.map { $0/length } : nil
    }
}

struct FlowPlay:Codable,Sendable {
    let id:String
    let at:Date
    let vector:Data
    var influence:Double? = nil
}
struct FlowLive {
    let weighted:[([Float],Double)]
    init(_ plays:[FlowPlay]) {
        let days = Set(plays.map { Int($0.at.timeIntervalSince1970/86400) }).sorted(by:>)
        let ages = Dictionary(uniqueKeysWithValues:days.enumerated().map { ($1,$0) })
        weighted = plays.sorted { $0.at > $1.at }.prefix(400).compactMap { play -> ([Float],Double)? in
            guard let age = ages[Int(play.at.timeIntervalSince1970/86400)],age <= 40,
                  let v = FlowEmbedding.unpack(play.vector) else { return nil }
            return (v,exp2(-Double(age)/21) * min(1.2,max(0,play.influence ?? 1)))
        }
    }
    func strength(_ clip:Clip) -> Double? {
        guard weighted.count >= 40,let v = FlowEmbedding.shared?.vector(clip.title) else { return nil }
        var best = -1.0
        #if canImport(Accelerate)
        var products = [Float](repeating:0,count:v.count)
        #endif
        for (previous,weight) in weighted {
            var dot = 0.0
            #if canImport(Accelerate)
            // Keep the reference's Double reduction order and Float products.
            vDSP_vmul(previous,1,v,1,&products,1,vDSP_Length(v.count))
            for value in products { dot += Double(value) }
            #else
            for i in v.indices { dot += Double(previous[i]*v[i]) }
            #endif
            best = max(best,dot*weight)
        }
        return best
    }
}
