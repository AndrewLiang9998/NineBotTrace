# NineBotTrace B105 — 导航、UX 与证据恢复审计

版本 0.9.77 / Build 105；基线 B104 DiscoveryAudit，ZIP SHA-256 `b5ee051fe866fe0d7b9f2dcb043e0ceee2c035f5cd57f2697df299deb194474c`。

## 实际修改

| 发现 | 修复 | 验证 |
|---|---|---|
| 首页重复入口和连接设置堆叠 | 保留采集/记录两页；直接连接、测速、车把三个核心入口；次级批量和指南 | 五轮浏览器导航模拟、SwiftUI 源码审查 |
| 启动自动连接可能在用户已打开其他入口时触发 | 路由、标签、工具弹窗及首页可见性共同约束；待定授权优先手动继续 | 五轮底层控制器回归及入口约束审查；真实 SwiftUI 时序待验证 |
| 指南主题堆叠、工具分类不清 | 四个常用帮助，五类专业工具；高级指南折叠；归属入口迁移至关于 | 所有模拟一级及二级工具入口和返回；实际第三方链接/硬件操作未执行 |
| 连接页技术信息与主按钮竞争；仅保存连接后立即离开 | 折叠连接详情，按实际失败阶段显示恢复选项；保存等待结果；存储异常明确提示并阻止采集 | 源码检查、模拟首连/恢复/存储异常 |
| 车把补充手机速度分支初始状态不可达 | 默认完成七组按键后保存；补充手机 GPS/IMU、投屏观察可选，已开始则先保存 | 模拟普通/可选/提前保存；真实传感器/SwiftUI 仍需验证 |
| 记录页文件列表和操作堆叠 | 正常关联流默认折叠；搜索及异常文件仍可见；导出、管理、快照分别显示；继续原有安全删除 | 五轮模拟导出与管理；Swift 文件管理测试、实际核心不改 |
| 恢复过程中存在不可达配置冲突分支 | 收集所有原厂车速流配置，混合/未知配置不作为有效原厂车速证据，原件保留 | 新增 `testB105MixedRecoveredProfilesNeverBecomeSpeedEvidence` 通过 |
| 旧版说明和测试入口落后 | 中英文指南、架构、实车卡、现行演示与截图更新；旧 B96/R4 演示仅用于历史回归；CI 加入浏览器演练 | Python 测试、文档链接、工程引用与范围检查 |

## 五轮复查与实际执行

- 84 项实际 Swift 控制器替身测试 × 5 次 = 420 条通过记录；B105 控制器较 B104 只修改采集版本标记。真实 CoreBluetooth、真实车辆未运行。
- 浏览器 Playwright/Chromium：5 轮，每轮 11 类用户旅程、155 次点击、436 项断言，共 55 旅程、775 点击、2180 断言；320–430 CSS px、浅色/深色、1–1.75 倍根字体。首页、初次连接、待定授权、存储错误、车速/断线、车把、工具分类及子入口、批量入口、记录导出/删除、空记录。模拟工具深层页仅测试入口和返回，不声称其实际硬件能力已测试。浏览器演示不是 SwiftUI 渲染，也不是 iOS Dynamic Type 认证。
- Linux Swift 核心 suite（跳过 B88JourneyProbe）：447 项通过（最终归档专项修改前的全套基线）；最终归档和文件管理专项 17 项通过（含新混合/未知配置回归）。两组有重叠，不累加为独立用例数量。仅 Linux 替身环境。
- Python 全工程回归 442 项：441 通过、1 平台专属跳过；MultiEndpoint 92/92；Web synthetic DOM 9/9。
- Swift 源文件语法解析、Xcode 成员引用检查（主 App 47 文件）、源码范围/归属守卫通过。审查中修正旧归属入口检查及一个新 UI 作用域变量引用。语法检查不等于原生类型检查。

## 功能和发布边界

保留 B104 连接/授权状态机、独立 Keychain、传输、加密、只读车型协议、GPS/IMU 与分段数据格式。除版本标记外未改控制器逻辑；未新增车控操作、隐式授权或跨 App 凭据依赖。未改变 MMAX2 候选适配范围。原始 ZIP 默认本地；公开使用脱敏摘要。记录折叠是 UI 行为，不是真删除或新的会话数据库。

当前不能执行 Apple SDK / Xcode 原生编译、真机 SwiftUI、物理蓝牙及车辆测试，未运行 GitHub CI，也未上传仓库。全车型、锁屏持续采集、Play/Trace 完整控制器统一、开源全部第三方权利仍未完成。当前 Linux OpenSSL 替身存在 SHA API 弃用警告，不是 Apple 原生编译结论；新补充手机速度流程受原有前台/保存限制。先在停车状态验证连接、长期重连、原厂车速，再测试各专项入口。没有声称实车认证已成功或整个 App 没有任何缺陷。

## 可重跑

```
python Tools/check_b88_ble_host_types.py --strict --run --repetitions 5
python -m pip install playwright
python -m playwright install chromium
python Tools/verify_b105_ui.py --output build/ui-b105
bash Tools/run_b95_evidence.sh --skip B88JourneyProbe
bash Tools/run_b95_evidence.sh --filter 'B93DurableTests|RecordManagement'
python -m unittest discover -s Tools -p 'test_*.py'
python -m unittest discover -s MultiEndpoint/tests -p 'test_*.py'
node Tools/test_return_web.js
python Tools/verify_xcode_project.py
python Tools/verify_scope.py
```

原生 UI 测试已调整入口标识但尚未运行；`Native-Compile-Check.command --release` 为实际 Apple 编译门槛。
