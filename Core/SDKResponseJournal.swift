import Foundation

/// Typed, owner-associated SDK callback evidence. This is not a radio capture or authorization attestation.
struct SDKResponseJournal: Codable, Equatable, Identifiable {
    enum Query: String, Codable, CaseIterable { case vehicle, iot }
    enum Kind: String, Codable {
        case registerRequested, registrationAccepted, connectRequested, connectionAccepted, queryRequested
        case vehicleResult, iotResult, registrationFailed, connectionFailed, queryFailed, timedOut, cancelled, invalidClock
        var terminal: Bool {
            switch self {case .vehicleResult,.iotResult,.registrationFailed,.connectionFailed,.queryFailed,.timedOut,.cancelled,.invalidClock:return true; default:return false}
        }
    }
    struct Vehicle: Codable, Equatable {
        let powerPercent:Int, speedMode:Int, currentSpeed:Int, totalRange:Int, remainingRange:Int
        var valid:Bool { (0...100).contains(powerPercent) && (1...3).contains(speedMode) && (0...300).contains(currentSpeed) && (0...100_000_000).contains(totalRange) && (0...1_000_000).contains(remainingRange) }
    }
    struct IoT: Codable, Equatable {
        let voltage:Int, majorVersionNumber:Int, minorVersionNumber:Int, updateTimes:Int
        let isLocked:Bool
        var valid:Bool { (0...200_000).contains(voltage) && (0...65535).contains(majorVersionNumber) && (0...65535).contains(minorVersionNumber) && (0...65535).contains(updateTimes) }
    }
    /// Local callback delivery time; never an on-air timestamp. Optional for pre-B44 records.
    struct CallbackArrival: Codable, Equatable {
        let elapsed:Double
        let wall:Double
    }
    /// The SDK does not document a universal error-code domain or a request timeout.
    /// Keep local termination separate from actual SDK error callbacks.
    enum FailureSource: String, Codable {
        case sdkCallback, registrationRejected, missingResult, invalidResult, transportDisconnected
        case localDeadline, userCancelled, appBackgrounded, screenClosed, callbackOverflow, invalidClock, missingInput
        func permits(_ kind:Kind)->Bool {
            switch self {
            case .sdkCallback:return [.registrationFailed,.connectionFailed,.queryFailed].contains(kind)
            case .registrationRejected:return kind == .registrationFailed
            case .missingResult,.invalidResult:return kind == .queryFailed
            case .transportDisconnected:return kind == .connectionFailed
            case .localDeadline:return kind == .timedOut
            case .userCancelled,.appBackgrounded,.screenClosed,.callbackOverflow:return kind == .cancelled
            case .invalidClock:return kind == .invalidClock
            case .missingInput:return [.registrationFailed,.connectionFailed].contains(kind)
            }
        }
    }
    static func validErrorDomain(_ domain:String)->Bool {
        !domain.isEmpty && domain.utf8.count<=256 && !domain.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0)}
    }
    struct Entry: Codable, Equatable {
        let kind:Kind
        let elapsed:Double
        let wall:Double
        let errorCode:Int?
        let errorDomain:String?
        let failureSource:FailureSource?
        let vehicle:Vehicle?
        let iot:IoT?
        let callbackArrival:CallbackArrival?
        /// Local time immediately before calling the SDK; saved with the next response/termination.
        /// Its absence on an unfinished request means dispatch could not be established from this file.
        let requestDispatch:CallbackArrival?
    }
    let schema:Int
    let id:UUID
    let parent:UUID
    let query:Query
    let sdkVersion:String
    let scope:String
    private(set) var entries:[Entry]
    init(parent:UUID,query:Query) {
        schema=1;id=UUID();self.parent=parent;self.query=query;sdkVersion="1.1.2";scope="sdk_callback_only_not_radio_or_wake_proof";entries=[]
    }
    var finished:Bool { entries.last?.kind.terminal == true }
    var valid:Bool {
        guard schema==1,sdkVersion=="1.1.2",scope=="sdk_callback_only_not_radio_or_wake_proof",(1...6).contains(entries.count) else{return false}
        let sequence:[Kind] = [.registerRequested,.registrationAccepted,.connectRequested,.connectionAccepted,.queryRequested]
        var previousElapsed:Double = 0
        var previousWall:Double = 0
        for (i,e) in entries.enumerated() {
            guard e.elapsed.isFinite,(0...86_400).contains(e.elapsed),e.elapsed>=previousElapsed,e.wall.isFinite,e.wall>0,e.wall<=4_102_444_800,e.wall>=previousWall else{return false}
            if i==0 && e.elapsed != 0 {return false}
            if e.kind != .invalidClock && abs((e.wall-entries[0].wall)-e.elapsed)>3 {return false}
            if let a=e.callbackArrival {
                let permitted:[Kind]=[.registrationAccepted,.registrationFailed,.connectionAccepted,.connectionFailed,.vehicleResult,.iotResult,.queryFailed,.timedOut]
                guard i>0,permitted.contains(e.kind),a.elapsed.isFinite,a.wall.isFinite,
                      a.elapsed>=previousElapsed,a.elapsed<=e.elapsed,a.wall>=previousWall,a.wall<=e.wall,
                      abs((a.wall-entries[0].wall)-a.elapsed)<=3 else{return false}
            }
            if let d=e.requestDispatch {
                guard i>0,[Kind.registerRequested,.connectRequested,.queryRequested].contains(entries[i-1].kind),
                      d.elapsed.isFinite,d.wall.isFinite,d.elapsed>=previousElapsed,d.elapsed<=e.elapsed,
                      d.wall>=previousWall,d.wall<=e.wall,abs((d.wall-entries[0].wall)-d.elapsed)<=3 else{return false}
                if let a=e.callbackArrival, a.elapsed<d.elapsed || a.wall<d.wall {return false}
            }
            if e.kind.terminal {
                guard i>0,i==entries.count-1 else{return false}
                switch e.kind {
                case .vehicleResult:guard i==5,query == .vehicle,e.vehicle?.valid == true,e.iot==nil,e.errorCode==nil else{return false}
                case .iotResult:guard i==5,query == .iot,e.iot?.valid == true,e.vehicle==nil,e.errorCode==nil else{return false}
                case .registrationFailed:guard i==1 else{return false}
                case .connectionFailed:guard i>=3 else{return false}
                case .queryFailed:guard i==5 else{return false}
                default:break
                }
            } else {
                guard i<sequence.count,e.kind==sequence[i],e.errorCode==nil else{return false}
            }
            if e.kind != .vehicleResult && e.vehicle != nil {return false}
            if e.kind != .iotResult && e.iot != nil {return false}
            if e.errorCode != nil && ![.registrationFailed,.connectionFailed,.queryFailed].contains(e.kind) {return false}
            if let domain=e.errorDomain {
                guard e.errorCode != nil,Self.validErrorDomain(domain),[.registrationFailed,.connectionFailed,.queryFailed].contains(e.kind) else{return false}
            }
            if let source=e.failureSource, !source.permits(e.kind) {return false}
            previousElapsed=e.elapsed;previousWall=e.wall
        }
        return true
    }
    mutating func append(_ kind:Kind,elapsed:Double,wall:Double,errorCode:Int?=nil,errorDomain:String?=nil,failureSource:FailureSource?=nil,vehicle:Vehicle?=nil,iot:IoT?=nil,callbackArrival:CallbackArrival?=nil,requestDispatch:CallbackArrival?=nil)throws {
        var candidate=self;candidate.entries.append(Entry(kind:kind,elapsed:elapsed,wall:wall,errorCode:errorCode,errorDomain:errorDomain,failureSource:failureSource,vehicle:vehicle,iot:iot,callbackArrival:callbackArrival,requestDispatch:requestDispatch))
        guard candidate.valid else{throw CocoaError(.coderInvalidValue)};self=candidate
    }
    struct Timing: Encodable, Equatable {
        let stage:String
        let requestWall:Double
        let requestDispatchWall:Double?
        let requestPreparationMS:Double?
        let handledWall:Double?
        let outcome:String
        let callbackWall:Double?
        let callbackDelayMS:Double?
        let callbackLatencyMS:Double?
        let scope="local_sdk_timing_not_radio_or_wake_proof"
    }
    var timing:[Timing] {
        guard valid else{return []}
        return entries.enumerated().compactMap { i,e in
            let stage:String
            switch e.kind {
            case .registerRequested:stage="registration"
            case .connectRequested:stage="connection"
            case .queryRequested:stage="query"
            default:return nil
            }
            let result=entries.indices.contains(i+1) ? entries[i+1]:nil
            let arrival=result?.callbackArrival
            let dispatched=result?.requestDispatch
            return Timing(stage:stage,requestWall:e.wall,requestDispatchWall:dispatched?.wall,requestPreparationMS:dispatched.map{($0.elapsed-e.elapsed)*1000},handledWall:result?.wall,outcome:result?.kind.rawValue ?? "unfinished",callbackWall:arrival?.wall,callbackDelayMS:arrival.map{max(0,((result?.elapsed ?? $0.elapsed)-$0.elapsed)*1000)},callbackLatencyMS:arrival.map{($0.elapsed-(dispatched?.elapsed ?? e.elapsed))*1000})
        }
    }
    static func read(_ url:URL,parent:UUID?=nil)throws->Self {
        let a=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard a.isRegularFile==true,a.isSymbolicLink != true,let size=a.fileSize,(1...32768).contains(size) else{throw CocoaError(.fileReadCorruptFile)}
        let h=try FileHandle(forReadingFrom:url);defer{try? h.close()}
        let data=try h.read(upToCount:32769) ?? Data()
        guard data.count==size else{throw CocoaError(.fileReadCorruptFile)}
        let j=try JSONDecoder().decode(Self.self,from:data)
        guard j.valid,parent==nil || j.parent==parent else{throw CocoaError(.fileReadCorruptFile)}
        return j
    }
    func matchesWindow(start:Double,durationMS:Int)->Bool {
        guard valid,start.isFinite,start>0,(1...900_000).contains(durationMS),let first=entries.first,let last=entries.last else{return false}
        return first.wall>=start && last.wall<=start+Double(durationMS)/1000
    }
    func extends(_ old:Self)->Bool {
        id==old.id && parent==old.parent && query==old.query && sdkVersion==old.sdkVersion && scope==old.scope && schema==old.schema && entries.count>=old.entries.count && Array(entries.prefix(old.entries.count))==old.entries && (!old.finished || entries==old.entries)
    }
}

