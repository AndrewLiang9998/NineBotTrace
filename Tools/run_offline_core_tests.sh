#!/bin/bash
# Supplemental offline SwiftPM gate: actual production core, except Crypto-backed storage.
# Does not stand in for the full Package.swift gate or Apple SDK.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
if ! command -v swift >/dev/null 2>&1; then echo 'Swift toolchain is required.' >&2; exit 2; fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/ninebottrace-offline.XXXXXXXX")
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/Core" "$TMP/Tests"
cp -R "$ROOT/ArchiveReader" "$TMP/ArchiveReader"
for f in "$ROOT"/Core/*.swift; do
  case "$(basename "$f")" in
    LocalCaptureStore.swift|EvidenceCatalog.swift|EvidenceBundle.swift) ;;
    *) cp "$f" "$TMP/Core/" ;;
  esac
done
for f in "$ROOT"/Tests/*.swift; do
  case "$(basename "$f")" in LocalCaptureStoreTests.swift|IntegrationB49Tests.swift|SDKB49Tests.swift|EvidenceCatalogB72Tests.swift|SpeedBenchmarkB83Tests.swift|SpeedBenchmarkB84Tests.swift) ;; *) cp "$f" "$TMP/Tests/" ;; esac
done
cat > "$TMP/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NineBotTraceOfflineCore", platforms: [.macOS(.v13), .iOS(.v17)],
  targets: [.target(name:"ArchiveReader", path:"ArchiveReader", publicHeadersPath:"include", linkerSettings:[.linkedLibrary("z")]),
            .target(name:"TraceCore", dependencies:["ArchiveReader"], path:"Core"),
            .testTarget(name:"TraceCoreTests", dependencies:["TraceCore"], path:"Tests")])
SWIFT
printf '%s\n' 'OFFLINE SUBSET ONLY: no Apple SDK; this does not run the complete Package.swift suite.'
printf '%s\n' 'Excluded production sources: LocalCaptureStore.swift, EvidenceCatalog.swift, EvidenceBundle.swift.'
printf '%s\n' 'Excluded tests: LocalCaptureStoreTests.swift, IntegrationB49Tests.swift, SDKB49Tests.swift, EvidenceCatalogB72Tests.swift, SpeedBenchmarkB83Tests.swift, SpeedBenchmarkB84Tests.swift (use run_b81_export_probe.sh).'
cd "$TMP"
swift test --jobs 4 "$@"
