import XCTest
import CryptoKit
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
        XCTAssertEqual(try store.sessions().map(\.id),[another.id,s.id])
        XCTAssertEqual(try Data(contentsOf:source),bytes)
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
        XCTAssertThrowsError(try store.sessions())
        XCTAssertEqual(try String(contentsOf:store.manifest(s.id)),"broken")
    }
}
