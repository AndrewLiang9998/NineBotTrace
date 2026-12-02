#!/usr/bin/env python3
"""Supplemental type/actor check of the actual B88 controller and transport.

This uses explicit Apple-framework signature substitutes. It is NOT an Apple
SDK compile, a radio simulation, crypto verification or an iOS build result.
"""
from pathlib import Path
import argparse
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
STUBS = r'''
import Foundation
protocol ObservableObject: AnyObject {}
final class AnyCancellable {}
struct FakePublisher<Value> { func sink(receiveValue: @escaping (Value) -> Void) -> AnyCancellable { AnyCancellable() } }
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    var projectedValue: FakePublisher<Value> { .init() }
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
enum CBManagerState { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }
enum CBPeripheralState { case disconnected, connecting, connected, disconnecting }
enum CBCharacteristicWriteType { case withResponse, withoutResponse }
class CBUUID: NSObject {
    let hostValue:String
    init(string:String) { hostValue=string;super.init() }
    override var hash:Int { hostValue.hashValue }
    override func isEqual(_ object:Any?) -> Bool { (object as? CBUUID)?.hostValue == hostValue }
}
struct CBCharacteristicProperties: OptionSet {
    var rawValue: UInt
    static let writeWithoutResponse = Self(rawValue:1), write = Self(rawValue:2), notify = Self(rawValue:4), indicate = Self(rawValue:8)
}
protocol CBCentralManagerDelegate: AnyObject {}
protocol CBPeripheralDelegate: AnyObject {}
class CBCentralManager: NSObject {
    weak var delegate: CBCentralManagerDelegate?
    var state: CBManagerState = .poweredOn
    init(delegate: CBCentralManagerDelegate?, queue: DispatchQueue?, options:[String:Any]? = nil) { self.delegate=delegate; super.init() }
    func scanForPeripherals(withServices: [CBUUID]?,options:[String:Any]?) {}
    func stopScan() {}
    func connect(_ peer:CBPeripheral,options:[String:Any]? = nil) { hostConnects += 1 }
    func cancelPeripheralConnection(_ peer:CBPeripheral) {}
    var hostKnown:[CBPeripheral]=[]; var hostConnected:[CBPeripheral]=[]; var hostConnects=0
    func retrievePeripherals(withIdentifiers:[UUID])->[CBPeripheral] { hostKnown.filter{withIdentifiers.contains($0.identifier)} }
    func retrieveConnectedPeripherals(withServices:[CBUUID])->[CBPeripheral] { hostConnected }
}
class CBPeripheral: NSObject {
    let identifier=UUID(); var name:String?; var state:CBPeripheralState = .connected
    weak var delegate:CBPeripheralDelegate?; var services:[CBService]?; var canSendWriteWithoutResponse=true
    func discoverServices(_ services:[CBUUID]?) {}
    func discoverCharacteristics(_ ids:[CBUUID]?,for service:CBService) {}
    var hostNotifyRequests:[Bool]=[]
    func setNotifyValue(_ enabled:Bool,for characteristic:CBCharacteristic) { hostNotifyRequests.append(enabled) }
    var hostWriteLengths:[Int]=[]; var hostMaximum=20
    func writeValue(_ data:Data,for characteristic:CBCharacteristic,type:CBCharacteristicWriteType) { hostWriteLengths.append(data.count) }
    func maximumWriteValueLength(for type:CBCharacteristicWriteType)->Int { hostMaximum }
    func readRSSI() {}
}
class CBService: NSObject { var uuid=CBUUID(string:""); var characteristics:[CBCharacteristic]? }
class CBCharacteristic: NSObject { var uuid=CBUUID(string:""); var properties:CBCharacteristicProperties=[]; var isNotifying=false; var value:Data? }
let CBCentralManagerOptionRestoreIdentifierKey = "restore"
let CBCentralManagerRestoredStatePeripheralsKey = "peripherals"
let CBCentralManagerScanOptionAllowDuplicatesKey="duplicates"
let CBAdvertisementDataManufacturerDataKey="manufacturer"
let CBAdvertisementDataLocalNameKey="name"
let CBAdvertisementDataIsConnectable="connectable"
struct UIBackgroundTaskIdentifier: Equatable { static let invalid=Self() }
@MainActor class UIApplication {
    enum State { case active, background }
    let applicationState = State.active
    static let shared=UIApplication(); var isIdleTimerDisabled=false
    func beginBackgroundTask(withName:String?,expirationHandler:@escaping @Sendable ()->Void)->UIBackgroundTaskIdentifier { .invalid }
    func endBackgroundTask(_ task:UIBackgroundTaskIdentifier) {}
}
extension ProcessInfo {
    enum FakeThermal: Int { case nominal=0 }
    var thermalState:FakeThermal { .nominal }
    var isLowPowerModeEnabled:Bool { false }
}
@MainActor final class GATTObservationController {
    enum Phase { case idle,disconnected,other }
    static let shared=GATTObservationController(); var blocksOtherCapture=false
    @Published var phase:Phase = .idle
}
@MainActor enum BluetoothSurveyController { static var radioInUse:Bool { SpeedVehicleConnection.radioInUse } }
@MainActor enum TraceUXFeedback { static func issue() {} ; static func step() {} ; static func saved() {} }
enum StudioStorage { static var applicationSupport:URL { FileManager.default.temporaryDirectory } }
struct NinebotVehicleKeyStore {
    enum Failure: Error { case invalidRecord }
    typealias Record = NinebotWakeCredentialRecord
    func loadRememberedIdentity()throws->Data? { HostCredentialState.shared.getIdentity() }
    func saveRememberedIdentity(_ data:Data)throws { HostCredentialState.shared.setIdentity(data) }
    func removeRememberedIdentity()throws { HostCredentialState.shared.setIdentity(nil) }
    func load(for id:UUID)throws->Record { HostCredentialState.shared.load(id) }
    func prepareCandidate(for id:UUID,forceNew:Bool)throws->Data {
        var record=try load(for:id);let key=try record.prepare(Data(repeating:0,count:32),replacing:forceNew)
        HostCredentialState.shared.save(record,id:id);return key
    }
    func acknowledgeWrite(_ key:Data,for id:UUID)throws { var record=try load(for:id);try record.acknowledge(key);HostCredentialState.shared.save(record,id:id) }
    func confirmAuthentication(_ key:Data,for id:UUID)throws { var record=try load(for:id);try record.confirm(key);HostCredentialState.shared.save(record,id:id) }
    func remove(for id:UUID)throws { try HostEvidenceState.shared.trip("keyDelete"); HostCredentialState.shared.remove(id) }
    func removeAll()throws { try HostEvidenceState.shared.trip("keyDelete"); HostCredentialState.shared.removeAll() }
}
class V2Crypto {
    func setKey(_ key:Data?,_ auth:Data?)throws {}
    func setAuthParam(_ auth:Data)throws {}
    func startSerial() {}
    func encrypt(_ data:Data)throws->Data { data }
    func decrypt(_ data:Data)throws->Data { data }
}
protocol CLLocationManagerDelegate: AnyObject {
    func locationManagerDidChangeAuthorization(_ manager:CLLocationManager)
    func locationManager(_ manager:CLLocationManager,didUpdateLocations:[CLLocation])
    func locationManager(_ manager:CLLocationManager,didFailWithError:Error)
}
enum CLAuthorizationStatus { case notDetermined,restricted,denied,authorizedAlways,authorizedWhenInUse }
enum CLAccuracyAuthorization { case fullAccuracy,reducedAccuracy }
enum CLActivityType { case automotiveNavigation }
let kCLLocationAccuracyBestForNavigation = -2.0
let kCLDistanceFilterNone = -1.0
struct CLLocationCoordinate2D { var latitude=0.0,longitude=0.0 }
class CLLocationSourceInformation { var isSimulatedBySoftware=false,isProducedByAccessory=false }
class CLLocation: NSObject {
    var timestamp=Date(),coordinate=CLLocationCoordinate2D(),sourceInformation:CLLocationSourceInformation?
    var speed=0.0,speedAccuracy=0.1,horizontalAccuracy=1.0,course=0.0,courseAccuracy=1.0
    var altitude=0.0,verticalAccuracy=1.0,ellipsoidalAltitude=0.0
}
class CLLocationManager: NSObject {
    weak var delegate:CLLocationManagerDelegate?
    var desiredAccuracy=0.0,distanceFilter=0.0
    var activityType:CLActivityType = .automotiveNavigation
    var pausesLocationUpdatesAutomatically=false
    var authorizationStatus:CLAuthorizationStatus = .authorizedWhenInUse
    var accuracyAuthorization:CLAccuracyAuthorization = .fullAccuracy
    static func locationServicesEnabled()->Bool { true }
    func requestWhenInUseAuthorization() {}; func startUpdatingLocation() {}; func stopUpdatingLocation() {}
}
struct CMAcceleration { var x=0.0,y=0.0,z=0.0 }
struct CMRotationRate { var x=0.0,y=0.0,z=0.0 }
struct CMQuaternion { var x=0.0,y=0.0,z=0.0,w=1.0 }
class CMAttitude { var quaternion=CMQuaternion() }
class CMLogItem { var timestamp=0.0 }
class CMDeviceMotion: CMLogItem { var userAcceleration=CMAcceleration(),gravity=CMAcceleration(),rotationRate=CMRotationRate(),attitude=CMAttitude() }
class CMAccelerometerData: CMLogItem { var acceleration=CMAcceleration() }
class CMGyroData: CMLogItem { var rotationRate=CMRotationRate() }
class CMAltitudeData: CMLogItem { var relativeAltitude:NSNumber=0,pressure:NSNumber=101.3 }
typealias CMDeviceMotionHandler=(CMDeviceMotion?,Error?)->Void
struct CMAttitudeReferenceFrame: OptionSet {
    var rawValue:UInt
    static let xArbitraryZVertical=Self(rawValue:1)
}
class CMMotionManager {
    var isDeviceMotionAvailable=true,isAccelerometerAvailable=true,isGyroAvailable=true
    var deviceMotionUpdateInterval=0.0,accelerometerUpdateInterval=0.0,gyroUpdateInterval=0.0
    static func availableAttitudeReferenceFrames()->CMAttitudeReferenceFrame { .xArbitraryZVertical }
    func startDeviceMotionUpdates(using:CMAttitudeReferenceFrame,to:OperationQueue,withHandler:CMDeviceMotionHandler) {}
    func startDeviceMotionUpdates(to:OperationQueue,withHandler:CMDeviceMotionHandler) {}
    func startAccelerometerUpdates(to:OperationQueue,withHandler:(CMAccelerometerData?,Error?)->Void) {}
    func startGyroUpdates(to:OperationQueue,withHandler:(CMGyroData?,Error?)->Void) {}
    func stopDeviceMotionUpdates() {}; func stopAccelerometerUpdates() {}; func stopGyroUpdates() {}
}
enum CMAuthorizationStatus { case authorized,notDetermined,denied,restricted }
class CMAltimeter {
    static func isRelativeAltitudeAvailable()->Bool { true }
    static func authorizationStatus()->CMAuthorizationStatus { .authorized }
    func startRelativeAltitudeUpdates(to:OperationQueue,withHandler:(CMAltitudeData?,Error?)->Void) {}
    func stopRelativeAltitudeUpdates() {}
}
struct SpeedSessionMetadata: Sendable { let sessionID:UUID; let captureBuild:String; let createdEpoch:Double; let startUptime:Double; let mode:String }
final class SpeedStreamRecorder: @unchecked Sendable {
    private let id:UUID
    private var speedCount=0
    private var sealed:SpeedStreamManifest?
    init(root:URL,sessionID:UUID,metadata:SpeedSessionMetadata? = nil)throws { try HostEvidenceState.shared.trip("streamInit");id=sessionID }
    @discardableResult func append<T:Encodable & Sendable>(_ stream:String,_ value:T)->Bool { if stream=="VehicleSpeed" {speedCount+=1};return true }
    func lifecycle(_ event:String,mode:String? = nil,uptime:Double)->Bool { true }
    func flush()throws {try HostEvidenceState.shared.trip("flush")}
    func finish()throws->SpeedStreamManifest { try HostEvidenceState.shared.trip("rawSeal"); if let sealed {return sealed};let final=SpeedStreamManifest(sessionID:id,entries:[],metrics:metrics(),recovered:false,complete:false);sealed=final;return final }
    func metrics()->SpeedStreamMetrics { var m=SpeedStreamMetrics();m.durable=1;m.lastFlushUptime=ProcessInfo.processInfo.systemUptime;m.durableCounts["VehicleSpeed"]=speedCount; if HostEvidenceState.shared.streamHasFault() { m.errors=1;m.lastError="host_injected_write_failure" };return m }
}
enum SpeedStreamArchive {
    static let maxArchiveBytes:Int64 = 1024*1024*1024
    static func validLayout(_ entries:[SpeedStreamEntry],segmented:Bool)->Bool { true }
    static func counts(_ entries:[SpeedStreamEntry])->[String:Int] { [:] }
    static let names:Set<String>=[]
    static func exists(sessionID:UUID,root:URL)->Bool { false }
    static func verifyRawHandoff(_ report:SpeedBenchmarkEvidence,root:URL)throws->String {
        guard report.streams != nil, report.captureBuild == "host-verified-seal" else { throw EvidenceCatalog.Failure.invalidSelection }
        return "host-manifest-digest"
    }
    static func queuedExportRecord(_ id:UUID,root:URL,expectedSeal:String?)throws -> EvidenceCatalog.Record {
        guard expectedSeal=="host-manifest-digest" else { throw EvidenceCatalog.Failure.invalidSelection }
        return .init()
    }
    static func hasUncommitted(root:URL)->Bool { false }
    struct RecoveryResult:Sendable {var recovered=0;var deferred=0;var quarantined=0}
    static func recoveryCandidates(root:URL)throws->[UUID] { [] }
    static func recoverInactive(root:URL,candidates:[UUID])->RecoveryResult {.init()}
    static func quarantineCount(root:URL)->Int { 0 }
    static func prepareOrphanRecovery(root:URL)throws {}
    static func recover(sessionID:UUID,root:URL)throws->SpeedStreamManifest { fatalError("type-only") }
    static func exportRecords(sessionID:UUID,root:URL)throws->[EvidenceCatalog.Record] { [] }
}
enum SpeedRecoveryJournal {
    static func hasPending(root:URL)->Bool { false }
    static func recover(root:URL)throws->SpeedBenchmarkEvidence? { nil }
    static func save(_ value:SpeedBenchmarkEvidence,root:URL)throws {}
    static func removeCommitted(id:UUID,root:URL)throws {}
}
enum EvidenceCatalog {
    struct Limits {}
    struct Record:Sendable { var parseStatus="parsedMetadata" }
    enum Failure:Error { case invalidSelection }
    static func storeDiagnostic<T:Encodable>(_ report:T,id:UUID,kind:String,applicationSupport:URL)throws { try HostEvidenceState.shared.store(report,id:id) }
    static func inspect(relativePath:String,root:URL,limits:Limits)throws->Record { .init() }
    static func isExportable(_ record:Record)->Bool { true }
}
enum StudioExportArchive { static func prepare(records:[EvidenceCatalog.Record],root:URL,isolatedID:UUID)throws->URL { try HostEvidenceState.shared.trip("archive");return root } }
enum TraceStoredZIP { static func verifyContents(_ url:URL,requireManifest:Bool)throws { try HostEvidenceState.shared.trip("verify") } }
final class HostEvidenceState: @unchecked Sendable {
    static let shared=HostEvidenceState()
    private let lock=NSLock()
    private var failure:String?
    private var data:[UUID:Data]=[:]
    private var stores=0
    private var streamFault=false
    func setStreamFault(_ active:Bool) { lock.lock();streamFault=active;lock.unlock() }
    func streamHasFault()->Bool { lock.lock();defer{lock.unlock()};return streamFault }
    func failOnce(_ stage:String) { lock.lock();failure=stage;lock.unlock() }
    func trip(_ stage:String)throws {
        lock.lock();defer{lock.unlock()}
        if failure == stage { failure=nil;throw NSError(domain:"HostInjectedFailure",code:1) }
    }
    func store<T:Encodable>(_ value:T,id:UUID)throws {
        try trip("store");let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let bytes=try encoder.encode(value)
        lock.lock();defer{lock.unlock()}
        if let existing=data[id],existing != bytes { throw NSError(domain:"HostImmutableOriginalChanged",code:2) }
        data[id]=bytes;stores += 1
    }
    func stored(_ id:UUID)->Bool { lock.lock();defer{lock.unlock()};return data[id] != nil }
}
final class HostCredentialState: @unchecked Sendable {
    static let shared=HostCredentialState()
    private let lock=NSLock()
    private var ids:[UUID]=[],all=0
    private var records:[UUID:NinebotWakeCredentialRecord]=[:]
    private var identity:Data?
    func getIdentity()->Data? { lock.lock();defer{lock.unlock()};return identity }
    func setIdentity(_ value:Data?) { lock.lock();identity=value;lock.unlock() }
    func load(_ id:UUID)->NinebotWakeCredentialRecord { lock.lock();defer{lock.unlock()};return records[id] ?? .init() }
    func save(_ record:NinebotWakeCredentialRecord,id:UUID) { lock.lock();records[id]=record;lock.unlock() }
    func reset() { lock.lock();ids=[];all=0;records=[:];identity=nil;lock.unlock() }
    func remove(_ id:UUID) { lock.lock();ids.append(id);records[id]=nil;lock.unlock() }
    func removeAll() { lock.lock();all += 1;records=[:];identity=nil;lock.unlock() }
    func snapshot()->([UUID],Int) { lock.lock();defer{lock.unlock()};return(ids,all) }
}
'''

