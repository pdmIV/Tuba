import SwiftUI

struct TranscriptInsightsSettings: View {
    @Environment(Library.self) private var library
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var apiKey = ""
    @State private var credit = ""
    @State private var error:String?
    @State private var confirmClear = false

    private var enteredCredit:Double? {
        let format = FloatingPointFormatStyle<Double>(locale:locale)
        guard let value = try? format.parseStrategy.parse(credit),value.isFinite,value > 0 else { return nil }
        return value
    }

    var body:some View {
        @Bindable var insights = library.transcriptInsights
        Form {
            Section {
                Picker("Provider",selection:$insights.provider) {
                    ForEach(TranscriptProvider.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.disabled(insights.runningVideo != nil)
                if insights.provider == .apple {
                    LabeledContent("On-device model",value:insights.appleStatus)
                } else if insights.provider == .openAI {
                    LabeledContent("OpenAI model",value:OpenAITranscript.model)
                }
            } header: { Text("Transcript analysis") } footer: {
                Text("Apple Intelligence runs on this device. Remote providers receive captions only when you tap Analyze. FlowNeuro can use topics from the selected provider when you watch or rate a video. Discover related videos can use learned topics in YouTube searches.")
            }

            if insights.provider == .compatible {
                CompatibleTranscriptSettings(insights:insights)
            } else if insights.provider == .openAI || insights.hasAPIKey {
                Section {
                    SecureField(insights.hasAPIKey ? "Replace API key" : "OpenAI API key",text:$apiKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(insights.runningVideo != nil)
                    Button("Save API key",systemImage:"key") { saveKey(apiKey) }
                        .disabled(apiKey.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || insights.runningVideo != nil)
                    if insights.hasAPIKey {
                        Label("API key saved",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                        Button("Remove API key",role:.destructive) { saveKey(nil) }
                            .disabled(insights.runningVideo != nil)
                    }
                    if let error { Text(error).foregroundStyle(.secondary).font(.footnote) }
                    Link("OpenAI API keys",destination:URL(string:"https://platform.openai.com/api-keys")!)
                } header: { Text("OpenAI credentials") } footer: {
                    Text("Your key stays in this device’s Keychain. API billing is separate from a ChatGPT subscription.")
                }
            }

            if insights.provider != .compatible {
                Section {
                    let usage = insights.meter
                    LabeledContent("Estimated spend",value:usage.spent.formatted(.currency(code:"USD").precision(.fractionLength(2...6))))
                    LabeledContent("Total tokens",value:usage.totalTokens.formatted())
                    LabeledContent("Input tokens",value:usage.input.formatted())
                    LabeledContent("Output tokens",value:usage.output.formatted())
                    Button("Clear usage meter",role:.destructive) { confirmClear = true }
                        .disabled(insights.runningVideo != nil || usage.totalTokens == 0)
                } header: { Text("OpenAI usage") } footer: {
                    Text("Counts usage OpenAI reports for requests from Tuba on this device. Estimated spend uses standard API rates. Clearing the meter doesn’t change your OpenAI bill.")
                }

                Section {
                    if let credits = insights.credits {
                        let spent = credits.used(insights.meter)
                        let remaining = max(0,credits.starting-spent)
                        let fraction = remaining/credits.starting
                        VStack(alignment:.leading,spacing:10) {
                            LabeledContent("Estimated remaining",value:remaining.formatted(.currency(code:"USD").precision(.fractionLength(2...4))))
                            CreditBar(fraction:fraction)
                            LabeledContent("Credit left",value:fraction.formatted(.percent.precision(.fractionLength(0...2))))
                            LabeledContent("Used from this credit",value:spent.formatted(.currency(code:"USD").precision(.fractionLength(2...6))))
                            LabeledContent("Starting credit",value:credits.starting.formatted(.currency(code:"USD")))
                        }.monospacedDigit()
                    }
                    TextField("Starting credit (USD)",text:$credit).keyboardType(.decimalPad)
                    Button("Set credit amount") {
                        insights.setCredits(enteredCredit)
                        credit = ""
                    }.disabled(enteredCredit == nil)
                    if insights.credits != nil {
                        Button("Reset credit amount",role:.destructive) {
                            insights.setCredits(nil)
                            credit = ""
                        }
                    }
                    Link("OpenAI billing",destination:URL(string:"https://platform.openai.com/settings/organization/billing/overview")!)
                } header: { Text("Credit tracker") } footer: {
                    Text("Enter your available API credit. Tuba subtracts the cost of new requests from that amount. This is a local estimate, not a live balance or a spending limit.")
                }
            }
        }.oledList().navigationTitle("Transcript Insights").navigationBarTitleDisplayMode(.inline)
            .task { insights.refreshKeyStatus() }
            .onChange(of:phase) { _,value in if value == .active { insights.refreshKeyStatus() } }
            .confirmationDialog("Clear local OpenAI usage?",isPresented:$confirmClear,titleVisibility:.visible) {
                Button("Clear usage",role:.destructive) { insights.clearMeter() }
            } message: {
                Text("This resets tokens and estimated spend. The credit bar resets to the starting amount you entered.")
            }
    }

    private func saveKey(_ value:String?) {
        do {
            try library.transcriptInsights.saveAPIKey(value)
            apiKey = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct CompatibleTranscriptSettings: View {
    let insights:TranscriptInsights
    @State private var address = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var error:String?

    private var changed:Bool {
        address != insights.custom?.url.absoluteString || model != insights.custom?.model
    }
    var body:some View {
        Section {
            TextField("https://example.com/v1",text:$address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Model ID",text:$model)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save endpoint") {
                save { try insights.saveEndpoint(TranscriptEndpoint(address:address,model:model)) }
            }.disabled(!changed)
            if let endpoint = insights.custom {
                LabeledContent("Saved server",value:endpoint.url.host ?? "")
                LabeledContent("API",value:endpoint.usesResponses ? "Responses" : "Chat Completions")
                Button("Remove endpoint and key",role:.destructive) { save { try insights.saveEndpoint(nil) } }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("OpenAI-compatible server") } footer: {
            Text("Use a trusted HTTPS API base URL or a full URL ending in /chat/completions or /responses. Changing the endpoint removes its saved key. Custom requests are excluded from the OpenAI usage meter.")
        }
        .disabled(insights.runningVideo != nil)
        .onAppear { reload() }
        if let endpoint = insights.custom,!changed {
            Section {
                SecureField(insights.hasCustomKey ? "Replace server key" : "Optional API key",text:$apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save server key") { save { try insights.saveAPIKey(apiKey,forCustom:true) } }
                    .disabled(apiKey.isEmpty)
                if insights.hasCustomKey {
                    Label("Server key saved",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                    Button("Remove server key",role:.destructive) {
                        save { try insights.saveAPIKey(nil,forCustom:true) }
                    }
                }
            } header: { Text("Credentials for \(endpoint.url.host ?? "")") } footer: {
                Text("This key is stored in the device Keychain separately from your OpenAI key. Leave it blank for a server without authentication.")
            }.disabled(insights.runningVideo != nil)
        }
    }
    private func reload() {
        address = insights.custom?.url.absoluteString ?? ""
        model = insights.custom?.model ?? ""
        apiKey = ""
    }
    private func save(_ change:() throws -> Void) {
        do {
            try change()
            reload()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct CreditBar: View {
    let fraction:Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body:some View {
        GeometryReader { geometry in
            Capsule().fill(.quaternary)
                .overlay(alignment:.leading) {
                    if fraction > 0 {
                        TimelineView(.animation(minimumInterval:1.0/30,paused:reduceMotion || phase != .active)) { timeline in
                            let offset = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                                .truncatingRemainder(dividingBy:6) / 6
                            let colors = (0...12).map { index in
                                Color(hue:(Double(index)/12 + offset).truncatingRemainder(dividingBy:1),
                                      saturation:0.78,brightness:0.98)
                            }
                            Capsule().fill(LinearGradient(colors:colors,startPoint:.leading,endPoint:.trailing))
                        }.frame(width:geometry.size.width * CGFloat(fraction))
                    }
                }
        }.frame(height:12).accessibilityHidden(true)
    }
}

struct TranscriptInsightSection: View {
    @Environment(Library.self) private var library
    @Environment(Playback.self) private var player
    let clip:Clip

    var body:some View {
        let insights = library.transcriptInsights
        Section("Transcript insights") {
            if library.privateMode {
                Text("Transcript analysis is paused while history is paused.").foregroundStyle(.secondary)
            } else if let saved = insights.summary(for:clip.id) {
                Text(verbatim:saved.result.summary).textSelection(.enabled)
                if !saved.result.topics.isEmpty {
                    VStack(alignment:.leading,spacing:4) {
                        Text("Topics").font(.subheadline.bold())
                        Text(verbatim:saved.result.topics.joined(separator:" · "))
                    }
                } else {
                    Text("The model found no topics for FlowNeuro.").font(.caption).foregroundStyle(.secondary)
                }
                Label(saved.sampled ? "Based on excerpts from across the transcript" : "Based on the available transcript",
                      systemImage:"text.alignleft").font(.caption).foregroundStyle(.secondary)
            } else if insights.runningVideo == clip.id {
                ProgressView("Analyzing transcript…")
            } else {
                if let message = insights.problem(for:clip.id) {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if insights.provider == .off || (insights.provider == .openAI && !insights.hasAPIKey)
                    || (insights.provider == .compatible && insights.custom == nil) {
                    NavigationLink("Set up transcript analysis") { TranscriptInsightsSettings() }
                } else {
                    Button("Analyze with \(insights.provider.rawValue)",systemImage:"sparkles") {
                        let page = player.transcriptSource(for:clip.id)
                        Task { await insights.analyze(clip,watchPage:page,allowed:{ !library.privateMode }) }
                    }.disabled(!insights.canAnalyze)
                    if insights.provider == .openAI {
                        Text("Sends caption text to OpenAI and uses API credits.").font(.caption).foregroundStyle(.secondary)
                    } else if insights.provider == .compatible,let endpoint = insights.custom {
                        Text("Sends caption text to \(endpoint.url.host ?? "") using \(endpoint.model). Your provider may charge for this request.")
                            .font(.caption).foregroundStyle(.secondary)
                        NavigationLink("Server settings") { TranscriptInsightsSettings() }
                    } else if insights.provider == .apple && !insights.canAnalyze && insights.runningVideo == nil {
                        Text(insights.appleStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
