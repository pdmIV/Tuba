#if DEBUG && targetEnvironment(simulator)
import AVFoundation

// Produce a real, short H.264 track offline. The test uses the same AVPlayer
// and watch sheet as a normal tap without relying on a remote server.
enum PlaybackFixture {
    static func makeMovie() async throws -> MediaSource {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID()).mp4")
        let writer = try AVAssetWriter(outputURL: target, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String:320, kCVPixelBufferHeightKey as String:180])
        guard writer.canAdd(input) else { throw PlaybackError.unsupported }
        writer.add(input)
        guard writer.startWriting() else { throw PlaybackError.unsupported }
        writer.startSession(atSourceTime:.zero)
        guard let pool = pixels.pixelBufferPool else { throw PlaybackError.unsupported }
        for frame in 0..<90 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw PlaybackError.unsupported }
                try await Task.sleep(for:.milliseconds(5))
            }
            var raw: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&raw) == kCVReturnSuccess,
                  let buffer = raw else { throw PlaybackError.unsupported }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let address = CVPixelBufferGetBaseAddress(buffer) {
                memset(address, Int32(40 + frame), CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard pixels.append(buffer,withPresentationTime:CMTime(value:Int64(frame),timescale:3)) else {
                throw PlaybackError.unsupported
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw PlaybackError.unsupported }
        return MediaSource(url: target,title:nil,label:"Local movie",adaptive:false)
    }
}
#endif
