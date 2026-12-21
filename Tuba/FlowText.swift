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


struct FlowEvidence:Codable,Sendable {
    var positiveSignals = 0, watchSignals = 0, explicitSignals = 0
    var negativeSignals:Int?
    var positiveScore = 0.0
    var videoIds = [String](), channelIds = [String]()
    var firstSeenAt:Int64 = 0, lastSeenAt:Int64 = 0

    func earns(_ topic:String,mature:Bool) -> Bool {
        if let negativeSignals,negativeSignals > 0 && negativeSignals >= positiveSignals { return false }
        if explicitSignals > 0 { return true }
        if mature && !topic.contains(" ") && videoIds.count < 2 { return false }
        return watchSignals >= 2 || videoIds.count >= 2 || positiveScore >= 1.2 ||
            (positiveSignals >= 2 && positiveScore >= 0.5)
    }
    mutating func note(_ event:FlowAction,_ clip:Clip,now:Date) {
        let amount:Double = switch event {
        case .like: 2
        case .save: 1.2
        case .open: 0.2
        case .watch(let f,_): f >= 0.85 ? 1.5 : f >= 0.4 ? 1 : f >= 0.15 ? 0.35 : 0
        case .search: 0.25
        case .hide,.skip: 0
        }
        if event == .hide || event == .skip {
            negativeSignals = min(1000000000,negativeSignals ?? 0)+1
            return
        }
        guard amount > 0 else { return }
        positiveScore = min(50,positiveScore+amount*(clip.short ? 0.35 : 1))
        positiveSignals = min(1000000000,positiveSignals)+1
        if event.fraction >= 0.4 { watchSignals = min(1000000000,watchSignals)+1 }
        if event == .like || event == .save { explicitSignals = min(1000000000,explicitSignals)+1 }
        lastSeenAt = Int64(now.timeIntervalSince1970*1000)
        if firstSeenAt == 0 { firstSeenAt = lastSeenAt }
        if event != .search && !videoIds.contains(clip.id) { videoIds = Array((videoIds+[clip.id]).suffix(6)) }
        if !clip.channelID.isEmpty && !channelIds.contains(clip.channelID) {
            channelIds = Array((channelIds+[clip.channelID]).suffix(6))
        }
    }
}

struct FlowCorpus:Codable,Sendable {
    var languageProfile:String?
    var languageVotes:[String:Int]?
    mutating func vote(_ language:String) {
        var votes = languageVotes ?? [:]
        votes[language,default:0] += 1
        let total = votes.values.reduce(0,+)
        if total >= 200 {
            if let best = votes.sortedByWeight.first,Double(best.value) >= Double(total)*0.7 { languageProfile = best.key }
            votes.removeAll()
        }
        languageVotes = votes
    }
    var categoryAffinity:[String:Double]?
    var evidence:[String:FlowEvidence]?
    var ids = Set<String>()
    var frequency = [String:Int]()
    var documents = 0
    var profiles = [String:[String:Double]]()
    var affinities = [String:Double]()
    var formats = [String:Double]()
    var labels = [String:String]()
    var phrases = [String]()
    var recentQueries = [Set<String>]()
    var lanes = FlowYield()
    var coWatch = [String:[String:Int]]()
    var neighbours = [String:String]()
    var lastStrong:String?
    var lastStrongTime:Date?
    var lastTopics:[String:Date] = [:]

