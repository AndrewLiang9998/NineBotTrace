import Foundation
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import TraceCore

final class SpeedStreamsB88Tests: XCTestCase {
    struct Sample: Codable, Sendable { let sequence: Int; let receivedUptime: Double; let value: Double }
    private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("b88-stream-"+UUID().uuidString) }
    func testQueuedWrittenDurableAreSeparateAndFinalRoundtrip() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root:root,sessionID:id)
        for i in 0..<1200 { XCTAssertTrue(recorder.append("VehicleSpeed", Sample(sequence:i,receivedUptime:Double(i)/50,value:Double(i%400)*0.1))) }
        try recorder.flush()
        let live = recorder.metrics()
        XCTAssertEqual(live.accepted,1200); XCTAssertEqual(live.written,1200); XCTAssertEqual(live.durable,1200); XCTAssertEqual(live.pending,0)
        let manifest = try recorder.finish()
        XCTAssertTrue(manifest.valid); XCTAssertTrue(manifest.complete)
        XCTAssertEqual(manifest.entries.count, SpeedStreamArchive.names.count)
        XCTAssertEqual(try SpeedStreamArchive.load(sessionID:id,root:root),manifest)
        XCTAssertEqual(try recorder.finish(),manifest)
        XCTAssertFalse(recorder.append("VehicleSpeed",Sample(sequence:1201,receivedUptime:99,value:0)))
        XCTAssertEqual(try recorder.finish(),manifest)
        let records = try SpeedStreamArchive.exportRecords(sessionID:id,root:root)
        XCTAssertEqual(records.count,manifest.entries.count+1)
        XCTAssertTrue(records.allSatisfy(EvidenceCatalog.isExportable))
        let bundle = try EvidenceCatalog.export(records:records,applicationSupport:root,temporaryRoot:root)
        XCTAssertEqual(bundle.manifest.entries.count,records.count)
    }
    func testUnknownStreamAndNonFiniteJSONCannotCountAsWritten() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root:root,sessionID:UUID())
        XCTAssertFalse(recorder.append("../credentials",Sample(sequence:0,receivedUptime:0,value:1)))
        XCTAssertTrue(recorder.append("GPS",Sample(sequence:1,receivedUptime:1,value:.nan)))
        let m = try recorder.finish()
        XCTAssertFalse(m.complete); XCTAssertEqual(m.metrics.dropped,1); XCTAssertEqual(m.metrics.errors,1); XCTAssertEqual(m.metrics.written,0)
    }
    func testStorageBudgetFailureKeepsPreviousCompleteLines() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.totalBytes = 100; limits.reserveBytes = 0
        let recorder = try SpeedStreamRecorder(root:root,sessionID:UUID(),limits:limits)
        for i in 0..<30 { _ = recorder.append("GPS",Sample(sequence:i,receivedUptime:Double(i),value:2)) }
        let m = try recorder.finish()
        XCTAssertFalse(m.complete); XCTAssertGreaterThan(m.metrics.errors,0); XCTAssertGreaterThan(m.metrics.written,0)
        XCTAssertEqual(m.metrics.accepted,m.metrics.written+m.metrics.errors)
        XCTAssertLessThanOrEqual(m.metrics.bytes,100)
    }
    func testBoundedConcurrentIngressAccountsForEveryAttempt() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        var limits = SpeedStreamRecorder.Limits(); limits.pendingRecords = 4
        let recorder = try SpeedStreamRecorder(root:root,sessionID:UUID(),limits:limits)
        DispatchQueue.concurrentPerform(iterations:4000) { i in _ = recorder.append("RawGyroscope",Sample(sequence:i,receivedUptime:Double(i)/100,value:0.1)) }
        let m = try recorder.finish()
        XCTAssertEqual(m.metrics.accepted + m.metrics.dropped,4000)
        XCTAssertEqual(m.metrics.written,m.metrics.accepted); XCTAssertEqual(m.metrics.durable,m.metrics.written)
        XCTAssertGreaterThan(m.metrics.dropped,0); XCTAssertEqual(m.metrics.pending,0); XCTAssertFalse(m.complete)
    }
    func testTamperingAfterSealRejectedBeforeExport() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at:root) }
        let recorder = try SpeedStreamRecorder(root:root,sessionID:id)
        _ = recorder.append("GPS",Sample(sequence:1,receivedUptime:1,value:1)); _ = try recorder.finish()
        let file = root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString+"/GPS.jsonl")
        let h = try FileHandle(forWritingTo:file); try h.seekToEnd(); try h.write(contentsOf:Data("{}\n".utf8)); try h.close()
        XCTAssertThrowsError(try SpeedStreamArchive.exportRecords(sessionID:id,root:root))
    }
    func testCrashRecoveryPreservesTruncatedOriginalWithoutInventingSamples() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at:root) }
        let directory = root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let original = Data("{\"sequence\":1}\n{\"sequence\":2}\n{\"sequence\":".utf8)
        let file = directory.appendingPathComponent("VehicleSpeed.jsonl"); try original.write(to:file)
        let m = try SpeedStreamArchive.recover(sessionID:id,root:root)
        XCTAssertTrue(m.recovered); XCTAssertFalse(m.complete); XCTAssertEqual(m.metrics.written,2)
        XCTAssertEqual(m.entries.first?.trailingBytes,12); XCTAssertEqual(try Data(contentsOf:file),original)
        XCTAssertEqual(try SpeedStreamArchive.recover(sessionID:id,root:root),m)
        XCTAssertFalse(try SpeedStreamArchive.exportRecords(sessionID:id,root:root).isEmpty)
    }
    func testCannotOverwriteAnotherSessionDirectory() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at:root) }
        let first = try SpeedStreamRecorder(root:root,sessionID:id)
        _ = first.append("GPS",Sample(sequence:1,receivedUptime:1,value:1)); _ = try first.finish()
        XCTAssertThrowsError(try SpeedStreamRecorder(root:root,sessionID:id))
        XCTAssertTrue(try SpeedStreamArchive.load(sessionID:id,root:root).complete)
    }
    func testCrashBeforeFirstSummaryCheckpointRecoversActualStream() throws {
        let root=temporary(), id=UUID(); defer { try? FileManager.default.removeItem(at:root) }
        var recorder: SpeedStreamRecorder?=try SpeedStreamRecorder(root:root,sessionID:id)
        let motion=B82RideEvidence.Motion(sampleUptime:10,receivedUptime:10.002,receivedEpoch:1010.002,
            accelerationG:[0,0,0],gravityG:[0,0,1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1])
        _=recorder?.append("DeviceMotion",motion); try recorder?.flush(); recorder=nil
        XCTAssertFalse(SpeedRecoveryJournal.hasPending(root:root)); XCTAssertTrue(SpeedStreamArchive.hasUncommitted(root:root))
        try SpeedStreamArchive.prepareOrphanRecovery(root:root)
        let report=try XCTUnwrap(SpeedRecoveryJournal.recover(root:root))
        XCTAssertEqual(report.id,id); XCTAssertEqual(report.motion,[motion]); XCTAssertTrue(report.incomplete)
        XCTAssertTrue(report.validClosed); XCTAssertEqual(report.streams?.metrics.written,1)
        try EvidenceCatalog.storeDiagnostic(report,id:id,kind:"speed",applicationSupport:root)
        XCTAssertFalse(SpeedStreamArchive.hasUncommitted(root:root))
    }
    func testSymlinkStreamIsRejected() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at:root) }
        let recorder = try SpeedStreamRecorder(root:root,sessionID:id); _ = try recorder.finish()
        let file = root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString+"/GPS.jsonl")
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createSymbolicLink(at:file,withDestinationURL:root.appendingPathComponent("outside"))
        XCTAssertThrowsError(try SpeedStreamArchive.load(sessionID:id,root:root))
    }
    func testManifestCannotClaimCompleteAfterMissingStream() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at:root) }
        let recorder = try SpeedStreamRecorder(root:root,sessionID:id); _ = try recorder.finish()
        try FileManager.default.removeItem(at:root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString+"/GPS.jsonl"))
        XCTAssertThrowsError(try SpeedStreamArchive.load(sessionID:id,root:root))
    }
}

