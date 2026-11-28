import Foundation
import XCTest
@testable import TraceCore

private final class InputDeliveryProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var queued = 0, maximumQueued = 0, scheduled = 0, received = 0, dropped = 0
    private var elapsedValues = Set<Double>()
    func scheduledDelivery() {
        lock.lock(); defer { lock.unlock() }
        queued += 1; scheduled += 1; maximumQueued = max(maximumQueued, queued)
    }
    func deliveryStarted() { lock.lock(); queued -= 1; lock.unlock() }
    func receive(_ batch: WizardInputDeliveryBuffer.Batch) {
        lock.lock(); defer { lock.unlock() }
        received += batch.receipts.count; dropped += batch.dropped
        elapsedValues.formUnion(batch.receipts.map(\.elapsed))
    }
    func snapshot() -> (queued: Int, maximumQueued: Int, scheduled: Int, received: Int, dropped: Int, distinct: Int) {
        lock.lock(); defer { lock.unlock() }
        return (queued, maximumQueued, scheduled, received, dropped, elapsedValues.count)
    }
}

@MainActor
private final class ObservationDeliveryFixture {
    var sessionID = UUID(), operationID = UUID()
    private(set) var stats = WizardBLEBroadcastStats()
    var token: WizardObservationCallbackToken { .init(sessionID: sessionID, operationID: operationID) }
    func receive(_ token: WizardObservationCallbackToken, rssi: Int) {
        guard token.matches(sessionID: sessionID, operationID: operationID) else { return }
        stats.record(rssi: rssi, connectable: true, hasLocalName: false, hasManufacturerData: false,
                     hasServiceUUIDs: false, hasServiceData: false)
    }
}

final class InputB49Tests: XCTestCase {
    func testFocusedSystemRepeatIsPreservedWithoutInventingExtraPresses() throws {
        var evidence = WizardOperationEvidence()
        let id = try XCTUnwrap(evidence.registerInputSource(channel: .focusedView, elements: ["key.spacebar"], available: 1))
        for (index, phase) in [WizardInputPhase.down, .repeated, .repeated, .up].enumerated() {
            evidence.observePublicInput(element: "key.spacebar", phase: phase, elapsed: Double(index + 1),
                processed: Double(index + 1), channel: .focusedView, sourceID: id, value: phase == .up ? 0 : 1)
        }
        XCTAssertEqual(evidence.inputCapture?.events.map(\.phase), [.down,.repeated,.repeated,.up])
        XCTAssertEqual(evidence.focusedInputs.space, 1)
        let repeatData = try JSONEncoder().encode(try XCTUnwrap(evidence.inputCapture?.events[1]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: repeatData) as? [String: Any])
        XCTAssertEqual(object["phase"] as? String, "repeat")
        let keyboard = try XCTUnwrap(evidence.registerInputSource(channel: .gcKeyboard, elements: ["key.spacebar"], available: 1))
        evidence.observePublicInput(element: "key.spacebar", phase: .repeated, elapsed: 5, processed: 5, channel: .gcKeyboard, sourceID: keyboard, value: 1)
        evidence.observePublicInput(element: "key.spacebar", phase: .repeated, elapsed: 5, processed: 5, channel: .focusedView, sourceID: id, value: 0)
        XCTAssertEqual(evidence.inputCapture?.totalEvents, 4)
        XCTAssertTrue(evidence.consistent)
    }
    func testDownUpPreserveEntryTimeAndLegacyDownCount() throws {
        var evidence = WizardOperationEvidence()
        evidence.inputTransition(at: 8, reason: .active)
        let id = try XCTUnwrap(evidence.registerInputSource(channel: .gameController, elements: ["button.a"], available: 1))
        evidence.observePublicInput(element: "button.a", phase: .down, elapsed: 10, processed: 10.125, channel: .gameController, sourceID: id, value: 1)
        evidence.observePublicInput(element: "button.a", phase: .up, elapsed: 10.75, processed: 10.76, channel: .gameController, sourceID: id, value: 0)
        let capture = try XCTUnwrap(evidence.inputCapture)
        XCTAssertEqual(capture.events.map(\.phase), [.down, .up])
        XCTAssertEqual(capture.events[1].elapsedSeconds - capture.events[0].elapsedSeconds, 0.75)
        XCTAssertEqual(capture.events[0].processedElapsedSeconds, 10.125)
        XCTAssertEqual(capture.lastEvent?.element, "button.a")
        XCTAssertEqual(evidence.controllerInputs.enter, 1)
        XCTAssertEqual(evidence.inputEvents.first?.elapsedSeconds, 10)
        XCTAssertTrue(evidence.consistent)
        XCTAssertEqual(try JSONDecoder().decode(WizardOperationEvidence.self, from: JSONEncoder().encode(evidence)), evidence)
    }

