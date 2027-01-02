import SwiftUI
import MetricKit

// In-memory samples only. No content identifiers or URLs are collected.
struct StartupSamples {
    private(set) var times:[String:[Int]] = [:]

    mutating func record(path:String,milliseconds:Int) {
        guard milliseconds >= 0 else { return }
        times[path,default:[]].append(milliseconds)
        if times[path,default:[]].count > 50 { times[path]?.removeFirst() }
    }

    func median(_ path:String) -> Int? {
        guard let values = times[path]?.sorted(),!values.isEmpty else { return nil }
        let mid = values.count / 2
        return values.count.isMultiple(of:2) ? (values[mid-1] + values[mid]) / 2 : values[mid]
    }
}

struct PerformanceView:View {
    @Environment(Playback.self) private var player
    @State private var report:MXMetricPayload?
    private let labels = ["cold":"New stream","preview":"Buffered preview","preview-source":"Preparing preview",
                          "preview-lookup":"Preview lookup","recent":"Recent stream","short":"Shorts","local":"Downloads","retry":"Retried stream"]

    var body:some View {
        Form {
            Section {
                let samples = player.startupSamples
                if samples.times.isEmpty {
                    Text("Play a video to see startup times.").foregroundStyle(.secondary)
                } else {
                    ForEach(samples.times.keys.sorted(),id:\.self) { path in
                        if let ms = samples.median(path) {
                            LabeledContent {
                                Text("\(ms) ms").monospacedDigit()
                            } label: {
                                Text(labels[path] ?? path)
                                let count = samples.times[path]?.count ?? 0
                                Text(count == 1 ? "1 start" : "\(count) starts")
                            }
                        }
                    }
                    Button("Reset startup times") { player.startupSamples = StartupSamples() }
                }
            } header: { Text("Time to first frame") } footer: {
                Text("Median time from opening a video until the player has a frame ready. Includes up to 50 starts per category this session. Private playback is excluded.")
            }
            Section {
                if let report {
                    LabeledContent("From",value:report.timeStampBegin.formatted(date:.abbreviated,time:.shortened))
                    LabeledContent("To",value:report.timeStampEnd.formatted(date:.abbreviated,time:.shortened))
                    if let cpu = report.cpuMetrics {
                        LabeledContent("CPU time",value:seconds(cpu.cumulativeCPUTime))
                    }
                    if let gpu = report.gpuMetrics {
                        LabeledContent("GPU time",value:seconds(gpu.cumulativeGPUTime))
                    }
                    if let network = report.networkTransferMetrics {
                        LabeledContent("Wi-Fi downloads",value:bytes(network.cumulativeWifiDownload))
                        LabeledContent("Cellular downloads",value:bytes(network.cumulativeCellularDownload))
                    }
                    if let memory = report.memoryMetrics {
                        LabeledContent("Peak memory",value:bytes(memory.peakMemoryUsage))
                    }
                    if report.includesMultipleApplicationVersions {
                        Text("This report covers multiple builds.").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Waiting for the first iOS report.").foregroundStyle(.secondary)
                }
            } header: { Text("Latest iOS report") } footer: {
                Text("iOS reports resource use across the entire app, including private playback. These totals depend on how long you used Tuba. For battery usage, open Settings → Battery on your device.")
            }
        }
        .oledList()
        .navigationTitle("Performance")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            report = MXMetricManager.shared.pastPayloads.max { $0.timeStampEnd < $1.timeStampEnd }
        }
    }

    private func seconds(_ value:Measurement<UnitDuration>) -> String {
        value.converted(to:.seconds).value.formatted(.number.precision(.fractionLength(1))) + " s"
    }
    private func bytes(_ value:Measurement<UnitInformationStorage>) -> String {
        ByteCountFormatter.string(fromByteCount:Int64(value.converted(to:.bytes).value),countStyle:.file)
    }
}
