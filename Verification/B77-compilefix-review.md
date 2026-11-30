# NineBotTrace NoRoot R14 B77 — compile-specific repair candidate

Baseline: main commit 53269a500346dbea600f90f79afe0d85f513c08c; original ZIP 261 files and 260 matching SHA-256 entries. Version remains 0.9.49/B77. This is a local repair candidate, not a published or Apple-compiled release.

## Confirmed name-resolution defect

`Core/TraceCore.swift:64` declares the network enum `Path`. The native SwiftUI drawing code in `App/NineBotTraceApp.swift:55-56` and `App/CaptureStudioView.swift:1350` uses the same unqualified name. It resolves to the local enum rather than SwiftUI's drawing type. The original production snippets, with the real network enum and a minimal fixture reproducing the drawing API signatures, fail actual Swift 6.2.1 type checking in Swift 5 language mode. Explicit qualification as `SwiftUI.Path` passes the same check. The fixture does not implement Apple SwiftUI and is not an Apple SDK build.

Only three references in two production Swift files were qualified. The network enum and its Codable representation, drawing coordinates, colors, animation, UI layout, collection behavior, permissions, and project signing settings are unchanged.

## Verification infrastructure

The existing main branch workflow does not automatically build pushes to main. No Apple build result exists for the reviewed main commit in the queried recent runs. Historical run results do not establish B77 compile status. The existing project checker also assumes a single-line PBX representation: reformatting the app target record by adding a newline leads to a false missing-target error. Preserve the original checker for frozen delivery validation; use the separate Native-Compile-Check.command to invoke actual Xcode without this formatting constraint or the source hash gate. That script invokes unsigned simulator/device Debug/Release builds, captures separate logs, and returns nonzero if any requested build fails. It does not change signing or install an app. It was syntax checked and correctly refuses Linux; actual execution requires macOS.

## Local audit and limits

- Original archive integrity and 260 source hashes: passed.
- Actual Swift offline core subset: 256 tests passed; excludes LocalCaptureStore.swift, EvidenceCatalog.swift and EvidenceBundle.swift and their dependent tests. Full SwiftPM gate attempted but stopped resolving swift-crypto; not counted as passed.
- All Core Swift declarations and the Foundation-only export implementation type checked against the actual C header and a SHA256 signature-only fixture. This is not a cryptographic behavior test or Apple SDK validation.
- SwiftSyntax scope scan: 60 Swift files, 3,879 named members and 1,245 extension references; no matches for the scanner's stored extension properties, explicitly declared private nested types in broader signatures or cross-file extension private-name checks. This is a limited heuristic, not whole-module type checking.
- Original Tools Python regression: 344/344 passed. MultiEndpoint: 97/97 passed. Return-key synthetic DOM: 9/9 passed.
- Three new source contracts guard qualified drawing names and unchanged network enum. Initial full patched Python run found a stale delivery checksum; regenerated the delivery manifest without weakening checks. Final regression and ZIP verification are recorded separately in the evidence.
- Full iPhoneOS and iOS Simulator Apple SDK build, signing, native UI, physical BLE capture and hardware coexistence: NOT RUN. The user's actual Xcode issue log for Trace was not provided, so the confirmed defect may be one of several errors in that environment.

ROOT repository main 1ac8b7cbb3a173991e5abad8df2a654ea0e22ab0 contains only six documentation files and no Swift source. It cannot establish the Root build's actual compiler errors. This patch is for NoRoot only. No remote repository changes or new release publication were made.
