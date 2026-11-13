import AppKit
import ScreenCaptureKit
import AVFoundation
import Combine

struct ReplayResult {
    let url: URL
    let region: CaptureRegion
    let duration: Double
}

struct ReplaySlice: Equatable {
    let index: Int
    let start: Double
    let duration: Double

    // Select the tail of a sequence without ever including media recorded after the save request.
    static func tail(durations: [Double], seconds: Double) -> [ReplaySlice] {
        var remaining = max(0, seconds)
        var result: [ReplaySlice] = []
        for index in durations.indices.reversed() where remaining > 0 {
            let available = max(0, durations[index])
            let take = min(available, remaining)
            if take > 0 {
                result.insert(ReplaySlice(index: index, start: available - take, duration: take), at: 0)
                remaining -= take
            }
        }
        return result
    }
}

@MainActor
final class ReplayBuffer: NSObject, ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isStarting = false
    @Published private(set) var isStopping = false
    @Published private(set) var isSaving = false
    @Published private(set) var bufferedSeconds: Double = 0
    @Published private(set) var errorMessage: String?
    @Published var retention: Int = 120 {
        didSet { UserDefaults.standard.set(retention, forKey: "replayRetention"); trimSegments() }
    }
    var onStateChange: (() -> Void)?
    private var stream: SCStream?
    private var writer: ReplayWriter?
    private var rotationTask: Task<Int, Error>?
    private var region: CaptureRegion?
    private var sessionDirectory: URL?
    private var timer: Timer?
    private var rotationTimer: Timer?
    private var sequence = 0
    private var segments: [Segment] = []
    private var pins = Set<URL>()
    private var stoppedAt: Date?
    private struct Segment {
        let url: URL
        let sequence: Int
        let duration: Double
    }

    override init() {
        super.init()
        let saved = UserDefaults.standard.integer(forKey: "replayRetention")
        retention = [30, 60, 120].contains(saved) ? saved : 120
        // The cache is owned by this app. Discard leftover sessions from an interrupted previous launch.
        let root = cacheRoot
        if let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for child in children { try? FileManager.default.removeItem(at: child) }
        }
    }

    private var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.yiqi.qingcapture/Replay", isDirectory: true)
    }

    func start(region: CaptureRegion, audio: Bool, cursor: Bool, preserveRecent: Bool = false) async throws {
        guard !isRunning, !isStarting, !isStopping else { return }
        isStarting = true
        errorMessage = nil
        onStateChange?()
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
                throw CaptureError.message("所选显示器已断开。")
            }
            let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = region.sourceRect
            config.width = region.pixelWidth
            config.height = region.pixelHeight
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.captureResolution = .best
            config.queueDepth = 6
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.showsCursor = cursor
            config.capturesAudio = audio
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            let canPreserve = preserveRecent && sessionDirectory != nil &&
                self.region?.displayID == region.displayID && self.region?.pixelWidth == region.pixelWidth &&
                self.region?.pixelHeight == region.pixelHeight && Date().timeIntervalSince(stoppedAt ?? .distantPast) < 10
            if !canPreserve {
                clearSession()
                let directory = cacheRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                sessionDirectory = directory
                sequence = 0
                segments = []
                bufferedSeconds = 0
            }
            self.region = region
            guard let directory = sessionDirectory else { throw CaptureError.message("后台缓存目录不可用。") }
            let writer = ReplayWriter(directory: directory, width: region.pixelWidth,
                                      height: region.pixelHeight, audio: audio, sequence: sequence)
            self.writer = writer
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            self.stream = stream
            try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
            if audio { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue) }
            try await stream.startCapture()
            isRunning = true
            isStarting = false
            rotationTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning, !self.isStopping else { return }
                    do { _ = try await self.rotateSegment(forSave: false) }
                    catch { await self.fail(error) }
                }
            }
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshDuration() }
            }
            onStateChange?()
        } catch {
            await fail(error)
            throw error
        }
    }

    @discardableResult
    private func rotateSegment(forSave: Bool) async throws -> Int {
        if let rotationTask { return try await rotationTask.value }
        guard let writer else {
            throw CaptureError.message("即时回放尚未准备好。")
        }
        let task = Task<Int, Error> {
            if !forSave && writer.activeDuration < 0.5 { return segments.last?.sequence ?? 0 }
            if forSave {
                let deadline = Date().addingTimeInterval(2)
                while writer.activeDuration < 0.2 {
                    guard Date() < deadline, isRunning, !isStopping else {
                        throw CaptureError.message("后台缓存正在准备画面，请稍后再保存。")
                    }
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            let file = try await writer.rotate()
            try await appendSegment(file)
            return file.sequence
        }
        rotationTask = task
        defer { rotationTask = nil }
        return try await task.value
    }

    func save(to directory: URL) async throws -> ReplayResult {
        guard isRunning, !isSaving, !isStopping, let region else {
            throw CaptureError.message("请先开启即时回放。")
        }
        guard bufferedSeconds >= 1 else { throw CaptureError.message("正在积累画面，请至少等待 1 秒再保存。") }
        isSaving = true
        errorMessage = nil
        onStateChange?()
        defer {
            isSaving = false
            pins = []
            if isRunning { trimSegments() }
            else { clearSession() }
            onStateChange?()
        }
        // Freeze the tail at the user's request, while immediately continuing to buffer the next segment.
        pins = Set(segments.map(\.url))
        let finalSequence = try await rotateSegment(forSave: true)
        let snapshot = segments.filter { $0.sequence <= finalSequence }.sorted { $0.sequence < $1.sequence }
        pins.formUnion(snapshot.map(\.url))
        let plan = ReplaySlice.tail(durations: snapshot.map(\.duration), seconds: Double(retention))
        guard !plan.isEmpty else { throw CaptureError.message("暂时没有可保存的回放画面，请稍后重试。") }
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CaptureError.message("无法创建回放视频。")
        }
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero
        for slice in plan {
            let asset = AVURLAsset(url: snapshot[slice.index].url)
            let duration = try await asset.load(.duration)
            let start = CMTime(seconds: slice.start, preferredTimescale: 60_000)
            let requested = CMTime(seconds: slice.duration, preferredTimescale: 60_000)
            let clipped = CMTimeMinimum(requested, CMTimeSubtract(duration, start))
            guard clipped > .zero else { continue }
            let range = CMTimeRange(start: start, duration: clipped)
            guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first else {
                throw CaptureError.message("一段回放视频没有有效画面。")
            }
            try videoTrack.insertTimeRange(range, of: sourceVideo, at: cursor)
            if let audioTrack, let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first {
                // Audio can be a few samples shorter than video; keep a silent gap instead of shifting it.
                let audioRange = try await sourceAudio.load(.timeRange)
                let intersection = CMTimeRangeGetIntersection(range, otherRange: audioRange)
                if intersection.duration > .zero {
                    try audioTrack.insertTimeRange(intersection, of: sourceAudio,
                        at: CMTimeAdd(cursor, CMTimeSubtract(intersection.start, range.start)))
                }
            }
            cursor = CMTimeAdd(cursor, clipped)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = OutputPaths.uniqueURL(in: directory, prefix: "即时回放", extension: "mp4")
        try await MediaExport.export60FPS(asset: composition, to: url, width: region.pixelWidth, height: region.pixelHeight)
        return ReplayResult(url: url, region: region, duration: CMTimeGetSeconds(cursor))
    }

    func stop(force: Bool = false, preserveRecent: Bool = false) async {
        guard !isStopping, (!isSaving || force) else { return }
        isStopping = true
        isRunning = false
        stoppedAt = Date()
        rotationTimer?.invalidate()
        timer?.invalidate()
        onStateChange?()
        if let rotationTask { _ = try? await rotationTask.value }
        let previousStream = stream
        self.stream = nil
        if let previousStream { try? await previousStream.stopCapture() }
        if let writer {
            do { if let file = try await writer.finish() { try await appendSegment(file) } }
            catch { errorMessage = "后台缓存正在恢复：\(error.localizedDescription)" }
        }
        writer = nil
        if !preserveRecent {
            region = nil
            if !isSaving { clearSession() }
        }
        if !preserveRecent { bufferedSeconds = 0 }
        isStarting = false
        isStopping = false
        onStateChange?()
    }

    private func refreshDuration() {
        if isRunning, let error = writer?.error { Task { await fail(error) } }
        let active = writer?.activeDuration ?? 0
        bufferedSeconds = min(Double(retention), segments.reduce(0) { $0 + $1.duration } + (active.isFinite ? active : 0))
    }

    private func trimSegments() {
        // Keep one extra segment to cover the beginning of a requested tail across a rotation.
        var accumulated: Double = 0
        for segment in segments.sorted(by: { $0.sequence > $1.sequence }) {
            if accumulated > Double(retention) + 5, !pins.contains(segment.url) {
                try? FileManager.default.removeItem(at: segment.url)
                segments.removeAll { $0.sequence == segment.sequence }
            } else { accumulated += segment.duration }
        }
        refreshDuration()
    }

    private func appendSegment(_ file: ReplayFile) async throws {
        let duration = try await AVURLAsset(url: file.url).load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CaptureError.message("缓存片段没有有效画面。") }
        sequence = max(sequence, file.sequence)
        segments.append(Segment(url: file.url, sequence: file.sequence, duration: duration))
        segments.sort { $0.sequence < $1.sequence }
        trimSegments()
    }

    private func fail(_ error: Error) async {
        errorMessage = "即时回放未完成：\(error.localizedDescription)"
        if isStarting && !isRunning {
            if let stream { try? await stream.stopCapture() }
            stream = nil
            if let writer { _ = try? await writer.finish() }
            writer = nil
            isStarting = false
            clearSession()
            onStateChange?()
        } else { await stop(force: true, preserveRecent: true) }
    }

    private func clearSession() {
        if let sessionDirectory { try? FileManager.default.removeItem(at: sessionDirectory) }
        sessionDirectory = nil
        segments = []
    }
}

extension ReplayBuffer: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream, self.isRunning else { return }
            await self.fail(error)
        }
    }
}
