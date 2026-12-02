import Foundation
import XCTest
@testable import TraceCore

final class SDKB49Tests: XCTestCase {
    private let fixtureDigest = String(repeating: "a", count: 64)
    private func parse(_ text: String) -> WizardSDKEvidence? {
        WizardSDKEvidence.parse(data: Data(text.utf8), filename: "query.nbtsdk", sha256: fixtureDigest, now: 2000)
    }
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func testRejectsUnrecognizedInvalidAndConflictingData() {
        for value in [#"{"hello":"world"}"#, #"{"powerPercent":true}"#, #"{"powerPercent":-1}"#,
                      #"{"powerPercent":100.2}"#, #"{"powerPercent":87.5}"#, #"{"currentSpeed":"NaN"}"#,
                      #"{"currentSpeed":-0.1}"#, #"{"remainingRange":1000000001}"#,
                      #"{"speedMode":""}"#, #"{"firmwareVersion":"a\u0000b"}"#,
                      #"{"powerPercent":80,"battery":81}"#, #"{"powerPercent":80,"currentSpeed":true}"#] {
            XCTAssertNil(parse(value), value)
        }
        XCTAssertNil(parse("{\"speedMode\":\"" + String(repeating: "a", count: 65) + "\"}"))
        XCTAssertNil(WizardSDKEvidence.parse(data: Data(#"{"powerPercent":50}"#.utf8), filename: "query.json", sha256: "deadbeef"))
        XCTAssertNil(WizardSDKEvidence.parse(data: Data(#"{"powerPercent":50}"#.utf8), filename: "query.json", sha256: fixtureDigest, now: .nan))
    }
    func testCanonicalFieldsKeepUnitsAndUnverifiedProvenance() throws {
        let value = try XCTUnwrap(parse(#"{"vehicleInfo":{"powerPercent":"87","battery":87,"speedMode":" Sport ","currentSpeed":3.5,"totalRange":1234.5,"remainingRange":25,"firmwareVersion":"v1","units":"provider-specific"}}"#))
        XCTAssertEqual(value.powerPercent, 87)
        XCTAssertEqual(value.speedMode, "Sport")
        XCTAssertEqual(value.currentSpeed, 3.5)
        XCTAssertEqual(value.rawKeyCount, 8)
        XCTAssertEqual(value.recognizedFieldCount, 6)
        XCTAssertEqual(value.unrecognizedFieldCount, 1)
        XCTAssertEqual(value.sourceValidation, "userProvidedUnverified")
        XCTAssertTrue(value.isConsistent())
        XCTAssertFalse(value.isConsistent(requiringOriginal: true))
        XCTAssertEqual(try JSONDecoder().decode(WizardSDKEvidence.self, from: JSONEncoder().encode(value)), value)
    }
    func testOriginalRetentionDuplicateAndInvalidCleanup() throws {
        let root = try folder(), id = UUID()
        let store = LocalCaptureStore(root: root.appendingPathComponent("originals"))
        let source = root.appendingPathComponent("private-vehicle-name.nbtsdk")
        let bytes = Data(#"{"powerPercent":42,"firmwareVersion":"v2"}"#.utf8)
        try bytes.write(to: source)
        let value = try store.retainSDKEvidence(source, for: id, now: 2000)
        let receipt = try XCTUnwrap(value.originalReceipt)
        XCTAssertTrue(value.isConsistent(requiringOriginal: true))
        XCTAssertNotEqual(value.filename, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: store.verifiedOriginal(receipt, for: id)), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertThrowsError(try store.retainSDKEvidence(source, for: id, excludingHashes: [value.sha256], now: 2001)) {
            guard case LocalCaptureStore.Failure.duplicateEvidence = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        let invalid = root.appendingPathComponent("invalid.json")
        try Data(#"{"hello":"world"}"#.utf8).write(to: invalid)
        XCTAssertThrowsError(try store.retainSDKEvidence(invalid, for: id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory(id).path), [receipt.filename])
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalid.path))
        try Data(#"{"powerPercent":43}"#.utf8).write(to: store.directory(id).appendingPathComponent(receipt.filename))
        XCTAssertThrowsError(try store.verifiedOriginal(receipt, for: id))
    }
    func testRejectsOversizeEmptyAndSymlinkSources() throws {
        let root = try folder(), store = LocalCaptureStore(root: try folder()), id = UUID()
        let large = root.appendingPathComponent("large.json"), empty = root.appendingPathComponent("empty.nbtsdk")
        try Data(repeating: 0x20, count: 1_048_577).write(to: large)
        try Data().write(to: empty)
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: large)
        for source in [large, empty, link] { XCTAssertThrowsError(try store.retainSDKEvidence(source, for: id)) }
    }
    func testLegacyMetadataIsRetainedWithoutInventedOriginal() throws {
        let legacy = WizardSDKEvidence(filename: "old.json", importedAtUnix: 1000, sha256: fixtureDigest, bytes: 20, rawKeyCount: 1)
        let restored = try JSONDecoder().decode(WizardSDKEvidence.self, from: JSONEncoder().encode(legacy))
        XCTAssertTrue(restored.isConsistent(requiringOriginal: true))
        XCTAssertNil(restored.sourceValidation)
        XCTAssertNil(restored.originalReceipt)
        var invalid = restored; invalid.sourceValidation = "official"
        XCTAssertFalse(invalid.isConsistent())
    }
    func testFullLegacyListCanAttachOriginalWithoutAddingNinthEntry() throws {
        let root = try folder(), id = UUID(), store = LocalCaptureStore(root: try folder())
        let file = root.appendingPathComponent("query.json")
        try Data(#"{"powerPercent":55}"#.utf8).write(to: file)
        let retained = try store.retainSDKEvidence(file, for: id)
        var legacy = retained
        legacy.parserSchemaVersion = nil; legacy.sourceValidation = nil; legacy.recognizedFieldCount = nil
        legacy.unrecognizedFieldCount = nil; legacy.originalReceipt = nil
        var full = (0..<8).map { _ in WizardSDKEvidence(filename: "old.json", importedAtUnix: 1000, sha256: fixtureDigest, bytes: 20, rawKeyCount: 1) }
        full[3] = legacy
        XCTAssertEqual(WizardSDKImportPolicy.capacity(evidence: full, originals: 0), 8)
        XCTAssertEqual(WizardSDKImportPolicy.replacementIndex(for: retained.sha256, in: full), 3)
        let upgraded = try store.retainSDKEvidence(file, for: UUID(), allowedHashes: [legacy.sha256])
        full[3] = upgraded
        XCTAssertEqual(full.count, 8)
        XCTAssertEqual(WizardSDKImportPolicy.capacity(evidence: full, originals: 1), 7)
        XCTAssertThrowsError(try store.retainSDKEvidence(file, for: UUID(), allowedHashes: [fixtureDigest]))
        XCTAssertEqual(WizardSDKImportPolicy.capacity(evidence: full, originals: 16), 0)
    }
}
