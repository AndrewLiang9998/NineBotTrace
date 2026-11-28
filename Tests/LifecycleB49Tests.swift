import Foundation
import XCTest
@testable import TraceCore

final class LifecycleB49Tests: XCTestCase {
    func testRealModeBaselinePauseLeaveAndBackgroundRemainSaveable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        for reason in [WizardInputPauseReason.notVisible, .background, .inactive] {
            draft.recordInputPause(reason, at: 0, phase: .readyBefore, simulated: false)
            XCTAssertNil(draft.operationEvidence)
            XCTAssertTrue(draft.isValid(step: .readyBefore))
        }
        draft.step = WizardStep.scanningBefore.rawValue
        draft.timeline = [.init(epochSeconds: 1000, elapsedSeconds: 0, stage: .baselineStart)]
        draft.recordInputPause(.baseline, at: 0, phase: .scanningBefore, simulated: false)
        XCTAssertNil(draft.operationEvidence)
        let bounded = try WizardMetadataBudget.compact(draft)
        try WizardDraftStore.writeCheckpoint(bounded.checkpointSnapshot(at: 1), root: root)
        XCTAssertTrue(try WizardDraftStore.read(root.appendingPathComponent("current.json")).isValid(step: .scanningBefore))
        draft.step = WizardStep.readyBefore.rawValue
        draft.timeline.append(.init(epochSeconds: 1001, elapsedSeconds: 1, stage: .interrupted))
        draft.recordInputPause(.notVisible, at: 1, phase: .readyBefore, simulated: false)
        XCTAssertTrue(draft.isValid(step: .readyBefore))
    }
    func testOperationPauseBeginsOnlyAfterBaselineAndNeverInSimulation() throws {
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        draft.step = WizardStep.switchToNinebot.rawValue
        draft.before = .init(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: true,
                             bleWindow: BLEWindowCounter().snapshot(status: .completed, seconds: 8))
        draft.timeline = [.init(epochSeconds: 1000, elapsedSeconds: 0, stage: .baselineStart),
                          .init(epochSeconds: 1008, elapsedSeconds: 8, stage: .baselineDone)]
        draft.recordInputPause(.inactive, at: 8, phase: .switchToNinebot, simulated: false)
        XCTAssertTrue(draft.isValid(step: .switchToNinebot))
        XCTAssertEqual(draft.operationEvidence?.inputCapture?.intervals.first?.reason, .inactive)
        var simulated = WizardDraft(startedWall: 1000, startedUptime: 100)
        simulated.recordInputPause(.inactive, at: 8, phase: .switchToNinebot, simulated: true)
        XCTAssertNil(simulated.operationEvidence)
    }
}
