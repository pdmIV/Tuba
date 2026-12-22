import SwiftUI
import UIKit

actor ArtworkCache {
    static let shared = ArtworkCache()

    private struct Request {
        let task:Task<UIImage?,Never>
        var listeners:Set<UUID>
    }

    private let images: NSCache<NSURL,UIImage> = {
        let cache = NSCache<NSURL,UIImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var requests:[URL:Request] = [:]

    func image(for url:URL) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let image = images.object(forKey:url as NSURL) { return image }
        let listener = UUID()
        let task:Task<UIImage?,Never>
        if let request = requests[url] {
            requests[url]?.listeners.insert(listener)
            task = request.task
        } else {
            task = Task {
                guard let (data,response) = try? await URLSession.shared.data(from:url),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                guard let image = UIImage(data:data) else { return nil }
                return image.preparingForDisplay() ?? image
            }
            requests[url] = Request(task:task,listeners:[listener])
        }
        return await withTaskCancellationHandler {
            let image = await task.value
            if requests[url]?.listeners.contains(listener) == true {
                requests[url] = nil
                if let image {
                    let pixels = image.cgImage
                    let cost = (pixels?.bytesPerRow ?? 0) * (pixels?.height ?? 0)
                    images.setObject(image,forKey:url as NSURL,cost:cost)
                }
            }
            return Task.isCancelled ? nil : image
        } onCancel: {
            Task { await self.stopListening(to:url,listener:listener) }
        }
    }

    private func stopListening(to url:URL,listener:UUID) {
        guard requests[url]?.listeners.remove(listener) != nil else { return }
        if requests[url]?.listeners.isEmpty == true {
            requests.removeValue(forKey:url)?.task.cancel()
        }
    }
}

struct CachedArtwork<Placeholder:View>: View {
    let url:URL?
    private let mode:ContentMode
    private let placeholder:() -> Placeholder
    @State private var loaded:(url:URL,image:UIImage)?

    init(url:URL?,mode:ContentMode = .fill,@ViewBuilder placeholder:@escaping () -> Placeholder) {
        self.url = url
        self.mode = mode
        self.placeholder = placeholder
    }

    var body:some View {
        Group {
            if let loaded, loaded.url == url {
                Image(uiImage:loaded.image).resizable().aspectRatio(contentMode:mode)
            } else {
                placeholder()
            }
        }
        .task(id:url) {
            guard let url else { loaded = nil; return }
            if loaded?.url == url { return }
            let image = await ArtworkCache.shared.image(for:url)
            guard !Task.isCancelled else { return }
            loaded = image.map { (url,$0) }
        }
    }
}
