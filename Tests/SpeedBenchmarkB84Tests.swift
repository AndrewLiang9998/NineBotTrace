import Foundation
import XCTest
@testable import TraceCore

final class SpeedBenchmarkB84Tests: XCTestCase {
    func testRateFinalizedOnceAndInvalidSamplesCannotPass() {
        var e = SpeedBenchmarkEvidence(id: UUID(), createdEpoch: 100, startUptime: 0)
        for rate in SpeedReplyPolicy.rates {
            let v = SpeedRateSummary.calculate(rate: rate, elapsed: 5, reads: [])
            e.recordRate(v); e.recordRate(v)
        }
        XCTAssertEqual(e.rates.count, SpeedReplyPolicy.rates.count)
        XCTAssertTrue(e.rates.allSatisfy { !$0.stable })
        e.endEpoch = 130; e.endUptime = 30; e.stopReason = "noStableRate"
        XCTAssertTrue(e.validClosed); XCTAssertTrue(e.incomplete)
        var bad: [SpeedReadObservation] = []
        for i in 0..<25 {
            var s = SpeedReadObservation(id: i+1,stage:"rate-5",targetHz:5,register:0x26,queuedUptime:Double(i)*0.2)
            s.result = "accepted"; s.value = 0; bad.append(s)
        }
        XCTAssertFalse(SpeedRateSummary.calculate(rate:5,elapsed:5,reads:bad).stable)
    }
    func testQualityDistinguishesStaleDuplicateAndSimulatedGPS() throws {
        var e = SpeedBenchmarkEvidence(id: UUID(),createdEpoch:1000,startUptime:0)
        e.captureBuild = "0.9.56-B84"; e.endUptime=65; e.endEpoch=1065; e.stopReason="completed"; e.authVerified=true; e.locationAuthorization="precise"
        e.markers=[.init(uptime:5,kind:"rideStart",detail:"")]
        e.reads=(0..<300).map { i in
            let t=5+Double(i)/5; var r=SpeedReadObservation(id:i+1,stage:"ride",targetHz:5,register:0x26,queuedUptime:t)
            r.submittedUptime=t+0.001; r.receivedUptime=t+0.03; r.raw=[UInt8(i%251),0]; r.value=Double(i%251)/10; r.command=4; r.result="accepted"; return r
        }
        e.motion=(0..<6000).map { i in let t=5+Double(i)/100; return .init(sampleUptime:t,receivedUptime:t+0.005,receivedEpoch:1000+t+0.005,accelerationG:[0,0,0],gravityG:[0,0,1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1]) }
        e.locations=(0..<60).map { i in let t=5+Double(i); return .init(sampleEpoch:1000+t,receivedEpoch:1000+t+0.1,receivedUptime:t+0.1,speedMPS:7,speedAccuracyMPS:0.5,horizontalAccuracyM:5,courseDegrees:0,courseAccuracyDegrees:1) }
        let good=e.locations[0]; e.locations.append(good)
        var simulated=good; simulated.simulatedBySoftware=true; e.locations.append(simulated)
        e.locations.append(.init(sampleEpoch:1000,receivedEpoch:1015,receivedUptime:15,speedMPS:9,speedAccuracyMPS:1,horizontalAccuracyM:5,courseDegrees:0,courseAccuracyDegrees:1))
        e.rideSummary=SpeedRideSummary.calculate(e); e.quality=SpeedEvidenceQuality.calculate(e)
        XCTAssertEqual(e.quality?.gpsFreshUnique,60); XCTAssertEqual(e.quality?.gpsStaleOrInvalid,3)
        XCTAssertEqual(e.quality?.imuActualHz ?? 0,100,accuracy:0.001); XCTAssertTrue(e.quality?.usableForCalibration == true)
        XCTAssertEqual(e.quality?.speedReplies,300); XCTAssertFalse(e.incomplete)
        XCTAssertTrue(e.validClosed)
        let data=try JSONEncoder().encode(e); XCTAssertEqual(try JSONDecoder().decode(SpeedBenchmarkEvidence.self,from:data),e)
        e.locations = [simulated]; e.quality=SpeedEvidenceQuality.calculate(e)
        XCTAssertTrue(e.incomplete); XCTAssertFalse(e.quality?.usableForCalibration == true)
    }
    func testLegacyAndSpecificBudget() throws {
        var e=SpeedBenchmarkEvidence(id:UUID(),createdEpoch:0,startUptime:0)
        e.endEpoch=1;e.endUptime=1;e.stopReason="notFound"
        let raw=try JSONEncoder().encode(e); let decoded=try JSONDecoder().decode(SpeedBenchmarkEvidence.self,from:raw)
        XCTAssertNil(decoded.captureBuild); XCTAssertTrue(decoded.validClosed)
        XCTAssertEqual(EvidenceCatalog.jsonBudget(relativePath:"SessionDiagnostics-v1/speed-"+e.id.uuidString+".json",limits:.init()),48*1024*1024)
        XCTAssertEqual(EvidenceCatalog.jsonBudget(relativePath:"SessionDiagnostics-v1/speed-fake.json",limits:.init()),8*1024*1024)
        var limits=EvidenceCatalog.Limits(); limits.maxJSONBytes=1024
        XCTAssertEqual(EvidenceCatalog.jsonBudget(relativePath:"SessionDiagnostics-v1/speed-"+e.id.uuidString+".json",limits:limits),1024)
        XCTAssertThrowsError(try EvidenceCatalog.strictJSONObject(Data("{\"schema\":\"SpeedBenchmark-v1\",\"schema\":\"x\"}".utf8),speedBudget:true))
    }
}
