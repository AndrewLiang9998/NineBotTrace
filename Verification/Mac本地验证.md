# B49 的 Mac 本地验证

这条命令在 Mac 上执行 Apple SDK 编译和模拟器 UI 测试，保存可检查的日志及测试结果。它无需 Apple 开发者账号、签名证书或 provisioning profile。

**本文件和脚本不是已经通过 Apple 验证的证明。** 只有在实际 Mac 上运行后，输出目录中的 `verification.json` 显示 `"passed": true`，才表示本次构建和模拟器检查全部成功。Linux 上的 Swift/C 测试不能代替这一关。

## 准备环境

- 安装完整 Xcode，包含 iPhoneOS 27 和 iOS Simulator 27 SDK。
- 在 Xcode 的 Components / Platforms 设置中安装与模拟器 SDK **主、次版本相同**的 iOS 27 runtime，并在 Devices and Simulators 中创建至少一个可用 iPhone 模拟器。脚本只读取它的设备类型和 runtime。
- `python3` 为 3.12 或更新版本。
- 首次安装 Xcode 后先启动一次，完成许可和组件安装。

脚本遵循当前 release workflow 的 iOS 27 门槛；不会把较旧 SDK 的成功结果标记为这次发布验收通过。它使用已选择的 Xcode，或本次命令给出的 `DEVELOPER_DIR`，不会修改系统的 Xcode 选择。

## 运行一条命令

在项目目录中执行：

```bash
bash Tools/verify_macos_release.sh
```

如果电脑安装了多个 Xcode，可以只为本次运行指定路径：

```bash
DEVELOPER_DIR=/Applications/Xcode_27.2.app/Contents/Developer bash Tools/verify_macos_release.sh
```

也可传入一个**尚不存在**的输出目录：

```bash
bash Tools/verify_macos_release.sh "$PWD/build/my-b49-check"
```

未指定目录时，结果写入 `build/macos-b49-日期时间-进程号/`。每次运行独立保存，不覆盖旧结果。请保持 Mac 唤醒并等待测试结束；无需连接手机或车辆。

## 执行哪些检查

| 阶段 | 通过条件 |
|---|---|
| 环境与模拟器 | 完整 Xcode、两个 27 SDK、匹配的可用 iPhone runtime |
| Python | 范围检查及 `Tools/test_*.py` 全部成功 |
| Swift 核心 | 在独立构建目录执行 `swift test`，包含实际存储、摘要、归档解析和预算用例 |
| Swift → Python | 以仅对 `swift test` 生效的 `NBT_FIXTURE_DIRECTORY` 导出合成报告，再运行 `verify_b49_roundtrip.py`，比较字段及原件 manifest |
| iPhoneOS | Release arm64 无签名编译成功；产物版本为 0.9.21 / 49、平台为 iPhoneOS、图标存在且未嵌入扩展 |
| 模拟器 | Debug 编译成功；在新建的独立 iPhone 模拟器上运行 shared scheme 的全部 UI tests |
| 打包 | 成功生成未签名 IPA，通过 ZIP 完整性校验并生成 SHA-256 |

脚本为 UI 测试创建专用临时模拟器，结束或中断后尝试关闭并删除它。它不会清空已有模拟器，也不会操作真实手机。若清理失败，本次命令返回失败，并在终端及 `simulator-cleanup.log` 留下临时设备编号。

## 如何看结果

任何步骤失败，命令立即返回非零状态；已有日志保留。`verification.json` 记录是否通过、退出码及最后阶段。只出现 `BUILD SUCCEEDED` 或只生成了 `.app`，不代表整条验证通过。

优先查看这些结果：

- `01-preflight.log`：实际 Xcode / SDK / Python 版本。
- `05-swift-core.log` 与 `06-swift-python-roundtrip.log`：核心测试和真实导出字段往返。
- `07-iphoneos-build.log`、`09-simulator-build.log`：Apple SDK 编译诊断。
- `12-guided-ui-tests.log` 和 `GuidedTests.xcresult`：UI 测试；后者可用 Xcode 打开查看失败截图和断言。
- `NineBotTrace-0.9.21-B49-unsigned.ipa` 与 `ipa-sha256.txt`：全部构建及测试成功后生成的未签名产物。

若脚本在环境检查阶段失败，先根据日志补齐 Xcode、Python 或模拟器 runtime，再换一个新输出目录重跑。若是源码编译或测试失败，应保留整个输出目录以便排查。

## 通过结果的范围

这条验证覆盖 Apple 类型检查、链接、资源装配、核心回归、报告跨语言保真和模拟界面流程。UI 测试使用合成会话，没有真实车辆射频流量。未签名 IPA 仍需用户自己的签名方式才能安装到 iPhone。

实际手机能否收到某个车把按键、切到九号 App 后系统是否交付输入、系统日志是否包含本次操作及其真实时间关系，仍需要真机采集验证。模拟器通过不能证明这些数据已经抓到。
