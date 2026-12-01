# B97-R2 Slim · 当前构建与验证

当前版本 v0.9.69 / Build 97。原生 Apple SDK 构建及 MMAX2 实车仍待确认。详见 [B97-R2 构建入口验收](B97-R2/ACCEPTANCE.md)。历史输出移至独立归档，不作为本轮通过的证据。

当前验证：`python3 Tools/verify_xcode_project.py`、`python3 Tools/verify_scope.py`、主项目 Python 回归、MultiEndpoint 回归、Web 测试、生产控制器替身检查、`Tools/run_b95_evidence.sh`、独立 Apple SDK 构建。NordicMock 仍是 CI 使用的独立测试包。

## 本轮精简验证（实际执行）

- B97-R2 原始树：666 个文件；本精简树：250 个文件（含两份校验清单）。移出 418 个文件，另归档一份被编辑的 R9 离线测试原件；其中 5 项仅针对已退休补丁工具的测试退出当前套件。
- `App/`、`Core/`、`ArchiveReader/`、`LiveActivity/`、`NineBotTrace.xcodeproj/`、`Tests/`、`UITests/` 与基线逐路径、逐字节 SHA-256 一致；Bundle ID、Keychain、BLE、数据 Schema 与 UI 代码保持原样。
- Xcode 工程引用：App 47 个源文件、5 项资源；Live Activity 2 个源文件；UI Test 1 个源文件。所有目标检查通过。
- 主项目 Python 420/420；MultiEndpoint 92/92；Web 模拟 DOM 9/9；控制器替身 44/44；独立加密报文 61 项及通知分片位置 312 项通过。Swift 语法解析、同模块 Debug/Release 优化模式检查、Shell 语法与源码范围检查通过。
- `Verification/NordicMock/` 为当前实际 CI 使用的测试源，不是历史日志；第三方来源、许可及旧数据解码器保留。B97-R2 原始安装包资源未删除，本次不承诺已编译 IPA 体积缩小。
- 当前 Linux 环境无 Xcode，未进行 Apple SDK 原生编译、iPhone UI 或实车验证。历史证据不能代替当前编译结果。
