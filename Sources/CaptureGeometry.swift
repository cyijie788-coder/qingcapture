import AppKit

struct CaptureRegion {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let globalRect: CGRect
    let scale: CGFloat

    // AppKit uses bottom-left origins; ScreenCaptureKit crops from the top left.
    var sourceRect: CGRect {
        CGRect(x: globalRect.minX - screenFrame.minX,
               y: screenFrame.maxY - globalRect.maxY,
               width: globalRect.width, height: globalRect.height)
    }

    var pixelWidth: Int { Self.evenPixels(globalRect.width * scale) }
    var pixelHeight: Int { Self.evenPixels(globalRect.height * scale) }

    static func evenPixels(_ value: CGFloat) -> Int {
        max(2, Int(value.rounded(.down)) / 2 * 2)
    }

    static func fullScreen(_ screen: NSScreen) -> CaptureRegion {
        CaptureRegion(displayID: screen.displayID, screenFrame: screen.frame,
                      globalRect: screen.frame, scale: screen.backingScaleFactor)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

enum OutputPaths {
    static func uniqueURL(in directory: URL, prefix: String, extension ext: String, date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = "\(prefix) \(formatter.string(from: date))"
        var candidate = directory.appendingPathComponent(stem).appendingPathExtension(ext)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem) (\(suffix))").appendingPathExtension(ext)
            suffix += 1
        }
        return candidate
    }
}
