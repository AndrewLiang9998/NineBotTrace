import Foundation
import XCTest
@testable import TraceCore

final class MediaB67Tests: XCTestCase {
    func testRenewalAtThirtySecondsRestoresWholeFiniteWindow() throws {
        let plan = try XCTUnwrap(B67MediaRenewalPlan.make(
            now: 30, currentDeadline: 60, trackDuration: 60, currentTime: 30))
        XCTAssertEqual(plan.deadline, 90)
        XCTAssertTrue(plan.restartFromBeginning)
        // After the requested reset, the finite file covers the entire lease.
        XCTAssertGreaterThanOrEqual(30 + 60, plan.deadline)
    }

    func testRepeatedRenewalsRemainExplicitAndFinite() throws {
        var deadline: Double = 60
        for now in stride(from: 30.0, through: 240.0, by: 30.0) {
            let plan = try XCTUnwrap(B67MediaRenewalPlan.make(
                now: now, currentDeadline: deadline, trackDuration: 60, currentTime: 30))
            XCTAssertEqual(plan.deadline - now, 60)
            XCTAssertTrue(plan.restartFromBeginning)
            deadline = plan.deadline
        }
        XCTAssertNil(B67MediaRenewalPlan.make(
            now: deadline, currentDeadline: deadline, trackDuration: 60, currentTime: 0))
    }

    func testLongerTrackNeedNotSeekWhenItCoversWindow() throws {
        let covered = try XCTUnwrap(B67MediaRenewalPlan.make(
            now: 10, currentDeadline: 60, trackDuration: 120, currentTime: 20))
        XCTAssertFalse(covered.restartFromBeginning)
        XCTAssertEqual(covered.deadline, 70)
    }

    func testExpiredOrInvalidPlaybackCannotRenew() {
        XCTAssertNil(B67MediaRenewalPlan.make(now: 61, currentDeadline: 60, trackDuration: 60, currentTime: 30))
        XCTAssertNil(B67MediaRenewalPlan.make(now: 60, currentDeadline: 60, trackDuration: 60, currentTime: 30))
        XCTAssertNil(B67MediaRenewalPlan.make(now: 30, currentDeadline: 60, trackDuration: 59, currentTime: 30))
        XCTAssertNil(B67MediaRenewalPlan.make(now: 30, currentDeadline: 60, trackDuration: 60, currentTime: 61))
        XCTAssertNil(B67MediaRenewalPlan.make(now: .nan, currentDeadline: 60, trackDuration: 60, currentTime: 30))
        XCTAssertNil(B67MediaRenewalPlan.make(now: 30, currentDeadline: .infinity, trackDuration: 60, currentTime: 30))
        XCTAssertNil(B67MediaRenewalPlan.make(now: 30, currentDeadline: 60, trackDuration: .infinity, currentTime: 30))
        XCTAssertNil(B67MediaRenewalPlan.make(now: 30, currentDeadline: 60, trackDuration: 60, currentTime: .nan))
    }

    func testAudioHintDirectionsStayContextNotRemoteKeys() throws {
        var capture = B50MediaCapture()
        capture.record(.secondaryAudioSilenced, at: 1)
        capture.record(.secondaryAudioResumed, at: 2)
        XCTAssertTrue(capture.consistent)
        XCTAssertEqual(capture.remoteCount, 0)
        XCTAssertTrue(B50MediaKind.secondaryAudioResumed.audioCue)
        XCTAssertFalse(B50MediaKind.secondaryAudioResumed.remote)
        let data = try JSONEncoder().encode(capture)
        XCTAssertEqual(try JSONDecoder().decode(B50MediaCapture.self, from: data), capture)
        XCTAssertEqual(B50MediaKind.allCases.filter(\.remote).count, 17)
    }
}
