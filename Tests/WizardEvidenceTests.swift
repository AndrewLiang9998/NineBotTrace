import Foundation
import XCTest
@testable import TraceCore

final class WizardEvidenceTests: XCTestCase {
    func testNetworkLabelsDoNotConfirmOwnership() {
        XCTAssertEqual(NetworkIdentityStatus.classify(localIP: "192.168.1.3", ssid: "DIRECT-Printer"), .suspectedDashboard)
        XCTAssertEqual(NetworkIdentityStatus.classify(localIP: "192.168.1.3", ssid: "NINEBOT-example"), .suspectedDashboard)
        XCTAssertEqual(NetworkIdentityStatus.classify(localIP: "192.168.1.3", ssid: "Home"), .otherWiFi)
        XCTAssertEqual(NetworkIdentityStatus.classify(localIP: "192.168.1.3", ssid: nil), .unknownWiFiIdentity)
        XCTAssertEqual(NetworkIdentityStatus.classify(localIP: nil, ssid: "Home"), .noIPv4)
        XCTAssertFalse(IPv4Syntax.isValid("192.168.1.999"))
    }
    func testInterruptedStageNeverFabricatesCompletion() {
        XCTAssertEqual(WizardStep.scanningBefore.resumeStep, .readyBefore)
        XCTAssertEqual(WizardStep.scanningAfter.resumeStep, .switchToNinebot)
        XCTAssertEqual(WizardStep.done.resumeStep, .done)
    }
    func testClockRollbackAndDrift() {
        XCTAssertTrue(WizardClock.isValid(startWall:1000,startUptime:5,nowWall:1100,nowUptime:105))
        XCTAssertFalse(WizardClock.isValid(startWall:1000,startUptime:100,nowWall:1010,nowUptime:2))
        XCTAssertFalse(WizardClock.isValid(startWall:1000,startUptime:5,nowWall:1150,nowUptime:105))
        XCTAssertFalse(WizardClock.isValid(startWall:.nan,startUptime:5,nowWall:1150,nowUptime:105))
    }
    func testReportContainsOnlyMetadataAndUnverifiedState() throws {
        let observation = WizardObservation(network:.unknownWiFiIdentity,likelyBroadcastCount:0,bluetoothAvailable:false)
        let report = WizardSanitizedReport(clockValid:true,omittedEvents:1,before:observation,after:nil,outcome:.missing,timeline:[.init(epochSeconds:1000,elapsedSeconds:0,stage:.baselineStart)],localLogCount:1,logEvidence:"retained_unverified")
        let data = try JSONEncoder().encode(report)
        let dictionary = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertEqual(dictionary["logEvidence"] as? String,"retained_unverified")
        XCTAssertEqual(dictionary["omittedEvents"] as? Int,1)
        XCTAssertNil(dictionary["localLogs"])
        XCTAssertNil(dictionary["ssid"])
        XCTAssertNil(dictionary["payload"])
    }
}

final class ExperimentalEndpointTests: XCTestCase {
    func testConservativeSinglePrivateTarget() {
        XCTAssertTrue(ExperimentalEndpoint.permits(localIP: "192.168.2.5", targetIP: "192.168.2.8"))
        for invalid in ["192.168.3.8", "8.8.8.8", "192.168.2.5", "192.168.2.0", "192.168.2.255", "192.168.2.08", "example.com"] {
            XCTAssertFalse(ExperimentalEndpoint.permits(localIP: "192.168.2.5", targetIP: invalid))
        }
        XCTAssertFalse(ExperimentalEndpoint.permits(localIP: nil, targetIP: "192.168.2.8"))
    }
}

final class PKLGMetadataIntegrityTests: XCTestCase {
    private func record(length: UInt32 = 9, micros: UInt32 = 0, payload: [UInt8] = [], little: Bool = false, type: UInt8 = 1) -> Data {
        func word(_ x: UInt32) -> [UInt8] {
            let a = [UInt8(truncatingIfNeeded:x >> 24),UInt8(truncatingIfNeeded:x >> 16),UInt8(truncatingIfNeeded:x >> 8),UInt8(truncatingIfNeeded:x)]
            return little ? Array(a.reversed()) : a
        }
        return Data(word(length)+word(100)+word(micros)+[type]+payload)
    }
    private func inspect(_ data: Data, limit: UInt64 = 128*1024*1024) throws -> PKLGFilterSummary {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pklg")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return try PKLGMetadataReader.parse(url: url, maxReadBytes: limit)
    }
    private func acl(_ type: UInt8, _ cid: UInt16, _ body: [UInt8], flags: UInt16 = 0x2040) -> Data {
        func le(_ n: UInt16) -> [UInt8] { [UInt8(truncatingIfNeeded:n),UInt8(truncatingIfNeeded:n>>8)] }
        let packet = le(flags)+le(UInt16(body.count+4))+le(UInt16(body.count))+le(cid)+body
        return record(length: UInt32(9+packet.count), payload: packet,type:type)
    }
    func testClassicHIDConfirmedCandidateAndDisconnect() throws {
        let request = acl(2,1,[2,1,4,0,0x13,0,0x40,0])
        let response = acl(3,1,[3,1,8,0,0x41,0,0x40,0,0,0,0,0])
        let input = acl(3,0x40,[0xA1,0x01,0])
        let unknown = acl(3,0x42,[0xA1,0x01,0])
        let fragmented = acl(3,0x40,[0xA1,0x01,0],flags:0x1040)
        let disconnect = record(length:15,payload:[5,4,0,0x40,0,0x13])
        let r = try inspect(input+request+response+input+unknown+fragmented+disconnect+input)
        XCTAssertEqual(r.classicHID,ClassicHIDSummary(confirmed:1,candidates:3))
        XCTAssertEqual(r.totalRecords,8)
        let data=try JSONEncoder().encode(r)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("0xA1"))
    }
    func testClassicHIDFailedSetupAndWrongResponseNotConfirmed() throws {
        let request = acl(2,1,[2,1,4,0,0x13,0,0x40,0])
        let wrong = acl(3,1,[3,2,8,0,0x41,0,0x40,0,0,0,0,0])
        let failed = acl(3,1,[3,1,8,0,0,0,0x40,0,2,0,0,0])
        let input = acl(3,0x40,[0xA1,1,0])
        XCTAssertEqual(try inspect(request+wrong+input+failed+input).classicHID,ClassicHIDSummary(confirmed:0,candidates:2))
    }
    func testSessionWindowHypothesesAndLifecycle() throws {
        let phases: [WizardTimelineEvent] = [(1000.0,WizardStage.baselineStart),(1010,.baselineDone),(1020,.leftForeground),(1030,.returnedForeground),(1040,.observationDone)].map { .init(epochSeconds:$0.0,elapsedSeconds:$0.0-1000,stage:$0.1) }
        let spec = try XCTUnwrap(WizardLogWindowSpec(timeline: phases, clockValid: true, omitted: 0, timezoneOffset: 28800))
        XCTAssertEqual(spec.offsets,[0,-28800,28800])
        var tracker = WizardLogWindowTracker(spec)
        for (time, hid) in [(999.0,0),(1015,1),(1025,1),(1030,1),(1035,2),(1040,1),(1041,0)] { tracker.observe(epoch: time+28800,hid:hid) }
        let result = tracker.finish()
        XCTAssertEqual(result[0].records,0); XCTAssertFalse(result[0].boundarySamples)
        let shifted = try XCTUnwrap(result.first { $0.offsetSeconds == 28800 })
        XCTAssertTrue(shifted.boundarySamples); XCTAssertEqual(shifted.records,4)
        XCTAssertEqual(shifted.confirmedHID,3); XCTAssertEqual(shifted.foregroundHID,2); XCTAssertEqual(shifted.backgroundHID,1); XCTAssertEqual(shifted.candidateHID,1)
        XCTAssertTrue(WizardLogWindowCheck.valid(result,total:7,hid:.init(confirmed:4,candidates:1)))
        var far = WizardLogWindowTracker(spec)
        far.observe(epoch:0,hid:0); far.observe(epoch:999999,hid:0); far.observe(epoch:1025,hid:1)
        XCTAssertFalse(far.finish()[0].boundarySamples)
        XCTAssertTrue(far.finish().dropFirst().allSatisfy { !$0.boundarySamples && $0.records == 0 })
        XCTAssertNil(WizardLogWindowSpec(timeline: phases,clockValid:false,omitted:0))
        XCTAssertNil(WizardLogWindowSpec(timeline: phases,clockValid:true,omitted:1))
        XCTAssertNil(WizardLogWindowSpec(timeline: phases,clockValid:true,omitted:0,simulated:true))
        XCTAssertNil(WizardLogWindowSpec(timeline:Array(phases.reversed()),clockValid:true,omitted:0))
    }
    func testDirectSessionWindowOnlyForCompleteFile() throws {
        let phases: [WizardTimelineEvent] = [.init(epochSeconds:99,elapsedSeconds:0,stage:.baselineStart),.init(epochSeconds:101,elapsedSeconds:2,stage:.observationDone)]
        let spec = try XCTUnwrap(WizardLogWindowSpec(timeline: phases,clockValid:true,omitted:0))
        let bytes = acl(2,1,[2,1,4,0,0x13,0,0x40,0])+acl(3,1,[3,1,8,0,0x41,0,0x40,0,0,0,0,0])+acl(3,0x40,[0xa1,1,0])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pklg")
        defer {try? FileManager.default.removeItem(at:url)}
        try bytes.write(to:url)
        let summary = try PKLGMetadataReader.parse(url:url,window:spec)
        XCTAssertEqual(summary.sessionChecks?.first?.records,3); XCTAssertEqual(summary.sessionChecks?.first?.confirmedHID,1)
        XCTAssertEqual(summary.sessionChecks?.first?.boundarySamples,false)
        let stream = try PacketLogger.Stream(wallStart:-1,durationMs:1,window:spec)
        try bytes.withUnsafeBytes { try stream.append($0.bindMemory(to:UInt8.self)) }
        XCTAssertEqual(try stream.finish().sessionChecks,summary.sessionChecks)
        try (bytes+Data([1])).write(to:url)
        XCTAssertNil(try PKLGMetadataReader.parse(url:url,window:spec).sessionChecks)
    }
    func testClassicHIDArchiveSummaryValidation() {
        let valid = ArchiveHIDSummary(members:[.init(records:20,hid:.init(confirmed:18,candidates:2))],unreadable:0)
        let invalid = ArchiveHIDSummary(members:[.init(records:20,hid:.init(confirmed:18,candidates:3))],unreadable:0)
        XCTAssertTrue(WizardLogCheck(structure:.archiveChecked,records:nil,fileBytes:100,archiveFormat:.tarGzip,archiveMembers:2,archiveHID:valid).isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.archiveChecked,records:nil,fileBytes:100,archiveFormat:.tarGzip,archiveMembers:2,archiveHID:invalid).isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.validRecords,records:1,classicHID:.init(confirmed:2,candidates:0)).isConsistent)
    }
    func testEmptyHeaderAndLengthAreDistinct() throws {
        XCTAssertEqual(try inspect(Data()).integrityStatus,"empty_file")
        XCTAssertEqual(try inspect(Data([1,2])).integrityStatus,"truncated_header")
        XCTAssertEqual(try inspect(record(length: 2)).integrityStatus,"invalid_record_length")
    }
    func testInvalidTimestampAndTruncatedPayload() throws {
        XCTAssertEqual(try inspect(record(micros:1_000_000)).integrityStatus,"invalid_timestamp")
        XCTAssertEqual(try inspect(record(length:11,payload:[1])).integrityStatus,"truncated_payload")
    }
    func testRecordBoundaryLimitDoesNotOvershoot() throws {
        let result=try inspect(record()+record(length:11,payload:[1,2]),limit:27)
        XCTAssertEqual(result.integrityStatus,"truncated_at_limit")
        XCTAssertEqual(result.bytesInspected,13)
        XCTAssertEqual(result.totalRecords,1)
    }
    func testEndianDoesNotChangeMidFile() throws {
        XCTAssertEqual(try inspect(record(little:true)+record(little:true)).totalRecords,2)
        XCTAssertEqual(try inspect(record()+record(little:true)).integrityStatus,"invalid_record_length")
    }
    func testFileIsFullyInspectedOnlyForValidRecordBoundaries() throws {
        let result=try inspect(record()+record())
        XCTAssertEqual(result.integrityStatus,"valid")
        XCTAssertEqual(result.bytesInspected,result.fileBytes)
        XCTAssertEqual(result.totalRecords,2)
    }
    func testMetadataReportContainsNoSourceFilenameOrPayload() throws {
        let result=try inspect(record(length:12,payload:[65,66,67]))
        let data=try JSONEncoder().encode(result)
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertEqual(object["fileLabel"] as? String,"local-log")
        XCTAssertNil(object["payload"])
        XCTAssertNil(object["path"])
    }
}

