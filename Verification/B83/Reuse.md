# B83 代码复用与来源

优先复用用户提供的 `NineBotPlay-B119-CompleteTelemetryAndCustomSlot.zip`，避免另写九号认证算法。`App/SpeedVehicleProtocol.swift` 整合了 B119 `App/VehicleWake/` 中的 `NinebotWakeVehicleBLEFrame.swift`（帧与分片）、`NinebotWakeV2Crypto.swift`（加密）、`NinebotWakeAdvertisement.swift`（广播）、`NinebotWakeDiscoveryEvidence.swift`（发现证据）、`NinebotWakePairingRecovery.swift`（授权恢复）及 `NinebotWakeVehicleKeyStore.swift`（Keychain）。适配 Trace 的钥匙串命名空间及本地化；不复用开屏、车辆控制、任意命令接口。B119 源包 AGPLv3 许可文本保留于 `NineBotPlay-AGPL-3.0.txt`。合并后的项目对外发布前须由权利人确认整体许可兼容性、源代码与版权通知义务；本次不擅自为 Trace 选择新许可证。

外部项目核对：

- [NinebotDash BLE 遥测与在途请求](https://github.com/zyfzsi/NinebotDash/blob/41a225c7f35e9c07345b5ba1964caf6225c9785a/Sources/NinebotDashCore/BLE/NinebotBLETelemetryClient.swift#L655)，[配置](https://github.com/zyfzsi/NinebotDash/blob/41a225c7f35e9c07345b5ba1964caf6225c9785a/Sources/NinebotDashCore/BLE/NinebotBLEProfile.swift#L164)；该提交 LICENSE 为 GPLv3。参考单请求调度与实际频率计数；没有整段复制代码。
- [NinebotDashX 遥测字段](https://github.com/huajiaoshu520/NinebotDashX/blob/e94db57efe1a304f8eba796e77f851ef37e5bef8/ios/NinebotDashX/StockVehicleTelemetry.swift#L9)；指定提交的根 LICENSE 未找到，未确认复制再分发授权。参考 0x01/0x26、0xBD、0x04 回包等协议事实；没有复制源码。
- Apple CoreBluetooth、CoreLocation、CoreMotion 公开 API：使用实际通知、写入容量与回压、传感器采样时间。独立实现 Trace 生命周期及采集模型。
- Trace B82 自身已有原件库存、完整性校验、同轮 ZIP、文件存储和分享；继续复用。

上述仓库参考并不证明当前车型兼容，或者实际设备的最高有效速度采样率。B83 为源码候选。

B99 已使用本轮用户提供的 Play B146 实际源码更新帧、加密与认证候选管理；详见 [B99](../B99/ACCEPTANCE.md)。旧版复用记录保留供追溯。
