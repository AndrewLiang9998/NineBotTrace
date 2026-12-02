import Foundation
import CoreBluetooth

struct SpeedBLEDecodedPacket: Sendable {
    let frame: VehicleBLEFrame
    let received: Double
    let first: Double
    let decoded: Double
    let wireSerial: UInt16
}

struct SpeedBLEWriteEvent: Sendable {
    enum Kind: Sendable { case chunk, completed, failed }
    let kind: Kind
    let uptime: Double
    let first: Bool
    let last: Bool
    let acknowledged: Bool
}

// All cipher, reassembly, characteristic writes and CoreBluetooth callbacks live
// on this serial queue. The UI receives bounded immutable events; queue latency
// remains separately measurable from Bluetooth callback timing.
final class SpeedBLETransport: NSObject, @unchecked Sendable {
    let queue = DispatchQueue(label: "NineBotTrace.speed.ble.transport", qos: .userInitiated)
    private var crypto = V2Crypto()
    private var assembler = SpeedWireAssembler()
    private var ticket = UUID()
    private weak var peer: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var wire: Data?
    private var wireOffset = 0
    private var waiting = false
    private var withResponse = false
    private var conservative = false
    private var requestID: Int?
    private var register: UInt8?
    private var telemetry = false
    private var profile = SpeedVehicleProfile.mmax2
    private var authenticated = false
    private var stopped = true
    private var work: DispatchWorkItem?
    private var callback: SpeedPeripheralCallbacks?
    private var centralCallback: SpeedCentralCallbacks?
    private var recorder: SpeedStreamRecorder?
    private weak var owner: SpeedVehicleConnection?
    private let callbackLock = NSLock()
    private var pendingCallbacks = 0
    private var overflowSent = false
    private var lastRSSI = -Double.infinity
    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    enum Failure: Error { case unavailable, busy, invalidMTU }

