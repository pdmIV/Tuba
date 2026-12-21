import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct WatchRecord:Codable,Sendable,Identifiable {
    let clip:Clip
    let time:Date
    var id:String { clip.id }
}

enum Takeout {
    private struct Entry:Decodable {
        struct Subtitle:Decodable { let name:String?; let url:String? }
        private enum CodingKeys:String,CodingKey { case title, titleUrl, subtitles, time }

        let title:String?
        let titleUrl:String?
        let subtitles:[Subtitle]?
        let time:String?

        init(from decoder:Decoder) {
            // A malformed row or optional metadata field shouldn't reject the export.
            let fields = try? decoder.container(keyedBy:CodingKeys.self)
            title = try? fields?.decode(String.self,forKey:.title)
            titleUrl = try? fields?.decode(String.self,forKey:.titleUrl)
            subtitles = try? fields?.decode([Subtitle].self,forKey:.subtitles)
            time = try? fields?.decode(String.self,forKey:.time)
        }
    }
    enum Failure:LocalizedError {
        case invalidJSON, empty, large
        var errorDescription:String? {
            switch self {
            case .invalidJSON: "This file isn’t a readable YouTube watch history export. Choose the unzipped watch-history.json from Google Takeout."
            case .empty: "No playable entries. Choose watch-history.json from a YouTube Takeout export."
            case .large: "Choose a smaller export (under 100 MB) to fit in memory."
            }
        }
    }
    static func parse(_ data:Data) throws -> [WatchRecord] {
        let entries:[Entry?]
        do { entries = try JSONDecoder().decode([Entry?].self,from:data) }
        catch is DecodingError { throw Failure.invalidJSON }
        let precise = Date.ISO8601FormatStyle(includingFractionalSeconds:true)
        var newest = [String:WatchRecord]()
        for case let entry? in entries {
            guard let raw = entry.titleUrl,let link = VideoLink(raw),let stamp = entry.time,
                  let date = (try? precise.parse(stamp)) ?? Clip.publication(stamp) else { continue }
            var clip = link.clip
            if let old = newest[clip.id],old.time >= date { continue }
            if var title = entry.title {
                if title.hasPrefix("Watched ") { title.removeFirst(8) }
                if !title.isEmpty && !title.hasPrefix("https://") { clip.title = title }
            }
            if let owner = entry.subtitles?.first {
                clip.channel = owner.name ?? ""
                if let address = owner.url,let id = URL(string:address)?.lastPathComponent,
                   id.range(of:"^UC[A-Za-z0-9_-]{22}$",options:.regularExpression) != nil { clip.channelID = id }
            }
            newest[clip.id] = WatchRecord(clip:clip,time:date)
        }
        guard !newest.isEmpty else { throw Failure.empty }
        return newest.values.sorted { $0.time > $1.time }
    }
    static func read(_ url:URL) throws -> [WatchRecord] {
        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size < 100_000_000 else { throw Failure.large }
        return try parse(Data(contentsOf:url,options:.mappedIfSafe))
    }
    static func store(_ rows:[WatchRecord],target:URL) throws {
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let data = try JSONEncoder().encode(rows)
        try data.write(to:target,options:[.atomic,.completeFileProtection])
        var location = target
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try location.setResourceValues(flags)
    }
}

