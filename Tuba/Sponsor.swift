import Foundation
import CryptoKit

struct SponsorRange: Decodable, Equatable, Sendable {
    let segment: [Double]
    let category: String
    let actionType: String
    func contains(_ time: Double, duration: Double) -> Bool {
        guard category == "sponsor", actionType == "skip", segment.count == 2 else { return false }
        let start = segment[0], end = segment[1]
        return start >= 0 && end <= duration && start < end && time >= start && time < end
    }

    private struct Entry: Decodable {
        let videoID: String
        let segments: [SponsorRange]
    }
    static func lookup(_ id: String) async -> [SponsorRange] {
        guard Clip.valid(id) else { return [] }
        let prefix = SHA256.hash(data: Data(id.utf8)).prefix(2).map { String(format:"%02x",$0) }.joined()
        guard let url = URL(string:"https://sponsor.ajay.app/api/skipSegments/\(prefix)?category=sponsor") else { return [] }
        var request = URLRequest(url:url, timeoutInterval:8)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await URLSession.shared.data(for:request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let results = try? JSONDecoder().decode([Entry].self,from:data) else { return [] }
        return results.first { $0.videoID == id }?.segments ?? []
    }
}
