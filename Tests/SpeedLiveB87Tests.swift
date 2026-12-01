import XCTest
import Foundation
@testable import TraceCore

final class SpeedLiveB87Tests: XCTestCase {
    func testEmptyWindowNeverLooksSuccessful() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 10)
        XCTAssertEqual(signal.snapshot(now: 10.2, freshFor: 1.5, active: true).state, .waiting)
        let expired = signal.snapshot(now: 15, freshFor: 1.5, active: true)
        XCTAssertEqual(expired.state, .stale); XCTAssertEqual(expired.validCount, 0)
        XCTAssertNil(expired.lastValue); XCTAssertNil(expired.recentHz)
    }
    func testRetainedRealZeroAndFreshness() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 10)
        signal.record(sample: 10.1, received: 10.1, usable: true, retained: true, value: 0)
        let live = signal.snapshot(now: 10.3, freshFor: 1.5, active: true)
        XCTAssertEqual(live.state, .receiving); XCTAssertEqual(live.validCount, 1); XCTAssertEqual(live.lastValue, 0)
        let late = signal.snapshot(now: 12, freshFor: 1.5, active: true)
        XCTAssertEqual(late.state, .stale); XCTAssertNil(late.lastValue); XCTAssertEqual(late.validCount, 1)
    }
    func testGPSDuplicatesOldSamplesAndBadAccuracy() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 20)
        signal.record(sample: 19.9, received: 20.1, usable: true, retained: true, identity: 1019.9)
        signal.record(sample: 20.1, received: 20.2, usable: false, retained: true)
        XCTAssertEqual(signal.snapshot(now: 20.3, freshFor: 3, active: true).state, .poorQuality)
        signal.record(sample: 20.4, received: 20.5, usable: true, retained: true, value: 5, identity: 1020.4)
        signal.record(sample: 20.40001, received: 20.6, usable: true, retained: true, value: 5, identity: 1020.4)
        let live = signal.snapshot(now: 20.7, freshFor: 3, active: true)
        XCTAssertEqual(live.rawCount, 4); XCTAssertEqual(live.validCount, 1); XCTAssertEqual(live.state, .receiving)
        XCTAssertNil(live.recentHz)
    }
    func testRetainedCapacityAndNoFakeProgress() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 5)
        signal.record(sample: 5.2, received: 5.3, usable: true, retained: false, value: 32)
        let live = signal.snapshot(now: 5.4, freshFor: 1, active: true)
        XCTAssertEqual(live.omitted, 1); XCTAssertEqual(live.validCount, 0); XCTAssertNil(live.lastValue)
        XCTAssertNotEqual(live.state, .receiving)
    }
    func testActualHzBasedOnSampleNotCallbackBatch() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 10)
        for i in 0..<11 { signal.record(sample: 10+Double(i)/10, received: 11.01, usable: true, retained: true) }
        let live = signal.snapshot(now: 11.02, freshFor: 2, active: true)
        XCTAssertEqual(live.recentHz ?? -1, 10, accuracy: 0.001)
        XCTAssertEqual(live.validCount, 11)
    }
    func testPhaseResetAndReconnectPreserveOnlyCurrentWindow() {
        var v = SpeedLiveAccumulator(), gps = SpeedLiveAccumulator(), imu = SpeedLiveAccumulator()
        v.reset(at: 1); v.record(sample: 2, received: 2, usable: true, retained: true, value: 0)
        v.reset(at: 10); gps.reset(at: 10); imu.reset(at: 10)
        v.record(sample: 10.1, received: 10.1, usable: true, retained: true, value: 3)
        for i in 0..<4 { gps.record(sample: 10+Double(i), received: 10+Double(i)+0.01, usable: true, retained: true) }
        for i in 0..<301 { imu.record(sample: 10+Double(i)/100, received: 10+Double(i)/100+0.001, usable: true, retained: true) }
        let disconnected = v.snapshot(now: 13.1, freshFor: 1.5, active: false, unavailable: true)
        XCTAssertEqual(disconnected.state, .unavailable); XCTAssertEqual(disconnected.validCount, 1); XCTAssertNil(disconnected.lastValue)
        XCTAssertEqual(gps.snapshot(now: 13.1, freshFor: 3, active: true).validCount, 4)
        XCTAssertEqual(imu.snapshot(now: 13.1, freshFor: 0.75, active: true).validCount, 301)
        v.record(sample: 13.2, received: 13.2, usable: true, retained: true, value: 8)
        XCTAssertEqual(v.snapshot(now: 13.3, freshFor: 1.5, active: true).validCount, 2)
    }
    func testLateSampleDoesNotOverwriteLatest() {
        var signal = SpeedLiveAccumulator(); signal.reset(at: 10)
        signal.record(sample: 11, received: 11.1, usable: true, retained: true, value: 20)
        signal.record(sample: 10.5, received: 11.2, usable: true, retained: true, value: 10)
        XCTAssertEqual(signal.snapshot(now: 11.3, freshFor: 3, active: true).lastValue, 20)
    }
    func testRideSummaryExcludesPostDeadlineAndRevalidation() throws {
        var e = SpeedBenchmarkEvidence(id: UUID(), createdEpoch: 1000, startUptime: 0)
        e.captureBuild = "0.9.59-B87"; e.authVerified = true
        e.markers = [.init(uptime: 10, kind: "rideStart", detail: "")]; e.targetRideEndUptime = 70
        for (i,t) in [9.0,10.0,40.0,69.0,70.5].enumerated() {
            var r = SpeedReadObservation(id: i+1, stage: i == 2 ? "revalidation" : "ride", targetHz: 5, register: 0x26, queuedUptime: t)
            r.submittedUptime = t; r.receivedUptime = t+0.01; r.value = 1; r.raw = [10,0]; r.result = "accepted"; e.reads.append(r)
        }
        e.closeEvidence(at: 71, epoch: 1071, reason: "completed")
        XCTAssertTrue(e.validClosed); XCTAssertEqual(e.rideSummary?.vehicleReplies, 2)
        XCTAssertEqual(e.quality?.rideSeconds, 60); XCTAssertEqual(e.quality?.speedReplies, 2)
        XCTAssertTrue(e.incomplete)
        XCTAssertEqual(try JSONDecoder().decode(SpeedBenchmarkEvidence.self, from: JSONEncoder().encode(e)), e)
    }
}

