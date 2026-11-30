import Foundation
import XCTest
@testable import TraceCore

final class SpeedBenchmarkB83Tests: XCTestCase {
    func testSpeedAndPowerReplyVariants() {
        for command: UInt8 in [0x01,0x04] {
            XCTAssertEqual(SpeedReplyPolicy.decode(source: 1, destination: 0x3e, command: command, register: 0x26, payload: [0xfa,0], expectedRegister: 0x26, replyCommand: nil), 25)
        }
        XCTAssertEqual(SpeedReplyPolicy.decode(source: 1, destination: 0x3e, command: 4, register: 0xbd, payload: [0x9c,0xff], expectedRegister: 0xbd, replyCommand: 4), -100)
        XCTAssertEqual(SpeedReplyPolicy.decode(source: 1, destination: 0x3e, command: 4, register: 0x26, payload: [0,0], expectedRegister: 0x26, replyCommand: 4), 0)
    }
    func testRejectsMismatchedDirectionCommandAndPayload() {
        let candidates: [(UInt8, UInt8, UInt8, UInt8, [UInt8], UInt8, UInt8?)] = [
            (0x23,0x3e,4,0x26,[0,0],0x26,nil),(1,4,4,0x26,[0,0],0x26,nil),
            (1,0x3e,0x71,0x26,[0,0],0x26,nil),(1,0x3e,1,0x26,[0,0],0x26,4),
            (1,0x3e,4,0x26,[0],0x26,nil),(1,0x3e,4,0x26,[0,0,0],0x26,nil),
            (1,0x3e,4,0xbd,[0,0],0x26,nil),(1,0x3e,4,0x26,[255,255],0x26,nil),
            (1,0x3e,4,0x7f,[0,0],0x7f,nil)
        ]
        for c in candidates { XCTAssertNil(SpeedReplyPolicy.decode(source:c.0,destination:c.1,command:c.2,register:c.3,payload:c.4,expectedRegister:c.5,replyCommand:c.6)) }
        XCTAssertFalse(SpeedReplyPolicy.permitsRead(0x71)); XCTAssertFalse(SpeedReplyPolicy.permitsRead(0xff))
    }
    private func sample(_ id: Int, stage: String = "rate-5", speed: Double = 0, submitted: Double = 0.1, delay: Double = 0.03) -> SpeedReadObservation {
        var r = SpeedReadObservation(id:id, stage:stage, targetHz:5, register:0x26, queuedUptime:submitted-0.001)
        r.firstSubmittedUptime = submitted; r.submittedUptime = submitted; r.chunks = 1
        r.receivedUptime = submitted+delay; r.source = 1; r.destination = 0x3e; r.command = 4
        let word = UInt16(speed*10); r.raw = [UInt8(truncatingIfNeeded: word),UInt8(word>>8)]
        r.value = speed; r.result = "accepted"; return r
    }
    func testFrequencyIsMeasuredNotAdvertised() {
        let samples = (1...25).map { sample($0, speed:0, submitted:Double($0)*0.2) }
        let r = SpeedRateSummary.calculate(rate:5,elapsed:5.1,reads:samples)
        XCTAssertTrue(r.stable); XCTAssertEqual(r.received,25); XCTAssertEqual(r.changed,0)
        XCTAssertEqual(r.actualHz,25/5.1,accuracy:0.0001); XCTAssertEqual(r.p95MS ?? 0,30,accuracy:0.0001)
        XCTAssertFalse(SpeedRateSummary.calculate(rate:25,elapsed:5.1,reads:samples).stable)
        var failed = samples; var late = sample(26); late.result = "replyTimeout"; late.receivedUptime = nil; late.value = nil; failed.append(late)
        XCTAssertFalse(SpeedRateSummary.calculate(rate:5,elapsed:5.1,reads:failed).stable)
    }
    func testRideOnlySummaryAndIncompleteFlags() throws {
        var e = SpeedBenchmarkEvidence(id:UUID(),createdEpoch:100,startUptime:0)
        e.endEpoch = 110; e.endUptime = 10; e.authVerified = true; e.stopReason = "completed"
        e.reads = [sample(1,submitted:1),sample(2,stage:"ride",speed:10,submitted:5),sample(3,stage:"ride",speed:15,submitted:6)]
        e.markers = [.init(uptime:4,kind:"rideStart",detail:"")]
        e.locations = [.init(sampleEpoch:105,receivedEpoch:105.2,receivedUptime:5.2,speedMPS:3,speedAccuracyMPS:0.4,horizontalAccuracyM:4,courseDegrees:0,courseAccuracyDegrees:1),.init(sampleEpoch:106,receivedEpoch:106.2,receivedUptime:6.2,speedMPS:-1,speedAccuracyMPS:-1,horizontalAccuracyM:4,courseDegrees:0,courseAccuracyDegrees:1)]
        e.motion = [5.0,5.01].map { .init(sampleUptime:$0,receivedUptime:$0+0.01,receivedEpoch:105,accelerationG:[0,0,0],gravityG:[0,0,1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1]) }
        e.rideSummary = SpeedRideSummary.calculate(e)
        XCTAssertEqual(e.rideSummary?.vehicleReplies,2); XCTAssertEqual(e.rideSummary?.vehicleMaxKPH,15); XCTAssertEqual(e.rideSummary?.vehicleChangedValues,1)
        XCTAssertEqual(e.rideSummary?.gpsValidSamples,1); XCTAssertEqual(e.rideSummary?.motionObservedHz ?? 0,100,accuracy:0.001)
        XCTAssertTrue(e.validClosed); XCTAssertFalse(e.incomplete)
        let bytes = try JSONEncoder().encode(e)
        XCTAssertEqual(try JSONDecoder().decode(SpeedBenchmarkEvidence.self,from:bytes),e)
        e.stopReason = "background"; XCTAssertTrue(e.incomplete)
        e.reads[1].receivedUptime = -1; XCTAssertFalse(e.validClosed)
    }
    func testPartialRunIsExportableButNotComplete() throws {
        var report = SpeedBenchmarkEvidence(id:UUID(),createdEpoch:100,startUptime:0)
        report.endEpoch = 101; report.endUptime = 1; report.stopReason = "notFound"
        XCTAssertTrue(report.validClosed); XCTAssertTrue(report.incomplete)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("speed-b83-test-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        try EvidenceCatalog.storeDiagnostic(report,id:report.id,kind:"speed",applicationSupport:root)
        let path = "SessionDiagnostics-v1/speed-"+report.id.uuidString+".json"
        let record = try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
        XCTAssertEqual(record.category,"speedBenchmark"); XCTAssertTrue(record.incomplete); XCTAssertEqual(record.parseStatus,"parsedMetadata")
        XCTAssertEqual(EvidenceCatalog.latestExportRecords([record]).map(\.relativePath),[path])
        try EvidenceCatalog.storeDiagnostic(report,id:report.id,kind:"speed",applicationSupport:root)
        report.stopReason = "completed"
        XCTAssertThrowsError(try EvidenceCatalog.storeDiagnostic(report,id:report.id,kind:"speed",applicationSupport:root))
    }
}
