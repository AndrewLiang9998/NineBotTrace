# 桌面对照与外部诊断（B95 引入，B108 继续使用）

> B108（v0.9.80 / Build 108）：停车、选择自己的 MMAX2；首次授权仅在确认归属后发送。若有未完成授权，优先选择「继续未完成授权」保留同一候选；「更换授权」才生成新候选，可能影响其他 App 绑定。仅仪表明确提示时按 P 键。认证及独立重连验证成功后进入采集。原始 ZIP 私下保存，公开反馈用脱敏摘要。


> B100（v0.9.72 / Build 100）：新增「记录 → 管理记录 · 删除」，支持单选、多选、全选、取消全选和二次确认；同轮报告、原始流及校验文件成组，生成的本机 ZIP 副本独立列出。当前轮次、待恢复及无法核验的文件受保护。B103 保留 PRE/AUTH 核心与原有采集能力，首次授权流程已更新。

> 继承的连接基线：B99 PlayB146 BLE（v0.9.71 / Build 99），基于 B98 与用户提供的 Play B146 完整源码。直接复用其认证候选管理及 V2 协议实现；PRE/AUTH 各最多发送 3 次，原凭据保留。仍需 Apple SDK 原生构建及实车验证。


## 在 iPhone 上采集

当前用户操作以 [B99 图文指南](图文使用指南.md) 为准。脚本文件名及数据 Schema 延续 B95；速度分析判据已更新至 R4。

首次使用车速采集时，在车旁核对所选车辆和 MMAX2 车型。升级用户可以保留已有 Keychain 凭据。若历史绑定缺少车型标记，需要确认一次车型。选错、未知或证据不足的设备应停在发现诊断。车速连接就绪页的车辆认证、长期授权复用、原厂车速及采集就绪分别反映不同结果。高级诊断展示写入健康与请求响应指标。遇到后台中断或锁屏，请以中断标记、原始记录和恢复结果判断覆盖范围。

原始流仍位于导出包的 `SpeedStreams-v2/<UUID>/`。按目录内 Manifest 的 schema 识别单文件和分段格式。一份 B95/B96 压缩包可能含有多次会话，请先选同一 UUID。原始流和摘要已提交、ZIP 生成失败时，可在记录列表重新导出。若只有摘要生成失败，经核实已封存的原始流和初始元数据一致后，记录列表可重建摘要并导出。速度统计不需要 GPS。原始位置相关资料、电池原报文和 HCI 原件仅用于本机分析。分享时优先选统计结果，发送前核对生成报告中仍保留的本地会话标签。

## 复算车速

```sh
python3 Tools/analyze_b95_speed.py /path/to/SpeedStreams-v2/SESSION
```

`accepted` 统计严格可用的主机侧响应。查看同组内的语义有效、原包一致、冲突、窗口和时间并列诊断，可以解释严格条数偏低的原因。旧包中缺少所需证据时，仍可观察历史数据；精确的车机内部处理时间与刷新率没有可观测的车端时钟。崩溃恢复时，已恢复条数可以确认，崩溃前尚在队列里的数量可能未知。

## Mac / Linux 外部 HCI 对照

1. 为自己的 iPhone 启用受支持的蓝牙日志配置，信任电脑。使用 libimobiledevice 的 `idevicebtlogger` 采集。示例选择带 H4 方向信息的 PCAP。如果只需要历史 PKLG 窗口对照，默认 PacketLogger 格式及旧版命令仍可使用。
2. 在 Wireshark 中通过已知设备和独立的连接/断开事件人工确定目标连接。记录接口编号、HCI ACL 句柄，以及该次建连帧号。句柄复用后的连接要另建绑定。
3. 至少记录两次能够独立对应的时间事件，覆盖待比较阶段。每对锚点是同一事件的 App uptime 和外部日志 epoch 秒数。时间精度不足时增大 uncertainty；无法可靠配对时保留日志等待后续分析。

```sh
idevicebtlogger -x -f pcap own-phone.pcap
editcap -F pcapng own-phone.pcap own-phone.pcapng
tshark -2 -n -r own-phone.pcapng -T fields -E header=y -E separator=/t \
  -e frame.number -e frame.time_epoch -e frame.interface_id -e bthci_acl.chandle \
  -e bthci_acl.connect_in -e hci_h4.direction -e btl2cap.cid -e btl2cap.psm \
  -e btatt.opcode > local-fields.tsv
python3 Tools/correlate_b95_speed_hci.py /path/to/SESSION local-fields.tsv binding.json
```

绑定文件格式如下。数值是格式示例，应替换为同一次采集的实测值。

```json
{"appLink":"UUID-from-localLink","interface":0,"handle":33,"connectFrame":204,
 "anchors":[[1000.0,1790000000.0],[1030.0,1790000030.001],[1060.0,1790000060.002]],
 "uncertaintySeconds":0.015}
```

输出包含拟合漂移 ppm、最大锚点残差、时间不确定度、按方向与操作码归类的候选事件。仅接受锚点范围内的已核实阶段和选定连接上可观测的时间范围。固定 ATT 使用 CID 4；对动态通道，仅接受解剖器明确提供 ATT opcode 和 EATT PSM 0x27 的记录。部分平台缺少方向、连接世代或 EATT 通道建立记录，相关条数将保持未分类或无法计算。绑定依赖操作员核对，日志未记录的事件仍然未知。TSV 不需要设备地址、原始 ACL 载荷或凭据。

## 读取蚂蚁电池状态

