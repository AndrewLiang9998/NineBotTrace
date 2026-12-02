# NineBotTrace · 引用、署名与再使用说明

> 当前版本：B102 独立授权重构候选（v0.9.74 / Build 102）；原生 Apple SDK 与实车验证仍须完成。


## 1. 请明确标注来源

对 NineBotTrace 的转载、二次开发、论文、演示文稿、短视频教程、评测、项目介绍或公开技术成果，建议清楚标注原项目及版本；许可证要求的版权通知应保留。

**推荐格式：**

> 来源：AndrewLiang9998，*NineBotTrace*（v0.9.74 / B102），GitHub：https://github.com/AndrewLiang9998/NineBotTrace （访问日期：YYYY-MM-DD）。如有修改，请注明“基于 NineBotTrace 修改，非原项目正式发布”。

**英文格式：**

> Based on **NineBotTrace**, maintained by **AndrewLiang9998**, v0.9.74 (B102), source: https://github.com/AndrewLiang9998/NineBotTrace (accessed YYYY-MM-DD). Modified version; not an official upstream release.

## 2. 不得模糊已验证与未验证的范围

- B65 对特定测试车辆的**五个按键**观察已形成研究证据；这是历史实车结果。
- `AC Back / 0x80` 仍是设备描述符推导的返回键候选，**不是已经收到的实体返回报文**。
- R14 B77 的广播、投屏、本轮采集、统一导出与来源保护属于源码实现及既有回归成果，**不是本版已通过实车或 Apple SDK 安装的证明**。
- 请勿把网页 `popstate`、媒体音量变化、手动确认或 GATT 成功订阅单独宣传为车辆返回键成功。

## 3. 引用不等于授权

`CITATION.cff` 是用于生成规范引文的项目元数据。**它不构成软件许可证，也不能强制所有仅浏览或私下使用的人公开署名。**

B102 已补齐根目录 AGPL-3.0 许可文本与来源说明，作为拟公开发布的许可候选。分发须遵守适用许可证的版权通知与源码义务；第三方依赖及素材仍受各自条款约束，公开前须核实权利。推荐引用格式不是额外的许可限制。

## 4. 来源保护与验证

App 首页、关于页与新生成的统一证据包声明原项目、公开维护者与版本。构建前 `Tools/verify_scope.py` 核对身份，打包后 `Tools/verify_app_product.py` 核对应用元数据。此机制是可审核的来源保留，不是远程许可、不可删除水印或数字签名；重新编译修改版可以改变它。不得以来源字段或 SHA-256 校验冒充官方发布签名。删除署名不应造成正在采集的数据丢失。详见 Documentation/OPEN_SOURCE_RELEASE.md。

## 5. 项目身份与说明

- 仓库：https://github.com/AndrewLiang9998/NineBotTrace
- 维护者／公开署名：**AndrewLiang9998**
- 当前整合版：**NineBotTrace NoRoot v0.9.74 / Build 102**
- 对应研究范围：iPhone 公开输入与蓝牙观察、用户系统日志导入、仪表投屏背景条件、证据包整理与检验
- 非九号官方产品；不代表 Apple、Segway-Ninebot 或任何设备厂商立场。

GitHub 支持在根目录放置 `CITATION.cff`；对有权限浏览本仓库的用户，会在仓库页面提供 **Cite this repository**。如果仓库仍是私有，外部用户无法直接打开此链接，需要仓库所有者决定是否开放访问。

## English summary

For reuse, follow the applicable license and retain required copyright notices. Project citation is recommended; no extra restrictions are imposed by the citation guidance. See the proposed AGPL-3.0 license and the third-party notices. Source checks and declared generator identity are not unremovable watermarks, digital signatures or remote licensing.


B83 复用 NineBotPlay 用户提供的 B119 组件，保留 AGPLv3 许可文本与来源。对外发行前须解决整体许可兼容性与源代码义务；参见 [Reuse](Verification/B83/Reuse.md)。

### B94 research references (architecture, not bundled dependencies)

- BobMcGlobus/ha-ninebot and zyfzsi/NinebotDash — transport compatibility and vehicle-profile separation.
- nordicsemi/IOS-CoreBluetooth-Mock and google/bumble — separate framework/protocol test boundaries; neither library is linked or run by B94.
- libimobiledevice/idevicebtlogger — optional external utility, not redistributed.
- patman15/aiobmsble and syssi/esphome-jk-bms — source-specific telemetry normalization concepts, no copied device drivers.
- groue/GRDB.swift — independent transactional indexing concept; no GRDB dependency.

See [current desktop tooling and upstream references](Documentation/B95_Companion.md) for links and verification boundaries. Existing upstream licensing and source attribution remain unchanged. GRDB and esphome-jk-bms remain architecture references only, not bundled runtime dependencies.

## B95 第三方材料

ANT 状态回包测试数据来自 patman15/aiobmsble 0.33.0。来源、许可文本、运行时可选的 Bleak 版本，以及两个独立的 BLE 测试依赖列于[桌面工具与开源来源](Documentation/B95_Companion.md)。

B99 直接复用用户提供的 NineBotPlay B146 `VehicleWake` 中的协议和认证候选管理源码；原许可与来源说明保留。详见 [B99 验收](Verification/B99/ACCEPTANCE.md)。
