import Foundation
import AVFoundation
import AppKit

let paths = Array(CommandLine.arguments.dropFirst())
Task {
    do {
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let videos = try await asset.loadTracks(withMediaType: .video)
            let audios = try await asset.loadTracks(withMediaType: .audio)
            guard let track = videos.first else { throw NSError(domain: "NoVideo", code: 1) }
            let fps = try await track.load(.nominalFrameRate)
            let size = try await track.load(.naturalSize)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            reader.add(output)
            reader.startReading()
            var count = 0
            var first: Double?
            var last: Double = 0
            while let sample = output.copyNextSampleBuffer() {
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if first == nil { first = time }
                last = max(last, time)
                count += 1
            }
            guard reader.status == .completed else { throw reader.error ?? NSError(domain: "ReadFailed", code: 2) }
            print("FILE: \(url.lastPathComponent)")
            print("duration=\(duration) dimensions=\(Int(size.width))x\(Int(size.height)) nominalFPS=\(fps) videoSamples=\(count) firstPTS=\(first ?? -1) lastPTS=\(last) audioTracks=\(audios.count)")
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 1000, height: 1000)
            generator.appliesPreferredTrackTransform = true
            let result = try await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600))
            let preview = url.deletingPathExtension().appendingPathExtension("preview.png")
            let bitmap = NSBitmapImageRep(cgImage: result.image)
            try bitmap.representation(using: .png, properties: [:])!.write(to: preview)
            print("preview=\(preview.path)")
        }
        exit(0)
    } catch { print("ERROR: \(error)"); exit(1) }
}
dispatchMain()
