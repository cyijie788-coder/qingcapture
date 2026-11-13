#!/bin/zsh
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$PROJECT_DIR/build/轻截.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$PROJECT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
swiftc -O -swift-version 5 -target arm64-apple-macos15.0 \
    -framework AppKit -framework SwiftUI -framework ScreenCaptureKit \
    -framework AVFoundation -framework Carbon -framework ServiceManagement \
    "$PROJECT_DIR"/Sources/*.swift -o "$APP_DIR/Contents/MacOS/QingCapture"
swift "$PROJECT_DIR/scripts/make-icon.swift" "$PROJECT_DIR/build"
iconutil -c icns "$PROJECT_DIR/build/AppIcon.iconset" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier com.yiqi.qingcapture "$APP_DIR"
"$APP_DIR/Contents/MacOS/QingCapture" --self-test
print "已构建：$APP_DIR"