final class BLEWindowEvidenceTests: XCTestCase {
    func testRepeatedCallbacksAndDistinctCountsAreDifferent() {
        var counter = BLEWindowCounter()
        let first = UUID(), second = UUID()
        counter.observe(id: first, candidate: true)
        counter.observe(id: first, candidate: true)
        counter.observe(id: second, candidate: false)
        let result = counter.snapshot(status: .completed, seconds: 8)
        XCTAssertEqual(result.callbacks, 3)
        XCTAssertEqual(result.distinctObserved, 2)
        XCTAssertEqual(result.likelyCandidates, 1)
        XCTAssertEqual(result.activeSeconds, 8)
        XCTAssertFalse(result.distinctLimitReached)
    }
    func testBoundsNeverInventMoreDistinctDevices() {
        var counter = BLEWindowCounter()
        for _ in 0..<300 { counter.observe(id: UUID(), candidate: true) }
        let result = counter.snapshot(status: .completed, seconds: 8)
        XCTAssertEqual(result.callbacks, 300)
        XCTAssertEqual(result.distinctObserved, 256)
        XCTAssertEqual(result.likelyCandidates, 128)
        XCTAssertTrue(result.distinctLimitReached)
    }
    func testZeroObservationsAndRadioUnavailableAreNotSameState() {
        let counter = BLEWindowCounter()
        let empty = counter.snapshot(status: .completed, seconds: 8)
        let unavailable = counter.snapshot(status: .unauthorized, seconds: 0)
        XCTAssertEqual(empty.callbacks, 0)
        XCTAssertNotEqual(empty, unavailable)
        XCTAssertEqual(counter.snapshot(status: .notReady, seconds: .nan).activeSeconds, 0)
    }
    func testLegacyObservationDecodesWithoutNewField() throws {
        let old = WizardObservation(network: .noIPv4, likelyBroadcastCount: 2, bluetoothAvailable: true)
        let original = try JSONEncoder().encode(old)
        let decoded = try JSONDecoder().decode(WizardObservation.self, from: original)
        XCTAssertNil(decoded.bleWindow)
        XCTAssertEqual(decoded.likelyBroadcastCount, 2)
        XCTAssertTrue(decoded.bluetoothAvailable)
    }
    func testReportDoesNotExposeAdvertiserIdentifiers() throws {
        var counter = BLEWindowCounter()
        let id = UUID(); counter.observe(id: id, candidate: true)
        let evidence = counter.snapshot(status: .completed, seconds: 8)
        let text = String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
        XCTAssertFalse(text.contains(id.uuidString))
        XCTAssertFalse(text.contains("payload"))
        XCTAssertFalse(text.contains("name"))
    }
    func testLogStructureStatesDoNotClaimCoverage() {
        XCTAssertEqual(WizardLogStructure.classify(status:"valid", records:1), .validRecords)
        XCTAssertEqual(WizardLogStructure.classify(status:"valid", records:0), .empty)
        XCTAssertEqual(WizardLogStructure.classify(status:"empty_file", records:0), .empty)
        XCTAssertEqual(WizardLogStructure.classify(status:"truncated_payload", records:3), .corrupt)
        XCTAssertEqual(WizardLogStructure.classify(status:"truncated_at_limit", records:3), .limited)
        XCTAssertEqual(WizardLogStructure.classify(status:"source_changed", records:4), .corrupt)
        XCTAssertEqual(WizardLogStructure.classify(status:"unknown", records:0), .readFailed)
    }
}

final class B25EvidenceQualityTests: XCTestCase {
    func testQualityDistinguishesAllObservationBoundaries() {
        var counter = BLEWindowCounter()
        XCTAssertEqual(BLEObservationQuality.assess(nil), .unknown)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .completed, seconds: 8)), .noCallbacks)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .unauthorized, seconds: 0)), .unavailable)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .interrupted, seconds: 3)), .partial)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .simulated, seconds: 0)), .simulation)
        counter.observe(id: UUID(), candidate: false)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .completed, seconds: 8)), .callbacksObserved)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .completed, seconds: 1)), .partial)
        XCTAssertEqual(BLEObservationQuality.assess(counter.snapshot(status: .completed, seconds: 80)), .partial)
    }
    func testCheckpointRejectsImpossibleCompletionAndPrematureAttachment() {
        let obs = WizardObservation(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: false)
        func accepts(_ step: WizardStep, _ before: WizardObservation?, _ after: WizardObservation?, _ outcome: WizardOutcome, _ logs: Int = 0, _ checks: Int = 0) -> Bool {
            WizardCheckpoint.accepts(step: step, before: before, after: after, outcome: outcome, eventCount: 5, logCount: logs, checkCount: checks, omitted: 0, startWall: 100, startUptime: 5)
        }
        XCTAssertTrue(accepts(.readyBefore,nil,nil,.notRecorded))
        XCTAssertTrue(accepts(.scanningBefore,nil,nil,.notRecorded))
        XCTAssertTrue(accepts(.switchToNinebot,obs,nil,.notRecorded))
        XCTAssertTrue(accepts(.switchToNinebot,obs,nil,.visible)) // interrupted post-observation
        XCTAssertTrue(accepts(.scanningAfter,obs,nil,.missing))
        XCTAssertTrue(accepts(.done,obs,obs,.visible,1,0)) // older reports without logChecks
        XCTAssertFalse(accepts(.done,obs,nil,.visible))
        XCTAssertFalse(accepts(.done,obs,obs,.notRecorded))
        XCTAssertFalse(accepts(.scanningAfter,obs,nil,.notRecorded))
        XCTAssertFalse(accepts(.switchToNinebot,obs,nil,.visible,1,1))
        XCTAssertFalse(accepts(.done,obs,obs,.visible,1,2))
    }
    func testImpossibleCountsAreRejectedAcrossCheckpointAndQuality() {
        let invalid = BLEWindowEvidence(status:.completed,activeSeconds:8,callbacks:2,distinctObserved:1,distinctLimitReached:false,likelyCandidates:2)
        XCTAssertFalse(invalid.isConsistent)
        XCTAssertEqual(BLEObservationQuality.assess(invalid),.unknown)
        let obs = WizardObservation(network:.noIPv4,likelyBroadcastCount:2,bluetoothAvailable:true,bleWindow:invalid)
        XCTAssertFalse(WizardCheckpoint.accepts(step:.done,before:obs,after:obs,outcome:.visible,eventCount:5,logCount:0,checkCount:0,omitted:0,startWall:100,startUptime:5))
    }
    func testReportQualityFieldsRemainMetadataOnly() throws {
        let report = WizardSanitizedReport(clockValid:true,omittedEvents:0,before:nil,after:nil,outcome:.missing,timeline:[],localLogCount:0,logEvidence:"not_imported",beforeQuality:.unknown,afterQuality:.unavailable)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String:Any])
        XCTAssertEqual(dict["beforeQuality"] as? String,"unknown")
        XCTAssertEqual(dict["afterQuality"] as? String,"unavailable")
        XCTAssertNil(dict["payload"])
    }
}

final class B26UnifiedWorkflowTests: XCTestCase {
    func testBoundedCandidatesRemainSubsetAfterCapacity() {
        var counter = BLEWindowCounter()
        let first = UUID()
        counter.observe(id:first, candidate:false, rssi:-60)
        for _ in 1..<256 { counter.observe(id:UUID(), candidate:false, rssi:-60) }
        counter.observe(id:UUID(), candidate:true, rssi:-100)
        counter.observe(id:first, candidate:true, rssi:127)
        let evidence = counter.snapshot(status:.completed, seconds:8)
        XCTAssertEqual(evidence.distinctObserved,256)
        XCTAssertEqual(evidence.likelyCandidates,1)
        XCTAssertTrue(evidence.distinctLimitReached)
        XCTAssertEqual(evidence.signal?.validSamples,257)
        XCTAssertEqual(evidence.signal?.weakSamples,1)
        XCTAssertEqual(evidence.signal?.unavailableSamples,1)
        XCTAssertTrue(evidence.isConsistent)
    }
    func testRSSIBoundsAndNoIdentityInExport() throws {
        var counter = BLEWindowCounter(); let id = UUID()
        for rssi in [-127,-85,-84,20,127,-128,21] { counter.observe(id:id,candidate:false,rssi:rssi) }
        let window=counter.snapshot(status:.completed,seconds:8)
        XCTAssertEqual(window.signal?.validSamples,4)
        XCTAssertEqual(window.signal?.weakSamples,2)
        XCTAssertEqual(window.signal?.unavailableSamples,3)
        XCTAssertTrue(window.isConsistent)
        let encoded=String(decoding:try JSONEncoder().encode(window),as:UTF8.self)
        XCTAssertFalse(encoded.contains(id.uuidString)); XCTAssertFalse(encoded.contains("payload"))
    }
    func testInvalidSignalEvidenceRejected() {
        let window = BLEWindowEvidence(status:.completed,activeSeconds:8,callbacks:1,distinctObserved:1,distinctLimitReached:false,likelyCandidates:0,signal:.init(validSamples:1,weakSamples:2,unavailableSamples:0))
        XCTAssertFalse(window.isConsistent)
        XCTAssertEqual(BLEObservationQuality.assess(window),.unknown)
    }
    func testOldWindowJSONStillDecodes() throws {
        let data=Data(#"{"status":"completed","activeSeconds":8,"callbacks":1,"distinctObserved":1,"distinctLimitReached":false,"likelyCandidates":0}"#.utf8)
        let legacy=try JSONDecoder().decode(BLEWindowEvidence.self,from:data)
        XCTAssertNil(legacy.signal)
        XCTAssertEqual(BLEObservationQuality.assess(legacy),.callbacksObserved)
    }
    func testMultiImportCapacityAndPartialFailure() {
        XCTAssertTrue(WizardImportPolicy.accepts(existing:0,selected:16))
        XCTAssertTrue(WizardImportPolicy.accepts(existing:15,selected:1))
        for values in [(0,0),(0,17),(15,2),(16,1),(-1,1),(0,Int.max)] {
            XCTAssertFalse(WizardImportPolicy.accepts(existing:values.0,selected:values.1))
        }
        XCTAssertTrue(WizardImportPolicy.allSaved(selected:2,saved:2,failed:0,saveError:false))
        XCTAssertFalse(WizardImportPolicy.allSaved(selected:2,saved:1,failed:1,saveError:false))
        XCTAssertFalse(WizardImportPolicy.allSaved(selected:2,saved:2,failed:0,saveError:true))
        XCTAssertFalse(WizardImportPolicy.allSaved(selected:0,saved:0,failed:0,saveError:false))
    }
    func testNetworkChangeAndCheckpoint() {
        XCTAssertEqual(WizardNetworkConsistency.status(startIP:"192.168.1.2",endIP:"192.168.1.3",provisional:.suspectedDashboard),.unknownWiFiIdentity)
        XCTAssertEqual(WizardNetworkConsistency.status(startIP:nil,endIP:"192.168.1.2",provisional:.noIPv4),.unknownWiFiIdentity)
        XCTAssertEqual(WizardNetworkConsistency.status(startIP:nil,endIP:nil,provisional:.noIPv4),.noIPv4)
        let impossible=WizardObservation(network:.suspectedDashboard,likelyBroadcastCount:0,bluetoothAvailable:false,networkChangedDuringObservation:true)
        XCTAssertFalse(WizardCheckpoint.accepts(step:.switchToNinebot,before:impossible,after:nil,outcome:.notRecorded,eventCount:1,logCount:0,checkCount:0,omitted:0,startWall:100,startUptime:5))
    }
    func testLogCheckCountsAndUnknownArchive() throws {
        XCTAssertTrue(WizardLogCheck(structure:.validRecords,records:2,fileBytes:26,bytesInspected:26).isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.validRecords,records:2,fileBytes:26,bytesInspected:13).isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.validRecords,records:0).isConsistent)
        XCTAssertTrue(WizardLogCheck(structure:.notInspected,records:nil,fileBytes:123).isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.limited,records:1,fileBytes:13,bytesInspected:26).isConsistent)
        let legacy=try JSONDecoder().decode(WizardLogCheck.self,from:Data(#"{"structure":"validRecords","records":2}"#.utf8))
        XCTAssertTrue(legacy.isConsistent); XCTAssertNil(legacy.fileBytes)
    }
    func testUserNotesAreSeparateFromProtocolAndLegacy() throws {
        let report=WizardSanitizedReport(clockValid:true,omittedEvents:0,before:nil,after:nil,outcome:.visible,timeline:[.init(epochSeconds:100,elapsedSeconds:1,stage:.leftForeground)],localLogCount:0,logEvidence:"not_imported",userNotes:.init(buttons:.responded,stability:.interrupted))
        let dict=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(report)) as? [String:Any])
        let notes=try XCTUnwrap(dict["userNotes"] as? [String:String]); XCTAssertEqual(notes["buttons"],"responded"); XCTAssertEqual(notes["stability"],"interrupted")
        XCTAssertNil(dict["protocolAck"])
    }
}

