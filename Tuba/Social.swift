import SwiftUI

enum VideoRating: String, Decodable {
    case like, dislike, none
}

extension YouTubeAccount {
    struct Ratings: Decodable {
        struct Item: Decodable { let videoId:String; let rating:VideoRating }
        let items:[Item]
    }
    func checkRating(_ id:String) async throws {
        guard ratings[id] == nil else { return }
        let data = try await api("videos/getRating",["id":id])
        let rows = try JSONDecoder().decode(Ratings.self,from:data)
        guard let row = rows.items.first(where:{ $0.videoId == id }) else { throw AccountError.invalidResponse }
        if ratings[id] == nil { ratings[id] = row.rating }
    }

    func loadDislikes() async {
        struct Result:Decodable {
            struct Item:Decodable { let id:String }
            let items:[Item]
        }
        guard let data = try? await api("videos",["part":"id","myRating":"dislike","maxResults":"50","fields":"items(id)"]),
              let result = try? JSONDecoder().decode(Result.self,from:data) else { return }
        for row in result.items where ratings[row.id] == nil && !pending.contains("rating:" + row.id) {
            ratings[row.id] = .dislike
        }
    }

    func checkSubscription(_ id:String) async throws {
        guard memberships[id] == nil else { return }
        let data = try await api("subscriptions",["part":"id","mine":"true","forChannelId":id])
        struct Results: Decodable {
            struct Item: Decodable { let id:String }
            let items:[Item]
        }
        let result = try JSONDecoder().decode(Results.self,from:data)
        if memberships[id] == nil { memberships[id] = result.items.first?.id ?? "" }
    }

    func loadLiked(after cursor:String? = nil) async {
        struct LikedPage:Decodable {
            struct Item:Decodable {
                struct Snippet:Decodable {
                    let title:String
                    let channelId:String
                    let channelTitle:String
                    let publishedAt:String?
                }
                struct Details:Decodable { let duration:String? }
                let id:String
                let snippet:Snippet
                let contentDetails:Details?
            }
            let nextPageToken:String?
            let items:[Item]
        }
        var fields = [
            "part":"snippet,contentDetails",
            "myRating":"like",
            "maxResults":"50",
            "fields":"nextPageToken,items(id,snippet(title,channelId,channelTitle,publishedAt),contentDetails(duration))"
        ]
        fields["pageToken"] = cursor
        guard let data = try? await api("videos",fields),
              let result = try? JSONDecoder().decode(LikedPage.self,from:data) else { return }
        let incoming = result.items.compactMap { item -> Clip? in
            guard Clip.valid(item.id) else { return nil }
            let length = item.contentDetails?.duration.flatMap(Self.formatDuration) ?? ""
            let published = item.snippet.publishedAt.flatMap(Clip.publication)
            if ratings[item.id] == nil && !pending.contains("rating:" + item.id) {
                ratings[item.id] = .like
            }
            return Clip(id:item.id,title:item.snippet.title,channel:item.snippet.channelTitle,
                        channelID:item.snippet.channelId,length:length,published:published)
        }
        var seen = Set(cursor == nil ? [] : likedVideos.map(\.id))
        let base = cursor == nil ? [] : likedVideos
        likedVideos = base + incoming.filter { seen.insert($0.id).inserted }
        nextLikedPage = result.nextPageToken == cursor ? nil : result.nextPageToken
    }

    static func formatDuration(_ iso:String) -> String {
        guard iso.hasPrefix("PT") || iso.hasPrefix("P") else { return "" }
        var hours = 0, minutes = 0, seconds = 0, value = 0
        for char in iso {
            if let digit = char.wholeNumberValue { value = value * 10 + digit }
            else {
                switch char {
                case "D": hours += value * 24
                case "H": hours += value
                case "M": minutes += value
                case "S": seconds += value
                default: break
                }
                value = 0
            }
        }
        if hours > 0 { return String(format:"%d:%02d:%02d",hours,minutes,seconds) }
        if minutes > 0 || seconds > 0 { return String(format:"%d:%02d",minutes,seconds) }
        return ""
    }

    func rate(_ clip:Clip,rating:VideoRating) async throws {
        guard canWrite else { throw AccountError.upgrade }
        let key = "rating:" + clip.id
        guard pending.insert(key).inserted else { return }
        defer { pending.remove(key) }
        _ = try await api("videos/rate",["id":clip.id,"rating":rating.rawValue],method:"POST")
        ratings[clip.id] = rating
        likedVideos.removeAll { $0.id == clip.id }
        if rating == .like { likedVideos.insert(clip,at:0) }
    }

