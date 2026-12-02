# B108 features — v0.9.80 / Build 108

> B108 (v0.9.80 / Build 108): owner-confirmed initial setup, resume the same unfinished authorization or explicitly replace it. Press P only when the vehicle requests confirmation. A fresh-link AUTH and valid telemetry are required for ready status. Default public builds export locally; use the sanitized diagnostic summary for public feedback.


> B100 (v0.9.72 / Build 100) adds **Records → Manage records · Delete**. Tap one or multiple groups, Select All, or Deselect All, then confirm permanent local deletion. Related raw files and checksums are grouped; generated ZIP copies are separate. Current/recovery data is protected. The B99 BLE behavior below is unchanged.

> Inherited connection baseline: B99 PlayB146 BLE (v0.9.71 / Build 99), based on B98 (inherits B97-R4) and the supplied complete Play B146 sources. Reuses the actual B146 authentication candidate manager and V2 protocol implementation. PRE/AUTH each allow up to 3 sends, retaining old credentials; Apple SDK and vehicle testing remain pending.

**B99 recovery:** Prefer negotiated frame length and unacknowledged writes when supported; the second inconclusive link for a saved credential uses compatible fragments. PRE and AUTH use separate monotonic timers, up to three sends per stage, roughly three seconds after write completion, capped at 12 seconds. Silence is not proof of bad credentials. Retry the saved authorization first; reauthorize only while parked and press P only when prompted by the vehicle. New authorization may affect the Play app binding.

[Home](../README.en.md) · [中文](功能全览.md) · [Guide](UserGuide.en.md)

| Entry | Capability | Evidence boundary |
|---|---|---|
| Start speed capture | Remembered authorization, OEM speed, GPS, fused motion, raw accelerometer/gyro; automatic rate selection; 3/30/120-minute segmented capture | MMAX2 profile; 2–50 Hz BLE and 100 Hz motion are targets, not confirmed controller refresh |
| Connection settings → Vehicle BLE | Verify authorization, fresh telemetry and storage; continue to speed capture or save connection only | Own vehicle, explicit authorization; no bypass |
| Start handlebar capture | Public input, media comparison, known-key and Back observations | Manual marks and self-tests are not physical input |
| Specialist tools | Handlebar-only, Back comparison, guided batch | Step progress is not protocol success |
| Advanced tools | Full capture, advertisements, accessible GATT, projection/network, log and PKLG import, legacy tools, feedback | Public app data or authorized external logs |
| Records | Preserve originals, resume pending export, select evidence, validate ZIP | Hashes are byte integrity, not physical accuracy |
| Desktop companion | R4 strict speed analysis, multi-anchor HCI comparison, supported ANT BLE24/BLE3 read-only collection | External optional tools; not a live iPhone BMS driver |

Twenty-one contextual help topics. Blue connection pulse respects Reduce Motion; phase haptics retained, no added sound or vibration during ride. The current UI demo is synthetic. See [Current verification](../Verification/README.md).

### R4 evidence interpretation

Keep OEM BLE, GPS comparison and motion streams independent. Queue admission is not durable storage; a sealed archive is not calibration. A stale OEM reading is shown as unavailable. Ride normally and safely, including a stop, gentle acceleration, steady travel and deceleration where appropriate; do not exceed safe or legal speeds. Export the full ZIP rather than the bounded phone preview. The desktop analyzer reconciles segments, sequences, valid send times and terminal events. Unknown loss, unsealed data or invalid request accounting yields an unknown completeness ratio. Strict GPS comparisons require explicit non-simulated, non-accessory provenance, precise permission, horizontal accuracy ≤30 m, speed accuracy ≤2 m/s and sample age 0–2 s. Unknown sources remain in originals. Cross-link overlaps and uncertain clocks block strict time alignment. Nearest comparison (250 ms) and locally steady subsets (bracketed host receipts within 100 ms on both sides, slope ≤1.5 km/h/s, adjacent difference ≤0.15 km/h) are reported separately without extrapolation. These are engineering filters, not absolute calibration or controller-internal timing evidence.
