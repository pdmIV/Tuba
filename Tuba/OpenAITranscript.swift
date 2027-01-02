import Foundation

struct TranscriptEndpoint:Equatable,Sendable {
    let url:URL
    let model:String
    var usesResponses:Bool { url.path.hasSuffix("/responses") }
    var account:String { "Compatible:" + url.absoluteString }

    init(address:String,model:String) throws {
        let address = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let model = model.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !model.isEmpty,model.utf8.count <= 256,!model.contains(where:\.isNewline),
              address.utf8.count <= 1024,!address.contains(where:\.isWhitespace),!address.contains("\\"),
              var parts = URLComponents(string:address),parts.scheme?.lowercased() == "https",
              let host = parts.host,!host.isEmpty,parts.user == nil,parts.password == nil,
              parts.query == nil,parts.fragment == nil,(1...65535).contains(parts.port ?? 443)
        else { throw TranscriptError.invalidEndpoint }
        var path = parts.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        if !path.hasSuffix("/chat/completions") && !path.hasSuffix("/responses") {
            path += "/chat/completions"
        }
        parts.percentEncodedPath = path
        guard let url = parts.url else { throw TranscriptError.invalidEndpoint }
        self.url = url
        self.model = model
    }
}

enum OpenAITranscript {
    static let model = "gpt-6-luna"
    private static let endpoint = URL(string:"https://api.openai.com/v1/responses")!
    private static let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration:config,delegate:NoRedirects(),delegateQueue:nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,
                        willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? {
            nil
        }
    }

    struct Usage: Decodable, Sendable {
        struct InputDetails:Decodable,Sendable {
            let cachedTokens:Int64?
            let cacheWriteTokens:Int64?
        }
        let inputTokens:Int64
        let outputTokens:Int64
        let inputTokensDetails:InputDetails?

        var costNanodollars:Int64 {
            let input = max(0,min(inputTokens,922_000))
            let cached = max(0,min(input,inputTokensDetails?.cachedTokens ?? 0))
            let written = max(0,min(input-cached,inputTokensDetails?.cacheWriteTokens ?? 0))
            let output = max(0,min(outputTokens,128_000))
            // GPT-6 Luna, Standard short context, with 30-minute cache writes.
            return (input-cached-written)*100 + cached*10 + written*125 + output*500
        }
    }

    struct Response:Decodable,Sendable {
        struct Item:Decodable,Sendable {
            struct Content:Decodable,Sendable {
                let type:String
                let text:String?
            }
            let content:[Content]?
        }
        let status:String?
        let output:[Item]?
        let usage:Usage?

        func summary() throws -> TranscriptSummary {
            let summary:TranscriptSummary = try decodeText()
            return try summary.checked()
        }

        func decodeText<T:Decodable>() throws -> T {
            guard status == "completed",var text = output?.flatMap({ $0.content ?? [] })
                .first(where:{ $0.type == "output_text" })?.text?.trimmingCharacters(in:.whitespacesAndNewlines)
            else { throw TranscriptError.noSummary }
            if text.hasPrefix("```"),text.hasSuffix("```"),let newline = text.firstIndex(of:"\n") {
                text = String(text[newline...].dropLast(3))
            }
            guard let value = try? JSONDecoder().decode(T.self,from:Data(text.utf8))
            else { throw TranscriptError.noSummary }
            return value
        }
    }

    private struct ChatCompletion:Decodable {
        struct Choice:Decodable {
            struct Message:Decodable { let content:String }
            let message:Message
            let finishReason:String?
        }
        let choices:[Choice]
    }

    static func request(_ transcript:String,instructions:String,key:String?,custom:TranscriptEndpoint?,chapters:Bool = false) throws -> URLRequest {
        var request = URLRequest(url:custom?.url ?? endpoint,timeoutInterval:60)
        request.httpMethod = "POST"
        if let key { request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization") }
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if let custom {
            // Many compatible servers lack strict schema, reasoning and caching options.
            let format = chapters ? #"{"chapters":[{"start":0,"title":"..."}]}"# : #"{"summary":"...","topics":["..."]}"#
            let prompt = instructions + "\nReturn ONLY a JSON object of the form \(format). No Markdown."
            var body:[String:Any] = ["model":custom.model]
            if custom.usesResponses {
                body["instructions"] = prompt
                body["input"] = transcript
                body["store"] = false
                body["max_output_tokens"] = chapters ? 1200 : 768
            } else {
                body["messages"] = [["role":"system","content":prompt],["role":"user","content":transcript]]
                body["max_tokens"] = chapters ? 1200 : 768
            }
            request.httpBody = try JSONSerialization.data(withJSONObject:body)
            return request
        }
        guard key != nil else { throw TranscriptError.missingKey }
        var schema:[String:Any] = ["type":"object","additionalProperties":false,"required":["summary","topics"],
                                  "properties":["summary":["type":"string"],
                                                "topics":["type":"array","items":["type":"string"]]]]
        if chapters {
            let entry:[String:Any] = ["type":"object","additionalProperties":false,"required":["start","title"],
                                      "properties":["start":["type":"integer"],"title":["type":"string"]]]
            schema = ["type":"object","additionalProperties":false,"required":["chapters"],
                      "properties":["chapters":["type":"array","items":entry] as [String:Any]]]
        }
        let payload:[String:Any] = [
            "model":model,"store":false,"service_tier":"default","max_output_tokens":chapters ? 1200 : 384,
            "reasoning":["effort":"none"],"prompt_cache_options":["mode":"explicit","ttl":"30m"],
            "instructions":instructions,"input":transcript,
            "text":["format":["type":"json_schema","name":chapters ? "video_chapters" : "transcript_summary","strict":true,"schema":schema]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject:payload)
        return request
    }

    static func decode(_ data:Data,status:Int,custom:TranscriptEndpoint?) throws -> Response {
        guard (200..<300).contains(status) else {
            throw custom == nil ? TranscriptError.openAI(status) : TranscriptError.compatible(status)
        }
        guard data.count <= 2_000_000 else { throw TranscriptError.noSummary }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if custom?.usesResponses == false {
            guard let chat = try? decoder.decode(ChatCompletion.self,from:data),let choice = chat.choices.first,
                  choice.finishReason == nil || choice.finishReason == "stop" else { throw TranscriptError.noSummary }
            let text = Response.Item.Content(type:"output_text",text:choice.message.content)
            return Response(status:"completed",output:[.init(content:[text])],usage:nil)
        }
        if custom != nil {
            // Ignore vendor-specific usage fields. The meter uses only OpenAI's prices.
            struct Output:Decodable { let status:String; let output:[Response.Item] }
            guard let value = try? decoder.decode(Output.self,from:data) else { throw TranscriptError.noSummary }
            return Response(status:value.status,output:value.output,usage:nil)
        }
        guard let value = try? decoder.decode(Response.self,from:data) else { throw TranscriptError.noSummary }
        return value
    }

    static func analyze(_ transcript:String,instructions:String,key:String?,custom:TranscriptEndpoint?,chapters:Bool = false) async throws -> Response {
        let request = try request(transcript,instructions:instructions,key:key,custom:custom,chapters:chapters)
        let (data,response) = try await session.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try decode(data,status:status,custom:custom)
    }
}
