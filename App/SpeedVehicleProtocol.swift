// V2 frame/crypto and authentication attempt policy from user-provided NineBotPlay B146 VehicleWake sources.
// See Verification/B83/Reuse.md and the retained upstream license.
import Foundation
import CommonCrypto
import Security

private func CWL(_ text: String, _ args: [String] = []) -> String {
    var result = text
    for (i, arg) in args.enumerated() { result = result.replacingOccurrences(of: "{\(i+1)}", with: arg) }
    return result
}

// Original: NinebotWakeVehicleBLEFrame.swift

/// Keep the normal negotiated write path. Only a fresh handshake after an
/// inconclusive AUTH uses BLE 4.0-sized fragments; the cipher still encrypts
/// one complete protocol frame, so fragments never consume extra counters.
enum VehicleBLEWritePolicy {
    static let fragmentDelay = 0.01
    static func maximumFragmentLength(negotiatedMaximum: Int, conservative: Bool) -> Int {
        guard negotiatedMaximum > 0 else { return 0 }
        return conservative ? min(20, negotiatedMaximum) : negotiatedMaximum
    }
}

// Original: NinebotWakeVehicleAuthenticationAttempts.swift (B146, verbatim except import above)
/// Keep verified rejections separate from unanswered exchanges. Each saved key
/// gets one normal handshake and at most one fresh handshake with conservative
/// UART fragments. Neither silence nor a link loss proves that a key is wrong.
public struct VehicleAuthenticationAttempts {
    public static let maximumUnconfirmedRounds = 2
    private var rejected = Set<Data>()
    private var unconfirmed = Set<Data>()
    private var unconfirmedRounds: [Data: Int] = [:]
    public init() {}

    public var hasUnconfirmedCandidate: Bool {
        unconfirmed.contains { !rejected.contains($0) && rounds(for: $0) < Self.maximumUnconfirmedRounds }
    }

    public func allExplicitlyRejected(from candidates: [Data]) -> Bool {
        !candidates.isEmpty && candidates.allSatisfy { rejected.contains($0) }
    }

    public func hasRetryableCandidate(from candidates: [Data]) -> Bool {
        candidates.contains { !rejected.contains($0) && rounds(for: $0) < Self.maximumUnconfirmedRounds }
    }

    public func requiresConservativeWrite(for key: Data) -> Bool { rounds(for: key) > 0 }

    private func rounds(for key: Data) -> Int { unconfirmedRounds[key, default: 0] }

    public mutating func reopenUnconfirmedRoundIfNeeded(from candidates: [Data]) {
        guard remaining(from: candidates).isEmpty else { return }
        unconfirmed.removeAll()
    }

    public mutating func markUnconfirmed(_ key: Data) {
        guard !rejected.contains(key) else { return }
        // Failure handling can observe both a timeout and its disconnect.
        // Count that physical attempt once, until a fresh round is opened.
        if unconfirmed.insert(key).inserted {
            unconfirmedRounds[key] = min(Self.maximumUnconfirmedRounds, rounds(for: key) + 1)
        }
    }

    public func remaining(from candidates: [Data]) -> [Data] {
        var seen = Set<Data>()
        return candidates.filter {
            !rejected.contains($0) && !unconfirmed.contains($0)
                && rounds(for: $0) < Self.maximumUnconfirmedRounds && seen.insert($0).inserted
        }
    }

    public mutating func reject(_ key: Data) {
        rejected.insert(key)
        unconfirmed.remove(key)
    }
}

