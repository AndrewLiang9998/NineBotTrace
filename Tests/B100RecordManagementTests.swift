import Foundation
import XCTest
@testable import TraceCore

final class B100RecordManagementTests: XCTestCase {
    private func fixture(_ work: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trace-b100-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try work(root)
    }
    @discardableResult private func put(_ path: String, at root: URL, text: String = "{}") throws -> URL {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }
    private func groups(_ root: URL, pending: Set<UUID> = [], copy: String? = nil) throws -> [EvidenceCatalog.DeletionGroup] {
        EvidenceCatalog.deletionGroups(try EvidenceCatalog.managementInventory(applicationSupport: root), root: root, pendingSpeedIDs: pending, protectedCopy: copy)
    }
    func testSingleAndMultipleSelection() throws {
        try fixture { root in
            let a = try put("SessionDiagnostics-v1/a.json", at: root), b = try put("SessionDiagnostics-v1/b.json", at: root), c = try put("SessionDiagnostics-v1/c.json", at: root)
            let first = try XCTUnwrap(groups(root).first { $0.id.hasSuffix("/a.json") })
            let r = try EvidenceCatalog.deleteConfirmed([first], applicationSupport: root)
            XCTAssertEqual(r.deletedGroups, 1); XCTAssertEqual(r.deletedFiles, 1); XCTAssertEqual(r.deletedBytes, 2)
            XCTAssertFalse(FileManager.default.fileExists(atPath: a.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: b.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: c.path))
            let r2 = try EvidenceCatalog.deleteConfirmed(groups(root), applicationSupport: root)
            XCTAssertEqual(r2.deletedFiles, 2); XCTAssertTrue(try groups(root).isEmpty)
        }
    }
    func testSpeedSummaryStreamsAndManifest() throws {
        try fixture { root in
            let id = UUID().uuidString, other = UUID().uuidString
            let paths = ["SessionDiagnostics-v1/speed-\(id).json", "SpeedStreams-v2/\(id)/VehicleSpeed.jsonl", "SpeedStreams-v2/\(id)/GPS.jsonl", "SpeedStreams-v2/\(id)/Manifest.json"]
            for path in paths { try put(path, at: root) }
            let unrelated = try put("SpeedStreams-v2/\(other)/GPS.jsonl", at: root)
            let group = try XCTUnwrap(groups(root).first { $0.id == "speed:" + id })
            XCTAssertEqual(group.records.count, paths.count); XCTAssertNil(group.protectedReason)
            let result = try EvidenceCatalog.deleteConfirmed([group], applicationSupport: root)
            XCTAssertEqual(result.deletedFiles, paths.count); XCTAssertEqual(result.deletedGroups, 1); XCTAssertTrue(result.failures.isEmpty)
            for path in paths { XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("SpeedStreams-v2/" + id).path)); XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        }
    }
    func testWizardCurrentAndRecoveryProtected() throws {
        try fixture { root in
            let current = UUID().uuidString, old = UUID().uuidString
            let currentJSON = "{\"id\":\"\(current)\",\"timeline\":[],\"step\":5}"
            let oldJSON = "{\"id\":\"\(old)\",\"timeline\":[],\"step\":5}"
            let pointer = try put("WizardDiagnostics/current.json", at: root, text: currentJSON)
            try put("WizardDiagnostics/\(current).json", at: root, text: currentJSON)
            try put("WizardDiagnostics/Originals/\(current)/original.log", at: root)
            try put("WizardDiagnostics/\(old).json", at: root, text: oldJSON)
            try put("WizardDiagnostics/Originals/\(old)/original.log", at: root)
            try put("SessionDiagnostics-v1/ride-\(old).json", at: root)
            let recovery = try put("WizardDiagnostics/Recovery/original.json", at: root)
            let all = try groups(root)
            let active = try XCTUnwrap(all.first { $0.id == "wizard:" + current })
            XCTAssertNotNil(active.protectedReason); XCTAssertThrowsError(try EvidenceCatalog.deleteConfirmed([active], applicationSupport: root))
            let removable = all.filter { $0.protectedReason == nil }
            XCTAssertEqual(removable.count, 1); XCTAssertEqual(removable.first?.records.count, 3)
            let result = try EvidenceCatalog.deleteConfirmed(removable, applicationSupport: root)
            XCTAssertEqual(result.deletedFiles, 3); XCTAssertTrue(FileManager.default.fileExists(atPath: pointer.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: recovery.path))
        }
    }
    func testPendingAndTemporaryProtection() throws {
        try fixture { root in
            let id = UUID(), other = UUID()
            try put("SpeedStreams-v2/\(id.uuidString)/GPS.jsonl", at: root)
            try put("SpeedStreams-v2/\(other.uuidString)/GPS.jsonl", at: root)
            try put("SpeedRecovery-v1/\(other.uuidString).json", at: root)
            let tmp = try put("GATTObservations/recent.jsonl.tmp", at: root)
            let old = try put("GATTObservations/old.jsonl.tmp", at: root)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172800)], ofItemAtPath: old.path)
            let all = try groups(root, pending: [id])
            XCTAssertEqual(all.filter { $0.protectedReason != nil }.count, 3)
            let result = try EvidenceCatalog.deleteConfirmed(all.filter { $0.protectedReason == nil }, applicationSupport: root, pendingSpeedIDs: [id])
            XCTAssertEqual(result.deletedFiles, 1); XCTAssertFalse(FileManager.default.fileExists(atPath: old.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.path))
        }
    }
    func testB103LegacyRecoveryProtectsExactSessionOnly() throws {
        try fixture { root in
            let active = UUID(), other = UUID()
            let a = try put("SpeedStreams-v2/\(active.uuidString)/GPS.jsonl", at: root)
            let b = try put("SpeedStreams-v2/\(other.uuidString)/GPS.jsonl", at: root)
            var report = SpeedBenchmarkEvidence(id:active,createdEpoch:1000,startUptime:100)
            report.closeEvidence(at:105,epoch:1005,reason:"recoveredCheckpoint",recovery:true)
            let legacy = try SpeedRecoveryJournal.legacyFile(root:root)
            try JSONEncoder().encode(report).write(to:legacy)
            XCTAssertTrue(report.validClosed)
            let all=try groups(root)
            let protected=try XCTUnwrap(all.first{$0.id=="speed:"+active.uuidString})
            let removable=try XCTUnwrap(all.first{$0.id=="speed:"+other.uuidString})
            XCTAssertNotNil(protected.protectedReason); XCTAssertNil(removable.protectedReason)
            XCTAssertEqual(try EvidenceCatalog.deleteConfirmed([removable],applicationSupport:root).deletedFiles,1)
            XCTAssertTrue(FileManager.default.fileExists(atPath:a.path));XCTAssertFalse(FileManager.default.fileExists(atPath:b.path))
        }
    }
    func testB103CorruptLegacyIndexFailsClosed() throws {
        try fixture { root in
            let id=UUID(); _=try put("SpeedStreams-v2/\(id.uuidString)/GPS.jsonl",at:root)
            _=try put("SpeedRecovery-v1/current.json",at:root,text:"broken")
            let group=try XCTUnwrap(groups(root).first{$0.id=="speed:"+id.uuidString})
            XCTAssertNotNil(group.protectedReason)
            XCTAssertThrowsError(try EvidenceCatalog.deleteConfirmed([group],applicationSupport:root))
        }
    }
    func testImportAndGATTSidecars() throws {
        try fixture { root in
            let base = "EvidenceImports-v1/" + UUID().uuidString
            let original = try put(base + "/original.pklg", at: root)
            let receipt = try put(base + "/original.pklg.import.json", at: root)
            let hidden = try put(base + "/.unlisted", at: root)
            let raw = try put("GATTObservations/ninebot-gatt-123.jsonl", at: root), sidecar = try put("GATTObservations/ninebot-gatt-123.jsonl.sha256.json", at: root)
            let all = try groups(root)
            XCTAssertEqual(all.count, 2); XCTAssertTrue(all.allSatisfy { $0.records.count == 2 })
            let result = try EvidenceCatalog.deleteConfirmed(all, applicationSupport: root)
            XCTAssertEqual(result.deletedFiles, 4)
            for file in [original, receipt, raw, sidecar] { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.path))
        }
    }
    func testChangedOrNewCompanionRejectsEntireBatch() throws {
        try fixture { root in
            let id = UUID().uuidString
            let keep = try put("SessionDiagnostics-v1/keep.json", at: root)
            let original = try put("SpeedStreams-v2/\(id)/GPS.jsonl", at: root)
            let all = try groups(root)
            let new = try put("SpeedStreams-v2/\(id)/VehicleSpeed.jsonl", at: root)
            XCTAssertThrowsError(try EvidenceCatalog.deleteConfirmed(all, applicationSupport: root))
            XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: original.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
            let fresh = try groups(root); try Data("changed".utf8).write(to: original)
            XCTAssertThrowsError(try EvidenceCatalog.deleteConfirmed(fresh, applicationSupport: root)); XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        }
    }
    func testPreparedCopiesSeparate() throws {
        try fixture { root in
            let zip = try put("PreparedExports-v1/NineBotTrace-Evidence.zip", at: root)
            let marker = try put("PreparedExports-v1/NineBotTrace-Evidence.zip.rebuild-needed", at: root)
            let isolatedPath = "PreparedExports-v1/NineBotTrace-\(UUID().uuidString).zip"
            let isolated = try put(isolatedPath, at: root)
            let unknown = try put("PreparedExports-v1/unknown.zip", at: root)
            let source = try put("SessionDiagnostics-v1/a.json", at: root)
            XCTAssertEqual(try EvidenceCatalog.scan(applicationSupport: root).records.count, 1)
            let all = try groups(root, copy: isolatedPath)
            XCTAssertEqual(all.count, 3)
            let fixed = try XCTUnwrap(all.first { $0.id == "PreparedExports-v1/NineBotTrace-Evidence.zip" })
            XCTAssertEqual(fixed.records.count, 2)
            let protected = try XCTUnwrap(all.first { $0.id == isolatedPath }); XCTAssertNotNil(protected.protectedReason)
            XCTAssertThrowsError(try EvidenceCatalog.deleteConfirmed([protected], applicationSupport: root, protectedCopy: isolatedPath))
            let r = try EvidenceCatalog.deleteConfirmed([fixed], applicationSupport: root, protectedCopy: isolatedPath)
            XCTAssertEqual(r.deletedFiles, 2); XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path)); XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: isolated.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        }
    }
    func testSymlinkAndUnsafePath() throws {
        try fixture { root in
            let outside = try put("Unmanaged/private.json", at: root)
            let victim = try put("SessionDiagnostics-v1/victim.json", at: root)
            let selected = try XCTUnwrap(groups(root).first)
            try FileManager.default.removeItem(at: victim)
            try FileManager.default.createSymbolicLink(at: victim, withDestinationURL: outside)
            XCTAssertThrowsError(try EvidenceCatalog.deleteConfirmed([selected], applicationSupport: root))
            XCTAssertThrowsError(try EvidenceFileIO.unlinkConfirmed("SessionDiagnostics-v1/../Unmanaged/private.json", root: root, expected: "anything"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        }
    }
    func testBulkDeletionTwoRounds() throws {
        for round in 0..<2 {
            try fixture { root in
                let count = 500
                for i in 0..<count { try put("SessionDiagnostics-v1/\(round)-\(i).json", at: root) }
                let all = try groups(root); XCTAssertEqual(all.count, count)
                let selected = all.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
                let first = try EvidenceCatalog.deleteConfirmed(selected, applicationSupport: root)
                XCTAssertEqual(first.deletedFiles, count / 2); XCTAssertTrue(first.failures.isEmpty)
                let remainder = try groups(root); XCTAssertEqual(remainder.count, count / 2)
                let second = try EvidenceCatalog.deleteConfirmed(remainder, applicationSupport: root)
                XCTAssertEqual(second.deletedFiles, count / 2); XCTAssertTrue(try groups(root).isEmpty)
            }
        }
    }
}
