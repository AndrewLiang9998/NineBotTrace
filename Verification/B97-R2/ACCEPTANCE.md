# B97-R2 构建入口与隔离兼容复查

基线：NineBotTrace-B97-CompileFix.zip（v0.9.69 / Build 97）。B97-R2 是源码候选修订，沿用原 Build 与 Bundle ID，未宣称发布新的已编译安装包。未取得用户此次失败的真实 Xcode 日志，不能确认唯一根因。

## 确认的构建入口缺陷与整改

- 原 --device 只构建 Debug，实际 IPA 使用 Release；现在 --device 覆盖两种配置，--release 单独检查 Release。
- 源码使用 Swift 6 编译器支持的 @preconcurrency conformance；统一预检为完整 Xcode 16+、Swift 6+ 编译器、iPhoneOS SDK 18+，保持 Swift 5 语言模式、iOS 17 部署目标。不能将工具链最低要求视为实际原生兼容验收。
- 原发布 CI 要等待 Nordic/Bumble 及其他测试；增加无依赖的 iPhoneOS unsigned candidate 工作，原完整发布验证仍保留。候选产物不等于通过完整发布验收。
- 原生构建单独保留工具链、完整输出、第一条错误、退出码、独立 DerivedData 与 xcresult，并将纯文本诊断打包。不会上传任何日志；日志可能有本机路径，请审阅后分享。
- 在四个界面源码文件的路由 destination/相关视图上明确 MainActor 隔离，属于预防性兼容修订，未证明为本次失败原因。
- 重新生成源文件哈希，并以 Python ZIP 生成 UTF-8 文件名标记，修复原包部分中文文档路径在部分解压器中的识别问题。

## 实际验证

- 修订前 B97: 414 项 Python 主回归、97 项 MultiEndpoint、9 项 Web 模拟 DOM、44 项控制器替身场景通过。
- 修订后：420 项 Python 回归通过（包含 6 项新增模拟 Xcode CLI 编排测试）；首次测试因改动后的源码哈希尚未更新而失败，更新清单后重跑通过，保留原日志。
- 修订后：46 个 App Swift 成员语法解析、397 个顶层类型无冲突；共享模块小规模实际 Swift Debug/Release 优化模式验证、工程引用、范围约束、完整 Swift 源码语法解析及 shell 语法检查通过。
- 核心、C ArchiveReader、Live Activity、App Info.plist、Xcode 工程、BLE 传输及车速控制器与原包逐文件哈希相同。四个 UI 文件仅增加隔离标注。
- 原生检查在 Linux 预检以 2 退出，未进行任何 Apple SDK 构建。六项新测试使用假 Xcode CLI，不等于 Apple 编译结果。没有本次实际错误日志，不能承诺已解决实际编译失败。没有修改 GitHub 仓库。

## 获取真实失败日志

完整解压，在 Mac 终端进入源码根目录：

```sh
bash Native-Compile-Check.command --release
```

程序会打印诊断 ZIP 路径，位于 `build/native-compile-*/CompileDiagnostics.zip`。此检查关闭签名，仅编译，避免签名或模拟器测试掩盖真正编译错误。若失败，审阅后提供此 ZIP（或完整 first-errors.log）。若成功但原流程失败，提供原失败步骤的日志。若是 GitHub Actions，请提供失败 run URL（含 run ID）。
