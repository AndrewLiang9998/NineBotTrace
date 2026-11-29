import XCTest
@testable import TraceCore

final class ProjectionSurveyB72Tests: XCTestCase {
    func testManualObservationCannotBecomeSystemInput() {
        var report = ProjectionSurveyReport(build: "B72", epoch: 1000, uptime: 10)
        XCTAssertFalse(report.append(kind: "manual", source: "system", details: ["state": "visible"], uptime: 11))
        XCTAssertFalse(report.append(kind: "network", source: "manual", details: [:], uptime: 11))
        XCTAssertTrue(report.append(kind: "manual", source: "manual", details: ["state": "visible"], uptime: 12))
        XCTAssertEqual(report.events.first?.epochSeconds, 1002)
        XCTAssertEqual(report.events.first?.source, "manual")
    }
    func testBackgroundGapRemainsSeparateCoverage() {
        var report = ProjectionSurveyReport(build: "B72", epoch: 1000, uptime: 10)
        report.setCoverage(active: true, reason: "foreground", uptime: 10)
        report.setCoverage(active: false, reason: "background", uptime: 20)
        report.setCoverage(active: true, reason: "foreground", uptime: 70)
        report.finish(reason: "user", uptime: 80)
        XCTAssertEqual(report.coverage.map(\.active), [true, false, true])
        XCTAssertEqual(report.coverage[1].endEpoch - report.coverage[1].startEpoch, 50)
        XCTAssertEqual(report.status, "finished")
        XCTAssertFalse(report.append(kind: "network", source: "system", details: [:], uptime: 81))
    }
    func testClockDiscontinuityStopsAndDoesNotFabricateCoverage() {
        var report = ProjectionSurveyReport(build: "B72", epoch: 1000, uptime: 10)
        report.setCoverage(active: true, reason: "foreground", uptime: 10)
        XCTAssertFalse(report.validateClock(epoch: 2000, uptime: 12))
        XCTAssertEqual(report.status, "interrupted")
        XCTAssertEqual(report.clockDiscontinuities, 1)
        XCTAssertEqual(report.endedEpoch, 1002)
    }
    func testRetentionAndInvalidTimestampsAreExplicit() {
        var report = ProjectionSurveyReport(build: "B72", epoch: 1000, uptime: 10)
        XCTAssertFalse(report.append(kind: "audio", source: "system", details: [:], uptime: .nan))
        for i in 0..<2055 { XCTAssertTrue(report.append(kind: "network", source: "system", details: [:], uptime: Double(i + 10))) }
        XCTAssertEqual(report.totalEvents, 2055)
        XCTAssertEqual(report.events.count, 2048)
        XCTAssertEqual(report.droppedEvents, 7)
        XCTAssertEqual(report.events.last?.id, 2055)
    }
    func testDurationLimitAndRoundTrip() throws {
        var report = ProjectionSurveyReport(build: "0.9.44-B72", epoch: 1000, uptime: 10)
        XCTAssertFalse(report.validateClock(epoch: 2800, uptime: 1810))
        XCTAssertEqual(report.endReason, "durationLimit")
        XCTAssertEqual(try JSONDecoder().decode(ProjectionSurveyReport.self, from: JSONEncoder().encode(report)), report)
    }
    func testOlderCoverageCallbackCannotMoveTimelineBackwards() {
        var report = ProjectionSurveyReport(build: "B72", epoch: 1000, uptime: 10)
        report.setCoverage(active: true, reason: "foreground", uptime: 20)
        report.setCoverage(active: false, reason: "background", uptime: 19)
        XCTAssertEqual(report.coverage.count, 1)
        XCTAssertEqual(report.coverage.first?.startEpoch, 1010)
    }
}
