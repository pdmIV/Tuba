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
        var shorts = Set<String>()
        for case let entry? in entries {
            guard let raw = entry.titleUrl,let link = VideoLink(raw),let stamp = entry.time,
                  let date = (try? precise.parse(stamp)) ?? Clip.publication(stamp) else { continue }
            var clip = link.clip
            if clip.short { shorts.insert(clip.id) }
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
        return newest.values.map { record in
            var clip = record.clip
            clip.short = shorts.contains(clip.id)
            return WatchRecord(clip:clip,time:record.time)
        }.sorted { $0.time > $1.time }
    }
    static func read(_ url:URL) throws -> [WatchRecord] {
        try parse(bytes(url))
    }
    static func bytes(_ url:URL) throws -> Data {
        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size < 100_000_000 else { throw Failure.large }
        return try Data(contentsOf:url,options:.mappedIfSafe)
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

private actor TakeoutSync {
    static let shared = TakeoutSync()
    struct Snapshot:Sendable {
        let rows:[WatchRecord]
        let ids:Set<String>
        let date:Date
    }
    struct Result:Sendable {
        var snapshot:Snapshot?
        var cloudAvailable = false
        var downloading = false
    }

    func replace(_ file:URL?,channel:String) throws -> Result {
        let data = try file.map(Takeout.bytes) ?? Data()
        let rows = try file == nil ? [] : Takeout.parse(data)
        try Task.checkCancellation()
        let local = Self.local(channel)
        let stamp = Date()
        try Self.save(data,to:local,date:stamp,local:true)
        return try latest(channel:channel,since:nil,known:Self.snapshot(rows,at:Self.date(local) ?? stamp))
    }

    func latest(channel:String,since:Date?,known:Snapshot? = nil) throws -> Result {
        let local = Self.local(channel)
        var current = Self.date(local)
        var result = Result(snapshot:known)
        let folder = Self.cloudFolder()
        defer { if folder?.scoped == true { folder?.url.stopAccessingSecurityScopedResource() } }
        if let folder {
            let cloud = folder.url.appending(path:"watch-history-\(channel).json")
            do {
                try FileManager.default.createDirectory(at:cloud.deletingLastPathComponent(),withIntermediateDirectories:true)
                let flags = try? cloud.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey])
                if let status = flags?.ubiquitousItemDownloadingStatus,status != .current {
                    try FileManager.default.startDownloadingUbiquitousItem(at:cloud)
                    result.downloading = true
                } else {
                    var coordinationError:NSError?
                    var fileError:(any Error)?
                    NSFileCoordinator(filePresenter:nil).coordinate(writingItemAt:cloud,options:.forReplacing,error:&coordinationError) { url in
                        do {
                            let remote = Self.date(url)
                            if let remote,current.map({ remote > $0 }) ?? true {
                                let bytes = try Takeout.bytes(url)
                                let rows = try bytes.isEmpty ? [] : Takeout.parse(bytes)
                                try Self.save(bytes,to:local,date:remote,local:true)
                                if since != remote { result.snapshot = Self.snapshot(rows,at:remote) }
                                current = remote
                            } else if let stamp = current,remote.map({ stamp > $0 }) ?? true {
                                try Self.save(Takeout.bytes(local),to:url,date:stamp,local:false)
                            }
                        } catch { fileError = error }
                    }
                    if let error = coordinationError { throw error }
                    if let error = fileError { throw error }
                    result.cloudAvailable = true
                }
            } catch { result.cloudAvailable = false }
        }
        if result.snapshot == nil,let current,current != since {
            let bytes = try Takeout.bytes(local)
            result.snapshot = Self.snapshot(try bytes.isEmpty ? [] : Takeout.parse(bytes),at:current)
        }
        return result
    }

    private static func snapshot(_ rows:[WatchRecord],at date:Date) -> Snapshot {
        Snapshot(rows:rows,ids:Set(rows.map(\.id)),date:date)
    }
    private static func cloudFolder() -> (url:URL,scoped:Bool)? {
        let defaults = UserDefaults.standard
        if let bookmark = defaults.data(forKey:"takeoutCloudFolder") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData:bookmark,options:[.withoutUI],
                                  relativeTo:nil,bookmarkDataIsStale:&stale),url.startAccessingSecurityScopedResource() {
                if stale,let new = try? url.bookmarkData(options:[],includingResourceValuesForKeys:nil,relativeTo:nil) {
                    defaults.set(new,forKey:"takeoutCloudFolder")
                }
                return (url,true)
            }
        }
        return FileManager.default.url(forUbiquityContainerIdentifier:nil).map { ($0.appending(path:"WatchHistory"),false) }
    }
    private static func local(_ channel:String) -> URL {
        URL.applicationSupportDirectory.appending(path:"Takeout").appending(path:"watch-history-\(channel).json")
    }
    private static func date(_ url:URL) -> Date? {
        try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
    }
    private static func save(_ data:Data,to url:URL,date:Date,local:Bool) throws {
        if local { try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true) }
        try data.write(to:url,options:local ? [.atomic,.completeFileProtection] : [.atomic])
        try FileManager.default.setAttributes([.modificationDate:date],ofItemAtPath:url.path)
        if local {
            var location = url
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try location.setResourceValues(flags)
        }
    }
}

