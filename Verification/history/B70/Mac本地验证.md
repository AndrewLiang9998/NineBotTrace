# B70 构建与安装说明

版本 0.9.42 / Build 70。普通 iPhone，iOS 17 或以上，不需要越狱。

## 最简单的安装流程

1. 在 Mac 解压 ZIP，打开 `NineBotTrace.xcodeproj`（不是 Swift Package）。使用支持手机系统版本的完整 Xcode。
2. 选择 NineBotTrace 主 App target → Signing & Capabilities → Automatically manage signing → 选择自己的 Apple 开发 Team。原 Bundle ID 为 `com.ninebottrace.diagnostics`。同 Team 同 ID 的升级优先保留现有安装；操作前先导出旧记录。如 ID 被其他团队占用，需改项目级 Debug/Release 的 `NBT_BUNDLE_ID`，不要单独改 target 的变量引用。不同 ID / Team 可能无法访问旧 App 的沙盒数据。
3. 数据线连接手机并按提示信任电脑。在 Xcode 顶部选择实际 iPhone 和 NineBotTrace scheme，点击 Run。若手机要求开发者模式或信任开发者，按系统提示处理；不能靠未签名 IPA 绕过签名。
4. 手机首次运行时允许蓝牙权限。检查首页、历史记录及返回键引导；按《真机验收.md》测试。

## 先做构建验证（不等于安装）

- 快速：`bash Tools/build_iphoneos.sh`（完整 Xcode，Python 3.9+）。产物为未签名 IPA。
- 完整：`bash Tools/verify_macos_release.sh`（Python 3.12+、Node.js 18+、iPhoneOS 与模拟器 SDK >= 17、对应的 iPhone 模拟器运行时）。执行 Core、Swift/Python 互操作、Apple SDK 构建、模拟器 UI、产物及 IPA 校验。脚本不需要签名账户，不会验证手机安装。
- 如果 `xcode-select -p` 指向 Command Line Tools，先切换到完整 Xcode 或设置 `DEVELOPER_DIR`。如果设备版本不受当前 Xcode 支持，安装支持该设备的 Xcode/设备支持组件。
- Linux 离线补充检查：`bash Tools/run_offline_core_tests.sh`，排除依赖 Crypto 的 LocalCaptureStore.swift 和三个相关测试文件；不是完整 SwiftPM 或 Apple SDK 测试。

参考 Apple 官方文档：https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device ；https://developer.apple.com/library/archive/technotes/tn2319/_index.html