    func testMultipleSourcesAndUnknownPublicButtonRemainDistinct() throws {
        var evidence = WizardOperationEvidence()
        let first = try XCTUnwrap(evidence.registerInputSource(channel: .gameController, elements: ["button.x"], available: 2, occupied: 1))
        let second = try XCTUnwrap(evidence.registerInputSource(channel: .gameController, elements: ["button.other.0"], available: 1))
        evidence.observePublicInput(element: "button.x", phase: .down, elapsed: 1, processed: 1, channel: .gameController, sourceID: first)
        evidence.observePublicInput(element: "button.other.0", phase: .up, elapsed: 2, processed: 2, channel: .gameController, sourceID: second)
        XCTAssertEqual(evidence.inputCapture?.events.map(\.sourceID), [first, second])
        XCTAssertEqual(evidence.inputCapture?.sources.first?.occupiedElements, 1)
        XCTAssertEqual(evidence.controllerInputs.total, 0)
        XCTAssertNil(evidence.inputCapture?.lastEvent?.compatibilityKind)
        XCTAssertTrue(evidence.consistent)
    }

    func testKeyboardAllowlistRejectsTextAndWrongChannel() throws {
        var evidence = WizardOperationEvidence()
        let id = try XCTUnwrap(evidence.registerInputSource(channel: .gcKeyboard, elements: ["key.f1", "key.upArrow"], available: 2))
        for element in ["key.a", "keyA", "password", "key.1", "button.x", "key.f25"] {
            evidence.observePublicInput(element: element, phase: .down, elapsed: 1, processed: 1, channel: .gcKeyboard, sourceID: id)
        }
        XCTAssertEqual(evidence.inputCapture?.totalEvents, 0)
        evidence.observePublicInput(element: "key.f1", phase: .down, elapsed: 2, processed: 2, channel: .gcKeyboard, sourceID: id)
        XCTAssertEqual(evidence.inputCapture?.totalEvents, 1)
        XCTAssertEqual(evidence.focusedInputs.total, 0)
        XCTAssertTrue(evidence.consistent)
    }

    func testDetailLimitKeepsLatestAndHonestOmittedCount() throws {
        var evidence = WizardOperationEvidence()
        let id = try XCTUnwrap(evidence.registerInputSource(channel: .focusedView, elements: ["key.spacebar"], available: 1))
        for i in 0..<2050 {
            let elapsed = Double(i) / 10
            evidence.observePublicInput(element: "key.spacebar", phase: i % 2 == 0 ? .down : .up,
                                        elapsed: elapsed, processed: elapsed, channel: .focusedView, sourceID: id)
        }
        let capture = try XCTUnwrap(evidence.inputCapture)
        XCTAssertEqual(capture.events.count, 2048)
        XCTAssertEqual(capture.totalEvents, 2050)
        XCTAssertEqual(capture.omittedEvents, 2)
        XCTAssertEqual(capture.events.last?.sequence, 2048)
        XCTAssertEqual(capture.lastEvent?.sequence, 2050)
        XCTAssertEqual(capture.lastEvent?.phase, .up)
        XCTAssertEqual(evidence.focusedInputs.space, 1025)
        XCTAssertEqual(evidence.inputEvents.count, 256)
        XCTAssertEqual(evidence.omittedInputEvents, 769)
        XCTAssertTrue(evidence.consistent)
    }

    func testCoverageSeparatesBaselineInactiveBackgroundAndAfterStage() {
        var capture = WizardInputCapture()
        capture.transition(at: 0, reason: .baseline)
        capture.transition(at: 8, reason: .active)
        capture.transition(at: 10, reason: .inactive)
        capture.transition(at: 11, reason: .background)
        capture.transition(at: 15, reason: .reconnecting)
        capture.transition(at: 15.1, reason: .active)
        capture.transition(at: 20, reason: .afterObservation)
        capture.close(at: 28)
        XCTAssertEqual(capture.intervals.map(\.reason), [.baseline,.active,.inactive,.background,.reconnecting,.active,.afterObservation])
        XCTAssertEqual(capture.intervals.filter { $0.state == .listening }.map(\.startSeconds), [8,15.1])
        XCTAssertEqual(capture.intervals.last?.endSeconds, 28)
        XCTAssertFalse(capture.intervals.contains { $0.endSeconds == nil })
        XCTAssertTrue(capture.consistent)
    }

