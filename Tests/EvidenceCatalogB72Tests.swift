import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import TraceCore

final class EvidenceCatalogB72Tests: XCTestCase {
    var temp: URL!
    var support: URL!
    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("evidence-test-\(UUID().uuidString)")
        support = temp.appendingPathComponent("ApplicationSupport")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: temp) }
    @discardableResult
    func put(_ path: String, _ data: Data) throws -> URL {
        let url = support.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url); return url
    }
    @discardableResult
    func putJSON(_ path: String, _ object: [String: Any]) throws -> URL {
        try put(path, JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    }
    func minimal(_ schema: String = "ReturnKeyLab-v2", status: String = "closed") -> [String: Any] {
        ["schema": schema, "createdEpoch": 1000, "status": status,
         "events": [], "totalEvents": 0, "droppedEvents": 0]
    }

    func testB81QuickExportUsesExactWizardAndDeduplicatesRecoveryPointer() throws {
        let id = UUID(), old = UUID()
        let object: [String: Any] = ["id": id.uuidString, "timeline": [], "step": 5, "startedWall": 1000]
        let path = "WizardDiagnostics/" + id.uuidString + ".json"
        try putJSON(path, object)
        try putJSON("WizardDiagnostics/current.json", object)
        let original = "WizardDiagnostics/Originals/" + id.uuidString + "/capture.pklg"
        try put(original, Data([1,2,3]))
        try putJSON("WizardDiagnostics/" + old.uuidString + ".json", ["id": old.uuidString, "timeline": [], "step": 5])
        let rows = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertFalse(EvidenceCatalog.visibleRecords(rows).contains { $0.relativePath == "WizardDiagnostics/current.json" })
        XCTAssertEqual(Set(EvidenceCatalog.wizardExportRecords(session: id, records: rows).map(\.relativePath)), Set([path, original]))
        XCTAssertTrue(EvidenceCatalog.wizardExportRecords(session: UUID(), records: rows).isEmpty)
        try FileManager.default.removeItem(at: support.appendingPathComponent(path))
        let recovery = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertTrue(EvidenceCatalog.visibleRecords(recovery).contains { $0.relativePath == "WizardDiagnostics/current.json" })
        XCTAssertEqual(EvidenceCatalog.wizardExportRecords(session: id, records: recovery).count, 2)
    }
    func testB81LatestIgnoresIntegritySidecars() throws {
        let url = try putJSON("ReturnKeyLab-v2/latest.json", minimal())
        let sidecar = try putJSON("GATTObservations/a.jsonl.sha256.json", ["expectedSHA256": "test"])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: url.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2000)], ofItemAtPath: sidecar.path)
        let rows = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertEqual(EvidenceCatalog.latestExportRecords(rows).map(\.name), ["latest.json"])
    }

    func testReadOnlyInventoryDistinguishesZeroUnknownCorruptAndUnrelated() throws {
        let raw = Data([0, 1, 2, 3])
        try put("WizardDiagnostics/Originals/session/raw.pklg", raw)
        try put("Unrelated/private.json", Data("{}".utf8))
        let broken = try put("ReturnKeyLab-v2/broken.json", Data("{broken".utf8))
        try putJSON("ReturnKeyLab-v2/zero.json", minimal())
        let result = try EvidenceCatalog.scan(applicationSupport: support)
        XCTAssertEqual(result.records.count, 3)
        let zero = try XCTUnwrap(result.records.first { $0.name == "zero.json" })
        XCTAssertEqual(zero.eventCount, 0); XCTAssertFalse(zero.incomplete)
        let original = try XCTUnwrap(result.records.first { $0.name == "raw.pklg" })
        XCTAssertNil(original.eventCount); XCTAssertEqual(original.parseStatus, "originalOnly")
        let bad = try XCTUnwrap(result.records.first { $0.name == "broken.json" })
        XCTAssertNil(bad.eventCount); XCTAssertEqual(bad.parseStatus, "invalid"); XCTAssertTrue(bad.incomplete)
        XCTAssertEqual(try Data(contentsOf: broken), Data("{broken".utf8))
    }

    func testStrictJSONRejectsDuplicateEscapedKeysNonfiniteAndBadCounts() throws {
        for (index, text) in ["{\"schema\":\"x\",\"sche\\u006da\":\"y\"}",
                              "{\"value\":NaN}", "{\"value\":1e999}",
                              "{\"schema\":\"ReturnKeyLab-v2\",\"createdEpoch\":1000,\"status\":\"closed\",\"events\":[],\"totalEvents\":true,\"droppedEvents\":0}"].enumerated() {
            try put("ReturnKeyLab-v2/bad\(index).json", Data(text.utf8))
        }
        let rows = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0.parseStatus == "invalid" && $0.eventCount == nil && $0.incomplete })
    }

    func testSurveyLossAndRecordingAreVisibleWithoutRFClaim() throws {
        var radio: [String: Any] = ["schema": "RadioSurvey-v1", "createdEpoch": 1000,
            "status": "closed", "samples": [["id": 1]], "totalTargetCallbacks": 2,
            "droppedSamples": 1, "truncatedPayloadBytes": 3]
        try putJSON("RadioSurvey-v1/dropped.json", radio)
        radio["droppedSamples"] = 0; radio["totalTargetCallbacks"] = 1
        radio["truncatedPayloadBytes"] = 0; radio["status"] = "recording"
        try putJSON("RadioSurvey-v1/ongoing.json", radio)
        try putJSON("ProjectionSurvey-v1/interrupted.json", minimal("ProjectionSurvey-v1", status: "interrupted"))
        let rows = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertEqual(rows.count, 3); XCTAssertTrue(rows.allSatisfy(\.incomplete))
        XCTAssertEqual(rows.first { $0.name == "dropped.json" }?.eventCount, 1)
        XCTAssertEqual(rows.first { $0.name == "dropped.json" }?.omittedEvents, 1)
        XCTAssertTrue(rows.first { $0.name == "dropped.json" }?.notes.contains(where: { $0.contains("unknown") }) == true)
    }

    func testInventoryCapsAndSymbolicLinksAreExplicit() throws {
        for number in 0..<3 { try put("EvidenceImports-v1/\(number).pklg", Data([1])) }
        var limits = EvidenceCatalog.Limits(); limits.maxRecords = 1
        let limited = try EvidenceCatalog.scan(applicationSupport: support, limits: limits)
        XCTAssertEqual(limited.records.count, 1); XCTAssertGreaterThan(limited.omittedRecords, 0)
        XCTAssertTrue(limited.warnings.contains(where: { $0.contains("lower bound") }))
        try FileManager.default.createSymbolicLink(at: support.appendingPathComponent("ReturnKeyLab-v2"), withDestinationURL: temp)
        let result = try EvidenceCatalog.scan(applicationSupport: support)
        XCTAssertGreaterThan(result.unreadableFiles, 0)
        XCTAssertTrue(result.warnings.contains(where: { $0.contains("Rejected source") }))
    }

    func testRetainOriginalStreamsBytesAndCreatesUniqueReceipts() throws {
        let data = Data((0..<2_200_000).map { UInt8($0 % 251) })
        let external = temp.appendingPathComponent("test.pklg")
        try data.write(to: external)
        let first = try EvidenceCatalog.retainExternal(from: external, applicationSupport: support)
        let second = try EvidenceCatalog.retainExternal(from: external, applicationSupport: support)
        XCTAssertNotEqual(first.relativePath, second.relativePath)
        XCTAssertNil(first.eventCount); XCTAssertEqual(first.bytes, Int64(data.count))
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent(first.relativePath)), data)
        XCTAssertEqual(try Data(contentsOf: external), data)
        let receipt = try JSONDecoder().decode(EvidenceCatalog.ImportReceipt.self,
            from: Data(contentsOf: support.appendingPathComponent(first.relativePath + ".import.json")))
        XCTAssertEqual(receipt.originalName, "test.pklg")
        XCTAssertEqual(receipt.sha256, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    func testImportRejectsSymlinkEmptyOversizeAndUnsupportedWithoutResidualCopies() throws {
        let source = temp.appendingPathComponent("sample.pcapng")
        try Data([1, 2, 3]).write(to: source)
        var limits = EvidenceCatalog.Limits(); limits.maxFileBytes = 2
        XCTAssertThrowsError(try EvidenceCatalog.retainExternal(from: source, applicationSupport: support, limits: limits))
        let link = temp.appendingPathComponent("link.pklg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try EvidenceCatalog.retainExternal(from: link, applicationSupport: support))
        let bad = temp.appendingPathComponent("bad.exe"); try Data([1]).write(to: bad)
        XCTAssertThrowsError(try EvidenceCatalog.retainExternal(from: bad, applicationSupport: support))
        try Data().write(to: source)
        XCTAssertThrowsError(try EvidenceCatalog.retainExternal(from: source, applicationSupport: support))
        XCTAssertTrue(try EvidenceCatalog.scan(applicationSupport: support).records.isEmpty)
    }

    func testChineseDuplicateImportNamesAreDisplayOnlyNeverOverwriteAndKeepReceipts() throws {
        let original = temp.appendingPathComponent("返回键原件.import.json")
        try Data("{\"first\":1}".utf8).write(to: original)
        let first = try EvidenceCatalog.retainExternal(from: original, applicationSupport: support)
        try Data("{\"second\":2}".utf8).write(to: original)
        let second = try EvidenceCatalog.retainExternal(from: original, applicationSupport: support)
        XCTAssertEqual(first.name, "返回键原件.import.json"); XCTAssertEqual(second.name, first.name)
        XCTAssertNotEqual(first.relativePath, second.relativePath)
        XCTAssertEqual(try String(contentsOf: support.appendingPathComponent(first.relativePath)), "{\"first\":1}")
        XCTAssertEqual(try String(contentsOf: support.appendingPathComponent(second.relativePath)), "{\"second\":2}")
        let records = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertEqual(records.filter { $0.name == "返回键原件.import.json" }.count, 2)
        // Display suffix must not cause the actual companion receipt to be skipped.
        let result = try EvidenceCatalog.export(records: [first, second], applicationSupport: support, temporaryRoot: temp)
        XCTAssertEqual(result.manifest.entries.count, 4)
        XCTAssertEqual(result.manifest.entries.filter { $0.originalRelativePath.hasSuffix(".import.json") }.count, 2)
        var receipt = try EvidenceCatalog.strictJSONObject(Data(contentsOf: support.appendingPathComponent(first.relativePath + ".import.json")))
        receipt["relativePath"] = second.relativePath
        try JSONSerialization.data(withJSONObject: receipt).write(to: support.appendingPathComponent(first.relativePath + ".import.json"))
        XCTAssertEqual(try EvidenceCatalog.scan(applicationSupport: support).records.first { $0.relativePath == first.relativePath }?.name, "original.json")
        XCTAssertEqual(EvidenceCatalog.safeDisplayName("返回\n键.pklg"), "返回键.pklg")
        XCTAssertNil(EvidenceCatalog.safeDisplayName("../外部.pklg"))
    }

    func testExportIsIndependentKeepsHierarchyAndAutomaticallyIncludesGATTSidecar() throws {
        let bytes = Data("{\"type\":\"notification\"}\n".utf8)
        let source = try put("GATTObservations/same.jsonl", bytes)
        try putJSON("GATTObservations/same.jsonl.sha256.json", ["expectedSHA256": "test"])
        try put("WizardDiagnostics/Originals/id/same.jsonl", bytes)
        let rows = try EvidenceCatalog.scan(applicationSupport: support).records
        let selected = try XCTUnwrap(rows.first { $0.relativePath == "GATTObservations/same.jsonl" })
        let result = try EvidenceCatalog.export(records: [selected], applicationSupport: support, temporaryRoot: temp)
        XCTAssertEqual(result.manifest.entries.count, 2)
        XCTAssertEqual(result.manifest.omittedRecords, 1)
        XCTAssertFalse(result.manifest.physicalKeyConfirmed)
        XCTAssertEqual(try Data(contentsOf: result.directory.appendingPathComponent("evidence/" + selected.relativePath)), bytes)
        try Data("changed".utf8).write(to: source)
        XCTAssertEqual(try Data(contentsOf: result.directory.appendingPathComponent("evidence/" + selected.relativePath)), bytes)
        for entry in result.manifest.entries {
            let raw = try Data(contentsOf: result.directory.appendingPathComponent(entry.relativePath))
            XCTAssertEqual(entry.sha256, SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined())
        }
        let decoded = try JSONDecoder().decode(EvidenceCatalog.Manifest.self, from: Data(contentsOf: result.manifestURL))
        XCTAssertEqual(decoded.schema, "EvidenceBundle-v1")
    }

    func testExportRejectsChangedSelectionTraversalAndInsufficientBudget() throws {
        let file = try put("EvidenceImports-v1/one.pklg", Data([1, 2, 3]))
        var row = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support).records.first)
        var limits = EvidenceCatalog.Limits(); limits.maxExportBytes = 2
        XCTAssertThrowsError(try EvidenceCatalog.export(records: [row], applicationSupport: support, temporaryRoot: temp, limits: limits))
        row.relativePath = "EvidenceImports-v1/../../one.pklg"
        XCTAssertThrowsError(try EvidenceCatalog.export(records: [row], applicationSupport: support, temporaryRoot: temp))
        row = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support).records.first)
        try Data([3, 2, 1]).write(to: file)
        XCTAssertThrowsError(try EvidenceCatalog.export(records: [row], applicationSupport: support, temporaryRoot: temp))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: temp.path).contains { $0.hasPrefix("NineBotTrace-Evidence-") })
    }

    func testJSONLBoundedPrefixAndMalformedCountsCannotBecomeComplete() throws {
        let text = "{\"type\":\"session_start\",\"epochSeconds\":1000}\n{\"type\":\"notification\"}\n{\"type\":\"notification\"}\n"
        try put("GATTObservations/a.jsonl", Data(text.utf8))
        var limits = EvidenceCatalog.Limits(); limits.maxJSONLLines = 2
        let partial = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support, limits: limits).records.first)
        XCTAssertEqual(partial.parseStatus, "limited"); XCTAssertTrue(partial.incomplete)
        XCTAssertEqual(partial.eventCount, 1); XCTAssertEqual(partial.countBasis, "parsedPrefixRecords")
        try put("GATTObservations/b.jsonl", Data("{\"type\":\"notification\"}\nBAD\n".utf8))
        let invalid = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support).records.first { $0.name == "b.jsonl" })
        XCTAssertEqual(invalid.parseStatus, "invalid"); XCTAssertNil(invalid.eventCount)
    }

    func testAggregateParsingBudgetStillListsOriginalsAndUnknownCounts() throws {
        for n in 0..<3 { try putJSON("ReturnKeyLab-v2/\(n).json", minimal()) }
        let oneSize = try Data(contentsOf: support.appendingPathComponent("ReturnKeyLab-v2/0.json")).count
        var limits = EvidenceCatalog.Limits(); limits.maxInventoryParseBytes = Int64(oneSize)
        let inventory = try EvidenceCatalog.scan(applicationSupport: support, limits: limits)
        XCTAssertEqual(inventory.records.count, 3)
        XCTAssertEqual(inventory.records.filter { $0.eventCount == 0 }.count, 1)
        XCTAssertEqual(inventory.records.filter { $0.eventCount == nil && $0.parseStatus == "limited" }.count, 2)
        XCTAssertTrue(inventory.warnings.contains { $0.contains("parsing byte budget") })
    }

    func testBlankLinesAreAlsoBoundedAndBrokenSourceSymlinkIsVisible() throws {
        try put("GATTObservations/blank.jsonl", Data(String(repeating: "\n", count: 10).utf8))
        var limits = EvidenceCatalog.Limits(); limits.maxJSONLLines = 2
        XCTAssertEqual(try EvidenceCatalog.scan(applicationSupport: support, limits: limits).records.first?.parseStatus, "limited")
        try FileManager.default.createSymbolicLink(at: support.appendingPathComponent("RadioSurvey-v1"),
                                                   withDestinationURL: temp.appendingPathComponent("missing"))
        let inventory = try EvidenceCatalog.scan(applicationSupport: support)
        XCTAssertGreaterThan(inventory.unreadableFiles, 0)
        XCTAssertTrue(inventory.warnings.contains { $0.contains("symbolic link") })
    }

    func testLegacyB68ContextIsPreservedWithoutRestoringItsInference() throws {
        let object: [String: Any] = ["timeline": [["stage": "manual-mark"]], "omittedEvents": 0,
            "operationEvidence": ["returnKeyContext": ["buttonMaskCount": 23, "mouseMoveCount": 8]]]
        let url = try putJSON("WizardDiagnostics/old.json", object)
        let original = try Data(contentsOf: url)
        let row = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support).records.first)
        XCTAssertEqual(row.eventCount, 1)
        XCTAssertTrue(row.notes.contains { $0.contains("B68") && $0.contains("not validated") })
        let bundle = try EvidenceCatalog.export(records: [row], applicationSupport: support, temporaryRoot: temp)
        XCTAssertEqual(try Data(contentsOf: bundle.directory.appendingPathComponent("evidence/" + row.relativePath)), original)
        XCTAssertFalse(bundle.manifest.physicalKeyConfirmed)
    }

    func testExportRejectsPortableCaseCollisions() throws {
        try put("EvidenceImports-v1/A.pklg", Data([1]))
        try put("EvidenceImports-v1/a.pklg", Data([2]))
        let records = try EvidenceCatalog.scan(applicationSupport: support).records
        guard records.count == 2 else { throw XCTSkip("Filesystem already prevents case-distinct filenames") }
        XCTAssertThrowsError(try EvidenceCatalog.export(records: records, applicationSupport: support, temporaryRoot: temp))
    }

    func testB58LegacyGATTDirectoryAndPartialKeepOriginalSchemaWithoutModernSemantics() throws {
        // Field names and payload encoding match B58 Candidate's Codable event.
        let lines = [
            "{\"sequence\":1,\"elapsedSeconds\":0,\"epochSeconds\":1000,\"kind\":\"session_start\",\"detail\":\"0.9.30-B58\"}",
            "{\"sequence\":2,\"elapsedSeconds\":1,\"epochSeconds\":1001,\"kind\":\"notification\",\"service\":\"180F\",\"characteristic\":\"2A19\",\"slot\":\"00000000-0000-0000-0000-000000000001\",\"payload\":\"3q2+7w==\"}",
            "{\"sequence\":3,\"elapsedSeconds\":2,\"epochSeconds\":1002,\"kind\":\"session_end\",\"detail\":\"user\"}"
        ]
        let finalBytes = Data((lines.joined(separator: "\n") + "\n").utf8)
        let partialBytes = Data((lines.prefix(2).joined(separator: "\n") + "\n").utf8)
        try put("NineBotTraceGATT/final.jsonl", finalBytes)
        try put("NineBotTraceGATT/interrupted.partial.jsonl", partialBytes)
        let records = try EvidenceCatalog.scan(applicationSupport: support).records
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.allSatisfy { $0.source == "NineBotTraceGATT" && $0.category == "legacyGATT" })
        XCTAssertEqual(records.first { $0.name == "final.jsonl" }?.eventCount, 3)
        let partial = try XCTUnwrap(records.first { $0.name == "interrupted.partial.jsonl" })
        XCTAssertTrue(partial.incomplete); XCTAssertEqual(partial.eventCount, 2)
        XCTAssertEqual(partial.countBasis, "retainedLegacyJSONLRecords")
        XCTAssertTrue(partial.notes.contains { $0.contains("Modern GATT") && $0.contains("do not apply") })
        let exported = try EvidenceCatalog.export(records: records, applicationSupport: support, temporaryRoot: temp)
        XCTAssertEqual(exported.manifest.entries.count, 2)
        XCTAssertFalse(exported.manifest.warnings.contains { $0.contains(".sha256.json") })
        XCTAssertEqual(try Data(contentsOf: exported.directory.appendingPathComponent("evidence/NineBotTraceGATT/final.jsonl")), finalBytes)
        XCTAssertEqual(try Data(contentsOf: exported.directory.appendingPathComponent("evidence/NineBotTraceGATT/interrupted.partial.jsonl")), partialBytes)
        XCTAssertFalse(exported.manifest.physicalKeyConfirmed)
    }

    func testImportedB66ReturnLabV1StaysOriginalOnlyWithUnknownCount() throws {
        let original = temp.appendingPathComponent("ninebot-return-lab-v1.json")
        let bytes = Data("{\"schema\":\"ReturnKeyLab-v1\",\"tool\":\"NineBotTrace-ReturnKeyLab-0.9.38-B66\",\"groups\":[],\"events\":[{\"id\":1,\"epochSeconds\":1700000001,\"uptimeSeconds\":12345,\"channel\":\"uiKey\",\"phase\":\"began\",\"code\":41,\"groupId\":\"g\"}],\"omittedEvents\":3}".utf8)
        try bytes.write(to: original)
        let retained = try EvidenceCatalog.retainExternal(from: original, applicationSupport: support)
        let record = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support).records.first { $0.id == retained.id })
        XCTAssertEqual(record.category, "externalOriginal")
        XCTAssertEqual(record.parseStatus, "originalOnly")
        XCTAssertNil(record.eventCount); XCTAssertNil(record.countBasis)
        XCTAssertTrue(record.notes.contains { $0.contains("unsupported schema") && $0.contains("No event count inferred") })
        let exported = try EvidenceCatalog.export(records: [record], applicationSupport: support, temporaryRoot: temp)
        XCTAssertEqual(try Data(contentsOf: exported.directory.appendingPathComponent("evidence/" + record.relativePath)), bytes)
        XCTAssertFalse(exported.manifest.physicalKeyConfirmed)
    }

    func testCancelledExportAndImportDoNotCreateArtifacts() async throws {
        let source = try put("EvidenceImports-v1/one.pklg", Data([1, 2, 3]))
        let row = try XCTUnwrap(EvidenceCatalog.scan(applicationSupport: support).records.first)
        let support = self.support!, temp = self.temp!
        let (start, signal) = AsyncStream<Void>.makeStream()
        let task = Task.detached {
            for await _ in start { break }
            return try EvidenceCatalog.export(records: [row], applicationSupport: support, temporaryRoot: temp)
        }
        task.cancel(); signal.finish()
        do { _ = try await task.value; XCTFail("cancelled export succeeded") } catch is CancellationError {} catch { XCTFail("Unexpected \(error)") }
        XCTAssertEqual(try Data(contentsOf: source), Data([1, 2, 3]))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: temp.path).contains { $0.hasPrefix("NineBotTrace-Evidence-") })
        let (importStart, importSignal) = AsyncStream<Void>.makeStream()
        let importer = Task.detached {
            for await _ in importStart { break }
            return try EvidenceCatalog.retainExternal(from: source, applicationSupport: support)
        }
        importer.cancel(); importSignal.finish()
        do { _ = try await importer.value; XCTFail("cancelled import succeeded") } catch is CancellationError {} catch { XCTFail("Unexpected \(error)") }
        XCTAssertEqual(try EvidenceCatalog.scan(applicationSupport: support).records.count, 1)
    }
}
