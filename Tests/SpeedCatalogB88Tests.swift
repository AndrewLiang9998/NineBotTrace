import Foundation
import XCTest
@testable import TraceCore

final class SpeedCatalogB88Tests: XCTestCase {
    private struct Sample: Codable, Sendable { let sequence: Int; let receivedUptime: Double }
    private func makeSession(_ root: URL) throws -> (UUID, EvidenceCatalog.Record) {
        let id=UUID(), recorder=try SpeedStreamRecorder(root:root,sessionID:id)
        XCTAssertTrue(recorder.append("RawAccelerometer",Sample(sequence:1,receivedUptime:1)))
        var report=SpeedBenchmarkEvidence(id:id,createdEpoch:1000,startUptime:1)
        report.endEpoch=1001;report.endUptime=2;report.stopReason="completed"
        report.streams=try recorder.finish()
        XCTAssertTrue(report.validClosed)
        try EvidenceCatalog.storeDiagnostic(report,id:id,kind:"speed",applicationSupport:root)
        let record=try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/speed-"+id.uuidString+".json",root:root,limits:.init())
        XCTAssertEqual(record.category,"speedBenchmark")
        return (id,record)
    }
    func testSummaryOnlyExportAutomaticallyIncludesEveryRawStream() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (id,primary)=try makeSession(root)
        let bundle=try EvidenceCatalog.export(records:[primary],applicationSupport:root,temporaryRoot:root)
        XCTAssertEqual(bundle.manifest.entries.count,SpeedStreamArchive.names.count+2)
        let records=try EvidenceCatalog.scan(applicationSupport:root).records
        let grouped=EvidenceCatalog.speedExportRecords(session:id,records:records)
        XCTAssertEqual(grouped.count,SpeedStreamArchive.names.count+2)
        XCTAssertEqual(grouped.first?.relativePath,primary.relativePath)
    }
    func testLatestRawStreamSelectsWholeSessionAndAvoidsDuplicateFiles() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (id,_)=try makeSession(root)
        var records=try EvidenceCatalog.scan(applicationSupport:root).records
        for i in records.indices { records[i].modifiedEpoch=records[i].name == "RawAccelerometer.jsonl" ? 9999:1 }
        let selected=EvidenceCatalog.latestExportRecords(records)
        XCTAssertEqual(selected.count,SpeedStreamArchive.names.count+2)
        XCTAssertTrue(selected.allSatisfy { EvidenceCatalog.speedSession(relativePath:$0.relativePath)==id })
        let bundle=try EvidenceCatalog.export(records:selected,applicationSupport:root,temporaryRoot:root)
        XCTAssertEqual(bundle.manifest.entries.count,selected.count)
    }
    func testSummaryCannotHideMissingOrTamperedCompanion() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (id,primary)=try makeSession(root)
        let file=root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString+"/RawAccelerometer.jsonl")
        try Data("{\"sequence\":99}\n".utf8).write(to:file)
        XCTAssertThrowsError(try EvidenceCatalog.export(records:[primary],applicationSupport:root,temporaryRoot:root))
    }
    func testMalformedStreamPathCannotAcquireSessionIdentity() {
        let id=UUID().uuidString
        XCTAssertNil(EvidenceCatalog.speedSession(relativePath:"SpeedStreams-v2/"+id+"/../GPS.jsonl"))
        XCTAssertNil(EvidenceCatalog.speedSession(relativePath:"SpeedStreams-v2/"+id+"/credentials.jsonl"))
        XCTAssertNil(EvidenceCatalog.speedSession(relativePath:"SpeedStreams-v2/"+id+"/GPS.json"))
        XCTAssertEqual(EvidenceCatalog.speedSession(relativePath:"SpeedStreams-v2/"+id+"/Manifest.json"),UUID(uuidString:id))
    }
    func testEntireMissingStreamDirectoryCannotBecomeSummaryOnlyExport() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (id,primary)=try makeSession(root)
        try FileManager.default.removeItem(at:root.appendingPathComponent("SpeedStreams-v2/"+id.uuidString))
        XCTAssertThrowsError(try EvidenceCatalog.export(records:[primary],applicationSupport:root,temporaryRoot:root))
    }
}
