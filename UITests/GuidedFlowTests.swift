import XCTest
final class GuidedFlowTests:XCTestCase {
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
        let tools=app.buttons["home.tools"];visible(tools,in:app);enabled(tools);tools.tap()
    }
    private func begin(_ id:String)->XCUIApplication {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openTools(app)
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
    func testAdvancedDiagnosticsVisibleAndInactiveByDefault() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        openTools(app)
        let filter=app.descendants(matching:.any)["home.pklgFilter"].firstMatch
        visible(filter,in:app);filter.tap()
        let choose=app.buttons["pklg.choose"]
        XCTAssertTrue(choose.waitForExistence(timeout:5));XCTAssertTrue(choose.isEnabled)
        let back=app.navigationBars.buttons["记录与工具"].firstMatch
        if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
        let lan=app.descendants(matching:.any)["home.lanProbe"].firstMatch
        visible(lan,in:app);lan.tap()
        XCTAssertTrue(app.staticTexts["lan.status"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["lan.before"].isEnabled)
        XCTAssertFalse(app.buttons["lan.after"].isEnabled)
    }
    func testWizardResumeAndNoLogReport() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString];app.launch()
        XCTAssertFalse(app.buttons["home.wizard"].exists,"No intermediate collection menu")
        let start=app.buttons["wizard.begin"];visible(start,in:app)
        XCTAssertTrue(start.label.contains("已停车")); enabled(start); start.tap()
        let end=app.buttons["wizard.end"];XCTAssertTrue(end.waitForExistence(timeout:10))
        XCTAssertTrue(app.staticTexts["wizard.operationStatus"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["wizard.operationStatus"].label.contains("模拟"))
        XCTAssertFalse(app.buttons["home.tools"].isEnabled)
        XCTAssertFalse(app.buttons["wizard.missing"].exists,"Outcome choices stay off the main page")
        app.terminate();app.launch()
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
        for iteration in 0..<3 {
            let start=app.buttons["wizard.begin"]; visible(start,in:app); enabled(start); start.tap()
            let end=app.buttons["wizard.end"]; XCTAssertTrue(end.waitForExistence(timeout:15))
            let observation = app.staticTexts["wizard.operationStatus"]
            XCTAssertTrue(observation.waitForExistence(timeout:5))
            XCTAssertTrue(observation.label.contains("非实机"))
            let activity = app.staticTexts["wizard.activityStatus"]
            visible(activity, in: app)
            XCTAssertFalse(activity.label.contains("实时活动有效"), "Simulator fixture must not claim a real activity")
            if iteration == 1 { app.terminate(); app.launch(); XCTAssertTrue(end.waitForExistence(timeout:15)) }
            visible(end,in:app); enabled(end); end.tap()
            let outcome=app.buttons[iteration == 1 ? "wizard.missing" : "wizard.visible"]
            XCTAssertTrue(outcome.waitForExistence(timeout:8)); outcome.tap()
            XCTAssertTrue(app.staticTexts["wizard.logStatus"].waitForExistence(timeout:15))
            XCTAssertTrue(app.staticTexts["wizard.logStatus"].label.contains("未导入"))
            let finalObservation=app.staticTexts["wizard.operationResult"]
            visible(finalObservation,in:app)
            XCTAssertTrue(finalObservation.label.contains("非实机"))
            if iteration == 2 {
                app.terminate(); app.launch()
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
        let mode=app.switches["wizard.mediaFocus"];visible(mode,in:app);mode.tap()
        let start=app.buttons["wizard.begin"];visible(start,in:app);enabled(start);start.tap()
        let end=app.buttons["wizard.end"];XCTAssertTrue(end.waitForExistence(timeout:15));visible(end,in:app);enabled(end);end.tap()
        let skipped=app.buttons["wizard.notTested"];XCTAssertTrue(skipped.waitForExistence(timeout:8));skipped.tap()
        let outcome=app.staticTexts["wizard.outcome"];XCTAssertTrue(outcome.waitForExistence(timeout:15));XCTAssertTrue(outcome.label.contains("未测试投屏"))
        XCTAssertTrue(app.buttons["wizard.primaryExport"].waitForExistence(timeout:10))
        app.terminate();app.launch()
        XCTAssertTrue(outcome.waitForExistence(timeout:15));XCTAssertTrue(outcome.label.contains("未测试投屏"))
    }
    func testHistorySheetHandoffAndCancellation() {
        let app=XCUIApplication(); app.launchArguments=["--ui-testing", "--wizard-test-id=" + UUID().uuidString]; app.launch()
        for _ in 0..<3 {
            openTools(app)
            let history=app.buttons["wizard.history"]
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
        openTools(app)
        let entry=app.buttons["home.capture"]
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let ready=app.buttons["capture.ready"],begin=app.buttons["capture.begin"]
        visible(begin,in:app);XCTAssertFalse(begin.isEnabled)
        visible(ready,in:app);ready.tap();visible(begin,in:app);begin.tap()
        let connect=app.buttons["capture.connectRequested"]
        XCTAssertTrue(connect.waitForExistence(timeout:15));visible(connect,in:app);connect.tap()
        app.terminate();app.launch()
        openTools(app)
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
        let upload=app.buttons["capture.upload"];visible(upload,in:app);upload.tap()
        let send=app.buttons["upload.send"];visible(send,in:app)
        XCTAssertFalse(send.isEnabled,"Missing token/consent must prevent an actual network upload")
        let consent=app.buttons["upload.consent"];visible(consent,in:app);consent.tap()
        visible(send,in:app);XCTAssertFalse(send.isEnabled,"No token means no upload")
    }
    func testProjectionFlow() {
        let app=begin("home.projection")
        let launch=app.buttons["projection.start"];visible(launch,in:app);enabled(launch);launch.tap()
        let visibleButton=app.buttons["projection.visible"];visible(visibleButton,in:app);enabled(visibleButton);visibleButton.tap()
        let done=app.buttons["guided.finish"];visible(done,in:app);done.tap()
        let send=app.buttons["guided.send"];visible(send,in:app);XCTAssertTrue(send.isEnabled)
        send.tap()
        let consent=app.buttons["upload.consent"];visible(consent,in:app)
        let submit=app.buttons["upload.send"];visible(submit,in:app)
        XCTAssertFalse(submit.isEnabled,"No token and no consent must prevent transmission")
        visible(consent,in:app);consent.tap()
        XCTAssertEqual(consent.value as? String,"confirmed")
        XCTAssertFalse(submit.isEnabled,"Consent alone must not allow upload")
        // No external app, hardware connection, system log import or real upload.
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
