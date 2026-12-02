import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

// Pure evidence semantics shared by the app and regression tests. No transport or device access.
// Default personal signing does not request Wi-Fi Information. The opt-in flag
// is only for a separately authorized target with the matching entitlement.
enum WiFiIdentityCapability {
    static let enabled: Bool = {
        #if NBT_WIFI_INFO_ENABLED && !targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }()
}
enum NetworkIdentityStatus: String, Codable, Equatable {
    case suspectedDashboard = "疑似仪表网络（未确认归属）"
    case otherWiFi = "已连接 Wi-Fi（未确认是仪表）"
    case unknownWiFiIdentity = "当前网络身份未知"
    case noIPv4 = "未观察到 Wi-Fi IPv4（热点状态未知）"

    static func classify(localIP: String?, ssid: String?) -> Self {
        guard let localIP, IPv4Syntax.isValid(localIP) else { return .noIPv4 }
        guard let ssid, !ssid.isEmpty else { return .unknownWiFiIdentity }
        let up = ssid.uppercased()
        if up.hasPrefix("DIRECT-") || up.contains("NINEBOT") || up.contains("SEGWAY") || up.hasPrefix("NB-") {
            return .suspectedDashboard
        }
        return .otherWiFi
    }
}

enum IPv4Syntax {
    static func isValid(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } && UInt8($0) != nil }
    }
}
enum WizardStage: String, Codable, Sendable { case baselineStart, baselineDone, userVisible, userMissing, userProjectionSkipped, observationDone, interrupted, logRetained, leftForeground, returnedForeground, reopenedAfterBackground }
enum WizardOutcome: String, Codable { case notRecorded, visible, missing, notTested }
// Reported by the owner, never inferred from Bluetooth advertisements.
enum WizardButtonResult: String, Codable, CaseIterable {
    case notChecked, responded, noResponse
    var title: String { switch self { case .notChecked: return "未测试"; case .responded: return "按键有响应"; case .noResponse: return "按键未响应" } }
}
enum WizardStabilityResult: String, Codable, CaseIterable {
    case notChecked, remainedVisible, interrupted
    var title: String { switch self { case .notChecked: return "未持续观察"; case .remainedVisible: return "观察期间画面正常"; case .interrupted: return "观察期间中断" } }
}
struct WizardUserNotes: Codable, Equatable {
    var buttons: WizardButtonResult = .notChecked
    var stability: WizardStabilityResult = .notChecked
}
enum WizardImportPolicy {
    static func accepts(existing: Int, selected: Int) -> Bool {
        (0...16).contains(existing) && (1...(16)).contains(selected) && selected <= 16 - existing
    }
    static func allSaved(selected: Int, saved: Int, failed: Int, saveError: Bool) -> Bool {
        selected > 0 && selected <= 16 && saved == selected && failed == 0 && !saveError
    }
}
enum WizardNetworkConsistency {
    static func status(startIP: String?, endIP: String?, provisional: NetworkIdentityStatus) -> NetworkIdentityStatus {
        guard startIP == endIP else { return .unknownWiFiIdentity }
        return provisional
    }
}
struct WizardTimelineEvent: Codable, Equatable, Sendable {
    let epochSeconds: Double
    let elapsedSeconds: Double
    let stage: WizardStage
}
// Callback statistics only. No device identifiers or advertisement payloads leave memory.
enum BLEWindowStatus: String, Codable, Sendable {
    case completed, poweredOff, unauthorized, unsupported, notReady, interrupted, simulated
    var title: String {
        switch self {
        case .completed: return "观察完成"
        case .poweredOff: return "蓝牙已关闭"
        case .unauthorized: return "蓝牙权限未授予"
        case .unsupported: return "系统不支持"
        case .notReady: return "蓝牙未就绪"
        case .interrupted: return "观察中断"
        case .simulated: return "模拟测试（非实机）"
        }
    }
}
struct BLESignalSummary: Codable, Equatable, Sendable {
    // Aggregate only; received signal values are not a vehicle identity or link proof.
    var validSamples = 0
    var weakSamples = 0
    var unavailableSamples = 0
    mutating func observe(_ rssi: Int?) {
        if let rssi, (-127...20).contains(rssi) {
            if validSamples < Int.max { validSamples += 1 }
            if rssi <= -85 && weakSamples < Int.max { weakSamples += 1 }
        } else if unavailableSamples < Int.max { unavailableSamples += 1 }
    }
    func consistent(callbacks: Int) -> Bool {
        callbacks >= 0 && validSamples >= 0 && weakSamples >= 0 && unavailableSamples >= 0 &&
        weakSamples <= validSamples && validSamples <= callbacks && unavailableSamples == callbacks - validSamples
    }
}
struct BLEWindowEvidence: Codable, Equatable, Sendable {
    let status: BLEWindowStatus
    let activeSeconds: Double
    let callbacks: Int
    let distinctObserved: Int
    let distinctLimitReached: Bool
    let likelyCandidates: Int
    var signal: BLESignalSummary? = nil
    var isConsistent: Bool {
        activeSeconds.isFinite && (0...3600).contains(activeSeconds) && callbacks >= 0 &&
        (0...256).contains(distinctObserved) && distinctObserved <= callbacks &&
        (0...128).contains(likelyCandidates) && likelyCandidates <= distinctObserved &&
        (signal?.consistent(callbacks: callbacks) ?? true) &&
        (status != .simulated || (activeSeconds == 0 && callbacks == 0 && distinctObserved == 0 && likelyCandidates == 0 && !distinctLimitReached))
    }
}
// Derived evidence quality, not an assertion that the device was connected or all traffic captured.
enum BLEObservationQuality: String, Codable, Sendable {
    case unknown, unavailable, partial, noCallbacks, callbacksObserved, simulation
    var title: String {
        switch self {
        case .unknown: return "旧记录：未核实观察质量"
        case .unavailable: return "本轮蓝牙观察不可用"
        case .partial: return "观察未完整完成"
        case .noCallbacks: return "观察完成，未收到广播回调"
        case .callbacksObserved: return "观察完成，收到广播回调"
        case .simulation: return "模拟结果（非实机）"
        }
    }
    static func assess(_ evidence: BLEWindowEvidence?) -> Self {
        guard let e = evidence, e.isConsistent else { return .unknown }
        switch e.status {
        case .simulated: return .simulation
        case .interrupted: return .partial
        case .completed:
            guard e.activeSeconds.isFinite, e.activeSeconds >= 7.5, e.activeSeconds <= 12 else { return .partial }
            return e.callbacks > 0 ? .callbacksObserved : .noCallbacks
        default: return e.activeSeconds > 0 ? .partial : .unavailable
        }
    }
}
// Centralized check for restored drafts and historical exports. Retain older schema 1 data.
enum WizardCheckpoint {
    static func accepts(step: WizardStep, before: WizardObservation?, after: WizardObservation?, outcome: WizardOutcome,
                        eventCount: Int, logCount: Int, checkCount: Int, omitted: Int,
                        startWall: Double, startUptime: Double) -> Bool {
        guard (0...128).contains(eventCount), (0...16).contains(logCount), (0...logCount).contains(checkCount),
              omitted >= 0, CaptureSession.validWall(startWall), startUptime.isFinite, startUptime >= 0 else { return false }
        if step != .done && logCount != 0 { return false }
        for observation in [before, after].compactMap({ $0 }) {
            guard observation.likelyBroadcastCount >= 0,
                  observation.networkChangedDuringObservation != true || observation.network == .unknownWiFiIdentity else { return false }
            if let evidence = observation.bleWindow {
                guard evidence.isConsistent, observation.likelyBroadcastCount == evidence.likelyCandidates else { return false }
            }
        }
        switch step {
        case .readyBefore, .scanningBefore: return before == nil && after == nil && outcome == .notRecorded
        case .switchToNinebot: return before != nil && after == nil
        case .scanningAfter: return before != nil && after == nil && outcome != .notRecorded
        case .done: return before != nil && after != nil && outcome != .notRecorded
        }
    }
}
struct BLEWindowCounter {
    private var observed = Set<UUID>()
    private var likely = Set<UUID>()
    private(set) var callbacks = 0
    private var limited = false
    private var signal = BLESignalSummary()
    mutating func observe(id: UUID, candidate: Bool, rssi: Int? = nil) {
        guard callbacks < Int.max else { limited = true; return }
        callbacks += 1; signal.observe(rssi)
        if observed.count < 256 { observed.insert(id) }
        else if !observed.contains(id) { limited = true }
        if candidate && observed.contains(id) {
            if likely.count < 128 { likely.insert(id) }
            else if !likely.contains(id) { limited = true }
        }
    }
    func snapshot(status: BLEWindowStatus, seconds: Double) -> BLEWindowEvidence {
        .init(status: status, activeSeconds: seconds.isFinite ? max(0, seconds) : 0,
              callbacks: callbacks, distinctObserved: observed.count, distinctLimitReached: limited, likelyCandidates: likely.count, signal: signal)
    }
}
enum WizardLogStructure: String, Codable, Sendable {
    case validRecords, archiveChecked, empty, corrupt, limited, notInspected, readFailed
    var title: String {
        switch self {
        case .validRecords: return "记录结构有效"
        case .archiveChecked: return "归档容器检查通过（内层日志未核验）"
        case .empty: return "空日志"
        case .corrupt: return "结构损坏"
        case .limited: return "达到检查上限"
        case .notInspected: return "已保留，未检查归档内容"
        case .readFailed: return "结构检查失败"
        }
    }
    static func classify(status: String, records: Int) -> Self {
        switch status {
        case "valid": return records > 0 ? .validRecords : .empty
        case "empty_file": return .empty
        case "truncated_at_limit": return .limited
        case "truncated_header", "invalid_record_length", "invalid_timestamp", "truncated_payload", "source_changed": return .corrupt
        default: return .readFailed
        }
    }
}
enum WizardArchiveFormat: String, Codable, Sendable {
    case tar, tarGzip, zip
    var title: String { switch self { case .tar: return "TAR 头与边界"; case .tarGzip: return "GZIP 与 TAR 头、边界"; case .zip: return "ZIP 目录与支持成员 CRC" } }
}
struct WizardLogCheck: Codable, Sendable {
    let structure: WizardLogStructure
    let records: Int?
    var fileBytes: Int64? = nil
    var bytesInspected: UInt64? = nil
    var archiveFormat: WizardArchiveFormat? = nil
    var archiveMembers: Int? = nil
    var classicHID: ClassicHIDSummary? = nil
    var archiveHID: ArchiveHIDSummary? = nil
    var sessionChecks: [WizardLogWindowCheck]? = nil
    var protocolEvidence: WizardProtocolEvidence? = nil
    var isConsistent: Bool {
        if archiveFormat != nil {
            guard records == nil, bytesInspected == nil, let fileBytes, fileBytes > 0,
                  let archiveMembers, (0...100_000).contains(archiveMembers),
                  [.archiveChecked, .corrupt, .limited, .readFailed].contains(structure) else { return false }
        } else if archiveMembers != nil || structure == .archiveChecked { return false }
        if let archiveHID {
            guard structure == .archiveChecked, [.tar, .tarGzip, .zip].contains(archiveFormat), archiveHID.consistent, let archiveMembers, archiveHID.members.count + archiveHID.unreadable <= archiveMembers else { return false }
        }
        if let hid = classicHID {
            guard archiveFormat == nil, let records, hid.consistent, hid.confirmed <= records, hid.candidates <= records-hid.confirmed else { return false }
        }
        if let sessionChecks {
            guard structure == .validRecords, let records, let hid = classicHID, WizardLogWindowCheck.valid(sessionChecks, total: records, hid: hid) else { return false }
        }
        if let protocolEvidence {
            guard archiveFormat == nil, let records, let classicHID,
                  protocolEvidence.consistent(records: records, hid: classicHID) else { return false }
            if structure != .validRecords {
                guard protocolEvidence.markChecks == nil, protocolEvidence.hidSamples.allSatisfy({ $0.windows == nil }), (protocolEvidence.mediaWire?.samples.allSatisfy({ $0.positions == nil }) ?? true) else { return false }
            }
        }
        if let records, records < 0 { return false }
        if let fileBytes, fileBytes <= 0 || fileBytes > 2 * 1024 * 1024 * 1024 { return false }
        if let inspected = bytesInspected {
            guard let fileBytes, inspected <= UInt64(fileBytes) else { return false }
            if structure == .validRecords && inspected != UInt64(fileBytes) { return false }
        }
        if structure == .validRecords && (records ?? 0) <= 0 { return false }
        if structure == .empty && (records ?? 0) != 0 { return false }
        return true
    }
    // Structural validity is not proof of device ownership, completeness or decrypted content.
}
struct WizardInterfaceSnapshot: Codable, Equatable, Sendable {
    var wifiEn0Present: Bool = false
    var wifiEn0Prefix: String? = nil
    var hotspotBridgePresent: Bool = false
    var hotspotBridgePrefix: String? = nil
    var activeIPv4Interfaces: [String] = []

    var shortSummary: String {
        let bridge = hotspotBridgePresent ? "热点网桥有(\(hotspotBridgePrefix ?? "未知网段"))" : "热点网桥无"
        let wifi = wifiEn0Present ? "en0有(\(wifiEn0Prefix ?? "未知网段"))" : "en0无"
        return "\(bridge) · \(wifi)"
    }
}

struct WizardObservation: Codable {
    let network: NetworkIdentityStatus
    let likelyBroadcastCount: Int
    let bluetoothAvailable: Bool
    var bleWindow: BLEWindowEvidence? = nil
    var networkChangedDuringObservation: Bool? = nil
    var interfaces: WizardInterfaceSnapshot? = nil
}

// MARK: - Universal All-Models Support (No-Root, Passive Observation & Read-Only SDK Evidence)

enum NinebotVehicleSeries: String, Codable, CaseIterable, Identifiable, Sendable {
    case mmax = "MMAX"
    case m = "M"
    case e = "E"
    case n = "N"
    case f = "F"
    case q = "Q"
    case other = "other"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mmax: return "MMAX / 机械师系列"
        case .m: return "M 系列"
        case .e: return "E 系列"
        case .n: return "N 系列"
        case .f: return "F 系列"
        case .q: return "Q 系列"
        case .other: return "其他 / 未知车型"
        }
    }
}

