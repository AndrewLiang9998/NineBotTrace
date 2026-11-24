import Foundation
import XCTest
@testable import TraceCore
final class TraceCoreTests:XCTestCase {
    func testRecorderBoundsAndLateEvents() {
        for _ in 0..<100 {
            var r=Recorder(start:10,selectedBLE:true)
            XCTAssertFalse(r.add(Event(ms:0,kind:.marker),now:9))
            XCTAssertTrue(r.add(Event(ms:0,kind:.marker,marker:.baseline),now:10))
            XCTAssertFalse(r.add(Event(ms:1,kind:.key,key:.up),now:10))
            XCTAssertFalse(r.add(Event(ms:180000,kind:.key,key:.up),now:190))
            XCTAssertEqual(r.limit(190),.duration)
            XCTAssertNotNil(r.finish(.duration,now:190))
            XCTAssertNil(r.finish(.user,now:191))
            XCTAssertFalse(r.add(Event(ms:1000,kind:.key,key:.up),now:11))
        }
    }
    func testEventCap() {
        var r=Recorder(start:0,selectedBLE:false)
        for i in 0..<Recorder.maxEvents { XCTAssertTrue(r.add(Event(ms:0,kind:.key,key:.up),now:0),"\(i)") }
        XCTAssertEqual(r.limit(0),.eventLimit)
        XCTAssertFalse(r.add(Event(ms:0,kind:.key,key:.down),now:0))
    }
    func testPrivacyAndAggregation() throws {
        for _ in 0..<100 {
            let observation=Advertisement(rssi:-51,uuids:["180F","SECRET_DEVICE_UUID"],manufacturerLength:16,
                                          serviceDataLength:4,reports:7,changes:2,connectable:true)
            var r=Recorder(start:0,selectedBLE:true)
            XCTAssertTrue(r.add(Event(ms:0,kind:.marker,marker:.up),now:0))
            XCTAssertTrue(r.add(Event(ms:1000,kind:.advertisement,advertisement:observation),now:1))
            let report=try XCTUnwrap(r.finish(.user,now:2))
            let json=String(decoding:try report.json(),as:UTF8.self)
            XCTAssertFalse(json.contains("SECRET_DEVICE_UUID"))
            XCTAssertFalse(json.contains("manufacturerData"))
            XCTAssertFalse(json.contains("wallStart"))
            XCTAssertEqual(report.windows.first?.changes,2)
            XCTAssertEqual(report.windows.first?.advertisements,7)
            XCTAssertEqual(observation.rssiBucket,-50)
        }
    }
    func testCandidateWindowsAreIndependentAndDoNotChangeReport() throws {
        for _ in 0..<100 {
            let report=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:8000,
                selectedBLE:false,stop:.systemWindow,events:[Event(ms:1000,kind:.marker,marker:.up)])
            let selection=HCISelection(linkAlias:1,events:[
                ATTEvent(ms:500,direction:.peerToPhone,kind:.notify,attributeAlias:1,valueBytes:2),
                ATTEvent(ms:1300,direction:.peerToPhone,kind:.notify,attributeAlias:1,valueBytes:2),
                ATTEvent(ms:2500,direction:.phoneToPeer,kind:.write,attributeAlias:2,valueBytes:1),
                ATTEvent(ms:6500,direction:.peerToPhone,kind:.notify,attributeAlias:1,valueBytes:2)
            ],omitted:0,source:"synthetic")
            XCTAssertEqual(report.windows.first?.attInbound,0)
            XCTAssertEqual(report.windows(for:selection).first?.attInbound,1)
            XCTAssertEqual(report.windows(for:selection).first?.attOutbound,1)
            XCTAssertNil(report.hci)
        }
    }
    func testRepositoryRestriction() throws {
        for _ in 0..<100 {
            func identity(_ id:Int64,_ name:String,_ priv:Bool)throws->UploadPolicy.Identity{
                try JSONDecoder().decode(UploadPolicy.Identity.self,from:JSONSerialization.data(withJSONObject:["id":id,"full_name":name,"private":priv]))
            }
            XCTAssertTrue(UploadPolicy.accepts(try identity(UploadPolicy.repoID,UploadPolicy.repo,true)))
            XCTAssertFalse(UploadPolicy.accepts(try identity(UploadPolicy.repoID,UploadPolicy.repo,false)))
            XCTAssertFalse(UploadPolicy.accepts(try identity(1,UploadPolicy.repo,true)))
            XCTAssertFalse(UploadPolicy.accepts(try identity(UploadPolicy.repoID,"other/repo",true)))
            XCTAssertFalse(UploadPolicy.validToken("bad"))
            XCTAssertEqual(UploadPolicy.destination(UUID()).host,"api.github.com")
        }
    }
    private func frame(_ type:UInt8,_ bytes:[UInt8],seconds:UInt32=1000,micros:UInt32=100_000,little:Bool=false)->Data {
        func word(_ value:UInt32)->[UInt8] {
            let a=(0..<4).reversed().map{UInt8(truncatingIfNeeded:value>>($0*8))}
            return little ? Array(a.reversed()):a
        }
        return Data(word(UInt32(bytes.count+9))+word(seconds)+word(micros)+[type]+bytes)
    }
    private func att(_ handle:UInt8,op:UInt8=0x1B,attr:UInt8=0x44)->[UInt8] {
        [handle,0x20,9,0,5,0,4,0,op,attr,0,0xAA,0xBB]
    }
    func testPacketLoggerMetadataOnlyAndWindow() throws {
        for _ in 0..<100 {
            var data=frame(3,att(1),seconds:999)
            data.append(frame(3,att(1)))
            data.append(frame(2,att(2,op:0x12)))
            data.append(frame(0,Array("FAKE_SECRET_IGNORED".utf8)))
            let links=try PacketLogger.parse(data,wallStart:1000,durationMs:2000)
            XCTAssertEqual(links.count,2)
            XCTAssertEqual(links[0].events.first?.kind,.notify)
            XCTAssertEqual(links[0].events.first?.direction,.peerToPhone)
            XCTAssertEqual(links[0].events.first?.attributeAlias,1)
            XCTAssertEqual(links[0].events.first?.valueBytes,2)
            XCTAssertEqual(links[1].events.first?.direction,.phoneToPeer)
            let encoded=String(decoding:try JSONEncoder().encode(links[0].selection),as:UTF8.self)
            XCTAssertFalse(encoded.contains("FAKE_SECRET"))
            XCTAssertFalse(encoded.contains("AABB"))
        }
    }
    func testTruncationAndMalformedInput() throws {
        let valid=frame(3,att(1))
        for _ in 0..<100 {
            for n in [0,1,4,12,valid.count-1] {
                XCTAssertThrowsError(try PacketLogger.parse(Data(valid.prefix(n)),wallStart:1000,durationMs:2000))
            }
            XCTAssertThrowsError(try PacketLogger.parse(frame(3,att(1),micros:1_000_000),wallStart:1000,durationMs:2000))
            XCTAssertThrowsError(try PacketLogger.parse(valid,wallStart:.nan,durationMs:2000))
            XCTAssertTrue(try PacketLogger.parse(valid,wallStart:2000,durationMs:2000).isEmpty)
        }
    }
    func testHandleReuseAndFragmentRejection() throws {
        for _ in 0..<100 {
            var data=frame(3,att(1))
            data.append(frame(1,[5,4,0,1,0,0x13]))
            data.append(frame(3,att(1)))
            var frag=att(2); frag[1]=0x10
            data.append(frame(3,frag))
            let links=try PacketLogger.parse(data,wallStart:1000,durationMs:2000)
            XCTAssertEqual(links.count,2)
            XCTAssertEqual(links.map{$0.events.count},[1,1])
        }
    }
    func testLittleEndianAndNonATT() throws {
        let link=try PacketLogger.parse(frame(3,att(1),little:true),wallStart:1000,durationMs:2000)
        XCTAssertEqual(link.count,1)
        var unrelated=att(1); unrelated[6]=6
        XCTAssertTrue(try PacketLogger.parse(frame(3,unrelated),wallStart:1000,durationMs:2000).isEmpty)
    }
}
