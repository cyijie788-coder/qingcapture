# 轻截 · Mac 截屏录屏与后台回放

原生 macOS 小工具，支持截图、60 FPS 录屏、常驻后台回放与登录自动启动。

## 下载应用

[下载轻截 1.2.0 · Apple Silicon Mac](downloads/QingCapture-v1.2.0-macOS-arm64.zip)

下载 ZIP 后解压，双击「轻截.app」。需要 Apple Silicon Mac 和 macOS 15 或更新版本。

## 后台即时回放

**打开轻截后自动缓存最近画面**，默认保留最近 2 分钟。关闭主窗口或切换到其他应用时继续工作；菜单栏显示后台缓存状态。

事情发生后按 `Control + Option + B`，或点击主界面最上方「保存最近 120 秒」，即可导出刚才的画面。保存后继续缓存。可随时选择 30 秒、1 分钟、2 分钟；未满时长时保存已有内容。

「暂停」是独立操作，会清理临时缓存；点击「继续缓存」恢复。意外中断会自动重试，短暂中断尽量保留已经完成的片段。退出应用会停止缓存。偏好设置提供「登录时自动启动」，由用户开启后，Mac 登录时自动运行并开始缓存。

缓存对象为主显示器全屏；声音和鼠标选项沿用录屏设置。临时缓存保存在 `~/Library/Caches/com.yiqi.qingcapture/Replay/`，循环删除过期片段；主动暂停或正常退出时清理。已保存的视频不会被清理。采集流持续运行，由原始画面和声音写入循环文件，每个文件单独编码首个关键帧，避免原系统录制器分段切换时的首帧失败。

## 截图与录屏

- 区域或全屏截图，PNG；可自动复制到剪贴板。
- 区域或全屏录屏，按原始像素尺寸保存 60 FPS H.264 MP4。
- 可录入系统声音、显示鼠标、开启录屏前 3 秒倒计时；不采集麦克风。
- 录屏悬浮停止条、菜单栏和全局快捷键。
- 最近 60 项记录，支持预览、复制和访达定位；清空列表不删除文件。
- 默认保存到 `~/Movies/轻截/`，可更改。

快捷键：`Control + Option + S` 截图，`Control + Option + R` 录屏，`Control + Option + X` 停止录屏，`Control + Option + B` 保存回放。`Command + W` 关闭主窗口，后台继续缓存。

## 首次运行

1. 双击桌面「轻截.app」。
2. 允许屏幕录制权限：系统设置 → 隐私与安全性 → 录屏与系统录音 → 轻截。
3. 如 macOS 提示「退出并重新打开」，照提示操作；重新运行后自动开始缓存。
4. 想要每次登录后常驻，可在「偏好设置」开启「登录时自动启动」。若系统要求批准，应用会显示系统设置入口。

所有媒体和缓存仅存本地，应用没有网络请求和上传功能。原生采集按画面更新，成品固定 60 FPS；画面未更新时沿用前一帧，声音保持时间轴。保存时需要等待编码完成，缓存继续运行。

## 构建

当前为 Apple Silicon arm64，macOS 15+。运行不需要 Node、Python、Electron 或后台服务器。构建需要 Apple Command Line Tools。

```sh
cd qingcapture
zsh scripts/build.sh
python3 scripts/package.py
```

生成 `build/轻截.app`，创建图标、本地 ad hoc 签名并执行基础检查。未进行 Developer ID 公证；重新编译改变本地签名后，macOS 可能要求为新版本重新授权屏幕权限。

## 验证

`--self-test`：15 项基础检查，包括多屏坐标、原生像素、防覆盖、历史记录和回放裁剪。

`--automatic-test`：使用已有屏幕权限检查自动启动、分段边界保存、保存后继续缓存、明确暂停与恢复、意外停止后的自动恢复、退出后不重启。开发测试媒体和独立记录位于 `build/automatic-verification/`，不会写入用户最近列表。

2026-11-13 自动服务验收通过；新的循环写入器连续运行 35 秒后两次导出，均为 30.0 秒、2940 × 1912、60 FPS，包含声音轨。静止画面写入也通过：单帧可在片段中保持 5 秒。15 项基础检查、成品读取、缓存清理与应用包签名校验通过。

1.2.0 版已验证自动累积到 120 秒、登录自动启动注册状态，以及关闭主窗口后继续生成缓存片段。此前验证了区域截图、2940 × 1912 原生录屏、30 秒和 60 秒回放文件，成品为 60 FPS 并包含音轨。

## 源码

- `CaptureModel.swift`：截图录屏、后台服务、暂停与自动恢复、最近记录。
- `ReplayBuffer.swift`：循环片段保留、回放裁剪与保存。
- `ReplayWriter.swift`：持续采集原始视频和声音，循环编码到本地文件。
- `MediaExport.swift`：固定 60 FPS 成品导出。
- `LoginItemModel.swift`：登录自动启动及系统批准状态。
- `ContentView.swift` / `RegionSelector.swift` / `Main.swift`：界面、选区、悬浮条、菜单栏和快捷键。

原生接口参考 [Apple ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)；登录项使用 [Apple SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)。
