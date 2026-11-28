import Foundation

// All events are evidence, never a vehicle identity or a CarPlay action.
enum B50MediaKind: String, Codable, CaseIterable, Sendable {
    case observing, suspended, volume, route, testStarted, testStopped, testBlocked, testFailed, interruption
    case play, pause, toggle, next, previous, stop
    var remote: Bool { [.play, .pause, .toggle, .next, .previous, .stop].contains(self) }
}
struct B50MediaEvent: Codable, Equatable, Sendable {
    let sequence: Int
    let elapsedSeconds: Double
    let kind: B50MediaKind
    var before: Double? = nil
    var after: Double? = nil
    var routes: [String]? = nil
    static let routeTypes: Set<String> = ["speaker", "receiver", "bluetoothA2DP", "bluetoothHFP", "bluetoothLE", "headphones", "carAudio", "airPlay", "usb", "other"]
    var consistent: Bool {
        guard sequence > 0, sequence <= 1_000_000, elapsedSeconds.isFinite, (0..<900).contains(elapsedSeconds) else { return false }
        if kind == .volume {
            guard let before, let after, before.isFinite, after.isFinite, (0...1).contains(before), (0...1).contains(after), before != after, routes == nil else { return false }
        } else if kind == .route || kind == .observing {
            guard before == nil, after == nil, let routes, routes.count <= 10, Set(routes).count == routes.count, routes.allSatisfy(Self.routeTypes.contains) else { return false }
        } else if before != nil || after != nil || routes != nil { return false }
        return true
    }
}
struct B50MediaCapture: Codable, Equatable, Sendable {
    var total = 0
    var counts: [String:Int] = [:]
    var events: [B50MediaEvent] = []
    var last: B50MediaEvent? = nil
    var omitted = 0
    var remoteCount: Int { B50MediaKind.allCases.filter(\.remote).reduce(0) { $0 + (counts[$1.rawValue] ?? 0) } }
    var consistent: Bool {
        guard (0...1_000_000).contains(total), (0...total).contains(omitted), events.count <= 128, events.count == total-omitted,
              counts.count <= B50MediaKind.allCases.count, counts.allSatisfy({ B50MediaKind(rawValue:$0.key) != nil && (1...1_000_000).contains($0.value) }), counts.values.reduce(0,+) == total,
              events.enumerated().allSatisfy({ $0.element.consistent && $0.element.sequence == $0.offset+1 }),
              total == 0 ? last == nil : last?.consistent == true && last?.sequence == total else { return false }
        if omitted == 0 && last != events.last { return false }
        var retained = events
        if omitted > 0, let last { retained.append(last) }
        return B50MediaKind.allCases.allSatisfy { kind in retained.filter { $0.kind == kind }.count <= (counts[kind.rawValue] ?? 0) }
    }
    mutating func record(_ kind: B50MediaKind, at elapsed: Double, before: Double? = nil, after: Double? = nil, routes: [String]? = nil) {
        guard total < 1_000_000 else { return }
        let event = B50MediaEvent(sequence:total+1,elapsedSeconds:elapsed,kind:kind,before:before,after:after,routes:routes)
        guard event.consistent else { return }
        total += 1; counts[kind.rawValue,default:0] += 1; last = event
        if omitted == 0 && events.count < 128 { events.append(event) } else { omitted += 1 }
    }
    mutating func trim() -> Int {
        let n = events.count-events.count/2
        events = Array(events.prefix(events.count/2)); omitted += n; return n
    }
}