enum NinebotDashboardSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case fiveInch = "5inch"
    case sevenInch = "7inch"
    case fourThreeInch = "4.3inch"
    case none = "none"
    case other = "other"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fiveInch: return "5 寸彩屏"
        case .sevenInch: return "7 寸 TFT"
        case .fourThreeInch: return "4.3 寸仪表"
        case .none: return "无投屏仪表"
        case .other: return "其他 / 未知"
        }
    }
}

struct WizardVehicleProfile: Codable, Equatable, Sendable {
    var series: NinebotVehicleSeries = .mmax
    var modelNote: String = ""
    var firmwareNote: String = ""
    var dashboardSize: NinebotDashboardSize = .fiveInch
    var supportsProjection: Bool = true
}

struct WizardBLEBroadcastStats: Codable, Equatable, Sendable {
    var totalCallbacks: Int = 0
    var connectableCount: Int = 0
    var nonConnectableCount: Int = 0
    var unknownConnectableCount: Int = 0
    var rssiMin: Int? = nil
    var rssiMax: Int? = nil
    var localNameHits: Int = 0
    var manufacturerDataHits: Int = 0
    var serviceUUIDHits: Int = 0
    var serviceDataHits: Int = 0

    mutating func record(rssi: Int, connectable: Bool?, hasLocalName: Bool, hasManufacturerData: Bool, hasServiceUUIDs: Bool, hasServiceData: Bool) {
        guard totalCallbacks < 1_000_000_000 else { return }
        totalCallbacks += 1
        if let connectable {
            if connectable { connectableCount += 1 } else { nonConnectableCount += 1 }
        } else {
            unknownConnectableCount += 1
        }
        // CoreBluetooth reports 127 when RSSI is unavailable.
        if (-120...0).contains(rssi) {
            rssiMin = rssiMin.map { min($0, rssi) } ?? rssi
            rssiMax = rssiMax.map { max($0, rssi) } ?? rssi
        }
        if hasLocalName { localNameHits += 1 }
        if hasManufacturerData { manufacturerDataHits += 1 }
        if hasServiceUUIDs { serviceUUIDHits += 1 }
        if hasServiceData { serviceDataHits += 1 }
    }

    // Merge a complete callback batch, never individual radio frames on the UI.
    // Counts are bounded by the desktop report's existing schema.
    var consistent: Bool {
        let fields = [connectableCount,nonConnectableCount,unknownConnectableCount,localNameHits,manufacturerDataHits,serviceUUIDHits,serviceDataHits]
        guard (0...1_000_000_000).contains(totalCallbacks), fields.allSatisfy({ (0...totalCallbacks).contains($0) }),
              connectableCount+nonConnectableCount+unknownConnectableCount == totalCallbacks else { return false }
        if let lo=rssiMin, let hi=rssiMax { return totalCallbacks > 0 && (-120...0).contains(lo) && (-120...0).contains(hi) && lo<=hi }
        return rssiMin == nil && rssiMax == nil
    }
    @discardableResult mutating func merge(_ batch: WizardBLEBroadcastStats) -> Bool {
        guard consistent,batch.consistent,totalCallbacks <= 1_000_000_000-batch.totalCallbacks else { return false }
        totalCallbacks += batch.totalCallbacks;connectableCount += batch.connectableCount
        nonConnectableCount += batch.nonConnectableCount;unknownConnectableCount += batch.unknownConnectableCount
        localNameHits += batch.localNameHits;manufacturerDataHits += batch.manufacturerDataHits
        serviceUUIDHits += batch.serviceUUIDHits;serviceDataHits += batch.serviceDataHits
        if let lo=batch.rssiMin { rssiMin = rssiMin.map{min($0,lo)} ?? lo }
        if let hi=batch.rssiMax { rssiMax = rssiMax.map{max($0,hi)} ?? hi }
        return true
    }
    var rssiSummary: String {
        guard let lo = rssiMin, let hi = rssiMax else { return "暂无" }
        return lo == hi ? "\(lo) dBm" : "\(lo)~\(hi) dBm"
    }
}

