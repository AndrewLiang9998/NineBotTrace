import XCTest
final class GuidedFlowTests:XCTestCase {
    // Real UIKit/WKWebView integration gates. These require an Apple Simulator;
    // they never represent a successful physical vehicle key capture.
    private func returnLab(_ app: XCUIApplication) {
        if !app.buttons["returnLab.open"].exists {
            studioTab("studio.tab.capture", label: "采集", in: app)
            openTools(app)
            expandTools("tools.capture", revealing: "studio.returnLab", in: app)
            let entry = app.buttons["studio.returnLab"]
            visible(entry, in: app); enabled(entry); entry.tap()
        }
        let open = app.buttons["returnLab.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 8)); visible(open, in: app); open.tap()
        XCTAssertTrue(app.staticTexts["returnLab.status"].waitForExistence(timeout: 8))
    }
    private func openTimedGuide(_ app: XCUIApplication, manual: Bool = false) {
        let details = app.buttons["returnLab.liveDetails"]
        visible(details, in: app); details.tap()
        let advanced = app.buttons["returnLab.advanced"]
        visible(advanced, in: app); enabled(advanced); advanced.tap()
        if manual { visible(advanced, in: app); enabled(advanced); advanced.tap() }
    }
    func testReturnLabFreeCaptureDefaultAndDashboardMarkers() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        returnLab(app)
        let summary = app.staticTexts["returnLab.liveSummary"]
        visible(summary, in: app)
        XCTAssertTrue(summary.label.contains("直接输入回调：0"))
        XCTAssertFalse(app.buttons["returnLab.start"].exists)
        XCTAssertTrue(app.staticTexts["returnLab.liveState"].exists)
        XCTAssertTrue(app.staticTexts["returnLab.liveCoverage"].exists)
        // The real UI must keep the observation area visible across timer refreshes.
        let focusSurface = app.descendants(matching: .any)["returnLab.focusSurface"].firstMatch
        visible(focusSurface, in: app)
        focusSurface.tap()
        let ready = app.staticTexts.containing(NSPredicate(format: "label == %@", "输入观察已就绪")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 5))
        let lost = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !ready.exists }, object: nil)
        lost.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [lost], timeout: 2), .completed, "Live refresh lost the input responder")
        XCTAssertFalse(app.buttons["returnLab.export"].exists && app.buttons["returnLab.export"].isHittable)
        let details = app.buttons["returnLab.liveDetails"]; visible(details, in: app); details.tap()
        let mode = app.buttons["returnLab.liveDashboardMode"]; visible(mode, in: app); enabled(mode); mode.tap()
        let music = app.buttons["音乐页"]; XCTAssertTrue(music.waitForExistence(timeout: 5)); music.tap()
        XCTAssertTrue(mode.label.contains("音乐页"))
        let back = app.buttons["returnLab.liveBack"]; visible(back, in: app); enabled(back); back.tap()
        let reaction = app.buttons["returnLab.liveDashboardReaction"]; visible(reaction, in: app); enabled(reaction); reaction.tap()
        let home = app.buttons["回到原车主页"]; XCTAssertTrue(home.waitForExistence(timeout: 5)); home.tap()
        XCTAssertTrue(reaction.label.contains("回到原车主页"))
        XCTAssertTrue(summary.label.contains("直接输入回调：0"), "Manual markers must not create physical input callbacks")
        let stop = app.buttons["returnLab.liveFinish"]; visible(stop, in: app); enabled(stop); stop.tap()
        let stopped = NSPredicate(format: "label CONTAINS %@", "已停止 · 已保存")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: stopped, object: summary)], timeout: 12), .completed)
        let export = app.buttons["returnLab.export"]; visible(export, in: app); enabled(export)
        let close = app.buttons["returnLab.close"]; visible(close, in: app); close.tap()
    }
    func testR5FiveLiveJourneysPreserveZeroAndNextAction() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        for _ in 0..<5 {
            returnLab(app)
            let next = app.staticTexts["returnLab.liveNext"]
            visible(next, in: app)
            let known = app.buttons["returnLab.liveKnown"]; visible(known, in: app); enabled(known); known.tap()
            XCTAssertTrue(next.label.contains("确认键") || next.label.contains("焦点"))
            let back = app.buttons["returnLab.liveBack"]; visible(back, in: app); enabled(back); back.tap()
            let reaction = app.buttons["returnLab.liveDashboardReaction"]; visible(reaction, in: app); enabled(reaction)
            reaction.tap(); app.buttons["未看到变化"].tap()
            let summary = app.staticTexts["returnLab.liveSummary"]
            XCTAssertTrue(summary.label.contains("直接输入回调：0"))
            let stop = app.buttons["returnLab.liveFinish"]; visible(stop, in: app); enabled(stop); stop.tap()
            let saved = NSPredicate(format: "label CONTAINS %@", "已停止 · 已保存")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: saved, object: summary)], timeout: 12), .completed)
            let export = app.buttons["returnLab.export"]; visible(export, in: app); enabled(export)
            let close = app.buttons["returnLab.close"]; visible(close, in: app); enabled(close); close.tap()
        }
    }
    func testR6ExportPersistsAcrossNavigationAndRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]
        app.launch(); returnLab(app)
        let stop = app.buttons["returnLab.liveFinish"]
        visible(stop, in: app); enabled(stop); stop.tap()
        let summary = app.staticTexts["returnLab.liveSummary"]
        let stopped = NSPredicate(format: "label CONTAINS %@", "已停止 · 已保存")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: stopped, object: summary)], timeout: 12), .completed)
        let close = app.buttons["returnLab.close"]
        visible(close, in: app); enabled(close); close.tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons["工具与设置"].tap()
        app.buttons["advanced.close"].tap()
        studioTab("studio.tab.records", label: "记录", in: app)
        let select = app.buttons["studio.records.selectAll"]
        visible(select, in: app); enabled(select); select.tap()
        app.buttons["选中全部可导出记录"].tap()
        let export = app.buttons["studio.records.export"]
        visible(export, in: app); enabled(export); export.tap()
        let ready = app.buttons["studio.records.primarySave"]
        XCTAssertTrue(ready.waitForExistence(timeout: 60), app.debugDescription)
        enabled(ready, timeout: 30)
        XCTAssertFalse(select.isEnabled, "A prepared package must not silently change with the selection")
        studioTab("studio.tab.capture", label: "采集", in: app)
        studioTab("studio.tab.records", label: "记录", in: app)
        XCTAssertTrue(ready.waitForExistence(timeout: 15))
        app.terminate(); app.launch()
        studioTab("studio.tab.records", label: "记录", in: app)
        XCTAssertTrue(ready.waitForExistence(timeout: 15))
        let clear = app.buttons["studio.records.clearExport"]
        visible(clear, in: app); clear.tap()
        app.buttons["清除导出副本"].tap()
        XCTAssertTrue(select.waitForExistence(timeout: 10)); enabled(select)
        XCTAssertFalse(app.descendants(matching: .any)["studio.records.empty"].firstMatch.exists, "Clearing export must not delete originals")
    }
    func testReturnLabSimpleDefaultAndCancel() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        returnLab(app)
        openTimedGuide(app)
        XCTAssertFalse(app.segmentedControls["returnLab.surface"].exists)
        let start=app.buttons["returnLab.start"]; visible(start,in:app); XCTAssertFalse(start.isEnabled)
        let dashboard=app.buttons["returnLab.dashboard"]; visible(dashboard,in:app); dashboard.tap()
        app.buttons["未投屏 · 音乐页"].tap()
        visible(start,in:app); enabled(start); start.tap()
        XCTAssertTrue(app.staticTexts["returnLab.stepTitle"].label.contains("确认键对照"))
        XCTAssertFalse(app.buttons["returnLab.confirm"].exists && app.buttons["returnLab.confirm"].isEnabled)
        let cancel=app.buttons["returnLab.cancel"]; visible(cancel,in:app); cancel.tap()
        visible(start,in:app); enabled(start)
        let close=app.buttons["returnLab.close"]; visible(close,in:app); close.tap()
    }
    // Apple-only gate: a completed group must survive a transient App switch.
    func testReturnLabCompletedGroupSurvivesTemporaryBackground() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        returnLab(app)
        openTimedGuide(app)
        let dashboard = app.buttons["returnLab.dashboard"]; visible(dashboard,in:app); dashboard.tap()
        app.buttons["未投屏 · 音乐页"].tap()
        let start = app.buttons["returnLab.start"]; visible(start,in:app); enabled(start); start.tap()
        let confirm = app.buttons["returnLab.confirm"]; enabled(confirm,timeout:45)
        XCUIDevice.shared.press(.home)
        app.activate()
        enabled(confirm,timeout:15); visible(confirm,in:app); confirm.tap()
        XCTAssertTrue(app.staticTexts["returnLab.stepTitle"].label.contains("返回键短按"))
        let close=app.buttons["returnLab.close"]; visible(close,in:app); close.tap()
    }
    func testReturnLabWindowClosesAndCanReopen() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        returnLab(app)
        for _ in 0..<3 {
            let close = app.buttons["returnLab.close"]; visible(close, in: app); close.tap()
            let open = app.buttons["returnLab.open"]; XCTAssertTrue(open.waitForExistence(timeout: 10))
            visible(open, in: app); open.tap()
            XCTAssertTrue(app.staticTexts["returnLab.status"].waitForExistence(timeout: 8))
        }
        app.buttons["returnLab.close"].tap()
    }
    func testReturnLabWebSelfTestRequiresResetAndIsLabeled() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        returnLab(app)
        openTimedGuide(app, manual: true)
        let surface = app.segmentedControls["returnLab.surface"]; visible(surface, in: app)
        surface.buttons["WebKit 返回"].tap()
        let selfTest = app.buttons["returnLab.webSelfTest"]; visible(selfTest, in: app); enabled(selfTest, timeout: 12); selfTest.tap()
        XCTAssertFalse(selfTest.isEnabled)
        let events = app.staticTexts["returnLab.events"]; visible(events, in: app)
        XCTAssertTrue(events.label.contains("softwareSelfTest"), app.debugDescription)
        visible(surface, in: app); surface.buttons["UIKit 分发"].tap()
        let start = app.buttons["returnLab.start"]; visible(start, in: app); enabled(start); start.tap()
        let cancel = app.buttons["returnLab.cancel"]; visible(cancel, in: app); enabled(cancel); cancel.tap()
        visible(surface, in: app); surface.buttons["WebKit 返回"].tap()
        visible(selfTest, in: app); enabled(selfTest, timeout: 12)
        let close = app.buttons["returnLab.close"]; visible(close, in: app); close.tap()
    }
    func testReturnLabExternalScheduleCannotBeConfirmedEarly() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        returnLab(app)
        openTimedGuide(app)
        let dashboard = app.buttons["returnLab.dashboard"]; visible(dashboard,in:app); dashboard.tap()
        app.buttons["九号导航已出画"].tap()
        let scope = app.segmentedControls["returnLab.scope"]; visible(scope, in: app); scope.buttons["需切到九号出行"].tap()
        let start = app.buttons["returnLab.start"]; visible(start, in: app); enabled(start); start.tap()
        let confirm = app.buttons["returnLab.confirm"]; XCTAssertFalse(confirm.exists && confirm.isEnabled)
        XCTAssertTrue(app.staticTexts["returnLab.guide"].label.contains("不代表已收到按键"))
        let cancel = app.buttons["returnLab.cancel"]; visible(cancel, in: app); cancel.tap()
        XCTAssertTrue(app.buttons["returnLab.export"].isEnabled)
        let close = app.buttons["returnLab.close"]; visible(close, in: app); close.tap()
    }
    override func setUpWithError()throws {continueAfterFailure=false}
    private func visible(_ element:XCUIElement,in app:XCUIApplication) {
        if element.exists && element.isHittable{return}
        for _ in 0..<6 {app.swipeUp();if element.exists && element.isHittable{return}}
        for _ in 0..<6 {app.swipeDown();if element.exists && element.isHittable{return}}
        XCTAssertTrue(element.exists && element.isHittable,"Missing or not tappable \(element)\n\(app.debugDescription)")
    }
    private func enabled(_ e:XCUIElement,timeout:Double=18) {
        let p=NSPredicate {object,_ in
            guard let element=object as? XCUIElement else{return false}
            return element.exists && element.isEnabled
        }
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:p,object:e)],timeout:timeout),.completed,"Not enabled: \(e.debugDescription)")
    }
    private func openTools(_ app: XCUIApplication) {
        let tools=app.buttons["home.tools"];XCTAssertTrue(tools.waitForExistence(timeout:8));visible(tools,in:app);enabled(tools);tools.tap()
    }
    private func expandTools(_ group: String, revealing id: String, in app: XCUIApplication) {
        if !app.buttons[id].exists {
            let disclosure = app.descendants(matching: .any)[group].firstMatch
            visible(disclosure, in: app); disclosure.tap()
        }
        if !app.buttons[id].exists && app.buttons["tools.manualExperiments"].exists { app.buttons["tools.manualExperiments"].tap() }
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 8), app.debugDescription)
    }
    @discardableResult private func studioTab(_ identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let identified = app.tabBars.buttons[identifier].firstMatch
        let tab = identified.exists ? identified : app.tabBars.buttons[label].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        visible(tab, in: app); tab.tap()
        return tab
    }
    private func openStudioCard(_ identifier: String, in app: XCUIApplication) {
        studioTab("studio.tab.capture", label: "采集", in: app)
        openTools(app)
        expandTools("tools.capture", revealing: identifier, in: app)
        let card = app.buttons[identifier].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        visible(card, in: app); enabled(card); card.tap()
    }
    private func openWizard(_ app: XCUIApplication) {
        openStudioCard("studio.fullCapture", in: app)
        let states = [app.buttons["wizard.begin"], app.buttons["wizard.end"], app.buttons["wizard.primaryExport"]]
        let predicate = NSPredicate { _, _ in states.contains(where: { $0.exists }) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app)], timeout: 15), .completed)
    }
    private func openLegacyTools(_ app: XCUIApplication) {
        openTools(app)
        expandTools("tools.history", revealing: "home.legacyTools", in: app)
        let legacy=app.descendants(matching:.any)["home.legacyTools"].firstMatch
        visible(legacy,in:app); legacy.tap()
    }
    private func begin(_ id:String)->XCUIApplication {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openLegacyTools(app)
        let entry=app.descendants(matching:.any)[id].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let ready=app.buttons["guided.ready"];visible(ready,in:app)
        let start=app.buttons["guided.start"];visible(start,in:app)
        XCTAssertFalse(start.isEnabled,"Preparation confirmation must not be bypassed")
        visible(ready,in:app);ready.tap()
        XCTAssertEqual(ready.value as? String,"confirmed",app.debugDescription)
        visible(start,in:app);enabled(start);start.tap()
        return app
    }
    func testB96SpeedFirstHomeAndContextualHelp() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]
        app.launch()
        let speed = app.buttons["studio.home.speedBenchmark"]
        let keys = app.buttons["studio.home.keys"]
        visible(speed, in: app); enabled(speed)
        visible(keys, in: app); enabled(keys)
        XCTAssertLessThan(speed.frame.minY, keys.frame.minY)
        XCTAssertFalse(app.buttons["speed.next"].exists)
        XCTAssertFalse(app.switches["studio.home.autoConnectSpeed"].exists)
        XCTAssertTrue(app.buttons["studio.home.vehicleBLE"].exists)
        openTools(app)
        let settings = app.descendants(matching: .any)["tools.settings"].firstMatch
        visible(settings, in: app); settings.tap()
        XCTAssertTrue(app.switches["studio.home.autoConnectSpeed"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["工具与设置"].tap()
        app.buttons["advanced.close"].tap()
        let help = app.buttons["studio.home.help"]
        visible(help, in: app); help.tap()
        XCTAssertTrue(app.navigationBars["操作指南"].waitForExistence(timeout: 5))
        let speedGuide = app.descendants(matching: .any)["guide.speed"].firstMatch
        visible(speedGuide, in: app); speedGuide.tap()
        XCTAssertTrue(app.staticTexts["停车测试"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["speed.next"].exists)
    }

    func testB82HomeOneTapAndPartialExport() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        let entry = app.buttons["studio.home.keys"]; visible(entry, in: app); entry.tap()
        // UI test mode intentionally cannot claim vehicle/media availability.
        let partial = app.buttons["wizard.auto.partial"]
        enabled(partial, timeout: 20); visible(partial, in: app)
        partial.tap()
        let save = app.buttons["wizard.auto.save"]; enabled(save, timeout: 60)
        let share = app.buttons["wizard.auto.share"]; visible(share, in: app); enabled(share)
    }

    func testR11HomeGuideIsOptionalAndDoesNotStartCapture() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        let start = app.buttons["studio.home.keys"]; visible(start, in: app); enabled(start)
        let help = app.buttons["studio.home.help"]; visible(help, in: app); help.tap()
        XCTAssertTrue(app.navigationBars["操作指南"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["returnLab.status"].exists)
        XCTAssertFalse(app.buttons["wizard.end"].exists)
        let topic = app.descendants(matching: .any)["guide.handlebar"].firstMatch
        visible(topic, in: app); topic.tap()
        XCTAssertTrue(app.staticTexts["开始车把采集"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["returnLab.status"].exists)
    }
    func testR11RecordsExplainNextActionBeforeAnyEvidence() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        studioTab("studio.tab.records", label: "记录", in: app)
        let empty = app.descendants(matching: .any)["studio.records.empty"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        let next = app.staticTexts["guide.records.next"]
        visible(next, in: app); XCTAssertTrue(next.label.contains("导入文件"))
        XCTAssertFalse(app.buttons["studio.records.export"].isEnabled)
        let logs = app.buttons["studio.records.logHelp"]; visible(logs, in: app); logs.tap()
        XCTAssertTrue(app.navigationBars["系统日志"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["studio.logs.import"].exists)
        XCTAssertFalse(app.staticTexts["returnLab.status"].exists)
    }
    func testB72HomeAndToolsStaySeparated() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        visible(app.buttons["studio.home.keys"], in: app)
        for id in ["studio.fullCapture", "studio.buttons", "studio.returnLab", "studio.bluetooth", "studio.projection", "studio.logs"] {
            XCTAssertFalse(app.buttons[id].exists, "Home should not duplicate advanced routes")
        }
        XCTAssertFalse(app.buttons["wizard.begin"].exists)
        XCTAssertFalse(app.staticTexts["returnLab.status"].exists)
        openTools(app)
        XCTAssertTrue(app.navigationBars["工具与设置"].waitForExistence(timeout:5))
        expandTools("tools.capture", revealing: "studio.fullCapture", in: app)
        for id in ["studio.fullCapture", "studio.buttons", "studio.bluetooth"] { visible(app.buttons[id], in: app) }
        app.navigationBars.buttons["专项采集"].tap()
        visible(app.buttons["studio.projection"], in: app)
        XCTAssertFalse(app.descendants(matching:.any)["home.capture"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching:.any)["home.buttons"].firstMatch.exists)
        app.navigationBars.buttons["工具与设置"].tap()
        expandTools("tools.history", revealing: "home.legacyTools", in: app)
        let legacy=app.descendants(matching:.any)["home.legacyTools"].firstMatch
        visible(legacy,in:app); legacy.tap()
        XCTAssertTrue(app.descendants(matching:.any)["home.capture"].firstMatch.waitForExistence(timeout:5))
    }
    func testB72ModuleNavigationDoesNotAutomaticallyStartCapture() {
        let modules = [("studio.fullCapture", "wizard.begin"), ("studio.buttons", "wizard.begin"),
                       ("studio.bluetooth", "survey.bluetooth.start"), ("studio.projection", "survey.projection.start")]
        for (module, action) in modules {
            let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
            openStudioCard(module, in: app)
            if module == "studio.bluetooth" {
                let survey=app.buttons["studio.bluetooth.survey"]
                XCTAssertTrue(survey.waitForExistence(timeout:8));visible(survey,in:app);survey.tap()
            }
            let begin=app.buttons[action];XCTAssertTrue(begin.waitForExistence(timeout:10),module)
            visible(begin,in:app)
            XCTAssertFalse(app.buttons["wizard.end"].exists, module)
            XCTAssertFalse(app.staticTexts["returnLab.status"].exists, module)
            for id in ["survey.bluetooth.stop", "survey.projection.stop"] {
                XCTAssertFalse(app.buttons[id].exists && app.buttons[id].isEnabled, module)
            }
            app.terminate()
        }
    }
    func testB72RecordsEmptyStateAndTabNavigation() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        studioTab("studio.tab.records", label:"记录", in:app)
        let empty=app.descendants(matching:.any)["studio.records.empty"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout:10), app.debugDescription)
        XCTAssertTrue(app.buttons["studio.records.import"].exists)
        XCTAssertFalse(app.buttons["wizard.end"].exists)
        XCTAssertFalse(app.tabBars.buttons["操作指南"].exists)
        studioTab("studio.tab.capture", label:"采集", in:app)
        XCTAssertTrue(app.buttons["studio.home.keys"].waitForExistence(timeout:5))
        openTools(app)
        let help = app.buttons["guide.directory"]; visible(help, in: app); help.tap()
        XCTAssertTrue(app.navigationBars["操作指南"].waitForExistence(timeout:5))
        app.navigationBars.buttons["工具与设置"].tap()
        app.buttons["advanced.close"].tap()
        studioTab("studio.tab.records", label:"记录", in:app)
        XCTAssertTrue(empty.waitForExistence(timeout:5))
    }
    func testAdvancedDiagnosticsVisibleAndInactiveByDefault() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openTools(app)
        expandTools("tools.analysis", revealing: "home.pklgFilter", in: app)
        let filter=app.descendants(matching:.any)["home.pklgFilter"].firstMatch
        visible(filter,in:app);filter.tap()
        let choose=app.buttons["pklg.choose"]
        XCTAssertTrue(choose.waitForExistence(timeout:5));XCTAssertTrue(choose.isEnabled)
        let back=app.navigationBars.buttons["日志与网络"].firstMatch
        if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
        expandTools("tools.analysis", revealing: "home.lanProbe", in: app)
        let lan=app.descendants(matching:.any)["home.lanProbe"].firstMatch
        visible(lan,in:app);lan.tap()
        XCTAssertTrue(app.staticTexts["lan.status"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["lan.before"].isEnabled)
        XCTAssertFalse(app.buttons["lan.after"].exists)
    }
    func testWizardResumeAndNoLogReport() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openWizard(app)
        XCTAssertFalse(app.buttons["home.wizard"].exists,"No intermediate collection menu")
        let start=app.buttons["wizard.begin"];visible(start,in:app)
        XCTAssertTrue(start.label.contains("已停车")); enabled(start); start.tap()
        let end=app.buttons["wizard.end"];XCTAssertTrue(end.waitForExistence(timeout:10))
        XCTAssertTrue(app.staticTexts["wizard.operationStatus"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["wizard.operationStatus"].label.contains("模拟"))
        XCTAssertFalse(app.buttons["home.tools"].isEnabled)
        XCTAssertFalse(app.buttons["wizard.missing"].exists,"Outcome choices stay off the main page")
        app.terminate();app.launch();openWizard(app)
        XCTAssertTrue(end.waitForExistence(timeout:15));end.tap()
        let failed=app.buttons["wizard.missing"];XCTAssertTrue(failed.waitForExistence(timeout:5));failed.tap()
        let status=app.staticTexts["wizard.logStatus"];XCTAssertTrue(status.waitForExistence(timeout:10))
        XCTAssertTrue(status.label.contains("未导入"))
        XCTAssertTrue(app.staticTexts["wizard.outcome"].label.contains("未出画"))
        let primary=app.buttons["wizard.primaryExport"];visible(primary,in:app);XCTAssertTrue(primary.isEnabled)
        XCTAssertFalse(app.buttons["wizard.import"].exists,"Single export action on main page")
        primary.tap()
        let export=app.buttons["wizard.export"];XCTAssertTrue(export.waitForExistence(timeout:5));XCTAssertTrue(export.isEnabled)
        let importAndExport=app.buttons["wizard.import"];XCTAssertTrue(importAndExport.exists)
        XCTAssertTrue(importAndExport.label.contains("导入日志并导出"))
        app.buttons["取消"].tap()
        XCTAssertTrue(primary.waitForExistence(timeout:5));enabled(primary)
        // The file picker destination and real vehicle data remain device acceptance steps.
    }
    // Apple SDK simulator gate: three complete primary-button journeys. This mode
    // creates no radio data, never calls the official app, and does not upload.
    func testThreeUnifiedButtonJourneys() {
        let app=XCUIApplication(); app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        openWizard(app)
        for iteration in 0..<3 {
            let start=app.buttons["wizard.begin"]; visible(start,in:app); enabled(start); start.tap()
            let end=app.buttons["wizard.end"]; XCTAssertTrue(end.waitForExistence(timeout:15))
            let observation = app.staticTexts["wizard.operationStatus"]
            XCTAssertTrue(observation.waitForExistence(timeout:5))
            XCTAssertTrue(observation.label.contains("非实机"))
            let activity = app.staticTexts["wizard.activityStatus"]
            visible(activity, in: app)
            XCTAssertFalse(activity.label.contains("实时活动有效"), "Simulator fixture must not claim a real activity")
            if iteration == 1 { app.terminate(); app.launch(); openWizard(app); XCTAssertTrue(end.waitForExistence(timeout:15)) }
            visible(end,in:app); enabled(end); end.tap()
            let outcome=app.buttons[iteration == 1 ? "wizard.missing" : "wizard.visible"]
            XCTAssertTrue(outcome.waitForExistence(timeout:8)); outcome.tap()
            XCTAssertTrue(app.staticTexts["wizard.logStatus"].waitForExistence(timeout:15))
            XCTAssertTrue(app.staticTexts["wizard.logStatus"].label.contains("未导入"))
            let finalObservation=app.staticTexts["wizard.operationResult"]
            visible(finalObservation,in:app)
            XCTAssertTrue(finalObservation.label.contains("非实机"))
            if iteration == 2 {
                app.terminate(); app.launch(); openWizard(app)
                XCTAssertTrue(app.buttons["wizard.primaryExport"].waitForExistence(timeout:15))
                visible(finalObservation,in:app); XCTAssertTrue(finalObservation.label.contains("非实机"))
            }
            let export=app.buttons["wizard.primaryExport"]; visible(export,in:app); enabled(export); export.tap()
            let cancel=app.buttons["取消"]; XCTAssertTrue(cancel.waitForExistence(timeout:8)); cancel.tap()
            enabled(export); visible(export,in:app); export.tap()
            let reset=app.buttons["wizard.reset"]; XCTAssertTrue(reset.waitForExistence(timeout:8)); reset.tap()
            XCTAssertTrue(start.waitForExistence(timeout:15)); enabled(start)
        }
    }
    func testHandlebarOnlyJourneyDoesNotClaimProjectionFailure() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openWizard(app)
        let settings=app.buttons["其他设置（可选）"];visible(settings,in:app);settings.tap()
        let mode=app.switches["wizard.mediaFocus"];visible(mode,in:app);mode.tap()
        let start=app.buttons["wizard.begin"];visible(start,in:app);enabled(start);start.tap()
        let end=app.buttons["wizard.end"];XCTAssertTrue(end.waitForExistence(timeout:15));visible(end,in:app);enabled(end);end.tap()
        let skipped=app.buttons["wizard.notTested"];XCTAssertTrue(skipped.waitForExistence(timeout:8));skipped.tap()
        let outcome=app.staticTexts["wizard.outcome"];XCTAssertTrue(outcome.waitForExistence(timeout:15));XCTAssertTrue(outcome.label.contains("未测试投屏"))
        XCTAssertTrue(app.buttons["wizard.primaryExport"].waitForExistence(timeout:10))
        app.terminate();app.launch();openWizard(app)
        XCTAssertTrue(outcome.waitForExistence(timeout:15));XCTAssertTrue(outcome.label.contains("未测试投屏"))
    }
    func testHistorySheetHandoffAndCancellation() {
        let app=XCUIApplication(); app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        openWizard(app)
        for _ in 0..<3 {
            let history=app.buttons["home.historyDirect"]
            XCTAssertTrue(history.waitForExistence(timeout:5)); visible(history,in:app); history.tap()
            let bar=app.navigationBars["本机记录"]
            XCTAssertTrue(bar.waitForExistence(timeout:8), app.debugDescription)
            let close=bar.buttons["关闭"]
            XCTAssertTrue(close.waitForExistence(timeout:5)); close.tap()
            enabled(app.buttons["wizard.begin"])
        }
    }
    func testCaptureAuthenticationRecoveryAndLocalExport() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openLegacyTools(app)
        let entry=app.buttons["home.capture"]
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let ready=app.buttons["capture.ready"],begin=app.buttons["capture.begin"]
        visible(begin,in:app);XCTAssertFalse(begin.isEnabled)
        visible(ready,in:app);ready.tap();visible(begin,in:app);begin.tap()
        let connect=app.buttons["capture.connectRequested"]
        XCTAssertTrue(connect.waitForExistence(timeout:15));visible(connect,in:app);connect.tap()
        app.terminate();app.launch()
        openLegacyTools(app)
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let connected=app.buttons["capture.connected"]
        XCTAssertTrue(connected.waitForExistence(timeout:10));visible(connected,in:app);connected.tap()
        let done=app.buttons["capture.completed"];visible(done,in:app);done.tap()
        let count=app.staticTexts["capture.rawCount"];visible(count,in:app)
        XCTAssertTrue(count.label.contains("0"),"No system log has been imported")
        let localOnly=app.staticTexts["capture.localOnly"];visible(localOnly,in:app)
        let more=app.buttons["capture.more"];visible(more,in:app);more.tap()
        XCTAssertEqual(more.value as? String,"expanded")
        let raw=app.buttons["capture.rawUpload"];visible(raw,in:app);XCTAssertTrue(raw.isEnabled,"A timeline-only session can be exported")
        XCTAssertTrue(raw.label.contains("时间线")); XCTAssertFalse(app.buttons["capture.export"].exists)
        XCTAssertFalse(app.buttons["capture.upload"].exists, "Public build never offers maintainer upload")
        let summary=app.buttons["capture.publicSummary"];visible(summary,in:app);XCTAssertTrue(summary.isEnabled)
    }
    func testProjectionFlow() {
        let app=begin("home.projection")
        let launch=app.buttons["projection.start"];visible(launch,in:app);enabled(launch);launch.tap()
        let visibleButton=app.buttons["projection.visible"];visible(visibleButton,in:app);enabled(visibleButton);visibleButton.tap()
        let done=app.buttons["guided.finish"];visible(done,in:app);done.tap()
        XCTAssertFalse(app.buttons["guided.send"].exists, "Public build defaults to local export")
        XCTAssertFalse(app.buttons["upload.send"].exists)
    }
    func testButtonRetryConfirmAndInterrupt() {
        let app=begin("home.buttons")
        let start=app.buttons["button.start"];visible(start,in:app);enabled(start);visible(start,in:app);start.tap()
        let pending=app.staticTexts["button.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout:5),app.debugDescription)
        let confirm=app.buttons["button.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout:5),app.debugDescription)
        XCTAssertFalse(confirm.isEnabled,"Cannot confirm until 10s observation ends")
        let retry=app.buttons["button.retry"];visible(retry,in:app);enabled(retry);visible(retry,in:app);retry.tap()
        visible(start,in:app);enabled(start)
        XCTAssertTrue(app.staticTexts["button.count"].label.contains("0/3"))
        visible(start,in:app);start.tap()
        XCTAssertTrue(pending.waitForExistence(timeout:5),app.debugDescription)
        visible(confirm,in:app);enabled(confirm);visible(confirm,in:app);confirm.tap()
        visible(start,in:app);enabled(start)
        XCTAssertTrue(app.staticTexts["button.count"].label.contains("1/3"))
        visible(start,in:app);start.tap()
        XCTAssertTrue(pending.waitForExistence(timeout:5),app.debugDescription)
        let stop=app.buttons["guided.stop"];visible(stop,in:app);stop.tap()
        let stopNow=app.buttons["停止并保存"];XCTAssertTrue(stopNow.waitForExistence(timeout:5),app.debugDescription);stopNow.tap()
        let summary=app.staticTexts["button.summary"];visible(summary,in:app)
        XCTAssertTrue(summary.label.contains("已确认操作 1 次"))
        XCTAssertTrue(summary.label.contains("未完成或重试 2 次"))
    }
}
