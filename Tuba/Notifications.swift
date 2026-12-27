import Foundation
import Observation
import SwiftUI

struct ChannelNotificationRule: Codable, Hashable, Sendable {
    var uploads = true
    var livestreams = true

    var enabled:Bool { uploads || livestreams }
}

struct AppNotification: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case upload = "Uploads"
        case livestream = "Live"
        case reply = "Replies"

        var symbol:String {
            switch self {
            case .upload: "play.rectangle.fill"
            case .livestream: "dot.radiowaves.left.and.right"
            case .reply: "arrowshape.turn.up.left.fill"
            }
        }
    }

    let id:String
    let kind:Kind
    let clip:Clip
    let title:String
    let subtitle:String
    var snippet:String?
    var timestamp:Date?
}

enum NotificationFilter: String, CaseIterable, Hashable {
    case all = "All"
    case uploads = "Uploads"
    case live = "Live"
    case replies = "Replies"

    func matches(_ item:AppNotification) -> Bool {
        switch self {
        case .all: true
        case .uploads: item.kind == .upload
        case .live: item.kind == .livestream
        case .replies: item.kind == .reply
        }
    }
}

enum CommentReplyParser {
    private struct ThreadResponse:Decodable {
        struct Thread:Decodable {
            struct Snippet:Decodable {
                let videoId:String?
                let totalReplyCount:Int?
                let topLevelComment:Comment?
            }
            struct Replies:Decodable {
                let comments:[Comment]?
            }
            let id:String
            let snippet:Snippet
            let replies:Replies?
        }
        let items:[Thread]?
    }
    private struct CommentsResponse:Decodable {
        let items:[Comment]?
    }
    private struct Comment:Decodable {
        struct Snippet:Decodable {
            let authorDisplayName:String?
            let authorChannelId:AuthorChannel?
            let textOriginal:String?
            let textDisplay:String?
            let publishedAt:String?
        }
        struct AuthorChannel:Decodable { let value:String? }
        let id:String
        let snippet:Snippet
    }

    private static func notification(from reply:Comment,videoID:String,ownChannelID:String) -> AppNotification? {
        if !ownChannelID.isEmpty,reply.snippet.authorChannelId?.value == ownChannelID { return nil }
        let author = reply.snippet.authorDisplayName ?? "YouTube"
        let text = (reply.snippet.textOriginal ?? reply.snippet.textDisplay ?? "")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let published = reply.snippet.publishedAt.flatMap(Clip.publication)
        let clip = Clip(id:videoID,title:"Comment reply")
        return AppNotification(
            id:"reply:" + reply.id,
            kind:.reply,
            clip:clip,
            title:"\(author) replied",
            subtitle:author,
            snippet:text,
            timestamp:published
        )
    }

    static func parse(_ data:Data,ownChannelID:String) throws -> [AppNotification] {
        let decoded = try JSONDecoder().decode(ThreadResponse.self,from:data)
        var results:[AppNotification] = []
        for thread in decoded.items ?? [] {
            guard let videoID = thread.snippet.videoId,Clip.valid(videoID) else { continue }
            for reply in thread.replies?.comments ?? [] {
                if let item = notification(from:reply,videoID:videoID,ownChannelID:ownChannelID) {
                    results.append(item)
                }
            }
        }
        return results
    }

    static func threadsNeedingFullReplies(_ data:Data,limit:Int = 5) throws -> [(id:String,videoID:String)] {
        let decoded = try JSONDecoder().decode(ThreadResponse.self,from:data)
        var targets:[(id:String,videoID:String)] = []
        for thread in decoded.items ?? [] {
            guard let videoID = thread.snippet.videoId,Clip.valid(videoID) else { continue }
            let embedded = thread.replies?.comments?.count ?? 0
            let total = thread.snippet.totalReplyCount ?? embedded
            if total > embedded {
                targets.append((thread.id,videoID))
                if targets.count >= limit { break }
            }
        }
        return targets
    }

    static func parseThreadReplies(_ data:Data,videoID:String,ownChannelID:String) throws -> [AppNotification] {
        guard Clip.valid(videoID) else { return [] }
        let decoded = try JSONDecoder().decode(CommentsResponse.self,from:data)
        return (decoded.items ?? []).compactMap { notification(from:$0,videoID:videoID,ownChannelID:ownChannelID) }
    }