final class WizardOperationEvidenceTests: XCTestCase {
    func testDistinctDeliveryModesAndNetworkUpdates() {
        var e = WizardOperationEvidence()
        e.observeCallback(background:true)
        XCTAssertEqual(e.backgroundCallbacks,0)
        e.scanStarted(background:false); e.observeCallback(background:false)
        e.scanStarted(background:true); e.observeCallback(background:true)
        e.observePath(wifi:false); e.observePath(wifi:true)
        XCTAssertEqual(e.foregroundCallbacks,1); XCTAssertEqual(e.backgroundCallbacks,1)
        XCTAssertEqual(e.pathUpdates,2); XCTAssertEqual(e.wifiPathUpdates,1)
        XCTAssertTrue(e.consistent)
    }
    func testEventBoundAndOrigin() throws {
        var e = WizardOperationEvidence()
        for i in 0..<260 { e.observeInput(.up,origin:.standardController,elapsed:Double(i)) }
        e.observeInput(.space,origin:.focusedKeyboard,elapsed:261)
        e.observeInput(.escape,origin:.focusedKeyboard,elapsed:900)
        XCTAssertEqual(e.inputEvents.count,256); XCTAssertEqual(e.omittedInputEvents,5)
        XCTAssertEqual(e.controllerInputs.up,260); XCTAssertEqual(e.focusedInputs.space,1); XCTAssertEqual(e.focusedInputs.escape,0)
        XCTAssertTrue(e.consistent)
        XCTAssertEqual(try JSONDecoder().decode(WizardOperationEvidence.self,from:JSONEncoder().encode(e)),e)
    }
    func testRejectMismatchedInputAndSimulation() {
        var e = WizardOperationEvidence()
        e.observeInput(.up,origin:.standardController,elapsed:2)
        e.inputEvents=[.init(elapsedSeconds:2,origin:.standardController,kind:.down)]
        XCTAssertFalse(e.consistent)
        e = WizardOperationEvidence(); e.simulated=true
        e.observeInput(.up,origin:.standardController,elapsed:2)
        XCTAssertTrue(e.consistent); XCTAssertEqual(e.controllerInputs.total,0)
        e.scanStarted(background:true); e.observeCallback(background:true)
        XCTAssertTrue(e.consistent); XCTAssertEqual(e.backgroundCallbacks, 0)
        // Corrupted/imported simulation with real counters is still invalid.
        e.backgroundScanStarts = 1; e.backgroundCallbacks = 1
        XCTAssertFalse(e.consistent)
    }
    func testB46InputProbeRoundtripAndBounds() throws {
        var e = WizardOperationEvidence()
        e.inputProbe = WizardInputProbe(controllerCount: 1, keyboardStatus: .observing, marks: [.init(elapsedSeconds: 10, expected: .up)])
        XCTAssertEqual(e.controllerInputs.total + e.focusedInputs.total, 0)
        e.observeInput(.up, origin: .focusedKeyboard, elapsed: 11, channel: .gcKeyboard)
        e.observeInput(.down, origin: .standardController, elapsed: 12, channel: .gameController)
        e.observeInput(.escape, origin: .standardController, elapsed: 13, channel: .focusedView)
        XCTAssertEqual(e.inputEvents.count, 2)
        XCTAssertEqual(e.focusedInputs.up, 1)
        XCTAssertTrue(e.consistent)
        XCTAssertEqual(try JSONDecoder().decode(WizardOperationEvidence.self, from: JSONEncoder().encode(e)), e)
        e.inputProbe?.marks.append(.init(elapsedSeconds: 9, expected: .down))
        XCTAssertFalse(e.consistent)
        e.inputProbe = nil
        XCTAssertTrue(e.consistent)
        var simulated = WizardOperationEvidence(); simulated.simulated = true; simulated.inputProbe = WizardInputProbe()
        XCTAssertFalse(simulated.consistent)
    }
    func testBudgetAndClockCannotRestartExpiredObservation() {
        XCTAssertTrue(WizardOperationBudget.permits(elapsed:899,clockValid:true,previousLimit:false))
        for t in [-1.0,900.0,Double.nan,Double.infinity] { XCTAssertFalse(WizardOperationBudget.permits(elapsed:t,clockValid:true,previousLimit:false)) }
        XCTAssertFalse(WizardOperationBudget.permits(elapsed:10,clockValid:false,previousLimit:false))
        XCTAssertFalse(WizardOperationBudget.permits(elapsed:10,clockValid:true,previousLimit:true))
    }
    func testOldReportOmitsOptionalOperationEvidence() throws {
        let report=WizardSanitizedReport(clockValid:true,omittedEvents:0,before:nil,after:nil,outcome:.missing,timeline:[],localLogCount:0,logEvidence:"not_imported")
        let data=try JSONEncoder().encode(report)
        let dict=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertNil(dict["operationEvidence"])
    }
}

final class B29MonitorRepairTests: XCTestCase {
    func testStoragePauseIsNotExpirationAndCanResume() {
        XCTAssertEqual(WizardMonitorDecision.decide(sessionCurrent:true,storageReady:false,elapsed:10,clockValid:true,previousLimit:false), .pause)
        XCTAssertEqual(WizardMonitorDecision.decide(sessionCurrent:false,storageReady:true,elapsed:10,clockValid:true,previousLimit:false), .pause)
        XCTAssertEqual(WizardMonitorDecision.decide(sessionCurrent:true,storageReady:true,elapsed:10,clockValid:true,previousLimit:false), .observe)
        XCTAssertEqual(WizardMonitorDecision.decide(sessionCurrent:true,storageReady:true,elapsed:900,clockValid:true,previousLimit:false), .expired)
        XCTAssertEqual(WizardMonitorDecision.decide(sessionCurrent:true,storageReady:true,elapsed:20,clockValid:false,previousLimit:false), .expired)
        XCTAssertEqual(WizardMonitorDecision.decide(sessionCurrent:true,storageReady:true,elapsed:20,clockValid:true,previousLimit:true), .expired)
    }
    func testInputCountAndOmittedDetailMustAgree() {
        var e = WizardOperationEvidence()
        e.observeInput(.up, origin:.standardController, elapsed:1)
        XCTAssertTrue(e.consistent)
        e.controllerInputs.up += 1; XCTAssertFalse(e.consistent)
        e.omittedInputEvents = 1; XCTAssertTrue(e.consistent)
        e.omittedInputEvents = 2; XCTAssertFalse(e.consistent)
    }
    func testSimulationCannotReportActualScanStarts() {
        var e = WizardOperationEvidence(); e.simulated = true
        XCTAssertTrue(e.consistent)
        e.scanStarted(background:true); XCTAssertTrue(e.consistent)
        XCTAssertEqual(e.backgroundScanStarts, 0)
        // Imported inconsistent records must still be rejected.
        e.backgroundScanStarts = 1; XCTAssertFalse(e.consistent)
    }
}


final class B30PrimaryActionTests: XCTestCase {
    func testAllFivePhasesHaveOneAction() {
        for (step, action) in [(WizardStep.readyBefore, WizardPrimaryAction.start), (.scanningBefore, .pause), (.switchToNinebot, .finish), (.scanningAfter, .pause), (.done, .export)] {
            XCTAssertEqual(WizardPrimaryAction.resolve(step: step, savingFailed: false, busy: false), action)
            XCTAssertTrue(action.enabled)
        }
    }
    func testBusyAndRecoveryPriorityAcrossEveryPhase() {
        for step in [WizardStep.readyBefore, .scanningBefore, .switchToNinebot, .scanningAfter, .done] {
            XCTAssertEqual(WizardPrimaryAction.resolve(step: step, savingFailed: false, busy: true), .waiting)
            XCTAssertEqual(WizardPrimaryAction.resolve(step: step, savingFailed: true, busy: true), .waiting)
            XCTAssertEqual(WizardPrimaryAction.resolve(step: step, savingFailed: true, busy: false), .retry)
        }
        XCTAssertFalse(WizardPrimaryAction.waiting.enabled)
    }
    func testRestoredInterruptedPhasesReturnToSafeAction() {
        XCTAssertEqual(WizardPrimaryAction.resolve(step: WizardStep.scanningBefore.resumeStep, savingFailed: false, busy: false), .start)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: WizardStep.scanningAfter.resumeStep, savingFailed: false, busy: false), .finish)
        XCTAssertEqual(WizardPrimaryAction.start.accessibilityTitle, "已停车，开始采集")
    }
    func testEachActionHasStableIdentifierAndNonemptyTitle() {
        let actions: [WizardPrimaryAction] = [.start, .pause, .finish, .export, .retry, .waiting]
        XCTAssertEqual(Set(actions.map { $0.identifier }).count, actions.count)
        XCTAssertTrue(actions.allSatisfy { !$0.title.isEmpty })
    }
}

