# NineBotTrace · 引用、署名与再使用说明

## 1. 请明确标注来源

对 NineBotTrace 的**已获授权**转载、二次开发、论文、演示文稿、短视频教程、评测、项目介绍或公开技术成果，应当在显著位置标注原项目及版本，不能只写“网络开源代码”或把作者改成自己。

**推荐格式：**

> 来源：AndrewLiang9998，*NineBotTrace · DataStudio*（v0.9.44 / B72），GitHub：https://github.com/AndrewLiang9998/NineBotTrace （访问日期：YYYY-MM-DD）。如有修改，请注明“基于 NineBotTrace 修改，非原项目正式发布”。

**英文格式：**

> Based on **NineBotTrace · DataStudio**, maintained by **AndrewLiang9998**, v0.9.44 (B72), source: https://github.com/AndrewLiang9998/NineBotTrace (accessed YYYY-MM-DD). Modified version; not an official upstream release.

## 2. 不得模糊已验证与未验证的范围

- B65 对特定测试车辆的**五个按键**观察已形成研究证据；这是历史实车结果。
- `AC Back / 0x80` 仍是设备描述符推导的返回键候选，**不是已经收到的实体返回报文**。
- B72 的新增广播／投屏／统一导出是源码实现及测试成果，**不是 B72 已通过实车或 Apple SDK 安装的证明**。
- 请勿把网页 `popstate`、媒体音量变化、手动确认或 GATT 成功订阅单独宣传为车辆返回键成功。

## 3. 引用不等于授权

`CITATION.cff` 是用于生成规范引文的项目元数据。**它不构成软件许可证，也不能强制所有仅浏览或私下使用的人公开署名。**

当前仓库没有另行发布通用开源许可证；除适用法律及平台条款允许的事项外，复制、改编、再分发应事先取得权利人授权。若以后选定正式许可，请同时遵守许可中的版权通知、再分发和署名义务。第三方依赖及素材仍受各自条款约束。

## 4. 项目身份与说明

- 仓库：https://github.com/AndrewLiang9998/NineBotTrace
- 维护者／公开署名：**AndrewLiang9998**
- 当前整合版：**NineBotTrace NoRoot v0.9.44 / Build 72**
- 对应研究范围：iPhone 公开输入与蓝牙观察、用户系统日志导入、仪表投屏背景条件、证据包整理与检验
- 非九号官方产品；不代表 Apple、Segway-Ninebot 或任何设备厂商立场。

GitHub 支持在根目录放置 `CITATION.cff`；对有权限浏览本仓库的用户，会在仓库页面提供 **Cite this repository**。如果仓库仍是私有，外部用户无法直接打开此链接，需要仓库所有者决定是否开放访问。
