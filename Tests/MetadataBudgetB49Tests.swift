import Foundation
import XCTest
@testable import TraceCore

final class MetadataBudgetB49Tests: XCTestCase {
    private let offsets = [0,-28800,-3600,3600,28800]
    private func base(done: Bool = true) -> WizardDraft {
        var draft=WizardDraft(startedWall:1000,startedUptime:100)
        let observation=WizardObservation(network:.unknownWiFiIdentity,likelyBroadcastCount:0,bluetoothAvailable:true)
        draft.before=observation
        draft.timeline=[.init(epochSeconds:1000,elapsedSeconds:0,stage:.baselineStart),.init(epochSeconds:1008,elapsedSeconds:8,stage:.baselineDone)]
        if done {
            draft.step=WizardStep.done.rawValue;draft.outcome = .visible;draft.after=observation
            draft.timeline += [.init(epochSeconds:1800,elapsedSeconds:800,stage:.userVisible),.init(epochSeconds:1808,elapsedSeconds:808,stage:.observationDone)]
        } else { draft.step=WizardStep.switchToNinebot.rawValue }
        return draft
    }
    private func protocolEvidence() -> WizardProtocolEvidence {
        var evidence=WizardProtocolEvidence()
        evidence.acl.complete=1000;evidence.sourceCount=1;evidence.channelCount=1;evidence.patternCount=1
        evidence.hidSamples=(1...512).map { record in
            .init(recordIndex:record,sourceAlias:1,channelAlias:1,patternAlias:1,confirmed:true,payloadBytes:2,changed:true,
                  relativeSeconds:Double(record)/137,
                  windows:offsets.map { .init(offsetSeconds:$0,elapsedSeconds:Double(record)/137,captureState:"unknown") })
        }
        evidence.markChecks=(0..<64).flatMap { mark in offsets.map {
            .init(markIndex:mark,offsetSeconds:$0,matchedReports:1,nearestDeltaSeconds:0.0123456789,sourceAliases:[1],omittedSourceAliases:0)
        } }
        return evidence
    }
    private func sessionChecks() -> [WizardLogWindowCheck] {
        offsets.map { .init(offsetSeconds:$0,records:1000,confirmedHID:512,candidateHID:0,foregroundHID:512,
                            backgroundHID:0,unknownHID:0,boundarySamples:false,listeningHID:0,pausedHID:0,unknownCoverageHID:512) }
    }
    private func logs(_ draft: inout WizardDraft, archives: Int = 0, direct: Int = 0) {
        let evidence=protocolEvidence(),hid=ClassicHIDSummary(confirmed:512,candidates:0),windows=sessionChecks()
        draft.logChecks=[]
        for n in 0..<(archives+direct) {
            let archive=n<archives,suffix=archive ? ".zip" : ".pklg"
            draft.localLogs.append(.init(filename:"original-"+UUID().uuidString+suffix,bytes:2_000_000,sha256:String(repeating:"a",count:64)))
            if archive {
                let member=ArchiveHIDSummary.Member(records:1000,hid:hid,sessionChecks:windows,protocolEvidence:evidence)
                draft.logChecks!.append(.init(structure:.archiveChecked,records:nil,fileBytes:2_000_000,archiveFormat:.zip,archiveMembers:8,
                                             archiveHID:.init(members:Array(repeating:member,count:8),unreadable:0)))
            } else {
                draft.logChecks!.append(.init(structure:.validRecords,records:1000,fileBytes:2_000_000,bytesInspected:2_000_000,
                                             classicHID:hid,sessionChecks:windows,protocolEvidence:evidence))
            }
        }
    }
    private func maximumInputs(_ draft: inout WizardDraft, remappings: Bool = false) {
        var capture=WizardInputCapture()
        let elements=(0..<256).map { "button.other.\($0)" }
        let mapping=(0..<128).map { WizardInputRemapping(physical:"button.other.\($0)",logical:"button.a") }
        for _ in 0..<64 {
            _=capture.registerSource(channel:.gameController,elements:elements,available:256,
                                     remapped:remappings ? true : nil,remappings:remappings ? mapping : [])
        }
        capture.transition(at:8,reason:.active)
        for n in 0..<2048 { capture.record(elapsed:20+Double(n)/1000,processed:20.1+Double(n)/1000,channel:.gameController,sourceID:64,element:"button.other.0",phase:.down) }
        if draft.step==WizardStep.done.rawValue { capture.close(at:800) }
        var operation=WizardOperationEvidence();operation.inputCapture=capture
        draft.operationEvidence=operation
    }
    private func protocols(_ draft: WizardDraft) -> [WizardProtocolEvidence] {
        (draft.logChecks ?? []).flatMap { ($0.protocolEvidence.map { [$0] } ?? []) + ($0.archiveHID?.members.compactMap(\.protocolEvidence) ?? []) }
    }
    private func assertBounded(_ draft: WizardDraft, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertLessThanOrEqual(try WizardMetadataBudget.sizes(of:draft).maximum,900_000,file:file,line:line)
        XCTAssertTrue(draft.isValid(step:WizardStep(rawValue:draft.step)!),file:file,line:line)
    }

