import Foundation
import CoreBluetooth
import Combine

/// Optional CSC hardware is selected once; the normal wizard never waits for it.
@MainActor final class SpeedReferenceCollector: ObservableObject {
    static let shared = SpeedReferenceCollector()
    struct Candidate: Identifiable { let id: UUID; let name: String; let rssi: Int }
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var status = "未配置外部轮速传感器（可选）"
    @Published private(set) var selectedName: String
    @Published private(set) var isScanning = false
    @Published var circumferenceText: String
    @Published private(set) var speedKPH: Double?
    private var ticket = UUID()
    private var captureActive = false
    private var recorder: SpeedStreamRecorder?
    private var counters = SpeedCSCStatus()
    private var decoder = SpeedCSCDecoder()
    private var freshnessTimer: Timer?
    private var lastAcceptedUptime: Double?
    private var referenceLinkReady = false
    private lazy var transport = SpeedCSCTransport { [weak self] token, event in
        Task { @MainActor in self?.receive(token, event) }
    }
    private let idKey = "trace.speed.csc.peripheral"
    private let nameKey = "trace.speed.csc.name"
    private let wheelKey = "trace.speed.csc.circumferenceMM"
    init() {
        selectedName = UserDefaults.standard.string(forKey: "trace.speed.csc.name") ?? ""
        let n = UserDefaults.standard.double(forKey: "trace.speed.csc.circumferenceMM")
        circumferenceText = n > 0 ? String(format: "%.1f", n) : ""
    }
    var configured: Bool { UserDefaults.standard.string(forKey: idKey).flatMap(UUID.init(uuidString:)) != nil }
    var summary: SpeedCSCStatus { counters }
    private var circumference: Double? {
        let n = UserDefaults.standard.double(forKey: wheelKey)
        return (100...5000).contains(n) ? n : nil
    }
    func saveCircumference() {
        guard !captureActive else { return }
        guard let n = Double(circumferenceText.replacingOccurrences(of: ",", with: ".")), n.isFinite, (100...5000).contains(n) else {
            UserDefaults.standard.removeObject(forKey: wheelKey)
            status = "填写实测轮周长 100–5000 mm；未设置时只保存轮转原始值。"; return
        }
        UserDefaults.standard.set(n, forKey: wheelKey); status = "轮周长已保存；外部传感器会随下一轮自动采集。"
    }
    func attachRecorder(_ recorder: SpeedStreamRecorder?) {
        stop(); self.recorder = recorder; counters = .init(); counters.configured = configured; counters.circumferenceMM = circumference
    }
    func scan() {
        guard !captureActive else { return }
        ticket = UUID(); candidates = []; isScanning = true; status = "搜索标准 CSC 轮速传感器…"
        transport.begin(ticket: ticket, target: nil)
    }
    func select(_ candidate: Candidate) {
        guard !captureActive else { return }
        UserDefaults.standard.set(candidate.id.uuidString, forKey: idKey)
        UserDefaults.standard.set(candidate.name, forKey: nameKey)
        selectedName = candidate.name; isScanning = false; ticket = UUID(); transport.stop()
        status = "已选择 \(candidate.name)，下一轮自动连接。"
    }
    func forget() {
        guard !captureActive else { return }
        stop(); UserDefaults.standard.removeObject(forKey: idKey); UserDefaults.standard.removeObject(forKey: nameKey)
        selectedName = ""; status = "未配置外部轮速传感器（可选）"
    }
    func start() {
        guard !captureActive else { return }
        guard let id = UserDefaults.standard.string(forKey: idKey).flatMap(UUID.init(uuidString:)) else {
            counters.state = "notConfiguredOptional"; return
        }
        captureActive = true; decoder.reset(); ticket = UUID(); isScanning = false; speedKPH = nil
        lastAcceptedUptime = nil; referenceLinkReady = false
        counters.configured = true; counters.circumferenceMM = circumference; counters.state = "connecting"
        status = "自动连接外部轮速参考…"; transport.begin(ticket: ticket, target: id)
        let current = ticket
        freshnessTimer?.invalidate()
        freshnessTimer = Timer.scheduledTimer(withTimeInterval: 1,repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self,self.captureActive,self.ticket == current else { return }
                if let last = self.lastAcceptedUptime,ProcessInfo.processInfo.systemUptime-last > 3 { self.speedKPH = nil }
            }
        }
    }
    func stop() {
        captureActive = false; isScanning = false; ticket = UUID(); transport.stop(); speedKPH = nil
        freshnessTimer?.invalidate(); freshnessTimer = nil; lastAcceptedUptime = nil; referenceLinkReady = false
        if counters.state == "receiving" { counters.state = "stopped" }
    }
    private func receive(_ token: UUID, _ event: SpeedCSCTransport.Event) {
        guard token == ticket else { return }
        switch event {
        case let .found(id,name,rssi):
            guard isScanning else { return }
            candidates.removeAll { $0.id == id }; candidates.append(.init(id: id, name: name, rssi: rssi))
        case let .state(state):
            speedKPH = nil; lastAcceptedUptime = nil
            referenceLinkReady = state == "subscribed"
            if state == "scanEnded" { isScanning = false; status = candidates.isEmpty ? "未找到外部传感器；不影响车辆与手机采集。" : "选择你的传感器。" }
            else { counters.state = state; status = stateMessage(state) }
        case let .packet(data,uptime,epoch):
            guard captureActive else { return }
            let value = decoder.ingest(Array(data), uptime: uptime, epoch: epoch, circumferenceMM: circumference)
            counters.notifications += 1
            if value.status == "accepted" {
                counters.speedSamples += 1; lastAcceptedUptime = uptime
                speedKPH = referenceLinkReady && ProcessInfo.processInfo.systemUptime-uptime <= 3 ? value.speedKPH : nil
            } else {
                // No wheel event means unknown current speed, never a held
                // positive value and never an invented zero while stationary.
                speedKPH = nil; lastAcceptedUptime = nil
                if !["baseline","eventAgeBaseline","noNewWheelEvent","circumferenceRequired","noWheelData"].contains(value.status) { counters.rejected += 1 }
            }
            if recorder?.append("ExternalReferenceCSC", value) == true { counters.recorded += 1 }
            counters.state = referenceLinkReady ? "receiving" : "retainedAfterLinkLoss"
            status = "外部轮速已收到 \(counters.notifications) 条 · 有效速度 \(counters.speedSamples) 条" + (referenceLinkReady ? "" : " · 当前未连接")
        case let .observationError(domain,code,uptime):
            guard captureActive else { return }
            counters.notifications += 1; counters.rejected += 1; speedKPH = nil; lastAcceptedUptime = nil
            _ = recorder?.append("SensorEvents",SpeedSensorIssue(sensor: "ExternalReferenceCSC",kind: "notificationReadError",
                receivedUptime: uptime,errorDomain: domain,errorCode: code))
            status = "外部轮速本次读取失败，错误已记录；其他采集继续。"
        }
    }
    private func stateMessage(_ state: String) -> String {
        switch state {
        case "subscribed": return "外部轮速已就绪，等待新的轮转数据。"
        case "bluetoothUnavailable": return "系统蓝牙暂不可用，手机采集继续。"
        case "connectionFailed", "unavailable": return "暂未连到外部轮速传感器，车辆与手机采集继续。"
        case "disconnected": return "外部轮速已断开，已收到的数据会保留。"
        case "subscriptionTimeout": return "外部传感器未确认发送数据，主流程继续。"
        case "serviceUnavailable", "notificationUnavailable": return "该设备未提供可用的标准轮速数据，主流程继续。"
        case "subscribeFailed": return "未能开始外部轮速采集，主流程继续。"
        default: return "外部参考暂不可用，车辆与手机采集继续。"
        }
    }
}