struct WizardSDKEvidence: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var filename: String
    var importedAtUnix: Double
    var sha256: String
    var bytes: Int
    var powerPercent: Int? = nil
    var speedMode: String? = nil
    var currentSpeed: Double? = nil
    var totalRange: Double? = nil
    var remainingRange: Double? = nil
    var firmwareVersion: String? = nil
    var rawKeyCount: Int = 0
    var parserSchemaVersion: Int? = nil
    var sourceValidation: String? = nil
    var recognizedFieldCount: Int? = nil
    var unrecognizedFieldCount: Int? = nil
    var originalReceipt: RawCaptureReceipt? = nil

    private static func validText(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
    var populatedFieldCount: Int {
        [powerPercent != nil, speedMode != nil, currentSpeed != nil, totalRange != nil,
         remainingRange != nil, firmwareVersion != nil].filter { $0 }.count
    }
    func isConsistent(requiringOriginal: Bool = false) -> Bool {
        guard !filename.isEmpty, filename.count <= 255, !filename.contains("/"), !filename.contains("\\"),
              !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              CaptureSession.validWall(importedAtUnix), WizardLocalFiles.isSHA256(sha256),
              (1...1_048_576).contains(bytes), (0...4096).contains(rawKeyCount),
              powerPercent.map({ (0...100).contains($0) }) ?? true,
              speedMode.map(Self.validText) ?? true, firmwareVersion.map(Self.validText) ?? true,
              [currentSpeed, totalRange, remainingRange].compactMap({ $0 }).allSatisfy({ $0.isFinite && (0...1e9).contains($0) }) else { return false }
        if parserSchemaVersion == nil {
            // Pre-B49 metadata has no claim of verified provenance or retained SDK original.
            return sourceValidation == nil && recognizedFieldCount == nil && unrecognizedFieldCount == nil && originalReceipt == nil
        }
        guard parserSchemaVersion == 1, sourceValidation == "userProvidedUnverified", populatedFieldCount > 0,
              recognizedFieldCount == populatedFieldCount, let unrecognizedFieldCount,
              (0...rawKeyCount).contains(unrecognizedFieldCount),
              populatedFieldCount + unrecognizedFieldCount <= rawKeyCount else { return false }
        if let originalReceipt {
            guard WizardLocalFiles.isOriginalName(originalReceipt.filename),
                  originalReceipt.filename.hasSuffix(".json") || originalReceipt.filename.hasSuffix(".nbtsdk"),
                  originalReceipt.filename == filename, originalReceipt.bytes == Int64(bytes), originalReceipt.sha256 == sha256 else { return false }
        } else if requiringOriginal { return false }
        return true
    }

    static func parse(data: Data, filename: String, sha256: String, now: Double = Date().timeIntervalSince1970) -> WizardSDKEvidence? {
        guard !data.isEmpty, data.count <= 1_048_576, WizardLocalFiles.isSHA256(sha256), CaptureSession.validWall(now) else { return nil }
        guard let rawObj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = rawObj as? [String: Any] else { return nil }
        let payload = (dict["vehicleInfo"] as? [String: Any])
            ?? (dict["vehicle"] as? [String: Any])
            ?? (dict["data"] as? [String: Any])
            ?? dict
        guard !payload.isEmpty else { return nil }
        guard payload.count <= 4096 else { return nil }
        func isBoolNumber(_ raw: Any) -> Bool {
            guard let num = raw as? NSNumber else { return false }
            #if canImport(CoreFoundation)
            return CFGetTypeID(num) == CFBooleanGetTypeID()
            #else
            return type(of: num) == type(of: NSNumber(value: true))
            #endif
        }
        var invalid = false
        let powerKeys = ["powerPercent", "battery", "batteryPercent", "soc"]
        let modeKeys = ["speedMode", "rideMode", "gear"]
        let speedKeys = ["currentSpeed", "speed"]
        let totalKeys = ["totalRange", "odometer", "totalMileage"]
        let remainingKeys = ["remainingRange", "estimatedRange"]
        let firmwareKeys = ["firmwareVersion", "iotFirmware", "firmware"]
        func number(_ keys: [String], integerPercent: Bool = false) -> Double? {
            var result: Double?
            for key in keys where payload[key] != nil {
                let raw = payload[key]!
                let n: Double?
                if isBoolNumber(raw) { n = nil }
                else if let value = raw as? NSNumber { n = value.doubleValue }
                else if let value = raw as? String { n = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
                else { n = nil }
                guard let n, n.isFinite, n >= 0, n <= (integerPercent ? 100 : 1e9),
                      !integerPercent || n.rounded(.towardZero) == n else { invalid = true; continue }
                if let result, result != n { invalid = true }
                else { result = n }
            }
            return result
        }
        func string(_ keys: [String]) -> String? {
            var result: String?
            for key in keys where payload[key] != nil {
                guard let raw = payload[key] as? String else { invalid = true; continue }
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.validText(value) else { invalid = true; continue }
                if let result, result != value { invalid = true }
                else { result = value }
            }
            return result
        }
        var evidence = WizardSDKEvidence(
            filename: filename,
            importedAtUnix: now,
            sha256: sha256,
            bytes: data.count,
            powerPercent: number(powerKeys, integerPercent: true).map(Int.init),
            speedMode: string(modeKeys),
            currentSpeed: number(speedKeys),
            totalRange: number(totalKeys),
            remainingRange: number(remainingKeys),
            firmwareVersion: string(firmwareKeys),
            rawKeyCount: payload.count
        )
        guard !invalid, evidence.populatedFieldCount > 0 else { return nil }
        let known = Set(powerKeys + modeKeys + speedKeys + totalKeys + remainingKeys + firmwareKeys)
        evidence.parserSchemaVersion = 1
        evidence.sourceValidation = "userProvidedUnverified"
        evidence.recognizedFieldCount = evidence.populatedFieldCount
        evidence.unrecognizedFieldCount = payload.keys.filter { !known.contains($0) }.count
        return evidence.isConsistent() ? evidence : nil
    }
}

enum WizardSDKImportPolicy {
    static func capacity(evidence: [WizardSDKEvidence], originals: Int) -> Int {
        guard evidence.count <= 8, (0...16).contains(originals) else { return 0 }
        return max(0, min(16 - originals, 8 - evidence.count + evidence.filter { $0.originalReceipt == nil }.count))
    }
    static func replacementIndex(for hash: String, in evidence: [WizardSDKEvidence]) -> Int? {
        evidence.firstIndex { $0.sha256 == hash && $0.originalReceipt == nil }
    }
}

struct WizardSanitizedReport: Encodable {
    let tool = "NineBotTrace-OneButtonWizard-0.9.80-B108"
    let modeClassification = "passive-observation-only"
    let timeBasis = "device-wall-clock"
    let clockValid: Bool
    let omittedEvents: Int
    let before: WizardObservation?
    let after: WizardObservation?
    let outcome: WizardOutcome
    let timeline: [WizardTimelineEvent]
    let localLogCount: Int
    let logEvidence: String
    var logChecks: [WizardLogCheck]? = nil
    var beforeQuality: BLEObservationQuality? = nil
    var afterQuality: BLEObservationQuality? = nil
    var userNotes: WizardUserNotes? = nil
    var operationEvidence: WizardOperationEvidence? = nil
    var vehicleProfile: WizardVehicleProfile? = nil
    var bleBroadcastStats: WizardBLEBroadcastStats? = nil
    var sdkEvidence: [WizardSDKEvidence]? = nil
    var metadataBudget: WizardMetadataBudgetStatus? = nil
    var captureBuild: String? = nil
    var buttonOnly: Bool? = nil
    var automaticGuidance: Bool? = nil
    let scopeDisclaimer = "前后 BLE 窗口仅为前台系统回调；操作阶段另记系统实际交付的前台及后台广播回调（含符合条件时的增强模式子集；可能被合并、暂停或延迟），最多统计256个不同外设及128个候选；不是无线空口总包数，不证明车辆归属或连接成功。标准控制器与键盘事件仅来自系统交付给本 App 的允许事件，不能确认车把身份；inputProbe.marks 为用户手动标记，不计作真实输入；用户出画、按键和稳定性报告不等同协议回执；前后台时间为 App 生命周期事件；网络变化仅为前后快照比较；日志结构检查不证明内容完整；离线经典 HID 统计不等于实时输入、车辆身份或物理键映射，归档成员可能重复。sessionChecks 为未确认的时钟偏移假设；边界附近有日志不证明连续覆盖或车辆身份。B50 音量和媒体回调均为独立证据，媒体播放由用户开始整轮测试后启动或手动启动，不代表车辆来源或真实物理键；AVRCP 查询、回复与指令分开，未确认通道及分片不推断按键。buttonOnly=true 表示操作阶段主动不启动 BLE 扫描，前后窗口仍独立观察；captureBuild 缺失表示历史会话采集版本未知，tool 是导出器版本。guidedKeys 是三次提示窗；prompted 仅表示提示已走完，不代表人工完成确认，计数为各通道回调而非物理按键；中断的组不能作为完整对照。"
}

// Intermediate operation-stage evidence. Counts describe callbacks actually delivered
// to this process, not all traffic, a confirmed vehicle, or continuous RF coverage.
enum WizardInputKind: String, Codable, CaseIterable, Sendable {
    case up, down, left, right, enter, escape, space
}
enum WizardControllerAvailability: String, Codable, Sendable {
    case notChecked, noneOrAmbiguous, unsupported, observing, handlerOccupied, paused
}
struct WizardInputCounts: Codable, Equatable, Sendable {
    var up = 0, down = 0, left = 0, right = 0, enter = 0, escape = 0, space = 0
    mutating func observe(_ kind: WizardInputKind) {
        switch kind {
        case .up: up = Self.increment(up)
        case .down: down = Self.increment(down)
        case .left: left = Self.increment(left)
        case .right: right = Self.increment(right)
        case .enter: enter = Self.increment(enter)
        case .escape: escape = Self.increment(escape)
        case .space: space = Self.increment(space)
        }
    }
    func count(_ kind: WizardInputKind) -> Int {
        switch kind { case .up: return up; case .down: return down; case .left: return left; case .right: return right; case .enter: return enter; case .escape: return escape; case .space: return space }
    }
    static func increment(_ n: Int) -> Int { n >= 1_000_000 ? 1_000_000 : max(0,n) + 1 }
    var consistent: Bool { [up,down,left,right,enter,escape,space].allSatisfy { (0...1_000_000).contains($0) } }
    var total: Int { guard consistent else { return 0 }; return up+down+left+right+enter+escape+space }
}
enum WizardInputOrigin: String, Codable, Sendable { case standardController, focusedKeyboard }
enum WizardInputChannel: String, Codable, Sendable { case gameController, gcKeyboard, focusedView, gcMouse }
enum WizardKeyboardStatus: String, Codable, Sendable { case absent, observing, handlerOccupied, focusFallback, paused }
struct WizardInputMark: Codable, Equatable, Sendable {
    let elapsedSeconds: Double
    let expected: WizardInputKind
    var consistent: Bool { elapsedSeconds.isFinite && elapsedSeconds >= 0 && elapsedSeconds < 900 }
}
struct WizardInputProbe: Codable, Equatable, Sendable {
    var controllerCount = 0
    var keyboardStatus: WizardKeyboardStatus = .absent
    var marks: [WizardInputMark] = []
    var consistent: Bool { (0...256).contains(controllerCount) && marks.count <= 64 && marks.allSatisfy { $0.consistent } && zip(marks, marks.dropFirst()).allSatisfy { $0.0.elapsedSeconds <= $0.1.elapsedSeconds } }
}
struct WizardInputEvent: Codable, Equatable, Sendable {
    let elapsedSeconds: Double
    let origin: WizardInputOrigin
    let kind: WizardInputKind
    var channel: WizardInputChannel? = nil
    var consistent: Bool { elapsedSeconds.isFinite && elapsedSeconds >= 0 && elapsedSeconds < 900 && (channel == nil || (origin == .standardController ? channel == .gameController : channel == .gcKeyboard || channel == .focusedView)) }
}
// B49 records public, non-text input separately from the seven legacy down counters.
// Element names are a fixed vocabulary, never arbitrary keyboard text or device names.
enum WizardPublicInputElement {
    static let controllerNames: Set<String> = ["dpad.up", "dpad.down", "dpad.left", "dpad.right",
        "button.a", "button.b", "button.x", "button.y", "button.menu", "button.options", "button.home",
        "button.leftShoulder", "button.rightShoulder", "button.leftTrigger", "button.rightTrigger",
        "button.leftThumbstick", "button.rightThumbstick"]
    static let keyboardNames: Set<String> = Set(["key.upArrow", "key.downArrow", "key.leftArrow", "key.rightArrow",
        "key.returnOrEnter", "key.escape", "key.spacebar", "key.tab", "key.backspace", "key.deleteForward",
        "key.insert", "key.home", "key.end", "key.pageUp", "key.pageDown", "key.printScreen", "key.scrollLock",
        "key.pause", "key.numLock", "key.capsLock", "key.application", "key.keypadEnter", "key.mute",
        "key.volumeUp", "key.volumeDown", "key.leftControl", "key.leftShift", "key.leftAlt", "key.leftGUI",
        "key.rightControl", "key.rightShift", "key.rightAlt", "key.rightGUI"] + (1...24).map { "key.f\($0)" })
    static let mouseNames: Set<String> = [
        "mouse.left", "mouse.right", "mouse.middle", "mouse.move",
        "mouse.scroll.up", "mouse.scroll.down", "mouse.scroll.left", "mouse.scroll.right"
    ]
    static func isMouseScroll(_ name: String) -> Bool {
        name.hasPrefix("mouse.scroll.")
    }
    static func accepts(_ name: String, channel: WizardInputChannel) -> Bool {
        if channel == .gcMouse {
            if mouseNames.contains(name) { return true }
            let prefix = "mouse.auxiliary."
            guard name.hasPrefix(prefix), let index = Int(name.dropFirst(prefix.count)), (0...255).contains(index) else { return false }
            return name == prefix + String(index)
        }
        if channel != .gameController { return keyboardNames.contains(name) }
        if controllerNames.contains(name) { return true }
        let prefix = "button.other."
        guard name.hasPrefix(prefix), let index = Int(name.dropFirst(prefix.count)), (0...255).contains(index) else { return false }
        return name == prefix + String(index)
    }
    static func acceptsValue(_ value: Double?, element: String, channel: WizardInputChannel) -> Bool {
        if element == "mouse.move" {
            guard channel == .gcMouse, let v = value else { return false }
            return v.isFinite && v > 0 && v <= 1_000_000
        }
        guard let v = value else { return true }
        guard v.isFinite else { return false }
        if channel == .gcMouse && isMouseScroll(element) {
            return (-1_000_000...1_000_000).contains(v)
        }
        return (0...1).contains(v)
    }
    // A/B retain B48's compatibility counters; their public element names remain
    // button.a/button.b. These counters do not assert a vehicle's physical meaning.
    static func compatibilityKind(_ name: String) -> WizardInputKind? {
        switch name {
        case "dpad.up", "key.upArrow": return .up
        case "dpad.down", "key.downArrow": return .down
        case "dpad.left", "key.leftArrow": return .left
        case "dpad.right", "key.rightArrow": return .right
        case "button.a", "key.returnOrEnter", "key.keypadEnter": return .enter
        case "button.b", "key.escape": return .escape
        case "key.spacebar": return .space
        default: return nil
        }
    }
}
enum WizardInputPhase: String, Codable, Sendable { case down, up, move; case repeated = "repeat" }
enum WizardInputListeningState: String, Codable, Sendable { case listening, paused }
enum WizardInputPauseReason: String, Codable, Sendable {
    case active, baseline, afterObservation, inactive, background, notVisible, sessionStopped, expired, storageError, reconnecting
}
struct WizardInputInterval: Codable, Equatable, Sendable {
    let startSeconds: Double
    var endSeconds: Double?
    let state: WizardInputListeningState
    let reason: WizardInputPauseReason
    var consistent: Bool {
        startSeconds.isFinite && startSeconds >= 0 && startSeconds < 900
        && (endSeconds.map { $0.isFinite && $0 >= startSeconds && $0 <= 900 } ?? true)
        && ((state == .listening) == (reason == .active))
    }
}
struct WizardInputRemapping: Codable, Equatable, Sendable {
    let physical: String
    let logical: String
    var consistent: Bool { WizardPublicInputElement.accepts(physical, channel: .gameController) && WizardPublicInputElement.accepts(logical, channel: .gameController) }
}
struct WizardInputSource: Codable, Equatable, Sendable {
    let id: Int
    let channel: WizardInputChannel
    var elements: [String]
    var availableElements: Int
    var occupiedElements: Int
    var remapped: Bool?
    var remappings: [WizardInputRemapping]
    var consistent: Bool {
        (1...1_000_000).contains(id) && elements.count <= 256 && Set(elements).count == elements.count
        && elements.allSatisfy { WizardPublicInputElement.accepts($0, channel: channel) }
        && (0...1_000_000).contains(availableElements) && (0...availableElements).contains(occupiedElements)
        && elements.count <= availableElements && elements.count + occupiedElements <= availableElements
        && remappings.count <= 128 && remappings.allSatisfy { $0.consistent }
        && (channel == .gameController || (remapped == nil && remappings.isEmpty))
        && (remapped == true || remappings.isEmpty)
    }
}
struct WizardPublicInputEvent: Codable, Equatable, Sendable {
    let sequence: Int
    // App callback-entry time, not the accessory's radio/physical press time.
    let elapsedSeconds: Double
    let processedElapsedSeconds: Double
    let channel: WizardInputChannel
    let sourceID: Int
    let element: String
    let phase: WizardInputPhase
    var value: Double?
    var compatibilityKind: WizardInputKind?
    var consistent: Bool {
        (1...1_000_000).contains(sequence) && (1...1_000_000).contains(sourceID)
        && elapsedSeconds.isFinite && elapsedSeconds >= 0 && elapsedSeconds < 900
        && processedElapsedSeconds.isFinite && processedElapsedSeconds >= elapsedSeconds
        && WizardPublicInputElement.accepts(element, channel: channel)
        && WizardPublicInputElement.acceptsValue(value, element: element, channel: channel)
        && ((phase == .move) == (channel == .gcMouse && element == "mouse.move"))
        && (phase != .repeated || (channel == .focusedView && value == 1))
        && compatibilityKind == WizardPublicInputElement.compatibilityKind(element)
    }
}
struct WizardInputCapture: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var totalEvents = 0
    var omittedEvents = 0
    var events: [WizardPublicInputEvent] = []
    var lastEvent: WizardPublicInputEvent?
    var sources: [WizardInputSource] = []
    var omittedSources = 0
    var intervals: [WizardInputInterval] = []
    var omittedIntervals = 0
    var queueDroppedEvents: Int? = nil
    var consistent: Bool {
        guard schemaVersion == 1, [totalEvents, omittedEvents, omittedSources, omittedIntervals].allSatisfy({ (0...1_000_000).contains($0) }),
              events.count <= 2048, sources.count <= 64, intervals.count <= 128,
              totalEvents == events.count + omittedEvents, events.allSatisfy({ $0.consistent }),
              sources.allSatisfy({ $0.consistent }), sources.enumerated().allSatisfy({ $0.element.id == $0.offset + 1 }),
              intervals.allSatisfy({ $0.consistent }), (queueDroppedEvents.map { (0...1_000_000).contains($0) } ?? true),
              events.enumerated().allSatisfy({ $0.element.sequence == $0.offset + 1 }),
              zip(intervals, intervals.dropFirst()).allSatisfy({ pair in
                  pair.0.endSeconds.map { $0 <= pair.1.startSeconds } ?? false
              }) else { return false }
        guard totalEvents == 0 ? lastEvent == nil : lastEvent?.consistent == true && lastEvent?.sequence == totalEvents else { return false }
        if omittedEvents == 0 && lastEvent != events.last { return false }
        for event in events + (lastEvent.map { [$0] } ?? []) {
            if let source = sources.first(where: { $0.id == event.sourceID }) {
                guard source.channel == event.channel else { return false }
            } else if omittedSources == 0 || event.sourceID > sources.count + omittedSources { return false }
        }
        return true
    }
    mutating func registerSource(channel: WizardInputChannel, elements: [String], available: Int, occupied: Int = 0,
                                 remapped: Bool? = nil, remappings: [WizardInputRemapping] = []) -> Int? {
        let id = sources.count + omittedSources + 1
        let source = WizardInputSource(id: id, channel: channel, elements: elements, availableElements: available,
                                       occupiedElements: occupied, remapped: remapped, remappings: remappings)
        guard source.consistent else { return nil }
        if omittedSources == 0 && sources.count < 64 { sources.append(source) }
        else { omittedSources = WizardInputCounts.increment(omittedSources) }
        return id
    }
    mutating func record(elapsed: Double, processed: Double, channel: WizardInputChannel, sourceID: Int,
                         element: String, phase: WizardInputPhase, value: Double? = nil) {
        guard totalEvents < 1_000_000 else { return }
        let event = WizardPublicInputEvent(sequence: totalEvents + 1, elapsedSeconds: elapsed, processedElapsedSeconds: processed,
            channel: channel, sourceID: sourceID, element: element, phase: phase, value: value,
            compatibilityKind: WizardPublicInputElement.compatibilityKind(element))
        guard event.consistent,
              sources.contains(where: { $0.id == sourceID && $0.channel == channel && $0.elements.contains(element) }) || (omittedSources > 0 && sourceID > sources.count && sourceID <= sources.count + omittedSources) else { return }
        totalEvents += 1
        if omittedEvents == 0 && events.count < 2048 { events.append(event) } else { omittedEvents += 1 }
        lastEvent = event
    }
    mutating func transition(at elapsed: Double, reason: WizardInputPauseReason) {
        guard elapsed.isFinite, elapsed >= 0 else { return }
        let boundary = min(900, elapsed)
        if let end = intervals.last?.endSeconds, boundary < end { return }
        if let last = intervals.last, last.endSeconds == nil {
            guard boundary >= last.startSeconds else { return }
            if last.reason == reason { return }
            intervals[intervals.count - 1].endSeconds = boundary
        }
        guard boundary < 900 else { return }
        guard omittedIntervals == 0, intervals.count < 128 else { omittedIntervals = WizardInputCounts.increment(omittedIntervals); return }
        intervals.append(.init(startSeconds: boundary, endSeconds: nil,
                               state: reason == .active ? .listening : .paused, reason: reason))
    }
    mutating func close(at elapsed: Double) {
        guard elapsed.isFinite, elapsed >= 0, let last = intervals.last, last.endSeconds == nil else { return }
        let boundary = min(900, elapsed)
        guard boundary >= last.startSeconds else { return }
        intervals[intervals.count - 1].endSeconds = boundary
    }
}
// Controller callbacks may use another feature's queue. Preserve accepted
// receipts without changing that queue; stop seals this monitor's private inbox
// before draining it. Source numbers are never re-used in this monitor.
final class WizardInputDeliveryBuffer: @unchecked Sendable {
    struct Receipt: Sendable {
        let elapsed: Double
        let channel: WizardInputChannel
        let sourceID: Int
        let element: String
        let phase: WizardInputPhase
        let value: Double?
    }
    struct Batch: Sendable {
        let receipts: [Receipt]
        let dropped: Int
    }
    private let lock = NSLock()
    private var enabled = Set<Int>()
    private var pending: [Receipt] = []
    private var dropped = 0
    private var deliveryQueued = false
    func enable(_ sourceID: Int) { lock.lock(); enabled.insert(sourceID); lock.unlock() }
    func disable(_ sourceID: Int) { lock.lock(); enabled.remove(sourceID); lock.unlock() }
    func pauseAll() { lock.lock(); enabled.removeAll(); lock.unlock() }
    @discardableResult
    func offer(_ receipt: Receipt) -> Bool {
        guard receipt.elapsed.isFinite, receipt.elapsed >= 0, receipt.elapsed < 900,
              WizardPublicInputElement.accepts(receipt.element, channel: receipt.channel),
              (receipt.phase == .move) == (receipt.channel == .gcMouse && receipt.element == "mouse.move"),
              receipt.phase != .repeated || (receipt.channel == .focusedView && receipt.value == 1),
              WizardPublicInputElement.acceptsValue(receipt.value, element: receipt.element, channel: receipt.channel) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard enabled.contains(receipt.sourceID) else { return false }
        if pending.count < 4096 { pending.append(receipt) }
        else {
            // Keep the most recent receipt as well as the first retained block.
            pending[pending.count - 1] = receipt
            dropped = WizardInputCounts.increment(dropped)
        }
        return true
    }
    // A successful caller must enqueue exactly one consumer. Offers, synchronous
    // checkpoint drains and pauses may race with that enqueue; they must leave
    // this reservation intact until its own consumer actually starts draining.
    func requestDelivery() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !deliveryQueued, !pending.isEmpty || dropped > 0 else { return false }
        deliveryQueued = true
        return true
    }
    func drain(completingScheduledDelivery: Bool = false) -> Batch {
        lock.lock(); defer { lock.unlock() }
        // Clear the wakeup and take its data under the same lock. An offer after
        // this point can reserve the next consumer, so no late receipt is stranded.
        // A synchronous stop/checkpoint must not clear an already queued wakeup.
        if completingScheduledDelivery { deliveryQueued = false }
        let result = Batch(receipts: pending, dropped: dropped)
        pending.removeAll(keepingCapacity: true); dropped = 0
        return result
    }
}
// Capture before launching an observation task. Its asynchronously delivered BLE
// aggregates may still belong to the same completed observation, but never to a
// cancelled observation, its replacement, or another session.
struct WizardObservationCallbackToken: Equatable, Sendable {
    let sessionID: UUID
    let operationID: UUID
    func matches(sessionID: UUID, operationID: UUID) -> Bool {
        self.sessionID == sessionID && self.operationID == operationID
    }
}
extension WizardDraft {
    // Persist only the coverage already observed at this checkpoint. Closing a
    // copy leaves the live monitor open, while a crash/relaunch creates a gap
    // instead of extending yesterday's open listener until the next launch.
    func checkpointSnapshot(at elapsed: Double) -> WizardDraft {
        var snapshot = self
        snapshot.operationEvidence?.closeInputCapture(at: elapsed)
        snapshot.operationEvidence?.guidedKeys?.finish(at:elapsed,as:.interrupted,reason:.checkpoint)
        return snapshot
    }
    mutating func recordInputPause(_ reason: WizardInputPauseReason, at elapsed: Double, phase: WizardStep, simulated: Bool) {
        // No operation evidence may exist before the baseline has completed.
        guard !simulated, phase == .switchToNinebot || phase == .scanningAfter || phase == .done else { return }
        var evidence = operationEvidence ?? WizardOperationEvidence()
        evidence.inputTransition(at: elapsed, reason: reason)
        operationEvidence = evidence
    }
}
// System-delivered status counts, not packet counts or uninterrupted RF coverage.
// Optional for compatibility with B33 and earlier reports.
enum WizardPathState: String, Codable, Sendable { case satisfied, requiresConnection, unsatisfied, unknown }
struct WizardPathHealth: Codable, Equatable, Sendable {
    var samples = 0
    var satisfied = 0
    var requiresConnection = 0
    var unsatisfied = 0
    var unknown = 0
    var last: WizardPathState? = nil
    mutating func observe(_ state: WizardPathState) {
        guard samples < 1_000_000 else { return }
        samples += 1; last = state
        switch state {
        case .satisfied: satisfied += 1
        case .requiresConnection: requiresConnection += 1
        case .unsatisfied: unsatisfied += 1
        case .unknown: unknown += 1
        }
    }
    func consistent(pathUpdates: Int) -> Bool {
        guard [samples,satisfied,requiresConnection,unsatisfied,unknown].allSatisfy({ (0...1_000_000).contains($0) }), samples <= pathUpdates,
              samples == satisfied + requiresConnection + unsatisfied + unknown else { return false }
        switch last {
        case nil: return samples == 0
        case .satisfied?: return satisfied > 0
        case .requiresConnection?: return requiresConnection > 0
        case .unsatisfied?: return unsatisfied > 0
        case .unknown?: return unknown > 0
        }
    }
}
// User-facing ActivityKit state, separate from radio delivery and capture quality.
// Pure model: no Apple SDK or hardware required for unit tests.
enum WizardLiveDisplayStatus: Equatable, Sendable {
    case idle, waitingForForeground, waitingForActivity, disabled, invalidWindow, unavailable, active, displayOnly, ended, expired
    var description: String {
        switch self {
        case .idle: return "实时活动尚未启动"
        case .waitingForForeground: return "未在前台启动实时活动；保留普通观察"
        case .waitingForActivity: return "实时活动尚未处于有效状态；保留普通观察"
        case .disabled: return "实时活动权限已关闭；保留普通观察"
        case .invalidWindow: return "实时活动时间窗无效；保留普通观察"
        case .unavailable: return "实时活动未建立；保留普通观察"
        case .active: return "实时活动有效；系统决定后台广播交付"
        case .displayOnly: return "实时活动有效；当前系统使用普通后台观察"
        case .ended: return "实时活动已结束；保留普通观察"
        case .expired: return "实时活动已到期；以本机记录为准"
        }
    }
    static func activeStatus(supportsEnhancement: Bool) -> Self { supportsEnhancement ? .active : .displayOnly }
    static func deadlineRemaining(now: Date, deadline: Date) -> TimeInterval? {
        let remaining = deadline.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0, remaining <= WizardOperationBudget.seconds else { return nil }
        return remaining
    }
}