final class SpeedCSCB88Tests: XCTestCase {
    private func packet(_ count: UInt32,_ ticks: UInt16) -> [UInt8] {
        [1,UInt8(truncatingIfNeeded:count),UInt8(truncatingIfNeeded:count>>8),UInt8(truncatingIfNeeded:count>>16),UInt8(truncatingIfNeeded:count>>24),UInt8(truncatingIfNeeded:ticks),UInt8(truncatingIfNeeded:ticks>>8)]
    }
    func testKnownWheelSpeedAndSingleEventTimeWrap() {
        var d = SpeedCSCDecoder()
        XCTAssertEqual(d.ingest(packet(9,64000),uptime:0,epoch:999,circumferenceMM:2000).status,"baseline")
        XCTAssertEqual(d.ingest(packet(10,65024),uptime:1,epoch:1000,circumferenceMM:2000).status,"eventAgeBaseline")
        let v = d.ingest(packet(11,512),uptime:2,epoch:1001,circumferenceMM:2000)
        XCTAssertEqual(v.speedKPH,7.2); XCTAssertEqual(v.deltaEventSeconds,1)
    }
    func testCounterDecreaseResetsAndNeverProducesHugeSpeed() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(.max,100),uptime:1,epoch:1001,circumferenceMM:2000)
        let v = d.ingest(packet(0,200),uptime:2,epoch:1002,circumferenceMM:2000)
        XCTAssertEqual(v.status,"wheelCounterReset"); XCTAssertNil(v.speedKPH)
    }
    func testLongStopCannotHideMultipleEventWraps() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(0,0),uptime:0,epoch:1000,circumferenceMM:2000)
        _ = d.ingest(packet(1,1024),uptime:1,epoch:1001,circumferenceMM:2000)
        for i in 2...66 { _ = d.ingest(packet(1,1024),uptime:Double(i),epoch:1000+Double(i),circumferenceMM:2000) }
        let v = d.ingest(packet(2,3072),uptime:67,epoch:1067,circumferenceMM:2000)
        XCTAssertEqual(v.status,"ambiguousEventTimeWrap"); XCTAssertNil(v.speedKPH)
    }
    func testNoCircumferenceNoFakeSpeedAndNoDefaultZero() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(1,1024),uptime:1,epoch:1001,circumferenceMM:nil)
        _ = d.ingest(packet(2,2048),uptime:2,epoch:1002,circumferenceMM:nil)
        let v = d.ingest(packet(3,3072),uptime:3,epoch:1003,circumferenceMM:nil)
        XCTAssertNil(v.speedKPH); XCTAssertEqual(v.status,"circumferenceRequired")
        XCTAssertNil(d.ingest(packet(3,3072),uptime:4,epoch:1004,circumferenceMM:nil).speedKPH)
    }
    func testMalformedAndCadenceOnlyFrames() {
        var d = SpeedCSCDecoder()
        for bad: [UInt8] in [[],[0x80],[1,0],[3,0,0,0,0,0,0]] {
            XCTAssertEqual(d.ingest(bad,uptime:1,epoch:1,circumferenceMM:2000).status,"invalidPacket")
        }
        let v = d.ingest([2,2,0,0,4],uptime:1,epoch:1,circumferenceMM:2000)
        XCTAssertEqual(v.status,"noWheelData"); XCTAssertEqual(v.crankRevolutions,2)
    }
}

