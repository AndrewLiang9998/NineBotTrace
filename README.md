# NineBotTrace 0.6.0 / Build 12 — 个人专用版

MMAX2 的 BLE 认证、仪表启动和保活分步采集工具。此版支持在 iPhone 上从 sysdiagnose 提取完整蓝牙日志，通过蜂窝网络或普通 Wi-Fi 直接上传到私有 AndrewLiang9998/NineBotTrace，同时保留本机原件。原有投屏与按键诊断继续可用。最低 iOS 17。

## 个人上传凭据

首次在完整日志上传页导入本机上传配置文件，凭据进入 iPhone 钥匙串（WhenUnlockedThisDeviceOnly，不同步），以后自动使用，无需反复粘贴。凭据不进入源码、安装包或诊断日志。配置文件只留本人设备，不提交仓库或转发；凭据失效时重新导入。UI 自动化测试显式使用 --ui-testing 禁用已保存凭据，不访问真实上传接口。

## 手机上怎么用

1. 通过自己的签名方式安装 Actions 生成的 unsigned iPhoneOS IPA。
2. 先按 [Apple Bluetooth 日志说明](https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios)准备系统日志。
3. 首页「MMAX2 认证、启动与保活采集」，选目标，填写车型/版本，跟随操作。
4. 每轮结束生成对应 sysdiagnose，存入「我的 iPhone」，回本轮页面「保留原始日志到本机」。
5. 点「上传完整蓝牙日志＋时间线到私有 GitHub」→「在手机提取并核验蓝牙日志」。第一次点「首次导入上传配置」选择本人配置文件；以后无需再导入。确认本轮数据→「上传 / 继续上传」。
6. 显示完整上传成功后，将成功页的目录链接交给分析者。通常不再需要用 Mac 解包或转发。

[完整中文采集说明](MMAX2_手机采集与Mac分析.md)

## 原始数据与传输

- 上传原始 .pklg 的全部字节，含未知记录、收发数据、时间戳和应用层密文；没有根据解析器或操作窗口裁剪。
- 只从 sysdiagnose 提取 regular .pklg 成员，不上传其他系统诊断文件，不按归档路径写文件。支持 USTAR、PAX path/size、GNU long name；不把符号链接作为日志。
- 原件复制上限单文件 2 GiB；手机解包展开上限 4 GiB，单个 .pklg 上限 256 MiB，每个归档至多64份。ZIP/logarchive 可本机保留，当前不能直接提取上传；请选择 Apple 的 .tar.gz/.tar 或 .pklg。超限、损坏、不支持时明确失败并保留原件。
- 每 512 KiB 原始字节编码成一个 .b64 文件，完整可逆，不是摘要。每块及整份原始日志均有 SHA-256；manifest 包含操作时间、时钟有效性和填写的车型/版本。编码与 API 请求封装增加流量。
- 固定私有仓库 ID，拒绝重定向；串行请求并按 [GitHub 官方建议](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api)间隔写入。限流后保留进度并等待，手动继续。
- raw-captures/<session UUID>/<manifest SHA-256>/ 存储分块，manifest.json 最后提交。没有 manifest 表示未完成；完成前必须验证回读。
- 重试核对已有同名文件，内容相同则跳过，不同则停止且不覆盖。写入回应丢失会读回确认。退出、切后台或网络中断可稍后重新打开本轮继续。
- 本机原件、准备包、成功回执均保留。没有自动清理；卸载 App 会丢失本机文件。系统完整原件排除备份，建议确认上传成功后自行保管。

## 分析与验证

分析者取得该私有目录后：

```sh
python3 Tools/restore_raw_capture.py raw-captures/SESSION/DIGEST restored-new
python3 Tools/analyze_raw_ble.py restored-new/bluetooth-000.pklg att-new.jsonl
```

还原工具先校验全部分块与整文件，再写入新目录，拒绝覆盖。分析工具保存完整固定 ATT 通道载荷，重组 ACL 分片，输出未知/缺失记录覆盖统计与重复载荷的间隔候选；结合 manifest 中 UTC 操作时间分析认证、启动、保活。输出含原始数据，同样仅限私下保管。EATT/其他通道明确计数，不冒充解析成功；应用层密文不会自动变成明文。

App 不能跨进程直接截获九号出行 BLE，依赖 Apple 系统日志导出。系统可能省略载荷；原始日志内是否包含完整认证、目标车辆身份与保活含义必须根据实车证据核对。本工具不发车辆指令、不连接 GATT、不解绑、不改车辆配置。此版解决采集和传输，不宣称独立启动仪表协议已完成。

Actions 执行共享 Swift Core 测试、Python 回归、iPhoneOS arm64 Release 编译、Simulator 编译及引导流程 UI 测试；构建成功后生成未签名 IPA。真实车辆、实际 iPhone 上传与系统日志覆盖度仍需实测。源码检查只检查已知主动操作入口，不证明无线零干扰。