    static func parseInbox(_ data:Data,now:Date = Date()) throws -> [AppNotification] {
        guard !data.isEmpty,data.count <= 8_000_000,
              let root = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return [] }
        var results:[AppNotification] = []
        var seen = Set<String>()
        var stack:[Any] = [root]
        while let current = stack.popLast() {
            if let list = current as? [Any] {
                for item in list.reversed() where item is ObjectMap || item is [Any] { stack.append(item) }
                continue
            }
            guard let map = current as? ObjectMap else { continue }
            if let renderer = map["notificationRenderer"] as? ObjectMap {
                let message = FeedParser.text(renderer["shortMessage"]).trimmingCharacters(in:.whitespacesAndNewlines)
                let endpoint = renderer["navigationEndpoint"] as? ObjectMap
                let webURL = (FeedParser.first("url",in:endpoint?["commandMetadata"]) as? String)
                    ?? (FeedParser.first("url",in:endpoint) as? String)
                    ?? ""
                let urlParts = webURL.isEmpty ? nil : URLComponents(string:webURL.hasPrefix("http") ? webURL : "https://www.youtube.com" + webURL)
                let queryItems = urlParts?.queryItems ?? []
                let lc = queryItems.first(where:{ $0.name == "lc" })?.value ?? ""
                let videoID = (FeedParser.first("videoId",in:endpoint?["watchEndpoint"]) as? String)
                    ?? queryItems.first(where:{ $0.name == "v" })?.value
                    ?? ""
                guard Clip.valid(videoID),!message.isEmpty else { continue }
                let lower = message.lowercased()
                if lower.contains("liked your comment") { continue }
                let isReply = !lc.isEmpty
                    || lower.contains("replied")
                    || lower.contains("mentioned you")
                guard isReply else { continue }
                let notificationID = (renderer["notificationId"] as? String) ?? "\(videoID)-\(message)"
                let id = !lc.isEmpty ? "reply:" + lc : "reply:inbox:" + notificationID
                guard seen.insert(id).inserted else { continue }

                let sentTime = FeedParser.text(renderer["sentTimeText"])
                let timestamp:Date?
                if sentTime.localizedCaseInsensitiveContains("just now") {
                    timestamp = now
                } else {
                    let age = Following.age(sentTime)
                    timestamp = age == Int.max ? nil : now.addingTimeInterval(-Double(age))
                }

                let title:String
                let subtitle:String
                let snippet:String?
                if let colon = message.range(of:": ") {
                    let prefix = String(message[..<colon.lowerBound]).trimmingCharacters(in:.whitespacesAndNewlines)
                    let rest = String(message[colon.upperBound...])
                        .trimmingCharacters(in:CharacterSet(charactersIn:"\"“”").union(.whitespacesAndNewlines))
                    title = prefix.isEmpty ? "Comment reply" : prefix
                    if let repliedRange = prefix.range(of:" replied",options:.caseInsensitive) {
                        subtitle = String(prefix[..<repliedRange.lowerBound]).trimmingCharacters(in:.whitespacesAndNewlines)
                    } else {
                        subtitle = prefix.isEmpty ? "YouTube" : prefix
                    }
                    snippet = rest.isEmpty ? nil : rest
                } else {
                    title = message
                    if let repliedRange = message.range(of:" replied",options:.caseInsensitive) {
                        subtitle = String(message[..<repliedRange.lowerBound]).trimmingCharacters(in:.whitespacesAndNewlines)
                    } else {
                        subtitle = "YouTube"
                    }
                    snippet = nil
                }
                results.append(AppNotification(
                    id:id,
                    kind:.reply,
                    clip:Clip(id:videoID,title:"Comment reply"),
                    title:title,
                    subtitle:subtitle.isEmpty ? "YouTube" : subtitle,
                    snippet:snippet,
                    timestamp:timestamp
                ))
                continue
            }
            for key in map.keys.sorted().reversed() where !["trackingParams","topbar"].contains(key) {
                if let value = map[key],value is ObjectMap || value is [Any] { stack.append(value) }
            }
        }
        return results
    }
}