    static let restorationID = "com.ninebottrace.speed.central.v1"
    @MainActor func useProfile(_ value:SpeedVehicleProfile) { queue.sync { profile = value } }
    @MainActor func makeCentral(owner: SpeedVehicleConnection) -> CBCentralManager {
        let proxy = SpeedCentralCallbacks(owner: owner, transport: self)
        self.owner = owner; centralCallback = proxy
        return queue.sync { CBCentralManager(delegate:proxy,queue:queue,options:[CBCentralManagerOptionRestoreIdentifierKey:Self.restorationID]) }
    }
    // Framework handles cross the boundary as identity tokens. All mutable CB
    // operations and state/property reads are serialized here, never on the UI.
    @MainActor func withIO<T>(_ operation: () -> T) -> T { queue.sync(execute:operation) }
    @MainActor func managerState(_ central:CBCentralManager?) -> CBManagerState? { queue.sync { central?.state } }
    @MainActor func peripheralState(_ item:CBPeripheral?) -> CBPeripheralState? { queue.sync { item?.state } }
    @MainActor func detach(_ item:CBPeripheral?) { queue.sync { item?.delegate = nil } }
    @MainActor func detach(_ central:CBCentralManager?) { queue.sync { central?.delegate = nil } }
    @MainActor func maximumWriteLength(_ item:CBPeripheral?,withResponse:Bool) -> Int? { queue.sync { item?.maximumWriteValueLength(for:withResponse ? .withResponse : .withoutResponse) } }
    @MainActor func properties(_ item:CBCharacteristic) -> CBCharacteristicProperties { queue.sync { item.properties } }
    @MainActor func notifying(_ item:CBCharacteristic) -> Bool { queue.sync { item.isNotifying } }
    @MainActor func attachRecorder(_ recorder: SpeedStreamRecorder?) { queue.sync { self.recorder = recorder } }
    @MainActor func beginPeer(_ item: CBPeripheral, owner: SpeedVehicleConnection, ticket: UUID) {
        queue.sync {
            resetLocked(); stopped = false; self.ticket = ticket; peer = item; self.owner = owner
            let proxy = SpeedPeripheralCallbacks(owner: owner, transport: self, ticket: ticket)
            callback = proxy; item.delegate = proxy
        }
    }
    @MainActor func configure(tx: CBCharacteristic, rx: CBCharacteristic, withResponse: Bool, conservative: Bool) {
        queue.sync { self.tx = tx; self.rx = rx; self.withResponse = withResponse; self.conservative = conservative }
    }
    // Stop producers before the controller builds/encodes a potentially large
    // report. A queued fragment/RSSI must not run during that main-actor work.
    @MainActor func quiesce() {
        queue.sync {
            stopped = true; authenticated = false; work?.cancel(); work = nil
            wire = nil; wireOffset = 0; waiting = false
        }
    }
    @MainActor func reset() { queue.sync { resetLocked() } }
    private func resetLocked() {
        work?.cancel(); work = nil; wire = nil; wireOffset = 0; waiting = false
        tx = nil; rx = nil; peer = nil; callback = nil; crypto = V2Crypto(); assembler.reset()
        authenticated = false; stopped = true; requestID = nil; register = nil; telemetry = false; lastRSSI = -.infinity; ticket = UUID()
    }
    @MainActor func setKey(_ key: Data?, _ auth: Data?) throws { try queue.sync { try crypto.setKey(key, auth) } }
    @MainActor func setAuthParam(_ value: Data) throws { try queue.sync { try crypto.setAuthParam(value) } }
    @MainActor func startSerial() { queue.sync { crypto.startSerial() } }
    @MainActor func verified() { queue.sync { authenticated = true } }
    @MainActor func encrypt(_ frame: VehicleBLEFrame) throws -> Data { try queue.sync { try crypto.encrypt(frame.encode()) } }
    @MainActor func send(_ data: Data, requestID: Int?, register: UInt8?, telemetry: Bool, handshakeCommand: UInt8? = nil) throws {
        try queue.sync {
            guard !stopped, let peer, peer.state == .connected, tx != nil else { throw Failure.unavailable }
            guard wire == nil else { throw Failure.busy }
            wire = data; wireOffset = 0; waiting = false; self.requestID = requestID; self.register = register
            self.telemetry = telemetry && authenticated
            if !authenticated {
                timing("handshakeQueued",at:Self.now,value:Double(data.count),unit:"byte",detail:"command=\(handshakeCommand.map { String($0) } ?? "unknown");strategy=\(conservative ? "compat20" : "negotiated");withResponse=\(withResponse);payloadOmitted")
            }
            if self.telemetry, let register {
                _ = recorder?.append("VehicleBLEPackets",SpeedBLEPacketEvidence(linkID:ticket,direction:"tx",event:"telemetryRequest",uptime:Self.now,
                    firstReceiptUptime:nil,decodedUptime:nil,requestID:requestID,register:register,command:profile.readCommand,wire:Array(data),
                    plaintext:[0x5a,0xa5,1,profile.phone,profile.board,profile.readCommand,register,profile.readLength],fragments:nil,byteCount:data.count,detail:"readOnly",profileID:profile.id))
            }
            pump()
        }
    }
    @MainActor func readRSSIIfDue() {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.authenticated, let peer = self.peer, peer.state == .connected, Self.now-self.lastRSSI >= 5 else { return }
            self.lastRSSI = Self.now; peer.readRSSI()
        }
    }
    private func pump() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopped, let peer, let tx, let bytes = wire, !waiting, peer.state == .connected else { return }
        let mode: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
        let maximum = VehicleBLEWritePolicy.maximumFragmentLength(negotiatedMaximum: peer.maximumWriteValueLength(for: mode), conservative: conservative)
        guard maximum > 0 else { failWrite(); return }
        if !withResponse && !peer.canSendWriteWithoutResponse {
            timing("backpressure", at: Self.now, detail: "canSendWriteWithoutResponse=false"); return
        }
        let first = wireOffset == 0, end = min(bytes.count,wireOffset+maximum), last = end == bytes.count
        let chunk = bytes.subdata(in: wireOffset..<end), now = Self.now, offset = wireOffset
        wireOffset = end; waiting = withResponse
        if telemetry {
            _ = recorder?.append("VehicleBLEPackets", SpeedBLEPacketEvidence(linkID:ticket,direction:"tx",event:"fragment",uptime:now,
                firstReceiptUptime:nil,decodedUptime:nil,requestID:requestID,register:register,command:profile.readCommand,wire:Array(chunk),plaintext:nil,
                fragments:nil,byteCount:chunk.count,detail:"offset=\(offset);last=\(last)",profileID:profile.id))
        }
        if !authenticated {
            timing("handshakeFragmentSubmitted",at:now,value:Double(chunk.count),unit:"byte",detail:"offset=\(offset);last=\(last);withResponse=\(withResponse);appWriteLimit=\(maximum);notATTFrameEvidence;payloadOmitted")
        }
        let ownedTicket = ticket
        deliver(critical:true) { owner in owner.transportWrite(.init(kind:.chunk,uptime:now,first:first,last:last,acknowledged:false),ticket:ownedTicket) }
        peer.writeValue(chunk,for:tx,type:mode)
        if !withResponse {
            if last { finishWrite(acknowledged:false) }
            else {
                let next = DispatchWorkItem { [weak self] in
                    guard let self, self.ticket == ownedTicket else { return }; self.work = nil; self.pump()
                }
                work = next; queue.asyncAfter(deadline:.now()+(conservative ? VehicleBLEWritePolicy.fragmentDelay : 0),execute:next)
            }
        }
    }
    private func finishWrite(acknowledged: Bool) {
        let ownedTicket = ticket, now = Self.now
        timing(acknowledged ? "writeAcknowledged" : "writeSubmitted",at:now,detail:acknowledged ? "coreBluetoothWithResponseCallback" : "appSubmissionOnly;noPeerReceipt")
        wire = nil; wireOffset = 0; waiting = false
        deliver(critical:true) { owner in owner.transportWrite(.init(kind:.completed,uptime:now,first:false,last:true,acknowledged:acknowledged),ticket:ownedTicket) }
    }
    private func failWrite() {
        let ownedTicket = ticket, now = Self.now
        wire = nil; wireOffset = 0; waiting = false
        deliver(critical:true) { owner in owner.transportWrite(.init(kind:.failed,uptime:now,first:false,last:false,acknowledged:false),ticket:ownedTicket) }
    }
    fileprivate func ready(_ item: CBPeripheral,ticket:UUID) {
        guard ticket == self.ticket,item === peer,work == nil else { return }; timing("backpressureReleased",at:Self.now); pump()
    }
    fileprivate func wrote(_ item:CBPeripheral,characteristic:CBCharacteristic,error:Error?,ticket:UUID) {
        guard ticket == self.ticket,item === peer,characteristic === tx,waiting else { return }
        guard error == nil else { failWrite(); return }
        waiting = false
        if let wire,wireOffset == wire.count { finishWrite(acknowledged:true) } else { pump() }
    }
    fileprivate func received(_ item:CBPeripheral,characteristic:CBCharacteristic,data:Data?,error:Error?,receipt:Double,ticket:UUID) {
        guard !stopped,ticket == self.ticket,item === peer,characteristic === rx else { return }
        guard error == nil,let data else {
            deliver { owner in owner.transportRejected(kind:"notificationError",ticket:ticket) }; return
        }
        if !authenticated { timing("handshakeNotification",at:receipt,value:Double(data.count),unit:"byte",detail:"payloadOmitted") }
        let discardedBefore = assembler.discardedBytes
        for packet in assembler.append(data,received:receipt) {
            do {
                let plain = try crypto.decrypt(Data(packet.bytes)), frame = try VehicleBLEFrame.decode(plain), decoded = Self.now
                // Never export handshake material. For a malformed or unknown
                // response retain metadata only, regardless of authenticated state.
                let safe = SpeedPacketPrivacyPolicy.exposesPayload(authenticated:authenticated,source:frame.src,
                    destination:frame.dst,command:frame.command,register:frame.index,payloadBytes:frame.payload.count,profile:profile)
                if authenticated {
                    _ = recorder?.append("VehicleBLEPackets",SpeedBLEPacketEvidence(linkID:ticket,direction:"rx",event:safe ? "telemetryFrame" : "redactedFrame",
                        uptime:receipt,firstReceiptUptime:packet.firstReceipt,decodedUptime:decoded,requestID:requestID,
                        register:safe ? frame.index : nil,command:safe ? frame.command : nil,wire:safe ? packet.bytes : nil,
                        plaintext:safe ? Array(plain) : nil,fragments:safe ? packet.fragments : nil,byteCount:packet.bytes.count,
                        detail:safe ? "requestIDIsLocalAssociationHintNotEchoedByVehicle" : "unrecognizedOrNonTelemetryPayloadOmitted",profileID:profile.id))
                }
                if !authenticated {
                    timing("handshakeFrame",at:decoded,value:Double(frame.payload.count),unit:"byte",detail:"source=\(frame.src);destination=\(frame.dst);command=\(frame.command);index=\(frame.index);payloadOmitted")
                }
                let lowSerial = UInt16(packet.bytes[packet.bytes.count-2]) << 8 | UInt16(packet.bytes[packet.bytes.count-1])
                let event = SpeedBLEDecodedPacket(frame:frame,received:packet.lastReceipt,first:packet.firstReceipt,decoded:decoded,wireSerial:lowSerial)
                deliver { owner in owner.transportReceived(event,ticket:ticket) }
            } catch {
                timing("integrityOrFormatRejected",at:receipt,detail:"bytes=\(packet.bytes.count);payloadOmitted")
                deliver { owner in owner.transportRejected(kind:"integrityOrFormat",ticket:ticket) }
            }
        }
        let discarded = assembler.discardedBytes-discardedBefore
        if discarded > 0 { timing("framingDiscarded",at:receipt,value:Double(discarded),unit:"byte") }
    }
    fileprivate func rssi(_ item:CBPeripheral,value:Int,error:Error?,receipt:Double,ticket:UUID) {
        guard !stopped,ticket == self.ticket,item === peer,authenticated else { return }
        _ = recorder?.append("RSSI",SpeedBLETimingEvidence(linkID:ticket,requestID:nil,event:error == nil && value != 127 ? "rssi" : "rssiUnavailable",
            uptime:receipt,firstReceiptUptime:nil,queuedUptime:nil,value:error == nil && value != 127 ? Double(value) : nil,unit:"dBm",detail:nil))
    }
    private func timing(_ event:String,at now:Double,value:Double? = nil,unit:String? = nil,detail:String? = nil) {
        _ = recorder?.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:ticket,requestID:requestID,event:event,uptime:now,
            firstReceiptUptime:nil,queuedUptime:nil,value:value,unit:unit,detail:detail))
    }
    fileprivate func deliver(critical: Bool = false, _ action: @escaping @MainActor (SpeedVehicleConnection) -> Void) {
        callbackLock.lock()
        if !critical && pendingCallbacks >= 256 {
            let notify = !overflowSent; overflowSent = true; let overflowTicket = ticket; callbackLock.unlock()
            if notify { DispatchQueue.main.async { [weak self] in
                guard let self,let owner = self.owner else { return }
                MainActor.assumeIsolated { owner.transportOverloaded(ticket:overflowTicket) }
            } }
            return
        }
        pendingCallbacks += 1; callbackLock.unlock()
        let delivery = SpeedMainActorDelivery(action)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.callbackLock.lock(); self.pendingCallbacks -= 1; if self.pendingCallbacks == 0 { self.overflowSent = false }; self.callbackLock.unlock()
            guard let owner = self.owner else { return }
            MainActor.assumeIsolated { delivery.action(owner) }
        }
    }
}

