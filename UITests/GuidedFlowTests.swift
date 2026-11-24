import XCTest
final class GuidedFlowTests:XCTestCase {
    override func setUpWithError()throws {continueAfterFailure=false}
    private func visible(_ element:XCUIElement,in app:XCUIApplication) {
        if element.exists && element.isHittable{return}
        for _ in 0..<6 {app.swipeUp();if element.exists && element.isHittable{return}}
        for _ in 0..<6 {app.swipeDown();if element.exists && element.isHittable{return}}
        XCTAssertTrue(element.exists,"Missing \(element)")
    }
    private func enabled(_ e:XCUIElement,timeout:Double=18) {
        let p=NSPredicate(format:"exists == true AND enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:p,object:e)],timeout:timeout),.completed)
    }
    private func begin(_ id:String)->XCUIApplication {
        let app=XCUIApplication();app.launch()
        let entry=app.descendants(matching:.any)[id].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:15));entry.tap()
        let ready=app.switches["guided.ready"];visible(ready,in:app)
        if ready.value as? String != "1" {ready.tap()}
        let start=app.buttons["guided.start"];visible(start,in:app);enabled(start);start.tap()
        return app
    }
    func testProjectionFlow() {
        let app=begin("home.projection")
        let launch=app.buttons["projection.start"];visible(launch,in:app);enabled(launch);launch.tap()
        let visibleButton=app.buttons["projection.visible"];visible(visibleButton,in:app);enabled(visibleButton);visibleButton.tap()
        let done=app.buttons["guided.finish"];visible(done,in:app);done.tap()
        let send=app.buttons["guided.send"];visible(send,in:app);XCTAssertTrue(send.isEnabled)
        // No external app, hardware connection, system log import or real upload.
    }
    func testButtonRetryConfirmAndInterrupt() {
        let app=begin("home.buttons")
        let start=app.buttons["button.start"];visible(start,in:app);enabled(start);start.tap()
        let confirm=app.buttons["button.confirm"];visible(confirm,in:app)
        XCTAssertFalse(confirm.isEnabled,"Cannot confirm until 10s observation ends")
        let retry=app.buttons["button.retry"];visible(retry,in:app);enabled(retry);retry.tap()
        visible(start,in:app);enabled(start)
        XCTAssertTrue(app.staticTexts["button.count"].label.contains("0/3"))
        start.tap();visible(confirm,in:app);enabled(confirm);confirm.tap()
        visible(start,in:app);enabled(start)
        XCTAssertTrue(app.staticTexts["button.count"].label.contains("1/3"))
        start.tap()
        let stop=app.buttons["guided.stop"];visible(stop,in:app);stop.tap()
        let stopNow=app.buttons["停止并保存"];XCTAssertTrue(stopNow.waitForExistence(timeout:5));stopNow.tap()
        let summary=app.staticTexts["button.summary"];visible(summary,in:app)
        XCTAssertTrue(summary.label.contains("已确认操作 1 次"))
        XCTAssertTrue(summary.label.contains("未完成或重试 2 次"))
    }
}
