import SwiftUI
import AVFoundation
import ImageIO

private let ink = Color(red: 0.13, green: 0.15, blue: 0.20)
private let muted = Color(red: 0.53, green: 0.55, blue: 0.61)
private let accent = Color(red: 0.42, green: 0.36, blue: 0.88)
private let canvas = Color(red: 0.97, green: 0.97, blue: 0.98)

struct ContentView: View {
    @ObservedObject var model: CaptureModel
    @State private var showSettings = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().overlay(Color.black.opacity(0.03))
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    ReplayCard(model: model, replay: model.replay)
                    captureCard
                    if let message = model.errorMessage { errorCard(message) }
                    if showSettings { settingsCard }
                    recentCaptures
                    footer
                }.padding(30)
            }.background(canvas)
        }
        .foregroundStyle(ink)
        .font(.system(size: 13))
        .frame(minWidth: 870, minHeight: 650)
        .preferredColorScheme(.light)
        .onExitCommand { model.cancelPendingCapture() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 24, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 43, height: 43)
                    .background(ink, in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 2) {
                    Text("轻截").font(.system(size: 23, weight: .bold))
                    Text("QING CAPTURE").font(.system(size: 8, weight: .bold, design: .monospaced))
                        .tracking(1.5).foregroundStyle(muted)
                }
            }.padding(.top, 19).padding(.bottom, 39)

            Text("工作台").font(.system(size: 10, weight: .medium)).foregroundStyle(muted)
                .padding(.leading, 12).padding(.bottom, 12)
            sidebarButton("屏幕捕捉", icon: "rectangle.dashed.badge.record", selected: !showSettings) { showSettings = false }
            sidebarButton("偏好设置", icon: "slider.horizontal.3", selected: showSettings) { showSettings.toggle() }
            sidebarButton("打开文件夹", icon: "folder", selected: false) { model.openOutputDirectory() }

            Spacer(minLength: 36)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Circle().fill(model.isRecording ? .red : accent).frame(width: 6, height: 6)
                    Text(model.isRecording ? model.phaseLabel : model.replayPaused ? "后台回放已暂停" : "后台自动缓存")
                        .font(.system(size: 11, weight: .medium))
                }
                Rectangle().fill(Color.black.opacity(0.06)).frame(height: 1)
                shortcut("快速截图", keys: "⌃ ⌥ S")
                shortcut("开始录屏", keys: "⌃ ⌥ R")
                shortcut("停止录屏", keys: "⌃ ⌥ X")
                shortcut("保存回放", keys: "⌃ ⌥ B")
            }
            .padding(15).background(.white, in: RoundedRectangle(cornerRadius: 13))
            Text("轻一点，留住每一刻。")
                .font(.system(size: 10)).foregroundStyle(muted).padding(.top, 19).padding(.leading, 7)
        }
        .padding(.horizontal, 20).padding(.bottom, 24)
        .frame(width: 204).frame(maxHeight: .infinity)
        .background(Color(red: 0.94, green: 0.94, blue: 0.96))
    }

    private func sidebarButton(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14)).frame(width: 19)
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                Spacer()
                if selected { Circle().fill(accent).frame(width: 5, height: 5) }
            }
            .foregroundStyle(selected ? accent : ink.opacity(0.7))
            .padding(.horizontal, 12).frame(height: 40)
            .background(selected ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).padding(.bottom, 6)
    }

    private func shortcut(_ title: String, keys: String) -> some View {
        HStack {
            Text(title).foregroundStyle(muted)
            Spacer()
            Text(keys).font(.system(size: 10, weight: .medium, design: .monospaced))
        }.font(.system(size: 10))
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("刚才的精彩，一键留住。")
                    .font(.system(size: 25, weight: .bold)).tracking(-0.7)
                Text("后台自动缓存 · 截图录屏 · 本地保存")
                    .font(.system(size: 12)).foregroundStyle(muted)
            }
            Spacer()
            Label("本地保存", systemImage: "internaldrive")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(muted)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(.white, in: Capsule()).padding(.top, 3)
        }.padding(.top, 2)
    }

    private var captureCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    Button {
                        model.mode = mode
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: mode == .screenshot ? "camera" : "video")
                            Text(mode.rawValue)
                        }.font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(model.mode == mode ? ink : muted)
                            .frame(maxWidth: .infinity).frame(height: 34)
                            .background(model.mode == mode ? .white : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .shadow(color: .black.opacity(model.mode == mode ? 0.04 : 0), radius: 3, y: 1)
                    }.buttonStyle(.plain).disabled(model.isBusy)
                }
            }.padding(4).background(canvas, in: RoundedRectangle(cornerRadius: 11)).padding(20)

            captureIllustration.frame(height: 138)

            HStack(spacing: 10) {
                ForEach(CaptureScope.allCases, id: \.self) { scope in
                    Button { model.scope = scope } label: {
                        HStack(spacing: 8) {
                            Image(systemName: scope == .region ? "crop" : "display")
                                .font(.system(size: 15, weight: .medium))
                            Text(scope.rawValue).font(.system(size: 11, weight: .medium))
                            Spacer(minLength: 0)
                            Image(systemName: model.scope == scope ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 14))
                        }.padding(.horizontal, 13).frame(height: 43)
                            .foregroundStyle(model.scope == scope ? accent : muted)
                            .background(model.scope == scope ? accent.opacity(0.055) : .white,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(
                                model.scope == scope ? accent.opacity(0.5) : Color.black.opacity(0.09), lineWidth: 1))
                    }.buttonStyle(.plain).disabled(model.isBusy)
                }
            }.padding(.horizontal, 22).padding(.top, 8)

            HStack(spacing: 12) {
                if model.mode == .screenshot {
                    Toggle("截图后复制", isOn: $model.copyAfterCapture).toggleStyle(.checkbox)
                } else {
                    Toggle("系统声音", isOn: $model.systemAudio).toggleStyle(.checkbox)
                    Toggle("显示鼠标", isOn: $model.showCursor).toggleStyle(.checkbox)
                    Toggle("3 秒倒计时", isOn: $model.countdownEnabled).toggleStyle(.checkbox)
                }
                Spacer(minLength: 0)
                Text(model.mode == .screenshot ? "PNG · 原始清晰度" : "MP4 · 60 FPS")
                    .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(muted)
            }.font(.system(size: 10)).foregroundStyle(muted)
                .disabled(model.isBusy).padding(.horizontal, 23).padding(.top, 18).padding(.bottom, 19)

            actionButton.padding(.horizontal, 22).padding(.bottom, 20)

            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(accent.opacity(0.8))
                Text(model.outputDirectory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(muted).help(model.outputDirectory.path)
                Spacer(minLength: 6)
                Button("更改") { model.chooseOutputDirectory() }
                    .buttonStyle(.plain).foregroundStyle(accent).disabled(model.isBusy)
            }.font(.system(size: 10)).padding(.horizontal, 22).frame(height: 41)
                .background(canvas.opacity(0.75))
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color.black.opacity(0.055)))
        .clipShape(RoundedRectangle(cornerRadius: 17))
    }

    private var captureIllustration: some View {
        HStack(spacing: 26) {
            ZStack {
                RoundedRectangle(cornerRadius: 15)
                    .fill(LinearGradient(colors: [Color(red: 0.88, green: 0.86, blue: 0.99), Color(red: 0.95, green: 0.94, blue: 1)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 134, height: 94).rotationEffect(.degrees(-7))
                RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.94)).frame(width: 124, height: 86)
                    .shadow(color: accent.opacity(0.12), radius: 14, y: 8)
                Image(systemName: model.mode == .screenshot ? "viewfinder" : "record.circle")
                    .font(.system(size: 47, weight: .ultraLight)).foregroundStyle(accent)
                Text(model.mode == .screenshot ? "PNG" : "60 FPS")
                    .font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(accent)
                    .padding(.horizontal, 7).padding(.vertical, 4).background(.white, in: Capsule())
                    .offset(x: 54, y: 39)
            }.frame(width: 153, height: 121)
            VStack(alignment: .leading, spacing: 9) {
                Text(illustrationTitle).font(.system(size: 17, weight: .semibold)).tracking(-0.4)
                Text(illustrationSubtitle).font(.system(size: 11)).foregroundStyle(muted).lineSpacing(4)
                HStack(spacing: 6) {
                    Circle().fill(model.isRecording ? .red : Color(red: 0.31, green: 0.64, blue: 0.49)).frame(width: 5, height: 5)
                    Text(model.isBusy ? model.phaseLabel : "无需上传，即刻保存")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(muted)
                }.padding(.top, 2)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 32)
    }

    private var illustrationTitle: String {
        if case .countdown(let count) = model.phase { return "\(count) 秒后，开始记录" }
        if model.isRecording { return "正在记录 · \(model.elapsedText)" }
        return model.mode == .screenshot ? "只框选你想留下的" : "让每一个操作，都被看见"
    }
    private var illustrationSubtitle: String {
        if model.isRecording { return "\(model.recordingDimensions) · MP4\n点击停止，视频自动保存。" }
        return model.mode == .screenshot ? "拖动选择区域，松开即完成。\n清晰保存，也能直接粘贴分享。" : "录下演示、灵感，或精彩瞬间。\n原生清晰度，可录入系统声音。"
    }

    private var actionButton: some View {
        Button {
            if model.isRecording { Task { await model.stopRecording() } }
            else if model.isBusy { model.cancelPendingCapture() }
            else { model.begin() }
        } label: {
            HStack(spacing: 8) {
                if model.phase == .finishing || model.phase == .starting {
                    ProgressView().controlSize(.small).tint(.white).scaleEffect(0.8)
                } else {
                    Image(systemName: model.isRecording ? "stop.fill" : model.isBusy ? "xmark" : model.mode == .screenshot ? "camera" : "record.circle")
                }
                Text(actionTitle).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(model.isRecording ? "⌃ ⌥ X" : model.isBusy ? "Esc" : model.mode == .screenshot ? "⌃ ⌥ S" : "⌃ ⌥ R")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
            }.padding(.horizontal, 17).frame(height: 44).foregroundStyle(.white)
                .background(model.isRecording ? Color(red: 0.84, green: 0.25, blue: 0.29) : ink,
                            in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).disabled(model.phase == .finishing || model.phase == .starting)
    }
    private var actionTitle: String {
        if model.phase == .finishing { return "正在保存…" }
        if model.phase == .starting { return "正在开始…" }
        if model.isRecording { return "停止录制并保存" }
        if model.isBusy { return "取消" }
        return model.mode == .screenshot ? "开始截图" : "开始录屏"
    }

    private var recentCaptures: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Text("最近捕捉").font(.system(size: 13, weight: .semibold))
                Text("\(model.items.count)").font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(muted).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.black.opacity(0.045), in: Capsule())
                Spacer()
                if !model.items.isEmpty {
                    Button("清空列表") { model.clearHistory() }.buttonStyle(.plain)
                        .font(.system(size: 10)).foregroundStyle(muted).help("仅清空记录，不删除文件")
                }
            }
            if model.items.isEmpty {
                HStack(spacing: 13) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 23, weight: .light)).foregroundStyle(muted.opacity(0.5))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("你的第一份捕捉，会出现在这里").font(.system(size: 11)).foregroundStyle(ink.opacity(0.65))
                        Text("截图与录屏都可以快速预览、复制和定位。")
                            .font(.system(size: 10)).foregroundStyle(muted)
                    }
                    Spacer()
                }.padding(19).frame(maxWidth: .infinity, minHeight: 77)
                    .background(Color.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.055), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(model.items) { item in CaptureRow(item: item, model: model) }
                }
            }
        }
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("偏好设置").font(.system(size: 13, weight: .semibold))
            Toggle("截图后自动复制到剪贴板", isOn: $model.copyAfterCapture)
            Toggle("录制系统声音", isOn: $model.systemAudio)
            Toggle("录屏时显示鼠标指针", isOn: $model.showCursor)
            Toggle("录屏前倒计时 3 秒", isOn: $model.countdownEnabled)
            LoginItemSettings(login: model.loginItem)
            Divider()
            Text("视频以原生像素尺寸、60 FPS 保存。声音选项录制电脑播放的声音，不采集麦克风。")
                .font(.system(size: 10)).foregroundStyle(muted).lineSpacing(4)
            Button("打开屏幕录制权限设置") { model.openPermissionSettings() }
                .buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 11))
        }.toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
            .padding(21).background(.white, in: RoundedRectangle(cornerRadius: 13)).disabled(model.isBusy)
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 9) {
                Text(message).font(.system(size: 11)).lineSpacing(3)
                if model.needsPermission {
                    Button("打开系统设置") { model.openPermissionSettings() }
                        .buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 11, weight: .medium))
                }
            }
            Spacer(minLength: 0)
            Button { model.errorMessage = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(muted)
        }.padding(15).background(Color.orange.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.shield").font(.system(size: 10))
            Text(model.notice).lineLimit(2)
            Spacer(minLength: 0)
        }.font(.system(size: 10)).foregroundStyle(muted).padding(.bottom, 2)
    }
}

