import Foundation
import XCTest
@testable import TraceCore
final class ArchiveImportTests:XCTestCase {
    private func member(_ name:String,_ bytes:Data)->Data {
        var h=[UInt8](repeating:0,count:512)
        func put(_ s:String,_ offset:Int,_ length:Int) {
            for (i,b) in s.utf8.prefix(length).enumerated() { h[offset+i]=b }
        }
        put(name,0,100); put(String(format:"%011o",bytes.count),124,12); h[156]=48
        put("ustar",257,6)
        for i in 148..<156 { h[i]=32 }
        let checksum=h.reduce(0){$0+Int($1)}
        put(String(format:"%06o",checksum),148,6); h[154]=0;h[155]=32
        var data=Data(h); data.append(bytes)
        data.append(Data(repeating:0,count:(512-bytes.count%512)%512))
        return data
    }
    private func synthetic()->Data {
        var packet=Data([0,0,0,22,0,0,3,232,0,1,134,160,3])
        packet.append(contentsOf:[1,32,9,0,5,0,4,0,0x1B,0x44,0,0xAA,0xBB])
        return packet
    }
    func testWizardHIDArchiveSeparateValidAndUnreadableMembers() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let file=dir.appendingPathComponent("test.tar")
        var data=member("ignored.txt",Data("not a bluetooth log".utf8))
        data.append(member("first.pklg",synthetic()))
        data.append(member("bad.pklg",Data(synthetic().dropLast())))
        data.append(member("second.pklg",synthetic()+synthetic()))
        data.append(Data(repeating:0,count:1024));try data.write(to:file)
        var check=try WizardArchiveInspector.inspect(file,receiptBytes:Int64(data.count))
        XCTAssertEqual(check.structure,.archiveChecked)
        let spec = try XCTUnwrap(WizardLogWindowSpec(timeline:[.init(epochSeconds:999,elapsedSeconds:0,stage:.baselineStart),.init(epochSeconds:1001,elapsedSeconds:2,stage:.observationDone)],clockValid:true,omitted:0))
        let result=try WizardArchiveHIDInspector.inspect(file,window:spec)
        XCTAssertEqual(result.members.map { $0.sessionChecks?.first?.records },[1,2])
        XCTAssertEqual(result.members.map(\.records),[1,2]);XCTAssertEqual(result.unreadable,1)
        XCTAssertTrue(result.members.allSatisfy { $0.hid.confirmed == 0 && $0.hid.candidates == 0 })
        check.archiveHID=result;XCTAssertTrue(check.isConsistent)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:dir.path),["test.tar"])
    }
    func testTarNeverExtractsOtherMembers() throws {
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:temp)}
        let file=temp.appendingPathComponent("capture.tar")
        for _ in 0..<100 {
            var data=member("../../irrelevant-secret.txt",Data("DO_NOT_EXPORT".utf8))
            data.append(member("logs/Bluetooth/test.pklg",synthetic()))
            data.append(Data(repeating:0,count:1024))
            try data.write(to:file)
            let links=try ArchiveImport.read(file,wallStart:1000,durationMs:2000)
            XCTAssertEqual(links.count,1); XCTAssertEqual(links[0].events.count,1)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:temp.path),["capture.tar"])
            var trailing=data;trailing.append(7);try trailing.write(to:file)
            XCTAssertThrowsError(try ArchiveImport.read(file,wallStart:1000,durationMs:2000))
            var bad=data; bad.removeLast(600); try bad.write(to:file)
            XCTAssertThrowsError(try ArchiveImport.read(file,wallStart:1000,durationMs:2000))
        }
    }
    func testGzipTar()throws {
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:temp)}
        let file=temp.appendingPathComponent("capture.tar"), zipped=temp.appendingPathComponent("capture.tar.gz")
        var data=member("test.pklg",synthetic());data.append(Data(repeating:0,count:1024));try data.write(to:file)
        let proc=Process();proc.executableURL=URL(fileURLWithPath:"/usr/bin/gzip");proc.arguments=["-c",file.path]
        let pipe=Pipe();proc.standardOutput=pipe;try proc.run()
        let output=pipe.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus,0);try output.write(to:zipped)
        let links=try ArchiveImport.read(zipped,wallStart:1000,durationMs:2000)
        XCTAssertEqual(links.first?.events.first?.kind,.notify)
        var corrupt=output;corrupt[corrupt.count-8] ^= 0xff;try corrupt.write(to:zipped)
        XCTAssertThrowsError(try ArchiveImport.read(zipped,wallStart:1000,durationMs:2000))
    }
    func testStreamingChunksPreserveExistingMetadataCapAndOmissions() throws {
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:temp)}
        let file=temp.appendingPathComponent("stream.tar")
        var log=Data()
        for _ in 0..<(PacketLogger.maxPerLink+100) { log.append(synthetic()) }
        // This spans the archive reader's 64 KiB chunk boundary.
        XCTAssertGreaterThan(log.count,65536)
        var archive=member("first.pklg",log)
        archive.append(Data(repeating:0,count:1024)); try archive.write(to:file)
        let result=try ArchiveImport.detailed(file,wallStart:1000,durationMs:2000)
        XCTAssertEqual(result.parsed,1); XCTAssertEqual(result.unsupported,0)
        XCTAssertEqual(result.links.first?.events.count,2500)
        XCTAssertEqual(result.links.first?.omitted,100)
        XCTAssertEqual(result.coverage.completeATT,2600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:temp.path),["stream.tar"])
    }
    func testStreamRejectsTruncatedRecordAndPreservesSeparateMembers() throws {
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:temp)}
        let file=temp.appendingPathComponent("stream.tar")
        var archive=member("bad.pklg",Data(synthetic().dropLast()))
        archive.append(member("good.pklg",synthetic()))
        archive.append(Data(repeating:0,count:1024));try archive.write(to:file)
        let parsed=try ArchiveImport.detailed(file,wallStart:1000,durationMs:2000)
        XCTAssertEqual(parsed.parsed,1); XCTAssertEqual(parsed.unsupported,1)
        XCTAssertEqual(parsed.links.count,1); XCTAssertEqual(parsed.coverage.completeATT,1)
    }
    func testArchiveMetadataMemberLimitUnchanged() throws {
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".tar")
        defer {try? FileManager.default.removeItem(at:file)}
        var archive=Data()
        for n in 0..<9 { archive.append(member("member-\(n).pklg",synthetic())) }
        archive.append(Data(repeating:0,count:1024));try archive.write(to:file)
        XCTAssertThrowsError(try ArchiveImport.detailed(file,wallStart:1000,durationMs:2000))
    }

    func testB33ContainerTarScopeAndDamage() throws {
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".tar")
        defer { try? FileManager.default.removeItem(at:file) }
        var data=member("example.txt",Data("synthetic".utf8));data.append(Data(repeating:0,count:1024))
        try data.write(to:file)
        let result=try WizardArchiveInspector.inspect(file,receiptBytes:Int64(data.count))
        XCTAssertEqual(result.structure,.archiveChecked);XCTAssertEqual(result.archiveMembers,1)
        XCTAssertNil(result.records);XCTAssertTrue(result.isConsistent)
        data.removeLast(20);try data.write(to:file)
        XCTAssertEqual(try WizardArchiveInspector.inspect(file,receiptBytes:Int64(data.count)).structure,.corrupt)
    }
    func testB33GzipContainerCRC() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let tar=dir.appendingPathComponent("example.tar"),gz=dir.appendingPathComponent("example.tar.gz")
        var data=member("example.txt",Data(repeating:42,count:100_000));data.append(Data(repeating:0,count:1024));try data.write(to:tar)
        let proc=Process();proc.executableURL=URL(fileURLWithPath:"/usr/bin/gzip");proc.arguments=["-c",tar.path]
        let pipe=Pipe();proc.standardOutput=pipe;try proc.run();var compressed=pipe.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus,0);try compressed.write(to:gz)
        XCTAssertEqual(try WizardArchiveInspector.inspect(gz,receiptBytes:Int64(compressed.count)).structure,.archiveChecked)
        var trailing=compressed;trailing.append(contentsOf:[1,2,3]);try trailing.write(to:gz)
        XCTAssertEqual(try WizardArchiveInspector.inspect(gz,receiptBytes:Int64(trailing.count)).structure,.corrupt)
        compressed[compressed.count-8] ^= 0xff;try compressed.write(to:gz)
        XCTAssertEqual(try WizardArchiveInspector.inspect(gz,receiptBytes:Int64(compressed.count)).structure,.corrupt)
    }
    func testB33ZIPStoredDeflateCRCAndTruncation() throws {
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".zip")
        defer { try? FileManager.default.removeItem(at:file) }
        let fixture=try XCTUnwrap(Data(base64Encoded:"UEsDBBQAAAAAAHgQe10XkfwdGQAAABkAAAAKAAAAc2FtcGxlLnR4dGJvdW5kZWQgc3ludGhldGljIGZpeHR1cmVQSwMEFAAAAAgAeBB7XSf+rYkQAAAAvAIAAAkAAABvdGhlci50eHRLrUjMLchJTR2lRqmhRgEAUEsBAhQDFAAAAAAAeBB7XReR/B0ZAAAAGQAAAAoAAAAAAAAAAAAAAIABAAAAAHNhbXBsZS50eHRQSwECFAMUAAAACAB4EHtdJ/6tiRAAAAC8AgAACQAAAAAAAAAAAAAAgAFBAAAAb3RoZXIudHh0UEsFBgAAAAACAAIAbwAAAHgAAAAAAA=="))
        try fixture.write(to:file)
        let result=try WizardArchiveInspector.inspect(file,receiptBytes:Int64(fixture.count))
        XCTAssertEqual(result.structure,.archiveChecked);XCTAssertEqual(result.archiveMembers,2);XCTAssertNil(result.records)
        var bad=fixture;bad[40] ^= 0xff;try bad.write(to:file)
        XCTAssertEqual(try WizardArchiveInspector.inspect(file,receiptBytes:Int64(bad.count)).structure,.corrupt)
        bad=Data(fixture.dropLast(4));try bad.write(to:file)
        XCTAssertEqual(try WizardArchiveInspector.inspect(file,receiptBytes:Int64(bad.count)).structure,.corrupt)
    }
    func testB33ArchiveLimitAndMismatchedReceipt() throws {
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".tar")
        defer { try? FileManager.default.removeItem(at:file) }
        try Data([0]).write(to:file)
        XCTAssertThrowsError(try WizardArchiveInspector.inspect(file,receiptBytes:2))
        let h=try FileHandle(forWritingTo:file);try h.truncate(atOffset:512*1024*1024+1);try h.close()
        XCTAssertEqual(try WizardArchiveInspector.inspect(file,receiptBytes:512*1024*1024+1).structure,.limited)
    }

}
