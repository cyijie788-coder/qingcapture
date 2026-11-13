import Foundation
import ScreenCaptureKit
import AVFoundation

struct ReplayFile {
    let url: URL
    let sequence: Int
}

// A single ScreenCaptureKit stream stays connected. Each file gets a fresh raw-frame encoder,
// so its first sample is always a key frame rather than a dependent frame from an existing encoder.
final class ReplayWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.yiqi.qingcapture.replay-writer", qos: .userInitiated)
    private let directory: URL
    private let width: Int
    private let height: Int
    private let audio: Bool
    private var sequence: Int
    private var current: SegmentWriter?
    private var latestPixel: CVPixelBuffer?
    private var stopped = false
    private var failure: Error?

    init(directory: URL, width: Int, height: Int, audio: Bool, sequence: Int) {
        self.directory = directory
        self.width = width
        self.height = height
        self.audio = audio
        self.sequence = sequence
    }

    var activeDuration: Double {
        queue.sync { current.map { max(0, CMTimeSubtract($0.lastTime, $0.startTime).seconds) } ?? 0 }
    }

    var error: Error? { queue.sync { failure } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, failure == nil, CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        do {
            switch type {
            case .screen:
                guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                      let status = attachments.first?[.status] as? Int,
                      status == SCFrameStatus.complete.rawValue,
                      let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                latestPixel = pixel
                if current == nil { current = try newWriter(at: time, pixel: pixel) }
                else { try current?.appendVideo(pixel, at: time) }
            case .audio:
                if current == nil, let latestPixel { current = try newWriter(at: time, pixel: latestPixel) }
                try current?.appendAudio(sampleBuffer)
            default: break
            }
        } catch { failure = error }
    }

    private func newWriter(at time: CMTime, pixel: CVPixelBuffer) throws -> SegmentWriter {
        sequence += 1
        let url = directory.appendingPathComponent(String(format: "%06d.mp4", sequence))
        let writer = try SegmentWriter(url: url, sequence: sequence, width: width, height: height, audio: audio, start: time)
        try writer.appendVideo(pixel, at: time)
        return writer
    }

    func rotate() async throws -> ReplayFile {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    if let failure = self.failure { throw failure }
                    guard let previous = self.current else { throw CaptureError.message("后台正在准备首帧，请稍后保存。") }
                    // Keep the last captured pixel available. Audio or the next screen frame immediately
                    // seeds the next file, including when the desktop is completely still.
                    self.current = nil
                    previous.finish { continuation.resume(with: $0) }
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func finish() async throws -> ReplayFile? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.stopped = true
                guard let previous = self.current else { continuation.resume(returning: nil); return }
                self.current = nil
                previous.finish { continuation.resume(with: $0.map(Optional.some)) }
            }
        }
    }
}

final class SegmentWriter {
    let url: URL
    let sequence: Int
    let startTime: CMTime
    var lastTime: CMTime
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor

    init(url: URL, sequence: Int, width: Int, height: Int, audio: Bool, start: CMTime) throws {
        self.url = url
        self.sequence = sequence
        startTime = start
        lastTime = start
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(6_000_000, width * height * 4),
                AVVideoExpectedSourceFrameRateKey: 60, AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoAllowFrameReorderingKey: false, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        if audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            self.audio = input
        } else { self.audio = nil }
        guard writer.startWriting() else { throw writer.error ?? CaptureError.message("无法开始缓存编码。") }
        writer.startSession(atSourceTime: .zero)
    }

    func appendVideo(_ pixel: CVPixelBuffer, at sourceTime: CMTime) throws {
        let time = CMTimeSubtract(sourceTime, startTime)
        guard time >= .zero else { return }
        guard writer.status == .writing else { throw writer.error ?? CaptureError.message("缓存编码已中断。") }
        if video.isReadyForMoreMediaData {
            guard adaptor.append(pixel, withPresentationTime: time) else {
                throw writer.error ?? CaptureError.message("无法写入回放画面。")
            }
            lastTime = CMTimeMaximum(lastTime, sourceTime)
        }
    }

    func appendAudio(_ sample: CMSampleBuffer) throws {
        guard let audio, audio.isReadyForMoreMediaData else { return }
        let sourceTime = CMSampleBufferGetPresentationTimeStamp(sample)
        guard sourceTime >= startTime else { return }
        var count = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count)
        for index in timings.indices {
            timings[index].presentationTimeStamp = CMTimeSubtract(timings[index].presentationTimeStamp, startTime)
            if timings[index].decodeTimeStamp.isValid {
                timings[index].decodeTimeStamp = CMTimeSubtract(timings[index].decodeTimeStamp, startTime)
            }
        }
        var adjusted: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
            sampleBuffer: sample, sampleTimingEntryCount: count, sampleTimingArray: &timings, sampleBufferOut: &adjusted)
        guard status == noErr, let adjusted, audio.append(adjusted) else {
            throw writer.error ?? CaptureError.message("无法写入回放声音。")
        }
        lastTime = CMTimeMaximum(lastTime, CMTimeAdd(sourceTime, CMSampleBufferGetDuration(sample)))
    }

    func finish(_ completion: @escaping (Result<ReplayFile, Error>) -> Void) {
        guard writer.status == .writing else {
            completion(.failure(writer.error ?? CaptureError.message("缓存文件未完成。")))
            return
        }
        video.markAsFinished()
        audio?.markAsFinished()
        let duration = CMTimeMaximum(CMTime(value: 1, timescale: 60), CMTimeSubtract(lastTime, startTime))
        writer.endSession(atSourceTime: duration)
        writer.finishWriting { [self] in
            if writer.status == .completed { completion(.success(ReplayFile(url: url, sequence: sequence))) }
            else { completion(.failure(writer.error ?? CaptureError.message("缓存文件写入失败。"))) }
        }
    }
}