final class B31PresentationGateTests: XCTestCase {
    func testOneSheetUntilDismissalAndHandoff() throws {
        var gate = WizardPresentationGate()
        let id = try XCTUnwrap(gate.begin())
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin())
        XCTAssertFalse(gate.advance(id, from: .presented, to: .presented))
        XCTAssertTrue(gate.advance(id, from: .presented, to: .settling))
        XCTAssertNil(gate.begin())
        XCTAssertTrue(gate.advance(id, from: .settling, to: .presented))
        XCTAssertTrue(gate.advance(id, from: .presented, to: .settling))
        gate.finish(id)
        XCTAssertFalse(gate.isBusy)
    }
    func testImportVerificationAndConsentChain() throws {
        var gate = WizardPresentationGate()
        let id = try XCTUnwrap(gate.begin())
        for _ in 0..<2 {
            XCTAssertTrue(gate.advance(id, from: .presented, to: .settling))
            XCTAssertTrue(gate.advance(id, from: .settling, to: .working))
            XCTAssertNil(gate.begin())
            XCTAssertFalse(gate.advance(id, from: .working, to: .settling))
            XCTAssertTrue(gate.advance(id, from: .working, to: .presented))
        }
        XCTAssertTrue(gate.advance(id, from: .presented, to: .settling))
        gate.finish(id)
        XCTAssertNil(gate.ticket)
    }
    func testStaleTicketAndRepeatedDismissCannotAffectLaterSheet() throws {
        var gate = WizardPresentationGate()
        let first = try XCTUnwrap(gate.begin())
        XCTAssertTrue(gate.advance(first, from: .presented, to: .settling))
        XCTAssertFalse(gate.advance(first, from: .presented, to: .settling))
        gate.finish(first)
        let next = try XCTUnwrap(gate.begin())
        XCTAssertNotEqual(first, next)
        gate.finish(first)
        XCTAssertFalse(gate.advance(first, from: .presented, to: .settling))
        XCTAssertTrue(gate.matches(next, .presented))
    }
    func testCancellationOrFailureUnlocksEveryStage() throws {
        for stage in [WizardPresentationGate.Stage.presented, .settling, .working] {
            var gate = WizardPresentationGate()
            let id = try XCTUnwrap(gate.begin())
            if stage != .presented { XCTAssertTrue(gate.advance(id, from: .presented, to: .settling)) }
            if stage == .working { XCTAssertTrue(gate.advance(id, from: .settling, to: .working)) }
            gate.finish(id)
            XCTAssertEqual(gate.stage, .idle)
            XCTAssertNil(gate.ticket)
            XCTAssertNotNil(gate.begin())
        }
    }
}

final class B32LifecycleTests: XCTestCase {
    func testPersonalBuildDoesNotClaimWiFiIdentityCapability() {
        #if NBT_WIFI_INFO_ENABLED && !targetEnvironment(macCatalyst)
        XCTAssertTrue(WiFiIdentityCapability.enabled)
        #else
        XCTAssertFalse(WiFiIdentityCapability.enabled)
        #endif
    }
    func testRetiredPresentationCannotContinue() throws {
        var gate=WizardPresentationGate()
        let ticket=try XCTUnwrap(gate.begin())
        XCTAssertTrue(gate.advance(ticket,from:.presented,to:.settling))
        gate.finish(ticket)
        let next=try XCTUnwrap(gate.begin())
        XCTAssertFalse(gate.advance(ticket,from:.settling,to:.working))
        XCTAssertTrue(gate.matches(next,.presented))
    }
}

final class B33LocalEvidenceTests: XCTestCase {
    func testDiskBudgetBoundaries() {
        XCTAssertFalse(WizardDiskBudget.canRetain(bytes:-1,available:Int64.max))
        XCTAssertFalse(WizardDiskBudget.canRetain(bytes:1,available:WizardDiskBudget.reserve))
        XCTAssertTrue(WizardDiskBudget.canRetain(bytes:1,available:WizardDiskBudget.reserve+1))
        XCTAssertFalse(WizardDiskBudget.canRetain(bytes:Int64.max,available:Int64.max))
        XCTAssertFalse(WizardDiskBudget.canRetain(bytes:0,available:Int64.min))
    }
    func testArchiveEvidenceDoesNotClaimRecords() {
        let good=WizardLogCheck(structure:.archiveChecked,records:nil,fileBytes:100,archiveFormat:.zip,archiveMembers:2)
        XCTAssertTrue(good.isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.archiveChecked,records:1,fileBytes:100,archiveFormat:.zip,archiveMembers:2).isConsistent)
        XCTAssertFalse(WizardLogCheck(structure:.archiveChecked,records:nil,fileBytes:100).isConsistent)
    }
    func testPointerRecoveryPreservesOriginalsAndOtherRecords() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let pointer=root.appendingPathComponent("current.json"),history=root.appendingPathComponent("history.json")
        try Data("broken".utf8).write(to:pointer);try Data("preserved".utf8).write(to:history)
        try WizardLocalFiles.preservePointer(pointer,root:root)
        XCTAssertFalse(FileManager.default.fileExists(atPath:pointer.path))
        let saved=try FileManager.default.contentsOfDirectory(at:root.appendingPathComponent("Recovery"),includingPropertiesForKeys:nil)
        XCTAssertEqual(saved.count,1);XCTAssertEqual(try Data(contentsOf:saved[0]),Data("broken".utf8))
        XCTAssertEqual(try Data(contentsOf:history),Data("preserved".utf8))
    }
    func testExplicitCleanupProtectsActiveAndUnrecognizedFiles() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),a=UUID(),b=UUID()
        let active=root.appendingPathComponent(a.uuidString),history=root.appendingPathComponent(b.uuidString)
        try FileManager.default.createDirectory(at:active,withIntermediateDirectories:true);try FileManager.default.createDirectory(at:history,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let original="original-"+UUID().uuidString+".pklg",partial=original+".partial"
        let now=Date(),old=now.addingTimeInterval(-90_000)
        for dir in [active,history] {
            for name in [original,partial,"unknown.partial"] {
                let file=dir.appendingPathComponent(name);try Data([1,2,3]).write(to:file)
                try FileManager.default.setAttributes([.modificationDate:old],ofItemAtPath:file.path)
            }
        }
        XCTAssertEqual(try WizardLocalFiles.inventory(root,now:now).stalePartials,2)
        XCTAssertEqual(try WizardLocalFiles.cleanStalePartials(root,excluding:a,now:now),1)
        XCTAssertTrue(FileManager.default.fileExists(atPath:active.appendingPathComponent(partial).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:history.appendingPathComponent("unknown.partial").path))
        XCTAssertThrowsError(try WizardLocalFiles.cleanHistoricalOriginals(root,id:a,activeID:a,names:[original]))
        XCTAssertThrowsError(try WizardLocalFiles.cleanHistoricalOriginals(root,id:b,activeID:a,names:[original,"../unrelated"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath:history.appendingPathComponent(original).path))
        XCTAssertEqual(try WizardLocalFiles.cleanHistoricalOriginals(root,id:b,activeID:a,names:[original]),1)
        XCTAssertEqual(try WizardLocalFiles.cleanHistoricalOriginals(root,id:b,activeID:a,names:[original]),0)
        XCTAssertTrue(FileManager.default.fileExists(atPath:active.appendingPathComponent(original).path))
    }
    func testManifestRequiresReportAndUniqueGeneratedNames() {
        let hash=String(repeating:"a",count:64)
        let report=WizardIntegrityManifest.Entry(fileID:"diagnostic-summary.json",bytes:3,sha256:hash,verification:"verified_local")
        let name="original-"+UUID().uuidString+".pklg"
        let original=WizardIntegrityManifest.Entry(fileID:name,bytes:4,sha256:hash,verification:"verified_local")
        XCTAssertTrue(WizardIntegrityManifest(files:[report,original]).valid)
        XCTAssertFalse(WizardIntegrityManifest(files:[report,original,original]).valid)
        XCTAssertFalse(WizardIntegrityManifest(files:[original,original]).valid)
        XCTAssertTrue(WizardIntegrityManifest(files:[report]).valid)
        XCTAssertFalse(WizardIntegrityManifest(files:[]).valid)
        XCTAssertFalse(WizardLocalFiles.isOriginalName("../"+name))
        XCTAssertFalse(WizardLocalFiles.isSHA256("not-a-digest"))
    }
}

final class B34ReliabilityTests: XCTestCase {
    func testScanConfirmationHandlesAsynchronousStartAndModeChange() {
        var gate = WizardScanConfirmation()
        XCTAssertFalse(gate.confirm(background:false,scanning:true))
        gate.request(background:false)
        XCTAssertFalse(gate.confirm(background:false,scanning:false))
        XCTAssertNil(gate.confirmed)
        XCTAssertTrue(gate.confirm(background:false,scanning:true))
        XCTAssertFalse(gate.confirm(background:false,scanning:true))
        gate.request(background:true)
        XCTAssertFalse(gate.confirm(background:false,scanning:true))
        XCTAssertTrue(gate.confirm(background:true,scanning:true))
        gate.invalidate()
        XCTAssertFalse(gate.confirm(background:true,scanning:true))
    }

    func testNetworkHealthMatchesCallbacksAndLegacyPathCounts() throws {
        var e = WizardOperationEvidence()
        e.observePath(wifi: true) // an old-format observation, no fabricated state
        e.observePath(wifi: false, state: .unsatisfied)
        e.observePath(wifi: true, state: .satisfied)
        e.observePath(wifi: false, state: .requiresConnection)
        XCTAssertEqual(e.pathUpdates, 4)
        XCTAssertEqual(e.wifiPathUpdates, 2)
        XCTAssertEqual(e.pathHealth?.samples, 3)
        XCTAssertEqual(e.pathHealth?.last, .requiresConnection)
        XCTAssertTrue(e.consistent)
        XCTAssertEqual(try JSONDecoder().decode(WizardOperationEvidence.self, from: JSONEncoder().encode(e)), e)
        e.pathHealth?.samples = 4
        XCTAssertFalse(e.consistent)
    }
    func testNetworkHealthRejectsImpossibleLastStateAndOverflow() {
        var health = WizardPathHealth()
        XCTAssertTrue(health.consistent(pathUpdates: 0))
        health.last = .satisfied
        XCTAssertFalse(health.consistent(pathUpdates: 0))
        health.observe(.unknown)
        XCTAssertTrue(health.consistent(pathUpdates: 1))
        XCTAssertFalse(health.consistent(pathUpdates: 0))
        health.unsatisfied = Int.max
        XCTAssertFalse(health.consistent(pathUpdates: 1))
    }
    func testCheckpointDoesNotRewriteIdenticalSnapshots() {
        var gate = WizardCheckpointThrottle()
        var e = WizardOperationEvidence()
        XCTAssertTrue(gate.shouldPublish(e, now: 0, force: true))
        XCTAssertFalse(gate.shouldPublish(e, now: 2))
        e.observePath(wifi: true, state: .satisfied)
        XCTAssertFalse(gate.shouldPublish(e, now: 0.5))
        XCTAssertTrue(gate.shouldPublish(e, now: 2))
        XCTAssertFalse(gate.shouldPublish(e, now: 4))
        XCTAssertTrue(gate.shouldPublish(e, now: 4, force: true))
        XCTAssertFalse(gate.shouldPublish(e, now: .nan, force: true))
    }
    func testReceiptAndInspectionMustReferToSameByteCount() {
        let receipt = RawCaptureReceipt(filename:"original-"+UUID().uuidString+".pklg",bytes:100,sha256:String(repeating:"a",count:64))
        XCTAssertTrue(WizardLocalFiles.checksMatchReceipts([], receipts: [receipt]))
        XCTAssertTrue(WizardLocalFiles.checksMatchReceipts([.init(structure:.notInspected,records:nil)], receipts: [receipt]))
        XCTAssertTrue(WizardLocalFiles.checksMatchReceipts([.init(structure:.corrupt,records:0,fileBytes:100)], receipts: [receipt]))
        XCTAssertFalse(WizardLocalFiles.checksMatchReceipts([.init(structure:.corrupt,records:0,fileBytes:99)], receipts: [receipt]))
        XCTAssertFalse(WizardLocalFiles.checksMatchReceipts([.init(structure:.notInspected,records:nil)], receipts: []))
    }
    func testRecoveryPreservesMatchingArchiveAndRejectsForeignPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let bad = root.appendingPathComponent(UUID().uuidString+".json")
        let unrelated = root.appendingPathComponent("original.pklg")
        try Data([1,2]).write(to:bad); try Data([3,4]).write(to:unrelated)
        XCTAssertThrowsError(try WizardLocalFiles.preserveRecord(unrelated,root:root))
        try WizardLocalFiles.preserveRecord(bad,root:root)
        XCTAssertTrue(FileManager.default.fileExists(atPath:unrelated.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:bad.path))
        let preserved = try FileManager.default.contentsOfDirectory(at:root.appendingPathComponent("Recovery"),includingPropertiesForKeys:nil)
        XCTAssertEqual(preserved.count,1)
        XCTAssertEqual(try Data(contentsOf:preserved[0]),Data([1,2]))
    }
}

