import AppKit
import SwiftUI
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = CaptureModel()
    private var statusItem: NSStatusItem?
    private var hotKeys: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 775),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "轻截"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 870, height: 700)
        window.contentView = NSHostingView(rootView: ContentView(model: model).padding(.top, 24).background(Color(red: 0.97, green: 0.97, blue: 0.98)))
        window.center()
        window.setFrameAutosaveName("QingCaptureMainWindow")
        self.window = window
        model.mainWindow = window
        model.onStateChange = { [weak self] in self?.updateStatusItem() }
        model.replay.onStateChange = { [weak self] in self?.updateStatusItem() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusItem()
        registerHotkeys()
        model.showWindow()
        if CommandLine.arguments.contains("--smoke-test") {
            Task {
                let result = await model.runSmokeTest()
                print(result ? "SMOKE_PASS" : "SMOKE_FAIL_OR_BLOCKED")
                fflush(stdout)
                NSApp.terminate(nil)
            }
        } else { Task { await model.startReplayService() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidBecomeActive(_ notification: Notification) { model.loginItem.refresh() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.showWindow()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.replay.isSaving {
            model.notice = "正在保存即时回放，请保存完成后再退出。"
            model.showWindow()
            return .terminateCancel
        }
        if model.isRecording || model.phase == .starting || model.replay.isRunning || model.replay.isStarting || model.replay.isStopping {
            Task {
                await model.stopRecording()
                await model.stopReplayService()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        model.cancelPendingCapture()
        return .terminateNow
    }

    private func buildMenu() {
        let menu = NSMenu()
        let app = NSMenuItem()
        let appMenu = NSMenu(title: "轻截")
        appMenu.addItem(withTitle: "关于轻截", action: #selector(about), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "显示轻截", action: #selector(showMain), keyEquivalent: "1")
        appMenu.addItem(withTitle: "关闭窗口，后台继续缓存", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "隐藏轻截", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出轻截", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in appMenu.items where item.action == #selector(about) || item.action == #selector(showMain) { item.target = self }
        app.submenu = appMenu
        menu.addItem(app)
        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = editMenu
        menu.addItem(edit)
        NSApp.mainMenu = menu
    }

    private func updateStatusItem() {
        guard let statusItem else { return }
        statusItem.button?.image = NSImage(systemSymbolName: model.isRecording ? "record.circle.fill" : model.replay.isRunning ? "gobackward" : "viewfinder", accessibilityDescription: "轻截")
        statusItem.button?.contentTintColor = model.isRecording ? .systemRed : model.replay.isRunning ? .systemPurple : nil
        statusItem.button?.title = model.isRecording ? " \(model.elapsedText)" : ""
        statusItem.button?.toolTip = model.isRecording ? "轻截正在录屏，点此停止" : model.replay.isRunning ? "轻截正自动缓存最近 \(model.replay.retention) 秒，⌃⌥B 保存" : "轻截 · 截图与录屏"
        let menu = NSMenu()
        let label = model.isRecording ? model.phaseLabel : model.replay.isRunning ? "后台自动缓存中" : model.replayPaused ? "回放已暂停" : "回放正在准备"
        menu.addItem(withTitle: "轻截 · \(label)", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "显示主窗口", action: #selector(showMain), keyEquivalent: "")
        let screenshot = menu.addItem(withTitle: "截取屏幕     ⌃⌥S", action: #selector(screenshot), keyEquivalent: "")
        screenshot.isEnabled = !model.isBusy
        let record = menu.addItem(withTitle: "开始录屏     ⌃⌥R", action: #selector(record), keyEquivalent: "")
        record.isEnabled = !model.isBusy
        if model.isRecording {
            let stop = menu.addItem(withTitle: "停止并保存   ⌃⌥X", action: #selector(stop), keyEquivalent: "")
            stop.isEnabled = model.phase == .recording
        }
        menu.addItem(.separator())
        let replay = menu.addItem(withTitle: model.replay.isRunning ? "暂停后台回放" : model.replayPaused ? "继续后台缓存" : "重试后台缓存", action: #selector(toggleReplay), keyEquivalent: "")
        replay.isEnabled = !model.isBusy && !model.replay.isStarting && !model.replay.isSaving && !model.replay.isStopping
        let saveReplay = menu.addItem(withTitle: "保存最近 \(model.replay.retention) 秒   ⌃⌥B", action: #selector(saveReplay), keyEquivalent: "")
        saveReplay.isEnabled = model.replay.isRunning && !model.replay.isSaving && model.replay.bufferedSeconds >= 1
        menu.addItem(.separator())
        menu.addItem(withTitle: "打开保存文件夹", action: #selector(openFolder), keyEquivalent: "")
        menu.addItem(withTitle: "退出轻截", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    private func registerHotkeys() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            let hotKeyID = id.id
            Task { @MainActor in
                switch hotKeyID {
                case 1: delegate.model.begin(mode: .screenshot)
                case 2: delegate.model.begin(mode: .recording)
                case 3: await delegate.model.stopRecording()
                case 4: await delegate.model.saveReplay()
                default: break
                }
            }
            return noErr
        }, 1, &eventType, context, &eventHandler)
        for (key, id) in [(UInt32(kVK_ANSI_S), UInt32(1)), (UInt32(kVK_ANSI_R), UInt32(2)), (UInt32(kVK_ANSI_X), UInt32(3)), (UInt32(kVK_ANSI_B), UInt32(4))] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(key, UInt32(controlKey | optionKey),
                                EventHotKeyID(signature: 0x51494E47, id: id), GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { hotKeys.append(ref) }
        }
    }

    @objc private func showMain() { model.showWindow() }
    @objc private func screenshot() { model.begin(mode: .screenshot) }
    @objc private func record() { model.begin(mode: .recording) }
    @objc private func stop() { Task { await model.stopRecording() } }
    @objc private func openFolder() { model.openOutputDirectory() }
    @objc private func toggleReplay() { Task { await model.toggleReplay() } }
    @objc private func saveReplay() { Task { await model.saveReplay() } }
    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "轻截", .applicationVersion: "1.2.0",
            .credits: NSAttributedString(string: "截图 · 录屏 · 本地保存\n为你的 Mac 做一个轻巧的捕捉工具。")])
    }
}

@main
struct QingCaptureApp {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--self-test") { exit(runSelfTests() ? 0 : 1) }
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--integration-test") {
            app.setActivationPolicy(.prohibited)
            Task { let result = await runIntegrationTests(); exit(result ? 0 : 1) }
            app.run()
            return
        }
        if CommandLine.arguments.contains("--automatic-test") {
            app.setActivationPolicy(.prohibited)
            Task { let result = await runAutomaticReplayTests(); exit(result ? 0 : 1) }
            app.run()
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
