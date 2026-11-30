# NineBotTrace · Vehicle Diagnostics & Evidence Capture

[简体中文](README.md) · [Features](Documentation/Features.en.md) · [User guide](Documentation/UserGuide.en.md) · [Attribution](ATTRIBUTION.md)

**NoRoot R14 · v0.9.60 / Build 88 · iPhone · iOS 17+**

NineBotTrace is an independent diagnostic and evidence collection tool for compatible Ninebot vehicles. It brings public handlebar input, Bluetooth advertisements, read-only GATT notifications, projection context, user-supplied system logs and offline analysis into one local evidence workflow. Follow the guided steps, save each result locally and export one verified bundle at the end. No jailbreak is required.

> B88 extends B87 with continuous JSONL recording, separate queued/written/durable counts, raw accelerometer and gyroscope streams, an isolated BLE I/O queue, bounded rate discovery through 50 Hz, 30-second confirmation and 180-second rides. Actual source rates, missing data and storage failures remain explicit. See `Verification/B88/ACCEPTANCE.md` for observed verification, not a physical-device certification.

A standard CSC wheel reference can be configured once and then collected automatically. No reference hardware is required for the normal workflow. Geographic coordinates and pairing credentials are not exported; optional relative displacement is still location-related data.

## Historical R14 prototype (not the B88 interface)

![R14 Home, capture goals and live feedback](Documentation/images/r14/01-capture.jpg)

![R14 Bluetooth, projection and log tools](Documentation/images/r14/02-tools.jpg)

![R14 Evidence selection and staged ZIP export](Documentation/images/r14/03-export.jpg)

Rendered from the supplied interactive HTML prototype with demonstration data; these are not native iPhone screenshots. [Download and open the interactive preview locally](Documentation/preview/index.html). Actual iPhone haptics and animations remain to be tested on-device.

## Features

| Module | What it does |
| --- | --- |
| Handlebar and Back key | Records public keyboard, controller, pointer and media observations separately from manual dashboard markers |
| Guided round | Automatic baseline, timed media keys and double press, optional phone speed capture, final context and ZIP; specialist tools remain |
| Bluetooth advertisements | Retains selected authorized target's advertisement fields, RSSI, timestamps and bytes |
| Read-only GATT | Select an accessible peripheral and notification characteristics, establish baseline, record and finalize |
| Projection and network | Phone-side context and manual dashboard outcome; single authorized endpoint comparison |
| System logs | Retain user-provided PKLG, sysdiagnose, PCAP/PCAPNG and JSON originals for offline analysis |
| Vehicle speed | Verified owner BLE, read-only vehicle speed and optional power, stationary frequency sweep, GPS and requested 100 Hz motion samples, coverage and ZIP |
| Evidence library | Select local records, validate originals, generate ZIP with staged progress, save/share and retry |
| Interaction | 19 contextual guides, real data counters, throttled haptics, animated checks and Reduce Motion support |

## Vehicle speed quick start

Park and power on your vehicle. Open Vehicle Speed and allow the app to verify the remembered vehicle. Tap Next for the stationary benchmark, Next for ride capture (wait for the go-ahead, do not interact with the phone while riding), and Next for Save to Files after the ZIP is ready. See [the B88 operating card (Chinese)](本轮实车操作卡.md).

## Handlebar capture

1. Park and power on the vehicle, confirm system Bluetooth media connection, pause other music, set moderate volume, and tap Start full capture.
2. Follow the automatic prompts for up, down, left, right, center single, center double and physical Back, three trials each. No callback does not mean success. Use the separate Vehicle Speed workflow for ride telemetry.
3. Mark the final dashboard state. The app prepares the matching session ZIP; confirm Save to Files or Share. Attach existing NineBotPlay/system logs if useful. GATT target selection and system-log generation remain separate authorized tasks.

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
