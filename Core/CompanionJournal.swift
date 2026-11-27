import Foundation

/// B38 local-only, non-sensitive evidence. A checkpoint is not a vehicle identity,
/// authorization, live HCI trace, or independent wake proof.
struct CompanionJournal: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case fixtureBLE, displayHeartbeat, projectionObservation }
    enum Step: String, Codable {
        case started, foreground, background, frameReceived, frameEnqueued, sendRequested, sendAccepted, response, observation, finished
    }
    struct Entry: Codable, Equatable {
        let step: Step
        let elapsedMs: Int
        let value: Int?
    }
    let schema: Int
    let id: UUID
    let kind: Kind
    let createdAt: Date
    private(set) var entries: [Entry]
    var finished: Bool { entries.last?.step == .finished }
    init(id: UUID = UUID(), kind: Kind, createdAt: Date = Date()) {
        schema = 1; self.id = id; self.kind = kind; self.createdAt = createdAt
        entries = [.init(step: .started, elapsedMs: 0, value: nil)]
    }
    @discardableResult mutating func append(_ step: Step, elapsedMs: Int, value: Int? = nil) -> Bool {
        guard !finished, entries.count < 256, step != .started else { return false }
        let entry = Entry(step: step, elapsedMs: elapsedMs, value: value)
        var candidate = self; candidate.entries.append(entry)
        guard candidate.valid else { return false }
        self = candidate; return true
    }
    var valid: Bool {
        guard schema == 1, createdAt.timeIntervalSince1970.isFinite, (1...256).contains(entries.count),
              entries.first == Entry(step:.started, elapsedMs:0, value:nil) else { return false }
        var previous = 0, sawSend = false, sawAccepted = false, sawResponse = false
        var seenFrames = Set<Int>(); var enqueued = 0; var observed = 0; var firstPicture:Int?
        for (index,e) in entries.enumerated() {
            guard (previous...1_800_000).contains(e.elapsedMs) else { return false }; previous = e.elapsedMs
            switch e.step {
            case .started: guard index == 0, e.value == nil else { return false }
            case .foreground,.background: guard e.value == nil else { return false }
            case .frameReceived:
                guard kind == .fixtureBLE, enqueued == 0, let v = e.value, (0..<40).contains(v), seenFrames.insert(v).inserted else { return false }
            case .frameEnqueued:
                guard kind == .fixtureBLE, seenFrames.isEmpty, let v = e.value, v == enqueued, v < 40 else { return false }; enqueued += 1
            case .sendRequested:
                guard kind == .displayHeartbeat, !sawSend, e.value == nil else { return false }; sawSend = true
            case .sendAccepted:
                guard kind == .displayHeartbeat, sawSend, !sawAccepted, e.value == nil else { return false }; sawAccepted = true
            case .response:
                guard kind == .displayHeartbeat, sawAccepted, !sawResponse, let v = e.value, (0...65535).contains(v) else { return false }; sawResponse = true
            case .observation:
                guard kind == .projectionObservation, let v = e.value, v == observed+1, v <= 4 else { return false }
                if v == 2 {firstPicture=e.elapsedMs}
                if v == 3 {guard let firstPicture, e.elapsedMs-firstPicture >= 9_999 else{return false}}
                observed = v
            case .finished:
                guard index == entries.count-1, let v = e.value else { return false }
                switch kind {
                case .fixtureBLE: guard (0...6).contains(v) else{return false}
                case .displayHeartbeat: guard (0...4).contains(v), v > 1 || sawResponse else{return false}
                case .projectionObservation: guard (0...5).contains(v), (v != 0 && v != 5) || observed == 4 else{return false}
                }
            }
        }
        return true
    }
    func matchesWindow(start:Double,durationMS:Int)->Bool {
        let wall=createdAt.timeIntervalSince1970
        guard valid,start.isFinite,start>0,(1...900_000).contains(durationMS),let last=entries.last else{return false}
        return wall>=start && wall+Double(last.elapsedMs)/1000<=start+Double(durationMS)/1000
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count > 0, data.count <= 131_072 else { throw CocoaError(.fileReadCorruptFile) }
        let j = try JSONDecoder().decode(Self.self, from: data)
        guard j.valid else { throw CocoaError(.fileReadCorruptFile) }; return j
    }
}