extension YouTubeAccount {
    func commentReplies() async throws -> [AppNotification] {
        guard connected,let channelID = channel?.id,!channelID.isEmpty else { return [] }
        let data = try await api("commentThreads",[
            "part":"snippet,replies",
            "allThreadsRelatedToChannelId":channelID,
            "textFormat":"plainText",
            "order":"time",
            "maxResults":"50"
        ])
        var results = try CommentReplyParser.parse(data,ownChannelID:channelID)
        // YouTube's commentThreads endpoint truncates embedded replies at 5 per thread.
        let truncated = (try? CommentReplyParser.threadsNeedingFullReplies(data,limit:5)) ?? []
        for target in truncated {
            guard !Task.isCancelled else { break }
            if let repliesData = try? await api("comments",[
                "part":"snippet",
                "parentId":target.id,
                "textFormat":"plainText",
                "maxResults":"50"
            ]), let expanded = try? CommentReplyParser.parseThreadReplies(repliesData,videoID:target.videoID,ownChannelID:channelID) {
                results += expanded
            }
        }
        var seen = Set<String>()
        return results.filter { seen.insert($0.id).inserted }
    }
}

@MainActor @Observable
final class NotificationCenterStore {
    private static let rulesKey = "channelNotificationRules"
    private static let itemsKey = "appNotifications"
    private static let seenKey = "seenNotificationIDs"
    private static let repliesKey = "notifyCommentReplies"

    private let defaults:UserDefaults?
    private(set) var rules:[String:ChannelNotificationRule] = [:]
    private var archiveLoaded = false
    private(set) var items:[AppNotification] = []
    private(set) var seenIDs:Set<String> = []
    private(set) var refreshing = false
    private(set) var lastUpdated:Date?
    var problem:String?

    var notifyCommentReplies:Bool {
        didSet { defaults?.set(notifyCommentReplies,forKey:Self.repliesKey) }
    }

    var unreadCount:Int {
        items.reduce(0) { $0 + (seenIDs.contains($1.id) ? 0 : 1) }
    }

    init(ephemeral:Bool,storage:UserDefaults = .standard,deferArchive:Bool = false) {
        defaults = ephemeral ? nil : storage
        notifyCommentReplies = defaults?.object(forKey:Self.repliesKey) as? Bool ?? true
        if let data = defaults?.data(forKey:Self.rulesKey),
           let decoded = try? JSONDecoder().decode([String:ChannelNotificationRule].self,from:data) {
            rules = decoded
        }
        if !deferArchive { ensureArchive() }
    }

    func loadArchive() async {
        guard !archiveLoaded else { return }
        guard let data = defaults?.data(forKey:Self.itemsKey) else { installArchive([]); return }
        let decoded = await Task.detached(priority:.utility) {
            try? JSONDecoder().decode([AppNotification].self,from:data)
        }.value
        guard !archiveLoaded else { return }
        installArchive(decoded ?? [])
    }

    private func ensureArchive() {
        guard !archiveLoaded else { return }
        let decoded = defaults?.data(forKey:Self.itemsKey).flatMap { try? JSONDecoder().decode([AppNotification].self,from:$0) }
        installArchive(decoded ?? [])
    }

    private func installArchive(_ decoded:[AppNotification]) {
        archiveLoaded = true
        items = decoded
        seenIDs = Set(defaults?.array(forKey:Self.seenKey) as? [String] ?? [])
    }

    func reloadFromDefaults() {
        guard let defaults else { return }
        notifyCommentReplies = defaults.object(forKey: Self.repliesKey) as? Bool ?? true
        if let data = defaults.data(forKey: Self.rulesKey),
           let decoded = try? JSONDecoder().decode([String: ChannelNotificationRule].self, from: data) {
            rules = decoded
        }
    }

    func rule(for channelID:String) -> ChannelNotificationRule {
        rules[channelID] ?? ChannelNotificationRule()
    }

    func setRule(_ rule:ChannelNotificationRule,for channelID:String) {
        guard !channelID.isEmpty else { return }
        rules[channelID] = rule
        persistRules()
    }

