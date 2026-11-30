# NineBotTrace MultiEndpoint R9 · Stability

R8 累积源码补丁与 Mac / Vehicle 离线工具的可靠性升级。本包以实际 R8 ZIP 为母版，保留 R3–R8 的界面、震动、原始日志和分析能力。**不是完整 Xcode 工程、已签名 IPA 或 Root DEB。** 不调用 GitHub Actions，不上传文件。源码母版仍为原始未修改 R2 BuildFix 工程（`c0dc073335755667de2f46dcde4d2823351cba9c`）。

## 本地安装构建

```bash
bash ios_patch/build_on_mac.sh "/实际的R2完整源码目录" "$HOME/Desktop/NineBotTrace-R9"
```

编译失败但生成的工程未修改时，可重试（先解决本地 Xcode 配置等环境问题）：

```bash
bash ios_patch/build_on_mac.sh --resume "$HOME/Desktop/NineBotTrace-R9"
```

新脚本生成并校验本地构建回执，重新核对原工程哈希和生成副本；保留独立构建日志。不得在 R3–R8 工程上重复叠加。回执是本地一致性检查，不是签名。若修改了工程，不能冒充未修改的生成副本。签名、安装、真机仍独立验收。

## R9 主要变更

- 数据中心：详情、分享、存储统一为带请求 ID 的单一模态窗口；等待实际关闭再解锁，拒绝旧回调、重复请求；滑动关闭或取消有恢复提示。证据包原件保留。临时不可访问不再直接提示必须删除。
- ZIP：保留流式 CRC 和长度校验；Apple CryptoKit 可用时，生成及恢复证据包均需校验清单内所有原件 SHA-256、长度和路径集合。无 CryptoKit 不冒充通过 SHA 校验。Linux 已编译及运行 Foundation 结构、清单一致性与模态门控代码；Apple SHA 分支尚未编译运行。
- GATT：处理服务失效回调，关闭旧会话的数据接收，记录失效事件并保留日志；服务发现/特征发现的迟到任务增加会话及待发现对象检查。不会自动重连或额外读取/写入。联合分析器和桌面 GATT 自由范围分析加入服务失效边界。
- 车把页：减少同一刷新周期对当前阶段输入记录的重复扫描。原有数据、震动、零信号提示保留。
- PKLG：补齐专项分析器的小端头兼容及文件稳定性检查；限制异常记录数量。大端/小端不合规仍拒绝。
- ATT：统一标准 16 位与完整 128 位 UUID 表示；对已发现 Report Reference（2908）的实际读回应进行元数据关联（只标注可能的所属特征），冲突或失效不作确定归属；观察到已知 Service Changed 时不再用旧映射归属通知。仍未解码 EATT。
- Mac：新增完整证据包自动核验、有限安全暂存、独立数据格式识别与解析。未支持文件保留为已验证原件，未解析不是零数据。不自动进行车辆归属、时钟校准或返回键确认。

## 直接检查手机导出的证据包

```bash
python3 tools/audit_bundle.py "/路径/NineBotTrace-Evidence.zip" --out "$HOME/Desktop/Trace-audit"
# 只校验完整性，不执行各类解析：
python3 tools/audit_bundle.py "/路径/NineBotTrace-Evidence.zip" --out "$HOME/Desktop/Trace-verify" --verify-only
```

输出 `bundle-audit.json`，输入不修改。不自动解包嵌套压缩包；所有文件先检查嵌入清单及 SHA-256，再分析有支持且在资源预算以内的数据。清单完整性并非来源真实性。报告可能包含文件名等信息，分享前检查。已有 `tools/trace_fusion.py`、`tools/att_inventory.py`、`tools/hid_service_audit.py` 仍可独立运行。Mac 实时 PacketLogger/RVI 需要用户按 Apple 官方指南配置；不安装采集服务。

## 验收边界（本轮实际记录）

- R8 原包 SHA 校验通过。R9 本地 Python/Swift 共 133 项、历史协议 17 项通过（共 150）；新增 35 项。独立 Swift 区域语法解析通过，Foundation ZIP/清单与模态门控运行测试通过。
- 保留 R8 浏览器原型；本轮复跑 108/110 条路径后执行超时，最后两条未执行完毕；旧 R8 的 110/110 仅为历史原型结果。原型不是原生界面验收。
- 本轮真实数据回放：5 份文件通过 SHA-256；2 份 PKLG 共 63,642 条，226 条关联 HID、22 条未归属形态记录，无已确认实体返回键；4,024 条 Play 事件、250 条按键日志事件。测试 ZIP 是桌面按照 App 格式构造的，不是由 iPhone UI 导出。
- 完整 R2 源树应用补丁、Apple SDK/CryptoKit 集成编译、原生页面、真机保存分享、实车采集和返回键仍未验收。不得称为零漏洞或已发布稳定 IPA。
- 历史 R3–R8 报告、原型及日志单独保留，只代表相应历史版本。参见 `docs/R9可靠性验收.md`。