/// Same-link PRE/AUTH retry policy shared by both phases. Based on the
/// actual Play B146 scheduleHandshakeRetry implementation; no new credentials, commands or crypto.
/// Time is monotonic; a busy write never consumes another attempt.
struct SpeedHandshakeRetryPolicy {
    enum Action: Equatable { case wait, resend, noReply, writeBlocked }
    static let maximumAttempts = 3
    static let retryInterval = 3.0
    static let maximumDuration = 12.0
    let started: Double
    private(set) var attempts = 0
    private(set) var completedAt: Double?
    private(set) var queuedAt: Double?
    mutating func noteSend(at now: Double) {
        attempts += 1; queuedAt = now; completedAt = nil
    }
    mutating func noteCompletion(at now: Double) {
        guard let queuedAt, now >= queuedAt else { return }
        completedAt = now
    }
    func action(at now: Double, busy: Bool) -> Action {
        guard now >= started else { return .wait }
        if now-started >= Self.maximumDuration {
            return busy || completedAt == nil ? .writeBlocked : .noReply
        }
        guard !busy, let completedAt, now-completedAt >= Self.retryInterval else { return .wait }
        return attempts < Self.maximumAttempts ? .resend : .noReply
    }
    func nextDelay(at now: Double, busy: Bool) -> Double {
        let remaining = max(0.01, started + Self.maximumDuration - now)
        guard !busy, let completedAt else { return min(0.15, remaining) }
        return min(remaining, max(0.01, completedAt + Self.retryInterval - now))
    }
}

// One owner-confirmed candidate, bounded waiting, and no extension from repeated
// pending acknowledgements. No acknowledgement is not evidence of rejection.
struct SpeedPairingWaitPolicy {
    enum Action: Equatable { case wait, resend, noReply, writeBlocked, confirmationTimeout }
    let started: Double
    private(set) var promptAt: Double?
    private(set) var attempts = 0
    private(set) var submittedAttempts = 0
    // Match B151's initial send + seven 2-second retries. Once the vehicle
    // requests physical confirmation, retain the same candidate for 60 s.
    static let retryInterval = 2.0
    static let maximumInitialSends = 8
    static let replyWindow = 16.0
    static let confirmationWindow = 60.0
    mutating func noteSend() { attempts += 1 }
    mutating func noteCompletion() { if submittedAttempts < attempts { submittedAttempts += 1 } }
    @discardableResult mutating func notePrompt(at now: Double) -> Bool {
        guard promptAt == nil, now >= started, now-started < Self.replyWindow else { return false }
        promptAt = now; return true
    }
    func remaining(at now: Double) -> Double {
        max(0, (promptAt.map { $0 + Self.confirmationWindow } ?? started + Self.replyWindow)-now)
    }
    func action(at now: Double, busy: Bool) -> Action {
        if remaining(at: now) <= 0 {
            if promptAt != nil { return .confirmationTimeout }
            return busy || submittedAttempts == 0 || submittedAttempts < attempts ? .writeBlocked : .noReply
        }
        if busy || (promptAt == nil && attempts >= Self.maximumInitialSends) { return .wait }
        return .resend
    }
}

public enum VehicleBLEFrameError: Error, LocalizedError, Equatable {
    case malformed
    case payloadTooLarge

    public var errorDescription: String? {
        switch self {
        case .malformed: return CWL("蓝牙帧格式或长度不正确")
        case .payloadTooLarge: return CWL("蓝牙帧数据超过 242 字节")
        }
    }
}

public struct VehicleBLEFrame: Equatable, Sendable {
    public static let maximumPayloadLength = 242
    public let src: UInt8
    public let dst: UInt8
    public let command: UInt8
    public let index: UInt8
    public let payload: Data

    public init(src: UInt8, dst: UInt8, command: UInt8, index: UInt8, payload: Data = Data()) {
        self.src = src
        self.dst = dst
        self.command = command
        self.index = index
        self.payload = payload
    }

    public func encode() throws -> Data {
        guard payload.count <= Self.maximumPayloadLength else { throw VehicleBLEFrameError.payloadTooLarge }
        return Data([0x5a, 0xa5, UInt8(payload.count), src, dst, command, index]) + payload
    }

