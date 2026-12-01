import Foundation
import XCTest
@testable import TraceCore

final class B94IntegrityTests:XCTestCase {
    func testAllEightCredentialTransportCombinations() {
        let keys=[Data(repeating:1,count:32),Data(repeating:2,count:32)]
        var planner=HandshakeRecoveryPlanner(),mode=HandshakeRecoveryPlanner.Mode(conservative:false,acknowledged:false)
        while let next=planner.next(keys:keys,current:mode,supportedAcknowledgements:[true,false]) {
            XCTAssertTrue(planner.record(key:next.key,mode:next.mode)); mode=next.mode
            XCTAssertFalse(planner.record(key:next.key,mode:next.mode))
        }
        XCTAssertEqual(planner.attempted.count,8)
        var restricted=HandshakeRecoveryPlanner();restricted.reject(keys[0])
        while let next=restricted.next(keys:keys,current:mode,supportedAcknowledgements:[false]) {
            XCTAssertEqual(next.key,keys[1]);XCTAssertFalse(next.mode.acknowledged);XCTAssertTrue(restricted.record(key:next.key,mode:next.mode))
        }
        XCTAssertEqual(restricted.attempted.count,2)
        XCTAssertNil(restricted.next(keys:keys,current:mode,supportedAcknowledgements:[]))
    }
    func testUnsupportedProfileAndBuildSchema() {
        XCTAssertNil(SpeedVehicleProfile.resolve(version:255))
        XCTAssertEqual(SpeedVehicleProfile.resolve(version:2)?.speedRegister,0x26)
        XCTAssertFalse(SpeedVehicleProfile.legacyUART.permitsRead(255))
        XCTAssertTrue(SpeedSessionMetadata(sessionID:UUID(),captureBuild:"1.2.3-B999",createdEpoch:10,startUptime:1,mode:"connectionOnly").valid)
        XCTAssertFalse(SpeedSessionMetadata(sessionID:UUID(),captureBuild:"invalid",createdEpoch:10,startUptime:1,mode:"connectionOnly").valid)
    }
    func testIndependentRecoveryAndIntegrityMismatch() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:root)}
        let good=UUID(),bad=UUID(),active=UUID()
        func write(_ id:UUID, finish:Bool) throws -> SpeedStreamRecorder {
            let recorder=try SpeedStreamRecorder(root:root,sessionID:id,metadata:.init(sessionID:id,captureBuild:"1.2.3-B999",createdEpoch:1000,startUptime:100,mode:"connectionOnly"))
            XCTAssertTrue(recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:UUID(),requestID:nil,event:"handshakeQueued",uptime:101,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:nil)))
            try recorder.flush();if finish {_=try recorder.finish()};return recorder
        }
        _=try write(good,finish:false);_=try write(bad,finish:true)
        let file=root.appendingPathComponent("SpeedStreams-v2/\(bad.uuidString)/BluetoothTiming.jsonl")
        let before=try Data(contentsOf:file);try Data(String(decoding:before,as:UTF8.self).replacingOccurrences(of:"handshakeQueued",with:"handshakeChange").utf8).write(to:file)
        let candidates=try SpeedStreamArchive.recoveryCandidates(root:root)
        let running=try write(active,finish:false)
        let result=SpeedStreamArchive.recoverInactive(root:root,candidates:candidates)
        XCTAssertEqual(result.recovered,1);XCTAssertEqual(result.quarantined,1);XCTAssertEqual(result.deferred,0)
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path));XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("SessionDiagnostics-v1/speed-\(active.uuidString).json").path))
        let report=try XCTUnwrap(SpeedRecoveryJournal.recover(id:good,root:root));XCTAssertEqual(report.captureBuild,"1.2.3-B999");XCTAssertEqual(report.recoveredRawCounts?["BluetoothTiming"],1)
        XCTAssertTrue(running.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:UUID(),requestID:nil,event:"active",uptime:102,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:nil)))
        XCTAssertEqual(try running.finish().metrics.durable,3)
    }
    func testRecoveryUsesTailBeyondPreview() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:root)}
        let id=UUID(),link=UUID()
        do {
            let r=try SpeedStreamRecorder(root:root,sessionID:id,metadata:.init(sessionID:id,captureBuild:"0.9.66-B94",createdEpoch:1000,startUptime:100,mode:"connectionOnly"))
            for i in 0..<2300 {XCTAssertTrue(r.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:link,requestID:nil,event:"marker",uptime:101+Double(i),firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:nil)))}
            try r.flush()
        }
        let result=SpeedStreamArchive.recoverInactive(root:root,candidates:[id]);XCTAssertEqual(result.recovered,1)
        let report=try XCTUnwrap(SpeedRecoveryJournal.recover(id:id,root:root));XCTAssertEqual(report.endUptime,2400);XCTAssertEqual(report.recoveredRawCounts?["BluetoothTiming"],2300);XCTAssertFalse(report.authVerified)
    }
    func testIndependentCheckpointWrites() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:root)}
        var one=SpeedBenchmarkEvidence(id:UUID(),createdEpoch:100,startUptime:1),two=SpeedBenchmarkEvidence(id:UUID(),createdEpoch:100,startUptime:1)
        one.closeEvidence(at:2,epoch:101,reason:"recoveredCheckpoint",recovery:true);two.closeEvidence(at:3,epoch:102,reason:"recoveredCheckpoint",recovery:true)
        try SpeedRecoveryJournal.save(one,root:root);try SpeedRecoveryJournal.save(two,root:root)
        XCTAssertEqual(Set(try SpeedRecoveryJournal.ids(root:root)),Set([one.id,two.id]))
        XCTAssertEqual(try SpeedRecoveryJournal.recover(id:one.id,root:root),one);XCTAssertEqual(try SpeedRecoveryJournal.recover(id:two.id,root:root),two)
    }
}