extension SpeedStreamsB88Tests {
    func testWholeSessionBudgetRejectsSparseFilesBeforeParsing() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Sparse files avoid allocating hundreds of megabytes in the test.
        // Each fits the per-file ceiling; together they must fail preflight.
        for name in ["GPS", "RawAccelerometer"] {
            let file = root.appendingPathComponent(name + ".jsonl")
            XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data()))
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: 128 * 1024 * 1024 + 1); try handle.close()
        }
        XCTAssertThrowsError(try SpeedStreamArchive.entries(in: root)) { error in
            guard case EvidenceCatalog.Failure.tooLarge = error else { return XCTFail("Expected session budget rejection: \(error)") }
        }
    }
    func testCancelledStreamScanDoesNotReadFiles() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: root.appendingPathComponent("GPS.jsonl"))
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try SpeedStreamArchive.entries(in: root)
        }
        do { _ = try await task.value; XCTFail("A cancelled scan must not report success") }
        catch is CancellationError {} catch { XCTFail("Unexpected cancellation result: \(error)") }
    }
    func testExportPinsEveryRawDigestAndExactManifestBytes() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root: root, sessionID: id)
        XCTAssertTrue(recorder.append("GPS", Sample(sequence: 1, receivedUptime: 1, value: 2)))
        let manifest = try recorder.finish()
        let manifestFile = root.appendingPathComponent("SpeedStreams-v2/" + id.uuidString + "/Manifest.json")
        // Whitespace preserves the decoded manifest but changes its original
        // bytes: the bound hash must use the file, not a re-encoded structure.
        let spaced = Data("\n ".utf8) + (try Data(contentsOf: manifestFile)) + Data(" \n".utf8)
        try spaced.write(to: manifestFile)
        let records = try SpeedStreamArchive.exportRecords(sessionID: id, root: root, expectedManifest: manifest)
        XCTAssertEqual(records.count, manifest.entries.count + 1)
        for record in records {
            let bytes = try Data(contentsOf: root.appendingPathComponent(record.relativePath))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(record.expectedSHA256, digest)
        }
        XCTAssertEqual(try SpeedStreamArchive.load(sessionID: id, root: root), manifest)
    }
    func testExportCannotRetargetAnExpectedManifest() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root: root, sessionID: id)
        var expected = try recorder.finish()
        expected.meaning += "; different prior manifest"
        XCTAssertTrue(expected.valid)
        XCTAssertThrowsError(try SpeedStreamArchive.exportRecords(sessionID: id, root: root, expectedManifest: expected)) { error in
            guard case EvidenceCatalog.Failure.sourceChanged = error else { return XCTFail("Expected manifest identity rejection: \(error)") }
        }
    }
    func testManifestDuplicateKeysCannotBypassStrictLoading() throws {
        let root = temporary(), id = UUID(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root: root, sessionID: id); _ = try recorder.finish()
        let file = root.appendingPathComponent("SpeedStreams-v2/" + id.uuidString + "/Manifest.json")
        let original = try Data(contentsOf: file)
        let duplicate = Data("{\"schema\":\"SpeedStreams-v2\",".utf8) + original.dropFirst()
        try duplicate.write(to: file)
        XCTAssertThrowsError(try SpeedStreamArchive.load(sessionID: id, root: root))
    }
    func testManifestCannotInflatePerStreamCountsOrLoseQueuedRecords() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root: root,sessionID: UUID())
        _ = recorder.append("GPS",Sample(sequence: 1,receivedUptime: 1,value: 1))
        let good = try recorder.finish()
        var wrong = good.metrics; wrong.counts["GPS"] = 100
        XCTAssertFalse(SpeedStreamManifest(sessionID: good.sessionID,entries: good.entries,metrics: wrong,recovered: false,complete: true).valid)
        wrong = good.metrics; wrong.durableCounts["GPS"] = 100
        XCTAssertFalse(SpeedStreamManifest(sessionID: good.sessionID,entries: good.entries,metrics: wrong,recovered: false,complete: true).valid)
        wrong = good.metrics; wrong.accepted += 1
        XCTAssertFalse(SpeedStreamManifest(sessionID: good.sessionID,entries: good.entries,metrics: wrong,recovered: false,complete: true).valid)
        wrong = good.metrics; wrong.lastFlushUptime = .nan
        XCTAssertFalse(SpeedStreamManifest(sessionID: good.sessionID,entries: good.entries,metrics: wrong,recovered: false,complete: false).valid)
    }
    func testMaliciousManifestCountsCannotOverflowValidation() {
        let e = SpeedStreamEntry(name: "GPS",file: "GPS.jsonl",records: Int.max,bytes: Int64.max,sha256: String(repeating: "0",count: 64),invalidLines: 0,trailingBytes: 0)
        let e2 = SpeedStreamEntry(name: "DeviceMotion",file: "DeviceMotion.jsonl",records: Int.max,bytes: Int64.max,sha256: String(repeating: "0",count: 64),invalidLines: 0,trailingBytes: 0)
        var m = SpeedStreamMetrics(); m.accepted = Int.max; m.written = Int.max; m.durable = Int.max
        XCTAssertFalse(SpeedStreamManifest(sessionID: UUID(),entries: [e,e2],metrics: m,recovered: false,complete: false).valid)
    }
    func testRecoveryCountsEntireOversizedTrailingFragment() throws {
        let root = temporary(),id = UUID(); defer { try? FileManager.default.removeItem(at: root) }
        let d = root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString)
        try FileManager.default.createDirectory(at: d,withIntermediateDirectories: true)
        let tail = Data(repeating: 0x78,count: 200_000)
        let bytes = Data("{\"sequence\":1}\n".utf8)+tail
        let file = d.appendingPathComponent("GPS.jsonl"); try bytes.write(to: file)
        let m = try SpeedStreamArchive.recover(sessionID: id,root: root)
        XCTAssertEqual(m.entries.first?.trailingBytes,200_000)
        XCTAssertEqual(m.entries.first?.records,1); XCTAssertFalse(m.complete)
        XCTAssertEqual(try Data(contentsOf: file),bytes)
    }
    func testFinishAndConcurrentAdmissionHaveConsistentAccounting() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SpeedStreamRecorder(root: root,sessionID: UUID())
        let group = DispatchGroup()
        for worker in 0..<4 {
            group.enter(); DispatchQueue.global().async {
                for i in 0..<1000 { _ = recorder.append("GPS",Sample(sequence: worker*1000+i,receivedUptime: Double(i),value: 1)) }
                group.leave()
            }
        }
        let final = try recorder.finish(); group.wait()
        XCTAssertTrue(final.valid)
        XCTAssertEqual(final.metrics.pending,0)
        XCTAssertEqual(final.metrics.accepted,final.metrics.written)
        XCTAssertEqual(final,try recorder.finish())
    }
}

