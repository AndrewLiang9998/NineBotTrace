import Foundation
import XCTest
@testable import TraceCore
final class MediaB51Tests: XCTestCase {
    func testAllSeventeenCommandsAndParameters() {
        var m=B50MediaCapture()
        XCTAssertEqual(B50MediaKind.allCases.filter(\.remote).count,17)
        for kind in B50MediaKind.allCases.filter(\.remote) {
            m.record(kind,at:1,seekPhase:kind.seek ? "begin" : nil,skipSeconds:kind.skip ? 5 : nil)
        }
        m.record(.seekForward,at:2,seekPhase:"end")
        XCTAssertEqual(m.remoteCount,18)
        XCTAssertTrue(m.consistent)
        m.record(.seekBackward,at:2)
        m.record(.play,at:2,seekPhase:"end")
        m.record(.skipForward,at:2,skipSeconds:Double.infinity)
        XCTAssertEqual(m.total,18)
    }
    func testSnapshotDirectionAndPrivacy() {
        var m=B50MediaCapture()
        m.record(.observing,at:1,routes:["bluetoothA2DP"],volumeLevel:0.95)
        XCTAssertEqual(m.lastVolume,0.95);XCTAssertEqual(m.lastRoutes,["bluetoothA2DP"])
        m.record(.volume,at:2,before:0.95,after:1)
        m.record(.volume,at:3,before:1,after:0.9)
        m.record(.volume,at:3,before:0.9,after:0.9)
        m.record(.route,at:4,routes:["private device"],volumeLevel:0.6)
        XCTAssertEqual(m.total,3);XCTAssertEqual(m.volumeDirections,["up":1,"down":1]);XCTAssertEqual(m.lastVolume,0.9)
        XCTAssertTrue(m.consistent)
    }
    func testRingPrefixAndBudgetTrim() {
        var m=B50MediaCapture()
        for i in 1...500 { m.record(.next,at:Double(i)/10) }
        XCTAssertEqual(m.events.count,128);XCTAssertEqual(m.recentEvents?.count,24)
        XCTAssertEqual(m.recentEvents?.first?.sequence,477);XCTAssertEqual(m.recentEvents?.last?.sequence,500)
        XCTAssertEqual(m.retainedUniqueCount,152);XCTAssertEqual(m.unretainedEvents,348)
        _=m.trim();m.record(.seekBackward,at:51,seekPhase:"end")
        XCTAssertEqual(m.events.count,64);XCTAssertEqual(m.recentEvents?.last?.sequence,501)
        XCTAssertTrue(m.consistent);XCTAssertEqual(m.unretainedEvents,413)
        let duplicate=m.recentEvents![1];m.recentEvents?[0] = duplicate
        XCTAssertFalse(m.consistent)
    }
    func testLegacyMigrationWithoutInventingDirections() throws {
        let old=Data(#"{"total":1,"counts":{"volume":1},"events":[{"sequence":1,"elapsedSeconds":1,"kind":"volume","before":0.2,"after":0.3}],"last":{"sequence":1,"elapsedSeconds":1,"kind":"volume","before":0.2,"after":0.3},"omitted":0}"#.utf8)
        var m=try JSONDecoder().decode(B50MediaCapture.self,from:old)
        XCTAssertTrue(m.consistent);XCTAssertNil(m.volumeDirections);XCTAssertNil(m.recentEvents)
        m.record(.volume,at:2,before:0.3,after:0.2)
        XCTAssertEqual(m.volumeDirections,["up":0,"down":1]);XCTAssertEqual(m.counts["volume"],2)
        XCTAssertTrue(m.consistent)
    }
    func testJSONRoundTripFixture() throws {
        var m=B50MediaCapture()
        m.record(.observing,at:1,routes:["bluetoothA2DP"],volumeLevel:0.5)
        m.record(.seekForward,at:2,seekPhase:"begin")
        m.record(.seekForward,at:3,seekPhase:"end")
        m.record(.skipBackward,at:4,skipSeconds:5)
        m.record(.volume,at:5,before:0.5,after:0.7)
        XCTAssertTrue(m.consistent)
        let data=try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(B50MediaCapture.self,from:data),m)
        if let path=ProcessInfo.processInfo.environment["NBT_B51_MEDIA_FIXTURE"] {try data.write(to:URL(fileURLWithPath:path),options:.atomic)}
    }
}
