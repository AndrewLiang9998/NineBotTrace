# B102 独立授权重构候选 · v0.9.74 / Build 102

基线：用户上传的 B101 完整源码与 Play B151 PowerReturn。B100 实车日志只证明主机侧 PRE 有回应、AUTH 没有回应，不证明车辆未授权或实际接收到 AUTH。此次修复首次授权与恢复状态，不宣称确认无线根因。

- `App/SpeedVehicleProtocol.swift` 中 `NinebotWakePairingRecovery` 与 B151 源码主体完全一致。`App/SpeedVehicleConnection.swift` 实际使用其 ownerRequestedSetup、candidatePrepared、needsFreshCandidate 和 nextStep；SET 发送门槛增加状态检查。只在一个明确的车主操作内允许有限的同候选恢复，不复制 Play Keychain，也不改变 Bundle ID。
- 移植 B151 首次 SET 重试行为：2 秒间隔，初次发送及最多七次重试（16 秒无提示截止）；车辆提示后 60 秒内继续维护同一候选，不延长确认窗口。Trace 采用已有的 deadline 与 transport 队列、有限新链路和持久化机制，不是整份 Play 连接控制器替换。
- SET/P 超时保存原证据与候选并提供继续同一份授权、仅重试凭据、明确更换三个入口。新候选只在最终确认后生成，ACK 不提升为 confirmed，AUTH 后保留原有独立重连与速度回复验证。自动前台恢复也要求 confirmed。
- 新增 `SpeedVehicleProfileCatalog`；唯一主动读取候选 MMAX2 仍要求用户确认/匹配已保存绑定及兼容协议。其他车型仅被动观察或导出发现记录；并未宣称已有全车型数据库或已验证其他车型。
- `SpeedPublicDiagnostic` 采用固定字段白名单，不输出任意文本、序列号、UUID、绝对时间、轨迹、原始包；计数来自报告预览而非完整流。公开构建默认关闭固定维护者 GitHub 上传（包括网络调用与 token 读取），原始 ZIP 仍由用户手动保存。保留专用私有维护者构建选项。既有历史记录管理、原始采集和导出格式保留。
- 恢复 Play B151 根 AGPLv3 许可原文，保留历史第三方许可证、复用说明；新增公开发布核查事项。待维护者核实所有素材与代码的许可权利；不是法律审核结论。

运行方式：`python Tools/check_b88_ble_host_types.py --strict --run --repetitions 2`；`python Tools/stress_b102_setup.py`；`python Tools/stress_b98_handshake.py`；`python Tools/stress_b99_play_auth.py`；`python Tools/check_b92_encrypted_sessions.py`；`python -m unittest discover -s Tools -p 'test_*.py'`。宿主替身不等于真实 Apple SDK 或实车；原生构建使用既有 CI / `Native-Compile-Check.command`。
