# B69 Mac 构建与验收

0.9.41 / Build 69。最低部署目标 iOS 17。建议使用当前完整 Xcode（支持 iOS 18 或更新 SDK）；iOS 18 的场景镜像线索在旧系统回退为不可用。未变更原 SwiftUI App 启动和 CoreBluetooth 恢复入口。

快速无签名构建：`bash Tools/build_iphoneos.sh`。

完整门禁：`bash Tools/verify_macos_release.sh`。包括 Python、Node、SwiftPM、数据往返、iPhoneOS 和模拟器构建以及 UIKit UI 测试。产物 `NineBotTrace-0.9.41-B69-unsigned.ipa`，需要个人签名安装。当前 Linux 环境没有 Apple SDK，未运行此 Mac 门禁。
