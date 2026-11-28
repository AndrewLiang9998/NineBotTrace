import Foundation
import XCTest
@testable import TraceCore

final class IntegrationB49Tests: XCTestCase {
    private func frame(_ type: UInt8, _ cid: UInt16, _ body: [UInt8], epoch: UInt32, micros: UInt32 = 0) -> Data {
        func le(_ value: UInt16) -> [UInt8] { [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)] }
        func be(_ value: UInt32) -> [UInt8] { [24,16,8,0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        let acl = le(0x2040) + le(UInt16(body.count + 4)) + le(UInt16(body.count)) + le(cid) + body
        return Data(be(UInt32(9 + acl.count)) + be(epoch) + be(micros) + [type] + acl)
    }
    func testSwiftReportOriginalsAndDesktopFixture() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = WizardDraft(startedWall: 1000, startedUptime: 100)
        draft.step = WizardStep.done.rawValue; draft.outcome = .missing
        draft.timeline = [(0.0,WizardStage.baselineStart),(8,.baselineDone),(20,.leftForeground),(30,.returnedForeground),(40,.userMissing),(48,.observationDone)].map {
            .init(epochSeconds: 1000 + $0.0, elapsedSeconds: $0.0, stage: $0.1)
        }
        let snapshot = WizardInterfaceSnapshot(wifiEn0Present: true, wifiEn0Prefix: "192.168.1.x", hotspotBridgePresent: false, activeIPv4Interfaces: ["en0"])
        draft.before = .init(network: .unknownWiFiIdentity, likelyBroadcastCount: 0, bluetoothAvailable: true, bleWindow: BLEWindowCounter().snapshot(status: .completed, seconds: 8), interfaces: snapshot)
        draft.after = draft.before
        draft.vehicleProfile = .init(series: .mmax, modelNote: "synthetic", firmwareNote: "test", dashboardSize: .fiveInch, supportsProjection: true)
        var stats = WizardBLEBroadcastStats()
        stats.record(rssi: -60, connectable: true, hasLocalName: false, hasManufacturerData: true, hasServiceUUIDs: false, hasServiceData: false)
        draft.bleBroadcastStats = stats
        var operation = WizardOperationEvidence()
        operation.inputTransition(at: 0, reason: .baseline)
        operation.inputTransition(at: 8, reason: .active)
        let source = try XCTUnwrap(operation.registerInputSource(channel: .gameController, elements: ["dpad.up"], available: 1))
        operation.observePublicInput(element: "dpad.up", phase: .down, elapsed: 12, processed: 12.01, channel: .gameController, sourceID: source, value: 1)
        operation.observePublicInput(element: "dpad.up", phase: .up, elapsed: 12.2, processed: 12.21, channel: .gameController, sourceID: source, value: 0)
        operation.inputTransition(at: 20, reason: .background)
        operation.inputTransition(at: 30, reason: .active)
        operation.inputTransition(at: 40, reason: .afterObservation)
        operation.closeInputCapture(at: 48)
        operation.inputProbe = .init(controllerCount: 1, keyboardStatus: .absent, marks: [.init(elapsedSeconds: 12, expected: .up)])
        var media=B50MediaCapture()
        media.record(.observing,at:8,routes:["bluetoothA2DP"],volumeLevel:0.5)
        media.record(.testStarted,at:9)
        media.record(.seekForward,at:12,seekPhase:"begin")
        media.record(.seekForward,at:13,seekPhase:"end")
        media.record(.skipBackward,at:14,skipSeconds:5)
        media.record(.volume,at:15,before:0.5,after:0.6)
        media.record(.testStopped,at:16)
        operation.mediaCapture=media
        draft.operationEvidence = operation
        let store = LocalCaptureStore(root: root.appendingPathComponent("retained"))
        let sdk = root.appendingPathComponent("synthetic-query.nbtsdk")
        try Data(#"{"powerPercent":80,"currentSpeed":0,"firmwareVersion":"synthetic-v1"}"#.utf8).write(to: sdk)
        let evidence = try store.retainSDKEvidence(sdk, for: draft.id, now: 1050)
        let sdkReceipt = try XCTUnwrap(evidence.originalReceipt)
        draft.sdkEvidence = [evidence]; draft.localLogs = [sdkReceipt]
        draft.logChecks = [.init(structure: .notInspected, records: nil, fileBytes: sdkReceipt.bytes)]
        let log = root.appendingPathComponent("synthetic.pklg")
        let data = frame(2, 1, [2,1,4,0,0x13,0,0x40,0], epoch: 1011)
            + frame(3, 1, [3,1,8,0,0x41,0,0x40,0,0,0,0,0], epoch: 1011, micros: 500000)
            + frame(3, 0x40, [0xa1,1,4], epoch: 1012, micros: 50000)
            + frame(3, 0x40, [0xa1,1,0], epoch: 1012, micros: 250000)
        try data.write(to: log)
        let receipt = try store.retain(log, for: draft.id)
        let window = try XCTUnwrap(WizardLogWindowSpec(timeline: draft.timeline, clockValid: true, omitted: 0, marks: operation.inputProbe?.marks ?? [], inputCapture: operation.inputCapture))
        let parsed = try PKLGMetadataReader.parse(url: store.verifiedOriginal(receipt, for: draft.id), window: window)
        XCTAssertEqual(parsed.classicHID?.confirmed, 2)
        draft.localLogs.append(receipt)
        draft.logChecks?.append(.init(structure: .validRecords, records: parsed.totalRecords, fileBytes: receipt.bytes, bytesInspected: parsed.bytesInspected, classicHID: parsed.classicHID, sessionChecks: parsed.sessionChecks, protocolEvidence: parsed.protocolEvidence))
        XCTAssertTrue(draft.isValid(step: .done))
        try WizardDraftStore.writeCheckpoint(draft, root: root.appendingPathComponent("drafts"))
        let restored = try WizardDraftStore.read(root.appendingPathComponent("drafts/current.json"))
        let report = try XCTUnwrap(restored.reportJSON())
        let (summary, manifest) = try store.writeTransferEvidence(report: report, receipts: draft.localLogs, for: draft.id)
        XCTAssertEqual(try Data(contentsOf: summary), Data(report.utf8))
        XCTAssertTrue(try JSONDecoder().decode(WizardIntegrityManifest.self, from: Data(contentsOf: manifest)).valid)
        var broken = restored; broken.localLogs.removeFirst(); broken.logChecks?.removeFirst()
        XCTAssertFalse(broken.isValid(step: .done), "New SDK evidence must reference a registered original")
        if let path = ProcessInfo.processInfo.environment["NBT_FIXTURE_DIRECTORY"] {
            let output = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            for file in [summary, manifest] + (try draft.localLogs.map { try store.verifiedOriginal($0, for: draft.id) }) {
                try Data(contentsOf: file).write(to: output.appendingPathComponent(file.lastPathComponent), options: .atomic)
            }
        }
    }
}