    func testCoverageCapClosesLastKnownIntervalInsteadOfClaimingContinuation() {
        var capture = WizardInputCapture()
        for i in 0..<130 { capture.transition(at: Double(i), reason: i % 2 == 0 ? .active : .inactive) }
        XCTAssertEqual(capture.intervals.count, 128)
        XCTAssertEqual(capture.intervals.last?.endSeconds, 128)
        XCTAssertEqual(capture.omittedIntervals, 2)
        XCTAssertTrue(capture.consistent)
    }

    func testCoverageDeadlineAndClockRegression() {
        var capture = WizardInputCapture()
        capture.transition(at: 5, reason: .active)
        capture.transition(at: 4, reason: .inactive)
        XCTAssertEqual(capture.intervals.count, 1)
        capture.close(at: 8)
        capture.transition(at: 7, reason: .active)
        XCTAssertEqual(capture.intervals.count, 1)
        capture.transition(at: 8, reason: .active)
        capture.transition(at: 901, reason: .expired)
        XCTAssertEqual(capture.intervals.last?.endSeconds, 900)
        XCTAssertTrue(capture.consistent)
    }

    func testInvalidTimestampsRejectedButCrossSourceDeliveryOrderPreserved() throws {
        var capture = WizardInputCapture()
        let id = try XCTUnwrap(capture.registerSource(channel: .gcKeyboard, elements: ["key.upArrow"], available: 1))
        capture.record(elapsed: 2, processed: 1, channel: .gcKeyboard, sourceID: id, element: "key.upArrow", phase: .down)
        capture.record(elapsed: 2, processed: 2, channel: .gcKeyboard, sourceID: id + 1, element: "key.upArrow", phase: .down)
        capture.record(elapsed: .nan, processed: 2, channel: .gcKeyboard, sourceID: id, element: "key.upArrow", phase: .down)
        XCTAssertEqual(capture.totalEvents, 0)
        capture.record(elapsed: 3, processed: 3, channel: .gcKeyboard, sourceID: id, element: "key.upArrow", phase: .down)
        capture.record(elapsed: 2, processed: 3, channel: .gcKeyboard, sourceID: id, element: "key.upArrow", phase: .up)
        XCTAssertEqual(capture.totalEvents, 2)
        XCTAssertEqual(capture.events.map(\.elapsedSeconds), [3,2])
        capture.record(elapsed: 899, processed: 920, channel: .gcKeyboard, sourceID: id, element: "key.upArrow", phase: .up)
        XCTAssertEqual(capture.lastEvent?.processedElapsedSeconds, 920)
        XCTAssertTrue(capture.consistent)
    }

    func testSourceSummaryLimitDoesNotDiscardLaterSourceEvents() throws {
        var capture = WizardInputCapture()
        for _ in 0..<65 { XCTAssertNotNil(capture.registerSource(channel: .gameController, elements: ["button.x"], available: 1)) }
        XCTAssertEqual(capture.sources.count, 64)
        XCTAssertEqual(capture.omittedSources, 1)
        capture.record(elapsed: 1, processed: 1, channel: .gameController, sourceID: 65, element: "button.x", phase: .down)
        capture.record(elapsed: 2, processed: 2, channel: .gameController, sourceID: 66, element: "button.x", phase: .down)
        XCTAssertEqual(capture.totalEvents, 1)
        XCTAssertEqual(capture.lastEvent?.sourceID, 65)
        XCTAssertTrue(capture.consistent)
    }

    func testRemappingsCannotContainArbitraryTextOrKeyboardData() {
        var capture = WizardInputCapture()
        XCTAssertNotNil(capture.registerSource(channel: .gameController, elements: ["button.a"], available: 1,
            remapped: true, remappings: [.init(physical: "button.a", logical: "button.b")]))
        XCTAssertNil(capture.registerSource(channel: .gameController, elements: ["button.a"], available: 1,
            remapped: true, remappings: [.init(physical: "private OEM name", logical: "button.b")]))
        XCTAssertNil(capture.registerSource(channel: .gcKeyboard, elements: ["key.upArrow"], available: 1, remapped: true))
        XCTAssertNil(capture.registerSource(channel: .gameController, elements: ["button.other.01"], available: 1))
        XCTAssertEqual(capture.sources.count, 1)
        XCTAssertTrue(capture.consistent)
    }

