import Foundation
import XCTest
@testable import TraceCore

final class ReturnLabInputB67Tests: XCTestCase {
    private func key(_ time: Double, source: Int = 1, code: String = "keyboard.escape") -> ReturnLabInputSample {
        .init(uptime: time, channel: "gcKeyboard", phase: "down", code: code, details: ["source": String(source)])
    }

    func testQueueBoundAndVisibleOverflow() {
        let inbox = ReturnLabInputInbox()
        XCTAssertTrue(inbox.enable(1))
        for value in 0..<1000 { inbox.offer(key(Double(value)), source: 1) }
        let first = inbox.drain()
        XCTAssertEqual(first.samples.count, 512)
        XCTAssertEqual(first.dropped, 488)
        XCTAssertEqual(first.samples.first?.uptime, 0)
        XCTAssertEqual(first.samples.last?.uptime, 511)
        XCTAssertEqual(inbox.drain().dropped, 0)
        XCTAssertTrue(inbox.offer(key(1000), source: 1))
    }

    func testDisabledSourceCannotLeakIntoNextForegroundSegment() {
        let inbox = ReturnLabInputInbox()
        XCTAssertFalse(inbox.offer(key(1), source: 1))
        XCTAssertTrue(inbox.enable(1))
        XCTAssertTrue(inbox.offer(key(2), source: 1))
        inbox.disable(1)
        XCTAssertFalse(inbox.offer(key(3), source: 1))
        XCTAssertTrue(inbox.enable(2))
        XCTAssertFalse(inbox.offer(key(4), source: 1))
        XCTAssertTrue(inbox.offer(key(5, source: 2), source: 2))
        XCTAssertFalse(inbox.offer(key(6, source: 1), source: 2))
        XCTAssertEqual(inbox.drain().samples.map(\.uptime), [2, 5])
        inbox.disableAll()
        XCTAssertFalse(inbox.offer(key(7, source: 2), source: 2))
    }

    func testMotionSamplingDoesNotThrottleButtonsOrOtherStream() {
        let inbox = ReturnLabInputInbox()
        XCTAssertTrue(inbox.enable(1))
        func mouse(_ time: Double, _ phase: String) -> ReturnLabInputSample {
            .init(uptime: time, channel: "gcMouse", phase: phase, code: "mouse.\(phase)", details: ["source": "1"])
        }
        XCTAssertTrue(inbox.offer(mouse(1, "move"), source: 1, rateKey: "movement"))
        XCTAssertFalse(inbox.offer(mouse(1.01, "move"), source: 1, rateKey: "movement"))
        XCTAssertTrue(inbox.offer(mouse(1.01, "scroll"), source: 1, rateKey: "scroll"))
        XCTAssertTrue(inbox.offer(key(1.02), source: 1))
        XCTAssertTrue(inbox.offer(mouse(1.05, "move"), source: 1, rateKey: "movement"))
        let batch = inbox.drain()
        XCTAssertEqual(batch.samples.count, 4)
        XCTAssertEqual(batch.dropped, 0) // deliberate sampling is not queue overflow
    }

    func testKeyboardPrivacyAndContextPhaseRules() {
        for code in [0x04, 0x05, 0x1E, 0x27, 0x2C, 0x2D, 0x224] {
            XCTAssertNil(ReturnLabNavigationKey.names[code])
        }
        XCTAssertEqual(ReturnLabNavigationKey.names[0x29], "keyboard.escape")
        XCTAssertEqual(ReturnLabNavigationKey.names[0x65], "keyboard.application")
        XCTAssertFalse(key(.nan).consistent)
        XCTAssertFalse(key(1, code: "keyboard.a").consistent)
        XCTAssertFalse(ReturnLabInputSample(uptime: 1, channel: "context", phase: "down", code: "manual.back").consistent)
        XCTAssertTrue(ReturnLabInputSample(uptime: 1, channel: "context", phase: "coverage", code: "mouse.coverage").consistent)
    }

    func testConcurrentOffersStayBoundedAndCountAllOverflow() {
        let inbox = ReturnLabInputInbox(capacity: 32)
        XCTAssertTrue(inbox.enable(1))
        DispatchQueue.concurrentPerform(iterations: 2000) { index in
            inbox.offer(.init(uptime: Double(index), channel: "gcKeyboard", phase: "down",
                              code: "keyboard.escape", details: ["source": "1"]), source: 1)
        }
        let batch = inbox.drain()
        XCTAssertEqual(batch.samples.count, 32)
        XCTAssertEqual(batch.dropped, 1968)
        XCTAssertEqual(Set(batch.samples.map(\.uptime)).count, 32)
    }
}
