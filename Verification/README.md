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

## GitHub 原生编译与最小修订

- 精简基线提交 `716f636b8412eeaaf5cd28fea7734abb9310a980` 的 [实际 Actions 编译](https://github.com/AndrewLiang9998/NineBotTrace/actions/runs/46606086828) 在 iPhoneOS / Simulator Debug 和 Release 四种配置中，均出现 `App/SpeedVehicleProtocol.swift:505:9` 类型检查超时；原生 IPA 构建未通过。Linux 与 macOS 桌面检查通过，Windows 桌面检查仍有文件身份/换行符兼容性问题，不能标记全部平台通过。
- 在上述精简基线之后，仅将 `NinebotWakeCredentialRecord.isValid` 的复合可选值表达式改为显式分支，未改变合法长度、空值、确认状态的校验规则。实际 Swift 穷举对照 8,712 组通过；控制器替身 44/44、加密检查 61/61、分片位置 312/312 重新通过。上一节的受保护文件字节一致性指精简基线；此修订只改变该 Swift 文件，其他 App/Core/工程及测试不变。
- 此修订仍需对应的新 GitHub Actions 原生构建结果；不以宿主回归代替 Apple SDK 编译或实车结果。

## 第二次原生编译定位

提交 `2a6385279f6a45da327cd657153ddc51e5b76470` 的 [Actions 46606889053](https://github.com/AndrewLiang9998/NineBotTrace/actions/runs/46606889053) 四种 iOS 配置均报 `UnifiedCaptureView.swift:401:63` 类型检查超时，原凭据校验错误不再出现；portable-swift、macOS/Linux 桌面任务通过。此修订将 OneButtonWizardView 的布局、展示与生命周期分为独立 opaque view 表达式，并将骑行退出/前后台保存条件移入普通方法。事件与保存顺序不变，BLE/遥测核心不变。Apple SDK 是否通过以新提交的 Actions 结果为准。

## 真实 Apple SDK 验收及桌面兼容修订

- 提交 `05eeebf883ebefe896feb6d1a2134a3dacab114d` 的 [Actions 46609882204](https://github.com/AndrewLiang9998/NineBotTrace/actions/runs/46609882204)：iPhoneOS 与 Simulator Debug/Release 四种原生构建全部通过，独立 iPhoneOS Release 构建、IPA ZIP 检查及上传通过。产物为未签名 IPA，尚非实车验证。portable-swift 通过。桌面测试当时仍因旧静态定位器及 Windows 文件 API 不兼容失败，不能把该次 workflow 整体标为通过。
- 后续桌面修订统一文件路径与打开句柄的 Windows FileIdInfo / BasicInfo / StandardInfo 读取，保留完整 128 位文件 ID、卷 ID、大小及修改时间、变更时间比较；拒绝 reparse point，目录读取采用受保护句柄；POSIX 保留原有 lstat/fstat 与 dir_fd 路径。校验清单中的字节不得被 Git 自动转换换行符。Windows 测试结束后显式释放 C 动态库句柄。旧 UI 静态测试改为检查新的实际布局入口，不减少原有断言。
- 本地 Linux 复验：主项目 426 项中 425 通过、1 项 Windows 专属测试跳过，MultiEndpoint 92/92，Web 9/9；工程与范围检查通过。Windows 专属行为以随后实际 CI 为准。此次后续修订不改任何 App/Core/LiveActivity/Xcode 工程或资源。
