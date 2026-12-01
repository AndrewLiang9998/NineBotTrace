import Foundation
import XCTest
@testable import TraceCore

final class B82AutomaticTests: XCTestCase {
    func testSevenAutomaticGroupsKeepHumanConfirmationDistinct() throws {
        var guide = WizardGuidedKeys()
        for (i, key) in WizardGuidedKeys.automaticPlan.enumerated() {
            let start = 15.0 * Double(i) + 1
            XCTAssertTrue(guide.start(key, at: start, mediaTest: true, doublePress: i == 5))
            for delta in [1.5, 4.0, 5.0, 7.5, 8.5, 11.0] { XCTAssertTrue(guide.tick(at:start + delta)) }
            XCTAssertTrue(guide.finish(at:start+11.1,as:.prompted))
            XCTAssertEqual(guide.automaticCompleted,i+1)
        }
        XCTAssertEqual(guide.completedRequiredCount,0)
        XCTAssertEqual(guide.groups[5].doublePress,true)
        XCTAssertEqual(guide.groups.flatMap(\.attempts).reduce(0){$0+$1.media},0)
        XCTAssertTrue(guide.consistent)
        XCTAssertEqual(try JSONDecoder().decode(WizardGuidedKeys.self,from:JSONEncoder().encode(guide)),guide)
    }
    func testMediaInterruptionDoesNotAdvance() {
        var guide = WizardGuidedKeys()
        XCTAssertFalse(guide.start(.left,at:1,mediaTest:true,doublePress:true))
        XCTAssertTrue(guide.start(.up,at:1,mediaTest:true))
        XCTAssertTrue(guide.tick(at:2.5))
        XCTAssertTrue(guide.finish(at:3,as:.interrupted,reason:.mediaUnavailable))
        XCTAssertEqual(guide.automaticCompleted,0)
        XCTAssertTrue(guide.consistent)
    }
    func testRideEvidenceExactRoundAndNoFabricatedVehicleSpeed() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b82-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let id=UUID(), other=UUID()
        for value in [id,other] {
            let p=root.appendingPathComponent("WizardDiagnostics/"+value.uuidString+".json")
            try FileManager.default.createDirectory(at:p.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONSerialization.data(withJSONObject:["id":value.uuidString,"timeline":[],"step":5]).write(to:p)
            var ride=B82RideEvidence(id:value,createdEpoch:1000,startUptime:100)
            ride.add(.init(sampleEpoch:1000,receivedEpoch:1001,receivedUptime:101,speedMPS:-1,speedAccuracyMPS:-1,horizontalAccuracyM:10,courseDegrees:-1,courseAccuracyDegrees:-1))
            ride.add(.init(sampleUptime:101,receivedUptime:101.02,receivedEpoch:1001.02,accelerationG:[0,0,0],gravityG:[0,0,-1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1]))
            ride.status="closed";ride.endEpoch=1002;ride.endUptime=102;ride.stopReason="operatorStopped"
            XCTAssertTrue(ride.validClosed)
            try EvidenceCatalog.storeDiagnostic(ride,id:value,kind:"ride",applicationSupport:root)
            try EvidenceCatalog.storeDiagnostic(ride,id:value,kind:"ride",applicationSupport:root)
            XCTAssertEqual(ride.locations.first?.speedMPS,-1)
            ride.omittedMotion=Int.max; XCTAssertFalse(ride.validClosed)
        }
        let records=try EvidenceCatalog.scan(applicationSupport:root).records
        let selected=EvidenceCatalog.wizardExportRecords(session:id,records:records)
        XCTAssertEqual(selected.count,2)
        XCTAssertTrue(selected.contains{$0.category=="rideTelemetry" && $0.wizardSessionID==id})
        XCTAssertFalse(selected.contains{$0.wizardSessionID==other})
        let bad=root.appendingPathComponent("SessionDiagnostics-v1/ride-"+id.uuidString+".json")
        try Data("broken".utf8).write(to:bad)
        XCTAssertTrue(EvidenceCatalog.wizardExportRecords(session:id,records:try EvidenceCatalog.scan(applicationSupport:root).records).isEmpty)
    }
}