HOST_CONTROLLER_CHECKS = r'''
// Injected only into the temporary host fixture, never into the app target.
@MainActor extension SpeedVehicleConnection {
    private func hostFixture(register:UInt8 = 0x26) -> (UUID,Double) {
        let now=Self.now,base=now-0.2,link=UUID()
        claimed=true;connectionOnly=false;stopRequested=false;handshake = .verified;phase = .benchmarking
        epoch=link;runToken=UUID();peer=CBPeripheral();writeWithResponse=true;wire=Data([1]);wireOffset=0
        evidence=SpeedBenchmarkEvidence(id:runToken,createdEpoch:1000,startUptime:base-0.1)
        evidence?.captureBuild="0.9.65-B93";evidence?.authVerified=true
        evidence?.unmatched=[];evidence?.omittedUnmatched=0;evidence?.integrityRejections=0;evidence?.notificationErrors=0
        polling.begin(now:base,linkID:link)
        guard case .read(let request)=polling.next(now:base) else { preconditionFailure("fixture request") }
        pending=SpeedReadObservation(id:1,stage:register == 0x26 ? request.stage : "auxiliary",targetHz:register == 0x26 ? request.rate : 0,register:register,queuedUptime:base)
        pending?.linkID=link;nextID=1
        streamRecorder=try! SpeedStreamRecorder(root:StudioStorage.applicationSupport,sessionID:runToken)
        return (link,base)
    }
    private func hostPacket(_ link:UUID,_ base:Double,register:UInt8 = 0x26,payload:Data = Data([100,0]),command:UInt8 = 4)->SpeedBLEDecodedPacket {
        .init(frame:.init(src:1,dst:0x3e,command:command,index:register,payload:payload),received:base+0.05,first:base+0.05,decoded:base+0.06,wireSerial:1)
    }
    private func hostAbandon() { stopRequested=true;claimed=false;pollWork?.cancel();deadline?.cancel();ticker?.invalidate();transport.quiesce() }
    static func runHostCallbackChecks() {
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
            c.transportReceived(c.hostPacket(link,base),ticket:link)
            precondition(c.evidence?.reads.count == 0 && c.deferredFrames.count == 1 && c.pending != nil,"RX before ACK must wait")
            c.transportWrite(.init(kind:.completed,uptime:base+0.07,first:false,last:true,acknowledged:true),ticket:link)
            precondition(c.evidence?.reads.count == 1 && c.pending == nil && c.polling.pending == nil,"ACK must release exactly one stored reply")
            precondition(c.evidence?.reads.first?.writeAcknowledgedUptime == base+0.07 && c.observedSpeed == 10)
            c.hostAbandon();print("PASS real controller: RX before write ACK")
        }
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
            c.transportWrite(.init(kind:.completed,uptime:base+0.03,first:false,last:true,acknowledged:true),ticket:link)
            c.transportReceived(c.hostPacket(link,base),ticket:link)
            precondition(c.evidence?.reads.count == 1 && c.pending == nil && c.deferredFrames.isEmpty)
            c.hostAbandon();print("PASS real controller: write ACK before RX")
        }
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:UUID())
            c.transportReceived(c.hostPacket(link,base),ticket:UUID())
            precondition(c.pending?.submittedUptime == nil && c.evidence?.reads.isEmpty == true && c.deferredFrames.isEmpty)
            c.hostAbandon();print("PASS real controller: old connection events rejected")
        }
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
            c.transportWrite(.init(kind:.completed,uptime:base+0.03,first:false,last:true,acknowledged:true),ticket:link)
            c.transportReceived(c.hostPacket(link,base,register:0xbd),ticket:link)
            precondition(c.pending?.register == 0x26 && c.evidence?.reads.isEmpty == true)
            precondition(c.evidence?.unmatched?.count == 1)
            c.transportReceived(c.hostPacket(link,base,payload:Data(repeating:0xee,count:32),command:0x5c),ticket:link)
            precondition(c.evidence?.unmatched?.last?.rawPrefix.isEmpty == true,"auth payload must be redacted in legacy path too")
            c.hostAbandon();print("PASS real controller: mismatched auxiliary and auth payload isolation")
        }
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture(register:0xbd)
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
            c.transportWrite(.init(kind:.completed,uptime:base+0.03,first:false,last:true,acknowledged:true),ticket:link)
            c.transportReceived(c.hostPacket(link,base,register:0xbd,payload:Data([100])),ticket:link)
            precondition(c.pending == nil && c.powerDisabled && c.evidence?.reads.first?.result == "invalidReply")
            precondition(c.evidence?.reads.first?.raw?.isEmpty == true)
            precondition(c.phase == .benchmarking && !c.stopRequested)
            c.hostAbandon();print("PASS real controller: unsupported auxiliary format continues")
        }
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.hostAbandon()
            c.transportWrite(.init(kind:.completed,uptime:base+0.03,first:false,last:true,acknowledged:true),ticket:link)
            c.transportReceived(c.hostPacket(link,base),ticket:link)
            precondition(c.evidence?.reads.isEmpty == true && c.wire != nil)
            print("PASS real controller: stopped session ignores late callbacks")
        }
    }
    static func runHostSaveChecks() async {
        for failure in ["store","archive","verify"] {
            let c=SpeedVehicleConnection(),_=c.hostFixture()
            HostEvidenceState.shared.failOnce(failure)
            c.stop(reason:"background",message:"host background stop")
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(!c.saving && c.phase == .failed && c.needsExportRetry,"save failure must offer retry")
            precondition(!c.claimed && c.stopRequested && c.finishedReport?.stopReason == "background")
            let id=c.finishedReport!.id
            c.saveEvidence()
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(!c.saving && c.phase == .finished && c.exportURL != nil,"save retry must finish")
            precondition(HostEvidenceState.shared.stored(id),"same immutable original required on retry")
            print("PASS real controller: background stop and retry after "+failure+" failure (storage/ZIP substitutes)")
        }
        do {
            let c=SpeedVehicleConnection(),_=c.hostFixture()
            c.stopRequested=true;c.claimed=false;c.pollWork?.cancel();c.pending=nil;c.streamRecorder=nil
            var old=c.evidence!;old.captureBuild="0.9.59-B87";old.closeEvidence(at:Self.now,epoch:1001,reason:"recoveredCheckpoint",recovery:true)
            c.finishedReport=old
            try! HostEvidenceState.shared.store(old,id:old.id)
            c.saveEvidence()
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(c.phase == .finished && c.finishedReport?.alignment == nil && c.finishedReport?.streams == nil)
            print("PASS real controller: B87 immutable original retries without B88 field migration")
        }
        do {
            let c=SpeedVehicleConnection()
            HostEvidenceState.shared.failOnce("streamInit")
            c.startNewRun(connectionOnly:false,useSaved:false,forceRepair:false)
            await c.setupJob?.value
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(c.stopRequested && !c.claimed && c.finishedReport?.stopReason == "streamSetupFailed")
            precondition(c.streamRecorder == nil && c.phase == .finished && c.reportIncomplete)
            print("PASS real controller: stream setup failure never starts collection or reports usable data")
        }
        do {
            let c=SpeedVehicleConnection(),_=c.hostFixture()
            HostEvidenceState.shared.setStreamFault(true)
            precondition(!c.checkStreamHealth())
            precondition(c.stopRequested && c.finishedReport?.stopReason == "streamStorageFailure")
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(c.phase == .finished && c.reportIncomplete && c.finishedReport?.streams?.metrics.errors == 1)
            HostEvidenceState.shared.setStreamFault(false)
            print("PASS real controller: failed raw writer stops progress instead of empty running")
        }
        let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
        c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
        for _ in 0..<9 { c.transportReceived(c.hostPacket(link,base),ticket:link) }
        precondition(c.stopRequested && c.finishedReport?.stopReason == "transportOverload")
        for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
        precondition(!c.saving && c.phase == .finished)
        print("PASS real controller: deferred RX overflow is finite and saves partial evidence")
    }
    private func hostPairFixture() -> CBPeripheral {
        _=hostFixture();pending=nil;wire=nil;polling=SpeedPollingCoordinator();phase = .needsPairing;handshake = .pre
        evidence?.authVerified=false;writeWithResponse=false
        let item=peer!;item.hostMaximum=512
        selected = .init(id:item.identifier,name:"Host vehicle",signal:-34,model:nil,version:2,serialHint:nil)
        authParameter=Data(repeating:2,count:16);serial=Data("Host vehicle".utf8)
        confirmedProfilePeer=item.identifier;lastValidatedTarget=Remembered(id:item.identifier,name:"Host vehicle",serial:serial!,model:nil,version:2,profileID:SpeedVehicleProfile.mmax2.id)
        let writer=CBCharacteristic(),reader=CBCharacteristic();tx=writer;rx=reader
        transport.beginPeer(item,owner:self,ticket:epoch);transport.configure(tx:writer,rx:reader,withResponse:false,conservative:false)
        return item
    }
    private func hostDrainWrite() async {
        for _ in 0..<100 where wire != nil { try? await Task.sleep(nanoseconds:5_000_000) }
        precondition(wire == nil,"write completion must be delivered")
    }
    private func hostPairReply(_ index:UInt8) {
        receive(.init(src:4,dst:0x3e,command:0x5c,index:index,payload:Data()),received:Self.now,first:Self.now,wireSerial:2)
    }
    static func runHostPairingChecks() async {
        let old=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(old) }
        do {
            // Exact B89 timeout age: 10.49 s; must remain eligible for recovery.
            let start=100.0;var policy=SpeedPairingWaitPolicy(started:start);policy.noteSend();policy.noteCompletion()
            precondition(policy.action(at:110.49,busy:false) == .resend)
            precondition(policy.action(at:110.49,busy:true) == .wait)
            precondition(policy.action(at:116,busy:false) == .noReply)
            precondition(policy.notePrompt(at:112));precondition(!policy.notePrompt(at:130))
            precondition(policy.remaining(at:130)==42 && policy.action(at:172,busy:false) == .confirmationTimeout)
            print("PASS B90 pairing policy: real incident time, busy write, fixed P window and bounded timeout")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.authorize();await c.hostDrainWrite()
            let lengths=c.transport.withIO { item.hostWriteLengths }
            precondition(lengths == [39],"512-byte negotiated capacity must submit one full plaintext test frame (stub cipher)")
            let candidate=c.currentKey
            c.pairingRetryTick();await c.hostDrainWrite()
            precondition(c.phase == .pairing && c.pairingAttemptCount==2 && c.currentKey==candidate)
            c.hostPairReply(0);let originalPrompt=c.pairingWait?.promptAt
            precondition(c.phase == .pressP && originalPrompt != nil)
            c.hostPairReply(0);precondition(c.pairingWait?.promptAt==originalPrompt)
            let attempts=c.pairingAttemptCount; c.pairingRetryTick();await c.hostDrainWrite();precondition(c.pairingAttemptCount==attempts+1 && c.currentKey==candidate)
            c.hostPairReply(1);await c.hostDrainWrite()
            precondition(c.handshake == .auth && c.pairingWait == nil && c.phase == .connecting)
            c.receive(.init(src:4,dst:0x3e,command:0x5d,index:1,payload:Data()),received:Self.now,first:Self.now,wireSerial:3)
            await c.hostDrainWrite()
            precondition(c.handshake == .verified && c.pending?.register==0x26 && c.phase == .connecting)
            c.receive(.init(src:1,dst:0x3e,command:4,index:0x26,payload:Data([0,0])),received:Self.now,first:Self.now,wireSerial:4)
            await c.readinessJob?.value
            precondition(c.phase != .ready && c.reuseProofInProgress && c.saved?.reuseVerified == false && c.evidence?.reads.last?.value==0,"first AUTH must not skip durable proof")
            let savedKey=try! c.store.load(for:item.identifier).confirmedKey!
            await c.hostCompleteRestoredLink(item,key:savedKey)
            precondition(c.phase == .ready && c.linkStep==5 && c.saved?.reuseVerified==true && c.durableAuthorizationVerified)
            c.hostAbandon();print("PASS B91 round 1: B93 whole frame/P confirmation, persisted same key and second independent speed reply")
        }
        do {
            let c=SpeedVehicleConnection(),_=c.hostPairFixture()
            c.authorize();await c.hostDrainWrite()
            c.pairingWait=SpeedPairingWaitPolicy(started:Self.now-25); c.pairingWait?.noteSend(); c.pairingWait?.noteCompletion()
            c.pairingRetryTick()
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(c.finishedReport?.stopReason=="pairTimeout" && c.phase == .finished && c.preRideFailure && c.guidanceStep==1)
            precondition(!c.claimed && c.reportIncomplete && !c.connectionFailureHint.isEmpty && c.finishedReport?.authVerified==false)
            precondition(c.offersResumeDraft && c.prefersRepair && !c.pairingRecovery.ownerRequestedSetup)
            print("PASS B90 real controller: no pairing reply becomes explicit connection failure with saved diagnosis, not completed ride")
        }
    }
    private func hostCompleteRestoredLink(_ item:CBPeripheral,key:Data) async {
        if streamRecorder == nil {streamRecorder=try! SpeedStreamRecorder(root:StudioStorage.applicationSupport,sessionID:runToken);evidence=SpeedBenchmarkEvidence(id:runToken,createdEpoch:Date().timeIntervalSince1970,startUptime:Self.now)}
        if central == nil { central = transport.makeCentral(owner:self) }
        item.state = .connected
        selected = .init(id:item.identifier,name:target?.name ?? "Host vehicle",signal:0,model:nil,version:2,serialHint:target?.serial)
        // Use the same new connection if resolution already called connect.
        if peer !== item || handshake != .discover { connect(item) }
        let ticket=epoch
        precondition(linkStep==0 && central!.hostConnects>0,"system connected still requires local connect")
        centralManager(central!,didConnect:item)
        precondition(linkStep==1)
        let writer=CBCharacteristic(),reader=CBCharacteristic(),service=CBService()
        writer.uuid=self.txUUID;writer.properties=[.writeWithoutResponse]
        reader.uuid=self.rxUUID;reader.properties=[.notify];reader.isNotifying=true
        service.uuid=self.service;service.characteristics=[writer,reader];item.services=[service]
        item.hostNotifyRequests=[]
        peripheral(item,didDiscoverServices:nil)
        peripheral(item,didDiscoverCharacteristicsFor:service,error:nil)
        precondition(handshake == .subscribe && item.hostNotifyRequests == [false] && linkStep==2)
        peripheral(item,didUpdateNotificationStateFor:reader,error:nil)
        precondition(linkStep==2,"stale old notification callback cannot authenticate")
        reader.isNotifying=false;peripheral(item,didUpdateNotificationStateFor:reader,error:nil)
        precondition(item.hostNotifyRequests == [false,true] && linkStep==2)
        reader.isNotifying=true;peripheral(item,didUpdateNotificationStateFor:reader,error:nil)
        await hostDrainWrite();precondition(handshake == .pre && linkStep==3)
        let identity=target?.serial ?? Data("Host vehicle".utf8)
        receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:3,count:16)+identity),received:Self.now,first:Self.now,wireSerial:0)
        await hostDrainWrite()
        precondition(handshake == .auth && currentKey == key,"fresh PRE must load the same long-term key")
        receive(.init(src:4,dst:0x3e,command:0x5d,index:1,payload:Data()),received:Self.now,first:Self.now,wireSerial:2)
        await hostDrainWrite()
        precondition(epoch == ticket && pending?.register == 0x26)
        receive(.init(src:1,dst:0x3e,command:4,index:0x26,payload:Data([0,0])),received:Self.now,first:Self.now,wireSerial:3)
        await readinessJob?.value
    }
    static func runHostB91Checks() async {
        let old=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(old) }
        let item=CBPeripheral(),key=Data(repeating:17,count:32),sn=Data("Host vehicle".utf8)
        HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
        var savedRecord=Remembered(id:item.identifier,name:"Host vehicle",serial:sn,model:nil,version:2)
        savedRecord.profileID=SpeedVehicleProfile.mmax2.id;savedRecord.reuseVerified=true;savedRecord.conservativeTransport=true
        HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(savedRecord))
        do {
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved;c.conservative=true
            c.central=c.transport.makeCentral(owner:c);c.phase = .scanning
            c.central!.hostConnected=[item];c.transportStateChanged(c.central!,state:.poweredOn)
            precondition(c.peer === item && c.linkStep == 0 && c.central!.hostConnects==1)
            await c.hostCompleteRestoredLink(item,key:key)
            precondition(c.phase == .ready && c.durableAuthorizationVerified && !c.pairedThisRun && !c.reuseProofInProgress)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey==key)
            c.hostAbandon();print("PASS B91 round 2: cold controller restart reuses persisted credential; system-connected requires local didConnect")
        }
        do {
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved
            let other=CBPeripheral();c.central=c.transport.makeCentral(owner:c);c.phase = .scanning
            c.central!.hostConnected=[other];c.central!.hostKnown=[item]
            c.transportStateChanged(c.central!,state:.poweredOn)
            precondition(c.peer === item && c.peer !== other && c.linkStep==0)
            c.hostAbandon();print("PASS B91 round 3: connected unrelated device ignored, saved UUID used")
        }
        do {
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved
            c.central=c.transport.makeCentral(owner:c);c.phase = .scanning
            c.central!.hostKnown=[item];c.transportStateChanged(c.central!,state:.poweredOn)
            let oldCentral=c.central!,oldEpoch=c.epoch
            c.centralManager(oldCentral,didDisconnectPeripheral:item,error:nil)
            precondition(c.central !== oldCentral && c.linkRecoveries==1 && c.authRetries==0 && c.saved?.reuseVerified==true)
            c.centralManager(oldCentral,didConnect:item)
            precondition(c.linkStep==0 && !c.acceptsPeripheral(item,ticket:oldEpoch))
            await c.hostCompleteRestoredLink(item,key:key)
            precondition(c.phase == .ready && c.linkRecoveries==0 && c.durableAuthorizationVerified)
            c.hostAbandon();print("PASS B91 round 4: power/link loss preserves key, old central ignored, new local link restores readiness")
        }
        do {
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved
            let replacement=CBPeripheral();c.central=c.transport.makeCentral(owner:c);c.phase = .scanning
            let candidate=Candidate(id:replacement.identifier,name:"Host vehicle",signal:-40,model:nil,version:2,serialHint:sn)
            c.peripherals[replacement.identifier]=replacement;c.select(candidate)
            precondition(c.credentialAccount==item.identifier && c.target?.id==item.identifier)
            // Supply an independently verified PRE on the replacement UUID.
            await c.hostCompleteRestoredLink(replacement,key:key)
            precondition(c.saved?.id==replacement.identifier && c.saved?.account==item.identifier && c.phase == .ready)
            c.hostAbandon();HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(savedRecord))
            print("PASS B91 identity: exact SN re-associates new UUID without copying or rotating key")
        }
        do {
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved
            c.selected = .init(id:item.identifier,name:"Host vehicle",signal:0,model:nil,version:2,serialHint:sn)
            c.peer=item;c.phase = .connecting;c.handshake = .pre;c.central=nil
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:3,count:16)+Data("Different vehicle".utf8)),received:Self.now,first:Self.now,wireSerial:0)
            precondition(c.phase == .failed && c.status.contains("身份") && c.currentKey==nil && !c.pairedThisRun)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey==key)
            print("PASS B91 identity: mismatched PRE refuses AUTH and pairing")
        }
        for previousMode in [false,true] {
            var remembered=savedRecord;remembered.transportPolicyVersion=1;remembered.conservativeTransport=previousMode
            HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(remembered))
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved;c.conservative=previousMode
            c.selected = .init(id:item.identifier,name:"Host vehicle",signal:0,model:nil,version:2,serialHint:sn)
            c.central=c.transport.makeCentral(owner:c);c.peer=item;c.phase = .connecting;c.handshake = .auth
            item.state = .disconnected;c.authSubmitted=true;c.currentKey=key;c.candidatesKeys=[key];c.authRetries=1;c.supportedAcknowledgements=[false]
            c.recoverAuth(rejected:false)
            precondition(c.authRetries==2 && c.conservative && !c.forcePairPrompt)
            c.phase = .scanning;c.peripherals[item.identifier]=item;c.select(c.selected!)
            precondition(!c.conservative,"fresh PRE starts negotiated; compatibility is applied only when this key enters AUTH")
            precondition(c.authenticationAttempts.requiresConservativeWrite(for:key))
            c.hostAbandon()
        }
        HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(savedRecord))
        print("PASS B93 adaptive transport: both legacy persisted modes converge to B146 negotiated PRE / per-key conservative AUTH")
        do {
            let c=SpeedVehicleConnection();c.claimed=true;c.stopRequested=false;c.connectionOnly=true;c.target=c.saved
            c.selected = .init(id:item.identifier,name:"Host vehicle",signal:0,model:nil,version:2,serialHint:sn)
            c.central=c.transport.makeCentral(owner:c);c.peer=item;c.phase = .connecting;c.handshake = .auth
            item.state = .disconnected;c.authSubmitted=true;c.currentKey=key;c.candidatesKeys=[key];c.authRetries=2;c.supportedAcknowledgements=[false]
            c.authenticationAttempts.markUnconfirmed(key);c.authenticationAttempts.reopenUnconfirmedRoundIfNeeded(from:[key])
            c.recoverAuth(rejected:false)
            precondition(c.authRetries==3 && !c.renewalOffered && !c.forcePairPrompt && !c.pairedThisRun && c.retryNeedsPair)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey==key)
            c.hostAbandon();print("PASS B91 round 5: third submitted AUTH timeout preserves original key; explicit repair is available")
        }
    }
    // Runs real controller branches; substitutes radio, OS store and UI only.
    static func runHostB92Checks() async {
        let old=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(old) }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            c.central=c.transport.makeCentral(owner:c)
            c.lastValidatedTarget=Remembered(id:item.identifier,name:"Host vehicle",serial:Data("Host vehicle".utf8),model:nil,version:2)
            c.authorize(); await c.hostDrainWrite()
            let candidate=c.currentKey!
            c.pairingWait=SpeedPairingWaitPolicy(started:Self.now-25); c.pairingWait?.noteSend(); c.pairingWait?.noteCompletion()
            c.pairingRetryTick()
            precondition(c.uncertainPairRecoveryUsed && c.recoveringUncertainPair && c.nextAfterDisconnect != nil)
            precondition(HostCredentialState.shared.load(item.identifier).pendingKey==candidate)
            let oldCentral=c.central!; item.state = .disconnected
            c.centralManager(oldCentral,didDisconnectPeripheral:item,error:nil)
            precondition(c.central !== oldCentral && c.phase == .scanning)
            // Vehicle still reports no active key: replay the SAME owner-approved candidate.
            item.state = .connected; c.selected = .init(id:item.identifier,name:"Host vehicle",signal:0,model:nil,version:2,serialHint:Data("Host vehicle".utf8))
            c.connect(item); c.centralManager(c.central!,didConnect:item)
            let writer=CBCharacteristic(),reader=CBCharacteristic(),service=CBService()
            writer.uuid=c.txUUID;writer.properties=[.writeWithoutResponse]
            reader.uuid=c.rxUUID;reader.properties=[.notify];reader.isNotifying=true
            service.uuid=c.service;service.characteristics=[writer,reader];item.services=[service]
            c.peripheral(item,didDiscoverServices:nil);c.peripheral(item,didDiscoverCharacteristicsFor:service,error:nil)
            reader.isNotifying=false;c.peripheral(item,didUpdateNotificationStateFor:reader,error:nil)
            reader.isNotifying=true;c.peripheral(item,didUpdateNotificationStateFor:reader,error:nil)
            await c.hostDrainWrite()
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:0,payload:Data(repeating:4,count:16)+Data("Host vehicle".utf8)),received:Self.now,first:Self.now,wireSerial:0)
            await c.hostDrainWrite()
            precondition(c.phase == .pairing && c.currentKey==candidate && c.pairingAttemptCount==1 && !c.recoveringUncertainPair)
            c.hostAbandon();print("PASS B92 uncertain SET_PWD reply: fresh link, same persisted candidate, no extra owner prompt or rotation")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.central=c.transport.makeCentral(owner:c)
            let oldCentral=c.central!;c.phase = .connecting;c.handshake = .discover
            c.centralManager(oldCentral,didFailToConnect:item,error:nil)
            precondition(c.peer==nil && c.central !== oldCentral && c.linkRecoveries==1 && c.authRetries==0)
            c.centralManager(oldCentral,didConnect:item)
            precondition(c.linkStep==0)
            c.hostAbandon();print("PASS B92 failed local connect callback releases old ownership without waiting on physical state")
        }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            c.central=c.transport.makeCentral(owner:c);c.handshake = .verified;c.phase = .preparingSensors;c.preparingRide=true
            c.target=Remembered(id:item.identifier,name:"Host vehicle",serial:Data("Host vehicle".utf8),model:nil,version:2)
            let manager=c.central!;c.transportStateChanged(manager,state:.poweredOff)
            precondition(c.phase == .scanning && c.resumePreparation==true && c.peer==nil && c.authRetries==0)
            c.hostAbandon();print("PASS B92 radio-off during preflight retains credential and pending preparation")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture();c.central=c.transport.makeCentral(owner:c)
            c.phase = .connecting;c.handshake = .discover
            let writer=CBCharacteristic(),reader=CBCharacteristic(),service=CBService()
            writer.uuid=c.txUUID;writer.properties=[.writeWithoutResponse,.write]
            reader.uuid=c.rxUUID;reader.properties=[.notify];service.uuid=c.service;service.characteristics=[writer,reader]
            c.peripheral(item,didDiscoverCharacteristicsFor:service,error:nil)
            precondition(!c.writeWithResponse)
            c.hostAbandon();print("PASS B99 dual-mode characteristic follows B146 write-without-response preference")
        }
        do {
            let c=SpeedVehicleConnection();_=c.hostPairFixture();c.central=c.transport.makeCentral(owner:c)
            c.phase = .connecting;c.handshake = .pre;c.preAttempts=0
            try! c.sendPreAttempt();await c.hostDrainWrite();try! c.sendPreAttempt();await c.hostDrainWrite()
            precondition(c.preAttempts==2 && c.authRetries==0 && c.currentKey==nil)
            c.hostAbandon();print("PASS B92 bounded PRE retransmission leaves long-term credential untouched")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture(),key=Data(repeating:63,count:32)
            HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
            var target=Remembered(id:item.identifier,name:"Host vehicle",serial:Data("Host vehicle".utf8),model:nil,version:2)
            target.profileID=SpeedVehicleProfile.mmax2.id; target.reuseVerified=true;c.target=target;c.resumePreparation=false;c.linkRecoveries=2
            c.central=c.transport.makeCentral(owner:c);c.peer=nil
            await c.hostCompleteRestoredLink(item,key:key)
            precondition(c.phase == .preparingSensors && c.linkRecoveries==2,"preflight recovery budget cannot reset on intermediate link proof")
            c.finishWarmup();await c.hostDrainWrite()
            precondition(c.phase == .connecting && c.pending?.stage == "benchmarkValidation" && c.linkRecoveries==2)
            c.receive(.init(src:1,dst:0x3e,command:4,index:0x26,payload:Data([0,0])),received:Self.now,first:Self.now,wireSerial:4)
            await c.readinessJob?.value
            precondition(c.phase == .benchmarking && c.linkRecoveries==0 && c.resumePreparation==nil)
            c.hostAbandon();print("PASS B92 preflight bounded recovery and fresh speed proof before benchmark")
        }
    }
    static func runHostB98Checks() async {
        do {
            let c = SpeedVehicleConnection(), item = c.hostPairFixture(), key = Data(repeating:51,count:32)
            HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
            c.target=c.lastValidatedTarget;c.candidatesKeys=[key];c.previouslyConfirmedKey=key
            try! c.authenticate(key); await c.hostDrainWrite()
            let epoch=c.epoch
            for expected in 2...3 {
                c.handshakeRetryTick(at:c.handshakeRetry!.completedAt!+3.001)
                await c.hostDrainWrite()
                precondition(c.epoch==epoch && c.handshakeRetry?.attempts==expected && c.handshake == .auth)
            }
            precondition(item.hostWriteLengths.count==3)
            c.receive(.init(src:4,dst:0x3e,command:0x5d,index:1,payload:Data()),received:Self.now,first:Self.now,wireSerial:3)
            await c.hostDrainWrite()
            precondition(c.handshake == .verified && c.handshakeRetry == nil && c.pending?.register==0x26)
            c.hostAbandon();print("PASS B98 two silent AUTH requests, third succeeds without reconnect; telemetry begins")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.phase = .connecting;c.handshake = .pre;c.preAttempts=0
            try! c.sendPreAttempt();await c.hostDrainWrite()
            let ticket=c.epoch
            for expected in 2...3 {
                c.handshakeRetryTick(at:c.handshakeRetry!.completedAt!+3.001);await c.hostDrainWrite()
                precondition(c.handshakeRetry?.attempts==expected && c.epoch==ticket)
            }
            precondition(item.hostWriteLengths.count==3)
            c.hostAbandon();print("PASS B98 PRE same-link three attempts")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture(),key=Data(repeating:52,count:32)
            HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
            c.candidatesKeys=[key];c.target=c.lastValidatedTarget
            c.transport.withIO { item.canSendWriteWithoutResponse=false }
            try! c.authenticate(key)
            let retry=c.handshakeRetry!,ticket=c.epoch
            c.handshakeRetryTick(at:retry.started+3)
            precondition(c.handshakeRetry?.attempts==1 && c.wire != nil && !c.authSubmitted && item.hostWriteLengths.isEmpty)
            // Release backpressure using the actual transport's ready callback bridge.
            c.transport.withIO { item.canSendWriteWithoutResponse=true }
            c.transport.withIO { c.transport.hostReady(item,ticket:ticket) }
            await c.hostDrainWrite()
            precondition(c.authSubmitted && c.handshakeRetry?.attempts==1 && item.hostWriteLengths.count==1)
            c.hostAbandon();print("PASS B98 backpressure waits, ready resumes single AUTH")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture(),key=Data(repeating:53,count:32)
            HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
            c.candidatesKeys=[key];c.target=c.lastValidatedTarget
            c.transport.withIO { item.canSendWriteWithoutResponse=false }
            try! c.authenticate(key)
            let before=c.handshakeRetry!.started
            c.linkRecoveries=3;c.handshakeRetryTick(at:before+12)
            precondition(!c.authenticationAttempts.requiresConservativeWrite(for:key) && !c.authSubmitted && !c.retryNeedsPair)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey==key)
            await c.saveJob?.value;c.hostAbandon();print("PASS B98 prolonged blocked AUTH is not a rejected credential")
        }
        do {
            let c=SpeedVehicleConnection(),_=c.hostPairFixture()
            let original=c.authParameter
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:9,count:16)+c.serial!),received:Self.now,first:Self.now,wireSerial:0)
            precondition(c.phase == .needsPairing && c.authParameter == original && !c.authSubmitted)
            c.hostAbandon();print("PASS B98 duplicated PRE during owner confirmation cannot restart handshake")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture(),key=Data(repeating:54,count:32)
            HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
            c.candidatesKeys=[key];c.target=c.lastValidatedTarget
            try! c.authenticate(key);await c.hostDrainWrite()
            let late=c.handshakeRetry!.started+12.01
            c.receive(.init(src:4,dst:0x3e,command:0x5d,index:1,payload:Data()),received:late,first:late,wireSerial:3)
            precondition(c.handshake == .auth && !c.sessionAuthenticated)
            c.hostAbandon();print("PASS B98 reply arriving after absolute stage deadline cannot mark authenticated")
        }
        do {
            let c=SpeedVehicleConnection(),_=c.hostPairFixture()
            c.handshakeRetry = .init(started:Self.now);c.handshakeRetry?.noteSend(at:Self.now)
            let old=c.epoch;c.resetProtocol();c.epoch=UUID()
            c.transportWrite(.init(kind:.completed,uptime:Self.now,first:false,last:true,acknowledged:true),ticket:old)
            precondition(c.handshakeRetry == nil && !c.authSubmitted)
            c.hostAbandon();print("PASS B98 stale write callback cannot advance a fresh link")
        }
    }
    static func runHostB99Checks() async {
        let first=Data(repeating:31,count:32), second=Data(repeating:32,count:32)
        var attempts=VehicleAuthenticationAttempts()
        precondition(attempts.remaining(from:[first,second,first]) == [first,second])
        attempts.markUnconfirmed(first); attempts.markUnconfirmed(first)
        precondition(attempts.remaining(from:[first,second]) == [second])
        attempts.markUnconfirmed(second); attempts.reopenUnconfirmedRoundIfNeeded(from:[first,second])
        precondition(attempts.remaining(from:[first,second]) == [first,second])
        precondition(attempts.requiresConservativeWrite(for:first) && attempts.requiresConservativeWrite(for:second))
        attempts.reject(first); attempts.markUnconfirmed(second)
        attempts.reopenUnconfirmedRoundIfNeeded(from:[first,second])
        precondition(attempts.remaining(from:[first,second]).isEmpty && !attempts.allExplicitlyRejected(from:[first,second]))
        print("PASS B99 exact Play B146 candidate ordering, duplicate interruption, conservative fallback, rejection distinct from silence")
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.target=c.lastValidatedTarget;c.candidatesKeys=[first,second];c.currentKey=first;c.handshake = .auth;c.authSubmitted=true;c.phase = .connecting
            c.central=c.transport.makeCentral(owner:c);item.state = .disconnected
            HostCredentialState.shared.save(.init(confirmedKey:second,pendingKey:first),id:item.identifier)
            c.recoverAuth(rejected:false)
            precondition(c.authenticationAttempts.remaining(from:[first,second]) == [second] && !c.forcePairPrompt)
            precondition(HostCredentialState.shared.load(item.identifier).authenticationCandidates == [first,second])
            c.hostAbandon();print("PASS B99 controller rotates to remaining saved candidate on silence, both records intact")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.target=c.lastValidatedTarget;c.authCandidatesAtPre=[first,second];c.candidatesKeys=[second];c.currentKey=second;c.handshake = .auth;c.authSubmitted=true;c.phase = .connecting
            c.central=c.transport.makeCentral(owner:c);item.state = .disconnected
            HostCredentialState.shared.save(.init(confirmedKey:second,pendingKey:first),id:item.identifier)
            c.authenticationAttempts.markUnconfirmed(first)
            c.recoverAuth(rejected:true)
            precondition(c.authenticationAttempts.remaining(from:[first,second]) == [first] && !c.forcePairPrompt && !c.renewalOffered)
            c.hostAbandon();print("PASS B99 first key silence then second key rejection still tries first key once more, never premature re-pair")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.target=c.lastValidatedTarget;c.candidatesKeys=[first];c.currentKey=first;c.handshake = .auth;c.authSubmitted=true;c.phase = .connecting
            c.central=c.transport.makeCentral(owner:c);item.state = .disconnected
            HostCredentialState.shared.save(.init(confirmedKey:first),id:item.identifier)
            c.authenticationAttempts.markUnconfirmed(first);c.authenticationAttempts.reopenUnconfirmedRoundIfNeeded(from:[first])
            c.recoverAuth(rejected:false)
            precondition(c.retryNeedsPair && !c.forcePairPrompt && !c.renewalOffered)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey == first)
            await c.saveJob?.value;c.hostAbandon();print("PASS B99 two silent physical AUTH links exhaust round without automatic new pairing")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.phase = .connecting;c.handshake = .pre;c.selected = .init(id:item.identifier,name:"system name",signal:0,model:nil,version:0,serialHint:nil)
            c.target=nil;c.receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:3,count:16)+Data("different SN".utf8)),received:Self.now,first:Self.now,wireSerial:0)
            precondition(c.stopRequested && !c.pairedThisRun && c.currentKey == nil && item.hostWriteLengths.isEmpty)
            await c.saveJob?.value;c.hostAbandon();print("PASS B99 system-only selection with mismatched PRE serial refuses AUTH and SET")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.target=nil;c.peer=nil;c.confirmedProfilePeer=nil;c.selected = .init(id:item.identifier,name:"Host vehicle",signal:0,model:nil,version:0,serialHint:nil)
            c.central=c.transport.makeCentral(owner:c);c.phase = .scanning
            item.state = .disconnecting
            c.connect(item);precondition(c.phase == .choose && c.profileConfirmationNeeded)
            c.confirmMMAX2Profile();precondition(c.central!.hostConnects==0)
            item.state = .disconnected;c.claimLocalConnection(item,expiresAt:Self.now+15)
            precondition(c.central!.hostConnects==1)
            c.hostAbandon();print("PASS B99 system-only candidate requires owner model confirmation and waits for previous disconnect")
        }
    }
    static func runHostB101Checks() async {
        let priorIdentity=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(priorIdentity) }
        let key=Data(repeating:42,count:32), other=Data(repeating:43,count:32)
        // B100 evidence: PRE index=1, pending-only unacknowledged, two silent AUTH links.
        for inventory in [NinebotWakeCredentialRecord(pendingKey:key),
                          NinebotWakeCredentialRecord(pendingKey:key,pendingWriteAcknowledged:true),
                          NinebotWakeCredentialRecord(confirmedKey:key)] {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.target=c.lastValidatedTarget;c.phase = .connecting;c.central=c.transport.makeCentral(owner:c)
            HostCredentialState.shared.save(inventory,id:item.identifier)
            c.authenticationAttempts.markUnconfirmed(key)
            c.startPre();await c.hostDrainWrite()
            precondition(c.unacknowledgedDraftOnly == inventory.hasUnacknowledgedDraftOnly)
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:3,count:16)+Data("Host vehicle".utf8)),received:Self.now,first:Self.now,wireSerial:1)
            await c.hostDrainWrite()
            precondition(c.handshake == .auth && c.authSubmitted && !c.pairedThisRun)
            item.state = .disconnected;c.recoverAuth(rejected:false)
            await c.saveJob?.value
            precondition(c.retryNeedsPair && !c.forcePairPrompt && !c.pairedThisRun && c.phase == .finished)
            precondition(c.prefersRepair == inventory.hasUnacknowledgedDraftOnly)
            precondition(HostCredentialState.shared.load(item.identifier) == inventory)
            precondition(c.finishedReport?.stopReason == "authenticationUnconfirmed")
            precondition(c.finishedReport?.markers.contains(where:{$0.kind=="ownerAuthorizationRecommended"}) == inventory.hasUnacknowledgedDraftOnly)
            c.hostAbandon()
            print("PASS B101 recovery decision: pendingOnly=\(inventory.hasUnacknowledgedDraftOnly); original credential preserved; no implicit pairing")
        }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            try! c.persistRemembered(c.lastValidatedTarget!)
            HostCredentialState.shared.save(.init(pendingKey:key),id:item.identifier)
            precondition(c.saved != nil && !(try! c.automaticEntryEligibility()))
            HostCredentialState.shared.save(.init(pendingKey:key,pendingWriteAcknowledged:true),id:item.identifier)
            precondition(!(try! c.automaticEntryEligibility()))
            HostCredentialState.shared.save(.init(confirmedKey:key),id:item.identifier)
            precondition(try! c.automaticEntryEligibility())
            c.hostAbandon();print("PASS B101 automatic home entry requires confirmed credential, pending drafts remain manually recoverable")
        }
        precondition(!NinebotWakeCredentialRecord(confirmedKey:other,pendingKey:key).hasUnacknowledgedDraftOnly)
        precondition(!NinebotWakeCredentialRecord().hasUnacknowledgedDraftOnly)
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.target=c.lastValidatedTarget;c.phase = .connecting;c.forcePairPrompt=true;c.central=c.transport.makeCentral(owner:c)
            let inventory=NinebotWakeCredentialRecord(pendingKey:key)
            HostCredentialState.shared.save(inventory,id:item.identifier)
            c.startPre();await c.hostDrainWrite()
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:3,count:16)+Data("Host vehicle".utf8)),received:Self.now,first:Self.now,wireSerial:1)
            precondition(c.phase == .needsPairing && !c.pairedThisRun && c.handshake == .pre)
            precondition(HostCredentialState.shared.load(item.identifier) == inventory)
            c.authorize();await c.hostDrainWrite()
            precondition(c.phase == .pairing && c.pairedThisRun && c.currentKey != key)
            c.hostPairReply(0);precondition(c.phase == .pressP)
            c.hostPairReply(1);await c.hostDrainWrite()
            precondition(c.handshake == .auth && !c.unacknowledgedDraftOnly)
            precondition(HostCredentialState.shared.load(item.identifier).pendingWriteAcknowledged)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey == nil)
            c.hostAbandon();print("PASS B101 explicit repair: fresh draft only after owner consent, P prompt and SET acknowledgment, not promoted before AUTH")
        }
    }
    private func hostFullDiscover(_ item:CBPeripheral) async {
        precondition(peer === item && handshake == .discover && linkStep==0)
        item.state = .connected
        centralManager(central!,didConnect:item)
        precondition(linkStep==1)
        let writer=CBCharacteristic(), reader=CBCharacteristic(), svc=CBService()
        writer.uuid=txUUID; writer.properties=[.writeWithoutResponse]
        reader.uuid=rxUUID; reader.properties=[.notify]; reader.isNotifying=false
        svc.uuid=service;svc.characteristics=[writer,reader];item.services=[svc];item.hostNotifyRequests=[]
        peripheral(item,didDiscoverServices:nil)
        peripheral(item,didDiscoverCharacteristicsFor:svc,error:nil)
        precondition(handshake == .subscribe && linkStep==2 && item.hostNotifyRequests==[true])
        reader.isNotifying=true
        peripheral(item,didUpdateNotificationStateFor:reader,error:nil)
        await hostDrainWrite();precondition(handshake == .pre && linkStep==3)
    }
    private func hostFullReply(_ command:UInt8,index:UInt8,payload:Data=Data(),source:UInt8=4,serialNumber:UInt16=1) async {
        let now=Self.now
        transportReceived(.init(frame:.init(src:source,dst:0x3e,command:command,index:index,payload:payload),received:now,first:now,decoded:now,wireSerial:serialNumber),ticket:epoch)
        await hostDrainWrite()
    }
    static func runHostFullEntryChecks() async {
        HostCredentialState.shared.reset()
        let c=SpeedVehicleConnection(), item=CBPeripheral(), name="Host vehicle", identity=Data("Host vehicle".utf8)
        item.name=name;item.state = .disconnected;item.hostMaximum=512
        c.begin(connectionOnly:true,useSaved:false)
        await c.setupJob?.value
        precondition(c.claimed && c.phase == .scanning && c.central != nil && c.streamRecorder != nil)
        c.transportStateChanged(c.central!,state:.poweredOn)
        let adv=Data([0x4e,0x42,0x33,0x02,0x04,0xc6])
        c.transportDiscovered(c.central!,item:item,manufacturer:adv,name:name,connectable:true,signal:-34)
        precondition(c.candidates.count==1 && c.candidates[0].id==item.identifier)
        c.select(c.candidates[0]);precondition(c.profileConfirmationNeeded && c.central!.hostConnects==0)
        c.confirmMMAX2Profile();precondition(c.central!.hostConnects==1)
        await c.hostFullDiscover(item)
        await c.hostFullReply(0x5b,index:0,payload:Data(repeating:3,count:16)+identity,serialNumber:0)
        precondition(c.phase == .needsPairing && c.currentKey==nil && !c.pairingRecovery.ownerRequestedSetup)
        c.authorize();await c.hostDrainWrite()
        let key=c.currentKey!
        precondition(c.handshake == .pair && c.pairingRecovery.candidatePrepared && HostCredentialState.shared.load(item.identifier).confirmedKey==nil)
        await c.hostFullReply(0x5c,index:0,serialNumber:1)
        precondition(c.phase == .pressP && c.pairingWait?.promptAt != nil)
        await c.hostFullReply(0x5c,index:1,serialNumber:2)
        precondition(c.handshake == .auth && HostCredentialState.shared.load(item.identifier).pendingWriteAcknowledged && HostCredentialState.shared.load(item.identifier).confirmedKey==nil)
        await c.hostFullReply(0x5d,index:1,serialNumber:3)
        precondition(c.handshake == .verified && c.pending?.register==0x26 && c.phase != .ready)
        let oldCentral=c.central!, oldEpoch=c.epoch
        await c.hostFullReply(4,index:0x26,payload:Data([100,0]),source:1,serialNumber:4)
        await c.readinessJob?.value
        precondition(c.reuseProofInProgress && c.phase != .ready && c.nextAfterDisconnect != nil && HostCredentialState.shared.load(item.identifier).confirmedKey==key)
        item.state = .disconnected;c.centralManager(oldCentral,didDisconnectPeripheral:item,error:nil)
        precondition(c.central !== oldCentral && c.phase == .scanning && c.epoch != oldEpoch)
        c.central!.hostKnown=[item];c.transportStateChanged(c.central!,state:.poweredOn)
        await c.hostFullDiscover(item)
        await c.hostFullReply(0x5b,index:1,payload:Data(repeating:7,count:16)+identity,serialNumber:0)
        precondition(c.handshake == .auth && c.currentKey==key && !c.pairingRecovery.ownerRequestedSetup)
        await c.hostFullReply(0x5d,index:1,serialNumber:1)
        await c.hostFullReply(4,index:0x26,payload:Data([100,0]),source:1,serialNumber:2)
        await c.readinessJob?.value
        precondition(c.phase == .ready && c.linkStep==5 && c.durableAuthorizationVerified && c.captureReady && c.telemetryReady && c.saved?.reuseVerified==true)
        c.hostAbandon();print("PASS full-entry: begin, scan, select, profile, GATT, PRE, explicit SET/P, AUTH, speed, clean disconnect, same stored key, second speed, ready")
        let reopened=SpeedVehicleConnection()
        precondition(Self.automaticEntryStatus == .available)
        reopened.begin(connectionOnly:true,useSaved:true);await reopened.setupJob?.value
        reopened.central!.hostKnown=[item];reopened.transportStateChanged(reopened.central!,state:.poweredOn)
        await reopened.hostFullDiscover(item)
        await reopened.hostFullReply(0x5b,index:1,payload:Data(repeating:9,count:16)+identity,serialNumber:0)
        precondition(reopened.handshake == .auth && reopened.currentKey==key && !reopened.pairingRecovery.ownerRequestedSetup)
        await reopened.hostFullReply(0x5d,index:1,serialNumber:1)
        await reopened.hostFullReply(4,index:0x26,payload:Data([0,0]),source:1,serialNumber:2)
        await reopened.readinessJob?.value
        precondition(reopened.phase == .ready && reopened.durableAuthorizationVerified && reopened.captureReady && reopened.telemetryReady && !reopened.pairedThisRun)
        reopened.hostAbandon();print("PASS full-entry: cold controller from stored identity, no SET/P, AUTH, real controller speed proof, ready")
        // Failure to create a raw stream is separate from vehicle connectivity.
        let diagnostic = SpeedVehicleConnection()
        HostEvidenceState.shared.failOnce("streamInit")
        diagnostic.begin(connectionOnly:true,useSaved:true); await diagnostic.setupJob?.value
        precondition(diagnostic.claimed && diagnostic.diagnosticWithoutRaw && diagnostic.streamRecorder == nil && diagnostic.phase == .scanning)
        diagnostic.central!.hostKnown=[item];diagnostic.transportStateChanged(diagnostic.central!,state:.poweredOn)
        await diagnostic.hostFullDiscover(item)
        await diagnostic.hostFullReply(0x5b,index:1,payload:Data(repeating:10,count:16)+identity,serialNumber:0)
        precondition(diagnostic.handshake == .auth && diagnostic.currentKey == key)
        await diagnostic.hostFullReply(0x5d,index:1,serialNumber:1)
        await diagnostic.hostFullReply(4,index:0x26,payload:Data([100,0]),source:1,serialNumber:2)
        precondition(diagnostic.phase == .ready && diagnostic.sessionAuthenticated && diagnostic.telemetryReady && diagnostic.durableAuthorizationVerified && !diagnostic.captureReady)
        diagnostic.continueToSpeed(); diagnostic.beginBenchmark(); diagnostic.beginRide()
        precondition(diagnostic.phase == .ready && diagnostic.connectionOnly && !diagnostic.captureReady && diagnostic.speedCount == 0)
        precondition(diagnostic.evidence?.diagnosticWithoutRaw == true && diagnostic.evidence?.proofs?["captureHealthy"] == nil)
        diagnostic.stop(reason:"connectionVerified",message:"diagnostic only")
        item.state = .disconnected; if let central=diagnostic.central {diagnostic.centralManager(central,didDisconnectPeripheral:item,error:nil)}
        await diagnostic.saveJob?.value
        precondition(diagnostic.finishedReport?.incomplete == true && diagnostic.finishedReport?.diagnosticWithoutRaw == true)
        diagnostic.hostAbandon(); print("PASS B103 raw storage creation failure: independent AUTH/telemetry verified, no raw capture, ride blocked, incomplete report")
    }

    static func runNewAuditChecks() async {
        let old=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(old) }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            c.authorize(); await c.hostDrainWrite(); let key=c.currentKey!
            c.hostPairReply(0)
            precondition(c.phase == .pressP)
            c.stop(reason:"background",message:"App background")
            await c.saveJob?.value
            precondition(HostCredentialState.shared.load(item.identifier).pendingKey == key)
            precondition(!c.claimed && !c.saving && c.phase == .finished)
            precondition(c.offersResumeDraft && c.offersRepair)
            print("PASS background during P confirmation: pending retained=\(HostCredentialState.shared.load(item.identifier).pendingKey == key); resume available=\(c.offersResumeDraft); repair available=\(c.offersRepair); failure=\(c.preRideFailure)")
            c.hostAbandon()
            let reopened = SpeedVehicleConnection()
            reopened.begin(connectionOnly:true, resumeRecovered:true)
            precondition(!reopened.claimed && reopened.phase == .failed && reopened.offersResumeDraft && reopened.central == nil && !reopened.pairingRecovery.ownerRequestedSetup)
            precondition(HostCredentialState.shared.load(item.identifier).pendingKey == key)
            print("PASS cold launch: reconstruct pending recovery from Keychain without radio or owner intent")
            reopened.hostAbandon()
        }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            c.central=c.transport.makeCentral(owner:c)
            c.authorize(); await c.hostDrainWrite(); let key=c.currentKey!
            c.pairingWait=SpeedPairingWaitPolicy(started:Self.now-25); c.pairingWait?.noteSend(); c.pairingWait?.noteCompletion()
            c.pairingRetryTick()
            precondition(c.recoveringUncertainPair && c.nextAfterDisconnect != nil)
            let oldCentral=c.central!; item.state = .disconnected
            c.centralManager(oldCentral,didDisconnectPeripheral:item,error:nil)
            precondition(c.central !== oldCentral && c.phase == .scanning)
            c.transportStateChanged(c.central!,state:.unauthorized)
            await c.saveJob?.value
            precondition(HostCredentialState.shared.load(item.identifier).pendingKey == key)
            precondition(!c.claimed && !c.saving && c.phase == .finished)
            precondition(c.offersResumeDraft && c.offersRepair)
            print("PASS radio permission lost after SET timeout recovery: pending retained=\(HostCredentialState.shared.load(item.identifier).pendingKey == key); resume available=\(c.offersResumeDraft); repair available=\(c.offersRepair); stop=\(c.finishedReport?.stopReason ?? "nil")")
            c.hostAbandon()
        }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            c.transport.withIO { item.canSendWriteWithoutResponse=false }
            c.authorize()
            precondition(c.handshake == .pair && c.wire != nil && c.pairingAttemptCount==0 && item.hostWriteLengths.isEmpty)
            let started=c.pairingWait!.started
            let action=c.pairingWait!.action(at:started+16.1,busy:true)
            precondition(action == .writeBlocked)
            c.pairingWait=SpeedPairingWaitPolicy(started:Self.now-25); c.pairingWait?.noteSend()
            c.pairingRetryTick(); await c.saveJob?.value
            precondition(c.finishedReport?.stopReason == "pairWriteBlocked" && c.offersResumeDraft && item.hostWriteLengths.isEmpty)
            print("PASS SET backpressure at deadline: actual write calls=\(item.hostWriteLengths.count); counted attempts=\(c.pairingAttemptCount); timeout class=\(action); send never submitted")
            c.hostAbandon()
        }
        do {
            let c=SpeedVehicleConnection(), item=c.hostPairFixture()
            c.target=nil;c.lastValidatedTarget=nil; c.selected = .init(id:item.identifier,name:"Display alias",signal:0,model:nil,version:0,serialHint:nil)
            c.central=c.transport.makeCentral(owner:c); c.phase = .connecting
            c.startPre();await c.hostDrainWrite()
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:0,payload:Data(repeating:3,count:16)+Data("SYNTHETIC-SERIAL".utf8)),received:Self.now,first:Self.now,wireSerial:1)
            item.state = .disconnected; if let central=c.central {c.centralManager(central,didDisconnectPeripheral:item,error:nil)}
            await c.saveJob?.value
            precondition(c.finishedReport?.stopReason=="identityMismatch")
            precondition(c.identityRecoveryNeeded)
            print("PASS system-only candidate with alias not equal to PRE identity: identityMismatch; no AUTH/SET sent; rescan recovery exposed")
            c.hostAbandon()
        }
    }

    static func runB103IdentityChecks() async {
        let prior = HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(prior) }
        for valid in [true,false] {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection(), item=CBPeripheral()
            item.name="Alias";item.state = .disconnected;item.hostMaximum=512
            c.begin(connectionOnly:true,useSaved:false); await c.setupJob?.value
            let central=c.central!;central.hostKnown=[item];c.transportStateChanged(central,state:.poweredOn)
            // Use the system-only discovery representation. A real advertisement
            // is deliberately not fabricated for an unrecognized vehicle.
            let candidate=Candidate(id:item.identifier,name:"Alias",signal:0,model:nil,version:0,serialHint:nil)
            c.candidates=[candidate];c.peripherals[item.identifier]=item;c.phase = .choose
            c.selectWithPhysicalSerial(candidate,serialText:valid ? "SYNTHETIC-SERIAL" : "WRONG-SERIAL")
            precondition(c.profileConfirmationNeeded && c.ownerEnteredIdentity?.peerID == item.identifier)
            c.confirmMMAX2Profile();await c.hostFullDiscover(item)
            await c.hostFullReply(0x5b,index:0,payload:Data(repeating:3,count:16)+Data("SYNTHETIC-SERIAL".utf8),serialNumber:0)
            if valid {
                precondition(c.phase == .needsPairing && !c.pairingRecovery.ownerRequestedSetup && c.currentKey == nil)
                print("PASS B103 owner-entered physical serial: exact PRE match, explicit consent still required")
            } else {
                item.state = .disconnected; if let central=c.central {c.centralManager(central,didDisconnectPeripheral:item,error:nil)}
                await c.saveJob?.value
                precondition(c.finishedReport?.stopReason == "identityMismatch" && c.identityRecoveryNeeded && c.currentKey == nil)
                print("PASS B103 wrong physical serial: rejected before AUTH or SET")
            }
            c.hostAbandon()
        }
    }

    static func runB104AuditChecks() async {
        let old=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(old) }
        HostCredentialState.shared.reset()
        do {
            let c=SpeedVehicleConnection(), item=CBPeripheral()
            item.name="Alias";item.state = .connected
            c.begin(connectionOnly:true,useSaved:false);await c.setupJob?.value
            let central=c.central!;central.hostConnected=[item]
            c.transportStateChanged(central,state:.poweredOn)
            precondition(c.candidates.count==1 && c.candidates[0].version==0)
            c.rescan()
            precondition(c.candidates.count==1 && c.candidates[0].id==item.identifier && c.peripherals[item.identifier] != nil)
            c.hostAbandon(); print("PASS B104 rescan retains system-connected non-broadcast candidate")
        }
        do {
            let c=SpeedVehicleConnection(),item=CBPeripheral()
            item.name="Alias";item.state = .disconnected
            c.begin(connectionOnly:true,useSaved:false);await c.setupJob?.value
            let central=c.central!;c.transportStateChanged(central,state:.poweredOn)
            func adv(_ payload:[UInt8])->Data { Data([0x4e,0x43]+payload+[~payload.reduce(UInt8(0)) { $0 &+ $1 }]) }
            c.transportDiscovered(central,item:item,manufacturer:adv([0,51,2]),name:"Alias",connectable:true,signal:-40)
            let oldRow=c.candidates[0]
            c.transportDiscovered(central,item:item,manufacturer:adv([0,52,3]),name:"Alias",connectable:true,signal:-41)
            precondition(c.candidates[0].version==3 && c.candidates[0].model==52)
            c.select(oldRow)
            precondition(c.selected?.version==3 && c.selected?.model==52 && c.profileConfirmationNeeded)
            c.hostAbandon();print("PASS B104 low-RSSI-delta metadata update and stale row resolves to current verified candidate")
        }
        do {
            let c=SpeedVehicleConnection(),item=CBPeripheral()
            c.begin(connectionOnly:true,useSaved:false);await c.setupJob?.value
            let central=c.central!;c.transportStateChanged(central,state:.poweredOn)
            func adv(_ payload:[UInt8])->Data { Data([0x4e,0x43]+payload+[~payload.reduce(UInt8(0)) { $0 &+ $1 }]) }
            c.transportDiscovered(central,item:item,manufacturer:adv([0,51,2]),name:"Alias",connectable:true,signal:-40)
            let oldRow=c.candidates[0]
            c.transportDiscovered(central,item:item,manufacturer:adv([0,51,9]),name:"Alias",connectable:true,signal:-40)
            precondition(c.candidates.isEmpty && c.peripherals[item.identifier]==nil)
            c.select(oldRow);precondition(c.selected==nil && !c.profileConfirmationNeeded && central.hostConnects==0)
            c.transportDiscovered(central,item:item,manufacturer:adv([0,51,2]),name:"Alias",connectable:true,signal:-40)
            precondition(c.candidates.isEmpty)
            c.hostAbandon();print("PASS B104 unsupported verified advertisement revokes stale row; stale tap cannot start a connection")
        }
        do {
            let c=SpeedVehicleConnection(),item=CBPeripheral(),key=Data(repeating:73,count:32)
            let record=Remembered(id:item.identifier,name:"Old vehicle",serial:Data("old".utf8),model:nil,version:2)
            HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(record))
            HostCredentialState.shared.save(.init(pendingKey:key),id:item.identifier)
            c.target=record;c.lastValidatedTarget=record;c.selected = .init(id:item.identifier,name:"Old vehicle",signal:-34,model:nil,version:2,serialHint:nil)
            c.begin(connectionOnly:false,useSaved:false)
            precondition(c.target==nil && c.selected==nil && c.lastValidatedTarget==nil && c.vehicleName.isEmpty)
            // Stop before the async recorder completes; do not recover an unrelated draft.
            c.stop(reason:"viewLeft",message:"left");await c.setupJob?.value;await c.saveJob?.value
            precondition(!c.offersResumeDraft && HostCredentialState.shared.load(item.identifier).pendingKey==key)
            c.hostAbandon();print("PASS B104 interrupted choose-other run cannot recover a previous vehicle's draft; old credential retained")
        }
        do {
            let c=SpeedVehicleConnection(), savedCar=Remembered(id:UUID(),name:"A",serial:Data("CAR-A".utf8),model:nil,version:2)
            let otherCar=Remembered(id:UUID(),name:"B",serial:Data("CAR-B".utf8),model:nil,version:2)
            HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(savedCar))
            HostCredentialState.shared.save(.init(confirmedKey:Data(repeating:44,count:32)),id:savedCar.account)
            c.target=otherCar;c.phase = .failed;c.radioWait=true;c.central=c.transport.makeCentral(owner:c)
            precondition(!c.canResumeRememberedConnection)
            c.retryAutomaticRadioIfReady()
            precondition(!c.claimed && !c.radioWait && c.central==nil)
            c.target=savedCar;c.phase = .failed;c.radioWait=true;c.central=c.transport.makeCentral(owner:c)
            precondition(c.canResumeRememberedConnection)
            c.retryAutomaticRadioIfReady()
            precondition(c.claimed && !c.radioWait && c.target?.serial==savedCar.serial)
            c.stop(reason:"operatorStopped");await c.setupJob?.value;await c.saveJob?.value;c.hostAbandon()
            print("PASS B104 auto radio/foreground resume is restricted to the same remembered vehicle; legitimate resume retained")
        }
        do {
            for reason in ["preWriteBlocked","authWriteBlocked","discoveryTimeout","subscriptionFailed","disconnected","keychainOrPre"] {
                var report=SpeedBenchmarkEvidence(id:UUID(),createdEpoch:1000,startUptime:100)
                report.closeEvidence(at:101,epoch:1001,reason:reason)
                precondition(SpeedPublicDiagnostic(report:report).outcome==reason)
            }
            print("PASS B104 public diagnostic retains allowlisted failure distinctions without copying payloads")
        }
    }

    static func runHostB102Checks() async {
        let old=HostCredentialState.shared.getIdentity()
        defer { HostCredentialState.shared.setIdentity(old) }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            c.authorize();await c.hostDrainWrite();let key=c.currentKey!
            c.hostPairReply(0)
            var wait=SpeedPairingWaitPolicy(started:Self.now-62)
            precondition(wait.notePrompt(at:Self.now-61));c.pairingWait=wait
            c.pairingRetryTick()
            for _ in 0..<100 where c.saving {try? await Task.sleep(nanoseconds:5_000_000)}
            precondition(c.finishedReport?.stopReason=="pConfirmTimeout" && c.offersResumeDraft && c.prefersRepair)
            precondition(HostCredentialState.shared.load(item.identifier).pendingKey==key && !c.pairingRecovery.ownerRequestedSetup)
            c.hostAbandon();print("PASS B102 P timeout: saved draft, explicit resume available, no owner intent carried across failure")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture(),key=Data(repeating:88,count:32)
            HostCredentialState.shared.save(.init(pendingKey:key),id:item.identifier)
            c.resumeDraftPrompt=true;c.pendingDraftAvailable=true
            c.beginApprovedPairing(reuseOnly:true)
            precondition(c.phase == .needsPairing && c.currentKey==nil)
            c.authorize();await c.hostDrainWrite()
            precondition(c.phase == .pairing && c.currentKey==key && c.pairingRecovery.candidatePrepared)
            c.hostPairReply(0);c.hostPairReply(1);await c.hostDrainWrite()
            precondition(HostCredentialState.shared.load(item.identifier).pendingWriteAcknowledged)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey==nil && !c.pairingRecovery.ownerRequestedSetup)
            c.hostAbandon();print("PASS B102 resume keeps exact draft; ACK alone is not durable authorization")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture(),key=Data(repeating:99,count:32)
            HostCredentialState.shared.save(.init(pendingKey:key),id:item.identifier)
            c.target=c.lastValidatedTarget;c.phase = .connecting;c.resumeDraftPrompt=true;c.central=c.transport.makeCentral(owner:c)
            c.startPre();await c.hostDrainWrite()
            c.receive(.init(src:4,dst:0x3e,command:0x5b,index:1,payload:Data(repeating:3,count:16)+Data("Host vehicle".utf8)),received:Self.now,first:Self.now,wireSerial:1)
            precondition(c.phase == .needsPairing && c.isResumeDraftDecision && !c.pairingRecovery.ownerRequestedSetup)
            precondition(HostCredentialState.shared.load(item.identifier).pendingKey==key && c.currentKey==nil)
            c.authorize();await c.hostDrainWrite()
            precondition(c.currentKey==key && c.phase == .pairing)
            c.hostAbandon();print("PASS B102 pending resume on PRE index 1 still requires consent and reuses candidate")
        }
        do {
            let c=SpeedVehicleConnection(),item=c.hostPairFixture()
            let oldKey=Data(repeating:66,count:32),draft=Data(repeating:67,count:32)
            HostCredentialState.shared.save(.init(confirmedKey:oldKey,pendingKey:draft),id:item.identifier)
            c.forcePairPrompt=true;c.authorize();await c.hostDrainWrite()
            precondition(c.currentKey != draft && c.currentKey != oldKey)
            precondition(HostCredentialState.shared.load(item.identifier).confirmedKey==oldKey)
            c.hostAbandon();print("PASS B102 replacement retains previous confirmed credential before AUTH")
        }
        do {
            precondition(SpeedVehicleProfileCatalog.activeProfile(version:2,ownerConfirmed:false)==nil)
            precondition(SpeedVehicleProfileCatalog.activeProfile(version:9,ownerConfirmed:true)==nil)
            precondition(SpeedVehicleProfileCatalog.activeProfile(version:0,ownerConfirmed:true)==nil)
            precondition(SpeedVehicleProfileCatalog.activeProfile(version:0,ownerConfirmed:true,systemInventory:true) == .mmax2)
            precondition(SpeedVehicleProfileCatalog.activeProfile(version:3,ownerConfirmed:true) == .mmax2)
            print("PASS B102 profile catalog excludes unconfirmed or unsupported active reads")
        }
        do {
            let id=UUID();var report=SpeedBenchmarkEvidence(id:id,createdEpoch:12345678,startUptime:1234)
            report.stopReason="PRIVATE-STOP-SECRET"; report.captureBuild="PRIVATE-BUILD-SECRET"
            report.markers=[.init(uptime:12345,kind:"auth",detail:"PRIVATE-PAYLOAD-SECRET"),.init(uptime:12346,kind:"PRIVATE-KIND-SECRET",detail:"PRIVATE-IDENTIFIER-SECRET"),.init(uptime:1235,kind:"handshakeWriteCompleted",detail:"stage=SET;acknowledged=true;PRIVATE-SECRET"),.init(uptime:1236,kind:"pairRequestSubmitted",detail:"PRIVATE-SECRET"),.init(uptime:1237,kind:"pairReply",detail:"PRIVATE-SECRET")]
            report.proofs=["durableReuseVerified":.init(linkID:id,uptime:12345)]
            let summary=try! SpeedPublicDiagnostic(report:report).json()
            precondition(!summary.contains("PRIVATE-") && !summary.contains(id.uuidString) && !summary.contains("12345"))
            precondition(summary.contains("other") && summary.contains("durableReuseObserved"))
            let publicReport=SpeedPublicDiagnostic(report:report)
            precondition(publicReport.transportCounts["SETCompleted"]==1 && publicReport.transportCounts["SETAcknowledged"]==1 && publicReport.transportCounts["SETSubmitted"]==1 && publicReport.firstMilestoneOffsetSeconds["pairReply"]==3)
            print("PASS B102 public summary allowlist excludes arbitrary strings, IDs and time")
        }
    }
    static func runHostB95Checks() async {
        do {
            let c = SpeedVehicleConnection(), item = c.hostPairFixture()
            c.peer = nil; c.confirmedProfilePeer = nil; c.target = nil; c.phase = .scanning
            let central = c.transport.makeCentral(owner:c); c.central = central
            c.connect(item)
            precondition(c.phase == .choose && c.profileConfirmationNeeded && central.hostConnects == 0)
            c.confirmMMAX2Profile()
            precondition(c.profile.id == SpeedVehicleProfile.mmax2.id && central.hostConnects == 1)
            c.hostAbandon(); print("PASS B95 unknown owner binding blocks transport until MMAX2 is explicitly selected")
        }
        do {
            let c = SpeedVehicleConnection(), item = c.hostPairFixture()
            let key = Data(repeating:21,count:32)
            c.phase = .connecting; c.handshake = .auth; c.currentKey=key
            c.candidatesKeys=[key]; c.authSubmitted=true
            c.linkRecoveries=3; item.state = .disconnected
            c.central = c.transport.makeCentral(owner:c)
            c.recoverAuth(rejected:false)
            precondition(c.linkRecoveries == 0 && c.authRetries == 1 && c.authenticationAttempts.requiresConservativeWrite(for:key))
            c.hostAbandon(); print("PASS B95 submitted AUTH preserves its own progress after three pre-AUTH transport recoveries")
        }
        do {
            let c = SpeedVehicleConnection(), _ = c.hostPairFixture()
            let key = Data(repeating:77,count:32)
            c.candidatesKeys=[key];c.supportedAcknowledgements=[true]
            c.authenticationAttempts.markUnconfirmed(key);c.authenticationAttempts.reopenUnconfirmedRoundIfNeeded(from:[key])
            c.writeWithResponse=false;c.conservative=false
            try! c.authenticate(key)
            precondition(c.writeWithResponse && c.conservative && c.currentKey==key && c.handshake == .auth)
            c.hostAbandon(); print("PASS B95 ACK-only compatibility retains B146 per-key conservative framing before AUTH")
        }
        do {
            let c = SpeedVehicleConnection(), _ = c.hostFixture()
            c.pending=nil; c.wire=nil; c.startBenchmarkCapture()
            precondition(c.activeWindow?.stage=="rate-2" && c.evidence?.reads.isEmpty==true && c.pending==nil)
            let opened=c.activeWindow!;c.closeWindow(at:Self.now,outcome:"interrupted")
            precondition(c.activeWindow==nil && opened.ended(at:Self.now,outcome:"interrupted").outcome=="interrupted")
            c.hostAbandon(); print("PASS B95 zero-request stage opens on entry and closes on interruption")
        }
        do {
            for failure in ["store","archive","verify"] {
                let c=SpeedVehicleConnection(), _=c.hostFixture()
                HostEvidenceState.shared.failOnce(failure); c.stop(reason:"operatorStopped")
                await c.saveJob?.value
                let id = c.finishedReport!.id
                precondition(c.originalNeedsSaving == (failure=="store"),"original gate: \(failure), \(c.phase), committed \(String(describing:c.committedReportID))")
                precondition(Self.pendingExportIDs.contains(id) == (failure != "store"),"queue: \(failure)")
                if failure != "store" { c.retireRebuiltExports(paths:["SessionDiagnostics-v1/speed-"+id.uuidString+".json"]); precondition(!Self.pendingExportIDs.contains(id)) }
                c.hostAbandon()
            }
            for failure in ["store","rawSeal"] {
                let c=SpeedVehicleConnection(), _=c.hostFixture()
                c.evidence?.captureBuild="host-verified-seal"
                HostEvidenceState.shared.failOnce(failure); c.stop(reason:"operatorStopped")
                await c.saveJob?.value
                let id=c.finishedReport!.id
                precondition(c.originalNeedsSaving == (failure=="rawSeal"))
                precondition(Self.pendingExportIDs.contains(id) == (failure=="store"))
                if failure == "store" {
                    let seal=Self.rawSeal(for:id)
                    precondition(seal=="host-manifest-digest")
                    precondition((try? SpeedStreamArchive.queuedExportRecord(id,root:StudioStorage.applicationSupport,expectedSeal:seal)) != nil)
                    c.retireRebuiltExports(paths:["SessionDiagnostics-v1/speed-"+id.uuidString+".json"])
                    precondition(!Self.pendingExportIDs.contains(id) && Self.rawSeal(for:id)==nil)
                }
                c.hostAbandon()
            }
            print("PASS B95 verified raw handoff permits new connection after summary failure; unsealed or metadata-less data remains protected; ZIP retry queue independent")
        }
        do {
            let old = HostCredentialState.shared.getIdentity()
            defer { HostCredentialState.shared.setIdentity(old) }
            let remembered = Remembered(id:UUID(),name:"Test",serial:Data("TEST".utf8),model:nil,version:2)
            HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(remembered))
            HostCredentialState.shared.save(.init(confirmedKey:Data(repeating:43,count:32)),id:remembered.account)
            let c=SpeedVehicleConnection();c.identityWait=true;c.saving=true;c.connectionOnly=true
            c.protectedDataBecameAvailable()
            precondition(!c.claimed && c.protectedDataAvailable)
            c.saving=false;c.retryAutomaticRadioIfReady()
            precondition(c.claimed && !c.identityWait && !c.protectedDataAvailable)
            let run=c.runToken
            c.protectedDataBecameAvailable()
            precondition(c.runToken==run)
            await c.setupJob?.value
            c.stop(reason:"operatorStopped"); await c.saveJob?.value
            print("PASS B95 protected-data event deferred during save resumes exactly one foreground session")
        }
        do {
            var tracker=SpeedResponseAssociation()
            let count = 4 * 65536 + 17
            for i in 0..<count {
                let counter=UInt16(truncatingIfNeeded:i)
                precondition(tracker.observe(counter))
                precondition(!tracker.observe(counter))
                if i>0 { precondition(!tracker.observe(counter &- 1)) }
            }
            precondition(tracker.generation==4)
            print("PASS B95 counter pressure: 262161 ordered responses, 262161 duplicates, 262160 delayed counters; 4 wraps")
        }
    }
    static func runHostB94Checks() async {
        // A failed sync cannot be presented as Capture Ready even with valid telemetry.
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.phase = .connecting;c.pending=SpeedReadObservation(id:1,stage:"validation",targetHz:0,register:0x26,queuedUptime:base);c.pending?.linkID=link
            HostEvidenceState.shared.failOnce("flush")
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
            c.transportWrite(.init(kind:.completed,uptime:base+0.03,first:false,last:true,acknowledged:true),ticket:link)
            c.transportReceived(c.hostPacket(link,base),ticket:link)
            await c.readinessJob?.value
            precondition(!c.captureReady && !c.durableAuthorizationVerified && c.stopRequested && c.phase != .ready)
            await c.saveJob?.value; c.hostAbandon();print("PASS B94 storage sync failure blocks ready despite valid speed reply")
        }
        // A stale or duplicate response cannot consume a pending newer request.
        do {
            let c=SpeedVehicleConnection(),(link,base)=c.hostFixture()
            c.transportWrite(.init(kind:.chunk,uptime:base+0.02,first:true,last:true,acknowledged:false),ticket:link)
            c.transportWrite(.init(kind:.completed,uptime:base+0.03,first:false,last:true,acknowledged:true),ticket:link)
            c.transportReceived(c.hostPacket(link,base),ticket:link)
            c.pending=SpeedReadObservation(id:2,stage:"rate-2",targetHz:2,register:0x26,queuedUptime:base+0.07)
            c.pending?.submittedUptime=base+0.08;c.pending?.linkID=link
            c.receiveRead(.init(src:1,dst:0x3e,command:4,index:0x26,payload:Data([100,0])),received:base+0.09,first:base+0.09,wireSerial:1)
            c.receiveRead(.init(src:1,dst:0x3e,command:4,index:0x26,payload:Data([100,0])),received:base+0.09,first:base+0.06,wireSerial:2)
            precondition(c.pending?.id==2 && c.evidence?.reads.count==1)
            precondition(c.evidence?.unmatched?.contains(where:{$0.reason.contains("duplicateWireCounter")})==true)
            precondition(c.evidence?.unmatched?.contains(where:{$0.reason.contains("lateOrNoCurrentSubmittedRead")})==true)
            c.hostAbandon();print("PASS B94 stale/duplicate RX cannot consume a newer pending read")
        }
    }
    private func hostCredentialFixture(withEvidence:Bool = false,connected:Bool = false)->(UUID,UUID) {
        if withEvidence { _=hostFixture();pending=nil;wire=nil;polling=SpeedPollingCoordinator() }
        else { claimed=true;connectionOnly=true;stopRequested=false;epoch=UUID();runToken=UUID();peer=CBPeripheral() }
        phase = .ready;handshake = .verified
        let item=peer!,id=item.identifier,oldEpoch=epoch
        item.state = connected ? .connected : .disconnected
        central = connected ? CBCentralManager(delegate:nil,queue:nil) : nil
        selected = .init(id:id,name:"Host vehicle",signal:-45,model:nil,version:nil,serialHint:nil)
        HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(Remembered(id:id,name:"Host vehicle",serial:Data([1,2]),model:nil,version:nil)))
        currentKey=Data(repeating:1,count:32);authParameter=Data(repeating:2,count:16);candidatesKeys=[Data(repeating:3,count:32)]
        return(id,oldEpoch)
    }
    static func runHostCredentialChecks() async {
        let prior=HostCredentialState.shared.getIdentity()
        defer {
            HostCredentialState.shared.setIdentity(prior)
        }
        do {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection(),(id,old)=c.hostCredentialFixture()
            c.phase = .benchmarking
            c.clearLocalCredentials(for:id);c.clearAllLocalCredentials()
            precondition(!c.clearingCredentials && !c.stopRequested && c.epoch == old)
            precondition(HostCredentialState.shared.snapshot().0.isEmpty && HostCredentialState.shared.snapshot().1 == 0)
            c.phase = .ready;c.clearLocalCredentials(for:UUID())
            precondition(!c.clearingCredentials && !c.stopRequested,"stale confirmation cannot delete a different vehicle")
            c.hostAbandon();print("PASS real controller: active acquisition and stale cleanup target rejected")
        }
        do {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection.shared,(id,old)=c.hostCredentialFixture(connected:true),central=c.central!,peer=c.peer!
            c.clearLocalCredentials(for:id);c.clearAllLocalCredentials()
            precondition(c.clearingCredentials && c.claimed && c.epoch != old)
            precondition(c.currentKey == nil && c.authParameter == nil && c.candidatesKeys.isEmpty)
            precondition(HostCredentialState.shared.snapshot().0.isEmpty && c.saved?.id == id,"OS disconnect must precede deletion")
            peer.state = .disconnected;c.centralManager(central,didDisconnectPeripheral:peer,error:nil)
            precondition(!c.clearingCredentials && !c.claimed && c.credentialsCleared && c.saved == nil)
            precondition(c.peer == nil && c.central == nil && c.selected == nil && c.target == nil)
            precondition(HostCredentialState.shared.snapshot().0 == [id] && HostCredentialState.shared.snapshot().1 == 0)
            precondition(c.phase == .finished && c.handshake == .none && c.exportURL == nil)
            print("PASS real controller: selected credential deleted only after real disconnect event; duplicate request ignored")
        }
        do {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection(),(id,_)=c.hostCredentialFixture(),other=UUID()
            HostCredentialState.shared.setIdentity(try! JSONEncoder().encode(Remembered(id:other,name:"Other vehicle",serial:Data([3,4]),model:nil,version:nil)))
            c.clearLocalCredentials(for:id)
            precondition(c.credentialsCleared && c.saved?.id == other)
            precondition(HostCredentialState.shared.snapshot().0 == [id] && HostCredentialState.shared.snapshot().1 == 0)
            print("PASS real controller: selected cleanup preserves a different remembered vehicle")
        }
        do {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection(),_=c.hostCredentialFixture()
            c.clearAllLocalCredentials()
            precondition(c.credentialsCleared && c.saved == nil && !c.claimed && c.handshake == .none)
            precondition(HostCredentialState.shared.snapshot().0.isEmpty && HostCredentialState.shared.snapshot().1 == 1)
            print("PASS real controller: explicit all-vehicle cleanup uses only the local all-credential operation")
        }
        do {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection(),(id,_)=c.hostCredentialFixture()
            HostEvidenceState.shared.failOnce("keyDelete");c.clearLocalCredentials(for:id)
            precondition(!c.credentialsCleared && !c.clearingCredentials && c.phase == .failed && c.saved?.id == id)
            precondition(c.credentialTarget?.id == id && c.canManageCredentials && HostCredentialState.shared.snapshot().0.isEmpty)
            c.clearLocalCredentials(for:id)
            precondition(c.credentialsCleared && c.saved == nil && HostCredentialState.shared.snapshot().0 == [id])
            print("PASS real controller: keychain deletion failure preserves memory and exact target for retry")
        }
        do {
            HostCredentialState.shared.reset()
            let c=SpeedVehicleConnection(),(id,_)=c.hostCredentialFixture(withEvidence:true),reportID=c.evidence!.id
            HostEvidenceState.shared.failOnce("store");c.clearLocalCredentials(for:id)
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(c.clearingCredentials && c.phase == .failed && c.needsExportRetry && c.saved?.id == id)
            precondition(HostCredentialState.shared.snapshot().0.isEmpty && !c.claimed)
            c.saveEvidence()
            for _ in 0..<100 where c.saving { try? await Task.sleep(nanoseconds:5_000_000) }
            precondition(c.credentialsCleared && !c.clearingCredentials && c.phase == .finished && c.exportURL != nil)
            precondition(c.finishedReport?.id == reportID && HostEvidenceState.shared.stored(reportID))
            precondition(HostCredentialState.shared.snapshot().0 == [id] && c.saved == nil)
            print("PASS real controller: save failure defers cleanup; export retry preserves immutable record then deletes key")
        }
    }
}
'''

