# NineBotTrace · 九号车辆诊断与证据采集

[English](README.en.md) · [功能介绍](Documentation/功能全览.md) · [图文使用指南](Documentation/图文使用指南.md) · [引用与署名](ATTRIBUTION.md)

**NoRoot R14 · v0.9.49 / Build 77 · iPhone · iOS 17+**

NineBotTrace 是独立的九号车辆观察和诊断工具。它把车把输入、蓝牙广播、只读 GATT 通知、投屏上下文、系统日志和离线分析集中到可复核的本机证据流程中。普通用户只需跟随引导操作车辆；无需越狱，不要求逐项导出，也不自动上传原始通信记录。

> 当前为源码候选版。本次 main 更新仅作静态预检、文档和原型验证，不运行 Xcode 编译、不生成 IPA。原生体验和实车兼容性尚需验证。

## 界面预览

![R14 首页、任务目标、实时观察](Documentation/images/r14/01-capture.jpg)

![R14 蓝牙、投屏和日志工具](Documentation/images/r14/02-tools.jpg)

![R14 本轮记录与分阶段 ZIP 导出](Documentation/images/r14/03-export.jpg)

以上是随本版交付的实际 HTML 交互原型渲染（演示数据），不是 iPhone 原生截图。[下载后用浏览器打开交互原型](Documentation/preview/index.html)。App 真实震动与动画需在 iPhone 验收。

## 主要功能

| 功能 | 说明 |
| --- | --- |
| 车把与返回键 | 公开键盘、手柄、鼠标和媒体事件；按键对照与人工仪表反应分开保存 |
| 本轮采集 | 车把按键、投屏与连接、完整采集三类任务；支持暂停、继续、跳过和重测 |
| 蓝牙广播 | 仅记录用户选择的目标广播字段、RSSI、时间和原始字节 |
| GATT | 用户选择可访问设备与通知特征；静置对照、通知留存、结束校验 |
| 投屏与网络 | 手机侧连接环境、公开状态、人工出画标记；单一授权端点对照 |
| 系统日志 | 导入自有 PKLG、sysdiagnose、PCAP/PCAPNG 或 JSON 原件；离线分析 |
| 数据中心 | 统一记录选择、原件校验、ZIP 分阶段进度、文件分享、失败恢复 |
| UI 与反馈 | 19 项就地指南，步骤进度、实际数据计数、限频震动、动态勾选、减少动态效果支持 |

## 三步使用

1. 停车通电，保持正常车辆连接。首页选择「按步骤完成一轮」，或点蓝色按钮单独测试。
2. 按当前页面指引操作。结束后先本机保存，再返回任务清单，核对文件后确认、记录无结果或跳过。切换功能前等蓝牙及写入结束。
3. 进入「记录」，一键选择本轮候选并核对，生成 ZIP，等待最终校验，存储到文件或分享。无需逐项导出。超出容量限制时分批。

[详细图文步骤与异常处理](Documentation/图文使用指南.md) · [实车操作卡](本轮实车操作卡.md) · [MMAX2 与 Mac 分析](MMAX2_手机采集与Mac分析.md)

## 构建与验证

打开 `NineBotTrace.xcodeproj`，选择 NineBotTrace scheme，配置自己的 Apple 开发签名再安装到设备。需要 macOS 完整 Xcode 和 iOS 17 或更高 SDK。只在需要时运行：

```bash
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
bash Tools/build_iphoneos.sh     # 仅在 Mac 上生成未签名 IPA
bash Tools/verify_macos_release.sh build/apple-verification  # Apple 完整验证
```

未签名 IPA 不可直接作为已签名安装包使用。离线工具在 `Tools/` 与 `MultiEndpoint/`；历史版本证据仅供追溯。当前审核范围见 [R14 发布预检](Verification/R14-publication.md)。

## 数据与能力边界

NoRoot 仅能读取 iOS 交付给本 App 的公开事件和用户提供的日志。真实数据计数、人工标记、候选协议及物理按键确认不能混为一谈。历史 B65 五键观察不代表本版所有车型已验证；`0x80` 返回键仍为候选。没有全机实时 HCI 抓包、跨 App 任意通信监听或独立唤醒九号仪表的承诺。本项目与 NineBotPlay 职责不同。

仅在本人或授权车辆上停车测试；原始日志可能含敏感信息，只交给授权接收方。正常采集及导出在本机完成，旧版可选摘要上传需明确确认。

## 原创来源与授权

**AndrewLiang9998 / NineBotTrace** · https://github.com/AndrewLiang9998/NineBotTrace

经授权的二次开发、转载、技术介绍或再分发，请保留原项目及版本并标明修改。App 内置来源、导出生成者声明和构建校验；不构成不可删除水印或数字签名。`CITATION.cff` 提供标准引用，不等同于软件许可证。仓库现有版权与授权方式不变。详见 [ATTRIBUTION.md](ATTRIBUTION.md)。非九号官方产品。
