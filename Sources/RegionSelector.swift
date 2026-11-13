import AppKit
import SwiftUI

@MainActor
final class RegionSelector {
    private var panels: [SelectionPanel] = []
    private var continuation: CheckedContinuation<CaptureRegion?, Never>?

    func select() async -> CaptureRegion? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            NSApp.activate(ignoringOtherApps: true)
            for screen in NSScreen.screens {
                let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless],
                                           backing: .buffered, defer: false)
                panel.level = .screenSaver
                panel.backgroundColor = .clear
                panel.isOpaque = false
                panel.hasShadow = false
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                panel.isReleasedWhenClosed = false
                let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
                view.onFinish = { [weak self] rect in
                    self?.finish(rect.map {
                        CaptureRegion(displayID: screen.displayID, screenFrame: screen.frame,
                                      globalRect: $0, scale: screen.backingScaleFactor)
                    })
                }
                panel.contentView = view
                panels.append(panel)
                panel.orderFrontRegardless()
                if screen.frame.contains(NSEvent.mouseLocation) { panel.makeKey() }
            }
            NSCursor.crosshair.push()
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ region: CaptureRegion?) {
        guard let continuation else { return }
        self.continuation = nil
        NSCursor.pop()
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        continuation.resume(returning: region)
    }
}

private class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private class SelectionView: NSView {
    let targetScreen: NSScreen
    var onFinish: ((CGRect?) -> Void)?
    private var anchor: NSPoint?
    private var selection: NSRect = .zero

    init(frame: NSRect, screen: NSScreen) {
        targetScreen = screen
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(nil) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        anchor = convert(event.locationInWindow, from: nil)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let current = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                           width: abs(current.x - anchor.x), height: abs(current.y - anchor.y)).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard selection.width >= 16, selection.height >= 16 else { return }
        let global = selection.offsetBy(dx: targetScreen.frame.minX, dy: targetScreen.frame.minY)
        // Close the overlay before resuming capture so it never appears in the image.
        onFinish?(global)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        let mask = NSBezierPath(rect: bounds)
        mask.windingRule = .evenOdd
        if !selection.isEmpty { mask.appendRect(selection) }
        NSColor.black.withAlphaComponent(0.36).setFill()
        mask.fill()
        if !selection.isEmpty {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1.5
            border.stroke()
            let scale = targetScreen.backingScaleFactor
            let size = "\(Int(selection.width * scale)) × \(Int(selection.height * scale)) px"
            drawLabel(size, center: NSPoint(x: selection.midX, y: max(48, selection.minY - 26)))
        }
        drawLabel("拖动选择区域  ·  松开开始  ·  Esc 取消", center: NSPoint(x: bounds.midX, y: bounds.maxY - 72))
    }

    private func drawLabel(_ text: String, center: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                                                  .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attrs)
        let rect = NSRect(x: center.x - size.width / 2 - 18, y: center.y - 17,
                          width: size.width + 36, height: 34)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
        text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
    }
}

@MainActor
final class RecordingHUD {
    private var panel: NSPanel?
    func show(model: CaptureModel, region: CaptureRegion) {
        let width: CGFloat = 286
        let frame = NSRect(x: region.screenFrame.midX - width / 2,
                           y: region.screenFrame.minY + 48, width: width, height: 58)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: RecordingHUDView(model: model))
        panel.orderFrontRegardless()
        self.panel = panel
    }
    func close() { panel?.orderOut(nil); panel = nil }
}

private struct RecordingHUDView: View {
    @ObservedObject var model: CaptureModel
    var body: some View {
        HStack(spacing: 13) {
            Circle().fill(.red).frame(width: 9, height: 9)
            Text(model.elapsedText).font(.system(size: 17, weight: .semibold, design: .monospaced))
            Text("60 FPS").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.5))
            Button { Task { await model.stopRecording() } } label: {
                Image(systemName: "stop.fill").font(.system(size: 12, weight: .bold))
                    .frame(width: 34, height: 32).background(.red, in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).disabled(model.phase == .finishing).help("停止并保存  ⌃⌥X")
        }
        .foregroundStyle(.white).padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.12, green: 0.13, blue: 0.17), in: RoundedRectangle(cornerRadius: 18))
    }
}
