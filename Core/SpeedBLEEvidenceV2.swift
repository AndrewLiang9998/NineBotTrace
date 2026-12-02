import Foundation

// Independently implemented from the public register descriptions documented in
// Verification/B88/References.md. No writes or register discovery are permitted.
enum SpeedAuxiliaryPolicy {
    static let registers: [UInt8] = [0xbd, 0x33, 0x24, 0x27, 0xb9, 0xba, 0xb5]
    static func permitsRead(_ register: UInt8) -> Bool { registers.contains(register) }
    static func unit(_ register: UInt8) -> String? {
        switch register {
        case 0xbd: return "W"
        case 0x33: return "V"
        case 0x24, 0x27: return "km/h"
        case 0xb9: return "km (0.1 km resolution)"
        case 0xba: return "s"
        case 0xb5: return "%"
        default: return nil
        }
    }
    static func decode(register: UInt8, payload: [UInt8]) -> Double? {
        guard payload.count == 2 else { return nil }
        let raw = UInt16(payload[0]) | UInt16(payload[1]) << 8
        switch register {
        case 0xbd: return Double(Int16(bitPattern: raw))
        case 0x33: let value = Double(raw) * 0.01; return (25...115).contains(value) ? value : nil
        case 0x24, 0x27: return raw <= 3000 ? Double(raw) * 0.1 : nil
        case 0xb9: return Double(raw) * 0.1
        case 0xba: return Double(raw)
        case 0xb5: return raw <= 100 ? Double(raw) : nil
        default: return nil
        }
    }
}

enum SpeedPacketPrivacyPolicy {
    static func exposesPayload(authenticated:Bool,source:UInt8,destination:UInt8,command:UInt8,register:UInt8,payloadBytes:Int,profile:SpeedVehicleProfile = .legacyUART) -> Bool {
        authenticated && source == profile.board && destination == profile.phone &&
        profile.replyCommands.contains(command) && profile.permitsRead(register) && payloadBytes == Int(profile.readLength)
    }
}

struct SpeedBLEPacketEvidence: Codable, Sendable, Equatable {
    struct Fragment: Codable, Sendable, Equatable {
        let notification: UInt64
        let offset: Int
        let bytes: [UInt8]
        let receivedUptime: Double
    }
    let linkID: UUID
    let direction: String
    let event: String
    let uptime: Double
    let firstReceiptUptime: Double?
    let decodedUptime: Double?
    let requestID: Int?
    let register: UInt8?
    let command: UInt8?
    let wire: [UInt8]?
    let plaintext: [UInt8]?
    let fragments: [Fragment]?
    let byteCount: Int
    let detail: String?
    var profileID: String? = nil
}

struct SpeedBLETimingEvidence: Codable, Sendable, Equatable {
    let linkID: UUID
    let requestID: Int?
    let event: String
    let uptime: Double
    let firstReceiptUptime: Double?
    let queuedUptime: Double?
    let value: Double?
    let unit: String?
    let detail: String?
}

