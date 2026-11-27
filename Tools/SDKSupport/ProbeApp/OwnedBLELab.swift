#if os(iOS)
import Foundation
import SwiftUI
import CoreBluetooth

/// Separate test-only controller. No vehicle service UUIDs, writes, root APIs or cross-app data.
final class OwnedBLELabController: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate {
    enum Role { case sender, receiver }
    struct Candidate: Identifiable { let id: UUID; let alias: String }
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var active = false
    @Published private(set) var used = false
    @Published private(set) var status = "请选择自有测试设备角色"
    @Published private(set) var count = 0
    @Published private(set) var report: URL?
    @Published private(set) var captureQuality: String?
    private let serviceID = CBUUID(string: OwnedBLELabCapture.serviceUUID)
    private let charID = CBUUID(string: OwnedBLELabCapture.notifyUUID)
    private var central: CBCentralManager?
    private var transmitter: CBPeripheralManager?
    private var characteristic: CBMutableCharacteristic?
    private var receiver: CBCentral?
    private var devices: [UUID: CBPeripheral] = [:]
    private var target: CBPeripheral?
    private var capture = OwnedBLELabCapture()
    private let recorder = CompanionRecorder()
    private var allowBackgroundReceive = false
    private var role: Role?
    private var clock: Double = 0
    private var timer: Timer?
    private var addedService = false
    private var subscribed = false
    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - clock }

    func begin(_ role: Role, backgroundReceive: Bool = false) {
        guard !used, Thread.isMainThread else { return }
        guard recorder.begin(.fixtureBLE,id:capture.id) else {status="无法建立持久记录，未启动无线实验";return}
        used = true; active = true; self.role = role; clock = ProcessInfo.processInfo.systemUptime
        allowBackgroundReceive = role == .receiver && backgroundReceive
        status = "等待系统蓝牙权限与状态"
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        if role == .receiver { central = CBCentralManager(delegate: self, queue: .main) }
        else { transmitter = CBPeripheralManager(delegate: self, queue: .main) }
    }
    private func tick() {
        guard active else { return }
        if !elapsed.isFinite || elapsed < 0 { stop(.invalidClock); return }
        if elapsed >= OwnedBLELabCapture.durationLimit { stop(.deadline); return }
        guard role == .sender, let transmitter, let characteristic, let receiver,
              let frame = OwnedBLELabCapture.frame(count) else { return }
        // CoreBluetooth returns false when its transmit queue is full. Retry on a later tick;
        // never count a rejected enqueue as transmitted or generate a different sequence.
        if transmitter.updateValue(frame, for: characteristic, onSubscribedCentrals: [receiver]) {
            guard recorder.record(.frameEnqueued,value:count) else {stop(.transportError);return}
            count += 1
            status = "已进入系统发送队列 \(count)/\(OwnedBLELabCapture.frameCount)，不等于对方已接收"
            if count == OwnedBLELabCapture.frameCount { status = "全部测试帧已进入发送队列，等待接收端核对" }
        }
    }
    func choose(_ id: UUID) {
        guard active, role == .receiver, target == nil, let central, central.state == .poweredOn,
              let chosen = devices[id] else { return }
        central.stopScan(); target = chosen; candidates = []; status = "正在连接选中的测试附件"
        central.connect(chosen, options: nil)
    }
    func stop(_ reason: OwnedBLELabCapture.End = .userStop) {
        guard active else { return }
        active = false; timer?.invalidate(); timer = nil
        let endCodes:[OwnedBLELabCapture.End] = [.receivedAll,.userStop,.deadline,.disconnected,.transportError,.background,.invalidClock]
        if role == .receiver {
            let result = capture.finish(reason, elapsed: elapsed)
            _ = recorder.record(.finished,value:endCodes.firstIndex(of:result.endReason) ?? 4)
            captureQuality = "有效唯一帧 \(result.receivedUnique)/\(result.expectedFrames)；缺失 \(result.missing)；重复 \(result.duplicates)；乱序 \(result.outOfOrder)；无效 \(result.invalid)"
            status = result.completeFixtureSequence ? "自有测试帧序列完整" : "采集结束：\(result.endReason.rawValue)，序列未达到完整标准"
            do {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                var folder = base.appendingPathComponent("OwnedBLELab", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
                let url = folder.appendingPathComponent("owned-ble-lab-\(result.sessionID.uuidString).json")
                try JSONEncoder().encode(result).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                report = url
            } catch { status += "；本机报告保存失败，不能当成已保存" }
        } else { _ = recorder.record(.finished,value:endCodes.firstIndex(of:reason) ?? 4); status = "发送端已结束：\(reason.rawValue)，系统队列接收 \(count) 帧；请以接收端报告为准" }
        if let central, central.state == .poweredOn {
            central.stopScan()
            if let target { central.cancelPeripheralConnection(target) }
        }
        target?.delegate = nil; central?.delegate = nil; central = nil; target = nil; devices.removeAll(); candidates = []
        if let transmitter {
            if transmitter.state == .poweredOn { transmitter.stopAdvertising(); transmitter.removeAllServices() }
            transmitter.delegate = nil
        }
        transmitter = nil; characteristic = nil; receiver = nil; subscribed = false
        if recorder.failed {status += "；过程记录写入中断，请检查本机历史"}
    }
    func background() {
        guard active else{return}
        guard recorder.record(.background) else{stop(.transportError);return}
        // Only an explicit, already-subscribed fixture receiver may remain eligible for callbacks.
        // No indefinite execution promise, no automatic reconnect or third-party traffic.
        if !allowBackgroundReceive || !subscribed {stop(.background)}
    }
    func foreground() {
        guard active else{return}
        guard recorder.record(.foreground) else{stop(.transportError);return}
        tick()
    }
    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard active, role == .receiver, manager === central else { return }
        switch manager.state {
        case .poweredOn:
            if target == nil { manager.scanForPeripherals(withServices: [serviceID], options: nil); status = "扫描固定实验服务；只连接你选择的自有测试附件" }
        case .unknown, .resetting:
            if target != nil { stop(.transportError) } else { devices.removeAll(); candidates = []; status = "等待蓝牙状态" }
        default: stop(.transportError)
        }
    }
    func centralManager(_ manager: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard active, manager === central, target == nil, devices[peripheral.identifier] == nil, devices.count < 12 else { return }
        devices[peripheral.identifier] = peripheral
        candidates.append(Candidate(id: peripheral.identifier, alias: "实验附件 \(candidates.count + 1)"))
    }
    func centralManager(_ manager: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard active, manager === central, peripheral === target else { return }
        peripheral.delegate = self; peripheral.discoverServices([serviceID]); status = "已连接，正在确认固定测试服务"
    }
    func centralManager(_ manager: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if active, manager === central, peripheral === target { stop(.transportError) }
    }
    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if active, manager === central, peripheral === target { stop(.disconnected) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard active, peripheral === target else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else { stop(.transportError); return }
        peripheral.discoverCharacteristics([charID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard active, peripheral === target, service.uuid == serviceID else { return }
        guard error == nil, let ch = service.characteristics?.first(where: { $0.uuid == charID }), ch.properties.contains(.notify) else { stop(.transportError); return }
        peripheral.setNotifyValue(true, for: ch)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard active, peripheral === target, ch.uuid == charID, ch.service?.uuid == serviceID else { return }
        guard error == nil, ch.isNotifying else { stop(.transportError); return }
        subscribed = true; status = "正在接收自有固定测试数据"
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard active, peripheral === target, ch.uuid == charID, ch.service?.uuid == serviceID, subscribed || ch.isNotifying else { return }
        guard error == nil, let bytes = ch.value else { stop(.transportError); return }
        let accepted = capture.accept(bytes, elapsed: elapsed); count = capture.frames.count
        if accepted, let f=capture.frames.last, !recorder.record(.frameReceived,value:f.sequence) {stop(.transportError);return}
        if let ended = capture.ended { stop(ended) }
    }
    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard active, role == .sender, manager === transmitter else { return }
        switch manager.state {
        case .poweredOn:
            guard !addedService else { return }; addedService = true
            let ch = CBMutableCharacteristic(type: charID, properties: [.notify], value: nil, permissions: [])
            characteristic = ch
            let service = CBMutableService(type: serviceID, primary: true); service.characteristics = [ch]; manager.add(service)
        case .unknown, .resetting:
            if addedService { stop(.transportError) } else { status = "等待蓝牙状态" }
        default: stop(.transportError)
        }
    }
    func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard active, manager === transmitter, service.uuid == serviceID else { return }
        guard error == nil else { stop(.transportError); return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID], CBAdvertisementDataLocalNameKey: "NBT Lab Fixture"])
    }
    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        guard active, manager === transmitter else { return }
        guard error == nil else { stop(.transportError); return }; status = "固定实验服务已广播，等待接收端选择"
    }
    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didSubscribeTo ch: CBCharacteristic) {
        guard active, manager === transmitter, ch.uuid == charID, receiver == nil, count == 0 else { return }
        guard central.maximumUpdateValueLength >= OwnedBLELabCapture.frameBytes else { stop(.transportError); return }
        receiver = central; manager.stopAdvertising(); status = "收到测试端订阅，开始发送固定测试帧"
    }
    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom ch: CBCharacteristic) {
        guard active, manager === transmitter, ch.uuid == charID, receiver?.identifier == central.identifier else { return }
        stop(.disconnected)
    }
    deinit { timer?.invalidate() }
}

