import Foundation
import AVFoundation

@main struct StaticReplayTest {
    static func main() async {
        do {
            let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/static-replay-test.mp4")
            try? FileManager.default.removeItem(at: url)
            var pixel: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel)
            guard let pixel else { exit(1) }
            CVPixelBufferLockBaseAddress(pixel, [])
            for plane in 0..<CVPixelBufferGetPlaneCount(pixel) {
                if let address = CVPixelBufferGetBaseAddressOfPlane(pixel, plane) {
                    memset(address, plane == 0 ? 16 : 128, CVPixelBufferGetBytesPerRowOfPlane(pixel, plane) * CVPixelBufferGetHeightOfPlane(pixel, plane))
                }
            }
            CVPixelBufferUnlockBaseAddress(pixel, [])
            let start = CMTime(seconds: 1000, preferredTimescale: 60_000)
            let writer = try SegmentWriter(url: url, sequence: 1, width: 640, height: 360, audio: false, start: start)
            try writer.appendVideo(pixel, at: start)
            writer.lastTime = CMTimeAdd(start, CMTime(seconds: 5, preferredTimescale: 60_000))
            _ = try await withCheckedThrowingContinuation { continuation in writer.finish { continuation.resume(with: $0) } }
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let range = try await asset.loadTracks(withMediaType: .video).first!.load(.timeRange)
            print("STATIC_FRAME: asset=\(duration) video=\(range.duration.seconds)")
            guard duration >= 4.99, range.duration.seconds >= 4.99 else { exit(1) }
            print("STATIC_FRAME_PASS")
        } catch { print("STATIC_FRAME_FAIL: \(error)"); exit(1) }
    }
}
