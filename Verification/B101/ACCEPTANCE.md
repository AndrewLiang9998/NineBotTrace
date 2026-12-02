# B101 Authorization Recovery · v0.9.73 / Build 101

## 实车证据与边界

用户提供 B100 Evidence ZIP（原件不随源码分发）：ZIP CRC 通过，外层清单 49/49、三份速度流清单 42/42 匹配。包含两次完整认证失败和一次主动离页中断；完整会话分别约 26.60 和 21.95 秒。四条链路均完成 GATT/通知准备并收到匹配车辆身份的 PRE 响应，PRE 主机提交至有效回复约 52.05–81.93 ms。每条链路的凭据清单均为 confirmed=false;pending=true;pendingAcknowledged=false；两次完整会话各包含协商帧长与 20 字节兼容分片各一条链路，每条链路提交三次 AUTH，合计 12 次、零 AUTH 回复、零车速请求/采样。两个会话结束原因均为 authenticationUnconfirmed。没有重新授权（SET/P 键确认）阶段的事件。第三个速度会话为 viewLeft；另有历史 B97 向导记录。

日志能证明本机只有未确认的待定授权，并且现有 AUTH 恢复已耗尽，不能证明车端密钥错误、授权失败的根因或物理链路接收了 AUTH。withoutResponse 提交成功不代表车端收到。Play 与 Trace 的 Keychain service 独立，复用算法不等于共享已确认凭据。B101 不改写、提取或共享其他 App 的凭据，不自动删除原授权。用户明确要求重新授权时仍走已有的身份核验、本人确认、车辆 P 键确认、AUTH 及后续独立车速验证流程；新的授权可能影响其他 App 的绑定。

## 修改

- `SpeedVehicleProtocol.swift`：从原有 Keychain record 明确区分仅有未确认 draft 与已确认授权。
- `SpeedVehicleConnection.swift`：仅有未确认 draft 且有限 AUTH 恢复耗尽时，保留凭据、输出 ownerAuthorizationRecommended 并改变引导，不自动发送配对指令；已有确认授权及中途链路恢复不使用该推荐。原授权重新尝试保留。修复入口等待原始证据安全保存及蓝牙释放。首页自动进入需要实际确认凭据，待定身份保留为手动恢复对象。
- `SpeedCaptureView.swift` / `CaptureStudioView.swift`：失败主按钮优先重新授权，仍经过确认对话框，保留重试当前未确认授权；首页不因仅保存身份而自动进入。
- 不改 B146 的认证候选、重传、加密和传输策略；不改数据格式、速度分析、记录删除、Bundle ID、Keychain service、车端只读遥测能力。B100 及以前历史版本仍可解码。浏览器 demo 属于历史 B99 参考，不代表 B101 真实 UI。

## 实际执行

- 最终 Swift 控制器替身回归 62 条 PASS × 2 轮（124 条）。新增 5 个 PASS 场景/轮：pending-only 未确认、pending 已确认写入、confirmed 凭据、自动首页进入门槛、明确授权及 P/SET 回包的分阶段确认。另有无凭据及双凭据分类断言。模拟不是真实车端通信。
- Swift App/Core/LiveActivity 语法解析通过；Xcode 工程引用校验和源码范围检查通过。
- Python 全项目回归 437 项：436 通过，1 项平台专属跳过。
- 未执行 Apple SDK 原生编译、签名、SwiftUI 真机呈现、实车 P 键确认和认证；未上传 GitHub。不能宣称实车故障已解决。此修订是证据驱动的授权恢复/入口纠错，不是另一套握手算法。
