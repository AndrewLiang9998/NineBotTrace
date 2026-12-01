import Foundation
import XCTest
@testable import TraceCore

final class B95RoundTripTests: XCTestCase {
    func testProductionRecorderToDesktopStrictAnalysis() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), link = UUID(), stage = UUID()
        var limits = SpeedStreamRecorder.Limits()
        limits.segmentRecords = 2
        let recorder = try SpeedStreamRecorder(root: root, sessionID: id, limits: limits,
            metadata: .init(sessionID: id, captureBuild: "0.9.67-B95", createdEpoch: 1000, startUptime: 10, mode: "speed"))
        let begin = SpeedCaptureWindow(windowID: stage, linkID: link, stage: "ride", targetHz: 5,
                                       event: "speedWindowBegin", uptime: 10)
        XCTAssertTrue(recorder.append("BluetoothTiming", begin))
        let p = SpeedVehicleProfile.mmax2
        for i in 1...5 {
            let queued = 10 + Double(i)/5, submitted = queued + 0.001, received = queued + 0.004
            var row = SpeedReadObservation(id: i, stage: "ride", targetHz: 5, register: p.speedRegister, queuedUptime: queued)
            row.firstSubmittedUptime = submitted
            row.submittedUptime = submitted
            row.chunks = 1
            row.receivedUptime = received
            row.source = p.board
            row.destination = p.phone
            row.command = 4
            row.raw = [200, 0]
            row.value = p.decode(source: p.board, destination: p.phone, command: 4, register: p.speedRegister,
                                 payload: [200, 0], expectedRegister: p.speedRegister, replyCommand: nil)
            row.result = "accepted"
            row.wireGeneration = 0
            row.wireCounter = UInt16(i)
            row.firstNotificationUptime = received
            row.linkID = link
            row.handledUptime = received + 0.001
            row.stageRunID = stage
            row.profileID = p.id
            row.unit = "km/h"
            row.associationConfidence = "localUnconfirmed"
            let request = SpeedBLEPacketEvidence(linkID: link, direction: "tx", event: "telemetryRequest", uptime: queued,
                firstReceiptUptime: nil, decodedUptime: nil, requestID: i, register: p.speedRegister, command: 1,
                wire: nil, plaintext: [90,165,1,p.phone,p.board,1,p.speedRegister,2], fragments: nil, byteCount: 14, detail: nil, profileID: p.id)
            let bytes = [UInt8](arrayLiteral: 90,165,2) + Array(repeating: UInt8(0), count: 10) + [0, UInt8(i)]
            let reply = SpeedBLEPacketEvidence(linkID: link, direction: "rx", event: "telemetryFrame", uptime: received,
                firstReceiptUptime: received, decodedUptime: received + 0.0001, requestID: i, register: p.speedRegister,
                command: 4, wire: bytes, plaintext: [90,165,2,p.board,p.phone,4,p.speedRegister,200,0],
                fragments: [.init(notification: UInt64(i), offset: 0, bytes: bytes, receivedUptime: received)],
                byteCount: bytes.count, detail: nil, profileID: p.id)
            XCTAssertTrue(recorder.append("VehicleBLEPackets", request))
            XCTAssertTrue(recorder.append("VehicleBLEPackets", reply))
            XCTAssertTrue(recorder.append("VehicleSpeed", row))
        }
        XCTAssertTrue(recorder.append("BluetoothTiming", begin.ended(at: 12)))
        let manifest = try recorder.finish()
        XCTAssertEqual(manifest.schema, "SpeedStreams-v3")
        let tools = ProcessInfo.processInfo.environment["NBT_TOOLS_DIRECTORY"].map(URL.init(fileURLWithPath:))
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tools")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", tools.appendingPathComponent("analyze_b95_speed.py").path,
            root.appendingPathComponent(SpeedStreamArchive.folder).appendingPathComponent(id.uuidString).path]
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        let groups = try XCTUnwrap(report["groups"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 1)
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group["accepted"] as? Int, 5, "\(group)")
        XCTAssertEqual(group["fullWindowReplyHz"] as? Double, 2.5)
        XCTAssertTrue(group["preciseVehicleRTT"] is NSNull)
        XCTAssertEqual(report["durabilityRatio"] as? Double, 1.0)
    }
}
