# NineBotTrace R9 · User guide

[English home](../README.en.md) · [中文](图文使用指南.md) · [Features](Features.en.md)

English labels explain the Chinese app controls.

## Installation and preparation

Download integrated main, open NineBotTrace.xcodeproj on a Mac with full Xcode, configure your signing Team and use iOS 17+. This source publication is not compiled. Back up existing records before upgrading. Test only authorized vehicles while safely parked.

## One-tap capture

**Capture (采集) → Start (开始采集) → Operate the handlebar → Stop and save (停止并保存) → Records (记录)**

1. Keep the normal connection and tap the blue button.
2. Check foreground/focus status. Choose Test Select (测确认键), physically press/release a known key and observe actual public callbacks and haptics.
3. Choose Test Back (测返回键), operate the key and optionally mark dashboard mode and actual reaction. Preserve zero-callback sessions instead of repeating indefinitely.
4. Expand details for idle, media and web comparison. These are optional.
5. Stop and save. Public observation may pause outside the foreground; separately obtained system logs can supplement the gap.

## Specialist tools

| Task | Workflow |
|---|---|
| GATT | Search → select your own device → review characteristics → confirm authorized subscription → idle → operate keys → disconnect and save. Follow recovery guidance for timeout, zero notifications or service changes. |
| Advertising | Search → select target → record → save; restore permissions in Settings when needed. |
| Combined/media | Follow the guided comparison. Volume changes and self-tests are not physical-key proof. |
| Projection | Start observation → normal projection → record actual dashboard outcome → save. |
| Network | Enter your known endpoint and port, explicitly authorize and compare reachability. |
| PKLG | Select a Bluetooth system log for metadata inspection; use Mac for deeper analysis. |

## Import and export

1. Records → Import files (导入文件). Choose same-session logs and originals.
2. Search and select relevant files, including selections hidden by filters.
3. Generate ZIP evidence bundle (生成 ZIP 证据包); wait for real validation.
4. Save to Files (存储到文件) or Share evidence bundle (分享证据包). Cancellation retains the prepared copy.
5. Clear only the prepared copy to create another export. Source records remain intact.

If temporarily unavailable, unlock and retry verification. Clear a confirmed damaged copy and regenerate. If a source is changing, stop collection and refresh. Split oversized exports.

## Logs and desktop analysis

Follow [Apple Bluetooth diagnostics](https://developer.apple.com/bluetooth/) and [RVI tracing](https://developer.apple.com/documentation/network/recording-a-packet-trace) for authorized device logs covering the same experiment.

```bash
python3 MultiEndpoint/tools/audit_bundle.py "/path/to/evidence.zip" --out "/path/to/audit"
```

Unassociated, unparsed and uncovered intervals are not evidence of no signal. Report the build/revision, iOS version, page, steps and actual outcome. Never publish private raw logs.

Authorized use and shared results must follow [attribution](../ATTRIBUTION.md). This guide is not proof of completed device acceptance.