    public static func decode(_ data: Data) throws -> VehicleBLEFrame {
        let bytes = [UInt8](data)
        guard bytes.count >= 7, bytes[0] == 0x5a, bytes[1] == 0xa5,
              bytes[2] <= maximumPayloadLength, bytes.count == Int(bytes[2]) + 7 else {
            throw VehicleBLEFrameError.malformed
        }
        return VehicleBLEFrame(src: bytes[3], dst: bytes[4], command: bytes[5], index: bytes[6],
                        payload: Data(bytes.dropFirst(7)))
    }
}

/// Reassembles arbitrary GATT notification fragments. Call from the session's serial queue.
/// A partial frame never holds more than 255 bytes, even if a notification contains garbage.
public final class VehicleBLEFrameAssembler {
    private var buffer = [UInt8]()
    private let trailerLength: Int
    private let maximumBufferedBytes: Int
    public var bufferedByteCount: Int { buffer.count }

    public init(encrypted: Bool = true, maxBufferedBytes: Int = 1024) {
        trailerLength = encrypted ? 13 : 7
        maximumBufferedBytes = max(255, maxBufferedBytes)
    }

    public func reset() { buffer.removeAll(keepingCapacity: true) }

    public func append(_ data: Data) -> [Data] {
        var frames = [Data]()
        for byte in data {
            if buffer.count >= maximumBufferedBytes { buffer.removeFirst() }
            buffer.append(byte)
            while !buffer.isEmpty {
                guard buffer[0] == 0x5a else { buffer.removeFirst(); continue }
                guard buffer.count >= 2 else { break }
                guard buffer[1] == 0xa5 else { buffer.removeFirst(); continue }
                guard buffer.count >= 3 else { break }
                guard Int(buffer[2]) <= VehicleBLEFrame.maximumPayloadLength else {
                    buffer.removeFirst(); continue
                }
                let length = Int(buffer[2]) + trailerLength
                guard buffer.count >= length else { break }
                frames.append(Data(buffer.prefix(length)))
                buffer.removeFirst(length)
            }
        }
        return frames
    }
}

// Original: NinebotWakeV2Crypto.swift (B146; unchanged implementation)
public enum V2CryptoError: Error, LocalizedError, Equatable {
    case invalidAuthParameter
    case authenticationFailed
    case staleSerial
    case serialExhausted
    case cipherFailure(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidAuthParameter: return CWL("蓝牙认证参数必须为 16 字节")
        case .authenticationFailed: return CWL("蓝牙消息认证失败")
        case .staleSerial: return CWL("蓝牙消息序号过期或重复")
        case .serialExhausted: return CWL("蓝牙消息序号已用尽，请重新连接")
        case .cipherFailure(let code): return CWL("蓝牙加密失败（{1}）", [String(code)])
        }
    }
}

/// The APK's legacy BleEncryption2Protocol primitive (also inherited by its v3 wrapper).
/// This does not implement the separate SDK/account-auth path. No keys leave this instance.
/// Mutable session state: all calls must run on the same serial queue.
public final class V2Crypto {
    private static let constant: [UInt8] = [0x97, 0xcf, 0xb8, 0x02, 0x84, 0x41, 0x43, 0xde,
                                            0x56, 0x00, 0x2b, 0x3b, 0x34, 0x78, 0x0a, 0x5d]
    private var key = V2Crypto.deriveKey(nil, nil)
    private var auth = [UInt8](repeating: 0, count: 16)
    private var txCounter: UInt32 = 0
    private var rxCounter: UInt32 = 0

    public init() {}

    // Internal initial state for independent native-vector and rollover tests.
    init(txCounter: UInt32, rxCounter: UInt32) {
        self.txCounter = txCounter
        self.rxCounter = rxCounter
    }

    public func resetSerial() {
        txCounter = 0
        rxCounter = 0
        auth = [UInt8](repeating: 0, count: 16)
        key = Self.deriveKey(nil, nil)
    }

    public func startSerial() {
        txCounter = 1
        rxCounter = 1
    }

    public func setAuthParam(_ data: Data) throws {
        guard data.count == 16 else { throw V2CryptoError.invalidAuthParameter }
        auth = [UInt8](data)
    }

