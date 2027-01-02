import XCTest
import FoundationModels
@testable import Tuba

final class TranscriptInsightsTests:XCTestCase {
    func testTimedChaptersUseOnlyGroundedOrderedBreaks() throws {
        let cues:[CaptionCue] = [0,5,20,40,58].map { time in
            CaptionCue(tStartMs:time*1000,dDurationMs:1000,segs:[.init(utf8:"Part \(time)")])
        }
        let transcript = try XCTUnwrap(VideoTranscript(cues:cues))
        let input = try ChapterInput(transcript,duration:60,local:false)
        let output = ChapterOutline(chapters:[
            .init(start:0,title:" Introduction "),.init(start:5,title:"Too close"),
            .init(start:17,title:"Invented"),.init(start:20,title:"Main idea"),
            .init(start:20,title:"Duplicate"),.init(start:40,title:"Wrap up"),
            .init(start:58,title:"Too late"),.init(start:200,title:"Out of bounds")
        ])
        let valid = try output.validated(for:input)
        XCTAssertEqual(valid.map(\.start),[0,20,40])
        XCTAssertEqual(valid.first?.title,"Introduction")
        let timeline = ChapterTimeline(valid.map { Chapter(id:$0.start,title:$0.title) },duration:60)
        XCTAssertEqual(timeline.title(at:21),"Main idea")
        XCTAssertEqual(timeline.target(at:101,width:300,holding:nil).snap,20)
        XCTAssertThrowsError(try ChapterOutline(chapters:[.init(start:20,title:"Missing opening")]).validated(for:input))
        XCTAssertThrowsError(try ChapterInput(transcript,duration:.infinity,local:true))
    }

    func testChapterExcerptsIncludeConclusionAndBoundBytes() throws {
        let cues:[CaptionCue] = (0..<3600).map { second in
            CaptionCue(tStartMs:second*1000,dDurationMs:900,segs:[.init(utf8:"Topic \(second) 文")])
        }
        let transcript = try XCTUnwrap(VideoTranscript(cues:cues))
        for local in [true,false] {
            let input = try ChapterInput(transcript,duration:3600,local:local)
            XCTAssertLessThanOrEqual(input.text.utf8.count,local ? 2600 : 16000)
            XCTAssertTrue(input.starts.contains(0))
            XCTAssertGreaterThan(input.starts.max() ?? 0,3400)
        }
    }

