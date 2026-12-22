import SwiftUI

struct FlowHistorySection: View {
    @Environment(Library.self) private var library
    @Environment(YouTubeAccount.self) private var account
    @AppStorage("flowNeuro") private var enabled = false
    @AppStorage("flowHistoryLimit") private var limit = 2000
    @State private var busy = false
    @State private var status:String?
    private let limits = 100...10_000

    private var selection:Int { min(limits.upperBound,max(limits.lowerBound,limit)) }
    private func seedInfo(_ count:Int) -> FlowState.HistorySeed {
        .init(date:account.historyDate,limit:count,importedCount:account.imported.count,firstID:account.imported.first?.id)
    }

    var body: some View {
        Section {
            LabeledContent("Takeout videos to use",value:selection.formatted()).monospacedDigit()
            if !account.imported.isEmpty {
                Text("\(account.imported.count.formatted()) available in the imported file")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Slider(value:Binding(get:{ Double(selection) },set:{ limit = Int($0.rounded()) }),
                   in:Double(limits.lowerBound)...Double(limits.upperBound),step:100)
                .accessibilityLabel("Takeout videos to use")
                .accessibilityValue(selection.formatted())
                .disabled(busy)
            Button { seed() } label: {
                HStack {
                    Text("Use existing watch history")
                    Spacer()
                    if !busy && !library.flow.storageError && library.flow.state.historySeed == seedInfo(selection) {
                        Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityLabel("History imported successfully")
                    }
                }
            }.disabled(busy || !enabled || !library.flow.enabled || (library.data.history.isEmpty && account.imported.isEmpty))
            if busy { ProgressView("Learning from history…") }
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("FlowNeuro profile")
        } footer: {
            if !enabled { Text("Turn on FlowNeuro in Settings → Recommendations to use history in your profile.") }
            else {
                Text("Use local watches plus up to this many recent Takeout videos. This adds to what FlowNeuro has already learned and does not change the saved history file.")
            }
        }
        .onChange(of:seedInfo(selection)) { _,_ in status = nil }
    }

    private func seed() {
        let count = selection
        busy = true
        status = nil
        Task {
            defer { busy = false }
            await account.historyRestore?.value
            let info = seedInfo(count)
            let local = library.data.history, imported = Array(account.imported.prefix(count))
            guard library.flow.enabled,!local.isEmpty || !imported.isEmpty else { return }
            library.flow.edit { state in
                let dated = Dictionary(imported.map { ($0.id,$0.time) },uniquingKeysWith:max)
                var ids = Set<String>()
                let clips = (local + imported.map(\.clip)).filter { ids.insert($0.id).inserted }
                state.bootstrap(clips,dated:dated,limit:clips.count)
                if clips.contains(where:{ !$0.id.isEmpty && !$0.title.isEmpty && $0.title != $0.id }) {
                    state.historySeed = info
                }
            }
            await library.flow.flush()
            status = library.flow.state.historySeed == info && !library.flow.storageError ?
                "History processed locally." : "History couldn’t be processed."
        }
    }
}
