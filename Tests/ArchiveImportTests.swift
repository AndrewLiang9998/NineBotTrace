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
}
