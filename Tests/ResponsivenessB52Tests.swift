import Foundation
import XCTest
@testable import TraceCore

final class ResponsivenessB52Tests: XCTestCase {
    private func add(_ stats: inout WizardBLEBroadcastStats, _ index: Int) {
        let c: Bool? = index % 7 == 0 ? nil : index % 2 == 0
        stats.record(rssi: index % 11 == 0 ? 127 : -40-index%70,
            connectable:c,hasLocalName:index%3 == 0,hasManufacturerData:index%4 == 0,
            hasServiceUUIDs:index%5 == 0,hasServiceData:index%6 == 0)
    }
    func testBatchMatches23444IndividualCallbacks() {
        var expected=WizardBLEBroadcastStats(), combined=WizardBLEBroadcastStats(), batch=WizardBLEBroadcastStats()
        for i in 0..<23_444 {
            add(&expected,i);add(&batch,i)
            if i%397 == 396 { XCTAssertTrue(combined.merge(batch));batch=WizardBLEBroadcastStats() }
        }
        XCTAssertTrue(combined.merge(batch)); XCTAssertTrue(combined.consistent)
        XCTAssertEqual(combined,expected);XCTAssertEqual(combined.totalCallbacks,23_444)
    }
    func testMissingRSSIAndEmptyBatch() {
        var a=WizardBLEBroadcastStats(),b=WizardBLEBroadcastStats()
        a.record(rssi:127,connectable:nil,hasLocalName:false,hasManufacturerData:false,hasServiceUUIDs:false,hasServiceData:false)
        XCTAssertNil(a.rssiMin);XCTAssertTrue(a.merge(b))
        b.record(rssi:-78,connectable:true,hasLocalName:true,hasManufacturerData:false,hasServiceUUIDs:false,hasServiceData:false)
        XCTAssertTrue(a.merge(b));XCTAssertEqual(a.rssiMin,-78);XCTAssertEqual(a.rssiMax,-78)
        XCTAssertEqual(a.totalCallbacks,2);XCTAssertTrue(a.consistent)
    }
    func testInvalidAndOverflowBatchesDoNotMutate() {
        var a=WizardBLEBroadcastStats(),b=WizardBLEBroadcastStats();b.totalCallbacks=1
        XCTAssertFalse(a.merge(b));XCTAssertEqual(a.totalCallbacks,0)
        a.totalCallbacks=1_000_000_000;a.connectableCount=a.totalCallbacks
        b.connectableCount=1;let before=a
        XCTAssertFalse(a.merge(b));XCTAssertEqual(a,before)
    }
}