final class B36LiveWindowTests: XCTestCase {
    func testWindowRejectsInvalidAndExpiredElapsed() {
        let now = Date(timeIntervalSince1970: 10000)
        for invalid in [-1.0, Double.nan, Double.infinity, 900, 901] {
            XCTAssertNil(WizardLiveWindow.make(now: now, elapsed: invalid))
        }
        XCTAssertNotNil(WizardLiveWindow.make(now: now, elapsed: 899))
        XCTAssertNil(WizardLiveWindow.make(now: Date(timeIntervalSince1970: .infinity), elapsed: 1))
    }
    func testWindowUsesOriginalSessionTiming() throws {
        let now = Date(timeIntervalSince1970: 10000)
        let window = try XCTUnwrap(WizardLiveWindow.make(now: now, elapsed: 120))
        XCTAssertEqual(window.beganAt.timeIntervalSince1970, 9880)
        XCTAssertEqual(window.deadline.timeIntervalSince1970, 10780)
        XCTAssertTrue(window.matchesExisting(began: window.beganAt, deadline: window.deadline, now: now))
        XCTAssertTrue(window.matchesExisting(began: window.beganAt.addingTimeInterval(1), deadline: window.deadline.addingTimeInterval(1), now: now))
    }
    func testExistingWindowCannotExtendOrSurviveDeadline() throws {
        let now = Date(timeIntervalSince1970: 10000)
        let window = try XCTUnwrap(WizardLiveWindow.make(now: now, elapsed: 120))
        XCTAssertFalse(window.matchesExisting(began: window.beganAt, deadline: window.deadline.addingTimeInterval(1), now: now))
        XCTAssertFalse(window.matchesExisting(began: window.beganAt.addingTimeInterval(-3), deadline: window.deadline.addingTimeInterval(-3), now: now))
        XCTAssertFalse(window.matchesExisting(began: window.beganAt, deadline: window.deadline, now: window.deadline))
        XCTAssertFalse(window.matchesExisting(began: window.deadline, deadline: window.beganAt, now: now))
    }
}

final class B37ActivityObservationTests: XCTestCase {
    func testPolicyRequiresSupportedOSAndEligibleActivity() {
        for os in [false, true] {
            for eligible in [false, true] {
                let foreground = WizardAdvertisementMode.resolve(background: false, supportsActivityEnhancement: os, activityEligible: eligible)
                XCTAssertEqual(foreground, .foreground)
                let background = WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: os, activityEligible: eligible)
                XCTAssertEqual(background, os && eligible ? .backgroundActivity : .backgroundFiltered)
                XCTAssertTrue(background.background)
                XCTAssertEqual(background.requiresStandardServiceFilter, !(os && eligible))
                XCTAssertEqual(background.allowsDuplicateCallbacks, os && eligible)
            }
        }
    }
    func testEnhancedCountsAreSubsetNotSeparateCapture() throws {
        var e = WizardOperationEvidence()
        e.scanStarted(background: false); e.observeCallback(background: false)
        e.scanStarted(background: true, activityEnhanced: true)
        e.observeCallback(background: true, activityEnhanced: true)
        e.observeCallback(background: true, activityEnhanced: true)
        e.scanStarted(background: true); e.observeCallback(background: true)
        XCTAssertEqual(e.backgroundScanStarts, 2); XCTAssertEqual(e.backgroundCallbacks, 3)
        XCTAssertEqual(e.activityObservation?.confirmedScanStarts, 1)
        XCTAssertEqual(e.activityObservation?.deliveredCallbacks, 2)
        XCTAssertTrue(e.consistent)
        XCTAssertEqual(try JSONDecoder().decode(WizardOperationEvidence.self, from: JSONEncoder().encode(e)), e)
    }
    func testImpossibleEnhancedDataRejected() {
        var e = WizardOperationEvidence()
        e.scanStarted(background: true); e.observeCallback(background: true)
        e.activityObservation = .init(confirmedScanStarts: 0, deliveredCallbacks: 1)
        XCTAssertFalse(e.consistent)
        e.activityObservation = .init(confirmedScanStarts: 1, deliveredCallbacks: 2)
        XCTAssertFalse(e.consistent)
        e.activityObservation = .init(confirmedScanStarts: 2, deliveredCallbacks: 0)
        XCTAssertFalse(e.consistent)
        e.activityObservation = .init(confirmedScanStarts: -1, deliveredCallbacks: 0)
        XCTAssertFalse(e.consistent)
    }
    func testForegroundCannotBeMarkedAsEnhancedBackground() {
        var e = WizardOperationEvidence()
        e.scanStarted(background: false, activityEnhanced: true)
        e.observeCallback(background: false, activityEnhanced: true)
        XCTAssertNil(e.activityObservation); XCTAssertEqual(e.foregroundScanStarts, 0)
        XCTAssertEqual(e.foregroundCallbacks, 0); XCTAssertTrue(e.consistent)
    }
    func testOldReportDoesNotInventActivityEvidence() throws {
        var e = WizardOperationEvidence()
        e.scanStarted(background: true); e.observeCallback(background: true)
        let data = try JSONEncoder().encode(e)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(dict["activityObservation"])
        XCTAssertNil(try JSONDecoder().decode(WizardOperationEvidence.self, from: data).activityObservation)
    }
}

final class B38LiveDisplayTests: XCTestCase {
    func testSupportedAndLegacyDisplayStatusDoesNotClaimDelivery() {
        XCTAssertEqual(WizardLiveDisplayStatus.activeStatus(supportsEnhancement: true), .active)
        XCTAssertEqual(WizardLiveDisplayStatus.activeStatus(supportsEnhancement: false), .displayOnly)
        XCTAssertTrue(WizardLiveDisplayStatus.active.description.contains("系统决定"))
        XCTAssertTrue(WizardLiveDisplayStatus.displayOnly.description.contains("普通后台"))
    }
    func testDeadlineRemainingRejectsInvalidAndExpiredWindows() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(WizardLiveDisplayStatus.deadlineRemaining(now: now, deadline: now.addingTimeInterval(900)), 900)
        XCTAssertNil(WizardLiveDisplayStatus.deadlineRemaining(now: now, deadline: now.addingTimeInterval(901)))
        XCTAssertNil(WizardLiveDisplayStatus.deadlineRemaining(now: now, deadline: now))
        XCTAssertNil(WizardLiveDisplayStatus.deadlineRemaining(now: now, deadline: now.addingTimeInterval(-1)))
        XCTAssertNil(WizardLiveDisplayStatus.deadlineRemaining(now: now, deadline: Date(timeIntervalSince1970: .infinity)))
    }
    func testNonActiveStatusesDoNotClaimContinuousObservation() {
        for state in [WizardLiveDisplayStatus.idle, .waitingForForeground, .waitingForActivity, .disabled, .invalidWindow, .unavailable, .ended, .expired] {
            XCTAssertFalse(state.description.contains("实时活动有效"))
        }
    }
}

// Three distinct synthetic user journeys over the production shared draft store.
// These are filesystem/model simulations, NOT an iPhone or vehicle observation.
final class B39JourneyTests: XCTestCase {
    private func sandbox() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func observe(_ status: BLEWindowStatus, callbacks: Bool = false) -> WizardObservation {
        var counter = BLEWindowCounter()
        if callbacks { counter.observe(id: UUID(), candidate: false, rssi: -60) }
        return .init(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: status == .completed,
                     bleWindow: counter.snapshot(status: status, seconds: status == .completed ? 8 : 0))
    }
    private func save(_ draft: inout WizardDraft, _ step: WizardStep, _ root: URL) throws {
        draft.step = step.rawValue
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        draft = try WizardDraftStore.read(root.appendingPathComponent("current.json"), expectedID: draft.id)
        XCTAssertEqual(draft.step, step.rawValue)
    }
    private func mark(_ draft: inout WizardDraft, _ stage: WizardStage, _ elapsed: Double) {
        draft.timeline.append(.init(epochSeconds: draft.startedWall + elapsed, elapsedSeconds: elapsed, stage: stage))
    }
    private func fixtureReceipt(_ bytes: Int64) -> RawCaptureReceipt {
        // Synthetic receipt for the draft/metadata contract, not a verified file hash.
        .init(filename: "original-\(UUID().uuidString).pklg", bytes: bytes, sha256: String(repeating: "a", count: 64))
    }
    private func complete(_ draft: inout WizardDraft, _ root: URL, visible: Bool) throws {
        mark(&draft, .baselineStart, 0); try save(&draft, .scanningBefore, root)
        draft.before = observe(.completed); mark(&draft, .baselineDone, 8)
        try save(&draft, .switchToNinebot, root)
        draft.outcome = visible ? .visible : .missing
        mark(&draft, visible ? .userVisible : .userMissing, 20)
        try save(&draft, .scanningAfter, root)
        draft.after = observe(.completed); mark(&draft, .observationDone, 28)
        try save(&draft, .done, root)
    }
    func testJourney1NormalOperationAndReport() throws {
        let root = try sandbox(); var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        XCTAssertNil(draft.reportJSON())
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .readyBefore, savingFailed: false, busy: false), .start)
        mark(&draft, .baselineStart, 0); try save(&draft, .scanningBefore, root)
        XCTAssertNil(draft.reportJSON())
        draft.before = observe(.completed, callbacks: true); mark(&draft, .baselineDone, 8)
        try save(&draft, .switchToNinebot, root)
        mark(&draft, .leftForeground, 9)
        var op = WizardOperationEvidence(); op.scanStarted(background: false); op.observeCallback(background: false)
        op.scanStarted(background: true, activityEnhanced: true); op.observeCallback(background: true, activityEnhanced: true)
        op.observePath(wifi: false, state: .unsatisfied); draft.operationEvidence = op
        mark(&draft, .returnedForeground, 20); try save(&draft, .switchToNinebot, root)
        XCTAssertEqual(draft.operationEvidence?.backgroundCallbacks, 1)
        draft.outcome = .visible; mark(&draft, .userVisible, 21); try save(&draft, .scanningAfter, root)
        draft.after = observe(.completed, callbacks: true); mark(&draft, .observationDone, 29); try save(&draft, .done, root)
        XCTAssertEqual(BLEObservationQuality.assess(draft.before?.bleWindow), .callbacksObserved)
        XCTAssertEqual(draft.logReadiness.count, 0)
        // One valid *synthetic* PacketLogger structure; no real radio data is used.
        let file = root.appendingPathComponent("fixture.pklg")
        try Data([0,0,0,9,0,0,0,100,0,0,0,0,1]).write(to: file)
        let check = try PKLGMetadataReader.parse(url: file)
        draft.localLogs = [fixtureReceipt(13)]
        draft.logChecks = [.init(structure: .classify(status: check.integrityStatus, records: check.totalRecords), records: check.totalRecords, fileBytes: 13, bytesInspected: check.bytesInspected)]
        mark(&draft, .logRetained, 30); try save(&draft, .done, root)
        XCTAssertEqual(draft.logReadiness.recordsValid, 1)
        XCTAssertTrue(draft.logReadiness.description.contains("通信覆盖未确认"))
        let report = try XCTUnwrap(draft.reportJSON())
        XCTAssertTrue(report.contains("retained_unverified")); XCTAssertFalse(report.contains(draft.localLogs[0].filename))
        let history = try WizardDraftStore.read(root.appendingPathComponent(draft.id.uuidString + ".json"), expectedID: draft.id)
        XCTAssertEqual(history.reportJSON(), report)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .done, savingFailed: false, busy: false), .export)
    }
    func testJourney2InterruptionZeroCallbacksAndInvalidLog() throws {
        let root = try sandbox(); var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        mark(&draft, .baselineStart, 0); try save(&draft, .scanningBefore, root)
        let phase = try XCTUnwrap(WizardStep(rawValue: draft.step)); XCTAssertEqual(phase.resumeStep, .readyBefore)
        mark(&draft, .interrupted, 2); try save(&draft, phase.resumeStep, root)
        mark(&draft, .baselineStart, 3); try save(&draft, .scanningBefore, root)
        draft.before = observe(.completed); mark(&draft, .baselineDone, 11); try save(&draft, .switchToNinebot, root)
        XCTAssertEqual(BLEObservationQuality.assess(draft.before?.bleWindow), .noCallbacks)
        draft.outcome = .missing; mark(&draft, .userMissing, 20); try save(&draft, .scanningAfter, root)
        // An interrupted end observation is resumed, never treated as done.
        mark(&draft, .interrupted, 21); try save(&draft, .switchToNinebot, root)
        XCTAssertNil(draft.reportJSON())
        mark(&draft, .userMissing, 22); try save(&draft, .scanningAfter, root)
        draft.after = observe(.unauthorized); mark(&draft, .observationDone, 23); try save(&draft, .done, root)
        XCTAssertEqual(BLEObservationQuality.assess(draft.after?.bleWindow), .unavailable)
        draft.localLogs = [fixtureReceipt(3)]
        draft.logChecks = [.init(structure: .corrupt, records: nil, fileBytes: 3)]
        mark(&draft, .logRetained, 24); try save(&draft, .done, root)
        XCTAssertEqual(draft.logReadiness.recordsValid, 0); XCTAssertEqual(draft.logReadiness.unverified, 1)
        XCTAssertFalse(WizardImportPolicy.allSaved(selected: 2, saved: 1, failed: 1, saveError: false))
        let valid = try XCTUnwrap(draft.reportJSON())
        // Regression: invalid checkpoint must not overwrite the prior good record.
        draft.after = nil
        XCTAssertThrowsError(try WizardDraftStore.writeCheckpoint(draft, root: root))
        XCTAssertEqual(try WizardDraftStore.read(root.appendingPathComponent("current.json")).reportJSON(), valid)
    }
    func testJourney3CorruptPointerRestoreHistoryAndNewSession() throws {
        let root = try sandbox(); var first = WizardDraft(startedWall: 1000, startedUptime: 100)
        try complete(&first, root, visible: true)
        // A container-only result is intentionally separate from valid records.
        let original = fixtureReceipt(1024)
        first.localLogs = [original]
        first.logChecks = [.init(structure: .archiveChecked, records: nil, fileBytes: 1024, archiveFormat: .tar, archiveMembers: 0)]
        try save(&first, .done, root)
        XCTAssertEqual(first.logReadiness.recordsValid, 0); XCTAssertEqual(first.logReadiness.containersOnly, 1)
        let originalReport = try XCTUnwrap(first.reportJSON())
        let pointer = root.appendingPathComponent("current.json")
        let history = root.appendingPathComponent(first.id.uuidString + ".json")
        try Data("synthetic broken pointer".utf8).write(to: pointer)
        XCTAssertThrowsError(try WizardDraftStore.read(pointer))
        try WizardLocalFiles.preservePointer(pointer, root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pointer.path))
        var restored = try WizardDraftStore.read(history, expectedID: first.id)
        try save(&restored, .done, root)
        XCTAssertEqual(restored.reportJSON(), originalReport)
        var next = WizardDraft(startedWall: 2000, startedUptime: 1100)
        try complete(&next, root, visible: false)
        XCTAssertNotEqual(first.id, next.id)
        XCTAssertEqual(try WizardDraftStore.read(history).reportJSON(), originalReport)
        XCTAssertEqual(try WizardDraftStore.read(pointer).id, next.id)
        XCTAssertNil(next.originalsPurged)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Recovery").path).count, 1)
    }
}

