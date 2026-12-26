import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SpotifyView: View {
    @AppStorage("flowDiscovery") private var discovery = false
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @Environment(SpotifyAccount.self) private var spotify
    @Environment(CloudSyncCoordinator.self) private var cloud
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
                        importError = nil
                        importStatus = nil
                        importing = true
                    }.disabled(importBusy || library.privateMode)
                    if let importStatus {
                        Label(importStatus, systemImage: "checkmark.circle.fill")
                            .font(.footnote).foregroundStyle(.green)
                    } else if let saved = library.flow.state.music?.spotifyImport {
                        Label(
                            "Last import \(saved.importedAt.formatted(date: .abbreviated, time: .shortened)): \(saved.plays.formatted()) plays across \(saved.artists.formatted()) artists and \(saved.tracks.formatted()) tracks.",
                            systemImage: cloudSyncsSpotifyHistory ? "checkmark.icloud" : "checkmark.circle"
                        )
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let importError {
                        Text(importError).font(.footnote).foregroundStyle(.orange)
                    }
                    Link("Request your Spotify data", destination: URL(string: "https://www.spotify.com/account/privacy/")!)
                } header: { Text("Extended streaming history") } footer: {
                    Text(cloudSyncsSpotifyHistory
                         ? "You can select multiple Streaming_History_Audio_*.json files at once (or StreamingHistory_music_*.json). Non-music entries and plays shorter than 30 seconds are ignored. The imported taste profile syncs encrypted with Tuba Cloud."
                         : "You can select multiple Streaming_History_Audio_*.json files at once (or StreamingHistory_music_*.json). Non-music entries and plays shorter than 30 seconds are ignored. Everything stays on this device.")
                }

                Section {
                    Toggle("Use taste profile in Music searches", isOn: $discovery)
                    Link("Manage Spotify app access", destination: URL(string: "https://www.spotify.com/account/apps/")!)
                } header: { Text("Privacy & discovery") } footer: {
                    Text("Spotify tokens stay in the device-only Keychain. When discovery is on, learned artist and track names may be sent to YouTube search to build Quick picks, Radio and Discover.")
                }
            }.tubaRowBackground()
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
        .sheet(isPresented: $importing) {
            SpotifyHistoryFilePicker(onPick: importFiles)
        }
    }

    private var cloudSyncsSpotifyHistory: Bool {
        cloud.preferences.enabled && cloud.preferences.syncFlowNeuro && account.connected
    }

    private func authorize() {
        Task {
            await spotify.connect(id: input, flow: library.flow, privateMode: library.privateMode) { url, scheme in
                try await browser.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
            }
        }
    }

    private func importFiles(_ urls: [URL]) {
        importError = nil
        importStatus = nil
        guard !urls.isEmpty else {
            importError = "Files didn’t return any selected files. Try selecting your JSON files again."
            return
        }
        guard !library.privateMode else {
            for url in urls { try? FileManager.default.removeItem(at: url) }
            importError = SpotifyError.paused.errorDescription
            return
        }
        importBusy = true
        Task {
            defer { importBusy = false }
            let parsed = await Task.detached(priority: .userInitiated) { () -> (events: [SpotifyPlayEvent], artists: Int, tracks: Int, skippedFiles: Int, error: String?) in
                defer {
                    for url in urls { try? FileManager.default.removeItem(at: url) }
                }
                var all = [SpotifyPlayEvent]()
                var skippedFiles = 0
                for url in urls {
                    let outcome: Result<[SpotifyPlayEvent], Error> = autoreleasepool {
                        do { return .success(try SpotifyHistoryImport.read(url)) }
                        catch { return .failure(error) }
                    }
                    switch outcome {
                    case .success(let events):
                        all += events
                    case .failure(SpotifyHistoryImportError.empty):
                        skippedFiles += 1
                    case .failure(let error as SpotifyHistoryImportError):
                        return ([], 0, 0, skippedFiles, "\(url.lastPathComponent): \(error.errorDescription ?? "Couldn’t import this file.")")
                    case .failure:
                        return ([], 0, 0, skippedFiles, "Couldn’t read \(url.lastPathComponent).")
                    }
                }
                guard !all.isEmpty else {
                    return ([], 0, 0, skippedFiles, SpotifyHistoryImportError.empty.errorDescription)
                }
                let artists = Set(all.map { $0.artist.lowercased() }).count
                let tracks = Set(all.map { "\($0.artist.lowercased())\t\($0.track.lowercased())" }).count
                return (all, artists, tracks, skippedFiles, nil)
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
            let importedArtists = parsed.artists
            let importedTracks = parsed.tracks
            library.flow.editMusic { state in
                if state.music == nil { state.music = FlowMusic() }
                let summary = state.music?.mergeSpotifyPlays(events, now: now) ?? (0, 0, 0)
                if summary.plays > 0 {
                    state.music?.spotifyImport = FlowMusic.SpotifyImportSummary(
                        plays: summary.plays,
                        artists: importedArtists,
                        tracks: importedTracks,
                        importedAt: now
                    )
                }
            }
            await library.flow.drain()
            let base = "Imported \(events.count.formatted()) plays across \(parsed.artists.formatted()) artists and \(parsed.tracks.formatted()) tracks."
            let skippedNote = parsed.skippedFiles > 0
                ? " Skipped \(parsed.skippedFiles.formatted()) file\(parsed.skippedFiles == 1 ? "" : "s") with no music plays over 30 seconds."
                : ""
            if cloudSyncsSpotifyHistory && account.hasDriveScope && cloud.vaultUnlocked {
                importStatus = "\(base)\(skippedNote) Syncing via Tuba Cloud."
                Task { await cloud.syncNow(force: false) }
            } else {
                importStatus = base + skippedNote
            }
        }
    }
}

private struct SpotifyHistoryFilePicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Open-in-place selection can stall on sideloaded iPhones.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: SpotifyHistoryFilePicker

        init(_ parent: SpotifyHistoryFilePicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}
