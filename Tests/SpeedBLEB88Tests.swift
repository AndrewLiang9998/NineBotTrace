import Foundation
import XCTest
@testable import TraceCore

final class SpeedBLEB88Tests: XCTestCase {
    private func observation(_ request:SpeedPollingCoordinator.Request,id:Int,link:UUID,queued:Double,latency:Double = 0.002,result:String = "accepted") -> SpeedReadObservation {
        var item = SpeedReadObservation(id:id,stage:request.stage,targetHz:request.rate,register:request.register,queuedUptime:queued)
        item.linkID = link; item.firstSubmittedUptime = queued; item.submittedUptime = queued; item.receivedUptime = queued+latency; item.handledUptime = queued+latency
        item.source = 1; item.destination = 0x3e; item.command = 4; item.chunks = 1; item.result = result
        let raw:UInt16
        switch request.register { case 0x33: raw=7200; case 0xb5:raw=83; case 0xb9:raw=12; case 0xba:raw=180; default:raw=100 }
        item.raw = [UInt8(truncatingIfNeeded:raw),UInt8(raw>>8)]
        if result == "accepted" { item.value = SpeedReplyPolicy.decode(source:1,destination:0x3e,command:4,register:request.register,payload:item.raw!,expectedRegister:request.register,replyCommand:nil) }
        return item
    }
    private func runParked(_ coordinator:inout SpeedPollingCoordinator,now:inout Double,link:UUID,id:inout Int,latency:(Int)->Double = {_ in 0.002},rejectAux:Bool = false) throws {
        for _ in 0..<100_000 {
            switch coordinator.next(now:now) {
            case .wait(let delay): now += max(delay,0.000001)
            case .read(let request):
                id += 1; let queued=now; now += latency(request.rate)
                let result = rejectAux && request.register != 0x26 ? "replyTimeout" : "accepted"
                coordinator.complete(observation(request,id:id,link:link,queued:queued,latency:latency(request.rate),result:result),at:now)
            case .ready:return
            case .failed(let detail): XCTFail(detail); throw NSError(domain:"poll",code:1)
            case .completed: XCTFail("parked cannot finish ride"); return
            }
        }
        XCTFail("finite workflow exceeded step budget")
    }
    func testAuxiliaryWhitelistUnitsAndSignedPower() {
        XCTAssertEqual(SpeedAuxiliaryPolicy.decode(register:0xbd,payload:[0xd4,0xfe]),-300)
        XCTAssertEqual(SpeedAuxiliaryPolicy.decode(register:0x33,payload:[0x20,0x1c]),72)
        XCTAssertEqual(SpeedAuxiliaryPolicy.decode(register:0xb9,payload:[12,0]) ?? -1,1.2,accuracy:0.000001)
        XCTAssertEqual(SpeedAuxiliaryPolicy.decode(register:0xba,payload:[180,0]),180)
        XCTAssertEqual(SpeedAuxiliaryPolicy.decode(register:0xb5,payload:[100,0]),100)
        XCTAssertNil(SpeedAuxiliaryPolicy.decode(register:0xb5,payload:[101,0]))
        XCTAssertNil(SpeedAuxiliaryPolicy.decode(register:0xb5,payload:[50]))
        XCTAssertNil(SpeedAuxiliaryPolicy.decode(register:0x33,payload:[0,0]))
        XCTAssertFalse(SpeedAuxiliaryPolicy.permitsRead(0x5c))
        XCTAssertNil(SpeedAuxiliaryPolicy.decode(register:0x01,payload:[0,0]))
    }
    func testProductionPrivacyGateRejectsEveryAuthenticationAndUnknownPayload() {
        for command:UInt8 in [0x5b,0x5c,0x5d,0x02,0x03,0xff] {
            for register:UInt8 in [0,0x26,0xbd,0x33] {
                XCTAssertFalse(SpeedPacketPrivacyPolicy.exposesPayload(authenticated:true,source:1,destination:0x3e,command:command,register:register,payloadBytes:2))
            }
        }
        for count in [0,1,16,32,242] {
            XCTAssertFalse(SpeedPacketPrivacyPolicy.exposesPayload(authenticated:true,source:1,destination:0x3e,command:4,register:0x26,payloadBytes:count))
        }
        XCTAssertFalse(SpeedPacketPrivacyPolicy.exposesPayload(authenticated:false,source:1,destination:0x3e,command:4,register:0x26,payloadBytes:2))
        XCTAssertFalse(SpeedPacketPrivacyPolicy.exposesPayload(authenticated:true,source:4,destination:0x3e,command:4,register:0x26,payloadBytes:2))
        XCTAssertFalse(SpeedPacketPrivacyPolicy.exposesPayload(authenticated:true,source:1,destination:0x3e,command:4,register:0x99,payloadBytes:2))
        XCTAssertTrue(SpeedPacketPrivacyPolicy.exposesPayload(authenticated:true,source:1,destination:0x3e,command:4,register:0x26,payloadBytes:2))
    }
    func testEveryFragmentBoundaryAndNoNoiseBytesInFrameSlices() {
        let packet=Data([0x5a,0xa5,2]+Array(repeating:UInt8(0x38),count:12))
        for split in 1..<packet.count {
            var assembler=SpeedWireAssembler()
            XCTAssertTrue(assembler.append(Data([8,9])+packet.prefix(split),received:1).isEmpty)
            let output=assembler.append(packet.dropFirst(split),received:2)
            XCTAssertEqual(output.count,1); XCTAssertEqual(output[0].bytes,Array(packet))
            XCTAssertEqual(output[0].fragments.flatMap(\.bytes),Array(packet))
            XCTAssertEqual(output[0].fragments[0].offset,2)
            XCTAssertEqual(output[0].firstReceipt,1); XCTAssertEqual(output[0].lastReceipt,2)
            XCTAssertEqual(assembler.bufferedByteCount,0)
        }
    }
    func testCoalescedFrameSlicesNeverIncludeAdjacentPayload() {
        let first=Data([0x5a,0xa5,2]+Array(repeating:UInt8(0x11),count:12))
        let secret=Data([0x5a,0xa5,32]+Array(repeating:UInt8(0xee),count:42))
        var assembler=SpeedWireAssembler()
        let frames=assembler.append(first+secret+first,received:3)
        XCTAssertEqual(frames.count,3)
        XCTAssertEqual(frames[0].fragments.flatMap(\.bytes),Array(first))
        XCTAssertEqual(frames[2].fragments.flatMap(\.bytes),Array(first))
        XCTAssertFalse(frames[0].fragments.flatMap(\.bytes).contains(0xee))
        XCTAssertEqual(frames[2].fragments[0].offset,first.count+secret.count)
    }
    func testNoiseBoundAndGenerationReset() {
        var assembler=SpeedWireAssembler()
        XCTAssertTrue(assembler.append(Data(repeating:0xff,count:100_000),received:1).isEmpty)
        XCTAssertLessThanOrEqual(assembler.bufferedByteCount,255)
        XCTAssertEqual(assembler.discardedBytes,100_000)
        _=assembler.append(Data([0x5a,0xa5,2,1]),received:2)
        assembler.reset(); XCTAssertEqual(assembler.bufferedByteCount,0)
        XCTAssertTrue(assembler.append(Data([1,2,3]),received:3).isEmpty)
    }
    func testProfileWithParkedAuxiliaryButNoRidePower() throws {
        let base = SpeedVehicleProfile.mmax2
        let parkedOnly = SpeedVehicleProfile(id:"test-parked-only",service:base.service,write:base.write,notify:base.notify,
            protocolVersions:base.protocolVersions,board:base.board,phone:base.phone,speedRegister:base.speedRegister,
            speedScale:base.speedScale,powerRegister:nil,readRegisters:base.readRegisters,evidence:"test fixture",readCommand:base.readCommand)
        XCTAssertTrue(parkedOnly.permitsRead(0xbd))
        var coordinator=SpeedPollingCoordinator(rates:[5],rideSeconds:5)
        coordinator.useProfile(parkedOnly)
        let link=UUID(); var now=100.0, id=0
        coordinator.begin(now:now,linkID:link)
        try runParked(&coordinator,now:&now,link:link,id:&id)
        XCTAssertEqual(coordinator.selectedHz,5)
        coordinator.beginRide(now:now,linkID:link,rate:5)
        var reads=0
        for _ in 0..<200 {
            switch coordinator.next(now:now) {
            case .wait(let delay): now += max(delay,0.000001)
            case .read(let request):
                XCTAssertEqual(request.register,parkedOnly.speedRegister)
                reads+=1;id+=1
                coordinator.complete(observation(request,id:id,link:link,queued:now),at:now+0.002);now+=0.002
            case .completed: XCTAssertGreaterThan(reads,20); return
            default: return XCTFail("unexpected ride phase")
            }
        }
        XCTFail("ride did not finish")
    }
    func testFullProductionCoordinatorSweepConfirmAuxAndRide() throws {
        var coordinator=SpeedPollingCoordinator(); let link=UUID(); var now=100.0,id=0
        coordinator.begin(now:now,linkID:link)
        try runParked(&coordinator,now:&now,link:link,id:&id)
        XCTAssertEqual(coordinator.selectedHz,50)
        XCTAssertEqual(coordinator.results.filter{$0.kind == "sweep"}.count,9)
        XCTAssertEqual(coordinator.results.filter{$0.kind == "confirmation"}.count,1)
        XCTAssertGreaterThanOrEqual(coordinator.results.last!.ended-coordinator.results.last!.started,30)
        coordinator.beginRide(now:now,linkID:link,rate:50); let start=now
        var speed=0,power=0,completed=false
        for _ in 0..<30_000 {
            switch coordinator.next(now:now) {
            case .read(let request):
                id += 1; let queued=now; now += 0.002
                coordinator.complete(observation(request,id:id,link:link,queued:queued),at:now)
                if request.register == 0x26 { speed += 1 } else { power += 1 }
            case .wait(let delay):now += max(delay,0.000001)
            case .completed: completed=true
            default:XCTFail("unexpected ride state")
            }
            if completed { break }
        }
        XCTAssertTrue(completed); XCTAssertGreaterThanOrEqual(now-start,180)
        XCTAssertGreaterThanOrEqual(speed,8_990); XCTAssertGreaterThan(power,0)
    }
    func testSaturatedLinkStopsSweepAndConfirmsPreviousRate() throws {
        var coordinator=SpeedPollingCoordinator(); let link=UUID(); var now=100.0,id=0
        coordinator.begin(now:now,linkID:link)
        try runParked(&coordinator,now:&now,link:link,id:&id,latency:{$0>=20 ? 0.06 : 0.002})
        XCTAssertEqual(coordinator.selectedHz,15)
        XCTAssertEqual(coordinator.results.filter{$0.kind == "sweep"}.map{$0.summary.targetHz},[2,5,10,15,20])
        XCTAssertFalse(coordinator.results.first{$0.summary.targetHz == 20}!.summary.stable)
        XCTAssertTrue(coordinator.results.last!.summary.stable)
    }
    func testAuxiliaryUnsupportedDoesNotFailSpeedOrLoop() throws {
        var coordinator=SpeedPollingCoordinator(rates:[5]); let link=UUID(); var now=100.0,id=0
        coordinator.begin(now:now,linkID:link)
        try runParked(&coordinator,now:&now,link:link,id:&id,rejectAux:true)
        XCTAssertEqual(coordinator.disabledAuxiliary,Set(SpeedAuxiliaryPolicy.registers))
        XCTAssertEqual(coordinator.mode,.ready)
        coordinator.beginRide(now:now,linkID:link,rate:5)
        guard case .read(let request)=coordinator.next(now:now) else { return XCTFail("speed required") }
        XCTAssertEqual(request.register,0x26)
    }
    func testNoSecondInflightAndStaleLinkCannotComplete() {
        var coordinator=SpeedPollingCoordinator(); let link=UUID(); coordinator.begin(now:100,linkID:link)
        guard case .read(let request)=coordinator.next(now:100) else { return XCTFail() }
        XCTAssertEqual(coordinator.next(now:101),.wait(0.01))
        coordinator.complete(observation(request,id:1,link:UUID(),queued:100),at:100.002)
        XCTAssertNotNil(coordinator.pending)
        var invalid=observation(request,id:1,link:link,queued:100); invalid.value = 99
        coordinator.complete(invalid,at:100.002); XCTAssertNotNil(coordinator.pending)
        invalid=observation(request,id:1,link:link,queued:100); invalid.receivedUptime=99
        coordinator.complete(invalid,at:100.002); XCTAssertNotNil(coordinator.pending)
        coordinator.complete(observation(request,id:1,link:link,queued:100),at:100.002)
        XCTAssertNil(coordinator.pending)
    }
    func testTimeoutPoisonsOldLinkRequiresFreshConnection() {
        var coordinator=SpeedPollingCoordinator(); let old=UUID(); coordinator.begin(now:100,linkID:old)
        guard case .read(let request)=coordinator.next(now:100) else { return XCTFail() }
        coordinator.complete(observation(request,id:1,link:old,queued:100,latency:0.9,result:"replyTimeout"),at:100.9)
        XCTAssertEqual(coordinator.next(now:101),.failed("freshConnectionRequired"))
        XCTAssertFalse(coordinator.resumeAfterDisconnect(now:101,linkID:old,rate:2,riding:false))
        let fresh=UUID()
        XCTAssertTrue(coordinator.resumeAfterDisconnect(now:101,linkID:fresh,rate:2,riding:false))
        guard case .read(let next)=coordinator.next(now:101) else { return XCTFail() }
        coordinator.complete(observation(next,id:2,link:old,queued:101),at:101.002)
        XCTAssertNotNil(coordinator.pending)
        coordinator.complete(observation(next,id:2,link:fresh,queued:101),at:101.002)
        XCTAssertNil(coordinator.pending)
    }
    func testRideInvalidTargetAndClockCannotStart() {
        var coordinator=SpeedPollingCoordinator()
        coordinator.beginRide(now:1,linkID:UUID(),rate:100)
        XCTAssertEqual(coordinator.next(now:1),.failed("noConfirmedRate"))
        XCTAssertEqual(coordinator.next(now:.nan),.failed("invalidClock"))
    }
}