extension SpeedCSCB88Tests {
    func testFirstCounterChangeCannotAssumeInitialEventAge() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(10,1024),uptime: 100,epoch: 1100,circumferenceMM: 2000)
        let firstChange = d.ingest(packet(11,2048),uptime: 101,epoch: 1101,circumferenceMM: 2000)
        XCTAssertEqual(firstChange.status,"eventAgeBaseline"); XCTAssertNil(firstChange.speedKPH)
        let next = d.ingest(packet(12,3072),uptime: 102,epoch: 1102,circumferenceMM: 2000)
        XCTAssertEqual(next.speedKPH,7.2)
    }
    func testWrapGuardIncludesPreviousEventBracketUncertainty() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(0,0),uptime: 0,epoch: 1000,circumferenceMM: 2000)
        _ = d.ingest(packet(1,1024),uptime: 2,epoch: 1002,circumferenceMM: 2000)
        for i in 3...64 { _ = d.ingest(packet(1,1024),uptime: Double(i),epoch: 1000+Double(i),circumferenceMM: 2000) }
        // 63 s since the changed packet but 65 s since its lower event bound:
        // treating delta ticks=1 s as an unambiguous measurement would be wrong.
        let next = d.ingest(packet(2,2048),uptime: 65,epoch: 1065,circumferenceMM: 2000)
        XCTAssertEqual(next.status,"ambiguousEventTimeWrap"); XCTAssertNil(next.speedKPH)
    }
    func testInconsistentEventCounterRequiresFreshBaseline() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(0,0),uptime: 0,epoch: 1000,circumferenceMM: 2000)
        _ = d.ingest(packet(1,1024),uptime: 1,epoch: 1001,circumferenceMM: 2000)
        XCTAssertEqual(d.ingest(packet(1,2048),uptime: 2,epoch: 1002,circumferenceMM: 2000).status,"inconsistentCounter")
        XCTAssertEqual(d.ingest(packet(2,3072),uptime: 3,epoch: 1003,circumferenceMM: 2000).status,"eventAgeBaseline")
        XCTAssertEqual(d.ingest(packet(3,4096),uptime: 4,epoch: 1004,circumferenceMM: 2000).speedKPH,7.2)
    }
    func testNonFiniteCircumferenceCannotPoisonRawJSON() throws {
        var d = SpeedCSCDecoder()
        let result = d.ingest(packet(1,1024),uptime: 1,epoch: 1001,circumferenceMM: .nan)
        XCTAssertNil(result.circumferenceMM); XCTAssertNoThrow(try JSONEncoder().encode(result))
    }
}

