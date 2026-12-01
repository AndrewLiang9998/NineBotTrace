# NineBotTrace · 九号车辆诊断与证据采集

> 当前版本：B97-R2 精简源码版（v0.9.69 / Build 97）。保留 B96 操作界面和 B95 采集核心；原生 Apple SDK 构建仍须验证。


**NoRoot · v0.9.69 / Build 97 · iPhone · iOS 17+**

[English](README.en.md) · [功能全览](Documentation/功能全览.md) · [操作指南](Documentation/图文使用指南.md) · [实车操作卡](本轮实车操作卡.md) · [开源引用](ATTRIBUTION.md)

B96 聚焦使用体验：车速主入口、车把独立入口、四步引导、实时采集简洁状态、折叠诊断、停车结束确认、统一中英文说明。B95 的授权、只读遥测、原始流、恢复和分析核心保留；不改 Bundle ID、Keychain 存储或数据格式。旧安装优先原地升级，备份重要文件。

![B96 操作演示 · 非真机截图](Documentation/images/b96/home.png)

[打开 B96 可交互操作演示](Documentation/preview/index.html)。此演示仅模拟界面、进度和异常，不连接车机，不生成真实证据。

## 车速采集

停车通电后打开 Trace；已授权车辆默认自动进入测速连接，也可在首页展开「连接设置」关闭自动连接。首次选自己的 MMAX2，按提示确认授权，出现 P 键提示时短按一次。连接完成后：

1. 「下一步 · 停车测试」：允许所需手机权限，保持静止，自动选择稳定读取频率。
2. 「下一步 · 骑行采集」：默认 3 分钟，可选 30 / 120 分钟。固定手机，等出发提示。期间保持前台、不操作手机；安全停车后才能手动结束。
3. 「下一步 · 存储到文件」：等待本机封存及 ZIP 校验，再选择保存位置；取消不会删除原件。也可从「记录」重新导出。

读取频率目标 2/5/10/15/20/25/30/40/50 Hz；手机融合运动、原始加速度、原始陀螺仪各请求 100 Hz。目标频率不是实测频率或车辆内部刷新率；详细统计见导出文件与「高级诊断」。长时采集分段保存，单会话上限 1 GiB，资源不足会提前停止，保留已有原件。普通无故障短会话只有三个下一步按钮；系统权限、首次授权、车型确认、文件选择属于额外的本人操作。

## 车把及其他工具

首页「开始车把采集」保留自动引导。停车通电、确认系统蓝牙媒体连接，暂停其他音乐、音量适中；按提示完成方向、确认（含双击对照）和返回等实体操作。零回调仍保留；人工标记不能替代硬件事件。高级工具包括返回键、广播、GATT、投屏与网络、系统日志、PKLG 和历史兼容功能。「专项工具」中可逐项完成一轮；「记录」集中管理导入、恢复与 ZIP 导出。每项按自身流程运行，不同时占用无线通道。

## 精简维护规则

当前主工程仅保留正在使用的 iOS 源码、现行文档、最新操作演示、必需的许可证和可执行验证代码。已经被替代的旧测试入口、历史截图、重复文档、旧补丁和历史生成日志均已移出；兼容旧证据格式的解析器及当前回归继续保留。运行测试后的日志放在 `build/` 或 Actions artifacts 中，不随源码重复堆积。

## 安装与验证

B97-R2 构建入口修订：`--device` 同时检查 Debug 与 Release；`--release` 仅检查真实 iPhoneOS Release。完整诊断 ZIP 位于 `build/native-compile-*/CompileDiagnostics.zip`。此包尚未验证 Apple 原生编译。

macOS 完整 Xcode 16+（Swift 6 或更新编译器，语言模式仍为 Swift 5）打开 `NineBotTrace.xcodeproj`，选择 NineBotTrace scheme，使用原有 Bundle ID 及相同签名 Team 安装。需 iOS 17+。未签名 IPA 不可直接安装。可运行：

```sh
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
bash Native-Compile-Check.command --release
bash Tools/build_iphoneos.sh
bash Tools/verify_macos_release.sh build/apple-verification
```

[当前构建与验证](Verification/README.md) · [桌面分析与外部 HCI / ANT 工具](Documentation/B95_Companion.md)。版本化脚本名 `analyze_b95_speed.py` 沿用，支持 B96 同格式数据；从导出 ZIP 中选包含 Manifest.json 的同一个 SpeedStreams-v2 会话目录（实际 schema 可为 v2 或 v3）。

## 数据边界

本项目不是九号官方产品；NoRoot 只能观察 iOS 公开交付的本 App 数据及本人提供的外部日志，不承诺全机原始 HCI、其他 App 流量或仪表独立唤醒。Trace 不提供车辆动力、限速、锁车或未知控制操作。原始日志、相对轨迹、车辆标识和时间可能敏感；仅对授权车辆测试并分享给可信接收方。来源及引用保留见 [ATTRIBUTION.md](ATTRIBUTION.md)；署名不等于软件许可证或数字签名。
