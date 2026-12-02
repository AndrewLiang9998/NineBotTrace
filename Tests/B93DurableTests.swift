import Foundation
import XCTest
@testable import TraceCore

final class B93DurableTests: XCTestCase {
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("trace-b93-"+UUID().uuidString) }
    private func metadata(_ id: UUID) -> SpeedSessionMetadata {
        .init(sessionID:id,captureBuild:"0.9.65-B93",createdEpoch:1700000000,startUptime:100,mode:"connectionOnly")
    }
    private func orphan(_ root:URL,_ id:UUID) throws {
        let recorder=try SpeedStreamRecorder(root:root,sessionID:id,metadata:metadata(id))
        XCTAssertEqual(recorder.metrics().durableCounts["SensorEvents"],1)
        XCTAssertTrue(recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:UUID(),requestID:nil,event:"handshakeQueued",uptime:101,firstReceiptUptime:nil,queuedUptime:nil,value:45,unit:"byte",detail:"payloadOmitted")))
        try recorder.flush()
        // intentionally no finish and no summary
    }
    func testProvenanceBeforeFirstCheckpointAndMultipleOrphans() throws {
        let r=root();defer{try? FileManager.default.removeItem(at:r)}
        let ids=[UUID(),UUID()];for id in ids {try orphan(r,id)}
        var recovered=Set<UUID>()
        for _ in ids {
            try SpeedStreamArchive.prepareOrphanRecovery(root:r)
            let report=try XCTUnwrap(SpeedRecoveryJournal.recover(root:r))
            XCTAssertTrue(report.validClosed);XCTAssertEqual(report.captureBuild,"0.9.65-B93")
            XCTAssertEqual(report.createdEpoch,1700000000);XCTAssertEqual(report.startUptime,100)
            XCTAssertEqual(report.endUptime,101);XCTAssertTrue(report.markers.contains{$0.kind=="handshakeQueued"})
            XCTAssertTrue(report.incomplete);XCTAssertTrue(recovered.insert(report.id).inserted)
            try EvidenceCatalog.storeDiagnostic(report,id:report.id,kind:"speed",applicationSupport:r)
            try SpeedRecoveryJournal.removeCommitted(id:report.id,root:r)
        }
        XCTAssertEqual(recovered,Set(ids));XCTAssertFalse(SpeedStreamArchive.hasUncommitted(root:r))
    }
    func testLegacyBuildIsUnknownNotFabricated() throws {
        let r=root();defer{try? FileManager.default.removeItem(at:r)}
        let id=UUID();do {let recorder=try SpeedStreamRecorder(root:r,sessionID:id);try recorder.flush()}
        try SpeedStreamArchive.prepareOrphanRecovery(root:r)
        let report=try XCTUnwrap(SpeedRecoveryJournal.recover(root:r));XCTAssertNil(report.captureBuild);XCTAssertTrue(report.validClosed)
    }
    func testCorruptCheckpointAndManifestDoNotBlockGoodSession() throws {
        let r=root();defer{try? FileManager.default.removeItem(at:r)}
        let good=UUID(),bad=UUID();try orphan(r,good);try orphan(r,bad)
        let badManifest=r.appendingPathComponent("SpeedStreams-v2/"+bad.uuidString+"/Manifest.json")
        try Data("{broken".utf8).write(to:badManifest)
        let journal=try EvidenceCatalog.localPrivateDirectory(r,name:"SpeedRecovery-v1").appendingPathComponent("current.json")
        try Data("broken".utf8).write(to:journal)
        try SpeedStreamArchive.prepareOrphanRecovery(root:r)
        let report=try XCTUnwrap(SpeedRecoveryJournal.recover(root:r));XCTAssertEqual(report.id,good)
        try EvidenceCatalog.storeDiagnostic(report,id:good,kind:"speed",applicationSupport:r)
        try SpeedRecoveryJournal.removeCommitted(id:good,root:r)
        try SpeedStreamArchive.prepareOrphanRecovery(root:r)
        XCTAssertFalse(SpeedStreamArchive.hasUncommitted(root:r));XCTAssertEqual(SpeedStreamArchive.quarantineCount(root:r),2)
        XCTAssertEqual(try Data(contentsOf:badManifest),Data("{broken".utf8))
    }
    func testB105MixedRecoveredProfilesNeverBecomeSpeedEvidence() throws {
        for profiles in [[SpeedVehicleProfile.mmax2.id, SpeedVehicleProfile.legacyUART.id], [SpeedVehicleProfile.mmax2.id, "unknown-profile"]] {
            let r = root(); defer { try? FileManager.default.removeItem(at:r) }
            let id = UUID()
            do {
                let recorder = try SpeedStreamRecorder(root:r,sessionID:id,metadata:metadata(id))
                for (index, profile) in profiles.enumerated() {
                    var read = SpeedReadObservation(id:index+1,stage:"ride",targetHz:5,register:38,queuedUptime:101+Double(index))
                    read.profileID = profile
                    XCTAssertTrue(recorder.append("VehicleSpeed",read))
                }
                try recorder.flush()
            }
            try SpeedStreamArchive.prepareOrphanRecovery(root:r)
            let report = try XCTUnwrap(SpeedRecoveryJournal.recover(root:r))
            XCTAssertNil(report.vehicleProfileID)
            XCTAssertTrue(report.reads.isEmpty)
            XCTAssertEqual(report.omittedReads,2)
            XCTAssertEqual(report.recoveredRawCounts?["VehicleSpeed"],2)
            XCTAssertTrue(report.incomplete)
        }
    }
    func testPressure1ContinuousDurableRecords() throws {
        let r=root();defer{try? FileManager.default.removeItem(at:r)};let id=UUID()
        let recorder=try SpeedStreamRecorder(root:r,sessionID:id,metadata:metadata(id));let link=UUID()
        let n=30000
        for i in 0..<n {
            if i%1000==0 {try recorder.flush()}
            XCTAssertTrue(recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:link,requestID:i,event:"synthetic",uptime:100+Double(i)*0.01,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:nil)))
        }
        let m=try recorder.finish();XCTAssertTrue(m.complete);XCTAssertEqual(m.metrics.durable,n+1);XCTAssertEqual(m.metrics.pending,0)
        XCTAssertEqual(try SpeedStreamArchive.load(sessionID:id,root:r),m)
        print("B93 PRESSURE 1: \(m.metrics.durable) durable records, SHA-256 verified")
    }
    func testPressure2ConcurrentBoundedWriterAndFault() throws {
        let r=root();defer{try? FileManager.default.removeItem(at:r)};let id=UUID()
        var limits=SpeedStreamRecorder.Limits();limits.pendingRecords=32;limits.totalBytes=256*1024
        let recorder=try SpeedStreamRecorder(root:r,sessionID:id,limits:limits,metadata:metadata(id));let link=UUID()
        DispatchQueue.concurrentPerform(iterations:12000) { i in
            _=recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:link,requestID:i,event:"burst",uptime:100+Double(i)*0.001,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:nil))
        }
        let m=try recorder.finish();XCTAssertFalse(m.complete);XCTAssertGreaterThan(m.metrics.errors+m.metrics.dropped,0)
        XCTAssertEqual(m.metrics.accepted+m.metrics.dropped,12001);XCTAssertEqual(m.metrics.pending,0)
        XCTAssertEqual(m.metrics.durable,m.metrics.written);XCTAssertEqual(try SpeedStreamArchive.load(sessionID:id,root:r),m)
        XCTAssertFalse(recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:link,requestID:nil,event:"late",uptime:999,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:nil)))
        XCTAssertEqual(try recorder.finish(),m)
        print("B93 PRESSURE 2: 12000 concurrent attempts, durable=\(m.metrics.durable), dropped=\(m.metrics.dropped), errors=\(m.metrics.errors), immutable seal verified")
    }
}
