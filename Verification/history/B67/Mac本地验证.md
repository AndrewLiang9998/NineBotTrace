# B67：Mac 构建与验收

版本：0.9.39 / Build 67。工程：NineBotTrace-NoRoot-B67-ReturnLab。

快速 iPhoneOS arm64 无签名构建：

```bash
bash Tools/build_iphoneos.sh
```

完整验收：

```bash
bash Tools/verify_macos_release.sh
```

完整验收需要 macOS、完整 Xcode、Python 3.12+、Node.js 18+，以及 SDK 主次版本匹配的可用 iPhone 模拟器。iPhoneOS / iOS Simulator SDK 均需至少 17。可用 DEVELOPER_DIR 选择 Xcode；版本检查以真实选中 SDK 为准。

脚本执行 Python 回归、精确随包网页脚本行为测试、Swift 核心与 Python 往返、iPhoneOS / Simulator 构建和 UIKit UI 测试。仅创建、启动、删除本轮临时模拟器，不擦除用户已有设备。

预期产物名称由 App/Info.plist 动态生成：NineBotTrace-0.9.39-B67-unsigned.ipa。必须检查图标、两份音频、新增 ReturnKeyLab.html、实际版本以及主包不嵌入额外扩展。

本次交付没有在 Apple SDK 上运行上述 gate，因此 ZIP 中没有伪造的 IPA 或模拟器成功记录。编译后用个人 Team 签名安装，按 B67_RETURN_LAB.md 完成实际 iPhone / 车辆验证。
