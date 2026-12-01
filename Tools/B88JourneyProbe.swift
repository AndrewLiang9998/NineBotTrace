import Foundation
import XCTest
@testable import TraceCore

// Host integration: the actual production polling coordinator, sensor buffer,
// journal, source inventory and ZIP writer. Radio/Apple callbacks are synthetic.
final class B88JourneyProbe: XCTestCase {
    func testStressRound1FullRateAllSources() throws { try journey(round:1) }
    func testStressRound2SaturatedBLEChoosesMeasuredLowerRate() throws { try journey(round:2) }
    func testStressRound3DisconnectLateReplyAndRecovery() throws { try journey(round:3) }
    func testStressRound4DeniedGPSStillExportsPartialEvidence() throws { try journey(round:4) }
    func testStressRound5StorageFailureNeverReportsComplete() throws { try journey(round:5) }

    private func journey(round:Int) throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("b88-journey-\(round)-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let run=UUID(); var link=UUID(), limits=SpeedStreamRecorder.Limits()
        if round==5 { limits.totalBytes=128*1024 }
        let recorder=try SpeedStreamRecorder(root:root,sessionID:run,limits:limits)
        let sensors=SpeedSensorBuffer(); sensors.attach(recorder); sensors.beginLiveWindow(at:100)
        let sensorTicket=sensors.begin()
        var polling=SpeedPollingCoordinator(); polling.begin(now:100,linkID:link)
        var now=100.0, sensorTick=0, riding=false, rideStart=Double.infinity, recovered=false, requestID=0
        var report=SpeedBenchmarkEvidence(id:run,createdEpoch:1_700_000_100,startUptime:100)
        report.captureBuild="0.9.64-B92";report.authVerified=true;report.motionAvailable=true
        report.locationAuthorization=round==4 ? "deniedOrRestricted" : "precise"
        var rawCount=0, gpsCount=0, baroCount=0, oldReplyRejected=false
        func speed(_ time:Double) -> Double {
            let t=time-rideStart
            if !riding || t<5 { return 0 }
            if t<25 { return (t-5)*1.5 }
            if t<120 { return 30+5*sin(t/8) }
            if t<145 { return max(0,30-(t-120)*1.2) }
            return 0
        }
        func advance(_ target:Double) throws {
            while 100+Double(sensorTick)/100<=target {
                let t=100+Double(sensorTick)/100, receipt=t+0.002, epoch=1_700_000_000+receipt
                let a:[Double]=[riding ? 0.01*sin(t) : 0,0,0]
                sensors.append(.init(sampleUptime:t,receivedUptime:receipt,receivedEpoch:epoch,
                    accelerationG:a,gravityG:[0,0,1],rotationRadPerSecond:[0,0,0],attitudeQuaternion:[0,0,0,1]),ticket:sensorTicket)
                sensors.appendRaw(.init(sensor:"accelerometer",sampleUptime:t,receivedUptime:receipt,receivedEpoch:epoch,
                    vector:[a[0],0,1],unit:"gIncludingGravity"),sensor:"accelerometer",ticket:sensorTicket)
                sensors.appendRaw(.init(sensor:"gyroscope",sampleUptime:t,receivedUptime:receipt,receivedEpoch:epoch,
                    vector:[0,0,0.001],unit:"radPerSecondUncorrected"),sensor:"gyroscope",ticket:sensorTicket)
                rawCount+=1
                if sensorTick%100==0 && round != 4 {
                    var location=B82RideEvidence.Location(sampleEpoch:1_700_000_000+t,receivedEpoch:epoch,receivedUptime:receipt,
                        speedMPS:speed(t)/3.6,speedAccuracyMPS:0.2,horizontalAccuracyM:3,courseDegrees:90,courseAccuracyDegrees:3)
                    location.preciseAuthorization=true; location.simulatedBySoftware=false; location.producedByAccessory=false
                    report.locations.append(location)
                    sensors.appendGPS(.init(location:location,batchID:UUID(),batchIndex:0,batchCount:1,
                        altitudeM:40,verticalAccuracyM:4,ellipsoidalAltitudeM:41,relativeDisplacement:nil),ticket:sensorTicket)
                    gpsCount+=1
                }
                if sensorTick%100==0 {
                    sensors.appendBarometer(.init(segmentID:run,sampleUptime:t,receivedUptime:receipt,receivedEpoch:epoch,
                        relativeAltitudeM:sin(t/30),pressureKPa:101.3),ticket:sensorTicket);baroCount+=1
                }
                // Virtual time can outrun disk by orders of magnitude. Barriers
                // every simulated second bound test ingress without a real sleep.
                if sensorTick%100==99 { try recorder.flush() }
                sensorTick+=1
            }
            now=target
        }
        var loops=0, stoppedForStorage=false
        while true {
            loops+=1; XCTAssertLessThan(loops,100_000); if loops>=100_000 { break }
            switch polling.next(now:now) {
            case .wait(let delay): try advance(now+max(0.0001,delay))
            case .read(let request):
                requestID+=1
                var read=SpeedReadObservation(id:requestID,stage:request.stage,targetHz:request.rate,register:request.register,queuedUptime:now)
                read.linkID=link;read.firstSubmittedUptime=now;read.submittedUptime=now;read.chunks=1
                if round==3,riding,!recovered,now-rideStart>40,request.register==0x26 {
                    read.result="timeout";read.handledUptime=now+0.9
                    try advance(now+0.9);polling.complete(read,at:now);report.reads.append(read)
                    _=recorder.append("VehicleSpeed",read)
                    let oldLink=link;link=UUID()
                    XCTAssertFalse(polling.resumeAfterDisconnect(now:now,linkID:oldLink,rate:polling.selectedHz ?? 50,riding:true))
                    try advance(now+1)
                    XCTAssertTrue(polling.resumeAfterDisconnect(now:now,linkID:link,rate:40,riding:true))
                    recovered=true;report.reconnects=1
                    continue
                }
                let latency=round==2 ? 0.028 : 0.001
                try advance(now+latency)
                let raw:UInt16
                switch request.register {
                case 0x26:raw=UInt16(max(0,min(3000,(speed(now)*10).rounded())))
                case 0x33:raw=6000
                case 0xb5:raw=83
                case 0xbd:raw=UInt16(bitPattern:Int16(-25))
                case 0xba:raw=180
                case 0xb9:raw=10
                default:raw=300
                }
                read.raw=[UInt8(truncatingIfNeeded:raw),UInt8(truncatingIfNeeded:raw>>8)]
                read.value=SpeedReplyPolicy.decode(source:1,destination:0x3e,command:4,register:request.register,
                    payload:read.raw!,expectedRegister:request.register,replyCommand:4)
                read.source=1;read.destination=0x3e;read.command=4;read.receivedUptime=now
                read.firstNotificationUptime=now;read.handledUptime=now;read.result="accepted"
                if round==3,recovered,!oldReplyRejected {
                    var old=read;old.linkID=UUID();polling.complete(old)
                    XCTAssertNotNil(polling.pending);oldReplyRejected=true
                }
                polling.complete(read); XCTAssertNil(polling.pending)
                report.reads.append(read)
                _=recorder.append(request.register==0x26 ? "VehicleSpeed" : "VehicleAuxiliary",read)
                _=recorder.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:link,requestID:requestID,event:"syntheticReplyCallback",
                    uptime:now,firstReceiptUptime:now,queuedUptime:read.queuedUptime,value:read.latencyMS,unit:"ms",detail:"host integration fixture, not radio measurement"))
                if requestID%1000==0 {
                    var checkpoint=report;checkpoint.motion=sensors.snapshot().0
                    checkpoint.endUptime=now+0.01;checkpoint.endEpoch=1_700_000_000+now+0.01
                    checkpoint.recoverySnapshot=true;checkpoint.stopReason="checkpoint"
                    XCTAssertTrue(checkpoint.validClosed)
                    try SpeedRecoveryJournal.save(checkpoint,root:root)
                }
            case .ready:
                XCTAssertFalse(riding);report.selectedHz=polling.selectedHz
                if round==2 { XCTAssertEqual(polling.selectedHz,30) } else { XCTAssertEqual(polling.selectedHz,50) }
                try advance(now+0.01);rideStart=now;riding=true;sensors.enterRide()
                report.markers.append(.init(uptime:rideStart,kind:"rideStart",detail:"synthetic 180 second ride"))
                report.targetRideEndUptime=rideStart+180
                polling.beginRide(now:now,linkID:link,rate:polling.selectedHz ?? 5)
            case .completed: break
            case .failed(let reason): XCTFail("unexpected core failure: \(reason)");throw EvidenceCatalog.Failure.invalidJSON
            }
            if round==5,recorder.metrics().errors>0 {
                stoppedForStorage=true
                break
            }
            if polling.mode == .complete { break }
        }
        sensors.stop();try recorder.flush()
        report.selectedHz=polling.selectedHz
        report.endUptime=now+0.01;report.endEpoch=1_700_000_000+now+0.01
        report.stopReason=stoppedForStorage ? "streamStorageFailed":"completed"
        report.motion=sensors.snapshot().0;report.sensorExtension=sensors.extendedSummary()
        report.sensorExtension?.accelerometerAvailable=true;report.sensorExtension?.gyroscopeAvailable=true
        report.rates=polling.results.filter{$0.kind=="sweep"}.map(\.summary)
        for stage in polling.results { _=recorder.append("BluetoothTiming",stage) }
        report.streams=try recorder.finish();report.rideSummary=SpeedRideSummary.calculate(report)
        report.coverage=SpeedCoverage.calculate(report);report.quality=SpeedEvidenceQuality.calculate(report)
        report.alignment=SpeedAlignmentReport.calculate(report)
        XCTAssertTrue(report.validClosed);XCTAssertEqual(report.motion.count,rawCount)
        let manifest=try XCTUnwrap(report.streams)
        if round==5 {
            XCTAssertTrue(stoppedForStorage);XCTAssertLessThan(now-100,5)
            XCTAssertFalse(manifest.complete);XCTAssertGreaterThan(manifest.metrics.errors,0);XCTAssertTrue(report.incomplete)
        }
        else {
            XCTAssertTrue(manifest.complete);XCTAssertEqual(manifest.metrics.counts["RawAccelerometer"],rawCount)
            XCTAssertEqual(manifest.metrics.counts["RawGyroscope"],rawCount);XCTAssertEqual(manifest.metrics.counts["DeviceMotion"],rawCount)
            XCTAssertEqual(manifest.metrics.counts["GPS"] ?? 0,gpsCount);XCTAssertEqual(manifest.metrics.counts["Barometer"],baroCount)
            XCTAssertEqual(manifest.metrics.counts["VehicleSpeed"] ?? 0,report.reads.filter{$0.register==0x26}.count)
        }
        if round==4 { XCTAssertEqual(gpsCount,0);XCTAssertTrue(report.incomplete);XCTAssertNil(report.alignment?.apparentLagSeconds) }
        if round==3 { XCTAssertTrue(recovered);XCTAssertTrue(oldReplyRejected);XCTAssertEqual(report.reads.filter{$0.result=="timeout"}.count,1) }
        try EvidenceCatalog.storeDiagnostic(report,id:run,kind:"speed",applicationSupport:root)
        let original=try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/speed-"+run.uuidString+".json",root:root,limits:.init())
        XCTAssertEqual(original.parseStatus,"parsedMetadata")
        let records=try [original]+SpeedStreamArchive.exportRecords(sessionID:run,root:root)
        let zip=try StudioExportArchive.prepare(records:records,root:root,isolatedID:UUID())
        try TraceStoredZIP.verifyContents(zip,requireManifest:true)
        let retry=try StudioExportArchive.prepare(records:records,root:root,isolatedID:UUID())
        try TraceStoredZIP.verifyContents(retry,requireManifest:true)
        try SpeedRecoveryJournal.removeCommitted(id:run,root:root)
        XCTAssertFalse(SpeedRecoveryJournal.hasPending(root:root))
        let h=try FileHandle(forWritingTo:retry);try h.seek(toOffset:0);try h.write(contentsOf:Data([0]));try h.close()
        XCTAssertThrowsError(try TraceStoredZIP.verifyContents(retry,requireManifest:true))
        try TraceStoredZIP.verifyContents(zip,requireManifest:true)
        print("B88 ROUND \(round): requested<=50Hz selected=\(report.selectedHz ?? 0), reads=\(report.reads.count), fused=\(rawCount), rawAcc=\(manifest.metrics.counts["RawAccelerometer"] ?? 0), rawGyro=\(manifest.metrics.counts["RawGyroscope"] ?? 0), GPS=\(gpsCount), saved=\(manifest.metrics.durable), errors=\(manifest.metrics.errors), ZIP=\((try FileManager.default.attributesOfItem(atPath:zip.path)[.size]) ?? 0), integrity=PASS")
    }
}
