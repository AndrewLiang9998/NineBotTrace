# Companion 1.4.2 / Build 7 — 官方 SDK 响应实验室

## B44 当前操作（替代下方旧版说明）

1. 只使用厂商正式批准的 SDK 应用与本车授权资料。停车、保留原绑定，结束其他活跃控制会话。
2. 在主 App B44 开始研究会话，在“本轮操作记录”展开后复制会话 UUID。
3. 使用已实际链接官方模块的 Companion 1.4.2/B7。进入“官方 SDK 响应实验室”，粘贴 UUID、选择车辆信息或 IoT 信息查询。填入授权资料并确认，一次进程只执行一种只读查询；另一种查询需彻底退出重启后另做。
4. 注册、连接、查询调用之前保存对应节点，实际注册/连接成功回调及最终查询回调、失败/超时/取消均记录。请求节点表示本机准备调用，不证明无线发送。仅公开字段与数字错误码保存，不保存错误描述、凭据、私有报文或车辆标识。
5. 导出 `.nbtsdkjournal`；如果 App 中断，可在本机过程历史找回此前已落盘节点（不是完成证明）。主 App 正常结束或中断后，在统一研究证据页导入；严格核对 UUID 与时间窗。旧车辆查询 `.nbtsdk` 兼容输出保留。
6. 普通 fallback 安装包不含 SDK，不能调用。Mac 上安装固定版本官方依赖后执行严格构建脚本，或在私有 GitHub 仓库运行显式 `official-sdk.yml`；真实模块编译成功才输出独立 unsigned IPA，仍须签名安装及授权实测。此处没有声称已取得厂商授权或通过真机测试。

B44 将回调进入本 App 的时刻和主线程处理时刻分别保存；`callbackLatencyMS` 从本地请求记录算起（包含本地准备/保存等开销），并非 BLE 空口往返时间。时间戳不合法时不补造回调时间。主 App 统一证据包新增 `sdkTimeline`，只关联查询期间人工记录的观察节点，不表示指令造成仪表变化。

官方公开资料：<https://open.segwaydiscovery.com/documents/NBIoTBleKit/iOS/>；SDK 1.1.2 官方头文件：<https://github.com/NinebotMobileTeam/NBIoTBleKit-iOS/tree/1.1.2/NBIoTBleKit.framework/Headers>。

## 历史说明（以下保留旧版行为，当前以 B44 操作为准）

这是独立的 iOS 测试 App（非 Root 后端），不影响 NineBotTrace Root 的 Bundle ID、编译成员、权限或蓝色圆形入口。使用公开的 NBIoTBleKit 1.1.2 官方 SDK，按真实回调自动完成一次注册、连接和车辆信息只读查询；只导出实际查询结果。未取得授权时不得尝试连接，不使用示例、他人或从其他 App 取得的凭据。无车型白名单，不修改原车绑定，不支持任何控制命令。车主身份和厂商接口授权是不同的事项。

## 构建

1. 使用 Mac / Xcode 及 CocoaPods。确认厂商已批准本应用及本车的测试授权。
2. 进入本目录 `Tools/SDKSupport/ProbeApp`，在本机运行 `pod install`。此依赖固定为 1.1.2，官方发布页存在该标签，但当前 Linux 环境未执行依赖解析，不能保证当前 CocoaPods 索引或供应链可用。若解析失败，联系官方取得其受支持的发行包。不要使用不明来源 SDK。
3. 打开 `SDKProbe.xcworkspace`，选择 `SDKProbe` scheme 和物理 iPhone，选择自己的签名团队并 Build/Run。不要在此工程写入 SDK key 或车辆授权数据。若未链接 SDK，工程只显示不可用提示；模拟器也只显示该提示。未完成实际 macOS/Xcode/SDK 链接测试。
4. NineBotTrace Root 开始新一轮正常采集后，停车并保持原有绑定；确保没有其他活跃控制连接。切至此独立 App，只在本机填写**厂商为本应用和车辆正式颁发**的授权资料并确认停车。开始一次只读测试。每轮只能运行一次；重测时退出该独立 App 再打开。
5. 真实 SDK 回调成功时会提供 `.nbtsdk` 文件，可通过系统分享菜单保存到本地文件。查询失败的真实回调也会导出失败结果。注册失败、连接失败、超时、取消、时间异常只显示独立失败阶段，不捏造“查询已完成”文件。返回 NineBotTrace，按实际观察结束本轮，导入该文件。原有系统 BLE 日志仍需单独导入。当前未验证实车，不将查询成功等同于投屏能力或独立控制授权。

