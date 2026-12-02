# B100 Record Management · v0.9.72 / Build 100

基线：用户会话中的 NineBotTrace-B99-PlayB146-BLE.zip。仅新增本机记录管理与对应版本、指引和测试；不变更原有 BLE 认证、Keychain 服务、采集格式和速度算法。

## 操作

记录页顶部「管理」或「管理记录 · 删除」打开管理页。按全部/采集原件/ZIP 副本筛选或搜索；点击单行选择一组，同一轮报告、原始流、校验文件成组；可以多选、全选当前可删除结果、取消全选或清空选中。切换筛选/搜索时清空删除选中，避免删除不可见记录。底部显示选中实际文件数与逻辑字节大小；点击删除并二次确认后才执行。删除结束后台刷新管理列表；关闭管理页刷新主记录与旧 ZIP 状态。

## 删除规则

- 不复用导出选择，不改变外部原件、系统 Files 中另存的副本或 Keychain。仅管理白名单内已列出的普通文件，ZIP 缓存仅允许固定名称/UUID 名称及固定副本的重建标记。
- 原厂速度分段/摘要、综合采集旧轮报告/导入原件、旧版本机采集、导入文件、GATT 校验文件按其明确路径关系成组。不自动推断无明确路径关系的分析摘要与其他记录。
- 全量重新盘点并核对所选组的精确成员、文件身份；如选中组有新成员或文件变化，在删除前拒绝操作；实际删除使用 descriptor-relative `unlinkat`，拒绝越界路径和符号链接；目录仅在空时移除，不递归删除未列出内容。
- BLE 采集/保存中、导出处理或手机锁定状态禁用删除。当前综合采集索引所对应轮次、待恢复或待导出的测速会话、当前速度页使用的 ZIP、24 小时内的临时文件、未完成/异常旧版采集及不可核验项保留，页面显示保护原因。旧轮次需要结束并新建一轮，当前测速 ZIP 可在下一轮或重启后处理；待恢复记录需先恢复。全选不包含受保护项，不会自动清除任何记录。
- 本机已生成的 ZIP 独立列出；未选中的固定 ZIP 在原件删除前持久标记待重建；若选中固定 ZIP，优先删除它，失败时停止剩余删除。使用原有导出锁防止并行写 ZIP。删除失败如实报告并刷新，不把部分失败说成全部成功；多文件删除不是系统级原子事务，中断可能留下剩余文件。
- 删除显示的是文件逻辑大小，不是 iOS 对剩余可用存储的即时承诺。

## 实际验证（Linux Swift 6.2.1，OpenSSL SHA 测试适配）

- 新增 B100RecordManagementTests：首轮 9/9，最终复跑 9/9；最终套件包括两轮真实临时目录压力测试，各创建并清理 500 份记录，先删一半再全删。另覆盖单删、未选原件保留、速度多文件组、当前轮保护、待恢复与临时文件保护、GATT/导入校验同组、文件变化及新成员拒绝、ZIP 独立管理、符号链接/越界保护。
- Python 主项目 434 项：433 通过、1 Windows 专属跳过；MultiEndpoint 92/92；Web synthetic DOM 9/9。
- Swift App/Core 全部源码语法解析通过，Xcode 源文件/资源引用与范围检查通过。
- 对照 B99 ZIP，App/SpeedVehicleConnection.swift、App/GATTObservationProbe.swift、App/UnifiedCaptureEngine.swift、App/UnifiedCaptureView.swift 只替换 captureBuild 版本字符串。App/SpeedBLETransport.swift、App/SpeedVehicleProtocol.swift、Core/SpeedStreamArchive.swift、App/SpeedSensorCollector.swift、Core/SpeedBenchmarkEvidence.swift、Core/SpeedAlignmentReport.swift 完全字节一致。历史 B99 及旧版识别兼容保留。
- 环境没有 Xcode/Apple SDK，未进行原生 iOS 编译、签名、模拟器 UI 实测或实车测试；Swift 编译核心通过不代表 SwiftUI 原生界面已编译。已有 SpeedStreamArchive.swift 静态不可达分支警告（B99 源码未改动）仍存在。本轮未上传 GitHub。