    /// Pads/truncates each input to its first 16 bytes. Session code must truncate a BLE name
    /// to its LAST 16 UTF-8 bytes before calling this, matching the official name handling.
    public func setKey(_ first: Data?, _ second: Data?) throws {
        key = Self.deriveKey(first, second)
    }

    public func encrypt(_ plain: Data) throws -> Data {
        _ = try VehicleBLEFrame.decode(plain)
        let bytes = [UInt8](plain)
        let header = Array(bytes.prefix(3))
        let body = Array(bytes.dropFirst(3))
        let previous = max(txCounter, rxCounter)
        if previous == 0 {
            let mask = try aes(Self.constant)
            let encrypted = body.enumerated().map { $0.element ^ mask[$0.offset % 16] }
            let checksum = Self.checksum(body)
            return Data(header + encrypted + [0, 0, UInt8(truncatingIfNeeded: checksum),
                                               UInt8(checksum >> 8), 0, 0])
        }
        guard previous < UInt32.max else { throw V2CryptoError.serialExhausted }
        let serial = previous + 1
        let nonce = makeNonce(serial)
        let encrypted = try crypt(body, nonce: nonce)
        let tag = try makeTag(header: header, body: body, nonce: nonce)
        let output = Data(header + encrypted + tag + [UInt8(truncatingIfNeeded: serial >> 8),
                                                       UInt8(truncatingIfNeeded: serial)])
        txCounter = serial
        return output
    }

    public func decrypt(_ wire: Data) throws -> Data {
        let bytes = [UInt8](wire)
        guard bytes.count >= 13, bytes[0] == 0x5a, bytes[1] == 0xa5,
              Int(bytes[2]) <= VehicleBLEFrame.maximumPayloadLength, bytes.count == Int(bytes[2]) + 13 else {
            throw VehicleBLEFrameError.malformed
        }
        let bodyEnd = bytes.count - 6
        let header = Array(bytes.prefix(3))
        let encrypted = Array(bytes[3..<bodyEnd])
        let lowSerial = UInt32(bytes[bytes.count - 2]) << 8 | UInt32(bytes[bytes.count - 1])
        var highSerial = rxCounter & 0xffff0000
        if lowSerial & 0x8000 == 0, rxCounter & 0x8000 != 0 {
            guard highSerial < 0xffff0000 else { throw V2CryptoError.serialExhausted }
            highSerial += 0x10000
        }
        let serial = highSerial | lowSerial
        if serial == 0 {
            // Reject a downgrade/replayed PRE_COMM once authenticated serial mode has begun.
            guard rxCounter == 0, txCounter == 0 else { throw V2CryptoError.staleSerial }
            let mask = try aes(Self.constant)
            let body = encrypted.enumerated().map { $0.element ^ mask[$0.offset % 16] }
            let checksum = UInt16(bytes[bodyEnd + 2]) | UInt16(bytes[bodyEnd + 3]) << 8
            guard Self.checksum(body) == checksum else { throw V2CryptoError.authenticationFailed }
            return Data(header + body)
        }
        guard serial > rxCounter else { throw V2CryptoError.staleSerial }
        let nonce = makeNonce(serial)
        let body = try crypt(encrypted, nonce: nonce)
        let expected = try makeTag(header: header, body: body, nonce: nonce)
        var difference: UInt8 = 0
        for offset in 0..<4 { difference |= expected[offset] ^ bytes[bodyEnd + offset] }
        guard difference == 0 else { throw V2CryptoError.authenticationFailed }
        rxCounter = serial
        return Data(header + body)
    }

