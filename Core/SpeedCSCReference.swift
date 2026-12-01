import Foundation

// Bluetooth SIG CSCS v1.0, wheel event time ticks are 1/1024 second.
// Circumference is measured by the operator; wheel slip still prevents ground-truth claims.
struct SpeedCSCObservation: Codable, Sendable, Equatable {
    let receivedUptime: Double
    let receivedEpoch: Double
    let raw: [UInt8]
    var rawByteCount: Int? = nil
    var rawTruncated: Bool? = nil
    var revolutions: UInt32?
    var wheelEventTicks: UInt16?
    var crankRevolutions: UInt16?
    var crankEventTicks: UInt16?
    var circumferenceMM: Double?
    var deltaRevolutions: UInt32?
    var deltaEventSeconds: Double?
    var speedKPH: Double?
    var status: String
}

struct SpeedCSCStatus: Codable, Sendable, Equatable {
    var configured = false
    var notifications = 0
    var speedSamples = 0
    var rejected = 0
    var recorded = 0
    var circumferenceMM: Double?
    var state = "notConfiguredOptional"
    var limitation = "independent wheel reference; circumference error, slip and low-speed event delay remain"
    var recordedMeaning = "accepted by the stream queue; durable counts are in the verified stream manifest"
    var valid: Bool {
        [notifications,speedSamples,rejected,recorded].allSatisfy { (0...1_000_000).contains($0) } &&
        speedSamples <= notifications && rejected <= notifications-speedSamples && recorded <= notifications &&
        (circumferenceMM.map { $0.isFinite && (100...5000).contains($0) } ?? true)
    }
}

struct SpeedCSCDecoder: Sendable {
    private var previous: (count: UInt32,ticks: UInt16,received: Double,eventLowerBound: Double?)?
    private var lastWheelNotification: Double?
    mutating func reset() { previous = nil; lastWheelNotification = nil }
    mutating func ingest(_ data: [UInt8], uptime: Double, epoch: Double, circumferenceMM: Double?) -> SpeedCSCObservation {
        let measuredCircumference = circumferenceMM.flatMap { $0.isFinite && (100...5000).contains($0) ? $0 : nil }
        var result = SpeedCSCObservation(receivedUptime: uptime, receivedEpoch: epoch, raw: Array(data.prefix(32)),
            circumferenceMM: measuredCircumference, status: "invalidPacket")
        result.rawByteCount = data.count; result.rawTruncated = data.count > 32
        guard uptime.isFinite, uptime >= 0, epoch.isFinite, epoch >= 0, let flags = data.first, flags & 0xfc == 0,
              data.count == 1 + (flags & 1 == 1 ? 6 : 0) + (flags & 2 == 2 ? 4 : 0) else { return result }
        func u16(_ i: Int) -> UInt16 { UInt16(data[i]) | UInt16(data[i+1]) << 8 }
        if flags & 2 == 2 {
            let i = flags & 1 == 1 ? 7 : 1
            result.crankRevolutions = u16(i); result.crankEventTicks = u16(i+2)
        }
        guard flags & 1 == 1 else { result.status = "noWheelData"; return result }
        let count = UInt32(data[1]) | UInt32(data[2]) << 8 | UInt32(data[3]) << 16 | UInt32(data[4]) << 24
        let ticks = u16(5)
        result.revolutions = count; result.wheelEventTicks = ticks
        guard let last = previous else { previous = (count,ticks,uptime,nil); lastWheelNotification = uptime; result.status = "baseline"; return result }
        guard uptime > (lastWheelNotification ?? last.received) else { result.status = "nonMonotonicReceipt"; return result }
        let previousNotification = lastWheelNotification
        lastWheelNotification = uptime
        // Counter decrease is a reset/reversal; UINT32 rollover is not permitted by CSC.
        guard count >= last.count else { previous = (count,ticks,uptime,nil); result.status = "wheelCounterReset"; return result }
        if count == last.count {
            // Do not advance the last-event receipt baseline with repeats: otherwise
            // a 64+s stop would conceal multi-wrap ambiguity on the next wheel event.
            if ticks == last.ticks { result.status = "noNewWheelEvent" }
            else { previous = (count,ticks,uptime,nil); result.status = "inconsistentCounter" }
            return result
        }
        // The initial notification may contain a wheel event from minutes ago.
        // One observed counter change establishes an event-time bracket; only
        // subsequent changes can safely use the 16-bit modulo event interval.
        previous = (count,ticks,uptime,previousNotification)
        guard let eventLowerBound = last.eventLowerBound else {
            result.status = "eventAgeBaseline"; return result
        }
        guard uptime-eventLowerBound < 64 else { result.status = "ambiguousEventTimeWrap"; return result }
        let deltaTicks = ticks &- last.ticks, deltaCount = count-last.count
        result.deltaRevolutions = deltaCount; result.deltaEventSeconds = Double(deltaTicks)/1024
        guard deltaTicks > 0 else { previous = (count,ticks,uptime,nil); result.status = "zeroEventInterval"; return result }
        guard let circumferenceMM = measuredCircumference else {
            result.status = "circumferenceRequired"; return result
        }
        let speed = Double(deltaCount) * circumferenceMM / 1000 / (Double(deltaTicks)/1024) * 3.6
        guard speed.isFinite, speed <= 300 else { previous = (count,ticks,uptime,nil); result.status = "implausibleSpeed"; return result }
        result.speedKPH = speed; result.status = "accepted"
        return result
    }
}
