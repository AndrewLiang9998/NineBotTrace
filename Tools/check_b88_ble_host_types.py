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
class CBUUID: NSObject { init(string: String) { super.init() } }
struct CBCharacteristicProperties: OptionSet {
    var rawValue: UInt
    static let writeWithoutResponse = Self(rawValue:1), write = Self(rawValue:2), notify = Self(rawValue:4), indicate = Self(rawValue:8)
}
protocol CBCentralManagerDelegate: AnyObject {}
protocol CBPeripheralDelegate: AnyObject {}
class CBCentralManager: NSObject {
    weak var delegate: CBCentralManagerDelegate?
    var state: CBManagerState = .poweredOn
    init(delegate: CBCentralManagerDelegate?, queue: DispatchQueue?) { self.delegate=delegate; super.init() }
    func scanForPeripherals(withServices: [CBUUID]?,options:[String:Any]?) {}
    func stopScan() {}
    func connect(_ peer:CBPeripheral,options:[String:Any]? = nil) {}
    func cancelPeripheralConnection(_ peer:CBPeripheral) {}
    func retrievePeripherals(withIdentifiers:[UUID])->[CBPeripheral] { [] }
}
class CBPeripheral: NSObject {
    let identifier=UUID(); var name:String?; var state:CBPeripheralState = .connected
    weak var delegate:CBPeripheralDelegate?; var services:[CBService]?; var canSendWriteWithoutResponse=true
    func discoverServices(_ services:[CBUUID]?) {}
    func discoverCharacteristics(_ ids:[CBUUID]?,for service:CBService) {}
    func setNotifyValue(_ enabled:Bool,for characteristic:CBCharacteristic) {}
    func writeValue(_ data:Data,for characteristic:CBCharacteristic,type:CBCharacteristicWriteType) {}
    func maximumWriteValueLength(for type:CBCharacteristicWriteType)->Int { 20 }
    func readRSSI() {}
}
class CBService: NSObject { var uuid=CBUUID(string:""); var characteristics:[CBCharacteristic]? }
class CBCharacteristic: NSObject { var uuid=CBUUID(string:""); var properties:CBCharacteristicProperties=[]; var isNotifying=false; var value:Data? }
let CBCentralManagerScanOptionAllowDuplicatesKey="duplicates"
let CBAdvertisementDataManufacturerDataKey="manufacturer"
let CBAdvertisementDataLocalNameKey="name"
let CBAdvertisementDataIsConnectable="connectable"
struct UIBackgroundTaskIdentifier: Equatable { static let invalid=Self() }
@MainActor class UIApplication {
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
@MainActor enum BluetoothSurveyController { static var radioInUse:Bool { false } }
@MainActor enum TraceUXFeedback { static func issue() {} ; static func step() {} ; static func saved() {} }
enum StudioStorage { static var applicationSupport:URL { FileManager.default.temporaryDirectory } }
struct NinebotVehicleKeyStore {
    struct Record { var authenticationCandidates:[Data]=[] }
    func load(for id:UUID)throws->Record { .init() }
    func prepareCandidate(for id:UUID,forceNew:Bool)throws->Data { Data(repeating:0,count:32) }
    func acknowledgeWrite(_ key:Data,for id:UUID)throws {}
    func confirmAuthentication(_ key:Data,for id:UUID)throws {}
}
class V2Crypto {
    func setKey(_ key:Data?,_ auth:Data?)throws {}
    func setAuthParam(_ auth:Data)throws {}
    func startSerial() {}
    func encrypt(_ data:Data)throws->Data { data }
    func decrypt(_ data:Data)throws->Data { data }
}
protocol CLLocationManagerDelegate: AnyObject {}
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
final class SpeedStreamRecorder: @unchecked Sendable {
    private let id:UUID
    init(root:URL,sessionID:UUID)throws { try HostEvidenceState.shared.trip("streamInit");id=sessionID }
    @discardableResult func append<T:Encodable & Sendable>(_ stream:String,_ value:T)->Bool { true }
    func finish()throws->SpeedStreamManifest { .init(sessionID:id,entries:[],metrics:metrics(),recovered:false,complete:false) }
    func metrics()->SpeedStreamMetrics { var m=SpeedStreamMetrics(); if HostEvidenceState.shared.streamHasFault() { m.errors=1;m.lastError="host_injected_write_failure" };return m }
}
enum SpeedStreamArchive {
    static let names:Set<String>=[]
    static func exists(sessionID:UUID,root:URL)->Bool { false }
    static func hasUncommitted(root:URL)->Bool { false }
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
'''

HOST_CONTROLLER_CHECKS = r'''
// Injected only into the temporary host fixture, never into the app target.
@MainActor extension SpeedVehicleConnection {
    private func hostFixture(register:UInt8 = 0x26) -> (UUID,Double) {
        let now=Self.now,base=now-0.2,link=UUID()
        claimed=true;connectionOnly=false;stopRequested=false;handshake = .verified;phase = .benchmarking
        epoch=link;runToken=UUID();peer=CBPeripheral();writeWithResponse=true;wire=Data([1]);wireOffset=0
        evidence=SpeedBenchmarkEvidence(id:runToken,createdEpoch:1000,startUptime:base-0.1)
        evidence?.captureBuild="0.9.60-B88";evidence?.authVerified=true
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
}
'''

def stripped(path):
    return "import Foundation\n" + "\n".join(line for line in path.read_text().splitlines() if not line.startswith("import ")) + "\n"

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--swiftc",default="swiftc")
    parser.add_argument("--strict",action="store_true")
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
        (folder/"FrameworkSignatures.swift").write_text(STUBS+frame+advertisement+"struct B82RideEvidence:"+ride+stream)
        files=[folder/"FrameworkSignatures.swift"]
        for name in ["Core/SpeedBLEEvidenceV2.swift","Core/SpeedBenchmarkEvidence.swift","Core/SpeedSensorEvidenceV2.swift","Core/SpeedCSCReference.swift","Core/SpeedAlignmentReport.swift","App/SpeedVehicleConnection.swift","App/SpeedBLETransport.swift","App/SpeedSensorCollector.swift","App/SpeedReferenceCollector.swift"]:
            target=folder/Path(name).name
            source=stripped(ROOT/name)
            if args.run and name=="App/SpeedVehicleConnection.swift": source+=HOST_CONTROLLER_CHECKS
            target.write_text(source); files.append(target)
        command=[args.swiftc,"-swift-version","5"]
        if args.run:
            main_file=folder/"HostChecksMain.swift"
            main_file.write_text('import Foundation\n@main struct HostChecksMain { @MainActor static func main() async { SpeedVehicleConnection.runHostCallbackChecks(); await SpeedVehicleConnection.runHostSaveChecks(); print("13 controller adapter scenarios passed; no real Apple framework/radio/crypto/ZIP run") } }\n')
            files.append(main_file);command += ["-parse-as-library","-o",str(folder/"adapter-checks")]
        else: command += ["-typecheck"]
        if args.strict: command += ["-strict-concurrency=complete","-warn-concurrency"]
        result=subprocess.run(command+[str(file) for file in files],text=True)
        if result.returncode==0 and args.run: return subprocess.run([str(folder/"adapter-checks")],timeout=30).returncode
        return result.returncode

if __name__=="__main__": raise SystemExit(main())