// Handles in this immutable envelope are never mutated by the receiving actor.
// Dynamic CB state is read through withIO; stable UUID/identity is safe to compare.
// This is a scoped bridge for legacy Objective-C handles, not a Sendable claim on
// the framework classes or mutable application objects.
private final class SpeedBluetoothTransfer<Value>: @unchecked Sendable {
    let value:Value
    init(_ value:Value) { self.value=value }
}

private final class SpeedCentralCallbacks: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    weak var owner: SpeedVehicleConnection?
    weak var transport: SpeedBLETransport?
    init(owner:SpeedVehicleConnection,transport:SpeedBLETransport) { self.owner=owner;self.transport=transport }
    func centralManager(_ central:CBCentralManager,willRestoreState dict:[String:Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        // OS transports can survive process death. Discard their previous crypto
        // state and establish a fresh local session when the owner is active.
        central.stopScan()
        for item in restored { central.cancelPeripheralConnection(item) }
        let e = SpeedBluetoothTransfer((central,restored.count))
        transport?.deliver(critical:true) { $0.restoredSpeedCentral(e.value.0, released:e.value.1) }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        let e=SpeedBluetoothTransfer((central,central.state))
        transport?.deliver(critical:true) { $0.transportStateChanged(e.value.0,state:e.value.1) }
    }
    func centralManager(_ central:CBCentralManager,didDiscover item:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber) {
        // Only immutable values used by discovery cross the boundary.
        let e=SpeedBluetoothTransfer((central,item))
        let manufacturer=advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let name=advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let connectable=(advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let signal=RSSI.intValue
        transport?.deliver { $0.transportDiscovered(e.value.0,item:e.value.1,manufacturer:manufacturer,name:name,connectable:connectable,signal:signal) }
    }
    func centralManager(_ central:CBCentralManager,didConnect item:CBPeripheral) {
        let e=SpeedBluetoothTransfer((central,item));transport?.deliver(critical:true) { $0.centralManager(e.value.0,didConnect:e.value.1) }
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect item:CBPeripheral,error:Error?) {
        let e=SpeedBluetoothTransfer((central,item,error));transport?.deliver(critical:true) { $0.centralManager(e.value.0,didFailToConnect:e.value.1,error:e.value.2) }
    }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral item:CBPeripheral,error:Error?) {
        let e=SpeedBluetoothTransfer((central,item,error));transport?.deliver(critical:true) { $0.centralManager(e.value.0,didDisconnectPeripheral:e.value.1,error:e.value.2) }
    }
}