// Bounds both bytes and callback bookkeeping. Extracted fragments contain ONLY
// the bytes of a known frame, never unrelated/auth bytes sharing a notification.
struct SpeedWireAssembler: Sendable {
    struct Byte: Sendable { let value: UInt8; let notification: UInt64; let offset: Int; let receipt: Double }
    struct Packet: Sendable {
        let bytes: [UInt8]
        let fragments: [SpeedBLEPacketEvidence.Fragment]
        var firstReceipt: Double { fragments.first?.receivedUptime ?? 0 }
        var lastReceipt: Double { fragments.last?.receivedUptime ?? 0 }
    }
    private var buffer: [Byte] = []
    private var nextNotification: UInt64 = 0
    private(set) var discardedBytes = 0
    var bufferedByteCount: Int { buffer.count }
    mutating func reset() { buffer.removeAll(keepingCapacity: true); nextNotification = 0; discardedBytes = 0 }
    mutating func append(_ data: Data, received: Double) -> [Packet] {
        guard received.isFinite, received >= 0 else { return [] }
        nextNotification &+= 1
        var packets: [Packet] = []
        for (offset, byte) in data.enumerated() {
            if buffer.count >= 1024 { buffer.removeFirst(); discardedBytes += 1 }
            buffer.append(.init(value: byte, notification: nextNotification, offset: offset, receipt: received))
            while !buffer.isEmpty {
                guard buffer[0].value == 0x5a else { buffer.removeFirst(); discardedBytes += 1; continue }
                guard buffer.count >= 2 else { break }
                guard buffer[1].value == 0xa5 else { buffer.removeFirst(); discardedBytes += 1; continue }
                guard buffer.count >= 3 else { break }
                let payloadLength = Int(buffer[2].value)
                guard payloadLength <= 242 else { buffer.removeFirst(); discardedBytes += 1; continue }
                let count = payloadLength + 13
                guard buffer.count >= count else { break }
                let slice = Array(buffer.prefix(count)); buffer.removeFirst(count)
                var fragments: [SpeedBLEPacketEvidence.Fragment] = []
                var cursor = 0
                while cursor < slice.count {
                    let first = slice[cursor]; var end = cursor + 1
                    while end < slice.count && slice[end].notification == first.notification && slice[end].offset == first.offset + end - cursor { end += 1 }
                    fragments.append(.init(notification: first.notification, offset: first.offset, bytes: slice[cursor..<end].map(\.value), receivedUptime: first.receipt))
                    cursor = end
                }
                packets.append(.init(bytes: slice.map(\.value), fragments: fragments))
            }
        }
        return packets
    }
}

