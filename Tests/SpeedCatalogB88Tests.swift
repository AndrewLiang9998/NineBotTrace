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
    func testManualSingleRawSelectionAlsoIncludesSummaryAndWholeGroup() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (id,_)=try makeSession(root)
        let record=try EvidenceCatalog.inspect(relativePath:"SpeedStreams-v2/"+id.uuidString+"/RawAccelerometer.jsonl",root:root,limits:.init())
        let bundle=try EvidenceCatalog.export(records:[record],applicationSupport:root,temporaryRoot:root)
        XCTAssertEqual(bundle.manifest.entries.count,SpeedStreamArchive.names.count+2)
    }
    func testManualOrphanRawSelectionKeepsOriginalsAndDeclaresMissingSummary() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (id,primary)=try makeSession(root)
        try FileManager.default.removeItem(at:root.appendingPathComponent(primary.relativePath))
        let record=try EvidenceCatalog.inspect(relativePath:"SpeedStreams-v2/"+id.uuidString+"/RawAccelerometer.jsonl",root:root,limits:.init())
        let bundle=try EvidenceCatalog.export(records:[record],applicationSupport:root,temporaryRoot:root)
        XCTAssertEqual(bundle.manifest.entries.count,SpeedStreamArchive.names.count+1)
        XCTAssertTrue(bundle.manifest.entries.allSatisfy(\.incomplete))
        XCTAssertTrue(bundle.manifest.warnings.contains { $0.contains("Missing final speed summary") })
    }
    func testCopyMustMatchPreviouslyVerifiedContentDigest() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-catalog-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let directory=root.appendingPathComponent("SessionDiagnostics-v1")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try Data("{\"source\":\"synthetic\"}".utf8).write(to:directory.appendingPathComponent("probe.json"))
        var record=try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/probe.json",root:root,limits:.init())
        record.expectedSHA256=String(repeating:"0",count:64)
        XCTAssertThrowsError(try EvidenceCatalog.export(records:[record],applicationSupport:root,temporaryRoot:root))
    }
    func testB90PairTimeoutPreservesHandshakeMetadataAndNeverClaimsRide() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b90-pair-timeout-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let id=UUID(),link=UUID(), recorder=try SpeedStreamRecorder(root:root,sessionID:id)
        // Reproduce the report's observed stage (not actual radio traffic).
        let start=100.0
        for (i,event) in ["handshakeQueued","handshakeFragmentSubmitted","handshakeFragmentSubmitted","writeSubmitted"].enumerated() {
            XCTAssertTrue(recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:link,requestID:nil,event:event,uptime:start+Double(i)*0.01,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:"payloadOmitted")))
        }
        var report=SpeedBenchmarkEvidence(id:id,createdEpoch:1000,startUptime:start)
        report.captureBuild="0.9.62-B90";report.authVerified=false
        report.markers=[.init(uptime:start,kind:"pairing",detail:"ownerConfirmed"),.init(uptime:start+24,kind:"stop",detail:"pairTimeout")]
        report.closeEvidence(at:start+24,epoch:1024,reason:"pairTimeout")
        report.streams=try recorder.finish()
        XCTAssertTrue(report.validClosed);XCTAssertTrue(report.incomplete)
        XCTAssertEqual(report.reads.count,0);XCTAssertEqual(report.streams?.metrics.counts["BluetoothTiming"],4)
        XCTAssertNil(report.rideSummary)
        try EvidenceCatalog.storeDiagnostic(report,id:id,kind:"speed",applicationSupport:root)
        let record=try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/speed-"+id.uuidString+".json",root:root,limits:.init())
        XCTAssertEqual(record.parseStatus,"parsedMetadata");XCTAssertTrue(record.incomplete)
        let bundle=try EvidenceCatalog.export(records:[record],applicationSupport:root,temporaryRoot:root)
        XCTAssertEqual(bundle.manifest.entries.count,SpeedStreamArchive.names.count+2)
        XCTAssertTrue(bundle.manifest.entries.contains{$0.originalRelativePath.hasSuffix("BluetoothTiming.jsonl") && $0.bytes>0})
        XCTAssertTrue(bundle.manifest.entries.contains{$0.originalRelativePath.hasSuffix("VehicleSpeed.jsonl") && $0.bytes==0})
        var legacy=report;legacy.captureBuild="0.9.61-B89"
        XCTAssertTrue(legacy.validClosed)
    }

}
