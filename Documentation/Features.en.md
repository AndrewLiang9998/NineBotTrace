# B97 features — v0.9.69 / Build 97

> Current build: B97-R2 slim source edition (v0.9.69 / Build 97). B96 UI and B95 capture core are unchanged. Native Apple SDK build verification remains required.


[Home](../README.en.md) · [中文](功能全览.md) · [Guide](UserGuide.en.md)

| Entry | Capability | Evidence boundary |
|---|---|---|
| Start speed capture | Remembered authorization, OEM speed, GPS, fused motion, raw accelerometer/gyro; automatic rate selection; 3/30/120-minute segmented capture | MMAX2 profile; 2–50 Hz BLE and 100 Hz motion are targets, not confirmed controller refresh |
| Connection settings → Vehicle BLE | Verify authorization, fresh telemetry and storage; continue to speed capture or save connection only | Own vehicle, explicit authorization; no bypass |
| Start handlebar capture | Public input, media comparison, known-key and Back observations | Manual marks and self-tests are not physical input |
| Specialist tools | Handlebar-only, Back comparison, guided batch | Step progress is not protocol success |
| Advanced tools | Full capture, advertisements, accessible GATT, projection/network, log and PKLG import, legacy tools, feedback | Public app data or authorized external logs |
| Records | Preserve originals, resume pending export, select evidence, validate ZIP | Hashes are byte integrity, not physical accuracy |
| Desktop companion | B95 strict speed analysis, multi-anchor HCI comparison, supported ANT BLE24/BLE3 read-only collection | External optional tools; not a live iPhone BMS driver |

Twenty-one contextual help topics. Blue connection pulse respects Reduce Motion; phase haptics retained, no added sound or vibration during ride. The current UI demo is synthetic. See [Current verification](../Verification/README.md).
