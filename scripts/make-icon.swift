import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for (points, scale) in [(16,1), (16,2), (32,1), (32,2), (128,1), (128,2), (256,1), (256,2), (512,1), (512,2)] {
    let pixels = points * scale
    let size = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let outer = NSBezierPath(roundedRect: NSRect(x: size * 0.045, y: size * 0.045, width: size * 0.91, height: size * 0.91), xRadius: size * 0.21, yRadius: size * 0.21)
    let gradient = NSGradient(starting: NSColor(red: 0.24, green: 0.23, blue: 0.36, alpha: 1), ending: NSColor(red: 0.10, green: 0.11, blue: 0.16, alpha: 1))!
    gradient.draw(in: outer, angle: -65)
    let inset = size * 0.25
    let length = size * 0.14
    for (x, y, dx, dy) in [(inset,inset,1.0,1.0), (size-inset,inset,-1.0,1.0), (inset,size-inset,1.0,-1.0), (size-inset,size-inset,-1.0,-1.0)] {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y + length * dy))
        path.line(to: NSPoint(x: x, y: y))
        path.line(to: NSPoint(x: x + length * dx, y: y))
        path.lineWidth = size * 0.047
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor(red: 0.91, green: 0.90, blue: 1, alpha: 1).setStroke()
        path.stroke()
    }
    NSColor(red: 0.64, green: 0.58, blue: 1, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: size * 0.425, y: size * 0.425, width: size * 0.15, height: size * 0.15)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
}