extension YouTubeAccount {
    private static var importLocation:URL? {
        guard let key = UserDefaults.standard.string(forKey:"historySnapshot"),let uuid = UUID(uuidString:key) else { return nil }
        return URL.applicationSupportDirectory.appending(path:uuid.uuidString + ".json")
    }
    func restoreImport() async {
        guard connected,let target = Self.importLocation else { return }
        let session = sessionID
        let snapshot = await Task.detached(priority:.utility) { () -> ([WatchRecord],Set<String>)? in
            guard let rows = try? JSONDecoder().decode([WatchRecord].self,from:Data(contentsOf:target)) else { return nil }
            return (rows,Set(rows.map(\.id)))
        }.value
        guard session == sessionID,target == Self.importLocation,let snapshot else { return }
        importedIDs = snapshot.1
        imported = snapshot.0
    }
    func clearImport() {
        if let target = Self.importLocation { try? FileManager.default.removeItem(at:target) }
        UserDefaults.standard.removeObject(forKey:"historySnapshot")
        importedIDs = []
        imported = []
        feedID = UUID()
    }
    func importHistory(_ url:URL) async throws {
        guard connected, pending.insert("history").inserted else { throw AccountError.session }
        defer { pending.remove("history") }
        let session = sessionID
        let uuid = UUID().uuidString
        let target = URL.applicationSupportDirectory.appending(path:uuid + ".json")
        do {
            let (rows,ids) = try await Task.detached(priority:.userInitiated) {
                let records = try Takeout.read(url)
                try Takeout.store(records,target:target)
                return (records,Set(records.map(\.id)))
            }.value
            guard connected,session == sessionID else { throw AccountError.session }
            clearImport()
            UserDefaults.standard.set(uuid,forKey:"historySnapshot")
            importedIDs = ids
            imported = rows
        } catch {
            try? FileManager.default.removeItem(at:target)
            throw error
        }
    }
}

struct AccountHistory:View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @Environment(YouTubeAccount.self) private var account
    @State private var picking = false
    @State private var confirm = false
    @State private var problem:String?
    @State private var search = ""
    private var matches:[WatchRecord] {
        if search.isEmpty { return account.imported }
        return account.imported.filter {
            $0.clip.title.localizedCaseInsensitiveContains(search) || $0.clip.channel.localizedCaseInsensitiveContains(search)
        }
    }
    var body:some View {
        List {
            Group {
                Section {
                    Link("Open live history on YouTube",destination:URL(string:"https://www.youtube.com/feed/history")!)
                    DisclosureGroup("Import from Google Takeout") {
                        Text("Select YouTube and YouTube Music, choose only History and set its format to JSON. Unzip the download and select history/watch-history.json.").font(.footnote)
                        Link("Google Takeout",destination:URL(string:"https://takeout.google.com/")!)
                    }
                    if account.pending.contains("history") { ProgressView("Importing…") }
                    else {
                        Button(account.imported.isEmpty ? "Import watch-history.json" : "Replace imported history") {
                            problem = nil
                            picking = true
                        }
                        if !account.imported.isEmpty {
                            Button("Remove imported history",role:.destructive) { confirm = true }
                        }
                    }
                    if let problem {
                        Text("Import failed: \(problem)").font(.footnote).foregroundStyle(.orange)
                    }
                } footer: {
                    Text("YouTube does not share live watch history with Tuba. This device saves the latest watch per video from the file you choose. Matched videos lose their New badge and are excluded from For You. The copy stays out of library exports and is removed on disconnect.")
                }
                if !account.imported.isEmpty {
                    Section("Imported · \(account.imported.count) videos") {
                        ForEach(matches) { row in
                            VStack(alignment:.leading,spacing:5) {
                                Text("Watched \(row.time.formatted(date:.abbreviated,time:.shortened))").font(.caption).foregroundStyle(.secondary)
                                VideoCard(clip:row.clip,compact:true)
                            }
                        }
                    }
                }
            }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
        }
        .oledList()
        .navigationTitle("YouTube history")
        .searchable(text:$search,prompt:"Search imported videos")
        .sheet(isPresented:$picking) {
            HistoryFilePicker(onPick:importSelection)
        }
        .confirmationDialog("Remove this device’s copy? YouTube history will stay intact.",isPresented:$confirm) {
            Button("Remove copy",role:.destructive) {
                account.clearImport()
                problem = nil
            }
        }
    }

    private func importSelection(_ copy:URL?) {
        guard let copy else {
            problem = "Files didn’t return a copy of the selected file. Try selecting watch-history.json again."
            return
        }
        Task {
            defer { try? FileManager.default.removeItem(at:copy) }
            do {
                try await account.importHistory(copy)
                search = ""
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct HistoryFilePicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onPick:(URL?) -> Void

    func makeUIViewController(context:Context) -> UIDocumentPickerViewController {
        // Open-in-place selection can stall on sideloaded iPhones.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[.json],asCopy:true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker:UIDocumentPickerViewController,context:Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent:HistoryFilePicker

        init(_ parent:HistoryFilePicker) { self.parent = parent }

        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
            parent.onPick(urls.first)
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}
