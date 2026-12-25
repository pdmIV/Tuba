@preconcurrency import AVFoundation
import SwiftUI

enum DownloadError: LocalizedError {
    case unsupported, invalid
    var errorDescription:String? {
        switch self {
        case .unsupported: "This video doesn’t offer a downloadable MP4."
        case .invalid: "YouTube didn’t return a playable download. Try again."
        }
    }
}

@MainActor @Observable
final class VideoDownloads {
    private let directory:URL
    private let network = URLSession(configuration:.ephemeral)
    private(set) var clips:[Clip] = []
    private(set) var waiting:[Clip] = []
    private(set) var problem:String?
    @ObservationIgnored private var requests:[String:Task<Void,Never>] = [:]
    private var manifest:URL { directory.appending(path:"downloads.json") }

    init(ephemeral:Bool) {
        directory = ephemeral ? FileManager.default.temporaryDirectory.appending(path:UUID().uuidString) :
            URL.applicationSupportDirectory.appending(path:"Downloads")
        if let bytes = try? Data(contentsOf:manifest),
           let saved = try? JSONDecoder().decode([Clip].self,from:bytes) {
            clips = saved.filter { Clip.valid($0.id) && FileManager.default.fileExists(atPath:location($0.id).path) }
        }
    }

    func file(for id:String) -> URL? {
        guard Clip.valid(id),clips.contains(where:{ $0.id == id }) else { return nil }
        let url = location(id)
        return FileManager.default.fileExists(atPath:url.path) ? url : nil
    }

    func start(_ clip:Clip) {
        guard Clip.valid(clip.id),clip.live != true,requests[clip.id] == nil,file(for:clip.id) == nil else { return }
        waiting.append(clip)
        problem = nil
        requests[clip.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.waiting.removeAll { $0.id == clip.id }
                self.requests[clip.id] = nil
            }
            do {
                let source = try await MediaSource.download(clip)
                try Task.checkCancellation()
                let (temporary,response) = try await self.network.download(from:source.url)
                defer { try? FileManager.default.removeItem(at:temporary) }
                try Task.checkCancellation()
                guard let response = response as? HTTPURLResponse,response.statusCode == 200,
                      response.mimeType?.hasPrefix("video/") == true || response.mimeType == "application/octet-stream" else {
                    throw DownloadError.invalid
                }
                var folder = self.directory
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,
                    attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
                var flags = URLResourceValues()
                flags.isExcludedFromBackup = true
                try folder.setResourceValues(flags)
                let file = self.location(clip.id)
                if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
                try FileManager.default.moveItem(at:temporary,to:file)
                do {
                    guard try await AVURLAsset(url:file).load(.isPlayable) else { throw DownloadError.invalid }
                    try Task.checkCancellation()
                    var item = clip
                    item.title = source.title ?? clip.title
                    try self.save([item] + self.clips.filter { $0.id != item.id })
                } catch {
                    try? FileManager.default.removeItem(at:file)
                    throw error
                }
            } catch {
                if !Task.isCancelled { self.problem = "\(clip.title): \(error.localizedDescription)" }
            }
        }
    }

    func cancel(_ id:String) { requests[id]?.cancel() }

    func remove(_ clip:Clip) {
        do {
            let file = file(for:clip.id)
            try save(clips.filter { $0.id != clip.id })
            if let file { try FileManager.default.removeItem(at:file) }
        } catch { problem = error.localizedDescription }
    }
    func clearProblem() { problem = nil }

    private func location(_ id:String) -> URL { directory.appending(path:id + ".mp4") }
    private func save(_ items:[Clip]) throws {
        try JSONEncoder().encode(items).write(to:manifest,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        clips = items
    }
}

struct DownloadButton: View {
    @Environment(Library.self) private var library
    let clip:Clip
    var body:some View {
        let downloads = library.downloads
        if Clip.valid(clip.id) && clip.live != true {
            if downloads.waiting.contains(where:{ $0.id == clip.id }) {
                Button("Cancel download",systemImage:"xmark.circle") { downloads.cancel(clip.id) }
            } else if downloads.file(for:clip.id) == nil {
                Button("Download",systemImage:"arrow.down.circle") { downloads.start(clip) }
            } else {
                Label("Downloaded",systemImage:"checkmark.circle")
            }
        }
    }
}

struct DownloadsView: View {
    @Environment(Library.self) private var library
    var body:some View {
        let downloads = library.downloads
        List {
            Group {
                if let problem = downloads.problem {
                    Section {
                        Text(problem).font(.footnote).foregroundStyle(.secondary)
                        Button("Dismiss") { downloads.clearProblem() }
                    }
                }
                if !downloads.waiting.isEmpty {
                    Section("Downloading") {
                        ForEach(downloads.waiting) { clip in
                            HStack {
                                ProgressView()
                                Text(clip.title).lineLimit(2)
                                Spacer()
                                Button("Cancel",systemImage:"xmark.circle") { downloads.cancel(clip.id) }.labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                ForEach(downloads.clips) { clip in
                    VideoCard(clip:clip,compact:true).swipeActions {
                        Button("Remove download",role:.destructive) { downloads.remove(clip) }
                    }
                }
                if downloads.waiting.isEmpty && downloads.clips.isEmpty && downloads.problem == nil {
                    ContentUnavailableView("No downloads",systemImage:"arrow.down.circle",
                                           description:Text("Choose Download from a video’s menu to watch it offline."))
                }
            }.tubaRowBackground()
        }.oledList().navigationTitle("Downloads")
    }
}
