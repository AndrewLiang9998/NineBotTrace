import Foundation
import XCTest
@testable import TraceCore

final class SpeedPrecisionTests: XCTestCase {
    private func readings(_ count: Int, interval: Double) -> [SpeedReadObservation] {
        (0..<count).map { i in
            let t = 1 + Double(i) * interval
            var r = SpeedReadObservation(id: i, stage: "rate-50", targetHz: 50, register: 0x26, queuedUptime: t)
            r.submittedUptime = t + 0.0001
            r.receivedUptime = t + 0.0005
            r.value = 20
            r.result = "accepted"
            return r
        }
    }
    func testStableVersusBurstAndDuplicate() {
        let steady = readings(250, interval: 0.02)
        XCTAssertTrue(SpeedRateSummary.calculate(rate:50,elapsed:5,reads:steady).stable)
        let burst = readings(250, interval:0.001)
        XCTAssertFalse(SpeedRateSummary.calculate(rate:50,elapsed:5,reads:burst).stable)
        XCTAssertFalse(SpeedRateSummary.calculate(rate:50,elapsed:5,reads:steady + [steady[0]]).stable)
        var same = steady
        same[0].receivedUptime = same[1].receivedUptime
        XCTAssertFalse(SpeedRateSummary.calculate(rate:50,elapsed:5,reads:same).stable)
        XCTAssertFalse(SpeedRateSummary.calculate(rate:50,elapsed:.infinity,reads:steady).stable)
        XCTAssertEqual(SpeedRateSummary.calculate(rate:50,elapsed:.infinity,reads:steady).elapsed,0)
    }
    func testOmittedPreviewNeverPresentedAsFullCalibration() {
        var e = SpeedBenchmarkEvidence(id:UUID(),createdEpoch:100,startUptime:0)
        e.markers = [.init(uptime:1,kind:"rideStart",detail:"")]
        e.endUptime = 100
        e.omittedReads = 3000
        XCTAssertTrue(e.hasIncompleteSpeedPreview)
        XCTAssertNil(SpeedRideSummary.calculate(e)?.vehicleActualHz)
        XCTAssertFalse(SpeedEvidenceQuality.calculate(e).usableForCalibration)
        XCTAssertEqual(SpeedAlignmentReport.calculate(e).reason,"boundedPreviewRequiresRawAnalysis")
    }
}
