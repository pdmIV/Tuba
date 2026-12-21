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
import SwiftUI
import Charts
import UniformTypeIdentifiers

struct FlowTasteView: View {
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @State private var interests:[String] = []

    var body: some View {
        let profile = library.flow.state.home
        let persona = profile.persona
        let slot = FlowProfile.slot(Date())
        List {
            Section {
                Label(persona.title,systemImage:persona.symbol).font(.title2.bold())
                Text(persona.summary).foregroundStyle(.secondary)
                ProgressView(value:Double(min(profile.interactions,250)),total:250) {
                    Text("Profile maturity")
                } currentValueLabel: {
                    Text("\(min(profile.interactions,250)) / 250 interactions")
                }
                if library.privateMode {
                    Label("Learning is paused",systemImage:"pause.circle").foregroundStyle(.secondary)
                }
            }
            Section("Taste shape") {
                let overall = traits(of:profile.general)
                let now = traits(of:profile.times[slot])
                Chart(overall.indices,id:\.self) { index in
                    BarMark(x:.value("Strength",overall[index].1),y:.value("Trait",overall[index].0))
                        .foregroundStyle(by:.value("Profile","Overall"))
                        .position(by:.value("Profile","Overall"))
                    if profile.timeCounts[slot] > 0 {
                        BarMark(x:.value("Strength",now[index].1),y:.value("Trait",now[index].0))
                            .foregroundStyle(by:.value("Profile","Right now"))
                            .position(by:.value("Profile","Right now"))
                    }
                }
                .chartXScale(domain:0.0...1.0)
                .chartXAxis {
                    AxisMarks(values:[0.0,0.5,1.0]) { AxisGridLine() }
                }
                .chartYScale(domain:overall.map { $0.0 })
                .frame(height:175)
                if profile.timeCounts[slot] == 0 {
                    Text("Keep watching around this time to build a time-of-day profile.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if library.flow.storageError {
                Text("Tuba couldn’t read your saved profile. Learning is paused to protect it.").foregroundStyle(.secondary)
            }
            Section {
                NavigationLink("Interests and searches") { FlowInterests() }
                NavigationLink("Channel memory") { FlowChannels() }
                NavigationLink("Music taste and mixes") { FlowMusicView() }
                NavigationLink("Manage profiles") { FlowManager() }
            }
            Section("Top interests") {
                if interests.isEmpty {
                    Text("Learning your interests").foregroundStyle(.secondary)
                } else {
                    let peak = interests.first.flatMap { profile.general.terms[$0] } ?? 1
                    ForEach(interests,id:\.self) { topic in
                        FlowTopicRow(topic:topic,share:profile.general.terms[topic,default:0]/max(0.001,peak))
                    }
                }
            }
            let channels = favoriteChannels(profile)
            if !channels.isEmpty {
                Section("Top channels") {
                    ForEach(channels,id:\.id) { channel in
                        Link(channel.title,destination:URL(string:"https://www.youtube.com/channel/" + channel.id)!)
                    }
                }
            }
        }
        .oledList()
        .navigationTitle("Your taste")
        .task(id:library.flow.revision) {
            let items = await Task.detached { profile.interests }.value
            if !Task.isCancelled { interests = items }
        }
    }

    private func traits(of vector:FlowWeights) -> [(String,Double)] {
        [("Pacing",vector.traits[1]),("Complexity",vector.traits[2]),("Length",vector.traits[0]),
         ("Live",vector.liveAffinity ?? 0),("Topic breadth",min(1,Double(vector.terms.count) / 50))]
    }

    private func favoriteChannels(_ profile:FlowProfile) -> [FeedChannel] {
        var names = profile.corpus?.labels ?? [:]
        for clip in library.data.history + library.data.liked + library.data.follows + library.data.saved {
            if !clip.channelID.isEmpty && !clip.channel.isEmpty { names[clip.channelID] = clip.channel }
        }
        for channel in account.subscriptions {
            if let id = channel.snippet.resourceId?.channelId { names[id] = channel.snippet.title }
        }
        return profile.channelScores.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.lazy.compactMap { entry -> FeedChannel? in
            guard let title = names[entry.key],
                  entry.key.range(of:"^UC[A-Za-z0-9_-]{22}$",options:.regularExpression) != nil else { return nil }
            return FeedChannel(id:entry.key,title:title)
        }.prefix(10).map { $0 }
    }
}

private struct FlowTopicRow:View {
    @Environment(Library.self) private var library
    let topic:String
    var share:Double?
    var body:some View {
        let key = FlowText.base(topic)
        let active = library.flow.state.home.preferences?.preferred.contains(key) == true
        HStack {
            VStack(alignment:.leading,spacing:4) {
                Text(FlowSpelling.surface(key,forms:library.flow.state.home.corpus?.displayForms ?? [:]))
                if let share { ProgressView(value:min(1,share)) }
            }
            Spacer()
            let count = library.flow.state.home.evidence(topic)
            if count > 0 { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            if active { Image(systemName:"arrow.up.circle.fill").foregroundStyle(.tint) }
            Menu {
                Button(active ? "Undo boost" : "Boost",systemImage:"arrow.up") {
                    library.flow.edit { $0.home.pick(key,boost:!active) }
                }
                Button("Block",systemImage:"nosign",role:.destructive) {
                    library.flow.edit { $0.home.block(key) }
                }
            } label: { Image(systemName:"ellipsis.circle").frame(minWidth:44,minHeight:44) }
            .disabled(library.privateMode)
            .accessibilityLabel("Manage \(key)")
        }
    }
}

private struct FlowInterests:View {
    @Environment(Library.self) private var library
    @AppStorage("flowDiscovery") private var discovery = false
    @State private var groups:[FlowGroup] = []
    @State private var queries:[String] = []
    @State private var text = ""
    var body:some View {
        let p = library.flow.state.home
        let prefs = p.preferences ?? FlowPreferences()
        List {
            Section {
                if !prefs.onboarded && p.general.terms.isEmpty {
                    NavigationLink("Choose starting interests") { FlowOnboarding() }
                }
                HStack {
                    TextField("Add an interest",text:$text)
                    Button("Boost") {
                        let label = String(text.trimmingCharacters(in:.whitespacesAndNewlines).prefix(80))
                        library.flow.edit { $0.home.pick(label,boost:true) }
                        text = ""
                    }.disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
                Toggle("Follow recent interests",isOn:Binding(get:{ prefs.followRecent },set:{ value in
                    library.flow.edit { $0.home.tastes { $0.followRecent = value } }
                }))
            } footer: {
                Text("Recent interests use titles from your active viewing days. They start affecting Home after 40 usable titles.")
            }
            if !prefs.preferred.isEmpty {
                Section("Your picks") {
                    let picks = prefs.preferred.sorted {
                        p.evidence($0) == p.evidence($1) ? $0 < $1 : p.evidence($0) > p.evidence($1)
                    }
                    ForEach(picks,id:\.self) { FlowTopicRow(topic:$0) }
                }
            }
            ForEach(groups.prefix(8)) { group in
                let labels = group.topics.filter { FlowText.table.specificity($0) >= 0.5 }
                let name = (labels.isEmpty ? group.topics : labels).prefix(3).map {
                    FlowSpelling.surface($0,forms:p.corpus?.displayForms ?? [:])
                }.joined(separator:" · ")
                Section(name.capitalized) {
                    ForEach(group.topics,id:\.self) { FlowTopicRow(topic:$0) }
                }
            }
            Section {
                if queries.isEmpty { Text("No searches suggested yet").foregroundStyle(.secondary) }
                ForEach(queries,id:\.self) { Text($0) }
            } header: { Text("Discovery searches") } footer: {
                Text(discovery ? "A preview of searches Tuba may use. Their order rotates." : "Preview only. Discovery is off.")
            }
            let cooled = FlowCooldown(p.cooledSubjects,now:Date())
            if !cooled.active.isEmpty {
                Section {
                    ForEach(cooled.active.map(\.key),id:\.self) { key in
                        HStack {
                            Text(FlowSpelling.surface(key,forms:p.corpus?.displayForms ?? [:]))
                            Spacer()
                            Button("Undo") { library.flow.edit { $0.home.cooledSubjects?[key] = nil } }
                        }
                    }
                } header: { Text("Marked as repetitive") } footer: {
                    Text("Home pauses this subject for half a week, then shows at most one video per page until the week ends.")
                }
            }
            if !prefs.blocked.isEmpty {
                Section("Blocked interests") {
                    ForEach(prefs.blocked.sorted(),id:\.self) { key in
                        HStack {
                            Text(FlowSpelling.surface(key,forms:library.flow.state.home.corpus?.displayForms ?? [:])); Spacer()
                            Button("Unblock") { library.flow.edit { $0.home.tastes { $0.blocked.remove(key) } } }
                        }
                    }
                }
            }
        }
        .disabled(library.privateMode)
        .navigationTitle("Interests")
        .oledList()
        .task(id:library.flow.revision) {
            let result = await Task.detached { (p.tasteGroups(),p.queries(now:Date(),seed:7)) }.value
            guard !Task.isCancelled else { return }
            groups = result.0
            queries = result.1
        }
    }
}

private struct FlowOnboarding:View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var picks:[String] = []
    @State private var categories = [String:[String]]()
    var body:some View {
        List {
            Text("Choose your favorites first. The first three picks get the strongest boost.")
            ForEach(categories.keys.sorted(),id:\.self) { name in
                DisclosureGroup(name) {
                    ForEach(categories[name] ?? [],id:\.self) { label in
                        Button {
                            if picks.contains(label) { picks.removeAll { $0 == label } }
                            else { picks.append(label) }
                        } label: {
                            HStack { Text(label); Spacer(); if picks.contains(label) { Image(systemName:"checkmark") } }
                        }
                    }
                }
            }
        }
        .navigationTitle("Starting interests")
        .toolbar {
            Button(picks.isEmpty ? "Skip" : "Done") {
                let selected = picks
                library.flow.edit { if $0.home.general.terms.isEmpty { $0.home.start(selected) } }
                dismiss()
            }
        }
        .task { categories = await Task.detached { FlowText.table.categories }.value }
        .oledList()
    }
}

private struct FlowChannels:View {
    @Environment(Library.self) private var library
    @State private var confirm = false
    var body:some View {
        let p = library.flow.state.home
        let memory = p.corpus ?? FlowCorpus()
        let blocked = p.preferences?.blockedChannels ?? []
        List {
            Section("Remembered channels") {
                if memory.labels.isEmpty { Text("No remembered channels yet").foregroundStyle(.secondary) }
                ForEach(memory.labels.keys.sorted(),id:\.self) { id in
                    if !blocked.contains(id) {
                        Menu(memory.labels[id] ?? id) {
                            Button("Forget") { library.flow.edit { $0.home.forget(id) } }
                            Button("Block",role:.destructive) { library.flow.edit { $0.home.tastes { $0.blockedChannels.insert(id) } } }
                        }
                    }
                }
                if !memory.labels.isEmpty {
                    Button("Clear channel memory",role:.destructive) { confirm = true }
                }
            }
            if !blocked.isEmpty {
                Section("Blocked channels") {
                    ForEach(blocked.sorted(),id:\.self) { id in
                        HStack {
                            Text(memory.labels[id] ?? id); Spacer()
                            Button("Unblock") { library.flow.edit { $0.home.tastes { $0.blockedChannels.remove(id) } } }
                        }
                    }
                }
            }
        }
        .disabled(library.privateMode)
        .confirmationDialog("Clear remembered channels?",isPresented:$confirm) {
            Button("Clear memory",role:.destructive) {
                library.flow.edit { state in
                    state.home.corpus?.profiles = [:]; state.home.corpus?.labels = [:]
                    state.home.corpus?.channelMemory = [:]
                    state.home.corpus?.memoryClearedAt = Int64(Date().timeIntervalSince1970*1000)
                    state.home.corpus?.coWatch = [:]; state.home.corpus?.lastStrong = nil
                }
            }
        }
        .oledList()
        .navigationTitle("Channel memory")
    }
}

private struct FlowMusicView:View {
    @Environment(Library.self) private var library
    @State private var surface = FlowMusic.Surface.quick
    @State private var tracks = [Clip]()
    @State private var collections = [[Clip]]()
    @State private var taste:FlowMusic.Taste?
    private let times = ["Weekday morning","Weekday afternoon","Weekday evening","Weekday night",
                         "Weekend morning","Weekend afternoon","Weekend evening","Weekend night"]
    var body:some View {
        let m = library.flow.state.music ?? FlowMusic()
        List {
            Section("Your listening") {
                if let taste {
                    LabeledContent("Profile",value:taste.maturity.replacingOccurrences(of:"_",with:" ").capitalized)
                    LabeledContent("Artists",value:String(taste.artists.count))
                    LabeledContent("Tracks",value:String(m.history.count))
                    LabeledContent("On repeat",value:String(taste.onRepeat))
                        .accessibilityIdentifier("music-on-repeat")
                }
                LabeledContent("Plays",value:String(m.plays))
                ProgressView(value:m.appetite) { Text("Discovery appetite") }
                let top = max(0.001,m.genreAffinity.values.max() ?? 1)
                ForEach(m.genreAffinity.sortedByWeight.prefix(8).map(\.key),id:\.self) { genre in
                    ProgressView(value:max(0,m.genreAffinity[genre,default:0]/top)) { Text(genre.capitalized) }
                }
            }
            if let taste {
                Section("Listening rhythm") {
                    let peak = Double(max(1,taste.rhythm.max() ?? 1))
                    ForEach(times.indices,id:\.self) { i in
                        VStack(alignment:.leading,spacing:4) {
                            LabeledContent(times[i],value:String(taste.rhythm[i]))
                                .accessibilityIdentifier("music-rhythm-\(i)")
                            ProgressView(value:Double(taste.rhythm[i]),total:peak)
                            if !taste.topGenres[i].isEmpty {
                                Text(taste.topGenres[i].joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                artistSection(m,taste)
            }
            Section {
                Picker("Mix",selection:$surface) {
                    ForEach(FlowMusic.Surface.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if tracks.isEmpty {
                    Text("Play videos marked Music or from a Topic channel to build a mix.").foregroundStyle(.secondary)
                }
                ForEach(tracks) { VideoCard(clip:$0,compact:true) }
            } header: { Text("From this device") }
            ForEach(collections.indices,id:\.self) { index in
                if !collections[index].isEmpty {
                    let name = index == 0 ? "Heavy rotation" : index == 1 ? "Rediscover" : "Daily mix \(index-1)"
                    Section(name) {
                        ForEach(collections[index]) { VideoCard(clip:$0,compact:true) }
                    }
                }
            }
        }
        .task(id:"\(surface.rawValue)-\(library.flow.revision)-\(library.privateMode)") {
            guard !library.privateMode else { tracks = []; collections = []; taste = nil; return }
            let mode = surface, hidden = library.data.hidden
            let candidates = library.data.saved + library.data.liked + library.data.history
            let result = await Task.detached {
                var seen = Set<String>()
                let items = (m.tracks.sorted { $0.key < $1.key }.map(\.value) + candidates).filter {
                    $0.musicTrack && !hidden.contains($0.id) && seen.insert($0.id).inserted
                }
                let now = Date()
                let groups = [m.heavy(now:now),m.rediscover(now:now)] + m.daily(now:now)
                let sets = groups.map { Array($0.filter { !hidden.contains($0.id) }.prefix(12)) }
                return (Array(m.mix(items,surface:mode,now:now).prefix(24)),sets,m.taste(now:now))
            }.value
            if !Task.isCancelled { tracks = result.0; collections = result.1; taste = result.2 }
        }
        .oledList()
        .navigationTitle("Music taste")
    }

    private func artistSection(_ m:FlowMusic,_ taste:FlowMusic.Taste) -> some View {
        Section("Artists") {
            ForEach(taste.artists.prefix(12),id:\.self) { key in
                let name = taste.names[key] ?? key
                Menu {
                    if m.artists[key]?.liked != true {
                        Button("Add to favorites") { library.flow.edit { $0.music?.favourite(key,display:name,enabled:true) } }
                    } else if m.artists[key]?.plays == 0 {
                        Button("Remove from favorites") { library.flow.edit { $0.music?.favourite(key,display:name,enabled:false) } }
                    }
                    Button("Less like this") { library.flow.edit { $0.music?.dislike(key,now:Date()) } }
                    Button("Block artist",role:.destructive) { library.flow.edit { $0.music?.block(key) } }
                } label: {
                    LabeledContent {
                        Text("\(m.artists[key]?.plays ?? 0) plays")
                    } label: {
                        Label(name,systemImage:m.artists[key]?.liked == true ? "heart.fill" : "music.mic")
                    }
                }
            }
            ForEach(m.blocked.sorted(),id:\.self) { key in
                Button("Unblock \(taste.names[key] ?? key)") { library.flow.edit { $0.music?.blocked.remove(key) } }
            }
        }.disabled(library.privateMode)
    }
}

private struct TasteDocument:FileDocument {
    static var readableContentTypes:[UTType] { [.json] }
    let bytes:Data
    init(_ data:Data) { bytes = data }
    init(configuration:ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw FlowArchive.Failure.invalid }
        bytes = data
    }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:bytes) }
}

private struct FlowManager:View {
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @State private var kind = FlowExchange.Kind.video
    @State private var importing = false
    @State private var exporting = false
    @State private var confirming = false
    @State private var replacement:FlowState?
    @State private var document:TasteDocument?
    @State private var status = ""
    @State private var busy = false
    var body:some View {
        List {
            Section {
                Button { bootstrap() } label: {
                    HStack {
                        Text("Use existing watch history")
                        Spacer()
                        if library.flow.state.historySeeded == true {
                            Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel("History imported successfully")
                        }
                    }
                }.disabled(library.data.history.isEmpty && account.imported.isEmpty)
            } footer: {
                Text("Use local history and up to 2,000 recent Takeout entries to learn title frequencies and recent interests. This copies data into the video profile until reset. No completion percentages are assumed.")
            }
            ForEach(FlowExchange.Kind.allCases) { type in
                Section(type.rawValue) {
                    Button("Export \(type.rawValue.lowercased()) profile") { export(type) }
                    Button("Import \(type.rawValue.lowercased()) profile") { kind = type; importing = true }
                    Button("Reset \(type.rawValue.lowercased()) profile",role:.destructive) {
                        kind = type; replacement = nil; confirming = true
                    }
                }
            }
            Text("Flow JSON includes personal interests and viewing data. Video and Shorts share a backup. Tuba-only caches and session state are excluded.").font(.footnote)
            if busy { ProgressView() }
            if !status.isEmpty { Text(status) }
        }
        .disabled(busy || library.privateMode || library.flow.storageError)
        .navigationTitle("Manage profiles")
        .oledList()
        .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:"Flow-\(kind.rawValue)") { result in
            if case .failure(let error) = result { status = error.localizedDescription }
            document = nil
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
            do { read(try result.get()) } catch { status = error.localizedDescription }
        }
        .confirmationDialog("Replace your \(kind.rawValue.lowercased()) profile?",isPresented:$confirming) {
            Button(replacement == nil ? "Reset profile" : "Replace profile",role:.destructive) {
                library.flow.replace(kind,with:replacement ?? FlowState())
                replacement = nil
                status = "Profile updated."
            }
            Button("Cancel",role:.cancel) { replacement = nil }
        }
    }
    private func bootstrap() {
        busy = true
        Task {
            defer { busy = false }
            await account.historyRestore?.value
            let history = library.data.history, records = Array(account.imported.prefix(2000))
            guard !history.isEmpty || !records.isEmpty else { return }
            library.flow.edit { state in
                let dated = Dictionary(records.map { ($0.id,$0.time) },uniquingKeysWith:max)
                var ids = Set<String>()
                let clips = (history + records.map(\.clip)).filter { ids.insert($0.id).inserted }
                state.bootstrap(clips,dated:dated)
                state.historySeeded = true
            }
            await library.flow.flush()
            status = library.flow.state.historySeeded == true && !library.flow.storageError ?
                "History processed locally." : "History couldn’t be processed."
        }
    }
    private func export(_ type:FlowExchange.Kind) {
        busy = true
        kind = type
        Task {
            defer { busy = false }
            await library.flow.drain()
            let snapshot = library.flow.state
            do {
                let data = try await Task.detached { try FlowExchange.export(snapshot,type) }.value
                document = TasteDocument(data)
                exporting = true
            } catch { status = error.localizedDescription }
        }
    }
    private func read(_ url:URL) {
        let type = kind
        busy = true
        Task {
            defer { busy = false }
            do {
                replacement = try await Task.detached {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try FlowExchange.read(Data(contentsOf:url,options:.mappedIfSafe),type)
                }.value
                confirming = true
            } catch { status = "Import failed. Your existing profile is unchanged. \(error.localizedDescription)" }
        }
    }
}
