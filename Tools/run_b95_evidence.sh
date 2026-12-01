#!/bin/bash
# Test-only Linux SHA256 adapter (OpenSSL), not a production CryptoKit replacement.
# Copies actual core + archive implementation, runs Swift XCTest without downloading packages.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/trace-b81-probe.XXXXXXXX")
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP"/{Core,Tests,CSHA/include,CryptoKit}
cp "$ROOT"/Core/*.swift "$TMP/Core/"
cp "$ROOT"/Tests/*.swift "$TMP/Tests/"
cp "$ROOT"/Tools/B88JourneyProbe.swift "$TMP/Tests/"
cp -R "$ROOT/ArchiveReader" "$TMP/"
cat >"$TMP/CSHA/include/CSHA.h" <<'EOF'
#include <openssl/sha.h>
EOF
cat >"$TMP/CSHA/dummy.c" <<'EOF'
#include "CSHA.h"
EOF
cat >"$TMP/CryptoKit/SHA.swift" <<'EOF'
import Foundation
import CSHA
public struct SHA256 {
    private var ctx: SHA256_CTX
    public init() { ctx = SHA256_CTX(); _ = SHA256_Init(&ctx) }
    public mutating func update(data: Data) {
        data.withUnsafeBytes { p in _ = SHA256_Update(&ctx, p.baseAddress, p.count) }
    }
    public func finalize() -> [UInt8] {
        var copy = ctx; var output = [UInt8](repeating: 0, count: 32)
        _ = SHA256_Final(&output, &copy); return output
    }
    public static func hash(data: Data) -> [UInt8] { var h = Self(); h.update(data: data); return h.finalize() }
}
EOF
cat >"$TMP/Package.swift" <<'EOF'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name:"TraceLinuxEvidenceProbe", targets:[.target(name:"CSHA",path:"CSHA",publicHeadersPath:"include",linkerSettings:[.linkedLibrary("crypto")]),.target(name:"CryptoKit",dependencies:["CSHA"],path:"CryptoKit"),.target(name:"ArchiveReader",path:"ArchiveReader",publicHeadersPath:"include",linkerSettings:[.linkedLibrary("z")]),.target(name:"TraceCore",dependencies:["CryptoKit","ArchiveReader"],path:"Core"),.testTarget(name:"TraceCoreTests",dependencies:["TraceCore","CryptoKit"],path:"Tests")])
EOF
python3 - "$ROOT" "$TMP" <<'PYTHON'
import sys
from pathlib import Path
s=(Path(sys.argv[1])/'App/CaptureStudioView.swift').read_text()
s=s[s.index('struct TraceStoredZIP {'):s.index('// Shared, independently testable modal lifecycle.')]
s=s.replace('private enum StudioExportArchive {','enum StudioExportArchive {',1)
(Path(sys.argv[2])/'Core/StudioArchiveExtract.swift').write_text('import Foundation\nimport CryptoKit\n'+s)
PYTHON
cat >"$TMP/Tests/B92ArchiveProbe.swift" <<'EOF'
import Foundation
import XCTest
@testable import TraceCore
final class B92ArchiveProbe: XCTestCase {
    func testB92ClosedEvidenceAndActualZip() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b91-probe-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        let id=UUID(),link=UUID(), recorder=try SpeedStreamRecorder(root:root,sessionID:id)
        XCTAssertTrue(recorder.append("BluetoothTiming", SpeedBLETimingEvidence(linkID:link,requestID:nil,event:"handshakeQueued",uptime:100,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:"payloadOmitted")))
        var report=SpeedBenchmarkEvidence(id:id,createdEpoch:1000,startUptime:100)
        report.captureBuild="0.9.64-B92"; report.authVerified=true
        report.closeEvidence(at:105,epoch:1005,reason:"operatorStopped")
        report.streams=try recorder.finish()
        XCTAssertTrue(report.validClosed);XCTAssertTrue(report.incomplete)
        try EvidenceCatalog.storeDiagnostic(report,id:id,kind:"speed",applicationSupport:root)
        let record=try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/speed-"+id.uuidString+".json",root:root,limits:.init())
        XCTAssertEqual(record.parseStatus,"parsedMetadata")
        let archive=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID())
        defer {try? FileManager.default.removeItem(at:archive.deletingLastPathComponent())}
        try TraceStoredZIP.verifyContents(archive,requireManifest:true)
        XCTAssertGreaterThan((try FileManager.default.attributesOfItem(atPath:archive.path)[.size] as? NSNumber)?.intValue ?? 0,0)
    }
}
EOF
cd "$TMP"
export NBT_TOOLS_DIRECTORY="$ROOT/Tools"
review_passes=${NBT_REVIEW_PASSES:-1}
case "$review_passes" in 1|5) ;; *) echo "NBT_REVIEW_PASSES must be 1 or 5" >&2; exit 2 ;; esac
for ((pass=1; pass<=review_passes; pass++)); do
    echo "B95 Swift evidence pass $pass of $review_passes"
    if [ "$pass" = 1 ]; then
        swift test --jobs 4 "$@"
    else
        swift test --skip-build "$@"
    fi
done
