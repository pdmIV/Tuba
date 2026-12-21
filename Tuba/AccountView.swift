import SwiftUI
import AuthenticationServices

struct AccountLink: View {
    @Environment(YouTubeAccount.self) private var account
    var body: some View {
        NavigationLink {
            AccountView()
        } label: {
            HStack {
                Label("YouTube account",systemImage:"person.crop.circle")
                Spacer()
                Text(account.channel?.snippet.title ?? (account.connected ? "Connected" : "Sign in"))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
        }.accessibilityIdentifier("youtube-account")
    }
}

struct AccountView: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.webAuthenticationSession) private var browser
    @State private var input = ""
    @State private var confirm = false
    private var bundle: String { Bundle.main.bundleIdentifier ?? "io.github.pdmiv.Tuba" }
    var body: some View {
        List {
            Group {
                if account.busy { ProgressView().frame(maxWidth:.infinity) }
                if let error = account.message { Text(error).font(.callout).foregroundStyle(.orange) }
                if account.connected {
                    Section("YouTube") {
                        if let channel = account.channel {
                            channelLink(channel.snippet.title,id:channel.id)
                        } else { Label("Connected",systemImage:"checkmark.circle") }
                        if !account.canWrite {
                            Button("Enable YouTube actions") { authorize() }
                                .disabled(account.busy)
                            Text("Sign in again to like videos, subscribe and post comments or replies on YouTube.").font(.footnote)
                        } else {
                            Label("YouTube actions enabled",systemImage:"checkmark.circle").font(.footnote)
                        }
                        Button("Refresh",systemImage:"arrow.clockwise") { Task { await account.refresh() } }.disabled(account.busy)
                        Button("Disconnect",role:.destructive) { confirm = true }.disabled(account.busy)
                    }
                    collection("Subscriptions",key:"subscriptions",entries:account.subscriptions)
                    collection("Playlists",key:"playlists",entries:account.playlists)
                    Section {
                        Text("For You uses your subscriptions and ratings. Your local library stays separate. Playback stays signed out.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Text("Personalize Home and Shorts with your subscriptions and liked channels. Allow Tuba to post comments and replies, rate videos and manage subscriptions when you tap those controls. Playback stays signed out.")
                            .font(.callout)
                        TextField("iOS OAuth client ID",text:$input)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.asciiCapable).accessibilityIdentifier("oauth-client")
                        Button("Sign in with Google") { authorize() }.disabled(account.busy || !GoogleAuthorization.valid(input.trimmingCharacters(in:.whitespacesAndNewlines)))
                    } header: { Text("Google sign-in") } footer: {
                        Text("Enter the public client ID ending in .apps.googleusercontent.com. Tuba saves it in iCloud Keychain when available.")
                    }
                    Section("One-time setup") {
                        Link("1. Enable YouTube Data API v3",destination:URL(string:"https://console.cloud.google.com/apis/library/youtube.googleapis.com")!)
                        Link("2. Configure Google Auth Platform",destination:URL(string:"https://console.cloud.google.com/auth/overview")!)
                        Text("Set up the consent screen, add the youtube.force-ssl scope and add your Google account as a test user if the project is in testing.").font(.footnote)
                        Link("3. Create an iOS OAuth client",destination:URL(string:"https://console.cloud.google.com/auth/clients")!)
                        Text("Use this installed bundle ID, then paste the resulting iOS client ID above.").font(.footnote)
                        Text(bundle).font(.footnote.monospaced()).textSelection(.enabled)
                        Button("Copy bundle ID",systemImage:"doc.on.doc") { UIPasteboard.general.string = bundle }
                    }
                }
                Section {
                    Link("Google account permissions",destination:URL(string:"https://myaccount.google.com/connections")!)
                    Link("Google privacy policy",destination:URL(string:"https://policies.google.com/privacy")!)
                    Link("YouTube terms of service",destination:URL(string:"https://www.youtube.com/t/terms")!)
                } footer: {
                    Text("Tuba uses YouTube API Services for personalization and account actions. A refresh token is stored in the iOS Keychain. Disconnect removes it and requests revocation. Videos you watch or save can appear in local history and exports.")
                }
            }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
        }.oledList().navigationTitle("YouTube account").navigationBarTitleDisplayMode(.inline)
            .task { account.refreshClientID(); input = account.client; if account.connected { await account.refresh() } }
            .onChange(of:account.client) { old,new in if input.isEmpty || input == old { input = new } }
            .refreshable { await account.refresh() }
            .confirmationDialog("Disconnect YouTube and revoke access for this app?",isPresented:$confirm) {
                Button("Disconnect",role:.destructive) { Task { await account.disconnect() } }
            }
    }
    private func authorize() {
        Task {
            await account.connect(id:account.connected ? account.client : input) { url, scheme in
                try await browser.authenticate(using:url,callback:.customScheme(scheme),additionalHeaderFields:[:])
            }
        }
    }
    private func channelLink(_ name:String,id:String) -> some View {
        NavigationLink(name) { ChannelView(owner:Clip(id:"",title:name,channel:name,channelID:id)) }
    }
    private func collection(_ title:String,key:String,entries:[ChannelPage.Entry]) -> some View {
        Section(title) {
            if entries.isEmpty && !account.busy && account.message == nil {
                Text("No items").foregroundStyle(.secondary)
            }
            ForEach(entries) { item in
                if let id = item.snippet.resourceId?.channelId { channelLink(item.snippet.title,id:id) }
                else if let url = item.destination(key) { Link(item.snippet.title,destination:url) }
            }
            if account.next[key] != nil {
                Button("Load more") { Task { await account.refresh(more:key) } }.disabled(account.busy)
            }
        }
    }
}