数据范围仅五个公开车辆信息字段及查询起止时间、SDK 版本、结果；不读取其他 App、密钥库或日志载荷，不上传。输入在启动时清空 UI，转交官方 SDK 后释放本 App 持有的数据；不能承诺第三方 SDK 内部如何保存数据。请遵循厂商数据使用条款。没有自动重连、控制指令、会话重放或后台运行。Apple 系统 BLE 日志、Root UDP 工具和本功能是独立数据源。

## 验收

`sh Verification/run_authorized_sdk_state_tests.sh`（从主项目根目录）运行纯 Swift 生命周期测试，不链接厂商 SDK。`sh Verification/run_sdk_probe_test.sh` 验证现有 `.nbtsdk` 写入和桌面读取兼容。真实授权回调、官方依赖解析及真机运行仍为待验收。

## B36-r2 strict vendor build acceptance

The existing default CI step only compiles the no-module fallback. After installing the approved SDK dependencies, run `sh Tools/SDKSupport/ProbeApp/verify_vendor_build.sh` from the main project root on Mac. The gate checks the pinned dependency lock, builds the iPhoneOS workspace with `NBT_REQUIRE_VENDOR_SDK`, and rejects fallback compilation. It does not install anything, request secrets, or connect a device. A successful unsigned build is **not** a successful SDK registration or vehicle test. Linux reports BLOCKED.

## B36-r3 lifecycle audit

The companion rejects backwards wall-clock values even within drift tolerance and bounds absolute timestamps to the desktop reader's supported range. SDK results use protected atomic writes on iOS. These changes were tested with synthetic lifecycle events and local receipt generation; the iOS-specific write path and actual vendor module remain unverified.

## Companion 1.1 / Build 2 supplement

The same separate Xcode target now has three independent screens: the existing official read-only SDK query, an owner-controlled two-iPhone BLE fixture experiment, and a stationary display observation recorder. The last two work without the vendor module, after iOS build/sign/install. For the BLE experiment start one sender and one receiver; select the single fixture, wait for 40 frames, and use the receiver's local export. It is a deliberately synthetic protocol over real BLE, not a vehicle or HCI capture. The observation recorder records manual cold-start versus official-app baseline evidence only, no wake command. The main B37 Root app is unchanged. See `Verification/COMPANION11_ACCEPTANCE.md` and run `sh Verification/run_companion11_tests.sh` from repository root. The unsigned companion CI artifact is separate from the main B37 IPA and does not contain the vendor SDK. No actual Xcode or radio test has been executed in the Linux review environment.


## Previous Companion 1.2 / Build 3

Select the actual owner-confirmed instrument Wi-Fi address while the vehicle is parked and no other projection sender holds the port. Open “真实仪表控制通道测试”, confirm the conditions, and send once. The app sends one fixed projection heartbeat through a Wi-Fi-only UDP connection, records local submission, reply classification or timeout, and saves an exportable JSON receipt. It stops on page exit/background/inactive or after five seconds. No network scanning, retries, arbitrary packets or vehicle-state commands. 24-byte layouts are unconfirmed candidates. Replies are not independent wake evidence; target identity and owner's baseline are not independently authenticated. The current real wake API remains unconfirmed.

For full-fidelity HCI diagnostics of authorized devices, use Apple's PacketLogger Live Capture and its official logging profile on a connected Mac; retain original captures locally. The current Root helper and USB live monitor remain metadata-only, not a protected cross-app session interceptor. An HCI trace need not include full application-layer plaintext or complete radio traffic. Do not export authentication credentials or unrelated personal traffic.
