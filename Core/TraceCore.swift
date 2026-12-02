import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Source: String, Codable { case live, systemWindow
    var title:String { self == .live ? "实时只读观察" : "Apple 系统日志" }
}
enum TracePurpose: String, Codable {
    case projection, buttons, legacy, capture
    var title:String {
        switch self { case .projection:return "投屏 / CarPlay 诊断"; case .buttons:return "原车按键诊断"; case .legacy:return "旧版报告";case .capture:return "认证 / 启动 / 保活采集摘要" }
    }
    var markers:[Marker] {
        switch self {
        case .projection:return [.baseline,.navigationOn,.navigationVisible,.navigationNotVisible,.navigationOff,.navigationEnded]
        case .buttons:return [.baseline,.up,.down,.left,.right,.confirm,.back,.media,.otherDisplay]
        case .legacy:return Marker.allCases
        case .capture:return []
        }
    }
    func windowMs(_ source:Source)->Int {
        switch self { case .projection:return source == .systemWindow ? 60000:20000; case .buttons:return source == .systemWindow ? 10000:5000; case .legacy:return 5000;case .capture:return 0 }
    }
    func permits(_ marker:Marker)->Bool { markers.contains(marker) }
    var acceptsKeys:Bool { self == .buttons || self == .legacy }
}
struct TraceSlot: Equatable {
    let purpose:TracePurpose
    let source:Source
    var storageComponent:String { purpose.rawValue+"-"+source.rawValue }
}
enum WindowClock {
    // Both clocks must agree. Wall time anchors system logs; uptime detects
    // clock jumps while the app is suspended. Neither is exported.
    static func elapsed(wallStart:Double, uptimeStart:Double, wall:Double, uptime:Double)->Double? {
        let a=wall-wallStart,b=uptime-uptimeStart
        guard a.isFinite,b.isFinite,a>=0,b>=0,abs(a-b)<=3 else { return nil }
        return b
    }
}
struct ParseCoverage: Codable {
    var inWindowRecords=0
    var completeATT=0
    var fragmentedACL=0
    var otherChannelACL=0
    var malformedACL=0
    var otherRecords=0
    mutating func merge(_ other:Self) {
        inWindowRecords+=other.inWindowRecords;completeATT+=other.completeATT
        fragmentedACL+=other.fragmentedACL;otherChannelACL+=other.otherChannelACL
        malformedACL+=other.malformedACL;otherRecords+=other.otherRecords
    }
}
struct ArchiveEvidence: Codable {
    let parsedLogs:Int
    let unsupportedLogs:Int
    let candidateLinks:Int
    let retainedEvents:Int
    let omittedEvents:Int
    var parserCoverage:ParseCoverage? = nil
}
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
    case baseline, navigationOn, navigationOff, navigationVisible, navigationNotVisible, navigationEnded, up, down, left, right, confirm, back, media, otherDisplay
    var title: String {
        switch self {
        case .baseline: return "静止基线"
        case .navigationOn: return "准备开启投屏"
        case .navigationOff: return "准备结束投屏"
        case .navigationVisible: return "已看到仪表画面"
        case .navigationNotVisible: return "仪表未出画"
        case .navigationEnded: return "已结束投屏"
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
enum Stop: String, Codable { case user, duration, eventLimit, background, systemWindow, clockChanged }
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
// Unverified candidates are deliberately summarized, not exported as packet
// streams. No BLE identifiers, attributes, raw values or per-packet timestamps.
struct CandidateSummary: Codable {
    struct Count: Codable {
        let marker:Marker; let startMs:Int; let durationMs:Int
        let inbound:Int; let outbound:Int; let notifications:Int
        var patterns:[Pattern]? = nil
    }
    struct Pattern:Codable {
        let direction:Direction;let kind:ATTKind
        let sizeBucket:String;let count:Int;let twoSecondBins:[Int]
    }
    let rank:Int
    let supportingWindows:Int
    let counts:[Count]
}
struct CandidateAnalysis {
    static func summarize(report:Report,links:[HCISelection])->[CandidateSummary] {
        guard report.effectivePurpose != .legacy,report.source == .systemWindow else { return [] }
        var ranked:[(support:Int,score:Double,counts:[CandidateSummary.Count])]=[]
        for link in links where link.omitted == 0 {
            let windows=report.windows(for:link)
            let baseline=windows.filter{$0.marker == .baseline && $0.durationMs>=5000}
            guard let b=baseline.first else {continue}
            let projection=report.effectivePurpose == .projection
            func count(_ w:Report.Window)->Int {
                projection ? w.attInbound+w.attOutbound:w.notificationCount
            }
            let baseRate=Double(count(b))/Double(b.durationMs)
            let actions=windows.filter { w in
                projection ? (w.durationMs>=1000 && w.marker == .navigationOn):report.usableButtonWindow(w)
            }
            let hits=actions.filter { w in
                let excess=Double(count(w))-baseRate*Double(w.durationMs)
                return count(w)>0 && excess>=max(1,baseRate*Double(w.durationMs)*0.5)
            }
            if projection { guard !hits.isEmpty else {continue} }
            else {
                let repeated=Dictionary(grouping:actions,by:\.marker)
                let matched=Dictionary(grouping:hits,by:\.marker)
                guard repeated.contains(where:{ k,group in group.count>=3 && (matched[k]?.count ?? 0)>=2 }) else {continue}
            }
            let score=hits.reduce(0.0){$0+max(0,Double(count($1))-baseRate*Double($1.durationMs))}
            let counts=windows.filter { w in projection || w.marker == .baseline || report.usableButtonWindow(w) }.prefix(36).map { w -> CandidateSummary.Count in
                var count=CandidateSummary.Count(marker:w.marker,startMs:w.ms,durationMs:w.durationMs,inbound:w.attInbound,outbound:w.attOutbound,notifications:w.notificationCount)
                let packets=link.events.filter{$0.ms>=w.ms && $0.ms<w.ms+w.durationMs}
                func bucket(_ n:Int)->String {
                    if n==0{return "0"};if n<=8{return "1-8"};if n<=16{return "9-16"};if n<=32{return "17-32"};if n<=64{return "33-64"};return "65+"
                }
                let groups=Dictionary(grouping:packets){p in "\(p.direction.rawValue)|\(p.kind.rawValue)|\(bucket(p.valueBytes))"}
                count.patterns=groups.sorted{a,b in a.value.count==b.value.count ? a.key<b.key:a.value.count>b.value.count}.prefix(6).compactMap{g in
                    guard let p=g.value.first else{return nil}
                    var bins=[Int](repeating:0,count:max(1,min(30,(w.durationMs+1999)/2000)))
                    for event in g.value {let i=(event.ms-w.ms)/2000;if bins.indices.contains(i){bins[i]+=1}}
                    return CandidateSummary.Pattern(direction:p.direction,kind:p.kind,sizeBucket:bucket(p.valueBytes),count:g.value.count,twoSecondBins:bins)
                }
                return count
            }
            ranked.append((hits.count,score,counts))
        }
        return ranked.sorted {
            if $0.support != $1.support {return $0.support>$1.support}
            return $0.score>$1.score
        }.prefix(3).enumerated().map {i,item in
            CandidateSummary(rank:i+1,supportingWindows:item.support,counts:item.counts)
        }
    }
}
enum TrialOutcome:String,Codable {case pending, confirmed, retry, interrupted}
struct ButtonTrial:Codable {
    let marker:Marker
    let startMs:Int
    var outcome:TrialOutcome = .pending
    var decisionMs:Int? = nil
    static let observationMs=10000
    static let confirmationReserveMs=3000
}
struct UploadReceipt:Codable,Equatable {
    let sessionID:UUID
    let revision:UUID?
    init(_ report:Report) {sessionID=report.sessionID;revision=report.revision}
    func matches(_ report:Report)->Bool {sessionID==report.sessionID && revision==report.revision}
}
struct Report: Codable {
    var schemaVersion: Int
    let sessionID: UUID
    let source: Source
    var durationMs: Int
    let selectedBLE: Bool
    var stop: Stop
    var events: [Event]
    var hci: HCISelection? = nil
    var purpose: TracePurpose? = nil
    var revision: UUID? = nil
    var archiveEvidence: ArchiveEvidence? = nil
    var candidateSummaries: [CandidateSummary]? = nil
    var buttonTrials:[ButtonTrial]? = nil
    var captureSummary:CaptureUploadSummary? = nil
    var effectivePurpose:TracePurpose { purpose ?? .legacy }
    mutating func revised() { revision=UUID() }
    @discardableResult mutating func migrateEncoding()->Bool {
        guard schemaVersion==1 else{return false}
        schemaVersion=2;revised();return true
    }
    var pendingTrial:ButtonTrial? {buttonTrials?.last.flatMap{$0.outcome == .pending ? $0:nil}}
    func confirmedCount(_ marker:Marker)->Int {
        (buttonTrials ?? []).filter{$0.marker==marker && $0.outcome == .confirmed}.count
    }
    mutating func beginTrial(_ marker:Marker,at ms:Int)->Bool {
        guard effectivePurpose == .buttons,source == .systemWindow,marker != .baseline,
            effectivePurpose.permits(marker),pendingTrial==nil,confirmedCount(marker)<3,
            ms>=10000,ms<=durationMs-ButtonTrial.observationMs-ButtonTrial.confirmationReserveMs,events.count<36,
            ms >= (events.last?.ms ?? 0)+ButtonTrial.observationMs,
            ms >= (buttonTrials?.last?.decisionMs ?? 0) else {return false}
        if buttonTrials==nil {buttonTrials=[]}
        buttonTrials?.append(ButtonTrial(marker:marker,startMs:ms))
        events.append(Event(ms:ms,kind:.marker,marker:marker));return true
    }
    mutating func decideTrial(confirmed:Bool,at ms:Int)->Bool {
        guard let trial=pendingTrial,ms>=trial.startMs+ButtonTrial.observationMs,ms<=durationMs,
            let index=buttonTrials?.indices.last else {return false}
        buttonTrials?[index].outcome=confirmed ? .confirmed:.retry
        buttonTrials?[index].decisionMs=ms
        return true
    }
    mutating func interruptTrial(at ms:Int) {
        guard let trial=pendingTrial,let index=buttonTrials?.indices.last else {return}
        buttonTrials?[index].outcome = .interrupted
        buttonTrials?[index].decisionMs=max(trial.startMs,ms)
    }
    func permitsProjectionMarker(_ marker:Marker)->Bool {
        guard effectivePurpose == .projection,source == .systemWindow else {return false}
        let m=events.compactMap(\.marker)
        if !m.contains(.navigationOn) {return marker == .navigationOn}
        if !m.contains(.navigationVisible) && !m.contains(.navigationNotVisible) {return marker == .navigationVisible || marker == .navigationNotVisible}
        if !m.contains(.navigationOff) {return marker == .navigationOff}
        if !m.contains(.navigationEnded) {return marker == .navigationEnded}
        return false
    }
    func usableButtonWindow(_ w:Window)->Bool {
        guard effectivePurpose == .buttons,w.marker != .baseline else {return false}
        guard let buttonTrials else {return w.durationMs>=1000}
        return w.durationMs>=ButtonTrial.observationMs &&
            buttonTrials.contains{$0.marker==w.marker && $0.startMs==w.ms && $0.outcome == .confirmed}
    }
    var coverage: [String] {
        if captureSummary != nil {
            return ["Operator timeline only; observations are not protocol acknowledgements",
                    "Original logs stay local; upload contains no payload, filenames, hashes, absolute time, device identifiers or credentials",
                    "Raw retention count is not proof of complete BLE capture or successful authentication",
                    "No radio connection, vehicle writes or cross-app capture by this workflow"]
        }
        return ["Purpose: " + effectivePurpose.rawValue,
         "BLE: selected advertising device only; no GATT connection",
         "Wi-Fi: foreground system network path and Wi-Fi category/identity change only; path is not proof of Wi-Fi association",
         "Keys: allowlisted focused-app hardware keyboard or explicitly enabled existing controller events; no vehicle identity proof",
         "Markers: operator annotations, not button detection",
         "HCI: optional imported selected ACL/ATT metadata; no payload or verified peer identity",
         "Candidate summaries: correlation only; bounded direction, kind, size bands and two-second counts; no peer IDs or ATT payloads",
         "Confirmed button trials are operator confirmations, not detection; retry/interrupted are excluded from new candidate scoring",
         "Parser coverage: complete fixed ATT only; skipped fragment/other channel/malformed and other records counted",
         "No global cross-app capture or vehicle control"]
    }
    struct Window: Codable {
        let marker: Marker; let ms: Int; let durationMs: Int
        let advertisements: Int; let changes: Int; let keys: Int
        let attInbound: Int; let attOutbound: Int
        let networkChanges:Int; let notificationCount:Int
        let attAvailable:Bool
        let signatures:[Signature]
        var trialOutcome:TrialOutcome? = nil
    }
    struct Signature:Codable {
        let direction:Direction;let kind:ATTKind;let attributeAlias:Int?;let valueBytes:Int;let count:Int
    }
    var windows: [Window] { windows(for: hci) }
    func windows(for selection: HCISelection?) -> [Window] {
        let markers=events.filter { $0.marker != nil }.sorted{$0.ms<$1.ms}
        return markers.enumerated().compactMap { i,e in
            guard let marker=e.marker else { return nil }
            let next=i+1<markers.count ? markers[i+1].ms:durationMs
            let end=min(durationMs,next,e.ms+effectivePurpose.windowMs(source))
            let recent=events.filter{$0.ms>=e.ms && $0.ms<end}
            let packets=(selection?.events ?? []).filter{$0.ms>=e.ms && $0.ms<end}
            // Aggregate only non-secret metadata. No GATT value or stable identifier.
            let groups=Dictionary(grouping:packets) { p in
                "\(p.direction.rawValue)|\(p.kind.rawValue)|\(p.attributeAlias ?? 0)|\(p.valueBytes)"
            }
            let signatures=groups.sorted { a,b in
                a.value.count == b.value.count ? a.key<b.key:a.value.count>b.value.count
            }.prefix(8).compactMap { group -> Signature? in
                guard let p=group.value.first else { return nil }
                return Signature(direction:p.direction,kind:p.kind,attributeAlias:p.attributeAlias,valueBytes:p.valueBytes,count:group.value.count)
            }
            return Window(marker:marker,ms:e.ms,durationMs:max(0,end-e.ms),
                advertisements:recent.compactMap(\.advertisement).reduce(0){$0+$1.reports},
                changes:recent.compactMap(\.advertisement).reduce(0){$0+$1.changes},
                keys:recent.filter{$0.key != nil}.count,
                attInbound:packets.filter{$0.direction == .peerToPhone}.count,
                attOutbound:packets.filter{$0.direction == .phoneToPeer}.count,
                networkChanges:recent.filter{$0.network?.changed == true}.count,
                notificationCount:packets.filter{$0.direction == .peerToPhone && ($0.kind == .notify || $0.kind == .indicate)}.count,
                attAvailable:selection != nil,signatures:signatures,trialOutcome:buttonTrials?.first(where:{$0.startMs==e.ms && $0.marker==marker})?.outcome)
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
    var purpose:TracePurpose = .legacy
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
              event.ms == ms(now), event.ms >= (events.last?.ms ?? 0),
              event.marker.map(purpose.permits) ?? true,
              event.kind != .key || purpose.acceptsKeys else { return false }
        events.append(event); return true
    }
    mutating func finish(_ reason: Stop, now: Double) -> Report? {
        guard !finished else { return nil }; finished = true
        return Report(schemaVersion:2,sessionID:id,source:.live,durationMs:ms(now),
                      selectedBLE:selectedBLE,stop:reason,events:events,purpose:purpose)
    }
}
enum UploadPolicy {
    static var maintainerUploadEnabled: Bool {
        #if TRACE_PRIVATE_REPORT_UPLOAD
        return true
        #else
        return false
        #endif
    }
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
    static func destination(_ report:Report)->URL {
        let name=report.sessionID.uuidString.lowercased()+(report.revision.map{"-"+$0.uuidString.lowercased()} ?? "")+".json"
        return root.appendingPathComponent("contents").appendingPathComponent("reports")
            .appendingPathComponent(report.effectivePurpose.rawValue).appendingPathComponent(report.source.rawValue)
            .appendingPathComponent(name)
    }
}


// Distinguish an absent fresh report from denied/corrupt storage, including
// FileHandle errors that wrap POSIX ENOENT. Never treat EACCES as an empty slot.
enum LocalReadPolicy {
    static func isMissing(_ error:Error)->Bool {
        var e: NSError?=error as NSError
        for _ in 0..<5 {
            guard let current=e else{return false}
            if current.domain==NSCocoaErrorDomain &&
                (current.code==CocoaError.fileReadNoSuchFile.rawValue || current.code==CocoaError.fileNoSuchFile.rawValue) {return true}
            if current.domain==NSPOSIXErrorDomain && current.code==Int(POSIXErrorCode.ENOENT.rawValue) {return true}
            e=current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

enum UploadTransaction {
    enum Failure:Error {case token,identity,response,limit,status(Int)}
    typealias Transport=(URLRequest) async throws -> (Data,HTTPURLResponse)
    static func run(_ report:Report,token:String,transport:Transport) async throws {
        guard UploadPolicy.validToken(token) else {throw Failure.token}
        let data=try report.json()
        guard data.count<=2_000_000 else {throw Failure.limit}
        func request(_ url:URL)->URLRequest {
            var r=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:25)
            r.allowsCellularAccess=true
            r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
            r.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            r.setValue("2022-11-28",forHTTPHeaderField:"X-GitHub-Api-Version")
            return r
        }
        let (meta,http)=try await transport(request(UploadPolicy.root))
        guard http.statusCode==200 else {throw Failure.status(http.statusCode)}
        guard UploadPolicy.accepts(try JSONDecoder().decode(UploadPolicy.Identity.self,from:meta)) else {throw Failure.identity}
        try Task.checkCancellation()
        let destination=UploadPolicy.destination(report)
        // Read-back targets the exact branch used for creating the report.
        func existingMatches() async throws ->Bool {
            var url=URLComponents(url:destination,resolvingAgainstBaseURL:false)!
            url.queryItems=[URLQueryItem(name:"ref",value:"main")]
            var get=request(url.url!)
            get.setValue("application/vnd.github.raw+json",forHTTPHeaderField:"Accept")
            let (bytes,response)=try await transport(get)
            return response.statusCode==200 && bytes==data
        }
        var put=request(destination);put.httpMethod="PUT"
        put.setValue("application/json",forHTTPHeaderField:"Content-Type")
        // Deliberately omit sha: this request can create but cannot overwrite.
        put.httpBody=try JSONSerialization.data(withJSONObject:["message":"Add user-approved sanitized trace","content":data.base64EncodedString(),"branch":"main"])
        let response:HTTPURLResponse
        do {(_,response)=try await transport(put)}
        catch {
            // A lost response does not tell us whether the server committed.
            // Read back once; never automatically issue a second PUT.
            try Task.checkCancellation()
            if let network=error as? URLError,
               [.networkConnectionLost,.timedOut,.notConnectedToInternet,.cannotConnectToHost].contains(network.code),
               (try? await existingMatches())==true {return}
            throw error
        }
        if response.statusCode==201 {return}
        if response.statusCode==409 || response.statusCode==422 {
            if try await existingMatches(){return}
        }
        throw Failure.status(response.statusCode)
    }
}