// Three B40 end-to-end synthetic state/store journeys. Exercise the same
// shared policies as production without CoreBluetooth, ActivityKit or vehicles.
final class B40ActivityJourneyTests: XCTestCase {
    private func sandbox() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func observation(_ status: BLEWindowStatus = .completed) -> WizardObservation {
        .init(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: status == .completed,
              bleWindow: BLEWindowCounter().snapshot(status: status, seconds: status == .completed ? 8 : 0))
    }
    private func checkpoint(_ draft: inout WizardDraft, _ phase: WizardStep, root: URL) throws {
        draft.step = phase.rawValue
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        draft = try WizardDraftStore.read(root.appendingPathComponent("current.json"), expectedID: draft.id)
    }
    private func start(_ root: URL) throws -> WizardDraft {
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .readyBefore, savingFailed: false, busy: false), .start)
        try checkpoint(&draft, .scanningBefore, root: root)
        draft.before = observation()
        try checkpoint(&draft, .switchToNinebot, root: root)
        return draft
    }
    private func finish(_ draft: inout WizardDraft, root: URL, status: BLEWindowStatus = .completed) throws -> String {
        draft.outcome = .visible
        try checkpoint(&draft, .scanningAfter, root: root)
        draft.after = observation(status)
        try checkpoint(&draft, .done, root: root)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .done, savingFailed: false, busy: false), .export)
        let report = try XCTUnwrap(draft.reportJSON())
        let history = try WizardDraftStore.read(root.appendingPathComponent(draft.id.uuidString + ".json"), expectedID: draft.id)
        XCTAssertEqual(history.reportJSON(), report)
        return report
    }
    private func confirm(_ mode: WizardAdvertisementMode, gate: inout WizardScanConfirmation, evidence: inout WizardOperationEvidence, scanning: Bool) {
        if gate.confirm(background: mode.background, scanning: scanning) {
            evidence.scanStarted(background: mode.background, activityEnhanced: mode == .backgroundActivity)
        }
    }
    func testJourney1NormalActivityThenExportAndHistory() throws {
        let root = try sandbox(); var draft = try start(root)
        var gate = WizardScanConfirmation(); var evidence = WizardOperationEvidence()
        let now = Date(timeIntervalSince1970: 1008)
        let window = try XCTUnwrap(WizardLiveWindow.make(now: now, elapsed: 8))
        XCTAssertTrue(WizardLiveWindow.isCurrent(began: window.beganAt, deadline: window.deadline, now: now))
        let first = WizardAdvertisementMode.resolve(background: false, supportsActivityEnhancement: true, activityEligible: true)
        gate.request(background: first.background); confirm(first, gate: &gate, evidence: &evidence, scanning: true)
        evidence.observeCallback(background: false)
        let second = WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: true, activityEligible: true)
        gate.request(background: second.background); confirm(second, gate: &gate, evidence: &evidence, scanning: false)
        XCTAssertNil(gate.confirmed)
        confirm(second, gate: &gate, evidence: &evidence, scanning: true)
        evidence.observeCallback(background: true, activityEnhanced: true)
        // Delayed system stop/resume within the same request cannot count twice.
        confirm(second, gate: &gate, evidence: &evidence, scanning: false)
        confirm(second, gate: &gate, evidence: &evidence, scanning: true)
        XCTAssertEqual(evidence.backgroundScanStarts, 1)
        XCTAssertEqual(evidence.activityObservation?.confirmedScanStarts, 1)
        XCTAssertEqual(evidence.activityObservation?.deliveredCallbacks, 1)
        draft.operationEvidence = evidence
        try checkpoint(&draft, .switchToNinebot, root: root)
        XCTAssertTrue(draft.operationEvidence?.callbackSummary.contains("后台 1") == true)
        XCTAssertTrue(try finish(&draft, root: root).contains("activityObservation"))
    }
    func testJourney2ActivityLostDowngradeZeroDataAndFinish() throws {
        let root = try sandbox(); var draft = try start(root)
        var gate = WizardScanConfirmation(); var evidence = WizardOperationEvidence()
        let now = Date(timeIntervalSince1970: 1008)
        let window = try XCTUnwrap(WizardLiveWindow.make(now: now, elapsed: 8))
        let enhanced = WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: true, activityEligible: true)
        gate.request(background: true); confirm(enhanced, gate: &gate, evidence: &evidence, scanning: true)
        XCTAssertTrue(evidence.callbackSummary.contains("尚无广播回调"))
        // Expiration/dismissal/permission loss uses the old public filtered mode.
        XCTAssertFalse(WizardLiveWindow.isCurrent(began: window.beganAt, deadline: window.deadline, now: window.deadline))
        let filtered = WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: true, activityEligible: false)
        XCTAssertEqual(filtered, .backgroundFiltered)
        gate.request(background: true); confirm(filtered, gate: &gate, evidence: &evidence, scanning: true)
        XCTAssertEqual(evidence.activityObservation?.confirmedScanStarts, 1)
        XCTAssertEqual(evidence.activityObservation?.deliveredCallbacks, 0)
        XCTAssertEqual(evidence.backgroundCallbacks, 0)
        draft.operationEvidence = evidence
        try checkpoint(&draft, .switchToNinebot, root: root)
        XCTAssertTrue(try finish(&draft, root: root, status: .unauthorized).contains("unauthorized"))
        XCTAssertEqual(draft.logReadiness.recordsValid, 0)
    }
    func testJourney3InterruptedRestoreLegacyFallbackAndNewSession() throws {
        let root = try sandbox(); var draft = try start(root)
        let firstID = draft.id
        let now = Date(timeIntervalSince1970: 1008)
        let window = try XCTUnwrap(WizardLiveWindow.make(now: now, elapsed: 8))
        // A wall-clock rollback or unbounded activity is rejected.
        XCTAssertFalse(WizardLiveWindow.isCurrent(began: window.beganAt, deadline: window.deadline, now: window.beganAt.addingTimeInterval(-1)))
        XCTAssertFalse(WizardLiveWindow.isCurrent(began: window.beganAt, deadline: window.deadline.addingTimeInterval(3), now: now))
        var gate = WizardScanConfirmation(); var evidence = WizardOperationEvidence()
        let oldMode = WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: false, activityEligible: true)
        XCTAssertEqual(oldMode, .backgroundFiltered)
        gate.request(background: true); confirm(oldMode, gate: &gate, evidence: &evidence, scanning: true)
        // A late observation from the old foreground must not reset current confirmation.
        XCTAssertFalse(gate.confirm(background: false, scanning: false)); XCTAssertEqual(gate.confirmed, true)
        evidence.observeCallback(background: true)
        draft.operationEvidence = evidence; try checkpoint(&draft, .switchToNinebot, root: root)
        draft.outcome = .missing; try checkpoint(&draft, .scanningAfter, root: root)
        let restoredPhase = try XCTUnwrap(WizardStep(rawValue: draft.step)).resumeStep
        XCTAssertEqual(restoredPhase, .switchToNinebot)
        try checkpoint(&draft, restoredPhase, root: root)
        XCTAssertNil(draft.reportJSON())
        let report = try finish(&draft, root: root)
        var next = try start(root)
        XCTAssertNotEqual(next.id, firstID)
        XCTAssertNil(next.operationEvidence)
        _ = try finish(&next, root: root)
        XCTAssertEqual(try WizardDraftStore.read(root.appendingPathComponent(firstID.uuidString + ".json")).reportJSON(), report)
    }
    func testSimulationAndUnconfirmedEnhancedCallbackNeverBecomeEvidence() {
        var simulated = WizardOperationEvidence(); simulated.simulated = true
        simulated.scanStarted(background: true, activityEnhanced: true)
        simulated.observeCallback(background: true, activityEnhanced: true)
        simulated.observePath(wifi: true, state: .satisfied)
        XCTAssertTrue(simulated.consistent)
        XCTAssertEqual(simulated.backgroundScanStarts, 0); XCTAssertEqual(simulated.pathUpdates, 0)
        XCTAssertTrue(simulated.callbackSummary.contains("非实机"))
        var ordinary = WizardOperationEvidence(); ordinary.scanStarted(background: true)
        ordinary.observeCallback(background: true, activityEnhanced: true)
        XCTAssertEqual(ordinary.backgroundCallbacks, 0); XCTAssertNil(ordinary.activityObservation)
    }
    func testActivityWindowBoundaryAndScanConfirmationReset() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let window = try XCTUnwrap(WizardLiveWindow.make(now: now, elapsed: 0))
        XCTAssertTrue(WizardLiveWindow.isCurrent(began: window.beganAt, deadline: window.deadline, now: now))
        XCTAssertFalse(WizardLiveWindow.isCurrent(began: window.beganAt, deadline: window.deadline, now: window.deadline))
        var gate = WizardScanConfirmation(); gate.request(background: false)
        XCTAssertTrue(gate.confirm(background: false, scanning: true))
        XCTAssertFalse(gate.confirm(background: false, scanning: false)); XCTAssertNil(gate.confirmed)
        XCTAssertFalse(gate.confirm(background: false, scanning: true)); XCTAssertEqual(gate.confirmed, false)
        gate.invalidate(); XCTAssertFalse(gate.confirm(background: false, scanning: true))
        gate.request(background: false); XCTAssertTrue(gate.confirm(background: false, scanning: true))
    }
}