    func testLegacyJSONDecodesWithoutNewCaptureAndSimulationStaysEmpty() throws {
        let data = try JSONEncoder().encode(WizardOperationEvidence())
        let old = try JSONDecoder().decode(WizardOperationEvidence.self, from: data)
        XCTAssertNil(old.inputCapture)
        XCTAssertTrue(old.consistent)
        var simulated = old
        simulated.simulated = true
        simulated.inputTransition(at: 0, reason: .baseline)
        XCTAssertNil(simulated.registerInputSource(channel: .gameController, elements: ["button.a"], available: 1))
        simulated.observePublicInput(element: "button.a", phase: .down, elapsed: 1, processed: 1, channel: .gameController, sourceID: 1)
        XCTAssertNil(simulated.inputCapture)
        XCTAssertTrue(simulated.consistent)
    }

    func testTamperedCompatibilityOrSourceChannelCannotLookValid() throws {
        var capture = WizardInputCapture()
        let id = try XCTUnwrap(capture.registerSource(channel: .gameController, elements: ["button.a"], available: 1))
        capture.record(elapsed: 1, processed: 1, channel: .gameController, sourceID: id, element: "button.a", phase: .down)
        capture.events[0].compatibilityKind = .up
        XCTAssertFalse(capture.consistent)
        let wrong = WizardPublicInputEvent(sequence: 1, elapsedSeconds: 1, processedElapsedSeconds: 1,
            channel: .focusedView, sourceID: id, element: "button.a", phase: .down, compatibilityKind: .enter)
        XCTAssertFalse(wrong.consistent)
    }

    func testDeliveryBufferPauseDrainsAcceptedDataAndRejectsLateSource() {
        let oldMonitor = WizardInputDeliveryBuffer()
        oldMonitor.enable(1)
        let event = WizardInputDeliveryBuffer.Receipt(elapsed: 1, channel: .gameController, sourceID: 1, element: "button.a", phase: .down, value: 1)
        XCTAssertTrue(oldMonitor.offer(event))
        oldMonitor.pauseAll()
        XCTAssertFalse(oldMonitor.offer(event))
        let drained = oldMonitor.drain()
        XCTAssertEqual(drained.receipts.count, 1)
        XCTAssertEqual(drained.receipts.first?.elapsed, 1)
        XCTAssertTrue(oldMonitor.drain().receipts.isEmpty)
        let newMonitor = WizardInputDeliveryBuffer()
        newMonitor.enable(1)
        XCTAssertFalse(oldMonitor.offer(event))
        XCTAssertTrue(newMonitor.offer(event))
        XCTAssertEqual(newMonitor.drain().receipts.count, 1)
    }

    func testDeliveryBufferConcurrentSourcesDoNotRaceOrLoseAcceptedReceipts() {
        let buffer = WizardInputDeliveryBuffer()
        buffer.enable(1); buffer.enable(2)
        DispatchQueue.concurrentPerform(iterations: 2000) { index in
            _ = buffer.offer(.init(elapsed: Double(index) / 10, channel: .gameController,
                sourceID: index % 2 + 1, element: "button.x", phase: .down, value: 1))
        }
        buffer.pauseAll()
        let batch = buffer.drain()
        XCTAssertEqual(batch.receipts.count, 2000)
        XCTAssertEqual(Set(batch.receipts.map(\.elapsed)).count, 2000)
        XCTAssertEqual(Set(batch.receipts.map(\.sourceID)), [1,2])
        XCTAssertEqual(batch.dropped, 0)
    }

    func testDeliveryBufferBoundCountsLossAndRetainsTail() {
        let buffer = WizardInputDeliveryBuffer()
        buffer.enable(1)
        for index in 0..<5000 {
            XCTAssertTrue(buffer.offer(.init(elapsed: Double(index) / 10, channel: .gameController,
                sourceID: 1, element: "button.x", phase: .down, value: 1)))
        }
        let batch = buffer.drain()
        XCTAssertEqual(batch.receipts.count, 4096)
        XCTAssertEqual(batch.dropped, 904)
        XCTAssertEqual(batch.receipts.first?.elapsed, 0)
        XCTAssertEqual(batch.receipts.last?.elapsed, 499.9)
        XCTAssertEqual(buffer.drain().dropped, 0)
        buffer.disable(1)
        XCTAssertFalse(buffer.offer(.init(elapsed: 500, channel: .gameController, sourceID: 1, element: "button.x", phase: .up, value: 0)))
    }

