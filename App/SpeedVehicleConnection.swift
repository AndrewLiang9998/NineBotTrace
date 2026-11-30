import Foundation
import SwiftUI
import CoreBluetooth
import Combine
import UIKit

// Independent foreground-only owner. Uses existing Play V2 framing/crypto and
// write-ahead Keychain records, NOT its navigation wake or arbitrary writes.
@MainActor final class SpeedVehicleConnection: NSObject, ObservableObject {
    static let shared = SpeedVehicleConnection()
    static var radioInUse: Bool { shared.claimed || shared.saving }
    enum Phase: Equatable {
        case idle, scanning, choose, connecting, needsPairing, pairing, pressP, ready, preparingSensors, sensorReview, benchmarking, rideReady, riding, saving, finished, failed
    }
    struct Candidate: Identifiable {
        let id: UUID
        let name: String
        let signal: Int
        let model: UInt16?
        let version: UInt8?
        let serialHint: Data?
    }
    private struct Remembered: Codable {
        let id: UUID
        let name: String
        let serial: Data
        let model: UInt16?
        let version: UInt8?
    }
    private enum Handshake { case none, discover, subscribe, pre, pair, auth, verified }
    private static let service = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let txUUID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let rxUUID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    private let store = NinebotVehicleKeyStore()
    private let sensors = SpeedSensorCollector()
    private let rememberedKey = "trace.speed.verifiedVehicle.v1"
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = "停车通电，退出其他车辆蓝牙应用。"
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var vehicleName = ""
    @Published private(set) var latestSpeed: Double?
    @Published private(set) var effectiveHz: Double = 0
    @Published private(set) var speedCount = 0
    @Published private(set) var motionCount = 0
    @Published private(set) var gpsCount = 0
    @Published private(set) var progress: Double = 0
    @Published private(set) var rateLabel = ""
    @Published private(set) var exportURL: URL?
    @Published private(set) var connectionOnly = false
    @Published private(set) var claimed = false
    @Published private(set) var savedHz: Int?
    @Published private(set) var reportIncomplete = false
    @Published private(set) var canRetry = false
    @Published private(set) var sensorHint = ""
    @Published private(set) var resultHint = ""
    @Published private(set) var rideSecondsLeft = 180
    @Published private(set) var linkStep = 0 // actual completed connection milestones, 0...5
    @Published private(set) var liveFeedback = SpeedLiveFeedback()
    @Published private(set) var streamMetrics = SpeedStreamMetrics()
    @Published private(set) var rawAccelerometer = SpeedLiveSignal()
    @Published private(set) var rawGyroscope = SpeedLiveSignal()
    @Published private(set) var barometer = SpeedLiveSignal()
    @Published private(set) var motionGuidance = ""
    @Published private(set) var auxiliaryValues: [UInt8: Double] = [:]
    private var liveVehicle = SpeedLiveAccumulator()
    private var livePower = SpeedLiveAccumulator()
    private var liveRequests = 0
    private var liveTimeouts = 0
    private var liveLatency: Double?
    private var liveIntegrityBaseline = 0
    var rideInProgress: Bool { rideHasStarted && !stopRequested }
    var radioReleasePending: Bool { stopRequested && claimed }
    var finalCounts: SpeedFinalCounts? { finishedReport.map(SpeedFinalCounts.calculate) }
    var benchmarkHint: String {
        guard let rates = evidence?.rates, let savedHz,
              let best = rates.first(where: { $0.targetHz == savedHz && $0.stable }) else { return "" }
        let measured = String(format: "%.1f", best.actualHz)
        return "已测 \(rates.count)/\(SpeedReplyPolicy.rates.count) 档 · 实际有效回包 \(measured) Hz" + (rates.count < SpeedReplyPolicy.rates.count ? " · 后续高频档未测试" : "")
    }
    private func beginLiveWindow(at now: Double) {
        liveVehicle.reset(at: now); livePower.reset(at: now); sensors.beginLiveWindow(at: now)
        liveRequests = 0; liveTimeouts = 0; liveLatency = nil
        liveIntegrityBaseline = (evidence?.integrityRejections ?? 0) + (evidence?.notificationErrors ?? 0)
        liveFeedback = SpeedLiveFeedback()
    }
    private func refreshLive(at now: Double) {
        let phone = sensors.liveSnapshots(at: now)
        let extra = sensors.extensionLiveSnapshots(at:now)
        rawAccelerometer = extra.accelerometer; rawGyroscope = extra.gyroscope; barometer = extra.barometer
        motionGuidance = sensors.motionGuidance; streamMetrics = streamRecorder?.metrics() ?? finishedReport?.streams?.metrics ?? .init()
        if !stopRequested, !phoneOnlyRide { transport.readRSSIIfDue() }
        let radioReady = handshake == .verified && transport.peripheralState(peer) == .connected && !stopRequested
        let speed = liveVehicle.snapshot(now: now, freshFor: 1.5, active: radioReady && (collecting || phase == .connecting), unavailable: phoneOnlyRide || recoveringRide)
        let power = livePower.snapshot(now: now, freshFor: 4, active: radioReady && collecting, unavailable: phoneOnlyRide || powerDisabled)
        let next = SpeedLiveFeedback(vehicle: speed, gps: phone.gps, imu: phone.imu, power: power, requests: liveRequests,
                                     timeouts: liveTimeouts, integrityErrors: max(0, (evidence?.integrityRejections ?? 0) + (evidence?.notificationErrors ?? 0) - liveIntegrityBaseline), lastLatencyMS: speed.state == .receiving ? liveLatency : nil)
        if next != liveFeedback { liveFeedback = next }
    }
    private var saveLease = UIBackgroundTaskIdentifier.invalid
    private var preparingRide = false
    private var continueAfterValidation = false
    @Published private(set) var sensorRetries = 0
    private var warmupStart = 0.0
    private var rideDeadline: DispatchWorkItem?
    private var central: CBCentralManager?
    private var peer: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var selected: Candidate?
    private var scanEvidence: [UUID: DiscoveryEvidence] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var target: Remembered?
    private var handshake: Handshake = .none
    private let transport = SpeedBLETransport()
    private var streamRecorder: SpeedStreamRecorder?
    private var polling = SpeedPollingCoordinator()
    private var recordedPollingResults = 0
    private var authParameter: Data?
    private var serial: Data?
    private var candidatesKeys: [Data] = []
    private var currentKey: Data?
    private var epoch = UUID()
    private var deadline: DispatchWorkItem?
    private var writeWork: DispatchWorkItem?
    private var pollWork: DispatchWorkItem?
    private var ticker: Timer?
    private var gattObserver: AnyCancellable?
    private var nextAfterDisconnect: (() -> Void)?
    private var wire: Data?
    private var wireOffset = 0
    private var writeWithResponse = false
    private var writeWaiting = false
    private var deferredFrames: [(frame: VehicleBLEFrame, received: Double, first: Double, serial: UInt16)] = []
    private var conservative = false
    private var authRetries = 0
    private var forcePairPrompt = false
    private var retryNeedsPair = false
    private var finishedReport: SpeedBenchmarkEvidence?
    private var finishMessage = ""
    private var originalIdleTimer: Bool?
    private var evidence: SpeedBenchmarkEvidence?
    private var pending: SpeedReadObservation?
    private var nextID = 0
    private var rateIndex = 0
    private var stageStart = 0.0
    private var stageReadsStart = 0
    private var rideStart = 0.0
    private var rideHasStarted = false
    @Published private(set) var phoneOnlyRide = false
    private var lastPower = -100.0
    private var lastSpeedRequest = -100.0
    private var runToken = UUID()
    private var saving = false
    private var stopRequested = false
    private var saveJob: Task<Void, Never>?
    private var checkpointJob: Task<Void, Never>?
    private var lastCheckpointAt = -100.0
    private var recoveryLookup: UUID?
    @Published private(set) var recoveryWarning = false
    @Published private(set) var checkpointWarning = false
    private var readError = false
    private var powerDisabled = false
    private var triedDirectedScan = false
    private var recoveryAfterRateFailure = false
    private var rateRecoveryUsed = false
    private var recoveringRide = false
    private var rideRecoveryUsed = false
    private var disconnectChecks = 0
    private var observedSpeedCount = 0
    private var observedSpeed: Double?
    private var lastReceivedUptime: Double?
    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    private var saved: Remembered? {
        guard let bytes = UserDefaults.standard.data(forKey: rememberedKey) else { return nil }
        return try? JSONDecoder().decode(Remembered.self, from: bytes)
    }
    private var nameBytes: Data { Data((selected?.name ?? "").utf8.suffix(16)) }
    private var collecting: Bool { phase == .benchmarking || phase == .riding }
    var guidanceStep: Int {
        switch phase {
        case .idle, .scanning, .choose, .needsPairing, .pairing, .pressP: return 1
        case .connecting: return (recoveringRide || preparingRide) ? 3 : (recoveryAfterRateFailure || continueAfterValidation ? 2 : 1)
        case .ready: return connectionOnly ? 1 : 2
        case .benchmarking: return 2
        case .preparingSensors, .sensorReview: return preparingRide ? 3 : 2
        case .rideReady, .riding: return 3
        case .saving, .finished: return 4
        case .failed: return needsExportRetry ? 4 : 1
        }
    }
    private func set(_ phase: Phase, _ message: String) { self.phase = phase; self.status = message }
    private func marker(_ kind: String, _ detail: String = "") {
        guard evidence != nil else { return }
        if evidence!.markers.count < 1000 { evidence!.markers.append(.init(uptime: Self.now, kind: kind, detail: detail)) }
        else { evidence!.omittedMarkers += 1 }
    }
    func begin(connectionOnly: Bool, useSaved: Bool = true, forceRepair: Bool = false) {
        guard !claimed, !saving, !checkingExport, !needsExportRetry, recoveryLookup == nil else { return }
        let root = StudioStorage.applicationSupport
        if SpeedRecoveryJournal.hasPending(root: root) || SpeedStreamArchive.hasUncommitted(root:root) {
            let ticket = UUID(); recoveryLookup = ticket; self.connectionOnly = false
            recoveryWarning = false; progress = 0; set(.saving, "正在检查上次未结束的测速记录…")
            Task { [weak self] in
                do {
                    let result = try await Task.detached(priority: .utility) { try SpeedStreamArchive.prepareOrphanRecovery(root:root); return try SpeedRecoveryJournal.recover(root: root) }.value
                    guard let self, self.recoveryLookup == ticket else { return }
                    self.recoveryLookup = nil
                    if let report = result {
                        self.streamRecorder = nil; self.finishedReport = report; self.exportURL = nil; self.reportIncomplete = report.incomplete
                        self.vehicleName = ""; self.retryNeedsPair = false; self.checkpointWarning = false
                        self.resultHint = report.recoverySnapshot == true ? "已找回上次中断前保存的样本。先导出，再开始新一轮。" : "已找回上次保存的原件，正在重新生成 ZIP。"
                        self.saveEvidence()
                    } else { self.startNewRun(connectionOnly: connectionOnly, useSaved: useSaved, forceRepair: forceRepair) }
                } catch {
                    guard let self, self.recoveryLookup == ticket else { return }
                    self.recoveryLookup = nil; self.finishedReport = nil; self.exportURL = nil
                    self.recoveryWarning = true; self.set(.failed, "上次恢复文件暂不可读取。请解锁手机、检查存储空间后重试；原件未删除。")
                }
            }
            return
        }
        startNewRun(connectionOnly: connectionOnly, useSaved: useSaved, forceRepair: forceRepair)
    }
    private func startNewRun(connectionOnly: Bool, useSaved: Bool, forceRepair: Bool) {
        guard !claimed, !saving, !checkingExport, !needsExportRetry else { return }
        recoveryWarning = false; checkpointWarning = false; lastCheckpointAt = -100
        self.connectionOnly = connectionOnly; canRetry = false; retryNeedsPair = false; finishedReport = nil; exportURL = nil
        guard !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else {
            set(.failed, "请先结束其他蓝牙采集，再点下一步。"); canRetry = true; return
        }
        streamRecorder = nil; streamMetrics = .init(); auxiliaryValues = [:]; transport.attachRecorder(nil); polling = SpeedPollingCoordinator(); recordedPollingResults = 0
        claimed = true; stopRequested = false; finishMessage = ""
        originalIdleTimer = UIApplication.shared.isIdleTimerDisabled; UIApplication.shared.isIdleTimerDisabled = true; finishedReport = nil; exportURL = nil; reportIncomplete = false
        linkStep = 0; latestSpeed = nil; effectiveHz = 0; speedCount = 0; motionCount = 0; gpsCount = 0; progress = 0; savedHz = nil; rateLabel = ""
        rideDeadline?.cancel(); rideDeadline = nil; sensorHint = ""; resultHint = ""; rideSecondsLeft = 180; rideHasStarted = false; phoneOnlyRide = false; preparingRide = false; continueAfterValidation = false; sensorRetries = 0; sensors.reset(); nextID = 0; rateIndex = 0; authRetries = 0; conservative = false; forcePairPrompt = forceRepair; readError = false; powerDisabled = false; triedDirectedScan = false; recoveryAfterRateFailure = false; rateRecoveryUsed = false; recoveringRide = false; rideRecoveryUsed = false; pending = nil
        observedSpeedCount = 0; observedSpeed = nil; lastReceivedUptime = nil; lastSpeedRequest = -100
        runToken = UUID(); let id = runToken
        evidence = connectionOnly ? nil : SpeedBenchmarkEvidence(id: id, createdEpoch: Date().timeIntervalSince1970, startUptime: Self.now)
        evidence?.captureBuild = "0.9.60-B88"; evidence?.unmatched = []; evidence?.omittedUnmatched = 0; evidence?.integrityRejections = 0; evidence?.notificationErrors = 0; evidence?.reconnects = 0
        guard connectionOnly || startStreamRecorder() else { return }
        beginLiveWindow(at: Self.now)
        marker("captureEnvironment", "os=\(ProcessInfo.processInfo.operatingSystemVersionString);thermal=\(ProcessInfo.processInfo.thermalState.rawValue);lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        target = useSaved ? saved : nil; selected = nil; vehicleName = ""; candidates = []; peripherals = [:]; scanEvidence = [:]
        gattObserver = GATTObservationController.shared.$phase.sink { [weak self] value in
            switch value { case .idle, .disconnected: break; default: self?.stop(reason: "otherCapture", message: "另一项蓝牙采集已启动，本轮已停止。") }
        }
        guard claimed, !stopRequested else { return }
        set(.scanning, "正在检查蓝牙…")
        central = transport.makeCentral(owner: self)
        arm(15) { [weak self] in self?.fail("蓝牙未就绪，请打开蓝牙并允许访问。", reason: "bluetoothUnavailable") }
    }
    func select(_ candidate: Candidate) {
        guard phase == .choose || phase == .scanning, let item = peripherals[candidate.id] else { return }
        target = saved?.id == candidate.id ? saved : nil
        selected = candidate; vehicleName = candidate.name
        evidence?.vehicleModel = candidate.model; evidence?.advertisedVersion = candidate.version
        if let central { transport.withIO { central.stopScan() } }; connect(item)
    }
    func rescan() {
        guard claimed, peer == nil, let central, transport.managerState(central) == .poweredOn, phase == .choose || phase == .scanning else { return }
        target = nil; startScan()
    }
    private func startScan() {
        guard let central, transport.managerState(central) == .poweredOn, claimed, !stopRequested else { return }
        candidates = []; peripherals = [:]; scanEvidence = [:]
        set(.scanning, target == nil ? "正在查找你的九号车辆…" : "正在查找上次授权的车辆…")
        transport.withIO { central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]) }
        arm(10) { [weak self] in
            guard let self else { return }; if let central=self.central { self.transport.withIO { central.stopScan() } }
            if self.candidates.isEmpty { self.fail("没有找到车辆。请确认车辆通电、退出其他车辆 App 后重试。", reason: "notFound") }
            else { self.set(.choose, "选择你自己的车辆"); self.target = nil }
        }
    }
    private func connect(_ item: CBPeripheral) {
        guard claimed, !stopRequested, let central else { return }
        guard transport.managerState(central) == .poweredOn else { fail("蓝牙暂不可用，本轮已停止。", reason: "radioUnavailable"); return }
        deadline?.cancel(); resetProtocol(); latestSpeed = nil; observedSpeed = nil; lastReceivedUptime = nil; liveVehicle.invalidateFreshness(); livePower.invalidateFreshness(); liveLatency = nil; epoch = UUID(); peer = item; transport.beginPeer(item, owner: self, ticket: epoch)
        linkStep = 0; set(.connecting, rideInProgress ? "正在自动恢复车速采集，手机传感器继续记录。" : "正在连接并验证车辆…"); handshake = .discover
        if transport.peripheralState(item) == .connected { discover(item) } else { transport.withIO { central.connect(item) } }
        arm(12) { [weak self] in
            guard let self else { return }
            if self.target != nil && !self.triedDirectedScan && !self.recoveryAfterRateFailure {
                self.triedDirectedScan = true; self.releasePeer { [weak self] in self?.startScan() }
            } else { self.fail("车辆没有完成连接，请靠近车辆后重试。", reason: "connectTimeout") }
        }
    }
    private func discover(_ item: CBPeripheral) {
        guard item === peer, transport.peripheralState(item) == .connected, handshake == .discover else { return }
        linkStep = 1
        if !rideInProgress { status = "蓝牙已连接，正在查找车辆服务。" }
        let identifier=Self.service; transport.withIO { item.discoverServices([identifier]) }
    }
    private func startPre() {
        guard let selection = selected, !nameBytes.isEmpty else { fail("无法核对车辆身份，请重新选车。", reason: "identityMissing"); return }
        do {
            let record = try store.load(for: selection.id)
            candidatesKeys = record.authenticationCandidates
            if authRetries > 0 && candidatesKeys.count > 1 { candidatesKeys.swapAt(0, 1) }
            try transport.setKey(nameBytes, nil); handshake = .pre
            marker("handshake", "pre")
            try send(command: 0x5b, index: 0, payload: Data(), board: 0x04)
            guard !stopRequested, handshake == .pre else { return }
            arm(6) { [weak self] in
                guard let self else { return }
                if self.target != nil && !self.triedDirectedScan && !self.recoveryAfterRateFailure {
                    self.triedDirectedScan = true; self.marker("directedScanFallback", "preTimeout")
                    self.releasePeer { [weak self] in self?.startScan() }
                } else { self.fail("车辆握手未回应。请确认没有其他 App 占用车辆。", reason: "preTimeout") }
            }
        } catch { fail("无法读取本机配对记录，请解锁手机后重试。", reason: "keychainOrPre") }
    }
    private func authenticate(_ key: Data) throws {
        guard let authParameter, let serial else { throw ConnectionError.invalid }
        currentKey = key; try transport.setKey(key, authParameter); handshake = .auth
        set(.connecting, rideInProgress ? "正在恢复车辆授权，手机传感器继续记录。" : "正在验证车辆授权…")
        marker("handshake", conservative ? "authConservative" : "auth")
        try send(command: 0x5d, index: 0, payload: serial, board: 0x04)
        guard !stopRequested, handshake == .auth else { return }
        arm(7) { [weak self] in self?.recoverAuth(rejected: false) }
    }
    private func recoverAuth(rejected: Bool) {
        guard handshake == .auth, let item = peer else { return }
        marker("auth", rejected ? "rejected" : "noReply")
        if !recoveryAfterRateFailure && authRetries == 0 && (candidatesKeys.count > 1 || !rejected) {
            authRetries += 1; conservative = true
            set(.connecting, "正在恢复蓝牙认证…")
            releasePeer { [weak self] in self?.connect(item) }
        } else {
            retryNeedsPair = true
            fail("本机授权未通过。可重新授权这辆车，不会自动删除旧凭据。", reason: "authenticationUnconfirmed")
        }
    }
    func authorize() {
        // ONLY the visible, explicit ownership-confirmation button calls this.
        guard phase == .needsPairing, handshake == .pre, let selection = selected, let authParameter, serial != nil else { return }
        do {
            let key = try store.prepareCandidate(for: selection.id, forceNew: forcePairPrompt)
            currentKey = key; try transport.setKey(nameBytes, authParameter); handshake = .pair
            set(.pairing, "正在准备车辆授权…"); marker("pairing", "ownerConfirmed")
            try send(command: 0x5c, index: 0, payload: key, board: 0x04)
            guard !stopRequested, handshake == .pair else { return }
            arm(10) { [weak self] in self?.fail("车辆没有发出配对提示，请重新连接。", reason: "pairTimeout") }
        } catch { fail("本机无法安全保存配对凭据。", reason: "keychainWriteFailed") }
    }
    private func receive(_ frame: VehicleBLEFrame, received: Double, first: Double, wireSerial: UInt16) {
        if handshake == .verified { receiveRead(frame, received: received, first: first, wireSerial: wireSerial); return }
        guard frame.dst == SpeedReplyPolicy.phone else { return }
        guard frame.src == 0x04 else { return }
        do {
            switch (handshake, frame.command) {
            case (.pre, 0x5b):
                guard frame.index == 0 || frame.index == 1, frame.payload.count > 16, let selected else { return }
                let identity = Data(frame.payload.dropFirst(16))
                let verifiedIdentity = target?.serial ?? saved.flatMap { $0.id == selected.id ? $0.serial : nil }
                let expected = verifiedIdentity.map { identity == $0 } ?? (identity == Data(selected.name.utf8) || identity == selected.serialHint)
                guard identity.count <= 64, expected else { fail("车辆身份与所选设备不一致，已停止。", reason: "identityMismatch"); return }
                deadline?.cancel(); authParameter = Data(frame.payload.prefix(16)); serial = identity
                try transport.setAuthParam(authParameter!); transport.startSerial()
                if !forcePairPrompt, frame.index == 1, let key = candidatesKeys.first { try authenticate(key) }
                else {
                    if recoveryAfterRateFailure { fail("恢复连接时车辆授权不可用，已保留本轮数据。", reason: "recoveryAuthUnavailable"); return }
                    set(.needsPairing, frame.index == 1 ? "需要为 Trace 单独授权。重新配对可能使其他车辆 App 的凭据失效。" : "首次使用，请确认这是你的车。")
                    arm(90) { [weak self] in self?.fail("授权等待结束，请重新连接。", reason: "ownerDecisionTimeout") }
                }
            case (.pair, 0x5c):
                if frame.index == 0 {
                    if phase != .pressP {
                        set(.pressP, "按一下车辆 P 键确认授权"); TraceUXFeedback.step()
                        arm(60) { [weak self] in self?.fail("未收到车辆授权确认，请重新连接后再试。", reason: "pConfirmTimeout") }
                    }
                } else if frame.index == 1, let currentKey, let selected {
                    deadline?.cancel(); try store.acknowledgeWrite(currentKey, for: selected.id); try authenticate(currentKey)
                }
            case (.auth, 0x5d):
                guard frame.index == 0 || frame.index == 1, let currentKey, let selected, let serial else { return }
                if frame.index == 0 { recoverAuth(rejected: true); return }
                deadline?.cancel(); try store.confirmAuthentication(currentKey, for: selected.id)
                let record = Remembered(id: selected.id, name: selected.name, serial: serial, model: selected.model, version: selected.version)
                UserDefaults.standard.set(try JSONEncoder().encode(record), forKey: rememberedKey)
                handshake = .verified; transport.verified(); linkStep = 4; evidence?.authVerified = true; marker("auth", "verified")
                // Prove real telemetry access before presenting ready, not just link/auth.
                set(.connecting, rideInProgress ? "正在重新验证原厂车速，手机传感器继续记录。" : "正在读取原厂车速，确认连接有效…")
                try issueRead(register: SpeedReplyPolicy.speed, stage: recoveryAfterRateFailure ? "revalidation" : "validation", rate: 0)
            default: break
            }
        } catch { fail("车辆授权未完成，请重新连接。", reason: "handshakeError") }
    }
    private enum ConnectionError: Error { case invalid }
    private func send(command: UInt8, index: UInt8, payload: Data, board: UInt8) throws {
        guard let peer, transport.peripheralState(peer) == .connected, tx != nil, wire == nil else { throw ConnectionError.invalid }
        // One audited allowlist. No arbitrary GATT commands, navigation, firmware,
        // lock/unlock or vehicle settings. Pairing requires explicit UI consent.
        let allowed = (command == 0x5b && board == 0x04 && handshake == .pre && index == 0 && payload.isEmpty)
            || (command == 0x5d && board == 0x04 && handshake == .auth && index == 0 && payload == serial)
            || (command == 0x5c && board == 0x04 && handshake == .pair && index == 0 && payload == currentKey && payload.count == 32)
            || (command == 0x01 && board == SpeedReplyPolicy.board && handshake == .verified && SpeedReplyPolicy.permitsRead(index) && payload == Data([2]))
        guard allowed else { throw ConnectionError.invalid }
        wire = try transport.encrypt(VehicleBLEFrame(src: SpeedReplyPolicy.phone, dst: board, command: command, index: index, payload: payload))
        wireOffset = 0; writeWaiting = writeWithResponse
        try transport.send(wire!, requestID: pending?.id, register: command == 0x01 ? index : nil, telemetry: handshake == .verified && command == 0x01)
    }
    func transportWrite(_ event: SpeedBLEWriteEvent, ticket: UUID) {
        guard epoch == ticket, !stopRequested, nextAfterDisconnect == nil else { return }
        switch event.kind {
        case .chunk:
            if event.first { pending?.firstSubmittedUptime = event.uptime }
            pending?.chunks += 1
            if event.last { pending?.submittedUptime = event.uptime }
        case .completed:
            if event.acknowledged { pending?.writeAcknowledgedUptime = event.uptime }
            wire = nil; wireOffset = 0; writeWaiting = false
            let frames = deferredFrames; deferredFrames = []
            for frame in frames {
                guard !stopRequested, nextAfterDisconnect == nil else { break }
                receive(frame.frame, received: frame.received, first: frame.first, wireSerial: frame.serial)
            }
        case .failed: fail("车辆数据写入失败。", reason: "writeFailed")
        }
    }
    func transportReceived(_ packet: SpeedBLEDecodedPacket, ticket: UUID) {
        guard epoch == ticket, !stopRequested, nextAfterDisconnect == nil else { return }
        if handshake == .verified {
            _ = streamRecorder?.append("BluetoothTiming", SpeedBLETimingEvidence(linkID:ticket,requestID:pending?.id,event:"mainActorHandle",
                uptime:Self.now,firstReceiptUptime:packet.first,queuedUptime:packet.decoded,value:(Self.now-packet.decoded)*1000,unit:"ms",detail:"callbackToUIQueueDelaySeparateFromRadio"))
        }
        if writeWithResponse, wire != nil {
            guard deferredFrames.count < 8 else { transportOverloaded(); return }
            deferredFrames.append((packet.frame,packet.received,packet.first,packet.wireSerial))
        } else { receive(packet.frame, received:packet.received, first:packet.first, wireSerial:packet.wireSerial) }
    }
    func transportRejected(kind: String, ticket: UUID) {
        guard epoch == ticket, !stopRequested else { return }
        if kind == "notificationError" { let count=(evidence?.notificationErrors ?? 0)+1; evidence?.notificationErrors=count }
        else { let count=(evidence?.integrityRejections ?? 0)+1; evidence?.integrityRejections=count }
        marker("frameRejected",kind)
    }
    func transportOverloaded(ticket:UUID? = nil) {
        guard ticket == nil || ticket == epoch, !stopRequested, claimed else { return }
        marker("transportOverloaded","boundedMainActorQueue256")
        fail("采集处理队列过载，已保留现有数据。",reason:"transportOverload")
    }
    private func issueRead(register: UInt8, stage: String, rate: Int) throws {
        guard handshake == .verified, pending == nil, wire == nil, !readError else { throw ConnectionError.invalid }
        nextID += 1; let now = Self.now
        pending = .init(id: nextID, stage: stage, targetHz: rate, register: register, queuedUptime: now)
        pending?.linkID = epoch
        if register == SpeedReplyPolicy.speed { lastSpeedRequest = now; if !rideHasStarted || stage == "ride" { liveRequests += 1 } }
        try send(command: 0x01, index: register, payload: Data([2]), board: SpeedReplyPolicy.board)
        guard !stopRequested, !phoneOnlyRide, pending != nil, handshake == .verified else { return }
        arm(register == SpeedReplyPolicy.speed ? 0.9 : 0.35) { [weak self] in
            guard let self, var sample = self.pending else { return }
            sample.result = sample.submittedUptime == nil ? "sendTimeout" : "replyTimeout"
            if sample.register == SpeedReplyPolicy.speed && (!self.rideHasStarted || sample.stage == "ride") { self.liveTimeouts += 1 }
            self.append(sample); self.pending = nil
            // Power is optional. Never retry that register after a timeout in
            // this connection; a late power reply cannot match a speed request.
            if sample.register != SpeedReplyPolicy.speed && self.wire == nil {
                self.polling.markUnavailable(sample.register)
                if sample.register == SpeedReplyPolicy.power { self.powerDisabled = true }
                self.marker("auxiliaryUnavailable", "register=\(sample.register);timeout"); self.schedulePoll(immediate: true); return
            }
            self.readError = true
            // Never retry the same register inside a timed-out session. On an
            // elevated rate only, try one NEW authenticated session at the
            // previously stable rate; no credential write is allowed here.
            if self.phase == .benchmarking && self.savedHz != nil && !self.rateRecoveryUsed,
               let item = self.peer {
                let rate = sample.targetHz
                self.syncPollingResults()
                if let lower = self.polling.results.filter({$0.kind == "sweep" && $0.summary.stable && $0.summary.targetHz < rate}).map({$0.summary.targetHz}).max() {
                    self.savedHz = lower; self.evidence?.selectedHz = lower
                }
                self.marker("rateFallback", "timeoutAt\(rate)")
                self.rateRecoveryUsed = true; self.recoveryAfterRateFailure = true; let reconnects=(self.evidence?.reconnects ?? 0)+1; self.evidence?.reconnects=reconnects
                self.ticker?.invalidate(); self.ticker = nil; self.sensors.stop(); SpeedReferenceCollector.shared.stop()
                self.set(.connecting, "正在恢复到上一稳定频率…")
                self.releasePeer { [weak self] in
                    guard let self, !self.stopRequested else { return }
                    self.readError = false; self.connect(item)
                }
                return
            }
            if let item = self.peer, self.recoverRideLink(item, reason: "timeout") { return }
            self.fail("原厂车速回应超时，本轮数据已保留。", reason: "readTimeout")
        }
    }
    private func receiveRead(_ frame: VehicleBLEFrame, received: Double, first: Double, wireSerial: UInt16) {
        guard var sample = pending, let submitted = sample.submittedUptime, received >= submitted else {
            recordUnmatched(frame, received: received, reason: "noCurrentSubmittedRead"); return
        }
        guard frame.src == SpeedReplyPolicy.board, frame.dst == SpeedReplyPolicy.phone, frame.index == sample.register else {
            recordUnmatched(frame, received: received, reason: "unexpectedSourceOrRegister"); return
        }
        guard frame.command == 0x01 || frame.command == 0x04 else {
            recordUnmatched(frame, received: received, reason: "unexpectedReplyCommand"); return
        }
        let raw = Array(frame.payload)
        sample.receivedUptime = received; sample.handledUptime = Self.now; sample.firstNotificationUptime = first; sample.wireCounter = wireSerial; sample.source = frame.src; sample.destination = frame.dst; sample.command = frame.command; sample.raw = raw.count == 2 ? raw : []
        guard let value = SpeedReplyPolicy.decode(source: frame.src, destination: frame.dst, command: frame.command,
            register: frame.index, payload: raw, expectedRegister: sample.register, replyCommand: lockedReplies[sample.register]) else {
            sample.result = "invalidReply"; let retained = append(sample); pending = nil
            if sample.register == SpeedReplyPolicy.speed { if !rideHasStarted || (sample.stage == "ride" && received <= rideStart + SpeedRunPolicy.rideSeconds) { liveVehicle.record(sample: received, received: received, usable: false, retained: retained) } }
            else if sample.register == SpeedReplyPolicy.power { livePower.record(sample: received, received: received, usable: false, retained: retained) }
            if sample.register != SpeedReplyPolicy.speed {
                deadline?.cancel(); polling.markUnavailable(sample.register)
                if sample.register == SpeedReplyPolicy.power { powerDisabled = true }
                marker("auxiliaryUnavailable", "register=\(sample.register);invalidReply"); schedulePoll(immediate: true); return
            }
            readError = true
            fail("车辆返回的速度格式与当前协议不匹配。", reason: "invalidReply"); return
        }
        deadline?.cancel(); pending = nil; lockedReplies[sample.register] = frame.command; if sample.register == SpeedReplyPolicy.speed { evidence?.replyCommand = frame.command }
        sample.value = value; sample.result = "accepted"; let retained = append(sample)
        if sample.register != SpeedReplyPolicy.speed { auxiliaryValues[sample.register] = value }
        // Only stored evidence counts in the live acquisition window. The
        // connection-only proof is genuine, but not presented as an exported sample.
        if sample.register == SpeedReplyPolicy.speed {
            if !rideHasStarted || (sample.stage == "ride" && received <= rideStart + SpeedRunPolicy.rideSeconds) { liveVehicle.record(sample: received, received: received, usable: true, retained: retained, value: value) }
            if retained || connectionOnly { observedSpeed = value; observedSpeedCount += 1; lastReceivedUptime = received; if !rideHasStarted || sample.stage == "ride" { liveLatency = sample.latencyMS } }
        } else if sample.register == SpeedReplyPolicy.power { livePower.record(sample: received, received: received, usable: true, retained: retained, value: value) }
        if sample.stage == "rideValidation" {
            linkStep = 5
            latestSpeed = observedSpeed; speedCount = observedSpeedCount
            startRideCapture(); return
        }
        if sample.stage == "validation" || sample.stage == "revalidation" {
            linkStep = 5
            latestSpeed = observedSpeed; speedCount = observedSpeedCount
            refreshLive(at: Self.now)
            if recoveryAfterRateFailure {
                recoveryAfterRateFailure = false
                if recoveringRide {
                    recoveringRide = false; marker("rideResumed", "verified")
                    if Self.now-rideStart >= SpeedRunPolicy.rideSeconds { stop(reason: "completed", message: "采集结束，正在保存。", completed: true); return }
                    guard polling.resumeAfterDisconnect(now:Self.now,linkID:epoch,rate:savedHz ?? 5,riding:true) else { fail("无法确认恢复会话。",reason:"invalidRecoverySession"); return }
                    set(.riding, "已恢复采集，请继续正常骑行。")
                    startTicker(); schedulePoll(immediate: true); return
                }
                guard polling.resumeAfterDisconnect(now:Self.now,linkID:epoch,rate:savedHz ?? 5,riding:false) else { fail("无法确认恢复会话。",reason:"invalidRecoverySession"); return }
                sensors.start(); SpeedReferenceCollector.shared.start(); set(.benchmarking,"连接已恢复，正在复验稳定频率。请继续停车。")
                startTicker(); schedulePoll(immediate:true)
            } else {
                set(.ready, "已连接并读取到原厂车速"); TraceUXFeedback.saved()
                checkpointIfDue(force: true)
                if continueAfterValidation { continueAfterValidation = false; beginBenchmark() }
                else { arm(90) { [weak self] in self?.stop(reason: "readyTimeout", message: "等待结束，已释放车辆连接。") } }
            }
            return
        }
        if collecting { schedulePoll() }
    }
    private func recordUnmatched(_ frame: VehicleBLEFrame, received: Double, reason: String) {
        guard SpeedReplyPolicy.permitsRead(frame.index), evidence != nil else { return }
        if (evidence?.unmatched?.count ?? 0) < 512 {
            let safe = SpeedPacketPrivacyPolicy.exposesPayload(authenticated:handshake == .verified,source:frame.src,destination:frame.dst,
                command:frame.command,register:frame.index,payloadBytes:frame.payload.count)
            evidence?.unmatched?.append(.init(uptime: received, source: frame.src, destination: frame.dst, command: frame.command, register: frame.index, payloadBytes: frame.payload.count, rawPrefix: safe ? Array(frame.payload) : [], reason: safe ? reason : reason+";payloadRedacted"))
        } else { let count=(evidence?.omittedUnmatched ?? 0)+1; evidence?.omittedUnmatched=count }
    }
    private var lockedReplies: [UInt8: UInt8] = [:]
    @discardableResult private func append(_ sample: SpeedReadObservation) -> Bool {
        polling.complete(sample,at:Self.now)
        guard evidence != nil else { return false }
        _ = streamRecorder?.append(sample.register == SpeedReplyPolicy.speed ? "VehicleSpeed" : "VehicleAuxiliary",sample)
        _ = streamRecorder?.append("BluetoothTiming",sample)
        if evidence!.reads.count < 24000 { evidence!.reads.append(sample); return true }
        evidence!.omittedReads += 1; return false
    }
    func continueToSpeed() {
        guard connectionOnly, phase == .ready, handshake == .verified, claimed, let selected else { return }
        connectionOnly = false; continueAfterValidation = true; deadline?.cancel(); deadline = nil
        evidence = SpeedBenchmarkEvidence(id: runToken, createdEpoch: Date().timeIntervalSince1970, startUptime: Self.now)
        evidence?.captureBuild = "0.9.60-B88"; evidence?.unmatched = []; evidence?.omittedUnmatched = 0
        evidence?.vehicleModel = selected.model; evidence?.advertisedVersion = selected.version; evidence?.authVerified = true
        evidence?.writeMode = writeWithResponse ? "withResponse" : "withoutResponse"
        evidence?.maximumWriteLength = transport.maximumWriteLength(peer,withResponse:writeWithResponse)
        guard startStreamRecorder() else { return }
        nextID = 0; observedSpeedCount = 0; speedCount = 0; beginLiveWindow(at: Self.now); marker("reuseVerifiedLink"); marker("captureEnvironment", "os=\(ProcessInfo.processInfo.operatingSystemVersionString);thermal=\(ProcessInfo.processInfo.thermalState.rawValue);lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        linkStep = 4; set(.connecting, "已复用车辆连接，正在验证本轮车速…")
        do { try issueRead(register: SpeedReplyPolicy.speed, stage: "validation", rate: 0) }
        catch { fail("速度通道未就绪，本轮已保存。", reason: "validationFailed") }
    }
    private func startStreamRecorder() -> Bool {
        guard let evidence else { return true }
        do {
            let recorder = try SpeedStreamRecorder(root:StudioStorage.applicationSupport,sessionID:evidence.id)
            streamRecorder = recorder; transport.attachRecorder(recorder); sensors.attachRecorder(recorder)
            SpeedReferenceCollector.shared.attachRecorder(recorder)
            return true
        } catch {
            streamRecorder = nil
            fail("无法建立采集文件，请检查手机空间后重试。",reason:"streamSetupFailed")
            return false
        }
    }
    func beginBenchmark() {
        guard phase == .ready, handshake == .verified, !connectionOnly, evidence != nil else { return }
        sensorRetries = 0; TraceUXFeedback.step(); prepareSensors(forRide: false)
    }
    private func prepareSensors(forRide: Bool) {
        deadline?.cancel(); deadline = nil; preparingRide = forRide; warmupStart = Self.now
        sensorHint = "正在等待新鲜的定位与运动样本…"; progress = 0
        beginLiveWindow(at: warmupStart)
        set(.preparingSensors, "保持停车，正在检查 GPS 与运动传感器。")
        marker("sensorWarmupStart", forRide ? "ride" : "benchmark"); sensors.start(); SpeedReferenceCollector.shared.start()
        ticker?.invalidate(); let ticket = epoch
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.epoch == ticket, self.phase == .preparingSensors, !self.stopRequested else { return }
                let now = Self.now, ready = self.sensors.readiness(at: now, since: self.warmupStart), elapsed = now-self.warmupStart
                guard self.checkStreamHealth() else { return }
                self.checkpointIfDue()
                self.gpsCount = self.sensors.locationCount; self.motionCount = self.sensors.motionCount
                self.refreshLive(at: now)
                let gpsStatus: String
                switch ready.locationAuthorization {
                case "deniedOrRestricted": gpsStatus = "定位未授权"
                case "reduced": gpsStatus = "未开启精确位置"
                case "notDetermined": gpsStatus = "等待授权"
                default: gpsStatus = ready.gpsReady ? "就绪" : "等待精度合适的定位"
                }
                self.sensorHint = "GPS：" + gpsStatus + " · IMU：" + (ready.motionReady ? "就绪" : "等待样本")
                self.progress = min(0.99, elapsed/SpeedRunPolicy.warmupLimit)
                switch SpeedRunPolicy.warmup(elapsed: elapsed, readiness: ready) {
                case .wait: break
                case .advance: self.marker("sensorWarmupReady"); self.finishWarmup()
                case .review:
                    self.ticker?.invalidate(); self.ticker = nil; self.sensors.stop(); SpeedReferenceCollector.shared.stop()
                    self.marker("sensorWarmupIncomplete", "gps=\(ready.gpsReady);imu=\(ready.motionReady);auth=\(ready.locationAuthorization)")
                    self.set(.sensorReview, "部分传感器暂未就绪。可检查定位权限、精确位置或室外信号，也可继续保留已有证据。"); TraceUXFeedback.issue()
                    self.arm(60) { [weak self] in self?.stop(reason: "sensorReviewTimeout", message: "已保存目前证据。") }
                }
            }
        }; ticker = timer; RunLoop.main.add(timer, forMode: .common)
    }
    func retrySensors() {
        guard phase == .sensorReview, handshake == .verified, sensorRetries < 1 else { return }
        sensorRetries += 1; prepareSensors(forRide: preparingRide)
    }
    func acceptPartialSensors() {
        guard phase == .sensorReview, handshake == .verified else { return }
        marker("sensorPartialAccepted"); sensors.start(); SpeedReferenceCollector.shared.start(); finishWarmup()
    }
    private func finishWarmup() {
        deadline?.cancel(); deadline = nil; ticker?.invalidate(); ticker = nil
        if preparingRide {
            // Do not invite the rider to start until a NEW vehicle-speed reply
            // has been observed after the sensor warmup. A remembered link is
            // not proof of current telemetry availability.
            linkStep = 4; set(.connecting, "正在确认原厂车速，请继续停车。")
            do { try issueRead(register: SpeedReplyPolicy.speed, stage: "rideValidation", rate: 0) }
            catch { fail("车辆速度通道已中断，已保存停车测试。", reason: "rideValidationFailed") }
            return
        }
        rateIndex = 0; savedHz = nil; progress = 0; beginLiveWindow(at: Self.now); set(.benchmarking, "自动测量原厂车速读取性能，请保持停车。")
        polling.begin(now:Self.now,linkID:epoch); recordedPollingResults = 0; stageStart = Self.now; stageReadsStart = evidence?.reads.count ?? 0
        rateLabel = polling.stageLabel; schedulePoll(immediate:true); startTicker()
    }
    private func syncPollingResults() {
        while recordedPollingResults < polling.results.count {
            let result = polling.results[recordedPollingResults]; recordedPollingResults += 1
            _ = streamRecorder?.append("BluetoothTiming",result)
            if result.kind == "sweep" { evidence?.recordRate(result.summary) }
            effectiveHz = result.summary.actualHz
            marker("rateEnd","\(result.kind);\(result.summary.targetHz);\(result.summary.stable ? "stable" : "unstable")")
        }
        savedHz = polling.selectedHz; evidence?.selectedHz = savedHz
        rateLabel = polling.stageLabel
    }
    private func schedulePoll(immediate: Bool = false, delay: Double = 0) {
        guard collecting, !phoneOnlyRide, pending == nil, !readError else { return }
        pollWork?.cancel(); let ticket = epoch, run = runToken
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == ticket, self.runToken == run, self.collecting, self.pending == nil else { return }
            self.pollWork = nil; self.poll()
        }
        pollWork = work; DispatchQueue.main.asyncAfter(deadline:.now()+max(0,delay),execute:work)
    }
    private func poll() {
        guard collecting, !phoneOnlyRide, pending == nil else { return }
        if wire != nil { schedulePollAfterWrite(); return }
        let action = polling.next(now:Self.now); syncPollingResults()
        switch action {
        case .wait(let delay): schedulePoll(delay:delay)
        case .read(let request):
            do { try issueRead(register:request.register,stage:request.stage,rate:request.rate) }
            catch { fail("读取通道已中断，本轮记录已保留。",reason:"readFailed") }
        case .ready:
            sensors.stop(); SpeedReferenceCollector.shared.stop(); ticker?.invalidate(); ticker = nil
            guard savedHz != nil else { fail("未找到稳定的速度读取频率，本轮已保存。",reason:"noStableRate"); return }
            set(.rideReady,"频率复验与补充信息采集完成。固定手机，确认安全后点下一步。"); TraceUXFeedback.step()
            progress = 1; checkpointIfDue(force:true)
            arm(90) { [weak self] in self?.stop(reason:"rideNotStarted",message:"已保存停车测速记录。") }
        case .failed(let reason): fail("未能确认稳定的车速读取频率，本轮证据已保留。",reason:reason)
        case .completed: stop(reason:"completed",message:"采集完成，正在整理本轮证据。",completed:true)
        }
    }
    private func schedulePollAfterWrite() {
        let ticket = epoch
        pollWork?.cancel(); let work = DispatchWorkItem { [weak self] in guard let self, self.epoch == ticket, self.collecting else { return }; self.poll() }
        pollWork = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.01, execute: work)
    }
    func beginRide() {
        guard phase == .rideReady, handshake == .verified, savedHz != nil else { return }
        sensorRetries = 0; TraceUXFeedback.step(); prepareSensors(forRide: true)
    }
    private func startRideCapture() {
        sensors.enterRide(); rideStart = Self.now; polling.beginRide(now:rideStart,linkID:epoch,rate:savedHz ?? 5); beginLiveWindow(at: rideStart); rideHasStarted = true; evidence?.targetRideEndUptime = rideStart + SpeedRunPolicy.rideSeconds; lastPower = -100; progress = 0; rideSecondsLeft = Int(SpeedRunPolicy.rideSeconds)
        set(.riding, "现在可以正常骑行。无需操作手机，180 秒后自动保存；安全时再停车查看。")
        rateLabel = "原厂车速 + GPS + IMU"; marker("rideStart"); marker("rideEnvironment", "thermal=\(ProcessInfo.processInfo.thermalState.rawValue);lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)"); startTicker(); schedulePoll(immediate: true)
        // Independent from BLE request deadlines or reconnect epoch.
        rideDeadline?.cancel(); let token = runToken
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.runToken == token, !self.stopRequested else { return }
            self.stop(reason: "completed", message: "采集时间结束，正在保存证据。", completed: true)
        }; rideDeadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+SpeedRunPolicy.rideSeconds, execute: work)
    }
    @discardableResult private func recoverRideLink(_ item: CBPeripheral, reason: String) -> Bool {
        guard phase == .riding, !phoneOnlyRide, let current = savedHz,
              let rate = SpeedRunPolicy.recoveryRate(current: current, rates: evidence?.rates ?? [], elapsed: Self.now-rideStart, alreadyUsed: rideRecoveryUsed) else { return false }
        rideRecoveryUsed = true; recoveringRide = true; recoveryAfterRateFailure = true; savedHz = rate
        let reconnects=(evidence?.reconnects ?? 0)+1; evidence?.reconnects=reconnects
        marker("rideRecovery", "\(reason);resumeRate=\(rate)")
        powerDisabled = true; latestSpeed = nil; observedSpeed = nil; lastReceivedUptime = nil; liveVehicle.invalidateFreshness(); livePower.invalidateFreshness(); liveLatency = nil
        set(.connecting, "正在自动恢复车速采集，无需操作手机。")
        refreshLive(at: Self.now)
        releasePeer { [weak self] in guard let self, !self.stopRequested else { return }; self.readError = false; self.connect(item) }
        startTicker(); return true
    }
    // Do not let a healthy-looking timer continue after the raw file writer has
    // already lost records. Stop producers and preserve memory/file evidence.
    @discardableResult private func checkStreamHealth() -> Bool {
        guard !stopRequested else { return false }
        guard let metrics=streamRecorder?.metrics(), metrics.errors > 0 || metrics.dropped > 0 else { return true }
        marker("streamStorageInterrupted","errors=\(metrics.errors);dropped=\(metrics.dropped)")
        stop(reason:"streamStorageFailure",message:"采集文件写入失败或处理过载，已停止并保留已有数据。请检查存储空间后重试。",failed:true)
        return false
    }
    private func startTicker() {
        ticker?.invalidate(); let token = runToken
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.runToken == token, !self.stopRequested, self.collecting || self.rideInProgress else { return }
                guard self.checkStreamHealth() else { return }
                self.checkpointIfDue(); self.motionCount = self.sensors.motionCount; self.gpsCount = self.sensors.locationCount
                self.speedCount = self.observedSpeedCount
                self.refreshLive(at: Self.now)
                self.latestSpeed = self.liveFeedback.vehicle.lastValue
                if self.phase == .benchmarking { self.progress = self.polling.progress(now:Self.now); self.rateLabel = self.polling.stageLabel }
                else { self.progress = min(0.99, (Self.now-self.rideStart)/SpeedRunPolicy.rideSeconds); self.rideSecondsLeft = SpeedRunPolicy.remainingRideSeconds(start: self.rideStart, now: Self.now) }
            }
        }; ticker = timer; RunLoop.main.add(timer, forMode: .common)
    }
    private func arm(_ seconds: Double, _ action: @escaping () -> Void) {
        deadline?.cancel(); let ticket = epoch
        let work = DispatchWorkItem { [weak self] in guard let self, self.epoch == ticket, !self.stopRequested else { return }; self.deadline = nil; action() }
        deadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+seconds, execute: work)
    }
    private func resetProtocol() {
        linkStep = 0
        deadline?.cancel(); deadline = nil; writeWork?.cancel(); writeWork = nil; pollWork?.cancel(); pollWork = nil
        wire = nil; wireOffset = 0; writeWaiting = false; deferredFrames = []; lockedReplies = [:]; handshake = .none; transport.reset()
        tx = nil; rx = nil; authParameter = nil; serial = nil; currentKey = nil; candidatesKeys = []
    }
    private func releasePeer(then continuation: @escaping () -> Void) {
        // Do not start a second connection until system reports disconnect.
        resetProtocol(); epoch = UUID(); if let central { transport.withIO { central.stopScan() } }; nextAfterDisconnect = continuation; disconnectChecks = 0
        guard let item = peer, let central, transport.peripheralState(item) != .disconnected else { finishRelease(); return }
        transport.detach(item); transport.withIO { central.cancelPeripheralConnection(item) }
        // A stalled disconnect retains ownership. Never open a second connection
        // until the OS reports disconnected or the radio is powered down.
        let ticket = epoch
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == ticket else { return }
            if self.transport.peripheralState(self.peer) == .disconnected || self.transport.managerState(self.central) == .poweredOff || self.transport.managerState(self.central) == .unauthorized { self.finishRelease() }
            else { if !self.rideHasStarted && !self.stopRequested { self.status = "等待系统结束蓝牙连接…" }; self.armDisconnectCheck(ticket) }
        }
        deadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+3, execute: work)
    }
    private func armDisconnectCheck(_ ticket: UUID) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.epoch == ticket, self.nextAfterDisconnect != nil else { return }
            if self.transport.peripheralState(self.peer) == .disconnected || self.transport.managerState(self.central) == .poweredOff || self.transport.managerState(self.central) == .unauthorized { self.finishRelease() }
            else {
                self.disconnectChecks += 1
                if self.disconnectChecks < 3 { self.armDisconnectCheck(ticket) }
                else {
                    let warning = "系统仍未释放蓝牙。停车并保存后，可关闭系统蓝牙再开启。"
                    if !self.rideHasStarted && !self.stopRequested { self.status = warning }
                    // Stop timers and retain radio ownership until a real OS callback.
                    if !self.stopRequested && !self.phoneOnlyRide { self.fail(warning, reason: "disconnectStalled") }
                }
            }
        }; deadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+2, execute: work)
    }
    private func finishRelease() {
        deadline?.cancel(); deadline = nil; transport.detach(peer); peer = nil
        let completion = nextAfterDisconnect; nextAfterDisconnect = nil; completion?()
    }
    private func fail(_ message: String, reason: String) {
        // Preserve the independent sensor experiment if a vehicle link cannot
        // be recovered. No further reads, pairing or reconnects in this run.
        if !stopRequested, !phoneOnlyRide, SpeedRunPolicy.canContinuePhoneOnly(rideStarted: rideHasStarted, elapsed: Self.now-rideStart) {
            transport.quiesce()
            phoneOnlyRide = true; recoveringRide = false; recoveryAfterRateFailure = false; readError = true
            if var sample = pending { sample.result = "linkLost"; append(sample); pending = nil }
            evidence?.phoneOnlyAfterBLELoss = true; marker("phoneOnlyRide", reason)
            latestSpeed = nil; observedSpeed = nil; lastReceivedUptime = nil
            set(.riding, "车辆蓝牙已中断，手机仍自动记录 GPS 与 IMU。无需操作，停车后查看结果。")
            refreshLive(at: Self.now)
            releasePeer { [weak self] in guard let self, !self.stopRequested else { return }; self.transport.detach(self.central); self.central = nil }
            startTicker(); return
        }
        if phoneOnlyRide && !stopRequested { return }
        stop(reason: reason, message: message, failed: true)
    }
    func stop(reason: String = "operatorStopped", message: String = "已结束，本轮记录正在保存。", failed: Bool = false, completed: Bool = false) {
        guard claimed, !stopRequested else { return }
        stopRequested = true; finishMessage = message; transport.quiesce()
        rideDeadline?.cancel(); rideDeadline = nil
        if let originalIdleTimer { UIApplication.shared.isIdleTimerDisabled = originalIdleTimer; self.originalIdleTimer = nil }
        ticker?.invalidate(); ticker = nil; sensors.stop(); SpeedReferenceCollector.shared.stop()
        if failed { TraceUXFeedback.issue() }
        if var sample = pending { sample.result = "cancelled"; append(sample); pending = nil }
        speedCount = observedSpeedCount; latestSpeed = nil; motionCount = sensors.motionCount; gpsCount = sensors.locationCount; refreshLive(at: Self.now)
        syncPollingResults()
        marker("stop", reason); if var value = evidence {
            sensors.populate(&value)
            value.externalReference = SpeedReferenceCollector.shared.summary
            value.closeEvidence(at: Self.now, epoch: Date().timeIntervalSince1970, reason: completed && !phoneOnlyRide ? "completed" : (completed ? "phoneOnlyCompleted" : reason))
            finishedReport = value; reportIncomplete = value.incomplete
            if let q = value.quality, value.rideSummary != nil {
                resultHint = "骑行原厂车速 \(q.speedReplies) 条 · 有效 GPS \(q.gpsFreshUnique) 条 · IMU \(q.imuFreshUnique) 条"
                if let coverage = value.coverage, coverage.gpsCalibrationSamples < q.gpsFreshUnique { resultHint += " · 部分 GPS 精度不足" }
                if q.lowSpeedOnly { resultHint += " · 25 km/h 以上读数未验证" }
            } else { resultHint = "停车及连接证据已保留 · 未完成骑行测试" }
        }
        canRetry = false; set(finishedReport == nil ? (failed ? .failed : .finished) : .saving, message)
        releasePeer { [weak self] in
            guard let self else { return }; self.transport.detach(self.central); self.central = nil; self.claimed = false; self.gattObserver = nil
            if self.finishedReport == nil { self.canRetry = failed; self.set(failed ? .failed : .finished, message) }
        }
        if finishedReport != nil { saveEvidence() }
    }
    func retry() { guard !claimed, !saving else { return }; let mode = connectionOnly; begin(connectionOnly: mode) }
    func retryPairing() {
        guard !claimed, !saving else { return }
        let mode = connectionOnly; begin(connectionOnly: mode, forceRepair: true)
    }
    func chooseOther() { guard !claimed, !saving else { return }; begin(connectionOnly: connectionOnly, useSaved: false) }
    var offersRepair: Bool { retryNeedsPair && !claimed && !saving }
    private func endSaveLease() {
        guard saveLease != .invalid else { return }
        let owned = saveLease; saveLease = .invalid; UIApplication.shared.endBackgroundTask(owned)
    }
    private func checkpointIfDue(force: Bool = false) {
        guard !stopRequested, checkpointJob == nil, var snapshot = evidence,
              force || Self.now-lastCheckpointAt >= SpeedRunPolicy.checkpointInterval else { return }
        lastCheckpointAt = Self.now
        sensors.populate(&snapshot)
        if var read = pending, snapshot.reads.count < 24000 { read.result = "checkpointPending"; snapshot.reads.append(read) }
        snapshot.endUptime = Self.now; snapshot.endEpoch = Date().timeIntervalSince1970
        let root = StudioStorage.applicationSupport, token = runToken
        let immutable = snapshot
        checkpointJob = Task { [weak self] in
            let ok = await Task.detached(priority: .utility) {
                do {
                    var value = immutable
                    value.closeEvidence(at: immutable.endUptime!, epoch: immutable.endEpoch!, reason: "recoveredCheckpoint", recovery: true)
                    try SpeedRecoveryJournal.save(value, root: root); return true
                } catch { return false }
            }.value
            guard let self, self.runToken == token else { return }
            self.checkpointJob = nil; self.checkpointWarning = !ok
            if !ok && !self.stopRequested { self.marker("checkpointFailed", "originalStillInMemory") }
        }
    }
    func saveEvidence() {
        guard let report = finishedReport, !saving else { return }
        saving = true; canRetry = false; progress = 0; set(.saving, "正在保存原始数据…")
        endSaveLease()
        saveLease = UIApplication.shared.beginBackgroundTask(withName: "Speed evidence final save") { [weak self] in
            MainActor.assumeIsolated { self?.endSaveLease() }
        }
        let root = StudioStorage.applicationSupport, id = report.id
        let archiveID = UUID(), checkpoint = checkpointJob, recorder = streamRecorder
        saveJob = Task { [weak self] in
            await checkpoint?.value
            do {
                let result = try await Task.detached(priority: .utility) { [weak self] in
                    var finalReport = report
                    if finalReport.captureBuild == "0.9.60-B88", finalReport.alignment == nil { finalReport.alignment = SpeedAlignmentReport.calculate(finalReport) }
                    if let recorder { finalReport.streams = try recorder.finish() }
                    else if SpeedStreamArchive.exists(sessionID:id,root:root) { finalReport.streams = try SpeedStreamArchive.recover(sessionID:id,root:root) }
                    await self?.setFinalReport(finalReport)
                    try EvidenceCatalog.storeDiagnostic(finalReport, id: id, kind: "speed", applicationSupport: root)
                    let path = "SessionDiagnostics-v1/speed-" + id.uuidString + ".json"
                    let record = try EvidenceCatalog.inspect(relativePath: path, root: root, limits: .init())
                    guard EvidenceCatalog.isExportable(record) else { throw EvidenceCatalog.Failure.invalidSelection }
                    await self?.saveProgress(id: id, value: 0.33, message: "原件已保存，正在生成 ZIP…")
                    var records = [record]
                    if finalReport.streams != nil { records += try SpeedStreamArchive.exportRecords(sessionID:id,root:root) }
                    let archive = try StudioExportArchive.prepare(records: records, root: root, isolatedID: archiveID)
                    await self?.saveProgress(id: id, value: 0.67, message: "ZIP 已生成，正在核对文件完整性…")
                    // Archive.prepare verifies the generated ZIP. Recheck explicitly before
                    // removing the crash-recovery copy, and retain it if cleanup fails.
                    try TraceStoredZIP.verifyContents(archive, requireManifest: true)
                    var cleanupOK = true
                    do { try SpeedRecoveryJournal.removeCommitted(id: id, root: root) } catch { cleanupOK = false }
                    return (archive, record.parseStatus == "parsedMetadata", cleanupOK, finalReport.incomplete)
                }.value
                guard let self, self.finishedReport?.id == id else { return }
                self.endSaveLease(); self.saving = false; self.exportURL = result.0; self.progress = 1
                self.reportIncomplete = result.3 || !result.1
                self.checkpointWarning = !result.2
                if !result.1 { self.resultHint += " · 结构检查未通过，保留原件供分析" }
                self.set(.finished, self.reportIncomplete ? "本轮证据已保存，部分数据需要复核。" : "已完成测速采集"); if self.reportIncomplete { TraceUXFeedback.issue() } else { TraceUXFeedback.saved() }
            } catch {
                guard let self, self.finishedReport?.id == id else { return }
                self.endSaveLease(); self.saving = false
                let local = root.appendingPathComponent("SessionDiagnostics-v1/speed-" + id.uuidString + ".json")
                let stored = FileManager.default.fileExists(atPath: local.path)
                TraceUXFeedback.issue(); self.set(.failed, (stored ? "本轮原件已留在本机，ZIP 尚未生成。" : "本轮记录尚未写入磁盘，仍在内存。") + "请检查空间后点下一步重试。")
            }
        }
    }
    private func setFinalReport(_ report: SpeedBenchmarkEvidence) {
        guard finishedReport?.id == report.id else { return }
        finishedReport = report; streamMetrics = report.streams?.metrics ?? .init()
    }
    private func saveProgress(id: UUID, value: Double, message: String) {
        guard finishedReport?.id == id, saving, phase == .saving else { return }
        progress = max(progress, value); status = message
    }
    @Published private(set) var checkingExport = false
    func verifyBeforeExport(_ action: @escaping () -> Void) {
        guard let url = exportURL, !checkingExport, !saving else { return }
        checkingExport = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .utility) { try TraceStoredZIP.verifyContents(url, requireManifest: true) }.value
                guard let self else { return }; self.checkingExport = false
                guard self.exportURL == url, self.phase == .finished else { return }; action()
            } catch {
                guard let self else { return }; self.checkingExport = false
                guard self.exportURL == url else { return }; self.exportURL = nil
                TraceUXFeedback.issue(); self.set(.failed, "证据包已变化或损坏，原件保留。点下一步重新生成 ZIP。")
            }
        }
    }
    var needsExportRetry: Bool { phase == .failed && finishedReport != nil && exportURL == nil && !saving }
    func acceptsPeripheral(_ item: CBPeripheral, ticket: UUID) -> Bool { epoch == ticket && item === peer && !stopRequested && nextAfterDisconnect == nil }
    func leave() {
        if recoveryLookup != nil { recoveryLookup = nil; set(.idle, "已取消恢复检查。") }
        if claimed && !stopRequested { stop(reason: "viewLeft", message: "已离开采集页面。") }
    }
}

