import AppKit
import SwiftUI
import ScreenCaptureKit
import AVFoundation
import Combine

enum CaptureMode: String, CaseIterable { case screenshot = "截图", recording = "录屏" }
enum CaptureScope: String, CaseIterable { case region = "自选区域", display = "整个屏幕" }
enum CapturePhase: Equatable { case idle, selecting, countdown(Int), starting, recording, finishing }

struct CaptureItem: Identifiable, Codable {
    var id = UUID()
    let url: URL
    let createdAt: Date
    let isVideo: Bool
    let width: Int
    let height: Int
    let duration: Double?
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    var sizeLabel: String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

@MainActor
final class CaptureModel: NSObject, ObservableObject {
    let replay = ReplayBuffer()
    let loginItem = LoginItemModel()
    @Published private(set) var replayPaused = false
    @Published var mode: CaptureMode = .screenshot
    @Published var scope: CaptureScope = .region
    @Published var phase: CapturePhase = .idle
    @Published var systemAudio: Bool { didSet { UserDefaults.standard.set(systemAudio, forKey: "systemAudio") } }
    @Published var showCursor: Bool { didSet { UserDefaults.standard.set(showCursor, forKey: "showCursor") } }
    @Published var countdownEnabled: Bool { didSet { UserDefaults.standard.set(countdownEnabled, forKey: "countdown") } }
    @Published var copyAfterCapture: Bool { didSet { UserDefaults.standard.set(copyAfterCapture, forKey: "copyAfterCapture") } }
    @Published var outputDirectory: URL
    @Published var items: [CaptureItem] = []
    @Published var notice = "准备好了，随时开始。"
    @Published var errorMessage: String?
    @Published var needsPermission = false
    @Published var elapsed: TimeInterval = 0
    @Published var recordingDimensions = ""
    var mainWindow: NSWindow?
    var onStateChange: (() -> Void)?

    private let selector = RegionSelector()
    private let hud = RecordingHUD()
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var activeURL: URL?
    private var activeRegion: CaptureRegion?
    private var startedAt: Date?
    private var timer: Timer?
    private var captureTask: Task<Void, Never>?
    private var finishContinuations: [CheckedContinuation<Void, Never>] = []
    private var stopInProgress = false
    private var didFinish = false
    private var isFinalizing = false
    private var historyURL: URL
    private var replayHealthTimer: Timer?
    private var replayServiceEnabled = false
    private var replayRetryAfter = Date.distantPast
    private var replayDisplayID: CGDirectDisplayID?

    var isBusy: Bool { phase != .idle }
    var isRecording: Bool { phase == .recording || phase == .finishing }
    var elapsedText: String {
        let total = Int(elapsed)
        return total >= 3600 ? String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                             : String(format: "%02d:%02d", total / 60, total % 60)
    }
    var phaseLabel: String {
        switch phase {
        case .idle: return "准备就绪"
        case .selecting: return "正在选择区域"
        case .countdown(let n): return "\(n) 秒后开始录制"
        case .starting: return "正在开始录制"
        case .recording: return "正在录制 · \(elapsedText)"
        case .finishing: return "正在保存录屏"
        }
    }