    func testQueuedDeliverySurvivesSynchronousStopDrainAndResumeWithoutDuplicateWakeup() {
        let buffer = WizardInputDeliveryBuffer()
        buffer.enable(1)
        let beforePause = WizardInputDeliveryBuffer.Receipt(elapsed: 1, channel: .gameController,
            sourceID: 1, element: "button.x", phase: .down, value: 1)
        XCTAssertTrue(buffer.offer(beforePause))
        XCTAssertTrue(buffer.requestDelivery())
        buffer.pauseAll()
        XCTAssertEqual(buffer.drain().receipts.count, 1) // stop drains synchronously
        XCTAssertFalse(buffer.offer(beforePause))
        buffer.enable(2) // foreground resumes before the old queued wakeup runs
        XCTAssertTrue(buffer.offer(.init(elapsed: 2, channel: .gameController, sourceID: 2,
                                         element: "button.x", phase: .up, value: 0)))
        XCTAssertFalse(buffer.requestDelivery()) // reuse that already queued consumer
        let resumed = buffer.drain(completingScheduledDelivery: true)
        XCTAssertEqual(resumed.receipts.map(\.sourceID), [2])
        XCTAssertFalse(buffer.requestDelivery()) // an empty inbox needs no wakeup
        XCTAssertTrue(buffer.offer(.init(elapsed: 3, channel: .gameController, sourceID: 2,
                                         element: "button.x", phase: .down, value: 1)))
        XCTAssertTrue(buffer.requestDelivery()) // a receipt after the take is never stranded
        XCTAssertEqual(buffer.drain(completingScheduledDelivery: true).receipts.map(\.elapsed), [3])
    }

    func testConcurrentBurstQueuesOneConsumerAndStillReportsOverflow() {
        let buffer = WizardInputDeliveryBuffer(), probe = InputDeliveryProbe()
        buffer.enable(1)
        DispatchQueue.concurrentPerform(iterations: 5000) { index in
            if buffer.offer(.init(elapsed: Double(index) / 10, channel: .gameController,
                                  sourceID: 1, element: "button.x", phase: .down, value: 1)),
               buffer.requestDelivery() { probe.scheduledDelivery() }
        }
        XCTAssertEqual(probe.snapshot().scheduled, 1)
        probe.deliveryStarted()
        probe.receive(buffer.drain(completingScheduledDelivery: true))
        let state = probe.snapshot()
        XCTAssertEqual(state.maximumQueued, 1)
        XCTAssertEqual(state.received, 4096)
        XCTAssertEqual(state.dropped, 904)
        XCTAssertFalse(buffer.requestDelivery())
    }

    func testConcurrentProducersAndConsumerDoNotLoseWakeups() {
        let buffer = WizardInputDeliveryBuffer(), probe = InputDeliveryProbe()
        let consumer = DispatchQueue(label: "ninebottrace.test.input.consumer"), deliveries = DispatchGroup()
        buffer.enable(1); buffer.enable(2)
        DispatchQueue.concurrentPerform(iterations: 4000) { index in
            guard buffer.offer(.init(elapsed: Double(index) / 10, channel: .gameController,
                    sourceID: index % 2 + 1, element: "button.x", phase: .down, value: 1)),
                  buffer.requestDelivery() else { return }
            probe.scheduledDelivery(); deliveries.enter()
            consumer.async {
                probe.deliveryStarted()
                probe.receive(buffer.drain(completingScheduledDelivery: true))
                deliveries.leave()
            }
        }
        XCTAssertEqual(deliveries.wait(timeout: .now() + 10), .success)
        let state = probe.snapshot()
        XCTAssertEqual(state.maximumQueued, 1)
        XCTAssertEqual(state.queued, 0)
        XCTAssertGreaterThan(state.scheduled, 0)
        XCTAssertEqual(state.received, 4000)
        XCTAssertEqual(state.distinct, 4000)
        XCTAssertEqual(state.dropped, 0)
        XCTAssertTrue(buffer.drain().receipts.isEmpty)
    }

