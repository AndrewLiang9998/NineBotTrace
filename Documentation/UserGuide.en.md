# B97 illustrated user guide — v0.9.69 / Build 97

> Current build: B97-R2 slim source edition (v0.9.69 / Build 97). B96 UI and B95 capture core are unchanged. Native Apple SDK build verification remains required.


[Home](../README.en.md) · [中文](图文使用指南.md) · [Features](Features.en.md)

Screens below are browser demonstration captures aligned to B96, with synthetic data, not iPhone screenshots. [Interactive demo](preview/index.html).

## Speed capture (four stages)

![Home](images/b96/home.png)

**Connect.** Park safely, power on, enable Bluetooth and select Start speed capture (开始车速采集). Remembered authorization auto-connects by default; Connection settings (连接设置) includes the toggle and connection-only entry. Select your own MMAX2, confirm the profile if needed, and press P once only when prompted. Wait for the four readiness statuses. Normal timeout: retry connection, not credential deletion.

![Verified connection demo](images/b96/ready.png)

**Stationary test.** Tap 下一步 · 停车测试, keep still and grant required permissions. Automatic rate selection and validation run without manual Hz configuration. If a sensor is missing, retry or retain partial evidence as prompted.

![Duration demo](images/b96/duration.png)

**Ride.** Default 3 minutes; select 30 or 120 minutes while parked. Secure phone, tap 下一步 · 骑行采集 and wait for the actual ride instruction. Keep app in foreground and do not operate the phone while moving. It auto-stops at the selected duration; early ending requires parking and confirming. A background/lock interruption or storage problem may stop the run while retaining existing data.

![Ride demo](images/b96/ride.png)

The live screen distinguishes fresh OEM speed from missing data (—), countdown, sensor state and storage health. Advanced diagnostics includes host-side RTT, counts and actual observed frequencies. On BLE loss the phone attempts recovery; phone-only mode explicitly marks vehicle speed unavailable. No added sound/vibration during riding.

**Export.** Wait for local saving and ZIP verification, then tap 下一步 · 存储到文件 or share. Cancelling the file picker keeps the local archive. If only ZIP generation fails after original data is sealed, retry it from Records without preventing a new healthy connection. Protect unsealed data first. Partial evidence can be useful; never equate ZIP integrity with physical measurement accuracy.

![Result demo](images/b96/result.png)

## Other tasks

Handlebar: park, confirm system media connection, follow the actual physical-key prompts, save. Specialist tools include Back comparison and batch plans. Advanced tools include full capture, advertisements, accessible GATT, projection context, authorized network checks, system logs and feedback settings. Use independent sessions and preserve zero-result observations. Import own matching system logs via Records, using [Apple Profiles and Logs](https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios). Export selected evidence, review privacy, and send only to trusted recipients.

[Desktop analysis](B95_Companion.md) · [Current verification](../Verification/README.md). Retired guides and screenshots are outside the current source tree.
