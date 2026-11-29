# B67 返回键专项实验与使用说明

版本：0.9.39 / Build 67。底版：用户提供的 `NineBotTrace-NoRoot-B66.zip`。

这版新增三个方向的可观察能力：实验窗口事件分发、WebKit 返回相关事件、投屏状态对照。GATT 采集、保存、历史、完整性校验和分析器保持 B66 原样。现有 17 类媒体命令保留。

## 能证明什么

此版本记录“哪个公开接口在什么时间给了 App 什么事件”。窗口回调、网页事件或用户确认，都不会自动被写成“已确认车把实体返回”。若按键未由车辆发送，或在 iOS 进入 App 之前被处理，这些 App 内接口无法创造缺失的数据。

| 记录来源 | 记录内容 | 解释边界 |
| --- | --- | --- |
| windowDispatch | `UIWindow.sendEvent` 中的原始按键时间、阶段、非文本导航键、指针按钮掩码 | 仅显式实验窗口；不监听系统或其他 App |
| responder / keyCommand | 视图按键和可选优先 Escape、⌘[、⌘← | 优先快捷键默认关闭，开启后处理行为可能不同 |
| webkit | 导航键、鼠标附加键、pointer、popstate、hashchange、导航委托 | `popstate` 仅表示历史变化；软件自检单独标记 |
| GameController | 键盘导航键、控制器按钮、鼠标辅助键、移动及滚轮 | 依赖 iOS 是否公开该设备；移动／滚轮作为上下文 |
| media | 保留 17 类命令、音量、路由和音频提示 | 中断／其他 App 音频开始结束不计按键 |
| projectionMarkers | 用户观察的仪表出画状态与系统线索 | 系统录屏、镜像和音频路由不等于九号投屏成功 |

## 入口与准备

1. 停车通电，保持车辆与 iPhone 正常连接。确认安装的是 `0.9.39 / B67`。
2. 主采集结束后，打开 `记录与工具 → 返回键专项实验 → 打开返回键实验窗口`。
3. 先结束 GATT 直连实验。若系统恢复了另一个 GATT 会话，返回实验会停止并保存，不会擅自断开或修改其文件。
4. 如需同时对照系统蓝牙日志，按 Apple 官方说明开启 Bluetooth 日志；它与本实验是不同的数据来源，时间偏移需要正对照校准。

## A. App 内事件分发实验

选择“UIKit 分发”和“本 App 前台”，按真实仪表页面选择主页、音乐页、菜单页等状态。轻点灰色观察区，确认显示已取得焦点。

推荐顺序：先对已知有效的“上”或“确认”做三次，再对“返回”做三次，再重复正对照。正对照用来判断这一组的输入通道是否实际可用。

开始后有 2 秒准备时间。短按、双击每次观察 3 秒；长按每次观察 4 秒，按住约 2 秒再松开。每组 3 次，中间 1.5 秒间隔。只有实际完成三次才点击确认；没有完成请取消。

优先快捷键默认关闭。先完成默认组，再打开优先选项做独立组。优先选项只在 UIKit 面板生效，元数据会保留这个差异。

若打开 60 秒媒体对照，开始组时至少还需 20 秒；不足会提示先续时。续时会确保有限音轨能覆盖新窗口，保留主动暂停状态，不会开启无限循环或后台保活。

## B. WebKit 返回实验

切换“WebKit 返回”。页面完全来自 App 内的 HTML，不访问网络，不使用浏览器账号或网站内容。

每次开始前台按键组都会重新建立本地页面和 16 个可回退历史位置。这样三次短按、三次双击都不会仅因历史耗尽而漏掉后面的导航变化。页面准备后尝试取得焦点；若提示等待焦点，轻点网页，取得后自动开始倒计时。

可以先按“软件回退自检”验证页面历史和消息桥。自检以及其延迟回调始终标记 `softwareSelfTest`，直到网页重建；自检数量不进入物理按键判断。切回 UIKit 不会继续被网页自检状态锁住。

观察 `BrowserBack`、Escape、菜单键及鼠标附加键，是为了发现可能的系统映射。不能预设车把 Consumer AC Back 一定等于键盘 Escape，也不能预设它一定变成鼠标 button 3。Safari/WebKit 版本不同，能到达网页的事件可能不同。

网页历史耗尽、网页进程退出、加载失败或焦点丢失都会被记录；受影响的前台组不会悄悄标成有效。页面手指前后滑动导航关闭，以减少测试干扰。

## C. 投屏状态实验

建议比较三个状态：未投屏、仪表已经出画、结束投屏。每次用“标记投屏状态”记录本人实际看到的结果，并选择对应仪表模式，再分别测试正对照与返回。

如果官方投屏要求九号 App 留在前台，选择“官方 App 时段”。本实验会先保存三次绝对时间：从开始后 20 秒进入第一次 5 秒窗口，之后间隔 5 秒进行第二、第三次。按手机本地时间表操作，返回本页后确认是否完成。

**这些时段始终标为 `externalPlanned`。** 切去其他 App 后，本工具不会把预定时段描述为已经监听到了按键。实际线索来自用户主动导入的系统日志，以及回来后可见的状态。

计划期间保持手机唤醒；锁屏深睡或系统时间变化可能使单调时钟与墙上时钟不一致，此时实验会保守结束并保存。不要一边做同一组，一边更换仪表页面或辅助功能设置；要比较设置时另建一组。

## 保存、导出与离线分析

实验使用独立本机目录，约每 2 秒保存有界 JSON 快照，并在关键状态转换时请求保存。关闭等待最后一次写入结果；保存失败会保留窗口供重试。本机已保存的实验可在入口列表重新分享，滑动可删除本人选中的记录。

导出生成独立快照，分享期间不会被继续采集覆盖。最多保留 4,096 条事件、48 组、256 段覆盖、128 个投屏标记；发生裁剪或输入队列溢出会记录计数。已知丢弃不能被解释成“没有信号”。一次实验最长 30 分钟，最多保留 64 份正式记录。

每组记录实际来源、模式、面板、优先选项、短按／长按／双击、前台／计划范围和投屏状态。UIKit 使用原始事件 uptime；WebKit 记录 DOM 原时刻并转换到同一时间轴。无法可靠转换的网页输入降为上下文。

```bash
# 仅分析新实验，不需要主报告或系统日志
python3 Tools/analyze_return_key.py --lab return-lab-xxxxxxxx.json

# 加入已通过正对照核验时间偏移的 PacketLogger 日志
python3 Tools/analyze_return_key.py --lab return-lab-xxxxxxxx.json \
  --pklg bluetooth.pklg --clock-offset <秒数>

# 需要时再加入原主报告和成熟 GATT 文件
python3 Tools/analyze_return_key.py --lab return-lab-xxxxxxxx.json \
  --report diagnostic-summary.json --gatt ninebot-gatt-xxxxxxxx.jsonl
```

偏移值表示“加到 PKLG 时间戳上的秒数”，不能直接把上一轮的时区校准值套到所有文件。分析器按文件、连接句柄及连接代次分来源；旋转日志不会继承另一个文件的通道确认。固定 HID 布局中的返回位只列为候选，不自动认定对应某辆车的实体返回。

## 构建与验证

部署目标仍为 iOS 17。快速构建：

```bash
bash Tools/build_iphoneos.sh
```

完整 Apple 验收需要 Mac 的完整 Xcode、iPhoneOS 与 Simulator SDK（均至少 17，主次版本匹配）、相应 iPhone 模拟器 runtime、Python 3.12+、Node.js 18+：

```bash
bash Tools/verify_macos_release.sh
```

脚本只创建／删除自己的临时模拟器，不擦除已有设备。版本和 IPA 名称从源 Info.plist 获取，构建产物必须包含新增 HTML 和原有资源。个人签名与实机安装另由 Xcode 完成。

本轮已执行的测试及未执行的 Apple SDK／实机项目，见 `Verification/验收报告.md`。源码检查、Linux Core 测试和模拟 DOM 行为测试不能替代 iPhone 的真实 WKWebView、音频、蓝牙与车把测试。

## 官方依据

- Apple UIWindow.sendEvent：https://developer.apple.com/documentation/uikit/uiwindow/sendevent(_:)
- Apple UIEvent 对象生命周期：https://developer.apple.com/documentation/uikit/uievent
- Apple UIPress.timestamp：https://developer.apple.com/documentation/uikit/uipress/timestamp
- Apple UIEvent.ButtonMask：https://developer.apple.com/documentation/uikit/uievent/buttonmask-swift.struct
- WebKit Safari 26.4 辅助鼠标按钮：https://webkit.org/blog/17862/webkit-features-for-safari-26-4/
- Apple 次要音频提示：https://developer.apple.com/documentation/avfaudio/avaudiosession/silencesecondaryaudiohintnotification
- Apple sceneCaptureState：https://developer.apple.com/documentation/uikit/uitraitcollection/scenecapturestate

这些资料确认公开接口的意义和边界，不构成九号车辆返回键在本机固件上一定上报的证明。