// AVCTP control channel only, after L2CAP negotiation has been verified by caller.
// AVCTP/AVRCP fragmentation is explicitly unclassified, not counted as a key.
enum B50WireKind: String, Codable, CaseIterable, Sendable {
    case passPress, passRelease, passResponse, volumeSet, volumeResponse, volumeChanged, volumeRegistration
    case playStatusQuery, playStatusResponse, notificationOther, other, unparsed
    var sample: Bool { [.passPress,.passRelease,.volumeSet,.volumeChanged].contains(self) }
}
struct B50WireClassification: Equatable, Sendable {
    let kind: B50WireKind
    var operation: Int? = nil
}
enum B50AVRCP {
    static func classify(_ b: [UInt8]) -> B50WireClassification {
        let bad = B50WireClassification(kind:.unparsed), other = B50WireClassification(kind:.other)
        guard b.count >= 3, b[0] & 0x0C == 0 else { return bad }
        guard b[0] & 1 == 0, b[1] == 0x11, b[2] == 0x0E else { return other }
        guard b.count >= 6 else { return bad }
        let response = b[0] & 2 != 0, ctype = b[3] & 15
        guard b[3] & 0xF0 == 0 else { return bad }
        if b[5] == 0x7C {
            guard b[4] == 0x48, b.count >= 8, b.count == 8+Int(b[7]) else { return bad }
            if response { return .init(kind:.passResponse) }
            guard ctype == 0 else { return bad }
            return .init(kind:b[6] & 0x80 == 0 ? .passPress : .passRelease,operation:Int(b[6] & 0x7F))
        }
        guard b[5] == 0 else { return other }
        guard b.count >= 13 else { return bad }
        guard b[4] == 0x48, Array(b[6..<9]) == [0,0x19,0x58] else { return other }
        guard b[10] == 0, b.count == 13+(Int(b[11])<<8)+Int(b[12]) else { return bad }
        switch b[9] {
        case 0x30:
            if !response && ctype == 1 && b.count == 13 { return .init(kind:.playStatusQuery) }
            if response && ctype == 12 && b.count == 22 { return .init(kind:.playStatusResponse) }
            return other
        case 0x50:
            guard b.count == 14, b[13] & 0x80 == 0 else { return other }
            if !response && ctype == 0 { return .init(kind:.volumeSet) }
            if response && ctype == 9 { return .init(kind:.volumeResponse) }
            return other
        case 0x31:
            guard b.count >= 14 else { return bad }
            if b[13] == 0x0D {
                if !response && ctype == 3 && b.count == 18 { return .init(kind:.volumeRegistration) }
                if response && ctype == 13 && b.count == 15 && b[14] & 0x80 == 0 { return .init(kind:.volumeChanged) }
            }
            return .init(kind:.notificationOther)
        default: return other
        }
    }
}
struct B50WirePosition: Codable, Equatable, Sendable {
    let offsetSeconds: Int
    let elapsedSeconds: Double
    var consistent: Bool { (-50400...50400).contains(offsetSeconds) && elapsedSeconds.isFinite && (0..<900).contains(elapsedSeconds) }
}
struct B50WireSample: Codable, Equatable, Sendable {
    let recordIndex: Int
    let incoming: Bool
    let kind: B50WireKind
    var operation: Int? = nil
    var positions: [B50WirePosition]? = nil
    var key: String { (incoming ? "in." : "out.")+kind.rawValue }
    func consistent(records: Int) -> Bool {
        guard recordIndex > 0, recordIndex <= records, kind.sample else { return false }
        if kind == .passPress || kind == .passRelease {
            guard let operation, (0...127).contains(operation) else { return false }
        } else if operation != nil { return false }
        if let positions { return positions.count <= 5 && Set(positions.map(\.offsetSeconds)).count == positions.count && positions.allSatisfy(\.consistent) }
        return true
    }
}
struct B50WireSummary: Codable, Equatable, Sendable {
    var total = 0
    var counts: [String:Int] = [:]
    var samples: [B50WireSample] = []
    var omitted = 0
    var sampleCount: Int { B50WireKind.allCases.filter(\.sample).reduce(0) { $0+(counts["in."+$1.rawValue] ?? 0)+(counts["out."+$1.rawValue] ?? 0) } }
    func consistent(records: Int) -> Bool {
        let keys = Set(B50WireKind.allCases.flatMap { ["in."+$0.rawValue,"out."+$0.rawValue] })
        guard (0...max(0,records)).contains(total), counts.count <= keys.count,
              counts.allSatisfy({ keys.contains($0.key) && $0.value > 0 && $0.value <= total }), counts.values.reduce(0,+) == total,
              samples.count <= 16, (0...total).contains(omitted), samples.count+omitted == sampleCount,
              samples.allSatisfy({ $0.consistent(records:records) }), zip(samples,samples.dropFirst()).allSatisfy({ $0.0.recordIndex < $0.1.recordIndex }) else { return false }
        return keys.allSatisfy { key in samples.filter { $0.key == key }.count <= (counts[key] ?? 0) }
    }
    mutating func observe(_ c: B50WireClassification, record: Int, incoming: Bool, positions: [B50WirePosition]?) {
        total += 1; let key = (incoming ? "in." : "out.")+c.kind.rawValue; counts[key,default:0] += 1
        guard c.kind.sample else { return }
        if omitted == 0 && samples.count < 16 { samples.append(.init(recordIndex:record,incoming:incoming,kind:c.kind,operation:c.operation,positions:positions)) }
        else { omitted += 1 }
    }
    mutating func trim() -> Int {
        let n = samples.count-samples.count/2; samples = Array(samples.prefix(samples.count/2)); omitted += n; return n
    }
}
