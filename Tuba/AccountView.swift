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
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.webAuthenticationSession) private var browser
    @State private var input = ""
    @State private var confirm = false
    private var bundle: String { Bundle.main.bundleIdentifier ?? "io.github.pdmiv.Tuba" }
    var body: some View {
        List {
            if account.busy { ProgressView().frame(maxWidth:.infinity) }
            if let error = account.message { Text(error).font(.callout).foregroundStyle(.orange) }
            if account.connected {
                Section("YouTube") {
                    if let channel = account.channel,let url = channel.destination("channels") {
                        Link(channel.snippet.title,destination:url)
                    } else { Label("Connected",systemImage:"checkmark.circle") }
                    Button("Refresh",systemImage:"arrow.clockwise") { Task { await account.refresh() } }.disabled(account.busy)
                    Button("Disconnect",role:.destructive) { confirm = true }.disabled(account.busy)
                }
                collection("Subscriptions",key:"subscriptions",entries:account.subscriptions)
                collection("Playlists",key:"playlists",entries:account.playlists)
                Section {
                    Text("Tap an item to open it in YouTube. Your Tuba follows and playlists stay on this device. Signing in does not sign the native player in.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Text("Connect your Google account to view your YouTube channel, subscriptions and playlists. Access is read-only. Playback stays signed out.")
                        .font(.callout)
                    TextField("iOS OAuth client ID",text:$input)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.asciiCapable).accessibilityIdentifier("oauth-client")
                    Button("Sign in with Google") {
                        Task {
                            await account.connect(id:input) { url, scheme in
                                try await browser.authenticate(using:url,callback:.customScheme(scheme),
                                                               additionalHeaderFields:[:])
                            }
                        }
                    }.disabled(account.busy || !GoogleAuthorization.valid(input.trimmingCharacters(in:.whitespacesAndNewlines)))
                } header: { Text("Google sign-in") } footer: {
                    Text("Enter the public client ID ending in .apps.googleusercontent.com. Only enter your password on Google’s sign-in page.")
                }
                Section("One-time setup") {
                    Link("1. Enable YouTube Data API v3",destination:URL(string:"https://console.cloud.google.com/apis/library/youtube.googleapis.com")!)
                    Link("2. Configure Google Auth Platform",destination:URL(string:"https://console.cloud.google.com/auth/overview")!)
                    Text("Set up the consent screen, add the youtube.readonly scope and add your Google account as a test user if the project is in testing.").font(.footnote)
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
                Text("Tuba uses YouTube API Services for this account view. A refresh token is stored in the iOS Keychain. Disconnect removes it and requests revocation. YouTube account data stays out of your Tuba history and exports.")
            }
        }.navigationTitle("YouTube account").navigationBarTitleDisplayMode(.inline)
            .task { input = account.client; if account.connected { await account.refresh() } }
            .refreshable { await account.refresh() }
            .confirmationDialog("Disconnect YouTube and revoke access for this app?",isPresented:$confirm) {
                Button("Disconnect",role:.destructive) { Task { await account.disconnect() } }
            }
    }
    private func collection(_ title:String,key:String,entries:[ChannelPage.Entry]) -> some View {
        Section(title) {
            if entries.isEmpty && !account.busy && account.message == nil {
                Text("No items").foregroundStyle(.secondary)
            }
            ForEach(entries) { item in
                if let url = item.destination(key) { Link(item.snippet.title,destination:url) }
            }
            if account.next[key] != nil {
                Button("Load more") { Task { await account.refresh(more:key) } }.disabled(account.busy)
            }
        }
    }
}
