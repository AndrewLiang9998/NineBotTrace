import SwiftUI
import CoreBluetooth
import CryptoKit
import UIKit
import Combine

// B62: True off-main-thread BLE acquisition + closed-loop SHA-256 bundle export + state restoration.
// - All notification counting, idle tracking, group hit accounting, and budget checks run on bleQueue
//   inside GATTCallbackStateBox; MainActor receives immutable UI snapshots at <= 4Hz (zero per-packet Task!).
// - ShareLink(items:) exports BOTH .jsonl and .jsonl.sha256.json sidecar together.
// - CBCentralManagerOptionRestoreIdentifierKey + willRestoreState implemented for background restoration.

enum GATTKeyTag: String, CaseIterable, Identifiable, Codable, Sendable {
    case idle = "静置基线"
    case up = "上"
    case down = "下"
    case left = "左"
    case right = "右"
    case enter = "确认"
    case back = "返回"
    case other = "其他键"
    var id: String { rawValue }
}

struct GATTDiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
    let isLikelyNinebot: Bool
    let isSystemConnected: Bool
    let serviceUUIDs: [String]
}

struct GATTCharacteristicState: Identifiable, Equatable {
    let id: String
    let objectID: ObjectIdentifier
    let serviceUUID: String
    let characteristicUUID: String
    let instanceIndex: Int
    let supportsNotify: Bool
    let supportsIndicate: Bool
    var selected: Bool
    var subscribed: Bool
    var errorMessage: String?
    var notificationCount: Int = 0
    var idleCount: Int = 0
    var lastHex: String = ""
}

struct GATTNotificationSample: Identifiable, Equatable, Sendable {
    let id: Int
    let elapsedSeconds: Double
    let charInstanceID: String
    let serviceUUID: String
    let characteristicUUID: String
    let hex: String
    let byteCount: Int
    let keyTag: String
    let windowID: Int?
    let attemptNumber: Int?
    let isCandidateButton: Bool
}

struct GATTHistoryFile: Identifiable, Equatable {
    let id: String
    let url: URL
    let sidecarURL: URL?
    let name: String
    let byteSize: Int64
    let isIncomplete: Bool
    var exportURLs: [URL] { sidecarURL.map { [url, $0] } ?? [url] }
}

private struct GATTCharStats: Sendable {
    var total: Int = 0
    var idle: Int = 0
    var lastHex: String = ""
}

private struct GATTUISnapshot: Sendable {
    let sessionID: UUID
    let totalNotifications: Int
    let candidateCount: Int
    let charStats: [String: GATTCharStats]
    let recentCandidates: [GATTNotificationSample]
    let lastNotificationElapsed: Double?
    let budgetReached: Bool
}

private struct GATTWindowSnapshot: Sendable {
    var sessionID: UUID = UUID()
    var sessionActive: Bool = false
    var originUptime: Double = 0
    var inBaseline: Bool = false
    var activeTag: String = GATTKeyTag.idle.rawValue
    var windowID: Int? = nil
    var attemptNumber: Int? = nil
    var groupID: String? = nil
    var sequence: Int = 0
    var totalNotifications: Int = 0
    var candidateCount: Int = 0
    var instanceByObject: [ObjectIdentifier: String] = [:]
    var charStats: [String: GATTCharStats] = [:]
    var idleCharacteristicIDs: Set<String> = []
    var idlePayloadsByChar: [String: Set<String>] = [:]
    var groupHits: [String: (keyTag: String, patterns: [String: Set<Int>])] = [:]
    var cancelledGroupIDs: Set<String> = []
    var recentCandidates: [GATTNotificationSample] = []
    var lastUIDispatchUptime: Double = 0
    var lastNotificationElapsed: Double? = nil
}

private final class GATTCallbackStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var state = GATTWindowSnapshot()

    func update(_ mutate: (inout GATTWindowSnapshot) -> Void) {
        lock.lock()
        mutate(&state)
        lock.unlock()
    }

    func snapshot() -> GATTWindowSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func elapsedNow() -> Double {
        lock.lock()
        let base = state.originUptime
        lock.unlock()
        guard base > 0 else { return 0 }
        return max(0, ProcessInfo.processInfo.systemUptime - base)
    }

    /// Processes a valid notification entirely off the main thread and returns (record, optional throttled UI snapshot, hitCandidate).
    func ingestNotification(
        oid: ObjectIdentifier,
        expectedSessionID: UUID,
        svcID: String,
        charID: String,
        hex: String,
        b64: String,
        byteCount: Int,
        epoch: Double,
        maxSeconds: Double,
        maxCount: Int
    ) -> (record: [String: Any], uiSnapshot: GATTUISnapshot?, hitCandidate: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard state.sessionActive, state.sessionID == expectedSessionID, state.originUptime > 0,
              state.instanceByObject[oid] != nil else { return nil }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, nowUptime - state.originUptime)
        state.sequence += 1
        state.totalNotifications += 1
        state.lastNotificationElapsed = elapsed
        let seq = state.sequence
        let instID = state.instanceByObject[oid] ?? "unknown_instance"
        let outsidePressWindow = state.inBaseline || state.windowID == nil
        var cs = state.charStats[instID] ?? GATTCharStats()
        cs.total += 1
        if state.inBaseline { cs.idle += 1 }
        cs.lastHex = hex
        state.charStats[instID] = cs

        if outsidePressWindow {
            state.idleCharacteristicIDs.insert(instID)
            state.idlePayloadsByChar[instID, default: []].insert(hex)
        }
        let knownIdlePayload = state.idlePayloadsByChar[instID]?.contains(hex) == true
        let isCandidate = !outsidePressWindow && (!state.idleCharacteristicIDs.contains(instID) || !knownIdlePayload)
        if isCandidate {
            state.candidateCount += 1
            if let gid = state.groupID, let att = state.attemptNumber, !state.cancelledGroupIDs.contains(gid) {
                let pat = "\(instID):\(hex)"
                var entry = state.groupHits[gid] ?? (keyTag: state.activeTag, patterns: [:])
                entry.patterns[pat, default: []].insert(att)
                state.groupHits[gid] = entry
            }
            let sample = GATTNotificationSample(
                id: seq,
                elapsedSeconds: elapsed,
                charInstanceID: instID,
                serviceUUID: svcID,
                characteristicUUID: charID,
                hex: hex,
                byteCount: byteCount,
                keyTag: state.activeTag,
                windowID: state.windowID,
                attemptNumber: state.attemptNumber,
                isCandidateButton: true
            )
            state.recentCandidates.insert(sample, at: 0)
            if state.recentCandidates.count > 80 { state.recentCandidates.removeLast() }
        }

        var record: [String: Any] = [
            "type": "notification",
            "sequence": seq,
            "elapsedSeconds": elapsed,
            "epochSeconds": epoch,
            "charInstanceId": instID,
            "serviceUUID": svcID,
            "characteristicUUID": charID,
            "base64": b64,
            "hex": hex,
            "byteCount": byteCount,
            "keyTag": state.activeTag,
            "inBaseline": state.inBaseline
        ]
        if let wid = state.windowID { record["windowId"] = wid }
        if let att = state.attemptNumber { record["attempt"] = att }
        if let gid = state.groupID { record["groupId"] = gid }

        let budgetReached = elapsed >= maxSeconds || state.totalNotifications >= maxCount
        var uiSnap: GATTUISnapshot? = nil
        if budgetReached || (nowUptime - state.lastUIDispatchUptime >= 0.25) {
            state.lastUIDispatchUptime = nowUptime
            uiSnap = GATTUISnapshot(
                sessionID: state.sessionID,
                totalNotifications: state.totalNotifications,
                candidateCount: state.candidateCount,
                charStats: state.charStats,
                recentCandidates: state.recentCandidates,
                lastNotificationElapsed: state.lastNotificationElapsed,
                budgetReached: budgetReached
            )
        }
        return (record, uiSnap, isCandidate)
    }

    func makeCurrentUISnapshot() -> GATTUISnapshot {
        lock.lock()
        defer { lock.unlock() }
        return GATTUISnapshot(
            sessionID: state.sessionID,
            totalNotifications: state.totalNotifications,
            candidateCount: state.candidateCount,
            charStats: state.charStats,
            recentCandidates: state.recentCandidates,
            lastNotificationElapsed: state.lastNotificationElapsed,
            budgetReached: false
        )
    }
}

