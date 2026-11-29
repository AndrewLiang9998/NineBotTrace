import Foundation
import XCTest
@testable import TraceCore

final class ReturnLabB69GuideTests: XCTestCase {
    private func report() -> ReturnLabReport {
        .init(build: "SYNTHETIC-TEST", createdEpoch: 1000, clockAnchor: .init(epochSeconds: 1000, uptime: 100))
    }
    private func begin(_ r: inout ReturnLabReport, step: ReturnLabGuideStep, scope: ReturnLabScope, at t: Double) -> Bool {
        r.begin(key: step.key, mode: "music", surface: step.surface, priority: false, scope: scope,
                pattern: step.pattern, projection: "visible", media: false,
                epoch: r.clockAnchor.epoch(at: t), uptime: t, guided: true)
    }
    func testPlanSequenceAndIndependentConfirmation() {
        var plan = ReturnLabGuidePlan(scope: .foregroundWindow), r = report()
        XCTAssertEqual(plan.steps.map(\.key), [.enter,.escape,.escape,.escape,.enter,.enter,.escape,.enter])
        XCTAssertEqual(plan.steps.map(\.surface), [.uikit,.uikit,.uikit,.uikit,.uikit,.webkit,.webkit,.webkit])
        XCTAssertEqual(Array(plan.steps[1...3]).map(\.pattern), [.short,.hold,.double])
        for i in 0..<8 {
            let t = 100 + Double(i)*50
            guard let s = plan.current else { XCTFail("missing step"); return }
            XCTAssertTrue(begin(&r, step:s, scope:plan.scope, at:t))
            let group = r.groups.last!
            XCTAssertTrue(plan.bind(group)); XCTAssertFalse(plan.skip()); XCTAssertFalse(plan.accept(group))
            r.advance(uptime: group.windows.last!.endUptime, foregroundReady:true, schedulerContinuous:true)
            XCTAssertTrue(r.confirm(true)); XCTAssertTrue(plan.accept(r.groups.last!)); XCTAssertEqual(plan.completed,i+1)
        }
        XCTAssertTrue(plan.done); XCTAssertFalse(plan.skip())
    }
    func testCancelledRetryAndExplicitSkip() {
        var plan = ReturnLabGuidePlan(scope: .foregroundWindow), r = report()
        XCTAssertTrue(begin(&r, step:plan.current!, scope:plan.scope, at:100)); XCTAssertTrue(plan.bind(r.groups.last!))
        r.interrupt("lostFocus"); plan.abandon(r.groups.last!); XCTAssertEqual(plan.index,0)
        XCTAssertTrue(begin(&r, step:plan.current!, scope:plan.scope, at:140)); XCTAssertTrue(plan.bind(r.groups.last!))
        XCTAssertTrue(r.confirm(false)); plan.abandon(r.groups.last!); XCTAssertEqual(plan.index,0)
        XCTAssertTrue(plan.skip()); XCTAssertEqual(plan.skipped,1); XCTAssertEqual(plan.current?.key,.escape)
    }
    func testExternalPlanCannotClaimForeground() {
        var plan = ReturnLabGuidePlan(scope: .externalTimeline), r = report()
        XCTAssertEqual(plan.steps.count,5); XCTAssertTrue(plan.steps.allSatisfy{$0.surface == .uikit})
        XCTAssertTrue(begin(&r, step:plan.current!, scope:plan.scope, at:100)); XCTAssertTrue(plan.bind(r.groups.last!))
        XCTAssertEqual(r.groups.last!.windows.map(\.startUptime),[120,130,140]); XCTAssertFalse(r.confirm(true))
        r.advance(uptime:145,foregroundReady:false,schedulerContinuous:false); XCTAssertTrue(r.confirm(true)); XCTAssertTrue(plan.accept(r.groups.last!))
        XCTAssertTrue(r.groups.last!.windows.allSatisfy{$0.captureState == "externalPlanned"}); XCTAssertEqual(r.backCandidateWindowCount,0)
    }
    func testMismatchedAndOverlappingGroupRejected() {
        var plan = ReturnLabGuidePlan(scope:.foregroundWindow), r = report()
        XCTAssertTrue(begin(&r,step:plan.current!,scope:plan.scope,at:100)); var bad = r.groups.last!
        bad.windows[1].startUptime = bad.windows[0].startUptime
        XCTAssertFalse(plan.bind(bad)); XCTAssertTrue(plan.bind(r.groups.last!))
        r.advance(uptime:140,foregroundReady:true,schedulerContinuous:true); XCTAssertTrue(r.confirm(true)); bad = r.groups.last!; bad.key = .escape
        XCTAssertFalse(plan.accept(bad)); XCTAssertTrue(plan.accept(r.groups.last!))
    }
    func testSummaryCountsOnlyDistinctEligibleWindows() {
        var r = report(); let step = ReturnLabGuideStep(key:.escape,surface:.webkit,pattern:.short)
        XCTAssertTrue(begin(&r, step:step, scope:.foregroundWindow, at:100))
        r.cover(from: .init(epochSeconds: 1000,uptime:100),to:.init(epochSeconds:1040,uptime:140),active:true,reason:"test")
        let t = r.groups.last!.windows[0].startUptime + 1
        func add(_ code:String, _ channel:String, _ phase:String, _ source:ReturnLabSource, _ d:[String:String] = [:]) {
            r.append(channel:channel,phase:phase,code:code,source:source,epoch:r.clockAnchor.epoch(at:t),uptime:t,details:d)
        }
        add("Escape","unknown","began",.observedInput)
        add("Escape","webkit","keydown",.softwareSelfTest,["isTrusted":"true"])
        add("popstate","webkit","popstate",.observedInput,["isTrusted":"true"])
        add("mouse.button.1","webkit","mousedown",.observedInput,["isTrusted":"true","button":"1"])
        r.advance(uptime:140,foregroundReady:true,schedulerContinuous:true); XCTAssertTrue(r.confirm(true)); XCTAssertEqual(r.backCandidateWindowCount,0)
        add("Escape","windowDispatch","began",.observedInput); add("Escape","responder","began",.observedInput)
        XCTAssertEqual(r.backCandidateWindowCount,1)
    }
    func testTemporaryForegroundLossDoesNotEraseCompletedWindows() {
        let step = ReturnLabGuideStep(key: .escape, surface: .uikit, pattern: .short)
        var r = report()
        XCTAssertTrue(begin(&r, step:step, scope:.foregroundWindow, at:100))
        r.interruptRunningForeground("inactive")
        XCTAssertEqual(r.groups.last?.status, "interrupted")
        XCTAssertFalse(r.confirm(true))
        XCTAssertTrue(begin(&r, step:step, scope:.foregroundWindow, at:140))
        r.advance(uptime:180, foregroundReady:true, schedulerContinuous:true)
        XCTAssertEqual(r.groups.last?.status, "awaitingConfirmation")
        r.interruptRunningForeground("temporaryInactiveAfterWindows")
        XCTAssertTrue(r.confirm(true))
        XCTAssertEqual(r.groups.last?.status, "confirmed")
        XCTAssertTrue(begin(&r, step:step, scope:.externalTimeline, at:190))
        r.interruptRunningForeground("externalInactive")
        XCTAssertEqual(r.groups.last?.status, "running")
        r.close()
        XCTAssertEqual(r.groups.last?.status, "interrupted")
    }
    func testCompleteCoverageRequiredForBackSummary() {
        var r = report()
        let step = ReturnLabGuideStep(key:.escape,surface:.uikit,pattern:.short)
        XCTAssertTrue(begin(&r, step:step, scope:.foregroundWindow, at:100))
        let w = r.groups.last!.windows[0], t = w.startUptime + 1
        func clock(_ u: Double) -> ReturnLabClock { .init(epochSeconds:900+u, uptime:u) }
        r.append(channel:"responder",phase:"began",code:"Escape",source:.observedInput,epoch:900+t,uptime:t)
        r.advance(uptime:140,foregroundReady:true,schedulerContinuous:true); XCTAssertTrue(r.confirm(true))
        r.cover(from:clock(w.startUptime),to:clock(w.endUptime-1),active:true,reason:"partial")
        XCTAssertEqual(r.backCandidateWindowCount,0)
        r.cover(from:clock(w.endUptime-1),to:clock(w.endUptime),active:true,reason:"remaining")
        XCTAssertEqual(r.backCandidateWindowCount,1)
        r.cover(from:clock(w.endUptime-0.5),to:clock(w.endUptime),active:false,reason:"gap")
        XCTAssertEqual(r.backCandidateWindowCount,0)
    }
    func testCloseStillInvalidatesAwaitingConfirmation() {
        var r = report()
        XCTAssertTrue(begin(&r,step:.init(key:.escape,surface:.uikit,pattern:.short),scope:.foregroundWindow,at:100))
        r.advance(uptime:140,foregroundReady:true,schedulerContinuous:true)
        r.close()
        XCTAssertEqual(r.groups.last?.status,"interrupted")
        XCTAssertFalse(r.confirm(true))
    }

}
