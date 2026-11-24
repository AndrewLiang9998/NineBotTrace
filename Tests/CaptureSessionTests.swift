import XCTest
@testable import TraceCore

final class CaptureSessionTests:XCTestCase {
    private func session(_ kind:CaptureKind = .authentication)->CaptureSession {
        CaptureSession(kind:kind,context:CaptureContext(),wall:1000,uptime:100)
    }
    func testAuthenticationRequiresBaselineAndOrderedActions() {
        var s=session()
        XCTAssertFalse(s.record(.connected,wall:1001,uptime:101))
        XCTAssertFalse(s.record(.connectRequested,wall:1009,uptime:109))
        XCTAssertTrue(s.record(.connectRequested,wall:1010,uptime:110))
        XCTAssertFalse(s.record(.startRequested,wall:1011,uptime:111))
        XCTAssertTrue(s.record(.connected,wall:1015,uptime:115))
        XCTAssertTrue(s.record(.completed,wall:1016,uptime:116))
        XCTAssertTrue(s.ended)
        XCTAssertFalse(s.record(.connectRequested,wall:1020,uptime:120))
    }
    func testAlreadyConnectedCannotBecomeAuthenticationSuccess() {
        var s=session()
        XCTAssertTrue(s.record(.alreadyConnected,wall:1002,uptime:102))
        XCTAssertEqual(s.allowed(at:3),[.completed])
        XCTAssertFalse(s.record(.connected,wall:1004,uptime:104))
    }
    func testStartupAndNormalExitHaveSeparateRequestAndObservation() {
        var s=session(.startup)
        XCTAssertTrue(s.record(.startRequested,wall:1010,uptime:110))
        XCTAssertTrue(s.record(.pictureVisible,wall:1015,uptime:115))
        XCTAssertFalse(s.record(.stopped,wall:1016,uptime:116))
        XCTAssertTrue(s.record(.stopRequested,wall:1020,uptime:120))
        XCTAssertTrue(s.record(.stopped,wall:1030,uptime:130))
        XCTAssertTrue(s.record(.completed,wall:1031,uptime:131))
    }
    func testKeepaliveFullFiveMinutesAndEarlyLoss() {
        var s=session(.keepalive)
        XCTAssertTrue(s.record(.holdStarted,wall:1010,uptime:110))
        XCTAssertFalse(s.record(.holdCompleted,wall:1309,uptime:409))
        XCTAssertTrue(s.record(.holdCompleted,wall:1310,uptime:410))
        XCTAssertTrue(s.record(.completed,wall:1311,uptime:411))
        var lost=session(.keepalive)
        XCTAssertTrue(lost.record(.holdStarted,wall:1010,uptime:110))
        XCTAssertTrue(lost.record(.pictureLost,wall:1012,uptime:112))
        XCTAssertFalse(lost.record(.holdCompleted,wall:1312,uptime:412))
    }
    func testBackgroundElapsedRestoreAndTimeout()throws {
        var s=session(.keepalive)
        _=s.record(.holdStarted,wall:1010,uptime:110)
        var restored=try JSONDecoder().decode(CaptureSession.self,from:JSONEncoder().encode(s))
        XCTAssertFalse(restored.reconcile(wall:1300,uptime:400))
        XCTAssertTrue(restored.allowed(at:310).contains(.holdCompleted))
        XCTAssertTrue(restored.reconcile(wall:1700,uptime:800))
        XCTAssertEqual(restored.marks.last?.action,.timedOut)
        XCTAssertEqual(restored.marks.last?.elapsedMs,600000)
    }
    func testClockJumpAndRebootRemainInvalid() {
        for (wall,up) in [(1020.0,110.0),(1020.0,2.0)] {
            var s=session()
            XCTAssertTrue(s.reconcile(wall:wall,uptime:up))
            XCTAssertFalse(s.clockValid);XCTAssertTrue(s.ended)
            XCTAssertEqual(s.marks.last?.action,.clockChanged)
        }
    }
    func testStopAtAnyStageAndFailureIsRetained() {
        var s=session()
        XCTAssertTrue(s.record(.interrupted,wall:1001,uptime:101))
        XCTAssertEqual(s.marks.last?.action,.interrupted)
        var failed=session()
        _=failed.record(.connectRequested,wall:1010,uptime:110)
        XCTAssertTrue(failed.record(.connectionFailed,wall:1050,uptime:150))
        XCTAssertEqual(failed.allowed(at:51),[.completed])
    }
    func testUploadProjectionExcludesLocalDataAndIsStableForRetry()throws {
        var context=CaptureContext();context.vehicle="PRIVATE_VIN_123";context.phone="PRIVATE_PHONE_NAME"
        var s=CaptureSession(kind:.authentication,context:context,wall:1_800_000_000,uptime:100)
        XCTAssertNil(s.uploadReport())
        _=s.record(.interrupted,wall:1_800_000_001,uptime:101)
        s.rawFiles=[RawCaptureReceipt(filename:"PRIVATE_ORIGINAL.pklg",bytes:99,sha256:"PRIVATE_HASH")]
        let report=try XCTUnwrap(s.uploadReport()),data=try report.json()
        let text=String(decoding:data,as:UTF8.self)
        for forbidden in ["PRIVATE_VIN_123","PRIVATE_PHONE_NAME","PRIVATE_ORIGINAL","PRIVATE_HASH","startedUnix","unixSeconds","startedUptime","1800000000"] {
            XCTAssertFalse(text.contains(forbidden),forbidden)
        }
        XCTAssertEqual(report.captureSummary?.retainedOriginalCount,1)
        XCTAssertEqual(report.captureSummary?.retainedOriginalBytes,99)
        XCTAssertEqual(try s.uploadReport()?.json(),data)
        XCTAssertEqual(UploadPolicy.destination(report),UploadPolicy.destination(try XCTUnwrap(s.uploadReport())))
        XCTAssertTrue(UploadPolicy.destination(report).path.contains("/reports/capture/systemWindow/"))
        s.uploadReceipt=UploadReceipt(report)
        XCTAssertTrue(s.uploadReceipt!.matches(report))
        s.revision=UUID()
        XCTAssertFalse(s.uploadReceipt!.matches(try XCTUnwrap(s.uploadReport())))
    }
}
