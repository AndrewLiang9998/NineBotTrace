# NineBotTrace · Vehicle Diagnostics & Evidence Capture

[简体中文](README.md) · [Features](Documentation/Features.en.md) · [User guide](Documentation/UserGuide.en.md) · [Attribution](ATTRIBUTION.md)

**NoRoot R14 · v0.9.49 / Build 77 · iPhone · iOS 17+**

NineBotTrace is an independent diagnostic and evidence collection tool for compatible Ninebot vehicles. It brings public handlebar input, Bluetooth advertisements, read-only GATT notifications, projection context, user-supplied system logs and offline analysis into one local evidence workflow. Follow the guided steps, save each result locally and export one verified bundle at the end. No jailbreak is required.

> Source candidate. This main-branch publication performs static preflight and browser-prototype checks only. No Xcode build, IPA generation, signing, installation or vehicle acceptance is claimed.

## Interface preview

![R14 Home, capture goals and live feedback](Documentation/images/r14/01-capture.jpg)

![R14 Bluetooth, projection and log tools](Documentation/images/r14/02-tools.jpg)

![R14 Evidence selection and staged ZIP export](Documentation/images/r14/03-export.jpg)

Rendered from the supplied interactive HTML prototype with demonstration data; these are not native iPhone screenshots. [Download and open the interactive preview locally](Documentation/preview/index.html). Actual iPhone haptics and animations remain to be tested on-device.

## Features

| Module | What it does |
| --- | --- |
| Handlebar and Back key | Records public keyboard, controller, pointer and media observations separately from manual dashboard markers |
| Guided round | Three goals: handlebar keys, projection/connectivity, or full capture; resume, skip and retry steps |
| Bluetooth advertisements | Retains selected authorized target's advertisement fields, RSSI, timestamps and bytes |
| Read-only GATT | Select an accessible peripheral and notification characteristics, establish baseline, record and finalize |
| Projection and network | Phone-side context and manual dashboard outcome; single authorized endpoint comparison |
| System logs | Retain user-provided PKLG, sysdiagnose, PCAP/PCAPNG and JSON originals for offline analysis |
| Evidence library | Select local records, validate originals, generate ZIP with staged progress, save/share and retry |
| Interaction | 19 contextual guides, real data counters, throttled haptics, animated checks and Reduce Motion support |

## Quick start

1. Park safely and power on your vehicle. Keep normal connections. Select a guided round on Home or start an individual handlebar capture.
2. Follow the current instruction. Stop and save locally, return to the task list, then confirm the relevant files or record no result / skip. Wait for Bluetooth and pending writes before switching tools.
3. Open Records, select this round's candidates, review the files, generate the ZIP and wait for verification. Save to Files or share once. Split oversized bundles when necessary.

[Detailed guide](Documentation/UserGuide.en.md) · [MMAX2 and Mac notes (Chinese)](MMAX2_手机采集与Mac分析.md)

## Build and verify

Open `NineBotTrace.xcodeproj` in full Xcode on macOS, select the NineBotTrace scheme and configure your development signing. Requires iOS 17+ SDK. Run the following only when appropriate:

```bash
python3 Tools/verify_xcode_project.py
python3 Tools/verify_scope.py
bash Tools/build_iphoneos.sh     # macOS, unsigned IPA only
bash Tools/verify_macos_release.sh build/apple-verification  # full Apple gates
```

An unsigned IPA is not a signed installable release. Offline utilities are in `Tools/` and `MultiEndpoint/`. See [publication preflight](Verification/R14-publication.md) for the actual verification scope; historical tests do not certify this build.

## Scope and privacy

NoRoot observes only events iOS delivers to this app and logs the user provides. Manual marks, candidate packets, file checks and confirmed physical keys are different evidence levels. Historical five-key observations do not establish all-model compatibility; Back `0x80` is still a candidate. No full-device real-time HCI capture, unrestricted cross-app interception, or independent dashboard wake-up is claimed. NineBotPlay is a separate project.

Test only your own or authorized vehicles while parked. Original logs may contain sensitive data. Keep or share them only with authorized recipients. Capture and export are local; the optional legacy summary upload requires confirmation.

## Origin, citation and rights

**AndrewLiang9998 / NineBotTrace** · https://github.com/AndrewLiang9998/NineBotTrace

For authorized reuse, redistribution, modified versions, publications and demonstrations, preserve the upstream attribution and identify modifications. The app and evidence manifest declare the original project, with source/build checks. These are not unremovable watermarks or digital signatures. `CITATION.cff` provides citation metadata, not a software license. Existing copyright and licensing terms remain unchanged; see [ATTRIBUTION.md](ATTRIBUTION.md). This is not an official Ninebot product.
