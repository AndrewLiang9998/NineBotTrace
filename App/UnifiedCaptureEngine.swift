import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine
import Network
import CoreBluetooth
import NetworkExtension
import Darwin
import GameController
import CoreLocation
import CoreMotion

private final class WiFiLookupCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: ((String?) -> Void)?
    init(_ callback: @escaping (String?) -> Void) { self.callback = callback }
    func finish(_ value: String?) {
        lock.lock(); let cb = callback; callback = nil; lock.unlock(); cb?(value)
    }
}
enum NetworkIdentityResolver {
    static func currentStatus(localIP: String?) async -> NetworkIdentityStatus {
        guard let localIP, IPv4Syntax.isValid(localIP) else { return .noIPv4 }
        guard WiFiIdentityCapability.enabled else { return .unknownWiFiIdentity }
        #if NBT_WIFI_INFO_ENABLED && !targetEnvironment(macCatalyst)
        let ssid: String? = await withCheckedContinuation { cont in
            let gate = WiFiLookupCompletion { cont.resume(returning: $0) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { gate.finish(nil) }
            NEHotspotNetwork.fetchCurrent { network in gate.finish(network?.ssid) }
        }
        return .classify(localIP: localIP, ssid: ssid)
        #else
        return .unknownWiFiIdentity
        #endif
    }
}

enum WiFiObservation {
    private static func sanitizedPrefix(_ ip: String) -> String? {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2]).x"
    }

    static func currentWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let iface = current.pointee
            if let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               let namePtr = iface.ifa_name {
                let name = String(cString: namePtr)
                if name == "en0" {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        return String(cString: host)
                    }
                }
            }
            ptr = iface.ifa_next
        }
        return nil
    }

    /// 被动读取本机活动 IPv4 网卡与个人热点网桥（bridge100 / ap1）脱敏网段快照，不发起任何网络探测。
    static func currentInterfaceSnapshot() -> WizardInterfaceSnapshot {
        var snapshot = WizardInterfaceSnapshot()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return snapshot }
        defer { freeifaddrs(ifaddr) }
        var names = Set<String>()
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let iface = current.pointee
            let flags = Int32(bitPattern: iface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               let namePtr = iface.ifa_name {
                let name = String(cString: namePtr)
                names.insert(name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let ip: String? = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
                    ? String(cString: host)
                    : nil
                if name == "en0" {
                    snapshot.wifiEn0Present = true
                    snapshot.wifiEn0Prefix = ip.flatMap { sanitizedPrefix($0) }
                } else if name == "bridge100" || name == "ap1" {
                    snapshot.hotspotBridgePresent = true
                    if let prefix = ip.flatMap({ sanitizedPrefix($0) }) {
                        if name == "bridge100" || snapshot.hotspotBridgePrefix == nil {
                            snapshot.hotspotBridgePrefix = prefix
                        }
                    }
                }
            }
            ptr = iface.ifa_next
        }
        snapshot.activeIPv4Interfaces = Array(names.sorted().prefix(16))
        return snapshot
    }
}

// Local count only: nearby advertisements are not a verified vehicle identity.
private final class PassiveBLEAdvScanner: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    private var central: CBCentralManager?
    private var counts = BLEWindowCounter()
    private var broadcastStats = WizardBLEBroadcastStats()
    struct Result: Sendable { let window: BLEWindowEvidence; let stats: WizardBLEBroadcastStats }
    private var completion: ((Result) -> Void)?
    private var finished = false
    private var startedAt: Double?
    private let queue = DispatchQueue(label: "ninebottrace.passive.ble.count")
    private let duration: Double = 8

    func scan() async -> Result {
        await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                queue.async {
                    if self.finished { cont.resume(returning: .init(window:self.counts.snapshot(status: .interrupted, seconds: 0), stats:self.broadcastStats)); return }
                    self.completion = { cont.resume(returning: $0) }
                    self.central = CBCentralManager(delegate: self, queue: self.queue, options: [CBCentralManagerOptionShowPowerAlertKey: false])
                    // Initial radio readiness is separate from the actual observation window.
                    self.queue.asyncAfter(deadline: .now() + 5) {
                        if self.startedAt == nil { self.finish(.notReady) }
                    }
                }
            }
        } onCancel: { self.queue.async { self.finish(.interrupted) } }
    }
    private func finish(_ status: BLEWindowStatus) {
        guard !finished else { return }; finished = true
        let elapsed = startedAt.map { max(0, ProcessInfo.processInfo.systemUptime - $0) } ?? 0
        let finalStatus: BLEWindowStatus = status == .completed && (elapsed < 7.5 || elapsed > 12) ? .interrupted : status
        let result = Result(window:counts.snapshot(status: finalStatus, seconds: elapsed), stats:broadcastStats)
        central?.stopScan(); central?.delegate = nil
        let cb = completion; completion = nil; central = nil; cb?(result)
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !finished else { return }
        switch central.state {
        case .poweredOn:
            guard startedAt == nil else { return }
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            startedAt = ProcessInfo.processInfo.systemUptime
            queue.asyncAfter(deadline: .now() + duration) {
                self.finish(self.central?.isScanning == true && self.central?.state == .poweredOn ? .completed : .interrupted)
            }
        case .poweredOff: finish(.poweredOff)
        case .unauthorized: finish(.unauthorized)
        case .unsupported: finish(.unsupported)
        case .resetting, .unknown: if startedAt != nil { finish(.interrupted) }
        @unknown default: finish(.interrupted)
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard !finished, startedAt != nil else { return }
        // Existing broad candidate heuristic; no new targeted protocol or payload extraction.
        let name = ((advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "").uppercased()
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let candidate = name.contains("NINEBOT") || name.contains("SEGWAY") || name.contains("MMAX") || uuids.contains(where: { $0.uuidString.uppercased().hasPrefix("6E400001") })
        counts.observe(id: peripheral.identifier, candidate: candidate, rssi: RSSI.intValue)
        let rssiVal = RSSI.intValue
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let hasName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?.isEmpty == false
        let hasMfg = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?.isEmpty == false
        let hasUUIDs = !uuids.isEmpty
        let hasServiceData = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?.isEmpty == false
        broadcastStats.record(rssi:rssiVal,connectable:connectable,hasLocalName:hasName,hasManufacturerData:hasMfg,hasServiceUUIDs:hasUUIDs,hasServiceData:hasServiceData)
    }
}

private final class WizardMouseMotionThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Double = -1
    private var retained = 0
    func allow(_ time: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard time.isFinite, time >= 0, time - last >= 0.25, retained < 128 else { return false }
        last = time; retained += 1; return true
    }
}
// Typed leases are used only inside the main wizard's exclusive operation stage.
// All other in-app input features are gated to ready/done, and stop runs on the
// same main actor before that gate opens. No closure identity or private API is
// assumed. Deinit deliberately does not asynchronously clear handlers, because
// that path cannot establish ownership relative to a later feature/session.
@MainActor
private final class WizardInputHandlerLease {
    private let button: GCControllerButtonInput?
    private let keyboard: GCKeyboardInput?
    private var released = false
    init(button: GCControllerButtonInput) { self.button = button; keyboard = nil }
    init(keyboard: GCKeyboardInput) { self.keyboard = keyboard; button = nil }
    var isPresent: Bool { !released && (button?.pressedChangedHandler != nil || keyboard?.keyChangedHandler != nil) }
    func release() {
        guard !released else { return }; released = true
        if let input = button { input.pressedChangedHandler = nil }
        if let keyboardInput = keyboard { keyboardInput.keyChangedHandler = nil }
    }
}
@MainActor
private final class WizardControllerBinding {
    let controller: GCController
    let sourceID: Int
    let elementIDs: [ObjectIdentifier]
    let remapped: Bool
    let remappings: [WizardInputRemapping]
    var leases: [WizardInputHandlerLease] = []
    var occupied: [GCControllerButtonInput] = []
    init(controller: GCController, sourceID: Int, elementIDs: [ObjectIdentifier], remapped: Bool, remappings: [WizardInputRemapping]) {
        self.controller = controller; self.sourceID = sourceID; self.elementIDs = elementIDs
        self.remapped = remapped; self.remappings = remappings
    }
    func release() { for lease in leases { lease.release() }; leases.removeAll() }
}

