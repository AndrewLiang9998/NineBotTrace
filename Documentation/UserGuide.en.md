# B81 illustrated user guide

[Home](../README.en.md) · [中文](图文使用指南.md)

## Prepare

Park safely, power on and use only your own or authorized vehicle. Back up existing evidence and leave enough free space. Do not operate the phone while riding. Keep normal official-app connections; if GATT competes with them, run a separate diagnostic round instead of forcing all channels to run at once.

![Capture and task screens](images/r14/01-capture.jpg)

## Follow a guided round

On Home select a handlebar, projection/connectivity or full-capture goal. Open the current task and follow its on-screen instruction. Stop and save, return to the list, review relevant files, then confirm, record no result or skip. Resume later as needed. A check mark indicates a saved step/record, not a decoded protocol.

| Tool | Procedure |
|---|---|
| Handlebar | Home → Start six-key test → optionally play test tone → follow three presses per key → finish and save → Records |
| Full/media | Establish baseline, follow actual key prompts, optional media comparison, mark projection outcome and save |
| Back lab | Select current dashboard mode; compare known key and short/long/double Back presses; confirm only actual operations |
| Advertisements | Find and select your target, choose duration, start recording, wait for stop/save |
| GATT | Find your target, connect, select accessible notification characteristics, observe baseline, press keys, stop and verify |
| Projection | Start observing, operate normal projection, mark what the dashboard actually displays, save |
| Network | Enter one authorized endpoint, confirm and test before/after projection; reconfirm if changed |
| System logs | Obtain matching logs using [Apple Profiles and Logs](https://developer.apple.com/feedback-assistant/profiles-and-logs/?platform=ios), then import from Files |
| PKLG | Select the original, wait for offline analysis, retain the result and source |

![Specialized tools](images/r14/02-tools.jpg)

## Export once

After six-key test → Records → Export this session ZIP. For other tools export latest evidence or select files manually; batch selection remains available. Wait for copy, archive and final validation. Save to Files or share once. If new files were imported after an archive was prepared, clear only the generated copy and rebuild. Originals remain. Split large batches or preserve oversized originals on Mac.

![Evidence and export](images/r14/03-export.jpg)

## Troubleshooting

- No callback: check connection and focus; retain zero-result evidence and the actual dashboard reaction. Add matching system logs.
- Permission denied: use normal iOS settings to restore the app permission; do not bypass restrictions.
- Busy: wait for the current channel to stop and writes to finish. Retry failed saves before leaving.
- Background: public input observation may pause; resume and establish a new comparison. Coverage gaps are not zero events.
- ZIP failure or cancellation: originals are retained; check storage, refresh and retry.
- Feedback: data and procedure haptics have separate settings; Reduce Motion is respected.

Images depict the historical R14 prototype, not B81 native screens. Follow the updated text. Native iPhone and vehicle acceptance remain pending.