    func setAll(_ rule:ChannelNotificationRule,for channels:[FeedChannel]) {
        for channel in channels where !channel.id.isEmpty {
            rules[channel.id] = rule
        }
        persistRules()
    }

    func markRead(_ id:String) {
        ensureArchive()
        guard seenIDs.insert(id).inserted else { return }
        persistSeen()
    }

    func markAllRead() {
        ensureArchive()
        seenIDs.formUnion(items.map(\.id))
        persistSeen()
    }

    func merge(_ incoming:[AppNotification],limit:Int = 100) {
        ensureArchive()
        var byID:[String:AppNotification] = [:]
        for item in items { byID[item.id] = item }
        for item in incoming { byID[item.id] = item }
        items = Array(byID.values.sorted { left,right in
            if (left.kind == .livestream) != (right.kind == .livestream) {
                return left.kind == .livestream
            }
            return (left.timestamp ?? .distantPast) > (right.timestamp ?? .distantPast)
        }.prefix(limit))
        defaults?.set(try? JSONEncoder().encode(items),forKey:Self.itemsKey)
    }

    func channels(follows:[Clip],subscriptions:[ChannelPage.Entry]) -> [FeedChannel] {
        var seen = Set<String>()
        var result:[FeedChannel] = []
        for entry in subscriptions {
            if let id = entry.snippet.resourceId?.channelId,!id.isEmpty,seen.insert(id).inserted {
                result.append(FeedChannel(id:id,title:entry.snippet.title))
            }
        }
        for clip in follows where !clip.channelID.isEmpty && seen.insert(clip.channelID).inserted {
            result.append(FeedChannel(id:clip.channelID,title:clip.channel))
        }
        return result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func refresh(account:YouTubeAccount,follows:[Clip],privateMode:Bool = false) async {
        ensureArchive()
        guard !refreshing else { return }
        if TubaApp.testing {
            lastUpdated = Date()
            return
        }
        refreshing = true
        problem = nil
        defer { refreshing = false }

        let targets = Array(channels(follows:follows,subscriptions:account.subscriptions)
            .filter { rule(for:$0.id).enabled }
            .prefix(12))

        var collected:[AppNotification] = []
        var anyFailed = false

        if !targets.isEmpty {
            let work = targets.map { ($0,rule(for:$0.id)) }
            let cutoff = Date().addingTimeInterval(-14 * 86_400)
            let channelResults = await withTaskGroup(of:([AppNotification],Bool).self) { group in
                var pending = work.makeIterator()
                func enqueueNext() {
                    guard let (channel,pref) = pending.next() else { return }
                    group.addTask {
                        var rows:[AppNotification] = []
                        var failed = false
                        if pref.uploads {
                            do {
                                let page = try await Catalog.shared.page(.channel(channel.id))
                                for raw in page.clips.prefix(3) where raw.live != true {
                                    var clip = raw
                                    if clip.channel.isEmpty { clip.channel = channel.title }
                                    if clip.channelID.isEmpty { clip.channelID = channel.id }
                                    let age = clip.uploadAge(at:Date())
                                    if age <= 14 * 86_400 || age == Double(Int.max) {
                                        let stamp = clip.published ?? (age == Double(Int.max) ? nil : Date().addingTimeInterval(-age))
                                        if let stamp,stamp < cutoff { continue }
                                        rows.append(AppNotification(
                                            id:"upload:" + clip.id,
                                            kind:.upload,
                                            clip:clip,
                                            title:clip.title,
                                            subtitle:channel.title,
                                            timestamp:stamp
                                        ))
                                    }
                                }
                            } catch {
                                failed = true
                            }
                        }
                        if pref.livestreams {
                            do {
                                let page = try await Catalog.shared.page(.channelStreams(channel.id))
                                for raw in page.clips where raw.live == true {
                                    var clip = raw
                                    if clip.channel.isEmpty { clip.channel = channel.title }
                                    if clip.channelID.isEmpty { clip.channelID = channel.id }
                                    rows.append(AppNotification(
                                        id:"live:" + clip.id,
                                        kind:.livestream,
                                        clip:clip,
                                        title:clip.title,
                                        subtitle:"\(channel.title) · Live now",
                                        timestamp:clip.published ?? Date()
                                    ))
                                }
                            } catch {
                                failed = true
                            }
                        }
                        return (rows,failed)
                    }
                }
                for _ in 0..<4 { enqueueNext() }
                var all:[AppNotification] = []
                var failed = false
                for await (rows,didFail) in group {
                    all += rows
                    if didFail { failed = true }
                    enqueueNext()
                }
                return (all,failed)
            }
            collected += channelResults.0
            anyFailed = channelResults.1
        }

        if account.connected && notifyCommentReplies {
            do {
                collected += try await account.commentReplies()
            } catch {
                anyFailed = true
            }
        }
        if !privateMode && account.homeSession.identifier != nil && notifyCommentReplies {
            do {
                let inboxData = try await account.homeSession.notificationInbox(channel:account.channel?.id)
                collected += try CommentReplyParser.parseInbox(inboxData)
            } catch {
                anyFailed = true
            }
        }

        guard !Task.isCancelled else { return }
        if !collected.isEmpty {
            merge(collected)
        }
        if anyFailed && collected.isEmpty && items.isEmpty {
            problem = "Couldn’t load notifications. Pull down to try again."
        }
        lastUpdated = Date()
    }

    private func persistRules() {
        defaults?.set(try? JSONEncoder().encode(rules),forKey:Self.rulesKey)
    }

    private func persistSeen() {
        defaults?.set(Array(seenIDs.suffix(300)),forKey:Self.seenKey)
    }
}

struct ChannelAlertButton: View {
    @Environment(Library.self) private var library
    let clip:Clip

