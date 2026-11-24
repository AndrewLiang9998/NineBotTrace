import Foundation

enum Source: String, Codable { case live, systemWindow }
enum Radio: String, Codable { case ready, unavailable, denied, unknown }
enum Path: String, Codable { case wifi, cellular, wired, other, unavailable }
enum WiFi: String, Codable { case directNamed, otherNamed, unavailable }
enum Service: String, Codable, CaseIterable {
    case deviceInfo, battery, hid, nordicUART, ninebotUART, other
    static func hint(_ uuid: String) -> Self {
        switch uuid.uppercased() {
        case "180A", "0000180A-0000-1000-8000-00805F9B34FB": return .deviceInfo
        case "180F", "0000180F-0000-1000-8000-00805F9B34FB": return .battery
        case "1812", "00001812-0000-1000-8000-00805F9B34FB": return .hid
        case "6E400001-B5A3-F393-E0A9-E50E24DCCA9E": return .nordicUART
        case "6E400001-0000-0000-006E-696E65626F74": return .ninebotUART
        default: return .other
        }
    }
}
enum Marker: String, Codable, CaseIterable {
    case baseline, navigationOn, navigationOff, up, down, left, right, confirm, back, media, otherDisplay
    var title: String {
        switch self {
        case .baseline: return "静止基线"
        case .navigationOn: return "导航开启"
        case .navigationOff: return "导航结束"
        case .up: return "上"
        case .down: return "下"
        case .left: return "左"
        case .right: return "右"
        case .confirm: return "确认"
        case .back: return "返回"
        case .media: return "播放/暂停"
        case .otherDisplay: return "其他显示键"
        }
    }
}
enum KeyOrigin: String, Codable { case focusedKeyboard, standardController }
enum Key: String, Codable { case up, down, left, right, enter, escape, space }
enum Stop: String, Codable { case user, duration, eventLimit, background, systemWindow }
struct Advertisement: Codable, Equatable {
    let rssiBucket: Int?
    let services: [Service]
    let unknownServiceCount: Int
    let manufacturerLength: Int
    let serviceDataLength: Int
    let reports: Int
    let changes: Int
    let connectable: Bool?
    init(rssi: Int, uuids: [String], manufacturerLength: Int, serviceDataLength: Int,
         reports: Int, changes: Int, connectable: Bool?) {
        rssiBucket = (-120...0).contains(rssi) ? Int((Double(rssi)/5).rounded())*5 : nil
        let hints = uuids.map(Service.hint)
        services = Array(Set(hints)).sorted { $0.rawValue < $1.rawValue }
        unknownServiceCount = min(64, hints.filter { $0 == .other }.count)
        self.manufacturerLength = max(0,min(4096,manufacturerLength))
        self.serviceDataLength = max(0,min(4096,serviceDataLength))
        self.reports = max(0,min(10000,reports))
        self.changes = max(0,min(self.reports,changes))
        self.connectable = connectable
    }
}
struct NetworkObservation: Codable, Equatable { let path: Path; let wifi: WiFi; let changed: Bool }
enum Kind: String, Codable { case advertisement, network, radio, marker, key }
struct Event: Codable {
    let ms: Int
    let kind: Kind
    var advertisement: Advertisement? = nil
    var network: NetworkObservation? = nil
    var radio: Radio? = nil
    var marker: Marker? = nil
    var key: Key? = nil
    var keyOrigin: KeyOrigin? = nil
}
enum Direction: String, Codable { case phoneToPeer, peerToPhone }
enum ATTKind: String, Codable { case read, write, notify, indicate, confirm, response, other }
struct ATTEvent: Codable {
    let ms: Int
    let direction: Direction
    let kind: ATTKind
    let attributeAlias: Int?
    let valueBytes: Int
}
struct HCISelection: Codable {
    let linkAlias: Int
    let events: [ATTEvent]
    let omitted: Int
    let source: String // fixed format name, never an imported filename
    var parsedLogs: Int? = nil
    var unsupportedLogs: Int? = nil
}
struct Report: Codable {
    let schemaVersion: Int
    let sessionID: UUID
    let source: Source
    var durationMs: Int
    let selectedBLE: Bool
    let stop: Stop
    var events: [Event]
    var hci: HCISelection? = nil
    var coverage: [String] {
        ["BLE: selected advertising device only; no GATT connection",
         "Wi-Fi: path/category/identity change only",
         "Keys: allowlisted focused-app hardware keyboard or explicitly enabled existing controller events; no vehicle identity proof",
         "Markers: operator annotations, not button detection",
         "HCI: optional imported selected ACL/ATT metadata; no payload or verified peer identity",
         "No global cross-app capture or vehicle control"]
    }
    struct Window: Codable {
        let marker: Marker; let ms: Int; let durationMs: Int
        let advertisements: Int; let changes: Int; let keys: Int
        let attInbound: Int; let attOutbound: Int
    }
    var windows: [Window] { windows(for: hci) }
    func windows(for selection: HCISelection?) -> [Window] {
        events.compactMap { e in
            guard let marker = e.marker else { return nil }
            let end = min(durationMs,e.ms+5000)
            let recent = events.filter { $0.ms >= e.ms && $0.ms <= end }
            let packets = (selection?.events ?? []).filter { $0.ms >= e.ms && $0.ms <= end }
            return Window(marker: marker, ms: e.ms, durationMs: max(0,end-e.ms),
                          advertisements: recent.compactMap(\.advertisement).reduce(0) { $0+$1.reports },
                          changes: recent.compactMap(\.advertisement).reduce(0) { $0+$1.changes },
                          keys: recent.filter { $0.key != nil }.count,
                          attInbound: packets.filter { $0.direction == .peerToPhone }.count,
                          attOutbound: packets.filter { $0.direction == .phoneToPeer }.count)
        }
    }
    private struct Export: Encodable {
        let report: Report; let coverage: [String]; let actionWindows: [Window]
    }
    func json() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted,.sortedKeys]
        return try e.encode(Export(report:self,coverage:coverage,actionWindows:windows))
    }
}
struct Recorder {
    static let duration = 180.0
    static let maxEvents = 1500
    let id = UUID()
    let start: Double
    let selectedBLE: Bool
    private(set) var events: [Event] = []
    private(set) var finished = false
    func ms(_ time: Double) -> Int {
        guard time.isFinite, start.isFinite else { return 0 }
        return Int(min(Self.duration,max(0,time-start))*1000)
    }
    func limit(_ time: Double) -> Stop? {
        if time-start >= Self.duration { return .duration }
        if events.count >= Self.maxEvents { return .eventLimit }
        return nil
    }
    @discardableResult mutating func add(_ event: Event, now: Double) -> Bool {
        guard !finished, now.isFinite, now >= start, limit(now) == nil,
              event.ms == ms(now), event.ms >= (events.last?.ms ?? 0) else { return false }
        events.append(event); return true
    }
    mutating func finish(_ reason: Stop, now: Double) -> Report? {
        guard !finished else { return nil }; finished = true
        return Report(schemaVersion:1,sessionID:id,source:.live,durationMs:ms(now),
                      selectedBLE:selectedBLE,stop:reason,events:events)
    }
}
enum UploadPolicy {
    static let repoID: Int64 = 1469532741
    static let repo = "AndrewLiang9998/NineBotTrace"
    static let root = URL(string:"https://api.github.com/repos/AndrewLiang9998/NineBotTrace")!
    struct Identity: Decodable {
        let id: Int64; let full_name: String; let isPrivate: Bool
        enum CodingKeys: String,CodingKey { case id,full_name; case isPrivate = "private" }
    }
    static func accepts(_ identity: Identity) -> Bool {
        identity.id == repoID && identity.full_name.caseInsensitiveCompare(repo) == .orderedSame && identity.isPrivate
    }
    static func validToken(_ token: String) -> Bool {
        token.hasPrefix("github_pat_") && token.count >= 25 && token.count <= 300 &&
        token.unicodeScalars.allSatisfy { CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_").contains($0) }
    }
    static func destination(_ id: UUID) -> URL {
        root.appendingPathComponent("contents").appendingPathComponent("reports").appendingPathComponent(id.uuidString.lowercased()+".json")
    }
}