struct CompanionJournalStore {
    let directory: URL
    static func applicationFolder(_ name: String) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appendingPathComponent(name, isDirectory:true)
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at:directory, withIntermediateDirectories:true)
        let attributes = try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        #if os(iOS)
        var folder = directory; var v = URLResourceValues(); v.isExcludedFromBackup = true; try folder.setResourceValues(v)
        #endif
    }
    func url(_ id:UUID) -> URL { directory.appendingPathComponent(id.uuidString+".nbtjournal") }
    static func load(_ file:URL) throws -> CompanionJournal {
        let a = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard a.isRegularFile == true, a.isSymbolicLink != true, let size = a.fileSize, (1...131_072).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        // Read at most limit+1, even if the selected file grows after preflight.
        let h = try FileHandle(forReadingFrom:file); defer { try? h.close() }
        let data = try h.read(upToCount:131_073) ?? Data()
        guard data.count == size else { throw CocoaError(.fileReadCorruptFile) }
        return try CompanionJournal.decode(data)
    }
    func save(_ journal:CompanionJournal) throws {
        guard journal.valid else { throw CocoaError(.fileWriteUnknown) }; try prepare()
        let target = url(journal.id)
        if (try? target.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == true {throw CocoaError(.fileWriteNoPermission)}
        if FileManager.default.fileExists(atPath:target.path) {
            let old = try Self.load(target)
            guard old.id == journal.id, old.kind == journal.kind, old.createdAt == journal.createdAt,
                  journal.entries.starts(with:old.entries) else { throw CocoaError(.fileWriteFileExists) }
            if old == journal { return }
            guard !old.finished else { throw CocoaError(.fileWriteFileExists) }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(journal)
        #if os(iOS)
        try data.write(to:target,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to:target,options:[.atomic])
        #endif
    }
    func historyResult() throws -> (items:[CompanionJournal], damaged:Int) {
        try prepare()
        let files=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil).filter{$0.pathExtension=="nbtjournal"}
        var damaged=0;var items:[CompanionJournal]=[]
        for file in files {
            do {
                let value: CompanionJournal = try { () throws -> CompanionJournal in
                    let j = try Self.load(file)
            guard file.lastPathComponent == j.id.uuidString+".nbtjournal" else { throw CocoaError(.fileReadCorruptFile) }; return j
                }()
                items.append(value)
            } catch {damaged+=1}
        }
        return (items.sorted{$0.createdAt > $1.createdAt},damaged)
    }
    func history() throws -> [CompanionJournal] {try historyResult().items}
}

#if os(iOS)
/// Used on the main thread, one writer per experiment. Failure blocks further active work;
/// no stale session is automatically restarted after process death.
final class CompanionRecorder {
    private var journal: CompanionJournal?
    private var store: CompanionJournalStore?
    private var clock = 0.0
    var failed = false
    func begin(_ kind:CompanionJournal.Kind, id:UUID) -> Bool {
        do {
            let s = CompanionJournalStore(directory:try CompanionJournalStore.applicationFolder("CompanionEvidenceB38"))
            let j = CompanionJournal(id:id,kind:kind); try s.save(j)
            journal=j;store=s;clock=ProcessInfo.processInfo.systemUptime;failed=false;return true
        } catch {failed=true;return false}
    }
    @discardableResult func record(_ step:CompanionJournal.Step, value:Int?=nil) -> Bool {
        guard !failed,var next=journal,let store else {return false}
        if next.finished {return step == .finished && next.entries.last?.value == value}
        let delta=ProcessInfo.processInfo.systemUptime-clock
        guard delta.isFinite,delta>=0,delta<=1800,next.append(step,elapsedMs:Int(delta*1000),value:value) else {failed=true;return false}
        do {try store.save(next);journal=next;return true} catch {failed=true;return false}
    }
}
#endif
