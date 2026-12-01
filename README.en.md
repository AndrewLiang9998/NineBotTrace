# NineBotTrace — vehicle diagnostics and evidence capture

> Current build: B97-R2 slim source edition (v0.9.69 / Build 97). B96 UI and B95 capture core are unchanged. Native Apple SDK build verification remains required.


**NoRoot · v0.9.69 / Build 97 · iPhone · iOS 17+**

[中文](README.md) · [Features](Documentation/Features.en.md) · [User guide](Documentation/UserGuide.en.md) · [Attribution](ATTRIBUTION.md)

B96 improves the user-facing workflow without changing the B95 BLE, credential, storage, or telemetry protocol. Speed and handlebar capture have distinct home entries; engineering details are collapsed by default. The app UI uses Chinese labels. [Interactive B96 UI demonstration](Documentation/preview/index.html) is synthetic and does not connect to hardware.

## Speed capture

Park safely, power on and enable Bluetooth. The remembered authorized vehicle opens the speed connection flow automatically by default; disable this in Connection settings if desired. Select your own MMAX2 and approve the first authorization; press P only when instructed. After verified connection, tap **下一步 · 停车测试** (stationary test), then **下一步 · 骑行采集** (ride capture), then **下一步 · 存储到文件** (save to Files). Default duration 3 minutes; choose 30 or 120 minutes while parked. Secure the phone, wait for the ride-ready instruction, keep the app foreground and do not touch it while moving. Early stop requires confirmation that you are parked. Data is saved locally before export; cancelling the file picker retains the local archive.

Target BLE polling rates span 2–50 Hz, automatically tested. Three motion streams request 100 Hz each; neither rate is a guarantee of actual delivery or controller refresh. Segmented capture has a 1 GiB session limit and may end early on storage issues. Advanced diagnostics retains source counts, observed rates, timeouts, host-side RTT and write metrics. [B96 usage](Documentation/UserGuide.en.md).

## Other tools

Handlebar capture, Back-key comparison, advertisements, accessible GATT notifications, projection context, authorized endpoint comparison, user-supplied system logs and PKLG analysis remain available. Use separate sessions, follow contextual help, and consolidate files in Records. Manual marks, self-tests and absent coverage are not physical evidence.

## Source maintenance

This slim edition retains the active app, current guides, current demo, required attribution/licenses and executable verification. Superseded standalone test drivers, historical designs, duplicated guides, old patch tooling and generated logs are outside the working tree. Legacy evidence readers and active regressions are retained. Keep generated output in `build/` or Actions artifacts.

## Build and verification

B97-R2 build-entry revision: `--device` checks both configurations, `--release` checks iPhoneOS Release only. Logs are collected in `build/native-compile-*/CompileDiagnostics.zip`. Native Apple compilation is not verified.

Open `NineBotTrace.xcodeproj` on macOS with Xcode 16+ (Swift 6 or newer compiler, Swift 5 language mode), configure signing using the same team and bundle ID to preserve access to existing evidence where possible, and install on iOS 17+. An unsigned IPA is not an installable signed product. Back up evidence before upgrading.

```sh
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
bash Native-Compile-Check.command --release
bash Tools/build_iphoneos.sh
bash Tools/verify_macos_release.sh build/apple-verification
```

[Current verification](Verification/README.md) · [Desktop and external HCI/BMS commands](Documentation/B95_Companion.md). Keep using the versioned `Tools/analyze_b95_speed.py` for B96 archives of the same schema. No unrestricted system HCI capture or other-app packet capture is promised; use authorized external diagnostics. Location-derived data, timestamps and vehicle IDs can be sensitive. The project is independent and not an official Ninebot product. Preserve source attribution and existing licenses.
