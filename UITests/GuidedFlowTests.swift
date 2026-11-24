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
    private func begin(_ id:String)->XCUIApplication {
        let app=XCUIApplication();app.launchArguments=["--ui-testing"];app.launch()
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
    func testCaptureAuthenticationRecoveryAndLocalExport() {
        let app=XCUIApplication();app.launchArguments=["--ui-testing"];app.launch()
        let entry=app.buttons["home.capture"]
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let ready=app.buttons["capture.ready"],begin=app.buttons["capture.begin"]
        visible(begin,in:app);XCTAssertFalse(begin.isEnabled)
        visible(ready,in:app);ready.tap();visible(begin,in:app);begin.tap()
        let connect=app.buttons["capture.connectRequested"]
        XCTAssertTrue(connect.waitForExistence(timeout:15));visible(connect,in:app);connect.tap()
        app.terminate();app.launch()
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let connected=app.buttons["capture.connected"]
        XCTAssertTrue(connected.waitForExistence(timeout:10));visible(connected,in:app);connected.tap()
        let done=app.buttons["capture.completed"];visible(done,in:app);done.tap()
        let count=app.staticTexts["capture.rawCount"];visible(count,in:app)
        XCTAssertTrue(count.label.contains("0"),"No system log has been imported")
        let rawUpload=app.buttons["capture.rawUpload"];visible(rawUpload,in:app)
        XCTAssertFalse(rawUpload.isEnabled,"No original logs means no raw upload")
        let more=app.buttons["capture.more"];visible(more,in:app);more.tap()
        XCTAssertEqual(more.value as? String,"expanded")
        let export=app.buttons["capture.export"];visible(export,in:app);XCTAssertTrue(export.isEnabled)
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