def stripped(path):
    return "import Foundation\n" + "\n".join(line for line in path.read_text().splitlines() if not line.startswith("import ")) + "\n"

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--swiftc",default="swiftc")
    parser.add_argument("--strict",action="store_true")
    parser.add_argument("--repetitions",type=int,choices=range(1,6),default=1,help="Independent host processes after compiling once")
    parser.add_argument("--run",action="store_true",help="Execute real controller callback/save branches against explicit substitutes")
    args=parser.parse_args()
    print("TYPE SIGNATURE SUBSTITUTES ONLY. Not an Apple SDK / iOS build or real-device test. Framework, crypto and disk/ZIP APIs are substitutes.",flush=True)
    with tempfile.TemporaryDirectory(prefix="trace-b88-host-types-") as temp:
        folder=Path(temp)
        protocol=(ROOT/"App/SpeedVehicleProtocol.swift").read_text()
        frame=protocol[protocol.index("private func CWL"):protocol.index("// Original: NinebotWakeV2Crypto.swift")]
        advertisement=protocol[protocol.index("public enum AdvertisementError"):protocol.index("// Original: NinebotWakePairingRecovery.swift")]
        ride=(ROOT/"Core/GuidedKeys.swift").read_text().split("struct B82RideEvidence:",1)[1]
        stream=(ROOT/"Core/SpeedStreamArchive.swift").read_text()
        stream=stream[stream.index("struct SpeedStreamMetrics:"):stream.index("/// Single file-writer queue")]
        credential=protocol[protocol.index("struct NinebotWakePairingRecovery {"):protocol.index("// Original: NinebotWakeVehicleKeyStore.swift")]
        (folder/"FrameworkSignatures.swift").write_text(STUBS+frame+advertisement+credential+"struct B82RideEvidence:"+ride+stream)
        files=[folder/"FrameworkSignatures.swift"]
        for name in ["Core/SpeedBLEEvidenceV2.swift","Core/SpeedBenchmarkEvidence.swift","Core/SpeedSensorEvidenceV2.swift","Core/SpeedCSCReference.swift","Core/SpeedAlignmentReport.swift","App/SpeedVehicleConnection.swift","App/SpeedBLETransport.swift","App/SpeedSensorCollector.swift","App/SpeedReferenceCollector.swift"]:
            target=folder/Path(name).name
            source=stripped(ROOT/name)
            if args.run and name=="App/SpeedVehicleConnection.swift": source+=HOST_CONTROLLER_CHECKS
            if args.run and name=="App/SpeedBLETransport.swift": source+='\nextension SpeedBLETransport { func hostReady(_ item:CBPeripheral,ticket:UUID) { ready(item,ticket:ticket) } }\n'
            target.write_text(source); files.append(target)
        # Include the second actual CoreLocation delegate; do not replace the
        # delegate protocol with an empty marker, which hid SDK isolation issues.
        legacy=(ROOT/"App/UnifiedCaptureEngine.swift").read_text()
        target=folder/"LegacyRideProbe.swift"
        target.write_text("import Foundation\n"+legacy[legacy.index("@MainActor final class B82RideProbe:"):])
        files.append(target)
        command=[args.swiftc,"-swift-version","5"]
        if args.run:
            main_file=folder/"HostChecksMain.swift"
            main_file.write_text('import Foundation\n@main struct HostChecksMain { @MainActor static func main() async { SpeedVehicleConnection.runHostCallbackChecks(); await SpeedVehicleConnection.runHostSaveChecks(); await SpeedVehicleConnection.runHostCredentialChecks(); await SpeedVehicleConnection.runHostPairingChecks(); await SpeedVehicleConnection.runHostB91Checks(); await SpeedVehicleConnection.runHostB92Checks(); await SpeedVehicleConnection.runHostB94Checks(); await SpeedVehicleConnection.runHostB95Checks(); await SpeedVehicleConnection.runHostB98Checks(); await SpeedVehicleConnection.runHostB99Checks(); await SpeedVehicleConnection.runHostB101Checks(); await SpeedVehicleConnection.runHostB102Checks(); await SpeedVehicleConnection.runHostFullEntryChecks(); await SpeedVehicleConnection.runNewAuditChecks(); await SpeedVehicleConnection.runB103IdentityChecks(); await SpeedVehicleConnection.runB104AuditChecks(); print("B104 controller adapter scenarios passed; no real Apple framework/radio/crypto/ZIP run") } }\n')
            files.append(main_file);command += ["-parse-as-library","-o",str(folder/"adapter-checks")]
        else: command += ["-typecheck"]
        if args.strict: command += ["-strict-concurrency=complete","-warn-concurrency"]
        result=subprocess.run(command+[str(file) for file in files],text=True)
        if result.returncode == 0 and args.run:
            for index in range(args.repetitions):
                print(f"Controller host round {index+1}/{args.repetitions}", flush=True)
                run = subprocess.run([str(folder/"adapter-checks")],timeout=60)
                if run.returncode:
                    return run.returncode
            return 0
        return result.returncode

if __name__=="__main__": raise SystemExit(main())