private struct ReplayCard: View {
    @ObservedObject var model: CaptureModel
    @ObservedObject var replay: ReplayBuffer
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "gobackward.30").font(.system(size: 21, weight: .light)).foregroundStyle(accent)
                    .frame(width: 38, height: 38).background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text("后台即时回放").font(.system(size: 13, weight: .semibold))
                        if replay.isRunning {
                            Circle().fill(.green).frame(width: 5, height: 5)
                            Text("自动缓存中").font(.system(size: 9, weight: .medium)).foregroundStyle(muted)
                        }
                    }
                    Text(replay.isRunning ? "已缓存 \(Int(replay.bufferedSeconds)) / \(replay.retention) 秒 · 全屏 · 60 FPS" : model.replayPaused ? "已暂停，继续后会自动保留最近画面。" : "正在自动准备后台缓存…")
                        .font(.system(size: 10)).foregroundStyle(muted)
                }
                Spacer(minLength: 0)
                Picker("保留时长", selection: $replay.retention) {
                    Text("30 秒").tag(30)
                    Text("1 分钟").tag(60)
                    Text("2 分钟").tag(120)
                }.labelsHidden().frame(width: 85).controlSize(.small)
                    .disabled(replay.isSaving)
                Button {
                    Task { await model.toggleReplay() }
                } label: {
                    Text(replay.isStarting ? "准备中…" : replay.isStopping ? (model.replayPaused ? "暂停中…" : "恢复中…") : replay.isRunning ? "暂停" : model.replayPaused ? "继续缓存" : "立即重试")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(replay.isRunning ? muted : accent)
                        .padding(.horizontal, 13).frame(height: 30)
                        .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain)
                    .disabled(model.isBusy || replay.isStarting || replay.isStopping || replay.isSaving)
            }
            if replay.isRunning {
                HStack(spacing: 12) {
                    ProgressView(value: replay.bufferedSeconds, total: Double(replay.retention)).tint(accent)
                    Button { Task { await model.saveReplay() } } label: {
                        HStack(spacing: 6) {
                            if replay.isSaving { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "square.and.arrow.down") }
                            Text(replay.isSaving ? "正在保存…" : "保存最近 \(replay.retention) 秒")
                            Text("⌃⌥B").font(.system(size: 9, design: .monospaced)).opacity(0.55)
                        }.font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 13).frame(height: 32).background(accent, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).disabled(replay.isSaving || replay.bufferedSeconds < 1)
                }
            }
            if replay.errorMessage != nil && !replay.isRunning && !model.replayPaused {
                Text("缓存中断，正在自动恢复…").font(.system(size: 10)).foregroundStyle(.orange).lineSpacing(3)
            }
            Text("打开轻截即自动缓存，关掉主窗口仍继续。精彩发生后按 ⌃⌥B 保存，保存后继续缓存。")
                .font(.system(size: 9)).foregroundStyle(muted).lineSpacing(3)
        }.padding(18).background(.white, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.black.opacity(0.055)))
    }
}

