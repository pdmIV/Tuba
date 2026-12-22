import Foundation
import ImageIO
import SwiftUI
import UIKit

enum CommentMedia {
    private static let maxBytes = 12 * 1024 * 1024
    private static let trustedSuffixes = [
        ".googleusercontent.com",
        ".ggpht.com",
        ".ytimg.com",
        ".gstatic.com",
        ".tenor.com",
        ".giphy.com",
    ]
    private static let exactHosts: Set<String> = [
        "lh3.googleusercontent.com",
        "yt3.ggpht.com",
        "media.tenor.com",
        "media.giphy.com",
    ]

    static func trusted(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              components.user == nil,
              components.password == nil,
              components.port == nil,
              exactHosts.contains(host) || trustedSuffixes.contains(where: { host.hasSuffix($0) }),
              let url = components.url else { return nil }
        return url
    }

    // Only inspect explicit attachment subtrees so author avatars are never treated as media.
    static func extract(from comment: ObjectMap) -> URL? {
        let keys = ["imageAttachment", "gifAttachment", "backstageAttachment", "attachment", "media"]
        var roots = keys.compactMap { comment[$0] }
        if let properties = comment["properties"] as? ObjectMap {
            for key in keys + ["imageUrl", "gifUrl"] {
                if let value = properties[key] { roots.append(value) }
            }
        }
        for root in roots {
            if let url = findURL(in: root) { return url }
        }
        return nil
    }

    private static func findURL(in value: Any) -> URL? {
        if let raw = value as? String { return trusted(raw) }
        if let list = value as? [Any] {
            for item in list {
                if let url = findURL(in: item) { return url }
            }
            return nil
        }
        guard let map = value as? ObjectMap else { return nil }
        for direct in ["imageUrl", "gifUrl"] {
            if let url = trusted(map[direct] as? String) { return url }
        }
        for arrayKey in ["thumbnails", "sources"] {
            if let items = map[arrayKey] as? [ObjectMap] {
                let ordered = items.sorted { ($0["width"] as? Int ?? 0) > ($1["width"] as? Int ?? 0) }
                for item in ordered {
                    if let url = trusted(item["url"] as? String) { return url }
                }
            }
        }
        if let url = trusted(map["url"] as? String) { return url }
        for nested in ["backstageImageRenderer", "image", "gif", "animatedImage", "imageAttachment", "backstageAttachment", "media"] {
            if let child = map[nested], let url = findURL(in: child) { return url }
        }
        return nil
    }

    struct Decoded: Sendable {
        let frames: [CGImage]
        let delays: [Double]
        let size: CGSize

        var totalDuration: Double { max(0.1, delays.reduce(0, +)) }
    }

    static func decode(data: Data, maxDimension: Int = 640, maxFrames: Int = 180) -> Decoded? {
        guard !data.isEmpty, data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let totalCount = CGImageSourceGetCount(source)
        guard totalCount > 0 else { return nil }

        let count = min(totalCount, maxFrames)
        let step = totalCount > maxFrames ? Double(totalCount) / Double(maxFrames) : 1.0
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]

        var frames = [CGImage]()
        var delays = [Double]()
        frames.reserveCapacity(count)
        delays.reserveCapacity(count)

        for i in 0..<count {
            let index = min(totalCount - 1, Int(Double(i) * step))
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            frames.append(image)
            delays.append(frameDelay(source: source, at: index) * step)
        }
        guard let first = frames.first, first.width > 0, first.height > 0 else { return nil }
        return Decoded(frames: frames, delays: delays, size: CGSize(width: first.width, height: first.height))
    }

    private static func frameDelay(source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString:Any]
        var raw: Double?
        if let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString:Any] {
            raw = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif[kCGImagePropertyGIFDelayTime] as? Double)
        } else if let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString:Any] {
            raw = (webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
                ?? (webp[kCGImagePropertyWebPDelayTime] as? Double)
        } else if let png = properties?[kCGImagePropertyPNGDictionary] as? [CFString:Any] {
            raw = (png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double)
                ?? (png[kCGImagePropertyAPNGDelayTime] as? Double)
        }
        guard let delay = raw, delay.isFinite, delay >= 0.02 else { return 0.1 }
        return min(delay, 5.0)
    }

    private actor ImageCache {
        private let store: NSCache<NSURL, NSData> = {
            let cache = NSCache<NSURL, NSData>()
            cache.countLimit = 40
            cache.totalCostLimit = 40 * 1024 * 1024
            return cache
        }()
        func get(_ url: URL) -> Data? { store.object(forKey: url as NSURL) as Data? }
        func set(_ data: Data, for url: URL) { store.setObject(data as NSData, forKey: url as NSURL, cost: data.count) }
    }

    private static let cache = ImageCache()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    static func fetch(url: URL) async throws -> Decoded {
        let bytes: Data
        if let cached = await cache.get(url) {
            bytes = cached
        } else {
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue(Catalog.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  !data.isEmpty, data.count <= maxBytes else {
                throw URLError(.badServerResponse)
            }
            await cache.set(data, for: url)
            bytes = data
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            decode(data: bytes)
        }.value
        guard let decoded else { throw URLError(.cannotDecodeContentData) }
        return decoded
    }
}

struct CommentImageView: View {
    let url: URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var decoded: CommentMedia.Decoded?
    @State private var failed = false

    var body: some View {
        Group {
            if let decoded {
                AnimatedCommentImage(decoded: decoded, url: url, staticOnly: reduceMotion)
                    .aspectRatio(decoded.size, contentMode: .fit)
                    .frame(maxWidth: 240, maxHeight: 220, alignment: .leading)
                    .clipShape(.rect(cornerRadius: 12))
            } else if failed {
                Label("Image unavailable", systemImage: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.quaternary)
                    .frame(width: 160, height: 110)
                    .overlay { ProgressView().controlSize(.small) }
            }
        }
        .task(id: url) {
            failed = false
            do {
                let result = try await CommentMedia.fetch(url: url)
                if !Task.isCancelled { decoded = result }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct AnimatedCommentImage: UIViewRepresentable {
    let decoded: CommentMedia.Decoded
    let url: URL
    let staticOnly: Bool

    final class HostView: UIView {
        var appliedKey: String?

        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.contentsGravity = .resizeAspect
            layer.masksToBounds = true
            isAccessibilityElement = true
            accessibilityLabel = "Comment image"
            accessibilityTraits = .image
        }

        required init?(coder: NSCoder) { fatalError() }

        func apply(_ decoded: CommentMedia.Decoded, key: String, staticOnly: Bool) {
            guard appliedKey != key else { return }
            appliedKey = key
            layer.removeAllAnimations()
            layer.contents = decoded.frames.first
            guard decoded.frames.count > 1, !staticOnly else { return }

            let total = decoded.totalDuration
            var keyTimes = [NSNumber]()
            keyTimes.reserveCapacity(decoded.delays.count)
            var elapsed = 0.0
            for delay in decoded.delays {
                keyTimes.append(NSNumber(value: min(0.9999, elapsed / total)))
                elapsed += delay
            }
            let animation = CAKeyframeAnimation(keyPath: "contents")
            animation.values = decoded.frames
            animation.keyTimes = keyTimes
            animation.duration = total
            animation.calculationMode = .discrete
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "comment-gif")
        }
    }

    func makeUIView(context: Context) -> HostView { HostView() }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.apply(decoded, key: "\(url.absoluteString)|\(staticOnly)", staticOnly: staticOnly)
    }
}