    func testOrdinaryDraftRemainsByteForByteUnchanged() throws {
        let draft=base(),encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let result=try WizardMetadataBudget.compact(draft)
        XCTAssertNil(result.metadataBudget)
        XCTAssertEqual(try encoder.encode(result),try encoder.encode(draft))
    }
    func testPrettyOnlyOverflowIsCompactedAndReportAlsoFits() throws {
        var draft=base();logs(&draft,direct:4)
        XCTAssertTrue(draft.isValid(step:.done))
        let before=try WizardMetadataBudget.sizes(of:draft)
        XCTAssertGreaterThanOrEqual(before.prettyReport,1_000_000)
        let result=try WizardMetadataBudget.compact(draft)
        try assertBounded(result)
        XCTAssertNotNil(result.metadataBudget)
        XCTAssertEqual(result.localLogs,draft.localLogs)
        XCTAssertEqual(result.logChecks?.map(\.sessionChecks),draft.logChecks?.map(\.sessionChecks))
        XCTAssertEqual(result.logChecks?.map(\.classicHID),draft.logChecks?.map(\.classicHID))
    }
    func testMaximumSixteenArchivesPreserveCountsOriginalsAndClockHypotheses() throws {
        var draft=base();logs(&draft,archives:16);maximumInputs(&draft,remappings:true)
        XCTAssertTrue(draft.isValid(step:.done))
        let result=try WizardMetadataBudget.compact(draft)
        try assertBounded(result)
        XCTAssertEqual(result.localLogs,draft.localLogs)
        XCTAssertEqual(result.timeline,draft.timeline)
        XCTAssertEqual(result.operationEvidence?.inputCapture?.lastEvent,draft.operationEvidence?.inputCapture?.lastEvent)
        XCTAssertEqual(result.operationEvidence?.inputCapture?.totalEvents,2048)
        for (before,after) in zip(draft.logChecks!,result.logChecks!) {
            XCTAssertEqual(before.archiveHID?.members.map(\.records),after.archiveHID?.members.map(\.records))
            XCTAssertEqual(before.archiveHID?.members.map(\.hid),after.archiveHID?.members.map(\.hid))
            XCTAssertEqual(before.archiveHID?.members.map(\.sessionChecks),after.archiveHID?.members.map(\.sessionChecks))
        }
        let beforeSamples=protocols(draft).reduce(0) { $0+$1.hidSamples.count },afterSamples=protocols(result).reduce(0) { $0+$1.hidSamples.count }
        XCTAssertEqual(result.metadataBudget?.protocolSamplesRemoved,beforeSamples-afterSamples)
        for evidence in protocols(result) {
            XCTAssertEqual(evidence.hidSamples.count+evidence.omittedHIDSamples,512)
            if let marks=evidence.markChecks {
                for group in Dictionary(grouping:marks,by: \.markIndex).values { XCTAssertEqual(Set(group.map(\.offsetSeconds)),Set(offsets)) }
            }
        }
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        XCTAssertEqual(try encoder.encode(result),try encoder.encode(WizardMetadataBudget.compact(result)))
    }
    func testRunningInputCompactionAllowsNewSourceNewEventsAndCheckpoint() throws {
        var draft=base(done:false);maximumInputs(&draft,remappings:true)
        XCTAssertTrue(draft.isValid(step:.switchToNinebot))
        XCTAssertGreaterThanOrEqual(try WizardMetadataBudget.sizes(of:draft).maximum,1_000_000)
        var result=try WizardMetadataBudget.compact(draft)
        try assertBounded(result)
        var operation=try XCTUnwrap(result.operationEvidence)
        let before=try XCTUnwrap(operation.inputCapture)
        XCTAssertGreaterThan(before.omittedSources,0)
        let source=try XCTUnwrap(operation.registerInputSource(channel:.gameController,elements:["button.other.42"],available:1))
        XCTAssertEqual(source,65)
        operation.observePublicInput(element:"button.other.42",phase:.down,elapsed:30,processed:30.1,channel:.gameController,sourceID:source)
        XCTAssertEqual(operation.inputCapture?.totalEvents,2049)
        XCTAssertEqual(operation.inputCapture?.lastEvent?.sequence,2049)
        XCTAssertEqual(operation.inputCapture?.sources.count,before.sources.count)
        if before.omittedEvents > 0 { XCTAssertEqual(operation.inputCapture?.events.count,before.events.count) }
        XCTAssertTrue(operation.consistent)
        result.operationEvidence=operation
        result=try WizardMetadataBudget.compact(result)
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer {try? FileManager.default.removeItem(at:root)}
        try WizardDraftStore.writeCheckpoint(result,root:root)
        let restored=try WizardDraftStore.read(root.appendingPathComponent("current.json"))
        XCTAssertEqual(restored.operationEvidence?.inputCapture?.lastEvent?.sequence,2049)
        XCTAssertEqual(restored.metadataBudget,result.metadataBudget)
        try assertBounded(restored)
    }
    func testBudgetReportBuilderEqualsCompletedExport() throws {
        var draft=base();maximumInputs(&draft)
        let bounded=try WizardMetadataBudget.compact(draft)
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        XCTAssertEqual(String(decoding:try encoder.encode(WizardMetadataBudget.report(for:bounded)),as:UTF8.self),bounded.reportJSON())
    }
    func testMalformedEvidenceCannotBecomeValidByDeletingDetails() {
        var draft=base();logs(&draft,direct:4)
        draft.logChecks![0].protocolEvidence!.hidSamples[0].windows=[.init(offsetSeconds:0,elapsedSeconds:-1,captureState:"unknown")]
        XCTAssertFalse(draft.isValid(step:.done))
        XCTAssertThrowsError(try WizardMetadataBudget.compact(draft))
    }
}
