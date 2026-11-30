# NineBotTrace NoRoot R14 · 0.9.49 / B77

**精细反馈与原创来源专项验收 · 完整源码候选版**

## 1. 实际基线与变更范围

直接基于 R13 B76 FlowFeedback 完整交付 ZIP，修改 21 个已存在的完整工程文件。保留 19 项指南、三类采集任务、原始记录、统一导出、原有权限及旧版解析。逐项清单见 `verification/r14/modified_files.json`。累积补丁为 36 个文件、348 个编辑；本轮从 R13 直接修改并核对新回执，未重新取得 R2 原始提交并重放整个历史补丁。`ios_source/` 已包含全部修改，不需要重复应用补丁。

## 2. UI / UX 与流程修复

- 指引卡片采用统一的圆角、轻描边、图标及清晰的短标题；不需要浏览全部技术说明即可沿当前任务操作。保留 R13 任务与分步保存，不增加强制教程。
- 共享 SwiftUI 状态图标加入约 320ms 的路径绘制成功勾；根据 Reduce Motion 设置关闭动效；支持动态字号。文件被发现仅用蓝色文件确认提示，不标为已保存或实体按键成功。
- 实时输入反馈分开维护最近一次新增数据时间和动画节流时间；频繁数据不导致每条都振动，停止、清零、暂停时不显示过时的最近到达时间。既有原生数据触觉限频和两个独立开关保留。真实触觉效果需要 iPhone 验收。
- 统一 ZIP 导出现在按实际处理文件计数报告复制、ZIP 写入与收尾校验阶段。文件数不是耗时百分比；未知总量时显示等待。只有最终 ZIP 提交成功才显示准备就绪。取消后更换操作身份，迟到的进度不能影响新状态。不会删除原件。
- 任务确认和核对加入活动蓝牙/广播守卫，旧确认不能推进其他任务；广播持有显式扫描所有权直到最后保存成功或确认放弃；GATT 正常开始先检查活跃/恢复/保存阶段及广播占用。返回键实验增加广播守卫，GATT 系统恢复时仍遵循原有停止广播机制。上述为源码防护与局部回归，不是全机蓝牙独占、无冲突的实车证明。旧版与后台系统恢复仍需设备并发验收。

## 3. 原创来源保护

项目身份使用 `TraceProjectIdentity.current`（NineBotTrace、AndrewLiang9998、源仓库地址、0.9.49、77），首页低干扰来源入口及原生「关于与来源」支持复制完整引用、访问原仓库。Info.plist 增加作者、仓库与版权声明；文档与 CITATION.cff 统一版本；新 `EvidenceBundle-v1` 清单增加可选 generator，旧版清单没有字段时依旧可读。来源不改变原始文件，也不是数字签名或证明。

标准构建脚本在编译前运行 `Tools/verify_scope.py` 检查来源和版本、打包后运行 `Tools/verify_app_product.py` 检查产品元数据；在测试副本删除来源字段，前者拒绝通过；后者的实际生产资源测试新增缺失字段的反例。完整源码的检查逻辑仍可被修改，直接 Xcode 构建不等同于经过发布校验，不能承诺署名删不掉。不加入远程授权、强制联网、隐蔽停机、数据锁定或故障机制。不新增 LICENSE，不改变用户现有许可选择，不上传 GitHub，不生成官方发布签名。

## 4. 本轮实际执行结果

| 测试 | 发现/执行 | 通过 | 跳过 |
|---|---:|---:|---:|
| 外层 Python 回归（含实际可执行 Swift Foundation/C/JS 入口） | 268 | 242 | 26 |
| 完整工程 Tools 回归 | 341 | 341 | 0 |
| 历史兼容 | 17 | 17 | 0 |
| 返回键网页脚本（合成 DOM） | 9 | 9 | 0 |
| 合计（不重复累加复跑） | 635 | 609 | 26 |

各项最终失败为 0。新增测试实际编译运行 Swift 项目身份、旧清单解码、合法与乱序进度变化；校验删除来源字段的测试副本；生产片段一致性；所有权和时间戳源码检查。225 个完整工程文件生成回执通过，修改 Swift 文件语法检查通过，原生工程文件引用与资源检查通过，权限范围与来源检查通过。预览最终在 320×568、390×844、430×932 的 Chromium 实际页面执行任务、零结果、暂停续测、跳过、导入、本轮选择、三阶段打包、保存流程，通过 3/3；最后对更改的预览重复执行 13 项既有 DOM 测试，不重复计数。预览不是原生 UI；其文件计数是演示数据，不连接车辆、没有真实震动，也不生成真实采集包。全部日志见 `verification/r14/`，历史证据不算本轮测试。

## 5. 待执行的验收

26 项 macOS Foundation/CryptoKit 相关测试跳过；当前 Linux 环境无法执行 Apple SDK 编译、iPhone 签名安装、真实 UIKit/SwiftUI 画面与震动、蓝牙恢复/断开时序和实车验收。运行 `bash verify_on_mac.sh` 执行 Apple 环境验证，`bash build_on_mac.sh` 构建未签名包。用车辆停车状态，依次完成广播→保存→GATT→保存→返回键→综合采集→统一导出；检查失败恢复、锁屏、断连重连、系统蓝牙恢复、大字体、VoiceOver、减少动态效果。没有实车证据的按键不要标记已确认。此版本不是已签名或可直接安装的 IPA。

## 6. 参考标准

Apple HIG: https://developer.apple.com/design/human-interface-guidelines/feedback ; https://developer.apple.com/design/human-interface-guidelines/progress-indicators ; https://developer.apple.com/design/human-interface-guidelines/playing-haptics ; https://developer.apple.com/design/human-interface-guidelines/motion 。
GitHub 许可证: https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository 。GPLv3 §7 允许特定合理署名附加条款，但本轮不选定正式许可: https://www.gnu.org/licenses/gpl-3.0.en.html 。