extension YouTubeAccount {
    private static var legacyImport:URL? {
        guard let key = UserDefaults.standard.string(forKey:"historySnapshot"),let uuid = UUID(uuidString:key) else { return nil }
        return URL.applicationSupportDirectory.appending(path:uuid.uuidString + ".json")
    }
    private var historyChannel:String? {
        guard connected,let id = channel?.id ?? UserDefaults.standard.string(forKey:"youtubeHistoryOwner"),
              id.range(of:"^UC[A-Za-z0-9_-]{22}$",options:.regularExpression) != nil else { return nil }
        return id
    }
    func scheduleHistoryRestore() {
        guard let channel = historyChannel,historyRestore == nil,!pending.contains("history") else { return }
        let session = sessionID
        historyRestore = Task {
            defer { if session == sessionID && !Task.isCancelled { historyRestore = nil } }
            for attempt in 0..<6 {
                guard let result = try? await TakeoutSync.shared.latest(channel:channel,since:historyDate),
                      !Task.isCancelled,session == sessionID else { return }
                acceptHistory(result)
                let legacyOwner = UserDefaults.standard.string(forKey:"legacyHistoryChannel")
                if historyDate == nil,imported.isEmpty,(legacyOwner == nil || legacyOwner == channel),let target = Self.legacyImport {
                    let rows = await Task.detached(priority:.utility) {
                        try? JSONDecoder().decode([WatchRecord].self,from:Data(contentsOf:target))
                    }.value
                    guard !Task.isCancelled,session == sessionID else { return }
                    if let rows {
                        UserDefaults.standard.set(channel,forKey:"legacyHistoryChannel")
                        imported = rows
                        importedIDs = Set(rows.map(\.id))
                        feedID = UUID()
                    }
                }
                guard result.downloading,attempt < 5 else { return }
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
    }

    static func removeLegacyImport() {
        if let target = legacyImport { try? FileManager.default.removeItem(at:target) }
        UserDefaults.standard.removeObject(forKey:"historySnapshot")
        UserDefaults.standard.removeObject(forKey:"legacyHistoryChannel")
    }
    func chooseHistoryFolder(_ folder:URL) throws {
        guard folder.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { folder.stopAccessingSecurityScopedResource() }
        let bookmark = try folder.bookmarkData(options:[],includingResourceValuesForKeys:nil,relativeTo:nil)
        UserDefaults.standard.set(bookmark,forKey:"takeoutCloudFolder")
        historyRestore?.cancel()
        historyRestore = nil
        scheduleHistoryRestore()
    }
    func importHistory(_ url:URL?) async throws {
        guard let channel = historyChannel,pending.insert("history").inserted else { throw AccountError.session }
        defer { pending.remove("history") }
        let session = sessionID
        historyRestore?.cancel()
        historyRestore = nil
        let result = try await TakeoutSync.shared.replace(url,channel:channel)
        guard session == sessionID else { throw AccountError.session }
        Self.removeLegacyImport()
        acceptHistory(result)
        if result.downloading {
            pending.remove("history")
            scheduleHistoryRestore()
        }
    }
    private func acceptHistory(_ result:TakeoutSync.Result) {
        historyCloudAvailable = result.cloudAvailable
        if let snapshot = result.snapshot {
            historyDate = snapshot.date
            importedIDs = snapshot.ids
            imported = snapshot.rows
            feedID = UUID()
        }
    }
}

struct AccountHistory:View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @Environment(YouTubeAccount.self) private var account
    @State private var picking = false
    @State private var pickingFolder = false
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
                    if !account.connected {
                        AccountLink()
                    } else if account.pending.contains("history") { ProgressView("Importing…") }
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
                        Text(problem).font(.footnote).foregroundStyle(.orange)
                    }
                    if account.historyCloudAvailable == false {
                        Label("iCloud Drive unavailable. History is saved on this device.",systemImage:"icloud.slash")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if account.connected {
                        Button("Choose iCloud Drive folder",systemImage:"folder") { pickingFolder = true }
                            .disabled(account.pending.contains("history"))
                    }
                    DisclosureGroup("Get watch-history.json from Google Takeout") {
                        Text("Select YouTube and YouTube Music, choose only History and set its format to JSON. Unzip the download and select history/watch-history.json.").font(.footnote)
                        Link("Google Takeout",destination:URL(string:"https://takeout.google.com/")!)
                    }
                    Link("Open live history on YouTube",destination:URL(string:"https://www.youtube.com/feed/history")!)
                } footer: {
                    Text(account.connected ?
                         "Tuba keeps the latest Takeout JSON for this YouTube channel in iCloud Drive when available, and a copy on this device. Matched videos are excluded from For You. The snapshot stays out of library exports." :
                         "Sign in to associate the Takeout file with your YouTube channel.")
                }
                FlowHistorySection()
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
        .task { account.scheduleHistoryRestore() }
        .sheet(isPresented:$picking) {
            HistoryFilePicker(onPick:importSelection)
        }
        .fileImporter(isPresented:$pickingFolder,allowedContentTypes:[.folder]) { selection in
            do { try account.chooseHistoryFolder(try selection.get()); problem = nil }
            catch { problem = error.localizedDescription }
        }
        .confirmationDialog("Remove the Takeout snapshot from Tuba and iCloud?",isPresented:$confirm) {
            Button("Remove copy",role:.destructive) {
                Task {
                    do { try await account.importHistory(nil); problem = nil }
                    catch { problem = error.localizedDescription }
                }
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
