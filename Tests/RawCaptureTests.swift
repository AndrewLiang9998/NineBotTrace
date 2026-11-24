import XCTest
import Foundation
@testable import TraceCore

final class RawCaptureTests:XCTestCase {
    private var root:URL!
    override func setUpWithError()throws {
        root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    }
    override func tearDownWithError()throws{try FileManager.default.removeItem(at:root)}
    private func prepare(_ data:Data,suffix:String="pklg")throws->(PreparedRawCapture,CaptureSession,URL) {
        let store=LocalCaptureStore(root:root.appendingPathComponent("sessions"))
        var s=CaptureSession(kind:.authentication,context:CaptureContext(),wall:1000,uptime:100)
        s.record(.interrupted,wall:1001,uptime:101);try store.save(s)
        let input=root.appendingPathComponent(UUID().uuidString+"."+suffix);try data.write(to:input)
        s.rawFiles=[try store.retain(input,for:s.id)];try store.save(s)
        return (try RawCaptureBuilder.prepare(session:s,folder:store.directory(s.id)),s,store.directory(s.id))
    }
    private func member(_ name:String,_ data:Data,type:UInt8=48)->Data {
        var h=[UInt8](repeating:0,count:512)
        for(i,b) in name.utf8.prefix(100).enumerated(){h[i]=b}
        for(i,b) in String(format:"%011o",data.count).utf8.enumerated(){h[124+i]=b}
        h[156]=type
        for i in 148..<156{h[i]=32}
        let sum=h.reduce(0){$0+Int($1)}
        for(i,b) in String(format:"%06o",sum).utf8.enumerated(){h[148+i]=b};h[154]=0
        return Data(h)+data+Data(repeating:0,count:(512-data.count%512)%512)
    }
    private func restored(_ b:PreparedRawCapture)throws->Data {
        try b.manifest.files.flatMap(\.chunks).reduce(into:Data()){$0.append(Data(base64Encoded:try b.chunk($1))!)}
    }
    func testAllBytesIncludingUnknownRecordsAndResumeCache()throws {
        let data=Data((0..<(RawCaptureBuilder.chunkBytes*2+7)).map{UInt8($0%256)})
        let (b,s,folder)=try prepare(data)
        XCTAssertEqual(try b.manifest.files[0].chunks.count,3)
        XCTAssertEqual(try restored(b),data)
        XCTAssertEqual(try b.manifest.files[0].sha256,RawDigest.sha256(data))
        let again=try RawCaptureBuilder.prepare(session:s,folder:folder)
        XCTAssertEqual(again.folder,b.folder);XCTAssertEqual(again.digest,b.digest)
        XCTAssertTrue(FileManager.default.fileExists(atPath:folder.appendingPathComponent(s.rawFiles[0].filename).path))
    }
    func testSelectiveTarExtractionNeverUsesArchivePaths()throws {
        let raw=Data([0,255,1,2,3])
        let tar=member("../../private.txt",Data("NOT_FOR_UPLOAD".utf8)) +
            member("../../escape.pklg",raw)+member("link.pklg",Data(),type:50)+Data(repeating:0,count:1024)
        let (bundle,_,_)=try prepare(tar,suffix:"tar")
        XCTAssertEqual(try restored(bundle),raw)
        XCTAssertEqual(try bundle.manifest.files.count,1)
        XCTAssertFalse(String(decoding:bundle.manifestData,as:UTF8.self).contains("private.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("escape.pklg").path))
    }
    func testPAXAndGNULongNamesPreservePayload()throws {
        let raw=Data([7,8,9]),path=String(repeating:"long/",count:30)+"capture.pklg"
        let record="path="+path+"\n"
        var length=record.utf8.count+3
        while String(length).utf8.count+1+record.utf8.count != length{length=String(length).utf8.count+1+record.utf8.count}
        let pax=Data("\(length) \(record)".utf8)
        for tar in [
            member("PaxHeader",pax,type:120)+member("truncated-name",raw),
            member("././@LongLink",Data((path+"\0").utf8),type:76)+member("truncated-name",raw)
        ] {
            let (b,_,_)=try prepare(tar+Data(repeating:0,count:1024),suffix:"tar")
            XCTAssertEqual(try restored(b),raw)
        }
    }
    func testCorruptAndTruncatedArchiveNotPublishable()throws {
        var tar=member("test.pklg",Data([1,2]))+Data(repeating:0,count:1024)
        var checksum=tar;checksum[0] ^= 1
        XCTAssertThrowsError(try prepare(checksum,suffix:"tar"))
        XCTAssertThrowsError(try prepare(Data(tar.dropLast(700)),suffix:"tar"))
        tar.append(9);XCTAssertThrowsError(try prepare(tar,suffix:"tar"))
        XCTAssertThrowsError(try prepare(member("other.txt",Data([1]))+Data(repeating:0,count:1024),suffix:"tar"))
    }
    func testModifiedChunkIsRejectedAndOriginalRemains()throws {
        let (b,s,folder)=try prepare(Data([4,5,6]))
        let item=try b.manifest.files[0].chunks[0]
        try Data("tampered".utf8).write(to:b.folder.appendingPathComponent(item.path))
        XCTAssertThrowsError(try b.chunk(item))
        XCTAssertThrowsError(try RawCaptureBuilder.prepare(session:s,folder:folder))
        XCTAssertEqual(try Data(contentsOf:folder.appendingPathComponent(s.rawFiles[0].filename)),Data([4,5,6]))
    }
}

final class RawUploadTests:XCTestCase {
    private let token="github_pat_SYNTHETIC_NOT_A_REAL_TOKEN"
    private var root:URL!
    private var bundle:PreparedRawCapture!
    override func setUpWithError()throws {
        root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let source=root.appendingPathComponent("test.pklg")
        try Data(repeating:0xA7,count:RawCaptureBuilder.chunkBytes+3).write(to:source)
        let store=LocalCaptureStore(root:root)
        var s=CaptureSession(kind:.keepalive,context:CaptureContext(),wall:1000,uptime:20)
        s.record(.interrupted,wall:1001,uptime:21);try store.save(s)
        s.rawFiles=[try store.retain(source,for:s.id)]
        bundle=try RawCaptureBuilder.prepare(session:s,folder:store.directory(s.id))
    }
    override func tearDownWithError()throws{try FileManager.default.removeItem(at:root)}
    private final class Server {
        var files:[String:Data]=[:],writes:[String]=[],isPrivate=true,loseReply=false,deny=false,badReceipt=false
        func send(_ r:URLRequest)async throws->(Data,HTTPURLResponse) {
            XCTAssertEqual(r.url?.host,"api.github.com")
            XCTAssertTrue(r.allowsCellularAccess)
            func response(_ status:Int,_ data:Data,headers:[String:String]=[:])->(Data,HTTPURLResponse) {
                (data,HTTPURLResponse(url:r.url!,statusCode:status,httpVersion:nil,headerFields:headers)!)
            }
            if r.url!.path==UploadPolicy.root.path {
                return response(200,Data("{\"id\":1469532741,\"full_name\":\"AndrewLiang9998/NineBotTrace\",\"private\":\(isPrivate)}".utf8))
            }
            let key=r.url!.path
            if r.httpMethod=="PUT" {
                if deny{return response(429,Data(),headers:["Retry-After":"120"])}
                let body=try JSONSerialization.jsonObject(with:r.httpBody!) as! [String:Any]
                XCTAssertNil(body["sha"]);XCTAssertEqual(body["branch"] as? String,"main")
                if files[key] != nil{return response(422,Data())}
                let bytes=Data(base64Encoded:body["content"] as! String)!
                writes.append(key);files[key]=bytes
                if loseReply{loseReply=false;throw URLError(.networkConnectionLost)}
                return response(201,Data("{\"content\":{\"sha\":\"\(badReceipt ? "incorrect":RawDigest.blob(bytes))\"}}".utf8))
            }
            XCTAssertEqual(URLComponents(url:r.url!,resolvingAgainstBaseURL:false)?.queryItems?.first?.value,"main")
            if let bytes=files[key]{return response(200,bytes)}
            return response(404,Data())
        }
    }
    func testExactUploadManifestLastAndIdempotentRetry()async throws {
        let server=Server();var progress=0
        let link=try await RawUploadTransaction.run(bundle,token:token,progress:{done,_ in progress=done},pause:{},transport:server.send)
        XCTAssertEqual(progress,3);XCTAssertTrue(link.contains(bundle.digest))
        XCTAssertTrue(server.writes.last!.hasSuffix("/manifest.json"));XCTAssertEqual(server.writes.count,3)
        _ = try await RawUploadTransaction.run(bundle,token:token,progress:{_,_ in},pause:{},transport:server.send)
        XCTAssertEqual(server.writes.count,3,"Retry must not duplicate or overwrite blocks")
    }
    func testLostWriteReplyRecoversByExactReadBack()async throws {
        let server=Server();server.loseReply=true
        _ = try await RawUploadTransaction.run(bundle,token:token,progress:{_,_ in},pause:{},transport:server.send)
        XCTAssertEqual(server.writes.count,3)
    }
    func testWrongRepositoryPrivacySendsNoPayload()async {
        let server=Server();server.isPrivate=false
        do {_ = try await RawUploadTransaction.run(bundle,token:token,progress:{_,_ in},pause:{},transport:server.send);XCTFail("Expected identity failure")}
        catch {XCTAssertTrue(server.writes.isEmpty)}
    }
    func testRateLimitStopsWithoutPublishingManifest()async {
        let server=Server();server.deny=true
        do {_ = try await RawUploadTransaction.run(bundle,token:token,progress:{_,_ in},pause:{},transport:server.send);XCTFail("Expected rate limit")}
        catch RawUploadFailure.rateLimited(let date){XCTAssertGreaterThan(date.timeIntervalSinceNow,100)}
        catch {XCTFail("Unexpected error \(error)")}
        XCTAssertTrue(server.writes.isEmpty)
    }
    func testBadAcknowledgementDoesNotPublishManifest()async {
        let server=Server();server.badReceipt=true
        do {_ = try await RawUploadTransaction.run(bundle,token:token,progress:{_,_ in},pause:{},transport:server.send);XCTFail("Expected receipt failure")}catch {}
        XCTAssertEqual(server.writes.count,1)
        XCTAssertFalse(server.writes.contains{$0.hasSuffix("/manifest.json")})
    }
    func testResumeDoesNotOverwriteConflict()async throws {
        let server=Server()
        let path=UploadPolicy.root.appendingPathComponent("contents/"+(try bundle.remotePath)+"/"+(try bundle.manifest.files[0].chunks[0].path)).path
        server.files[path]=Data("different data".utf8)
        do {_ = try await RawUploadTransaction.run(bundle,token:token,progress:{_,_ in},pause:{},transport:server.send);XCTFail("Expected conflict")}
        catch RawUploadFailure.conflict {}
        XCTAssertTrue(server.writes.isEmpty);XCTAssertEqual(server.files[path],Data("different data".utf8))
    }
}