/// Atomic snapshots in a private Application Support folder; exports are owner-initiated.
/// Single writer per app/foreground session. Imports use the same prefix-only update rule.
struct SDKResponseStore {
    let directory:URL
    let parent:UUID?
    static func companionFolder()throws->URL {
        try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("SDKResponseB40",isDirectory:true)
    }
    func url(_ id:UUID)->URL {directory.appendingPathComponent(id.uuidString+".nbtsdkjournal")}
    private func prepare()throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let a=try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]);guard a.isDirectory==true,a.isSymbolicLink != true else{throw CocoaError(.fileWriteNoPermission)}
        #if os(iOS)
        var folder=directory;var v=URLResourceValues();v.isExcludedFromBackup=true;try folder.setResourceValues(v)
        #endif
    }
    func save(_ j:SDKResponseJournal)throws {
        guard j.valid,parent==nil || j.parent==parent else{throw CocoaError(.coderInvalidValue)}
        try prepare();let dest=url(j.id)
        if (try? dest.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==true {throw CocoaError(.fileWriteNoPermission)}
        if FileManager.default.fileExists(atPath:dest.path) {let old=try SDKResponseJournal.read(dest,parent:parent);guard j.extends(old) else{throw CocoaError(.fileWriteFileExists)};if old==j{return}}
        let data=try JSONEncoder().encode(j)
        #if os(iOS)
        try data.write(to:dest,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to:dest,options:.atomic)
        #endif
    }
    func historyResult() throws -> (items:[SDKResponseJournal], damaged:Int) {
        try prepare()
        let files=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil).filter{$0.pathExtension=="nbtsdkjournal"}
        var damaged=0;var items:[SDKResponseJournal]=[]
        for file in files {
            do {
                let value: SDKResponseJournal = try { () throws -> SDKResponseJournal in
                    let j=try SDKResponseJournal.read(file,parent:parent);guard file.lastPathComponent==j.id.uuidString+".nbtsdkjournal" else{throw CocoaError(.fileReadCorruptFile)};return j
                }()
                items.append(value)
            } catch {damaged+=1}
        }
        return (items.sorted{$0.entries[0].wall > $1.entries[0].wall},damaged)
    }
    func history() throws -> [SDKResponseJournal] {try historyResult().items}
}