    func weight(_ key:String,_ base:Double) -> Double {
        guard documents >= 30 else { return base }
        let idf = log1p(Double(documents) / Double(1 + frequency[key,default:0]))
        return base * min(1,max(0.15,idf / log1p(Double(documents))))
    }
    func phrase(_ key:String) -> Bool {
        let words = key.split(separator:" ").map(String.init)
        let n = Double(documents), joint = Double(frequency[key,default:0])
        guard words.count == 2,n >= 10,joint >= 3 else { return false }
        let p = min(1,joint/n)
        let other = words.map { max(joint,Double(frequency[$0,default:0])) / n }
        return p >= 1 || log(p / (other[0]*other[1])) / -log(p) >= 0.5
    }
    mutating func document(_ id:String,terms:Set<String>) {
        guard !id.isEmpty,ids.insert(id).inserted else { return }
        documents += 1
        for key in terms { frequency[key,default:0] += 1 }
        if documents > 10000 {
            frequency = frequency.mapValues { $0/2 }.filter { $0.value > 0 }
            documents /= 2
        }
        if frequency.count > 20000 { frequency = frequency.strongest(16000) }
        if ids.count > 20000 { ids = Set(ids.sorted().suffix(15000)) }
    }
    static let categoryIDs = ["film & animation":"film","autos & vehicles":"autos","music":"music",
        "pets & animals":"pets","sports":"sports","travel & events":"travel","gaming":"gaming","people & blogs":"people",
        "comedy":"comedy","entertainment":"entertainment","news & politics":"news","howto & style":"howto",
        "education":"education","science & technology":"science","nonprofits & activism":"nonprofits"]
    func categoryFactor(_ category:String?) -> Double {
        guard let category,let id = Self.categoryIDs[category.lowercased()],let affinity = categoryAffinity else { return 1 }
        let total = affinity.values.reduce(0,+)
        guard total >= 20 else { return 1 }
        let mismatch = 1-min(1,affinity[id,default:0]/total/0.1)
        return 1-0.35*mismatch*(id == "people" ? 0.3 : id == "entertainment" ? 0.5 : 1)
    }
    mutating func learn(_ c:Clip,_ f:FlowFeatures,_ event:FlowAction,at now:Date) {
        if event.fraction > 0,let lang = f.language { vote(lang) }
        var signals = evidence ?? [:]
        for topic in Set(f.topics.sortedByWeight.prefix(5).map({ FlowText.base($0.key) })) {
            signals[topic,default:FlowEvidence()].note(event,c,now:now)
        }
        if signals.count > 500 {
            let kept = signals.sorted {
                let a = $0.value.positiveScore+Double($0.value.negativeSignals ?? 0)
                let b = $1.value.positiveScore+Double($1.value.negativeSignals ?? 0)
                return a == b ? $0.value.lastSeenAt > $1.value.lastSeenAt : a > b
            }.prefix(500)
            signals = Dictionary(uniqueKeysWithValues:kept.map { ($0.key,$0.value) })
        }
        evidence = signals
        guard event.weight > 0 else { return }
        if event != .search { document(c.id,terms:f.documentTerms) }
        if !c.short && event != .search && !f.formats.isEmpty {
            for key in formats.keys where !f.formats.contains(key) { formats[key,default:0] *= 0.99 }
            for key in f.formats { formats[key] = formats[key,default:0]*0.9+0.1 }
            formats = formats.filter { $0.value >= 0.01 }
        }
        if !c.short,(event == .like || event == .save || event.fraction >= 0.4),
           let value = c.category?.lowercased(),let id = Self.categoryIDs[value] {
            var categories = categoryAffinity ?? [:]
            categories[id,default:0] += 1
            categoryAffinity = categories.values.reduce(0,+) > 400 ? categories.mapValues { $0/2 } : categories
        }
        let top = f.topics.sortedByWeight.prefix(3).map { FlowText.base($0.key) }
        for (i,key) in top.enumerated() {
            if !c.short { lastTopics[key] = now }
            for other in top.dropFirst(i+1) where key != other {
                let pair = [key,other].sorted().joined(separator:"|")
                affinities[pair] = min(1,affinities[pair,default:0]+0.03)
            }
        }
        if affinities.count > 500 { affinities = affinities.strongest(300) }
        if lastTopics.count > 300 { lastTopics = lastTopics.filter { now.timeIntervalSince($0.value) < 604800 } }
        if event == .search { return }
        let channel = c.channelID
        guard !channel.isEmpty else { return }
        var topics = profiles[channel,default:[:]]
        for (key,w) in f.topics { topics[key] = topics[key,default:0]*0.9 + w*0.1 }
        for key in topics.keys where f.topics[key] == nil { topics[key,default:0] *= 0.98 }
        profiles[channel] = topics.filter { $0.value >= 0.05 }.strongest(15)
        if !c.channel.isEmpty { labels[channel] = c.channel }
        if profiles.count > 200 {
            let keep = Set(profiles.keys.sorted { profiles[$0]!.values.reduce(0,+) > profiles[$1]!.values.reduce(0,+) }.prefix(175))
            profiles = profiles.filter { keep.contains($0.key) }
            labels = labels.filter { keep.contains($0.key) }
        }
        if event.fraction >= 0.4 || event == .like || event == .save {
            if !c.short,let prior = lastStrong,prior != channel,let lastStrongTime,now.timeIntervalSince(lastStrongTime) < 1800 {
                coWatch[prior,default:[:]][channel,default:0] += 1
                if coWatch.count > 200 { coWatch = coWatch.filter { profiles[$0.key] != nil } }
            }
            if !c.short { lastStrong = channel; lastStrongTime = now }
            for key in f.topics.keys.sorted() where key.contains(" ") {
                phrases.removeAll { $0 == key }
                phrases.insert(key,at:0)
            }
            phrases = Array(phrases.prefix(100))
        }
    }
}

