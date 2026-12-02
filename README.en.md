# NineBotTrace — Vehicle Diagnostics & Evidence Capture

**B108 · v0.9.80 / Build 108 · NoRoot · iOS 17+**

[中文](README.md) · [Features](Documentation/Features.en.md) · [Illustrated user guide](Documentation/UserGuide.en.md) · [Architecture (Chinese)](Documentation/架构与数据能力.md) · [UI/UX motion specification](Documentation/UIUX-Motion.md) · [Attribution](ATTRIBUTION.md)

NineBotTrace is an independent diagnostics and evidence-capture tool for authorized vehicle owners and developers. Its connection and capture workflows do not require a jailbroken phone or an installed copy of Play. The focus is read-only observation, evidence integrity and analysis, not changing vehicle power or control parameters. B108 is the frozen development baseline for this phase, a release candidate rather than a hardware-verified stable release.

![B108 home — synthetic browser screenshot, not a device screenshot](Documentation/images/b108/home.png)

[Interactive B108 UI demonstration](Documentation/preview/index.html) uses synthetic data and does not connect to hardware. Download the HTML and open it locally if the repository preview does not execute scripts.

## Features

| Task | B108 capability |
|---|---|
| Independent vehicle connection | Saved authorization, owner-approved first authorization and unfinished-authorization recovery; PRE/SET/AUTH, vehicle identity isolation and fresh-link validation |
| OEM speed evidence | MMAX2 candidate profile, automatic stationary rate selection, independent GPS and three motion streams, segmented recording and comparison |
| Guided handlebar capture | Seven timed cue groups covering direction, confirmation, double press and Back; automatic progression and local ZIP preparation; preserve zero-callback observations |
| Specialist diagnostics | Advertisements, accessible GATT notifications, projection observations, authorized endpoint comparison, user-supplied system logs and PKLG analysis |
| Records | Local originals, related files, import, recovery and export; single/multiple selection, select all, deselect all and confirmed deletion |
| Desktop companion | Segment integrity, request/response and time alignment, authorized external HCI evidence and supported read-only ANT BMS tools |

## Automated workflows and interaction motion

Two main tabs: Capture and Records. Direct entry for vehicle connection, OEM speed capture and handlebar capture; advanced tools use separate task lists. B108 retains B104 BLE identity and authorization isolation, B107 automated tasks and the B97-R4 evidence format.

State-driven press feedback, blue scanning rings, five link markers, direction and 2× cues, candidate callback feedback, progress and validated-save animations provide meaningful interaction. Dark mode and Reduce Motion are supported. No speed interpolation, distracting repetitive riding animations or additional riding haptics. Owner authorization, starting a ride, deleting and sharing still require explicit confirmation. Actual instrument display output requires one observation by the user.

| Connection state (simulated) | Handlebar interaction (simulated) |
|---|---|
| ![Connection](Documentation/images/b108/connection-motion.png) | ![Handlebar](Documentation/images/b108/keys-motion.png) |

## Verification status

Recorded B108 acceptance results: 65/65 browser journeys across five runs, 100/100 motion assertions, 8,200 Swift automation-policy assertions, Python 454 passed / one platform-specific skip, MultiEndpoint 92/92, and web 9/9. See [B108 acceptance](Verification/B108/ACCEPTANCE.md). Host and browser checks are not native iPhone builds or physical vehicle authentication tests. Native compilation, device interaction and real vehicle AUTH remain unverified; other vehicle profiles are not claimed to support active polling.

## Speed capture

Park safely, power on and enable Bluetooth. The remembered authorized vehicle opens the connection-only flow automatically by default; disable this in Tools → Connection and feedback settings if desired. Select your own MMAX2 and approve the first authorization; press P only when instructed. After verified connection in the speed task, stationary testing starts automatically; then tap **下一步 · 骑行采集** (ride capture), then **下一步 · 存储到文件** (save to Files). Default duration 3 minutes; choose 30 or 120 minutes while parked. Secure the phone, wait for the ride-ready instruction, keep the app foreground and do not touch it while moving. Early stop requires confirmation that you are parked. Data is saved locally before export; cancelling the file picker retains the local archive.