    func testChapterRequestSchemaAndCompatibleResponse() throws {
        let request = try OpenAITranscript.request("[0] Start",instructions:"test",key:"test",custom:nil,chapters:true)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? [String:Any])
        let text = try XCTUnwrap(body["text"] as? [String:Any])
        let format = try XCTUnwrap(text["format"] as? [String:Any])
        XCTAssertEqual(format["name"] as? String,"video_chapters")
        XCTAssertEqual(body["store"] as? Bool,false)
        let endpoint = try TranscriptEndpoint(address:"https://example.com/v1",model:"example")
        let json = #"{"chapters":[{"start":0,"title":"Start"},{"start":90,"title":"Results"}]}"#
        let data = try JSONSerialization.data(withJSONObject:["choices":[["message":["content":json]]]])
        let response = try OpenAITranscript.decode(data,status:200,custom:endpoint)
        let outline:ChapterOutline = try response.decodeText()
        XCTAssertEqual(outline.chapters.last?.start,90)
    }

    func testAppleSectionsPreserveOrderAndLabelSampling() throws {
        let text = "Opening. " + String(repeating:"Music 🎵 and 世界. ",count:28) + "Conclusion."
        let transcript = try XCTUnwrap(VideoTranscript(cues:[.init(tStartMs:0,dDurationMs:6_000,segs:[.init(utf8:text)])]))
        let full = transcript.appleSections(byteLimit:80)
        XCTAssertFalse(full.sampled)
        XCTAssertGreaterThan(full.parts.count,1)
        XCTAssertEqual(full.parts.joined(),text)
        XCTAssertTrue(full.parts.allSatisfy { $0.utf8.count <= 80 })
        let sampled = transcript.appleSections(byteLimit:40,maxSections:3)
        XCTAssertTrue(sampled.sampled)
        XCTAssertEqual(sampled.parts.count,3)
        XCTAssertTrue(sampled.parts[0].hasPrefix("Opening."))
        XCTAssertTrue(text.hasSuffix(sampled.parts[2]))
        let unbroken = String(repeating:"🎵",count:21)
        let unicode = try XCTUnwrap(VideoTranscript(cues:[.init(tStartMs:0,dDurationMs:nil,segs:[.init(utf8:unbroken)])]))
        XCTAssertEqual(unicode.appleSections(byteLimit:15).parts.joined(),unbroken)
    }

    func testAppleNotesRejectUnmarkedOrEmptyOutput() throws {
        XCTAssertEqual(try TranscriptInsights.appleNote(" NOTE: A concise note. "),"A concise note.")
        XCTAssertThrowsError(try TranscriptInsights.appleNote("I can't help with this."))
        XCTAssertThrowsError(try TranscriptInsights.appleNote("NOTE:  "))
    }

    func testWatchPanelFallback() async throws {
        let id = "abcdefghijk"
        let html = #"""
        <script>ytInitialPlayerResponse={"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"abcdefghijk","title":"}"},"captions":{"captionTracks":[
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=wrong"},
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&sig=a%2Bb%3D&fmt=vtt"}]}};var other={};</script>
        <script>window["ytInitialData"]={"currentVideoEndpoint":{"watchEndpoint":{"videoId":"abcdefghijk"}},"engagementPanels":[{"engagementPanelSectionListRenderer":{"content":{"continuationItemRenderer":{"continuationEndpoint":{"getTranscriptEndpoint":{"params":"opaque"}}}}}}]};</script>
        "INNERTUBE_CLIENT_VERSION": "1.2.3"
        """#
        var page = try FeedParser.initial(html)
        page.media = PublicMedia.parse(html,id:id)
        XCTAssertEqual(page.media?.captions?.absoluteString,"https://www.youtube.com/api/timedtext?v=abcdefghijk&sig=a%2Bb%3D&fmt=json3")
        let transcript = try await VideoTranscript.load(id:id,page:page) { request in
            if request.httpMethod == "GET" { return try CaptionCue.decode(Data()) }
            XCTAssertEqual(request.url?.path,"/youtubei/v1/get_transcript")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),nil)
            let body = try JSONSerialization.jsonObject(with:request.httpBody ?? Data()) as? ObjectMap
            XCTAssertEqual(body?["params"] as? String,"opaque")
            return try CaptionCue.decode(Data(#"{"actions":[{"transcriptSegmentListRenderer":{"initialSegments":[{},{"transcriptSegmentRenderer":{"startMs":"0","endMs":"123","snippet":{"runs":[{"text":"Hello "},{"text":"world"}]}}}]}}]}"#.utf8))
        }
        XCTAssertEqual(transcript.text,"Hello world")
        page.watchID = "zyxwvutsrqp"
        do {
            _ = try await VideoTranscript.load(id:id,page:page) { _ in XCTFail("Wrong video"); return [] }
            XCTFail("Expected rejection")
        } catch TranscriptError.watchPage {}
    }

    func testAlternateTrackAndMissingCaptions() async throws {
        let id = "abcdefghijk"
        var media = PublicMedia(id:id,status:"OK",title:nil)
        media.captionTracks = ["one","two"].compactMap { URL(string:"https://www.youtube.com/api/timedtext?track=\($0)") }
        let transcript = try await VideoTranscript.load(id:id,page:Page(media:media)) { request in
            if request.url?.query == "track=one" { throw TranscriptError.captionHTTP(403) }
            return try CaptionCue.decode(Data(#"{"events":[{"tStartMs":0,"segs":[{"utf8":"Second track"}]}]}"#.utf8))
        }
        XCTAssertEqual(transcript.text,"Second track")
        media.captionTracks = []
        do {
            _ = try await VideoTranscript.load(id:id,page:Page(media:media)) { _ in XCTFail("No track"); return [] }
            XCTFail("Expected missing captions")
        } catch TranscriptError.noCaptions {}
    }

    func testMobilePlayerTranscriptAndFallback() async throws {
        let id = "abcdefghijk"
        let response:@Sendable (URLRequest,Int) -> HTTPURLResponse = { request,status in
            HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil)!
        }
        let playerJSON = Data(#"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"abcdefghijk"},"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&sig=a%2Bb%3D&fmt=srv3","languageCode":"en"}]}}}"#.utf8)
        let captionJSON = Data(#"{"events":[{"tStartMs":0,"dDurationMs":1500,"segs":[{"utf8":"From mobile player"}]}]}"#.utf8)
        // Primary iOS client fails with 400; Android fallback succeeds with fmt=json3.
        let transcript = try await VideoTranscript.loadFromPlayer(id:id) { request in
            if request.url?.path == "/youtubei/v1/player" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? ObjectMap)
                let client = try XCTUnwrap((body["context"] as? ObjectMap)?["client"] as? ObjectMap)
                if client["clientName"] as? String == "IOS" {
                    return (Data(),response(request,400))
                }
                XCTAssertEqual(client["clientName"] as? String,"ANDROID")
                XCTAssertEqual(body["videoId"] as? String,id)
                return (playerJSON,response(request,200))
            }
            XCTAssertEqual(request.url?.absoluteString,"https://www.youtube.com/api/timedtext?v=abcdefghijk&sig=a%2Bb%3D&fmt=json3")
            XCTAssertEqual(request.value(forHTTPHeaderField:"Referer"),"https://www.youtube.com/watch?v=\(id)")
            return (captionJSON,response(request,200))
        }
        XCTAssertEqual(transcript.text,"From mobile player")

        // Mismatched videoId in player payload is rejected cleanly.
        let wrongVideo = Data(#"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"zzzzzzzzzzz"}}"#.utf8)
        do {
            _ = try await VideoTranscript.loadFromPlayer(id:id) { request in
                (wrongVideo,response(request,200))
            }
            XCTFail("Expected captionFormat rejection for mismatched video ID")
        } catch TranscriptError.captionFormat {}

        // Live video in player payload stops immediately with noCaptions.
        let liveVideo = Data(#"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"abcdefghijk","isLive":true}}"#.utf8)
        do {
            _ = try await VideoTranscript.loadFromPlayer(id:id) { request in
                (liveVideo,response(request,200))
            }
            XCTFail("Expected noCaptions for live video")
        } catch TranscriptError.noCaptions {}
    }

    func testRegionalCaptionPriority() throws {
        let id = "abcdefghijk"
        let html = #"""
        <script>ytInitialPlayerResponse={"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"abcdefghijk"},"captions":{"captionTracks":[
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=ar","languageCode":"ar"},
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=en-US","languageCode":"en-US"}
        ]}};</script>
        """#
        let media = try XCTUnwrap(PublicMedia.parse(html,id:id))
        if Locale.current.language.languageCode?.identifier == "en" {
            XCTAssertEqual(media.captionTracks.first?.query?.contains("lang=en-US"),true)
        } else {
            XCTAssertEqual(media.captionTracks.count,2)
        }
    }

    func testCaptionEventsWithPartialData() throws {
        let data = Data(#"{"events":[null,{"tStartMs":"0","segs":[{},{"utf8":"Welcome"}]},{"tStartMs":1000,"segs":[{"utf8":"back"}]}]}"#.utf8)
        let cues = try CaptionCue.decode(data)
        XCTAssertEqual(VideoTranscript(cues:cues)?.text,"Welcome back")
        XCTAssertThrowsError(try CaptionCue.decode(Data()))
        XCTAssertThrowsError(try CaptionCue.decode(Data("<html>".utf8)))
    }

    func testEndpointValidationAndRequestIsolation() throws {
        for raw in ["http://example.com/v1","https://key@example.com","https://example.com?token=x",
                    "https://example.com/#secret","/v1","https://"] {
            XCTAssertThrowsError(try TranscriptEndpoint(address:raw,model:"test"))
        }
        XCTAssertThrowsError(try TranscriptEndpoint(address:"https://example.com",model:" "))
        let server = try TranscriptEndpoint(address:" https://example.com/api/v1/ ",model:" org/model ")
        XCTAssertEqual(server.url.absoluteString,"https://example.com/api/v1/chat/completions")
        let chat = try OpenAITranscript.request("caption",instructions:"test",key:"custom-token",custom:server)
        XCTAssertEqual(chat.url,server.url)
        XCTAssertEqual(chat.value(forHTTPHeaderField:"Authorization"),"Bearer custom-token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(chat.httpBody)) as? [String:Any])
        XCTAssertEqual(body["model"] as? String,"org/model")
        XCTAssertEqual((body["messages"] as? [[String:String]])?.last?["content"],"caption")
        XCTAssertTrue(body["reasoning"] == nil && body["prompt_cache_options"] == nil && body["text"] == nil)

        let responses = try TranscriptEndpoint(address:"https://example.com/v1/responses",model:"test")
        XCTAssertTrue(responses.account != server.account && responses.account != "OpenAI")
        let anonymous = try OpenAITranscript.request("caption",instructions:"test",key:nil,custom:responses)
        XCTAssertTrue(anonymous.value(forHTTPHeaderField:"Authorization") == nil)
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(anonymous.httpBody)) as? [String:Any])
        XCTAssertEqual(input["input"] as? String,"caption")
        XCTAssertEqual(input["store"] as? Bool,false)
        XCTAssertThrowsError(try OpenAITranscript.request("caption",instructions:"test",key:nil,custom:nil))
        let standard = try OpenAITranscript.request("caption",instructions:"test",key:"sk-example",custom:nil)
        XCTAssertEqual(standard.url?.absoluteString,"https://api.openai.com/v1/responses")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(standard.httpBody)) as? [String:Any])
        XCTAssertEqual(payload["model"] as? String,OpenAITranscript.model)
        XCTAssertTrue(payload["text"] != nil && payload["messages"] == nil)
    }

    func testProviderOutputsAndFailures() throws {
        let chat = try TranscriptEndpoint(address:"https://example.com",model:"custom")
        let responses = try TranscriptEndpoint(address:"https://example.com/v1/responses/",model:"custom")
        let content = #"{"summary":" An introduction to jazz. ","topics":["Jazz"," jazz ","","Guitar"]}"#
        let envelope:[String:Any] = ["status":"completed","output":[["content":[["type":"output_text","text":content]]]],
                                    "usage":["input_tokens":80,"output_tokens":20]]
        let data = try JSONSerialization.data(withJSONObject:envelope)
        let standard = try OpenAITranscript.decode(data,status:200,custom:nil)
        XCTAssertEqual(standard.usage?.inputTokens,80)
        let vendor = try OpenAITranscript.decode(data,status:200,custom:responses)
        XCTAssertTrue(vendor.usage == nil)
        let expected = try standard.summary()
        XCTAssertEqual(expected.topics,["Jazz","Guitar"])
        let actual = try vendor.summary()
        XCTAssertEqual(actual.topics,expected.topics)
        func completion(_ text:String,_ reason:String) throws -> TranscriptSummary {
            let reply = ["choices":[["finish_reason":reason,"message":["content":text]]]]
            let bytes = try JSONSerialization.data(withJSONObject:reply)
            return try OpenAITranscript.decode(bytes,status:200,custom:chat).summary()
        }
        let result = try completion("```json\n\(content)\n```","stop")
        XCTAssertEqual(result.summary,"An introduction to jazz.")
        XCTAssertEqual(result.topics,expected.topics)
        XCTAssertThrowsError(try completion(content,"length"))
        XCTAssertThrowsError(try completion("bad JSON","stop"))
        XCTAssertThrowsError(try OpenAITranscript.decode(data,status:401,custom:responses))
        XCTAssertThrowsError(try OpenAITranscript.decode(data,status:200,custom:chat))
    }

    @MainActor func testCacheIsScopedAndCleared() throws {
        let suite = "TranscriptTests."+UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { storage.removePersistentDomain(forName:suite) }
        let endpoint = try TranscriptEndpoint(address:"https://example.com/v1",model:"custom")
        let summary = TranscriptSummary(summary:"Example",topics:["Jazz"])
        let values = [
            TranscriptInsights.Saved(video:"abcdefghijk",provider:.apple,model:"Apple Intelligence",result:summary,sampled:false),
            TranscriptInsights.Saved(video:"abcdefghijk",provider:.compatible,model:"custom",result:summary,sampled:false,endpoint:endpoint.url)
        ]
        storage.set(try JSONEncoder().encode(values),forKey:"transcriptSummaries")
        let insights = TranscriptInsights(ephemeral:false,storage:storage)
        XCTAssertTrue(insights.summary(for:"abcdefghijk") == nil)
        insights.provider = .apple
        XCTAssertEqual(insights.summary(for:"abcdefghijk")?.result.topics,["Jazz"])
        XCTAssertTrue(insights.summary(for:"other") == nil)
        insights.provider = .openAI
        XCTAssertTrue(insights.summary(for:"abcdefghijk") == nil)
        insights.provider = .compatible
        try insights.saveEndpoint(endpoint)
        XCTAssertEqual(insights.summary(for:"abcdefghijk")?.model,"custom")
        try insights.saveEndpoint(TranscriptEndpoint(address:"https://example.com/v1",model:"different"))
        XCTAssertTrue(insights.summary(for:"abcdefghijk") == nil)
        insights.clearSummaries()
        insights.provider = .apple
        XCTAssertTrue(insights.summary(for:"abcdefghijk") == nil)
        XCTAssertTrue(storage.data(forKey:"transcriptSummaries") == nil)
    }

    @MainActor func testSwitchingProvidersNeverRelabelsCachedAnalysis() throws {
        let suite = "TranscriptTests."+UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { storage.removePersistentDomain(forName:suite) }
        let id = "abcdefghijk"
        let remote = TranscriptInsights.Saved(video:id,provider:.openAI,model:OpenAITranscript.model,
                                              result:.init(summary:"Remote",topics:["Jazz"]),sampled:false)
        let local = TranscriptInsights.Saved(video:id,provider:.apple,model:"Apple Intelligence",
                                             result:.init(summary:"Local",topics:["Guitar"]),sampled:false)
        storage.set(try JSONEncoder().encode([remote,local]),forKey:"transcriptSummaries")
        let insights = TranscriptInsights(ephemeral:false,storage:storage)
        for provider in [TranscriptProvider.openAI,.apple,.off,.apple,.openAI] {
            insights.provider = provider
            let expected:String? = provider == .off ? nil : (provider == .apple ? "Local" : "Remote")
            XCTAssertEqual(insights.summary(for:id)?.result.summary,expected)
        }
    }

    @MainActor func testServerKeySurvivesSettingsResetAndCanBeDeleted() throws {
        let suite = "TranscriptTests."+UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName:suite))
        let endpoint = try TranscriptEndpoint(address:"https://example.invalid/\(UUID().uuidString)",model:"test")
        defer {
            try? TranscriptAPIKey.remove(account:endpoint.account,storage:.device)
            storage.removePersistentDomain(forName:suite)
        }
        let original = TranscriptInsights(ephemeral:false,storage:storage)
        original.provider = .compatible
        try original.saveEndpoint(endpoint)
        try original.saveAPIKey("test-only",forCustom:true)
        XCTAssertEqual(original.customStorage,.device)
        storage.removePersistentDomain(forName:suite)
        let restored = TranscriptInsights(ephemeral:false,storage:storage)
        restored.provider = .compatible
        restored.refreshKeyStatus()
        XCTAssertTrue(restored.otherServerAccounts.contains(endpoint.account))
        try restored.saveEndpoint(endpoint)
        XCTAssertTrue(restored.hasCustomKey)
        try restored.removeKey(account:endpoint.account)
        XCTAssertFalse(restored.hasCustomKey)
        XCTAssertNil(try TranscriptAPIKey.read(account:endpoint.account))
    }

    @MainActor func testOnDeviceTranscriptGeneration() async throws {
        #if targetEnvironment(simulator)
        // A simulator can report .available even when its host has no model assets.
        throw XCTSkip("Live transcript generation requires an Apple Intelligence device")
        #else
        guard case .available = SystemLanguageModel.default.availability else {
            throw XCTSkip("Requires an available Apple Intelligence model")
        }
        let text = "A jazz guitarist demonstrates improvisation over a blues progression. She plays a short guitar solo and repeats the melody."
        let transcript = try XCTUnwrap(VideoTranscript(cues:[.init(tStartMs:0,dDurationMs:6000,segs:[.init(utf8:text)])]))
        let (summary,sampled) = try await TranscriptInsights.appleSummary(transcript)
        XCTAssertFalse(sampled)
        XCTAssertFalse(summary.summary.isEmpty)
        XCTAssertTrue((1...6).contains(summary.topics.count))
        #endif
    }

    func testPreferredLanguageMatchingAndNormalization() {
        XCTAssertEqual(PreferredLanguage.normalize("en"),"en")
        XCTAssertEqual(PreferredLanguage.normalize("invalid"),PreferredLanguage.system)
        XCTAssertEqual(PreferredLanguage.normalizeTag("en.4"),"en")
        XCTAssertEqual(PreferredLanguage.normalizeTag("es_US.10"),"es-us")
        XCTAssertEqual(PreferredLanguage.baseCode(of:"zh-CN"),"zh-hans")
        XCTAssertEqual(PreferredLanguage.baseCode(of:"zh-TW"),"zh-hant")
        XCTAssertEqual(PreferredLanguage.resolvedCode(for:"fr",locale:Locale(identifier:"en_US")),"fr")
        XCTAssertEqual(PreferredLanguage.resolvedCode(for:"system",locale:Locale(identifier:"es_ES")),"es")
        XCTAssertEqual(PreferredLanguage.displayName(for:"en"),"English")
        XCTAssertEqual(PreferredLanguage.displayName(for:"zh-Hans"),"Simplified Chinese")
        XCTAssertEqual(PreferredLanguage.fallbackLanguages(for:"zh-Hant"),["zh-Hant","zh"])

        let candidates:[PreferredLanguage.TrackCandidate] = [
            .init(tag:"ar",displayName:"Arabic (default)",isOriginal:false,isDubbed:true,isAccessibleDescription:false,isForced:false,isAutoGenerated:false,isDefault:true),
            .init(tag:"en",displayName:"English (audio description)",isOriginal:false,isDubbed:false,isAccessibleDescription:true,isForced:false,isAutoGenerated:false,isDefault:false),
            .init(tag:"en",displayName:"English (dubbed)",isOriginal:false,isDubbed:true,isAccessibleDescription:false,isForced:false,isAutoGenerated:false,isDefault:false),
            .init(tag:"en.4",displayName:"English (original)",isOriginal:true,isDubbed:false,isAccessibleDescription:false,isForced:false,isAutoGenerated:false,isDefault:false)
        ]
        XCTAssertEqual(PreferredLanguage.bestTrackIndex(in:candidates,preferred:"en",requireMatch:true),3)
        XCTAssertEqual(PreferredLanguage.bestTrackIndex(in:candidates,preferred:"ar",requireMatch:true),0)
        XCTAssertNil(PreferredLanguage.bestTrackIndex(in:candidates,preferred:"ja",requireMatch:true))
    }

    func testPublicMediaHonorsExplicitPreferredLanguage() throws {
        let id = "abcdefghijk"
        let html = #"""
        <script>ytInitialPlayerResponse={"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"abcdefghijk"},"captions":{"captionTracks":[
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=ar","languageCode":"ar"},
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=en","languageCode":"en","kind":"asr"},
        {"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=es","languageCode":"es"}
        ]},"streamingData":{"adaptiveFormats":[
        {"url":"https://cdn.googlevideo.com/ar-audio","mimeType":"audio/mp4","audioTrack":{"id":"ar.10","displayName":"Arabic","audioIsDefault":true}},
        {"url":"https://cdn.googlevideo.com/en-audio","mimeType":"audio/mp4","audioTrack":{"id":"en.4","displayName":"English (original)","audioIsDefault":false}}
        ]}};</script>
        """#
        let english = try XCTUnwrap(PublicMedia.parse(html,id:id,language:"en"))
        XCTAssertEqual(english.captionTracks.first?.query?.contains("lang=en"),true)
        XCTAssertEqual(english.audio?.lastPathComponent,"en-audio")

        let spanish = try XCTUnwrap(PublicMedia.parse(html,id:id,language:"es"))
        XCTAssertEqual(spanish.captionTracks.first?.query?.contains("lang=es"),true)
        let arabic = try XCTUnwrap(PublicMedia.parse(html,id:id,language:"ar"))
        XCTAssertEqual(arabic.audio?.lastPathComponent,"ar-audio")
    }

    @MainActor func testTranscriptInstructionsAndPlayerRequestUsePreferredLanguage() async throws {
        let englishInstructions = TranscriptInsights.instructions(for:"en")
        XCTAssertTrue(englishInstructions.contains("English"))
        XCTAssertFalse(englishInstructions.contains("in their language"))

        let spanishInstructions = TranscriptInsights.instructions(for:"es")
        XCTAssertTrue(spanishInstructions.contains("Spanish"))

        let id = "abcdefghijk"
        let response:@Sendable (URLRequest,Int) -> HTTPURLResponse = { request,status in
            HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil)!
        }
        let playerJSON = Data(#"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"abcdefghijk"},"captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=ar","languageCode":"ar"},{"baseUrl":"https://www.youtube.com/api/timedtext?v=abcdefghijk&lang=en","languageCode":"en"}]}}}"#.utf8)
        let captionJSON = Data(#"{"events":[{"tStartMs":0,"dDurationMs":1000,"segs":[{"utf8":"Hello"}]}]}"#.utf8)
        let transcript = try await VideoTranscript.loadFromPlayer(id:id,language:"en") { request in
            if request.url?.path == "/youtubei/v1/player" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? ObjectMap)
                let client = try XCTUnwrap((body["context"] as? ObjectMap)?["client"] as? ObjectMap)
                XCTAssertEqual(client["hl"] as? String,"en")
                return (playerJSON,response(request,200))
            }
            XCTAssertTrue(request.url?.query?.contains("lang=en") == true)
            return (captionJSON,response(request,200))
        }
        XCTAssertEqual(transcript.text,"Hello")
    }

    @MainActor func testSavedSummaryRespectsLanguageWhenPresent() throws {
        let suite = "TranscriptTests."+UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { storage.removePersistentDomain(forName:suite) }
        let id = "abcdefghijk"
        let current = PreferredLanguage.resolvedCode()
        let other = current == "en" ? "es" : "en"
        let mismatched = TranscriptInsights.Saved(video:id,provider:.apple,model:"Apple Intelligence",
                                                  result:.init(summary:"Wrong lang",topics:[]),sampled:false,language:other)
        storage.set(try JSONEncoder().encode([mismatched]),forKey:"transcriptSummaries")
        let insights = TranscriptInsights(ephemeral:false,storage:storage)
        insights.provider = .apple
        XCTAssertNil(insights.summary(for:id))

        let matched = TranscriptInsights.Saved(video:id,provider:.apple,model:"Apple Intelligence",
                                               result:.init(summary:"Right lang",topics:[]),sampled:false,language:current)
        storage.set(try JSONEncoder().encode([matched]),forKey:"transcriptSummaries")
        let reloaded = TranscriptInsights(ephemeral:false,storage:storage)
        reloaded.provider = .apple
        XCTAssertEqual(reloaded.summary(for:id)?.result.summary,"Right lang")
    }
}