// Synthetic user-policy and persistence journeys; not iPhone or radio tests.
final class B41UserJourneyTests: XCTestCase {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func sample(_ status: BLEWindowStatus, delivered: Bool = false) -> WizardObservation {
        var count = BLEWindowCounter()
        if delivered { count.observe(id: UUID(), candidate: false, rssi: -60) }
        return .init(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: status == .completed,
            bleWindow: count.snapshot(status: status, seconds: status == .completed ? 8 : 0))
    }
    private func save(_ draft: inout WizardDraft, _ phase: WizardStep, root: URL) throws {
        draft.step = phase.rawValue
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        draft = try WizardDraftStore.read(root.appendingPathComponent("current.json"), expectedID: draft.id)
    }
    private func choose(_ gate: inout WizardPresentationGate) throws -> UUID {
        let ticket = try XCTUnwrap(gate.begin())
        XCTAssertNil(gate.begin())
        XCTAssertTrue(gate.advance(ticket, from: .presented, to: .settling))
        return ticket
    }
    private func start(_ root: URL, simulated: Bool = false) throws -> WizardDraft {
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .readyBefore, savingFailed: false, busy: false), .start)
        try save(&draft, .scanningBefore, root: root)
        draft.before = sample(simulated ? .simulated : .completed)
        try save(&draft, .switchToNinebot, root: root)
        return draft
    }
    private func finish(_ draft: inout WizardDraft, _ gate: inout WizardPresentationGate, root: URL, simulated: Bool = false) throws {
        let ticket = try choose(&gate)
        gate.finish(ticket)
        draft.outcome = .visible
        try save(&draft, .scanningAfter, root: root)
        draft.after = sample(simulated ? .simulated : .completed)
        try save(&draft, .done, root: root)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .done, savingFailed: false, busy: false), .export)
    }
    func testJourney1NormalFinishCancelExportReopen() throws {
        let folder = try root(); var draft = try start(folder); var gate = WizardPresentationGate()
        var op = WizardOperationEvidence(); op.scanStarted(background: false); op.observeCallback(background: false)
        draft.operationEvidence = op; try save(&draft, .switchToNinebot, root: folder)
        try finish(&draft, &gate, root: folder)
        XCTAssertTrue(draft.operationResultDescription.contains("前台 1"))
        let first = try choose(&gate); gate.finish(first)
        let next = try choose(&gate); XCTAssertNotEqual(first, next)
        XCTAssertFalse(gate.advance(first, from: .settling, to: .working))
        XCTAssertTrue(gate.advance(next, from: .settling, to: .working)); gate.finish(next)
        let report = try XCTUnwrap(draft.reportJSON())
        let target = folder.appendingPathComponent("summary.json")
        try Data(report.utf8).write(to: target)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), report)
        XCTAssertEqual(try WizardDraftStore.read(folder.appendingPathComponent("current.json")).reportJSON(), report)
    }
    func testJourney2SimulationCannotMixWithLiveAndRecover() throws {
        let folder = try root(); var draft = try start(folder, simulated: true); var gate = WizardPresentationGate()
        var op = WizardOperationEvidence(); op.simulated = true; draft.operationEvidence = op
        try save(&draft, .switchToNinebot, root: folder)
        try finish(&draft, &gate, root: folder, simulated: true)
        XCTAssertTrue(draft.operationResultDescription.contains("非实机"))
        let report = try XCTUnwrap(draft.reportJSON())
        draft.after = sample(.completed, delivered: true)
        XCTAssertFalse(draft.isValid(step: .done)); XCTAssertNil(draft.reportJSON())
        XCTAssertThrowsError(try WizardDraftStore.writeCheckpoint(draft, root: folder))
        XCTAssertEqual(try WizardDraftStore.read(folder.appendingPathComponent("current.json")).reportJSON(), report)
        XCTAssertFalse(try XCTUnwrap(sample(.simulated, delivered: true).bleWindow).isConsistent)
    }
    func testJourney3ZeroCallbacksRecoveryAndNewRecord() throws {
        let folder = try root(); var draft = try start(folder); var gate = WizardPresentationGate()
        var op = WizardOperationEvidence(); op.scanStarted(background: true); draft.operationEvidence = op
        try save(&draft, .switchToNinebot, root: folder)
        try finish(&draft, &gate, root: folder)
        XCTAssertTrue(draft.operationResultDescription.contains("尚无广播回调"))
        XCTAssertEqual(draft.logReadiness.recordsValid, 0)
        XCTAssertFalse(draft.isValid(step: .scanningAfter))
        let oldReport = try XCTUnwrap(draft.reportJSON()); let oldID = draft.id
        let pointer = folder.appendingPathComponent("current.json")
        try Data("broken".utf8).write(to: pointer)
        XCTAssertThrowsError(try WizardDraftStore.read(pointer))
        try WizardLocalFiles.preservePointer(pointer, root: folder)
        let recovered = try WizardDraftStore.read(folder.appendingPathComponent(oldID.uuidString + ".json"), expectedID: oldID)
        XCTAssertEqual(recovered.reportJSON(), oldReport)
        let next = try start(folder); XCTAssertNotEqual(next.id, oldID)
        XCTAssertTrue(next.operationResultDescription.contains("未知"))
        XCTAssertEqual(try WizardDraftStore.read(folder.appendingPathComponent(oldID.uuidString + ".json")).reportJSON(), oldReport)
    }
    func testFinalUserWalkthrough() throws {
        let folder = try root(); var draft = try start(folder, simulated: true); var gate = WizardPresentationGate()
        var op = WizardOperationEvidence(); op.simulated = true; draft.operationEvidence = op
        try save(&draft, .switchToNinebot, root: folder)
        try finish(&draft, &gate, root: folder, simulated: true)
        let ticket = try choose(&gate); XCTAssertTrue(gate.advance(ticket, from: .settling, to: .presented))
        gate.finish(ticket); XCTAssertFalse(gate.isBusy)
        XCTAssertTrue(draft.logReadiness.description.contains("未导入"))
        XCTAssertTrue(draft.operationResultDescription.contains("非实机"))
        let report = try XCTUnwrap(draft.reportJSON())
        try Data(report.utf8).write(to: folder.appendingPathComponent("final-report.json"))
        XCTAssertEqual(try WizardDraftStore.read(folder.appendingPathComponent("current.json")).reportJSON(), report)
    }
}

// B42: three complete synthetic policy/persistence journeys and one final replay.
// No live BLE, ActivityKit, vehicle or external file provider is invoked here.
final class B42UserJourneyTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func obs(simulated: Bool = false) -> WizardObservation {
        .init(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: !simulated,
              bleWindow: BLEWindowCounter().snapshot(status: simulated ? .simulated : .completed, seconds: simulated ? 0 : 8))
    }
    private func save(_ draft: inout WizardDraft, _ step: WizardStep, at root: URL) throws {
        draft.step = step.rawValue
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        draft = try WizardDraftStore.read(root.appendingPathComponent("current.json"), expectedID: draft.id)
    }
    private func mark(_ draft: inout WizardDraft, _ stage: WizardStage, at elapsed: Double) {
        draft.timeline.append(.init(epochSeconds: draft.startedWall + elapsed, elapsedSeconds: elapsed, stage: stage))
    }
    private func start(_ root: URL, simulated: Bool = false) throws -> WizardDraft {
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .readyBefore, savingFailed: false, busy: false), .start)
        mark(&draft, .baselineStart, at: 0); try save(&draft, .scanningBefore, at: root)
        draft.before = obs(simulated: simulated); mark(&draft, .baselineDone, at: 8)
        try save(&draft, .switchToNinebot, at: root)
        return draft
    }
    private func finish(_ draft: inout WizardDraft, at root: URL, simulated: Bool = false, visible: Bool = true) throws {
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .switchToNinebot, savingFailed: false, busy: false), .finish)
        draft.outcome = visible ? .visible : .missing
        mark(&draft, visible ? .userVisible : .userMissing, at: 40)
        try save(&draft, .scanningAfter, at: root)
        draft.after = obs(simulated: simulated); mark(&draft, .observationDone, at: 48)
        try save(&draft, .done, at: root)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .done, savingFailed: false, busy: false), .export)
    }
    private func exportAndRead(_ draft: WizardDraft, at root: URL) throws -> String {
        var gate = WizardPresentationGate()
        let first = try XCTUnwrap(gate.begin()); XCTAssertTrue(gate.advance(first, from: .presented, to: .settling)); gate.finish(first)
        let next = try XCTUnwrap(gate.begin()); XCTAssertFalse(gate.advance(first, from: .presented, to: .settling))
        XCTAssertTrue(gate.advance(next, from: .presented, to: .settling)); XCTAssertTrue(gate.advance(next, from: .settling, to: .working)); gate.finish(next)
        let report = try XCTUnwrap(draft.reportJSON())
        let target = root.appendingPathComponent("report-\(draft.id.uuidString).json")
        try Data(report.utf8).write(to: target, options: .atomic)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), report)
        XCTAssertEqual(try WizardDraftStore.read(root.appendingPathComponent(draft.id.uuidString + ".json"), expectedID: draft.id).reportJSON(), report)
        return report
    }
    func testJourney1ActivityPolicyLossAndNormalReport() throws {
        let root = try folder(); var draft = try start(root)
        mark(&draft, .leftForeground, at: 9)
        XCTAssertEqual(WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: true, activityEligible: true), .backgroundActivity)
        var operation = WizardOperationEvidence(); operation.scanStarted(background: true, activityEnhanced: true)
        operation.observeCallback(background: true, activityEnhanced: true)
        XCTAssertEqual(WizardAdvertisementMode.resolve(background: true, supportsActivityEnhancement: true, activityEligible: false), .backgroundFiltered)
        operation.scanStarted(background: true)
        operation.observeCallback(background: true)
        draft.operationEvidence = operation; mark(&draft, .returnedForeground, at: 30)
        try save(&draft, .switchToNinebot, at: root)
        try finish(&draft, at: root)
        XCTAssertEqual(draft.operationEvidence?.activityObservation?.deliveredCallbacks, 1)
        XCTAssertEqual(draft.operationEvidence?.backgroundCallbacks, 2)
        let report = try exportAndRead(draft, at: root)
        XCTAssertTrue(report.contains("backgroundCallbacks"))
    }
    func testJourney2ClockMismatchRejectsCheckpointThenRetainsInvalidClock() throws {
        let root = try folder(); var draft = try start(root)
        let pointer = root.appendingPathComponent("current.json")
        let original = try Data(contentsOf: pointer)
        draft.timeline.append(.init(epochSeconds: 1001, elapsedSeconds: 1, stage: .returnedForeground))
        XCTAssertFalse(draft.isValid(step: .switchToNinebot))
        XCTAssertThrowsError(try WizardDraftStore.writeCheckpoint(draft, root: root))
        XCTAssertEqual(try Data(contentsOf: pointer), original)
        draft.clockValid = false; try save(&draft, .switchToNinebot, at: root)
        XCTAssertFalse(WizardOperationBudget.permits(elapsed: 15, clockValid: draft.clockValid, previousLimit: false))
        try finish(&draft, at: root, visible: false)
        let report = try exportAndRead(draft, at: root)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["clockValid"] as? Bool, false)
    }
    func testJourney3PrematureAndSimulatedEvidenceRejectedThenRecover() throws {
        let root = try folder(); var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        var operation = WizardOperationEvidence(); operation.scanStarted(background: true)
        draft.operationEvidence = operation
        XCTAssertFalse(draft.isValid(step: .readyBefore))
        XCTAssertThrowsError(try WizardDraftStore.writeCheckpoint(draft, root: root))
        draft = try start(root, simulated: true)
        operation = WizardOperationEvidence(); operation.simulated = true; operation.radioUnavailableEvents = 1
        XCTAssertFalse(operation.consistent); XCTAssertEqual(operation.callbackSummary, "观察统计未通过校验")
        operation.radioUnavailableEvents = 0; operation.controllerAvailability = .observing
        XCTAssertFalse(operation.consistent)
        operation.controllerAvailability = .notChecked; draft.operationEvidence = operation
        try save(&draft, .switchToNinebot, at: root); try finish(&draft, at: root, simulated: true)
        let report = try exportAndRead(draft, at: root)
        XCTAssertTrue(draft.operationResultDescription.contains("非实机"))
        let oldID = draft.id; let next = try start(root)
        XCTAssertNotEqual(oldID, next.id)
        XCTAssertEqual(try WizardDraftStore.read(root.appendingPathComponent(oldID.uuidString + ".json")).reportJSON(), report)
    }
    func testFinalB42Walkthrough() throws {
        let root = try folder(); var draft = try start(root)
        var operation = WizardOperationEvidence(); operation.scanStarted(background: true)
        draft.operationEvidence = operation; try save(&draft, .switchToNinebot, at: root)
        try finish(&draft, at: root, visible: false)
        XCTAssertTrue(draft.operationResultDescription.contains("尚无广播回调"))
        XCTAssertEqual(draft.logReadiness.recordsValid, 0)
        _ = try exportAndRead(draft, at: root)
        let oldID = draft.id; let next = try start(root)
        XCTAssertNotEqual(oldID, next.id)
        XCTAssertNotNil(try WizardDraftStore.read(root.appendingPathComponent(oldID.uuidString + ".json")).reportJSON())
    }
}

