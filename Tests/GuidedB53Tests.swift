import Foundation
import XCTest
@testable import TraceCore

final class GuidedB53Tests: XCTestCase {
    func testB81RequiredKeysProgressAndRetest() throws {
        var g = WizardGuidedKeys()
        XCTAssertEqual(g.completedRequiredCount, 0); XCTAssertEqual(g.nextRequiredKey, .up)
        func confirm(_ key: WizardInputKind, at start: Double) {
            XCTAssertTrue(g.start(key, at: start))
            for offset in [1.5, 4.0, 5.0, 7.5, 8.5, 11.0] { XCTAssertTrue(g.tick(at: start + offset)) }
            XCTAssertTrue(g.finish(at: start + 11.5, as: .confirmed))
        }
        confirm(.up, at: 1); XCTAssertEqual(g.completedRequiredCount, 1); XCTAssertEqual(g.nextRequiredKey, .down)
        confirm(.up, at: 15); XCTAssertEqual(g.completedRequiredCount, 1)
        XCTAssertTrue(g.start(.down, at: 30)); XCTAssertTrue(g.finish(at: 31, as: .cancelled)); XCTAssertEqual(g.nextRequiredKey, .down)
        for (i, key) in WizardGuidedKeys.requiredKeys.dropFirst().enumerated() { confirm(key, at: 45 + Double(i * 15)) }
        XCTAssertEqual(g.completedRequiredCount, 6); XCTAssertNil(g.nextRequiredKey)
        XCTAssertTrue(g.consistent)
    }
    func testThreeIndependentWindowsAndHumanConfirmation() throws {
        var guide=WizardGuidedKeys()
        XCTAssertTrue(guide.start(.up,at:10,mediaTest:true))
        XCTAssertFalse(guide.start(.down,at:10.1))
        XCTAssertFalse(guide.finish(at:11,as:.confirmed))
        XCTAssertFalse(guide.tick(at:11.4))
        for (n,start) in [11.5,15.0,18.5].enumerated() {
            XCTAssertTrue(guide.tick(at:start))
            XCTAssertEqual(guide.groups.last?.attempts.count,n+1)
            guide.recordInput(at:start+0.3,phase:.down)
            guide.recordInput(at:start+0.4,phase:.up)
            guide.recordMedia(at:start+0.5,volume:false)
            guide.recordMedia(at:start+0.6,volume:true)
            guide.recordInput(at:start+2.5,phase:.down) // half-open boundary is not counted
            XCTAssertTrue(guide.tick(at:start+2.5))
            XCTAssertTrue(guide.consistent)
        }
        XCTAssertEqual(guide.groups.last?.phase,.awaitingConfirmation)
        XCTAssertTrue(guide.finish(at:21.2,as:.confirmed))
        XCTAssertTrue(guide.consistent)
        let group=try XCTUnwrap(guide.groups.last)
        XCTAssertTrue(group.mediaTestAtStart)
        XCTAssertEqual(group.attempts.map(\.down),[1,1,1]);XCTAssertEqual(group.attempts.map(\.up),[1,1,1])
        XCTAssertEqual(group.attempts.map(\.media),[1,1,1]);XCTAssertEqual(group.attempts.map(\.volume),[1,1,1])
        XCTAssertEqual(try JSONDecoder().decode(WizardGuidedKeys.self,from:JSONEncoder().encode(guide)),guide)
    }
    func testZeroCallbacksAreNotSynthesized() throws {
        var g=WizardGuidedKeys();XCTAssertTrue(g.start(.left,at:1))
        for t in [2.5,5.0,6.0,8.5,9.5,12.0] { XCTAssertTrue(g.tick(at:t)) }
        XCTAssertTrue(g.finish(at:13,as:.confirmed));XCTAssertTrue(g.consistent)
        XCTAssertEqual(g.groups.last?.attempts.map(\.down),[0,0,0]);XCTAssertEqual(g.groups.last?.attempts.map(\.media),[0,0,0])
    }
    func testStallDoesNotCatchUp() throws {
        var g=WizardGuidedKeys();_ = g.start(.up,at:1)
        XCTAssertTrue(g.tick(at:4));XCTAssertEqual(g.groups.last?.phase,.interrupted)
        XCTAssertEqual(g.groups.last?.interruption,.timerDelayed);XCTAssertEqual(g.groups.last?.attempts.count,0)
        XCTAssertFalse(g.tick(at:7));XCTAssertTrue(g.consistent)
        XCTAssertTrue(g.start(.up,at:8));XCTAssertTrue(g.tick(at:9.5));XCTAssertTrue(g.tick(at:13))
        XCTAssertEqual(g.groups.last?.phase,.interrupted);XCTAssertEqual(g.groups.last?.attempts.count,1)
        XCTAssertTrue(g.consistent)
    }
    func testCancelAndCheckpointCloseOnlyObservedPortion() throws {
        var g=WizardGuidedKeys();_ = g.start(.right,at:20);_ = g.tick(at:21.5)
        g.recordInput(at:21.6,phase:.down)
        var snapshot=g;XCTAssertTrue(snapshot.finish(at:22,as:.interrupted,reason:.checkpoint))
        XCTAssertTrue(g.active);XCTAssertFalse(snapshot.active)
        XCTAssertEqual(snapshot.groups.last?.attempts.last?.endSeconds,22)
        XCTAssertTrue(snapshot.consistent);XCTAssertTrue(g.consistent)
        XCTAssertTrue(g.finish(at:22,as:.interrupted,reason:.background))
        g.recordInput(at:22.1,phase:.up);XCTAssertEqual(g.groups.last?.attempts.last?.up,0)
        XCTAssertTrue(g.start(.right,at:24));XCTAssertTrue(g.finish(at:24.2,as:.cancelled));XCTAssertTrue(g.consistent)
    }
    func testLateDeliveryAndGroupBound() throws {
        var g=WizardGuidedKeys();_ = g.start(.up,at:0);_ = g.tick(at:1.5);_ = g.tick(at:4)
        g.recordInput(at:2,phase:.repeated);XCTAssertEqual(g.groups.last?.attempts.first?.repeated,1)
        XCTAssertTrue(g.finish(at:4.1,as:.cancelled))
        for i in 1..<WizardGuidedKeys.groupLimit { let t=Double(i*15);XCTAssertTrue(g.start(.enter,at:t));XCTAssertTrue(g.finish(at:t+0.2,as:.cancelled)) }
        XCTAssertFalse(g.start(.up,at:500));XCTAssertTrue(g.consistent)
        var invalid=g;invalid.groups[1].phase = .confirmed;XCTAssertFalse(invalid.consistent)
    }
}