extension SpeedLiveB87Tests {
    func testDisconnectImmediatelyInvalidatesValueButPreservesCount() {
        var x = SpeedLiveAccumulator(); x.reset(at: 10)
        x.record(sample: 10.1, received: 10.1, usable: true, retained: true, value: 15)
        x.invalidateFreshness()
        let stale = x.snapshot(now: 10.2, freshFor: 1.5, active: true)
        XCTAssertEqual(stale.state, .stale); XCTAssertEqual(stale.validCount, 1); XCTAssertNil(stale.lastValue)
        x.record(sample: 10.3, received: 10.3, usable: true, retained: true, value: 17)
        XCTAssertEqual(x.snapshot(now: 10.4, freshFor: 1.5, active: true).lastValue, 17)
    }
    func testEmptyAndStationarySavedResultDoesNotInventRide() {
        var e = SpeedBenchmarkEvidence(id: UUID(), createdEpoch: 1000, startUptime: 10)
        e.captureBuild = "0.9.59-B87"
        e.closeEvidence(at: 12, epoch: 1002, reason: "noReply")
        XCTAssertEqual(SpeedFinalCounts.calculate(e), .init(scope: "连接 / 停车有效记录（未完成骑行）", vehicle: 0, gps: 0, imu: 0, power: 0))
        var row = SpeedReadObservation(id: 1, stage: "validation", targetHz: 0, register: 0x26, queuedUptime: 10.1)
        row.submittedUptime = 10.1; row.receivedUptime = 10.2; row.raw = [0,0]; row.value = 0; row.result = "accepted"
        e.reads = [row]; e.authVerified = true
        XCTAssertEqual(SpeedFinalCounts.calculate(e).vehicle, 1); XCTAssertTrue(e.incomplete)
    }
}
