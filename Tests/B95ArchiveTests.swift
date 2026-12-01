import Foundation
import XCTest
@testable import TraceCore

final class B95ArchiveTests: XCTestCase {
    private struct Sample: Codable, Sendable { let receivedUptime: Double; let value: Int }
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("B95-" + UUID().uuidString) }

    func testSealedRawHandoffAndRecordsExport() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        let metadata = SpeedSessionMetadata(sessionID:id,captureBuild:"0.9.67-B95",createdEpoch:100,startUptime:1,mode:"connectionOnly")
        let writer = try SpeedStreamRecorder(root:root,sessionID:id,metadata:metadata)
        XCTAssertTrue(writer.lifecycle("session_started",mode:"connectionOnly",uptime:1))
        var report = SpeedBenchmarkEvidence(id:id,createdEpoch:100,startUptime:1)
        report.captureBuild = metadata.captureBuild
        report.streams = try writer.finish()
        let digest = try SpeedStreamArchive.verifyRawHandoff(report,root:root)
        XCTAssertEqual(digest.count,64)
        XCTAssertFalse(try SpeedStreamArchive.validFinal(id,root:root))
        XCTAssertThrowsError(try SpeedStreamArchive.queuedExportRecord(id,root:root,expectedSeal:String(repeating:"a",count:64)))
        XCTAssertThrowsError(try SpeedStreamArchive.queuedExportRecord(id,root:root,expectedSeal:nil))
        let record = try SpeedStreamArchive.queuedExportRecord(id,root:root,expectedSeal:digest)
        XCTAssertTrue(try SpeedStreamArchive.validFinal(id,root:root))
        let output = try EvidenceCatalog.export(records:[record],applicationSupport:root,temporaryRoot:root)
        XCTAssertTrue(output.manifest.entries.contains { $0.relativePath.hasSuffix("SensorEvents.jsonl") })
        let summary = try XCTUnwrap(output.manifest.entries.first { $0.originalRelativePath == record.relativePath })
        XCTAssertEqual(try Data(contentsOf:output.directory.appendingPathComponent(summary.relativePath)),
                       try Data(contentsOf:root.appendingPathComponent(record.relativePath)))
        let raw = root.appendingPathComponent("SpeedStreams-v2/" + id.uuidString + "/SensorEvents.jsonl")
        try Data("changed".utf8).write(to:raw)
        XCTAssertThrowsError(try SpeedStreamArchive.verifyRawHandoff(report,root:root))
        let noMetadataID=UUID(), noMetadata=try SpeedStreamRecorder(root:root,sessionID:noMetadataID)
        var other = SpeedBenchmarkEvidence(id:noMetadataID,createdEpoch:100,startUptime:1)
        other.streams=try noMetadata.finish()
        XCTAssertThrowsError(try SpeedStreamArchive.verifyRawHandoff(other,root:root))
    }
    func testRotationAcrossStreamsReloadAndExport() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        var limits = SpeedStreamRecorder.Limits(); limits.segmentRecords = 5
        let r = try SpeedStreamRecorder(root:root, sessionID:id, limits:limits)
        for i in 0..<120 {
            XCTAssertTrue(r.append(i % 2 == 0 ? "GPS" : "RawGyroscope", Sample(receivedUptime:100+Double(i), value:i)))
        }
        let m = try r.finish(), prefix = root.appendingPathComponent(SpeedStreamArchive.folder).appendingPathComponent(id.uuidString)
        XCTAssertTrue(m.complete); XCTAssertEqual(m.schema, "SpeedStreams-v3")
        XCTAssertEqual(m.metrics.durable,120); XCTAssertEqual(m.metrics.counts["GPS"],60)
        XCTAssertEqual(try SpeedStreamArchive.load(sessionID:id,root:root), m)
        var all: Set<Int> = []
        for e in m.entries {
            let lines = try String(contentsOf:prefix.appendingPathComponent(e.file),encoding:.utf8).split(separator:"\n")
            for line in lines {
                let o = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Int])
                let seq = try XCTUnwrap(o["_traceSequence"])
                XCTAssertTrue(all.insert(seq).inserted); XCTAssertEqual(seq, (o["value"] ?? -2)+1)
            }
        }
        XCTAssertEqual(all,Set(1...120)); XCTAssertEqual(try SpeedStreamArchive.exportRecords(sessionID:id,root:root).count,m.entries.count+1)
        XCTAssertEqual(m.metrics.encodedPendingBytes,0); XCTAssertGreaterThan(m.metrics.peakEncodedPendingBytes ?? 0,0)
        XCTAssertNotNil(m.metrics.queueWaitP95MS); XCTAssertNotNil(m.metrics.queueWaitP99MS)
        XCTAssertTrue(m.metrics.captureHealthy(now:try XCTUnwrap(m.metrics.lastFlushUptime)))
        XCTAssertFalse(m.metrics.captureHealthy(now:(m.metrics.lastFlushUptime ?? 0)+4))
    }
    func testInvalidFinalPreservedAndModeReplayedAfterCrash() throws {
        for original in [Data(),Data("[]".utf8),Data("{\"id\":1}".utf8)] {
            let root = tmp(), id = UUID()
            defer { try? FileManager.default.removeItem(at:root) }
            do {
                let r = try SpeedStreamRecorder(root:root,sessionID:id,metadata:.init(sessionID:id,captureBuild:"0.9.67-B95",createdEpoch:100,startUptime:1,mode:"connectionOnly"))
                XCTAssertTrue(r.lifecycle("connection_verified",uptime:2))
                XCTAssertTrue(r.lifecycle("capture_mode_changed",mode:"speed",uptime:3))
                XCTAssertTrue(r.append("RawGyroscope",Sample(receivedUptime:7,value:5))); try r.flush()
            }
            let d = try EvidenceCatalog.localPrivateDirectory(root,name:"SessionDiagnostics-v1")
            let file = d.appendingPathComponent("speed-"+id.uuidString+".json"); try original.write(to:file)
            let result = SpeedStreamArchive.recoverInactive(root:root,candidates:try SpeedStreamArchive.recoveryCandidates(root:root))
            XCTAssertEqual(result.recovered,1); XCTAssertEqual(result.deferred,0)
            let summary = try XCTUnwrap(SpeedRecoveryJournal.recover(id:id,root:root))
            XCTAssertTrue(summary.authVerified); XCTAssertEqual(summary.recoveredAuthEvidence,"localConnectionVerifiedEvent")
            XCTAssertEqual(summary.captureMode,"speed"); XCTAssertEqual(summary.endUptime,7); XCTAssertTrue(summary.streams?.recovered == true)
            XCTAssertFalse(SpeedStreamArchive.hasUncommitted(root:root))
            let q = root.appendingPathComponent("SpeedRecoveryQuarantine-v1")
            let backups = try FileManager.default.contentsOfDirectory(at:q,includingPropertiesForKeys:nil)
            XCTAssertEqual(backups.count,1); XCTAssertEqual(try Data(contentsOf:XCTUnwrap(backups.first)),original)
        }
    }
    func testWrongSessionOrStaleEmbeddedManifestIsRebuilt() throws {
        for wrongID in [true, false] {
            let root = tmp(), id = UUID()
            defer { try? FileManager.default.removeItem(at: root) }
            let r = try SpeedStreamRecorder(root:root,sessionID:id)
            XCTAssertTrue(r.append("GPS",Sample(receivedUptime:101,value:1)))
            let sealed = try r.finish()
            var summary = SpeedBenchmarkEvidence(id: wrongID ? UUID() : id, createdEpoch:1000, startUptime:100)
            summary.closeEvidence(at:101,epoch:1001,reason:"completed")
            if !wrongID {
                var stale = sealed; stale.clockPolicy = "unrelated summary copy"
                summary.streams = stale
            }
            XCTAssertTrue(summary.validClosed)
            try EvidenceCatalog.storeDiagnostic(summary,id:id,kind:"speed",applicationSupport:root)
            XCTAssertTrue(SpeedStreamArchive.hasUncommitted(root:root))
            let result = SpeedStreamArchive.recoverInactive(root:root,candidates:[id])
            XCTAssertEqual(result.recovered,1); XCTAssertEqual(result.quarantined,0)
            let rebuilt = try XCTUnwrap(SpeedRecoveryJournal.recover(id:id,root:root))
            XCTAssertEqual(rebuilt.id,id); XCTAssertEqual(rebuilt.streams,sealed)
            XCTAssertFalse(SpeedStreamArchive.hasUncommitted(root:root))
            // The stable summary cache must notice a later raw-file replacement.
            let raw = root.appendingPathComponent(SpeedStreamArchive.folder + "/" + id.uuidString + "/GPS.jsonl")
            try Data("{\"_traceSequence\":1,\"value\":2}\n".utf8).write(to:raw)
            XCTAssertTrue(SpeedStreamArchive.hasUncommitted(root:root))
            XCTAssertEqual(SpeedStreamArchive.recoverInactive(root:root,candidates:[id]).quarantined,1)
        }
    }
    func testRecoveryCarriesVerifiedProfileUnitsAndEpochFromRows() throws {
        let root = tmp(), id = UUID(), profile = SpeedVehicleProfile.mmax2
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let writer = try SpeedStreamRecorder(root:root,sessionID:id)
            var r = SpeedReadObservation(id:1,stage:"ride",targetHz:5,register:profile.speedRegister,queuedUptime:100)
            r.profileID = profile.id; r.unit = "km/h"; r.wireGeneration = 1; r.wireCounter = 0
            r.result = "accepted"; r.raw = [200,0]; r.value = 20; r.source = profile.board; r.destination = profile.phone
            r.command = 4; r.submittedUptime = 100.1; r.receivedUptime = 100.2
            XCTAssertTrue(writer.append("VehicleSpeed",r)); try writer.flush()
        }
        XCTAssertEqual(SpeedStreamArchive.recoverInactive(root:root,candidates:[id]).recovered,1)
        let recovered = try XCTUnwrap(SpeedRecoveryJournal.recover(id:id,root:root))
        XCTAssertEqual(recovered.vehicleProfileID,profile.id); XCTAssertEqual(recovered.reads.count,1)
        XCTAssertEqual(recovered.reads.first?.wireGeneration,1); XCTAssertEqual(recovered.reads.first?.unit,"km/h")
        XCTAssertFalse(recovered.authVerified)
    }
    func testSegmentGapCannotBecomeNewArchive() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        let d = root.appendingPathComponent(SpeedStreamArchive.folder).appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at:d,withIntermediateDirectories:true)
        for name in ["GPS.jsonl","GPS.part000002.jsonl"] { try Data("{}\n".utf8).write(to:d.appendingPathComponent(name)) }
        XCTAssertThrowsError(try SpeedStreamArchive.recover(sessionID:id,root:root))
        XCTAssertFalse(FileManager.default.fileExists(atPath:d.appendingPathComponent("Manifest.json").path))
    }
    func testConcurrentSealsAndRotatingPressure() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        var limits = SpeedStreamRecorder.Limits(); limits.segmentRecords = 250; limits.pendingRecords = 96
        let r = try SpeedStreamRecorder(root:root,sessionID:id,limits:limits)
        DispatchQueue.concurrentPerform(iterations:50_000) { i in
            _ = r.append(i % 2 == 0 ? "RawGyroscope" : "RawAccelerometer",Sample(receivedUptime:Double(i)/100,value:i))
            if i % 1000 == 0 { r.requestFlush() }
        }
        let m = try r.finish(); XCTAssertEqual(m.metrics.accepted + m.metrics.dropped,50_000)
        XCTAssertEqual(m.metrics.accepted,m.metrics.durable); XCTAssertEqual(m.metrics.pending,0)
        XCTAssertEqual(try r.finish(),m); XCTAssertEqual(try SpeedStreamArchive.load(sessionID:id,root:root),m)
        print("B95 archive overload: attempts=50000 durable=\(m.metrics.durable) drops=\(m.metrics.dropped) errors=\(m.metrics.errors)")
    }
    func testMultiSourceSegmentedPressureAndRecovery() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        var limits = SpeedStreamRecorder.Limits(); limits.segmentRecords = 500
        let streams = ["RawAccelerometer","RawGyroscope","BluetoothTiming","Barometer"]
        do {
            let r = try SpeedStreamRecorder(root:root,sessionID:id,limits:limits)
            for i in 0..<80_000 {
                if i % 500 == 0 { try r.flush() }
                XCTAssertTrue(r.append(streams[i%4],Sample(receivedUptime:Double(i)/100,value:i)))
            }
            try r.flush()
        }
        let m = try SpeedStreamArchive.recover(sessionID:id,root:root)
        XCTAssertEqual(m.metrics.durable,80_000); XCTAssertTrue(m.recovered); XCTAssertFalse(m.complete)
        XCTAssertEqual(m.entries.filter { $0.records > 0 }.count,160); XCTAssertEqual(try SpeedStreamArchive.load(sessionID:id,root:root),m)
        print("B95 archive crash salvage: durable=80000 nonempty_segments=160 origins=4 precrash_unwritten=unknown")
    }

    func testThirtyMinuteSensorVolumeAndSpaceReserve() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        var low = SpeedStreamRecorder.Limits()
        low.reserveBytes = 1 << 50
        XCTAssertThrowsError(try SpeedStreamRecorder(root:root,sessionID:UUID(),limits:low))
        let r = try SpeedStreamRecorder(root:root,sessionID:id)
        for i in 0..<180_000 {
            if i % 750 == 0 { try r.flush() }
            XCTAssertTrue(r.append("RawAccelerometer",Sample(receivedUptime:Double(i)/100,value:i)))
        }
        let m = try r.finish()
        XCTAssertTrue(m.complete); XCTAssertEqual(m.metrics.durable,180_000)
        XCTAssertEqual(m.entries.filter { $0.name == "RawAccelerometer" }.count,6)
        XCTAssertEqual(m.metrics.dropped,0); XCTAssertEqual(m.metrics.errors,0)
        print("B95 archive 30-minute equivalent (accelerated): emitted=180000 durable=\(m.metrics.durable) segments=6 rejected_unavailable_reserve=true")
    }

    func testExtendedRideDurationFlowsThroughRecoveryAndStop() {
        for duration in SpeedRunPolicy.rideDurations {
            var p = SpeedPollingCoordinator()
            p.beginRide(now:100,linkID:UUID(),rate:5,duration:duration)
            XCTAssertEqual(p.rideSeconds,Double(duration))
            XCTAssertEqual(SpeedRunPolicy.remainingRideSeconds(start:100,now:102,duration:p.rideSeconds),duration-2)
            XCTAssertTrue(SpeedRunPolicy.canContinuePhoneOnly(rideStarted:true,elapsed:Double(duration)-1,duration:p.rideSeconds))
            if case .completed = p.next(now:100+Double(duration)) {} else { XCTFail("deadline") }
        }
        var p = SpeedPollingCoordinator()
        p.beginRide(now:1,linkID:UUID(),rate:5,duration:86400)
        XCTAssertEqual(p.mode,.failed)
    }
    func testIdleSyncAndStalledQueueHaveSeparateHealth() {
        var m = SpeedStreamMetrics()
        m.written = 1; m.durable = 1; m.lastDurableProgressUptime = 10; m.lastFlushUptime = 99
        XCTAssertTrue(m.captureHealthy(now:100))
        m.pending = 1; m.oldestPendingAgeMS = 10_000
        XCTAssertFalse(m.captureHealthy(now:100))
        m.oldestPendingAgeMS = 1
        XCTAssertTrue(m.captureHealthy(now:100))
        m.written = 2; m.oldestUndurableUptime = 90
        XCTAssertFalse(m.captureHealthy(now:100))
    }
    // Optional two-hour *volume* probe. No sleep and no real sensors or radio.
    func testTwoHourMultiSourceVolume() throws {
        let root = tmp(), id = UUID()
        defer { try? FileManager.default.removeItem(at:root) }
        let r = try SpeedStreamRecorder(root:root,sessionID:id)
        for i in 0..<720_000 {
            if i % 300 == 0 { try r.flush() }
            let t = Double(i)/100
            let sample = Sample(receivedUptime:t,value:i)
            XCTAssertTrue(r.append("RawAccelerometer",sample))
            XCTAssertTrue(r.append("RawGyroscope",sample))
            if i % 2 == 0 { XCTAssertTrue(r.append("VehicleSpeed",sample)) }
        }
        let m = try r.finish()
        XCTAssertTrue(m.complete); XCTAssertEqual(m.metrics.durable,1_800_000)
        XCTAssertEqual(m.metrics.counts["RawAccelerometer"],720_000)
        XCTAssertEqual(m.metrics.counts["RawGyroscope"],720_000)
        XCTAssertEqual(m.metrics.counts["VehicleSpeed"],360_000)
        XCTAssertEqual(m.metrics.dropped,0); XCTAssertEqual(m.metrics.errors,0)
        print("B95 two-hour equivalent *accelerated* simplified rows: durable=\(m.metrics.durable) nonempty_segments=\(m.entries.filter { $0.records > 0 }.count) bytes=\(m.metrics.bytes) drops=0 errors=0")
    }
}