extension Dictionary where Key == String,Value:Comparable {
    var sortedByWeight:[Element] { sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value } }
    func strongest(_ limit:Int) -> Self {
        if count <= limit { return self }
        return Dictionary(uniqueKeysWithValues:sortedByWeight.prefix(limit).map { ($0.key,$0.value) })
    }
}

struct FlowText:Decodable,Sendable {
    struct Language:Decodable,Sendable {
        let functions,lists:[String:Set<String>]
        let own:[String:String]
        let uk,french,shared,italian,persian,urdu,ukrainian,other,vi:Set<String>
    }
    let language:Language?
    static let functionIndex:[String:[String]] = {
        var map = [String:[String]]()
        for (code,words) in table.language?.functions ?? [:] {
            for word in words { map[word,default:[]].append(code) }
        }
        return map
    }()
    static let ownIndex:[Character:String] = {
        var map = [Character:String]()
        for (code,letters) in table.language?.own ?? [:] { for ch in letters { map[ch] = code } }
        return map
    }()
    func detect(_ title:String) -> String? {
        guard !title.isEmpty,let data = language else { return nil }
        let folded = fold(title)
        var latin = 0, hangul = 0, kana = 0, han = 0, hindi = 0, arabic = 0, cyrillic = 0
        var persian = false, urdu = false, uk = false, other = false
        for ch in folded.unicodeScalars where ch.properties.isAlphabetic {
            switch ch.value {
            case 0...591,7680...7935: latin += 1
            case 0x3040...0x30ff: kana += 1
            case 0xac00...0xd7af,0x1100...0x11ff: hangul += 1
            case 0x3400...0x9fff: han += 1
            case 0x0900...0x097f: hindi += 1
            case 0x0600...0x06ff,0x0750...0x077f,0x08a0...0x08ff:
                arabic += 1
                if data.persian.contains(String(ch)) { persian = true }
                if data.urdu.contains(String(ch)) { urdu = true }
            case 0x0400...0x052f:
                cyrillic += 1
                if data.ukrainian.contains(String(ch)) { uk = true }
                if data.other.contains(String(ch)) { other = true }
            default: break
            }
        }
        if kana >= 2 { return "ja" }
        if hangul >= 2 { return "ko" }
        let words = folded.split { $0.isWhitespace }.map { piece in
            String(piece.drop(while:{ !$0.isLetter && !$0.isNumber && $0 != "'" }).reversed()
                .drop(while:{ !$0.isLetter && !$0.isNumber && $0 != "'" }).reversed())
        }
        if hangul+kana+han+hindi+arabic+cyrillic >= max(2,latin) {
            if kana > 0 { return "ja" }
            if han >= 2 { return "zh" }
            if hindi >= 2 { return "hi" }
            if arabic >= 2 { return urdu ? nil : persian ? "fa" : "ar" }
            if cyrillic >= 2 && !other { return uk || !data.uk.isDisjoint(with:words) ? "uk" : "ru" }
            return nil
        }
        var points = [String:Int](), hits = [String:Int](), vietnamese = 0
        for word in words {
            if !word.utf8.allSatisfy({$0 < 128}) {
                if word.contains(where:{ ("Ạ"..."ỹ").contains(String($0)) || data.vi.contains(String($0)) }) { vietnamese += 1 }
                if let lang = word.lazy.compactMap({ Self.ownIndex[$0] }).first {
                    points[lang,default:0] += 2; hits[lang,default:0] += 1
                }
            }
            var codes = Self.functionIndex[word] ?? []
            if codes.isEmpty,let idx = word.firstIndex(of:"'"),word.index(after:idx) < word.endIndex {
                let prefix = String(word[..<idx])
                if data.french.contains(prefix) { codes = ["fr"] }
                if data.italian.contains(prefix) { codes = ["it"] }
                if data.shared.contains(prefix) { codes = ["fr","it"] }
            }
            for code in codes { points[code,default:0] += codes.count == 1 ? 2 : 1; hits[code,default:0] += 1 }
        }
        if vietnamese >= 2 { return "vi" }
        let ranked = points.sortedByWeight
        guard let best = ranked.first,hits[best.key,default:0] >= 2,
              best.value-(ranked.dropFirst().first?.value ?? 0) >= 2 else { return nil }
        return best.key
    }
    struct Domain:Decodable,Sendable { let domain:String; let contextWords:[String] }
    let keys,han,expressions:[String:String]
    let zipf:[String:Int]
    let stop,never,short,phrases,channels,fast,slow,sponsor,spam,noise:Set<String>
    let domains:[String:[Domain]]
    let formats,categories:[String:[String]]
    private static let empty = Self(language:nil,keys:[:],han:[:],expressions:[:],zipf:[:],stop:[],never:[],short:[],
                                    phrases:[],channels:[],fast:[],slow:[],sponsor:[],spam:[],noise:[],
                                    domains:[:],formats:[:],categories:[:])
    static let table:Self = {
        #if FLOW_PORTABLE
        let url = URL(fileURLWithPath:"Tuba/FlowVocabulary.json")
        #else
        guard let url = Bundle.main.url(forResource:"FlowVocabulary",withExtension:"json") else { return empty }
        #endif
        return (try? JSONDecoder().decode(Self.self,from:Data(contentsOf:url))) ?? empty
    }()
    static let formatMap:[String:String] = {
        var result = [String:String]()
        for (key,list) in table.formats { for item in list { result[item] = key } }
        return result
    }()
    static func base(_ key:String) -> String { String(key.prefix { $0 != ":" }) }
    func specificity(_ term:String) -> Double {
        let terms = Self.base(term).split(separator:" ")
        guard !terms.isEmpty else { return 1 }
        let product = terms.reduce(1.0) { value,term in
            value * min(1,max(0.05,(5.5 - Double(zipf[String(term),default:0])/10)/1.5))
        }
        return pow(product,1/Double(terms.count))
    }
    func resolve(_ word:String,context:Set<String>) -> String {
        guard let entries = domains[word] else { return word }
        let scored = entries.map { rule in
            (rule.domain,rule.contextWords.filter { hint in
                context.contains { $0.hasPrefix(hint) || hint.hasPrefix($0) }
            }.count)
        }.sorted { $0.1 > $1.1 }
        guard let winner = scored.first,winner.1 > 0 else { return word }
        let next = scored.dropFirst().first?.1 ?? 0
        return next == 0 || Double(winner.1) >= 1.5*Double(next)+1 ? word+":"+winner.0 : word
    }
    func fold(_ input:String) -> String {
        if input.utf8.allSatisfy({$0<128}) { return input.lowercased().replacingOccurrences(of:"\u{60}",with:"'") }
        let lower = input.replacingOccurrences(of:"İ",with:"i").replacingOccurrences(of:"’",with:"'")
            .precomposedStringWithCompatibilityMapping.lowercased()
        if lower.unicodeScalars.contains(where:{ (0x3040...0x30ff).contains($0.value) }) { return lower }
        return lower.map { han[String($0)] ?? String($0) }.joined()
    }
    private static let boundaries = try? NSRegularExpression(pattern:"\\b",options:.useUnicodeWordBoundaries)
    func segments(_ input:String) -> [String] {
        if input.isEmpty { return [] }
        let lower = fold(input)
        if lower.utf8.allSatisfy({ $0 < 128 }) {
            return lower.utf8.split { !(97...122).contains($0) && !(48...57).contains($0) }.map { String(decoding:$0,as:UTF8.self) }
        }
        if lower.unicodeScalars.contains(where:{ (0x3040...0x9fff).contains($0.value) || (0x0e00...0x0eff).contains($0.value) }) {

            // Use the same ICU boundary operation in the replay and the app.
            let range = NSRange(lower.startIndex...,in:lower)
            guard let boundaries = Self.boundaries else { return [] }
            var pieces = [String](), previous = lower.startIndex
            for m in boundaries.matches(in:lower,range:range) {
                guard let end = Range(m.range,in:lower)?.lowerBound else { continue }
                let piece = lower[previous..<end]
                if piece.contains(where:\.isLetter) { pieces.append(String(piece)) }
                previous = end
            }
            return pieces
        }
        return lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    func pieces(_ input:String) -> [String] {
        // Punctuation separates runs before expressions or two/three-word phrases are formed.
        // Keep a boundary token rather than silently joining the words on its two sides.
        if input.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || $0 == 32 }) { return segments(input) }
        var out:[String] = []
        for run in input.split(whereSeparator:{ c in
            !c.isLetter && !c.isNumber && !c.isWhitespace && !"-.'&+#’".contains(c)
        }) {
            if !out.isEmpty { out.append("") }
            out += segments(String(run))
        }
        return out
    }
    func chunks(_ input:String,profile:String = "en",detected:String? = nil,pieces supplied:[String]? = nil) -> [[String]] {
        let all = supplied ?? pieces(input)
        guard !all.isEmpty else { return [] }
        let global = language?.lists[profile] ?? []
        let local = language?.lists[detected ?? detect(input) ?? profile] ?? []
        var result = [[String]](), current = [String]()
        func close() { if !current.isEmpty { result.append(current); current = [] } }
        var i = 0
        while i < all.count {
            let raw = all[i]
            if raw.isEmpty { close(); i += 1; continue }
            if i+1 < all.count,let match = expressions[raw+" "+all[i+1]] {
                current.append(match); i += 2; continue
            }
            i += 1
            let cjk = raw.unicodeScalars.allSatisfy { (0x0e00...0x0eff).contains($0.value) || (0x3040...0x9fff).contains($0.value) }
            guard raw.count <= 40, raw.count >= 3 || short.contains(raw) || (cjk && raw.count >= 2),
                  raw.contains(where:\.isLetter), !stop.contains(raw),!global.contains(raw),!local.contains(raw),
                  Self.formatMap[raw] == nil else { close(); continue }
            let key = keys[raw] ?? raw
            if noise.contains(raw) { close(); continue }
            current.append(key)
        }
        close()
        return result
    }
    func words(_ input:String) -> [String] { chunks(input).flatMap{$0} }

    // NeuroTokenizer.keysOf keeps words in the same chunk together for an explicit pick.
    func pickKeys(_ label:String) -> [String] {
        let topics = chunks(label).map { $0.joined(separator:" ") }
        guard topics.isEmpty else { return topics }
        let fallback = key(fold(label))
        return fallback.isEmpty ? [] : [fallback]
    }
}