private final class GATTAsyncJSONLWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ninebottrace.gatt.jsonl.writer", qos: .utility)
    private var fileHandle: FileHandle?
    private var tempURL: URL?
    private var finalURL: URL?
    private var hasher = SHA256()
    private var writeErrorCount = 0
    private var lineCount = 0

    static var observationsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GATTObservations", isDirectory: true)
    }

    static func listSavedFiles() -> [GATTHistoryFile] {
        let dir = observationsDirectory
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .filter { $0.lastPathComponent.hasSuffix(".jsonl") || $0.lastPathComponent.hasSuffix(".tmp") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .prefix(16)
            .map { url in
                let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let incomplete = url.lastPathComponent.hasSuffix(".tmp")
                let candidateSidecar = url.appendingPathExtension("sha256.json")
                let sidecar = (!incomplete && FileManager.default.fileExists(atPath: candidateSidecar.path)) ? candidateSidecar : nil
                return GATTHistoryFile(id: url.lastPathComponent, url: url, sidecarURL: sidecar, name: url.lastPathComponent, byteSize: sz, isIncomplete: incomplete)
            }
    }

    func openSessionFile(prefix: String = "ninebot-gatt") -> Bool {
        let base = Self.observationsDirectory
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            var dir = base
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            let stamp = Int(Date().timeIntervalSince1970)
            let suffix = UUID().uuidString.prefix(4).lowercased()
            let target = base.appendingPathComponent("\(prefix)-\(stamp)-\(suffix).jsonl")
            let staging = base.appendingPathComponent("\(prefix)-\(stamp)-\(suffix).jsonl.tmp")
            let created = FileManager.default.createFile(
                atPath: staging.path,
                contents: Data(),
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
            guard created else { return false }
            let handle = try FileHandle(forWritingTo: staging)
            queue.sync {
                self.fileHandle = handle
                self.tempURL = staging
                self.finalURL = target
                self.hasher = SHA256()
                self.writeErrorCount = 0
                self.lineCount = 0
            }
            return true
        } catch {
            return false
        }
    }

    func append(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            queue.async { [weak self] in self?.writeErrorCount += 1 }
            return
        }
        var line = data
        line.append(0x0A)
        queue.async { [weak self] in
            guard let self, let handle = self.fileHandle else { return }
            do {
                try handle.write(contentsOf: line)
                self.hasher.update(data: line)
                self.lineCount += 1
            } catch {
                self.writeErrorCount += 1
            }
        }
    }

    struct CommitResult {
        let url: URL?
        let sidecarURL: URL?
        let clean: Bool
        let writeErrors: Int
        let lineCount: Int
        let sha256: String?
    }

    func flushAndCommit(finalRecord: [String: Any]) -> CommitResult {
        queue.sync {
            guard let handle = self.fileHandle, let staging = self.tempURL, let target = self.finalURL else {
                return CommitResult(url: nil, sidecarURL: nil, clean: false, writeErrors: max(1, self.writeErrorCount), lineCount: self.lineCount, sha256: nil)
            }
            var record = finalRecord
            record["writeErrors"] = self.writeErrorCount
            record["expectedLines"] = self.lineCount + 1
            record["complete"] = (self.writeErrorCount == 0)
            record["pendingSyncVerification"] = true
            if JSONSerialization.isValidJSONObject(record),
               let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
                var line = data
                line.append(0x0A)
                do {
                    try handle.write(contentsOf: line)
                    self.hasher.update(data: line)
                    self.lineCount += 1
                } catch {
                    self.writeErrorCount += 1
                }
            } else {
                self.writeErrorCount += 1
            }
            var syncOK = true
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                self.writeErrorCount += 1
                syncOK = false
            }
            let expectedDigest = self.hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let expectedLines = self.lineCount
            self.fileHandle = nil
            self.tempURL = nil
            self.finalURL = nil

            let fm = FileManager.default
            if !syncOK || self.writeErrorCount > 0 {
                let failedURL = target.deletingPathExtension().appendingPathExtension("jsonl.incomplete.tmp")
                try? fm.moveItem(at: staging, to: failedURL)
                let preservedURL: URL? = fm.fileExists(atPath: failedURL.path) ? failedURL : (fm.fileExists(atPath: staging.path) ? staging : nil)
                return CommitResult(url: preservedURL, sidecarURL: nil, clean: false, writeErrors: self.writeErrorCount, lineCount: expectedLines, sha256: nil)
            }

            do {
                if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }
                try fm.moveItem(at: staging, to: target)
                let diskData = try Data(contentsOf: target, options: .mappedIfSafe)
                let actualDigest = SHA256.hash(data: diskData).map { String(format: "%02x", $0) }.joined()
                let actualLines = diskData.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
                guard actualDigest == expectedDigest, actualLines == expectedLines else {
                    self.writeErrorCount += 1
                    let failedURL = target.deletingPathExtension().appendingPathExtension("jsonl.incomplete.tmp")
                    try? fm.moveItem(at: target, to: failedURL)
                    let preservedURL: URL? = fm.fileExists(atPath: failedURL.path) ? failedURL : (fm.fileExists(atPath: target.path) ? target : nil)
                    return CommitResult(url: preservedURL, sidecarURL: nil, clean: false, writeErrors: self.writeErrorCount, lineCount: expectedLines, sha256: nil)
                }
                let sidecar: [String: Any] = [
                    "file": target.lastPathComponent,
                    "expectedSHA256": expectedDigest,
                    "expectedLines": expectedLines,
                    "writeErrors": 0,
                    "verifiedAfterSync": true
                ]
                let sidecarURL = target.appendingPathExtension("sha256.json")
                let sidecarData = try JSONSerialization.data(withJSONObject: sidecar, options: [.prettyPrinted, .sortedKeys])
                try sidecarData.write(to: sidecarURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return CommitResult(url: target, sidecarURL: sidecarURL, clean: true, writeErrors: 0, lineCount: expectedLines, sha256: actualDigest)
            } catch {
                self.writeErrorCount += 1
                let preservedURL: URL? = fm.fileExists(atPath: target.path) ? target : (fm.fileExists(atPath: staging.path) ? staging : nil)
                return CommitResult(url: preservedURL, sidecarURL: nil, clean: false, writeErrors: self.writeErrorCount, lineCount: expectedLines, sha256: nil)
            }
        }
    }
}