// Used by the production controller and deterministic host replay. This owns
// stage progression, one outstanding read, rate scheduling and optional budget.
struct SpeedPollingCoordinator: Sendable {
    enum Mode: Equatable, Sendable { case idle, sweep(Int), confirmation(Int), auxiliary(Int), ready, ride, failed, complete }
    struct Request: Equatable, Sendable { let register: UInt8; let stage: String; let rate: Int }
    enum Action: Equatable, Sendable { case wait(Double), read(Request), ready, failed(String), completed }
    struct StageResult: Codable, Equatable, Sendable {
        let kind: String
        let started: Double
        let ended: Double
        let summary: SpeedRateSummary
    }
    private(set) var mode: Mode = .idle
    private(set) var selectedHz: Int?
    private(set) var stageStarted = 0.0
    private(set) var results: [StageResult] = []
    private(set) var disabledAuxiliary: Set<UInt8> = []
    private(set) var pending: Request?
    private var window: [SpeedReadObservation] = []
    private var lastSpeedQueued = -Double.infinity
    private var lastOptionalQueued = -Double.infinity
    private var rideStart = 0.0
    private var confirmationAttempts = 0
    private var currentLink: UUID?
    private var recoveryRequired = false
    private var pendingQueued = 0.0
    private var lastCompletedID = 0
    private(set) var profile: SpeedVehicleProfile = .legacyUART
    mutating func useProfile(_ value:SpeedVehicleProfile) { profile = value }
    var speedWindow: (stage:String, rate:Int)? {
        switch mode {
        case .sweep(let i): return ("rate-\(rates[i])", rates[i])
        case .confirmation(let rate): return ("confirm-\(rate)", rate)
        case .ride: return ("ride", selectedHz ?? 5)
        default: return nil
        }
    }
    private let rates: [Int]
    let rateSeconds: Double
    let confirmationSeconds: Double
    private(set) var rideSeconds: Double
    init(rates: [Int] = SpeedReplyPolicy.rates, rateSeconds: Double = 5, confirmationSeconds: Double = 30, rideSeconds: Double = SpeedRunPolicy.rideSeconds) {
        self.rates = rates.filter { $0 > 0 && $0 <= 50 }
        self.rateSeconds = max(1, rateSeconds); self.confirmationSeconds = max(5, confirmationSeconds); self.rideSeconds = max(1, rideSeconds)
    }
    mutating func begin(now: Double, linkID: UUID) {
        mode = rates.isEmpty ? .failed : .sweep(0); selectedHz = nil; stageStarted = now
        results = []; disabledAuxiliary = []; pending = nil; window = []; lastSpeedQueued = -.infinity; lastOptionalQueued = -.infinity
        confirmationAttempts = 0; currentLink = linkID; recoveryRequired = false; lastCompletedID = 0
    }
    var targetHz: Int {
        switch mode { case .sweep(let index): return rates[index]; case .confirmation(let rate): return rate; default: return selectedHz ?? 5 }
    }
    var stageLabel: String {
        switch mode {
        case .sweep(let index): return "\(rates[index]) Hz 读取测试 · \(index+1)/\(rates.count)"
        case .confirmation(let rate): return "\(rate) Hz 稳定性复验 · \(Int(confirmationSeconds)) 秒"
        case .auxiliary(let index): return "补充车辆信息 · \(min(index+1,profile.auxiliaryRegisters.count))/\(profile.auxiliaryRegisters.count)"
        case .ride: return "原厂车速 + GPS + 原始运动数据"
        default: return "测速采集"
        }
    }
    func progress(now: Double) -> Double {
        let sweepBudget = Double(rates.count) * rateSeconds
        let total = sweepBudget + confirmationSeconds * 2 + Double(profile.auxiliaryRegisters.count)
        switch mode {
        case .sweep(let index): return min(0.99, (Double(index)*rateSeconds + max(0,now-stageStarted))/total)
        case .confirmation: return min(0.99, (sweepBudget + Double(max(0,confirmationAttempts-1))*confirmationSeconds + max(0,now-stageStarted))/total)
        case .auxiliary(let index): return min(0.99,(sweepBudget+confirmationSeconds*2+Double(index))/total)
        case .ready, .complete: return 1
        case .ride: return min(0.99,max(0,now-rideStart)/rideSeconds)
        default: return 0
        }
    }
    mutating func beginRide(now: Double, linkID: UUID, rate: Int, duration: Int? = nil) {
        if let duration {
            guard SpeedRunPolicy.rideDurations.contains(duration) else { mode = .failed; return }
            rideSeconds = Double(duration)
        }
        guard now.isFinite, now >= 0, rates.contains(rate), rate <= 50 else { mode = .failed; return }
        selectedHz = rate; mode = .ride; rideStart = now; stageStarted = now; currentLink = linkID
        pending = nil; recoveryRequired = false; window = []; lastSpeedQueued = -.infinity; lastOptionalQueued = -.infinity
    }
    // A timeout poisons the old request/reply session. A fresh OS connection is
    // mandatory before accepting this recovery, even if its selected rate matches.
    mutating func resumeAfterDisconnect(now: Double, linkID: UUID, rate: Int, riding: Bool) -> Bool {
        guard now.isFinite, now >= 0, linkID != currentLink, rates.contains(rate), riding || confirmationAttempts < 2 else { return false }
        currentLink = linkID; pending = nil; window = []; recoveryRequired = false; selectedHz = rate
        stageStarted = now; lastSpeedQueued = -.infinity
        if riding { mode = .ride }
        else { mode = .confirmation(rate); confirmationAttempts += 1 }
        return true
    }
    mutating func complete(_ read: SpeedReadObservation, at now: Double? = nil) {
        guard let request = pending, read.register == request.register, read.stage == request.stage, read.targetHz == request.rate,
              read.linkID == currentLink, read.id > lastCompletedID, read.queuedUptime.isFinite, read.queuedUptime >= pendingQueued else { return }
        if read.result == "accepted" {
            guard let submitted = read.submittedUptime, let received = read.receivedUptime,
                  submitted.isFinite, received.isFinite, submitted >= read.queuedUptime, received >= submitted,
                  let value = read.value, value.isFinite, let raw = read.raw,
                  let source = read.source, let destination = read.destination, let command = read.command,
                  profile.decode(source:source,destination:destination,command:command,register:read.register,
                    payload:raw,expectedRegister:read.register,replyCommand:command) == value else { return }
        }
        lastCompletedID = read.id; pending = nil
        if read.register == profile.speedRegister {
            if mode != .ride { window.append(read) }
            if read.result != "accepted" {
                let ended = now ?? read.handledUptime ?? read.receivedUptime ?? read.queuedUptime
                switch mode {
                case .sweep(let index): _ = endStage(kind:"sweep",rate:rates[index],now:ended)
                case .confirmation(let rate): _ = endStage(kind:"confirmation",rate:rate,now:ended)
                default: break
                }
                recoveryRequired = true; mode = .failed
            }
        } else {
            if read.result != "accepted" { disabledAuxiliary.insert(read.register) }
            if case .auxiliary(let index) = mode { mode = .auxiliary(index+1) }
        }
    }
    mutating func markUnavailable(_ register: UInt8) { disabledAuxiliary.insert(register) }
    mutating func next(now: Double) -> Action {
        guard now.isFinite, now >= 0 else { mode = .failed; return .failed("invalidClock") }
        guard pending == nil else { return .wait(0.01) }
        guard !recoveryRequired else { return .failed("freshConnectionRequired") }
        switch mode {
        case .idle: return .wait(0.05)
        case .failed: return .failed("noConfirmedRate")
        case .ready: return .ready
        case .complete: return .completed
        case .sweep(let index):
            let rate = rates[index]
            if now-stageStarted >= rateSeconds {
                let result = endStage(kind:"sweep",rate:rate,now:now)
                if result.stable { selectedHz = rate }
                if result.stable && index+1 < rates.count { mode = .sweep(index+1) }
                else if let selectedHz { mode = .confirmation(selectedHz); confirmationAttempts = 1 }
                else { mode = .failed; return .failed("noStableRate") }
                stageStarted = now; window = []; lastSpeedQueued = -.infinity
                return next(now:now)
            }
            return speedRequest(now:now,rate:rate,stage:"rate-\(rate)")
        case .confirmation(let rate):
            if now-stageStarted >= confirmationSeconds {
                let result = endStage(kind:"confirmation",rate:rate,now:now)
                if result.stable { selectedHz = rate; mode = .auxiliary(0) }
                else if confirmationAttempts < 2, let lower = results.filter({ $0.kind == "sweep" && $0.summary.stable && $0.summary.targetHz < rate }).map({$0.summary.targetHz}).max() {
                    confirmationAttempts += 1; selectedHz = lower; mode = .confirmation(lower)
                } else { mode = .failed; return .failed("confirmationFailed") }
                stageStarted = now; window = []; lastSpeedQueued = -.infinity
                return next(now:now)
            }
            return speedRequest(now:now,rate:rate,stage:"confirm-\(rate)")
        case .auxiliary(let index):
            guard index < profile.auxiliaryRegisters.count else { mode = .ready; return .ready }
            let register = profile.auxiliaryRegisters[index]
            if disabledAuxiliary.contains(register) { mode = .auxiliary(index+1); return next(now:now) }
            let request = Request(register:register,stage:"auxiliary",rate:0); pending = request; pendingQueued = now; return .read(request)
        case .ride:
            if now-rideStart >= rideSeconds { mode = .complete; return .completed }
            let rate = selectedHz ?? 5, period = 1/Double(selectedHz ?? 5)
            let remaining = lastSpeedQueued + period - now
            let p95 = results.last(where:{$0.kind == "confirmation" && $0.summary.targetHz == rate && $0.summary.stable})?.summary.p95MS.map({$0/1000}) ?? .infinity
            // Optional reads run only in measured spare time. A failed optional
            // read is disabled. The parked auxiliary stage covers all rates.
            if let power = profile.powerRegister, profile.permitsRead(power), !disabledAuxiliary.contains(power), now-lastOptionalQueued >= 2,
               lastSpeedQueued >= rideStart, remaining >= max(0.002,p95*2), p95 <= period*0.25 {
                lastOptionalQueued = now; let request = Request(register:power,stage:"ride",rate:rate); pending = request; pendingQueued = now; return .read(request)
            }
            return speedRequest(now:now,rate:rate,stage:"ride")
        }
    }
    private mutating func speedRequest(now:Double,rate:Int,stage:String) -> Action {
        let delay = lastSpeedQueued + 1/Double(rate) - now
        if delay > 0.000001 { return .wait(delay) }
        lastSpeedQueued = now; let request = Request(register:profile.speedRegister,stage:stage,rate:rate); pending = request; pendingQueued = now; return .read(request)
    }
    private mutating func endStage(kind:String,rate:Int,now:Double) -> SpeedRateSummary {
        let summary = SpeedRateSummary.calculate(rate:rate,elapsed:max(0.001,now-stageStarted),reads:window,speedRegister:profile.speedRegister)
        results.append(.init(kind:kind,started:stageStarted,ended:now,summary:summary)); return summary
    }
}

