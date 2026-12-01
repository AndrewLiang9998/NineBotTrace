import Foundation
import CoreBluetooth
import Combine
import UIKit

struct BluetoothSurveyDevice: Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var rssi: Int
    var lastSeenUptime: Double
}

struct RadioSurveySavedRecord: Identifiable, Equatable, Sendable {
    var id: String
    var url: URL
    var createdEpoch: Double
    var targetName: String?
    var sampleCount: Int
    var closed: Bool
    var hasLoss: Bool
}

// File operations are serialized away from the main actor. Periodic snapshots
// and the final closed snapshot share this queue, so an old write cannot replace
// a newer final file. The mutable discovery list is never passed to the store.
private final class RadioSurveyStore: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "ninebottrace.radio-survey.files", qos: .utility)
    static let fileLimit = 10 * 1024 * 1024
    let url: URL
    private init(url: URL) { self.url = url }
    private struct Header: Decodable {
        var schema: String
        var id: String
        var createdEpoch: Double
        var target: RadioSurveyTarget
        var status: String
        var retainedSamples: Int
        var droppedSamples: Int
        var truncatedPayloadBytes: Int
        var truncatedTextCharacters: Int
        var omittedServiceDataEntries: Int
        var omittedUUIDs: Int
        var unsupportedFieldCount: Int
        var malformedFieldCount: Int
        var omittedFieldNames: Int
        var clockDiscontinuities: Int
        var hasLoss: Bool {
            droppedSamples > 0 || truncatedPayloadBytes > 0 || truncatedTextCharacters > 0 ||
            omittedServiceDataEntries > 0 || omittedUUIDs > 0 || unsupportedFieldCount > 0 ||
            malformedFieldCount > 0 || omittedFieldNames > 0 || clockDiscontinuities > 0
        }
    }
    private static func directory(_ base: URL) -> URL { base.appendingPathComponent("RadioSurvey-v1", isDirectory: true) }
    private static func files(_ base: URL) throws -> [URL] {
        let directory = directory(base)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("radio-survey-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    static func prepare(base: URL, id: String, epoch: Double,
                        completion: @escaping @Sendable (RadioSurveyStore?) -> Void) {
        queue.async {
            do {
                var destination = directory(base)
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                var values = URLResourceValues(); values.isExcludedFromBackup = true
                try destination.setResourceValues(values)
                guard try files(base).count < 64 else { completion(nil); return }
                // Verify write access before starting a selected-target capture.
                let check = destination.appendingPathComponent("write-check-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: check) }
                try Data([0]).write(to: check, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                let url = destination.appendingPathComponent("radio-survey-\(Int(epoch))-\(id.prefix(8)).json")
                completion(RadioSurveyStore(url: url))
            } catch { completion(nil) }
        }
    }
    func write(_ report: RadioSurveyReport, completion: @escaping @Sendable (Bool) -> Void) {
        let url = url
        Self.queue.async {
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(report)
                guard data.count <= Self.fileLimit else { completion(false); return }
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                completion(true)
            } catch { completion(false) }
        }
    }
    static func list(base: URL, completion: @escaping @Sendable ([RadioSurveySavedRecord], Int) -> Void) {
        queue.async {
            do {
                var records: [RadioSurveySavedRecord] = [], unreadable = 0
                for url in try files(base) {
                    do {
                        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                        guard values.isRegularFile == true, let bytes = values.fileSize, bytes <= fileLimit else { unreadable += 1; continue }
                        let header = try JSONDecoder().decode(Header.self, from: Data(contentsOf: url))
                        guard header.schema == "RadioSurvey-v1", header.createdEpoch.isFinite, header.retainedSamples >= 0 else { unreadable += 1; continue }
                        records.append(RadioSurveySavedRecord(id: header.id, url: url, createdEpoch: header.createdEpoch,
                            targetName: header.target.displayName, sampleCount: header.retainedSamples,
                            closed: header.status == "closed", hasLoss: header.hasLoss))
                    } catch { unreadable += 1 }
                }
                completion(records, unreadable)
            } catch { completion([], 1) }
        }
    }
    static func delete(_ url: URL, base: URL, completion: @escaping @Sendable (Bool) -> Void) {
        guard url.deletingLastPathComponent().standardizedFileURL == directory(base).standardizedFileURL,
              url.pathExtension == "json", url.lastPathComponent.hasPrefix("radio-survey-") else { completion(false); return }
        queue.async {
            do { try FileManager.default.removeItem(at: url); completion(true) }
            catch { completion(false) }
        }
    }
}

@MainActor
private final class RadioSurveyFinalWriteLease {
    private var task: UIBackgroundTaskIdentifier = .invalid
    init() {
        task = UIApplication.shared.beginBackgroundTask(withName: "RadioSurvey final save") { [weak self] in
            // UIKit invokes expiration on the main thread; end this finite
            // task before returning from the expiration handler.
            MainActor.assumeIsolated { self?.end() }
        }
    }
    func end() {
        guard task != .invalid else { return }
        let owned = task; task = .invalid
        UIApplication.shared.endBackgroundTask(owned)
    }
}

private final class RadioDeinitManagerBox: @unchecked Sendable {
    let manager: CBCentralManager?
    init(_ manager: CBCentralManager?) { self.manager = manager }
}
@MainActor
final class BluetoothSurveyController: NSObject, ObservableObject, CBCentralManagerDelegate {
    enum Phase: String { case idle, waiting, discovering, ready, preparing, recording, saving, finished }
    private enum ScanMode { case discovery, capture }
    private static weak var activeOwner: BluetoothSurveyController?
    static var radioInUse: Bool { activeOwner != nil || SpeedVehicleConnection.radioInUse }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = "先查找附近设备，再选择一台开始记录。"
    @Published private(set) var devices: [BluetoothSurveyDevice] = []
    @Published private(set) var selected: BluetoothSurveyDevice?
    @Published private(set) var retainedSamples = 0
    @Published private(set) var capturedBytes = 0
    @Published private(set) var remainingSeconds = 0
    @Published private(set) var droppedSamples = 0
    @Published private(set) var hasLoss = false
    @Published private(set) var listLimitReached = false
    @Published private(set) var saveFailed = false
    @Published private(set) var stopReasonMessage: String?
    @Published private(set) var hasUnsavedReport = false
    @Published private(set) var savedURL: URL?
    @Published private(set) var records: [RadioSurveySavedRecord] = []
    @Published private(set) var unreadableRecords = 0
    @Published private(set) var permissionDenied = false
    @Published private(set) var deletingRecord = false
    func refreshPermission() {
        permissionDenied = CBManager.authorization == .denied || CBManager.authorization == .restricted
    }
    private var candidates: [UUID: BluetoothSurveyDevice] = [:]
    private var manager: CBCentralManager?
    private var mode: ScanMode?
    private var visible = false
    private var timer: Timer?
    private var deadline: Double?
    private var waitingSince: Double?
    private var generation = UUID()
    private var notifications: [NSObjectProtocol] = []
    private var gattObservation: AnyCancellable?
    private var report: RadioSurveyReport?
    private var store: RadioSurveyStore?
    private var savePending = false
    private var finalWritePending = false
    private var saveAgain = false
    private var lastSave: Double = 0
    private var base: URL { StudioStorage.applicationSupport }

    var isRunning: Bool { [.waiting, .discovering, .preparing, .recording].contains(phase) }
    var isSaving: Bool { phase == .saving }
    var canStart: Bool { !isRunning && !isSaving && !hasUnsavedReport && !savePending && !finalWritePending && !deletingRecord }
    var canSelect: Bool { [.idle, .discovering, .ready].contains(phase) && report == nil }
    private var gattBusy: Bool {
        GATTObservationController.shared.blocksOtherCapture
    }
    private static var now: RadioSurveyClock {
        RadioSurveyClock(epochSeconds: Date().timeIntervalSince1970, uptime: ProcessInfo.processInfo.systemUptime)
    }
    func appear() {
        guard !visible else { return }; visible = true
        permissionDenied = CBManager.authorization == .denied || CBManager.authorization == .restricted
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            notifications.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // These observers and the CoreBluetooth delegate use the main queue.
                MainActor.assumeIsolated { self?.stop(reason: "appInactive", message: "已离开前台，扫描已停止；已有样本正在保存。") }
            })
        }
        gattObservation = GATTObservationController.shared.$phase.sink { [weak self] phase in
            // @Published emits before the stored property changes. Use the
            // emitted phase so a new GATT owner stops this scan immediately.
            switch phase { case .idle, .disconnected: return; default: break }
            guard let self, self.isRunning else { return }
            self.stop(reason: "gattBusy", message: "车辆直连实验已启动或恢复，广播扫描已停止。")
        }
        refreshRecords()
    }
    func leave() {
        visible = false
        stop(reason: "pageLeft", message: "已结束广播扫描。")
        if hasUnsavedReport && !savePending { requestSave() }
        candidates.removeAll(); devices.removeAll()
        for token in notifications { NotificationCenter.default.removeObserver(token) }; notifications.removeAll()
        gattObservation?.cancel(); gattObservation = nil
    }
    func sceneBecameInactive() { stop(reason: "sceneInactive", message: "当前页面已失活，扫描已停止。") }
    private func mayStart() -> Bool {
        guard visible, UIApplication.shared.applicationState == .active else { status = "请保持此页面在前台。"; return false }
        guard !gattBusy else { status = "请先结束车辆蓝牙直连实验。"; return false }
        guard !SpeedVehicleConnection.radioInUse else { status = "车辆测速连接或保存尚未结束，请先返回测速页面结束本轮。"; return false }
        guard Self.activeOwner == nil || Self.activeOwner === self else { status = "另一个窗口正在使用广播扫描，请先结束它。"; return false }
        permissionDenied = CBManager.authorization == .denied || CBManager.authorization == .restricted
        guard !permissionDenied else { status = "蓝牙访问未获允许，请在系统设置中检查本 App 的蓝牙权限。"; return false }
        return true
    }
    func startDiscovery() {
        guard canStart, mayStart() else { return }
        report = nil; store = nil; savedURL = nil; selected = nil
        retainedSamples = 0; capturedBytes = 0; droppedSamples = 0; hasLoss = false; saveFailed = false; stopReasonMessage = nil
        candidates.removeAll(); devices.removeAll(); listLimitReached = false
        beginScan(.discovery, duration: 20)
    }
    func select(_ device: BluetoothSurveyDevice) {
        guard canSelect, candidates[device.id] != nil else { return }
        releaseRadio()
        selected = device; candidates.removeAll(); devices.removeAll()
        phase = .ready; status = "已选择设备。确认是目标车辆后，开始记录广播。"
    }
    func startCapture(duration: Int) {
        guard canStart, let selected, mayStart() else { return }
        let token = UUID(); generation = token; Self.activeOwner = self
        phase = .preparing; status = "正在准备本机记录…"; saveFailed = false; stopReasonMessage = nil
        let id = UUID().uuidString, now = Self.now, root = base
        RadioSurveyStore.prepare(base: root, id: id, epoch: now.epochSeconds) { [weak self] prepared in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.phase == .preparing else { return }
                guard let prepared else {
                    self.releaseRadio(); self.phase = .ready
                    self.status = "无法创建记录。请检查可用空间；最多保留 64 份，可在历史记录中导出后删除旧记录。"; return
                }
                guard self.mayStart() else { self.releaseRadio(); self.phase = .ready; return }
                let started = Self.now
                let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") + "-B" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
                self.report = RadioSurveyReport(id: id, build: build,
                    target: RadioSurveyTarget(identifier: selected.id.uuidString, displayName: selected.name),
                    started: started, durationSeconds: duration)
                self.store = prepared; self.hasUnsavedReport = true; self.savedURL = nil
                self.retainedSamples = 0; self.capturedBytes = 0; self.droppedSamples = 0; self.hasLoss = false
                self.beginScan(.capture, duration: self.report?.durationSeconds ?? 60)
                self.requestSave()
            }
        }
    }
    private func beginScan(_ mode: ScanMode, duration: Int) {
        Self.activeOwner = self
        self.mode = mode; phase = .waiting
        let now = Self.now.uptime
        waitingSince = now
        deadline = (mode == .capture ? report?.clockAnchor.uptime : nil).map { $0 + Double(duration) } ?? (now + Double(duration))
        remainingSeconds = duration
        status = mode == .discovery ? "等待蓝牙，随后查找附近设备…" : "等待蓝牙，随后记录已选设备…"
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        // No restoration identifier, connection, characteristic write or
        // background scan. Instantiation follows an explicit button action.
        manager = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
    private func releaseRadio(keepOwner: Bool = false) {
        generation = UUID(); mode = nil
        if manager?.isScanning == true { manager?.stopScan() }
        manager?.delegate = nil; manager = nil
        timer?.invalidate(); timer = nil; deadline = nil; waitingSince = nil; remainingSeconds = 0
        if !keepOwner && Self.activeOwner === self { Self.activeOwner = nil }
    }
    func stop(reason: String = "userStopped", message: String = "扫描已停止，正在保存已有样本。") {
        guard isRunning || report?.status == "recording" else { return }
        let capturing = report?.status == "recording"
        releaseRadio(keepOwner: capturing); publishCounters()
        if capturing {
            report?.close(reason: reason, at: Self.now)
            stopReasonMessage = Self.stopDescription(reason)
            phase = .saving; status = message; requestSave()
        } else {
            publishCandidates(); phase = selected == nil ? .idle : .ready
            status = reason == "userStopped" ? (selected == nil ? "查找已停止，列表只用于本次选择。" : "已取消准备，尚未开始记录。") : message
        }
    }
    private static func stopDescription(_ reason: String) -> String {
        let descriptions = ["userStopped": "本轮由你手动结束。", "pageLeft": "返回上页前结束了本轮记录。",
            "timeLimit": "已达到设定的记录时长。", "appInactive": "App 离开前台后结束了记录。",
            "sceneInactive": "当前窗口失活后结束了记录。", "gattBusy": "车辆直连实验启动或恢复后结束了广播记录。",
            "bluetoothPoweredOff": "系统蓝牙关闭后结束了记录。", "bluetoothUnauthorized": "蓝牙权限不可用，记录已结束。",
            "bluetoothResetting": "系统蓝牙重置后结束了记录。", "bluetoothUnsupported": "系统不支持蓝牙扫描。",
            "bluetoothStartupTimeout": "等待蓝牙就绪超时，本轮已结束。", "clockDiscontinuity": "系统时钟发生变化，本轮已结束。",
            "storageFailure": "写入失败后停止了采集。", "sampleLimit": "已达到本轮样本数量上限。",
            "payloadLimit": "已达到本轮原始字段字节上限。", "recordSizeLimit": "已达到本轮文件数据上限。"]
        return descriptions[reason] ?? "采集条件发生变化，本轮已结束。"
    }
    private func tick() {
        guard visible, UIApplication.shared.applicationState == .active else { stop(reason: "appInactive", message: "页面不在前台，扫描已停止。"); return }
        guard !gattBusy else { stop(reason: "gattBusy", message: "车辆直连实验已恢复，广播扫描已停止。"); return }
        let now = Self.now
        if let report, !report.clockAnchor.consistent(epoch: now.epochSeconds, uptime: now.uptime) {
            self.report?.clockDiscontinuities += 1
            stop(reason: "clockDiscontinuity", message: "系统时间发生变化，已停止并保留现有样本。"); return
        }
        if phase == .waiting, let waitingSince, now.uptime - waitingSince >= 10 {
            stop(reason: "bluetoothStartupTimeout", message: "蓝牙尚未就绪，已停止等待。请检查系统蓝牙状态后重试。"); return
        }
        if let deadline {
            let remaining = max(0, Int(ceil(deadline - now.uptime)))
            if remainingSeconds != remaining { remainingSeconds = remaining }
            if now.uptime >= deadline {
                stop(reason: "timeLimit", message: mode == .discovery ? "查找已结束。请选择一台设备；没有找到可重新查找。" : "记录时间已到，正在保存。"); return
            }
        }
        if phase == .discovering { publishCandidates() }
        if phase == .recording {
            publishCounters()
            if now.uptime - lastSave >= 2 { requestSave() }
        }
    }
    private func publishCandidates() {
        let next = candidates.values.sorted {
            if $0.rssi != $1.rssi { return $0.rssi > $1.rssi }
            return $0.id.uuidString < $1.id.uuidString
        }
        if devices != next { devices = next }
    }
    private func publishCounters() {
        let count = report?.samples.count ?? 0, bytes = report?.capturedPayloadBytes ?? 0, lost = report?.droppedSamples ?? 0
        if retainedSamples != count { retainedSamples = count }
        if capturedBytes != bytes { capturedBytes = bytes }
        if droppedSamples != lost { droppedSamples = lost }
        if hasLoss != (report?.hasLoss == true) { hasLoss = report?.hasLoss == true }
    }
    private func requestSave() {
        guard let snapshot = report, let store else { return }
        // Queue final data immediately, even if a periodic write is in flight.
        // Waiting for a weak UI callback would lose the tail if navigation
        // released this controller before that callback ran.
        if snapshot.status == "closed" {
            guard !finalWritePending else { return }
            finalWritePending = true; saveAgain = false; phase = .saving
            let lease = RadioSurveyFinalWriteLease()
            store.write(snapshot) { [weak self] success in
                DispatchQueue.main.async { [weak self] in
                    lease.end()
                    guard let self, self.report?.id == snapshot.id else { return }
                    self.finalWritePending = false; self.phase = .finished
                    self.saveFailed = !success; self.hasUnsavedReport = !success
                    if success {
                        if Self.activeOwner === self { Self.activeOwner = nil }
                        self.savedURL = store.url
                        self.status = self.retainedSamples == 0 ? "已保存本轮记录；期间未收到所选设备的广播回调。" : "已保存 \(self.retainedSamples) 条所选设备广播。"
                        self.refreshRecords()
                    } else {
                        self.status = "保存失败，扫描已停止。当前样本仍保留在本页，请检查空间后重试保存。"
                    }
                }
            }
            return
        }
        if savePending { saveAgain = true; return }
        savePending = true; saveAgain = false; lastSave = Self.now.uptime
        store.write(snapshot) { [weak self] success in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.report?.id == snapshot.id else { return }
                self.savePending = false
                // The final snapshot was already queued after this one.
                guard self.report?.status == "recording" else { self.saveAgain = false; return }
                if !success {
                    self.saveFailed = true; self.hasUnsavedReport = true; self.saveAgain = false
                    self.stop(reason: "storageFailure", message: "本机写入失败，扫描已停止，正在保存最后的样本。")
                    return
                }
                self.saveFailed = false
                if self.saveAgain { self.requestSave() }
            }
        }
    }
    func retrySave() {
        guard hasUnsavedReport, !finalWritePending, report?.status == "closed" else { return }
        phase = .saving; status = "正在重试保存…"; requestSave()
    }
    func discardUnsavedReport() {
        guard !savePending, !finalWritePending, report?.status == "closed", saveFailed else { return }
        report = nil; store = nil; hasUnsavedReport = false; saveFailed = false
        if Self.activeOwner === self { Self.activeOwner = nil }
    }
    func refreshRecords() {
        let root = base
        RadioSurveyStore.list(base: root) { [weak self] records, unreadable in
            DispatchQueue.main.async { [weak self] in self?.records = records; self?.unreadableRecords = unreadable }
        }
    }
    func delete(_ record: RadioSurveySavedRecord) {
        guard canStart else { return }
        deletingRecord = true
        let root = base
        RadioSurveyStore.delete(record.url, base: root) { [weak self] success in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.deletingRecord = false
                if success {
                    if self.savedURL == record.url { self.savedURL = nil }
                    self.refreshRecords()
                } else { self.status = "删除失败，原记录仍保留。" }
            }
        }
    }
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard manager === central, let mode else { return }
            guard visible, UIApplication.shared.applicationState == .active, !gattBusy else {
                stop(reason: gattBusy ? "gattBusy" : "appInactive", message: "采集条件已变化，广播扫描已停止。"); return
            }
            switch central.state {
            case .poweredOn:
                guard !central.isScanning else { return }
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
                phase = mode == .discovery ? .discovering : .recording
                status = mode == .discovery ? "正在查找附近设备，轻点目标设备继续。" : "正在记录所选设备；保持本页在前台。"
            case .unknown: break // Bounded by the ten-second startup deadline.
            case .unauthorized:
                permissionDenied = true
                stop(reason: "bluetoothUnauthorized", message: "蓝牙访问未获允许，请在本 App 的系统设置中检查权限。")
            case .poweredOff: stop(reason: "bluetoothPoweredOff", message: "系统蓝牙已关闭，扫描已停止。开启后请重新开始。")
            case .unsupported: stop(reason: "bluetoothUnsupported", message: "此设备不支持当前蓝牙扫描功能。")
            case .resetting: stop(reason: "bluetoothResetting", message: "系统蓝牙正在重置，已停止并保留现有样本。")
            @unknown default: stop(reason: "bluetoothStateUnknown", message: "蓝牙状态发生变化，已停止扫描。")
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                   advertisementData: [String: Any], rssi RSSI: NSNumber) {
        // Capture callback arrival clocks before doing any parsing or UI work.
        let epoch = Date().timeIntervalSince1970, uptime = ProcessInfo.processInfo.systemUptime
        MainActor.assumeIsolated {
            guard manager === central, central.isScanning, central.state == .poweredOn,
                  visible, UIApplication.shared.applicationState == .active else { return }
            guard !gattBusy else { stop(reason: "gattBusy", message: "车辆直连实验已恢复，广播扫描已停止。"); return }
            if let deadline, uptime >= deadline { stop(reason: "timeLimit", message: "时间已到，已停止扫描。"); return }
            let identifier = peripheral.identifier
            if mode == .discovery {
                guard candidates[identifier] != nil || candidates.count < 48 else {
                    if !listLimitReached { listLimitReached = true }; return
                }
                let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String
                let label = local?.isEmpty == false ? local : peripheral.name
                candidates[identifier] = BluetoothSurveyDevice(id: identifier,
                    name: String((label.flatMap { $0.isEmpty ? nil : $0 } ?? "未提供名称的设备").prefix(80)),
                    rssi: RSSI.intValue, lastSeenUptime: uptime)
                return // No byte fields or other devices are persisted here.
            }
            guard mode == .capture, identifier == selected?.id else { return }
            let raw = Self.decodeAdvertisement(advertisementData)
            guard let result = report?.append(identifier: identifier.uuidString, epoch: epoch, uptime: uptime,
                                              rssiDbm: RSSI.intValue, advertisement: raw) else { return }
            switch result {
            case .accepted:
                if let reason = report?.reachedLimit { stop(reason: reason, message: "已达到本轮记录上限，正在保存已有样本。") }
            case .limitReached(let reason): stop(reason: reason, message: "已达到本轮记录上限，正在保存已有样本。")
            case .deadlineReached: stop(reason: "timeLimit", message: "记录时间已到，正在保存。")
            case .clockDiscontinuity: stop(reason: "clockDiscontinuity", message: "系统时钟发生变化，已停止并保留现有样本。")
            case .invalidTimestamp: break // Explicitly counted as a dropped sample.
            case .ignoredOtherTarget, .notRecording: break
            }
        }
    }
    private static func decodeAdvertisement(_ dictionary: [String: Any]) -> RadioSurveyRawAdvertisement {
        var raw = RadioSurveyRawAdvertisement()
        var malformed: [String] = []
        let names: [String: String] = [CBAdvertisementDataManufacturerDataKey: "manufacturerData",
            CBAdvertisementDataServiceDataKey: "serviceData", CBAdvertisementDataServiceUUIDsKey: "serviceUUIDs",
            CBAdvertisementDataOverflowServiceUUIDsKey: "overflowServiceUUIDs",
            CBAdvertisementDataSolicitedServiceUUIDsKey: "solicitedServiceUUIDs",
            CBAdvertisementDataLocalNameKey: "localName", CBAdvertisementDataTxPowerLevelKey: "txPowerDbm",
            CBAdvertisementDataIsConnectable: "connectable"]
        raw.presentFields = dictionary.keys.compactMap { names[$0] }.sorted()
        raw.unsupportedFields = dictionary.keys.filter { names[$0] == nil }.sorted()
        func field<T>(_ key: String, as type: T.Type) -> T? {
            guard let value = dictionary[key] else { return nil }
            guard let typed = value as? T else { malformed.append(names[key] ?? key); return nil }
            return typed
        }
        raw.manufacturerData = field(CBAdvertisementDataManufacturerDataKey, as: Data.self)
        if let data = field(CBAdvertisementDataServiceDataKey, as: [CBUUID: Data].self) {
            raw.serviceData = Dictionary(data.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        raw.serviceUUIDs = field(CBAdvertisementDataServiceUUIDsKey, as: [CBUUID].self)?.map(\.uuidString) ?? []
        raw.overflowServiceUUIDs = field(CBAdvertisementDataOverflowServiceUUIDsKey, as: [CBUUID].self)?.map(\.uuidString) ?? []
        raw.solicitedServiceUUIDs = field(CBAdvertisementDataSolicitedServiceUUIDsKey, as: [CBUUID].self)?.map(\.uuidString) ?? []
        raw.localName = field(CBAdvertisementDataLocalNameKey, as: String.self)
        raw.txPowerDbm = field(CBAdvertisementDataTxPowerLevelKey, as: NSNumber.self)?.intValue
        raw.connectable = field(CBAdvertisementDataIsConnectable, as: NSNumber.self)?.boolValue
        raw.malformedFields = malformed
        return raw
    }
    deinit {
        timer?.invalidate()
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        // Normal navigation calls leave() synchronously. A fallback only stops
        // this module's scan and never touches another module's central manager.
        let ownedBox = RadioDeinitManagerBox(manager)
        DispatchQueue.main.async { if ownedBox.manager?.isScanning == true { ownedBox.manager?.stopScan() }; ownedBox.manager?.delegate = nil }
    }
}
