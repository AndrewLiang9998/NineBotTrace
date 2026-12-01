import Foundation
import XCTest
@testable import TraceCore

final class SpeedBenchmarkB85Tests: XCTestCase {
    private func gps(_ t: Double, speed: Double = 5) -> B82RideEvidence.Location {
        .init(sampleEpoch: 1000+t, receivedEpoch: 1000+t+0.1, receivedUptime: t+0.1,
              speedMPS: speed, speedAccuracyMPS: 0.5, horizontalAccuracyM: 3, courseDegrees: 20, courseAccuracyDegrees: 2)
    }
    private func imu(_ t: Double) -> B82RideEvidence.Motion {
        .init(sampleUptime: t, receivedUptime: t+0.005, receivedEpoch: 1000+t+0.005,
              accelerationG: [0.1,0,0], gravityG: [0,0,1], rotationRadPerSecond: [0,0,0], attitudeQuaternion: [0,0,0,1])
    }
    private func reply(_ id: Int, _ t: Double, rate: Int, stage: String, speed: Double) -> SpeedReadObservation {
        let raw = UInt16(speed*10)
        var r = SpeedReadObservation(id: id, stage: stage, targetHz: rate, register: 0x26, queuedUptime: t)
        r.firstSubmittedUptime = t+0.001; r.submittedUptime = t+0.001; r.receivedUptime = t+0.02
        r.firstNotificationUptime = t+0.02; r.handledUptime = t+0.021; r.linkID = UUID(); r.chunks = 1; r.source = 1; r.destination = 0x3e; r.command = 4
        r.raw = [UInt8(truncatingIfNeeded: raw), UInt8(raw >> 8)]
        r.value = SpeedReplyPolicy.decode(source: 1, destination: 0x3e, command: 4, register: 0x26, payload: r.raw!, expectedRegister: 0x26, replyCommand: 4)
        r.result = "accepted"; return r
    }
    func testWarmupRequiresRealFreshUniqueSamplesAndPermission() {
        let loc = [gps(8), gps(9)]
        let motion = (0..<100).map { imu(8+Double($0)*0.01) }
        let good = SpeedSensorReadiness.assess(now: 10, locations: loc, motion: motion, authorization: "precise")
        XCTAssertTrue(good.ready)
        XCTAssertFalse(SpeedSensorReadiness.assess(now: 10, since: 9.5, locations: loc, motion: motion, authorization: "precise").ready)
        XCTAssertEqual(SpeedRunPolicy.warmup(elapsed: 1, readiness: good), .wait)
        XCTAssertEqual(SpeedRunPolicy.warmup(elapsed: 3, readiness: good), .advance)
        for auth in ["deniedOrRestricted", "notDetermined", "reduced", "unknown"] {
            let r = SpeedSensorReadiness.assess(now: 10, locations: loc, motion: motion, authorization: auth)
            XCTAssertFalse(r.ready); XCTAssertEqual(SpeedRunPolicy.warmup(elapsed: 3, readiness: r), .wait)
            XCTAssertEqual(SpeedRunPolicy.warmup(elapsed: 15, readiness: r), .review)
        }
        let poor = loc.map { sample in B82RideEvidence.Location(sampleEpoch: sample.sampleEpoch, receivedEpoch: sample.receivedEpoch, receivedUptime: sample.receivedUptime, speedMPS: sample.speedMPS, speedAccuracyMPS: 20, horizontalAccuracyM: 100, courseDegrees: 0, courseAccuracyDegrees: 20) }
        XCTAssertFalse(SpeedSensorReadiness.assess(now: 10, locations: poor, motion: motion, authorization: "precise").ready)
        XCTAssertTrue(SpeedSensorReadiness.gpsFresh(poor[0])); XCTAssertFalse(SpeedSensorReadiness.gpsCalibrationCandidate(poor[0]))
        let duplicate = SpeedSensorReadiness.assess(now: 10, locations: [loc[0],loc[0]], motion: Array(repeating: motion[0], count: 100), authorization: "precise")
        XCTAssertFalse(duplicate.gpsReady); XCTAssertFalse(duplicate.motionReady)
        XCTAssertFalse(SpeedSensorReadiness.assess(now: 20, locations: loc, motion: motion, authorization: "precise").ready)
        var simulated = loc[1]; simulated.simulatedBySoftware = true
        XCTAssertFalse(SpeedSensorReadiness.assess(now: 10, locations: [loc[0],simulated], motion: motion, authorization: "precise").ready)
    }
    func testCompleteSyntheticJourney() throws {
        var e = SpeedBenchmarkEvidence(id: UUID(), createdEpoch: 1000, startUptime: 0)
        e.captureBuild = "0.9.57-B85"; e.authVerified = true; e.locationAuthorization = "precise"; e.motionAvailable = true
        e.reads = [reply(1, 0.1, rate: 0, stage: "validation", speed: 0)]
        e.markers = [.init(uptime: 0.2, kind: "sensorWarmupStart", detail: "benchmark"), .init(uptime: 3.2, kind: "sensorWarmupReady", detail: "")]
        // Keep this archived B85 fixture's original six-stage timeline.
        for (i, rate) in [2,5,10,15,20,25].enumerated() {
            let start = 4+Double(i)*5
            let base = e.reads.count
            let reads = (0..<(rate*5)).map { reply(base+$0+1, start+Double($0)/Double(rate), rate: rate, stage: "rate-\(rate)", speed: 0) }
            let summary = SpeedRateSummary.calculate(rate: rate, elapsed: 5, reads: reads)
            XCTAssertTrue(summary.stable); e.recordRate(summary); e.reads += reads; e.selectedHz = rate
        }
        XCTAssertEqual(e.selectedHz, 25)
        XCTAssertEqual(SpeedRunPolicy.recoveryRate(current: 25, rates: e.rates, elapsed: 20, alreadyUsed: false), 20)
        XCTAssertNil(SpeedRunPolicy.recoveryRate(current: 25, rates: e.rates, elapsed: 20, alreadyUsed: true))
        XCTAssertNil(SpeedRunPolicy.recoveryRate(current: 25, rates: e.rates, elapsed: 176, alreadyUsed: false))
        e.markers += [.init(uptime: 32, kind: "sensorWarmupStart", detail: "ride"), .init(uptime: 35, kind: "rideStart", detail: "")]
        for i in 0..<1200 { let speed = Double(min(i, 1200-i)%250)/10; e.reads.append(reply(e.reads.count+1,35+Double(i)/20,rate:20,stage:"ride",speed:speed)) }
        e.motion = (0..<6000).map { imu(35+Double($0)/100) }; e.locations = (0..<60).map { gps(35+Double($0)) }
        e.endUptime = 95; e.endEpoch = 1095; e.stopReason = "completed"
        e.rideSummary = SpeedRideSummary.calculate(e); e.coverage = SpeedCoverage.calculate(e); e.quality = SpeedEvidenceQuality.calculate(e)
        XCTAssertTrue(e.validClosed); XCTAssertFalse(e.incomplete); XCTAssertTrue(e.coverage?.calibrationCoverageOK == true); XCTAssertEqual(e.coverage?.stationaryMovingSamples, 0)
        XCTAssertEqual(e.rideSummary?.vehicleReplies, 1200); XCTAssertEqual(e.quality?.gpsFreshUnique, 60); XCTAssertEqual(e.coverage?.gpsCalibrationSamples,60)
        XCTAssertEqual(e.quality?.imuActualHz ?? 0, 100, accuracy: 0.001)
        let data = try JSONEncoder().encode(e)
        XCTAssertEqual(try JSONDecoder().decode(SpeedBenchmarkEvidence.self, from: data), e)
        var gap = e; gap.motion = Array(e.motion.prefix(100)); gap.locations = Array(e.locations.prefix(10)); gap.coverage = SpeedCoverage.calculate(gap); gap.quality = SpeedEvidenceQuality.calculate(gap)
        XCTAssertFalse(gap.coverage!.calibrationCoverageOK); XCTAssertTrue(gap.incomplete); XCTAssertTrue(gap.validClosed)
    }
    func testMissingMovementAndPhysicalDisconnectCoverage() {
        var e = SpeedBenchmarkEvidence(id: UUID(), createdEpoch: 1000, startUptime: 0)
        e.captureBuild = "0.9.57-B85"; e.authVerified = true; e.locationAuthorization = "precise"
        e.markers = [.init(uptime: 1, kind: "rideStart", detail: ""), .init(uptime: 20, kind: "rideRecovery", detail: "disconnected")]
        e.reads = (0..<100).map { reply($0+1,1+Double($0)/5,rate:5,stage:"ride",speed:0) }
        e.motion = (0..<6000).map { imu(1+Double($0)/100) }; e.locations = (0..<60).map { gps(1+Double($0),speed:0) }
        e.endUptime = 61; e.endEpoch = 1061; e.stopReason = "completed"
        e.rideSummary = SpeedRideSummary.calculate(e); e.coverage = SpeedCoverage.calculate(e); e.quality = SpeedEvidenceQuality.calculate(e)
        XCTAssertTrue(e.validClosed); XCTAssertTrue(e.incomplete); XCTAssertFalse(e.coverage!.calibrationCoverageOK)
        XCTAssertEqual(e.coverage?.speedMovingSamples, 0); XCTAssertGreaterThan(e.coverage?.speedMaxGapMS ?? 0, 39000)
    }
}
