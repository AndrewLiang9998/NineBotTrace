# Current B108 candidate

See [B108 acceptance](B108/ACCEPTANCE.md) for the current interaction-motion candidate. [B107 acceptance](B107/ACCEPTANCE.md) documents inherited automatic task UX and evidence boundaries. [B105 acceptance](B105/ACCEPTANCE.md) documents inherited homepage and archive recovery changes. [B104 acceptance](B104/ACCEPTANCE.md) documents inherited discovery and isolation. [B103 acceptance](B103/ACCEPTANCE.md) describes the inherited setup recovery. Historical reports below are retained as evidence, not current acceptance.

# 历史 B101 Authorization Recovery · 构建与验证

> B101（v0.9.73 / Build 101）：如果本机只有未收到车辆确认的待定授权，两条 AUTH 链路仍未确认，则优先提示「下一步 · 重新授权」，也可重试当前记录。必须停车并由车主明确确认，不自动清除或重写任何凭据；重新授权可能影响其他 App 的车辆绑定。


历史源码修订 B101，v0.9.73 / Build 101，详见 [B101 验收](B101/ACCEPTANCE.md)。保留 B100 记录管理，详见 [B100 验收](B100/ACCEPTANCE.md)；以下为继承的 B99 连接基线。基线为 B98 与本轮用户上传的 NineBotPlay B146 完整源码。直接复用 B146 的认证候选管理、帧与加密核心；保留 Trace 独立采集、身份索引、只读遥测和明确授权确认。详见 [B99 源码复用及验收](B99/ACCEPTANCE.md)。以下历史记录不代表当前原生编译通过。

## 历史 R2 精简验证（实际执行）

- B97-R2 原始树：666 个文件；本精简树：250 个文件（含两份校验清单）。移出 418 个文件，另归档一份被编辑的 R9 离线测试原件；其中 5 项仅针对已退休补丁工具的测试退出当前套件。
- `App/`、`Core/`、`ArchiveReader/`、`LiveActivity/`、`NineBotTrace.xcodeproj/`、`Tests/`、`UITests/` 与基线逐路径、逐字节 SHA-256 一致；Bundle ID、Keychain、BLE、数据 Schema 与 UI 代码保持原样。
- Xcode 工程引用：App 47 个源文件、5 项资源；Live Activity 2 个源文件；UI Test 1 个源文件。所有目标检查通过。
- 主项目 Python 420/420；MultiEndpoint 92/92；Web 模拟 DOM 9/9；控制器替身 44/44；独立加密报文 61 项及通知分片位置 312 项通过。Swift 语法解析、同模块 Debug/Release 优化模式检查、Shell 语法与源码范围检查通过。
- `Verification/NordicMock/` 为当前实际 CI 使用的测试源，不是历史日志；第三方来源、许可及旧数据解码器保留。B97-R2 原始安装包资源未删除，本次不承诺已编译 IPA 体积缩小。
- 当前 Linux 环境无 Xcode，未进行 Apple SDK 原生编译、iPhone UI 或实车验证。历史证据不能代替当前编译结果。

## 历史 R2 GitHub 原生编译与最小修订