    init(historyDirectory: URL? = nil) {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["systemAudio": true, "showCursor": true,
                                     "countdown": true, "copyAfterCapture": true])
        systemAudio = defaults.bool(forKey: "systemAudio")
        showCursor = defaults.bool(forKey: "showCursor")
        countdownEnabled = defaults.bool(forKey: "countdown")
        copyAfterCapture = defaults.bool(forKey: "copyAfterCapture")
        let fallback = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("轻截", isDirectory: true)
        outputDirectory = defaults.url(forKey: "outputDirectory") ?? fallback
        let support = historyDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("QingCapture", isDirectory: true)
        historyURL = support.appendingPathComponent("history.json")
        super.init()
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: historyURL), let decoded = try? JSONDecoder().decode([CaptureItem].self, from: data) {
            items = decoded.filter(\.exists)
        }
    }

    func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    func begin(mode requestedMode: CaptureMode? = nil) {
        guard !isBusy else { return }
        if let requestedMode { mode = requestedMode }
        errorMessage = nil
        needsPermission = false
        captureTask = Task { await performCapture() }
    }

    private func checkPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if CGRequestScreenCaptureAccess() { return true }
        needsPermission = true
        errorMessage = "请在系统设置中允许「轻截」录制屏幕，再回到这里重试。若已允许仍提示，请退出并重新打开轻截。"
        return false
    }

    func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func performCapture() async {
        guard checkPermission() else { showWindow(); return }
        let selectedMode = mode
        // Resolve the display before hiding the main window; the pointer chooses it for full-screen capture.
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        phase = .selecting
        onStateChange?()
        mainWindow?.orderOut(nil)
        do {
            try await Task.sleep(for: .milliseconds(180))
            let region: CaptureRegion?
            if scope == .region { region = await selector.select() }
            else { region = .fullScreen(screen) }
            guard let region else { resetToIdle("已取消选择。"); return }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            if selectedMode == .recording && countdownEnabled {
                // Keep the countdown on the main window, which is excluded from the resulting video.
                for count in (1...3).reversed() {
                    phase = .countdown(count)
                    notice = "已选 \(region.pixelWidth) × \(region.pixelHeight)，\(count) 秒后开始。按 Esc 可取消。"
                    showWindow()
                    try await Task.sleep(for: .seconds(1))
                }
                mainWindow?.orderOut(nil)
            }
            try await Task.sleep(for: .milliseconds(220))
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
                throw CaptureError.message("所选显示器已断开，请重新选择。")
            }
            let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = region.sourceRect
            config.width = region.pixelWidth
            config.height = region.pixelHeight
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.captureResolution = .best
            config.showsCursor = selectedMode == .recording && showCursor
            config.scalesToFit = false
            config.queueDepth = 6
            if selectedMode == .screenshot {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let url = OutputPaths.uniqueURL(in: outputDirectory, prefix: "截图", extension: "png")
                let bitmap = NSBitmapImageRep(cgImage: image)
                guard let data = bitmap.representation(using: .png, properties: [:]) else {
                    throw CaptureError.message("无法生成截图文件，请重试。")
                }
                try data.write(to: url, options: .atomic)
                if copyAfterCapture { copyImage(url) }
                addItem(url: url, video: false, region: region, duration: nil)
                NSSound(named: "Tink")?.play()
                resetToIdle(copyAfterCapture ? "截图已保存，也已复制到剪贴板。" : "截图已保存到本地。")
            } else {
                phase = .starting
                onStateChange?()
                config.capturesAudio = systemAudio
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48_000
                config.channelCount = 2
                let url = OutputPaths.uniqueURL(in: outputDirectory, prefix: "录屏", extension: "mp4")
                let outputConfig = SCRecordingOutputConfiguration()
                outputConfig.outputURL = url
                outputConfig.videoCodecType = .h264
                outputConfig.outputFileType = .mp4
                let output = SCRecordingOutput(configuration: outputConfig, delegate: self)
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                activeURL = url
                activeRegion = region
                didFinish = false
                isFinalizing = false
                self.recordingOutput = output
                self.stream = stream
                try stream.addRecordingOutput(output)
                try await stream.startCapture()
                // Actual recording state starts in recordingOutputDidStartRecording.
            }
        } catch is CancellationError {
            resetToIdle("已取消。")
        } catch {
            await fail(error)
        }
    }

    func cancelPendingCapture() {
        guard isBusy, !isRecording, phase != .starting else { return }
        captureTask?.cancel()
        selector.cancel()
    }

    func stopRecording() async {
        if stopInProgress || isFinalizing {
            if !didFinish { await withCheckedContinuation { finishContinuations.append($0) } }
            return
        }
        guard let stream else { return }
        stopInProgress = true
        phase = .finishing
        timer?.invalidate()
        onStateChange?()
        do {
            // stopCapture finalizes SCRecordingOutput; wait for its delegate before reporting success.
            try await stream.stopCapture()
            if !didFinish {
                await withCheckedContinuation { finishContinuations.append($0) }
            }
        } catch { await fail(error) }
        stopInProgress = false
    }

    private func finishRecording() async {
        guard !didFinish, !isFinalizing else { return }
        isFinalizing = true
        timer?.invalidate()
        phase = .finishing
        onStateChange?()
        if let url = activeURL, let region = activeRegion, FileManager.default.fileExists(atPath: url.path) {
            let duration = recordingOutput.map { CMTimeGetSeconds($0.recordedDuration) } ?? elapsed
            let normalized = url.deletingLastPathComponent().appendingPathComponent(".轻截-\(UUID().uuidString).mp4")
            do {
                try await MediaExport.export60FPS(asset: AVURLAsset(url: url), to: normalized,
                                                 width: region.pixelWidth, height: region.pixelHeight)
                _ = try FileManager.default.replaceItemAt(url, withItemAt: normalized)
                notice = "60 帧录屏已保存，可以打开预览或在访达中查看。"
            } catch {
                try? FileManager.default.removeItem(at: normalized)
                errorMessage = "原始录屏已保留，但 60 帧导出未完成：\(error.localizedDescription)"
            }
            addItem(url: url, video: true, region: region, duration: duration.isFinite ? duration : elapsed)
        }
        cleanupRecording()
        didFinish = true
        isFinalizing = false
        phase = .idle
        onStateChange?()
        showWindow()
        finishWaiters()
    }

    private func fail(_ error: Error) async {
        timer?.invalidate()
        let previousStream = stream
        stream = nil
        // Mark the session failed before stopping, so a later finish callback cannot publish it as successful.
        didFinish = true
        if let previousStream { try? await previousStream.stopCapture() }
        if let activeURL { try? FileManager.default.removeItem(at: activeURL) }
        cleanupRecording()
        phase = .idle
        errorMessage = "操作未完成：\(error.localizedDescription)"
        needsPermission = !CGPreflightScreenCaptureAccess()
        finishWaiters()
        onStateChange?()
        showWindow()
    }

    private func cleanupRecording() {
        hud.close()
        stream = nil
        recordingOutput = nil
        activeURL = nil
        activeRegion = nil
        startedAt = nil
    }

    private func finishWaiters() {
        let waiting = finishContinuations
        finishContinuations = []
        for continuation in waiting { continuation.resume() }
    }

    private func resetToIdle(_ message: String) {
        phase = .idle
        notice = message
        onStateChange?()
        showWindow()
    }

    private func addItem(url: URL, video: Bool, region: CaptureRegion, duration: Double?) {
        items.insert(CaptureItem(url: url, createdAt: Date(), isVideo: video,
                                 width: region.pixelWidth, height: region.pixelHeight, duration: duration), at: 0)
        items = Array(items.prefix(60))
        saveHistory()
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: historyURL, options: .atomic) }
    }

    func chooseOutputDirectory() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择保存位置"
        panel.directoryURL = outputDirectory
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url
            UserDefaults.standard.set(url, forKey: "outputDirectory")
        }
    }

    func openOutputDirectory() {
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(outputDirectory)
        } catch { errorMessage = "无法打开保存文件夹：\(error.localizedDescription)" }
    }
    func reveal(_ item: CaptureItem) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    func open(_ item: CaptureItem) {
        if item.exists { NSWorkspace.shared.open(item.url) }
        else { errorMessage = "这个文件已被移动或删除。" }
    }
    func copy(_ item: CaptureItem) {
        if item.isVideo {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item.url as NSURL])
        } else { copyImage(item.url) }
        notice = item.isVideo ? "视频文件已复制。" : "截图已复制。"
    }
    private func copyImage(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
    func clearHistory() { items = []; saveHistory(); notice = "已清空列表，本地文件仍然保留。" }

    func toggleReplay() async {
        if replay.isRunning {
            replayPaused = true
            await replay.stop()
            notice = "后台回放已暂停，临时缓存已清理。"
        } else {
            replayPaused = false
            replayRetryAfter = .distantPast
            await ensureReplayRunning(requestPermission: true)
        }
        onStateChange?()
    }

    func startReplayService() async {
        replayServiceEnabled = true
        replayPaused = false
        if replayHealthTimer == nil {
            replayHealthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.ensureReplayRunning(requestPermission: false) }
            }
        }
        await ensureReplayRunning(requestPermission: true)
    }

    func stopReplayService() async {
        replayServiceEnabled = false
        replayHealthTimer?.invalidate()
        replayHealthTimer = nil
        await replay.stop()
    }

    func ensureReplayRunning(requestPermission: Bool) async {
        guard replayServiceEnabled, !replayPaused, !replay.isRunning, !replay.isStarting,
              !replay.isStopping, !replay.isSaving, Date() >= replayRetryAfter else { return }
        if !CGPreflightScreenCaptureAccess() {
            if requestPermission { _ = checkPermission() }
            else { needsPermission = true }
            return
        }
        let screen = NSScreen.screens.first(where: { $0.displayID == replayDisplayID }) ?? NSScreen.main
        guard let screen else { return }
        replayDisplayID = screen.displayID
        replayRetryAfter = Date().addingTimeInterval(5)
        do {
            try await replay.start(region: .fullScreen(screen), audio: systemAudio, cursor: showCursor, preserveRecent: true)
            needsPermission = false
            errorMessage = nil
            notice = "后台自动保留最近 \(replay.retention) 秒，随时按 ⌃⌥B 保存。关闭主窗口仍会继续缓存。"
        } catch { notice = "后台缓存正在自动恢复，无需重新开启。" }
        onStateChange?()
    }

    func saveReplay() async {
        if replay.isSaving { notice = "上一份回放仍在保存，后台缓存继续运行。"; return }
        if replayPaused { notice = "后台回放已暂停，点击「继续缓存」即可恢复。"; showWindow(); return }
        if !replay.isRunning {
            await ensureReplayRunning(requestPermission: true)
            notice = "后台缓存正在准备画面，稍后即可保存。"
            return
        }
        do {
            let result = try await replay.save(to: outputDirectory)
            addItem(url: result.url, video: true, region: result.region, duration: result.duration)
            notice = "已保存最近 \(Int(result.duration.rounded())) 秒的即时回放，后台缓存继续运行。"
            showWindow()
        } catch { errorMessage = "保存回放未完成：\(error.localizedDescription)"; showWindow() }
    }

    // Used by the app's explicit --smoke-test mode, exercising the same native path as the UI.
    func runSmokeTest() async -> Bool {
        guard CGPreflightScreenCaptureAccess() else {
            print("SMOKE_BLOCKED: screen capture permission not granted")
            return false
        }
        scope = .display
        mode = .screenshot
        await performCapture()
        guard errorMessage == nil, let screenshot = items.first, !screenshot.isVideo else { return false }
        print("SCREENSHOT_OK: \(screenshot.url.path) \(screenshot.width)x\(screenshot.height)")
        mode = .recording
        countdownEnabled = false
        systemAudio = true
        await performCapture()
        try? await Task.sleep(for: .seconds(4))
        guard phase == .recording else { print("RECORD_START_FAILED: \(errorMessage ?? phaseLabel)"); return false }
        await stopRecording()
        guard errorMessage == nil, let video = items.first, video.isVideo else { return false }
        let asset = AVURLAsset(url: video.url)
        do {
            let duration = try await asset.load(.duration).seconds
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else { return false }
            let fps = try await track.load(.nominalFrameRate)
            let size = try await track.load(.naturalSize)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            print("RECORD_OK: \(video.url.path) duration=\(duration) fps=\(fps) size=\(size) audioTracks=\(audio.count)")
            return duration >= 2 && fps > 0 && Int(size.width) == video.width
        } catch { print("VERIFY_FAILED: \(error)"); return false }
    }
}

extension CaptureModel: SCRecordingOutputDelegate, SCStreamDelegate {
    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [weak self] in
            guard let self, self.recordingOutput === recordingOutput, !self.didFinish else { return }
            self.startedAt = Date()
            self.elapsed = 0
            self.phase = .recording
            if let region = self.activeRegion {
                self.recordingDimensions = "\(region.pixelWidth) × \(region.pixelHeight)"
                self.hud.show(model: self, region: region)
            }
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let startedAt = self.startedAt else { return }
                    self.elapsed = Date().timeIntervalSince(startedAt)
                    self.onStateChange?()
                }
            }
            self.notice = "正在录制。点击悬浮按钮或按 ⌃⌥X 停止并保存。"
            self.onStateChange?()
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [weak self] in
            guard let self, self.recordingOutput === recordingOutput else { return }
            await self.finishRecording()
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.recordingOutput === recordingOutput else { return }
            await self.fail(error)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream, !self.didFinish else { return }
            await self.fail(error)
        }
    }
}

enum CaptureError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}
