# B108 illustrated user guide — v0.9.80 / Build 108

B108 retains B104 authorization safety and B97-R4 evidence format. Only operate your own or authorized vehicle; park before interacting.

Screens below are browser demonstration captures aligned to B108, with synthetic data, not iPhone screenshots. [Interactive demo](preview/index.html).

## Speed capture (four stages)

![Home](images/b108/home.png)

**Connect.** Park safely, power on, enable Bluetooth and select Start speed capture (开始车速采集). Remembered authorization opens connection-only verification by default; Tools → Connection and feedback settings (连接与反馈设置) contains the launch auto-connect toggle; the connection-only entry is on the Capture home. Select your own MMAX2, confirm the profile if needed, and press P once only when prompted. Wait for the four readiness statuses. Normal timeout: retry connection, not credential deletion.

![Verified connection demo](images/b108/ready.png)

**Stationary test.** Once explicitly selected speed capture verifies connection and storage, the stationary test begins automatically; keep still and grant required permissions. Automatic rate selection and validation run without manual Hz configuration. If a sensor is missing, retry or retain partial evidence as prompted.

![Duration demo](images/b108/duration.png)

**Ride.** Default 3 minutes; select 30 or 120 minutes while parked. Secure phone, tap 下一步 · 骑行采集 and wait for the actual ride instruction. Keep app in foreground and do not operate the phone while moving. It auto-stops at the selected duration; early ending requires parking and confirming. A background/lock interruption or storage problem may stop the run while retaining existing data.

![Ride demo](images/b108/ride.png)

The live screen distinguishes fresh OEM speed from missing data (—), countdown, sensor state and storage health. Advanced diagnostics includes host-side RTT, counts and actual observed frequencies. On BLE loss the phone attempts recovery; phone-only mode explicitly marks vehicle speed unavailable. No added sound/vibration during riding.

**Export.** Wait for local saving and ZIP verification, then tap 下一步 · 存储到文件 or share. Cancelling the file picker keeps the local archive. If only ZIP generation fails after original data is sealed, retry it from Records without preventing a new healthy connection. Protect unsealed data first. Partial evidence can be useful; never equate ZIP integrity with physical measurement accuracy.

![Result demo](images/b108/result.png)

## Handlebar, tools and records

After seven prompted handlebar groups, the normal route automatically saves and prepares a local ZIP. Optional phone-speed and projection comparison are separate; stop safely and save any active supplemental run first. Tools are grouped by capture, logs/network, settings, history and Mac guidance. Records hide normal associated raw streams by default; incomplete or orphaned records remain visible. Select individual files or export the latest exportable record, with related session data included. Manage records separately with confirmation and protection.

![Handlebar](images/b108/keys.png)
![Tools](images/b108/tools.png)
![Records](images/b108/records.png)

### R4 evidence interpretation

Keep OEM BLE, GPS comparison and motion streams independent. Queue admission is not durable storage; a sealed archive is not calibration. A stale OEM reading is shown as unavailable. Ride normally and safely, including a stop, gentle acceleration, steady travel and deceleration where appropriate; do not exceed safe or legal speeds. Export the full ZIP rather than the bounded phone preview. The desktop analyzer reconciles segments, sequences, valid send times and terminal events. Unknown loss, unsealed data or invalid request accounting yields an unknown completeness ratio. Strict GPS comparisons require explicit non-simulated, non-accessory provenance, precise permission, horizontal accuracy ≤30 m, speed accuracy ≤2 m/s and sample age 0–2 s. Unknown sources remain in originals. Cross-link overlaps and uncertain clocks block strict time alignment. Nearest comparison (250 ms) and locally steady subsets (bracketed host receipts within 100 ms on both sides, slope ≤1.5 km/h/s, adjacent difference ≤0.15 km/h) are reported separately without extrapolation. These are engineering filters, not absolute calibration or controller-internal timing evidence.

## Other tasks

Handlebar: park, confirm system media connection, follow the actual physical-key prompts, save. Specialist tools include Back comparison and batch plans. Advanced tools include full capture, advertisements, accessible GATT, projection context, authorized network checks, system logs and feedback settings. Use independent sessions and preserve zero-result observations. Import own matching system logs via Records, using [Apple Profiles and Logs](https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios). Export selected evidence, review privacy, and send only to trusted recipients.

[Desktop analysis](B95_Companion.md) · [Current verification](../Verification/README.md). Retired guides and screenshots are outside the current source tree.

### Advanced tools (B108)

Choose a category in Tools & Settings to open a separate short task list. Radio: discover, select your own device, then record and save automatically (default 60 seconds). GATT: select characteristics explicitly and save before leaving. Projection: one actual display confirmation automatically saves, with phone clues collapsed. PKLG: integrity and count first, expand details/preview if needed. Network: owner-authorized single endpoint, confirm separately before and after. Settings and history have their own pages. Browser screenshots are synthetic.

### B108 state-driven interaction motion

Blue rings mean a task is actively waiting or observing, not a successful connection. Five link markers reflect verified stages. A 2× cue denotes a center-key double press; the three indicators represent cue windows, not detected physical presses. Candidate callback counts reflect actual observation. A success mark indicates a verified stage or validated local ZIP, not a calibration result. Reduce Motion disables repetitive/custom scale motion. No new riding haptics or speed interpolation. See [UI/UX motion specification](UIUX-Motion.md).
