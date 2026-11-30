<div align="center">
<img src="Documentation/images/00-cover.jpg" width="100%" alt="NineBotTrace 概念封面，非真机截图">

# NineBotTrace · MultiEndpoint R9

**让复杂的车辆诊断，变成简单、可核验的数据采集。**

iOS NoRoot · SwiftUI / UIKit · Mac 联合分析 · R9 Stability

[English](README.en.md) · [功能介绍](Documentation/功能全览.md) · [使用指南](Documentation/图文使用指南.md) · [引用与署名](ATTRIBUTION.md)
</div>

## 项目介绍

NineBotTrace 是面向九号电动车车主、开发者及协议研究人员的非越狱 iPhone 诊断工具。它观察 iOS 公开接口交付的输入、媒体事件、蓝牙广播、GATT 通知和投屏上下文，将独立记录与用户提供的系统日志整合为可核验的证据包，供电脑进一步分析。

当前主分支整合 **v0.9.44 / Build 72 + MultiEndpoint-r9-stability** 的完整源码。无需重复应用旧版补丁。R9 为源码候选版，并非已签名、完成实车验证的 IPA。

## 核心功能

| 板块 | 用途 |
|---|---|
| 一键车把采集 | 公开输入及媒体回调，实时计数、前台覆盖、震动反馈 |
| 返回键及仪表模式对照 | 已知键、返回键、静置与人工仪表反应独立记录 |
| GATT | 服务、特征发现、用户确认通知订阅、原始通知与会话边界 |
| 蓝牙广播 | 所选设备的公开广播字段及时间记录 |
| 综合采集 / 按键与媒体 | 分阶段观察连接、输入、媒体及投屏 |
| 投屏与网络 | 手机可见的状态、人工出画结果、授权单端点连通性对照 |
| 数据中心 | 搜索、筛选、导入、持久 ZIP、SHA-256 校验及重复分享 |
| Mac / Vehicle 离线分析 | PKLG、PCAP、PCAPNG、应用日志和授权外部记录 |

[查看详细功能](Documentation/功能全览.md)

## 快速开始

1. 停车通电、保持本人车辆正常连接，点击蓝色「开始采集」。
2. 先测试确认键或方向键，再测试返回键，观察实际回调、颜色与短震；需要时标记仪表模式及反应。
3. 点击「停止并保存」，进入「记录」，按需导入同轮系统日志。
4. 勾选文件，生成 ZIP 证据包，校验后「存储到文件」或「分享证据包」。

[完整使用及故障处理指南](Documentation/图文使用指南.md)

## 安装

需要 Mac、完整 Xcode、iOS 17+ 设备及自己的有效签名身份。下载 main 源码，打开 NineBotTrace.xcodeproj，选择 NineBotTrace scheme 并配置签名。升级前先备份原始记录，不要直接卸载旧版。

用户自行选择本地构建时可执行：

```bash
bash Tools/build_iphoneos.sh
bash Tools/verify_macos_release.sh
```

本次源码提交不执行编译，不生成 IPA。

## Mac 证据分析

从仓库根目录运行（输出目录须为新目录）：

```bash
python3 MultiEndpoint/tools/audit_bundle.py "/path/to/evidence.zip" --out "/path/to/audit"
python3 MultiEndpoint/tools/audit_bundle.py "/path/to/evidence.zip" --out "/path/to/verify" --verify-only
```

[MultiEndpoint](MultiEndpoint/) 包含离线工具、测试、合成示例及原 R9 补丁包参考。其旧补丁安装说明不适用于已整合的 main 工程。

## 研究证据与安全边界

历史实车日志观察到五类经典 HID 按键报告。A1 01 80 是根据描述符推导的 AC Back 候选，实体返回键尚未确认。哈希一致、GATT 订阅、软件自检或人工标记都不能独立证明物理按键。普通 iOS App 也不等于系统全量抓包器，可使用 [Apple Bluetooth 诊断工具](https://developer.apple.com/bluetooth/) 和 [RVI 网络诊断](https://developer.apple.com/documentation/network/recording-a-packet-trace) 补充。

Root 后台服务、厂商 SDK 和 Vehicle 实时硬件采集尚未接入；本项目不是 CarPlay 接收器，不发送车辆控制指令，不绕过认证。仅在本人拥有或获授权的车辆上停车测试。默认本地保存，由用户主动选择分享；原始日志可能含敏感信息。

原 R9 记录的本地及历史回归为 150/150，原型复跑 108/110（两条超时）。这不是本次提交重新执行的编译或真机验收。[发布状态](Verification/R9-source-publication.md)

## 必须引用与署名

**任何经授权使用本项目的人员必须保留项目名称、维护者、使用版本及源仓库链接；在二次开发、授权再分发、文章、论文、教程、视频及公开研究成果中须明确引用：**

> AndrewLiang9998. *NineBotTrace · MultiEndpoint R9*, v0.9.44 (B72), R9 Stability. https://github.com/AndrewLiang9998/NineBotTrace

修改版须注明来源和修改内容，不得冒充原项目。详见 [ATTRIBUTION.md](ATTRIBUTION.md) 与 [CITATION.cff](CITATION.cff)。引用不等于授权；仓库未另行授予通用开源许可证。

本项目为独立研究工具，与 Apple、Segway-Ninebot 无官方隶属关系。封面为概念插画；旧 B72 图文及报告仅属历史记录。
