import Foundation
import XCTest
@testable import TraceCore

// Demonstrates why per-array limits also need a whole-record byte budget.
// This encodes deliberately unbudgeted, schema-valid metadata, with no real logs.
final class BudgetProbeB49Tests: XCTestCase {
    func testOneDenseArchiveRequiresWholeRecordBudget() throws {
        var protocolEvidence = WizardProtocolEvidence()
        protocolEvidence.acl.complete = 1000
        protocolEvidence.sourceCount = 1; protocolEvidence.channelCount = 1; protocolEvidence.patternCount = 512
        protocolEvidence.hidSamples = (0..<512).map { i in
            .init(recordIndex: i + 3, sourceAlias: 1, channelAlias: 1, patternAlias: i + 1,
                  confirmed: true, payloadBytes: 4, changed: true, relativeSeconds: Double(i)/128,
                  windows: [.init(offsetSeconds: 0, elapsedSeconds: 12 + Double(i)/128, captureState: "listening")])
        }
        protocolEvidence.markChecks = (0..<64).flatMap { mark in
            [0,-28800,28800].map { WizardHIDMarkCheck(markIndex: mark, offsetSeconds: $0) }
        }
        let hid = ClassicHIDSummary(confirmed: 512, candidates: 0)
        XCTAssertTrue(protocolEvidence.consistent(records: 1000, hid: hid))
        let member = ArchiveHIDSummary.Member(records: 1000, hid: hid, protocolEvidence: protocolEvidence)
        let archive = ArchiveHIDSummary(members: Array(repeating: member, count: 8), unreadable: 0)
        let check = WizardLogCheck(structure: .archiveChecked, records: nil, fileBytes: 32000,
            archiveFormat: .tarGzip, archiveMembers: 8, archiveHID: archive)
        XCTAssertTrue(check.isConsistent)
        let observation = WizardObservation(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: true,
            bleWindow: BLEWindowCounter().snapshot(status: .completed, seconds: 8))
        let timeline: [WizardTimelineEvent] = [(0.0,WizardStage.baselineStart),(8,.baselineDone),
            (40,.userMissing),(48,.observationDone)].map { .init(epochSeconds: 1000 + $0.0, elapsedSeconds: $0.0, stage: $0.1) }
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        draft.step = WizardStep.done.rawValue; draft.outcome = .missing
        draft.before = observation; draft.after = observation; draft.timeline = timeline
        draft.localLogs = [.init(filename: "original-00000000-0000-0000-0000-000000000001.tar.gz", bytes: 32000, sha256: String(repeating:"0",count:64))]
        draft.logChecks = [check]
        XCTAssertTrue(draft.isValid(step: .done))
        let raw = WizardSanitizedReport(clockValid: true, omittedEvents: 0, before: observation, after: observation,
            outcome: .missing, timeline: timeline, localLogCount: 1, logEvidence: "retained_unverified", logChecks: [check])
        let compact = try JSONEncoder().encode(draft).count
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let pretty = try encoder.encode(raw).count
        print("B49_BUDGET_PROBE compact_draft=\(compact) pretty_report=\(pretty)")
        XCTAssertGreaterThan(compact, 1_000_000)
        XCTAssertGreaterThan(pretty, 1_000_000)
    }
}
