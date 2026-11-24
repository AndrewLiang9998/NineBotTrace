# NineBotTrace 0.4.3 / Build 10

只读、停车状态诊断工具。独立于 NineBotPlay，最低 iOS 17。不修改九号出行，不主动连接/订阅/读写 GATT，不发车辆命令，不改 Wi-Fi，不抢占媒体控制，不运行后台采集，不上传原始包。系统扫描可能有无线开销，不能保证物理零干扰。发现导航不稳定立即停止。

## 0.3.1 简单模式
首页直接进入测试投屏或测试车键，不需要选择采集技术。首次按 Apple 官方说明准备系统蓝牙日志；每次停车确认后跟随单步操作，投屏记录开始与出画结果，按键同一键三次，10秒间隔。结束后导入系统日志，确认自己的设备数据并自愿允许有限匿名候选汇总。只把相对操作窗口计数、方向及通知数量摘要（最多3项、无属性编号、无原始数据、无身份、无逐包时间）加入报告。仅为相关性假设，不是车辆身份或协议内容；截断链路不参与候选排名。高级入口保留实时观察和已确认链路选择。报告仍由用户确认发送。保存失败仍允许结束测试，可重新保存；恢复页面按键选择与标记一致，缺少的车键可以跳过。失败可重新保存、导入或发送；Token不持久保存。开发者模式不解除系统沙箱。实际系统日志可用性与按键识别须真机验证。

## 原双诊断工作流
首页选择「投屏 / CarPlay 诊断」或「原车按键诊断」，再选择 Apple 系统日志（推荐）或实时只读观察（补充）。每个目的/方式有独立本机报告槽，只替换对应最近一份；开始前明确确认。旧版报告保留为只读入口。页面内有完整中文操作指南、Apple 配置入口、系统诊断文件查找与保存路径、导入上限及失败说明。未选择 ATT 链路时报告标为不可观测，不能把0当作实际通信次数。投屏的系统日志窗口最多60秒并由下一标记截断；按键系统日志10秒、实时5秒。标记是人工事件。系统时间窗用墙钟与单调时钟比对，时钟跳变使关联失效。应用前台可见时自动结束超时，回前台同样检查。零候选、部分日志及截断结果保留为覆盖摘要，不冒充捕获。新导入清除旧链路归属，报告修订使用独立GitHub文件名。无车辆控制、原始载荷、后台抓包或认证变更。建议先使用系统日志研究启动，再用实时观察作为补充。没有实车结果前不得宣称独立唤醒已解决。

## 手机操作
1. 先正常连接车辆及九号出行，停车。打开 NineBotTrace，确认停车。
2. 可选授权 Wi-Fi 信息；必须有实际签名 entitlement 和精确位置授权才可能返回 SSID/BSSID。本工具不请求坐标，原始身份只用于 RAM 中比较。
3. 发现设备并选择自己的车。已连接设备只有匹配已知服务时可能列出；连接后不广播很常见。未发现时可只记网络/按键。
4. 开始观测（180秒、1500事件上限）。先留静止基线。点击对应标记，在5秒内按一次原车显示/媒体按钮。标记不是自动识别。
5. 标准硬件键仅在本 App 焦点内观察，并返回 ignored，不消费事件。可选启用唯一已经连接的标准扩展游戏控制器，仅D-pad和A/B，不主动发现或配对；不是车辆身份确认。不能获得其他 App 的专有 BLE/HID 或媒体键。广播聚合为250ms窗口。
6. 停止或切到后台即结束。导出 JSON，或在上传页面检查全部实际 JSON。
7. GitHub 上传固定到私有仓库 AndrewLiang9998/NineBotTrace；先校验仓库ID及 private，使用手机上临时输入、仅该仓库 Contents 读写的 fine-grained PAT。令牌不保存、不打印、不嵌入源码，拒绝重定向；需有互联网。无网络可稍后上传。每个报告唯一文件名，不覆盖既有文件。提交后即使删除本机文件也仍可能留在 Git 历史。

