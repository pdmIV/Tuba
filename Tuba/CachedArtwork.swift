import ImageIO
import SwiftUI
import UIKit

actor ArtworkCache {
    enum Size: Int, Hashable, Sendable {
        case avatar = 128
        case compact = 224
        case card = 400
        case thumbnail = 640
        case banner = 1280
    }

    private struct Key: Hashable, Sendable {
        let url:URL
        let size:Size
        var cacheKey:NSString { "\(size.rawValue):\(url.absoluteString)" as NSString }
    }

    static let shared = ArtworkCache()

    private struct Request {
        let task:Task<UIImage?,Never>
        var listeners:Set<UUID>
    }

    private let images: NSCache<NSString,UIImage> = {
        let cache = NSCache<NSString,UIImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var requests:[Key:Request] = [:]

    // Each actor runs one synchronous ImageIO decode at a time.
    private actor Decoder {
        func image(_ data:Data,maxPixels:Int) -> UIImage? {
            guard !Task.isCancelled else { return nil }
            return ArtworkCache.decode(data:data,maxPixelSize:maxPixels)
        }
    }
    private let decoders = [Decoder(),Decoder()]
    private var nextDecoder = 0

    static func decode(data:Data,maxPixelSize:Int) -> UIImage? {
        if let source = CGImageSourceCreateWithData(data as CFData,nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any]
            let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
            if max(width,height) > maxPixelSize {
                let options:[CFString:Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways:true,
                    kCGImageSourceCreateThumbnailWithTransform:true,
                    kCGImageSourceShouldCacheImmediately:true,
                    kCGImageSourceThumbnailMaxPixelSize:maxPixelSize
                ]
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) {
                    return UIImage(cgImage:cgImage)
                }
            }
        }
        guard let image = UIImage(data:data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    func image(for url:URL,size:Size = .thumbnail) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let key = Key(url:url,size:size)
        if let image = images.object(forKey:key.cacheKey) { return image }
        let listener = UUID()
        let task:Task<UIImage?,Never>
        if let request = requests[key] {
            requests[key]?.listeners.insert(listener)
            task = request.task
        } else {
            let maxPixels = size.rawValue
            task = Task {
                guard let (data,response) = try? await URLSession.shared.data(from:url),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                guard !Task.isCancelled else { return nil }
                let decoder = decoders[nextDecoder]
                nextDecoder = (nextDecoder + 1) % decoders.count
                return await decoder.image(data,maxPixels:maxPixels)
            }
            requests[key] = Request(task:task,listeners:[listener])
        }
        return await withTaskCancellationHandler {
            let image = await task.value
            if requests[key]?.listeners.contains(listener) == true {
                requests[key] = nil
                if let image {
                    let pixels = image.cgImage
                    let cost = (pixels?.bytesPerRow ?? 0) * (pixels?.height ?? 0)
                    images.setObject(image,forKey:key.cacheKey,cost:cost)
                }
            }
            return Task.isCancelled ? nil : image
        } onCancel: {
            Task { await self.stopListening(to:key,listener:listener) }
        }
    }

    func trim() {
        images.removeAllObjects()
    }

    private func stopListening(to key:Key,listener:UUID) {
        guard requests[key]?.listeners.remove(listener) != nil else { return }
        if requests[key]?.listeners.isEmpty == true {
            requests.removeValue(forKey:key)?.task.cancel()
        }
    }
}

struct CachedArtwork<Placeholder:View>: View {
    let url:URL?
    private let size:ArtworkCache.Size
    private let mode:ContentMode
    private let placeholder:() -> Placeholder
    @State private var loaded:(url:URL,size:ArtworkCache.Size,image:UIImage)?

    init(
        url:URL?,
        size:ArtworkCache.Size = .thumbnail,
        mode:ContentMode = .fill,
        @ViewBuilder placeholder:@escaping () -> Placeholder
    ) {
        self.url = url
        self.size = size
        self.mode = mode
        self.placeholder = placeholder
    }

    var body:some View {
        Group {
            if let loaded, loaded.url == url, loaded.size == size {
                Image(uiImage:loaded.image).resizable().aspectRatio(contentMode:mode)
            } else {
                placeholder()
            }
        }
        .task(id:"\(size.rawValue):\(url?.absoluteString ?? "")") {
            guard let url else { loaded = nil; return }
            if loaded?.url == url, loaded?.size == size { return }
            let image = await ArtworkCache.shared.image(for:url,size:size)
            guard !Task.isCancelled else { return }
            loaded = image.map { (url,size,$0) }
        }
    }
}
