import Foundation
import XCTest
@testable import TraceCore
final class MediaB50Tests: XCTestCase {
    func testVolumePrivacyAndOverflow() throws {
        var m=B50MediaCapture()
        m.record(.volume,at:1,before:0.2,after:0.2)
        XCTAssertEqual(m.total,0)
        m.record(.volume,at:1,before:0.2,after:0.3)
        m.record(.route,at:1,routes:["private name"])
        XCTAssertEqual(m.total,1)
        m.record(.observing,at:1,routes:["bluetoothA2DP"])
        m.record(.next,at:2)
        XCTAssertEqual(m.remoteCount,1)
        for _ in 0..<500 { m.record(.play,at:3) }
        XCTAssertEqual(m.events.count,128); XCTAssertEqual(m.omitted,375)
        _=m.trim(); m.record(.stop,at:4)
        XCTAssertEqual(m.last?.kind,.stop); XCTAssertTrue(m.consistent)
        XCTAssertEqual(try JSONDecoder().decode(B50MediaCapture.self,from:JSONEncoder().encode(m)),m)
        m.counts["fake"]=1; XCTAssertFalse(m.consistent)
    }
    func testCommandResponseAndTelemetrySeparation() {
        func pass(_ header:UInt8,_ ctype:UInt8,_ op:UInt8)->[UInt8]{[header,0x11,0x0e,ctype,0x48,0x7c,op,0]}
        func vendor(_ header:UInt8,_ ctype:UInt8,_ pdu:UInt8,_ args:[UInt8])->[UInt8]{[header,0x11,0x0e,ctype,0x48,0,0,0x19,0x58,pdu,0,0,UInt8(args.count)]+args}
        XCTAssertEqual(B50AVRCP.classify(pass(0,0,0x44)),.init(kind:.passPress,operation:0x44))
        XCTAssertEqual(B50AVRCP.classify(pass(0,0,0xc4)),.init(kind:.passRelease,operation:0x44))
        XCTAssertEqual(B50AVRCP.classify(pass(2,9,0x44)).kind,.passResponse)
        XCTAssertEqual(B50AVRCP.classify(pass(0,1,0x44)).kind,.unparsed)
        XCTAssertEqual(B50AVRCP.classify(pass(4,0,0x44)).kind,.unparsed)
        XCTAssertEqual(B50AVRCP.classify(vendor(0,1,0x30,[])).kind,.playStatusQuery)
        XCTAssertEqual(B50AVRCP.classify(vendor(2,12,0x30,Array(repeating:0,count:9))).kind,.playStatusResponse)
        XCTAssertEqual(B50AVRCP.classify(vendor(0,0,0x50,[64])).kind,.volumeSet)
        XCTAssertEqual(B50AVRCP.classify(vendor(2,9,0x50,[64])).kind,.volumeResponse)
        XCTAssertEqual(B50AVRCP.classify(vendor(0,3,0x31,[13,0,0,0,0])).kind,.volumeRegistration)
        XCTAssertEqual(B50AVRCP.classify(vendor(2,13,0x31,[13,64])).kind,.volumeChanged)
        XCTAssertEqual(B50AVRCP.classify(vendor(2,15,0x31,[13,64])).kind,.notificationOther)
        for i in 0...255 { for j in 0...64 { _=B50AVRCP.classify(Array(repeating:UInt8(i),count:j)) } }
    }
    func testNegotiatedMediaChannelAndReset() {
        func le(_ n:Int)->[UInt8]{[UInt8(n&255),UInt8((n>>8)&255)]}
        func acl(_ cid:Int,_ b:[UInt8])->[UInt8]{le(0x2040)+le(b.count+4)+le(b.count)+le(cid)+b}
        var o=ClassicHIDObserver()
        let press:[UInt8]=[0,0x11,0x0e,0,0x48,0x7c,0x44,0]
        _=o.observe(type:3,data:acl(0x40,press))
        XCTAssertEqual(o.protocolEvidence.mediaWire?.total,0)
        _=o.observe(type:2,data:acl(1,[2,1,4,0,0x17,0,0x40,0]))
        _=o.observe(type:3,data:acl(1,[3,1,8,0,0x41,0,0x40,0,0,0,0,0]))
        _=o.observe(type:3,data:acl(0x40,press))
        _=o.observe(type:3,data:acl(0x40,[0xa1,0x01]))
        XCTAssertEqual(o.protocolEvidence.mediaWire?.counts["in.passPress"],1)
        XCTAssertEqual(o.summary.candidates,0)
        _=o.observe(type:0,data:[3,12,0])
        _=o.observe(type:1,data:[14,4,1,3,12,0])
        _=o.observe(type:3,data:acl(0x40,press))
        XCTAssertEqual(o.protocolEvidence.mediaWire?.total,2)
    }
    func testWireDetailsRemainBounded() {
        var w=B50WireSummary()
        for i in 1...100 { w.observe(.init(kind:.passPress,operation:68),record:i,incoming:true,positions:[.init(offsetSeconds:0,elapsedSeconds:1)]) }
        XCTAssertTrue(w.consistent(records:100)); XCTAssertEqual(w.omitted,84)
        _=w.trim(); XCTAssertTrue(w.consistent(records:100)); XCTAssertEqual(w.omitted,92)
        w.samples[0].operation=200; XCTAssertFalse(w.consistent(records:100))
    }
}