// Public advertisement observation only. Mode is requested policy, not proof
// that the OS delivered foreground-equivalent coverage (e.g. display off).
enum WizardAdvertisementMode: Equatable, Sendable {
    case foreground, backgroundFiltered, backgroundActivity
    static func resolve(background: Bool, supportsActivityEnhancement: Bool, activityEligible: Bool) -> Self {
        guard background else { return .foreground }
        return supportsActivityEnhancement && activityEligible ? .backgroundActivity : .backgroundFiltered
    }
    var background: Bool { self != .foreground }
    var requiresStandardServiceFilter: Bool { self == .backgroundFiltered }
    var allowsDuplicateCallbacks: Bool { self != .backgroundFiltered }
}

// Counts are an anonymous subset of delivered background callbacks. Never
// persist device IDs, advertisement bytes, or a claimed coverage percentage.
struct WizardActivityObservation: Codable, Equatable, Sendable {
    var confirmedScanStarts = 0
    var deliveredCallbacks = 0
    func consistent(backgroundStarts: Int, backgroundCallbacks: Int) -> Bool {
        (0...1_000_000).contains(confirmedScanStarts) && (0...1_000_000).contains(deliveredCallbacks)
        && confirmedScanStarts <= backgroundStarts && deliveredCallbacks <= backgroundCallbacks
        && (deliveredCallbacks == 0 || confirmedScanStarts > 0)
    }
}

// One scan request can be confirmed later, including at first delivered callback.
// Mode changes or radio unavailability invalidate the preceding confirmation.
struct WizardScanConfirmation {
    private(set) var requested: Bool?
    private(set) var confirmed: Bool?
    // Count a requested scan at most once. A transient false isScanning value
    // clears delivery eligibility but does not create a new scan request.
    private var countedRequest = false
    mutating func request(background: Bool) { requested = background; confirmed = nil; countedRequest = false }
    mutating func invalidate() { requested = nil; confirmed = nil; countedRequest = false }
    mutating func confirm(background: Bool, scanning: Bool) -> Bool {
        // A stale phase observation must not invalidate the current phase.
        guard requested == background else { return false }
        guard scanning else { confirmed = nil; return false }
        confirmed = background
        guard !countedRequest else { return false }
        countedRequest = true
        return true
    }
}
// Avoid re-saving an identical snapshot on every timer wakeup. A forced initial
// or final checkpoint is still allowed; an unchanged snapshot never establishes coverage.
struct WizardCheckpointThrottle: Sendable {
    private var previous: WizardOperationEvidence?
    private var lastTime: Double?
    mutating func shouldPublish(_ next: WizardOperationEvidence, now: Double, force: Bool = false) -> Bool {
        guard now.isFinite, now >= 0 else { return false }
        guard force || lastTime.map({ now >= $0 && now - $0 >= 1 }) ?? true else { return false }
        guard force || previous != next else { return false }
        previous = next; lastTime = now
        return true
    }
}

struct WizardOperationEvidence: Codable, Equatable, Sendable {
    var foregroundCallbacks = 0
    var backgroundCallbacks = 0
    var foregroundScanStarts = 0
    var backgroundScanStarts = 0
    var radioUnavailableEvents = 0
    var pathUpdates = 0
    var wifiPathUpdates = 0
    var resumedSegments = 0
    var limitReached = false
    var controllerAvailability: WizardControllerAvailability = .notChecked
    var controllerInputs = WizardInputCounts()
    var focusedInputs = WizardInputCounts()
    var simulated = false
    var inputEvents: [WizardInputEvent] = []
    var inputProbe: WizardInputProbe? = nil
    var inputCapture: WizardInputCapture? = nil
    var mediaCapture: B50MediaCapture? = nil
    var guidedKeys: WizardGuidedKeys? = nil
    var omittedInputEvents = 0
    var pathHealth: WizardPathHealth? = nil
    var activityObservation: WizardActivityObservation? = nil
    var consistent: Bool {
        [foregroundCallbacks,backgroundCallbacks,foregroundScanStarts,backgroundScanStarts,radioUnavailableEvents,pathUpdates,wifiPathUpdates,resumedSegments].allSatisfy { (0...1_000_000).contains($0) }
        && wifiPathUpdates <= pathUpdates && (pathHealth?.consistent(pathUpdates: pathUpdates) ?? true) && controllerInputs.consistent && focusedInputs.consistent
        && inputEvents.count <= 256 && (0...1_000_000).contains(omittedInputEvents)
        && inputEvents.allSatisfy { $0.consistent } && (inputProbe?.consistent ?? true) && (inputCapture?.consistent ?? true)
        && (mediaCapture?.consistent ?? true) && (guidedKeys.map { $0.consistent && $0.fits(inputTotal:inputCapture?.totalEvents ?? 0, mediaTotal:mediaCapture?.remoteCount ?? 0, volumeTotal:mediaCapture?.counts["volume"] ?? 0) } ?? true)
        && (!simulated || (inputProbe == nil && inputCapture == nil && mediaCapture == nil && guidedKeys == nil))
        && inputCountMatches
        && WizardInputKind.allCases.allSatisfy { kind in
            inputEvents.filter { $0.origin == .standardController && $0.kind == kind }.count <= controllerInputs.count(kind)
            && inputEvents.filter { $0.origin == .focusedKeyboard && $0.kind == kind }.count <= focusedInputs.count(kind)
        }
        && (foregroundCallbacks == 0 || foregroundScanStarts > 0)
        && (backgroundCallbacks == 0 || backgroundScanStarts > 0)
        && (activityObservation?.consistent(backgroundStarts: backgroundScanStarts, backgroundCallbacks: backgroundCallbacks) ?? true)
        && (!simulated || (foregroundCallbacks == 0 && backgroundCallbacks == 0 && foregroundScanStarts == 0 && backgroundScanStarts == 0 && controllerInputs.total == 0 && focusedInputs.total == 0 && pathUpdates == 0 && omittedInputEvents == 0 && radioUnavailableEvents == 0 && controllerAvailability == .notChecked))
    }
    var callbackSummary: String {
        if !consistent { return "观察统计未通过校验" }
        if simulated { return "模拟观察（非实机）" }
        if foregroundCallbacks == 0 && backgroundCallbacks == 0 {
            return foregroundScanStarts + backgroundScanStarts > 0
                ? "已确认扫描启动，尚无广播回调" : "尚无已确认的扫描或广播回调"
        }
        return "前台 \(foregroundCallbacks) · 后台 \(backgroundCallbacks) 次广播回调"
    }
    // Counts and the capped event detail must agree unless one of the counters saturated.
    private var inputCountMatches: Bool {
        let saturated = omittedInputEvents == 1_000_000 || WizardInputKind.allCases.contains {
            controllerInputs.count($0) == 1_000_000 || focusedInputs.count($0) == 1_000_000
        }
        if saturated { return true }
        return controllerInputs.total + focusedInputs.total == inputEvents.count + omittedInputEvents
    }
    mutating func observeCallback(background: Bool, activityEnhanced: Bool = false) {
        guard !simulated, !activityEnhanced || background else { return }
        if background {
            guard backgroundScanStarts > 0,
                  !activityEnhanced || (activityObservation?.confirmedScanStarts ?? 0) > 0 else { return }
            backgroundCallbacks = WizardInputCounts.increment(backgroundCallbacks)
            if activityEnhanced, var activity = activityObservation, activity.confirmedScanStarts > 0 {
                activity.deliveredCallbacks = WizardInputCounts.increment(activity.deliveredCallbacks)
                activityObservation = activity
            }
        } else if foregroundScanStarts > 0 { foregroundCallbacks = WizardInputCounts.increment(foregroundCallbacks) }
    }
    mutating func scanStarted(background: Bool, activityEnhanced: Bool = false) {
        guard !simulated, !activityEnhanced || background else { return }
        if background {
            backgroundScanStarts = WizardInputCounts.increment(backgroundScanStarts)
            if activityEnhanced {
                var activity = activityObservation ?? WizardActivityObservation()
                activity.confirmedScanStarts = WizardInputCounts.increment(activity.confirmedScanStarts)
                activityObservation = activity
            }
        } else { foregroundScanStarts = WizardInputCounts.increment(foregroundScanStarts) }
    }
    mutating func observeInput(_ kind: WizardInputKind, origin: WizardInputOrigin, elapsed: Double, channel: WizardInputChannel? = nil) {
        let event = WizardInputEvent(elapsedSeconds: elapsed, origin: origin, kind: kind, channel: channel)
        guard event.consistent, !simulated else { return }
        if origin == .standardController { controllerInputs.observe(kind) } else { focusedInputs.observe(kind) }
        if inputEvents.count < 256 { inputEvents.append(event) }
        else { omittedInputEvents = WizardInputCounts.increment(omittedInputEvents) }
    }
    mutating func registerInputSource(channel: WizardInputChannel, elements: [String], available: Int, occupied: Int = 0,
                                     remapped: Bool? = nil, remappings: [WizardInputRemapping] = []) -> Int? {
        guard !simulated else { return nil }
        var capture = inputCapture ?? WizardInputCapture()
        let id = capture.registerSource(channel: channel, elements: elements, available: available, occupied: occupied,
                                        remapped: remapped, remappings: remappings)
        inputCapture = capture
        return id
    }
    mutating func observePublicInput(element: String, phase: WizardInputPhase, elapsed: Double, processed: Double,
                                    channel: WizardInputChannel, sourceID: Int, value: Double? = nil) {
        guard !simulated, let previous = inputCapture?.totalEvents else { return }
        inputCapture?.record(elapsed: elapsed, processed: processed, channel: channel, sourceID: sourceID, element: element, phase: phase, value: value)
        guard let total = inputCapture?.totalEvents, total > previous else { return }
        guidedKeys?.recordInput(at:elapsed,phase:phase)
        if phase == .down, let kind = WizardPublicInputElement.compatibilityKind(element) {
            observeInput(kind, origin: channel == .gameController ? .standardController : .focusedKeyboard, elapsed: elapsed, channel: channel)
        }
    }
    mutating func inputTransition(at elapsed: Double, reason: WizardInputPauseReason) {
        guard !simulated else { return }
        var capture = inputCapture ?? WizardInputCapture()
        capture.transition(at: elapsed, reason: reason); inputCapture = capture
    }
    mutating func closeInputCapture(at elapsed: Double) { inputCapture?.close(at: elapsed) }
    mutating func observePath(wifi: Bool, state: WizardPathState? = nil) {
        guard !simulated, pathUpdates < 1_000_000 else { return }
        pathUpdates = WizardInputCounts.increment(pathUpdates)
        if wifi { wifiPathUpdates = WizardInputCounts.increment(wifiPathUpdates) }
        if let state { var health = pathHealth ?? WizardPathHealth(); health.observe(state); pathHealth = health }
    }
}
// Expiry is based on the same continuous clock as the draft, not a background timer.
enum WizardOperationBudget {
    static let seconds: Double = 900
    static func permits(elapsed: Double, clockValid: Bool, previousLimit: Bool) -> Bool {
        clockValid && !previousLimit && elapsed.isFinite && elapsed >= 0 && elapsed < seconds
    }
}

