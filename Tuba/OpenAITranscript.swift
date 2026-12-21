import Foundation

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
            guard status == "completed",let text = output?.flatMap({ $0.content ?? [] })
                .first(where:{ $0.type == "output_text" })?.text,
                let summary = try? JSONDecoder().decode(TranscriptSummary.self,from:Data(text.utf8))
            else { throw TranscriptError.noSummary }
            return try summary.checked()
        }
    }

    static func analyze(_ transcript:String,instructions:String,key:String) async throws -> Response {
        let schema:[String:Any] = ["type":"object","additionalProperties":false,"required":["summary","topics"],
                                  "properties":["summary":["type":"string"],
                                                "topics":["type":"array","items":["type":"string"]]]]
        let payload:[String:Any] = [
            "model":model,"store":false,"service_tier":"default","max_output_tokens":384,
            "reasoning":["effort":"none"],"prompt_cache_options":["mode":"explicit","ttl":"30m"],
            "instructions":instructions,"input":transcript,
            "text":["format":["type":"json_schema","name":"transcript_summary","strict":true,"schema":schema]]
        ]
        var request = URLRequest(url:endpoint,timeoutInterval:45)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject:payload)
        let (data,response) = try await session.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw TranscriptError.openAI(status) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Response.self,from:data)
    }
}