// Current release: use the production readiness and presentation policies, not invented device results.
final class ReleaseAuditTests: XCTestCase {
    func testReadinessSeparatesFailuresLimitsAndUnknown() {
        let checks: [WizardLogCheck] = [
            .init(structure: .validRecords, records: 1),
            .init(structure: .archiveChecked, records: nil, fileBytes: 40, archiveFormat: .tar, archiveMembers: 1),
            .init(structure: .empty, records: 0),
            .init(structure: .limited, records: 1),
            .init(structure: .notInspected, records: nil),
            .init(structure: .readFailed, records: nil)
        ]
        let readiness = WizardLogReadiness(count: 7, checks: checks)
        XCTAssertEqual(readiness.recordsValid, 1)
        XCTAssertEqual(readiness.containersOnly, 1)
        XCTAssertEqual(readiness.failed, 2)
        XCTAssertEqual(readiness.limited, 1)
        XCTAssertEqual(readiness.uninspected, 2)
        XCTAssertEqual(readiness.unverified, 5)
        XCTAssertTrue(readiness.description.contains("通信覆盖未确认"))
        XCTAssertTrue(WizardLogReadiness(count: 0, checks: checks).description.contains("未导入"))
    }
    func testSummaryOnlyManifestRejectsEmptyAndDuplicates() {
        let entry = WizardIntegrityManifest.Entry(fileID: "diagnostic-summary.json", bytes: 2, sha256: String(repeating: "a", count: 64), verification: "verified_local")
        XCTAssertTrue(WizardIntegrityManifest(files: [entry]).valid)
        XCTAssertFalse(WizardIntegrityManifest(files: []).valid)
        XCTAssertFalse(WizardIntegrityManifest(files: [entry, entry]).valid)
        let wrong = WizardIntegrityManifest.Entry(fileID: "diagnostic-summary.json", bytes: 0, sha256: entry.sha256, verification: "verified_local")
        XCTAssertFalse(WizardIntegrityManifest(files: [wrong]).valid)
        let oversized = WizardIntegrityManifest.Entry(fileID: "diagnostic-summary.json", bytes: 1_000_000, sha256: entry.sha256, verification: "verified_local")
        XCTAssertFalse(WizardIntegrityManifest(files: [oversized]).valid)
    }
    func testFinalCleanReleaseJourney() throws {
        // One user-like replay using the actual shared model and local persistence.
        // Radio and ActivityKit callbacks are explicitly synthetic, not hardware verification.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        let firstID = draft.id
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .readyBefore, savingFailed: false, busy: false), .start)
        draft.step = WizardStep.scanningBefore.rawValue
        draft.timeline.append(.init(epochSeconds: 1000, elapsedSeconds: 0, stage: .baselineStart))
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        let simulated = WizardObservation(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: false,
                                         bleWindow: BLEWindowCounter().snapshot(status: .simulated, seconds: 0))
        draft.before = simulated
        draft.timeline.append(.init(epochSeconds: 1008, elapsedSeconds: 8, stage: .baselineDone))
        draft.step = WizardStep.switchToNinebot.rawValue
        var op = WizardOperationEvidence(); op.simulated = true; draft.operationEvidence = op
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        draft = try WizardDraftStore.read(root.appendingPathComponent("current.json"), expectedID: firstID)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .switchToNinebot, savingFailed: false, busy: false), .finish)
        draft.outcome = .missing; draft.step = WizardStep.scanningAfter.rawValue
        draft.timeline.append(.init(epochSeconds: 1040, elapsedSeconds: 40, stage: .userMissing))
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        draft.after = simulated; draft.step = WizardStep.done.rawValue
        draft.timeline.append(.init(epochSeconds: 1048, elapsedSeconds: 48, stage: .observationDone))
        try WizardDraftStore.writeCheckpoint(draft, root: root)
        XCTAssertEqual(WizardPrimaryAction.resolve(step: .done, savingFailed: false, busy: false), .export)
        XCTAssertTrue(draft.operationResultDescription.contains("非实机"))
        XCTAssertEqual(draft.logReadiness.count, 0)
        var gate = WizardPresentationGate()
        let cancelled = try XCTUnwrap(gate.begin()); gate.finish(cancelled)
        let retry = try XCTUnwrap(gate.begin())
        XCTAssertFalse(gate.advance(cancelled, from: .presented, to: .settling))
        XCTAssertTrue(gate.advance(retry, from: .presented, to: .settling)); gate.finish(retry)
        let report = try XCTUnwrap(draft.reportJSON())
        let savedReport = root.appendingPathComponent("diagnostic-summary.json")
        try Data(report.utf8).write(to: savedReport, options: .atomic)
        XCTAssertEqual(try String(contentsOf: savedReport, encoding: .utf8), report)
        let next = WizardDraft(startedWall: 1100, startedUptime: 200)
        try WizardDraftStore.writeCheckpoint(next, root: root)
        XCTAssertNotEqual(next.id, firstID)
        XCTAssertEqual(try WizardDraftStore.read(root.appendingPathComponent(firstID.uuidString + ".json"), expectedID: firstID).reportJSON(), report)
    }

    func testUniversalVehicleBLEAndSDKEvidence() throws {
        var stats = WizardBLEBroadcastStats()
        stats.record(rssi: -62, connectable: true, hasLocalName: true, hasManufacturerData: true, hasServiceUUIDs: true, hasServiceData: false)
        stats.record(rssi: 127, connectable: nil, hasLocalName: false, hasManufacturerData: false, hasServiceUUIDs: false, hasServiceData: true)
        stats.record(rssi: -78, connectable: false, hasLocalName: false, hasManufacturerData: true, hasServiceUUIDs: false, hasServiceData: false)
        XCTAssertEqual(stats.totalCallbacks, 3)
        XCTAssertEqual(stats.connectableCount, 1)
        XCTAssertEqual(stats.nonConnectableCount, 1)
        XCTAssertEqual(stats.unknownConnectableCount, 1)
        XCTAssertEqual(stats.rssiMin, -78)
        XCTAssertEqual(stats.rssiMax, -62)
        XCTAssertEqual(stats.rssiSummary, "-78~-62 dBm")

        XCTAssertNil(WizardSDKEvidence.parse(data: Data("{}".utf8), filename: "empty.nbtsdk", sha256: "00"))
        let sampleJSON = #"{"vehicleInfo":{"powerPercent":87,"speedMode":"Sport","currentSpeed":0,"totalRange":1234.5,"remainingRange":68.2,"firmwareVersion":"5.2.1","boolTrap":true}}"#
        let parsed = try XCTUnwrap(WizardSDKEvidence.parse(data: Data(sampleJSON.utf8), filename: "mmax2.nbtsdk", sha256: String(repeating: "a", count: 64)))
        XCTAssertEqual(parsed.powerPercent, 87)
        XCTAssertEqual(parsed.speedMode, "Sport")
        XCTAssertEqual(parsed.remainingRange, 68.2)
        XCTAssertEqual(parsed.firmwareVersion, "5.2.1")

        let boolTrapJSON = #"{"powerPercent":true,"currentSpeed":"NaN"}"#
        XCTAssertNil(WizardSDKEvidence.parse(data: Data(boolTrapJSON.utf8), filename: "trap.nbtsdk", sha256: String(repeating: "b", count: 64)))

        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        draft.vehicleProfile = WizardVehicleProfile(series: .e, modelNote: "E300P", firmwareNote: "5.2", dashboardSize: .sevenInch, supportsProjection: true)
        draft.bleBroadcastStats = stats
        draft.sdkEvidence = [parsed]
        let encoded = try JSONEncoder().encode(draft)
        let decoded = try JSONDecoder().decode(WizardDraft.self, from: encoded)
        XCTAssertEqual(decoded.vehicleProfile?.series, .e)
        XCTAssertEqual(decoded.bleBroadcastStats?.rssiSummary, "-78~-62 dBm")
        XCTAssertEqual(decoded.sdkEvidence?.count, 1)
        let snap = WizardInterfaceSnapshot(wifiEn0Present: true, wifiEn0Prefix: "192.168.1.x", hotspotBridgePresent: true, hotspotBridgePrefix: "172.20.10.x", activeIPv4Interfaces: ["bridge100", "en0"])
        XCTAssertTrue(snap.shortSummary.contains("172.20.10.x"))
        let obs = WizardObservation(network: .unknownWiFiIdentity, likelyBroadcastCount: 1, bluetoothAvailable: true, bleWindow: nil, networkChangedDuringObservation: false, interfaces: snap)
        let obsDecoded = try JSONDecoder().decode(WizardObservation.self, from: JSONEncoder().encode(obs))
        XCTAssertEqual(obsDecoded.interfaces?.hotspotBridgePresent, true)
        XCTAssertEqual(obsDecoded.interfaces?.hotspotBridgePrefix, "172.20.10.x")
    }
}