// B94: only previously authorized candidates, no generated/guessed keys. All
// attempts are scoped to one verified vehicle and one explicit recovery budget.
struct HandshakeRecoveryPlanner: Sendable {
    struct Mode: Hashable, Sendable {
        let conservative: Bool
        let acknowledged: Bool
    }
    struct Attempt: Hashable, Sendable { let key: Data; let mode: Mode }
    private(set) var attempted: Set<Attempt> = []
    private(set) var rejected: Set<Data> = []
    static let maximumAttempts = 8
    func canAttempt(key: Data, mode: Mode) -> Bool {
        attempted.count < Self.maximumAttempts && !rejected.contains(key) && !attempted.contains(.init(key:key,mode:mode))
    }
    mutating func record(key: Data, mode: Mode) -> Bool {
        guard canAttempt(key:key,mode:mode) else { return false }
        return attempted.insert(.init(key:key,mode:mode)).inserted
    }
    mutating func reject(_ key: Data) { rejected.insert(key) }
    func next(keys: [Data], current: Mode, supportedAcknowledgements: [Bool]) -> Attempt? {
        guard attempted.count < Self.maximumAttempts else { return nil }
        // Prefer the negotiated/last-known good framing, change one dimension
        // at a time. Explicitly rejected credentials are never retried.
        var modes: [Mode] = []
        for ack in [current.acknowledged, !current.acknowledged] where supportedAcknowledgements.contains(ack) {
            for conservative in [current.conservative, !current.conservative] {
                let m = Mode(conservative:conservative,acknowledged:ack)
                if !modes.contains(m) { modes.append(m) }
            }
        }
        // Try known alternatives in a given transport before another transport.
        for mode in modes { for key in keys.prefix(2) where !rejected.contains(key) {
            let attempt = Attempt(key:key,mode:mode)
            if !attempted.contains(attempt) { return attempt }
        } }
        return nil
    }
}

