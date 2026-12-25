import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SpotifyView: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @AppStorage("flowDiscovery") private var discovery = false
    @Environment(Library.self) private var library
    @Environment(SpotifyAccount.self) private var spotify
    @Environment(\.webAuthenticationSession) private var browser
    @State private var input = ""
    @State private var confirmDisconnect = false
    @State private var importing = false
    @State private var importBusy = false
    @State private var importStatus: String?
    @State private var importError: String?

    var body: some View {
        List {
            Group {
                if spotify.busy || importBusy {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let error = spotify.message {
                    Text(error).font(.callout).foregroundStyle(.orange)
                }
                if spotify.connected {
                    Section {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        if let lastSync = spotify.lastSync {
                            LabeledContent("Last synced", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                        }
                        if spotify.syncedArtists > 0 {
                            LabeledContent("Synced artists", value: spotify.syncedArtists.formatted())
                        }
                        if spotify.syncedTracks > 0 {
                            LabeledContent("Synced tracks", value: spotify.syncedTracks.formatted())
                        }
                        if spotify.syncedPlays > 0 {
                            LabeledContent("Recent plays added", value: spotify.syncedPlays.formatted())
                        }
                        Button("Sync now", systemImage: "arrow.clockwise") {
                            Task { await spotify.sync(into: library.flow, privateMode: library.privateMode) }
                        }.disabled(spotify.busy)
                        Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                            .disabled(spotify.busy)
                    } header: { Text("Spotify account") } footer: {
                        Text("Automatically syncs once a day when Tuba opens and history isn’t paused.")
                    }
                } else {
                    Section {
                        Text("Pull your Spotify top artists, top tracks and recently played sessions to seed Music recommendations on day one.")
                            .font(.callout)
                        TextField("Spotify Client ID (32 hex characters)", text: $input)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                        Button("Sign in with Spotify") { authorize() }
                            .disabled(spotify.busy || !SpotifyAuth.validClientID(input))
                    } header: { Text("Spotify sign-in") } footer: {
                        Text("Uses Authorization Code with PKCE. Only paste your public Client ID — never your Client Secret.")
                    }
                    Section("One-time setup") {
                        Link("1. Open Spotify Developer Dashboard", destination: URL(string: "https://developer.spotify.com/dashboard")!)
                        Text("2. Create an app, enable Web API if shown, and add this exact redirect URI:").font(.footnote)
                        Text(SpotifyAuth.redirectURI).font(.footnote.monospaced()).textSelection(.enabled)
                        Button("Copy redirect URI", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = SpotifyAuth.redirectURI
                        }
                        Text("3. Copy the app’s Client ID from Settings and paste it above.").font(.footnote)
                    }
                }

                Section {
                    Button("Import Streaming_History_Audio JSON", systemImage: "square.and.arrow.down") {
                        importing = true
                    }.disabled(importBusy || library.privateMode)
                    if let importStatus {
                        Label(importStatus, systemImage: "checkmark.circle.fill")
                            .font(.footnote).foregroundStyle(.green)
                    }
                    if let importError {
                        Text(importError).font(.footnote).foregroundStyle(.orange)
                    }
                    Link("Request your Spotify data", destination: URL(string: "https://www.spotify.com/account/privacy/")!)
                } header: { Text("Extended streaming history") } footer: {
                    Text("You can select multiple Streaming_History_Audio_*.json files at once (or StreamingHistory_music_*.json). Skips shorter than 30 seconds are ignored. Everything stays on this device.")
                }

                Section {
                    Toggle("Use taste profile in Music searches", isOn: $discovery)
                    Link("Manage Spotify app access", destination: URL(string: "https://www.spotify.com/account/apps/")!)
                } header: { Text("Privacy & discovery") } footer: {
                    Text("Spotify tokens stay in the device-only Keychain. When discovery is on, learned artist and track names may be sent to YouTube search to build Quick picks, Radio and Discover.")
                }
            }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
        }
        .oledList()
        .navigationTitle("Spotify taste")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            spotify.refreshClientID()
            input = spotify.client
        }
        .confirmationDialog("Disconnect Spotify from Tuba?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { spotify.disconnect() }
        } message: {
            Text("Removes the local token. Existing artists and songs already learned stay in your Music profile until you reset it.")
        }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.json],
            allowsMultipleSelection: true
        ) { result in
            importFiles(result)
        }
    }

    private func authorize() {
        Task {
            await spotify.connect(id: input, flow: library.flow, privateMode: library.privateMode) { url, scheme in
                try await browser.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
            }
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        importError = nil
        importStatus = nil
        guard case .success(let urls) = result, !urls.isEmpty else {
            if case .failure = result { importError = "Couldn’t open the selected file." }
            return
        }
        guard !library.privateMode else {
            importError = SpotifyError.paused.errorDescription
            return
        }
        importBusy = true
        Task {
            defer { importBusy = false }
            let parsed = await Task.detached(priority: .userInitiated) { () -> (events: [SpotifyPlayEvent], error: String?) in
                var all = [SpotifyPlayEvent]()
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url, options: .mappedIfSafe)
                        all += try SpotifyHistoryImport.parse(data)
                    } catch let error as SpotifyHistoryImportError {
                        return ([], error.errorDescription)
                    } catch {
                        return ([], "Couldn’t read \(url.lastPathComponent).")
                    }
                }
                return (all, nil)
            }.value
            if let error = parsed.error {
                importError = error
                return
            }
            let events = parsed.events
            guard library.flow.canEditMusic else {
                importError = library.privateMode
                    ? SpotifyError.paused.errorDescription
                    : "Couldn’t save imported Spotify history right now."
                return
            }
            let now = Date()
            let artists = Set(events.map { $0.artist.lowercased() }).count
            let tracks = Set(events.map { "\($0.artist.lowercased())\t\($0.track.lowercased())" }).count
            library.flow.editMusic { state in
                if state.music == nil { state.music = FlowMusic() }
                state.music?.mergeSpotifyPlays(events, now: now)
            }
            await library.flow.drain()
            importStatus = "Imported \(events.count.formatted()) plays across \(artists.formatted()) artists and \(tracks.formatted()) tracks."
        }
    }
}