    private static func deriveKey(_ first: Data?, _ second: Data?) -> [UInt8] {
        func padded(_ value: Data?) -> [UInt8] {
            guard let value else { return constant }
            return Array(value.prefix(16)) + [UInt8](repeating: 0, count: max(0, 16 - value.count))
        }
        let input = padded(first) + padded(second)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        _ = input.withUnsafeBytes { CC_SHA1($0.baseAddress, CC_LONG(input.count), &digest) }
        return Array(digest.prefix(16))
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt16 {
        ~bytes.reduce(UInt16(0)) { $0 &+ UInt16($1) }
    }

    private func makeNonce(_ serial: UInt32) -> [UInt8] {
        [UInt8(serial >> 24), UInt8(truncatingIfNeeded: serial >> 16),
         UInt8(truncatingIfNeeded: serial >> 8), UInt8(truncatingIfNeeded: serial)] + auth.prefix(8)
    }

    private func crypt(_ input: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        var output = input
        for start in stride(from: 0, to: input.count, by: 16) {
            let block = UInt8(start / 16 + 1)
            let mask = try aes([1] + nonce + [0, 0, block])
            for offset in 0..<min(16, input.count - start) {
                output[start + offset] ^= mask[offset]
            }
        }
        return output
    }

    private func makeTag(header: [UInt8], body: [UInt8], nonce: [UInt8]) throws -> [UInt8] {
        var tag = try aes([0x59] + nonce + [0, 0, UInt8(body.count)])
        let additionalData = header + [UInt8](repeating: 0, count: 13)
        tag = try aes(zip(tag, additionalData).map { $0 ^ $1 })
        for start in stride(from: 0, to: body.count, by: 16) {
            var block = [UInt8](repeating: 0, count: 16)
            for offset in 0..<min(16, body.count - start) { block[offset] = body[start + offset] }
            tag = try aes(zip(tag, block).map { $0 ^ $1 })
        }
        let mask = try aes([1] + nonce + [0, 0, 0])
        return (0..<4).map { tag[$0] ^ mask[$0] }
    }

    private func aes(_ input: [UInt8]) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        var written = 0
        let status = key.withUnsafeBytes { keyBytes in
            input.withUnsafeBytes { inputBytes in
                output.withUnsafeMutableBytes { outputBytes in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode), keyBytes.baseAddress, 16, nil,
                            inputBytes.baseAddress, input.count, outputBytes.baseAddress,
                            outputBytes.count, &written)
                }
            }
        }
        guard status == kCCSuccess, written == 16 else { throw V2CryptoError.cipherFailure(status) }
        return output
    }
}

// Original: NinebotWakeAdvertisement.swift

public enum AdvertisementError: Error, LocalizedError, Equatable {
    case unsupportedManufacturer(UInt16)
    case malformed
    case checksumMismatch

    public var errorDescription: String? {
        switch self {
        case .unsupportedManufacturer: return CWL("不是支持的九号蓝牙广播")
        case .malformed: return CWL("九号蓝牙广播格式不完整")
        case .checksumMismatch: return CWL("九号蓝牙广播校验失败")
        }
    }
}

/// Input is CoreBluetooth's CBAdvertisementDataManufacturerDataKey value, INCLUDING the
/// two manufacturer bytes. IDs here match their raw on-air order, not Bluetooth LE integers.
public struct NinebotSpeedAdvertisement: Equatable, Sendable {
    public struct TLV: Equatable, Sendable {
        public let type: UInt8
        public let value: Data
    }

    public let manufacturerID: UInt16
    public let protocolVersion: UInt8
    public let model: UInt16?
    /// The official parser's `sn` candidate: its LAST type-1/type-2/type-3 value.
    /// This preserves authentication behavior, without asserting every value is a semantic SN.
    public let serialNumber: Data?
    public let rawTLVs: [TLV]
    public let isPowerConnected: Bool
    /// Follows the official parser's candidate length. Missing values use the session default;
    /// the session must still validate PRE_COMM payload bounds before extracting identity bytes.
    public var serialNumberLength: Int? { serialNumber?.count }
    public var supportsV2: Bool { protocolVersion == 2 }
    /// The official legacy path uses BleEncryption2Protocol and Encryption2Processor
    /// for both advertised versions. Eligibility permits a handshake, not an auth bypass.
    public var canAttemptLocalAuthentication: Bool { Self.canAttemptLocalAuthentication(version: protocolVersion) }
    public static func canAttemptLocalAuthentication(version: UInt8) -> Bool { version == 2 || version == 3 }

