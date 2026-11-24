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
            XCTAssertEqual(report.windows.first?.attAvailable,false)
            XCTAssertEqual(report.windows(for:selection).first?.attAvailable,true)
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
    func testDiagnosticPurposeAndSlots()throws {
        for _ in 0..<100 {
            XCTAssertFalse(TracePurpose.projection.permits(.up))
            XCTAssertFalse(TracePurpose.buttons.permits(.navigationOn))
            XCTAssertTrue(TracePurpose.buttons.permits(.up))
            XCTAssertEqual(Set([TraceSlot(purpose:.projection,source:.live).storageComponent,
                TraceSlot(purpose:.projection,source:.systemWindow).storageComponent,
                TraceSlot(purpose:.buttons,source:.live).storageComponent,
                TraceSlot(purpose:.buttons,source:.systemWindow).storageComponent]).count,4)
            var r=Recorder(start:10,selectedBLE:false,purpose:.projection)
            XCTAssertFalse(r.add(Event(ms:0,kind:.key,key:.up),now:10))
            XCTAssertFalse(r.add(Event(ms:0,kind:.marker,marker:.up),now:10))
            XCTAssertTrue(r.add(Event(ms:0,kind:.marker,marker:.navigationOn),now:10))
            let report=try XCTUnwrap(r.finish(.user,now:30))
            XCTAssertEqual(report.effectivePurpose,.projection)
            XCTAssertTrue(UploadPolicy.destination(report).path.contains("/reports/projection/live/"))
        }
    }
    func testProjectionWindowsDoNotDoubleCountAndKeepDirection() {
        for _ in 0..<100 {
            let report=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:40000,selectedBLE:false,
                stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline),Event(ms:10000,kind:.marker,marker:.navigationOn),Event(ms:24000,kind:.marker,marker:.navigationVisible)],purpose:.projection)
            let hci=HCISelection(linkAlias:1,events:[
                ATTEvent(ms:9999,direction:.peerToPhone,kind:.notify,attributeAlias:1,valueBytes:2),
                ATTEvent(ms:10000,direction:.phoneToPeer,kind:.write,attributeAlias:1,valueBytes:3),
                ATTEvent(ms:23999,direction:.peerToPhone,kind:.notify,attributeAlias:2,valueBytes:4),
                ATTEvent(ms:24000,direction:.peerToPhone,kind:.notify,attributeAlias:2,valueBytes:4)
            ],omitted:0,source:"synthetic")
            let w=report.windows(for:hci)
            XCTAssertEqual(w.map(\.durationMs),[10000,14000,16000])
            XCTAssertEqual(w.map(\.attInbound),[1,1,1])
            XCTAssertEqual(w.map(\.attOutbound),[0,1,0])
            XCTAssertEqual(w[1].notificationCount,1)
            XCTAssertEqual(w[1].signatures.count,2)
        }
    }
    func testClockAndUploadRevisionIsolation()throws {
        for _ in 0..<100 {
            XCTAssertEqual(WindowClock.elapsed(wallStart:1000,uptimeStart:50,wall:1020,uptime:70),20)
            XCTAssertNil(WindowClock.elapsed(wallStart:1000,uptimeStart:50,wall:1100,uptime:70))
            XCTAssertNil(WindowClock.elapsed(wallStart:1000,uptimeStart:50,wall:1020,uptime:1))
            var r=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:1000,selectedBLE:false,
                stop:.systemWindow,events:[],purpose:.buttons)
            let original=UploadPolicy.destination(r)
            r.archiveEvidence=ArchiveEvidence(parsedLogs:1,unsupportedLogs:0,candidateLinks:0,retainedEvents:0,omittedEvents:0)
            r.revised()
            XCTAssertNotEqual(original,UploadPolicy.destination(r))
            XCTAssertEqual(UploadPolicy.destination(r),UploadPolicy.destination(r))
            let json=String(decoding:try r.json(),as:UTF8.self)
            XCTAssertTrue(json.contains("candidateLinks"))
            XCTAssertFalse(json.contains("uptimeStart"))
            XCTAssertFalse(json.contains("wallStart"))
        }
    }
    func testCandidateAnalysisRequiresRepeatedEvidenceAndExportsOnlySummary()throws {
        for _ in 0..<100 {
            let r=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:40000,selectedBLE:false,
                stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline),
                  Event(ms:10000,kind:.marker,marker:.up),Event(ms:20000,kind:.marker,marker:.up),Event(ms:30000,kind:.marker,marker:.up)],purpose:.buttons)
            func selection(_ times:[Int],omitted:Int=0)->HCISelection {
                HCISelection(linkAlias:1234,events:times.map{ATTEvent(ms:$0,direction:.peerToPhone,kind:.notify,attributeAlias:4567,valueBytes:99)},omitted:omitted,source:"synthetic")
            }
            XCTAssertTrue(CandidateAnalysis.summarize(report:r,links:[selection([11000])]).isEmpty)
            XCTAssertTrue(CandidateAnalysis.summarize(report:r,links:[selection([11000,21000,31000],omitted:1)]).isEmpty)
            let summary=CandidateAnalysis.summarize(report:r,links:[selection([11000,21000,31000]),selection([1000,11000,21000,31000])])
            XCTAssertEqual(summary.count,1)
            XCTAssertEqual(summary.first?.supportingWindows,3)
            var out=r;out.candidateSummaries=summary
            let encoded=String(decoding:try out.json(),as:UTF8.self)
            XCTAssertFalse(encoded.contains("attributeAlias"))
            XCTAssertFalse(encoded.contains("\"linkAlias\""))
            XCTAssertFalse(encoded.contains("\"valueBytes\""))
            XCTAssertNil(out.hci)
        }
    }
    func testLongerProjectionWindowIsBoundedByNextMarker() {
        for _ in 0..<100 {
            let r=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:85000,selectedBLE:false,
                stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline),Event(ms:10000,kind:.marker,marker:.navigationOn),Event(ms:70000,kind:.marker,marker:.navigationVisible)],purpose:.projection)
            let h=HCISelection(linkAlias:1,events:[ATTEvent(ms:50000,direction:.phoneToPeer,kind:.write,attributeAlias:1,valueBytes:3)],omitted:0,source:"synthetic")
            XCTAssertEqual(r.windows(for:h)[1].durationMs,60000)
            XCTAssertEqual(r.windows(for:h)[1].attOutbound,1)
            XCTAssertEqual(CandidateAnalysis.summarize(report:r,links:[h]).count,1)
        }
    }
    func testConfirmedButtonTrialAndSafeStop()throws {
        for _ in 0..<100 {
            var r=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:180000,selectedBLE:false,
                stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline)],purpose:.buttons,buttonTrials:[])
            XCTAssertFalse(r.beginTrial(.navigationOn,at:10000))
            XCTAssertFalse(r.beginTrial(.up,at:9999))
            XCTAssertTrue(r.beginTrial(.up,at:10000))
            XCTAssertFalse(r.beginTrial(.down,at:20000))
            XCTAssertFalse(r.decideTrial(confirmed:true,at:19999))
            XCTAssertTrue(r.decideTrial(confirmed:false,at:20000))
            XCTAssertEqual(r.confirmedCount(.up),0)
            XCTAssertTrue(r.beginTrial(.up,at:20000))
            XCTAssertTrue(r.decideTrial(confirmed:true,at:30000))
            XCTAssertEqual(r.confirmedCount(.up),1)
            XCTAssertTrue(r.beginTrial(.up,at:30000))
            r.interruptTrial(at:31000);r.durationMs=31000
            XCTAssertNil(r.pendingTrial);XCTAssertEqual(r.confirmedCount(.up),1)
            XCTAssertEqual(r.windows.map(\.trialOutcome),[nil,.retry,.confirmed,.interrupted])
            XCTAssertEqual(r.windows.filter{r.usableButtonWindow($0)}.map(\.ms),[20000])
            XCTAssertFalse(r.beginTrial(.up,at:31000))
            let restored=try JSONDecoder().decode(Report.self,from:JSONEncoder().encode(r))
            XCTAssertEqual(restored.confirmedCount(.up),1)
        }
    }
    func testProjectionOrderAndPersistentReceipt()throws {
        for _ in 0..<100 {
            var r=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:30000,selectedBLE:false,
                stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline)],purpose:.projection)
            XCTAssertFalse(r.permitsProjectionMarker(.navigationVisible))
            XCTAssertTrue(r.permitsProjectionMarker(.navigationOn))
            r.events.append(Event(ms:10000,kind:.marker,marker:.navigationOn))
            XCTAssertFalse(r.permitsProjectionMarker(.navigationOff))
            XCTAssertTrue(r.permitsProjectionMarker(.navigationNotVisible))
            r.events.append(Event(ms:15000,kind:.marker,marker:.navigationNotVisible))
            XCTAssertFalse(r.permitsProjectionMarker(.navigationVisible))
            XCTAssertTrue(r.permitsProjectionMarker(.navigationOff))
            let receipt=try JSONDecoder().decode(UploadReceipt.self,from:JSONEncoder().encode(UploadReceipt(r)))
            XCTAssertTrue(receipt.matches(r))
            r.revised();XCTAssertFalse(receipt.matches(r))
        }
    }
    func testPacketCoverageAccounting()throws {
        for _ in 0..<100 {
            var data=frame(3,att(1))
            var frag=att(2);frag[1]=0x10;data.append(frame(3,frag))
            var other=att(3);other[6]=6;data.append(frame(3,other))
            data.append(frame(3,[1,0,8,0]))
            data.append(frame(0,[0,0]))
            let p=try PacketLogger.detailed(data,wallStart:1000,durationMs:2000)
            XCTAssertEqual(p.coverage.inWindowRecords,5)
            XCTAssertEqual(p.coverage.completeATT,1)
            XCTAssertEqual(p.coverage.fragmentedACL,1)
            XCTAssertEqual(p.coverage.otherChannelACL,1)
            XCTAssertEqual(p.coverage.malformedACL,1)
            XCTAssertEqual(p.coverage.otherRecords,1)
        }
    }
    func testRevisionMigrationAndConfirmationReserve()throws {
        for _ in 0..<100 {
            var r=Report(schemaVersion:1,sessionID:UUID(),source:.systemWindow,durationMs:180000,
                selectedBLE:false,stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline)],purpose:.buttons,buttonTrials:[])
            let old=UploadReceipt(r)
            XCTAssertTrue(r.migrateEncoding());XCTAssertEqual(r.schemaVersion,2)
            XCTAssertFalse(old.matches(r));let revision=r.revision
            XCTAssertFalse(r.migrateEncoding());XCTAssertEqual(r.revision,revision)
            XCTAssertFalse(r.beginTrial(.up,at:167001))
            XCTAssertTrue(r.beginTrial(.up,at:167000))
            XCTAssertTrue(r.decideTrial(confirmed:true,at:179500))
        }
    }
    func testConfirmedWindowsOnlyAndBoundedPatterns()throws {
        for _ in 0..<100 {
            var r=Report(schemaVersion:2,sessionID:UUID(),source:.systemWindow,durationMs:180000,
                selectedBLE:false,stop:.systemWindow,events:[Event(ms:0,kind:.marker,marker:.baseline)],purpose:.buttons,buttonTrials:[])
            XCTAssertTrue(r.beginTrial(.up,at:10000));XCTAssertTrue(r.decideTrial(confirmed:false,at:20000))
            for ms in [20000,30000,40000] {XCTAssertTrue(r.beginTrial(.up,at:ms));XCTAssertTrue(r.decideTrial(confirmed:true,at:ms+10000))}
            XCTAssertFalse(r.beginTrial(.up,at:50000))
            r.durationMs=50000
            let link=HCISelection(linkAlias:99,events:[11000,21000,31000,41000].map{ATTEvent(ms:$0,direction:.peerToPhone,kind:.notify,attributeAlias:87,valueBytes:12)},omitted:0,source:"synthetic")
            let s=CandidateAnalysis.summarize(report:r,links:[link])
            XCTAssertEqual(s.first?.supportingWindows,3)
            XCTAssertEqual(s.first?.counts.map(\.startMs),[0,20000,30000,40000])
            XCTAssertEqual(s.first?.counts.last?.patterns?.first?.sizeBucket,"9-16")
            XCTAssertEqual(s.first?.counts.last?.patterns?.first?.twoSecondBins,[1,0,0,0,0])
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