@MainActor
final class GATTObservationController: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = GATTObservationController()
    static let restoreIdentifier = "com.ninebottrace.gatt.central"
    static let connectTimeoutSeconds: TimeInterval = 12
    static let discoveryTimeoutSeconds: TimeInterval = 10
    static let defaultBaselineSeconds = 20
    static let minEarlyFinishBaselineSeconds = 5
    static let maxSessionSeconds: TimeInterval = 600
    static let maxNotificationCount = 20_000

    enum Phase: Equatable {
        case idle
        case scanning
        case connecting
        case discovering
        case readyToSubscribe
        case subscribing
        case baseline(Int)
        case observing
        case disconnected(String)
    }

    enum GuidedWindowPhase: Equatable {
        case idle
        case preparing(GATTKeyTag, Int)
        case pressing(GATTKeyTag, Int)
        case gap(GATTKeyTag, Int)
        case awaitingConfirm(GATTKeyTag, UUID)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var guidedWindow: GuidedWindowPhase = .idle
    @Published private(set) var bluetoothStateText = "等待蓝牙就绪"
    @Published private(set) var devices: [GATTDiscoveredDevice] = []
    @Published private(set) var connectedDeviceName = ""
    @Published private(set) var characteristics: [GATTCharacteristicState] = []
    @Published private(set) var candidateSamples: [GATTNotificationSample] = []
    @Published private(set) var totalNotifications = 0
    @Published private(set) var candidateCount = 0
    @Published private(set) var writeErrors = 0
    @Published private(set) var lastExportClean = false
    @Published private(set) var lastFileSHA256: String?
    @Published private(set) var exportedFileURL: URL?
    @Published private(set) var exportedSidecarURL: URL?
    @Published private(set) var savedHistoryFiles: [GATTHistoryFile] = []
    @Published private(set) var baselineElapsed = 0
    @Published private(set) var restorationNotice: String?
    @Published var activeTag: GATTKeyTag = .idle
    @Published var rawNotificationHaptics = false
    @Published private(set) var liveMarker = "未标记"
    @Published private(set) var liveDashboardMode = "unknown"
    func setLiveDashboardMode(_ value: String) {
        guard phase == .observing, guidedWindow == .idle, sessionActive, activeGuidedGroupID == nil,
              ReturnLabDashboardMode(rawValue: value) != nil, value != liveDashboardMode else { return }
        liveDashboardMode = value; markLiveObservation("observationChange")
    }
    @Published private(set) var markerNotificationCount = 0
    @Published private(set) var lastNotificationElapsed: Double?

    var exportBundleURLs: [URL] {
        var urls: [URL] = []
        if let f = exportedFileURL { urls.append(f) }
        if let s = exportedSidecarURL { urls.append(s) }
        return urls
    }

    private let bleQueue = DispatchQueue(label: "ninebottrace.gatt.ble.central", qos: .userInitiated)
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var characteristicObjects: [ObjectIdentifier: CBCharacteristic] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var activeSessionID = UUID()
    private var activeGuidedGroupID: UUID?
    private var stopping = false
    private let writer = GATTAsyncJSONLWriter()
    private let stateBox = GATTCallbackStateBox()
    private var sessionActive = false
    private var nextWindowID = 0
    private var scanTimeoutTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var discoveryTimeoutTask: Task<Void, Never>?
    private var sessionTimeoutTask: Task<Void, Never>?
    private var guidedTask: Task<Void, Never>?
    private var baselineTimer: Timer?
    private var baselineRemaining = 0
    private var pendingServiceDiscoveries: Set<ObjectIdentifier> = []
    private var pendingSubscriptionIDs: Set<ObjectIdentifier> = []
    private var confirmedGroupIDs: Set<String> = []
    private var lastHapticUptime: Double = 0

    override init() {
        super.init()
        savedHistoryFiles = GATTAsyncJSONLWriter.listSavedFiles()
    }

    deinit {
        let timer = baselineTimer
        let cTask = connectTimeoutTask
        let dTask = discoveryTimeoutTask
        let sTask = sessionTimeoutTask
        let gTask = guidedTask
        cTask?.cancel(); dTask?.cancel(); sTask?.cancel(); gTask?.cancel()
        DispatchQueue.main.async { timer?.invalidate() }
    }

    private func elapsedNow() -> Double { stateBox.elapsedNow() }

    private func triggerThrottledHaptic() {
        let now = ProcessInfo.processInfo.systemUptime
        guard TraceUXFeedback.dataEnabled, UIApplication.shared.applicationState == .active, now - lastHapticUptime >= 0.75 else { return }
        lastHapticUptime = now
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func applyUISnapshot(_ snap: GATTUISnapshot) {
        totalNotifications = snap.totalNotifications
        candidateCount = snap.candidateCount
        candidateSamples = snap.recentCandidates
        lastNotificationElapsed = snap.lastNotificationElapsed
        for i in characteristics.indices {
            if let st = snap.charStats[characteristics[i].id] {
                characteristics[i].notificationCount = st.total
                characteristics[i].idleCount = st.idle
                characteristics[i].lastHex = st.lastHex
            }
        }
    }

    private func publishLiveSnapshot(_ snap: GATTUISnapshot) {
        guard sessionActive, snap.sessionID == activeSessionID,
              snap.totalNotifications >= totalNotifications else { return }
        let hasNew = snap.totalNotifications > totalNotifications
        let hasCandidate = snap.candidateCount > candidateCount
        guard hasNew || hasCandidate else { return }
        applyUISnapshot(snap)
        if rawNotificationHaptics && (hasCandidate || (hasNew && guidedWindow == .idle)) { triggerThrottledHaptic() }
    }

    func refreshLiveFeedback() {
        // A final packet may arrive inside the 250ms throttle interval with no
        // later packet to flush it. Poll a snapshot while the page is visible.
        guard sessionActive else { return }
        switch phase { case .baseline, .observing: publishLiveSnapshot(stateBox.makeCurrentUISnapshot()); default: break }
    }

    func refreshHistory() {
        savedHistoryFiles = GATTAsyncJSONLWriter.listSavedFiles()
    }

    /// Called at App launch so iOS CoreBluetooth state restoration re-attaches immediately with a stable identifier.
    func activateRestorationCentralIfNeeded() {
        guard central == nil, !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        central = CBCentralManager(
            delegate: self,
            queue: bleQueue,
            options: [
                CBCentralManagerOptionShowPowerAlertKey: false,
                CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier
            ]
        )
    }

    func startScan() {
        switch phase { case .idle, .disconnected: break; default: return }
        stopAll(reason: "restart_scan")
        restorationNotice = nil; lastExportClean = false
        exportedFileURL = nil; exportedSidecarURL = nil; lastFileSHA256 = nil
        totalNotifications = 0; candidateCount = 0; writeErrors = 0
        devices.removeAll(); peripherals.removeAll(); characteristics.removeAll()
        phase = .scanning
        activateRestorationCentralIfNeeded()
        if let central {
            switch central.state {
            case .poweredOn: beginScanningAndRetrieveConnected()
            case .poweredOff, .unauthorized, .unsupported:
                phase = .disconnected("蓝牙不可用，请检查系统蓝牙与 App 权限后重试")
                stopAll(reason: "scan_unavailable"); return
            default: break
            }
        }
        let sid = activeSessionID
        scanTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
            guard let self, self.activeSessionID == sid, self.phase == .scanning else { return }
            let found = !self.devices.isEmpty
            self.stopAll(reason: "scan_timeout")
            if found { self.restorationNotice = "搜索结束，请选择下方设备或重新搜索。" }
            else { self.phase = .disconnected("20 秒内未发现可选设备。检查通电、蓝牙权限和距离后重试。") }
        }
    }

    private func beginScanningAndRetrieveConnected() {
        guard let central else { return }
        let sid = activeSessionID
        bleQueue.async { [weak self] in
            guard central.state == .poweredOn else { return }
            let standardServices = ["1812", "6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "180A", "180F"].map { CBUUID(string: $0) }
            let connectedList = central.retrieveConnectedPeripherals(withServices: standardServices)
            if !central.isScanning { central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]) }
            Task { @MainActor [weak self] in
                guard let self, self.phase == .scanning, self.activeSessionID == sid else { return }
                for peripheral in connectedList {
                    self.peripherals[peripheral.identifier] = peripheral
                    let name = peripheral.name ?? "已连接蓝牙设备(\(peripheral.identifier.uuidString.prefix(6)))"
                    let upper = name.uppercased()
                    let likely = upper.contains("NINEBOT") || upper.contains("SEGWAY") || upper.contains("MMAX") || upper.contains("NB")
                    let item = GATTDiscoveredDevice(
                        id: peripheral.identifier,
                        name: name,
                        rssi: 0,
                        isLikelyNinebot: likely,
                        isSystemConnected: true,
                        serviceUUIDs: []
                    )
                    if !self.devices.contains(where: { $0.id == item.id }) { self.devices.append(item) }
                }
            }
        }
    }

    func connect(device: GATTDiscoveredDevice) {
        guard phase == .scanning || phase == .idle, let central, central.state == .poweredOn,
              let peripheral = peripherals[device.id] else { return }
        stopAll(reason: "switch_device")
        bleQueue.async { central.stopScan() }

        guard writer.openSessionFile() else {
            writeErrors = 1
            lastExportClean = false
            phase = .disconnected("无法创建本机日志文件，请检查手机存储空间后重试")
            return
        }

        let sid = UUID()
        activeSessionID = sid
        connectedPeripheral = peripheral
        connectedDeviceName = device.name
        characteristics.removeAll()
        characteristicObjects.removeAll()
        candidateSamples.removeAll()
        pendingServiceDiscoveries.removeAll()
        pendingSubscriptionIDs.removeAll()
        confirmedGroupIDs.removeAll()
        totalNotifications = 0
        candidateCount = 0
        liveMarker = "未标记"; liveDashboardMode = "unknown"; markerNotificationCount = 0; lastNotificationElapsed = nil
        lastHapticUptime = 0
        writeErrors = 0
        lastExportClean = false
        lastFileSHA256 = nil
        exportedFileURL = nil
        exportedSidecarURL = nil
        nextWindowID = 0
        activeGuidedGroupID = nil
        activeTag = .idle
        guidedWindow = .idle
        sessionActive = true

        stateBox.update { s in
            s = GATTWindowSnapshot()
            s.sessionID = sid
            s.sessionActive = true
            s.originUptime = ProcessInfo.processInfo.systemUptime
            s.inBaseline = false
            s.activeTag = GATTKeyTag.idle.rawValue
        }

        writer.append([
            "type": "session_start",
            "tool": "NineBotTrace-GATT-0.9.38-B66",
            "candidateRevision": "MultiEndpoint-r9-stability",
            "epochSeconds": Date().timeIntervalSince1970,
            "deviceName": device.name,
            "rssi": device.rssi,
            "systemConnected": device.isSystemConnected,
            "readOnly": true
        ])
        phase = .connecting
        peripheral.delegate = self
        bleQueue.async { central.connect(peripheral, options: nil) }

        armConnectTimeout(sessionID: sid)
    }

    private func armConnectTimeout(sessionID sid: UUID) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.connectTimeoutSeconds * 1_000_000_000)) } catch { return }
            guard let self, self.activeSessionID == sid, self.phase == .connecting else { return }
            self.writer.append(["type": "connect_timeout", "elapsedSeconds": self.elapsedNow()])
            self.phase = .disconnected("连接超时（12秒未响应），请确认车辆通电且已关闭九号出行后台")
            self.stopAll(reason: "connect_timeout")
        }
    }

    private func armDiscoveryTimeout(sessionID sid: UUID) {
        discoveryTimeoutTask?.cancel()
        discoveryTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.discoveryTimeoutSeconds * 1_000_000_000)) } catch { return }
            guard let self, self.activeSessionID == sid, self.phase == .discovering else { return }
            self.writer.append(["type": "discovery_timeout", "elapsedSeconds": self.elapsedNow()])
            self.finishDiscoveryPhase()
        }
    }

    private func armSessionTimeout(sessionID sid: UUID) {
        sessionTimeoutTask?.cancel()
        sessionTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.maxSessionSeconds * 1_000_000_000)) } catch { return }
            guard let self, self.activeSessionID == sid, self.sessionActive else { return }
            self.phase = .disconnected("已达到单次 10 分钟安全上限，数据已安全保存")
            self.stopAll(reason: "session_timeout_10m")
        }
    }

    func toggleCharacteristicSelection(_ id: String) {
        guard phase == .readyToSubscribe, let idx = characteristics.firstIndex(where: { $0.id == id }) else { return }
        characteristics[idx].selected.toggle()
    }

    func setAllCharacteristicsSelected(_ value: Bool) {
        guard phase == .readyToSubscribe else { return }
        for i in characteristics.indices { characteristics[i].selected = value }
    }

    func confirmAndSubscribeSelected() {
        guard phase == .readyToSubscribe, let peripheral = connectedPeripheral else { return }
        let selected = characteristics.filter(\.selected)
        guard !selected.isEmpty else {
            phase = .disconnected("未勾选任何可订阅特征值，已断开连接")
            stopAll(reason: "none_selected")
            return
        }
        let sid = activeSessionID
        pendingSubscriptionIDs = Set(selected.map(\.objectID))
        phase = .subscribing
        writer.append([
            "type": "subscribe_confirmed",
            "elapsedSeconds": elapsedNow(),
            "selectedCount": selected.count
        ])
        var toSubscribe: [CBCharacteristic] = []
        for item in selected {
            if let ch = characteristicObjects[item.objectID] {
                toSubscribe.append(ch)
            } else {
                pendingSubscriptionIDs.remove(item.objectID)
            }
        }
        if toSubscribe.isEmpty {
            finishSubscriptionPhase()
            return
        }
        bleQueue.async {
            for ch in toSubscribe { peripheral.setNotifyValue(true, for: ch) }
        }
        discoveryTimeoutTask?.cancel()
        discoveryTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.discoveryTimeoutSeconds * 1_000_000_000)) } catch { return }
            guard let self, self.activeSessionID == sid, self.phase == .subscribing else { return }
            self.writer.append(["type": "subscription_timeout", "elapsedSeconds": self.elapsedNow(), "remaining": self.pendingSubscriptionIDs.count])
            self.pendingSubscriptionIDs.removeAll()
            self.finishSubscriptionPhase()
        }
    }

    private func finishSubscriptionPhase() {
        discoveryTimeoutTask?.cancel(); discoveryTimeoutTask = nil
        let subscribedCount = characteristics.filter(\.subscribed).count
        if subscribedCount == 0 {
            writer.append(["type": "no_subscriptions", "elapsedSeconds": elapsedNow()])
            phase = .disconnected("所有勾选的特征值均未能订阅成功（可能需车辆鉴权）")
            stopAll(reason: "no_subscriptions")
            return
        }
        startBaselineWindow()
    }

    func startBaselineWindow() {
        guard sessionActive, characteristics.contains(where: { $0.subscribed }) else { return }
        switch phase { case .subscribing, .observing, .baseline: break; default: return }
        cancelGuidedKeyTest()
        baselineTimer?.invalidate()
        activeTag = .idle
        baselineRemaining = Self.defaultBaselineSeconds
        liveMarker = "静置去噪"; markerNotificationCount = stateBox.snapshot().totalNotifications
        baselineElapsed = 0
        phase = .baseline(baselineRemaining)
        stateBox.update { s in
            s.inBaseline = true
            s.activeTag = GATTKeyTag.idle.rawValue
            s.windowID = nil; s.attemptNumber = nil; s.groupID = nil
        }
        let sid = activeSessionID
        writer.append([
            "type": "baseline_start",
            "elapsedSeconds": elapsedNow(),
            "plannedSeconds": Self.defaultBaselineSeconds,
            "subscribedCount": characteristics.filter(\.subscribed).count
        ])
        baselineTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sid else { return }
                self.baselineElapsed += 1
                self.baselineRemaining -= 1
                if self.baselineRemaining <= 0 {
                    self.completeBaselineWindow(early: false)
                } else {
                    self.phase = .baseline(self.baselineRemaining)
                }
            }
        }
    }

    func finishBaselineEarly() {
        guard case .baseline = phase, baselineElapsed >= Self.minEarlyFinishBaselineSeconds else { return }
        completeBaselineWindow(early: true)
    }

    private func completeBaselineWindow(early: Bool) {
        baselineTimer?.invalidate(); baselineTimer = nil
        phase = .observing
        activeTag = .idle
        let idleCount = stateBox.snapshot().idleCharacteristicIDs.count
        stateBox.update { s in
            s.inBaseline = false
            s.activeTag = GATTKeyTag.idle.rawValue
            s.windowID = nil; s.attemptNumber = nil; s.groupID = nil
        }
        writer.append([
            "type": "baseline_done",
            "elapsedSeconds": elapsedNow(),
            "actualSeconds": baselineElapsed,
            "earlyFinished": early,
            "idleCharacteristicCount": idleCount
        ])
        // Baseline completion is not a received notification: visual status only.
    }

    // Operator marker only; it does not start a press window or infer button identity.
    func markLiveObservation(_ code: String) {
        guard phase == .observing, guidedWindow == .idle, sessionActive, activeGuidedGroupID == nil,
              ["baseline", "knownKey", "physicalBack", "observationChange"].contains(code) else { return }
        let sid = activeSessionID
        let dashboardMode = liveDashboardMode
        var recordedCount: Int?
        bleQueue.sync {
            let snap = stateBox.snapshot()
            guard snap.sessionID == sid, snap.sessionActive else { return }
            recordedCount = snap.totalNotifications
            writer.append(["type": "operator_marker", "marker": code, "meaning": "operatorIntentionOnly",
                           "elapsedSeconds": stateBox.elapsedNow(), "epochSeconds": Date().timeIntervalSince1970,
                           "notificationCountAtMarker": snap.totalNotifications, "dashboardMode": dashboardMode])
        }
        if let recordedCount { markerNotificationCount = recordedCount; liveMarker = code }
    }

    func startGuidedKeyTest(_ tag: GATTKeyTag) {
        guard phase == .observing, guidedWindow == .idle, sessionActive, activeGuidedGroupID == nil,
              characteristics.contains(where: { $0.subscribed }) else { return }
        let sid = activeSessionID
        let gid = UUID()
        let gidStr = gid.uuidString
        activeGuidedGroupID = gid
        liveMarker = "高级定时对照"; markerNotificationCount = stateBox.snapshot().totalNotifications
        guidedTask?.cancel()
        guidedTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.activeTag = tag
            self.writer.append([
                "type": "group_start",
                "elapsedSeconds": self.elapsedNow(),
                "groupId": gidStr,
                "keyTag": tag.rawValue
            ])
            var completedWindows = 0
            for attempt in 1...3 {
                guard !Task.isCancelled, self.activeSessionID == sid, self.activeGuidedGroupID == gid, self.phase == .observing else { return }
                self.bleQueue.sync {
                    self.stateBox.update { s in
                        guard s.sessionID == sid, s.sessionActive, !s.cancelledGroupIDs.contains(gidStr) else { return }
                        s.activeTag = tag.rawValue; s.groupID = gidStr; s.windowID = nil; s.attemptNumber = nil
                    }
                }
                self.guidedWindow = .preparing(tag, attempt)
                do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }

                guard !Task.isCancelled, self.activeSessionID == sid, self.activeGuidedGroupID == gid, self.phase == .observing else { return }
                self.nextWindowID += 1
                let wid = self.nextWindowID
                // Atomic window_open transition serialized on bleQueue with strict sessionID + groupID ownership check
                var openedWindow = false
                self.bleQueue.sync {
                    let snap = self.stateBox.snapshot()
                    guard snap.sessionID == sid, snap.sessionActive, !snap.inBaseline, !snap.cancelledGroupIDs.contains(gidStr) else { return }
                    let tOpen = self.stateBox.elapsedNow()
                    self.stateBox.update { s in
                        s.activeTag = tag.rawValue; s.groupID = gidStr; s.windowID = wid; s.attemptNumber = attempt
                    }
                    self.writer.append([
                        "type": "window_open",
                        "elapsedSeconds": tOpen,
                        "epochSeconds": Date().timeIntervalSince1970,
                        "groupId": gidStr,
                        "keyTag": tag.rawValue,
                        "windowId": wid,
                        "attempt": attempt
                    ])
                    openedWindow = true
                }
                guard openedWindow else { return }
                self.guidedWindow = .pressing(tag, attempt)
                // No haptic for an instruction; vibration means observed data only.
                do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch {
                    self.bleQueue.sync {
                        self.stateBox.update { s in
                            if s.sessionID == sid && s.groupID == gidStr && s.windowID == wid {
                                s.windowID = nil; s.attemptNumber = nil
                            }
                        }
                    }
                    return
                }

                guard !Task.isCancelled, self.activeSessionID == sid, self.activeGuidedGroupID == gid else { return }
                // Atomic window_close transition serialized on bleQueue with strict sessionID + groupID + windowID check
                var closedWindow = false
                self.bleQueue.sync {
                    let snap = self.stateBox.snapshot()
                    guard snap.sessionID == sid, snap.groupID == gidStr, snap.windowID == wid else { return }
                    let tClose = self.stateBox.elapsedNow()
                    self.stateBox.update { s in
                        if s.sessionID == sid && s.groupID == gidStr && s.windowID == wid {
                            s.windowID = nil; s.attemptNumber = nil
                        }
                    }
                    self.writer.append([
                        "type": "window_close",
                        "elapsedSeconds": tClose,
                        "groupId": gidStr,
                        "keyTag": tag.rawValue,
                        "windowId": wid,
                        "attempt": attempt
                    ])
                    closedWindow = true
                }
                guard closedWindow else { return }
                completedWindows += 1
                if attempt < 3 {
                    self.guidedWindow = .gap(tag, attempt)
                    do { try await Task.sleep(nanoseconds: 1_200_000_000) } catch { return }
                }
            }
            if self.activeSessionID == sid, self.activeGuidedGroupID == gid, completedWindows == 3 {
                self.guidedWindow = .awaitingConfirm(tag, gid)
                // Group completion is manual procedure status, not key evidence.
            }
        }
    }

    func confirmGuidedKeyGroup() {
        guard case .awaitingConfirm(let tag, let gid) = guidedWindow, activeGuidedGroupID == gid else { return }
        let gidStr = gid.uuidString
        confirmedGroupIDs.insert(gidStr)
        writer.append([
            "type": "group_confirmed",
            "elapsedSeconds": elapsedNow(),
            "groupId": gidStr,
            "keyTag": tag.rawValue
        ])
        activeGuidedGroupID = nil
        guidedWindow = .idle
        activeTag = .idle
        stateBox.update { s in
            s.activeTag = GATTKeyTag.idle.rawValue; s.groupID = nil; s.windowID = nil; s.attemptNumber = nil
        }
    }

    func cancelGuidedKeyTest() {
        guidedTask?.cancel(); guidedTask = nil
        let sid = activeSessionID
        let cancelledGid = activeGuidedGroupID
        let cancelledTag = activeTag.rawValue
        activeGuidedGroupID = nil
        guidedWindow = .idle
        activeTag = .idle
        bleQueue.sync {
            if let gid = cancelledGid {
                let gidStr = gid.uuidString
                self.stateBox.update { s in
                    s.cancelledGroupIDs.insert(gidStr)
                    s.groupHits.removeValue(forKey: gidStr)
                    if s.sessionID == sid && s.groupID == gidStr {
                        s.activeTag = GATTKeyTag.idle.rawValue
                        s.groupID = nil; s.windowID = nil; s.attemptNumber = nil
                    }
                }
                self.writer.append([
                    "type": "group_cancelled",
                    "elapsedSeconds": self.stateBox.elapsedNow(),
                    "groupId": gidStr,
                    "keyTag": cancelledTag
                ])
            } else {
                self.stateBox.update { s in
                    if s.sessionID == sid {
                        s.activeTag = GATTKeyTag.idle.rawValue
                        s.groupID = nil; s.windowID = nil; s.attemptNumber = nil
                    }
                }
            }
        }
    }

    func stopAll(reason: String = "user_stopped") {
        guard !stopping else { return }
        stopping = true
        defer { stopping = false }

        if activeGuidedGroupID != nil { cancelGuidedKeyTest() }
        activeSessionID = UUID()
        scanTimeoutTask?.cancel(); scanTimeoutTask = nil
        connectTimeoutTask?.cancel(); connectTimeoutTask = nil
        discoveryTimeoutTask?.cancel(); discoveryTimeoutTask = nil
        sessionTimeoutTask?.cancel(); sessionTimeoutTask = nil
        baselineTimer?.invalidate(); baselineTimer = nil
        pendingServiceDiscoveries.removeAll()
        pendingSubscriptionIDs.removeAll()

        let centralRef = central
        let peripheralRef = connectedPeripheral
        let nextSessionID = activeSessionID
        connectedPeripheral = nil
        // True stop barrier: drain all already-queued bleQueue callbacks while sessionActive is STILL true,
        // then unsubscribe/disconnect and flip sessionActive=false atomically at the end of bleQueue.sync!
        bleQueue.sync {
            centralRef?.stopScan()
            if let p = peripheralRef {
                for svc in p.services ?? [] {
                    for ch in svc.characteristics ?? [] where ch.isNotifying {
                        p.setNotifyValue(false, for: ch)
                    }
                }
                p.delegate = nil
                centralRef?.cancelPeripheralConnection(p)
            }
            self.stateBox.update { s in
                s.sessionActive = false
                s.sessionID = nextSessionID
                s.windowID = nil; s.attemptNumber = nil; s.groupID = nil; s.inBaseline = false
            }
        }
        // Pull exact authoritative final counters from stateBox (guaranteed 100% match with JSONL file!)
        let finalSnap = stateBox.makeCurrentUISnapshot()
        if sessionActive {
            applyUISnapshot(finalSnap)
            let finalRecord: [String: Any] = [
                "type": "session_end",
                "elapsedSeconds": elapsedNow(),
                "reason": reason,
                "totalNotifications": finalSnap.totalNotifications,
                "candidateCount": finalSnap.candidateCount
            ]
            let commit = writer.flushAndCommit(finalRecord: finalRecord)
            exportedFileURL = commit.url
            exportedSidecarURL = commit.sidecarURL
            writeErrors = commit.writeErrors
            lastExportClean = commit.clean
            lastFileSHA256 = commit.sha256
            sessionActive = false
            stateBox.update { s in s.originUptime = 0 }
            refreshHistory()
        }
        if case .disconnected = phase { return }
        phase = .idle
    }

    func summaryJSONForWeChat() -> String {
        let box = stateBox.snapshot()
        applyUISnapshot(stateBox.makeCurrentUISnapshot())
        let subscribedChars = characteristics.filter(\.subscribed).map { ch -> [String: Any] in
            [
                "instanceId": ch.id,
                "service": ch.serviceUUID,
                "char": ch.characteristicUUID,
                "count": ch.notificationCount,
                "idleCount": ch.idleCount,
                "isIdleNoise": box.idleCharacteristicIDs.contains(ch.id),
                "lastHex": ch.lastHex
            ]
        }
        var confirmedPerKey: [String: [[String: Any]]] = [:]
        var patternToKeys: [String: Set<String>] = [:]
        for (gid, info) in box.groupHits where confirmedGroupIDs.contains(gid) && !box.cancelledGroupIDs.contains(gid) {
            for pat in info.patterns.keys { patternToKeys[pat, default: []].insert(info.keyTag) }
        }
        for (gid, info) in box.groupHits where confirmedGroupIDs.contains(gid) && !box.cancelledGroupIDs.contains(gid) {
            for (pat, attempts) in info.patterns {
                let parts = pat.split(separator: ":", maxSplits: 1)
                let inst = parts.first.map(String.init) ?? ""
                let hex = parts.count > 1 ? String(parts[1]) : ""
                let seenIdle = box.idlePayloadsByChar[inst]?.contains(hex) == true
                let otherKeys = (patternToKeys[pat] ?? []).filter { $0 != info.keyTag }.sorted()
                confirmedPerKey[info.keyTag, default: []].append([
                    "groupId": gid,
                    "pattern": pat,
                    "distinctAttemptsInGroup": attempts.count,
                    "seenInIdleOrGap": seenIdle,
                    "repeatable3x": lastExportClean && !seenIdle && attempts.count >= 3,
                    "exclusiveToKey": !seenIdle && otherKeys.isEmpty
                ])
            }
        }
        let payload: [String: Any] = [
            "tool": "NineBotTrace-GATT-0.9.38-B66",
            "note": "手机摘要仅供快速预览，最终按键映射请以导出的完整 JSONL 原件和 .sha256.json 校验文件为准。",
            "device": connectedDeviceName,
            "subscribedCount": subscribedChars.count,
            "totalNotifications": box.totalNotifications,
            "candidateButtonNotifications": box.candidateCount,
            "writeErrors": writeErrors,
            "fileComplete": lastExportClean,
            "fileSHA256": lastFileSHA256 ?? "",
            "idleNoiseCharacteristics": Array(box.idleCharacteristicIDs).sorted(),
            "confirmedGroupSummary": confirmedPerKey,
            "characteristics": subscribedChars
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    // MARK: - CBCentralManagerDelegate (runs on bleQueue)

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restoredPeripherals = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
        guard let peripheral = restoredPeripherals.first else { return }
        let sid = UUID()
        let deviceName = peripheral.name ?? "已恢复车辆(\(peripheral.identifier.uuidString.prefix(6)))"
        let pState = peripheral.state
        let services = peripheral.services ?? []

        // Synchronously open file, activate stateBox, and record session_start + restoration_gap on bleQueue
        // BEFORE setting peripheral.delegate = self so immediate restored callbacks are never dropped.
        let opened = writer.openSessionFile(prefix: "ninebot-gatt-restored")
        guard opened else {
            Task { @MainActor [weak self] in
                self?.phase = .disconnected("后台恢复后无法创建续写日志，请检查存储空间")
            }
            return
        }

        var restoredChars: [GATTCharacteristicState] = []
        var restoredObjects: [ObjectIdentifier: CBCharacteristic] = [:]
        var instanceMap: [ObjectIdentifier: String] = [:]
        var restoredSubCount = 0
        var subRecords: [[String: Any]] = []
        var uuidCounts: [String: Int] = [:]

        for svc in services {
            let svcID = svc.uuid.uuidString
            for ch in svc.characteristics ?? [] {
                let notify = ch.properties.contains(.notify)
                let indicate = ch.properties.contains(.indicate)
                guard notify || indicate else { continue }
                let oid = ObjectIdentifier(ch)
                let key = "\(svcID)/\(ch.uuid.uuidString)"
                let idx = (uuidCounts[key] ?? 0) + 1
                uuidCounts[key] = idx
                let instID = "\(key)#\(idx)"
                restoredObjects[oid] = ch
                instanceMap[oid] = instID
                let isSub = ch.isNotifying
                if isSub { restoredSubCount += 1 }
                restoredChars.append(GATTCharacteristicState(
                    id: instID, objectID: oid, serviceUUID: svcID, characteristicUUID: ch.uuid.uuidString,
                    instanceIndex: idx, supportsNotify: notify, supportsIndicate: indicate,
                    selected: isSub, subscribed: isSub, errorMessage: nil
                ))
                if isSub {
                    subRecords.append([
                        "type": "subscription",
                        "elapsedSeconds": 0.0,
                        "charInstanceId": instID,
                        "serviceUUID": svcID,
                        "characteristicUUID": ch.uuid.uuidString,
                        "subscribed": true,
                        "restored": true
                    ])
                }
            }
        }

        stateBox.update { s in
            s = GATTWindowSnapshot()
            s.sessionID = sid
            s.sessionActive = true
            s.originUptime = ProcessInfo.processInfo.systemUptime
            s.inBaseline = false
            s.activeTag = GATTKeyTag.idle.rawValue
            s.instanceByObject = instanceMap
        }
        writer.append([
            "type": "session_start",
            "tool": "NineBotTrace-GATT-0.9.38-B66",
            "candidateRevision": "MultiEndpoint-r9-stability",
            "epochSeconds": Date().timeIntervalSince1970,
            "deviceName": deviceName,
            "restored": true,
            "readOnly": true
        ])
        writer.append([
            "type": "restoration_gap",
            "elapsedSeconds": stateBox.elapsedNow(),
            "epochSeconds": Date().timeIntervalSince1970,
            "restoredPeripheralCount": restoredPeripherals.count,
            "restoredSubscribedCount": restoredSubCount,
            "peripheralState": pState.rawValue,
            "note": "App relaunched via CoreBluetooth state restoration; traffic during suspension may be incomplete."
        ])
        for rec in subRecords { writer.append(rec) }

        // Only bind peripheral delegate AFTER sessionActive, instanceMap, and session_start are live!
        peripheral.delegate = self

        let finalChars = restoredChars
        let finalObjects = restoredObjects
        let finalSubCount = restoredSubCount
        let needsDiscovery = services.isEmpty
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activeSessionID = sid
            self.connectedPeripheral = peripheral
            self.connectedDeviceName = deviceName
            self.characteristics = finalChars
            self.characteristicObjects = finalObjects
            self.candidateSamples.removeAll()
            self.confirmedGroupIDs.removeAll()
            self.totalNotifications = 0
            self.candidateCount = 0
            self.liveMarker = "未标记"
            self.liveDashboardMode = "unknown"
            self.markerNotificationCount = 0
            self.lastNotificationElapsed = nil
            self.lastHapticUptime = 0
            self.writeErrors = 0
            self.lastExportClean = false
            self.sessionActive = true
            self.restorationNotice = "系统已从后台恢复蓝牙连接（接管 \(finalSubCount) 个已订阅特征值）；挂起期间可能存在数据缺口，建议先点「重测 20 秒静置基线」再继续测试。"
            // Arm the exact same lifecycle timeouts as a normal session
            self.armSessionTimeout(sessionID: sid)
            if pState == .connecting {
                self.phase = .connecting
                self.armConnectTimeout(sessionID: sid)
            } else if needsDiscovery {
                self.phase = .discovering
                self.armDiscoveryTimeout(sessionID: sid)
                self.bleQueue.async { peripheral.discoverServices(nil) }
            } else if finalSubCount > 0 {
                self.startBaselineAfterRestoration()
            } else if finalChars.isEmpty {
                self.phase = .discovering
                self.armDiscoveryTimeout(sessionID: sid)
                self.bleQueue.async { peripheral.discoverServices(nil) }
            } else {
                self.phase = .readyToSubscribe
            }
        }
    }

    private func startBaselineAfterRestoration() {
        phase = .observing
        startBaselineWindow()
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch state {
            case .poweredOn:
                self.bluetoothStateText = "蓝牙已就绪"
                if self.phase == .scanning { self.beginScanningAndRetrieveConnected() }
            case .poweredOff:
                self.bluetoothStateText = "手机蓝牙已关闭"
                if self.phase != .idle {
                    self.phase = .disconnected("手机蓝牙已关闭，采集已安全停止")
                    self.stopAll(reason: "bluetooth_powered_off")
                }
            case .resetting:
                self.bluetoothStateText = "蓝牙正在重置"
                if self.phase != .idle {
                    self.phase = .disconnected("系统蓝牙发生重置，采集已安全保存并停止")
                    self.stopAll(reason: "bluetooth_resetting")
                }
            case .unauthorized:
                self.bluetoothStateText = "未授予蓝牙权限"
                self.phase = .disconnected("请在系统设置中允许蓝牙权限")
                self.stopAll(reason: "bluetooth_unauthorized")
            case .unsupported:
                self.bluetoothStateText = "设备不支持 BLE"
                if self.phase != .idle { self.phase = .disconnected("此设备不支持 BLE 采集"); self.stopAll(reason: "bluetooth_unsupported") }
            default:
                self.bluetoothStateText = "蓝牙初始化中…"
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let uuids = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []).map(\.uuidString)
        let rssiVal = RSSI.intValue
        Task { @MainActor [weak self] in
            guard let self, self.phase == .scanning else { return }
            let upper = localName.uppercased()
            let likely = upper.contains("NINEBOT") || upper.contains("SEGWAY") || upper.contains("MMAX") || upper.contains("NB")
                || uuids.contains(where: { $0.uppercased().hasPrefix("6E400001") })
            guard !localName.isEmpty || likely || !uuids.isEmpty || (rssiVal >= -75 && rssiVal < 0) else { return }
            self.peripherals[peripheral.identifier] = peripheral
            let displayName = localName.isEmpty ? "未命名近距离设备(\(peripheral.identifier.uuidString.prefix(6)))" : localName
            let item = GATTDiscoveredDevice(
                id: peripheral.identifier,
                name: displayName,
                rssi: rssiVal,
                isLikelyNinebot: likely,
                isSystemConnected: false,
                serviceUUIDs: uuids
            )
            if let idx = self.devices.firstIndex(where: { $0.id == item.id }) {
                self.devices[idx] = item
            } else if self.devices.count < 80 {
                self.devices.append(item)
            }
            self.devices.sort { lhs, rhs in
                if lhs.isLikelyNinebot != rhs.isLikelyNinebot { return lhs.isLikelyNinebot }
                if lhs.isSystemConnected != rhs.isSystemConnected { return lhs.isSystemConnected }
                return lhs.rssi > rhs.rssi
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let elapsed = stateBox.elapsedNow()
        Task { @MainActor [weak self] in
            guard let self, self.connectedPeripheral === peripheral, self.phase == .connecting else { return }
            self.connectTimeoutTask?.cancel(); self.connectTimeoutTask = nil
            let sid = self.activeSessionID
            self.phase = .discovering
            self.writer.append(["type": "connected", "elapsedSeconds": elapsed])
            self.bleQueue.async { peripheral.discoverServices(nil) }

            self.armSessionTimeout(sessionID: sid)
            self.armDiscoveryTimeout(sessionID: sid)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let msg = error?.localizedDescription ?? "连接失败"
        let elapsed = stateBox.elapsedNow()
        Task { @MainActor [weak self] in
            guard let self, self.connectedPeripheral === peripheral else { return }
            self.writer.append(["type": "connect_failed", "elapsedSeconds": elapsed, "error": msg])
            self.phase = .disconnected("连接失败：\(msg)")
            self.stopAll(reason: "connect_failed")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let msg = error?.localizedDescription ?? "设备已断开"
        Task { @MainActor [weak self] in
            guard let self, self.connectedPeripheral === peripheral else { return }
            self.phase = .disconnected("蓝牙已断开：\(msg)")
            self.stopAll(reason: "disconnected")
        }
    }

    // MARK: - CBPeripheralDelegate (runs on bleQueue)

    // Service cache invalidation is a coverage boundary, not a normal packet.
    // Do not keep using characteristic objects from a changed database.
    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        let snapshot = stateBox.snapshot()
        guard snapshot.sessionActive else { return }
        let sid = snapshot.sessionID
        let serviceIDs = invalidatedServices.map { $0.uuid.uuidString }
        let elapsed = stateBox.elapsedNow()
        // Close data acceptance immediately on the Bluetooth callback queue.
        // The controller's final-save path remains responsible for the close record.
        stateBox.update { state in
            if state.sessionID == sid { state.sessionActive = false }
        }
        writer.append(["type": "gatt_services_invalidated", "elapsedSeconds": elapsed,
                       "serviceUUIDs": Array(serviceIDs.prefix(256)), "invalidatedCount": serviceIDs.count])
        Task { @MainActor [weak self] in
            guard let self, self.sessionActive, self.activeSessionID == sid,
                  self.connectedPeripheral === peripheral else { return }
            self.phase = .disconnected("仪表蓝牙服务已变化；已结束本轮，请重新连接")
            self.stopAll(reason: "gatt_services_invalidated")
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        let errText = error?.localizedDescription
        let snapshot = stateBox.snapshot()
        guard snapshot.sessionActive else { return }
        let sid = snapshot.sessionID
        let elapsed = stateBox.elapsedNow()
        Task { @MainActor [weak self] in
            guard let self, self.sessionActive, self.activeSessionID == sid, self.stateBox.snapshot().sessionActive,
                  self.connectedPeripheral === peripheral, self.phase == .discovering else { return }
            if let errText {
                self.writer.append(["type": "discover_services_error", "elapsedSeconds": elapsed, "error": errText])
            }
            if services.isEmpty {
                self.finishDiscoveryPhase()
                return
            }
            self.pendingServiceDiscoveries = Set(services.map(ObjectIdentifier.init))
            self.bleQueue.async {
                for service in services { peripheral.discoverCharacteristics(nil, for: service) }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let svcID = service.uuid.uuidString
        let svcObjID = ObjectIdentifier(service)
        let chars = service.characteristics ?? []
        let errText = error?.localizedDescription
        let snapshot = stateBox.snapshot()
        guard snapshot.sessionActive else { return }
        let sid = snapshot.sessionID
        let elapsed = stateBox.elapsedNow()
        Task { @MainActor [weak self] in
            guard let self, self.sessionActive, self.activeSessionID == sid, self.stateBox.snapshot().sessionActive,
                  self.connectedPeripheral === peripheral, self.phase == .discovering,
                  self.pendingServiceDiscoveries.contains(svcObjID) else { return }
            if let errText {
                self.writer.append(["type": "discover_chars_error", "elapsedSeconds": elapsed, "serviceUUID": svcID, "error": errText])
            }
            // Metadata of already discovered characteristics, including non-notifiable Report Maps.
            // No value read, descriptor read, pairing attempt or additional write is performed.
            self.writer.append(["type": "gatt_service_inventory", "elapsedSeconds": elapsed,
                                "serviceUUID": svcID, "characteristicsDiscovered": chars.count,
                                "discoveryError": errText ?? ""])
            for (position, ch) in chars.enumerated() {
                let notify = ch.properties.contains(.notify)
                let indicate = ch.properties.contains(.indicate)
                self.writer.append(["type": "gatt_characteristic_inventory", "elapsedSeconds": elapsed,
                                    "serviceUUID": svcID, "characteristicUUID": ch.uuid.uuidString,
                                    "serviceCallbackPosition": position, "propertiesRaw": Int(ch.properties.rawValue),
                                    "readable": ch.properties.contains(.read), "notify": notify, "indicate": indicate,
                                    "alreadyNotifying": ch.isNotifying, "valueRead": false])
                guard notify || indicate else { continue }
                let oid = ObjectIdentifier(ch)
                guard self.characteristicObjects[oid] == nil else { continue }
                let existingCount = self.characteristics.filter { $0.serviceUUID == svcID && $0.characteristicUUID == ch.uuid.uuidString }.count
                let idx = existingCount + 1
                let instanceID = "\(svcID)/\(ch.uuid.uuidString)#\(idx)"
                self.characteristicObjects[oid] = ch
                self.stateBox.update { s in s.instanceByObject[oid] = instanceID }
                self.characteristics.append(GATTCharacteristicState(
                    id: instanceID,
                    objectID: oid,
                    serviceUUID: svcID,
                    characteristicUUID: ch.uuid.uuidString,
                    instanceIndex: idx,
                    supportsNotify: notify,
                    supportsIndicate: indicate,
                    selected: false,
                    subscribed: false,
                    errorMessage: nil
                ))
            }
            self.pendingServiceDiscoveries.remove(svcObjID)
            if self.pendingServiceDiscoveries.isEmpty {
                self.finishDiscoveryPhase()
            }
        }
    }

    private func finishDiscoveryPhase() {
        discoveryTimeoutTask?.cancel(); discoveryTimeoutTask = nil
        if characteristics.isEmpty {
            writer.append(["type": "no_notify_characteristics", "elapsedSeconds": elapsedNow()])
            phase = .disconnected("未发现任何支持通知(Notify/Indicate)的特征值")
            stopAll(reason: "no_notify_characteristics")
        } else {
            phase = .readyToSubscribe
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let oid = ObjectIdentifier(characteristic)
        let svcID = characteristic.service?.uuid.uuidString ?? "unknown"
        let charID = characteristic.uuid.uuidString
        let isNotifying = characteristic.isNotifying
        let errMsg = error?.localizedDescription
        let snapshot = stateBox.snapshot()
        guard snapshot.sessionActive, let instID = snapshot.instanceByObject[oid] else { return }
        let sid = snapshot.sessionID
        let elapsed = stateBox.elapsedNow()
        writer.append([
            "type": "subscription",
            "elapsedSeconds": elapsed,
            "charInstanceId": instID,
            "serviceUUID": svcID,
            "characteristicUUID": charID,
            "subscribed": isNotifying,
            "error": errMsg ?? ""
        ])
        Task { @MainActor [weak self] in
            guard let self, self.connectedPeripheral === peripheral, self.sessionActive, self.activeSessionID == sid else { return }
            if let idx = self.characteristics.firstIndex(where: { $0.objectID == oid }) {
                self.characteristics[idx].subscribed = isNotifying
                self.characteristics[idx].errorMessage = errMsg
            }
            if self.phase == .subscribing {
                self.pendingSubscriptionIDs.remove(oid)
                if self.pendingSubscriptionIDs.isEmpty { self.finishSubscriptionPhase() }
            } else if self.sessionActive && !self.characteristics.contains(where: { $0.subscribed }) {
                // An established notification channel can be lost after setup.
                switch self.phase {
                case .baseline, .observing:
                    self.writer.append(["type": "subscription_coverage_lost", "elapsedSeconds": elapsed])
                    self.phase = .disconnected("全部通知订阅已停止；已保留本轮数据，请重新连接")
                    self.stopAll(reason: "subscription_coverage_lost")
                default: break
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let oid = ObjectIdentifier(characteristic)
        let svcID = characteristic.service?.uuid.uuidString ?? "unknown"
        let charID = characteristic.uuid.uuidString
        let snap = stateBox.snapshot()
        guard snap.sessionActive, let instID = snap.instanceByObject[oid] else { return }
        if let error {
            writer.append([
                "type": "notification_error",
                "elapsedSeconds": stateBox.elapsedNow(),
                "charInstanceId": instID,
                "serviceUUID": svcID,
                "characteristicUUID": charID,
                "error": error.localizedDescription
            ])
            return
        }
        guard let data = characteristic.value, !data.isEmpty else {
            writer.append([
                "type": "notification_empty",
                "elapsedSeconds": stateBox.elapsedNow(),
                "charInstanceId": instID,
                "serviceUUID": svcID,
                "characteristicUUID": charID
            ])
            return
        }
        // Encode, count, and enqueue JSONL entirely on bleQueue — MainActor is woken at most 4Hz!
        let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        let b64 = data.base64EncodedString()
        let byteCount = data.count
        let epoch = Date().timeIntervalSince1970
        guard let ingested = stateBox.ingestNotification(
            oid: oid,
            expectedSessionID: snap.sessionID,
            svcID: svcID,
            charID: charID,
            hex: hex,
            b64: b64,
            byteCount: byteCount,
            epoch: epoch,
            maxSeconds: Self.maxSessionSeconds,
            maxCount: Self.maxNotificationCount
        ) else { return }
        writer.append(ingested.record)

        if let uiSnap = ingested.uiSnapshot {
            Task { @MainActor [weak self] in
                guard let self, self.connectedPeripheral === peripheral, self.activeSessionID == uiSnap.sessionID, self.sessionActive else { return }
                self.publishLiveSnapshot(uiSnap)
                if uiSnap.budgetReached {
                    self.phase = .disconnected("已达到单次采集上限（10分钟或2万条），数据已安全保存")
                    self.stopAll(reason: "budget_limit_reached")
                }
            }
        }
    }
}

struct GATTHandlebarLabView: View {
    @ObservedObject private var controller = GATTObservationController.shared
    @State private var copyFeedback = ""
    @State private var showCharacteristics = false
    @State private var showHistory = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Label("停车 · 单独进行蓝牙实验", systemImage: "parkingsign.circle").font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("连接说明") { guideCard }
                TraceUXGuide(title: phaseGuideTitle, detail: phaseGuideDetail,
                             symbol: phaseGuideSymbol, tint: phaseGuideTint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("gatt.next")
                statusAndActionsCard
                if controller.phase == .scanning || (controller.phase == .idle && !controller.devices.isEmpty) {
                    deviceListCard
                }
                if controller.phase == .readyToSubscribe {
                    confirmSubscriptionCard
                }
                if controller.phase == .observing || isBaselinePhase {
                    liveNotificationCard
                    DisclosureGroup("高级逐键定时对照（可选）") { guidedKeyPadCard }
                    DisclosureGroup("原始数据详情") {
                        candidateFeedCard
                        characteristicsDisclosure
                    }
                }
                if !controller.savedHistoryFiles.isEmpty {
                    historyFilesDisclosure
                }
                if !copyFeedback.isEmpty {
                    Text(copyFeedback).font(.caption).foregroundStyle(.green).multilineTextAlignment(.center)
                }
            }
            .padding(16)
        }
        .background(TraceAppearance.canvas)
        .navigationTitle("GATT 通知采集")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { controller.refreshHistory() }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in controller.refreshLiveFeedback() }
        .onChange(of: phaseStep) { old, new in
            guard old != new else { return }
            if new == 7 { TraceUXFeedback.step() }
            else if new == 4 || new == 6 { TraceUXFeedback.step() }
            else if new == 8 && controller.writeErrors > 0 { TraceUXFeedback.issue() }
        }
        .onChange(of: controller.lastExportClean) { _, clean in if clean { TraceUXFeedback.saved() } }
        .onChange(of: controller.totalNotifications) { old, new in
            if old == 0 && new > 0 && !controller.rawNotificationHaptics { TraceUXFeedback.data() }
        }
        .onDisappear { controller.stopAll(reason: "view_disappeared") }
    }

    private var phaseStep: Int {
        switch controller.phase {
        case .idle: return 0
        case .scanning: return 1
        case .connecting: return 2
        case .discovering: return 3
        case .readyToSubscribe: return 4
        case .subscribing: return 5
        case .baseline: return 6
        case .observing: return 7
        case .disconnected: return 8
        }
    }
    private var phaseGuideTitle: String {
        switch phaseStep {
        case 0: return controller.lastExportClean ? "本轮已保存" : "1 · 搜索自己的车辆"
        case 1: return "1 · 选择车辆"
        case 2, 3: return "2 · 准备通知通道"
        case 4: return "2 · 确认订阅范围"
        case 5: return "2 · 等待订阅回应"
        case 6: return "3 · 静置对照"
        case 7: return "4 · 操作车把"
        default: return controller.lastExportClean ? "记录已保存" : "检查本轮状态"
        }
    }
    private var phaseGuideDetail: String {
        switch phaseStep {
        case 0: return controller.lastExportClean ? "原件与校验文件已就绪。先分享，再开始新一轮。" : "停车通电，结束其他车辆连接实验后开始。"
        case 1: return "在下方选择已确认属于自己的设备。"
        case 2, 3: return "正在准备，无需重复点击搜索。"
        case 4: return "勾选获准观察的通知特征，再确认。"
        case 5: return "等待车辆确认；失败会显示原因。"
        case 6: return "保持不操作，倒计时结束会自动进入采集。"
        case 7: return controller.totalNotifications == 0 ? "订阅不等于有信号。先按确认键，再按返回键。" : "已收到原始通知，不等于识别按键。完成本轮后断开并保存。"
        default: return controller.lastExportClean ? "分享原件与校验文件，供联合分析。" : "查看下方原因；有原件先导出，再重新搜索。"
        }
    }
    private var phaseGuideSymbol: String { (phaseStep == 0 && controller.lastExportClean) ? "checkmark.circle.fill" : phaseStep == 8 ? (controller.lastExportClean ? "checkmark.circle.fill" : "exclamationmark.circle") : phaseStep == 7 ? "waveform" : "arrow.right.circle.fill" }
    private var phaseGuideTint: Color { (phaseStep == 0 && controller.lastExportClean) ? .green : phaseStep == 8 ? (controller.lastExportClean ? .green : .orange) : .blue }
    private var isBaselinePhase: Bool {
        if case .baseline = controller.phase { return true }
        return false
    }

    private var guideCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("只读 GATT 通知观察 · 与公开输入分开采集")
                .font(.subheadline.weight(.semibold))
            Text("1. 先上滑彻底关掉「九号出行」后台（也别开 NineBotPlay），车子停车通电，点「搜索车辆」并点选你的九号车。")
                .font(.caption).foregroundStyle(.secondary)
            Text("2. 发现特征值后点「全选公开特征值」→「确认订阅并开始 20 秒静置」，期间手不要碰车把（满 5 秒可按需提前结束）。")
                .font(.caption).foregroundStyle(.secondary)
            Text("3. 静置后自由标记并操作确认键、返回键。收到原始通知会增加计数；可选短震提示。普通业务通知不等于按键。完成后断开保存并导出原件与校验。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var statusAndActionsCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(phaseTitle).font(.headline)
                    Text("蓝牙：\(controller.bluetoothStateText) · 总通知 \(controller.totalNotifications) · 疑似按键 \(controller.candidateCount)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            if isBaselinePhase && controller.baselineElapsed >= GATTObservationController.minEarlyFinishBaselineSeconds {
                Button("已静置 \(controller.baselineElapsed) 秒，提前进入按键测试") {
                    controller.finishBaselineEarly()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
            }
            if let notice = controller.restorationNotice {
                Text(notice)
                    .font(.caption2).foregroundStyle(.blue).frame(maxWidth: .infinity, alignment: .leading)
            }
            if controller.writeErrors > 0 {
                Text("警告：文件写入或校验出现 \(controller.writeErrors) 次异常，已隔离为不完整文件（.incomplete.tmp），请勿当作完整证据。")
                    .font(.caption2).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button {
                    copyFeedback = ""
                    controller.startScan()
                } label: {
                    Label(controller.phase == .scanning ? "搜索中…" : "搜索车辆", systemImage: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(![0, 8].contains(phaseStep))
                .accessibilityIdentifier("gatt.search")

                if ![0, 8].contains(phaseStep) {
                    Button(role: .destructive) {
                        controller.stopAll(reason: "user_stopped")
                    } label: {
                        Text(phaseStep == 1 ? "停止搜索" : "断开并保存")
                    }
                    .buttonStyle(.bordered)
                }
            }
            if controller.totalNotifications > 0 || !controller.exportBundleURLs.isEmpty {
                VStack(spacing: 8) {
                    Button {
                        guard controller.phase == .idle || isDisconnected else { return }
                        let text = controller.summaryJSONForWeChat()
                        UIPasteboard.general.string = text
                        copyFeedback = controller.lastExportClean
                            ? "原件与校验文件已验证落盘并复制预览摘要（\(text.count) 字符），请点右侧「导出原件与校验」一并发送。"
                            : "原始数据已保留，但完整性校验失败；已复制摘要，可直接点右侧导出原始文件排查。"
                    } label: {
                        Label("复制预览摘要", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TraceAppearance.accent)
                    .disabled(![0, 8].contains(phaseStep))

                    if !controller.exportBundleURLs.isEmpty, controller.phase == .idle || isDisconnected {
                        ShareLink(items: controller.exportBundleURLs) {
                            Label("导出原件与校验", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                if controller.exportedFileURL != nil, !controller.lastExportClean, controller.phase == .idle || isDisconnected {
                    Text("原始数据已保留，但完整性校验失败（可直接点上方「导出原件与校验」导出原始文件排查）。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var isDisconnected: Bool {
        if case .disconnected = controller.phase { return true }
        return false
    }

    private var phaseTitle: String {
        switch controller.phase {
        case .idle: return "准备就绪"
        case .scanning: return "正在搜索附近车辆…"
        case .connecting: return "正在连接 \(controller.connectedDeviceName)（12秒超时保护）…"
        case .discovering: return "正在发现蓝牙服务与特征值…"
        case .readyToSubscribe: return "已发现 \(controller.characteristics.count) 个可通知特征值，请勾选确认"
        case .subscribing: return "正在等待车辆确认订阅…"
        case .baseline(let sec): return "订阅已确认 · 静置过滤噪音中（还剩 \(sec) 秒，请勿按键）"
        case .observing: return controller.totalNotifications == 0 ? "已订阅 · 尚无通知" : "已收到原始通知 · 可自由观察"
        case .disconnected(let reason): return reason
        }
    }

    private var confirmSubscriptionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选择要只读订阅的特征值（\(controller.characteristics.filter(\.selected).count)/\(controller.characteristics.count)）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            HStack(spacing: 8) {
                Button("全选公开特征值") { controller.setAllCharacteristicsSelected(true) }
                    .font(.caption.weight(.semibold)).buttonStyle(.bordered)
                Button("全部取消") { controller.setAllCharacteristicsSelected(false) }
                    .font(.caption).buttonStyle(.bordered)
            }
            Text("默认未勾选；订阅通知会写入标准 CCCD 配置，可能短暂影响九号出行连接，测完点「断开并保存」即可恢复。")
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(controller.characteristics) { ch in
                Button {
                    controller.toggleCharacteristicSelection(ch.id)
                } label: {
                    HStack {
                        Image(systemName: ch.selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(ch.selected ? .blue : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ch.id).font(.system(.caption2, design: .monospaced).weight(.semibold))
                            Text("\(ch.supportsNotify ? "Notify " : "")\(ch.supportsIndicate ? "Indicate" : "")")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(8)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Button {
                controller.confirmAndSubscribeSelected()
            } label: {
                Text("确认订阅已选特征值并开始 20 秒静置")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!controller.characteristics.contains(where: \.selected))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var deviceListCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("点选你的九号车辆（含系统已连外设与近距离设备）").font(.subheadline.weight(.semibold))
            if controller.devices.isEmpty {
                Text("暂未发现设备，请确认车辆已通电且已彻底关闭「九号出行」后台。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(controller.devices) { device in
                    Button {
                        controller.connect(device: device)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(device.name).font(.subheadline.weight(.semibold))
                                    if device.isLikelyNinebot {
                                        Text("疑似九号").font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.15), in: Capsule())
                                    }
                                    if device.isSystemConnected {
                                        Text("系统已连").font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.green.opacity(0.15), in: Capsule())
                                    }
                                }
                                Text(device.isSystemConnected ? "来自系统已连接外设列表" : "RSSI \(device.rssi) dBm")
                                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer()
                            Text("连接").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                        }
                        .padding(10)
                        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var guidedBannerText: String? {
        switch controller.guidedWindow {
        case .idle: return nil
        case .preparing(let tag, let n): return "第 \(n)/3 次准备：请勿按键（即将测试「\(tag.rawValue)」）"
        case .pressing(let tag, let n): return "第 \(n)/3 次：现在按车把「\(tag.rawValue)」一次并松开！"
        case .gap(_, let n): return "第 \(n)/3 次结束，松开等待下一次提示…"
        case .awaitingConfirm(let tag, _): return "「\(tag.rawValue)」三次提示已结束，你实际按完了吗？"
        }
    }

    private var isPressingNow: Bool {
        if case .pressing = controller.guidedWindow { return true }
        return false
    }

    private var isAwaitingConfirm: Bool {
        if case .awaitingConfirm = controller.guidedWindow { return true }
        return false
    }

    private var liveNotificationCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("实时 GATT 原始数据").font(.headline)
            Text("通知 \(controller.totalNotifications) · 订阅 \(controller.characteristics.filter(\.subscribed).count)")
                .font(.title2.monospacedDigit().bold())
                .foregroundStyle(controller.totalNotifications == 0 ? Color.orange : Color.green)
            if let elapsed = controller.lastNotificationElapsed {
                Text("最近通知：采集 +\(elapsed, specifier: "%.2f") 秒").font(.caption)
            } else { Text("尚未收到非空通知。订阅成功不代表有数据，也不代表返回键走 GATT。").font(.caption).foregroundStyle(.orange) }
            let titles = ["baseline":"无操作", "knownKey":"已知键", "physicalBack":"返回键", "observationChange":"观察模式改变"]
            Menu {
                ForEach(ReturnLabDashboardMode.allCases) { entry in
                    Button(entry.title) { controller.setLiveDashboardMode(entry.rawValue) }
                }
            } label: {
                Label("仪表画面：\((ReturnLabDashboardMode(rawValue: controller.liveDashboardMode) ?? .unknown).title)", systemImage: "display")
            }.disabled(isBaselinePhase || controller.guidedWindow != .idle)
            Text("操作标记：\(titles[controller.liveMarker] ?? controller.liveMarker) · 标记后通知 \(max(0, controller.totalNotifications - controller.markerNotificationCount))")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("无操作") { controller.markLiveObservation("baseline") }
                Button("已知键") { controller.markLiveObservation("knownKey") }
                Button("返回键") { controller.markLiveObservation("physicalBack") }
            }.buttonStyle(.bordered).disabled(isBaselinePhase || controller.guidedWindow != .idle)
            Toggle("原始通知 / 候选短震（限频，可关闭）", isOn: $controller.rawNotificationHaptics).font(.subheadline)
            Text("启用反馈时首条通知短震；可开启后续限频震动。通知不是已确认按键。蓝色为操作指引。")
                .font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var guidedKeyPadCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("逐键三次独立窗口测试").font(.subheadline.weight(.semibold))
                Spacer()
                Button("重测 20 秒静置基线") { controller.startBaselineWindow() }
                    .font(.caption).disabled(controller.guidedWindow != .idle)
            }
            if let banner = guidedBannerText {
                Text(banner)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(10)
                    .background(isPressingNow ? Color.green.opacity(0.22) : Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 10) {
                    if isAwaitingConfirm {
                        Button("确认已按完三次") { controller.confirmGuidedKeyGroup() }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("取消本组 / 没按完整") { controller.cancelGuidedKeyTest() }
                        .font(.caption).buttonStyle(.bordered)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach([GATTKeyTag.up, .down, .left, .right, .enter, .back], id: \.self) { tag in
                    Button {
                        controller.startGuidedKeyTest(tag)
                    } label: {
                        Text(tag.rawValue)
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 42)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.activeTag == tag ? .blue : .gray)
                    .disabled(isBaselinePhase || controller.guidedWindow != .idle)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var candidateFeedCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("实时捕获的疑似车把按键变化").font(.subheadline.weight(.semibold))
            if controller.candidateSamples.isEmpty {
                Text(isBaselinePhase ? "静置基线记录中（全部原始通知均会完整写入原件）…" : "暂未捕获到非基线变化；可能原因包括尚未按键、特征值需车辆鉴权、或车把走其他通道（请结合系统蓝牙日志确认）。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(controller.candidateSamples.prefix(15)) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("[\(s.keyTag)\(s.attemptNumber.map { " #\($0)" } ?? "")] \(s.charInstanceID)")
                                .font(.caption.weight(.semibold)).foregroundStyle(.green)
                            Spacer()
                            Text("+\(s.elapsedSeconds, specifier: "%.2f")s")
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text(s.hex)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var characteristicsDisclosure: some View {
        DisclosureGroup("特征值订阅明细（\(controller.characteristics.filter(\.subscribed).count)/\(controller.characteristics.count)）", isExpanded: $showCharacteristics) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(controller.characteristics) { ch in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ch.id).font(.system(.caption2, design: .monospaced).weight(.semibold))
                        Text("状态：\(ch.subscribed ? "已订阅" : (ch.errorMessage ?? "未订阅")) · 通知 \(ch.notificationCount) 次（静置 \(ch.idleCount) 次）")
                            .font(.caption2).foregroundStyle(.secondary)
                        if !ch.lastHex.isEmpty {
                            Text("最近：\(ch.lastHex)").font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.top, 6)
        }
        .font(.caption)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var historyFilesDisclosure: some View {
        DisclosureGroup("历史 GATT 原件与异常恢复（\(controller.savedHistoryFiles.count) 份）", isExpanded: $showHistory) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(controller.savedHistoryFiles) { file in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).font(.caption2.monospaced())
                            HStack(spacing: 6) {
                                Text(ByteCountFormatter.string(fromByteCount: file.byteSize, countStyle: .file))
                                    .font(.caption2).foregroundStyle(.secondary)
                                if file.isIncomplete {
                                    Text("异常残留（可恢复导出）").font(.caption2).foregroundStyle(.orange)
                                } else if file.sidecarURL != nil {
                                    Text("含 SHA-256 校验").font(.caption2).foregroundStyle(.green)
                                }
                            }
                        }
                        Spacer()
                        ShareLink(items: file.exportURLs) {
                            Label("导出", systemImage: "square.and.arrow.up").font(.caption2)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(.caption)
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