// This is the existing B93 legacy UART family, not proof of a model or firmware.
// Unknown protocol families fail closed; model-specific registers must be backed
// by a new verified profile before they can be queried. No dynamic writes/scans.
struct SpeedVehicleProfile: Sendable, Equatable {
    let id: String
    let service: String
    let write: String
    let notify: String
    let protocolVersions: [UInt8]
    let board: UInt8
    let phone: UInt8
    let speedRegister: UInt8
    let speedScale: Double
    let powerRegister: UInt8?
    let readRegisters: [UInt8]
    let evidence: String
    let authBoard: UInt8 = 4
    let readCommand: UInt8
    let replyCommands: Set<UInt8> = [1,4]
    let readLength: UInt8 = 2
    var auxiliaryRegisters: [UInt8] { readRegisters.filter { $0 != speedRegister } }
    func unit(for register:UInt8) -> String? {
        guard permitsRead(register) else { return nil }
        return register == speedRegister ? "km/h" : SpeedAuxiliaryPolicy.unit(register)
    }
    func decode(source:UInt8, destination:UInt8, command:UInt8, register:UInt8, payload:[UInt8],
                expectedRegister:UInt8, replyCommand:UInt8?) -> Double? {
        guard source == board, destination == phone, replyCommands.contains(command),
              replyCommand == nil || command == replyCommand, register == expectedRegister,
              permitsRead(register), payload.count == Int(readLength) else { return nil }
        if register == speedRegister {
            let word = UInt16(payload[0]) | UInt16(payload[1]) << 8
            return word <= 3000 ? Double(word) * speedScale : nil
        }
        return SpeedAuxiliaryPolicy.decode(register:register, payload:payload)
    }
    static let legacyUART = Self(id:"ninebot-legacy-uart-v2v3-candidate",service:"6E400001-B5A3-F393-E0A9-E50E24DCCA9E",write:"6E400002-B5A3-F393-E0A9-E50E24DCCA9E",notify:"6E400003-B5A3-F393-E0A9-E50E24DCCA9E",protocolVersions:[2,3],board:0x01,phone:0x3e,speedRegister:0x26,speedScale:0.1,powerRegister:0xbd,readRegisters:[0x26]+SpeedAuxiliaryPolicy.registers,evidence:"B93 existing read-only protocol; model and physical speed unverified",readCommand:1)
    static let mmax2 = Self(id:"mmax2-two-wheeler-dis-v1",service:legacyUART.service,write:legacyUART.write,notify:legacyUART.notify,protocolVersions:[2,3],board:1,phone:62,speedRegister:38,speedScale:0.1,powerRegister:0xbd,readRegisters:[38]+SpeedAuxiliaryPolicy.registers,evidence:"NinebotDash 41a225c mainstreamTwoWheeler; owner-confirmed model family; firmware and physical speed unverified",readCommand:1)
    static func resolve(version: UInt8?) -> Self? {
        guard let version else { return legacyUART } // selected system peripheral: PRE identity + AUTH + fresh telemetry required
        return legacyUART.protocolVersions.contains(version) ? legacyUART : nil
    }
    func permitsRead(_ register: UInt8) -> Bool { readRegisters.contains(register) }
}

