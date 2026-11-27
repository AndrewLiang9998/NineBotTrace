import Foundation

/// Fixed, intentionally non-sensitive protocol for two owner-controlled lab devices.
/// Not a vehicle protocol. Only exact fixture messages are retained.
struct OwnedBLELabCapture {
    static let frameCount = 40
    static let frameBytes = 16
    static let durationLimit: Double = 120
    static let serviceUUID = "D2F64137-94C1-4DCA-A1C5-092AFFBF3810"
    static let notifyUUID = "D2F64137-94C1-4DCA-A1C5-092AFFBF3811"
    enum End: String, Codable { case receivedAll, userStop, deadline, disconnected, transportError, background, invalidClock }
    struct Frame: Codable, Equatable { let sequence: Int; let elapsedMs: Int; let bytesHex: String }
    struct Receipt: Encodable {
        let schema = 1
        let source = "corebluetooth_owned_fixture_notifications"
        let syntheticProtocol = true
        let targetVehicleVerified = false
        let fullHCITrace = false
        let privateSessionCaptured = false
        let sessionID: UUID
        let endReason: End
        let expectedFrames: Int
        let receivedUnique: Int
        let missing: Int
        let duplicates: Int
        let outOfOrder: Int
        let invalid: Int
        let completeFixtureSequence: Bool
        let durationMs: Int
        let frames: [Frame]
    }
    let id = UUID()
    private(set) var frames: [Frame] = []
    private(set) var duplicates = 0, outOfOrder = 0, invalid = 0
    private var seen = Set<Int>()
    private var highest = -1
    private var previous: Double = 0
    private(set) var ended: End?
    static func frame(_ sequence: Int) -> Data? {
        guard (0..<frameCount).contains(sequence) else { return nil }
        var bytes: [UInt8] = [0x4E, 0x42, 0x54, 0x4C, 1, UInt8(sequence)]
        for offset in 0..<10 { bytes.append(UInt8((sequence * 17 + offset * 29) % 256)) }
        return Data(bytes)
    }
    @discardableResult mutating func accept(_ bytes: Data, elapsed: Double) -> Bool {
        guard ended == nil else { return false }
        guard elapsed.isFinite, elapsed >= previous else { ended = .invalidClock; return false }
        if elapsed >= Self.durationLimit { previous = Self.durationLimit; ended = .deadline; return false }
        previous = elapsed
        guard bytes.count == Self.frameBytes, let sequence = bytes.dropFirst(5).first.map(Int.init),
              let expected = Self.frame(sequence), bytes == expected else { invalid = min(1_000_000, invalid + 1); return false }
        guard seen.insert(sequence).inserted else { duplicates = min(1_000_000, duplicates + 1); return false }
        if sequence < highest { outOfOrder += 1 }; highest = max(highest, sequence)
        frames.append(Frame(sequence: sequence, elapsedMs: Int(elapsed * 1000), bytesHex: expected.map { String(format:"%02x", $0) }.joined()))
        if frames.count == Self.frameCount { ended = .receivedAll }
        return true
    }
    mutating func finish(_ reason: End, elapsed: Double) -> Receipt {
        if ended == nil {
            if !elapsed.isFinite || elapsed < previous { ended = .invalidClock }
            else { previous = min(elapsed, Self.durationLimit); ended = elapsed >= Self.durationLimit ? .deadline : (reason == .receivedAll ? .transportError : reason) }
        }
        let result = ended ?? .transportError
        return Receipt(sessionID: id, endReason: result, expectedFrames: Self.frameCount, receivedUnique: frames.count,
                       missing: Self.frameCount - frames.count, duplicates: duplicates, outOfOrder: outOfOrder, invalid: invalid,
                       completeFixtureSequence: result == .receivedAll && frames.count == Self.frameCount && duplicates == 0 && outOfOrder == 0 && invalid == 0,
                       durationMs: Int(previous * 1000), frames: frames)
    }
}
