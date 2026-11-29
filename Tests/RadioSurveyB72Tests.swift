import Foundation
import XCTest
@testable import TraceCore

final class RadioSurveyB72Tests: XCTestCase {
    private let target = "94778C76-6EC4-43D5-9300-82EEB17F9001"
    private let start = RadioSurveyClock(epochSeconds: 1_700_000_000, uptime: 100)
    private func report(_ limits: RadioSurveyLimits = .init(), duration: Int = 60) -> RadioSurveyReport {
        RadioSurveyReport(build: "0.9.44-B72", target: .init(identifier: target, displayName: "Selected vehicle"),
                          started: start, durationSeconds: duration, limits: limits)
    }
    @discardableResult
    private func append(_ report: inout RadioSurveyReport, _ raw: RadioSurveyRawAdvertisement = .init(), at delta: Double = 1) -> RadioSurveyAppendResult {
        report.append(identifier: target, epoch: start.epochSeconds + delta, uptime: start.uptime + delta,
                      rssiDbm: -57, advertisement: raw)
    }
    func testOtherDeviceNeverEntersTheReportOrCounters() throws {
        var report = report(), raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data("third-party secret".utf8); raw.localName = "third-party name"
        let before = report
        XCTAssertEqual(report.append(identifier: "OTHER", epoch: start.epochSeconds + 1, uptime: 101,
                                     rssiDbm: -10, advertisement: raw), .ignoredOtherTarget)
        XCTAssertEqual(report, before)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(report), as: UTF8.self).contains("third-party"))
    }
    func testManufacturerAndServiceBytesAreExactlyRecoverable() throws {
        var report = report(), raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data([0, 1, 0x80, 0xff])
        raw.serviceData = ["FE95": Data([0x12, 0x34, 0])]
        raw.txPowerDbm = -4; raw.connectable = false
        XCTAssertEqual(append(&report, raw), .accepted)
        let sample = try XCTUnwrap(report.samples.first)
        XCTAssertEqual(sample.manufacturerData?.hex, "000180FF")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(sample.manufacturerData?.base64)), raw.manufacturerData)
        XCTAssertEqual(sample.serviceData.first?.bytes.hex, "123400")
        XCTAssertEqual(sample.manufacturerData?.originalLength, 4)
        XCTAssertEqual(sample.manufacturerData?.capturedLength, 4)
        XCTAssertEqual(sample.manufacturerData?.truncatedBytes, 0)
        XCTAssertEqual(sample.rssiDbm, -57); XCTAssertEqual(sample.txPowerDbm, -4)
        XCTAssertEqual(sample.connectable, false)
        XCTAssertEqual(report.capturedPayloadBytes, 7)
        XCTAssertEqual(report.retainedSamples, 1)
        XCTAssertFalse(report.hasLoss)
    }
    func testAbsentAndPresentEmptyFieldsStayDifferent() {
        var report = report(), empty = RadioSurveyRawAdvertisement()
        empty.manufacturerData = Data(); empty.presentFields = ["manufacturerData"]
        XCTAssertEqual(append(&report), .accepted)
        XCTAssertEqual(append(&report, empty, at: 2), .accepted)
        XCTAssertNil(report.samples[0].manufacturerData)
        XCTAssertEqual(report.samples[1].manufacturerData?.originalLength, 0)
        XCTAssertEqual(report.samples[1].manufacturerData?.base64, "")
        XCTAssertEqual(report.samples[1].presentFields, ["manufacturerData"])
    }
    func testPerFieldPerSampleAndOmittedEntryCountsAreSeparate() throws {
        var report = report(.init(bytesPerField: 3, bytesPerSample: 5, serviceDataEntries: 1))
        var raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data([1, 2, 3, 4, 5])
        raw.serviceData = ["180A": Data([6, 7, 8, 9]), "180F": Data([10, 11, 12, 13, 14, 15])]
        XCTAssertEqual(append(&report, raw), .accepted)
        let sample = try XCTUnwrap(report.samples.first)
        XCTAssertEqual(sample.manufacturerData?.hex, "010203")
        XCTAssertEqual(sample.manufacturerData?.originalLength, 5)
        XCTAssertEqual(sample.serviceData.first?.uuid, "180A")
        XCTAssertEqual(sample.serviceData.first?.bytes.hex, "0607")
        XCTAssertEqual(sample.serviceData.first?.bytes.originalLength, 4)
        XCTAssertEqual(report.capturedPayloadBytes, 5)
        XCTAssertEqual(report.truncatedPayloadBytes, 4) // 2 manufacturer + 2 retained service bytes.
        XCTAssertEqual(report.omittedServiceDataEntries, 1)
        XCTAssertEqual(report.omittedServiceDataBytes, 6) // The entirely omitted service entry.
        XCTAssertTrue(report.hasLoss)
    }
    func testGlobalPayloadBudgetRetainsPrefixAndStopsAtExactLimit() {
        var report = report(.init(payloadBytes: 5)), raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data([0, 1, 2, 3])
        XCTAssertEqual(append(&report, raw), .accepted)
        XCTAssertEqual(append(&report, raw, at: 2), .accepted)
        XCTAssertEqual(report.samples[1].manufacturerData?.hex, "00")
        XCTAssertEqual(report.samples[1].manufacturerData?.originalLength, 4)
        XCTAssertEqual(report.truncatedPayloadBytes, 3)
        XCTAssertEqual(report.reachedLimit, "payloadLimit")
        XCTAssertEqual(append(&report, raw, at: 3), .limitReached("payloadLimit"))
        XCTAssertEqual(report.samples.count, 2); XCTAssertEqual(report.capturedPayloadBytes, 5)
        XCTAssertEqual(report.totalTargetCallbacks, 3); XCTAssertEqual(report.droppedSamples, 1)
    }
    func testAllThreeUUIDKindsRemainDistinctAndReportOmissions() {
        var report = report(.init(uuidsPerList: 1)), raw = RadioSurveyRawAdvertisement()
        raw.serviceUUIDs = ["180A", "180F"]
        raw.overflowServiceUUIDs = ["FE95", "FEAA", "FEAB"]
        raw.solicitedServiceUUIDs = ["1812", "1801"]
        XCTAssertEqual(append(&report, raw), .accepted)
        XCTAssertEqual(report.samples[0].serviceUUIDs.values, ["180A"])
        XCTAssertEqual(report.samples[0].overflowServiceUUIDs.values, ["FE95"])
        XCTAssertEqual(report.samples[0].solicitedServiceUUIDs.values, ["1812"])
        XCTAssertEqual(report.samples[0].overflowServiceUUIDs.reportedCount, 3)
        XCTAssertEqual(report.samples[0].overflowServiceUUIDs.omittedCount, 2)
        XCTAssertEqual(report.omittedUUIDs, 4)
    }
    func testSampleLimitDoesNotOverwriteEarlierEvidence() {
        var report = report(.init(samples: 2))
        XCTAssertEqual(append(&report), .accepted)
        XCTAssertEqual(append(&report, at: 2), .accepted)
        let preserved = report.samples
        XCTAssertEqual(append(&report, at: 3), .limitReached("sampleLimit"))
        XCTAssertEqual(report.samples, preserved)
        XCTAssertEqual(report.retainedSamples, 2); XCTAssertEqual(report.droppedSamples, 1)
    }
    func testJSONBudgetRejectionDoesNotClaimPayloadWasSaved() {
        var report = report(.init(sampleJSONBytes: 32)), raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data([1, 2, 3])
        XCTAssertEqual(append(&report, raw), .limitReached("recordSizeLimit"))
        XCTAssertEqual(report.samples.count, 0); XCTAssertEqual(report.retainedSamples, 0)
        XCTAssertEqual(report.capturedPayloadBytes, 0); XCTAssertEqual(report.retainedSampleJSONBytes, 0)
        XCTAssertEqual(report.totalTargetCallbacks, 1); XCTAssertEqual(report.droppedSamples, 1)
    }
    func testExactCaptureDeadlineDoesNotExtendTheObservation() {
        var report = report(duration: 30)
        XCTAssertEqual(append(&report, at: 29.999), .accepted)
        XCTAssertEqual(append(&report, at: 30), .deadlineReached)
        XCTAssertEqual(report.samples.count, 1)
        XCTAssertEqual(report.totalTargetCallbacks, 1) // The callback at the boundary is outside this run.
        XCTAssertEqual(report.droppedSamples, 0)
    }
    func testInvalidClockAndWallClockJumpAreExplicitLosses() {
        var report = report()
        XCTAssertEqual(report.append(identifier: target, epoch: .nan, uptime: 101, rssiDbm: -40, advertisement: .init()), .invalidTimestamp)
        XCTAssertEqual(report.append(identifier: target, epoch: start.epochSeconds - 1, uptime: 99, rssiDbm: -40, advertisement: .init()), .invalidTimestamp)
        XCTAssertEqual(report.append(identifier: target, epoch: start.epochSeconds + 10, uptime: 101, rssiDbm: -40, advertisement: .init()), .clockDiscontinuity)
        XCTAssertEqual(report.samples.count, 0); XCTAssertEqual(report.droppedSamples, 3)
        XCTAssertEqual(report.clockDiscontinuities, 1); XCTAssertTrue(report.hasLoss)
    }
    func testClosedReportRejectsAllLateCallbacksAndRepeatedClose() {
        var report = report()
        XCTAssertEqual(append(&report), .accepted)
        report.close(reason: "appInactive", at: .init(epochSeconds: start.epochSeconds + 2, uptime: 102))
        let closed = report
        XCTAssertEqual(append(&report, at: 3), .notRecording)
        report.close(reason: "userStopped", at: .init(epochSeconds: start.epochSeconds + 4, uptime: 104))
        XCTAssertEqual(report, closed); XCTAssertEqual(report.stopReason, "appInactive")
    }
    func testUnsupportedMalformedAndTruncatedTextAreNeverSilent() {
        var report = report(), raw = RadioSurveyRawAdvertisement()
        raw.localName = String(repeating: "车", count: 90)
        raw.unsupportedFields = (0..<20).map { "extra-\($0)" }
        raw.malformedFields = ["serviceData"]
        XCTAssertEqual(append(&report, raw), .accepted)
        XCTAssertEqual(report.samples[0].localName?.count, 80)
        XCTAssertEqual(report.samples[0].localNameOriginalLength, 90)
        XCTAssertEqual(report.truncatedTextCharacters, 10)
        XCTAssertEqual(report.unsupportedFieldCount, 20)
        XCTAssertEqual(report.samples[0].unsupportedFields.count, 16)
        XCTAssertEqual(report.omittedFieldNames, 4)
        XCTAssertEqual(report.malformedFieldCount, 1)
    }
    func testCodableRoundTripRetainsRawClocksBytesAndUnknownCompleteness() throws {
        var report = report(), raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data([0, 0xff, 0x80]); raw.presentFields = ["manufacturerData"]
        XCTAssertEqual(append(&report, raw, at: 1.125), .accepted)
        report.close(reason: "timeLimit", at: .init(epochSeconds: start.epochSeconds + 60, uptime: 160))
        let data = try JSONEncoder().encode(report)
        XCTAssertEqual(try JSONDecoder().decode(RadioSurveyReport.self, from: data), report)
        XCTAssertEqual(report.samples[0].epochSeconds, start.epochSeconds + 1.125)
        XCTAssertEqual(report.samples[0].uptime, 101.125)
        XCTAssertFalse(report.completeAirPacketAvailable)
        XCTAssertFalse(report.systemDroppedAdvertisementsKnown)
        XCTAssertTrue(report.duplicatesRequested)
        XCTAssertGreaterThan(report.retainedSampleJSONBytes, 0)
    }
    func testLimitInputsAreClampedAndZeroFieldCapacityIsExplicit() {
        let limits = RadioSurveyLimits(samples: -1, payloadBytes: -1, sampleJSONBytes: 1_000_000,
                                       bytesPerField: -1, bytesPerSample: -1, serviceDataEntries: -1, uuidsPerList: -1)
        var report = report(limits, duration: 999), raw = RadioSurveyRawAdvertisement()
        raw.manufacturerData = Data([1, 2]); raw.serviceData = ["180A": Data([3])]
        XCTAssertEqual(append(&report, raw), .accepted)
        XCTAssertEqual(report.durationSeconds, 120)
        XCTAssertEqual(report.samples.count, 1)
        XCTAssertEqual(report.samples[0].manufacturerData?.capturedLength, 0)
        XCTAssertEqual(report.truncatedPayloadBytes, 2)
        XCTAssertEqual(report.omittedServiceDataBytes, 1)
        XCTAssertEqual(report.reachedLimit, "sampleLimit")
    }
    func testLargeMetadataStopsBeforeTheFinalFileSizeLimit() throws {
        var report = report(duration: 120), raw = RadioSurveyRawAdvertisement()
        let uuids = (0..<32).map { String(format: "%08X-0000-1000-8000-00805F9B34FB", $0) }
        raw.serviceUUIDs = uuids; raw.overflowServiceUUIDs = uuids; raw.solicitedServiceUUIDs = uuids
        raw.serviceData = Dictionary(uniqueKeysWithValues: uuids.prefix(16).map { ($0, Data()) })
        raw.unsupportedFields = (0..<16).map { String(repeating: "x", count: 60) + String($0) }
        var stop: RadioSurveyAppendResult?
        for index in 0..<4_001 {
            let result = append(&report, raw, at: 1 + Double(index) / 100)
            if result != .accepted { stop = result; break }
        }
        XCTAssertEqual(stop, .limitReached("recordSizeLimit"))
        XCTAssertGreaterThan(report.samples.count, 100)
        XCTAssertLessThan(report.samples.count, 4_000)
        XCTAssertLessThanOrEqual(report.retainedSampleJSONBytes, report.limits.sampleJSONBytes)
        report.close(reason: "recordSizeLimit", at: .init(epochSeconds: start.epochSeconds + 60, uptime: 160))
        XCTAssertLessThan(try JSONEncoder().encode(report).count, 10 * 1024 * 1024)
        XCTAssertEqual(report.droppedSamples, 1)
    }
}
