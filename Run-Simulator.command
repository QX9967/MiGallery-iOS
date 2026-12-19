#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
developer="${DEVELOPER_DIR:-$(xcode-select -p)}"
name='MiGallery - iPhone 16 Pro'
build="$PWD/.build/simulator"
mkdir -p "$build"

# Only use our own simulator. Never install on a physical device.
udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime, group in devices.items():
    if ".iOS-" not in runtime:
        continue
    for device in group:
        if device["name"] == sys.argv[1] and device["isAvailable"]:
            print(device["udid"])
            sys.exit(0)
' "$name")"
if [[ -z "$udid" ]]; then
    if ! xcrun simctl list runtimes available | grep -q '^iOS '; then
        echo '尚未检测到 iOS 运行时，请在 Xcode → Settings → Components 安装或等待安装完成。'
        exit 1
    fi
    echo '正在创建专用模拟 iPhone…'
    udid="$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro)"
fi

echo "正在启动 $name…"
xcrun simctl bootstatus "$udid" -b
if [[ -d "$developer/../Applications/DeviceHub.app" ]]; then
    open "$developer/../Applications/DeviceHub.app"
else
    open "$developer/Applications/Simulator.app" --args -CurrentDeviceUDID "$udid"
fi

echo '正在编译相册…'
xcodebuild -quiet -project Shiguang.xcodeproj -scheme Shiguang -configuration Debug \
    -destination "platform=iOS Simulator,id=$udid" -derivedDataPath "$build" build
app="$build/Build/Products/Debug-iphonesimulator/Shiguang.app"
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
xcrun simctl install "$udid" "$app"
xcrun simctl launch --terminate-running-process "$udid" "$bundle"
echo "相册已在 $name 上运行。"