// Bounded Live Activity window. The display does not prove radio coverage;
// eligibility for public advertisement observation is checked separately.
struct WizardLiveWindow: Equatable {
    let beganAt: Date
    let deadline: Date

    static func make(now: Date, elapsed: Double) -> Self? {
        guard now.timeIntervalSince1970.isFinite,
              WizardOperationBudget.permits(elapsed: elapsed, clockValid: true, previousLimit: false) else { return nil }
        let began = now.addingTimeInterval(-elapsed)
        let end = began.addingTimeInterval(WizardOperationBudget.seconds)
        guard began.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
              began <= now, end > now else { return nil }
        return .init(beganAt: began, deadline: end)
    }

    // A valid activity window is bounded at both ends, even if wall time
    // changes between foreground reconciliation and an asynchronous update.
    static func isCurrent(began: Date, deadline: Date, now: Date) -> Bool {
        guard began.timeIntervalSince1970.isFinite, deadline.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970.isFinite, began <= now,
              WizardLiveDisplayStatus.deadlineRemaining(now: now, deadline: deadline) != nil else { return false }
        return abs(deadline.timeIntervalSince(began) - WizardOperationBudget.seconds) <= 0.01
    }

    func matchesExisting(began: Date, deadline: Date, now: Date) -> Bool {
        guard Self.isCurrent(began: began, deadline: deadline, now: now) else { return false }
        // Allow minor clock rounding, never adopt an unrelated or unbounded timer.
        return abs(began.timeIntervalSince(beganAt)) <= 2 &&
            abs(deadline.timeIntervalSince(self.deadline)) <= 2 &&
            abs(deadline.timeIntervalSince(began) - WizardOperationBudget.seconds) <= 0.01
    }
}

// Storage errors and view changes are recoverable pauses, not a session timeout.
enum WizardMonitorDecision: Equatable {
    case observe, pause, expired
    static func decide(sessionCurrent: Bool, storageReady: Bool, elapsed: Double, clockValid: Bool, previousLimit: Bool) -> Self {
        guard sessionCurrent, storageReady else { return .pause }
        return WizardOperationBudget.permits(elapsed: elapsed, clockValid: clockValid, previousLimit: previousLimit) ? .observe : .expired
    }
}

enum WizardStep: Int, Codable {
    case readyBefore = 1, scanningBefore = 2, switchToNinebot = 3, scanningAfter = 4, done = 5
    var resumeStep: Self {
        switch self {
        case .scanningBefore: return .readyBefore
        case .scanningAfter: return .switchToNinebot
        default: return self
        }
    }
}

// The single primary action is derived from persisted capture phase and actual work state.
// Busy work takes precedence over recovery so taps cannot overlap cancellation or transfer.
enum WizardPrimaryAction: Equatable {
    case start, pause, finish, export, retry, waiting
    static func resolve(step: WizardStep, savingFailed: Bool, busy: Bool) -> Self {
        if busy { return .waiting }
        if savingFailed { return .retry }
        switch step {
        case .readyBefore: return .start
        case .scanningBefore, .scanningAfter: return .pause
        case .switchToNinebot: return .finish
        case .done: return .export
        }
    }
    var title: String {
        switch self {
        case .start: return "开始采集"
        case .pause: return "暂停采集"
        case .finish: return "结束采集"
        case .export: return "导出数据"
        case .retry: return "重试保存"
        case .waiting: return "请稍候"
        }
    }
    var identifier: String {
        switch self {
        case .start: return "wizard.begin"
        case .pause: return "wizard.pause"
        case .finish: return "wizard.end"
        case .export: return "wizard.primaryExport"
        case .retry: return "wizard.retry"
        case .waiting: return "wizard.waiting"
        }
    }
    var accessibilityTitle: String { self == .start ? "已停车，开始采集" : title }
    var enabled: Bool { self != .waiting }
}

enum WizardClock {
    // A declared valid clock cannot contain reversed elapsed times or timestamps
    // inconsistent with the session start. Invalid-clock history remains readable.
    static func timelineConsistent(_ events: [WizardTimelineEvent], startWall: Double) -> Bool {
        var previous = 0.0
        for event in events {
            guard event.elapsedSeconds >= previous,
                  abs(event.epochSeconds - startWall - event.elapsedSeconds) <= 5 else { return false }
            previous = event.elapsedSeconds
        }
        return true
    }
    static func isValid(startWall: Double, startUptime: Double, nowWall: Double, nowUptime: Double) -> Bool {
        guard [startWall, startUptime, nowWall, nowUptime].allSatisfy({ $0.isFinite }) else { return false }
        let elapsed = nowUptime - startUptime
        return elapsed >= 0 && abs(nowWall - startWall - elapsed) <= 5
    }
}

// Conservative single private /24 target gate; does not prove device ownership.
enum ExperimentalEndpoint {
    private static func octets(_ value: String) -> [UInt8]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, (part.count == 1 || part.first != "0"), part.allSatisfy({ $0.isASCII && $0.isNumber }), let octet = UInt8(part) else { return nil }
            result.append(octet)
        }
        return result
    }
    private static func isPrivate(_ value: [UInt8]) -> Bool {
        value[0] == 10 || (value[0] == 172 && (16...31).contains(value[1])) || (value[0] == 192 && value[1] == 168)
    }
    static func permits(localIP: String?, targetIP: String) -> Bool {
        guard let localIP, let local = octets(localIP), let target = octets(targetIP), isPrivate(local), isPrivate(target) else { return false }
        return local.prefix(3) == target.prefix(3) && local[3] != target[3] && target[3] != 0 && target[3] != 255
    }
}


// Offline, standard Classic Bluetooth HID input metadata. Only a successful
// L2CAP connection response paired with its HID Interrupt PSM request proves
// a channel; unclassified dynamic-channel DATA/Input headers are candidates only.
struct ClassicHIDSummary: Codable, Equatable, Sendable {
    var confirmed = 0
    var candidates = 0
    var consistent: Bool { confirmed >= 0 && candidates >= 0 }
}
// Session-relative metadata only. No payload, keys, addresses or absolute log times
// are exported. Offsets are hypotheses: a matching window does not prove clock correctness.
struct WizardLogWindowSpec: Sendable {
    let start: Double
    let end: Double
    let epochOrigin: Double
    let phases: [WizardTimelineEvent]
    let offsets: [Int]
    let marks: [WizardInputMark]
    let inputCapture: WizardInputCapture?
    init?(timeline: [WizardTimelineEvent], clockValid: Bool, omitted: Int, simulated: Bool = false, timezoneOffset: Int = 0, marks: [WizardInputMark] = [], inputCapture: WizardInputCapture? = nil) {
        guard clockValid, omitted == 0, !simulated,
              !timeline.isEmpty, timeline.count <= 256,
              timeline.allSatisfy({ $0.epochSeconds.isFinite && $0.elapsedSeconds.isFinite && $0.elapsedSeconds >= 0 }),
              zip(timeline, timeline.dropFirst()).allSatisfy({ $0.0.epochSeconds <= $0.1.epochSeconds && $0.0.elapsedSeconds <= $0.1.elapsedSeconds }),
              let anchor = timeline.last(where: { $0.stage == .baselineStart }),
              let end = timeline.last(where: { $0.stage == .observationDone })?.epochSeconds,
              end > anchor.epochSeconds, end-anchor.epochSeconds <= 900,
              marks.count <= 64, marks.allSatisfy({ $0.consistent }),
              zip(marks,marks.dropFirst()).allSatisfy({ $0.0.elapsedSeconds <= $0.1.elapsedSeconds }) else { return nil }
        let origin = anchor.epochSeconds-anchor.elapsedSeconds
        guard timeline.allSatisfy({ abs($0.epochSeconds-origin-$0.elapsedSeconds) <= 5 }) else { return nil }
        let start = anchor.epochSeconds
        self.start = start; self.end = end
        self.epochOrigin = origin; self.marks = marks
        self.inputCapture = inputCapture?.consistent == true && inputCapture?.omittedIntervals == 0 ? inputCapture : nil
        self.phases = timeline.filter { $0.epochSeconds >= start && $0.epochSeconds < end }
        // 8 hours is a tested historical offset, not a universal rule. Also test
        // the device's current time-zone offset (both signs), if different.
        let zone = (-50400...50400).contains(timezoneOffset) ? timezoneOffset : 0
        self.offsets = [0] + Set([28800,-28800,zone,-zone]).filter { $0 != 0 }.sorted()
    }
    func captureState(at epoch: Double) -> String {
        let elapsed = epoch-epochOrigin
        guard let inputCapture else { return "unknown" }
        for interval in inputCapture.intervals {
            guard let end = interval.endSeconds, elapsed >= interval.startSeconds, elapsed < end else { continue }
            return interval.state == .listening && interval.reason == .active ? "listening" : "paused"
        }
        return "unknown"
    }
}
struct WizardLogWindowCheck: Codable, Equatable, Sendable {
    let offsetSeconds: Int
    var records = 0
    var confirmedHID = 0
    var candidateHID = 0
    var foregroundHID = 0
    var backgroundHID = 0
    var unknownHID = 0
    var boundarySamples = false
    var listeningHID: Int? = nil
    var pausedHID: Int? = nil
    var unknownCoverageHID: Int? = nil
    func consistent(total: Int, hid: ClassicHIDSummary) -> Bool {
        let coverage = [listeningHID,pausedHID,unknownCoverageHID]
        let validCoverage = coverage.allSatisfy { $0 == nil } || (coverage.allSatisfy { $0 != nil && (0...confirmedHID).contains($0!) } && coverage.compactMap { $0 }.reduce(0,+) == confirmedHID)
        return validCoverage && (-50400...50400).contains(offsetSeconds) && (0...total).contains(records)
        && (0...hid.confirmed).contains(confirmedHID) && (0...hid.candidates).contains(candidateHID)
        && confirmedHID <= records && candidateHID <= records-confirmedHID
        && [foregroundHID,backgroundHID,unknownHID].allSatisfy { (0...confirmedHID).contains($0) }
        && foregroundHID + backgroundHID + unknownHID == confirmedHID && (!boundarySamples || records > 0)
    }
    static func valid(_ checks: [Self]?, total: Int, hid: ClassicHIDSummary) -> Bool {
        guard let checks else { return true }
        return (1...5).contains(checks.count) && checks.first?.offsetSeconds == 0
            && Set(checks.map(\.offsetSeconds)).count == checks.count
            && checks.allSatisfy { $0.consistent(total: total, hid: hid) }
    }
    var display: String {
        "时钟假设 \(offsetSeconds >= 0 ? "+" : "")\(offsetSeconds)s：窗内 \(records) 条，HID \(confirmedHID)（前台 \(foregroundHID) / 后台 \(backgroundHID) / 未知 \(unknownHID)），候选 \(candidateHID)；测试窗两侧5秒内\(boundarySamples ? "均有日志" : "未确认均有日志")"
    }
}
struct WizardLogWindowTracker {
    let spec: WizardLogWindowSpec
    private var beforeBoundary: [Bool]
    private var afterBoundary: [Bool]
    private var checks: [WizardLogWindowCheck]
    init(_ spec: WizardLogWindowSpec) {
        self.spec = spec; checks = spec.offsets.map { .init(offsetSeconds: $0) }
        for i in checks.indices { checks[i].listeningHID = 0; checks[i].pausedHID = 0; checks[i].unknownCoverageHID = 0 }
        beforeBoundary = Array(repeating:false,count:spec.offsets.count); afterBoundary = beforeBoundary
    }
    mutating func observe(epoch: Double, hid: Int) {
        guard epoch.isFinite else { return }
        for i in checks.indices {
            let t = epoch - Double(checks[i].offsetSeconds)
            if t >= spec.start-5, t <= spec.start { beforeBoundary[i] = true }
            if t >= spec.end, t <= spec.end+5 { afterBoundary[i] = true }
            guard t >= spec.start, t < spec.end else { continue }
            checks[i].records += 1
            if hid == 2 { checks[i].candidateHID += 1 }
            if hid == 1 {
                checks[i].confirmedHID += 1
                switch spec.captureState(at: t) {
                case "listening": checks[i].listeningHID! += 1
                case "paused": checks[i].pausedHID! += 1
                default: checks[i].unknownCoverageHID! += 1
                }
                var phase = 0
                for e in spec.phases where e.epochSeconds <= t {
                    switch e.stage {
                    case .leftForeground: phase = 1
                    case .returnedForeground: phase = 0
                    case .interrupted, .reopenedAfterBackground: phase = 2
                    default: break
                    }
                }
                switch phase {
                case 0: checks[i].foregroundHID += 1
                case 1: checks[i].backgroundHID += 1
                default: checks[i].unknownHID += 1
                }
            }
        }
    }
    func finish() -> [WizardLogWindowCheck] {
        checks.enumerated().map { i, item in
            var c = item
            c.boundarySamples = item.records > 0 && beforeBoundary[i] && afterBoundary[i]
            return c
        }
    }
}