// Optional ~1 Hz CSC IO still uses a private queue; timestamps are taken before
// MainActor/UI handoff and no CSC control-point write is ever issued.
private final class SpeedCSCTransport: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    enum Event: Sendable { case found(UUID,String,Int), state(String), packet(Data,Double,Double), observationError(String,Int,Double) }
    private let queue = DispatchQueue(label: "NineBotTrace.speed.csc")
    private let sink: @Sendable (UUID, Event) -> Void
    private var central: CBCentralManager?
    private var peer: CBPeripheral?
    private var token = UUID()
    private var target: UUID?
    private var running = false
    private var subscribed = false
    private var callbacks: SpeedCSCPeripheralCallbacks?
    private let service = CBUUID(string: "1816"), characteristic = CBUUID(string: "2A5B")
    init(sink: @escaping @Sendable (UUID, Event) -> Void) { self.sink = sink; super.init() }
    func begin(ticket: UUID, target: UUID?) {
        queue.async { [self] in
            stopOnQueue(); token = ticket; self.target = target; running = true
            // A cancelled old central cannot deliver a disconnect into a new
            // attempt. Peripheral callbacks also carry their immutable ticket.
            central = CBCentralManager(delegate: self, queue: queue)
        }
    }
    func stop() { queue.async { [self] in stopOnQueue() } }
    private func stopOnQueue() {
        running = false; subscribed = false; central?.stopScan(); central?.delegate = nil
        if let peer { peer.delegate = nil; central?.cancelPeripheralConnection(peer) }
        peer = nil; callbacks = nil; central = nil
    }
    private func startOnQueue() {
        guard running, let central, central.state == .poweredOn else { return }
        if let target, let found = central.retrievePeripherals(withIdentifiers: [target]).first {
            peer = found; callbacks = SpeedCSCPeripheralCallbacks(owner: self,ticket: token); found.delegate = callbacks; central.connect(found)
        } else { central.scanForPeripherals(withServices: [service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]) }
        let ticket = token
        queue.asyncAfter(deadline: .now()+12) { [self] in
            guard running, token == ticket else { return }
            self.central?.stopScan()
            if target == nil { sink(token,.state("scanEnded")) }
            else if !subscribed { sink(token,.state(peer?.state == .connected ? "subscriptionTimeout" : "unavailable")); stopOnQueue() }
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard running,central === self.central else { return }
        if central.state == .poweredOn { startOnQueue() }
        else { sink(token,.state("bluetoothUnavailable")) }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard running,central === self.central else { return }
        if let target {
            guard peripheral.identifier == target else { return }
            central.stopScan(); peer = peripheral; callbacks = SpeedCSCPeripheralCallbacks(owner: self,ticket: token); peripheral.delegate = callbacks; central.connect(peripheral)
        } else { sink(token,.found(peripheral.identifier, peripheral.name ?? "CSC 轮速传感器",RSSI.intValue)) }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard running,central === self.central,peripheral === peer else { central.cancelPeripheralConnection(peripheral); return }
        peripheral.discoverServices([service])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard running,central === self.central,peripheral === peer else { return }; sink(token,.state("connectionFailed")); stopOnQueue()
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard running,central === self.central,peripheral === peer else { return }; sink(token,.state("disconnected")); stopOnQueue()
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard running, peripheral === peer else { return }
        guard error == nil, let s = peripheral.services?.first(where: { $0.uuid == service }) else { sink(token,.state("serviceUnavailable")); stopOnQueue(); return }
        peripheral.discoverCharacteristics([characteristic], for: s)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard running, peripheral === peer else { return }
        guard error == nil, let c = service.characteristics?.first(where: { $0.uuid == characteristic }), c.properties.contains(.notify) else {
            sink(token,.state("notificationUnavailable")); stopOnQueue(); return
        }
        peripheral.setNotifyValue(true, for: c)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard running, peripheral === peer, characteristic.uuid == self.characteristic else { return }
        subscribed = error == nil && characteristic.isNotifying
        sink(token,.state(subscribed ? "subscribed" : "subscribeFailed"))
        if !subscribed { stopOnQueue() }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let now = ProcessInfo.processInfo.systemUptime, wall = Date().timeIntervalSince1970
        guard running,subscribed,peripheral === peer,characteristic.uuid == self.characteristic else { return }
        guard error == nil, let bytes = characteristic.value else {
            let issue = error as NSError?
            sink(token,.observationError(issue.map { String($0.domain.prefix(128)) } ?? "CoreBluetooth.EmptyValue",issue?.code ?? 0,now)); return
        }
        sink(token,.packet(bytes,now,wall))
    }
    func accepts(_ ticket: UUID,_ peripheral: CBPeripheral) -> Bool { running && token == ticket && peripheral === peer }
}

private final class SpeedCSCPeripheralCallbacks: NSObject, CBPeripheralDelegate {
    private weak var owner: SpeedCSCTransport?
    private let ticket: UUID
    init(owner: SpeedCSCTransport,ticket: UUID) { self.owner = owner; self.ticket = ticket; super.init() }
    private func deliver(_ peripheral: CBPeripheral,_ body: (SpeedCSCTransport) -> Void) {
        guard let owner,owner.accepts(ticket,peripheral) else { return }; body(owner)
    }
    func peripheral(_ peripheral: CBPeripheral,didDiscoverServices error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral,didDiscoverServices: error) }
    }
    func peripheral(_ peripheral: CBPeripheral,didDiscoverCharacteristicsFor service: CBService,error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral,didDiscoverCharacteristicsFor: service,error: error) }
    }
    func peripheral(_ peripheral: CBPeripheral,didUpdateNotificationStateFor characteristic: CBCharacteristic,error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral,didUpdateNotificationStateFor: characteristic,error: error) }
    }
    func peripheral(_ peripheral: CBPeripheral,didUpdateValueFor characteristic: CBCharacteristic,error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral,didUpdateValueFor: characteristic,error: error) }
    }
}
