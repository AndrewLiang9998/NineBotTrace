import Foundation
import XCTest
@testable import TraceCore

final class SpeedBenchmarkB86Tests: XCTestCase {
    private func gps(_ sample: Double, _ receipt: Double, precise: Bool = true) -> B82RideEvidence.Location {
        var v = B82RideEvidence.Location(sampleEpoch: 1000+sample, receivedEpoch: 1000+receipt, receivedUptime: receipt, speedMPS: 5, speedAccuracyMPS: 0.4, horizontalAccuracyM: 3, courseDegrees: 20, courseAccuracyDegrees: 1)
        v.preciseAuthorization = precise; return v
    }
    private func imu(_ t: Double, receipt: Double? = nil) -> B82RideEvidence.Motion {
        let r = receipt ?? t+0.003
        return .init(sampleUptime:t,receivedUptime:r,receivedEpoch:1000+r,accelerationG:[0.1,0,0],gravityG:[0,0,1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1])
    }
    private func reply(_ id:Int,_ t:Double, rate:Int, stage:String, speed:Double) -> SpeedReadObservation {
        var r=SpeedReadObservation(id:id,stage:stage,targetHz:rate,register:0x26,queuedUptime:t)
        r.submittedUptime=t+0.001;r.firstSubmittedUptime=t+0.001;r.receivedUptime=t+0.021;r.handledUptime=t+0.022;r.chunks=1;r.source=1;r.destination=0x3e;r.command=4;r.linkID=UUID();r.wireCounter=UInt16(truncatingIfNeeded:id)
        let raw=UInt16(speed*10);r.raw=[UInt8(truncatingIfNeeded:raw),UInt8(raw>>8)];r.value=Double(raw)*0.1;r.result="accepted";return r
    }
    func testActualSampleTimeGateAndAuthorization() {
        let old=[gps(9.1,10.1),gps(9.5,10.5)], good=[gps(10.1,10.2),gps(11.1,11.2)]
        let im=(0..<100).map { imu(11+Double($0)/100) }
        XCTAssertFalse(SpeedSensorReadiness.assess(now:12.1,since:10,locations:old,motion:im,authorization:"precise").gpsReady)
        XCTAssertTrue(SpeedSensorReadiness.assess(now:12.1,since:10,locations:good,motion:im,authorization:"precise").ready)
        XCTAssertFalse(SpeedSensorReadiness.gpsCalibrationCandidate(gps(11,11.1,precise:false)))
        let buffered=(0..<60).map { imu(9.9+Double($0)/1000,receipt:10.1) }
        XCTAssertFalse(SpeedSensorReadiness.assess(now:10.2,since:10,locations:good,motion:buffered,authorization:"precise").motionReady)
    }
    func testCurrentNineRateSweepAndBoundedRecovery() {
        XCTAssertEqual(SpeedReplyPolicy.rates,[2,5,10,15,20,25,30,40,50])
        let baseline=(0..<10).map { reply($0+1,Double($0)/2,rate:2,stage:"rate-2",speed:0) }
        let stable=SpeedRateSummary.calculate(rate:2,elapsed:5,reads:baseline)
        XCTAssertTrue(stable.stable);XCTAssertFalse(SpeedRateSummary.calculate(rate:25,elapsed:5,reads:baseline).stable)
        XCTAssertEqual(SpeedRunPolicy.recoveryRate(current:5,rates:[stable],elapsed:10,alreadyUsed:false),2)
        XCTAssertNil(SpeedRunPolicy.recoveryRate(current:5,rates:[stable],elapsed:10,alreadyUsed:true))
        XCTAssertEqual(SpeedRunPolicy.sweepProgress(index:3,elapsed:0),1.0/3,accuracy:0.000001)
        XCTAssertEqual(SpeedRunPolicy.remainingRideSeconds(start:10,now:35),155)
        XCTAssertTrue(SpeedRunPolicy.canContinuePhoneOnly(rideStarted:true,elapsed:179))
        XCTAssertFalse(SpeedRunPolicy.canContinuePhoneOnly(rideStarted:false,elapsed:10))
        XCTAssertFalse(SpeedRunPolicy.canContinuePhoneOnly(rideStarted:true,elapsed:180))
    }
    private func makeRun(linkLost:Bool=false) -> SpeedBenchmarkEvidence {
        var e=SpeedBenchmarkEvidence(id:UUID(),createdEpoch:1000,startUptime:0)
        e.captureBuild="0.9.58-B86";e.authVerified=true;e.locationAuthorization="precise";e.motionAvailable=true
        e.reads=[reply(1,0.1,rate:0,stage:"validation",speed:0)]
        e.markers=[.init(uptime:1,kind:"sensorWarmupStart",detail:"benchmark"),.init(uptime:4,kind:"sensorWarmupReady",detail:"")]
        for (i,rate) in [2,5,10,15,20,25].enumerated() {
            let start=5+Double(i)*5;let base=e.reads.count
            let samples=(0..<(5*rate)).map { reply(base+$0+1,start+Double($0)/Double(rate),rate:rate,stage:"rate-\(rate)",speed:0) }
            e.recordRate(SpeedRateSummary.calculate(rate:rate,elapsed:5,reads:samples));e.reads += samples;e.selectedHz=rate
        }
        e.markers.append(.init(uptime:39,kind:"rideStart",detail:""));e.targetRideEndUptime=99
        let n=linkLost ? 200:1200
        for i in 0..<n { e.reads.append(reply(e.reads.count+1,39+Double(i)/20,rate:20,stage:"ride",speed:Double(i%240)/10)) }
        if linkLost { e.phoneOnlyAfterBLELoss=true;e.markers.append(.init(uptime:49,kind:"phoneOnlyRide",detail:"disconnected")) }
        e.locations=(0..<60).map { gps(39+Double($0),39+Double($0)+0.1) }
        e.motion=(0..<6000).map { imu(39+Double($0)/100) }
        e.closeEvidence(at:99,epoch:1099,reason:linkLost ? "phoneOnlyCompleted":"completed")
        return e
    }
    func testCompleteAndPhoneOnlyJourneysRoundTrip() throws {
        for lost in [false,true] {
            let e=makeRun(linkLost:lost)
            XCTAssertTrue(e.validClosed);XCTAssertEqual(e.incomplete,lost)
            XCTAssertEqual(e.quality?.gpsFreshUnique,60);XCTAssertEqual(e.quality?.imuFreshUnique,6000)
            XCTAssertEqual(e.quality?.speedReplies,lost ? 200:1200)
            XCTAssertEqual(e.rates.count,6);XCTAssertTrue(e.rates.allSatisfy(\.stable))
            XCTAssertEqual(try JSONDecoder().decode(SpeedBenchmarkEvidence.self,from:JSONEncoder().encode(e)),e)
        }
    }
    func testJournalRoundTripAndFinalWins() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("speed-b86-journal-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let final=makeRun();var checkpoint=final;checkpoint.closeEvidence(at:99,epoch:1099,reason:"recoveredCheckpoint",recovery:true)
        XCTAssertNil(try SpeedRecoveryJournal.recover(root:root))
        try SpeedRecoveryJournal.save(checkpoint,root:root)
        XCTAssertEqual(try SpeedRecoveryJournal.recover(root:root),checkpoint);XCTAssertTrue(checkpoint.incomplete)
        var other=makeRun();other.closeEvidence(at:99,epoch:1099,reason:"recoveredCheckpoint",recovery:true)
        try SpeedRecoveryJournal.save(other,root:root)
        XCTAssertEqual(try SpeedRecoveryJournal.recover(id:other.id,root:root),other)
        try EvidenceCatalog.storeDiagnostic(final,id:final.id,kind:"speed",applicationSupport:root)
        XCTAssertEqual(try SpeedRecoveryJournal.recover(id:final.id,root:root),final)
        try SpeedRecoveryJournal.removeCommitted(id:final.id,root:root)
        XCTAssertTrue(SpeedRecoveryJournal.hasPending(root:root))
        XCTAssertEqual(try SpeedRecoveryJournal.recover(id:other.id,root:root),other)
        let record=try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/speed-"+final.id.uuidString+".json",root:root,limits:.init())
        XCTAssertEqual(record.parseStatus,"parsedMetadata");XCTAssertEqual(record.eventCount,final.reads.count+final.locations.count+final.motion.count)
    }
}