// B49: bounded reconstruction diagnostics and anonymous HID evidence. Aliases are
// local to one member and one connection generation, never stable device IDs.
struct WizardACLDiagnostics: Codable, Equatable, Sendable {
    var complete = 0, reassembled = 0, fragmentStarts = 0, continuations = 0
    var discarded = 0, malformed = 0, limitDrops = 0, pending = 0
    func consistent(records: Int) -> Bool {
        [complete,reassembled,fragmentStarts,continuations,discarded,malformed,limitDrops].allSatisfy { (0...records).contains($0) }
        && reassembled <= complete && (0...64).contains(pending)
    }
}
struct WizardHIDPosition: Codable, Equatable, Sendable {
    let offsetSeconds: Int
    let elapsedSeconds: Double
    let captureState: String
    var consistent: Bool { (-50400...50400).contains(offsetSeconds) && elapsedSeconds.isFinite && elapsedSeconds >= 0 && elapsedSeconds < 900 && ["listening","paused","unknown"].contains(captureState) }
}
struct WizardHIDSample: Codable, Equatable, Sendable {
    let recordIndex: Int
    let sourceAlias: Int
    let channelAlias: Int
    let patternAlias: Int
    let confirmed: Bool
    let payloadBytes: Int
    let changed: Bool?
    let relativeSeconds: Double?
    var windows: [WizardHIDPosition]?
}
struct WizardHIDMarkCheck: Codable, Equatable, Sendable {
    let markIndex: Int
    let offsetSeconds: Int
    var matchedReports = 0
    var nearestDeltaSeconds: Double? = nil
    var sourceAliases: [Int] = []
    var omittedSourceAliases = 0
}
struct WizardProtocolEvidence: Codable, Equatable, Sendable {
    var acl = WizardACLDiagnostics()
    var hidSamples: [WizardHIDSample] = []
    var omittedHIDSamples = 0
    var sourceCount = 0, channelCount = 0, patternCount = 0
    var markChecks: [WizardHIDMarkCheck]? = nil
    var mediaWire: B50WireSummary? = nil
    func consistent(records: Int, hid: ClassicHIDSummary) -> Bool {
        guard records >= 0, hid.confirmed >= 0, hid.candidates >= 0, hid.confirmed <= records, hid.candidates <= records-hid.confirmed else { return false }
        let hits = hid.confirmed+hid.candidates
        guard (mediaWire?.consistent(records:records) ?? true), acl.consistent(records: records), (0...256).contains(sourceCount), (0...1024).contains(channelCount), (0...512).contains(patternCount),
              hidSamples.count <= 512, omittedHIDSamples >= 0, omittedHIDSamples <= hits, hidSamples.count == hits-omittedHIDSamples else { return false }
        guard hidSamples.filter({ $0.confirmed }).count <= hid.confirmed,
              hidSamples.filter({ !$0.confirmed }).count <= hid.candidates,
              zip(hidSamples,hidSamples.dropFirst()).allSatisfy({ $0.0.recordIndex < $0.1.recordIndex }) else { return false }
        for sample in hidSamples {
            guard (1...records).contains(sample.recordIndex), (0...sourceCount).contains(sample.sourceAlias), (0...channelCount).contains(sample.channelAlias),
                  (0...patternCount).contains(sample.patternAlias), (1...65534).contains(sample.payloadBytes) else { return false }
            if let t = sample.relativeSeconds, !t.isFinite || abs(t) > 604800 { return false }
            if let windows = sample.windows, windows.count > 5 || Set(windows.map(\.offsetSeconds)).count != windows.count || !windows.allSatisfy({ $0.consistent }) { return false }
        }
        if let marks = markChecks {
            guard marks.count <= 320, Set(marks.map { "\($0.markIndex):\($0.offsetSeconds)" }).count == marks.count else { return false }
            for mark in marks {
                guard (0...63).contains(mark.markIndex), (-50400...50400).contains(mark.offsetSeconds), (0...hits).contains(mark.matchedReports),
                      mark.sourceAliases.count <= 16, Set(mark.sourceAliases).count == mark.sourceAliases.count,
                      mark.sourceAliases.allSatisfy({ (0...sourceCount).contains($0) }), (0...256).contains(mark.omittedSourceAliases) else { return false }
                if let delta = mark.nearestDeltaSeconds { guard delta.isFinite, abs(delta) <= 2, mark.matchedReports > 0 else { return false } }
                else if mark.matchedReports != 0 { return false }
                if mark.matchedReports == 0 && (!mark.sourceAliases.isEmpty || mark.omittedSourceAliases != 0) { return false }
            }
        }
        return true
    }
}

enum BluetoothGenerationBoundary {
    case all, handle(Int)
    static func detect(type: UInt8, data: [UInt8]) -> Self? {
        if type == 0xFE { return .all } // PacketLogger controller boundary.
        guard type == 1, data.count >= 2, Int(data[1]) == data.count-2 else { return nil }
        func word(_ i: Int) -> Int { (Int(data[i]) | Int(data[i+1]) << 8) & 0xFFF }
        if data[0] == 0x10, data[1] == 1 { return .all } // Hardware Error.
        if data.count == 6, data[0] == 0x0E, data[3] == 0x03, data[4] == 0x0C, data[5] == 0 { return .all } // Successful Reset.
        if data.count >= 6, data[2] == 0, (data[0] == 5 && data[1] == 4 || data[0] == 3 && data[1] == 11) { return .handle(word(3)) }
        if data[0] == 0x3E, data.count >= 6, data[3] == 0,
           (data[2] == 0x01 && data[1] == 19 || data[2] == 0x0A && data[1] == 31) { return .handle(word(4)) }
        return nil
    }
}
struct BluetoothACLSDU {
    let handle: Int
    let direction: UInt8
    let cid: Int
    let data: [UInt8]
    let epoch: Double?
}
struct BluetoothACLAssembler {
    private struct Key: Hashable { let handle: Int; let direction: UInt8 }
    private struct Pending { let expected: Int; var data: [UInt8]; let epoch: Double? }
    private var fragments: [Key:Pending] = [:]
    private var counts = WizardACLDiagnostics()
    var diagnostics: WizardACLDiagnostics { var c = counts; c.pending = fragments.count; return c }
    private mutating func discard(_ key: Key) { if fragments.removeValue(forKey: key) != nil { counts.discarded += 1 } }
    mutating func observe(type: UInt8, data: [UInt8], epoch: Double? = nil) -> BluetoothACLSDU? {
        if let boundary = BluetoothGenerationBoundary.detect(type: type,data: data) {
            let keys: [Key]
            switch boundary { case .all: keys = Array(fragments.keys); case .handle(let h): keys = fragments.keys.filter { $0.handle == h } }
            for key in keys { discard(key) }
        }
        guard type == 2 || type == 3 else { return nil }
        guard data.count >= 4 else { counts.malformed += 1; return nil }
        func word(_ i: Int) -> Int { Int(data[i]) | Int(data[i+1]) << 8 }
        let flags = word(0), key = Key(handle: flags & 0xFFF,direction: type), pb = (flags >> 12) & 3
        guard word(2) == data.count-4 else { counts.malformed += 1; discard(key); return nil }
        let bytes = Array(data.dropFirst(4))
        var complete: [UInt8]
        var firstEpoch = epoch
        if pb == 1 {
            counts.continuations += 1
            // A continuation without a captured start can be valid traffic from
            // before this file. Count unavailable context, not a malformed ACL.
            guard var pending = fragments[key] else { counts.discarded += 1; return nil }
            guard !bytes.isEmpty, bytes.count <= pending.expected-pending.data.count else { counts.malformed += 1; discard(key); return nil }
            pending.data.append(contentsOf: bytes)
            if pending.data.count < pending.expected { fragments[key] = pending; return nil }
            fragments.removeValue(forKey:key); complete = pending.data; firstEpoch = pending.epoch; counts.reassembled += 1
        } else {
            discard(key)
            guard bytes.count >= 4 else { counts.malformed += 1; return nil }
            let expected = (Int(bytes[0]) | Int(bytes[1]) << 8)+4
            guard bytes.count <= expected else { counts.malformed += 1; return nil }
            if bytes.count < expected {
                counts.fragmentStarts += 1
                guard fragments.count < 64 else { counts.limitDrops += 1; return nil }
                fragments[key] = Pending(expected:expected,data:bytes,epoch:epoch); return nil
            }
            complete = bytes
        }
        counts.complete += 1
        return BluetoothACLSDU(handle:key.handle,direction:type,cid:Int(complete[2]) | Int(complete[3]) << 8,data:Array(complete.dropFirst(4)),epoch:firstEpoch)
    }
}

// Counts per archive member (rotated logs can overlap, never a unique event total).
struct ArchiveHIDSummary: Codable, Equatable, Sendable {
    struct Member: Codable, Equatable, Sendable {
        let records: Int
        let hid: ClassicHIDSummary
        var sessionChecks: [WizardLogWindowCheck]? = nil
        var protocolEvidence: WizardProtocolEvidence? = nil
        var consistent: Bool { (1...300000).contains(records) && hid.consistent && hid.confirmed <= records && hid.candidates <= records-hid.confirmed && WizardLogWindowCheck.valid(sessionChecks, total: records, hid: hid) && (protocolEvidence?.consistent(records:records,hid:hid) ?? true) }
    }
    var members: [Member] = []
    var unreadable = 0
    var consistent: Bool { unreadable >= 0 && unreadable <= 8 && members.count <= 8-unreadable && members.allSatisfy { $0.consistent } }
}
struct ClassicHIDObserver {
    private struct Channel: Hashable { let handle: Int; let direction: UInt8; let cid: Int }
    private struct Request: Hashable { let handle: Int; let direction: UInt8; let identifier: UInt8 }
    private struct Setup { let psm: Int; let source: Int }
    private struct Pattern: Hashable { let channel: Int; let bytes: Data }
    private var pending: [Request: Setup] = [:]
    private var channels: [Channel:Channel] = [:]
    private var mediaChannels: [Channel:Channel] = [:]
    private var assembler = BluetoothACLAssembler()
    private var sourceAliases: [Int:Int] = [:], channelAliases: [Channel:Int] = [:]
    private var patterns: [Pattern:Int] = [:], lastPayloads: [Int:Data] = [:]
    private var evidence = WizardProtocolEvidence()
    private var firstHIDTime: Double?
    private var recordCount = 0
    private let window: WizardLogWindowSpec?
    private var markSources: [Set<Int>] = []
    private(set) var lastSDU: BluetoothACLSDU?
    private(set) var summary = ClassicHIDSummary()
    var protocolEvidence: WizardProtocolEvidence { var result = evidence; result.acl = assembler.diagnostics; return result }
    init(window: WizardLogWindowSpec? = nil) {
        self.window = window
        evidence.mediaWire = B50WireSummary()
        if let window, !window.marks.isEmpty {
            evidence.markChecks = window.marks.indices.flatMap { mark in window.offsets.map { WizardHIDMarkCheck(markIndex:mark,offsetSeconds:$0) } }
            markSources = Array(repeating:Set<Int>(),count:evidence.markChecks!.count)
        }
    }
    private func word(_ data: [UInt8], _ i: Int) -> Int { Int(data[i]) | Int(data[i+1]) << 8 }
    private mutating func removeChannel(_ key: Channel) {
        let peer = channels.removeValue(forKey:key)
        let mediaPeer = mediaChannels.removeValue(forKey:key)
        for item in [key,peer,mediaPeer].compactMap({ $0 }) {
            channels.removeValue(forKey:item);mediaChannels.removeValue(forKey:item)
            if let alias = channelAliases.removeValue(forKey:item) { lastPayloads.removeValue(forKey:alias) }
        }
    }
    @discardableResult mutating func observe(type: UInt8, data: [UInt8], epoch: Double? = nil) -> Int {
        recordCount += 1
        if let boundary = BluetoothGenerationBoundary.detect(type:type,data:data) {
            switch boundary {
            case .all:
                pending.removeAll(); channels.removeAll(); mediaChannels.removeAll(); sourceAliases.removeAll(); channelAliases.removeAll(); lastPayloads.removeAll()
            case .handle(let handle):
                pending = pending.filter { $0.key.handle != handle }
                let keys = Set(channels.keys.filter { $0.handle == handle }).union(mediaChannels.keys.filter { $0.handle == handle }).union(channelAliases.keys.filter { $0.handle == handle })
                for key in keys { removeChannel(key) }
                sourceAliases.removeValue(forKey:handle)
            }
        }
        lastSDU = assembler.observe(type:type,data:data,epoch:epoch)
        guard let sdu = lastSDU else { return 0 }
        let handle = sdu.handle, cid = sdu.cid, data = sdu.data, reverse: UInt8 = type == 2 ? 3 : 2
        if cid == 1 {
            var i = 0
            while i+4 <= data.count {
                let code = data[i], identifier = data[i+1], length = word(data,i+2), start = i+4
                guard start+length <= data.count else { break }
                if code == 2, length == 4 {
                    let key = Request(handle:handle,direction:type,identifier:identifier)
                    pending.removeValue(forKey:key)
                    if word(data,start+2) >= 0x40 {
                        if pending.count >= 4096 { pending.removeAll() }
                        pending[key] = Setup(psm:word(data,start),source:word(data,start+2))
                    }
                } else if code == 3, length == 8 {
                    let key = Request(handle:handle,direction:reverse,identifier:identifier)
                    let dest = word(data,start), source = word(data,start+2), result = word(data,start+4)
                    if let setup = pending[key], source == setup.source {
                        if result == 0, dest >= 0x40 {
                            let a = Channel(handle:handle,direction:reverse,cid:dest), b = Channel(handle:handle,direction:type,cid:source)
                            // Any successful replacement, including another PSM, ends old evidence for both endpoints.
                            removeChannel(a); removeChannel(b)
                            if channels.count >= 8192 { channels.removeAll() }
                            if setup.psm == 0x13 { channels[a] = b; channels[b] = a }
                            if setup.psm == 0x17 { if mediaChannels.count >= 8192 { mediaChannels.removeAll() }; mediaChannels[a] = b;mediaChannels[b] = a }
                        }
                        if result != 1 { pending.removeValue(forKey:key) }
                    }
                } else if code == 1, length >= 2 {
                    pending.removeValue(forKey:Request(handle:handle,direction:reverse,identifier:identifier))
                } else if (code == 6 || code == 7), length == 4 {
                    let requestDirection = code == 6 ? type : reverse
                    let responseDirection = code == 6 ? reverse : type
                    let a = Channel(handle:handle,direction:requestDirection,cid:word(data,start)), b = Channel(handle:handle,direction:responseDirection,cid:word(data,start+2))
                    if channels[a] == b || mediaChannels[a] == b { removeChannel(a) }
                }
                i = start+length
            }
            return 0
        }
        let key = Channel(handle:handle,direction:type,cid:cid)
        if mediaChannels[key] != nil {
            let classification = B50AVRCP.classify(data)
            let positions: [B50WirePosition]? = window.map { spec in
                guard let epoch, epoch.isFinite else { return [] }
                return spec.offsets.compactMap { offset in
                    let t=epoch-Double(offset), elapsed=t-spec.epochOrigin
                    guard t >= spec.start, t < spec.end, (0..<900).contains(elapsed) else { return nil }
                    return .init(offsetSeconds:offset,elapsedSeconds:elapsed)
                }
            }
            evidence.mediaWire?.observe(classification,record:recordCount,incoming:type == 3,positions:positions)
            return 0
        }
        guard type == 3, cid >= 0x40, data.count >= 2, data[0] == 0xA1 else { return 0 }
        let confirmed = channels[key] != nil
        if confirmed { summary.confirmed += 1 } else { summary.candidates += 1 }
        recordSample(key:key,data:Array(data.dropFirst()),confirmed:confirmed,epoch:epoch)
        return confirmed ? 1 : 2
    }
    private mutating func recordSample(key: Channel, data: [UInt8], confirmed: Bool, epoch: Double?) {
        if sourceAliases[key.handle] == nil, evidence.sourceCount < 256 { evidence.sourceCount += 1; sourceAliases[key.handle] = evidence.sourceCount }
        if channelAliases[key] == nil, evidence.channelCount < 1024 { evidence.channelCount += 1; channelAliases[key] = evidence.channelCount }
        let source = sourceAliases[key.handle] ?? 0, channel = channelAliases[key] ?? 0
        var pattern = 0, changed: Bool?
        if channel != 0, data.count <= 256 {
            let bytes = Data(data), patternKey = Pattern(channel:channel,bytes:bytes)
            if let previous = lastPayloads[channel] { changed = previous != bytes }
            lastPayloads[channel] = bytes
            if patterns[patternKey] == nil, evidence.patternCount < 512 { evidence.patternCount += 1; patterns[patternKey] = evidence.patternCount }
            pattern = patterns[patternKey] ?? 0
        } else if channel != 0 { lastPayloads.removeValue(forKey:channel) }
        var relative: Double?, positions: [WizardHIDPosition]?
        if let epoch, epoch.isFinite {
            if firstHIDTime == nil { firstHIDTime = epoch }
            let delta = epoch-firstHIDTime!
            if abs(delta) <= 604800 { relative = delta }
            if let window {
                positions = window.offsets.compactMap { offset in
                    let t = epoch-Double(offset), elapsed = t-window.epochOrigin
                    guard t >= window.start, t < window.end, elapsed >= 0, elapsed < 900 else { return nil }
                    return WizardHIDPosition(offsetSeconds:offset,elapsedSeconds:elapsed,captureState:window.captureState(at:t))
                }
                if evidence.markChecks != nil {
                    for i in evidence.markChecks!.indices {
                        let mark = evidence.markChecks![i]
                        let d = epoch-Double(mark.offsetSeconds)-window.epochOrigin-window.marks[mark.markIndex].elapsedSeconds
                        guard abs(d) <= 2 else { continue }
                        evidence.markChecks![i].matchedReports += 1
                        if mark.nearestDeltaSeconds == nil || abs(d) < abs(mark.nearestDeltaSeconds!) { evidence.markChecks![i].nearestDeltaSeconds = d }
                        markSources[i].insert(source)
                        evidence.markChecks![i].sourceAliases = Array(markSources[i].sorted().prefix(16))
                        evidence.markChecks![i].omittedSourceAliases = max(0,markSources[i].count-16)
                    }
                }
            }
        }
        if evidence.hidSamples.count < 512 { evidence.hidSamples.append(.init(recordIndex:recordCount,sourceAlias:source,channelAlias:channel,patternAlias:pattern,confirmed:confirmed,payloadBytes:data.count,changed:changed,relativeSeconds:relative,windows:positions)) }
        else { evidence.omittedHIDSamples += 1 }
    }
}

