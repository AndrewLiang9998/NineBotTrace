# NineBotTrace R9 · Features

[English home](../README.en.md) · [中文](功能全览.md) · [User guide](UserGuide.en.md)

Capture and Records are the two persistent tabs. The blue button starts handlebar observation; specialist tools are available in the top-right menu. Records centralizes evidence management.

| Module | Implemented scope | Output and feedback |
|---|---|---|
| One-tap capture | Public UIKit, keyboard, controller, mouse and media callbacks; optional web observation | Actual callback counts, rate-limited haptics, colors, separate candidate categories, JSON |
| Back research | Known-key/Back comparison, dashboard mode and reaction | Operator markers separate from observed data |
| GATT | Explicit device selection, discovery metadata, confirmed notification subscription, idle baseline | Counts, JSONL, sidecar, service invalidation records |
| Advertising | Public fields of selected device | Search/recording state, samples, JSON |
| Combined/media | Connection, projection, input and media comparison | Guided steps and timeline |
| Projection | Phone-visible network, screen, audio state and reported dashboard outcome | State timeline and save feedback |
| Network | Authorized single known endpoint | Before/after reachability; no unknown network scan |
| PKLG | On-phone metadata inspection | HCI/ATT/HID-related statistics |
| Records | Search, filter, select, import, inspect, validate ZIP, save and share | Persistent copy; cancellation and recovery |
| Help and feedback | Separate input and step haptics; Apple/Mac guidance | No added audio cues during media observation |
| Mac / Vehicle | Offline bundle verification, SDP/HID, ATT and authorized external logs | Source-specific candidate and integrity reports |

Supported originals include JSON, JSONL, TXT, CSV, LOG, PKLG, PCAP, PCAPNG, ZIP, TAR/GZ and NBTSDK. Preservation is not complete decoding. Evidence manifests retain source, length, time and SHA-256; identity, timing and physical-key meaning require independent evidence.

Live Root service, vendor SDK, Vehicle capture and CarPlay output are not delivered. Physical Back remains unconfirmed. Apple SDK compilation, native UI and device acceptance remain pending.