桌面端仅对操作者选定的本机 BLE 设备工作。支持的候选为广播名匹配 ANT BLE24 / BLE3 且公开所需服务与特征值的 7E A1 状态协议。较旧型号、需要额外授权的型号和 JK BMS 暂无此实采路径。一次采样只允许固定的状态读取请求。运行时依赖可在单独的 Python 环境安装。

```sh
python3 -m pip install bleak==2.1.0
python3 Tools/trace_ant_bms.py --device LOCAL_IDENTIFIER --samples 60 --interval 2 local-bms.jsonl
python3 Tools/analyze_b94_bms.py local-bms.jsonl
```

输出新建为本机私有文件。每条采样带有本轮随机来源标签、主机单调时钟、序号、完整状态报文及 SHA-256，可重新计算电压、电流、SOC 和单体电压。离线分析器复核状态帧长度、CRC、来源时钟字段以及独立换算结果。超时会保留已写入的完整行。办公室电脑时钟与 iPhone uptime 必须另行对齐。电池端独立时间戳、设备认证、负载下的物理准确度和真实手机温度均需相应的外部证据。

## 开源来源与验证入口

| 上游 | B95 使用方式 |
| --- | --- |
| [Wireshark TShark](https://www.wireshark.org/docs/man-pages/tshark.html) 与 [libimobiledevice](https://github.com/libimobiledevice/libimobiledevice/blob/master/docs/idevicebtlogger.1) | 使用其本机工具和元数据字段；源代码未打包。 |
| [aiobmsble 0.33.0 ANT](https://github.com/patman15/aiobmsble/blob/0.33.0/aiobmsble/bms/ant_bms.py) 及[上游测试向量](https://github.com/patman15/aiobmsble/blob/0.33.0/tests/bms/test_ant_bms.py) | 只读状态帧、独立解析和兼容性比对。Tools/fixtures/ant_bms_status.hex 来自该项目的状态响应测试数据。许可见 [Apache-2.0](licenses/aiobmsble-Apache-2.0.txt)。Bleak 2.1.0（MIT）仅为桌面实采可选依赖。 |
| [NinebotDash 的车型配置](https://github.com/zyfzsi/NinebotDash/blob/41a225c7f35e9c07345b5ba1964caf6225c9785a/Sources/NinebotDashCore/BLE/NinebotBLEProfile.swift)、[scootscoot](https://github.com/andyshinn/scootscoot)、[ha-ninebot](https://github.com/BobMcGlobus/ha-ninebot) | 对照设备族、字段和板级数据来源。MMAX2 绑定与解析由 Trace 自身实现。其他车型的寄存器表不可直接充当该车物理测量证据。 |
| [Nordic CoreBluetooth Mock 1.0.0](https://github.com/nordicsemi/IOS-CoreBluetooth-Mock/tree/1.0.0) | 单独的 macOS SwiftPM 测试包使用 Nordic mock 产生扫描、订阅和通知回调，调用生产车型解码器。它覆盖的路径与完整控制器签名替身探针分别记录。BSD-3-Clause，仅测试依赖。 |
| [Google Bumble 0.0.236](https://github.com/google/bumble/tree/v0.0.236) | 测试脚本使用两套虚拟 Host/Controller，经 LocalLink 和 GATT 将三种分片长度的电池状态通知送入 Trace 实际重组器。Apache-2.0，仅测试依赖。 |
| [SQLite](https://sqlite.org/) | 桌面速度分析通过 Python 自带 sqlite3 在本机临时文件上组织冲突和跨段证据，降低长会话的内存压力。 |

```sh
python3 -m unittest discover -s Tools -p 'test_*.py'
python3 -m unittest discover -s MultiEndpoint/tests -p 'test_*.py'
node Tools/test_return_web.js
python3 Tools/check_b88_ble_host_types.py --strict --run
bash Tools/run_b95_evidence.sh                         # Linux, Swift + OpenSSL 开发头文件
swift test --package-path Verification/NordicMock      # macOS
python3 -m pip install bumble==0.0.236
python3 Tools/check_b95_bumble.py
bash Tools/verify_macos_release.sh build/apple-verification
```

### R4 速度证据判读

- 原厂 BLE 数值、GPS 对照和三路运动流独立保留；入队不等于已经持久化，已封存不等于已校准。缺失车速显示 —。
- 默认停车测频后正常骑行 3 分钟；安全条件允许时包含停车、缓慢加速、稳速与减速，勿为测试追求高车速。GPS/IMU 缺失仍保留原件；停车后导出完整 ZIP，不能只分析手机预览。
- 桌面分析核对全量分段、请求标识、序号、有效发送时间、阶段终止事件和 GPS/IMU 时钟。归档未封存、已知缺口、未知写入损失或无有效请求结果时，不虚报完整率。
- GPS 严格对照只使用来源明确为非软件模拟且非外接设备、精确授权、水平精度 ≤30 m、速度精度 ≤2 m/s、样本年龄 0–2 s 的记录。来源未知保留但不纳入严格对照。重叠的不同连接窗口不重复归因；时钟不连续不对齐。
- 250 ms 邻近对照与局部稳速子集分别输出。稳速子集要求前后独立主机接收样本（各 ≤100 ms）、局部斜率 ≤1.5 km/h/s 及邻近值变化 ≤0.15 km/h；缺少支撑不外推。这是工程筛选规则，不是物理标定标准。GPS 并非绝对真值；无车端时钟不能证明内部刷新率、内部延迟或绝对车速精度。