    public static func parse(manufacturerData: Data) throws -> NinebotSpeedAdvertisement {
        let raw = [UInt8](manufacturerData)
        guard raw.count >= 4 else { throw AdvertisementError.malformed }
        let manufacturer = UInt16(raw[0]) << 8 | UInt16(raw[1])
        guard [0x4e42, 0x4e43, 0x1f0f].contains(manufacturer) else {
            throw AdvertisementError.unsupportedManufacturer(manufacturer)
        }
        let payload = Array(raw[2..<(raw.count - 1)])
        let checksum = ~payload.reduce(UInt8(0)) { $0 &+ $1 }
        guard checksum == raw.last else { throw AdvertisementError.checksumMismatch }
        var version: UInt8
        var model: UInt16?
        var serial: Data?
        var tlvs = [TLV]()
        var power = false
        switch manufacturer {
        case 0x4e42:
            guard payload.count >= 2 else { throw AdvertisementError.malformed }
            version = payload[1]
            let kind = payload[0]
            if (1...15).contains(kind) {
                guard payload.count >= 4 else { throw AdvertisementError.malformed }
                model = UInt16(kind) << 8 | UInt16(payload[3])
            } else {
                model = UInt16(kind)
            }
            if kind == 51, payload.count >= 3 { power = payload[2] & 4 != 0 }
        case 0x4e43:
            guard payload.count >= 3 else { throw AdvertisementError.malformed }
            model = UInt16(payload[0]) << 8 | UInt16(payload[1])
            version = payload[2]
        default:
            guard !payload.isEmpty else { throw AdvertisementError.malformed }
            version = payload[0] & 0x0f
            var position = 1
            while position < payload.count {
                let marker = payload[position]
                position += 1
                let type = marker >> 5
                let length = Int(marker & 31)
                guard position + length <= payload.count else { throw AdvertisementError.malformed }
                let value = Array(payload[position..<(position + length)])
                position += length
                tlvs.append(TLV(type: type, value: Data(value)))
                switch type {
                case 0:
                    guard length == 2 else { throw AdvertisementError.malformed }
                    model = UInt16(value[0]) << 8 | UInt16(value[1])
                case 1, 2, 3:
                    guard length > 0 else { throw AdvertisementError.malformed }
                    // Source constants name these SN/PN/VIN, but the actual parser stores
                    // all three in `sn`; preserve last-value behavior for PRE_COMM length.
                    serial = Data(value)
                default: break
                }
            }
        }
        return NinebotSpeedAdvertisement(manufacturerID: manufacturer, protocolVersion: version,
                             model: model, serialNumber: serial, rawTLVs: tlvs,
                             isPowerConnected: power)
    }
}

// Original: NinebotWakeDiscoveryEvidence.swift

/// Evidence for one peripheral during one scan round. CoreBluetooth can split a
/// name, manufacturer data, and connectability across multiple callbacks. Packet
/// absence or corruption cannot revoke earlier verified protocol evidence.
public struct DiscoveryEvidence {
    public private(set) var advertisement: NinebotSpeedAdvertisement?
    public private(set) var localName = ""
    public private(set) var hasConnectableAdvertisement = false

    public var isEligible: Bool {
        advertisement?.canAttemptLocalAuthentication == true && !localName.isEmpty && hasConnectableAdvertisement
    }

    public init() {}

