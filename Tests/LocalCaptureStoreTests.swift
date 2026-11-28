import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import TraceCore

final class LocalCaptureStoreTests:XCTestCase {
    private var temp:URL!
    override func setUpWithError()throws {
        temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
    }
    override func tearDownWithError()throws {try FileManager.default.removeItem(at:temp)}
    func testOriginalBytesHashHistoryAndRepeatedAttachments()throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures"))
        var s=CaptureSession(kind:.authentication,context:CaptureContext(),wall:1000,uptime:100)
        let bytes=Data((0..<2_100_000).map{UInt8($0%251)})
        let source=temp.appendingPathComponent("system.tar.gz");try bytes.write(to:source)
        try store.save(s)
        let first=try store.retain(source,for:s.id),second=try store.retain(source,for:s.id)
        XCTAssertNotEqual(first.filename,second.filename)
        XCTAssertEqual(first.bytes,Int64(bytes.count))
        XCTAssertEqual(first.sha256,SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined())
        XCTAssertEqual(try Data(contentsOf:store.directory(s.id).appendingPathComponent(first.filename)),bytes)
        s.rawFiles=[first,second];try store.save(s)
        XCTAssertEqual(try store.load(s.id),s)
        let another=CaptureSession(kind:.startup,context:CaptureContext(),wall:2000,uptime:1100)
        try store.save(another)
        XCTAssertEqual(try store.sessionInventory().sessions.map(\.id),[another.id,s.id])
        XCTAssertEqual(try Data(contentsOf:source),bytes)
    }
    func testSpecialistTransferExcludesUnregisteredAndRejectsTamperedFiles() throws {
        let store = LocalCaptureStore(root: temp.appendingPathComponent("captures"))
        var s = CaptureSession(kind: .startup, context: CaptureContext(), wall: 1000, uptime: 100)
        XCTAssertTrue(s.record(.interrupted, wall: 1001, uptime: 101))
        let src = temp.appendingPathComponent("synthetic.pklg")
        try Data([1,2,3]).write(to: src)
        let receipt = try store.retain(src, for: s.id)
        s.rawFiles = [receipt]; try store.save(s)
        let orphan = store.directory(s.id).appendingPathComponent("unregistered.partial")
        try Data([4]).write(to: orphan)
        let files = try store.verifiedSessionFiles(s)
        XCTAssertEqual(files.map(\.lastPathComponent), ["capture-local.json", receipt.filename])
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        try Data([3,2,1]).write(to: files[1])
        XCTAssertThrowsError(try store.verifiedSessionFiles(s))
    }
    func testInvalidEmptyAndOversizedInputsCannotProduceReceipt()throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures")),id=UUID()
        let source=temp.appendingPathComponent("source.pklg")
        try Data([1,2,3]).write(to:source)
        XCTAssertThrowsError(try store.retain(source,for:id,maxBytes:2))
        try Data().write(to:source)
        XCTAssertThrowsError(try store.retain(source,for:id))
        let bad=temp.appendingPathComponent("source.txt");try Data([1]).write(to:bad)
        XCTAssertThrowsError(try store.retain(bad,for:id))
        XCTAssertFalse(FileManager.default.fileExists(atPath:store.manifest(id).path))
    }
    func testCorruptHistoryIsNotSilentlyDiscarded()throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures"))
        let s=CaptureSession(kind:.keepalive,context:CaptureContext(),wall:1000,uptime:100)
        try store.save(s)
        try Data("broken".utf8).write(to:store.manifest(s.id))
        XCTAssertEqual(try store.sessionInventory().unreadableCount,1)
        XCTAssertEqual(try String(contentsOf:store.manifest(s.id)),"broken")
    }
    func testOriginalVerificationRejectsSameSizeModificationAndUnsafeReceipt() throws {
        let store = LocalCaptureStore(root:temp.appendingPathComponent("captures")), id = UUID()
        let src = temp.appendingPathComponent("sample.pklg")
        try Data([1,2,3,4]).write(to:src)
        let receipt = try store.retain(src,for:id)
        let retained = try store.verifiedOriginal(receipt,for:id)
        XCTAssertEqual(try Data(contentsOf:retained),Data([1,2,3,4]))
        try Data([4,3,2,1]).write(to:retained)
        XCTAssertThrowsError(try store.verifiedOriginal(receipt,for:id))
        let bad = RawCaptureReceipt(filename:"original-../outside.pklg",bytes:4,sha256:receipt.sha256)
        XCTAssertThrowsError(try store.verifiedOriginal(bad,for:id))
    }

    func testCancelledRetentionDoesNotCreateOriginal() async throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures")), id=UUID()
        let source=temp.appendingPathComponent("sample.pklg")
        try Data([1,2,3]).write(to:source)
        let (start, signal) = AsyncStream<Void>.makeStream()
        let worker=Task.detached { () throws -> RawCaptureReceipt in
            for await _ in start { break }
            return try store.retain(source,for:id)
        }
        worker.cancel(); signal.finish()
        do { _ = try await worker.value; XCTFail("Cancelled retention returned a receipt") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath:store.directory(id).path))
        XCTAssertEqual(try Data(contentsOf:source),Data([1,2,3]))
    }

    func testB33ManifestMatchesLocalFilesAndFailedCopyLeavesNoPartial() throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures")), id=UUID()
        let source=temp.appendingPathComponent("sample.pklg")
        try Data().write(to:source)
        XCTAssertThrowsError(try store.retain(source,for:id))
        if FileManager.default.fileExists(atPath:store.directory(id).path) {
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:store.directory(id).path).contains { $0.hasSuffix(".partial") })
        }
        try Data([1,2,3]).write(to:source)
        let receipt=try store.retain(source,for:id)
        _ = try store.verifiedOriginal(receipt,for:id)
        let (report,manifest)=try store.writeTransferEvidence(report:"{}",receipts:[receipt],for:id)
        let decoded=try JSONDecoder().decode(WizardIntegrityManifest.self,from:Data(contentsOf:manifest))
        XCTAssertTrue(decoded.valid);XCTAssertEqual(decoded.files.count,2)
        XCTAssertEqual(decoded.files.first?.sha256,SHA256.hash(data:try Data(contentsOf:report)).map { String(format:"%02x",$0) }.joined())
        XCTAssertEqual(decoded.files.last?.sha256,receipt.sha256)
    }

    // Requires the Apple CryptoKit toolchain; included in Mac SwiftPM CI.
    func testB34FailedPreparationInvalidatesPreviousManifest() throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures")), id=UUID()
        let source=temp.appendingPathComponent("sample.pklg")
        try Data([1,2,3]).write(to:source)
        let receipt=try store.retain(source,for:id)
        let (summary, manifest)=try store.writeTransferEvidence(report:"{}",receipts:[receipt],for:id)
        try FileManager.default.removeItem(at:summary)
        try FileManager.default.createDirectory(at:summary,withIntermediateDirectories:false)
        // The data write cannot replace a directory; the previous completion
        // marker must not survive, and the original remains untouched.
        XCTAssertThrowsError(try store.writeTransferEvidence(report:"{\"new\":true}",receipts:[receipt],for:id))
        XCTAssertFalse(FileManager.default.fileExists(atPath:manifest.path))
        XCTAssertEqual(try Data(contentsOf:store.verifiedOriginal(receipt,for:id)),Data([1,2,3]))
    }

    // Apple CryptoKit integration gate: synthetic files only, no real logs or radio.
    // Three complete local record/import/verify/export/reset journeys.
    func testB39ThreeSyntheticFileJourneys() throws {
        let records = temp.appendingPathComponent("wizard-records", isDirectory: true)
        let store = LocalCaptureStore(root: records.appendingPathComponent("Originals", isDirectory: true))
        let obs = WizardObservation(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: false,
            bleWindow: BLEWindowCounter().snapshot(status: .simulated, seconds: 0))
        var history: [UUID] = []
        for iteration in 0..<3 {
            var draft = WizardDraft(startedWall: 1000 + Double(iteration) * 100, startedUptime: 100 + Double(iteration) * 100)
            draft.step = WizardStep.scanningBefore.rawValue
            try WizardDraftStore.writeCheckpoint(draft, root: records)
            draft.before = obs; draft.step = WizardStep.switchToNinebot.rawValue
            try WizardDraftStore.writeCheckpoint(draft, root: records)
            draft = try WizardDraftStore.read(records.appendingPathComponent("current.json"), expectedID: draft.id)
            draft.outcome = iteration == 1 ? .missing : .visible
            draft.step = WizardStep.scanningAfter.rawValue
            try WizardDraftStore.writeCheckpoint(draft, root: records)
            draft.after = obs; draft.step = WizardStep.done.rawValue
            try WizardDraftStore.writeCheckpoint(draft, root: records)
            let source = temp.appendingPathComponent("synthetic-\(iteration).pklg")
            let bytes = iteration == 1 ? Data([1,2,3]) : Data([0,0,0,9,0,0,0,100,0,0,0,0,1])
            try bytes.write(to: source)
            let receipt = try store.retain(source, for: draft.id)
            let local = try store.verifiedOriginal(receipt, for: draft.id)
            let check = try PKLGMetadataReader.parse(url: local)
            draft.localLogs = [receipt]
            draft.logChecks = [.init(structure: .classify(status: check.integrityStatus, records: check.totalRecords), records: check.totalRecords, fileBytes: receipt.bytes, bytesInspected: check.bytesInspected)]
            try WizardDraftStore.writeCheckpoint(draft, root: records)
            let loaded = try WizardDraftStore.read(records.appendingPathComponent("current.json"), expectedID: draft.id)
            XCTAssertEqual(loaded.logReadiness.recordsValid, iteration == 1 ? 0 : 1)
            let report = try XCTUnwrap(loaded.reportJSON())
            let (summary, manifest) = try store.writeTransferEvidence(report: report, receipts: [receipt], for: draft.id)
            let listing = try JSONDecoder().decode(WizardIntegrityManifest.self, from: Data(contentsOf: manifest))
            XCTAssertTrue(listing.valid)
            XCTAssertEqual(listing.files.first?.sha256, SHA256.hash(data: Data(report.utf8)).map { String(format: "%02x", $0) }.joined())
            XCTAssertEqual(try String(contentsOf: summary, encoding: .utf8), report)
            XCTAssertEqual(try Data(contentsOf: local), bytes)
            if iteration == 2 {
                try Data(repeating: 0, count: bytes.count).write(to: local)
                XCTAssertThrowsError(try store.verifiedOriginal(receipt, for: draft.id))
            }
            for id in history { XCTAssertNotNil(try WizardDraftStore.read(records.appendingPathComponent(id.uuidString + ".json"), expectedID: id).reportJSON()) }
            history.append(draft.id)
        }
        XCTAssertEqual(Set(history).count, 3)
    }


    // Apple CryptoKit gate: real local report-only preparation and isolated damaged history.
    func testReleaseSummaryOnlyManifest() throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("exports")), id=UUID()
        let (report, manifest)=try store.writeTransferEvidence(report:"{}",receipts:[],for:id)
        let decoded=try JSONDecoder().decode(WizardIntegrityManifest.self,from:Data(contentsOf:manifest))
        XCTAssertTrue(decoded.valid); XCTAssertEqual(decoded.files.count,1)
        XCTAssertEqual(decoded.files.first?.sha256,SHA256.hash(data:try Data(contentsOf:report)).map { String(format:"%02x",$0) }.joined())
    }
    func testReleasePartialHistoryDoesNotDeleteDamagedRecord() throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures"))
        let good=CaptureSession(kind:.startup,context:CaptureContext(),wall:1000,uptime:100)
        let broken=CaptureSession(kind:.keepalive,context:CaptureContext(),wall:1100,uptime:200)
        try store.save(good);try store.save(broken)
        try Data("broken".utf8).write(to:store.manifest(broken.id))
        let result=try store.sessionInventory()
        XCTAssertEqual(result.sessions.map(\.id),[good.id]);XCTAssertEqual(result.unreadableCount,1)
        XCTAssertEqual(try String(contentsOf:store.manifest(broken.id)),"broken")
    }
    func testOversizeSpecialistRecordCannotReplaceValidHistory() throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures"))
        let good=CaptureSession(kind:.startup,context:CaptureContext(),wall:1000,uptime:100)
        try store.save(good)
        var context=CaptureContext(); context.vehicle=String(repeating:"x",count:1_000_000)
        let tooLarge=CaptureSession(kind:.startup,context:context,wall:1000,uptime:100)
        XCTAssertThrowsError(try store.save(tooLarge))
        XCTAssertEqual(try store.load(good.id),good)
        XCTAssertFalse(FileManager.default.fileExists(atPath:store.manifest(tooLarge.id).path))
    }
    func testMalformedSpecialistHistoryIsIsolated() throws {
        let store=LocalCaptureStore(root:temp.appendingPathComponent("captures"))
        let good=CaptureSession(kind:.startup,context:CaptureContext(),wall:1000,uptime:100)
        var bad=CaptureSession(kind:.startup,context:CaptureContext(),wall:1001,uptime:101)
        try store.save(good);try store.save(bad)
        bad.rawFiles=[RawCaptureReceipt(filename:"../outside",bytes:Int64.max,sha256:"bad")]
        try JSONEncoder().encode(bad).write(to:store.manifest(bad.id))
        let inventory=try store.sessionInventory()
        XCTAssertEqual(inventory.unreadableCount,1);XCTAssertEqual(inventory.sessions.map(\.id),[good.id])
        XCTAssertThrowsError(try store.load(bad.id))
    }

}
