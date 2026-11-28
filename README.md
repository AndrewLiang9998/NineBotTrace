<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" alt="NineBotTrace App 图标" width="112" height="112" />
</p>

<h1 align="center">NineBotTrace · 车把与仪表通信诊断</h1>

**NoRoot v0.9.37 / Build 65 — 2026-11-28 实车验证基线**

NineBotTrace 是面向九号电动车（Segway-Ninebot）车把输入、蓝牙通信及仪表投屏研究的原生 iPhone 诊断工具。它用于在本人授权的车辆上记录可公开观察的输入事件、保存诊断原件、对齐操作时间与系统蓝牙日志，为 NineBotPlay 等独立投屏/车把控制研究提供可复核的证据。它不是九号官方 App，不是 CarPlay 播放器，也不直接控制车辆。

本仓库 main 保留实际完成五键采集的 B65 源码，而不是尚未实车验收的后续返回键实验版本。最低 iOS 17；普通签名安装，无需 Root、越狱或私有 entitlement。

## 实车结果（2026-11-28，B65）

测试车：MMAX 系列，5 英寸仪表。采集报告 `captureBuild=0.9.37-B65`。在车把逐键对照和系统诊断日志回放中，五个物理键的经典蓝牙 HID Consumer Control 输入得到了相互印证。

| 物理按键 | 经典 HID 按下报告（HEX） | iOS 公开事件 | 状态 |
|---|---|---|---|
| 上 | `A1 01 20` | 音量增加 | 实车已观察 |
| 下 | `A1 01 10` | 音量降低 | 实车已观察 |
| 左 | `A1 01 08` | 上一曲 | 实车已观察 |
| 右 | `A1 01 04` | 下一曲 | 实车已观察 |
| 确认 | `A1 01 01` | 播放/暂停切换 | 实车已观察 |
| 返回 | `A1 01 80`（描述符推导） | AC Back（Consumer Page 0x0C, Usage 0x0224） | **尚未实车抓到** |
| 松开 | `A1 01 00` | HID 释放报告 | 已在上述五键中观察 |

- 手机引导报告显示：在有效的对应测试组，上/下各三次音量变化，左/右/确认各三次媒体回调；两组返回各三次，没有对应公开回调。音量变化和媒体回调本身并非全局 HID 原件，音量也可能受其他来源影响。
- 同次 sysdiagnose 两份 PacketLogger：170 条有独立通道上下文的 HID 报告、26 条日志轮转续接候选，合计 196 条与系统 HID 统计吻合（98 条非零按下、98 条释放）。轮转候选不得与独立确认报文混为一谈。实际 HID Report Descriptor 声明 AC Back；本轮未观察到 `0x80` 置位报告。
- 另一次 GATT 专项成功订阅三项通知特征值，但全程零通知，不能据此确认 GATT 按键协议。本轮也未验证投屏时的返回键发送条件、全车型兼容或仪表独立启动。
- 此处仅发布脱敏研究结论，不提交个人实车诊断原件、手机标识、车辆地址、凭据或私有日志。原始资料由车主本地保管。

## 项目能力

| 模块 | 作用 |
|---|---|
| 一键采集与逐键引导 | 记录静置、操作、结束三个阶段；三次独立时间窗、完成/取消状态、车型/仪表及用户观察标记 |
| 蓝牙广播观察 | 使用 CoreBluetooth 观察公开 BLE 广播与服务线索；车把专项在操作阶段暂停 BLE 扫描以降低干扰 |
| GATT 直连诊断 | 用户主动选择本人设备、发现服务及允许订阅的特征值，接收 Notification/Indication 的实际原始字节、UUID/实例及时间戳；不发送车辆应用层控制指令 |
| 标准输入 | 系统交付给本 App 的键盘、游戏手柄、鼠标按键、辅助键及滚轮；记录匿名来源、按下/松开与监听覆盖 |
| 媒体与音量 | 10 类公开媒体遥控命令、有限本地测试音、音量及音频路由观察；需系统实际授予命令和用户主动启动测试 |
| 投屏诊断 | 记录用户可见的出画情况、网络与生命周期线索；高级单端点检查需用户确认，不代表独立启动协议完成 |
| 原件保留与导出 | 本地保留 JSON/JSONL、GATT SHA-256 校验文件、导入的日志原件及导出清单，支持分享与离线分析；记录遗漏、中断及保存失败 |
| 系统蓝牙日志离线分析 | 从受支持的 PKLG/TAR/GZIP/ZIP 文件解析 HCI、ACL/L2CAP、ATT、经典 HID/AVCTP/AVRCP 等已支持的结构；未知通道、轮转和不完整记录明确标记 |
| 桌面证据关联 | 将引导时间窗、媒体/标准输入、GATT、PKLG 信息对照，保留原件和校验状态；时间偏移仍须独立核验，候选关联不自动等于物理键映射 |