struct PKLGFilterSummary: Codable, Sendable {
    struct FrameMeta: Codable, Identifiable, Sendable {
        let id: Int
        let direction: String
        let handleHex: String
        let byteCount: Int
        let isNinebot5AA5: Bool
    }
    let fileLabel: String
    let fileBytes: UInt64
    let integrityStatus: String
    let corruptOffset: UInt64?
    let bytesInspected: UInt64
    let omittedPreviewRecords: Int
    let anomalies: [String]
    let totalRecords: Int
    let attPackets: Int
    let ninebotFrames: Int
    let ancsOrOtherFiltered: Int
    let coverageNote: String
    var classicHID: ClassicHIDSummary? = nil
    var sessionChecks: [WizardLogWindowCheck]? = nil
    var protocolEvidence: WizardProtocolEvidence? = nil
    var previewRecordCount: Int { frames.count }
    let frames: [FrameMeta]
}


// Shared streaming integrity implementation for local metadata preview only.
enum PKLGMetadataReader {
    /// 统一流式解析规范（与 Tools/desktop_diagnostics_companion.py 口径一致）：严格区分空文件、截断头、非法长度与截断载荷。
    static func parse(url: URL, maxReadBytes: UInt64 = 128 * 1024 * 1024, window: WizardLogWindowSpec? = nil) throws -> PKLGFilterSummary {
        let initial = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard initial.isRegularFile == true, initial.isSymbolicLink != true, let size = initial.fileSize, size >= 0, maxReadBytes >= 13 else { throw CocoaError(.fileReadCorruptFile) }
        let fileSize = UInt64(size)
        if fileSize == 0 {
            return PKLGFilterSummary(
                fileLabel: "local-log", fileBytes: 0,
                integrityStatus: "empty_file", corruptOffset: nil, bytesInspected: 0, omittedPreviewRecords: 0,
                anomalies: ["文件为空（0 字节），未捕获到任何蓝牙日志"],
                totalRecords: 0, attPackets: 0, ninebotFrames: 0, ancsOrOtherFiltered: 0,
                coverageNote: "范围：仅统计未分片的固定通道完整 ATT (CID 0x0004) Write/Notify/Indicate 元数据，默认脱敏。",
                frames: []
            )
        }

        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        var offset: UInt64 = 0
        var integrity = "valid"
        var corruptOffset: UInt64? = nil
        var anomalies: [String] = []
        var total = 0
        var attCount = 0
        var ninebotCount = 0
        var otherCount = 0
        var frames: [PKLGFilterSummary.FrameMeta] = []
        var frameID = 0
        var littleEndian: Bool? = nil
        var omittedPreview = 0
        var hidObserver = ClassicHIDObserver(window:window)
        var tracker = window.map(WizardLogWindowTracker.init)

        while offset < fileSize {
            try Task.checkCancellation()
            if offset + 13 > maxReadBytes && fileSize > maxReadBytes { integrity = "truncated_at_limit"; break }
            let hdr = try fh.read(upToCount: 13) ?? Data()
            if hdr.isEmpty { integrity = "truncated_header"; corruptOffset = offset; anomalies.append("文件提前结束"); break }
            if hdr.count < 13 {
                integrity = "truncated_header"
                corruptOffset = offset
                anomalies.append("偏移 \(offset) 处记录头不完整（仅 \(hdr.count)/13 字节）")
                break
            }
            let b = [UInt8](hdr)
            let lenBE = UInt64((UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3]))
            let lenLE = UInt64(UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24))
            if littleEndian == nil {
                if (9...65535).contains(lenBE) { littleEndian = false }
                else if (9...65535).contains(lenLE) { littleEndian = true }
            }
            guard let little = littleEndian else { integrity = "invalid_record_length"; corruptOffset = offset; break }
            let recLen = little ? lenLE : lenBE
            guard (9...65535).contains(recLen) else { integrity = "invalid_record_length"; corruptOffset = offset; break }
            let micros: UInt32 = little
                ? UInt32(b[8]) | UInt32(b[9]) << 8 | UInt32(b[10]) << 16 | UInt32(b[11]) << 24
                : UInt32(b[8]) << 24 | UInt32(b[9]) << 16 | UInt32(b[10]) << 8 | UInt32(b[11])
            guard micros < 1_000_000 else { integrity = "invalid_timestamp"; corruptOffset = offset; break }
            let endOffset = offset + 4 + recLen
            guard endOffset <= fileSize else { integrity = "truncated_payload"; corruptOffset = offset; break }
            guard endOffset <= maxReadBytes else { integrity = "truncated_at_limit"; break }

            let payloadLen = Int(recLen - 9)
            let payload: Data
            if payloadLen == 0 {
                payload = Data()
            } else {
                let chunk = try fh.read(upToCount: payloadLen) ?? Data()
                if chunk.count < payloadLen {
                    integrity = "truncated_payload"
                    corruptOffset = offset
                    anomalies.append("偏移 \(offset) 处载荷被截断（期望 \(payloadLen) 字节，实际 \(chunk.count) 字节）")
                    break
                }
                payload = chunk
            }
            offset += 13 + UInt64(payloadLen)
            total += 1

            let pType = b[12]
            let secBytes = Array(b[4..<8]); let seconds = (little ? Array(secBytes.reversed()) : secBytes).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let epoch = Double(seconds) + Double(micros)/1_000_000
            let hidKind = hidObserver.observe(type:pType, data:[UInt8](payload),epoch:epoch)
            tracker?.observe(epoch:epoch,hid:hidKind)
            if let sdu = hidObserver.lastSDU, sdu.cid == 0x0004, !sdu.data.isEmpty {
                let pb = sdu.data
                    attCount += 1
                    let attOp = pb[0]
                    if [0x12, 0x52, 0x1B, 0x1D].contains(attOp), pb.count > 3 {
                        let handle = Int(pb[1]) | (Int(pb[2]) << 8)
                        let valLen = pb.count - 3
                        let isNB = valLen >= 2 && pb[3] == 0x5A && pb[4] == 0xA5
                        if isNB { ninebotCount += 1 } else { otherCount += 1 }
                        if frames.count < 120 || (isNB && frames.count < 240) {
                            frameID += 1
                            frames.append(.init(
                                id: frameID,
                                direction: pType == 0x02 ? "TX" : "RX",
                                handleHex: String(format: "0x%04X", handle),
                                byteCount: valLen,
                                isNinebot5AA5: isNB
                            ))
                        } else { omittedPreview += 1 }
                    }
            }
        }
        // A source that changes during a coordinated read is not a verified complete file.
        let final = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if final?.fileSize != initial.fileSize || final?.contentModificationDate != initial.contentModificationDate { integrity = "source_changed" }
        if integrity == "truncated_at_limit" { anomalies.append("已在完整记录边界停止；达到本次读取上限，未检查剩余内容。") }
        else if integrity != "valid" && anomalies.isEmpty { anomalies.append("日志完整性异常：" + integrity) }

        var protocolEvidence = hidObserver.protocolEvidence
        if integrity != "valid" {
            // Valid prefixes remain useful, but a partial/changing file must not
            // produce complete-session or manual-mark association evidence.
            protocolEvidence.markChecks = nil
            if var wire=protocolEvidence.mediaWire { for i in wire.samples.indices { wire.samples[i].positions=nil };protocolEvidence.mediaWire=wire }
            for i in protocolEvidence.hidSamples.indices { protocolEvidence.hidSamples[i].windows = nil }
        }
        return PKLGFilterSummary(
            fileLabel: "local-log",
            fileBytes: fileSize,
            integrityStatus: integrity,
            corruptOffset: corruptOffset,
            bytesInspected: offset, omittedPreviewRecords: omittedPreview,
            anomalies: anomalies,
            totalRecords: total,
            attPackets: attCount,
            ninebotFrames: ninebotCount,
            ancsOrOtherFiltered: otherCount,
            coverageNote: "范围：完整固定通道 ATT 与经典 HID Interrupt 元数据，支持有界 HCI ACL 分片重组（64条未完成流，每条最多65535字节L2CAP载荷）；丢弃/限界/未完成数单列。未确认通道只作候选；匿名模式编号与手动标记附近的报告不证明物理键名或车辆身份。别名仅在单文件有效，不跨旋转文件合并；原件完整保留。",
            classicHID: hidObserver.summary, sessionChecks: integrity == "valid" ? tracker?.finish() : nil, protocolEvidence: protocolEvidence, frames: frames
        )
    }
}

// One app-level modal at a time, including system document pickers. A ticket
// belongs to an entire handoff; late callbacks from another ticket are inert.
// The view still waits for SwiftUI onDismiss before advancing this gate.
struct WizardPresentationGate {
    enum Stage: Equatable { case idle, presented, settling, working }
    private(set) var stage: Stage = .idle
    private(set) var ticket: UUID?
    var isBusy: Bool { stage != .idle }
    mutating func begin() -> UUID? {
        guard stage == .idle, ticket == nil else { return nil }
        let id = UUID(); ticket = id; stage = .presented; return id
    }
    func matches(_ id: UUID, _ expected: Stage) -> Bool {
        ticket == id && stage == expected && expected != .idle
    }
    @discardableResult mutating func advance(_ id: UUID, from expected: Stage, to next: Stage) -> Bool {
        guard matches(id, expected) else { return false }
        switch (expected, next) {
        case (.presented, .settling), (.settling, .presented), (.settling, .working), (.working, .presented):
            stage = next; return true
        default: return false
        }
    }
    mutating func finish(_ id: UUID) {
        guard ticket == id else { return }; stage = .idle; ticket = nil
    }
}