struct OwnedBLELabScreen: View {
    @StateObject private var lab = OwnedBLELabController()
    @State private var confirmed = false
    @State private var backgroundReceive = false
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NavigationStack {
            Form {
                Section("自有 BLE 传输实验") {
                    Text("用两台由你控制的 iPhone 验证真实 Core Bluetooth 通知数据：一台发送固定测试帧，另一台接收。一次仅启动一个发送端。只保存预定义的 16 字节实验帧；不是车辆协议、HCI 抓包或九号 App 会话。")
                    if !lab.used {
                        Toggle("两台测试设备均由我控制，不连接车辆", isOn: $confirmed)
                        Button("作为发送端") { lab.begin(.sender) }.disabled(!confirmed)
                        Toggle("允许自有接收端后台通知（系统可能挂起）", isOn:$backgroundReceive)
                        Button("作为接收端") { lab.begin(.receiver,backgroundReceive:backgroundReceive) }.disabled(!confirmed)
                    }
                    Text(lab.status)
                    if lab.used { Text("帧数：\(lab.count)/\(OwnedBLELabCapture.frameCount)").monospacedDigit() }
                    ForEach(lab.candidates) { candidate in Button(candidate.alias) { lab.choose(candidate.id) } }
                    if let quality = lab.captureQuality { Text(quality).font(.caption) }
                    if lab.active { Button("停止测试", role: .cancel) { lab.stop() } }
                    if let url = lab.report { ShareLink(item: url) { Label("导出自有实验结果", systemImage: "square.and.arrow.up") } }
                }
                Section("限制") { Text("单轮最多120秒；离开页面停止。仅已订阅的自有接收端在明确开启后可接收系统后台通知，系统仍可能挂起或终止。发送端及未订阅接收端切后台停止。历史过程可手动关联主会话；不自动上传。") .font(.caption) }
            }.navigationTitle("BLE 自有数据实验")
        }.onChange(of: scenePhase) { _, phase in if phase == .background { lab.background() } else if phase == .active {lab.foreground()} }
         .onDisappear { lab.stop() }
    }
}
#endif