// Operation-stage monitor: OS-delivered callbacks only. No device connection,
// payload collection, controller discovery or network sends. B50 media test is explicit and foreground-only.
@MainActor
private final class WizardOperationMonitor: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private var pathMonitor: NWPathMonitor?
    private var checkpointTimer: Timer?
    private var controllers: [ObjectIdentifier: WizardControllerBinding] = [:]
    private var keyboard: GCKeyboardInput?
    private var keyboardLease: WizardInputHandlerLease?
    private var keyboardSourceID: Int?
    private var mouseBindings: [ObjectIdentifier: (sourceID: Int, leases: [WizardInputHandlerLease], scroll: GCControllerDirectionPad?, movement: GCMouseInput?)] = [:]
    private var focusedSourceID: Int?
    private var preferFocusedKeyboard = false
    private var focusedViewHasFocus = false
    private let inputInbox = WizardInputDeliveryBuffer()
    private var background = false
    private var running = false
    private var stopping = false
    var isRunning: Bool { running && !stopping }
    private var scanConfirmation = WizardScanConfirmation()
    private var requestedMode: WizardAdvertisementMode?
    private let activityEligible: () -> Bool
    private var evidence: WizardOperationEvidence
    private var mediaProbe: B50MediaProbe?
    private let buttonOnly: Bool
    private let automaticGuidance: Bool
    private var radioBatch = WizardBLEBroadcastStats()
    private var guidedTimer: Timer?
    private var lastGuidedTick: Double?
    var onGuided: ((WizardGuidedKeys?) -> Void)?
    var onMediaTestChanged: ((Bool, Double) -> Void)?
    var onLiveSignal: ((WizardLiveSignal) -> Void)?
    private func publishGuided() { onGuided?(evidence.guidedKeys) }
    private func stopGuidedTimer() { guidedTimer?.invalidate();guidedTimer=nil;lastGuidedTick=nil }
    private func interruptGuided(_ reason: WizardGuidedInterrupt) {
        stopGuidedTimer()
        if evidence.guidedKeys?.finish(at:elapsedNow,as:.interrupted,reason:reason) == true { publishGuided() }
    }
    private func advanceGuided() {
        guard !background, checkBudget() else { return }
        let now=elapsedNow
        if let last=lastGuidedTick, now-last > WizardGuidedKeys.maxLate {
            drainInputInbox(publish:false);interruptGuided(.timerDelayed);checkpointIfNeeded(force:true);return
        }
        lastGuidedTick=now
        guard evidence.guidedKeys?.tick(at:now) == true else { return }
        publishGuided()
        if evidence.guidedKeys?.timed != true {
            stopGuidedTimer()
            if automaticGuidance, mediaTestActive, evidence.guidedKeys?.groups.last?.phase == .awaitingConfirmation {
                drainInputInbox(publish:false)
                if evidence.guidedKeys?.finish(at:elapsedNow,as:.prompted) == true { publishGuided() }
                checkpointIfNeeded(force:true)
                // Leave advancement to the UI/owner, never synthesize a key.
            } else { checkpointIfNeeded(force:true) }
        }
    }
    func finishGuided(confirmed: Bool) {
        guard !background,checkBudget() else { return }
        drainInputInbox(publish:false)
        guard evidence.guidedKeys?.finish(at:elapsedNow,as:confirmed ? .confirmed : .cancelled) == true else { return }
        stopGuidedTimer();publishGuided();checkpointIfNeeded(force:true)
    }
    var mediaTestActive: Bool { mediaProbe?.testActive == true }
    private func startMediaObservation() {
        if mediaProbe == nil {
            let start=sessionStart
            mediaProbe=B50MediaProbe(clock:{ wizardContinuousSeconds()-start }) { [weak self] kind, timestamp, before, after, routes, level, seekPhase, skipSeconds in
                guard let self,self.running else { return }
                var media=self.evidence.mediaCapture ?? B50MediaCapture()
                let previous=media.total
                media.record(kind,at:timestamp,before:before,after:after,routes:routes,volumeLevel:level,seekPhase:seekPhase,skipSeconds:skipSeconds)
                self.evidence.mediaCapture=media
                if media.total > previous, kind == .volume || kind.remote || kind.audioCue {
                    if kind == .volume || kind.remote {
                        self.evidence.guidedKeys?.recordMedia(at:timestamp,volume:kind == .volume)
                        if self.evidence.guidedKeys != nil { self.publishGuided() }
                    }
                    let detail: String
                    let channel: String
                    if kind == .volume, let b = before, let a = after {
                        let arrow = a > b ? "上调" : "下调"
                        detail = "音量\(arrow) \(Int((b * 100).rounded()))% → \(Int((a * 100).rounded()))%"
                        channel = "系统音量"
                    } else if kind == .route {
                        let routeText = (routes ?? []).isEmpty ? "无输出" : (routes ?? []).joined(separator: "/")
                        detail = "路由切换 (\(routeText))"
                        channel = "音频路由/HFP"
                    } else if kind.audioCue {
                        detail = WizardLiveSignal.mediaDisplayName(kind, seekPhase: seekPhase)
                        channel = "音频中断/语音"
                    } else {
                        detail = WizardLiveSignal.mediaDisplayName(kind, seekPhase: seekPhase)
                        channel = "媒体遥控"
                    }
                    self.onLiveSignal?(WizardLiveSignal(channel: channel, detail: detail, elapsedSeconds: timestamp))
                }
                let forceSync = kind == .testStarted || kind == .testStopped || kind == .testBlocked || kind == .testFailed || kind.audioCue
                self.checkpointIfNeeded(force: forceSync)
            }
            mediaProbe?.onTestStateChanged = { [weak self] active in
                let remaining = active ? (self?.mediaProbe?.testRemainingSeconds ?? 60) : 0
                self?.onMediaTestChanged?(active, remaining)
                if !active, let self, !self.stopping, self.automaticGuidance, self.evidence.guidedKeys?.active == true {
                    self.interruptGuided(.mediaUnavailable); self.checkpointIfNeeded(force:true)
                }
            }
        }
        mediaProbe?.keepPlaybackForKeyCapture = automaticGuidance
        mediaProbe?.beginObservation()
    }
    func toggleMediaTest() {
        guard !background,evidence.guidedKeys?.active != true,checkBudget() else { return }
        if mediaTestActive { mediaProbe?.endTest() } else { mediaProbe?.beginTest() }
        checkpointIfNeeded(force:true)
    }
    func renewMediaTest() {
        guard !background, mediaTestActive, checkBudget() else { return }
        mediaProbe?.renewTest()
        checkpointIfNeeded(force:true)
    }
    private let allowed: () -> WizardMonitorDecision
    private let sessionStart: Double
    private let onCheckpoint: (WizardOperationEvidence) -> Void
    private var checkpointThrottle = WizardCheckpointThrottle()
    private var controllerObservers: [NSObjectProtocol] = []
    init(seed: WizardOperationEvidence, sessionStart: Double, buttonOnly: Bool, automaticGuidance: Bool, activityEligible: @escaping () -> Bool, allowed: @escaping () -> WizardMonitorDecision, checkpoint: @escaping (WizardOperationEvidence) -> Void) {
        evidence = seed; self.sessionStart = sessionStart; self.buttonOnly = buttonOnly; self.automaticGuidance = automaticGuidance; self.activityEligible = activityEligible
        self.allowed = allowed; onCheckpoint = checkpoint; super.init()
    }
    func start(background: Bool) {
        guard !running, allowed() == .observe else { return }
        running = true; self.background = background
        if !background { startMediaObservation() }
        // The observation sink can synchronously stop this monitor if its
        // checkpoint cannot be persisted. Do not recreate resources afterward.
        guard running, !stopping else { return }
        evidence.inputTransition(at: elapsedNow, reason: background ? .background : .reconnecting)
        if !buttonOnly { central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
        let monitor = NWPathMonitor(); pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi)
            let state: WizardPathState
            switch path.status {
            case .satisfied: state = .satisfied
            case .requiresConnection: state = .requiresConnection
            case .unsatisfied: state = .unsatisfied
            @unknown default: state = .unknown
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.checkBudget() else { return }
                self.evidence.observePath(wifi: wifi, state: state); self.checkpointIfNeeded()
            }
        }
        monitor.start(queue: DispatchQueue(label: "ninebottrace.wizard.path"))
        // Listen only to system notifications for controllers already connected
        // to iOS. No discovery, media takeover or background input monitoring.
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCKeyboardDidConnect, .GCKeyboardDidDisconnect, .GCMouseDidConnect, .GCMouseDidDisconnect, .GCMouseDidBecomeCurrent] {
            controllerObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.background, self.checkBudget() else { return }
                    self.refreshController(); self.refreshKeyboard(); self.refreshMouse(); self.synchronizeInputCoverage(); self.checkpointIfNeeded()
                }
            })
        }
        refreshController(); refreshKeyboard(); refreshMouse(); synchronizeInputCoverage()
        checkpointTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.checkBudget() else { return }
                self.configureScan(); self.refreshController(); self.refreshKeyboard(); self.refreshMouse(); self.synchronizeInputCoverage(); self.checkpointIfNeeded()
            }
        }
        checkpointIfNeeded(force: true)
    }
    private func checkBudget() -> Bool {
        guard running, !stopping else { return false }
        switch allowed() {
        case .observe: return true
        case .pause: stop(reason: .sessionStopped); return false
        case .expired: evidence.limitReached = true; stop(reason: .expired); return false
        }
    }
    func setBackground(_ value: Bool, reason: WizardInputPauseReason = .background) {
        guard checkBudget() else { return }
        if value {
            mediaProbe?.suspend()
            guard running, !stopping else { return }
            inputInbox.pauseAll(); drainInputInbox(publish: false)
            interruptGuided(.background)
            evidence.inputTransition(at: elapsedNow, reason: reason)
        }
        if background != value { background = value; refreshController(); refreshKeyboard(); refreshMouse() }
        if !value {
            startMediaObservation()
            guard running, !stopping else { return }
            synchronizeInputCoverage()
        }
        configureScan()
        checkpointIfNeeded(force: true)
    }
    func refreshActivityPolicy() {
        guard checkBudget() else { return }
        configureScan(); checkpointIfNeeded()
    }
    private func desiredMode() -> WizardAdvertisementMode {
        let supportsEnhancement: Bool
        if #available(iOS 26.0, *) { supportsEnhancement = true } else { supportsEnhancement = false }
        return WizardAdvertisementMode.resolve(background: background, supportsActivityEnhancement: supportsEnhancement, activityEligible: activityEligible())
    }
    private func configureScan() {
        guard !buttonOnly, checkBudget(), let central, central.state == .poweredOn else { return }
        let mode = desiredMode()
        // Do not restart a pending request on every checkpoint. Reconfigure only
        // for a changed policy or a radio transition that invalidates it.
        if requestedMode == mode { confirmScanState(); return }
        central.stopScan(); requestedMode = mode; scanConfirmation.request(background: background)
        // iOS 26 may allow foreground-equivalent PUBLIC advertisement observation
        // with an active Live Activity. iOS, not this policy, determines delivery.
        // Aggregate callback counts only; no identifiers or advertisement bytes.
        let services: [CBUUID]? = mode.requiresStandardServiceFilter ? ["180A", "180F", "1812"].map { CBUUID(string: $0) } : nil
        central.scanForPeripherals(withServices: services, options: [CBCentralManagerScanOptionAllowDuplicatesKey: mode.allowsDuplicateCallbacks])
        confirmScanState()
    }
    // isScanning may become true after the request returns. Do not mark a radio
    // failure merely because the request is asynchronous. No extra scan requests.
    private func confirmScanState() {
        let scanning = running && central?.state == .poweredOn && central?.isScanning == true
        if scanConfirmation.confirm(background: background, scanning: scanning) {
            evidence.scanStarted(background: background, activityEnhanced: requestedMode == .backgroundActivity)
        }
    }
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.central === central, self.checkBudget() else { return }
            if central.state == .poweredOn { self.configureScan() }
            else {
                self.requestedMode = nil; self.scanConfirmation.invalidate()
                self.evidence.radioUnavailableEvents = WizardInputCounts.increment(self.evidence.radioUnavailableEvents)
            }
            self.checkpointIfNeeded(force: true)
        }
    }
    var onBroadcastBatch: ((WizardBLEBroadcastStats) -> Void)?
    private func flushRadioBatch() {
        guard radioBatch.totalCallbacks > 0 else { return }
        let batch=radioBatch;radioBatch=WizardBLEBroadcastStats();onBroadcastBatch?(batch)
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let rssiVal = RSSI.intValue
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let hasName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?.isEmpty == false
        let hasMfg = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?.isEmpty == false
        let hasUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.isEmpty == false
        let hasServiceData = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?.isEmpty == false
        // CoreBluetooth delivers this manager's delegate on .main. Process it
        // there once; do not enqueue a second task or compare/serialize a full
        // report for every advertisement. Lifecycle and scan policy are reconciled
        // on the same actor, so counts belong to the observed delivery phase.
        MainActor.assumeIsolated {
            guard !self.buttonOnly, self.central === central, self.checkBudget(), central.state == .poweredOn, central.isScanning else { return }
            guard self.requestedMode == self.desiredMode() else { self.configureScan(); return }
            self.confirmScanState()
            guard self.scanConfirmation.confirmed == self.background else { return }
            self.evidence.observeCallback(background: self.background, activityEnhanced: self.requestedMode == .backgroundActivity)
            self.radioBatch.record(rssi:rssiVal,connectable:connectable,hasLocalName:hasName,hasManufacturerData:hasMfg,hasServiceUUIDs:hasUUIDs,hasServiceData:hasServiceData)
            // A periodic/forced checkpoint flushes the exact aggregate; no UI
            // update or filesystem write on this radio callback hot path.
        }
    }
    private func releaseController() {
        for binding in controllers.values { inputInbox.disable(binding.sourceID) }
        drainInputInbox(publish: false)
        for binding in controllers.values { binding.release() }
        controllers.removeAll()
    }
    private static let controllerNames: [String: String] = [
        GCInputButtonA: "button.a", GCInputButtonB: "button.b", GCInputButtonX: "button.x", GCInputButtonY: "button.y",
        GCInputButtonMenu: "button.menu", GCInputButtonOptions: "button.options", GCInputButtonHome: "button.home",
        GCInputLeftShoulder: "button.leftShoulder", GCInputRightShoulder: "button.rightShoulder",
        GCInputLeftTrigger: "button.leftTrigger", GCInputRightTrigger: "button.rightTrigger",
        GCInputLeftThumbstickButton: "button.leftThumbstick", GCInputRightThumbstickButton: "button.rightThumbstick"]
    private static func controllerElements(_ profile: GCPhysicalInputProfile) -> [(GCControllerButtonInput, String)] {
        var result: [(GCControllerButtonInput, String)] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ button: GCControllerButtonInput, _ name: String) {
            if seen.insert(ObjectIdentifier(button)).inserted { result.append((button, name)) }
        }
        if let pad = profile.dpads[GCInputDirectionPad] {
            add(pad.up, "dpad.up"); add(pad.down, "dpad.down"); add(pad.left, "dpad.left"); add(pad.right, "dpad.right")
        }
        for name in controllerNames.keys.sorted() {
            if let button = profile.buttons[name], let canonical = controllerNames[name] { add(button, canonical) }
        }
        // Public buttons outside the standard aliases still get captured. Only an
        // anonymous per-source ordinal is exported; no arbitrary OEM name is kept.
        var unknown = 0
        for button in profile.allButtons.sorted(by: { ObjectIdentifier($0).hashValue < ObjectIdentifier($1).hashValue }) {
            guard !seen.contains(ObjectIdentifier(button)) else { continue }
            add(button, "button.other.\(unknown)"); unknown += 1
        }
        return result
    }
    private static func remappings(_ profile: GCPhysicalInputProfile) -> [WizardInputRemapping] {
        guard profile.hasRemappedElements else { return [] }
        return controllerNames.keys.sorted().compactMap { physicalName in
            guard let physical = controllerNames[physicalName],
                  let logical = controllerNames[profile.mappedElementAlias(forPhysicalInputName: physicalName)], physical != logical else { return nil }
            return .init(physical: physical, logical: logical)
        }
    }
    private func refreshController() {
        guard running, !background else { releaseController(); evidence.controllerAvailability = .paused; return }
        let connected = GCController.controllers()
        updateProbe { $0.controllerCount = min(256, connected.count) }
        let ids = Set(connected.map(ObjectIdentifier.init))
        for id in Array(controllers.keys) where !ids.contains(id) {
            if let old = controllers.removeValue(forKey: id) {
                inputInbox.disable(old.sourceID); drainInputInbox(publish: false); old.release()
            }
        }
        for controller in connected {
            let id = ObjectIdentifier(controller), profile = controller.physicalInputProfile
            let all = Self.controllerElements(profile), inputs = Array(all.prefix(256)), mappings = Self.remappings(profile)
            let elementIDs = inputs.map { ObjectIdentifier($0.0) }
            if let previous = controllers[id], previous.elementIDs == elementIDs,
               previous.remapped == profile.hasRemappedElements, previous.remappings == mappings,
               previous.leases.allSatisfy({ $0.isPresent }), previous.occupied.allSatisfy({ $0.pressedChangedHandler != nil }) { continue }
            if let old = controllers.removeValue(forKey: id) {
                inputInbox.disable(old.sourceID); drainInputInbox(publish: false); old.release()
            }
            evidence.inputTransition(at: elapsedNow, reason: .reconnecting)
            let available = inputs.filter { $0.0.pressedChangedHandler == nil }
            let occupied = inputs.filter { $0.0.pressedChangedHandler != nil }
            guard let sourceID = evidence.registerInputSource(channel: .gameController, elements: available.map(\.1),
                    available: min(1_000_000, all.count), occupied: occupied.count, remapped: profile.hasRemappedElements, remappings: mappings) else { continue }
            let binding = WizardControllerBinding(controller: controller, sourceID: sourceID, elementIDs: elementIDs,
                                                  remapped: profile.hasRemappedElements, remappings: mappings)
            binding.occupied = occupied.map(\.0)
            controllers[id] = binding
            inputInbox.enable(sourceID)
            let inbox = inputInbox, sessionStart = self.sessionStart
            for (button, element) in available {
                button.pressedChangedHandler = { [weak self] _, value, pressed in
                    let entered = wizardContinuousSeconds() - sessionStart
                    guard inbox.offer(.init(elapsed: entered, channel: .gameController, sourceID: sourceID,
                                             element: element, phase: pressed ? .down : .up, value: Double(value))) else { return }
                    Self.deliverInputOnMain(inbox) { [weak self] batch in
                        self?.acceptInputBatch(batch)
                        _ = self?.checkBudget()
                    }
                }
                binding.leases.append(WizardInputHandlerLease(button: button))
            }
            evidence.inputTransition(at: elapsedNow, reason: .active)
        }
        if connected.isEmpty { evidence.controllerAvailability = .noneOrAmbiguous }
        else if controllers.values.contains(where: { !$0.leases.isEmpty }) { evidence.controllerAvailability = .observing }
        else if controllers.values.contains(where: { !$0.occupied.isEmpty }) { evidence.controllerAvailability = .handlerOccupied }
        else { evidence.controllerAvailability = .unsupported }
    }
    private var elapsedNow: Double { wizardContinuousSeconds() - sessionStart }
    nonisolated private static func deliverInputOnMain(_ inbox: WizardInputDeliveryBuffer,
            _ action: @MainActor @escaping @Sendable (WizardInputDeliveryBuffer.Batch) -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated { action(inbox.drain()) } }
        else if inbox.requestDelivery() {
            // One queued main wakeup per inbox, regardless of callback rate.
            // Taking data also releases its reservation, even if its owner died.
            DispatchQueue.main.async { action(inbox.drain(completingScheduledDelivery: true)) }
        }
    }
    private func drainInputInbox(publish: Bool = true) {
        acceptInputBatch(inputInbox.drain(), publish: publish)
    }
    private func acceptInputBatch(_ batch: WizardInputDeliveryBuffer.Batch, publish: Bool = true) {
        guard !batch.receipts.isEmpty || batch.dropped > 0 else { return }
        let processed = elapsedNow
        for receipt in batch.receipts {
            evidence.observePublicInput(element: receipt.element, phase: receipt.phase, elapsed: receipt.elapsed,
                processed: processed, channel: receipt.channel, sourceID: receipt.sourceID, value: receipt.value)
        }
        if let last = batch.receipts.last(where: { $0.phase != .move }) {
            if evidence.guidedKeys != nil { publishGuided() }
            let ch = last.channel == .gameController ? "标准控制器" : last.channel == .gcMouse ? "鼠标/滚轮" : "硬件键盘"
            onLiveSignal?(WizardLiveSignal(channel: ch, detail: WizardLiveSignal.inputDisplayName(last.element, phase: last.phase), elapsedSeconds: last.elapsed))
        }
        if batch.dropped > 0, var capture = evidence.inputCapture {
            capture.queueDroppedEvents = min(1_000_000, (capture.queueDroppedEvents ?? 0) + batch.dropped)
            evidence.inputCapture = capture
        }
        if publish { checkpointIfNeeded() }
    }
    private func updateProbe(_ change: (inout WizardInputProbe) -> Void) {
        var probe = evidence.inputProbe ?? WizardInputProbe()
        change(&probe); evidence.inputProbe = probe
    }
    private func releaseKeyboard() {
        if let keyboardSourceID { inputInbox.disable(keyboardSourceID) }
        drainInputInbox(publish: false)
        keyboardLease?.release(); keyboardLease = nil
        keyboard = nil; keyboardSourceID = nil
    }
    private func releaseMouse() {
        for binding in mouseBindings.values { inputInbox.disable(binding.sourceID) }
        drainInputInbox(publish: false)
        for binding in mouseBindings.values {
            for lease in binding.leases { lease.release() }
            binding.scroll?.valueChangedHandler = nil
            binding.movement?.mouseMovedHandler = nil
        }
        mouseBindings.removeAll()
    }
    private func refreshMouse() {
        guard running, !background else { releaseMouse(); return }
        let connectedMice = GCMouse.mice()
        let activeIDs = Set(connectedMice.map(ObjectIdentifier.init))
        for oldID in Array(mouseBindings.keys) where !activeIDs.contains(oldID) {
            if let old = mouseBindings.removeValue(forKey: oldID) {
                inputInbox.disable(old.sourceID); drainInputInbox(publish: false)
                for lease in old.leases { lease.release() }
                old.scroll?.valueChangedHandler = nil
                old.movement?.mouseMovedHandler = nil
            }
        }
        for mouse in connectedMice {
            guard let input = mouse.mouseInput else { continue }
            let mid = ObjectIdentifier(mouse)
            if let existing = mouseBindings[mid],
               existing.leases.allSatisfy({ $0.isPresent }),
               (existing.scroll == nil || existing.scroll?.valueChangedHandler != nil),
               (existing.movement == nil || existing.movement?.mouseMovedHandler != nil) { continue }
            if let old = mouseBindings.removeValue(forKey: mid) {
                inputInbox.disable(old.sourceID); drainInputInbox(publish: false)
                for lease in old.leases { lease.release() }
                old.scroll?.valueChangedHandler = nil
                old.movement?.mouseMovedHandler = nil
            }
            var candidates: [(GCControllerButtonInput, String)] = [(input.leftButton, "mouse.left")]
            if let right = input.rightButton { candidates.append((right, "mouse.right")) }
            if let middle = input.middleButton { candidates.append((middle, "mouse.middle")) }
            for (idx, aux) in (input.auxiliaryButtons ?? []).prefix(8).enumerated() {
                candidates.append((aux, "mouse.auxiliary.\(idx)"))
            }
            let availableButtons = candidates.filter { $0.0.pressedChangedHandler == nil }
            let occupiedButtons = candidates.count - availableButtons.count
            let scrollPad = input.scroll.valueChangedHandler == nil ? input.scroll : nil
            let scrollElements = ["mouse.scroll.up", "mouse.scroll.down", "mouse.scroll.left", "mouse.scroll.right"]
            let occupiedScroll = scrollPad == nil ? scrollElements.count : 0
            var elemNames = availableButtons.map(\.1)
            if scrollPad != nil { elemNames.append(contentsOf: scrollElements) }
            let movement = input.mouseMovedHandler == nil ? input : nil
            if movement != nil { elemNames.append("mouse.move") }
            let totalAvailable = candidates.count + scrollElements.count + 1
            let totalOccupied = occupiedButtons + occupiedScroll + (movement == nil ? 1 : 0)
            guard !elemNames.isEmpty,
                  let sourceID = evidence.registerInputSource(channel: .gcMouse, elements: elemNames, available: totalAvailable, occupied: totalOccupied) else { continue }
            inputInbox.enable(sourceID)
            let inbox = inputInbox, sessionStart = self.sessionStart
            var leases: [WizardInputHandlerLease] = []
            for (btn, elem) in availableButtons {
                btn.pressedChangedHandler = { [weak self] _, value, pressed in
                    let entered = wizardContinuousSeconds() - sessionStart
                    guard inbox.offer(.init(elapsed: entered, channel: .gcMouse, sourceID: sourceID, element: elem, phase: pressed ? .down : .up, value: Double(value))) else { return }
                    Self.deliverInputOnMain(inbox) { [weak self] batch in
                        self?.acceptInputBatch(batch)
                        _ = self?.checkBudget()
                    }
                }
                leases.append(WizardInputHandlerLease(button: btn))
            }
            scrollPad?.valueChangedHandler = { [weak self] _, xValue, yValue in
                let entered = wizardContinuousSeconds() - sessionStart
                if abs(yValue) > 0.05 {
                    let elem = yValue > 0 ? "mouse.scroll.up" : "mouse.scroll.down"
                    if inbox.offer(.init(elapsed: entered, channel: .gcMouse, sourceID: sourceID, element: elem, phase: .down, value: Double(yValue))) {
                        Self.deliverInputOnMain(inbox) { [weak self] batch in
                            self?.acceptInputBatch(batch)
                            _ = self?.checkBudget()
                        }
                    }
                }
                if abs(xValue) > 0.05 {
                    let elem = xValue > 0 ? "mouse.scroll.right" : "mouse.scroll.left"
                    if inbox.offer(.init(elapsed: entered, channel: .gcMouse, sourceID: sourceID, element: elem, phase: .down, value: Double(xValue))) {
                        Self.deliverInputOnMain(inbox) { [weak self] batch in
                            self?.acceptInputBatch(batch)
                            _ = self?.checkBudget()
                        }
                    }
                }
            }
            // Use a bounded scalar motion sample; full X/Y deltas are retained
            // in the Return Lab. Motion is never a key press or a live key match.
            let throttle = WizardMouseMotionThrottle()
            movement?.mouseMovedHandler = { [weak self] _, x, y in
                let magnitude = hypot(Double(x), Double(y)), entered = wizardContinuousSeconds() - sessionStart
                guard magnitude.isFinite, magnitude > 0, magnitude <= 1_000_000, throttle.allow(entered) else { return }
                if inbox.offer(.init(elapsed: entered, channel: .gcMouse, sourceID: sourceID, element: "mouse.move", phase: .move, value: magnitude)) {
                    Self.deliverInputOnMain(inbox) { [weak self] batch in
                        self?.acceptInputBatch(batch); _ = self?.checkBudget()
                    }
                }
            }
            mouseBindings[mid] = (sourceID: sourceID, leases: leases, scroll: scrollPad, movement: movement)
        }
    }
    // Only named non-text keys are admitted. Letter, number, punctuation and
    // keypad text never enter the evidence stream, even if the OS delivers them.
    private static let keyboardNames: [GCKeyCode: String] = {
        var names: [GCKeyCode: String] = [
            .upArrow: "key.upArrow", .downArrow: "key.downArrow", .leftArrow: "key.leftArrow", .rightArrow: "key.rightArrow",
            .returnOrEnter: "key.returnOrEnter", .escape: "key.escape", .spacebar: "key.spacebar", .tab: "key.tab",
            .deleteOrBackspace: "key.backspace", .deleteForward: "key.deleteForward", .insert: "key.insert",
            .home: "key.home", .end: "key.end", .pageUp: "key.pageUp", .pageDown: "key.pageDown",
            .printScreen: "key.printScreen", .scrollLock: "key.scrollLock", .pause: "key.pause",
            .keypadNumLock: "key.numLock", .capsLock: "key.capsLock", .application: "key.application", .keypadEnter: "key.keypadEnter",
            .leftControl: "key.leftControl", .leftShift: "key.leftShift", .leftAlt: "key.leftAlt", .leftGUI: "key.leftGUI",
            .rightControl: "key.rightControl", .rightShift: "key.rightShift", .rightAlt: "key.rightAlt", .rightGUI: "key.rightGUI"]
        let functions: [GCKeyCode] = [.F1,.F2,.F3,.F4,.F5,.F6,.F7,.F8,.F9,.F10,.F11,.F12,.F13,.F14,.F15,.F16,.F17,.F18,.F19,.F20]
        for (index, key) in functions.enumerated() { names[key] = "key.f\(index + 1)" }
        return names
    }()
    private func refreshKeyboard() {
        guard running, !background else { releaseKeyboard(); updateProbe { $0.keyboardStatus = .paused }; return }
        guard !preferFocusedKeyboard else { releaseKeyboard(); updateProbe { $0.keyboardStatus = .focusFallback }; return }
        guard let device = GCKeyboard.coalesced, let profile = device.keyboardInput else { releaseKeyboard(); updateProbe { $0.keyboardStatus = .absent }; return }
        if keyboard === profile, keyboardLease?.isPresent == true { return }
        releaseKeyboard()
        guard profile.keyChangedHandler == nil else { updateProbe { $0.keyboardStatus = .handlerOccupied }; return }
        let supported = Self.keyboardNames.filter { profile.button(forKeyCode: $0.key) != nil }.map(\.value).sorted()
        guard let sourceID = evidence.registerInputSource(channel: .gcKeyboard, elements: supported, available: supported.count) else { return }
        keyboard = profile; keyboardSourceID = sourceID
        inputInbox.enable(sourceID)
        let inbox = inputInbox, sessionStart = self.sessionStart, names = Self.keyboardNames
        profile.keyChangedHandler = { [weak self] _, _, key, pressed in
            let entered = wizardContinuousSeconds() - sessionStart
            guard let element = names[key] else { return }
            guard inbox.offer(.init(elapsed: entered, channel: .gcKeyboard, sourceID: sourceID,
                                    element: element, phase: pressed ? .down : .up, value: pressed ? 1 : 0)) else { return }
            Self.deliverInputOnMain(inbox) { [weak self] batch in
                self?.acceptInputBatch(batch)
                _ = self?.checkBudget()
            }
        }
        keyboardLease = WizardInputHandlerLease(keyboard: profile)
        updateProbe { $0.keyboardStatus = .observing }
    }
    func toggleKeyboardRoute() {
        guard !background,evidence.guidedKeys?.active != true, checkBudget() else { return }
        preferFocusedKeyboard.toggle(); refreshKeyboard(); synchronizeInputCoverage(); checkpointIfNeeded(force: true)
    }
    func markExpectedInput(_ kind: WizardInputKind, doublePress: Bool = false) {
        guard !background, checkBudget(), !automaticGuidance || mediaTestActive else { return }
        drainInputInbox(publish:false)
        var guide=evidence.guidedKeys ?? WizardGuidedKeys()
        guard guide.start(kind,at:elapsedNow,mediaTest:mediaTestActive,doublePress:doublePress) else { return }
        evidence.guidedKeys=guide
        publishGuided()
        // Persist the start once; suppress periodic heavy metadata encoding during
        // the brief timed cues. Cancellation/finish/background still save.
        checkpointIfNeeded(force:true)
        guard running,evidence.guidedKeys?.timed == true else { return }
        stopGuidedTimer()
        let timer=Timer(timeInterval:0.1,repeats:true) { [weak self] _ in
            // Main run loop callback: avoid enqueuing one more task per tick.
            MainActor.assumeIsolated { self?.advanceGuided() }
        }
        lastGuidedTick=elapsedNow;guidedTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    func setFocusedInputAvailable(_ value: Bool) {
        guard focusedViewHasFocus != value else { return }
        focusedViewHasFocus = value
        if running { synchronizeInputCoverage(); checkpointIfNeeded(force: evidence.guidedKeys?.timed != true) }
    }
    private func synchronizeInputCoverage() {
        guard running else { return }
        if background { return } // setBackground retains the precise pause reason.
        let hasInputRoute = controllers.values.contains(where: { !$0.leases.isEmpty }) || !mouseBindings.isEmpty || keyboard != nil || focusedViewHasFocus
        evidence.inputTransition(at: elapsedNow, reason: hasInputRoute ? .active : .reconnecting)
    }
    func focusedInput(_ element: String, phase: WizardInputPhase) {
        // Exactly one keyboard route at a time; no double-counting of a key
        // delivered both by GameController and the focused SwiftUI view.
        let entered = elapsedNow
        guard !background, focusedViewHasFocus, checkBudget(), keyboard == nil,
              WizardPublicInputElement.accepts(element, channel: .focusedView) else { return }
        if focusedSourceID == nil {
            let elements = ["key.upArrow", "key.downArrow", "key.leftArrow", "key.rightArrow", "key.returnOrEnter", "key.escape", "key.spacebar",
                            "key.tab", "key.backspace", "key.deleteForward", "key.home", "key.end", "key.pageUp", "key.pageDown"]
            focusedSourceID = evidence.registerInputSource(channel: .focusedView, elements: elements, available: elements.count)
        }
        guard let sourceID = focusedSourceID else { return }
        evidence.observePublicInput(element: element, phase: phase, elapsed: entered, processed: elapsedNow,
                                    channel: .focusedView, sourceID: sourceID, value: phase == .up ? 0 : 1)
        if evidence.guidedKeys != nil { publishGuided() }
        onLiveSignal?(WizardLiveSignal(channel: "焦点键盘", detail: WizardLiveSignal.inputDisplayName(element, phase: phase), elapsedSeconds: entered))
        checkpointIfNeeded()
    }
    private func checkpointIfNeeded(force: Bool = false) {
        if !force && evidence.guidedKeys?.timed == true { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard checkpointThrottle.shouldPublish(evidence, now: now, force: force) else { return }
        flushRadioBatch()
        onCheckpoint(evidence)
    }
    // Only the current engine/session invokes this synchronously after compacting
    // its latest draft. Pending callback receipts remain in the private inbox.
    // Counters and the last processed event prevent an older checkpoint from
    // replacing observations that have already reached this monitor.
    @discardableResult
    func adoptBoundedEvidence(_ bounded: WizardOperationEvidence) -> Bool {
        let oldSources = evidence.inputCapture.map { $0.sources.count + $0.omittedSources }
        let newSources = bounded.inputCapture.map { $0.sources.count + $0.omittedSources }
        guard bounded.consistent,
              bounded.controllerInputs == evidence.controllerInputs, bounded.focusedInputs == evidence.focusedInputs,
              bounded.foregroundCallbacks == evidence.foregroundCallbacks, bounded.backgroundCallbacks == evidence.backgroundCallbacks,
              bounded.foregroundScanStarts == evidence.foregroundScanStarts, bounded.backgroundScanStarts == evidence.backgroundScanStarts,
              bounded.pathUpdates == evidence.pathUpdates, bounded.wifiPathUpdates == evidence.wifiPathUpdates,
              bounded.radioUnavailableEvents == evidence.radioUnavailableEvents, bounded.resumedSegments == evidence.resumedSegments,
              bounded.inputProbe == evidence.inputProbe, bounded.controllerAvailability == evidence.controllerAvailability,
              bounded.limitReached == evidence.limitReached, bounded.simulated == evidence.simulated,
              bounded.pathHealth == evidence.pathHealth, bounded.activityObservation == evidence.activityObservation,
              bounded.guidedKeys == evidence.guidedKeys,
              bounded.mediaCapture?.total == evidence.mediaCapture?.total,
              bounded.mediaCapture?.last == evidence.mediaCapture?.last,
              bounded.mediaCapture?.counts == evidence.mediaCapture?.counts,
              bounded.mediaCapture?.recentEvents == evidence.mediaCapture?.recentEvents,
              bounded.mediaCapture?.lastVolume == evidence.mediaCapture?.lastVolume,
              bounded.mediaCapture?.lastRoutes == evidence.mediaCapture?.lastRoutes,
              bounded.mediaCapture?.volumeDirections == evidence.mediaCapture?.volumeDirections,
              bounded.inputCapture?.totalEvents == evidence.inputCapture?.totalEvents,
              bounded.inputCapture?.lastEvent == evidence.inputCapture?.lastEvent,
              bounded.inputCapture?.queueDroppedEvents == evidence.inputCapture?.queueDroppedEvents,
              oldSources == newSources else { return false }
        evidence = bounded
        return true
    }
    func evidenceForCheckpoint() -> WizardOperationEvidence {
        // Main-actor callers get the current counters, including receipts already
        // accepted on another queue. Draining here must not recursively publish.
        drainInputInbox(publish: false)
        flushRadioBatch()
        return evidence
    }
    deinit {
        inputInbox.pauseAll()
        // Deinitialization may occur outside the actor. Release resources on
        // their owning queue, without checkpointing or capturing self.
        let timer = checkpointTimer, guideTimer = guidedTimer, path = pathMonitor, radio = central, observers = controllerObservers, probe = mediaProbe
        DispatchQueue.main.async {
            probe?.suspend();timer?.invalidate();guideTimer?.invalidate(); path?.cancel()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            radio?.stopScan(); radio?.delegate = nil
            // An unexpected deinit has no proof that a later feature has not
            // installed a handler. Weak closures are inert; do not clear them here.
        }
    }
    func stop(reason: WizardInputPauseReason = .sessionStopped) {
        guard running, !stopping else { return }
        stopping = true
        defer { stopping = false }
        mediaProbe?.suspend();mediaProbe=nil
        inputInbox.pauseAll(); drainInputInbox(publish: false)
        interruptGuided(reason == .storageError ? .storageError : reason == .expired ? .timeLimit : .sessionEnded)
        evidence.inputTransition(at: elapsedNow, reason: reason)
        running = false; requestedMode = nil; scanConfirmation.invalidate()
        central?.stopScan(); central?.delegate = nil; central = nil
        checkpointTimer?.invalidate(); checkpointTimer = nil
        pathMonitor?.cancel(); pathMonitor = nil; releaseController(); releaseKeyboard(); releaseMouse()
        evidence.controllerAvailability = .paused; updateProbe { $0.keyboardStatus = .paused }
        for observer in controllerObservers { NotificationCenter.default.removeObserver(observer) }
        controllerObservers.removeAll()
        checkpointIfNeeded(force: true)
    }
}

// B28: single guided, locally persisted diagnostic workflow. No active network sends.
private func wizardContinuousSeconds() -> Double {
    var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
    return Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1_000_000_000
}
struct WizardLiveSignal: Equatable, Sendable {
    let id = UUID()
    let channel: String
    let detail: String
    let elapsedSeconds: Double

    static func inputDisplayName(_ element: String, phase: WizardInputPhase) -> String {
        let map: [String: String] = [
            "key.upArrow": "方向上", "key.downArrow": "方向下", "key.leftArrow": "方向左", "key.rightArrow": "方向右",
            "dpad.up": "方向上", "dpad.down": "方向下", "dpad.left": "方向左", "dpad.right": "方向右",
            "key.returnOrEnter": "确认/回车", "key.keypadEnter": "确认/回车", "button.a": "确认(A)",
            "key.escape": "返回(Esc)", "button.b": "返回(B)", "key.spacebar": "空格", "key.tab": "Tab",
            "key.backspace": "退格", "key.deleteForward": "删除", "key.home": "Home", "key.end": "End",
            "key.pageUp": "上翻页", "key.pageDown": "下翻页",
            "button.x": "按键X", "button.y": "按键Y", "button.menu": "菜单键", "button.options": "选项键", "button.home": "主页键",
            "button.leftShoulder": "左肩键", "button.rightShoulder": "右肩键",
            "button.leftTrigger": "左扳机", "button.rightTrigger": "右扳机",
            "mouse.left": "鼠标左键", "mouse.right": "鼠标右键", "mouse.middle": "鼠标中键",
            "mouse.scroll.up": "滚轮向上", "mouse.scroll.down": "滚轮向下",
            "mouse.scroll.left": "滚轮向左", "mouse.scroll.right": "滚轮向右", "mouse.move": "鼠标移动"
        ]
        let name: String
        if let mapped = map[element] {
            name = mapped
        } else if element.hasPrefix("mouse.auxiliary."), let idx = Int(element.dropFirst("mouse.auxiliary.".count)) {
            name = "鼠标辅助键#\(idx + 1)"
        } else {
            name = element
        }
        let phaseText = phase == .move ? "移动" : phase == .down ? "按下" : phase == .up ? "松开" : "连发"
        return "\(name) · \(phaseText)"
    }

    static func mediaDisplayName(_ kind: B50MediaKind, seekPhase: String?) -> String {
        let base: String
        switch kind {
        case .play: base = "播放"
        case .pause: base = "暂停"
        case .toggle: base = "播放/暂停"
        case .next: base = "下一曲"
        case .previous: base = "上一曲"
        case .stop: base = "停止"
        case .skipForward: base = "向前跳过"
        case .skipBackward: base = "向后跳过"
        case .seekForward: base = "快进"
        case .seekBackward: base = "快退"
        case .like: base = "喜欢/收藏"
        case .dislike: base = "不喜欢"
        case .bookmark: base = "书签/标记"
        case .changeRepeatMode: base = "切换循环模式"
        case .changeShuffleMode: base = "切换随机模式"
        case .changePlaybackRate: base = "切换播放速率"
        case .changePlaybackPosition: base = "跳转播放进度"
        case .interruption: base = "音频中断(开始)"
        case .interruptionEnded: base = "音频中断(结束)"
        case .secondaryAudioSilenced: base = "次要音频提示(开始)"
        case .secondaryAudioResumed: base = "次要音频提示(结束)"
        case .route: base = "音频路由变化"
        default: base = kind.rawValue
        }
        if let seekPhase { return "\(base) (\(seekPhase))" }
        return base
    }
}

@MainActor
final class OneButtonWizardEngine: ObservableObject {
    typealias Step = WizardStep
    @Published private(set) var step: Step = .readyBefore
    @Published private(set) var draft = WizardDraft(startedUptime: wizardContinuousSeconds())
    @Published private(set) var guidedPreview: WizardGuidedKeys?
    @Published private(set) var mediaTestActive = false
    @Published private(set) var mediaTestEndsAt: Date? = nil
    @Published private(set) var lastLiveSignal: WizardLiveSignal? = nil
    private var pendingBLEStats: WizardBLEBroadcastStats?
    private var lastBLEStatsPublish: Double = 0
    @Published private(set) var liveStatus = ""
    @Published private(set) var activityStatus: WizardLiveDisplayStatus = .idle
    @Published private(set) var saveError = false
    @Published private(set) var recoveryNeedsChoice = false
    @Published private(set) var importing = false
    @Published private(set) var preparingTransfer = false
    @Published private(set) var cancelling = false
    private var viewVisible = false
    private var focusedInputAvailable = false
    struct ImportCompletion: Equatable { let id = UUID(); let success: Bool }
    @Published private(set) var importCompletion: ImportCompletion? = nil
    private var activeTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    private var sdkImportTask: Task<String, Never>?
    private var operationID = UUID()
    private var recoveryBlocked = false
    // Keep a valid pointer as a recovery candidate if its matching archive is corrupt.
    private var recoveryPointer: WizardDraft?
    private var lastSceneWasBackground = false
    private var operationMonitor: WizardOperationMonitor?
    private var operationMonitorID = UUID()
    private let liveActivity = CaptureLiveActivityCoordinator()
    private let testMode = ProcessInfo.processInfo.arguments.contains("--ui-testing")
    private lazy var root: URL = {
        StudioStorage.applicationSupport.appendingPathComponent("WizardDiagnostics", isDirectory: true)
    }()
    private var currentFile: URL { root.appendingPathComponent("current.json") }

    init() { restore() }
    private func readDraft(_ url: URL, expectedID: UUID? = nil) throws -> WizardDraft {
        try WizardDraftStore.read(url, expectedID: expectedID)
    }
    private func archiveFile(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }
    private var originalsRoot: URL { root.appendingPathComponent("Originals", isDirectory: true) }
    private func archivedDrafts() -> [WizardDraft] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return urls.compactMap { file in
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
            return try? readDraft(file, expectedID: id)
        }.sorted { $0.startedWall > $1.startedWall }
    }
    private func restore() {
        recoveryNeedsChoice = false
        recoveryPointer = nil
        do {
            guard UIApplication.shared.isProtectedDataAvailable else { throw CocoaError(.fileReadNoPermission) }
            guard FileManager.default.fileExists(atPath: currentFile.path) else {
                // Even if every history index is corrupt, avoid silently starting
                // over. IO/permission errors are not equivalent to a missing index.
                if recoveryBlocked { throw CocoaError(.fileReadCorruptFile) }
                if FileManager.default.fileExists(atPath: root.path) {
                    let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    if entries.contains(where: { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }) {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                return
            }
            var loaded = try readDraft(currentFile)
            recoveryPointer = loaded
            let archive = archiveFile(loaded.id)
            if FileManager.default.fileExists(atPath: archive.path) { loaded = try readDraft(archive, expectedID: loaded.id) }
            recoveryPointer = nil
            applyRestored(loaded)
        } catch {
            recoveryBlocked = true; saveError = true
            recoveryNeedsChoice = error is DecodingError || (error as? CocoaError)?.code == .fileReadCorruptFile
            liveStatus = recoveryNeedsChoice ? "本机索引损坏或缺失；可保留旧记录并恢复其他轮次。" : "本机记录读取失败；原件保留，请解锁手机或检查存储后重试。"
        }
    }
    private func applyRestored(_ loaded: WizardDraft) {
        guard let savedStep = Step(rawValue: loaded.step) else { return }
        recoveryBlocked = false; recoveryNeedsChoice = false; saveError = false; pendingBLEStats = nil; lastBLEStatsPublish = 0; draft = loaded
        // Interrupted samples are not fabricated. Repeat only that stage.
        if savedStep == .scanningBefore || savedStep == .scanningAfter {
            step = savedStep.resumeStep
            mark(.interrupted); persist()
            if !saveError { liveStatus = "上次采样未完成，已恢复记录，请重做本阶段。" }
        } else { step = savedStep }
        if step != .done { checkClock() }
        if step == .switchToNinebot && draft.timeline.last?.stage == .leftForeground {
            mark(.reopenedAfterBackground); persist()
        }
    }
    // Explicit recovery choice: move the damaged pointer aside, never delete
    // archives or originals; choose a previously validated archive or a new ID.
    func recoverRecord(useLatest: Bool) {
        guard recoveryBlocked, recoveryNeedsChoice, UIApplication.shared.isProtectedDataAvailable,
              !importing, !preparingTransfer, !cancelling else { return }
        var candidates = archivedDrafts()
        if let pointer = recoveryPointer, !candidates.contains(where: { $0.id == pointer.id }) { candidates.append(pointer) }
        let selected = useLatest ? candidates.max(by: { $0.startedWall < $1.startedWall }) : nil
        guard !useLatest || selected != nil else { liveStatus = "没有其他有效记录。可新建一轮，旧文件仍保留。"; return }
        do {
            if let selected, recoveryPointer?.id == selected.id {
                let archive = archiveFile(selected.id)
                if FileManager.default.fileExists(atPath: archive.path) {
                    do {
                        _ = try readDraft(archive, expectedID: selected.id)
                        // It may have become readable after unlock. Reload it instead
                        // of overwriting a now-valid archive with an older pointer.
                        restore(); return
                    } catch {
                        guard error is DecodingError || (error as? CocoaError)?.code == .fileReadCorruptFile else { throw error }
                        try WizardLocalFiles.preserveRecord(archive, root: root)
                    }
                }
            }
            try WizardLocalFiles.preservePointer(currentFile, root: root)
            recoveryPointer = nil
            liveStatus = "旧索引已保存在 Recovery 文件夹，历史和原件未删除。"
            if let selected { applyRestored(selected) }
            else { recoveryBlocked = false; recoveryNeedsChoice = false; saveError = false; pendingBLEStats = nil; lastBLEStatsPublish = 0; draft = WizardDraft(startedUptime: wizardContinuousSeconds()); step = .readyBefore }
            persist()
            if !saveError && step == .switchToNinebot { beginOperationMonitor(resumed: true) }
        } catch { liveStatus = "无法保留损坏索引；未覆盖任何记录，请检查存储后重试。" }
    }
    private static func validDraft(_ saved: WizardDraft, step: Step) -> Bool {
        saved.isValid(step: step)
    }
    private func checkClock() {
        if !WizardClock.isValid(startWall: draft.startedWall, startUptime: draft.startedUptime, nowWall: Date().timeIntervalSince1970, nowUptime: wizardContinuousSeconds()) { draft.clockValid = false }
    }
    private func mark(_ stage: WizardStage) {
        let wall = Date().timeIntervalSince1970, uptime = wizardContinuousSeconds()
        if !WizardClock.isValid(startWall: draft.startedWall, startUptime: draft.startedUptime, nowWall: wall, nowUptime: uptime) { draft.clockValid = false }
        let elapsed = max(0, uptime - draft.startedUptime)
        if let previous = draft.timeline.last, elapsed < previous.elapsedSeconds { draft.clockValid = false }
        if draft.timeline.count >= 128 { if draft.omittedEvents < Int.max { draft.omittedEvents += 1 }; return }
        draft.timeline.append(.init(epochSeconds: wall, elapsedSeconds: elapsed, stage: stage))
    }
    private func flushPendingBLEStats() {
        if let pending = pendingBLEStats {
            draft.bleBroadcastStats = pending
            lastBLEStatsPublish = wizardContinuousSeconds()
        }
    }
    private func persist() {
        guard !recoveryBlocked else { return }
        draft.step = step.rawValue
        do {
            if let operationMonitor { draft.operationEvidence = operationMonitor.evidenceForCheckpoint() }
            flushPendingBLEStats()
            draft = try WizardMetadataBudget.compact(draft)
            if let operationMonitor, let bounded = draft.operationEvidence,
               !operationMonitor.adoptBoundedEvidence(bounded) { throw WizardMetadataBudget.Failure.invalidEvidence }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var folder = root; var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
            // Check the same invariants that a restored or exported record must satisfy.
            let snapshot = draft.checkpointSnapshot(at: wizardContinuousSeconds() - draft.startedUptime)
            try WizardDraftStore.writeCheckpoint(snapshot, root: root)
            saveError = false
        } catch {
            saveError = true; liveStatus = "本机保存失败，请解锁手机或检查空间后重试。"
            operationMonitor?.stop(reason: .storageError)
            if !testMode { liveActivity.endAll() }
        }
    }
    func retrySave() {
        if recoveryBlocked { restore() } else { persist() }
        if !saveError, step == .switchToNinebot, UIApplication.shared.applicationState == .active { beginOperationMonitor(resumed: true) }
    }
    private var gattIsBusy: Bool {
        GATTObservationController.shared.blocksOtherCapture || BluetoothSurveyController.radioInUse
    }
    func gattPhaseChanged() {
        if gattIsBusy {
            if step == .scanningBefore || step == .scanningAfter { cancelActive() }
            if step == .switchToNinebot, operationMonitor != nil { endOperationMonitor(reason: .reconnecting); pauseInputCapture(.reconnecting); persist() }
        } else if viewVisible, step == .switchToNinebot, UIApplication.shared.applicationState == .active {
            beginOperationMonitor(resumed: true)
        }
    }
    private func beginOperationMonitor(resumed: Bool = false) {
        // A previous pause/expiry can leave a stopped instance retained until the next retry.
        if let monitor = operationMonitor, !monitor.isRunning { endOperationMonitor() }
        guard viewVisible, step == .switchToNinebot, operationMonitor == nil, !saveError, !cancelling, !gattIsBusy else { return }
        checkClock()
        activityStatus = .idle
        var seed = draft.operationEvidence ?? WizardOperationEvidence()
        if testMode { seed.simulated = true; draft.operationEvidence = seed; persist(); return }
        if resumed { seed.resumedSegments = WizardInputCounts.increment(seed.resumedSegments) }
        guard WizardOperationBudget.permits(elapsed: wizardContinuousSeconds() - draft.startedUptime, clockValid: draft.clockValid, previousLimit: seed.limitReached) else {
            seed.limitReached = true; draft.operationEvidence = seed; persist(); if !testMode { liveActivity.endAll() }; return
        }
        let id = UUID(), sessionID = draft.id; operationMonitorID = id
        let monitor = WizardOperationMonitor(seed: seed, sessionStart: draft.startedUptime, buttonOnly: draft.buttonOnly == true, automaticGuidance: draft.automaticGuidance == true, activityEligible: { [weak self] in
            self?.liveActivity.permitsPublicObservationEnhancement(sessionID: sessionID) == true
        }, allowed: { [weak self] in
            guard let self else { return .pause }
            let current = self.viewVisible && self.operationMonitorID == id && self.draft.id == sessionID && self.step == .switchToNinebot && !self.gattIsBusy
            guard current else { return .pause }
            self.checkClock()
            return WizardMonitorDecision.decide(sessionCurrent: current, storageReady: !self.saveError,
                elapsed: wizardContinuousSeconds() - self.draft.startedUptime, clockValid: self.draft.clockValid,
                previousLimit: self.draft.operationEvidence?.limitReached == true)
        }, checkpoint: { [weak self] evidence in
            guard let self, self.operationMonitorID == id, self.draft.id == sessionID, evidence.consistent else { return }
            self.draft.operationEvidence = evidence
            if evidence.guidedKeys?.timed != true { self.guidedPreview=evidence.guidedKeys }
            // If the previous checkpoint failed, retain new evidence in memory and
            // leave the retry control visible. Do not mask a stopped monitor's pause.
            if !self.saveError { self.persist() }
            if self.draft.operationEvidence?.guidedKeys?.timed != true { self.guidedPreview=self.draft.operationEvidence?.guidedKeys }
            if self.saveError || evidence.limitReached || self.operationMonitor?.isRunning == false { self.liveActivity.endAll() }
        })
        monitor.onBroadcastBatch = { [weak self] batch in
            guard let self, self.operationMonitorID == id, self.draft.id == sessionID else { return }
            self.mergeBroadcastStats(batch)
        }
        guidedPreview=seed.guidedKeys
        monitor.onGuided = { [weak self] value in
            guard let self,self.operationMonitorID == id,self.draft.id == sessionID else { return }
            self.guidedPreview=value
        }
        monitor.onMediaTestChanged = { [weak self] active, remaining in
            guard let self,self.operationMonitorID == id,self.draft.id == sessionID else { return }
            self.mediaTestActive = active
            self.mediaTestEndsAt = active ? Date().addingTimeInterval(max(0, remaining)) : nil
        }
        monitor.onLiveSignal = { [weak self] signal in
            guard let self,self.operationMonitorID == id,self.draft.id == sessionID else { return }
            self.lastLiveSignal = signal
        }
        operationMonitor = monitor
        liveActivity.onAvailabilityChanged = { [weak self] in
            // Deliver after the coordinator has finished updating ownership.
            Task { @MainActor [weak self] in
                guard let self, self.operationMonitorID == id, self.draft.id == sessionID else { return }
                self.activityStatus = self.liveActivity.status
                self.operationMonitor?.refreshActivityPolicy()
            }
        }
        monitor.start(background: UIApplication.shared.applicationState != .active)
        monitor.setFocusedInputAvailable(focusedInputAvailable)
        if monitor.isRunning, !saveError {
            liveActivity.begin(sessionID: sessionID, elapsed: wizardContinuousSeconds() - draft.startedUptime, allowNew: !resumed)
        }
    }
    private func endOperationMonitor(reason: WizardInputPauseReason = .sessionStopped) {
        liveActivity.onAvailabilityChanged = nil
        operationMonitor?.stop(reason: reason); operationMonitor = nil; operationMonitorID = UUID(); guidedPreview=nil; mediaTestActive = false; mediaTestEndsAt = nil; lastLiveSignal = nil
        if !testMode { liveActivity.endAll() }
        activityStatus = .idle
    }
    func appear() {
        viewVisible = true
        if step == .switchToNinebot, !saveError { beginOperationMonitor(resumed: true) }
        // A failed restore or an unavailable monitor must not leave an old
        // diagnostic display visible after the app is reopened.
        if !testMode && (step != .switchToNinebot || saveError || operationMonitor?.isRunning != true) { liveActivity.endAll() }
    }
    // Explicit exit must wait for cancellation and persist before dismissing.
    func pauseForReturn() -> Bool {
        guard !importing, !preparingTransfer, !cancelling else { return false }
        if activeTask != nil { cancelActive(resume: false); return false }
        endOperationMonitor(reason: .notVisible)
        pauseInputCapture(.notVisible); persist()
        return !saveError
    }
    func leave() {
        viewVisible = false; focusedInputAvailable = false; cancelActive(); endOperationMonitor(reason: .notVisible)
        if step != .done { pauseInputCapture(.notVisible); persist() }
        importTask?.cancel(); sdkImportTask?.cancel()
    }
    func setFocusedInputAvailable(_ value: Bool) {
        focusedInputAvailable = value
        operationMonitor?.setFocusedInputAvailable(value)
    }
    func observeFocusedKey(_ element: String, phase: WizardInputPhase) {
        if step == .switchToNinebot { operationMonitor?.focusedInput(element, phase: phase) }
    }
    private func pauseInputCapture(_ reason: WizardInputPauseReason) {
        draft.recordInputPause(reason, at: wizardContinuousSeconds() - draft.startedUptime, phase: step, simulated: testMode)
    }
    // mediaTestActive is @Published and synchronized via operationMonitor.onMediaTestChanged.
    func toggleMediaTest() { if step == .switchToNinebot, !testMode, !saveError { operationMonitor?.toggleMediaTest() } }
    func startAutomaticMedia() { if guideAvailable && !mediaTestActive && !guideActive { operationMonitor?.toggleMediaTest() } }
    func stopAutomaticMedia() { if guideAvailable && mediaTestActive && !guideActive { operationMonitor?.toggleMediaTest() } }
    func startAutomaticCue() {
        guard draft.automaticGuidance == true, guideAvailable, mediaTestActive, !guideActive else { return }
        let guide = guidedPreview ?? draft.operationEvidence?.guidedKeys ?? WizardGuidedKeys()
        let index = guide.automaticCompleted
        guard index < WizardGuidedKeys.automaticPlan.count, guide.groups.count < WizardGuidedKeys.groupLimit else { return }
        operationMonitor?.renewMediaTest()
        guard mediaTestActive, guideAvailable else { return }
        operationMonitor?.markExpectedInput(WizardGuidedKeys.automaticPlan[index], doublePress: index == 5)
    }
    func renewMediaTest() { if step == .switchToNinebot, !testMode, !saveError { operationMonitor?.renewMediaTest() } }
    func toggleKeyboardRoute() { if step == .switchToNinebot { operationMonitor?.toggleKeyboardRoute() } }
    var guideElapsed: Double { wizardContinuousSeconds() - draft.startedUptime }
    var guideActive: Bool { guidedPreview?.active == true }
    var guideAvailable: Bool { draft.captureBuild == "0.9.80-B108" && step == .switchToNinebot && operationMonitor?.isRunning == true && !saveError && !cancelling }
    func markExpectedInput(_ kind: WizardInputKind) { if guideAvailable { operationMonitor?.markExpectedInput(kind) } }
    func finishGuided(confirmed: Bool) { if step == .switchToNinebot { operationMonitor?.finishGuided(confirmed:confirmed) } }
    func cancelActive(resume: Bool = true) {
        guard let oldTask = activeTask else { return }
        let cancellationID = UUID(); operationID = cancellationID; cancelling = true
        oldTask.cancel(); activeTask = nil
        if step == .scanningBefore { step = .readyBefore }
        else if step == .scanningAfter { step = .switchToNinebot }
        mark(.interrupted); persist()
        if !saveError { liveStatus = "采样已暂停；已有记录保留，返回后重试。" }
        // Cancellation is cooperative; wait for the previous scanner to actually release.
        Task { [weak self] in
            await oldTask.value
            guard let self, self.operationID == cancellationID else { return }
            self.cancelling = false
            if resume, self.viewVisible, self.step == .switchToNinebot, UIApplication.shared.applicationState == .active { self.beginOperationMonitor(resumed: true) }
        }
    }
    private func observe(token: WizardObservationCallbackToken) async -> WizardObservation {
        if testMode { return .init(network: .noIPv4, likelyBroadcastCount: 0, bluetoothAvailable: false, bleWindow: BLEWindowCounter().snapshot(status: .simulated, seconds: 0)) }
        let local = WiFiObservation.currentWiFiIPv4()
        async let network = NetworkIdentityResolver.currentStatus(localIP: local)
        let advScanner = PassiveBLEAdvScanner()
        let batch = await advScanner.scan()
        let provisional = await network
        // A canceled scanner may finish after a new session starts. Only merge
        // its one aggregate when the session/operation still owns it.
        if !Task.isCancelled, token.matches(sessionID: draft.id, operationID: operationID) { mergeBroadcastStats(batch.stats) }
        let sample = batch.window
        let endIP = WiFiObservation.currentWiFiIPv4()
        let ifaceSnapshot = WiFiObservation.currentInterfaceSnapshot()
        return .init(network: WizardNetworkConsistency.status(startIP: local, endIP: endIP, provisional: provisional),
                     likelyBroadcastCount: sample.likelyCandidates, bluetoothAvailable: sample.status == .completed, bleWindow: sample,
                     networkChangedDuringObservation: local != endIP, interfaces: ifaceSnapshot)
    }
    var toolsAvailable: Bool { !saveError && !importing && !preparingTransfer && !cancelling && (step == .readyBefore || step == .done) }
    func sceneChanged(_ phase: ScenePhase) {
        if phase == .inactive && step == .switchToNinebot { operationMonitor?.setBackground(true, reason: .inactive) }
        if phase == .background {
            cancelActive()
            importTask?.cancel()
            sdkImportTask?.cancel()
            if step == .switchToNinebot { operationMonitor?.setBackground(true) }
            if step != .done, operationMonitor?.isRunning != true { pauseInputCapture(.background); persist() }
            if step == .switchToNinebot && !lastSceneWasBackground {
                lastSceneWasBackground = true; mark(.leftForeground); persist()
            }
        } else if phase == .active {
            if lastSceneWasBackground {
                lastSceneWasBackground = false
                if step == .switchToNinebot { mark(.returnedForeground); persist() }
            }
            if step == .switchToNinebot, !saveError {
                if let monitor = operationMonitor, monitor.isRunning {
                    monitor.setBackground(false)
                    if monitor.isRunning, !saveError, !testMode { liveActivity.begin(sessionID: draft.id, elapsed: wizardContinuousSeconds() - draft.startedUptime, allowNew: false) }
                } else { beginOperationMonitor(resumed: true) }
            }
            if !testMode && (step != .switchToNinebot || saveError || operationMonitor?.isRunning != true) { liveActivity.endAll() }
        }
    }
    func updateNotes(button: WizardButtonResult? = nil, stability: WizardStabilityResult? = nil) {
        guard step == .done, !saveError, !importing, !preparingTransfer else { return }
        var notes = draft.userNotes ?? WizardUserNotes()
        if let button { notes.buttons = button }
        if let stability { notes.stability = stability }
        draft.userNotes = notes; persist()
    }
    func startStep1(buttonOnly: Bool = false, automaticGuide: Bool = false) {
        guard step == .readyBefore, !saveError, !importing, !cancelling, !gattIsBusy else { return }
        if draft.timeline.isEmpty { let selectedProfile = draft.vehicleProfile; pendingBLEStats = nil; lastBLEStatsPublish = 0; draft = WizardDraft(startedUptime: wizardContinuousSeconds()); draft.vehicleProfile = selectedProfile }
        if draft.timeline.isEmpty { draft.captureBuild = "0.9.80-B108"; draft.buttonOnly=buttonOnly; draft.automaticGuidance=automaticGuide ? true : nil }
        // If an older interrupted session is resumed, preserve its unknown
        // capture provenance and its original observation policy.
        liveStatus = ""; mark(.baselineStart); step = .scanningBefore; pauseInputCapture(.baseline); persist()
        guard !saveError else { step = .readyBefore; return }
        let id = UUID(); operationID = id
        let token = WizardObservationCallbackToken(sessionID: draft.id, operationID: id)
        activeTask = Task {
            let value = await observe(token: token)
            guard !Task.isCancelled, self.operationID == id, self.step == .scanningBefore else { return }
            self.draft.before = value; self.mark(.baselineDone); self.step = .switchToNinebot; self.activeTask = nil; self.persist(); self.beginOperationMonitor()
        }
    }
    func startStep2(visible: Bool) { finishObservation(outcome:visible ? .visible : .missing) }
    func finishWithoutProjection() { finishObservation(outcome:.notTested) }
    private func finishObservation(outcome: WizardOutcome) {
        guard step == .switchToNinebot, !saveError, !importing, !cancelling, !gattIsBusy else { return }
        endOperationMonitor(reason: .afterObservation)
        pauseInputCapture(.afterObservation)
        guard !saveError else { return }
        liveStatus = ""; draft.outcome = outcome
        mark(outcome == .visible ? .userVisible : outcome == .missing ? .userMissing : .userProjectionSkipped); step = .scanningAfter; persist()
        guard !saveError else { step = .switchToNinebot; return }
        let id = UUID(); operationID = id
        let token = WizardObservationCallbackToken(sessionID: draft.id, operationID: id)
        activeTask = Task {
            let value = await observe(token: token)
            guard !Task.isCancelled, self.operationID == id, self.step == .scanningAfter else { return }
            self.draft.after = value; self.mark(.observationDone)
            self.draft.operationEvidence?.closeInputCapture(at: wizardContinuousSeconds() - self.draft.startedUptime)
            self.step = .done; self.activeTask = nil; self.persist()
        }
    }
    func attachLocal(_ sources: [URL]) {
        guard step == .done, draft.originalsPurged != true, !saveError, !importing, !preparingTransfer else { importCompletion = .init(success: false); return }
        guard WizardImportPolicy.accepts(existing: draft.localLogs.count, selected: sources.count) else {
            importCompletion = .init(success: false); liveStatus = "请选择 1 至剩余可用数量的日志（每轮最多16份）。"; return
        }
        importCompletion = nil; importing = true; liveStatus = "正在本机保存并检查日志…"
        let id = draft.id, store = LocalCaptureStore(root: root.appendingPathComponent("Originals", isDirectory: true))
        let window = WizardLogWindowSpec(timeline: draft.timeline, clockValid: draft.clockValid, omitted: draft.omittedEvents, simulated: draft.operationEvidence?.simulated == true, timezoneOffset: TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: draft.startedWall)), marks: draft.operationEvidence?.inputProbe?.marks ?? [], inputCapture: draft.operationEvidence?.inputCapture)
        importTask = Task { [weak self] in
            guard let self else { return }
            var saved = 0, failed = 0, spaceFailure = false
            for source in sources {
                if Task.isCancelled || self.draft.id != id || self.saveError { break }
                let worker = Task.detached(priority: .utility) {
                    Self.retainAndInspect(source, store: store, id: id, window: window)
                }
                let (result, check) = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: { worker.cancel() }
                guard self.draft.id == id else { break }
                switch result {
                case .success(let receipt):
                    var checks = self.draft.logChecks ?? []
                    while checks.count < self.draft.localLogs.count { checks.append(.init(structure: .notInspected, records: nil)) }
                    self.draft.localLogs.append(receipt); checks.append(check); self.draft.logChecks = checks
                    self.mark(.logRetained); self.persist()
                    if self.saveError { break }
                    saved += 1
                case .failure(let error):
                    failed += 1
                    if let failure = error as? LocalCaptureStore.Failure, case .insufficientSpace = failure { spaceFailure = true }
                    if spaceFailure { break }
                }
            }
            let cancelled = Task.isCancelled
            self.importTask = nil; self.importing = false
            let allSaved = !cancelled && WizardImportPolicy.allSaved(selected: sources.count, saved: saved, failed: failed, saveError: self.saveError)
            self.importCompletion = .init(success: allSaved)
            if !self.saveError {
                if cancelled { self.liveStatus = "导入已取消；已完成的 \(saved) 份日志仍保留，可稍后补充。"; return }
                if spaceFailure { self.liveStatus = "手机空间不足，已保存 \(saved) 份；请在本机记录中清理不需要的历史原件。"; return }
                self.liveStatus = allSaved ? "已保留 \(saved) 份日志。\(self.draft.logReadiness.description)" : "已保存 \(saved) 份，未保存 \(sources.count - saved) 份。可补充日志或手动导出已有观察。"
            }
        }
    }
    nonisolated private static func retainAndInspect(_ source: URL, store: LocalCaptureStore, id: UUID, window: WizardLogWindowSpec?) -> (Result<RawCaptureReceipt, Error>, WizardLogCheck) {
        if Task.isCancelled { return (.failure(CancellationError()), .init(structure: .notInspected, records: nil)) }
        let scoped = source.startAccessingSecurityScopedResource(); defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var outcome: Result<RawCaptureReceipt, Error> = .failure(LocalCaptureStore.Failure.invalidSource)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in outcome = Result { try store.retain(url, for: id) } }
        if let coordinationError { outcome = .failure(coordinationError) }
        var check = WizardLogCheck(structure: .notInspected, records: nil)
        if case .success(let receipt) = outcome {
            check.fileBytes = receipt.bytes
            let retained = store.directory(id).appendingPathComponent(receipt.filename)
            if receipt.filename.hasSuffix(".pklg") && !Task.isCancelled {
                if let parsed = try? PKLGMetadataReader.parse(url: retained, window: window) {
                    check = .init(structure: .classify(status: parsed.integrityStatus, records: parsed.totalRecords), records: parsed.totalRecords,
                                  fileBytes: receipt.bytes, bytesInspected: parsed.bytesInspected, classicHID: parsed.classicHID, sessionChecks: parsed.sessionChecks, protocolEvidence: parsed.protocolEvidence)
                } else if !Task.isCancelled { check = .init(structure: .readFailed, records: nil, fileBytes: receipt.bytes) }
            } else if !Task.isCancelled {
                do {
                    check = try WizardArchiveInspector.inspect(retained, receiptBytes: receipt.bytes)
                    if check.structure == .archiveChecked, [.tar, .tarGzip, .zip].contains(check.archiveFormat) {
                        // Missing/unreadable inner metadata is not zero input evidence.
                        check.archiveHID = try? WizardArchiveHIDInspector.inspect(retained, window: window)
                    }
                }
                catch is CancellationError { /* preserve completed original and report uninspected */ }
                catch { check = .init(structure: .readFailed, records: nil, fileBytes: receipt.bytes) }
            }
        }
        if !check.isConsistent { check = .init(structure: .readFailed, records: nil, fileBytes: check.fileBytes) }
        return (outcome, check)
    }
    func reset() {
        guard step == .done, !saveError, !importing, !preparingTransfer, !cancelling else { return }
        let selectedProfile = draft.vehicleProfile; cancelActive(); endOperationMonitor(); pendingBLEStats = nil; lastBLEStatsPublish = 0; lastSceneWasBackground = false; draft = WizardDraft(startedUptime: wizardContinuousSeconds()); draft.vehicleProfile = selectedProfile; step = .readyBefore; liveStatus = ""; importCompletion = nil; persist()
    }
    struct SavedReport: Identifiable {
        let id: UUID; let date: String; let startedWall: Double; let json: String
        let originalCount: Int; let retainedBytes: Int64; let checks: [WizardLogCheck]
        let originalsPurged: Bool
        var canTransfer: Bool { originalCount > 0 && !originalsPurged }
    }
    func savedReports() -> [SavedReport] {
        archivedDrafts().compactMap { saved in
            guard saved.step == Step.done.rawValue, let json = encodeReport(saved) else { return nil }
            let purged = saved.originalsPurged == true
            return .init(id: saved.id, date: Date(timeIntervalSince1970: saved.startedWall).formatted(date: .abbreviated, time: .shortened), startedWall: saved.startedWall,
                         json: json, originalCount: saved.localLogs.count,
                         retainedBytes: purged ? 0 : saved.localLogs.reduce(0) { $0 + $1.bytes },
                         checks: saved.logChecks ?? [], originalsPurged: purged)
        }
    }
    func storageInventory() async -> WizardLocalFiles.Inventory? {
        let directory = originalsRoot
        let worker = Task.detached(priority: .utility) { try? WizardLocalFiles.inventory(directory) }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
    func cleanStaleCopies() async -> String {
        guard toolsAvailable else { return "当前记录正在处理，请稍后重试。" }
        let directory = originalsRoot, activeID = draft.id
        preparingTransfer = true; defer { preparingTransfer = false }
        let worker = Task.detached(priority: .utility) { try WizardLocalFiles.cleanStalePartials(directory, excluding: activeID) }
        do {
            let count = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            return "已清理 \(count) 份历史未完成副本；完整原件未删除。"
        } catch { return "清理未完整结束；已完成的清理不回滚，请重新查看存储。" }
    }
    func cleanHistoricalOriginals(_ id: UUID) async -> String {
        guard toolsAvailable, id != draft.id, var saved = try? readDraft(archiveFile(id), expectedID: id), saved.step == Step.done.rawValue, saved.originalsPurged != true,
              !saved.localLogs.isEmpty else { return "只能清理非当前、已完成且有效的历史记录。" }
        let directory = originalsRoot, activeID = draft.id, names = saved.localLogs.map(\.filename)
        preparingTransfer = true; defer { preparingTransfer = false }
        let worker = Task.detached(priority: .utility) { try WizardLocalFiles.cleanHistoricalOriginals(directory, id: id, activeID: activeID, names: names) }
        do {
            let count = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            // Keep all prior checks and receipt metadata; only the local originals are removed.
            saved.originalsPurged = true
            try JSONEncoder().encode(saved).write(to: archiveFile(id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return "已清理该轮 \(count) 份本机原件；诊断报告保留。"
        } catch { return "历史清理未完整结束；已删除文件无法自动恢复，诊断报告仍保留。" }
    }
    func retainedFilesForLocalTransfer(historyID: UUID? = nil) async -> [URL]? {
        guard !saveError, !importing, !preparingTransfer, !cancelling else { return nil }
        let saved: WizardDraft
        if let historyID {
            guard toolsAvailable, let value = try? readDraft(archiveFile(historyID), expectedID: historyID) else { return nil }
            saved = value
        } else { guard step == .done else { return nil }; saved = draft }
        guard saved.step == Step.done.rawValue, saved.originalsPurged != true, !saved.localLogs.isEmpty,
              let report = encodeReport(saved) else { return nil }
        let id = saved.id, receipts = saved.localLogs, currentID = draft.id
        let store = LocalCaptureStore(root: originalsRoot)
        preparingTransfer = true
        defer { preparingTransfer = false }
        // Verify retained originals on a utility task; no whole-file allocation or UI blocking.
        let worker = Task.detached(priority: .utility) { () -> [URL]? in
            do { return try receipts.map { try store.verifiedOriginal($0, for: id) } }
            catch { return nil }
        }
        let urls = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, draft.id == currentID, !saveError, let urls else { return nil }
        if let historyID {
            guard let latest = try? readDraft(archiveFile(historyID), expectedID: historyID), latest.originalsPurged != true, latest.localLogs == receipts else { return nil }
        } else { guard draft.localLogs == receipts else { return nil } }
        do {
            let (summary, manifest) = try store.writeTransferEvidence(report: report, receipts: receipts, for: id)
            return [summary, manifest] + urls
        } catch { return nil }
    }
    private func encodeReport(_ saved: WizardDraft) -> String? {
        guard Self.validDraft(saved, step: .done) else { return nil }
        return (try? WizardMetadataBudget.compact(saved))?.reportJSON()
    }
    func updateVehicleProfile(_ profile: WizardVehicleProfile) {
        var sanitized = profile
        sanitized.modelNote = String(profile.modelNote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        sanitized.firmwareNote = String(profile.firmwareNote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        draft.vehicleProfile = sanitized
        if step != .readyBefore { persist() }
    }

    private func mergeBroadcastStats(_ batch: WizardBLEBroadcastStats) {
        guard batch.totalCallbacks > 0 else { return }
        var stats = pendingBLEStats ?? draft.bleBroadcastStats ?? WizardBLEBroadcastStats()
        guard stats.merge(batch) else { liveStatus = "广播统计达到上限或记录不一致；不能宣称完整覆盖。";return }
        pendingBLEStats = stats
        let now = wizardContinuousSeconds()
        if draft.bleBroadcastStats == nil || now - lastBLEStatsPublish >= 0.5 {
            draft.bleBroadcastStats = stats
            lastBLEStatsPublish = now
        }
    }

    /// Retain the selected query data and verify its hash off the UI thread.
    /// File contents do not authenticate the provider or the vehicle.
    var sdkImportCapacity: Int { WizardSDKImportPolicy.capacity(evidence: draft.sdkEvidence ?? [], originals: draft.localLogs.count) }
    func importSDKEvidence(from urls: [URL]) async -> String {
        guard step == .done, draft.originalsPurged != true, !saveError, !importing, !preparingTransfer, !cancelling else { return "当前状态不可导入查询数据。" }
        let remaining = sdkImportCapacity
        guard !urls.isEmpty, urls.count <= remaining else { return "本轮还可导入 \(max(0, remaining)) 份查询文件；请选择相应数量（每份不超过 1 MiB）。" }
        importing = true
        defer { importing = false; sdkImportTask = nil }
        let job = Task { await self.performSDKImport(urls) }
        sdkImportTask = job
        return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
    }
    private func performSDKImport(_ urls: [URL]) async -> String {
        let id = draft.id, store = LocalCaptureStore(root: originalsRoot)
        var imported = 0, duplicates = 0, rejected = 0, spaceFailure = false
        for source in urls {
            if Task.isCancelled || saveError || draft.id != id { break }
            let current = draft.sdkEvidence ?? []
            let hashes = Set(current.filter { $0.originalReceipt != nil }.map(\.sha256))
            let allowed: Set<String>? = current.count >= 8 ? Set(current.filter { $0.originalReceipt == nil }.map(\.sha256)) : nil
            let worker = Task.detached(priority: .utility) {
                try Self.retainSDK(source, store: store, id: id, excludingHashes: hashes, allowedHashes: allowed)
            }
            do {
                var parsed = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard draft.id == id, let receipt = parsed.originalReceipt else { break }
                var checks = draft.logChecks ?? []
                while checks.count < draft.localLogs.count { checks.append(.init(structure: .notInspected, records: nil)) }
                draft.localLogs.append(receipt)
                checks.append(.init(structure: .notInspected, records: nil, fileBytes: receipt.bytes))
                draft.logChecks = checks
                if let index = WizardSDKImportPolicy.replacementIndex(for: parsed.sha256, in: draft.sdkEvidence ?? []) {
                    parsed.id = draft.sdkEvidence![index].id
                    draft.sdkEvidence![index] = parsed
                } else {
                    if draft.sdkEvidence == nil { draft.sdkEvidence = [] }
                    draft.sdkEvidence?.append(parsed)
                }
                mark(.logRetained); persist()
                if saveError { break }
                imported += 1
            } catch is CancellationError { break }
            catch LocalCaptureStore.Failure.duplicateEvidence { duplicates += 1 }
            catch LocalCaptureStore.Failure.insufficientSpace { spaceFailure = true; break }
            catch { rejected += 1 }
        }
        if saveError { return "查询文件副本已保留，但诊断记录保存失败；请恢复本机保存后再导出。" }
        let counts = "已导入 \(imported) 份，重复 \(duplicates) 份，未导入 \(rejected) 份。"
        if Task.isCancelled { return "导入已取消；已完成的文件仍保留。" + counts }
        if spaceFailure { return "手机可用空间不足，导入已停止。" + counts }
        if imported > 0 { return counts + "成功导入的原件已关联 SHA-256 并可随报告导出；来源未经认证，速度和里程不自动换算单位。" }
        return counts + "未新增原件。请使用含有效车辆查询字段的 JSON；已有 8 条摘要时，仅可补导旧摘要对应的同一原件。"
    }
    nonisolated private static func retainSDK(_ source: URL, store: LocalCaptureStore, id: UUID, excludingHashes: Set<String>, allowedHashes: Set<String>?) throws -> WizardSDKEvidence {
        try Task.checkCancellation()
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        var result: Result<WizardSDKEvidence, Error> = .failure(LocalCaptureStore.Failure.invalidSource)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            result = Result { try store.retainSDKEvidence(url, for: id, excludingHashes: excludingHashes, allowedHashes: allowedHashes) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    func reportJSON() -> String? {
        guard step == .done, !saveError, !importing, Self.validDraft(draft, step: .done) else { return nil }
        return encodeReport(draft)
    }
}

// Foreground, explicitly authorized ride sampling. No vehicle commands and no
// coordinates. Actual timing, errors, and missing coverage are exported as-is.
// CLLocationManager is constructed on MainActor; Apple delivers callbacks on its creation run loop.
// Keep synchronous delivery and use a scoped compatibility conformance for older SDK annotations.
@MainActor final class B82RideProbe: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var active = false
    @Published private(set) var locationCount = 0
    @Published private(set) var motionCount = 0
    private(set) var snapshot: B82RideEvidence?
    // Sendable actor-owned resource container. The normal stop path remains
    // synchronous; the fallback deinit cleanup runs on the original run loop.
    // This avoids requiring Swift 6.2 isolated deinit on iOS 17.
    @MainActor private final class RideResources {
        var locationManager: CLLocationManager?
        let motionManager = CMMotionManager()
        var timeout: Timer?
        func release() {
            timeout?.invalidate(); timeout = nil
            locationManager?.stopUpdatingLocation(); locationManager?.delegate = nil; locationManager = nil
            motionManager.stopDeviceMotionUpdates()
        }
    }
    private let resources = RideResources()
    private var locationManager: CLLocationManager? {
        get { resources.locationManager }
        set { resources.locationManager = newValue }
    }
    private var motionManager: CMMotionManager { resources.motionManager }
    private var timeout: Timer? {
        get { resources.timeout }
        set { resources.timeout = newValue }
    }
    private var token = UUID()
    func start(sessionID: UUID) {
        guard !active else { return }
        token = UUID(); let ticket = token
        snapshot = B82RideEvidence(id: sessionID, createdEpoch: Date().timeIntervalSince1970, startUptime: ProcessInfo.processInfo.systemUptime)
        locationCount = 0; motionCount = 0; active = true
        let manager = CLLocationManager(); locationManager = manager
        manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone; manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        configureLocation(manager)
        snapshot?.motionAvailable = motionManager.isDeviceMotionAvailable
        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 50.0
            motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] sample, error in
                // The requested queue is the main operation queue.
                MainActor.assumeIsolated {
                    guard let self, self.active, self.token == ticket else { return }
                    guard let sample, error == nil else { self.snapshot?.motionErrorCount += 1; return }
                    let a = sample.userAcceleration, g = sample.gravity, r = sample.rotationRate, q = sample.attitude.quaternion
                    self.snapshot?.add(.init(sampleUptime: sample.timestamp, receivedUptime: ProcessInfo.processInfo.systemUptime,
                        receivedEpoch: Date().timeIntervalSince1970, accelerationG: [a.x,a.y,a.z], gravityG: [g.x,g.y,g.z],
                        rotationRadPerSecond: [r.x,r.y,r.z], attitudeQuaternion: [q.x,q.y,q.z,q.w]))
                    let count = self.snapshot?.motion.count ?? 0
                    if count % 25 == 0 && count != self.motionCount { self.motionCount = count }
                }
            }
        }
        let timer = Timer(timeInterval: 120, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.token == ticket { self.stop(reason: "timeLimit") } }
        }
        timeout = timer; RunLoop.main.add(timer, forMode: .common)
    }
    private func configureLocation(_ manager: CLLocationManager) {
        guard active, manager === locationManager else { return }
        switch manager.authorizationStatus {
        case .notDetermined: snapshot?.locationAuthorization = "notDetermined"; manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            snapshot?.locationAuthorization = manager.accuracyAuthorization == .fullAccuracy ? "precise" : "reduced"
            manager.startUpdatingLocation()
        case .denied, .restricted: snapshot?.locationAuthorization = "deniedOrRestricted"; manager.stopUpdatingLocation()
        @unknown default: snapshot?.locationAuthorization = "unknown"; manager.stopUpdatingLocation()
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { configureLocation(manager) }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard active, manager === locationManager else { return }
        let epoch = Date().timeIntervalSince1970, uptime = ProcessInfo.processInfo.systemUptime
        for sample in locations {
            snapshot?.add(.init(sampleEpoch: sample.timestamp.timeIntervalSince1970, receivedEpoch: epoch, receivedUptime: uptime,
                speedMPS: sample.speed, speedAccuracyMPS: sample.speedAccuracy, horizontalAccuracyM: sample.horizontalAccuracy,
                courseDegrees: sample.course, courseAccuracyDegrees: sample.courseAccuracy))
        }
        locationCount = snapshot?.locations.count ?? 0
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if active, manager === locationManager { snapshot?.locationErrorCount += 1 }
    }
    func stop(reason: String) {
        guard active else { return }
        token = UUID(); timeout?.invalidate(); timeout = nil
        locationManager?.stopUpdatingLocation(); locationManager?.delegate = nil; locationManager = nil
        motionManager.stopDeviceMotionUpdates()
        snapshot?.status = "closed"; snapshot?.stopReason = reason; snapshot?.endEpoch = Date().timeIntervalSince1970
        snapshot?.endUptime = ProcessInfo.processInfo.systemUptime
        locationCount = snapshot?.locations.count ?? 0; motionCount = snapshot?.motion.count ?? 0; active = false
    }
    deinit {
        // Capture only the actor-owned resources, never self. View exit and
        // background transitions already call stop() synchronously.
        Task { @MainActor [resources] in resources.release() }
    }
}