/// Data-driven active-read admission. Other models can still use passive tools.
/// A protocol version alone never identifies a compatible model. The user must
/// confirm the current model or have a matching persisted profile binding.
struct SpeedVehicleProfileCatalog {
    enum Support: String, Codable { case ownerConfirmedCandidate, passiveOnly, unsupportedProtocol }
    struct Entry { let model: String; let support: Support; let profile: SpeedVehicleProfile }
    static let entries = [Entry(model: "MMAX2", support: .ownerConfirmedCandidate, profile: .mmax2)]
    static func activeProfile(version: UInt8?, ownerConfirmed: Bool, systemInventory: Bool = false) -> SpeedVehicleProfile? {
        guard ownerConfirmed, let entry = entries.first, let version else { return nil }
        guard entry.profile.protocolVersions.contains(version) || (version == 0 && systemInventory) else { return nil }
        return entry.profile
    }
}

struct SpeedCaptureWindow: Codable, Sendable, Equatable {
    let windowID: UUID
    let linkID: UUID
    let stage: String
    let targetHz: Int
    let event: String
    let uptime: Double
    var outcome: String? = nil
    func ended(at time: Double, outcome:String = "completed") -> Self {
        .init(windowID:windowID,linkID:linkID,stage:stage,targetHz:targetHz,event:"speedWindowEnd",uptime:max(time,uptime),outcome:outcome)
    }
}

// V2 packets carry a serial modulo 65536. Reject duplicates, backward and
// ambiguous half-range jumps. Each fresh BLE epoch creates a new tracker.
struct SpeedResponseAssociation: Sendable {
    private var latest: UInt16?
    private(set) var generation = 0
    mutating func observe(_ counter: UInt16) -> Bool {
        if let latest {
            let distance = counter &- latest
            guard distance > 0, distance < 32768 else { return false }
            if counter < latest { generation += 1 }
        }
        latest = counter
        return true
    }
}