    func subscribe(_ clip:Clip,remove:Bool) async throws {
        guard canWrite else { throw AccountError.upgrade }
        let id = clip.channelID
        let key = "subscription:" + id
        guard pending.insert(key).inserted else { return }
        defer { pending.remove(key) }
        if remove {
            guard let membership = memberships[id], !membership.isEmpty else { throw AccountError.invalidResponse }
            _ = try await api("subscriptions",["id":membership],method:"DELETE")
            memberships[id] = ""
            subscriptions.removeAll { $0.id == membership }
        } else {
            let payload = ["snippet":["resourceId":["kind":"youtube#channel","channelId":id]]]
            let data = try await api("subscriptions",["part":"snippet"],method:"POST",body:JSONEncoder().encode(payload))
            let entry = try JSONDecoder().decode(ChannelPage.Entry.self,from:data)
            memberships[id] = entry.id
            subscriptions.removeAll { $0.id == entry.id }
            subscriptions.insert(entry,at:0)
        }
        feedID = UUID()
    }
}

struct RatingButton<Content:View>: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) private var library
    @Environment(Playback.self) private var player
    let clip:Clip
    var rating:VideoRating = .like
    @ViewBuilder var label:(Bool) -> Content
    @State private var problem:String?
    var body: some View {
        let remote = account.connected && Clip.valid(clip.id)
        let current = remote ? account.ratings[clip.id] :
            (library.data.disliked?.contains(clip.id) == true ? .dislike :
                (library.data.liked.contains { $0.id == clip.id } ? .like : VideoRating.none))
        let active = current == rating
        Button {
            TubaHaptic.buttons.play()
            let next:VideoRating = active ? .none : rating
            let item = player.current.flatMap { $0.id == clip.id ? $0 : nil } ?? clip
            let details = player.current?.id == clip.id ? player.related : Page()
            Task {
                do {
                    if remote { try await account.rate(item,rating:next) }
                    else { library.rate(item,rating:next) }
                    if !library.privateMode {
                        if current == .dislike && next != .dislike {
                            library.flow.edit { $0.home.suppressedVideos?[item.id] = nil }
                        }
                        if next != .none {
                            library.flow.record(next == .like ? .like : .hide,clip:item,
                                                description:details.description,tags:details.tags)
                            library.homeQuality.recordOutcome(
                                clip:item,
                                lane:library.flow.origin(for:item.id),
                                positive:next == .like,
                                skipped:next == .dislike,
                                tags:details.tags
                            )
                        }
                    }
                } catch { problem = error.localizedDescription }
            }
        } label: { label(active) }
        .disabled(account.pending.contains("rating:" + clip.id))
        .accessibilityHint(remote ? "Updates your YouTube rating" : "Updates ratings on this device")
        .task(id:clip.id + account.sessionID.uuidString) {
            if remote && rating == .like { try? await account.checkRating(clip.id) }
        }
        .accountProblem($problem)
    }
}

struct ChannelButton: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) private var library
    let clip:Clip
    @State private var problem:String?
    @State private var confirm = false

    var body: some View {
        let id = clip.channelID
        let remote = account.connected
        let active = remote ? !(account.memberships[id] ?? "").isEmpty :
            library.data.follows.contains { $0.channelID == id }
        if !id.isEmpty && (!remote || account.channel?.id != id) {
            Button(remote ? (active ? "Subscribed" : "Subscribe") : (active ? "Following" : "Follow")) {
                TubaHaptic.buttons.play()
                if !remote { library.toggle(clip,in:\.follows) }
                else if active { confirm = true }
                else { update(false) }
            }
            .disabled(account.pending.contains("subscription:" + id))
            .font(.subheadline.weight(.semibold)).buttonStyle(.glass)
            .accessibilityHint(remote ? "Updates YouTube subscriptions" : "Updates Following on this device")
            .confirmationDialog("Unsubscribe from \(clip.channel) on YouTube?",isPresented:$confirm) {
                Button("Unsubscribe",role:.destructive) { update(true) }
            }
            .task(id:id + account.sessionID.uuidString) {
                if remote { try? await account.checkSubscription(id) }
            }
            .accountProblem($problem)
        }
    }
    private func update(_ remove:Bool) {
        Task {
            do { try await account.subscribe(clip,remove:remove) }
            catch { problem = error.localizedDescription }
        }
    }
}

extension View {
    func accountProblem(_ problem:Binding<String?>) -> some View {
        alert("YouTube",isPresented:Binding(get:{problem.wrappedValue != nil},set:{if !$0 { problem.wrappedValue = nil }})) {
            Button("OK",role:.cancel) {}
        } message: { Text(problem.wrappedValue ?? "") }
    }
}