// Local filesystem policy, shared with the diagnostic UI. No paths or capacity
// values are included in a shareable diagnostic report.
enum WizardDiskBudget {
    static let reserve: Int64 = 64 * 1024 * 1024
    static func canRetain(bytes: Int64, available: Int64) -> Bool {
        bytes >= 0 && available >= reserve && bytes <= available - reserve
    }
}
enum WizardLocalFiles {
    static func isOriginalName(_ name: String) -> Bool {
        let prefix = "original-"
        let suffixes = [".tar.gz", ".pklg", ".tar", ".logarchive", ".zip", ".json", ".nbtsdk"]
        guard name.hasPrefix(prefix), let suffix = suffixes.first(where: { name.hasSuffix($0) }), name.count == prefix.count + 36 + suffix.count else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(suffix.count))) != nil
    }
    static func isSHA256(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.allSatisfy { "0123456789abcdef".contains($0) }
    }
    // Checks are positional and optional in older reports. A byte count from a
    // different retained file cannot be presented as this file's inspection.
    static func checksMatchReceipts(_ checks: [WizardLogCheck], receipts: [RawCaptureReceipt]) -> Bool {
        checks.count <= receipts.count && zip(checks, receipts).allSatisfy { check, receipt in
            check.isConsistent && (check.fileBytes == nil || check.fileBytes == receipt.bytes)
        }
    }
    // A corrupt pointer is retained verbatim before any replacement. The
    // existing archive and original directories are never removed by recovery.
    static func preservePointer(_ pointer: URL, root: URL) throws {
        try preserveRecord(pointer, root: root)
    }
    // Accept only internally named index/archive files immediately inside root.
    // In particular, never move a retained original or another directory.
    static func preserveRecord(_ file: URL, root: URL) throws {
        let name = file.lastPathComponent
        guard file.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              name == "current.json" || (file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil)
        else { throw CocoaError(.fileWriteInvalidFileName) }
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        let dir = root.appendingPathComponent("Recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(file.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString + ".json")
        try FileManager.default.moveItem(at: file, to: dest)
    }
    struct Inventory: Equatable, Sendable {
        var bytes: Int64 = 0
        var files = 0
        var stalePartials = 0
        var staleBytes: Int64 = 0
        var incomplete = false
    }
    private static func originalDirectories(_ root: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]).filter {
            guard UUID(uuidString: $0.lastPathComponent) != nil,
                  let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }
    private static func fileMetadata(_ file: URL) throws -> URLResourceValues {
        try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
    }
    private static func stale(_ file: URL, _ values: URLResourceValues, now: Date) -> Bool {
        guard file.lastPathComponent.hasSuffix(".partial"), isOriginalName(String(file.lastPathComponent.dropLast(8))),
              values.isRegularFile == true, values.isSymbolicLink != true, let modified = values.contentModificationDate else { return false }
        return now.timeIntervalSince(modified) >= 24 * 60 * 60
    }
    static func inventory(_ root: URL, now: Date = Date()) throws -> Inventory {
        var result = Inventory()
        for dir in try originalDirectories(root) {
            try Task.checkCancellation()
            do {
                for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    try Task.checkCancellation()
                    guard let values = try? fileMetadata(file) else { result.incomplete = true; continue }
                    guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size >= 0 else { continue }
                    let (sum, overflow) = result.bytes.addingReportingOverflow(Int64(size))
                    guard !overflow else { result.incomplete = true; continue }
                    result.bytes = sum; result.files += 1
                    if stale(file, values, now: now) { result.stalePartials += 1; result.staleBytes += Int64(size) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.incomplete = true }
        }
        return result
    }
    // Only abandoned, internally named temporary copies can be removed here.
    // Never follow symlinks, touch originals or remove a live import's directory.
    static func cleanStalePartials(_ root: URL, excluding activeID: UUID, now: Date = Date()) throws -> Int {
        var removed = 0
        for dir in try originalDirectories(root) where UUID(uuidString: dir.lastPathComponent) != activeID {
            try Task.checkCancellation()
            for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                if let values = try? fileMetadata(file), stale(file, values, now: now) {
                    try FileManager.default.removeItem(at: file); removed += 1
                }
            }
        }
        return removed
    }
    // User-confirmed cleanup of a completed noncurrent session. Only the
    // generated filenames from that session's receipts may be removed.
    static func cleanHistoricalOriginals(_ root: URL, id: UUID, activeID: UUID, names: [String]) throws -> Int {
        guard id != activeID, !names.isEmpty, names.count <= 16, Set(names.map { $0.lowercased() }).count == names.count,
              names.allSatisfy(isOriginalName) else { throw CocoaError(.fileWriteInvalidFileName) }
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) { return 0 }
        let values = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        var removed = 0
        // Validate all entries before removing any. Missing entries may reflect
        // a previously interrupted cleanup; already-missing files are harmless.
        let files = try names.compactMap { name -> URL? in
            let file = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let v = try fileMetadata(file)
            guard v.isRegularFile == true, v.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
            return file
        }
        for file in files {
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: file); removed += 1
        }
        return removed
    }

}

// The document picker reports destinations, not bytes or cloud sync status.
// Treat renamed or split outputs as requiring review, rather than success.
enum WizardExportReturn {
    static func matches(expectedNames: [String], returned: [URL]) -> Bool {
        guard !expectedNames.isEmpty, returned.count == expectedNames.count,
              Set(expectedNames).count == expectedNames.count,
              returned.allSatisfy({ $0.isFileURL }),
              Set(returned.map { $0.standardizedFileURL }).count == expectedNames.count,
              Set(returned.map(\.lastPathComponent)) == Set(expectedNames) else { return false }
        return Set(returned.map { $0.deletingLastPathComponent().standardizedFileURL }).count == 1
    }
}

// Manifest contains only local generated filenames, byte counts, SHA-256 and
// verification state. It never claims the destination provider copied bytes.
struct WizardIntegrityManifest: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let fileID: String
        let bytes: Int64
        let sha256: String
        let verification: String
        var valid: Bool {
            (fileID == "diagnostic-summary.json" || WizardLocalFiles.isOriginalName(fileID)) && bytes > 0 &&
                bytes <= 2 * 1024 * 1024 * 1024 && (fileID != "diagnostic-summary.json" || bytes < 1_000_000) && WizardLocalFiles.isSHA256(sha256) && verification == "verified_local"
        }
    }
    let schemaVersion: Int
    let scope: String
    let files: [Entry]
    init(files: [Entry]) { schemaVersion = 1; scope = "local_pre_export"; self.files = files }
    var valid: Bool {
        schemaVersion == 1 && scope == "local_pre_export" && (1...17).contains(files.count) &&
        files.filter { $0.fileID == "diagnostic-summary.json" }.count == 1 &&
        Set(files.map { $0.fileID.lowercased() }).count == files.count && files.allSatisfy(\.valid)
    }
}


// Shared production record and persistence layer, exercised without UIKit in tests.
struct WizardDraft: Codable {
    var schema = 1
    var id = UUID()
    var step = 1
    var startedWall = Date().timeIntervalSince1970
    var startedUptime: Double
    var clockValid = true
    var omittedEvents = 0
    var before: WizardObservation?
    var after: WizardObservation?
    var outcome: WizardOutcome = .notRecorded
    var timeline: [WizardTimelineEvent] = []
    var localLogs: [RawCaptureReceipt] = []
    var originalsPurged: Bool? = nil
    var logChecks: [WizardLogCheck]? = nil
    var userNotes: WizardUserNotes? = nil
    var operationEvidence: WizardOperationEvidence? = nil
    var vehicleProfile: WizardVehicleProfile? = nil
    var bleBroadcastStats: WizardBLEBroadcastStats? = nil
    var sdkEvidence: [WizardSDKEvidence]? = nil

    init(startedWall: Double = Date().timeIntervalSince1970, startedUptime: Double) {
        // New optional metadata fields retain compatibility with pre-B49 records.
        self.startedWall = startedWall; self.startedUptime = startedUptime
    }
    var metadataBudget: WizardMetadataBudgetStatus? = nil
    var captureBuild: String? = nil
    var buttonOnly: Bool? = nil
    var automaticGuidance: Bool? = nil
}

extension WizardDraft {
    func isValid(step: WizardStep) -> Bool {
        self.schema == 1 && self.step == step.rawValue && simulationConsistent && WizardCheckpoint.accepts(step: step, before: self.before, after: self.after,
            outcome: self.outcome, eventCount: self.timeline.count, logCount: self.localLogs.count,
            checkCount: self.logChecks?.count ?? 0, omitted: self.omittedEvents,
            startWall: self.startedWall, startUptime: self.startedUptime)
            && self.timeline.allSatisfy { CaptureSession.validWall($0.epochSeconds) && $0.elapsedSeconds.isFinite && $0.elapsedSeconds >= 0 }
            && (!self.clockValid || WizardClock.timelineConsistent(self.timeline, startWall: self.startedWall))
            && (self.operationEvidence?.consistent ?? true)
            && (step == .switchToNinebot || self.operationEvidence?.guidedKeys?.active != true)
            && (self.metadataBudget?.consistent ?? true)
            && (self.captureBuild == nil || ["0.9.24-B52","0.9.25-B53","0.9.26-B54","0.9.27-B55","0.9.28-B56","0.9.29-B57","0.9.30-B58","0.9.31-B59","0.9.32-B60","0.9.33-B61","0.9.34-B62","0.9.35-B63","0.9.36-B64","0.9.37-B65","0.9.38-B66","0.9.39-B67","0.9.40-B68","0.9.41-B69","0.9.42-B70","0.9.43-B71","0.9.44-B72","0.9.45-B73","0.9.46-B74","0.9.47-B75","0.9.48-B76","0.9.49-B77","0.9.53-B81","0.9.54-B82","0.9.55-B83","0.9.56-B84","0.9.57-B85","0.9.58-B86","0.9.59-B87","0.9.60-B88","0.9.61-B89","0.9.62-B90","0.9.63-B91","0.9.64-B92","0.9.65-B93","0.9.66-B94","0.9.67-B95","0.9.68-B96","0.9.69-B97","0.9.70-B98","0.9.71-B99","0.9.72-B100","0.9.73-B101","0.9.74-B102","0.9.75-B103","0.9.76-B104","0.9.77-B105","0.9.78-B106","0.9.79-B107","0.9.80-B108"].contains(self.captureBuild ?? ""))
            && (self.bleBroadcastStats?.consistent ?? true)
            && (self.buttonOnly != true || (self.operationEvidence.map { $0.foregroundCallbacks == 0 && $0.backgroundCallbacks == 0 && $0.foregroundScanStarts == 0 && $0.backgroundScanStarts == 0 && $0.activityObservation == nil } ?? true))
            // The operation monitor does not exist until the baseline has been saved.
            // Do not restore or report operation evidence from a premature checkpoint.
            && ((step != .readyBefore && step != .scanningBefore) || self.operationEvidence == nil)
            && WizardLocalFiles.checksMatchReceipts(self.logChecks ?? [], receipts: self.localLogs)
            && (self.originalsPurged != true || step == .done)
            && Set(self.localLogs.map { $0.filename.lowercased() }).count == self.localLogs.count
            && self.localLogs.allSatisfy { $0.bytes > 0 && $0.bytes <= 2 * 1024 * 1024 * 1024 && WizardLocalFiles.isOriginalName($0.filename) && WizardLocalFiles.isSHA256($0.sha256) }
            && (self.sdkEvidence?.count ?? 0) <= 8
            && Set((self.sdkEvidence ?? []).map(\.id)).count == (self.sdkEvidence?.count ?? 0)
            && (self.sdkEvidence ?? []).allSatisfy { evidence in
                evidence.isConsistent(requiringOriginal: true)
                    && (evidence.originalReceipt.map { self.localLogs.contains($0) } ?? true)
            }
    }
    // Legacy windows/evidence may be missing. Explicit simulated and real
    // observations, however, must never be merged into the same session.
    private var simulationConsistent: Bool {
        let windows = [before?.bleWindow, after?.bleWindow].compactMap { $0 }
        let simulationFlags = windows.map { $0.status == .simulated } + (operationEvidence.map { [$0.simulated] } ?? [])
        return !simulationFlags.contains(true) || !simulationFlags.contains(false)
    }
    var operationResultDescription: String {
        guard let operationEvidence else { return "操作阶段：无观察统计（未知）" }
        return "操作阶段：" + operationEvidence.callbackSummary
    }
    func reportJSON() -> String? {
        guard step == WizardStep.done.rawValue, isValid(step: .done) else { return nil }
        let report = WizardMetadataBudget.report(for: self)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(report) else { return nil }; return String(data: data, encoding: .utf8)
    }
    var logReadiness: WizardLogReadiness { .init(count: localLogs.count, checks: logChecks ?? [], purged: originalsPurged == true) }
}

enum WizardDraftStore {
    static func read(_ url: URL, expectedID: UUID? = nil) throws -> WizardDraft {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1..<1_000_000).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 1_000_000), data.count == size else { throw CocoaError(.fileReadCorruptFile) }
        let value = try JSONDecoder().decode(WizardDraft.self, from: data)
        guard expectedID == nil || expectedID == value.id, let phase = WizardStep(rawValue: value.step), value.isValid(step: phase), value.operationEvidence?.guidedKeys?.active != true else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
    static func writeCheckpoint(_ draft: WizardDraft, root: URL) throws {
        guard let phase = WizardStep(rawValue: draft.step), draft.isValid(step: phase) else { throw CocoaError(.fileWriteUnknown) }
        let data = try JSONEncoder().encode(draft)
        guard !data.isEmpty, data.count < 1_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try data.write(to: root.appendingPathComponent(draft.id.uuidString + ".json"), options: options)
        try data.write(to: root.appendingPathComponent("current.json"), options: options)
    }
}

// Separate retained copies, record structure, and container structure. An intact
// archive is not evidence that it contains any usable Bluetooth records.
struct WizardLogReadiness: Equatable {
    let count: Int
    let recordsValid: Int
    let containersOnly: Int
    let unverified: Int
    let failed: Int
    let limited: Int
    let uninspected: Int
    let purged: Bool
    init(count: Int, checks: [WizardLogCheck], purged: Bool = false) {
        self.count = max(0, count); self.purged = purged
        let checked = checks.prefix(self.count).filter { $0.isConsistent }
        recordsValid = checked.filter { $0.structure == .validRecords }.count
        containersOnly = checked.filter { $0.structure == .archiveChecked }.count
        unverified = self.count - recordsValid - containersOnly
        failed = checked.filter { [.empty, .corrupt, .readFailed].contains($0.structure) }.count
        limited = checked.filter { $0.structure == .limited }.count
        uninspected = unverified - failed - limited
    }
    var description: String {
        if purged { return "本机原件已清理；旧检查结果仅供参考。" }
        if count == 0 { return "未导入系统日志；不能确认系统通信记录。" }
        return "记录结构有效 \(recordsValid) 份；仅容器通过 \(containersOnly) 份；空白或失败 \(failed) 份；受限 \(limited) 份；未检查 \(uninspected) 份。通信覆盖未确认。"
    }
}