    @MainActor
    func testQueuedBLEAggregateCannotCrossCancelledOperationOrSession() async {
        let owner = ObservationDeliveryFixture(), cancelledToken = owner.token
        let cancelledDelivery = Task { @MainActor in owner.receive(cancelledToken, rssi: -100) }
        owner.operationID = UUID() // cancellation replaces the operation before delivery
        await cancelledDelivery.value
        XCTAssertEqual(owner.stats.totalCallbacks, 0)

        let currentToken = owner.token
        let validDelivery = Task { @MainActor in owner.receive(currentToken, rssi: -60) }
        await validDelivery.value
        XCTAssertEqual(owner.stats.totalCallbacks, 1)
        XCTAssertEqual(owner.stats.rssiMin, -60)

        let previousSessionToken = owner.token
        let previousSessionDelivery = Task { @MainActor in owner.receive(previousSessionToken, rssi: -120) }
        owner.sessionID = UUID() // even a reused operation number cannot cross sessions
        await previousSessionDelivery.value
        XCTAssertEqual(owner.stats.totalCallbacks, 1)
        XCTAssertEqual(owner.stats.rssiMin, -60)
        owner.receive(owner.token, rssi: -50)
        XCTAssertEqual(owner.stats.totalCallbacks, 2)
        XCTAssertEqual(owner.stats.rssiMax, -50)
    }

    func testCheckpointCopyLeavesLiveListenerOpenAndRelaunchGapUnknown() throws {
        var live = WizardDraft(startedUptime: 0)
        live.operationEvidence = WizardOperationEvidence()
        live.operationEvidence?.inputTransition(at: 0, reason: .baseline)
        live.operationEvidence?.inputTransition(at: 8, reason: .active)
        var disk = live.checkpointSnapshot(at: 12)
        XCTAssertNil(live.operationEvidence?.inputCapture?.intervals.last?.endSeconds)
        XCTAssertEqual(disk.operationEvidence?.inputCapture?.intervals.last?.endSeconds, 12)
        disk.operationEvidence?.inputTransition(at: 20, reason: .reconnecting)
        disk.operationEvidence?.inputTransition(at: 21, reason: .active)
        disk.operationEvidence?.closeInputCapture(at: 30)
        let timeline: [WizardTimelineEvent] = [.init(epochSeconds: 100, elapsedSeconds: 0, stage: .baselineStart),
                                               .init(epochSeconds: 130, elapsedSeconds: 30, stage: .observationDone)]
        let spec = try XCTUnwrap(WizardLogWindowSpec(timeline: timeline, clockValid: true, omitted: 0,
                                                    inputCapture: disk.operationEvidence?.inputCapture))
        XCTAssertEqual(spec.captureState(at: 110), "listening")
        XCTAssertEqual(spec.captureState(at: 116), "unknown")
        XCTAssertEqual(spec.captureState(at: 120.5), "paused")
        XCTAssertEqual(spec.captureState(at: 125), "listening")
    }

    func testBudgetTrimmedPrefixesStayValidWhenCaptureAndConnectionsContinue() throws {
        var capture = WizardInputCapture()
        for _ in 0..<64 { XCTAssertNotNil(capture.registerSource(channel: .gameController, elements: ["button.x"], available: 1)) }
        for index in 0..<10 {
            capture.record(elapsed: Double(index), processed: Double(index), channel: .gameController, sourceID: 1, element: "button.x", phase: .down)
        }
        capture.events = Array(capture.events.prefix(3)); capture.omittedEvents = 7
        capture.sources = Array(capture.sources.prefix(32)); capture.omittedSources = 32
        XCTAssertTrue(capture.consistent)
        let newID = try XCTUnwrap(capture.registerSource(channel: .gameController, elements: ["button.x"], available: 1))
        XCTAssertEqual(newID, 65)
        capture.record(elapsed: 10, processed: 10, channel: .gameController, sourceID: newID, element: "button.x", phase: .up)
        XCTAssertEqual(capture.sources.count, 32)
        XCTAssertEqual(capture.omittedSources, 33)
        XCTAssertEqual(capture.events.map(\.sequence), [1,2,3])
        XCTAssertEqual(capture.omittedEvents, 8)
        XCTAssertEqual(capture.totalEvents, 11)
        XCTAssertEqual(capture.lastEvent?.sourceID, 65)
        XCTAssertTrue(capture.consistent)
    }
}
