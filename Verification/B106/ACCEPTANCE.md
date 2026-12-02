# B106 Advanced Tasks · 高级工具专项优化

基线：B105 FocusedUX（原 ZIP SHA-256 `2f8a46255217728a094f8775435e09a4a3f99ef8d4b3e0a8ff69310f75c74468`），本版 v0.9.78 / Build 106。

- `UnifiedAdvancedTools` 变为 7 条短路由；专项、日志、设置、历史及 Mac 说明分为独立页面，原有入口及可访问标识保留。
- 广播：选定目标后主操作切换为记录，另设重新选择；历史和字节统计按需展开。
- GATT：运行时隐藏历史和无效搜索操作；订阅同意、停止、截断与写盘警告保持。
- PKLG：完整性、记录数与异常直接展示，详细统计、帧预览折叠；重新选文件时清除上次屏幕摘要，不删原件或历史。
- 网络：先测前，再测后，重新开始不删记录；每次明确同意仍为必需。取消、重试、放弃未保存结果及范围限制保留。
- 投屏：实时标记和保存优先，手机线索折叠，历史及网络入口仅空闲可见。
- 日志导入：优先文件选择与进度、错误；文件格式和获取说明按需查看。返回键入口取消重复标题和双重展开；综合采集操作说明直接展开；旧认证时间线的历史默认折叠，运行时隐藏帮助。
- 不改 BLE 底层握手、授权服务、传感器采样、主动协议或证据格式；保留 B105 历史数据识别，版本标记更新。
- 五轮 Chromium 演示：每轮 13 类旅程、196 次点击、538 次断言全部通过；包括 320px 窄屏和 1.75 倍字体。模拟不调用真机硬件。旧版、Mac 外链与返回键深层 UIKit 页面主要检查路由，非原生交互验证。
- Apple SDK 编译、真实 iPhone 页面与实车认证仍未验证。无新增车辆控制、权限或后台保活。

复测：`python Tools/verify_b106_ui.py`（需 Playwright Chromium），`python -m unittest discover -s Tools -p 'test_*.py'`，`python Tools/verify_xcode_project.py`，`python Tools/verify_scope.py`。原生 CI 独立运行，不能把语法检查当作 Xcode 编译。

## 最终实际回归与范围

- Python 全项目 447 项：446 通过、1 跳过（平台专属）。含新增 5 项高级工具源码契约。
- MultiEndpoint 92/92；返回键 Web 合成 DOM 9/9；Swift 源文件语法解析、Xcode 工程引用（47 主程序源文件）及功能范围检查通过。
- 五轮演示合计 65 条旅程、980 次点击、2690 次断言；未检测到横向溢出或 JS 错误。新旧布局操作均按现行导航更新。CI 已改用 B106 演示脚本；原生 XCTest 路由同步修改但未实际执行。
- 与 B105 比对：246 个文件字节一致、37 个同名文件修改、17 个新增、1 个旧演示测试由新版替换。上述统计在最终报告文字追加前后文件数量不变。BLE 传输、协议、GPS/IMU 采集、外部速度参考与原始流归档逐字节一致；`SpeedVehicleConnection` / `UnifiedCaptureEngine` 仅版本标记变化。没有重新验证真实无线握手或执行控制器压力测试。
- 最终检查分为：导航路径及原入口；操作状态与保存保护；源码范围和证据兼容；多尺寸交互；文档版本与工程引用及文件完整性。后两项不代表原生排版/编译通过。

参考：Apple HIG [Disclosure controls](https://developer.apple.com/design/human-interface-guidelines/disclosure-controls)、[Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables)、[Layout](https://developer.apple.com/design/human-interface-guidelines/layout)。
