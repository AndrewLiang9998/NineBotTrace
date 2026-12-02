import Foundation
import SwiftUI
import CoreBluetooth
import Combine
import UIKit
#if canImport(Darwin)
import Darwin
#endif

// Independent foreground-only owner. Uses existing Play V2 framing/crypto and
// write-ahead Keychain records, NOT its navigation wake or arbitrary writes.
@MainActor final class SpeedVehicleConnection: NSObject, ObservableObject {
    static let shared = SpeedVehicleConnection()
    static var radioInUse: Bool { shared.claimed || shared.saving || shared.clearingCredentials }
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
    struct CredentialTarget: Identifiable {
        let id: UUID
        let name: String
    }
    private enum CredentialCleanup {
        case vehicle(CredentialTarget)
        case all
    }
    private struct Remembered: Codable {
        let id: UUID
        let name: String
        let serial: Data
        let model: UInt16?
        let version: UInt8?
        // Optional for decoding B90 and earlier. Keep the original credential
        // account when the system assigns a different UUID to the same SN.
        var credentialID: UUID? = nil
        var reuseVerified: Bool? = nil
        var conservativeTransport: Bool? = nil
        var transportPolicyVersion: Int? = nil
        var acknowledgedTransport: Bool? = nil
        var lastAuthenticatedEpoch: Double? = nil
        var profileID: String? = nil
        var account: UUID { credentialID ?? id }
    }
    private enum Handshake { case none, discover, subscribe, pre, pair, auth, verified }
    @Published private(set) var profileConfirmationNeeded = false
    private var confirmedProfilePeer: UUID?
    private var pendingProfilePeer: CBPeripheral?
    private var profile = SpeedVehicleProfile.mmax2
    @Published private(set) var credentialValidated = false
    @Published private(set) var sessionAuthenticated = false
    private var totalLinkRecoveries = 0
    private var telemetryRecoveries = 0
    private var committedReportID: UUID?
    private var handedOffRawID: UUID?
    var originalNeedsSaving:Bool {
        guard needsExportRetry, let id=finishedReport?.id else { return false }
        return id != committedReportID && id != handedOffRawID
    }
    private static let exportQueueKey = "trace.speed.pendingExport.v1"
    private static let rawSealKey = "trace.speed.pendingRawSeals.v1"
    private static var rawSeals:[String:String] { UserDefaults.standard.dictionary(forKey:rawSealKey) as? [String:String] ?? [:] }
    static func rawSeal(for id:UUID) -> String? { rawSeals[id.uuidString] }
    static var pendingExportIDs: [UUID] {
        let ids = UserDefaults.standard.stringArray(forKey:exportQueueKey) ?? []
        return Set(ids + Array(rawSeals.keys)).compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }
    }
    private func pendingExport(_ id:UUID, enqueued:Bool) {
        var ids = Self.pendingExportIDs.filter { $0 != id }
        if enqueued { ids.append(id) }
        else {
            var seals = Self.rawSeals; seals.removeValue(forKey:id.uuidString)
            UserDefaults.standard.set(seals,forKey:Self.rawSealKey)
        }
        UserDefaults.standard.set(ids.map(\.uuidString),forKey:Self.exportQueueKey)
    }
    private var service: CBUUID { CBUUID(string:profile.service) }
    private var txUUID: CBUUID { CBUUID(string:profile.write) }
    private var rxUUID: CBUUID { CBUUID(string:profile.notify) }
    private var authenticationAttempts = VehicleAuthenticationAttempts()
    private var supportedAcknowledgements: [Bool] = [false,true]
    private var responseAssociation = SpeedResponseAssociation()
    private var activeWindow: SpeedCaptureWindow?
    private var healthTicker: Timer?
    private var readinessJob: Task<Void,Never>?
    private var setupJob: Task<Void,Never>?
    private var stopAfterSetup: (reason:String,message:String,failed:Bool,completed:Bool)?
    private var previousProcessSample: (uptime:Double,cpu:Double)?
    private var restoredLinks: Int?
    private var radioWait = false
    private var identityWait = false
    private var protectedDataAvailable = false
    func protectedDataBecameAvailable() {
        guard identityWait else { return }
        protectedDataAvailable = true
        retryAutomaticRadioIfReady()
    }
    private static let usedSpeedBLE = "trace.speed.restoreCentral.v1"
    func activateRestorationIfNeeded() {
        guard central == nil, UserDefaults.standard.bool(forKey:Self.usedSpeedBLE) else { return }
        central = transport.makeCentral(owner:self)
    }
    func restoredSpeedCentral(_ manager:CBCentralManager, released:Int) {
        guard manager === central else { return }
        if claimed { marker("systemStateRestored","releasedOldTransports=\(released);newAuthenticationRequired") }
        else { restoredLinks = released }
    }
    private func activateSpeedCentral() {
        UserDefaults.standard.set(true,forKey:Self.usedSpeedBLE)
        if let central { transportStateChanged(central,state:transport.managerState(central) ?? .unknown) }
        else { central = transport.makeCentral(owner:self) }
        if let restoredLinks {
            marker("systemStateRestored","releasedOldTransports=\(restoredLinks);newAuthenticationRequired")
            self.restoredLinks = nil
        }
    }
    private func processHealth(at now:Double) -> String {
        #if canImport(Darwin)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return "processMetricsUnavailable" }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        let cpu = user + system
        let old = previousProcessSample; previousProcessSample = (now,cpu)
        var detail = "peakResidentBytes=\(usage.ru_maxrss);processCPUSeconds=\(cpu)"
        if let old, now > old.uptime { detail += ";processCPUPercent=\(100*(cpu-old.cpu)/(now-old.uptime))" }
        return detail
        #else
        return "processMetricsUnavailable"
        #endif
    }
    @Published private(set) var diagnosticWithoutRaw = false
    @Published private(set) var captureReady = false
    @Published private(set) var telemetryReady = false
    @Published private(set) var recoveredSessionCount = 0
    @Published private(set) var deferredRecoveryCount = 0
    private let store = NinebotVehicleKeyStore()
    private let sensors = SpeedSensorCollector()
    private let rememberedKey = "trace.speed.verifiedVehicle.v1"
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = "停车通电，准备自动连接车辆。"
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
    @Published private(set) var selectedRideDuration = Int(SpeedRunPolicy.rideSeconds)
    @Published private(set) var rideSecondsLeft = Int(SpeedRunPolicy.rideSeconds)
    private var plannedRideSeconds: Double { Double(selectedRideDuration) }
    func selectRideDuration(_ seconds: Int) {
        guard phase == .rideReady, !rideHasStarted, SpeedRunPolicy.rideDurations.contains(seconds) else { return }
        selectedRideDuration = seconds
    }
    @Published private(set) var linkStep = 0 // actual completed connection milestones, 0...5
    @Published private(set) var liveFeedback = SpeedLiveFeedback()
    @Published private(set) var streamMetrics = SpeedStreamMetrics()
    @Published private(set) var rawAccelerometer = SpeedLiveSignal()
    @Published private(set) var rawGyroscope = SpeedLiveSignal()
    @Published private(set) var barometer = SpeedLiveSignal()
    @Published private(set) var motionGuidance = ""
    @Published private(set) var auxiliaryValues: [UInt8: Double] = [:]
    @Published private(set) var clearingCredentials = false
    @Published private(set) var credentialsCleared = false
    @Published private(set) var credentialCleanupMessage = ""
    private var callbackIndex = 0
    private var credentialCleanup: CredentialCleanup?
    private var failedCleanupTarget: CredentialTarget?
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
        let power = livePower.snapshot(now: now, freshFor: 4, active: radioReady && collecting, unavailable: phoneOnlyRide || powerDisabled || profile.powerRegister == nil)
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
    private var subscriptionRefreshPending = false
    private var rx: CBCharacteristic?
    private var selected: Candidate?
    private var ownerEnteredIdentity: (peerID: UUID, bytes: Data)?
    private var scanEvidence: [UUID: DiscoveryEvidence] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var target: Remembered?
    // Identity was checked by PRE, but this is NOT a saved authorization.
    private var lastValidatedTarget: Remembered?
    private var retryTarget: Remembered?
    // Exact B151 owner-intent state machine (see SpeedVehicleProtocol.swift).
    // Survives only a bounded fresh-link retry within this explicit action.
    private var pairingRecovery = NinebotWakePairingRecovery()
    private var resumeDraftPrompt = false
    private var pendingDraftAvailable = false
    private var pairingWait: SpeedPairingWaitPolicy?
    @Published private(set) var pairingAttemptCount = 0
    @Published private(set) var pairingSecondsLeft = 0
    @Published private(set) var connectionFailureHint = ""
    var preRideFailure: Bool { !connectionFailureHint.isEmpty }
    private var failureStep = 1

    private var handshake: Handshake = .none
    private let transport = SpeedBLETransport()
    private var streamRecorder: SpeedStreamRecorder?
    private var polling = SpeedPollingCoordinator()
    private var recordedPollingResults = 0
    private var authParameter: Data?
    private var serial: Data?
    private var candidatesKeys: [Data] = []
    // Full inventory at PRE, not only the remaining subset; required to distinguish
    // an earlier inconclusive credential from a later explicit rejection.
    private var authCandidatesAtPre: [Data] = []
    private var currentKey: Data?
    private var epoch = UUID()
    private var deadline: DispatchWorkItem?
    private var deadlineGeneration = UUID()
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
    private var authSubmitted = false
    private var previouslyConfirmedKey: Data?
    private var renewalOffered = false
    private var uncertainPairRecoveryUsed = false
    private var recoveringUncertainPair = false
    private var retrySameCandidateWrite = false
    private var handshakeRetry: SpeedHandshakeRetryPolicy?
    private var preAttempts = 0
    private var resumePreparation: Bool?
    private var resumeRecoveredConnection: (connectionOnly: Bool, useSaved: Bool, forceRepair: Bool)?
    private var pairedThisRun = false
    private var reuseProofInProgress = false
    private var linkRecoveries = 0
    private var returnToRideReady = false
    @Published private(set) var durableAuthorizationVerified = false
    // Remembered identities can include pending authorizations; not proof of authorization.
    static var hasRememberedVehicle: Bool { shared.saved != nil }
    enum SavedIdentityStatus { case available, missing, unavailable, corrupt }
    static var savedIdentityStatus: SavedIdentityStatus {
        do { return try shared.loadRemembered() == nil ? .missing : .available }
        catch is DecodingError { return .corrupt }
        catch NinebotVehicleKeyStore.Failure.invalidRecord { return .corrupt }
        catch { return .unavailable }
    }
    // Remembering an identity (including an interrupted SET draft) is not an
    // AUTH success. Only confirmed credentials may launch the automatic home
    // journey. Manual entry still supports pending recovery, without deletion.
    // Reconstruct recovery from the persisted Keychain inventory, not a link phase.
    private func pendingAuthorizationTarget() -> Remembered? {
        guard let record = lastValidatedTarget ?? (claimed ? target : saved),
              let inventory = try? store.load(for: record.account), inventory.pendingKey?.count == 32 else { return nil }
        return record
    }
    static var hasPendingAuthorization: Bool {
        guard let record = shared.saved, let inventory = try? shared.store.load(for: record.account) else { return false }
        return inventory.pendingKey?.count == 32
    }
    private func restoreDraftRecoveryOffer() {
        guard !rideHasStarted, !recoveryAfterRateFailure, !reuseProofInProgress,
              let record = pendingAuthorizationTarget() else { return }
        lastValidatedTarget = record
        pendingDraftAvailable = true; retryNeedsPair = true
        recommendOwnerAuthorization = recommendOwnerAuthorization || pairedThisRun || recoveringUncertainPair || resumeDraftPrompt || unacknowledgedDraftOnly
        marker("setupRecoveryAvailable", "persistedDraft;ownerDecisionRequired")
    }
    private func automaticEntryEligibility() throws -> Bool {
        guard let remembered = try loadRemembered() else { return false }
        return try store.load(for: remembered.account).confirmedKey != nil
    }
    static var automaticEntryStatus: SavedIdentityStatus {
        do { return try shared.automaticEntryEligibility() ? .available : .missing }
        catch is DecodingError { return .corrupt }
        catch NinebotVehicleKeyStore.Failure.invalidRecord { return .corrupt }
        catch { return .unavailable }
    }
    // An auto-resume belongs to the interrupted run, not merely whichever
    // vehicle happens to be in the global remembered index.
    var canResumeRememberedConnection: Bool {
        guard let target, let remembered = saved,
              target.account == remembered.account, target.serial == remembered.serial,
              !pairingRecovery.ownerRequestedSetup, !recommendOwnerAuthorization,
              let inventory = try? store.load(for: remembered.account), inventory.confirmedKey != nil else { return false }
        return true
    }
    var hasVerifiedSavedAuthorization: Bool { saved?.reuseVerified == true }
    private var credentialAccount: UUID? {
        guard let selected else { return nil }
        if let target, selected.id == target.id || selected.serialHint == target.serial { return target.account }
        return selected.id
    }
    private var forcePairPrompt = false
    private var retryNeedsPair = false
    private var unacknowledgedDraftOnly = false
    // A recommendation, not an authorization or a verdict on key validity.
    @Published private(set) var recommendOwnerAuthorization = false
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
    @Published private(set) var quarantinedRecoveryCount = 0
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
    private func loadRemembered() throws -> Remembered? {
        if let bytes = try store.loadRememberedIdentity() {
            return try JSONDecoder().decode(Remembered.self, from: bytes)
        }
        guard let legacy = UserDefaults.standard.data(forKey: rememberedKey) else { return nil }
        let record = try JSONDecoder().decode(Remembered.self, from: legacy)
        try store.saveRememberedIdentity(legacy)
        UserDefaults.standard.removeObject(forKey: rememberedKey)
        return record
    }
    private var saved: Remembered? { try? loadRemembered() }
    private func persistRemembered(_ record: Remembered) throws {
        try store.saveRememberedIdentity(JSONEncoder().encode(record))
        UserDefaults.standard.removeObject(forKey: rememberedKey)
    }
    private var nameBytes: Data { Data((target?.name ?? selected?.name ?? "").utf8.suffix(16)) }
    private var collecting: Bool { phase == .benchmarking || phase == .riding }
    var credentialTarget: CredentialTarget? {
        if let failedCleanupTarget { return failedCleanupTarget }
        if let selected, let account = credentialAccount { return .init(id: account, name: selected.name) }
        if let target { return .init(id: target.account, name: target.name) }
        if let saved { return .init(id: saved.account, name: saved.name) }
        return nil
    }
    var canManageCredentials: Bool {
        guard !clearingCredentials, !saving, !checkingExport, !needsExportRetry,
              recoveryLookup == nil, nextAfterDisconnect == nil, !rideInProgress,
              !GATTObservationController.shared.blocksOtherCapture else { return false }
        // The survey's public interlock includes this controller's ownership.
        // Testing it while we own a ready link would hide the cleanup entry.
        if claimed { return !stopRequested && phase == .ready && handshake == .verified }
        guard !BluetoothSurveyController.radioInUse else { return false }
        return phase == .idle || phase == .finished || phase == .failed
    }
    var guidanceStep: Int {
        if rideInProgress { return 3 }
        if preRideFailure && (phase == .saving || phase == .finished) { return failureStep }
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
        let now = Self.now
        _ = streamRecorder?.append("BluetoothTiming", SpeedBLETimingEvidence(linkID:epoch,requestID:nil,event:kind,uptime:now,firstReceiptUptime:nil,queuedUptime:nil,value:nil,unit:nil,detail:detail))
        if evidence!.markers.count < 1000 { evidence!.markers.append(.init(uptime: now, kind: kind, detail: detail)) }
        else { evidence!.omittedMarkers += 1 }
    }
    func begin(connectionOnly: Bool, useSaved: Bool = true, forceRepair: Bool = false, resumeRecovered: Bool = false, resumeDraft: Bool = false, preferDraft: Bool = false) {
        guard !claimed, !saving, !clearingCredentials, !checkingExport, !originalNeedsSaving else { return }
        if resumeRecovered && useSaved && !forceRepair && !resumeDraft,
           let remembered = saved, let inventory = try? store.load(for: remembered.account),
           (preferDraft || inventory.confirmedKey == nil), inventory.pendingKey?.count == 32 {
            self.connectionOnly = connectionOnly; diagnosticWithoutRaw = false; lastValidatedTarget = remembered
            finishedReport = nil; exportURL = nil; reportIncomplete = false; canRetry = true; retryTarget = nil
            credentialValidated = false; sessionAuthenticated = false; telemetryReady = false; captureReady = false
            durableAuthorizationVerified = false; latestSpeed = nil; linkStep = 0
            rideHasStarted = false; recoveryAfterRateFailure = false; reuseProofInProgress = false
            restoreDraftRecoveryOffer(); recommendOwnerAuthorization = true
            connectionFailureHint = "本机有待完成授权，未自动发送授权请求。"
            set(.failed, "本机有待完成授权，请停车后继续同一份授权。")
            return
        }
        radioWait = false; identityWait = false; protectedDataAvailable = false; previousProcessSample = nil
        let root = StudioStorage.applicationSupport
        // Snapshot IDs before a new recorder is opened. Old recovery and a new
        // BLE session are independent; a bad historical file never owns the radio.
        if recoveryLookup == nil {
            let ids: [UUID]
            do { ids = try SpeedStreamArchive.recoveryCandidates(root:root) }
            catch { ids=[]; deferredRecoveryCount += 1 }
            let ticket=UUID(); recoveryLookup=ticket
            Task { [weak self] in
                let result = await Task.detached(priority:.utility) { SpeedStreamArchive.recoverInactive(root:root,candidates:ids) }.value
                guard let self,self.recoveryLookup==ticket else {return}
                self.recoveryLookup=nil;self.recoveredSessionCount += result.recovered;self.deferredRecoveryCount += result.deferred
                self.quarantinedRecoveryCount=SpeedStreamArchive.quarantineCount(root:root)
            }
        }
        startNewRun(connectionOnly:connectionOnly,useSaved:useSaved,forceRepair:forceRepair,resumeDraft:resumeDraft)
    }
    private func startNewRun(connectionOnly: Bool, useSaved: Bool, forceRepair: Bool, resumeDraft: Bool = false) {
        guard !claimed, !saving, !clearingCredentials, !checkingExport, !originalNeedsSaving else { return }
        recoveryWarning = false; checkpointWarning = false; lastCheckpointAt = -100
        authenticationAttempts = .init(); pairingRecovery.cancel(); resumeDraftPrompt = resumeDraft && !forceRepair; pendingDraftAvailable = false; responseAssociation = .init(); activeWindow = nil; profile = .mmax2; committedReportID = nil; handedOffRawID = nil
        profileConfirmationNeeded = false; pendingProfilePeer = nil; confirmedProfilePeer = nil; ownerEnteredIdentity = nil
        credentialValidated = false; sessionAuthenticated = false; totalLinkRecoveries = 0; telemetryRecoveries = 0; captureReady = false; telemetryReady = false
        self.connectionOnly = connectionOnly; diagnosticWithoutRaw = false; canRetry = false; retryNeedsPair = false; unacknowledgedDraftOnly = false; recommendOwnerAuthorization = false; finishedReport = nil; exportURL = nil
        credentialsCleared = false; credentialCleanupMessage = ""; failedCleanupTarget = nil; connectionFailureHint = ""; failureStep = 1; lastValidatedTarget = nil
        guard !GATTObservationController.shared.blocksOtherCapture, !BluetoothSurveyController.radioInUse else {
            set(.failed, "请先结束其他蓝牙采集，再点下一步。"); canRetry = true; return
        }
        // Establish this run's identity scope before any async storage work. A
        // failed manual new-vehicle run must not offer the previous car's draft.
        target = useSaved ? (retryTarget ?? saved) : nil
        selected = nil; vehicleName = ""; candidates = []; peripherals = [:]; scanEvidence = [:]
        if !useSaved { retryTarget = nil }
        streamRecorder = nil; streamMetrics = .init(); auxiliaryValues = [:]; transport.attachRecorder(nil); sensors.attachRecorder(nil); SpeedReferenceCollector.shared.attachRecorder(nil); polling = SpeedPollingCoordinator(); recordedPollingResults = 0
        claimed = true; stopRequested = false; finishMessage = ""
        originalIdleTimer = UIApplication.shared.isIdleTimerDisabled; UIApplication.shared.isIdleTimerDisabled = true; finishedReport = nil; exportURL = nil; reportIncomplete = false
        linkStep = 0; latestSpeed = nil; effectiveHz = 0; speedCount = 0; motionCount = 0; gpsCount = 0; progress = 0; savedHz = nil; rateLabel = ""
        rideDeadline?.cancel(); rideDeadline = nil; sensorHint = ""; resultHint = ""; selectedRideDuration = Int(SpeedRunPolicy.rideSeconds); rideSecondsLeft = selectedRideDuration; rideHasStarted = false; phoneOnlyRide = false; preparingRide = false; continueAfterValidation = false; sensorRetries = 0; sensors.reset(); nextID = 0; rateIndex = 0; authRetries = 0; conservative = false; forcePairPrompt = forceRepair; readError = false; powerDisabled = false; triedDirectedScan = false; recoveryAfterRateFailure = false; rateRecoveryUsed = false; recoveringRide = false; rideRecoveryUsed = false; pending = nil
        authSubmitted = false; renewalOffered = false; pairedThisRun = false; reuseProofInProgress = false
        linkRecoveries = 0; returnToRideReady = false; durableAuthorizationVerified = false
        uncertainPairRecoveryUsed = false; recoveringUncertainPair = false; retrySameCandidateWrite = false; preAttempts = 0; resumePreparation = nil; resumeRecoveredConnection = nil
        observedSpeedCount = 0; observedSpeed = nil; lastReceivedUptime = nil; lastSpeedRequest = -100
        runToken = UUID(); let id = runToken
        evidence = SpeedBenchmarkEvidence(id: id, createdEpoch: Date().timeIntervalSince1970, startUptime: Self.now)
        evidence?.captureBuild = "0.9.80-B108"; evidence?.captureMode = connectionOnly ? "connectionOnly" : "speed"; evidence?.unmatched = []; evidence?.omittedUnmatched = 0; evidence?.integrityRejections = 0; evidence?.notificationErrors = 0; evidence?.reconnects = 0
        set(.scanning,"正在准备采集文件…")
        startStreamRecorder(useSaved:useSaved)
    }
    private func recorderPrepared(useSaved:Bool) {
        guard recordLifecycle("session_started", mode:connectionOnly ? "connectionOnly" : "speed") else { return }
        if !diagnosticWithoutRaw { startHealthTicker() }; beginLiveWindow(at: Self.now)
        marker("handshakeImplementation", "B108;PlayB151SetupState;perKeyTwoRounds;negotiatedFirst;persistedDraftRecovery;SETSubmissionAccounting;scanMetadataFresh;runIdentityIsolated;noSecret")
        marker("captureEnvironment", "os=\(ProcessInfo.processInfo.operatingSystemVersionString);thermal=\(ProcessInfo.processInfo.thermalState.rawValue);lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        // Never treat a locked/corrupt identity store as an empty first-use store.
        let remembered: Remembered?
        do { remembered = try loadRemembered() }
        catch {
            identityWait = useSaved && Self.savedIdentityStatus == .unavailable
            fail(identityWait ? "本机授权索引暂不可访问，解锁后将重新检查。" : "本机授权索引无法验证，原凭据已保留。", reason:"identityStoreUnavailable")
            return
        }
        target = useSaved ? (retryTarget ?? remembered) : nil; retryTarget = nil; conservative = false; selected = nil; vehicleName = ""; candidates = []; peripherals = [:]; scanEvidence = [:]
        gattObserver = GATTObservationController.shared.$phase.sink { [weak self] value in
            switch value { case .idle, .disconnected: break; default: self?.stop(reason: "otherCapture", message: "另一项蓝牙采集已启动，本轮已停止。") }
        }
        guard claimed, !stopRequested else { return }
        set(.scanning, "正在检查蓝牙…")
        arm(15) { [weak self] in self?.radioWait = self?.target != nil; self?.fail("蓝牙未就绪，请打开蓝牙并允许访问。", reason: "bluetoothUnavailable") }
        activateSpeedCentral()
    }
    private func recordProof(_ state:String) {
        guard evidence != nil else { return }
        if evidence!.proofs == nil { evidence!.proofs = [:] }
        evidence!.proofs?[state] = .init(linkID:epoch,uptime:Self.now)
    }
    // A SwiftUI row or serial prompt may outlive a scan update. Never trust the
    // stale copy of its identity/protocol metadata over the current inventory.
    private func currentSelection(_ candidate: Candidate) -> Candidate? {
        if let discovery = scanEvidence[candidate.id], discovery.advertisement != nil, !discovery.isEligible { return nil }
        if target == nil && selected == nil { return candidates.first { $0.id == candidate.id } }
        return candidates.first { $0.id == candidate.id } ?? candidate
    }
    func selectWithPhysicalSerial(_ requested: Candidate, serialText: String) {
        guard let candidate = currentSelection(requested) else { return }
        let text = serialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Data(text.utf8)
        guard target == nil, candidate.signal == 0, candidate.serialHint == nil,
              !profileConfirmationNeeded, selected == nil || selected?.id == candidate.id,
              !bytes.isEmpty, bytes.count <= 64, bytes.allSatisfy({ (33...126).contains($0) }),
              saved?.id != candidate.id, phase == .choose || phase == .scanning,
              peripherals[candidate.id] != nil else { return }
        ownerEnteredIdentity = (candidate.id,bytes)
        select(candidate)
    }
    func select(_ requested: Candidate) {
        guard !profileConfirmationNeeded, phase == .choose || phase == .scanning,
              let candidate = currentSelection(requested), let item = peripherals[candidate.id] else { return }
        // During a directed recovery, never switch a measurement to another car.
        if let target, candidate.id != target.id && candidate.serialHint != target.serial { return }
        if target == nil, let selected, selected.id != candidate.id { return }
        // A different UUID can only inherit a key account after a matching SN
        // was advertised; PRE must independently match the remembered SN.
        let remembered = target ?? saved
        if let remembered, candidate.id == remembered.id || candidate.serialHint == remembered.serial {
            target = remembered
            // Play B146 starts negotiated on each fresh link; candidate fallback is selected at AUTH.
            conservative = recoveringUncertainPair
        } else {
            target = nil; conservative = false; authRetries = 0; authenticationAttempts = .init(); renewalOffered = false; forcePairPrompt = false; resumeDraftPrompt = false; pairingRecovery.cancel(); pendingDraftAvailable = false; pairedThisRun = false; reuseProofInProgress = false
        }
        if ownerEnteredIdentity?.peerID != candidate.id { ownerEnteredIdentity = nil }
        selected = candidate; vehicleName = candidate.name
        evidence?.vehicleModel = candidate.model; evidence?.advertisedVersion = candidate.version
        if let central { transport.withIO { central.stopScan() } }; connect(item)
    }
    func rescan() {
        guard claimed, peer == nil, let central, transport.managerState(central) == .poweredOn, phase == .choose || phase == .scanning else { return }
        // A rescan must not forget the remembered identity or authorize another car.
        ownerEnteredIdentity = nil
        startScan()
    }
    private func startScan() {
        guard !profileConfirmationNeeded else { return }
        guard let central, transport.managerState(central) == .poweredOn, claimed, !stopRequested else { return }
        candidates = []; peripherals = [:]; scanEvidence = [:]
        set(.scanning, target == nil ? "正在查找你的九号车辆…" : "正在查找上次授权的车辆…")
        transport.withIO { central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]) }
        // Include system-connected devices on EVERY scan, including manual rescan.
        // These are still only candidates, never authenticated identities.
        if target == nil && selected == nil {
            let connected = transport.withIO { central.retrieveConnectedPeripherals(withServices: [service]) }
            for item in connected.prefix(24) {
                guard let name = transport.withIO({ item.name }), !name.isEmpty,
                      peripherals[item.identifier] == nil else { continue }
                peripherals[item.identifier] = item
                candidates.append(.init(id: item.identifier, name: name, signal: 0, model: nil, version: 0, serialHint: nil))
            }
        }
        arm(10) { [weak self] in
            guard let self else { return }; if let central=self.central { self.transport.withIO { central.stopScan() } }
            if self.target != nil || self.selected != nil {
                if self.recoverLink(reason: "vehicleNotPresent") { return }
                self.fail("已保存车辆暂未上线。请通电、靠近车辆后重试；授权保留。", reason: "notFound")
            } else if self.candidates.isEmpty { self.fail("没有找到车辆。请确认车辆通电、靠近车辆后重试。", reason: "notFound") }
            else { self.set(.choose, "选择你自己的车辆") }
        }
    }
    private func connect(_ item: CBPeripheral) {
        guard claimed, !stopRequested, let central else { return }
        guard transport.managerState(central) == .poweredOn else { fail("蓝牙暂不可用，本轮已停止。", reason: "radioUnavailable"); return }
        guard let version = selected?.version ?? target?.version,
              SpeedVehicleProfile.mmax2.protocolVersions.contains(version) ||
              (version == 0 && selected?.signal == 0 && (target == nil || target?.version == 0)) else {
            marker("vehicleProfileUnavailable","missingOrUnsupportedAdvertisement")
            fail("无法确认支持的广播协议。请让车辆广播后重新搜索，已保留发现记录。",reason:"unsupportedProfile"); return
        }
        let savedBinding = target?.profileID == SpeedVehicleProfile.mmax2.id && target?.version == version && target?.model == selected?.model
        guard confirmedProfilePeer == item.identifier || savedBinding else {
            pendingProfilePeer = item; profileConfirmationNeeded = true
            deadline?.cancel()
            set(.choose,"请核对这辆车的车型。只有 MMAX2 可使用本版二轮车配置。")
            arm(90) { [weak self] in self?.stop(reason:"profileUnconfirmed",message:"已保存设备发现记录。") }
            return
        }
        guard let admitted = SpeedVehicleProfileCatalog.activeProfile(version: version, ownerConfirmed: confirmedProfilePeer == item.identifier || savedBinding, systemInventory: selected?.signal == 0 && (target == nil || target?.version == 0)) else {
            fail("车型未获得主动读取许可，已保留发现记录。", reason:"unsupportedProfile"); return
        }
        profile = admitted; polling.useProfile(profile); transport.useProfile(profile); evidence?.vehicleProfileID=profile.id
        marker("vehicleProfile","\(profile.id);\(profile.evidence)")
        deadline?.cancel(); resetProtocol(); latestSpeed = nil; observedSpeed = nil; lastReceivedUptime = nil; liveVehicle.invalidateFreshness(); livePower.invalidateFreshness(); liveLatency = nil; epoch = UUID(); peer = item; transport.beginPeer(item, owner: self, ticket: epoch)
        linkStep = 0; set(.connecting, rideInProgress ? "正在自动恢复车速采集，手机传感器继续记录。" : "正在连接并验证车辆…"); handshake = .discover
        // A system-level connected CBPeripheral is NOT a local connection.
        // Always establish Trace's own connection and await didConnect.
        claimLocalConnection(item, expiresAt: Self.now + 15)
    }
    private func claimLocalConnection(_ item: CBPeripheral, expiresAt: Double) {
        guard item === peer, let central, claimed, !stopRequested, handshake == .discover, nextAfterDisconnect == nil else { return }
        // B146 waits for an old system disconnect before claiming a new link.
        if transport.peripheralState(item) == .disconnecting {
            guard Self.now < expiresAt else {
                if !recoverLink(reason: "previousDisconnectPending") { fail("系统蓝牙正在结束上一条连接，请稍后重试。", reason:"previousDisconnectPending") }
                return
            }
            arm(0.25) { [weak self, weak item] in
                guard let self, let item else { return }; self.claimLocalConnection(item, expiresAt:expiresAt)
            }
            return
        }
        marker("localConnectRequested", "systemState=\(String(describing: transport.peripheralState(item)))")
        transport.withIO { central.connect(item) }
        arm(15) { [weak self] in
            guard let self else { return }
            if !self.recoverLink(reason: "connectTimeout") { self.fail("车辆没有完成连接，请靠近车辆后重试。", reason: "connectTimeout") }
        }
    }
    func confirmMMAX2Profile() {
        guard claimed, !stopRequested, profileConfirmationNeeded, let item = pendingProfilePeer,
              selected?.id == item.identifier else { return }
        pendingProfilePeer = nil; profileConfirmationNeeded = false; confirmedProfilePeer = item.identifier
        marker("vehicleProfileConfirmed","ownerIdentifiedMMAX2;firmwareUnverified")
        connect(item)
    }
    private func discover(_ item: CBPeripheral) {
        guard item === peer, transport.peripheralState(item) == .connected, handshake == .discover, linkStep == 0 else { return }
        linkStep = 1
        if !rideInProgress { status = "蓝牙已连接，正在查找车辆服务。" }
        let identifier=service; transport.withIO { item.discoverServices([identifier]) }
        arm(12) { [weak self] in
            guard let self else { return }
            if !self.recoverLink(reason:"discoveryTimeout") { self.fail("车辆服务或通知准备超时，原授权保留。",reason:"discoveryTimeout") }
        }
    }
    private func startPre() {
        guard let selection = selected, !nameBytes.isEmpty else { fail("无法核对车辆身份，请重新选车。", reason: "identityMissing"); return }
        do {
            let record = try store.load(for: credentialAccount ?? selection.id)
            previouslyConfirmedKey = record.confirmedKey
            unacknowledgedDraftOnly = record.hasUnacknowledgedDraftOnly
            pendingDraftAvailable = record.pendingKey?.count == 32
            marker("credentialInventory", "confirmed=\(record.confirmedKey != nil);pending=\(record.pendingKey != nil);pendingAcknowledged=\(record.pendingWriteAcknowledged)")
            let savedCandidates = reuseProofInProgress ? (record.confirmedKey.map { [$0] } ?? []) : record.authenticationCandidates
            authCandidatesAtPre = savedCandidates
            authenticationAttempts.reopenUnconfirmedRoundIfNeeded(from: savedCandidates)
            candidatesKeys = authenticationAttempts.remaining(from: savedCandidates)
            // A depleted round is not a missing credential. Never fall through to SET_PWD.
            guard forcePairPrompt || resumeDraftPrompt || savedCandidates.isEmpty || !candidatesKeys.isEmpty else {
                retryNeedsPair = !rideHasStarted && !recoveryAfterRateFailure
                noteDraftRecoveryIfEligible()
                fail(recommendOwnerAuthorization ? Self.draftRecoveryMessage : "保存的授权本轮未获确认，原凭据保留。可重试旧授权或停车后重新授权。", reason: "authenticationUnconfirmed")
                return
            }
            // B146 starts PRE at the negotiated length; only a confirmed pairing
            // recovery may carry the compatibility fragmentation into PRE.
            conservative = recoveringUncertainPair
            if let tx, let rx { transport.configure(tx:tx,rx:rx,withResponse:writeWithResponse,conservative:conservative) }
            try transport.setKey(nameBytes, nil); handshake = .pre
            marker("handshake", "pre")
            preAttempts = 0
            handshakeRetry = .init(started: Self.now)
            try sendPreAttempt()
        } catch {
            // Do not treat inaccessible Keychain as absent authorization.
            fail("无法读取本机配对记录或发送握手，请解锁手机后重试。原凭据保留。", reason: "keychainOrPre")
        }
    }
    private func sendPreAttempt() throws {
        guard handshake == .pre, !stopRequested, wire == nil else { throw ConnectionError.invalid }
        if handshakeRetry == nil { handshakeRetry = .init(started: Self.now) }
        guard let retry = handshakeRetry, retry.attempts < SpeedHandshakeRetryPolicy.maximumAttempts else { throw ConnectionError.invalid }
        handshakeRetry?.noteSend(at: Self.now)
        preAttempts = handshakeRetry?.attempts ?? 0
        if !rideInProgress { status = "正在验证车辆身份（\(preAttempts)/3）…" }
        marker("preAttempt", "attempt=\(preAttempts)")
        try send(command: 0x5b, index: 0, payload: Data(), board: profile.authBoard)
        scheduleHandshakeRetry()
    }
    private func sendAuthAttempt() throws {
        guard handshake == .auth, !stopRequested, wire == nil, let serial,
              let retry = handshakeRetry, retry.attempts < SpeedHandshakeRetryPolicy.maximumAttempts else { throw ConnectionError.invalid }
        handshakeRetry?.noteSend(at: Self.now)
        if !rideInProgress { status = "正在验证车辆授权（\(handshakeRetry?.attempts ?? 0)/3）…" }
        marker("authTransmission", "attempt=\(handshakeRetry?.attempts ?? 0);freshEncryption;payloadOmitted")
        try send(command: 0x5d, index: 0, payload: serial, board: profile.authBoard)
        scheduleHandshakeRetry()
    }
    private func scheduleHandshakeRetry() {
        guard let retry = handshakeRetry, !stopRequested, handshake == .pre || handshake == .auth else { return }
        let stage = handshake
        arm(retry.nextDelay(at: Self.now, busy: wire != nil)) { [weak self] in
            guard let self, self.handshake == stage else { return }
            self.handshakeRetryTick(at: Self.now)
        }
    }
    private func handshakeRetryTick(at now: Double) {
        guard let retry = handshakeRetry, !stopRequested, nextAfterDisconnect == nil,
              handshake == .pre || handshake == .auth else { return }
        switch retry.action(at: now, busy: wire != nil) {
        case .wait: scheduleHandshakeRetry()
        case .resend:
            do { if handshake == .pre { try sendPreAttempt() } else { try sendAuthAttempt() } }
            catch { if !recoverLink(reason: "handshakeSendFailed") { fail("握手发送失败，原授权保留。", reason: "handshakeSendFailed") } }
        case .writeBlocked:
            let reason = handshake == .pre ? "preWriteBlocked" : "authWriteBlocked"
            marker("handshakeTransportBlocked", "stage=\(handshake);attempts=\(retry.attempts);credentialRetained")
            if !recoverLink(reason: reason) { fail("蓝牙发送队列未完成，原授权保留。", reason: reason) }
        case .noReply:
            if handshake == .auth { recoverAuth(rejected: false) }
            else if !recoverLink(reason: "preTimeout") { fail("车辆握手未回应，原授权保留。", reason: "preTimeout") }
        }
    }
    private func authenticate(_ preferredKey: Data) throws {
        guard let authParameter, serial != nil else { throw ConnectionError.invalid }
        let key = preferredKey
        // Direct B146 candidate policy: the second inconclusive fresh link for
        // this same key uses conservative UART fragments. No ACK-mode roulette.
        conservative = conservative || authenticationAttempts.requiresConservativeWrite(for: key)
        writeWithResponse = !supportedAcknowledgements.contains(false)
        if let tx, let rx {
            transport.configure(tx:tx,rx:rx,withResponse:writeWithResponse,conservative:conservative)
            evidence?.writeMode = writeWithResponse ? "withResponse" : "withoutResponse"
            evidence?.maximumWriteLength = transport.maximumWriteLength(peer,withResponse:writeWithResponse)
        }
        marker("playB146AuthTransport", "compat20=\(conservative);withResponse=\(writeWithResponse);payloadOmitted")
        currentKey = key; authSubmitted = false; try transport.setKey(key, authParameter); handshake = .auth
        handshakeRetry = .init(started: Self.now)
        set(.connecting, rideInProgress ? "正在恢复车辆授权，手机传感器继续记录。" : "正在验证车辆授权…")
        marker("handshake", conservative ? "authConservative" : "auth")
        try sendAuthAttempt()
    }
    // Fresh central manager isolates central callbacks as well as peripheral epochs.
    // Only enter this path after the previous local connection has ended.
    private func restartSelectedLink(message: String, directedScan: Bool = false) {
        guard claimed, !stopRequested else { return }
        durableAuthorizationVerified = false; captureReady=false;telemetryReady=false; closeWindow(at:Self.now,outcome:"interrupted")
        if var read = pending { read.result = "linkRecovery"; append(read); pending = nil }
        readError = false
        set(.connecting, message)
        releasePeer { [weak self] in
            guard let self, self.claimed, !self.stopRequested else { return }
            self.transport.detach(self.central); self.central = nil
            self.triedDirectedScan = directedScan
            self.set(.scanning, message)
            self.central = self.transport.makeCentral(owner: self)
            self.arm(15) { [weak self] in self?.radioWait = self?.target != nil; self?.fail("蓝牙暂未就绪，原授权保留。", reason: "bluetoothUnavailable") }
        }
    }
    @discardableResult private func recoverLink(reason: String) -> Bool {
        // Do not alter the existing benchmark/ride recovery policy or retry a
        // vehicle pairing write after losing the radio link.
        guard claimed, !stopRequested, !rideHasStarted, !recoveryAfterRateFailure,
              [.scanning,.connecting,.ready,.rideReady,.preparingSensors,.sensorReview].contains(phase),
              target != nil || selected != nil, totalLinkRecoveries < 24 else { return false }
        let telemetryFailure = handshake == .verified
        if telemetryFailure {
            guard telemetryRecoveries < 2 else { return false }
            telemetryRecoveries += 1
        } else {
            guard linkRecoveries < 3 else { return false }
        }
        totalLinkRecoveries += 1
        if phase == .preparingSensors || phase == .sensorReview || preparingRide || resumePreparation != nil {
            let resume = resumePreparation ?? preparingRide
            resumePreparation = resume; preparingRide = false
            sensors.stop(); SpeedReferenceCollector.shared.stop(); ticker?.invalidate(); ticker = nil
        } else if phase == .rideReady {
            returnToRideReady = true
        }
        if !telemetryFailure { linkRecoveries += 1 }
        // As in Play B146, an interrupted submitted AUTH is inconclusive,
        // not a rejection. Unsubmitted writes do not spend a credential round.
        if handshake == .auth, authSubmitted, let currentKey {
            authenticationAttempts.markUnconfirmed(currentKey)
        }
        marker("linkRecovery", "reason=\(reason);preAuth=\(linkRecoveries);telemetry=\(telemetryRecoveries);total=\(totalLinkRecoveries);credentialRetained")
        restartSelectedLink(message: "车辆暂未就绪，正在恢复本轮连接…", directedScan: linkRecoveries % 2 == 1)
        return true
    }
    private static let draftRecoveryMessage = "本机只有尚未收到车辆授权确认的记录。本轮认证未完成；请停车后选择重新授权，或重试当前记录。未自动更改任何凭据。"
    private func noteDraftRecoveryIfEligible() {
        guard retryNeedsPair, unacknowledgedDraftOnly, !rideHasStarted,
              !recoveryAfterRateFailure, !reuseProofInProgress else { return }
        recommendOwnerAuthorization = true
        marker("ownerAuthorizationRecommended", "unacknowledgedDraftOnly;ownerDecisionRequired;noAutomaticWrite")
    }
    private func recoverAuth(rejected: Bool) {
        guard handshake == .auth, peer != nil else { return }
        // A disconnected or blocked write is not a bad credential. Only a
        // submitted AUTH timeout or explicit authenticated rejection counts.
        guard rejected || authSubmitted else {
            if !recoverLink(reason: "authNotSubmitted") { fail("认证发送未完成，原授权保留。", reason: "authNotSubmitted") }
            return
        }
        authRetries += 1; linkRecoveries = 0
        guard let key = currentKey else { fail("认证状态不完整，原凭据保留。", reason: "authStateInvalid"); return }
        if rejected { authenticationAttempts.reject(key) }
        else { authenticationAttempts.markUnconfirmed(key) }
        marker("auth", "\(rejected ? "rejected" : "noReply");attempt=\(authRetries);credentialRetained")
        guard !recoveryAfterRateFailure, !rideHasStarted else {
            fail("恢复连接时认证未完成，已保留采集记录。", reason: "authenticationUnconfirmed"); return
        }
        // Use the actual Play B146 per-key accounting, including pending-key-first
        // ordering and at most two inconclusive physical links per candidate.
        let all = authCandidatesAtPre + candidatesKeys + [key]
        authenticationAttempts.reopenUnconfirmedRoundIfNeeded(from: all)
        let alternatives = authenticationAttempts.remaining(from: all)
        if let next = alternatives.first, authRetries < 5 {
            conservative = authenticationAttempts.requiresConservativeWrite(for: next)
            marker("authRecoveryPlan", "PlayB146;compat20=\(conservative);credentialRetained")
            restartSelectedLink(message:"正在复用原授权并恢复车辆连接…", directedScan:true)
        } else if rejected && authenticationAttempts.allExplicitlyRejected(from: all) && !renewalOffered && !pairedThisRun && !reuseProofInProgress {
            // Go straight to the new-authorisation prompt, not the export page.
            // Never write a key without the owner confirming the visible prompt.
            renewalOffered = true; forcePairPrompt = true; retryNeedsPair = true
            conservative = false
            marker("credentialRenewalOffered", "oldKeyRetained;ownerConfirmationRequired")
            restartSelectedLink(message: "旧授权未通过，正在准备重新授权…")
        } else {
            retryNeedsPair = !rideHasStarted && !recoveryAfterRateFailure
            noteDraftRecoveryIfEligible()
            fail(recommendOwnerAuthorization ? Self.draftRecoveryMessage : (rejected ? "车辆明确拒绝授权，原凭据已保留。" : "认证多次无回应，原凭据已保留；可重试原授权，必要时停车后重新授权。"), reason: rejected ? "authenticationRejected" : "authenticationUnconfirmed")
        }
    }
    func authorize() {
        // ONLY the visible, explicit ownership-confirmation button calls this.
        guard phase == .needsPairing, handshake == .pre, !stopRequested else { return }
        pairingRecovery.beginSetup(replacing: forcePairPrompt && !resumeDraftPrompt)
        beginApprovedPairing(reuseOnly: resumeDraftPrompt)
    }
    private func beginApprovedPairing(reuseOnly: Bool) {
        guard pairingRecovery.ownerRequestedSetup, handshake == .pre, !stopRequested,
              let selection = selected, let authParameter, serial != nil,
              !rideHasStarted, !reuseProofInProgress, !recoveryAfterRateFailure else { return }
        do {
            let account = credentialAccount ?? selection.id
            // Write-ahead identity before candidate creation. Neither step writes the vehicle.
            guard var record = lastValidatedTarget else {
                fail("车辆身份尚未核对，未发送授权。", reason: "identityMissing"); return
            }
            record.reuseVerified = false
            target = record; lastValidatedTarget = record
            try persistRemembered(record)
            marker("pendingIdentitySaved", "ownerConfirmed;notAuthenticated")
            let key: Data
            if reuseOnly {
                guard (resumeDraftPrompt || (pairedThisRun && uncertainPairRecoveryUsed && pairingRecovery.candidatePrepared)), let pending = try store.load(for: account).pendingKey, pending.count == 32 else {
                    fail("待确认授权不可用，原记录保留。", reason: "pendingCandidateMissing"); return
                }
                key = pending
            } else { key = try store.prepareCandidate(for: account, forceNew: pairingRecovery.needsFreshCandidate) }
            pairingRecovery.didPersistCandidate()
            pendingDraftAvailable = true
            resumeDraftPrompt = false
            pairedThisRun = true; durableAuthorizationVerified = false; authRetries = 0;authenticationAttempts = .init()
            currentKey = key; try transport.setKey(nameBytes, authParameter); handshake = .pair
            // Explicit repair generates at most one candidate for this attempt.
            // Subsequent AUTH recovery must not silently generate another key.
            forcePairPrompt = false
            pairingWait = SpeedPairingWaitPolicy(started: Self.now)
            pairingAttemptCount = 0; pairingSecondsLeft = Int(SpeedPairingWaitPolicy.replyWindow)
            set(.pairing, "正在发送授权请求。请等待车辆确认提示；仅当仪表明确要求配对时才短按 P 键。")
            marker("pairing", "ownerConfirmed;strategy=\(conservative ? "compat20" : "negotiated")")
            try sendPairingCandidate()
            schedulePairingRetry()
        } catch { fail("本机无法安全保存配对凭据。", reason: "keychainWriteFailed") }
    }
    private func sendPairingCandidate() throws {
        guard pairingRecovery.ownerRequestedSetup, pairingRecovery.candidatePrepared, handshake == .pair, !stopRequested, wire == nil, let key = currentKey, pairingWait != nil else { throw ConnectionError.invalid }
        try send(command: 0x5c, index: 0, payload: key, board: profile.authBoard)
        pairingWait?.noteSend()
        marker("pairRequest", "queued=\(pairingWait?.attempts ?? 0);sameCandidate;noSecret")
    }
    private func schedulePairingRetry() {
        guard handshake == .pair, let wait = pairingWait, !stopRequested else { return }
        pairingSecondsLeft = Int(ceil(wait.remaining(at: Self.now)))
        arm(min(SpeedPairingWaitPolicy.retryInterval, max(0.01, wait.remaining(at: Self.now)))) { [weak self] in self?.pairingRetryTick() }
    }
    private func pairingRetryTick() {
        guard handshake == .pair, let wait = pairingWait, !stopRequested else { return }
        switch wait.action(at: Self.now, busy: wire != nil) {
        case .noReply:
            if pairingRecovery.ownerRequestedSetup && pairingRecovery.candidatePrepared && pairedThisRun && !uncertainPairRecoveryUsed && lastValidatedTarget != nil && central != nil {
                uncertainPairRecoveryUsed = true; recoveringUncertainPair = true
                conservative = true
                marker("pairRecovery", "noReply;freshLink;tryPendingBeforeReplay")
                restartSelectedLink(message: "授权回应超时，正在自动恢复同一份授权…")
            } else { fail("车辆没有回应授权请求。待确认授权保留；停车后可继续这份授权或明确更换。", reason: "pairTimeout") }
        case .writeBlocked:
            marker("handshakeTransportBlocked", "stage=SET;queuedNotProtocolReply")
            fail("授权发送通道阻塞，尚未完成本机发送。待确认授权保留。", reason: "pairWriteBlocked")
        case .confirmationTimeout:
            fail("未收到 P 键授权确认。待确认授权保留；停车后可继续这份授权或明确更换。", reason: "pConfirmTimeout")
        case .wait: schedulePairingRetry()
        case .resend:
            do { try sendPairingCandidate(); schedulePairingRetry() }
            catch { fail("配对请求发送失败，待确认凭据已保留。", reason: "pairSendFailed") }
        }
    }
    private func receive(_ frame: VehicleBLEFrame, received: Double, first: Double, wireSerial: UInt16) {
        if handshake == .verified { receiveRead(frame, received: received, first: first, wireSerial: wireSerial); return }
        guard frame.dst == profile.phone else { return }
        guard frame.src == profile.authBoard else { return }
        if (handshake == .pre && frame.command == 0x5b) || (handshake == .auth && frame.command == 0x5d) {
            if let retry = handshakeRetry, received < retry.started || received > retry.started + SpeedHandshakeRetryPolicy.maximumDuration {
                marker("handshakeReplyOutsideWindow", "stage=\(handshake);payloadOmitted"); return
            }
        }
        do {
            switch (handshake, frame.command) {
            case (.pre, 0x5b):
                guard phase == .connecting else { marker("stalePreReply", "outsideActivePRE;payloadOmitted"); return }
                guard frame.index == 0 || frame.index == 1, frame.payload.count > 16, let selected else { return }
                let identity = Data(frame.payload.dropFirst(16))
                let verifiedIdentity = target?.serial ?? saved.flatMap { $0.id == selected.id ? $0.serial : nil }
                let physicalIdentity = ownerEnteredIdentity.flatMap { $0.peerID == selected.id ? $0.bytes : nil }
                let matched = (verifiedIdentity ?? physicalIdentity).map { identity == $0 } ?? (identity == Data(selected.name.utf8) || identity == selected.serialHint)
                // B146's system-inventory path must identify the selected serial in PRE.
                // A display alias is not sufficient permission to send AUTH or SET_PWD.
                guard !identity.isEmpty, identity.count <= 64, matched else { fail("车辆身份与所选设备不一致，已停止。请确认车辆序列号后重新搜索。", reason: "identityMismatch"); return }
                deadline?.cancel(); handshakeRetry = nil; authParameter = Data(frame.payload.prefix(16)); serial = identity
                // Save the current identity for safe reconnect, but not as a
                // confirmed authorization until a valid AUTH response arrives.
                var verifiedTarget = Remembered(id:selected.id,name:target?.name ?? selected.name,serial:identity,model:selected.model,version:selected.version)
                verifiedTarget.profileID = profile.id
                verifiedTarget.credentialID = credentialAccount
                verifiedTarget.reuseVerified = target?.reuseVerified
                verifiedTarget.conservativeTransport = target?.conservativeTransport
                verifiedTarget.transportPolicyVersion = target?.transportPolicyVersion
                verifiedTarget.acknowledgedTransport = target?.acknowledgedTransport
                lastValidatedTarget = verifiedTarget; target = verifiedTarget
                marker("preReply", "index=\(frame.index);identityMatched=true;candidateCount=\(candidatesKeys.count)")
                try transport.setAuthParam(authParameter!); transport.startSerial()
                // B151 setup intent is scoped to a single owner-approved action.
                // Explicit resume/replacement must show a confirmation page even
                // when PRE says a key exists; normal reconnect may only AUTH.
                if forcePairPrompt || resumeDraftPrompt {
                    guard !rideHasStarted, !recoveryAfterRateFailure, !reuseProofInProgress, !pairedThisRun else {
                        fail("本轮仅验证原授权，不会更换车辆授权。", reason: "recoveryAuthUnavailable"); return
                    }
                    if resumeDraftPrompt && !pendingDraftAvailable {
                        fail("没有可继续的待确认授权，请返回重新选择。", reason: "pendingCandidateMissing"); return
                    }
                    set(.needsPairing, resumeDraftPrompt ? "继续同一份待确认授权，不生成新密钥。请确认车辆归你所有。" : "确认重新授权后才生成新候选，原已确认凭据暂时保留。")
                } else {
                    switch pairingRecovery.nextStep(vehicleHasKey: frame.index == 1, hasCandidates: !candidatesKeys.isEmpty) {
                    case .authenticate:
                        guard let key = candidatesKeys.first else { throw ConnectionError.invalid }
                        try authenticate(key); return
                    case .pair:
                        // Only a fresh link for the SAME persisted owner-approved
                        // draft may replay SET without a second prompt.
                        guard recoveringUncertainPair, pairedThisRun, uncertainPairRecoveryUsed,
                              pairingRecovery.candidatePrepared, !reuseProofInProgress else {
                            fail("授权需要车主确认，未发送新的授权。", reason: "ownerDecisionRequired"); return
                        }
                        retrySameCandidateWrite = false; recoveringUncertainPair = false
                        beginApprovedPairing(reuseOnly: true); return
                    case .ownerActionRequired:
                        if !candidatesKeys.isEmpty || recoveryAfterRateFailure || rideHasStarted || reuseProofInProgress || pairedThisRun {
                            retryNeedsPair = !rideHasStarted && !recoveryAfterRateFailure
                            noteDraftRecoveryIfEligible()
                            fail(recommendOwnerAuthorization ? Self.draftRecoveryMessage : "原授权未获确认；凭据保留，停车后可重试或恢复授权。", reason: frame.index == 0 && !candidatesKeys.isEmpty ? "storedAuthorizationUnconfirmed" : "recoveryAuthUnavailable"); return
                        }
                        set(.needsPairing, "请确认这是你的车。完成一次授权后即可自动连接。")
                    }
                }
                arm(90) { [weak self] in self?.fail("授权等待结束，请重新连接。", reason: "ownerDecisionTimeout") }
            case (.pair, 0x5c):
                guard let wait = pairingWait, wait.submittedAttempts > 0, wait.remaining(at: received) > 0, received >= wait.started else { return }
                if frame.index == 0 {
                    if pairingWait?.notePrompt(at: received) == true {
                        marker("pairReply", "index=0;vehicleWaitingForP")
                        set(.pressP, "车辆已准备授权，请短按一下 P 键，然后等待确认。"); TraceUXFeedback.step()
                        schedulePairingRetry()
                    }
                } else if frame.index == 1, let currentKey, let selected {
                    deadline?.cancel(); pairingWait = nil; pairingSecondsLeft = 0
                    marker("pairReply", "index=1;vehicleConfirmed")
                    try store.acknowledgeWrite(currentKey, for: credentialAccount ?? selected.id)
                    pairingRecovery.cancel()
                    unacknowledgedDraftOnly = false; recommendOwnerAuthorization = false
                    candidatesKeys = [currentKey]; authCandidatesAtPre = [currentKey] // B146: do not try the old credential after owner-confirmed SET.
                    try authenticate(currentKey)
                }
            case (.auth, 0x5d):
                guard authSubmitted, frame.index == 0 || frame.index == 1, let currentKey, let selected, let serial else { return }
                marker("vehicleProtocolResponse","command=AUTH;status=\(frame.index);currentLink")
                if frame.index == 0 { recoverAuth(rejected: true); return }
                deadline?.cancel(); handshakeRetry = nil
                // A different key must never inherit the preceding key’s reuse proof.
                if previouslyConfirmedKey != currentKey, var unverified = target {
                    unverified.reuseVerified = false
                    try persistRemembered(unverified)
                    target = unverified
                }
                try store.confirmAuthentication(currentKey, for: credentialAccount ?? selected.id)
                pairingRecovery.cancel(); pendingDraftAvailable = false
                unacknowledgedDraftOnly = false; recommendOwnerAuthorization = false
                var record = Remembered(id: selected.id, name: target?.name ?? selected.name, serial: serial, model: selected.model, version: selected.version)
                record.profileID = profile.id; record.credentialID = credentialAccount; record.conservativeTransport = conservative; record.transportPolicyVersion = 2
                record.acknowledgedTransport = writeWithResponse; recoveringUncertainPair = false; retrySameCandidateWrite = false
                record.lastAuthenticatedEpoch = Date().timeIntervalSince1970
                record.reuseVerified = !pairedThisRun && target?.reuseVerified == true && previouslyConfirmedKey == currentKey
                // Only the post-reconnect speed proof will mark a new key durable.
                target = record; lastValidatedTarget = record
                try persistRemembered(record)
                authRetries = 0; authSubmitted = false;authenticationAttempts = .init()
                recordProof("credentialValidated"); recordProof("sessionAuthenticated")
                credentialValidated = true; sessionAuthenticated = true
                handshake = .verified; transport.verified(); linkStep = 4; evidence?.authVerified = true; marker("auth", "verified")
                // Prove real telemetry access before presenting ready, not just link/auth.
                set(.connecting, rideInProgress ? "正在重新验证原厂车速，手机传感器继续记录。" : "正在读取原厂车速，确认连接有效…")
                try validateSpeed(stage: recoveryAfterRateFailure ? "revalidation" : "validation")
            default: break
            }
        } catch { fail("车辆授权未完成，请重新连接。", reason: "handshakeError") }
    }
    private enum ConnectionError: Error { case invalid }
    private func send(command: UInt8, index: UInt8, payload: Data, board: UInt8) throws {
        guard let peer, transport.peripheralState(peer) == .connected, tx != nil, wire == nil else { throw ConnectionError.invalid }
        // One audited allowlist. No arbitrary GATT commands, navigation, firmware,
        // lock/unlock or vehicle settings. Pairing requires explicit UI consent.
        let isTelemetryRead = handshake == .verified && command == profile.readCommand && board == profile.board
            && profile.permitsRead(index) && payload == Data([profile.readLength])
        let allowed = (command == 0x5b && board == profile.authBoard && handshake == .pre && index == 0 && payload.isEmpty)
            || (command == 0x5d && board == profile.authBoard && handshake == .auth && index == 0 && payload == serial)
            || (command == 0x5c && board == profile.authBoard && handshake == .pair && pairingRecovery.ownerRequestedSetup && pairingRecovery.candidatePrepared && index == 0 && payload == currentKey && payload.count == 32)
            || isTelemetryRead
        guard allowed else { throw ConnectionError.invalid }
        wire = try transport.encrypt(VehicleBLEFrame(src: profile.phone, dst: board, command: command, index: index, payload: payload))
        wireOffset = 0; writeWaiting = writeWithResponse
        do {
            try transport.send(wire!, requestID: pending?.id, register:isTelemetryRead ? index : nil, telemetry:isTelemetryRead, handshakeCommand:isTelemetryRead ? nil : command)
        } catch { wire = nil; wireOffset = 0; writeWaiting = false; throw error }
    }
    func transportWrite(_ event: SpeedBLEWriteEvent, ticket: UUID) {
        guard epoch == ticket, !stopRequested, nextAfterDisconnect == nil else { return }
        switch event.kind {
        case .chunk:
            if event.first { pending?.firstSubmittedUptime = event.uptime }
            pending?.chunks += 1
            if event.last {
                pending?.submittedUptime = event.uptime
                if handshake == .pair { marker("pairRequestSubmitted", "allFragmentsSubmitted;notProtocolReply") }
            }
        case .completed:
            if handshake == .pair {
                pairingWait?.noteCompletion()
                pairingAttemptCount = pairingWait?.submittedAttempts ?? 0
                marker("handshakeWriteCompleted", "stage=SET;acknowledged=\(event.acknowledged);submissionNotProtocolReply")
            }
            if handshake == .auth { authSubmitted = true }
            if handshake == .pre || handshake == .auth {
                handshakeRetry?.noteCompletion(at: event.uptime)
                marker("handshakeWriteCompleted", "stage=\(handshake);acknowledged=\(event.acknowledged);submissionNotProtocolReply")
            }
            if event.acknowledged { pending?.writeAcknowledgedUptime = event.uptime }
            wire = nil; wireOffset = 0; writeWaiting = false
            let frames = deferredFrames; deferredFrames = []
            for frame in frames {
                guard !stopRequested, nextAfterDisconnect == nil, epoch == ticket else { break }
                // A reply may advance PRE -> AUTH and enqueue a new command.
                // Remaining replies from the old batch cannot complete it.
                if wire != nil { marker("staleDeferredFrame", "command=\(frame.frame.command)"); continue }
                receive(frame.frame, received: frame.received, first: frame.first, wireSerial: frame.serial)
            }
            if wire == nil { scheduleHandshakeRetry() }
        case .failed:
            if !recoverLink(reason: "writeFailed") { fail("车辆数据写入失败。", reason: "writeFailed") }
        }
    }
    func transportReceived(_ packet: SpeedBLEDecodedPacket, ticket: UUID) {
        guard epoch == ticket, !stopRequested, nextAfterDisconnect == nil else { return }
        let began = Self.now
        callbackIndex &+= 1
        defer {
            if handshake == .verified && callbackIndex.isMultiple(of:32) {
                _ = streamRecorder?.append("BluetoothTiming",SpeedBLETimingEvidence(linkID:ticket,requestID:nil,event:"mainActorProcessing",
                    uptime:Self.now,firstReceiptUptime:nil,queuedUptime:began,value:(Self.now-began)*1000,unit:"ms",detail:"every32ndCallback;bodyExcludingDeferredFlush"))
            }
        }
        if handshake == .verified {
            _ = streamRecorder?.append("BluetoothTiming", SpeedBLETimingEvidence(linkID:ticket,requestID:pending?.id,event:"mainActorHandle",
                uptime:Self.now,firstReceiptUptime:packet.first,queuedUptime:packet.decoded,value:(Self.now-packet.decoded)*1000,unit:"ms",detail:"callbackToUIQueueDelaySeparateFromRadio"))
        }
        if wire != nil {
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
    private func validateSpeed(stage:String) throws {
        let now = Self.now
        openWindow(stage:stage, rate:0, at:now, now:now)
        try issueRead(register:profile.speedRegister,stage:stage,rate:0)
    }
    private func alignPollingWindow() {
        guard let w = polling.speedWindow else { return }
        openWindow(stage:w.stage,rate:w.rate,at:polling.stageStarted,now:Self.now)
    }
    private func issueRead(register: UInt8, stage: String, rate: Int) throws {
        guard handshake == .verified, pending == nil, wire == nil, !readError, profile.permitsRead(register) else { throw ConnectionError.invalid }
        nextID += 1; let now = Self.now
        pending = .init(id: nextID, stage: stage, targetHz: rate, register: register, queuedUptime: now)
        pending?.linkID = epoch; pending?.stageRunID = activeWindow?.windowID
        pending?.profileID = profile.id; pending?.unit = profile.unit(for:register)
        if register == profile.speedRegister { lastSpeedRequest = now; if !rideHasStarted || stage == "ride" { liveRequests += 1 } }
        try send(command:profile.readCommand,index:register,payload:Data([profile.readLength]),board:profile.board)
        guard !stopRequested, !phoneOnlyRide, pending != nil, handshake == .verified else { return }
        arm(register == profile.speedRegister ? 0.9 : 0.35) { [weak self] in
            guard let self, var sample = self.pending else { return }
            sample.result = sample.submittedUptime == nil ? "sendTimeout" : "replyTimeout"
            if sample.register == self.profile.speedRegister && (!self.rideHasStarted || sample.stage == "ride") { self.liveTimeouts += 1 }
            self.append(sample); self.pending = nil
            // Power is optional. Never retry that register after a timeout in
            // this connection; a late power reply cannot match a speed request.
            if sample.register != self.profile.speedRegister && self.wire == nil {
                self.polling.markUnavailable(sample.register)
                if sample.register == self.profile.powerRegister { self.powerDisabled = true }
                self.marker("auxiliaryUnavailable", "register=\(sample.register);timeout"); self.schedulePoll(immediate: true); return
            }
            self.readError = true
            guard self.checkStreamHealth() else { return }
            if sample.stage == "benchmarkValidation" { self.resumePreparation = false }
            if sample.stage == "rideValidation" { self.resumePreparation = true }
            if (sample.stage == "validation" || sample.stage == "rideValidation" || sample.stage == "benchmarkValidation"), self.recoverLink(reason: "speedValidationTimeout") { return }
            // Never retry the same register inside a timed-out session. On an
            // elevated rate only, try one NEW authenticated session at the
            // previously stable rate; no credential write is allowed here.
            if self.phase == .benchmarking && self.savedHz != nil && !self.rateRecoveryUsed,
               self.peer != nil {
                let rate = sample.targetHz
                self.syncPollingResults()
                if let lower = self.polling.results.filter({$0.kind == "sweep" && $0.summary.stable && $0.summary.targetHz < rate}).map({$0.summary.targetHz}).max() {
                    self.savedHz = lower; self.evidence?.selectedHz = lower
                }
                self.marker("rateFallback", "timeoutAt\(rate)")
                self.rateRecoveryUsed = true; self.recoveryAfterRateFailure = true; let reconnects=(self.evidence?.reconnects ?? 0)+1; self.evidence?.reconnects=reconnects
                self.ticker?.invalidate(); self.ticker = nil; self.sensors.stop(); SpeedReferenceCollector.shared.stop()
                self.restartSelectedLink(message: "正在恢复到上一稳定频率…")
                return
            }
            if let item = self.peer, self.recoverRideLink(item, reason: "timeout") { return }
            self.fail("原厂车速回应超时，本轮数据已保留。", reason: "readTimeout")
        }
    }
    private func receiveRead(_ frame: VehicleBLEFrame, received: Double, first: Double, wireSerial: UInt16) {
        guard frame.src==profile.board,frame.dst==profile.phone,profile.permitsRead(frame.index),profile.replyCommands.contains(frame.command) else {recordUnmatched(frame,received:received,reason:"unexpectedEnvelope");return}
        guard responseAssociation.observe(wireSerial) else { recordUnmatched(frame,received:received,reason:"duplicateWireCounter");return }
        guard var sample = pending, let submitted = sample.submittedUptime, received >= submitted,first >= submitted else {
            recordUnmatched(frame, received: received, reason: "lateOrNoCurrentSubmittedRead"); return
        }
        sample.associationConfidence="localUnconfirmed"
        guard frame.src == profile.board, frame.dst == profile.phone, frame.index == sample.register else {
            recordUnmatched(frame, received: received, reason: "unexpectedSourceOrRegister"); return
        }
        guard profile.replyCommands.contains(frame.command) else {
            recordUnmatched(frame, received: received, reason: "unexpectedReplyCommand"); return
        }
        let raw = Array(frame.payload)
        sample.receivedUptime = received; sample.handledUptime = Self.now; sample.firstNotificationUptime = first; sample.wireCounter = wireSerial; sample.wireGeneration = responseAssociation.generation; sample.source = frame.src; sample.destination = frame.dst; sample.command = frame.command; sample.raw = raw.count == Int(profile.readLength) ? raw : []
        guard let value = profile.decode(source: frame.src, destination: frame.dst, command: frame.command,
            register: frame.index, payload: raw, expectedRegister: sample.register, replyCommand: lockedReplies[sample.register]) else {
            sample.result = "invalidReply"; let retained = append(sample); pending = nil
            if sample.register == profile.speedRegister { if !rideHasStarted || (sample.stage == "ride" && received <= rideStart + plannedRideSeconds) { liveVehicle.record(sample: received, received: received, usable: false, retained: retained) } }
            else if sample.register == profile.powerRegister { livePower.record(sample: received, received: received, usable: false, retained: retained) }
            if sample.register != profile.speedRegister {
                deadline?.cancel(); polling.markUnavailable(sample.register)
                if sample.register == profile.powerRegister { powerDisabled = true }
                marker("auxiliaryUnavailable", "register=\(sample.register);invalidReply"); schedulePoll(immediate: true); return
            }
            readError = true
            fail("车辆返回的速度格式与当前协议不匹配。", reason: "invalidReply"); return
        }
        deadline?.cancel(); pending = nil; lockedReplies[sample.register] = frame.command; if sample.register == profile.speedRegister { evidence?.replyCommand = frame.command }
        sample.value = value; sample.result = "accepted"; let retained = append(sample)
        if sample.register==profile.speedRegister { if !telemetryReady { recordProof("telemetryVerified") }; telemetryReady=true }
        if diagnosticWithoutRaw && connectionOnly && ["validation","revalidation"].contains(sample.stage) {
            // A diagnostic read is not a durable sample. Permit the independent
            // connection/credential proof but never enter the capture journey.
            closeWindow(at: Self.now)
            captureReady = false
            advanceAfterRead(sample, value:value, received:received, retained:false)
            return
        }
        guard retained else {captureReady=false;stop(reason:"streamAdmissionFailure",message:"已收到车辆数据，但采集写入队列不可用；本轮已停止。",failed:true);return}
        guard checkStreamHealth() else {return}
        if ["validation","revalidation","benchmarkValidation","rideValidation"].contains(sample.stage) {
            closeWindow(at:Self.now)
            guard let recorder = streamRecorder else {
                stop(reason:"streamReadinessFailed",message:"缺少采集文件，已停止本轮。",failed:true); return
            }
            captureReady = false
            let ticket = epoch, run = runToken, observation = sample
            readinessJob = Task { [weak self] in
                let ok = await Task.detached(priority:.utility) {
                    do { try recorder.flush(); return recorder.metrics().durableCounts["VehicleSpeed",default:0] > 0 }
                    catch { return false }
                }.value
                guard let self, !Task.isCancelled, self.runToken == run, self.epoch == ticket,
                      !self.stopRequested, self.handshake == .verified else { return }
                self.readinessJob = nil
                guard ok, self.checkStreamHealth() else {
                    self.stop(reason:"streamReadinessFailed",message:"车速已收到，文件尚未确认写入。",failed:true); return
                }
                self.captureReady = true; self.recordProof("captureHealthy"); self.marker("captureReady","freshTelemetry;durableBarrierPassed")
                self.advanceAfterRead(observation,value:value,received:received,retained:retained)
            }
            return
        }
        advanceAfterRead(sample,value:value,received:received,retained:retained)
    }
    private func advanceAfterRead(_ sample:SpeedReadObservation,value:Double,received:Double,retained:Bool) {
        if sample.register != profile.speedRegister { auxiliaryValues[sample.register] = value }
        // Live retention is admission to the queue, not fsync. The manifest
        // independently counts durable records.
        if sample.register == profile.speedRegister {
            if !rideHasStarted || (sample.stage == "ride" && received <= rideStart + plannedRideSeconds) { liveVehicle.record(sample: received, received: received, usable: true, retained: retained, value: value) }
            if retained { observedSpeed = value; observedSpeedCount += 1; lastReceivedUptime = received; if !rideHasStarted || sample.stage == "ride" { liveLatency = sample.latencyMS } }
            else if diagnosticWithoutRaw && connectionOnly { observedSpeed = value; lastReceivedUptime = received }
        } else if sample.register == profile.powerRegister { livePower.record(sample: received, received: received, usable: true, retained: retained, value: value) }
        if sample.stage == "benchmarkValidation" {
            resumePreparation = nil; linkRecoveries = 0
            linkStep = 5; latestSpeed = observedSpeed; speedCount = observedSpeedCount
            startBenchmarkCapture(); return
        }
        if sample.stage == "rideValidation" {
            resumePreparation = nil; preparingRide = false; linkRecoveries = 0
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
                    if Self.now-rideStart >= plannedRideSeconds { stop(reason: "completed", message: "采集结束，正在保存。", completed: true); return }
                    guard polling.resumeAfterDisconnect(now:Self.now,linkID:epoch,rate:savedHz ?? 5,riding:true) else { fail("无法确认恢复会话。",reason:"invalidRecoverySession"); return }
                    alignPollingWindow(); set(.riding, "已恢复采集，请继续正常骑行。")
                    startTicker(); schedulePoll(immediate: true); return
                }
                guard polling.resumeAfterDisconnect(now:Self.now,linkID:epoch,rate:savedHz ?? 5,riding:false) else { fail("无法确认恢复会话。",reason:"invalidRecoverySession"); return }
                alignPollingWindow(); sensors.start(); SpeedReferenceCollector.shared.start(); set(.benchmarking,"连接已恢复，正在复验稳定频率。请继续停车。")
                startTicker(); schedulePoll(immediate:true)
            } else {
                // A successful first AUTH is not proof that its key survives a
                // clean reconnect. Verify once after fresh pairing or migration.
                if !reuseProofInProgress && target?.reuseVerified != true && target != nil {
                    reuseProofInProgress = true
                    marker("durableAuthorization", "firstSpeedVerified;reconnectAndReloadKeychain")
                    restartSelectedLink(message: "授权已保存，正在自动复验长期连接…")
                    return
                }
                if var record = target {
                    record.reuseVerified = true; record.conservativeTransport = conservative; record.transportPolicyVersion = 2; record.acknowledgedTransport = writeWithResponse
                    do { try persistRemembered(record) }
                    catch { fail("无法保存长期授权状态，已保留原凭据。", reason: "identitySaveFailed"); return }
                    target = record; lastValidatedTarget = record
                }
                reuseProofInProgress = false; pairedThisRun = false; durableAuthorizationVerified = true
                retryNeedsPair = false; authRetries = 0
                recordProof("durableReuseVerified")
                guard recordLifecycle("connection_verified") else { return }
                marker("durableAuthorization", "reusedKeyVerifiedBySpeedReply")
                if let resume = resumePreparation {
                    resumePreparation = nil; set(.ready, "连接已恢复，正在继续准备采集。")
                    prepareSensors(forRide: resume); return
                }
                linkRecoveries = 0
                if returnToRideReady {
                    returnToRideReady = false
                    set(.rideReady, "车辆已重新连接，停车测试保留，可点击下一步。")
                    arm(90) { [weak self] in self?.stop(reason: "rideNotStarted", message: "已保存停车测速记录。") }
                    return
                }
                set(.ready, diagnosticWithoutRaw ? "长期授权及车速已验证；原始文件不可用，不能开始采集。请检查存储后新建一轮。" : "长期授权已验证，已读取原厂车速。点击下一步即可。"); TraceUXFeedback.saved()
                checkpointIfDue(force: true)
                if continueAfterValidation { continueAfterValidation = false; beginBenchmark() }
                else { arm(90) { [weak self] in self?.stop(reason: "readyTimeout", message: "等待结束，已释放车辆连接，授权仍保留。可直接重新连接。", failed: true) } }
            }
            return
        }
        if collecting { schedulePoll() }
    }
    private func recordUnmatched(_ frame: VehicleBLEFrame, received: Double, reason: String) {
        guard profile.permitsRead(frame.index), evidence != nil else { return }
        marker("unmatchedResponse","reason=\(reason);register=\(frame.index);payloadOmitted")
        if (evidence?.unmatched?.count ?? 0) < 512 {
            let safe = SpeedPacketPrivacyPolicy.exposesPayload(authenticated:handshake == .verified,source:frame.src,destination:frame.dst,
                command:frame.command,register:frame.index,payloadBytes:frame.payload.count,profile:profile)
            evidence?.unmatched?.append(.init(uptime: received, source: frame.src, destination: frame.dst, command: frame.command, register: frame.index, payloadBytes: frame.payload.count, rawPrefix: safe ? Array(frame.payload) : [], reason: safe ? reason : reason+";payloadRedacted"))
        } else { let count=(evidence?.omittedUnmatched ?? 0)+1; evidence?.omittedUnmatched=count }
    }
    private var lockedReplies: [UInt8: UInt8] = [:]
    @discardableResult private func append(_ sample: SpeedReadObservation) -> Bool {
        polling.complete(sample,at:Self.now)
        guard evidence != nil else { return false }
        let queued = streamRecorder?.append(sample.register == profile.speedRegister ? "VehicleSpeed" : "VehicleAuxiliary",sample) ?? false
        let timingQueued = streamRecorder?.append("BluetoothTiming",sample) ?? false
        if evidence!.reads.count < 24000 { evidence!.reads.append(sample) }
        else { evidence!.omittedReads += 1 }
        return queued && timingQueued
    }
    func continueToSpeed() {
        guard !clearingCredentials, captureReady, telemetryReady, connectionOnly, phase == .ready, handshake == .verified, claimed, let selected else { return }
        guard recordLifecycle("capture_mode_changed",mode:"speed") else { return }
        connectionOnly = false; evidence?.captureMode="speed"; continueAfterValidation = true; deadline?.cancel(); deadline = nil
        guard evidence != nil, streamRecorder != nil else {
            fail("连接诊断记录不可用，请重新连接。", reason: "streamSetupFailed"); return
        }
        // Preserve the session, request IDs, recorder and handshake evidence.
        evidence?.vehicleModel = selected.model; evidence?.advertisedVersion = selected.version
        beginLiveWindow(at: Self.now); marker("reuseVerifiedLink", "sameSessionAndRecorder")
        linkStep = 4; set(.connecting, "已复用车辆连接，正在验证本轮车速…")
        do { try validateSpeed(stage: "validation") }
        catch { fail("速度通道未就绪，本轮已保存。", reason: "validationFailed") }
    }
    @discardableResult private func recordLifecycle(_ event:String, mode:String? = nil) -> Bool {
        if diagnosticWithoutRaw && connectionOnly && streamRecorder == nil { return true }
        if streamRecorder?.lifecycle(event, mode:mode, uptime:Self.now) == true { return true }
        if !stopRequested { stop(reason:"lifecycleWriteFailed",message:"采集阶段记录未保存，已停止本轮。",failed:true) }
        return false
    }
    private func startStreamRecorder(useSaved:Bool) {
        guard let evidence else { return }
        let id = evidence.id, root = StudioStorage.applicationSupport
        let metadata = SpeedSessionMetadata(sessionID:id,captureBuild:evidence.captureBuild ?? "0.9.80-B108",
            createdEpoch:evidence.createdEpoch,startUptime:evidence.startUptime,mode:connectionOnly ? "connectionOnly" : "speed")
        setupJob = Task {
            do {
                let recorder = try await Task.detached(priority:.utility) {
                    try SpeedStreamRecorder(root:root,sessionID:id,metadata:metadata)
                }.value
                guard runToken == id else { return }
                setupJob = nil
                streamRecorder = recorder; transport.attachRecorder(recorder); sensors.attachRecorder(recorder)
                SpeedReferenceCollector.shared.attachRecorder(recorder)
                if let request = stopAfterSetup {
                    stopAfterSetup = nil
                    recordLifecycle("session_started",mode:metadata.mode)
                    stop(reason:request.reason,message:request.message,failed:request.failed,completed:request.completed)
                } else { recorderPrepared(useSaved:useSaved) }
            } catch {
                guard runToken == id else { return }
                setupJob = nil
                if let request = stopAfterSetup {
                    stopAfterSetup = nil
                    stop(reason:request.reason,message:request.message,failed:request.failed,completed:request.completed)
                } else if connectionOnly {
                    diagnosticWithoutRaw = true; self.evidence?.diagnosticWithoutRaw = true
                    marker("storageUnavailable", "connectionOnly;noRawCapture;captureNotReady")
                    recorderPrepared(useSaved: useSaved)
                } else {
                    fail("无法建立采集文件，请检查手机空间后重试。",reason:"streamSetupFailed")
                }
            }
        }
    }
    func beginBenchmark() {
        guard !clearingCredentials, captureReady, telemetryReady, phase == .ready, handshake == .verified, !connectionOnly, evidence != nil else { return }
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
                default: gpsStatus = ready.gpsReady ? "样本就绪，质量待复核" : "等待精度合适的定位"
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
            resumePreparation = true
            linkStep = 4; set(.connecting, "正在确认原厂车速，请继续停车。")
            do { try validateSpeed(stage: "rideValidation") }
            catch { if !recoverLink(reason: "rideValidationFailed") { fail("车辆速度通道已中断，已保存停车测试。", reason: "rideValidationFailed") } }
            return
        }
        // The user may have waited on the ready screen; verify a fresh speed
        // response after sensor warmup before starting the frequency sweep.
        resumePreparation = false
        set(.connecting, "正在确认原厂车速，请保持停车。")
        do { try validateSpeed(stage: "benchmarkValidation") }
        catch { if !recoverLink(reason: "benchmarkValidationFailed") { fail("车辆速度通道已中断，记录已保存。", reason: "benchmarkValidationFailed") } }
    }
    private func startBenchmarkCapture() {
        guard recordLifecycle("speed_capture_started",mode:"speed") else { return }
        rateIndex = 0; savedHz = nil; progress = 0; beginLiveWindow(at: Self.now); set(.benchmarking, "自动测量原厂车速读取性能，请保持停车。")
        polling.begin(now:Self.now,linkID:epoch); recordedPollingResults = 0; stageStart = Self.now; stageReadsStart = evidence?.reads.count ?? 0
        rateLabel = polling.stageLabel; alignPollingWindow(); schedulePoll(immediate:true); startTicker()
    }
    private func openWindow(stage:String,rate:Int,at start:Double,now:Double) {
        if let w=activeWindow,w.stage==stage,w.targetHz==rate,w.linkID==epoch,w.uptime==start {return}
        closeWindow(at:now)
        let w=SpeedCaptureWindow(windowID:UUID(),linkID:epoch,stage:stage,targetHz:rate,event:"speedWindowBegin",uptime:min(now,start))
        activeWindow=w;_=streamRecorder?.append("BluetoothTiming",w)
    }
    private func closeWindow(at now:Double,outcome:String = "completed") {
        if let w=activeWindow { _=streamRecorder?.append("BluetoothTiming",w.ended(at:now,outcome:outcome));activeWindow=nil }
    }
    private func syncPollingResults() {
        while recordedPollingResults < polling.results.count {
            let result = polling.results[recordedPollingResults]; recordedPollingResults += 1
            closeWindow(at:result.ended,outcome:polling.mode == .failed ? "failed" : "completed")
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
        let action = polling.next(now:Self.now); syncPollingResults(); alignPollingWindow()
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
        guard captureReady, telemetryReady, phase == .rideReady, handshake == .verified, savedHz != nil else { return }
        sensorRetries = 0; TraceUXFeedback.step(); prepareSensors(forRide: true)
    }
    private func startRideCapture() {
        sensors.enterRide(); rideStart = Self.now; polling.beginRide(now:rideStart,linkID:epoch,rate:savedHz ?? 5,duration:selectedRideDuration); beginLiveWindow(at: rideStart); rideHasStarted = true; evidence?.targetRideEndUptime = rideStart + plannedRideSeconds; lastPower = -100; progress = 0; rideSecondsLeft = selectedRideDuration
        alignPollingWindow()
        set(.riding, "现在可以正常骑行。无需操作手机，计划采集 \(selectedRideDuration/60) 分钟；安全时再停车查看。")
        rateLabel = "原厂车速 + GPS + IMU"; marker("rideStart"); marker("rideEnvironment", "thermal=\(ProcessInfo.processInfo.thermalState.rawValue);lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)"); startTicker(); schedulePoll(immediate: true)
        // Independent from BLE request deadlines or reconnect epoch.
        rideDeadline?.cancel(); let token = runToken
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.runToken == token, !self.stopRequested else { return }
            self.stop(reason: "completed", message: "采集时间结束，正在保存证据。", completed: true)
        }; rideDeadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+plannedRideSeconds, execute: work)
    }
    @discardableResult private func recoverRideLink(_ item: CBPeripheral, reason: String) -> Bool {
        guard phase == .riding, !phoneOnlyRide, let current = savedHz,
              let rate = SpeedRunPolicy.recoveryRate(current: current, rates: evidence?.rates ?? [], elapsed: Self.now-rideStart, alreadyUsed: rideRecoveryUsed, duration:plannedRideSeconds) else { return false }
        rideRecoveryUsed = true; recoveringRide = true; recoveryAfterRateFailure = true; savedHz = rate
        let reconnects=(evidence?.reconnects ?? 0)+1; evidence?.reconnects=reconnects
        marker("rideRecovery", "\(reason);resumeRate=\(rate)")
        powerDisabled = true; latestSpeed = nil; observedSpeed = nil; lastReceivedUptime = nil; liveVehicle.invalidateFreshness(); livePower.invalidateFreshness(); liveLatency = nil
        set(.connecting, "正在自动恢复车速采集，无需操作手机。")
        refreshLive(at: Self.now)
        restartSelectedLink(message: "正在自动恢复车速采集，无需操作手机。")
        startTicker(); return true
    }
    // Do not let a healthy-looking timer continue after the raw file writer has
    // already lost records. Stop producers and preserve memory/file evidence.
    @discardableResult private func checkStreamHealth() -> Bool {
        guard !stopRequested else { return false }
        if diagnosticWithoutRaw && connectionOnly && streamRecorder == nil { captureReady = false; return true }
        guard let metrics=streamRecorder?.metrics() else {captureReady=false;return false}
        guard !metrics.captureHealthy(now:Self.now) else { return true }
        captureReady=false
        marker("streamStorageInterrupted","errors=\(metrics.errors);dropped=\(metrics.dropped)")
        stop(reason:"streamStorageFailure",message:"采集文件写入失败或处理过载，已停止并保留已有数据。请检查存储空间后重试。",failed:true)
        return false
    }
    private func startHealthTicker() {
        healthTicker?.invalidate();let token=runToken
        let t=Timer(timeInterval:1,repeats:true) { [weak self] _ in MainActor.assumeIsolated {
            guard let self,self.runToken==token,self.claimed,!self.stopRequested else {return}
            guard self.checkStreamHealth() else {return}
            self.streamMetrics=self.streamRecorder?.metrics() ?? .init()
            if Int(Self.now)%5==0 {
                self.marker("processHealth",self.processHealth(at:Self.now))
                let m = self.streamMetrics
                let p95 = m.queueWaitP95MS.map { String($0) } ?? "unknown"
                let p99 = m.queueWaitP99MS.map { String($0) } ?? "unknown"
                self.marker("captureHealth",[
                    "pending=\(m.pending)", "peak=\(m.peakPending ?? 0)", "maxFlushMS=\(m.maxFlushMS ?? 0)",
                    "oldestPendingMS=\(m.oldestPendingAgeMS ?? 0)", "pendingByteUpperBound=\(m.pendingByteUpperBound ?? 0)",
                    "encodedPendingBytes=\(m.encodedPendingBytes ?? 0)", "peakEncodedPendingBytes=\(m.peakEncodedPendingBytes ?? 0)",
                    "waitP95MS=\(p95)", "waitP99MS=\(p99)", "thermal=\(ProcessInfo.processInfo.thermalState.rawValue)",
                    "lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)"].joined(separator:";"))
            }
        } };healthTicker=t;RunLoop.main.add(t,forMode:.common)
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
                else { self.progress = min(0.99, (Self.now-self.rideStart)/self.plannedRideSeconds); self.rideSecondsLeft = SpeedRunPolicy.remainingRideSeconds(start: self.rideStart, now: Self.now, duration:self.plannedRideSeconds) }
            }
        }; ticker = timer; RunLoop.main.add(timer, forMode: .common)
    }
    private func arm(_ seconds: Double, _ action: @escaping () -> Void) {
        deadline?.cancel(); let ticket = epoch; let generation = UUID(); deadlineGeneration = generation
        let work = DispatchWorkItem { [weak self] in guard let self, self.epoch == ticket, self.deadlineGeneration == generation, !self.stopRequested else { return }; self.deadline = nil; action() }
        deadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+seconds, execute: work)
    }
    private func resetProtocol() {
        readinessJob?.cancel(); readinessJob = nil
        closeWindow(at:Self.now,outcome:"interrupted");sessionAuthenticated=false;captureReady=false;telemetryReady=false;responseAssociation = .init();linkStep = 0; pairingWait = nil; pairingSecondsLeft = 0; subscriptionRefreshPending = false
        deadline?.cancel(); deadline = nil; deadlineGeneration = UUID(); handshakeRetry = nil; writeWork?.cancel(); writeWork = nil; pollWork?.cancel(); pollWork = nil
        wire = nil; wireOffset = 0; writeWaiting = false; deferredFrames = []; lockedReplies = [:]; handshake = .none; transport.reset()
        tx = nil; rx = nil; authParameter = nil; serial = nil; currentKey = nil; candidatesKeys = []; authCandidatesAtPre = []; authSubmitted = false; previouslyConfirmedKey = nil
    }
    private func releasePeer(then continuation: @escaping () -> Void) {
        // A stop during an in-flight release replaces its continuation, not the
        // radio transaction. Preserve the existing disconnect callback ownership.
        if nextAfterDisconnect != nil { nextAfterDisconnect = continuation; return }
        // Do not start a second connection until system reports disconnect.
        resetProtocol(); epoch = UUID(); if let central { transport.withIO { central.stopScan() } }; nextAfterDisconnect = continuation; disconnectChecks = 0
        guard let item = peer, let central else { finishRelease(); return }
        // Cancel even if the reported state is disconnected: an outstanding
        // asynchronous local connect request must not survive this session.
        let alreadyDisconnected = transport.peripheralState(item) == .disconnected
        transport.detach(item); transport.withIO { central.cancelPeripheralConnection(item) }
        if alreadyDisconnected { finishRelease(); return }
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
                    // CoreBluetooth cancellation is local; a physical link can
                    // remain active. Retire this manager and invalidate its
                    // delegates instead of blocking forever on a missing callback.
                    // No further writes use the retired manager or epoch.
                    self.marker("localReleaseUnconfirmed", "retireOldManager;physicalLinkNotAssertedDisconnected")
                    self.transport.detach(self.peer); self.transport.detach(self.central)
                    self.central = nil; self.peripherals.removeAll()
                    self.finishRelease()
                }
            }
        }; deadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+2, execute: work)
    }
    private func finishRelease() {
        deadline?.cancel(); deadline = nil; transport.detach(peer); peer = nil
        let completion = nextAfterDisconnect; nextAfterDisconnect = nil; completion?()
    }
    private func fail(_ message: String, reason: String) {
        // SET/P timeout and interrupted setup are distinct from a rejected AUTH.
        // Keep the candidate; expose explicit resume/replacement once saved.
        if !rideHasStarted, !recoveryAfterRateFailure, !reuseProofInProgress,
           reason != "systemPairingRemoved", (handshake == .pair || reason == "ownerDecisionTimeout" || reason == "pendingCandidateMissing") {
            retryNeedsPair = lastValidatedTarget != nil
            recommendOwnerAuthorization = retryNeedsPair && pendingDraftAvailable
            marker("setupRecoveryAvailable", "candidateRetained;ownerDecisionRequired")
        }
        pairingRecovery.cancel()
        // Preserve the independent sensor experiment if a vehicle link cannot
        // be recovered. No further reads, pairing or reconnects in this run.
        if !stopRequested, !phoneOnlyRide, SpeedRunPolicy.canContinuePhoneOnly(rideStarted: rideHasStarted, elapsed: Self.now-rideStart, duration:plannedRideSeconds) {
            transport.quiesce();closeWindow(at:Self.now,outcome:"interrupted");captureReady=false;telemetryReady=false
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
        if setupJob != nil {
            if stopAfterSetup == nil { stopAfterSetup = (reason,message,failed,completed) }
            return
        }
        if reason != "localCredentialsCleanup" && reason != "systemPairingRemoved" && reason != "identityMismatch" && reason != "unsupportedProfile" {
            restoreDraftRecoveryOffer()
            if !failed, recommendOwnerAuthorization, retryNeedsPair, pendingDraftAvailable,
               ["background","viewLeft","operatorStopped"].contains(reason) {
                connectionFailureHint = "授权已中断，待确认候选已保留；停车后可继续同一份授权。"
            }
        }
        pairingRecovery.cancel(); stopRequested = true; finishMessage = message; transport.quiesce(); durableAuthorizationVerified = false;captureReady=false;telemetryReady=false;healthTicker?.invalidate();healthTicker=nil
        if failed && !rideHasStarted { failureStep = guidanceStep; connectionFailureHint = message }
        rideDeadline?.cancel(); rideDeadline = nil
        if let originalIdleTimer { UIApplication.shared.isIdleTimerDisabled = originalIdleTimer; self.originalIdleTimer = nil }
        ticker?.invalidate(); ticker = nil; sensors.stop(); SpeedReferenceCollector.shared.stop()
        if failed { TraceUXFeedback.issue() }
        if var sample = pending { sample.result = "cancelled"; append(sample); pending = nil }
        speedCount = observedSpeedCount; latestSpeed = nil; motionCount = sensors.motionCount; gpsCount = sensors.locationCount; refreshLive(at: Self.now)
        syncPollingResults();closeWindow(at:Self.now,outcome:completed ? "completed" : failed ? "failed" : "interrupted")
        if !completed { recordLifecycle("capture_interrupted") }
        recordLifecycle("session_finalized",mode:connectionOnly ? "connectionOnly" : "speed")
        marker("stop", reason); if var value = evidence {
            sensors.populate(&value)
            value.externalReference = SpeedReferenceCollector.shared.summary
            value.closeEvidence(at: Self.now, epoch: Date().timeIntervalSince1970, reason: completed && !phoneOnlyRide ? "completed" : (completed ? "phoneOnlyCompleted" : reason))
            finishedReport = value; reportIncomplete = value.incomplete
            if value.hasIncompleteSpeedPreview && value.rideSummary != nil {
                resultHint = "骑行记录已保留；摘要只含部分样本，请导出 ZIP 进行全量统计。"
            } else if let q = value.quality, value.rideSummary != nil {
                resultHint = "骑行摘要 · 原厂车速 \(q.speedReplies) 条 · GPS \(q.gpsFreshUnique) 条 · IMU \(q.imuFreshUnique) 条"
                if let coverage = value.coverage, coverage.gpsCalibrationSamples < q.gpsFreshUnique { resultHint += " · 部分 GPS 精度不足" }
                if q.lowSpeedOnly { resultHint += " · 较高速度区间证据不足（不必为测试加速）" }
            } else { resultHint = connectionFailureHint.isEmpty ? "停车及连接证据已保留 · 未完成骑行测试" : "本轮未进入骑行采集，已保留故障诊断。" }
        }
        canRetry = false; set(finishedReport == nil ? (failed ? .failed : .finished) : .saving, message)
        releasePeer { [weak self] in
            guard let self else { return }; if !self.radioWait { self.transport.detach(self.central); self.central = nil }; self.claimed = false; self.gattObserver = nil
            if self.finishedReport == nil { self.canRetry = failed || reason == "readyTimeout"; self.set((failed || reason == "readyTimeout") ? .failed : .finished, message) }
            self.finishCredentialCleanupIfReady()
        }
        if finishedReport != nil { saveEvidence() }
    }
    /// Explicit local-only deletion. A stale confirmation never deletes a
    /// different vehicle, and an active acquisition cannot enter this path.
    func clearLocalCredentials(for id: UUID) {
        guard canManageCredentials, let target = credentialTarget, target.id == id else { return }
        beginCredentialCleanup(.vehicle(target))
    }
    func clearAllLocalCredentials() {
        guard canManageCredentials else { return }
        beginCredentialCleanup(.all)
    }
    private func beginCredentialCleanup(_ operation: CredentialCleanup) {
        credentialCleanup = operation; clearingCredentials = true; credentialsCleared = false
        credentialCleanupMessage = "正在结束连接并保留本轮记录，随后清除本机凭据…"
        if claimed {
            stop(reason: "localCredentialsCleanup", message: "正在结束连接并保存已有记录…")
        } else {
            stopRequested = true; transport.quiesce(); sensors.stop(); SpeedReferenceCollector.shared.stop()
            releasePeer { [weak self] in
                guard let self else { return }
                if !self.radioWait { self.transport.detach(self.central); self.central = nil }; self.claimed = false; self.gattObserver = nil
                self.finishCredentialCleanupIfReady()
            }
        }
    }
    private func finishCredentialCleanupIfReady() {
        // Both the real disconnect and the immutable export must complete.
        // Save failure leaves the operation pending while the normal retry
        // export button remains usable; no key is deleted on that failure.
        guard clearingCredentials, let operation = credentialCleanup, !claimed,
              nextAfterDisconnect == nil, !saving,
              finishedReport == nil || exportURL != nil else { return }
        transport.quiesce(); resetProtocol(); epoch = UUID()
        transport.attachRecorder(nil); sensors.attachRecorder(nil)
        selected = nil; target = nil; lastValidatedTarget = nil; retryTarget = nil; peer = nil; peripherals = [:]; scanEvidence = [:]; candidates = []
        latestSpeed = nil; observedSpeed = nil; lastReceivedUptime = nil; vehicleName = ""
        liveVehicle.invalidateFreshness(); livePower.invalidateFreshness(); liveLatency = nil
        retryNeedsPair = false; unacknowledgedDraftOnly = false; recommendOwnerAuthorization = false; forcePairPrompt = false; pairingRecovery.cancel(); pendingDraftAvailable = false; resumeDraftPrompt = false; continueAfterValidation = false
        do {
            switch operation {
            case .vehicle(let target):
                failedCleanupTarget = target
                try store.remove(for: target.id)
                if try loadRemembered()?.account == target.id {
                    UserDefaults.standard.removeObject(forKey: rememberedKey)
                    try store.removeRememberedIdentity()
                }
            case .all:
                try store.removeAll()
                UserDefaults.standard.removeObject(forKey: rememberedKey)
            }
            failedCleanupTarget = nil; credentialCleanup = nil; clearingCredentials = false; credentialsCleared = true
            credentialCleanupMessage = "已结束连接并清除所选本机车辆凭据。采集记录已保留；下次连接需要重新授权。"
            set(.finished, "本机连接与凭据已清理。")
            TraceUXFeedback.saved()
        } catch {
            credentialCleanup = nil; clearingCredentials = false; credentialsCleared = false
            credentialCleanupMessage = "连接已结束，但凭据未能清除。请解锁 iPhone 后再次点清理；本机车辆记忆仍保留。"
            if finishedReport == nil { set(.failed, "本机凭据尚未清除。") }
            TraceUXFeedback.issue()
        }
    }
    func retry() { guard !claimed, !saving, !checkingExport, !clearingCredentials else { return }; retryTarget = lastValidatedTarget; let mode = connectionOnly; begin(connectionOnly: mode) }
    func retryPairing() {
        guard offersRepair, !checkingExport, !clearingCredentials else { return }
        retryTarget = lastValidatedTarget; let mode = connectionOnly; begin(connectionOnly: mode, forceRepair: true)
    }
    func chooseOther() { guard !claimed, !saving else { return }; retryTarget = nil; begin(connectionOnly: connectionOnly, useSaved: false) }
    var offersRepair: Bool { retryNeedsPair && !claimed && !saving && !originalNeedsSaving && !checkingExport && !clearingCredentials }
    var prefersRepair: Bool { offersRepair && recommendOwnerAuthorization }
    var offersResumeDraft: Bool { offersRepair && pendingDraftAvailable && pendingAuthorizationTarget() != nil }
    var isResumeDraftDecision: Bool { phase == .needsPairing && resumeDraftPrompt }
    var isReplacementDecision: Bool { phase == .needsPairing && forcePairPrompt }
    var lastConnectionSummary: String? {
        guard let report = finishedReport else { return nil }
        let authenticated = report.authVerified
        let telemetry = report.proofs?["telemetryVerified"] != nil
        let storage = report.proofs?["captureHealthy"] != nil
        return "本轮曾验证：认证 \(authenticated ? "通过" : "未通过") · 车速 \(telemetry ? "通过" : "未通过") · 写盘 \(storage ? "通过" : "未通过")。当前连接已结束。"
    }
    var identityRecoveryNeeded: Bool { finishedReport?.stopReason == "identityMismatch" && !claimed && !saving }
    var publicDiagnosticJSON: String? { finishedReport.flatMap { try? SpeedPublicDiagnostic(report: $0).json() } }
    func retryPendingAuthorization() {
        guard offersResumeDraft else { return }
        guard let record = pendingAuthorizationTarget() else { return }
        retryTarget = record
        begin(connectionOnly: connectionOnly, resumeDraft: true)
    }
    private func endSaveLease() {
        guard saveLease != .invalid else { return }
        let owned = saveLease; saveLease = .invalid; UIApplication.shared.endBackgroundTask(owned)
    }
    private func checkpointIfDue(force: Bool = false) {
        // Extended captures already have periodic durable raw checkpoints. Avoid
        // rewriting a full preview every five seconds throughout a two-hour run.
        let interval = rideHasStarted && plannedRideSeconds > SpeedRunPolicy.rideSeconds ? 120 : SpeedRunPolicy.checkpointInterval
        guard !diagnosticWithoutRaw, !stopRequested, checkpointJob == nil, var snapshot = evidence,
              force || Self.now-lastCheckpointAt >= interval else { return }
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
        let handoffSeal = handedOffRawID == id ? Self.rawSeal(for:id) : nil
        saveJob = Task { [weak self] in
            await checkpoint?.value
            do {
                let result = try await Task.detached(priority: .utility) { [weak self] in
                    var finalReport = report
                    if recorder != nil, finalReport.schema == "SpeedBenchmark-v1", finalReport.captureBuild != nil, finalReport.alignment == nil { finalReport.alignment = SpeedAlignmentReport.calculate(finalReport) }
                    if let recorder { finalReport.streams = try recorder.finish() }
                    else if SpeedStreamArchive.exists(sessionID:id,root:root) { finalReport.streams = try SpeedStreamArchive.recover(sessionID:id,root:root) }
                    await self?.setFinalReport(finalReport)
                    let path = "SessionDiagnostics-v1/speed-" + id.uuidString + ".json"
                    let record: EvidenceCatalog.Record
                    do {
                        try EvidenceCatalog.storeDiagnostic(finalReport, id:id, kind:"speed", applicationSupport:root)
                        let inspected = try EvidenceCatalog.inspect(relativePath:path,root:root,limits:.init())
                        guard inspected.parseStatus == "parsedMetadata", EvidenceCatalog.isExportable(inspected) else { throw EvidenceCatalog.Failure.invalidSelection }
                        record = inspected
                    } catch {
                        let saveError = error
                        // A retry in Records may have already rebuilt a different,
                        // valid summary. Export its verified on-disk version.
                        if let handoffSeal {
                            record = try SpeedStreamArchive.queuedExportRecord(id,root:root,expectedSeal:handoffSeal)
                        } else {
                            if let seal = try? SpeedStreamArchive.verifyRawHandoff(finalReport,root:root) {
                                await self?.didHandOffRaw(id,seal:seal)
                            }
                            throw saveError
                        }
                    }
                    guard record.parseStatus == "parsedMetadata", EvidenceCatalog.isExportable(record) else { throw EvidenceCatalog.Failure.invalidSelection }
                    // Raw manifest and summary have been stored and inspected. Persist the
                    // retry ID before compression; a failed ZIP can be rebuilt in Records.
                    await self?.didCommitOriginal(id)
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
                self.pendingExport(id,enqueued:false)
                self.endSaveLease(); self.saving = false; self.exportURL = result.0; self.progress = 1
                self.reportIncomplete = result.3 || !result.1
                self.checkpointWarning = !result.2
                if !result.1 { self.resultHint += " · 结构检查未通过，保留原件供分析" }
                self.set(.finished, self.preRideFailure ? self.connectionFailureHint : (self.reportIncomplete ? "本轮证据已保存，部分数据需要复核。" : "已完成测速采集")); if self.reportIncomplete { TraceUXFeedback.issue() } else { TraceUXFeedback.saved() }
                self.finishCredentialCleanupIfReady(); self.retryAutomaticRadioIfReady()
                if let resume = self.resumeRecoveredConnection {
                    self.resumeRecoveredConnection = nil
                    if result.1 && result.2 && !self.claimed && !self.clearingCredentials {
                        self.begin(connectionOnly: resume.connectionOnly, useSaved: resume.useSaved, forceRepair: resume.forceRepair, resumeRecovered:true)
                        self.marker("priorRecovery", "verifiedOriginalInRecords;autoConnectionResumed")
                    }
                }
            } catch {
                guard let self, self.finishedReport?.id == id else { return }
                self.endSaveLease(); self.saving = false
                let stored = self.committedReportID == id
                let message = stored ? "本轮原件已保存，ZIP 尚未生成。" : self.handedOffRawID == id
                    ? "原始分段和会话元数据已核验。摘要待恢复，可继续连接或在记录中重建并导出。"
                    : "本轮原件尚未确认完整保存。请保留当前页面，检查存储后重试。"
                TraceUXFeedback.issue(); self.set(.failed,message)
                self.retryAutomaticRadioIfReady()
                if self.clearingCredentials { self.credentialCleanupMessage = "本轮保存或导出尚未完成，凭据还未清除。点下一步重试导出后自动继续清理。" }
            }
        }
    }
    func retireRebuiltExports(paths:Set<String>) {
        for id in Self.pendingExportIDs where paths.contains("SessionDiagnostics-v1/speed-" + id.uuidString + ".json") {
            pendingExport(id,enqueued:false)
        }
    }
    private func didHandOffRaw(_ id:UUID,seal:String) {
        guard finishedReport?.id == id else { return }
        var seals = Self.rawSeals; seals[id.uuidString] = seal
        UserDefaults.standard.set(seals,forKey:Self.rawSealKey)
        handedOffRawID = id; pendingExport(id,enqueued:true)
    }
    private func didCommitOriginal(_ id:UUID) {
        guard finishedReport?.id == id else { return }
        committedReportID = id; pendingExport(id,enqueued:true)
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
                if let id = self.finishedReport?.id { self.pendingExport(id,enqueued:true) }
                TraceUXFeedback.issue(); self.set(.failed, "证据包已变化或损坏，原件保留。点下一步重新生成 ZIP。")
            }
        }
    }
    var needsExportRetry: Bool { phase == .failed && finishedReport != nil && exportURL == nil && !saving }
    func acceptsPeripheral(_ item: CBPeripheral, ticket: UUID) -> Bool { epoch == ticket && item === peer && !stopRequested && nextAfterDisconnect == nil }
    func leave() {
        resumeRecoveredConnection = nil
        pendingProfilePeer = nil; profileConfirmationNeeded = false; radioWait = false; identityWait = false; protectedDataAvailable = false
        if claimed && !stopRequested { stop(reason: "viewLeft", message: "已离开采集页面。") }
    }
}