    /// Returns whether this round has verified manufacturer evidence. A verified
    /// unsupported protocol remains blocked for the rest of this round. Both v2
    /// and v3 may attempt the local handshake; successful auth remains mandatory.
    @discardableResult
    public mutating func merge(manufacturerData: Data?, localName: String?, isConnectable: Bool?) -> Bool {
        // A scan response can precede its manufacturer packet. These fields alone
        // are never eligibility, but must remain available for later verification.
        if let localName, !localName.isEmpty { self.localName = localName }
        if isConnectable == true { hasConnectableAdvertisement = true }
        if let manufacturerData, let verified = try? NinebotSpeedAdvertisement.parse(manufacturerData: manufacturerData) {
            // Preserve the original app's behavior for a verified manufacturer
            // packet without this optional CoreBluetooth field. Missing/invalid
            // manufacturer packets cannot establish this fallback evidence.
            if isConnectable == nil { hasConnectableAdvertisement = true }
            if advertisement == nil || advertisement?.canAttemptLocalAuthentication == true || !verified.canAttemptLocalAuthentication {
                advertisement = verified
            }
        }
        return advertisement != nil
    }
}

// Original: NinebotWakePairingRecovery.swift

/// Scoped to one explicit setup action. Transport retries retain this intent;
/// ordinary projection and cancellation never acquire permission to set a key.
struct NinebotWakePairingRecovery {
    enum Step: Equatable { case authenticate, pair, ownerActionRequired }
    private(set) var ownerRequestedSetup = false
    private(set) var needsFreshCandidate = false
    private(set) var candidatePrepared = false

    mutating func beginSetup(replacing: Bool = false) {
        ownerRequestedSetup = true
        needsFreshCandidate = replacing
        candidatePrepared = false
    }

    func nextStep(vehicleHasKey: Bool, hasCandidates: Bool) -> Step {
        if !needsFreshCandidate && vehicleHasKey && hasCandidates { return .authenticate }
        return ownerRequestedSetup ? .pair : .ownerActionRequired
    }

    mutating func didPersistCandidate() {
        needsFreshCandidate = false
        candidatePrepared = true
    }

    /// A saved stale key may be replaced only within explicit setup. If this
    /// intent already submitted a candidate, a negative AUTH must stop the loop.
    var canPairAfterRejectedCredentials: Bool { ownerRequestedSetup && !candidatePrepared }
    mutating func cancel() { self = Self() }
}

/// Existing Keychain JSON layout, separated from Security for production-core
/// tests. Never promote on SET_PWD acknowledgement alone.
struct NinebotWakeCredentialRecord: Codable, Equatable {
    enum Failure: Error { case invalidRecord }
    var confirmedKey: Data?
    var pendingKey: Data?
    var pendingWriteAcknowledged = false

    /// A write-ahead draft is not proof that the vehicle accepted a password.
    var hasUnacknowledgedDraftOnly: Bool {
        confirmedKey == nil && pendingKey != nil && !pendingWriteAcknowledged
    }
    var authenticationCandidates: [Data] {
        var result: [Data] = []
        if let pendingKey { result.append(pendingKey) }
        if let confirmedKey, !result.contains(confirmedKey) { result.append(confirmedKey) }
        return result
    }
    var isValid: Bool {
        // Explicit branches avoid Apple Swift's overload/type-checker timeout.
        if let confirmedKey {
            let length: Int = confirmedKey.count
            guard length == 16 || length == 32 else { return false }
        }
        if let pendingKey {
            let length: Int = pendingKey.count
            guard length == 16 || length == 32 else { return false }
        }
        if pendingWriteAcknowledged { return pendingKey != nil }
        return true
    }
    mutating func prepare(_ fresh: Data, replacing: Bool) throws -> Data {
        guard isValid, fresh.count == 32 else { throw Failure.invalidRecord }
        if !replacing, let pendingKey, pendingKey.count == 32 { return pendingKey }
        pendingKey = fresh
        pendingWriteAcknowledged = false
        return fresh
    }
    mutating func acknowledge(_ key: Data) throws {
        guard isValid, pendingKey == key else { throw Failure.invalidRecord }
        pendingWriteAcknowledged = true
    }
    mutating func confirm(_ key: Data) throws {
        guard isValid, pendingKey == key || confirmedKey == key else { throw Failure.invalidRecord }
        confirmedKey = key
        // Successful AUTH resolves an older uncommitted candidate too. Leaving
        // it first in the list would repeat the failed trial at every launch.
        pendingKey = nil
        pendingWriteAcknowledged = false
    }
}

