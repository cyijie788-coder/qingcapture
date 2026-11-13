import AVFoundation

enum MediaExport {
    static func export60FPS(asset: AVAsset, to url: URL, width: Int, height: Int) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CaptureError.message("无法创建视频导出任务。")
        }
        let duration = try await asset.load(.duration)
        let frameCount = max(1, Int((duration.seconds * 60).rounded()))
        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(80_000_000, max(8_000_000, width * height * 6)),
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         kCVPixelBufferWidthKey as String: width,
                                         kCVPixelBufferHeightKey as String: height])
        var audioOutput: AVAssetReaderTrackOutput?
        var audioInput: AVAssetWriterInput?
        if let audio = try await asset.loadTracks(withMediaType: .audio).first,
           let format = try await audio.load(.formatDescriptions).first {
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            output.alwaysCopiesSampleData = false
            input.expectsMediaDataInRealTime = false
            reader.add(output)
            writer.add(input)
            audioOutput = output
            audioInput = input
        }
        do {
            guard writer.startWriting(), reader.startReading() else {
                throw writer.error ?? reader.error ?? CaptureError.message("无法开始视频导出。")
            }
            writer.startSession(atSourceTime: .zero)
            let finalAudioOutput = audioOutput
            let finalAudioInput = audioInput
            async let video: Void = writeVideo(output: videoOutput, input: videoInput,
                                               adaptor: adaptor, writer: writer, frameCount: frameCount)
            async let audio: Void = writeAudio(output: finalAudioOutput, input: finalAudioInput, writer: writer)
            _ = try await (video, audio)
            guard reader.status != .failed else { throw reader.error ?? CaptureError.message("视频读取失败。") }
            reader.cancelReading()
            writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: 60))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? CaptureError.message("视频保存失败。") }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func ready(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? CaptureError.message("视频编码中断。") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private static func writeVideo(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput,
                                   adaptor: AVAssetWriterInputPixelBufferAdaptor,
                                   writer: AVAssetWriter, frameCount: Int) async throws {
        guard var current = output.copyNextSampleBuffer() else { throw CaptureError.message("视频没有可读取的画面。") }
        var next = output.copyNextSampleBuffer()
        for index in 0..<frameCount {
            let time = CMTime(value: Int64(index), timescale: 60)
            while let candidate = next, CMSampleBufferGetPresentationTimeStamp(candidate) <= time {
                current = candidate
                next = output.copyNextSampleBuffer()
            }
            guard let buffer = CMSampleBufferGetImageBuffer(current) else { throw CaptureError.message("视频画面数据无效。") }
            try await ready(input, writer: writer)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? CaptureError.message("无法写入视频帧。")
            }
        }
        input.markAsFinished()
    }

    private static func writeAudio(output: AVAssetReaderTrackOutput?, input: AVAssetWriterInput?, writer: AVAssetWriter) async throws {
        guard let output, let input else { return }
        while let sample = output.copyNextSampleBuffer() {
            try await ready(input, writer: writer)
            guard input.append(sample) else { throw writer.error ?? CaptureError.message("无法写入系统声音。") }
        }
        input.markAsFinished()
    }
}
