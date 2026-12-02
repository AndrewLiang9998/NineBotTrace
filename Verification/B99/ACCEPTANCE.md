# B99 Play B146 BLE 源码复用与验收

本轮实际基线：用户提供的完整 Play B146 RideRecovery 与 Trace B98 BLE Recovery。仅改 Trace。复用 B146 实际帧、加密、候选认证管理与系统配对错误处理；不是把整套投屏控制器复制到采集 App。保留原签名、Trace 本机 Keychain 命名空间及明确授权确认。原生 iOS 和实车验证独立执行，不以宿主替身替代。

主要差异：B98 默认兼容分片及多维模式尝试，B146 默认协商帧长和无响应写入；每个已保存凭据按实际 B146 两条未确认链路上限处理，第二次兼容分片。Trace 保留 12 秒阶段上限、ACK-only 兼容、只读车速校验、时间戳及数据导出。系统已连接但无广播时需确认 MMAX2 及严格 PRE 身份。系统配对失效不删除 App 凭据；无回应不等于拒绝。

复跑：`python3 Tools/check_b88_ble_host_types.py --run --repetitions 2`；`python3 Tools/stress_b98_handshake.py`；`python3 Tools/stress_b99_play_auth.py`；`python3 Tools/check_b92_encrypted_sessions.py`；Python / MultiEndpoint / Web 回归与工程、范围、Swift 语法检查。

## 实际宿主验收记录

- 五轮源码专项审查均通过（协议来源与集成、传输生命周期、凭据授权、采集兼容、工程版本）；三个 B146 协议实现文件主体对照相同，十个受保护的采集/权限文件与 B98 字节相同。
- Swift 控制器替身 57 场景 × 2，共 114 条通过记录。包含多凭据一把无回应另一把拒绝、系统配对失效、无广播身份确认与旧回调隔离；不是真实 Apple BLE/Keychain 验证。
- B146 候选策略随机压力两轮，每轮 100,000 合成会话；271,424 / 271,565 次决策断言通过。旧握手时序策略随机压力两轮，每轮 100,000 合成会话；2,705,710 / 2,699,335 次决策断言通过。合成拒绝、耗尽等故障是注入条件，不代表实车成功率。
- 独立加密向量 63 条、通知分片 312 条、MultiEndpoint 92 项、Web 模拟 DOM 9 项通过。Swift 全源码语法解析、工程引用及源码范围检查通过。
- Python 全项目回归以交付测试日志 python-final.log 为准；初轮发现 README 未保留 B97-R4 谱系，已补齐再复测。
- 仍未验证 Apple SDK 原生编译、签名安装、真实 CoreBluetooth 回调、实车速度读取和手机重启后的凭据恢复。Trace 与 Play 的 Keychain 仍隔离，未复制任何 Play 凭据，不自动重新授权；实际 B146 整个控制器并未移植，Trace 保留采集生命周期与安全确认。