extension SpeedCSCB88Tests {
    func testOversizedPacketReportsOriginalLengthAndTruncation() {
        var decoder = SpeedCSCDecoder()
        let original = packet(1,1024)+[UInt8](repeating: 0xaa,count: 50)
        let result = decoder.ingest(original,uptime: 1,epoch: 1001,circumferenceMM: 2000)
        XCTAssertEqual(result.status,"invalidPacket"); XCTAssertEqual(result.rawByteCount,57)
        XCTAssertEqual(result.raw.count,32); XCTAssertEqual(result.rawTruncated,true); XCTAssertNil(result.speedKPH)
    }
    func testZeroEventIntervalReestablishesFreshBaseline() {
        var d = SpeedCSCDecoder()
        _ = d.ingest(packet(0,0),uptime: 0,epoch: 1000,circumferenceMM: 2000)
        _ = d.ingest(packet(1,1024),uptime: 1,epoch: 1001,circumferenceMM: 2000)
        XCTAssertEqual(d.ingest(packet(2,1024),uptime: 2,epoch: 1002,circumferenceMM: 2000).status,"zeroEventInterval")
        XCTAssertEqual(d.ingest(packet(3,2048),uptime: 3,epoch: 1003,circumferenceMM: 2000).status,"eventAgeBaseline")
        XCTAssertEqual(d.ingest(packet(4,3072),uptime: 4,epoch: 1004,circumferenceMM: 2000).speedKPH,7.2)
    }
}
