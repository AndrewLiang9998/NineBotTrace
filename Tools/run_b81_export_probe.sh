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
if [ -f "$ROOT/Tools/B88JourneyProbe.swift" ]; then cp "$ROOT/Tools/B88JourneyProbe.swift" "$TMP/Tests/"; fi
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
cat >"$TMP/Tests/B81ArchiveProbe.swift" <<'EOF'
import Foundation
import XCTest
@testable import TraceCore
import CryptoKit
final class B81ArchiveProbe: XCTestCase {
    func testVerifiedArchiveRoundTripAndMutation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b81-probe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(); let path = "WizardDiagnostics/" + id.uuidString + ".json"
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try JSONSerialization.data(withJSONObject: ["id":id.uuidString, "timeline":[], "step":5])
        try bytes.write(to:url)
        let records = try EvidenceCatalog.scan(applicationSupport:root).records
        let selected = EvidenceCatalog.wizardExportRecords(session:id,records:records)
        XCTAssertEqual(selected.count,1)
        let archive = try StudioExportArchive.prepare(records:selected,root:root)
        try TraceStoredZIP.verifyContents(archive,requireManifest:true)
        let isolated = try StudioExportArchive.prepare(records:selected,root:root,isolatedID:UUID())
        XCTAssertNotEqual(isolated,archive)
        try TraceStoredZIP.verifyContents(isolated,requireManifest:true)
        XCTAssertTrue(FileManager.default.fileExists(atPath:archive.path))
        let token = try StudioExportArchive.identity(root:root)
        XCTAssertThrowsError(try StudioExportArchive.prepare(records:selected,root:root))
        let h = try FileHandle(forUpdating:archive); try h.seek(toOffset:0); try h.write(contentsOf:Data([0])); try h.close()
        XCTAssertNotEqual(try StudioExportArchive.identity(root:root), token)
        XCTAssertThrowsError(try TraceStoredZIP.verifyContents(archive,requireManifest:true))
        XCTAssertEqual(try Data(contentsOf:url),bytes)
    }
    func testSHAKnownVector() {
        XCTAssertEqual(SHA256.hash(data:Data("abc".utf8)).map{String(format:"%02x",$0)}.joined(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
EOF
cat >"$TMP/Tests/B83SpeedArchiveProbe.swift" <<'EOF'
import Foundation
import XCTest
@testable import TraceCore
final class B83SpeedArchiveProbe: XCTestCase {
    func testFullSizeRunArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b83-speed-archive-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        var report = SpeedBenchmarkEvidence(id:id,createdEpoch:1000,startUptime:1)
        report.endUptime=91; report.endEpoch=1090; report.stopReason="completed"; report.authVerified=true
        report.markers=[.init(uptime:30,kind:"rideStart",detail:"")]
        report.motion=(0..<8500).map { i in
            let t=Double(i)/100+1
            return .init(sampleUptime:t,receivedUptime:t+0.001,receivedEpoch:1000+t,accelerationG:[0.123456789,0.123456789,0.123456789],gravityG:[0.000012345,0.000012345,0.999999999],rotationRadPerSecond:[0.000123456,0.000123456,0.000123456],attitudeQuaternion:[0.000012345,0.000012345,0.000012345,0.999999999])
        }
        report.rideSummary=SpeedRideSummary.calculate(report)
        XCTAssertTrue(report.validClosed)
        try EvidenceCatalog.storeDiagnostic(report,id:id,kind:"speed",applicationSupport:root)
        let path="SessionDiagnostics-v1/speed-"+id.uuidString+".json"
        let record=try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
        XCTAssertEqual(record.parseStatus,"parsedMetadata")
        XCTAssertEqual(record.category,"speedBenchmark")
        let archive=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:id)
        try TraceStoredZIP.verifyContents(archive,requireManifest:true)
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appendingPathComponent(path).path))
        XCTAssertThrowsError(try StudioExportArchive.prepare(records:[record],root:root,isolatedID:id))
    }
}
EOF
cat >"$TMP/Tests/B84MaxArchiveProbe.swift" <<'EOF'
import Foundation
import XCTest
@testable import TraceCore
final class B84MaxArchiveProbe: XCTestCase {
    func testFullCapacityArchiveAndRepeatExport() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b84-max-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let id=UUID(); var e=SpeedBenchmarkEvidence(id:id,createdEpoch:100000,startUptime:1)
        e.captureBuild="0.9.58-B86"; e.endUptime=170; e.endEpoch=100170; e.stopReason="completed"; e.authVerified=true
        e.markers=[.init(uptime:1,kind:"rideStart",detail:"")]
        e.motion=(0..<16000).map { i in let t=Double(i)/100+1; return .init(sampleUptime:t,receivedUptime:t+0.001,receivedEpoch:100000+t+0.001,accelerationG:[0.1234567890123456,-0.1234567890123456,0.1234567890123456],gravityG:[0.000012345678901,-0.000012345678901,0.9999999999999999],rotationRadPerSecond:[0.000123456789012,-0.000123456789012,0.000123456789012],attitudeQuaternion:[0.000012345678901,-0.000012345678901,0.000012345678901,0.9999999999999999]) }
        let link = UUID()
        e.reads=(0..<5000).map { i in
            let t=1+Double(i)*0.03; var r=SpeedReadObservation(id:i+1,stage:"ride",targetHz:25,register:0x26,queuedUptime:t)
            r.linkID=link; r.handledUptime=t+0.011; r.firstSubmittedUptime=t+0.001; r.submittedUptime=t+0.001; r.receivedUptime=t+0.01; r.firstNotificationUptime=t+0.01; r.wireCounter=UInt16(i); r.chunks=1; r.source=1; r.destination=0x3e; r.command=4; r.raw=[UInt8(i%251),0]; r.value=Double(i%251)/10;r.result="accepted";return r
        }
        e.locations=(0..<1000).map { i in let t=1+Double(i)*0.15; return .init(sampleEpoch:100000+t,receivedEpoch:100000+t+0.01,receivedUptime:t+0.01,speedMPS:7.123456789012345,speedAccuracyMPS:0.56789123456789,horizontalAccuracyM:4,courseDegrees:100,courseAccuracyDegrees:1) }
        e.unmatched=(0..<512).map { i in .init(uptime:Double(i)*0.1+1,source:1,destination:62,command:4,register:0x26,payloadBytes:16,rawPrefix:Array(repeating:255,count:16),reason:"unexpectedSourceOrRegister") }
        e.rideSummary=SpeedRideSummary.calculate(e); e.coverage=SpeedCoverage.calculate(e); e.quality=SpeedEvidenceQuality.calculate(e)
        XCTAssertTrue(e.validClosed)
        try EvidenceCatalog.storeDiagnostic(e,id:id,kind:"speed",applicationSupport:root)
        let path="SessionDiagnostics-v1/speed-"+id.uuidString+".json"
        let original=root.appendingPathComponent(path); let bytes=try Data(contentsOf:original)
        print("B86 full capacity JSON bytes: \(bytes.count)")
        XCTAssertThrowsError(try EvidenceCatalog.strictJSONObject(bytes))
        let item=try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
        XCTAssertEqual(item.parseStatus,"parsedMetadata"); XCTAssertEqual(item.eventCount,22000)
        let a=try StudioExportArchive.prepare(records:[item],root:root,isolatedID:UUID()); try TraceStoredZIP.verifyContents(a,requireManifest:true)
        let b=try StudioExportArchive.prepare(records:[item],root:root,isolatedID:UUID()); try TraceStoredZIP.verifyContents(b,requireManifest:true)
        XCTAssertNotEqual(a,b); XCTAssertEqual(try Data(contentsOf:original),bytes)
        let h=try FileHandle(forUpdating:a); try h.seek(toOffset:0); try h.write(contentsOf:Data([0])); try h.close()
        XCTAssertThrowsError(try TraceStoredZIP.verifyContents(a,requireManifest:true)); try TraceStoredZIP.verifyContents(b,requireManifest:true)
    }
}
EOF
cat >"$TMP/Tests/B85JourneyArchiveProbe.swift" <<'SWIFT'
import Foundation
import XCTest
@testable import TraceCore
final class B85JourneyArchiveProbe: XCTestCase {
    func testInvalidMetadataOriginalStillExportable() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b85-raw-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let id=UUID();var e=SpeedBenchmarkEvidence(id:id,createdEpoch:1000,startUptime:10)
        e.captureBuild="0.9.57-B85";e.endUptime=5;e.endEpoch=1005;e.stopReason="interrupted"
        XCTAssertFalse(e.validClosed)
        try EvidenceCatalog.storeDiagnostic(e,id:id,kind:"speed",applicationSupport:root)
        let path="SessionDiagnostics-v1/speed-"+id.uuidString+".json", original=root.appendingPathComponent(path)
        let bytes=try Data(contentsOf:original)
        let record=try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
        XCTAssertEqual(record.parseStatus,"invalid");XCTAssertTrue(record.incomplete);XCTAssertTrue(EvidenceCatalog.isExportable(record))
        let archive=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID());try TraceStoredZIP.verifyContents(archive,requireManifest:true)
        XCTAssertEqual(try Data(contentsOf:original),bytes)
    }
    func testCompleteAndPartialSpeedArchivesRoundTrip() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b85-journey-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        for complete in [true,false] {
            let id=UUID(); var e=SpeedBenchmarkEvidence(id:id,createdEpoch:1000,startUptime:0)
            e.captureBuild="0.9.57-B85";e.authVerified=true;e.locationAuthorization=complete ? "precise":"deniedOrRestricted"
            e.markers=[.init(uptime:1,kind:"rideStart",detail:"")];e.endUptime=61;e.endEpoch=1061;e.stopReason="completed"
            e.reads=(0..<300).map { i in
                let t=1+Double(i)/5;var r=SpeedReadObservation(id:i+1,stage:"ride",targetHz:5,register:0x26,queuedUptime:t)
                r.submittedUptime=t+0.001;r.receivedUptime=t+0.02;r.raw=[UInt8(i%251),0];r.value=Double(i%251)/10;r.command=4;r.result="accepted";return r
            }
            if complete {
                e.motion=(0..<6000).map { i in let t=1+Double(i)/100; return .init(sampleUptime:t,receivedUptime:t+0.005,receivedEpoch:1000+t+0.005,accelerationG:[0,0,0],gravityG:[0,0,1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1]) }
                e.locations=(0..<60).map { i in let t=1+Double(i);return .init(sampleEpoch:1000+t,receivedEpoch:1000+t+0.1,receivedUptime:t+0.1,speedMPS:5,speedAccuracyMPS:0.5,horizontalAccuracyM:4,courseDegrees:0,courseAccuracyDegrees:1) }
            }
            e.rideSummary=SpeedRideSummary.calculate(e);e.coverage=SpeedCoverage.calculate(e);e.quality=SpeedEvidenceQuality.calculate(e)
            XCTAssertEqual(e.incomplete,!complete);XCTAssertTrue(e.validClosed)
            try EvidenceCatalog.storeDiagnostic(e,id:id,kind:"speed",applicationSupport:root)
            let path="SessionDiagnostics-v1/speed-"+id.uuidString+".json", original=root.appendingPathComponent(path)
            let bytes=try Data(contentsOf:original)
            let record=try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
            XCTAssertEqual(record.parseStatus,"parsedMetadata")
            let a=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID())
            try TraceStoredZIP.verifyContents(a,requireManifest:true)
            try EvidenceCatalog.storeDiagnostic(e,id:id,kind:"speed",applicationSupport:root)
            let b=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID())
            try TraceStoredZIP.verifyContents(b,requireManifest:true)
            XCTAssertNotEqual(a,b);XCTAssertEqual(try Data(contentsOf:original),bytes)
        }
    }
}
SWIFT
# Keep the fixture helper private in its production-core test file. The
# extracted App ZIP implementation is available only in this host probe.
cat >>"$TMP/Tests/SpeedBenchmarkB86Tests.swift" <<'SWIFT'
extension SpeedBenchmarkB86Tests {
    func testB86RecoveryToVerifiedZIPAndPartialRideExport() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b86-archive-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        for lost in [false,true] {
            let final=makeRun(linkLost:lost)
            var snapshot=final
            snapshot.closeEvidence(at:99,epoch:1099,reason:"recoveredCheckpoint",recovery:true)
            try SpeedRecoveryJournal.save(snapshot,root:root)
            let recovered=try XCTUnwrap(SpeedRecoveryJournal.recover(root:root))
            XCTAssertTrue(recovered.incomplete)
            let report = lost ? recovered : final
            try EvidenceCatalog.storeDiagnostic(report,id:report.id,kind:"speed",applicationSupport:root)
            let path="SessionDiagnostics-v1/speed-"+report.id.uuidString+".json"
            let original=root.appendingPathComponent(path)
            let bytes=try Data(contentsOf:original)
            let record=try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
            XCTAssertEqual(record.parseStatus,"parsedMetadata")
            XCTAssertEqual(record.eventCount,report.reads.count+report.motion.count+report.locations.count)
            let a=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID())
            try TraceStoredZIP.verifyContents(a,requireManifest:true)
            try SpeedRecoveryJournal.removeCommitted(id:report.id,root:root)
            XCTAssertFalse(SpeedRecoveryJournal.hasPending(root:root))
            let b=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID())
            try TraceStoredZIP.verifyContents(b,requireManifest:true)
            XCTAssertNotEqual(a,b);XCTAssertEqual(try Data(contentsOf:original),bytes)
        }
    }
}
SWIFT
cat >>"$TMP/Tests/SpeedLiveB87Tests.swift" <<'SWIFT'
extension SpeedLiveB87Tests {
    func testB87LiveCountsToRawAndVerifiedZIP() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b87-live-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for disconnected in [false,true] {
            var e = SpeedBenchmarkEvidence(id: UUID(), createdEpoch: 1000, startUptime: 1)
            e.captureBuild = "0.9.59-B87"; e.authVerified = true; e.locationAuthorization = "precise"; e.motionAvailable = true
            e.markers = [.init(uptime: 10, kind: "rideStart", detail: "")]; e.targetRideEndUptime = 70
            var v = SpeedLiveAccumulator(), g = SpeedLiveAccumulator(), m = SpeedLiveAccumulator()
            v.reset(at: 10); g.reset(at: 10); m.reset(at: 10)
            let n = disconnected ? 100 : 600
            for i in 0..<n {
                let t = 10+Double(i)/10, value = Double(i%200)/10
                var r = SpeedReadObservation(id: i+1, stage: "ride", targetHz: 10, register: 0x26, queuedUptime: t)
                r.submittedUptime = t; r.receivedUptime = t+0.01; r.value = value
                r.raw = [UInt8(i%200),0]; r.result = "accepted"; e.reads.append(r)
                v.record(sample: t+0.01, received: t+0.01, usable: true, retained: true, value: value)
            }
            if disconnected { v.invalidateFreshness(); e.phoneOnlyAfterBLELoss = true }
            for i in 0..<60 {
                let t = 10+Double(i)
                var p = B82RideEvidence.Location(sampleEpoch: 1000+t, receivedEpoch: 1000+t+0.02, receivedUptime: t+0.02, speedMPS: 5, speedAccuracyMPS: 0.3, horizontalAccuracyM: 3, courseDegrees: 20, courseAccuracyDegrees: 1)
                p.preciseAuthorization = true; e.locations.append(p)
                g.record(sample: SpeedSensorReadiness.gpsSampleUptime(p), received: t+0.02, usable: SpeedSensorReadiness.gpsCalibrationCandidate(p), retained: true, identity: p.sampleEpoch)
            }
            for i in 0..<6000 {
                let t = 10+Double(i)/100
                let p = B82RideEvidence.Motion(sampleUptime: t, receivedUptime: t+0.001, receivedEpoch: 1000+t+0.001, accelerationG: [0.1,0,0], gravityG: [0,0,1], rotationRadPerSecond: [0,0,0], attitudeQuaternion: [0,0,0,1])
                e.motion.append(p); m.record(sample: t, received: t+0.001, usable: SpeedSensorReadiness.imuFresh(p), retained: true)
            }
            e.closeEvidence(at: 70, epoch: 1070, reason: disconnected ? "phoneOnlyCompleted" : "completed")
            let final = SpeedFinalCounts.calculate(e)
            XCTAssertEqual(final.vehicle, v.snapshot(now: 70, freshFor: 1.5, active: false).validCount)
            XCTAssertEqual(final.gps, g.snapshot(now: 70, freshFor: 3, active: false).validCount)
            XCTAssertEqual(final.imu, m.snapshot(now: 70, freshFor: 0.75, active: false).validCount)
            XCTAssertTrue(e.validClosed); XCTAssertEqual(e.incomplete, disconnected)
            try EvidenceCatalog.storeDiagnostic(e,id:e.id,kind:"speed",applicationSupport:root)
            let path="SessionDiagnostics-v1/speed-"+e.id.uuidString+".json"
            let original=root.appendingPathComponent(path), bytes=try Data(contentsOf:original)
            let record=try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
            XCTAssertEqual(record.parseStatus,"parsedMetadata")
            let archive=try StudioExportArchive.prepare(records:[record],root:root,isolatedID:UUID())
            try TraceStoredZIP.verifyContents(archive,requireManifest:true)
            XCTAssertEqual(try Data(contentsOf:original),bytes)
        }
    }
}
SWIFT
cd "$TMP"
swift test --jobs 4 "$@"
