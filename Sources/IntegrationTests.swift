import AppKit
import AVFoundation

@MainActor
func runIntegrationTests() async -> Bool {
    guard CGPreflightScreenCaptureAccess(), let screen = NSScreen.main else {
        print("INTEGRATION_BLOCKED: no existing screen capture permission")
        return false
    }
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("build/rolling-verification/\(UUID().uuidString)")
    let model = CaptureModel(historyDirectory: directory)
    model.outputDirectory = directory
    let originalCountdown = model.countdownEnabled
    let originalAudio = model.systemAudio
    let originalRetention = model.replay.retention
    model.replay.retention = 30
    defer {
        model.countdownEnabled = originalCountdown
        model.systemAudio = originalAudio
        model.replay.retention = originalRetention
    }
    do {
        guard await model.runSmokeTest() else { return false }
        if let item = model.items.first {
            let asset = AVURLAsset(url: item.url)
            let track = try await asset.loadTracks(withMediaType: .video).first!
            let fps = try await track.load(.nominalFrameRate)
            guard abs(fps - 60) < 0.1 else { throw CaptureError.message("Normal recording export is not 60 FPS: \(fps)") }
        }
        let replay = model.replay
        try await replay.start(region: .fullScreen(screen), audio: true, cursor: true)
        for seconds in stride(from: 5, through: 35, by: 5) {
            try await Task.sleep(for: .seconds(5))
            print("REPLAY_BUFFER: elapsed=\(seconds) buffered=\(replay.bufferedSeconds) running=\(replay.isRunning) error=\(replay.errorMessage ?? "none")")
            fflush(stdout)
            guard replay.isRunning else { throw CaptureError.message(replay.errorMessage ?? "Replay stopped") }
        }
        for iteration in 1...2 {
            let result = try await replay.save(to: model.outputDirectory)
            let asset = AVURLAsset(url: result.url)
            let duration = try await asset.load(.duration).seconds
            let track = try await asset.loadTracks(withMediaType: .video).first!
            let fps = try await track.load(.nominalFrameRate)
            let size = try await track.load(.naturalSize)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            print("REPLAY_SAVED_\(iteration): \(result.url.path) duration=\(duration) fps=\(fps) size=\(size) audio=\(audio.count)")
            fflush(stdout)
            guard abs(duration - 30) < 0.15, abs(fps - 60) < 0.1, !audio.isEmpty, replay.isRunning else {
                throw CaptureError.message("Replay duration/FPS/audio/continuation check failed")
            }
            try await Task.sleep(for: .seconds(2))
        }
        await replay.stop()
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.yiqi.qingcapture/Replay")
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard remaining.isEmpty else { throw CaptureError.message("Replay temporary cache was not cleared") }
        print("INTEGRATION_PASS: screenshot, recording, two 30s 60FPS audio replays, cache cleanup")
        return true
    } catch {
        print("INTEGRATION_FAIL: \(error)")
        await model.replay.stop()
        return false
    }
}

@MainActor
func runAutomaticReplayTests() async -> Bool {
    guard CGPreflightScreenCaptureAccess() else { print("AUTO_TEST_BLOCKED"); return false }
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("build/automatic-verification/\(UUID().uuidString)")
    let model = CaptureModel(historyDirectory: directory)
    model.outputDirectory = directory
    let originalRetention = model.replay.retention
    model.replay.retention = 30
    defer { model.replay.retention = originalRetention }
    func report(_ value: String) { print(value); fflush(stdout) }
    do {
        await model.startReplayService()
        guard model.replay.isRunning else { throw CaptureError.message("Automatic startup did not start buffering") }
        report("AUTO_START_OK: no manual enable action")
        // A save just after the periodic five-second rotation exercises the first-frame race.
        try await Task.sleep(for: .milliseconds(5050))
        for iteration in 1...2 {
            await model.saveReplay()
            guard let item = model.items.first, item.isVideo, item.exists, model.errorMessage == nil else {
                throw CaptureError.message(model.errorMessage ?? "Automatic save produced no file")
            }
            let asset = AVURLAsset(url: item.url)
            let duration = try await asset.load(.duration).seconds
            let fps = try await asset.loadTracks(withMediaType: .video).first!.load(.nominalFrameRate)
            guard abs(fps - 60) < 0.1, duration > 1, model.replay.isRunning else {
                throw CaptureError.message("Saved replay/FPS/continued caching check failed")
            }
            report("AUTO_SAVE_\(iteration)_OK: duration=\(duration) fps=\(fps) running=true file=\(item.url.path)")
            try await Task.sleep(for: .seconds(1))
        }
        await model.toggleReplay()
        try await Task.sleep(for: .seconds(4))
        guard model.replayPaused, !model.replay.isRunning else { throw CaptureError.message("Intentional pause was not respected") }
        await model.toggleReplay()
        guard !model.replayPaused, model.replay.isRunning else { throw CaptureError.message("Resume did not restore caching") }
        report("PAUSE_RESUME_OK")
        try await Task.sleep(for: .seconds(2))
        // Simulate an unexpected stream loss. The service must recover without an enable action.
        await model.replay.stop()
        for _ in 0..<12 where !model.replay.isRunning { try await Task.sleep(for: .milliseconds(500)) }
        guard model.replay.isRunning, !model.replayPaused else { throw CaptureError.message("Background watchdog did not restore caching") }
        report("AUTO_RECOVERY_OK: no manual enable action")
        await model.stopReplayService()
        try await Task.sleep(for: .seconds(4))
        guard !model.replay.isRunning else { throw CaptureError.message("Shutdown restarted the service") }
        report("AUTO_TEST_PASS: automatic start, boundary saves, continued buffer, pause, resume, recovery, shutdown")
        return true
    } catch {
        report("AUTO_TEST_FAIL: \(error)")
        await model.stopReplayService()
        return false
    }
}
