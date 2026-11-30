<div align="center">
<img src="Documentation/images/00-cover.jpg" width="100%" alt="NineBotTrace conceptual cover, not a device screenshot">

# NineBotTrace · MultiEndpoint R9

**Complex vehicle diagnostics, simplified into verifiable evidence.**

iOS NoRoot · SwiftUI / UIKit · Mac analysis · R9 Stability

[简体中文](README.md) · [Features](Documentation/Features.en.md) · [User guide](Documentation/UserGuide.en.md) · [Attribution](ATTRIBUTION.md)
</div>

## About

NineBotTrace is an independent non-jailbroken iPhone diagnostic research tool for Segway-Ninebot vehicle owners, developers and protocol researchers. It observes public iOS input and media callbacks, Bluetooth advertisements, accessible GATT notifications and projection context. Independent records and user-provided originals are organized into verifiable evidence bundles for desktop analysis.

The main branch integrates **v0.9.44 / Build 72 + MultiEndpoint-r9-stability**. Do not reapply older patches. R9 is a source candidate, not a signed or fully vehicle-validated IPA.

## Features

| Module | Purpose |
|---|---|
| One-tap handlebar capture | Public input/media callbacks, live counts, foreground coverage and haptics |
| Back and dashboard comparison | Separate known-key, Back, idle and operator-reported dashboard observations |
| GATT | Discovery, explicit notification subscription, raw notifications and session boundaries |
| BLE advertisements | Public fields and timing for a selected device |
| Combined capture / input and media | Guided connection, input, media and projection observations |
| Projection and network | Phone-visible state, reported display outcomes, authorized single-endpoint comparison |
| Evidence library | Search, selection, import, durable ZIP, SHA-256 verification and retryable sharing |
| Mac / Vehicle offline analysis | PKLG, PCAP, PCAPNG, application logs and authorized external records |

[Full features](Documentation/Features.en.md)

## Quick start

1. Park safely, power on your own vehicle and maintain its normal connection. Tap the blue start button.
2. Test a known working key, then Back. Observe actual callbacks, colors and haptics. Mark dashboard mode/reaction when useful.
3. Stop and save, open Records, and import same-session system logs if needed.
4. Select records, generate the evidence ZIP, then save it to Files or share it.

[Detailed instructions and troubleshooting](Documentation/UserGuide.en.md). English button names explain the corresponding Chinese UI; bilingual documentation does not imply English app localization.

## Installation

Requires a Mac, full Xcode, iOS 17+ and your own valid signing identity. Download main, open NineBotTrace.xcodeproj, select NineBotTrace and configure signing. Back up existing records before upgrading; do not uninstall merely to update.

Optional local commands:

```bash
bash Tools/build_iphoneos.sh
bash Tools/verify_macos_release.sh
```

No compilation or IPA generation is performed for this source publication.

## Desktop analysis

Run from the repository root, using a new output directory:

```bash
python3 MultiEndpoint/tools/audit_bundle.py "/path/to/evidence.zip" --out "/path/to/audit"
python3 MultiEndpoint/tools/audit_bundle.py "/path/to/evidence.zip" --out "/path/to/verify" --verify-only
```

[MultiEndpoint](MultiEndpoint/) contains offline tools, tests, synthetic examples and the original patch reference. Its historical patch instructions are not needed for integrated main.

## Evidence, safety and limits

Five classes of classic HID reports have been observed in historical vehicle captures. A1 01 80 is a descriptor-derived AC Back candidate; the physical Back key remains unconfirmed. Integrity, subscription success, self-tests and manual markers do not independently establish physical input. Non-root iOS is not a full system-wide capture tool. Supplement with [Apple Bluetooth diagnostics](https://developer.apple.com/bluetooth/) or [RVI network tracing](https://developer.apple.com/documentation/network/recording-a-packet-trace).

Root services, vendor SDK integration and live Vehicle-side hardware collection are not delivered. This is not a CarPlay receiver or a vehicle-control tool. Test only authorized devices while parked; do not bypass authentication. Data is local by default, and users choose when to share. Raw logs may contain sensitive identifiers.

The original R9 package reported 150/150 local and historical regression checks and 108/110 browser prototype paths completed (two timed out). These are historical results, not fresh build or device acceptance. [Publication status](Verification/R9-source-publication.md)

## Required citation and attribution

**All authorized users must retain the original project name, maintainer, version and repository link. Cite the project visibly in derivatives, authorized redistribution, articles, papers, tutorials, videos and shared research results:**

> AndrewLiang9998. *NineBotTrace · MultiEndpoint R9*, v0.9.44 (B72), R9 Stability. https://github.com/AndrewLiang9998/NineBotTrace

Identify modifications and do not present them as official upstream releases. See [ATTRIBUTION.md](ATTRIBUTION.md) and [CITATION.cff](CITATION.cff). Citation does not grant permission; no general open-source license is granted here.

NineBotTrace is not affiliated with Apple or Segway-Ninebot. Cover art is conceptual; older B72 illustrations and reports remain historical.