Target BLE polling rates span 2–50 Hz, automatically tested. Three motion streams request 100 Hz each; neither rate is a guarantee of actual delivery or controller refresh. Segmented capture has a 1 GiB session limit and may end early on storage issues. Advanced diagnostics retains source counts, observed rates, timeouts, host-side RTT and write metrics. [B108 usage](Documentation/UserGuide.en.md).

### R4 evidence interpretation

Keep OEM BLE, GPS comparison and motion streams independent. Queue admission is not durable storage; a sealed archive is not calibration. A stale OEM reading is shown as unavailable. Ride normally and safely, including a stop, gentle acceleration, steady travel and deceleration where appropriate; do not exceed safe or legal speeds. Export the full ZIP rather than the bounded phone preview. The desktop analyzer reconciles segments, sequences, valid send times and terminal events. Unknown loss, unsealed data or invalid request accounting yields an unknown completeness ratio. Strict GPS comparisons require explicit non-simulated, non-accessory provenance, precise permission, horizontal accuracy ≤30 m, speed accuracy ≤2 m/s and sample age 0–2 s. Unknown sources remain in originals. Cross-link overlaps and uncertain clocks block strict time alignment. Nearest comparison (250 ms) and locally steady subsets (bracketed host receipts within 100 ms on both sides, slope ≤1.5 km/h/s, adjacent difference ≤0.15 km/h) are reported separately without extrapolation. These are engineering filters, not absolute calibration or controller-internal timing evidence.


## Other tools

Handlebar capture, Back-key comparison, advertisements, accessible GATT notifications, projection context, authorized endpoint comparison, user-supplied system logs and PKLG analysis remain available. Use separate sessions, follow contextual help, and consolidate files in Records. Manual marks, self-tests and absent coverage are not physical evidence.

## Source maintenance

This slim edition retains the active app, current guides, current demo, required attribution/licenses and executable verification. Superseded standalone test drivers, historical designs, duplicated guides, old patch tooling and generated logs are outside the working tree. Legacy evidence readers and active regressions are retained. Keep generated output in `build/` or Actions artifacts.

## Build and verification

B97-R2 build-entry revision: `--device` checks both configurations, `--release` checks iPhoneOS Release only. Logs are collected in `build/native-compile-*/CompileDiagnostics.zip`. R2 native App compilation passed; B108 is not yet Apple-build-verified.

Open `NineBotTrace.xcodeproj` on macOS with Xcode 16+ (Swift 6 or newer compiler, Swift 5 language mode), configure signing using the same team and bundle ID to preserve access to existing evidence where possible, and install on iOS 17+. An unsigned IPA is not an installable signed product. Back up evidence before upgrading.

```sh
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
bash Native-Compile-Check.command --release
bash Tools/build_iphoneos.sh
bash Tools/verify_macos_release.sh build/apple-verification
```

[Current verification](Verification/README.md) · [Desktop and external HCI/BMS commands](Documentation/B95_Companion.md). Keep using the versioned `Tools/analyze_b95_speed.py` for B96 archives of the same schema. No unrestricted system HCI capture or other-app packet capture is promised; use authorized external diagnostics. Location-derived data, timestamps and vehicle IDs can be sensitive. The project is independent and not an official Ninebot product. Preserve source attribution and existing licenses.

[Open-source release / 开源发布说明](Documentation/OPEN_SOURCE_RELEASE.md) · [B108](Verification/B108/ACCEPTANCE.md) · [B105 history](Verification/B105/ACCEPTANCE.md) · [B104 history](Verification/B104/ACCEPTANCE.md) · [历史 B103](Verification/B103/ACCEPTANCE.md)

