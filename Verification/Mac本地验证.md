# B72 构建、安装与 Apple 验证

版本 0.9.44 / Build 72，最低 iOS 17。源码交付没有已签名 IPA。

## 安装到自己的 iPhone

1. 在 Mac 解压 ZIP，打开 NineBotTrace.xcodeproj（不是 Swift Package），使用支持该手机系统版本的完整 Xcode。
2. 选择主 App target → Signing & Capabilities → Automatically manage signing → 自己的开发 Team。默认 Bundle ID 为 com.ninebottrace.diagnostics。
3. 原安装优先使用同 Team／ID 更新。提前导出旧记录；不要以删除 App 作为更新步骤。
4. 如需改 ID，修改项目级 Debug／Release 的 NBT_BUNDLE_ID，各 target 保持引用该变量。不同 ID／Team 不保证继续访问原沙盒。
5. 数据线连接手机并信任电脑，选择实际 iPhone 和 NineBotTrace scheme，点击 Run。设备要求开发者模式／开发者信任时按系统提示操作。
6. 允许实际使用到的蓝牙等权限，按真机验收表检查。

## 构建命令

~~~sh
# 快速 Apple SDK 构建，生成未签名 IPA
bash Tools/build_iphoneos.sh

# 完整门禁
bash Tools/verify_macos_release.sh
~~~

完整门禁需要 macOS、完整 Xcode、Python 3.12+、Node.js 18+、iPhoneOS／Simulator SDK >= 17，以及匹配 SDK 主次版本的可用 iPhone 模拟器运行时。脚本创建自己的临时模拟器，不清空用户已有模拟器。它执行工程／范围／Python／网页／Core／互操作、Apple 构建、模拟器 UI 和产物检查。

脚本产物的 IPA 未签名，不能作为直接安装包。通过编译和模拟器也不能证明车把实际事件的分发。

若 xcode-select 指向 Command Line Tools，请切换到完整 Xcode，或指定实际安装的 DEVELOPER_DIR。不要把不存在的 Xcode 路径直接复制执行。新版系统需使用支持该设备的 Xcode。

## Linux／通用验证

~~~sh
# Swift 6.2+，完整 Core；Linux 固定依赖 swift-crypto 3.12.5
bash Tools/run_linux_core_tests.sh

# 无 Crypto 的快速子集，明确不是完整 Core
bash Tools/run_offline_core_tests.sh

python3 -m unittest discover -s Tools -p 'test_*.py'
node Tools/test_return_web.js
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
~~~

离线子集排除 LocalCaptureStore.swift、EvidenceCatalog.swift、EvidenceBundle.swift 和四个相关测试文件。缺少依赖时不能把子集结果标成完整测试。Apple 目标使用系统 CryptoKit；Linux 的固定开源依赖不进入 iPhone App 的打包结构。

本次交付的实际验证见 验收报告.md。当前执行环境为 Linux，没有运行 Apple SDK 类型检查、Xcode 构建、模拟器界面或签名安装。

官方安装参考：
https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device