extension SpeedVehicleConnection {
    func transportStateChanged(_ central: CBCentralManager, state: CBManagerState) {
        guard central === self.central else { return }
        if state != .poweredOn {
            if nextAfterDisconnect != nil && state != .unknown && state != .resetting { finishRelease(); return }
            if state == .resetting && claimed && phase != .scanning && nextAfterDisconnect == nil { fail("系统蓝牙正在重置，已保存本轮数据。", reason: "radioReset"); return }
            if state == .unauthorized || state == .poweredOff || state == .unsupported { fail("请打开系统蓝牙并允许 Trace 使用蓝牙。", reason: "bluetoothUnavailable") }
            return
        }
        guard claimed, !stopRequested, phase == .scanning else { return }
        if let target, let item = transport.withIO({ central.retrievePeripherals(withIdentifiers: [target.id]).first }) {
            selected = .init(id: target.id, name: target.name, signal: 0, model: target.model, version: target.version, serialHint: target.serial)
            vehicleName = target.name; evidence?.vehicleModel = target.model; evidence?.advertisedVersion = target.version; connect(item)
        } else { startScan() }
    }
    func transportDiscovered(_ central:CBCentralManager,item:CBPeripheral,manufacturer:Data?,name:String?,connectable:Bool?,signal:Int) {
        guard central === self.central, claimed, !stopRequested, phase == .scanning else { return }
        if scanEvidence[item.identifier] == nil && scanEvidence.count >= 200 { return }
        var discovery = scanEvidence[item.identifier] ?? DiscoveryEvidence()
        discovery.merge(manufacturerData:manufacturer,localName:name,isConnectable:connectable)
        scanEvidence[item.identifier] = discovery
        guard discovery.isEligible, let adv = discovery.advertisement else { return }
        let value = Candidate(id: item.identifier, name: discovery.localName, signal: signal,
            model: adv.model, version: adv.protocolVersion, serialHint: adv.rawTLVs.first(where: {$0.type == 1})?.value)
        peripherals[item.identifier] = item
        if let target, value.id == target.id, (value.name == target.name || value.serialHint == target.serial) { select(value); return }
        if let i = candidates.firstIndex(where: {$0.id == item.identifier}) { if candidates[i].name != value.name || abs(candidates[i].signal-value.signal) >= 5 { candidates[i] = value } }
        else if candidates.count < 24 { candidates.append(value) }
    }
    func centralManager(_ central: CBCentralManager, didConnect item: CBPeripheral) {
        guard central === self.central, item === peer, !stopRequested, nextAfterDisconnect == nil else { return }
        discover(item)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect item: CBPeripheral, error: Error?) {
        guard central === self.central, item === peer else { return }
        if nextAfterDisconnect != nil { finishRelease(); return }
        if target != nil && !triedDirectedScan && !recoveryAfterRateFailure && handshake == .discover {
            triedDirectedScan = true; releasePeer { [weak self] in self?.startScan() }; return
        }
        fail("没有连上车辆，请确认没有其他 App 占用蓝牙。", reason: "connectFailed")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral item: CBPeripheral, error: Error?) {
        guard central === self.central, item === peer else { return }
        if nextAfterDisconnect != nil { finishRelease(); return }
        if handshake == .auth { recoverAuth(rejected: false); return }
        if phase == .riding {
            if var sample = pending { sample.result = "disconnected"; append(sample); pending = nil }
            if recoverRideLink(item, reason: "disconnected") { return }
        }
        fail("车辆蓝牙已断开，本轮已有数据已保留。", reason: "disconnected")
    }
}
extension SpeedVehicleConnection {
    func peripheral(_ item: CBPeripheral, didDiscoverServices error: Error?) {
        guard item === peer, !stopRequested, handshake == .discover else { return }
        let identifier=Self.service
        guard error == nil, let service = transport.withIO({ item.services?.first(where: {$0.uuid == identifier}) }) else { fail("此设备未提供已支持的九号服务。", reason: "serviceMissing"); return }
        let identifiers=[Self.txUUID,Self.rxUUID]; transport.withIO { item.discoverCharacteristics(identifiers, for: service) }
    }
    func peripheral(_ item: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard item === peer, !stopRequested, handshake == .discover else { return }
        let characteristics=transport.withIO { service.characteristics }
        guard error == nil, service.uuid == Self.service,
            let write = characteristics?.first(where: {$0.uuid == Self.txUUID}),
            let notify = characteristics?.first(where: {$0.uuid == Self.rxUUID}),
            transport.properties(write).contains(.writeWithoutResponse) || transport.properties(write).contains(.write),
            transport.properties(notify).contains(.notify) || transport.properties(notify).contains(.indicate) else { fail("车辆读写通道不兼容。", reason: "characteristicMissing"); return }
        tx = write; rx = notify; writeWithResponse = !transport.properties(write).contains(.writeWithoutResponse); handshake = .subscribe; linkStep = 2
        transport.configure(tx:write,rx:notify,withResponse:writeWithResponse,conservative:conservative)
        if !rideInProgress { status = "车辆读写通道已找到，正在订阅回包。" }
        evidence?.writeMode = writeWithResponse ? "withResponse" : "withoutResponse"
        evidence?.maximumWriteLength = transport.maximumWriteLength(item,withResponse:writeWithResponse)
        marker("gattReady", "mode=\(writeWithResponse ? "ack" : "noAck");max=\(evidence?.maximumWriteLength ?? 0);conservative=\(conservative)")
        evidence?.observedRSSI = selected?.signal == 0 ? nil : selected?.signal
        transport.withIO { item.setNotifyValue(true, for: notify) }
    }
    func peripheral(_ item: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard item === peer, characteristic === rx, !stopRequested, nextAfterDisconnect == nil else { return }
        guard error == nil, transport.notifying(characteristic) else { fail("车辆通知通道已失效，本轮数据已保存。", reason: "subscriptionFailed"); return }
        if handshake == .subscribe { linkStep = 3; if !rideInProgress { status = "回包通道已就绪，正在验证车辆身份。" }; startPre() }
    }
    func peripheral(_ item: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if item === peer && invalidatedServices.contains(where: {$0.uuid == Self.service}) { fail("车辆服务已变化，请重新连接。", reason: "servicesChanged") }
    }
}