// Original: NinebotWakeVehicleKeyStore.swift

/// Keys never leave the device's Keychain. Pending material is saved before SET_PWD,
/// so a connection loss after the vehicle writes it cannot discard the only copy.
struct NinebotVehicleKeyStore {
    typealias Record = NinebotWakeCredentialRecord

    enum Failure: LocalizedError {
        case system(OSStatus)
        case invalidRecord
        var errorDescription: String? {
            switch self {
            case .system(let code): return CWL("钥匙串无法访问（{1}）；请先解锁 iPhone。", [String(code)])
            case .invalidRecord: return CWL("保存的蓝牙密钥记录无效；原记录未修改。")
            }
        }
    }

    private let service = "com.ninebottrace.speed.ble-v2"

    /// Delete the exact vehicle record, including confirmed and pending keys.
    /// This deliberately does not load/decode it first: corrupt records must be removable.
    func remove(for id: UUID) throws {
        let status = SecItemDelete(baseQuery(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.system(status) }
    }

    /// Delete every Ninebot BLE V2 credential stored by this app in Keychain.
    func removeAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.system(status) }
    }

    func load(for id: UUID) throws -> Record {
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return Record() }
        guard status == errSecSuccess else { throw Failure.system(status) }
        guard let data = result as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.isValid
        else { throw Failure.invalidRecord }
        return record
    }

    /// Reuse a pending key on an explicitly requested retry instead of overwriting it,
    /// unless a fresh re-pair explicitly requests a new candidate.
    func prepareCandidate(for id: UUID, forceNew: Bool = false) throws -> Data {
        var record = try load(for: id)
        if !forceNew, let pending = record.pendingKey, pending.count == 32 { return pending }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw Failure.system(status) }
        let candidate = try record.prepare(Data(bytes), replacing: forceNew)
        try save(record, for: id)
        return candidate
    }

    func acknowledgeWrite(_ key: Data, for id: UUID) throws {
        var record = try load(for: id)
        try record.acknowledge(key)
        try save(record, for: id)
    }

    /// Only an authenticated 5D success promotes a key. A failed attempt retains
    /// both the original confirmed key and the write-ahead candidate.
    func confirmAuthentication(_ key: Data, for id: UUID) throws {
        var record = try load(for: id)
        let previous = record
        try record.confirm(key)
        if record != previous { try save(record, for: id) }
    }

    // Synchronous durable identity index. Unlike UserDefaults, it is committed
    // before sending any owner-approved candidate; no credential in its payload.
    private let identityAccount = "trace-remembered-identity-v1"
    func loadRememberedIdentity() throws -> Data? {
        var query = baseQuery(account: identityAccount)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.system(status) }
        guard let data = result as? Data, data.count <= 4096 else { throw Failure.invalidRecord }
        return data
    }
    func saveRememberedIdentity(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 4096 else { throw Failure.invalidRecord }
        try write(data, query: baseQuery(account: identityAccount))
    }
    func removeRememberedIdentity() throws {
        let status = SecItemDelete(baseQuery(account: identityAccount) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.system(status) }
    }
    private func baseQuery(_ id: UUID) -> [String: Any] { baseQuery(account: id.uuidString) }
    private func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func save(_ record: Record, for id: UUID) throws {
        try write(JSONEncoder().encode(record), query: baseQuery(id))
    }
    private func write(_ data: Data, query: [String: Any]) throws {
        let update: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let insertion = query.merging(update) { _, new in new }
            let addStatus = SecItemAdd(insertion as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Failure.system(addStatus) }
        } else if status != errSecSuccess {
            throw Failure.system(status)
        }
    }
}
