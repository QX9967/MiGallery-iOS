# MiGallery-iOS

一款仿小米相册的非官方 iOS 应用，使用 SwiftUI 和 PhotoKit 开发，支持 iOS 17 及以上版本的 iPhone。

**需要自行签名安装。** 用 Xcode 打开 `Shiguang.xcodeproj`，选择自己的开发团队签名运行。也可以在 Mac 上运行 `zsh Build-IPA.command` 生成未签名 IPA，再用自己的证书和匹配的描述文件签名。

支持时间线浏览、影集、视频预览、滑动筛图和批量整理。左滑归类，右滑保留，上滑标记待删除。复核并确认删除后会修改系统图库，开启 iCloud 照片时删除会同步到其他设备。

详见[使用和打包说明](使用说明.md)。建议先用测试照片试用。
