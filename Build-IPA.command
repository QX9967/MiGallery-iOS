#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo '找不到 iOS SDK。请先完成 Xcode 安装并打开一次，按提示安装 iOS 开发组件。'
    exit 1
fi
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/Shiguang.XXXXXXXX")"
xcodebuild -project Shiguang.xcodeproj -target Shiguang -configuration Release -sdk iphoneos \
    SYMROOT="$build_dir/products" OBJROOT="$build_dir/objects" CONFIGURATION_BUILD_DIR="$build_dir/out" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
app="$build_dir/out/Shiguang.app"
test -x "$app/Shiguang"
/usr/libexec/PlistBuddy -c 'Print :NSPhotoLibraryUsageDescription' "$app/Info.plist"
mkdir -p "$build_dir/Payload"
ditto "$app" "$build_dir/Payload/Shiguang.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist")"
mkdir -p "$PWD/IPA"
dest="$PWD/IPA/MiGallery-iOS-$version-unsigned.ipa"
(cd "$build_dir" && /usr/bin/zip -qry package.ipa Payload)
unzip -tq "$build_dir/package.ipa"
mv -f "$build_dir/package.ipa" "$dest"
echo "已生成未签名文件 $dest"
echo '请使用匹配的证书和描述文件签名后再安装。'
