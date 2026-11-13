import Foundation
import AppKit

func runSelfTests() -> Bool {
    var failures = 0
    var count = 0
    func check(_ condition: Bool, _ description: String) {
        count += 1
        if !condition { failures += 1; print("FAIL: \(description)") }
    }
    let primary = CaptureRegion(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        globalRect: CGRect(x: 100, y: 200, width: 500, height: 301), scale: 2)
    check(primary.sourceRect == CGRect(x: 100, y: 481, width: 500, height: 301), "primary display top-left crop")
    check(primary.pixelWidth == 1000 && primary.pixelHeight == 602, "Retina dimensions preserved")
    let left = CaptureRegion(displayID: 2, screenFrame: CGRect(x: -1920, y: 50, width: 1920, height: 1080),
        globalRect: CGRect(x: -1800, y: 100, width: 701, height: 351), scale: 1)
    check(left.sourceRect == CGRect(x: 120, y: 679, width: 701, height: 351), "left display negative global coordinates")
    check(left.pixelWidth == 700 && left.pixelHeight == 350, "H264 even dimensions, no upscaling")
    let below = CaptureRegion(displayID: 3, screenFrame: CGRect(x: 200, y: -1080, width: 1920, height: 1080),
        globalRect: CGRect(x: 250, y: -800, width: 400, height: 300), scale: 2)
    check(below.sourceRect == CGRect(x: 50, y: 500, width: 400, height: 300), "display below primary")
    let above = CaptureRegion(displayID: 4, screenFrame: CGRect(x: 0, y: 982, width: 1920, height: 1080),
        globalRect: CGRect(x: 10, y: 1000, width: 200, height: 200), scale: 1)
    check(above.sourceRect.minY == 862, "display above primary")
    check(CaptureRegion.evenPixels(501.8) == 500, "fractional crop rounds down")
    check(ReplaySlice.tail(durations: [5, 5, 5, 5, 5, 5, 4], seconds: 30) == [
        ReplaySlice(index: 0, start: 4, duration: 1),
        ReplaySlice(index: 1, start: 0, duration: 5), ReplaySlice(index: 2, start: 0, duration: 5),
        ReplaySlice(index: 3, start: 0, duration: 5), ReplaySlice(index: 4, start: 0, duration: 5),
        ReplaySlice(index: 5, start: 0, duration: 5), ReplaySlice(index: 6, start: 0, duration: 4)
    ], "replay trims only the oldest partial segment")
    check(ReplaySlice.tail(durations: [5, 2], seconds: 30).reduce(0) { $0 + $1.duration } == 7, "short replay saves available media")
    check(ReplaySlice.tail(durations: [0, 5, 0], seconds: 2) == [ReplaySlice(index: 1, start: 3, duration: 2)], "zero-length replay chunks skipped")
    check(ReplaySlice.tail(durations: [5], seconds: 0).isEmpty, "zero retention saves no media")
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let date = Date(timeIntervalSince1970: 123_456)
        let first = OutputPaths.uniqueURL(in: temporary, prefix: "截图", extension: "png", date: date)
        try Data([1]).write(to: first)
        let second = OutputPaths.uniqueURL(in: temporary, prefix: "截图", extension: "png", date: date)
        check(first != second && second.lastPathComponent.contains("(2)"), "same-second captures never overwrite")
        try Data([2]).write(to: second)
        let third = OutputPaths.uniqueURL(in: temporary, prefix: "截图", extension: "png", date: date)
        check(third.lastPathComponent.contains("(3)"), "multiple collisions handled")
        let item = CaptureItem(url: first, createdAt: date, isVideo: false, width: 1000, height: 602, duration: nil)
        let decoded = try JSONDecoder().decode(CaptureItem.self, from: JSONEncoder().encode(item))
        check(decoded.id == item.id && decoded.url == first && decoded.exists, "persistent history round trip")
        try FileManager.default.removeItem(at: first)
        check(!decoded.exists, "missing files identified")
    } catch { check(false, "temporary output/history test: \(error)") }
    print("\(count - failures)/\(count) checks passed")
    return failures == 0
}