private struct LoginItemSettings: View {
    @ObservedObject var login: LoginItemModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("登录时自动启动", isOn: Binding(get: { login.enabled }, set: { login.setEnabled($0) }))
            Text("开启后，Mac 登录时轻截会自动运行并开始后台缓存。")
                .font(.system(size: 10)).foregroundStyle(muted)
            if login.needsApproval {
                Button("在系统设置中允许登录启动") { login.openSettings() }
                    .buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 11))
            }
            if let error = login.errorMessage {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange)
            }
        }.onAppear { login.refresh() }
    }
}

private struct CaptureRow: View {
    let item: CaptureItem
    @ObservedObject var model: CaptureModel
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            Button { model.open(item) } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(canvas)
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFill().frame(width: 65, height: 44).clipped()
                    } else {
                        Image(systemName: item.isVideo ? "video" : "photo").foregroundStyle(muted)
                    }
                    if item.isVideo {
                        Image(systemName: "play.circle.fill").foregroundStyle(.white).shadow(radius: 3)
                    }
                }.frame(width: 65, height: 44).clipShape(RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).help("打开预览")
            VStack(alignment: .leading, spacing: 5) {
                Text(item.url.lastPathComponent).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text("\(item.width) × \(item.height) · \(item.isVideo ? "MP4" : "PNG") · \(item.sizeLabel)\(durationLabel)")
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(muted)
            }
            Spacer(minLength: 0)
            Button { model.copy(item) } label: { Image(systemName: "doc.on.doc").frame(width: 24, height: 28) }
                .buttonStyle(.plain).foregroundStyle(muted).help("复制")
            Button { model.reveal(item) } label: { Image(systemName: "folder").frame(width: 24, height: 28) }
                .buttonStyle(.plain).foregroundStyle(muted).help("在访达中显示")
        }.padding(11).background(.white, in: RoundedRectangle(cornerRadius: 11))
            .task(id: item.id) { await loadThumbnail() }
    }

    private var durationLabel: String {
        guard let duration = item.duration else { return "" }
        let seconds = Int(duration.rounded())
        return String(format: " · %02d:%02d", seconds / 60, seconds % 60)
    }

    private func loadThumbnail() async {
        if item.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: item.url))
            generator.maximumSize = CGSize(width: 260, height: 160)
            generator.appliesPreferredTrackTransform = true
            if let result = try? await generator.image(at: .zero) {
                thumbnail = NSImage(cgImage: result.image, size: .zero)
            }
        } else {
            let url = item.url
            thumbnail = await Task.detached {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0,
                          [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceThumbnailMaxPixelSize: 260] as CFDictionary) else { return nil as NSImage? }
                return NSImage(cgImage: image, size: .zero)
            }.value
        }
    }
}
