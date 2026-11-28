import Foundation
import XCTest
@testable import TraceCore

final class ParserB49Tests: XCTestCase {
    private func le(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded:n),UInt8(truncatingIfNeeded:n>>8)] }
    private func be(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded:n>>24),UInt8(truncatingIfNeeded:n>>16),UInt8(truncatingIfNeeded:n>>8),UInt8(truncatingIfNeeded:n)] }
    private func record(_ type: UInt8, _ bytes: [UInt8], time: Int = 100) -> Data { Data(be(bytes.count+9)+be(time)+be(0)+[type]+bytes) }
    private func acl(_ cid: Int, _ body: [UInt8], handle: Int = 0x40) -> [UInt8] { le(handle|0x2000)+le(body.count+4)+le(body.count)+le(cid)+body }
    private func pieces(_ cid: Int, _ body: [UInt8], handle: Int = 0x40, cut: Int) -> [[UInt8]] {
        let bytes = le(body.count)+le(cid)+body
        return [le(handle|0x2000)+le(cut)+Array(bytes.prefix(cut)),le(handle|0x1000)+le(bytes.count-cut)+Array(bytes.dropFirst(cut))]
    }
    private func setup(_ observer: inout ClassicHIDObserver, psm: Int = 0x13) {
        observer.observe(type:2,data:acl(1,[2,1,4,0]+le(psm)+le(0x40)))
        observer.observe(type:3,data:acl(1,[3,1,8,0]+le(0x41)+le(0x40)+[0,0,0,0]))
    }
    private func inspect(_ bytes: Data) throws -> PKLGFilterSummary {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pklg")
        defer { try? FileManager.default.removeItem(at:file) }
        try bytes.write(to:file)
        return try PKLGMetadataReader.parse(url:file)
    }
    private func phases() -> [WizardTimelineEvent] {
        [(1000.0,WizardStage.baselineStart),(1010,.baselineDone),(1040,.observationDone)].map { .init(epochSeconds:$0.0,elapsedSeconds:$0.0-1000,stage:$0.1) }
    }

    func testShortATTConfirmationAndWriteResponseCountInBothEntrypoints() throws {
        let bytes=record(3,acl(4,[0x1E]))+record(3,acl(4,[0x13]))+record(3,acl(4,[0x1B,1,0,0x55]))
        let metadata=try inspect(bytes),stream=try PacketLogger.detailed(bytes,wallStart:99,durationMs:2000)
        XCTAssertEqual(metadata.attPackets,3)
        XCTAssertEqual(stream.coverage.completeATT,3)
        XCTAssertEqual(metadata.protocolEvidence?.acl.complete,3)
    }
    func testFragmentedChannelSetupAndHIDAreReassembled() {
        var observer=ClassicHIDObserver()
        for piece in pieces(1,[2,1,4,0,0x13,0,0x40,0],cut:6) { XCTAssertEqual(observer.observe(type:2,data:piece),0) }
        observer.observe(type:3,data:acl(1,[3,1,8,0,0x41,0,0x40,0,0,0,0,0]))
        let input=pieces(0x40,[0xA1,1,0x20],cut:5)
        XCTAssertEqual(observer.observe(type:3,data:input[0],epoch:100),0)
        XCTAssertEqual(observer.observe(type:3,data:input[1],epoch:101),1)
        XCTAssertEqual(observer.summary.confirmed,1)
        XCTAssertEqual(observer.protocolEvidence.acl.reassembled,2)
        XCTAssertEqual(observer.protocolEvidence.acl.pending,0)
        XCTAssertTrue(observer.protocolEvidence.consistent(records:5,hid:observer.summary))
    }
    func testOrphanContinuationIsMissingContextNotMalformedACL() {
        var observer=ClassicHIDObserver()
        let fragment=pieces(0x40,[0xA1,1,0x20],cut:5)[1]
        XCTAssertEqual(observer.observe(type:3,data:fragment),0)
        XCTAssertEqual(observer.protocolEvidence.acl.discarded,1)
        XCTAssertEqual(observer.protocolEvidence.acl.malformed,0)
        XCTAssertEqual(observer.summary.confirmed,0)
    }
    func testFragmentLimitsAndResetInvalidatePendingStreams() {
        var observer=ClassicHIDObserver()
        for handle in 1...65 { observer.observe(type:3,data:pieces(0x40,[0xA1,1,0x20],handle:handle,cut:5)[0]) }
        XCTAssertEqual(observer.protocolEvidence.acl.pending,64)
        XCTAssertEqual(observer.protocolEvidence.acl.limitDrops,1)
        observer.observe(type:1,data:[0x0E,4,1,3,0x0C,0])
        XCTAssertEqual(observer.protocolEvidence.acl.pending,0)
        XCTAssertEqual(observer.protocolEvidence.acl.discarded,64)
        XCTAssertTrue(observer.protocolEvidence.consistent(records:66,hid:observer.summary))
    }
    func testResetAndLEHandleReuseCannotInheritClassicHID() {
        var observer=ClassicHIDObserver();setup(&observer)
        XCTAssertEqual(observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20])),1)
        observer.observe(type:1,data:[0x0E,4,1,3,0x0C,0])
        observer.observe(type:1,data:[0x3E,19,1,0,0x40,0,0,1,1,2,3,4,5,6,0x18,0,0,0,0x2A,0,0])
        XCTAssertEqual(observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20])),2)
        XCTAssertEqual(observer.protocolEvidence.hidSamples.map(\.sourceAlias),[1,2])
    }
    func testSuccessfulDifferentPSMReusingCIDRemovesOldConfirmation() {
        var observer=ClassicHIDObserver();setup(&observer)
        XCTAssertEqual(observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20])),1)
        setup(&observer,psm:0x17)
        // Known AVCTP is not an unknown HID candidate even if bytes resemble HID.
        XCTAssertEqual(observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20])),0)
        XCTAssertEqual(observer.protocolEvidence.hidSamples.map(\.channelAlias),[1])
        XCTAssertEqual(observer.protocolEvidence.mediaWire?.counts["in.other"],1)
    }
    func testMismatchedDisconnectCannotEraseAnotherChannel() {
        var observer=ClassicHIDObserver();setup(&observer)
        observer.observe(type:2,data:acl(1,[6,9,4,0,0x41,0,0x42,0]))
        XCTAssertEqual(observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20])),1)
        observer.observe(type:3,data:acl(1,[7,9,4,0,0x41,0,0x40,0]))
        XCTAssertEqual(observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20])),2)
    }
    func testClockDisagreementNegativeElapsedAndOversizedWindowRejected() {
        XCTAssertNil(WizardLogWindowSpec(timeline:phases(),clockValid:true,omitted:0,simulated:true))
        let drift=[WizardTimelineEvent(epochSeconds:1000,elapsedSeconds:0,stage:.baselineStart),.init(epochSeconds:1040,elapsedSeconds:20,stage:.observationDone)]
        XCTAssertNil(WizardLogWindowSpec(timeline:drift,clockValid:true,omitted:0))
        let long=[WizardTimelineEvent(epochSeconds:1000,elapsedSeconds:0,stage:.baselineStart),.init(epochSeconds:5000,elapsedSeconds:4000,stage:.observationDone)]
        XCTAssertNil(WizardLogWindowSpec(timeline:long,clockValid:true,omitted:0))
        let negative=[WizardTimelineEvent(epochSeconds:1000,elapsedSeconds:-1,stage:.baselineStart),.init(epochSeconds:1040,elapsedSeconds:39,stage:.observationDone)]
        XCTAssertNil(WizardLogWindowSpec(timeline:negative,clockValid:true,omitted:0))
    }
    func testUnknownCoverageAndAnonymousMarkProximityRemainExplicit() throws {
        let mark=WizardInputMark(elapsedSeconds:25,expected:.up)
        let spec=try XCTUnwrap(WizardLogWindowSpec(timeline:phases(),clockValid:true,omitted:0,marks:[mark]))
        var observer=ClassicHIDObserver(window:spec);setup(&observer)
        observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20]),epoch:1025)
        let evidence=observer.protocolEvidence
        XCTAssertEqual(evidence.hidSamples.first?.windows?.first?.captureState,"unknown")
        let matched=try XCTUnwrap(evidence.markChecks?.first { $0.offsetSeconds==0 })
        XCTAssertEqual(matched.matchedReports,1);XCTAssertEqual(matched.nearestDeltaSeconds,0)
        let json=String(decoding:try JSONEncoder().encode(evidence),as:UTF8.self)
        XCTAssertFalse(json.contains("A10120"));XCTAssertFalse(json.contains("expected"));XCTAssertFalse(json.contains("address"))
        var tracker=WizardLogWindowTracker(spec);tracker.observe(epoch:1025,hid:1)
        XCTAssertEqual(tracker.finish().first?.unknownCoverageHID,1)
        XCTAssertEqual(tracker.finish().first?.listeningHID,0)
    }
    func testSampleLimitDoesNotStopCountingOrPatternComparison() {
        var observer=ClassicHIDObserver();setup(&observer)
        for n in 0..<513 { observer.observe(type:3,data:acl(0x40,[0xA1,1,0x20]),epoch:Double(n)) }
        XCTAssertEqual(observer.summary.confirmed,513)
        XCTAssertEqual(observer.protocolEvidence.hidSamples.count,512)
        XCTAssertEqual(observer.protocolEvidence.omittedHIDSamples,1)
        XCTAssertEqual(observer.protocolEvidence.patternCount,1)
        XCTAssertEqual(observer.protocolEvidence.hidSamples.last?.changed,false)
        XCTAssertTrue(observer.protocolEvidence.consistent(records:515,hid:observer.summary))
    }
    func testActualListeningIntervalsAreSeparateFromForeground() throws {
        var capture=WizardInputCapture()
        capture.intervals=[.init(startSeconds:0,endSeconds:20,state:.paused,reason:.baseline),
                           .init(startSeconds:20,endSeconds:30,state:.listening,reason:.active),
                           .init(startSeconds:30,endSeconds:40,state:.paused,reason:.inactive)]
        XCTAssertTrue(capture.consistent)
        var spec=try XCTUnwrap(WizardLogWindowSpec(timeline:phases(),clockValid:true,omitted:0,inputCapture:capture))
        var tracker=WizardLogWindowTracker(spec)
        for epoch in [1015.0,1025,1035] { tracker.observe(epoch:epoch,hid:1) }
        XCTAssertEqual(tracker.finish().first?.foregroundHID,3)
        XCTAssertEqual(tracker.finish().first?.listeningHID,1)
        XCTAssertEqual(tracker.finish().first?.pausedHID,2)
        capture.omittedIntervals=1
        spec=try XCTUnwrap(WizardLogWindowSpec(timeline:phases(),clockValid:true,omitted:0,inputCapture:capture))
        XCTAssertEqual(spec.captureState(at:1025),"unknown")
    }
    func testTruncatedFileCannotPublishManualMarkCorrelation() throws {
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".pklg")
        defer {try? FileManager.default.removeItem(at:file)}
        let bytes=record(3,acl(0x40,[0xA1,1,0x20]),time:1025)+Data([1])
        try bytes.write(to:file)
        let spec=try XCTUnwrap(WizardLogWindowSpec(timeline:phases(),clockValid:true,omitted:0,marks:[.init(elapsedSeconds:25,expected:.up)]))
        let result=try PKLGMetadataReader.parse(url:file,window:spec)
        XCTAssertNotEqual(result.integrityStatus,"valid")
        XCTAssertEqual(result.classicHID?.candidates,1)
        XCTAssertNil(result.sessionChecks);XCTAssertNil(result.protocolEvidence?.markChecks)
        XCTAssertNil(result.protocolEvidence?.hidSamples.first?.windows)
    }
    func testStoredAndDeflatedZIPReachActualSwiftArchiveEntrypoints() throws {
        // Synthetic one-record PKLG fixtures. No user trace or device identity.
        let fixtures=[
            "UEsDBBQAAAAAAAAAIVCSEAMXDQAAAA0AAAAOAAAAYmx1ZXRvb3RoLnBrbGcAAAAJAAAAZAAAAAABUEsBAhQDFAAAAAAAAAAhUJIQAxcNAAAADQAAAA4AAAAAAAAAAAAAAIABAAAAAGJsdWV0b290aC5wa2xnUEsFBgAAAAABAAEAPAAAADkAAAAAAA==",
            "UEsDBBQAAAAIAAAAIVCSEAMXDQAAAA0AAAAOAAAAYmx1ZXRvb3RoLnBrbGdjYGDgZGBgSAFiBkYAUEsBAhQDFAAAAAgAAAAhUJIQAxcNAAAADQAAAA4AAAAAAAAAAAAAAIABAAAAAGJsdWV0b290aC5wa2xnUEsFBgAAAAABAAEAPAAAADkAAAAAAA=="
        ]
        for fixture in fixtures {
            let bytes=try XCTUnwrap(Data(base64Encoded:fixture))
            let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".zip")
            defer {try? FileManager.default.removeItem(at:file)}
            try bytes.write(to:file)
            let check=try WizardArchiveInspector.inspect(file,receiptBytes:Int64(bytes.count))
            XCTAssertEqual(check.structure,.archiveChecked);XCTAssertEqual(check.archiveFormat,.zip)
            let summary=try WizardArchiveHIDInspector.inspect(file)
            XCTAssertEqual(summary.members.count,1);XCTAssertEqual(summary.members.first?.records,1)
            XCTAssertTrue(summary.consistent)
            XCTAssertEqual(try ArchiveImport.detailed(file,wallStart:99,durationMs:2000).parsed,1)
        }
    }
}
