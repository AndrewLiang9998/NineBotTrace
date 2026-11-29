import Foundation
import XCTest
@testable import TraceCore

final class ReturnLabB67Tests: XCTestCase {
    private func report() -> ReturnLabReport {
        ReturnLabReport(build: "SYNTHETIC-TEST", createdEpoch: 1_700_000_000,
                        clockAnchor: ReturnLabClock(epochSeconds: 1_700_000_000, uptime: 100))
    }
    private func begin(_ value: inout ReturnLabReport, scope: ReturnLabScope = .foregroundWindow,
                       pattern: ReturnLabPattern = .short, uptime: Double = 100) -> Bool {
        value.begin(key: .escape, mode: "home", surface: .uikit, priority: false, scope: scope,
                    pattern: pattern, projection: "unknown", media: false,
                    epoch: value.clockAnchor.epoch(at: uptime), uptime: uptime)
    }
    func testMultiEndpointDashboardIdentifiersRemainStable() {
        XCTAssertEqual(Set(ReturnLabDashboardMode.allCases.map(\.rawValue)),
                       Set(["unknown", "home", "settings", "music", "officialProjection", "ninebotPlay", "carplay", "projectionEnded"]))
        XCTAssertEqual(Set(ReturnLabDashboardMode.allCases.map(\.id)).count, ReturnLabDashboardMode.allCases.count)
        XCTAssertEqual(ReturnLabDashboardMode(rawValue: "music")?.title, "音乐页")
        XCTAssertNil(ReturnLabDashboardMode(rawValue: "not-a-mode"))
        XCTAssertEqual(ReturnLabDashboardReaction(rawValue: "returned")?.title, "返回上一页")
        XCTAssertEqual(Set(ReturnLabDashboardReaction.allCases.map(\.id)).count, ReturnLabDashboardReaction.allCases.count)
    }
    func testLiveFeedbackSeparatesPhysicalEvidenceAndFallbackTime() {
        var value = report()
        value.append(channel: "manual", phase: "marker", code: "physicalBack", source: .manual,
                     epoch: 1_700_000_001, uptime: 101, details: ["scope": "freeCapture", "dashboardMode": "music"])
        value.append(channel: "manual", phase: "dashboardReaction", code: "home", source: .manual,
                     epoch: 1_700_000_002, uptime: 102, details: ["markerID": "1"])
        value.append(channel: "context", phase: "selfTest", code: "hapticRequested", source: .softwareSelfTest,
                     epoch: 1_700_000_003, uptime: 103)
        value.append(channel: "media", phase: "callback", code: "volume", source: .observedInput,
                     epoch: 1_700_000_004, uptime: 104)
        value.append(channel: "webkit", phase: "keydown", code: "Escape", source: .observedInput,
                     epoch: 1_700_000_005, uptime: 105, details: ["timeBasis": "callbackArrival"])
        value.append(channel: "webkit", phase: "popstate", code: "popstate", source: .context,
                     epoch: 1_700_000_006, uptime: 106, details: ["isTrusted": "true"])
        value.append(channel: "responder", phase: "began", code: "Escape", source: .observedInput,
                     epoch: 1_700_000_007, uptime: 107, dispatchID: "test")
        value.append(channel: "windowDispatch", phase: "began", code: "Escape", source: .observedInput,
                     epoch: 1_700_000_007, uptime: 107, dispatchID: "test")
        XCTAssertEqual(value.liveEvents.map(\.liveKind), [.indirect, .navigation, .input])
        XCTAssertEqual(value.liveEvents.filter(\.liveFeedbackEligible).count, 1)
        XCTAssertEqual(value.lastLiveMarker?.code, "physicalBack")
        XCTAssertEqual(value.backCandidateWindowCount, 0)
    }
    func testConfirmationRequiresThreeCompleteWindows() {
        var value = report(); XCTAssertTrue(begin(&value)); XCTAssertFalse(value.confirm(true))
        value.advance(uptime: 105, foregroundReady: true, schedulerContinuous: true)
        XCTAssertEqual(value.groups[0].windows.filter(\.valid).count, 1)
        XCTAssertFalse(value.confirm(true))
        value.advance(uptime: 114, foregroundReady: true, schedulerContinuous: true)
        XCTAssertTrue(value.groups[0].canConfirm); XCTAssertTrue(value.confirm(true))
        XCTAssertEqual(value.groups[0].status, "confirmed"); XCTAssertTrue(value.groups[0].valid)
        XCTAssertFalse(value.confirm(true))
    }
    func testFocusLossAndSchedulerStallCannotBecomeSuccessfulGroups() {
        for lostFocus in [true, false] {
            var value = report(); XCTAssertTrue(begin(&value))
            value.advance(uptime: 114, foregroundReady: !lostFocus, schedulerContinuous: lostFocus)
            XCTAssertEqual(value.groups[0].status, "interrupted")
            XCTAssertFalse(value.confirm(true)); XCTAssertTrue(value.groups[0].windows.allSatisfy { !$0.valid })
        }
    }
    func testExternalScheduleRemainsPlannedEvenAfterConfirmation() {
        var value = report(); XCTAssertTrue(begin(&value, scope: .externalTimeline))
        XCTAssertEqual(value.groups[0].windows.map(\.startUptime), [120, 130, 140])
        value.advance(uptime: 145, foregroundReady: false, schedulerContinuous: false)
        XCTAssertTrue(value.confirm(true))
        XCTAssertTrue(value.groups[0].windows.allSatisfy { $0.captureState == "externalPlanned" })
        XCTAssertEqual(value.events.count, 0) // confirmation never synthesizes input
    }
    func testLateCallbacksKeepOriginalGroupAndAttempt() {
        var value = report(); XCTAssertTrue(begin(&value))
        let original = value.groups[0].id
        value.advance(uptime: 114, foregroundReady: true, schedulerContinuous: true); XCTAssertTrue(value.confirm(true))
        XCTAssertTrue(begin(&value, uptime: 120))
        value.append(channel: "webkit", phase: "keydown", code: "Escape", source: .synthetic,
                     epoch: value.clockAnchor.epoch(at: 112), uptime: 112, details: ["isTrusted": "false"])
        XCTAssertEqual(value.events[0].groupID, original); XCTAssertEqual(value.events[0].attempt, 3)
    }
    func testWindowEndIsExclusiveAndReleaseDoesNotLeakIntoAttempt() {
        var value = report(); XCTAssertTrue(begin(&value))
        value.append(channel: "responder", phase: "ended", code: "Escape", source: .synthetic,
                     epoch: value.clockAnchor.epoch(at: 105), uptime: 105)
        XCTAssertNil(value.events[0].attempt)
    }
    func testEventBudgetCountsAndKeepsLatestSamples() {
        var value = report()
        for _ in 0..<5000 {
            value.append(channel: "context", phase: "test", code: "synthetic", source: .synthetic,
                         epoch: value.clockAnchor.epoch(at: 100), uptime: 100)
        }
        XCTAssertEqual(value.events.count, 4096); XCTAssertEqual(value.totalEvents, 5000)
        XCTAssertEqual(value.droppedEvents, 904); XCTAssertEqual(value.events.first?.id, 905)
    }
    func testTruncatedDuplicateDetailKeysCannotTrap() {
        var value = report(); let prefix = String(repeating: "x", count: 48)
        value.append(channel: "context", phase: "test", code: "synthetic", source: .synthetic,
                     epoch: 1_700_000_000, uptime: 100, details: [prefix + "a": "first", prefix + "b": "second"])
        XCTAssertEqual(value.events[0].details.count, 1)
        XCTAssertEqual(value.events[0].details[prefix], "first")
    }
    func testMetadataBudgetsAndClosure() {
        var value = report()
        for _ in 0..<300 {
            value.cover(from: .init(epochSeconds: 1_700_000_000, uptime: 100), to: .init(epochSeconds: 1_700_000_001, uptime: 101), active: false, reason: "synthetic")
            value.projection(state: "unknown", source: "manual", at: .init(epochSeconds: 1_700_000_000, uptime: 100))
        }
        XCTAssertEqual(value.coverage.count, 256); XCTAssertEqual(value.droppedCoverage, 44)
        XCTAssertEqual(value.projectionMarkers.count, 128); XCTAssertEqual(value.droppedMarkers, 172)
        value.close(); let count = value.totalEvents
        value.append(channel: "context", phase: "late", code: "synthetic", source: .synthetic, epoch: 1_700_000_002, uptime: 102)
        XCTAssertEqual(value.totalEvents, count)
    }
    func testRecoveryDoesNotInventCompletedTrials() {
        var value = report(); XCTAssertTrue(begin(&value)); value.recover()
        XCTAssertEqual(value.status, "recoveredInterrupted"); XCTAssertEqual(value.groups[0].reason, "processRestart")
        XCTAssertFalse(value.groups[0].valid); XCTAssertFalse(value.confirm(true))
    }
    func testFiniteClockValidationAndWallClockJump() {
        let clock = report().clockAnchor
        XCTAssertTrue(clock.consistent(epoch: 1_700_000_010, uptime: 110))
        XCTAssertFalse(clock.consistent(epoch: 1_700_000_014, uptime: 110))
        XCTAssertFalse(clock.consistent(epoch: .nan, uptime: 110))
        var value = report(); XCTAssertFalse(begin(&value, uptime: .infinity))
        value.append(channel: "context", phase: "test", code: "nan", source: .synthetic,
                     epoch: 1_700_000_000, uptime: 100, nativeTimestamp: .nan)
        XCTAssertTrue(value.events.isEmpty)
    }
    func testCodableRoundTripPreservesEvidenceSources() throws {
        var value = report(); XCTAssertTrue(begin(&value, pattern: .double))
        for source in [ReturnLabSource.context, .manual, .softwareSelfTest, .synthetic, .observedInput] {
            value.append(channel: "fixture", phase: "test", code: "synthetic-fixture", source: source,
                         epoch: 1_700_000_003, uptime: 103, nativeTimestamp: 103)
        }
        let bytes = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(ReturnLabReport.self, from: bytes), value)
        XCTAssertEqual(value.groups[0].pressPattern, .double)
    }
    func testGroupsAreBoundedWithoutReplacingPreviousEvidence() {
        var value = report()
        for i in 0..<48 {
            let time = 100 + Double(i) * 20
            XCTAssertTrue(begin(&value, uptime: time))
            value.advance(uptime: time + 14, foregroundReady: true, schedulerContinuous: true)
            XCTAssertTrue(value.confirm(true))
        }
        XCTAssertFalse(begin(&value, uptime: 1100)); XCTAssertEqual(value.groups.count, 48)
    }
}