private final class SpeedPeripheralCallbacks: NSObject, CBPeripheralDelegate, @unchecked Sendable {
    weak var owner: SpeedVehicleConnection?
    weak var transport: SpeedBLETransport?
    let ticket:UUID
    init(owner:SpeedVehicleConnection,transport:SpeedBLETransport,ticket:UUID) { self.owner=owner;self.transport=transport;self.ticket=ticket }
    private func forward(_ item:CBPeripheral,_ action:@escaping @MainActor (SpeedVehicleConnection)->Void) {
        let ticket=self.ticket,handle=SpeedBluetoothTransfer(item),delivery=SpeedMainActorDelivery(action)
        transport?.deliver(critical:true) { owner in guard owner.acceptsPeripheral(handle.value,ticket:ticket) else { return }; delivery.action(owner) }
    }
    func peripheral(_ item:CBPeripheral,didDiscoverServices error:Error?) {
        let e=SpeedBluetoothTransfer((item,error));forward(item) { $0.peripheral(e.value.0,didDiscoverServices:e.value.1) }
    }
    func peripheral(_ item:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {
        let e=SpeedBluetoothTransfer((item,service,error));forward(item) { $0.peripheral(e.value.0,didDiscoverCharacteristicsFor:e.value.1,error:e.value.2) }
    }
    func peripheral(_ item:CBPeripheral,didUpdateNotificationStateFor characteristic:CBCharacteristic,error:Error?) {
        let e=SpeedBluetoothTransfer((item,characteristic,error));forward(item) { $0.peripheral(e.value.0,didUpdateNotificationStateFor:e.value.1,error:e.value.2) }
    }
    func peripheral(_ item:CBPeripheral,didUpdateValueFor characteristic:CBCharacteristic,error:Error?) {
        let now=ProcessInfo.processInfo.systemUptime,data=characteristic.value
        transport?.received(item,characteristic:characteristic,data:data,error:error,receipt:now,ticket:ticket)
    }
    func peripheralIsReady(toSendWriteWithoutResponse item:CBPeripheral) { transport?.ready(item,ticket:ticket) }
    func peripheral(_ item:CBPeripheral,didWriteValueFor characteristic:CBCharacteristic,error:Error?) { transport?.wrote(item,characteristic:characteristic,error:error,ticket:ticket) }
    func peripheral(_ item:CBPeripheral,didModifyServices invalidatedServices:[CBService]) {
        let e=SpeedBluetoothTransfer((item,invalidatedServices));forward(item) { $0.peripheral(e.value.0,didModifyServices:e.value.1) }
    }
    func peripheral(_ item:CBPeripheral,didReadRSSI RSSI:NSNumber,error:Error?) { transport?.rssi(item,value:RSSI.intValue,error:error,receipt:ProcessInfo.processInfo.systemUptime,ticket:ticket) }
}

// The immutable closure is handed off once and invoked only on MainActor.
// It bridges legacy Objective-C references; no callback executes on two queues.
private final class SpeedMainActorDelivery: @unchecked Sendable {
    let action: @MainActor (SpeedVehicleConnection) -> Void
    init(_ action: @escaping @MainActor (SpeedVehicleConnection) -> Void) { self.action = action }
}