## 手机使用（停车操作）

1. 停车通电，保持本人车辆正常蓝牙连接。打开 B65，确认首页显示 0.9.37 / B65。
2. 开启车把专项，点击首页蓝色圆圈开始采集。等待准备提示，在逐键引导中选择车把按键，每次绿色提示时按一下并松开，三次结束后确认。手工标记不计作实际回调。
3. 音量键可先不播放测试音；左、右、确认按键按需手动开启短音频媒体测试，再分别重复三次。不要让测试音到期或在一组测试中切换监听路径。
4. 结束采集，导出完整报告。必要时按 Apple 的蓝牙日志说明取得同轮 sysdiagnose / PacketLogger，另存原件，交由桌面工具对齐分析。
5. 只在需要补充研究时使用高级 GATT 直连或网络检查。直连可能影响官方 App 的连接，独立测试并结束后确认原车辆功能正常。

返回键专项的下一步是对比仪表主页、音乐页、二级菜单与实际导航出画状态，先后用已知键对照，检查设备是否真的发送 AC Back；如果底层报告没有返回位，继续增加 App 内回调无法保证解决。后续实验版本不属于本实车验证基线。

详细操作：[手机采集与 Mac 分析](MMAX2_手机采集与Mac分析.md) · [B65 原始开发说明](Verification/B65-original-README.md) · [历史验收报告](Verification/验收报告.md)。

## 桌面分析

```sh
python3 Tools/verify_export_manifest.py <导出目录>
python3 Tools/align_pklg_timeline.py --report diagnostic-summary.json --pklg selected.pklg
python3 Tools/analyze_gatt_observation.py ninebot-gatt-session.jsonl
python3 Tools/desktop_diagnostics_companion.py --help
```

GATT JSONL 和对应 `.sha256.json` 同时保留，缺失或损坏校验件不得视作已完整验证。注意系统日志可能省略载荷，日志轮转、缓存、时钟偏移和不同设备都可能影响判断。原件与报告的 SHA-256 只能验证文件字节一致性，并不保证无线通信无遗漏。

## 源码结构

- `App/`：SwiftUI、采集协调、GATT、媒体、输入、导出和本地资源。
- `Core/`、`ArchiveReader/`：采集模型、证据约束、日志及归档解析、存储。
- `Tools/`：桌面分析、构建与验证脚本、Python 回归。
- `Tests/`、`UITests/`：Swift Core 与界面回归。
- `Verification/`：历史验证记录；`SOURCE_SHA256SUMS.txt` 为当前源码快照清单。

## 构建与发布

本次仅同步源码与文档，不触发 GitHub Actions、不生成 IPA。B65 的 App、Core、工具脚本及资源保持原始版本，历史构建配置也按原样保留。需要编译时再独立检查 Xcode、签名、runner 与版本校验配置；历史工作流/完整 Mac 校验中有旧 Build 63 的版本检查，不将其宣称为已修复或已通过。

Mac 快速无签名构建入口：`bash Tools/build_iphoneos.sh`。完整验收入口：`bash Tools/verify_macos_release.sh`。实际签名安装和本次远端构建均未执行。相关历史本地验证以包内报告为准，不代表本次重新测试。

## 范围、隐私与限制

工具使用公开 iOS 接口和用户主动提供的系统日志，不能跨 App 实时截获全局蓝牙 HCI，也不会绕过配对/认证、提取保护密钥、写入车辆业务指令、改配置或代替官方仪表启动。仅在本人授权设备、停车状态下用于诊断。原始日志默认本机保留，不自动上传；分享由用户主动确认。仓库保持现有私有权限。

官方参考：[Apple CoreBluetooth](https://developer.apple.com/documentation/corebluetooth) · [GameController](https://developer.apple.com/documentation/gamecontroller) · [Apple 诊断日志](https://developer.apple.com/feedback-assistant/profiles-and-logs/) · [USB HID Usage Tables](https://usb.org/document-library/hid-usage-tables-15)。
