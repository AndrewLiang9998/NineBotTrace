import Foundation

/// Publicly described display-channel heartbeat, not an activation or vehicle-control command.
/// Reference: https://github.com/xmgzxmgz/ninebot-dash-cast/blob/master/docs/PROTOCOL.md
struct DisplayProbeCore {
    enum Target: String, Codable, CaseIterable { case dash1 = "192.168.1.1", dash169 = "192.168.169.1" }
    enum Reply: String, Codable { case matching20, candidate24, unmatchedCounter, unrecognized }
    enum Outcome: String, Codable { case reply, unexpectedReply, timedOut, transportFailed, cancelled }
    static let port: UInt16 = 5013
    static let deadline: Double = 5
    static func request(counter: UInt32) -> Data {
        var b: [UInt8] = [0x85,0xcc,0,4,0,0,0,0,0,0,0,0]
        for shift in [0,8,16,24] { b.append(UInt8(truncatingIfNeeded: counter >> shift)) }
        b += [2,0,0,0]
        return Data(b)
    }
    private static func le(_ b: [UInt8], _ i: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | (UInt32(b[i+$1]) << (8*$1)) }
    }
    static func classify(_ data: Data, counter: UInt32) -> Reply {
        guard data.count == 20 || data.count == 24 else { return .unrecognized }
        let b = Array(data)
        guard Array(b.prefix(4)) == [0x85,0xcc,0,4] else { return .unrecognized }
        if data.count == 20 { return le(b,12) == counter ? .matching20 : .unmatchedCounter }
        // The 24-byte layout is not confirmed. Even a matching counter is only a candidate.
        return le(b,12) == counter || le(b,20) == counter ? .candidate24 : .unmatchedCounter
    }
    struct Receipt: Encodable {
        let schema = 1
        let source = "single_display_heartbeat_probe"
        let id: UUID
        let model: String
        let firmware: String
        let target: Target
        let counter: UInt32
        let startedAt: Date
        let ownerConfirmedStationaryNetwork: Bool
        let ownerReportedColdBaseline: Bool
        let sendRequestedOffsetMs: Int?
        let localSendAcceptedOffsetMs: Int?
        let responseOffsetMs: Int?
        let responseLength: Int?
        let reply: Reply?
        let endedOffsetMs: Int
        let outcome: Outcome
        let wakeCommandSent = false
        let independentWakeVerified = false
        let vehicleIdentityVerified = false
        let privateSessionCaptured = false
        let rawThirdPartyPayloadRetained = false
    }
}