extension SpeedVehicleConnection {
    func retryAutomaticRadioIfReady() {
        guard !recommendOwnerAuthorization, (radioWait || (identityWait && protectedDataAvailable)), !claimed, !saving, !originalNeedsSaving, !clearingCredentials,
              UIApplication.shared.applicationState == .active,
              UserDefaults.standard.object(forKey:"trace.speed.autoConnectOnLaunch") as? Bool != false,
              Self.automaticEntryStatus == .available else { return }
        if radioWait {
            guard canResumeRememberedConnection else {
                // A different vehicle was being selected/authorized. Do not
                // silently start a new session with the globally saved car.
                radioWait = false; transport.detach(central); central = nil; return
            }
            guard transport.managerState(central) == .poweredOn else { return }
        }
        radioWait = false; identityWait = false; protectedDataAvailable = false
        begin(connectionOnly:connectionOnly)
    }
    func transportStateChanged(_ central: CBCentralManager, state: CBManagerState) {
        guard central === self.central, setupJob == nil else { return }
        if state == .poweredOn && radioWait && !claimed && !saving {
            retryAutomaticRadioIfReady()
            return
        }
        if state != .poweredOn {
            if nextAfterDisconnect != nil && state != .unknown && state != .resetting { finishRelease(); return }
            if (state == .poweredOff || state == .resetting), claimed, !stopRequested, target != nil, !rideHasStarted, !recoveryAfterRateFailure,
               [.scanning,.connecting,.ready,.rideReady,.preparingSensors,.sensorReview].contains(phase) {
                if phase == .preparingSensors || phase == .sensorReview || resumePreparation != nil || preparingRide {
                    resumePreparation = resumePreparation ?? preparingRide; preparingRide = false
                    sensors.stop(); SpeedReferenceCollector.shared.stop(); ticker?.invalidate(); ticker = nil
                } else if phase == .rideReady { returnToRideReady = true }
                if var read = pending { read.result = "linkRecovery"; append(read); pending = nil }
                transport.detach(peer); peer = nil; resetProtocol(); epoch = UUID()
                latestSpeed = nil; liveVehicle.invalidateFreshness(); durableAuthorizationVerified = false; readError = false
                set(.scanning, "等待系统蓝牙恢复，原授权保留…")
                arm(30) { [weak self] in self?.radioWait = true; self?.fail("蓝牙暂不可用，请开启后重试。原授权保留。", reason: "radioUnavailable") }
                return
            }
            if state == .resetting && claimed && phase != .scanning && nextAfterDisconnect == nil { fail("系统蓝牙正在重置，已保存本轮数据。", reason: "radioReset"); return }
            if state == .unauthorized || state == .poweredOff || state == .unsupported { fail("请打开系统蓝牙并允许 Trace 使用蓝牙。", reason: "bluetoothUnavailable") }
            return
        }
        guard claimed, !stopRequested, phase == .scanning else { return }
        let connected = transport.withIO { central.retrieveConnectedPeripherals(withServices: [service]) }
        if let targetID = target?.id ?? selected?.id {
            // System link first, then remembered UUID, then directed scan.
            // Never auto-select a different connected vehicle by signal/name.
            let systemItem = triedDirectedScan ? nil : connected.first { $0.identifier == targetID }
            let item = systemItem ?? (triedDirectedScan ? nil : transport.withIO { central.retrievePeripherals(withIdentifiers: [targetID]).first })
            if let item {
                if let target { selected = .init(id: target.id, name: target.name, signal: 0, model: target.model, version: target.version, serialHint: target.serial) }
                vehicleName = selected?.name ?? ""; evidence?.vehicleModel = selected?.model; evidence?.advertisedVersion = selected?.version
                marker("connectionSource", systemItem != nil ? "systemConnected" : "rememberedUUID")
                connect(item); return
            }
        }
        startScan()
    }
    func transportDiscovered(_ central:CBCentralManager,item:CBPeripheral,manufacturer:Data?,name:String?,connectable:Bool?,signal:Int) {
        guard central === self.central, claimed, !stopRequested, phase == .scanning else { return }
        if scanEvidence[item.identifier] == nil && scanEvidence.count >= 200 { return }
        var discovery = scanEvidence[item.identifier] ?? DiscoveryEvidence()
        discovery.merge(manufacturerData:manufacturer,localName:name,isConnectable:connectable)
        scanEvidence[item.identifier] = discovery
        guard discovery.isEligible, let adv = discovery.advertisement else {
            // A checksum-verified unsupported protocol revokes a previously
            // eligible row (including a system-inventory fallback). Missing or
            // malformed packets alone do not revoke verified evidence.
            if let adv = discovery.advertisement, !adv.canAttemptLocalAuthentication {
                candidates.removeAll { $0.id == item.identifier }
                peripherals.removeValue(forKey: item.identifier)
            }
            return
        }
        let value = Candidate(id: item.identifier, name: discovery.localName, signal: signal,
            model: adv.model, version: adv.protocolVersion, serialHint: adv.rawTLVs.first(where: {$0.type == 1})?.value)
        peripherals[item.identifier] = item
        if let target, value.id == target.id || value.serialHint == target.serial {
            marker("connectionSource", value.id == target.id ? "directedScan" : "serialMatchedNewUUID")
            select(value); return
        }
        if target == nil, let selected, selected.id == value.id { select(value); return }
        guard target == nil, selected == nil else { return }
        if let i = candidates.firstIndex(where: {$0.id == item.identifier}) {
            let old = candidates[i]
            if old.name != value.name || old.model != value.model || old.version != value.version ||
                old.serialHint != value.serialHint || abs(old.signal-value.signal) >= 5 { candidates[i] = value }
        } else if candidates.count < 24 { candidates.append(value) }
    }
    // From Play B146: an explicit system bond error is distinct from silent AUTH.
    private func systemPairingWasRemoved(_ error: Error?) -> Bool {
        #if canImport(CoreBluetooth)
        guard let error else { return false }
        let ns = error as NSError
        return ns.domain == CBErrorDomain && ns.code == CBError.Code.peerRemovedPairingInformation.rawValue
        #else
        return false
        #endif
    }
    private func stopForSystemPairingFailure(_ error: Error?) -> Bool {
        guard systemPairingWasRemoved(error) else { return false }
        retryNeedsPair = false
        marker("systemPairingRemoved", "explicitCoreBluetoothError;appCredentialRetained")
        fail("iOS 报告车辆的系统配对记录已失效。先在系统蓝牙设置重新连接；必要时仅忽略这台车辆后重连。Trace 授权已保留。", reason:"systemPairingRemoved")
        return true
    }
    func centralManager(_ central: CBCentralManager, didConnect item: CBPeripheral) {
        guard central === self.central, item === peer, !stopRequested, nextAfterDisconnect == nil else { return }
        discover(item)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect item: CBPeripheral, error: Error?) {
        guard central === self.central, item === peer else { return }
        if nextAfterDisconnect != nil { finishRelease(); return }
        if stopForSystemPairingFailure(error) { return }
        if let error { let e = error as NSError; marker("systemBLEError", "domain=\(e.domain);code=\(e.code)") }
        transport.detach(item); peer = nil
        if recoverLink(reason: "connectFailed") { return }
        fail("没有连上车辆，已保留原授权和诊断，可重试。", reason: "connectFailed")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral item: CBPeripheral, error: Error?) {
        guard central === self.central, item === peer else { return }
        if nextAfterDisconnect != nil { finishRelease(); return }
        if stopForSystemPairingFailure(error) { return }
        if let error { let e = error as NSError; marker("systemBLEError", "domain=\(e.domain);code=\(e.code)") }
        // A local disconnect callback proves this local connection ended even
        // when another app still holds the underlying physical connection.
        if !rideHasStarted && !recoveryAfterRateFailure && [.scanning,.connecting,.ready,.rideReady,.preparingSensors,.sensorReview].contains(phase) {
            transport.detach(item); peer = nil
            if recoverLink(reason: "disconnected") { return }
        }
        if phase == .riding {
            if var sample = pending { sample.result = "disconnected"; append(sample); pending = nil }
            transport.detach(item); peer = nil
            if recoverRideLink(item, reason: "disconnected") { return }
        }
        fail("车辆蓝牙已断开，本轮已有数据已保留。", reason: "disconnected")
    }
}
extension SpeedVehicleConnection {
    func peripheral(_ item: CBPeripheral, didDiscoverServices error: Error?) {
        guard item === peer, !stopRequested, handshake == .discover else { return }
        if stopForSystemPairingFailure(error) { return }
        let identifier=service
        guard error == nil, let service = transport.withIO({ item.services?.first(where: {$0.uuid == identifier}) }) else { if !recoverLink(reason: "serviceMissing") { fail("此设备未提供已支持的九号服务。", reason: "serviceMissing") }; return }
        let identifiers=[txUUID,rxUUID]; transport.withIO { item.discoverCharacteristics(identifiers, for: service) }
    }
    func peripheral(_ item: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard item === peer, !stopRequested, handshake == .discover else { return }
        if stopForSystemPairingFailure(error) { return }
        let characteristics=transport.withIO { service.characteristics }
        guard error == nil, service.uuid == self.service,
            let write = characteristics?.first(where: {$0.uuid == txUUID}),
            let notify = characteristics?.first(where: {$0.uuid == rxUUID}),
            transport.properties(write).contains(.writeWithoutResponse) || transport.properties(write).contains(.write),
            transport.properties(notify).contains(.notify) || transport.properties(notify).contains(.indicate) else { if !recoverLink(reason: "characteristicMissing") { fail("车辆读写通道不兼容。", reason: "characteristicMissing") }; return }
        tx = write; rx = notify
        let properties = transport.properties(write)
        supportedAcknowledgements=[]
        if properties.contains(.writeWithoutResponse) {supportedAcknowledgements.append(false)}
        if properties.contains(.write) {supportedAcknowledgements.append(true)}
        let unacknowledgedMax = transport.maximumWriteLength(item,withResponse:false) ?? 0
        let acknowledgedMax = transport.maximumWriteLength(item,withResponse:true) ?? 0
        writeWithResponse = !properties.contains(.writeWithoutResponse)
        handshake = .subscribe; linkStep = 2
        transport.configure(tx:write,rx:notify,withResponse:writeWithResponse,conservative:conservative)
        if !rideInProgress { status = "车辆读写通道已找到，正在订阅回包。" }
        evidence?.writeMode = writeWithResponse ? "withResponse" : "withoutResponse"
        evidence?.maximumWriteLength = transport.maximumWriteLength(item,withResponse:writeWithResponse)
        marker("gattReady", "mode=\(writeWithResponse ? "ack" : "noAck");max=\(evidence?.maximumWriteLength ?? 0);maxAck=\(acknowledgedMax);maxNoAck=\(unacknowledgedMax);conservative=\(conservative);appWriteLimitNotATTMTU")
        evidence?.observedRSSI = selected?.signal == 0 ? nil : selected?.signal
        // Refresh the app's subscription even if the system reports an old one.
        subscriptionRefreshPending = transport.notifying(notify)
        let enable = !subscriptionRefreshPending
        transport.withIO { item.setNotifyValue(enable, for: notify) }
    }
    func peripheral(_ item: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard item === peer, characteristic === rx, !stopRequested, nextAfterDisconnect == nil else { return }
        if stopForSystemPairingFailure(error) { return }
        if error == nil && handshake == .subscribe && subscriptionRefreshPending {
            guard !transport.notifying(characteristic) else { return }
            subscriptionRefreshPending = false
            transport.withIO { item.setNotifyValue(true, for: characteristic) }; return
        }
        guard error == nil, transport.notifying(characteristic) else { if !recoverLink(reason: "subscriptionFailed") { fail("车辆通知通道已失效，本轮数据已保存。", reason: "subscriptionFailed") }; return }
        if handshake == .subscribe { linkStep = 3; if !rideInProgress { status = "回包通道已就绪，正在验证车辆身份。" }; startPre() }
    }
    func peripheral(_ item: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if item === peer && invalidatedServices.contains(where: {$0.uuid == self.service}) {
            if !recoverLink(reason: "servicesChanged") { fail("车辆服务已变化，请重新连接。", reason: "servicesChanged") }
        }
    }
}