    var body:some View {
        if !clip.channelID.isEmpty {
            let store = library.notifications
            let current = store.rule(for:clip.channelID)
            Menu {
                Toggle("New uploads",isOn:Binding(
                    get:{ store.rule(for:clip.channelID).uploads },
                    set:{ value in
                        var updated = store.rule(for:clip.channelID)
                        updated.uploads = value
                        store.setRule(updated,for:clip.channelID)
                    }
                ))
                Toggle("Livestreams",isOn:Binding(
                    get:{ store.rule(for:clip.channelID).livestreams },
                    set:{ value in
                        var updated = store.rule(for:clip.channelID)
                        updated.livestreams = value
                        store.setRule(updated,for:clip.channelID)
                    }
                ))
            } label: {
                Image(systemName:current.enabled ? "bell.fill" : "bell.slash")
                    .font(.subheadline.weight(.semibold))
                    .frame(width:36,height:36)
                    .background(.quaternary,in:Circle())
            }
            .accessibilityLabel(current.enabled ? "Notifications enabled" : "Notifications muted")
        }
    }
}

struct NotificationsView: View {
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @Environment(Playback.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var filter:NotificationFilter = .all

    private var filtered:[AppNotification] {
        library.notifications.items.filter(filter.matches)
    }

    var body:some View {
        let store = library.notifications
        let tracked = store.channels(follows:library.data.follows,subscriptions:account.subscriptions)
        NavigationStack {
            List {
                Group {
                    Picker("Filter",selection:$filter) {
                        ForEach(NotificationFilter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    NavigationLink {
                        NotificationSettingsView()
                    } label: {
                        HStack {
                            Label("Manage alerts",systemImage:"bell.badge")
                            Spacer()
                            Text("\(tracked.filter { store.rule(for:$0.id).enabled }.count) channels")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    if let problem = store.problem {
                        Text(problem).font(.callout).foregroundStyle(.secondary)
                    }

                    if store.refreshing && filtered.isEmpty {
                        HStack { Spacer(); ProgressView("Checking updates…"); Spacer() }
                            .padding(.vertical,16)
                    } else if filtered.isEmpty {
                        ContentUnavailableView {
                            Label("No notifications",systemImage:"bell.slash")
                        } description: {
                            if tracked.isEmpty && !account.connected {
                                Text("Follow channels locally or sign in to YouTube to see new uploads, livestreams and comment replies.")
                            } else {
                                Text("Pull down to check for new uploads, livestreams and replies.")
                            }
                        }
                    } else {
                        ForEach(filtered) { item in
                            let unread = !store.seenIDs.contains(item.id)
                            Button {
                                store.markRead(item.id)
                                dismiss()
                                player.play(item.clip)
                            } label: {
                                NotificationRow(item:item,unread:unread)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }.tubaRowBackground()
            }
            .oledList()
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    if store.unreadCount > 0 {
                        Button("Mark all read") { store.markAllRead() }
                    }
                }
                ToolbarItem(placement:.topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable {
                await store.refresh(account:account,follows:library.data.follows,privateMode:library.privateMode)
            }
            .task {
                if store.lastUpdated == nil && !library.privateMode {
                    await store.refresh(account:account,follows:library.data.follows,privateMode:library.privateMode)
                }
            }
        }
        .presentationDetents([.medium,.large])
    }
}

private struct NotificationRow: View {
    let item:AppNotification
    let unread:Bool

    private func relativeAge(_ date:Date) -> String {
        RelativeDateLabel.abbreviated.localizedString(for:date,relativeTo:Date())
    }

    var body:some View {
        HStack(alignment:.top,spacing:12) {
            ZStack(alignment:.topLeading) {
                Poster(clip:item.clip)
                    .frame(width:72,height:42)
                    .clipShape(.rect(cornerRadius:8))
                if unread {
                    Circle().fill(.red).frame(width:8,height:8).offset(x:-2,y:-2)
                }
            }
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:5) {
                    Image(systemName:item.kind.symbol)
                        .font(.caption2.bold())
                        .foregroundStyle(item.kind == .livestream ? .red : .secondary)
                    Text(item.title)
                        .font(.subheadline.weight(unread ? .semibold : .regular))
                        .lineLimit(2)
                }
                if let snippet = item.snippet,!snippet.isEmpty {
                    Text(verbatim:snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing:6) {
                    Text(item.subtitle).lineLimit(1)
                    if let timestamp = item.timestamp {
                        Text("·")
                        Text(relativeAge(timestamp))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength:0)
        }
        .padding(.vertical,3)
    }
}

private struct NotificationSettingsView: View {
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account

    var body:some View {
        @Bindable var store = library.notifications
        let channels = store.channels(follows:library.data.follows,subscriptions:account.subscriptions)
        Form {
            Group {
                Section("Activity") {
                    Toggle("Comment replies",isOn:$store.notifyCommentReplies)
                }
                Section {
                    if channels.isEmpty {
                        Text("Follow channels on device or sign in to YouTube to manage per-channel alerts.")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Button("Enable all") {
                                store.setAll(ChannelNotificationRule(uploads:true,livestreams:true),for:channels)
                            }
                            Spacer()
                            Button("Disable all",role:.destructive) {
                                store.setAll(ChannelNotificationRule(uploads:false,livestreams:false),for:channels)
                            }
                        }
                        .buttonStyle(.borderless)
                        ForEach(channels,id:\.id) { channel in
                            VStack(alignment:.leading,spacing:6) {
                                Text(channel.title).font(.subheadline.weight(.semibold))
                                HStack(spacing:16) {
                                    Toggle("Uploads",isOn:Binding(
                                        get:{ store.rule(for:channel.id).uploads },
                                        set:{ value in
                                            var updated = store.rule(for:channel.id)
                                            updated.uploads = value
                                            store.setRule(updated,for:channel.id)
                                        }
                                    ))
                                    Toggle("Live",isOn:Binding(
                                        get:{ store.rule(for:channel.id).livestreams },
                                        set:{ value in
                                            var updated = store.rule(for:channel.id)
                                            updated.livestreams = value
                                            store.setRule(updated,for:channel.id)
                                        }
                                    ))
                                }
                                .font(.caption)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                            .padding(.vertical,2)
                        }
                    }
                } header: { Text("Channels") } footer: {
                    Text("Tuba checks up to 12 enabled channels when you open or refresh notifications.")
                }
            }.tubaRowBackground()
        }
        .oledList()
        .navigationTitle("Manage alerts")
        .navigationBarTitleDisplayMode(.inline)
    }
}
