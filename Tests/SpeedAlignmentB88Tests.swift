import Foundation
import XCTest
@testable import TraceCore

final class SpeedAlignmentB88Tests: XCTestCase {
    private func evidence(lag: Double = 0.65,stationary: Bool = false) -> SpeedBenchmarkEvidence {
        func speed(_ t: Double) -> Double { stationary ? 0 : 35+12*sin(t/4)+4*sin(t/1.3) }
        var e = SpeedBenchmarkEvidence(id: UUID(),createdEpoch: 1000,startUptime: 10)
        e.markers = [.init(uptime: 10,kind: "rideStart",detail: "synthetic clocked signal")]
        e.endUptime = 190; e.endEpoch = 1180; e.targetRideEndUptime = 190
        for i in 0...9000 {
            let t = 10+Double(i)/50
            var r = SpeedReadObservation(id: i+1,stage: "ride",targetHz: 50,register: 0x26,queuedUptime: t)
            r.receivedUptime = t; r.value = speed(t-lag); r.result = "accepted"; e.reads.append(r)
        }
        for i in 11...189 {
            let t = Double(i)
            var g = B82RideEvidence.Location(sampleEpoch: 1000+t,receivedEpoch: 1000+t+0.05,receivedUptime: t+0.05,
                speedMPS: speed(t)/3.6,speedAccuracyMPS: 0.2,horizontalAccuracyM: 3,courseDegrees: 90,courseAccuracyDegrees: 3)
            g.preciseAuthorization = true; e.locations.append(g)
        }
        return e
    }
    func testKnownSyntheticLagIsRecoveredWithCorrectSign() throws {
        let result = SpeedAlignmentReport.calculate(evidence())
        XCTAssertTrue(result.valid)
        XCTAssertEqual(try XCTUnwrap(result.apparentLagSeconds),0.65,accuracy: 0.051)
        XCTAssertGreaterThan(result.apparentLagCorrelation ?? 0,0.99)
        XCTAssertGreaterThanOrEqual(result.lagCommonSamples,170)
        XCTAssertEqual(result.reason,"apparentLagEstimateRequiresIndependentReference")
        XCTAssertEqual(try JSONDecoder().decode(SpeedAlignmentReport.self,from: JSONEncoder().encode(result)),result)
    }
    func testNegativeLagSignAndGridEstimate() throws {
        let result = SpeedAlignmentReport.calculate(evidence(lag: -0.5))
        XCTAssertTrue(result.valid); XCTAssertEqual(try XCTUnwrap(result.apparentLagSeconds),-0.5,accuracy: 0.051)
    }
    func testStationarySignalsNeverInventLag() {
        let result = SpeedAlignmentReport.calculate(evidence(stationary: true))
        XCTAssertTrue(result.valid); XCTAssertNil(result.apparentLagSeconds); XCTAssertNil(result.apparentLagCorrelation)
        XCTAssertEqual(result.medianVehicleMinusGPSKPH,0); XCTAssertEqual(result.reason,"comparisonAvailableLagUnproven")
    }
    func testNoGPSOrNoTemporalOverlapRemainUnproven() {
        var e = evidence(); e.locations = []
        var result = SpeedAlignmentReport.calculate(e)
        XCTAssertTrue(result.valid); XCTAssertTrue(result.pairs.isEmpty); XCTAssertNil(result.apparentLagSeconds)
        e = evidence(); e.reads = e.reads.filter { ($0.receivedUptime ?? 0) <= 10.1 }
        result = SpeedAlignmentReport.calculate(e)
        XCTAssertTrue(result.pairs.isEmpty); XCTAssertNil(result.apparentLagSeconds); XCTAssertTrue(result.valid)
    }
    func testDuplicateGPSIsCountedOnce() {
        var e = evidence(); let clean = SpeedAlignmentReport.calculate(e)
        e.locations += e.locations
        let duplicate = SpeedAlignmentReport.calculate(e)
        XCTAssertEqual(duplicate.pairs.count,clean.pairs.count)
        XCTAssertEqual(duplicate.lagCommonSamples,clean.lagCommonSamples)
        XCTAssertEqual(duplicate.apparentLagSeconds,clean.apparentLagSeconds)
    }
    func testLegacyWallClockJumpIsDetectedWithoutExtendedMetadata() {
        var e = evidence()
        e.locations = e.locations.enumerated().map { index,g in
            let jump = index > 90 ? 3.0 : 0.0
            var n = B82RideEvidence.Location(sampleEpoch: g.sampleEpoch+jump,receivedEpoch: g.receivedEpoch+jump,receivedUptime: g.receivedUptime,
                speedMPS: g.speedMPS,speedAccuracyMPS: g.speedAccuracyMPS,horizontalAccuracyM: g.horizontalAccuracyM,
                courseDegrees: g.courseDegrees,courseAccuracyDegrees: g.courseAccuracyDegrees)
            n.preciseAuthorization = true; return n
        }
        let result = SpeedAlignmentReport.calculate(e)
        XCTAssertEqual(result.reason,"wallClockDiscontinuity"); XCTAssertTrue(result.pairs.isEmpty); XCTAssertNil(result.apparentLagSeconds)
    }
    func testExplicitClockDiscontinuityRejectsLag() {
        var e = evidence(); e.sensorExtension = .init(); e.sensorExtension?.clock.wallDiscontinuities = 1
        let result = SpeedAlignmentReport.calculate(e)
        XCTAssertEqual(result.reason,"wallClockDiscontinuity"); XCTAssertNil(result.apparentLagSeconds)
    }
    func testInvalidAndOverflowingSpeedsCannotPoisonExport() throws {
        var e = evidence()
        for i in e.reads.indices { e.reads[i].value = i%2 == 0 ? .infinity : -50 }
        let result = SpeedAlignmentReport.calculate(e)
        XCTAssertTrue(result.valid); XCTAssertTrue(result.pairs.isEmpty)
        XCTAssertNoThrow(try JSONEncoder().encode(result))
        e = evidence(); e.locations = e.locations.map { g in
            .init(sampleEpoch: g.sampleEpoch,receivedEpoch: g.receivedEpoch,receivedUptime: g.receivedUptime,
                speedMPS: Double.greatestFiniteMagnitude,speedAccuracyMPS: 0.1,horizontalAccuracyM: 3,courseDegrees: 0,courseAccuracyDegrees: 0)
        }
        let huge = SpeedAlignmentReport.calculate(e)
        XCTAssertTrue(huge.valid); XCTAssertTrue(huge.pairs.isEmpty); XCTAssertNoThrow(try JSONEncoder().encode(huge))
    }
    func testLagUsesCommonSupportAndRejectsLargeDataGap() {
        var e = evidence()
        e.reads = e.reads.filter { ($0.receivedUptime ?? 0) < 50 || ($0.receivedUptime ?? 0) > 90 }
        let result = SpeedAlignmentReport.calculate(e)
        XCTAssertNil(result.apparentLagSeconds); XCTAssertTrue(result.valid)
    }
    func testInvalidDerivedValuesFailValidation() {
        var r = SpeedAlignmentReport(); r.apparentLagSeconds = 0.5
        XCTAssertFalse(r.valid)
        r = .init(); r.medianVehicleMinusGPSKPH = 1
        XCTAssertFalse(r.valid)
        r = .init(); r.p95AbsoluteDifferenceKPH = .nan
        XCTAssertFalse(r.valid)
        r = .init(); r.pairs = [.init(gpsSampleEpoch: 1,estimatedGPSSampleUptime: 1,vehicleReplyUptime: 1,vehicleKPH: 1,gpsKPH: 1,gpsAccuracyKPH: 1,alignmentDistanceSeconds: 0.2)]
        XCTAssertFalse(r.valid)
    }
}
