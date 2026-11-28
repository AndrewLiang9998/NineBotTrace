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
        let localName = "original-11111111-1111-1111-1111-111111111111.pklg"
        let localHash = String(repeating: "a", count: 64)
        s.rawFiles=[RawCaptureReceipt(filename:localName,bytes:99,sha256:localHash)]
        let report=try XCTUnwrap(s.uploadReport()),data=try report.json()
        let text=String(decoding:data,as:UTF8.self)
        for forbidden in ["PRIVATE_VIN_123","PRIVATE_PHONE_NAME",localName,localHash,"startedUnix","unixSeconds","startedUptime","1800000000"] {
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
    func testMalformedLocalReceiptAndTerminalMetadataRejected() throws {
        var value = session()
        XCTAssertTrue(value.validLocalRecord)
        XCTAssertTrue(value.record(.interrupted, wall: 1001, uptime: 101))
        let good = RawCaptureReceipt(filename: "original-11111111-1111-1111-1111-111111111111.pklg", bytes: 4, sha256: String(repeating: "a", count: 64))
        value.rawFiles = [good]
        XCTAssertTrue(value.validLocalRecord)
        XCTAssertNotNil(value.uploadReport())
        for bad in [RawCaptureReceipt(filename: good.filename, bytes: Int64.max, sha256: good.sha256), RawCaptureReceipt(filename: "../outside", bytes: 4, sha256: good.sha256), RawCaptureReceipt(filename: good.filename, bytes: 4, sha256: "wrong")] {
            value.rawFiles = [bad]
            XCTAssertFalse(value.validLocalRecord)
            XCTAssertNil(value.uploadReport())
        }
        value.rawFiles = [good, good]; XCTAssertFalse(value.validLocalRecord)
        value.rawFiles = []; value.ended = false; XCTAssertFalse(value.validLocalRecord)
        var repeated = session()
        repeated.marks.append(repeated.marks[0]); XCTAssertFalse(repeated.validLocalRecord)
        value.marks = []; XCTAssertFalse(value.validLocalRecord); XCTAssertTrue(value.allowed(at: 15).isEmpty)
    }
    func testExtremeTimeAndRollbackDoNotTrapOrReportSuccess() throws {
        var huge = session()
        XCTAssertFalse(huge.record(.interrupted, wall: 1e40, uptime: 1e40))
        XCTAssertEqual(huge.marks.last?.action, .clockChanged)
        XCTAssertTrue(huge.validLocalRecord)
        var rollback = session()
        XCTAssertTrue(rollback.record(.connectRequested, wall: 1010, uptime: 110))
        XCTAssertTrue(rollback.reconcile(wall: 1009, uptime: 109))
        XCTAssertEqual(rollback.marks.last?.action, .clockChanged)
        XCTAssertFalse(rollback.clockValid)
        XCTAssertTrue(rollback.validLocalRecord)
        var nonfinite = session()
        XCTAssertFalse(nonfinite.record(.interrupted, wall: .infinity, uptime: 110))
        XCTAssertTrue(nonfinite.validLocalRecord)
        XCTAssertNoThrow(try JSONEncoder().encode(nonfinite))
    }
    func testHistoricalTimelineRejectsWrongPhaseAndFalseCompletion() {
        var s = session(.authentication)
        s.marks.append(.init(action: .pictureVisible, elapsedMs: 12_000, unixSeconds: 1012))
        XCTAssertFalse(s.validLocalRecord)
        var premature = session(.startup)
        premature.marks.append(.init(action: .completed, elapsedMs: 1000, unixSeconds: 1001))
        premature.ended = true
        XCTAssertFalse(premature.validLocalRecord)
    }
    func testHistoryRejectsClockMismatchAndEarlyTimeout() {
        var s = session()
        s.marks.append(.init(action: .connectRequested, elapsedMs: 10_000, unixSeconds: 1020))
        XCTAssertFalse(s.validLocalRecord)
        var early = session()
        early.marks.append(.init(action: .timedOut, elapsedMs: 12_000, unixSeconds: 1012))
        early.ended = true
        XCTAssertFalse(early.validLocalRecord)
        var actual = session()
        XCTAssertTrue(actual.reconcile(wall: 1300, uptime: 400))
        XCTAssertTrue(actual.validLocalRecord)
    }
    func testFractionalHoldRoundTripAndInterruptedHistory() throws {
        var s = session(.keepalive)
        XCTAssertTrue(s.record(.holdStarted, wall: 1010.125, uptime: 110.125))
        XCTAssertFalse(s.record(.holdCompleted, wall: 1310.124, uptime: 410.124))
        XCTAssertTrue(s.record(.holdCompleted, wall: 1310.125, uptime: 410.125))
        XCTAssertTrue(s.record(.completed, wall: 1311, uptime: 411))
        XCTAssertTrue(s.validLocalRecord)
        let restored = try JSONDecoder().decode(CaptureSession.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(restored.validLocalRecord)
    }
    func testExportReturnNamesAndFolderMustMatch() {
        let root = URL(fileURLWithPath: "/synthetic-export", isDirectory: true)
        let names = ["diagnostic-summary.json", "integrity-manifest.json"]
        let expected = names.map { root.appendingPathComponent($0) }
        XCTAssertTrue(WizardExportReturn.matches(expectedNames: names, returned: Array(expected.reversed())))
        XCTAssertFalse(WizardExportReturn.matches(expectedNames: names, returned: [expected[0],expected[0]]))
        XCTAssertFalse(WizardExportReturn.matches(expectedNames: names, returned: [expected[0],root.appendingPathComponent("integrity-manifest 2.json")]))
        XCTAssertFalse(WizardExportReturn.matches(expectedNames: names, returned: [expected[0],root.appendingPathComponent("other").appendingPathComponent(names[1])]))
        XCTAssertFalse(WizardExportReturn.matches(expectedNames: names, returned: [expected[0]]))
        XCTAssertFalse(WizardExportReturn.matches(expectedNames: [], returned: []))
        XCTAssertTrue(WizardExportReturn.matches(expectedNames: ["example-directory"], returned: [root.appendingPathComponent("example-directory",isDirectory:true)]))
    }

}