## 系统蓝牙日志：跨 App 证据入口
Apple 官方 [Profiles and Logs](https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios) 的 Bluetooth for iOS/iPadOS 描述文件和说明是系统采集入口，安装是独立自愿步骤，不自动配置系统。按照对应系统说明开始记录。在 App 建立3分钟系统时间窗后，正常进入九号出行、开启投屏、停车操作显示键。时间窗不在后台抓取数据。切换前可做时间标记，返回后手动结束，再导入日志。匿名候选链路可按标记窗口预览入站和出站事件，不能凭相关性确认身份。按 Apple 说明生成诊断。可在手机 Files 直接导入 .pklg、.tar 或 .tar.gz。原生有界流式读取：压缩文件最大512MiB、解压扫描最大1GiB、最多8份32MiB的PacketLogger，最多32个匿名候选链路；超限或不完整归档拒绝。不会在磁盘解包。PAX/GNU扩展名等变种可能无法识别。也可在自己的电脑使用 Tools/extract_pklg.py 列出候选序号、提取指定成员。绝不上传归档或原始 .pklg。导入限32MiB，限定本地保存的时间窗，解析完整 ACL 中固定 ATT 通道，按匿名 HCI 连接句柄分组，并区分断开后重用。只保留相对时间、方向、类型、匿名属性号和字节数；不含原始内容、地址、认证载荷、密钥。选择匿名链路不证明车型。分片、EATT、其他 PacketLogger 变种及系统日志不可用均有明确限制；无数据不是无通信。

## 可选电脑路线（无需Mac）
pymobiledevice3 官方 [USB网络采集](https://doronz88.github.io/pymobiledevice3/latest/guides/packet-capture/) 与 [Bluetooth logger](https://github.com/doronz88/pymobiledevice3/blob/master/docs/guides/cli-recipes.md)；也可用 libimobiledevice idevicebtlogger。根据版本及系统条件使用自己的受信任iPhone，原始文件留本地。Tools/network_summary.py 用本地 tshark 离线筛选您指定车辆私有IP的UDP 5012/5013，输出秒级方向/长度统计，不保留IP或载荷；并非手机实时抓包。两个Python工具都不自动上传。原始日志可能包含个人数据，切勿提交仓库。

## 调研依据
- Apple CoreBluetooth scanForPeripherals / retrieveConnectedPeripherals：广播与已连接设备发现不等于跨App数据读取。
- Apple NEHotspotNetwork.fetchCurrent：Wi-Fi 信息权限定条件；SwiftUI onKeyPress：仅焦点视图硬件键。
- [BLEScanner](https://github.com/gundrabur/BLEScanner)：扫描节流与广播变化设计；[IOS-BLE-Library](https://github.com/nordicsemi/IOS-BLE-Library)：生产/模拟接口分离参考。
- [Wireshark PacketLogger reader](https://github.com/wireshark/wireshark/blob/master/wiretap/packetlogger.c) 与 [BTstack format writer](https://github.com/bluekitchen/btstack/blob/master/tool/create_packet_log.py)：公开记录格式（本项目自行实现有界元数据读取，未复制上游实现）。
- [GitHub Contents API](https://docs.github.com/en/rest/repos/contents#create-or-update-file-contents)：用户授权上传。

## 验收
swift test 测试应用实际共享的 Core/，含脱敏、窗口、长度、句柄重用、过期事件、仓库限制；关键组重复100次。Tools/verify_scope.py 是静态范围保护，不是无线硬件测试。Actions 使用真实 Xcode iphoneos build，输出 unsigned IPA，需用户自己的有效侧载签名。当前的真机 BLE、Wi-Fi、原车按键、真实系统日志、GitHub 真机上传均需实际验收，不能以模拟通过代替。没有做车辆控制或独立唤醒功能。

## 0.4.0
按键试验需完整10秒观察及操作人确认，未确认、重试、中断不计入成功操作。系统时间使用包含休眠的连续时钟，旧版未结束的时间窗不混用时钟；保持文件保护，解锁后恢复读取/保存。发送回执按报告版本保存在本机。候选仅为匿名相关性，增加有界方向、类型、长度区间和2秒统计。分片、其他通道、格式异常计数，不宣称全部解析。真机仍待验证。

## 0.4.1
预留按键确认时间；旧报告的编码升级获得新修订号；有界读取旧报告；后台线程完成候选分析。归档终止后验证零填充和gzip完整性。加入真实 SwiftUI 界面路径的 iPhone 模拟器测试，不启动系统日志或车辆控制，不做真实上传。仍须实机验收。

## 0.4.2
修复准备确认与界面测试卡住问题：全行确认按钮，必须显式确认，不跳过安全条件；新增新安装文件缺失判定。上传使用允许蜂窝/低数据网络的临时会话，仍由iOS决定路由；仅手动确认发送，断网保留报告，回执丢失或冲突时只读取同一main文件校验，不自动重复写入，不保存Token。新增生产上传事务的模拟HTTP测试，无真实凭证或诊断数据上传。真实蜂窝路由仍须手机验证。

## 0.4.3
按键确认区域独立于懒加载列表，底部固定确认、重试及停止按钮；原10秒计时与真实操作确认条件未放宽。停止和重新测试共享一个确认弹窗，避免同一层叠加多个确认状态。模拟器回归检查明确的按键观察页和实际确认控制，失败输出可访问性树，未跳过失败场景。