- 精简基线提交 `716f636b8412eeaaf5cd28fea7734abb9310a980` 的 [实际 Actions 编译](https://github.com/AndrewLiang9998/NineBotTrace/actions/runs/46606086828) 在 iPhoneOS / Simulator Debug 和 Release 四种配置中，均出现 `App/SpeedVehicleProtocol.swift:505:9` 类型检查超时；原生 IPA 构建未通过。Linux 与 macOS 桌面检查通过，Windows 桌面检查仍有文件身份/换行符兼容性问题，不能标记全部平台通过。
- 在上述精简基线之后，仅将 `NinebotWakeCredentialRecord.isValid` 的复合可选值表达式改为显式分支，未改变合法长度、空值、确认状态的校验规则。实际 Swift 穷举对照 8,712 组通过；控制器替身 44/44、加密检查 61/61、分片位置 312/312 重新通过。上一节的受保护文件字节一致性指精简基线；此修订只改变该 Swift 文件，其他 App/Core/工程及测试不变。
- 此修订仍需对应的新 GitHub Actions 原生构建结果；不以宿主回归代替 Apple SDK 编译或实车结果。

## 第二次原生编译定位

提交 `2a6385279f6a45da327cd657153ddc51e5b76470` 的 [Actions 46606889053](https://github.com/AndrewLiang9998/NineBotTrace/actions/runs/46606889053) 四种 iOS 配置均报 `UnifiedCaptureView.swift:401:63` 类型检查超时，原凭据校验错误不再出现；portable-swift、macOS/Linux 桌面任务通过。此修订将 OneButtonWizardView 的布局、展示与生命周期分为独立 opaque view 表达式，并将骑行退出/前后台保存条件移入普通方法。事件与保存顺序不变，BLE/遥测核心不变。Apple SDK 是否通过以新提交的 Actions 结果为准。

## 真实 Apple SDK 验收及桌面兼容修订

- 提交 `05eeebf883ebefe896feb6d1a2134a3dacab114d` 的 [Actions 46609882204](https://github.com/AndrewLiang9998/NineBotTrace/actions/runs/46609882204)：iPhoneOS 与 Simulator Debug/Release 四种原生构建全部通过，独立 iPhoneOS Release 构建、IPA ZIP 检查及上传通过。产物为未签名 IPA，尚非实车验证。portable-swift 通过。桌面测试当时仍因旧静态定位器及 Windows 文件 API 不兼容失败，不能把该次 workflow 整体标为通过。
- 后续桌面修订统一文件路径与打开句柄的 Windows FileIdInfo / BasicInfo / StandardInfo 读取，保留完整 128 位文件 ID、卷 ID、大小及修改时间、变更时间比较；拒绝 reparse point，目录读取采用受保护句柄；POSIX 保留原有 lstat/fstat 与 dir_fd 路径。校验清单中的字节不得被 Git 自动转换换行符。Windows 测试结束后显式释放 C 动态库句柄。旧 UI 静态测试改为检查新的实际布局入口，不减少原有断言。
- 本地 Linux 复验：主项目 426 项中 425 通过、1 项 Windows 专属测试跳过，MultiEndpoint 92/92，Web 9/9；工程与范围检查通过。Windows 专属行为以随后实际 CI 为准。此次后续修订不改任何 App/Core/LiveActivity/Xcode 工程或资源。

## B97-R3 SpeedPrecision candidate

Based on `436124cda3c0c7bb34f0190367abfeece8a2d1fc`. R2 native App builds, IPA packaging, portable Swift and three desktop jobs passed in Actions run 46611007643; the final Apple verification job failed due to `SDKB49Tests.hash` conflicting with NSObject.hash. R3 renames the fixture digest and adds precision gates. Run `python3 -m unittest discover -s Tools -p 'test_speed_precision.py'`, `Tools/stress_b95_speed_analysis.py` and `Tools/stress_speed_precision.py` (each case separately; latter with `--expect-fixed`), and `bash Tools/run_b95_evidence.sh` on Linux with the test-only SHA adapter. R3 requires a new native build and physical validation; synthetic fixtures do not measure scooter accuracy. Detailed logs stay outside the working tree.

## B97-R4 SpeedEvidence & GuidedUX

New fault tests: `python3 Tools/stress_speed_precision_r4.py CASE --count 10000 --expect-fixed` (ten cases; run with `--help` to list them). Baseline R3 failed all ten new assertions; R4 passed all ten. Small fixtures run in the normal Python suite. The archived B96/R4 browser demo is generated from R4 guidance, not a native rendering. Run `python3 Tools/verify_b96_ui.py --output build/ui-r4` with Chromium/Playwright. Historical B96 filenames are retained for regression only. The B108 current demo is Documentation/preview/index.html; run `python3 Tools/verify_b107_ui.py` and `python3 Tools/verify_b108_motion.py`. Logs are stored outside the working tree. Live GPS/motion status is based on recorder admission and observed unique sample times; durable storage is separately verified. No new vehicle writes, authorization rules or data format. Current tests cover host evidence behavior; Apple build, signed install and physical speed validation are separate.
