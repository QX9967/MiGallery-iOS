#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
developer="${DEVELOPER_DIR:-$(xcode-select -p)}"
build="$PWD/.build/simulator"
mkdir -p "$build"

# Versions alone are ambiguous. Some iOS images support only one model.
name='MiGallery - iPhone 16 Pro'
kind='com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro'
choice="$(xcrun simctl list -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
name, kind = sys.argv[1:]
choices = []
for runtime in data["runtimes"]:
    rid = runtime["identifier"]
    if not runtime.get("isAvailable") or ".iOS-" not in rid:
        continue
    if not any(model["identifier"] == kind for model in runtime.get("supportedDeviceTypes", [])):
        continue
    version = tuple(map(int, runtime["version"].split(".")))
    existing = next((device["udid"] for device in data["devices"].get(rid, [])
                     if device.get("isAvailable") and device["name"] == name
                     and device.get("deviceTypeIdentifier") == kind), "")
    choices.append((bool(existing), version, rid, existing))
if not choices:
    sys.exit("没有可用于 iPhone 16 Pro 的运行时。请在 Xcode → Settings → Components 安装支持此机型的 iOS 模拟器，例如 iOS 26.5。")
_, _, runtime, udid = max(choices)
print(runtime + "|" + udid)
' "$name" "$kind")"
IFS='|' read -r runtime udid <<< "$choice"
if [[ -z "$udid" ]]; then
    echo "正在创建 $name…"
    udid="$(xcrun simctl create "$name" "$kind" "$runtime")"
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
