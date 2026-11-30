import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Durable sample counts are deliberately separate from UI callbacks/queued work.
struct SpeedStreamMetrics: Codable, Sendable, Equatable {
    var accepted = 0
    var written = 0
    var durable = 0
    var dropped = 0
    var errors = 0
    var pending = 0
    var bytes: Int64 = 0
    var counts: [String: Int] = [:]
    var durableCounts: [String: Int] = [:]
    var lastError: String?
    var lastFlushUptime: Double?
}

struct SpeedStreamEntry: Codable, Sendable, Equatable {
    let name: String
    let file: String
    let records: Int
    let bytes: Int64
    let sha256: String
    let invalidLines: Int
    let trailingBytes: Int
}

struct SpeedStreamManifest: Codable, Sendable, Equatable {
    var schema = "SpeedStreams-v2"
    let sessionID: UUID
    let entries: [SpeedStreamEntry]
    let metrics: SpeedStreamMetrics
    let recovered: Bool
    let complete: Bool
    var meaning = "complete means local stream write integrity, not all sensors available or physical accuracy"
    var clockPolicy = "device sample clocks and callback uptime/wall anchors retained separately; no vehicle sample clock"
    var privacy = "no pairing keys/authentication payloads; phone geographic coordinates omitted"
    var valid: Bool {
        // Bound individual values BEFORE summing: malformed imported counters
        // must fail validation, never overflow an Int or inflate UI counts.
        guard schema == "SpeedStreams-v2", entries.count <= SpeedStreamArchive.names.count,
              Set(entries.map(\.name)).count == entries.count,
              entries.allSatisfy({ SpeedStreamArchive.names.contains($0.name) && $0.file == $0.name + ".jsonl" &&
                  (0...1_000_000).contains($0.records) && (0...256*1024*1024).contains($0.bytes) &&
                  $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) &&
                  (0...1_000_000).contains($0.invalidLines) && (0...256*1024*1024).contains($0.trailingBytes) }),
              [metrics.accepted,metrics.written,metrics.durable,metrics.dropped,metrics.errors,metrics.pending].allSatisfy({ (0...100_000_000).contains($0) }),
              metrics.pending == 0, metrics.durable <= metrics.written, metrics.written <= metrics.accepted,
              metrics.bytes >= 0, metrics.bytes <= 256*1024*1024,
              metrics.lastFlushUptime.map({ $0.isFinite && $0 >= 0 }) ?? true else { return false }
        let counts = Dictionary(uniqueKeysWithValues: entries.map { ($0.name,$0.records) })
        guard metrics.counts == counts, Set(metrics.durableCounts.keys) == Set(counts.keys),
              metrics.durableCounts.allSatisfy({ $0.value >= 0 && $0.value <= (counts[$0.key] ?? -1) }),
              metrics.durableCounts.values.reduce(0,+) == metrics.durable,
              metrics.written == entries.reduce(0, { $0 + $1.records }),
              metrics.bytes == entries.reduce(0, { $0 + $1.bytes }) else { return false }
        return !complete || (entries.count == SpeedStreamArchive.names.count && !recovered &&
            metrics.errors == 0 && metrics.dropped == 0 && metrics.accepted == metrics.written &&
            metrics.durable == metrics.written && entries.allSatisfy { $0.invalidLines == 0 && $0.trailingBytes == 0 })
    }
}

/// Single file-writer queue; bounded ingress; one fsync checkpoint each second.
/// append returning true means queued, NEVER that storage has succeeded.
final class SpeedStreamRecorder: @unchecked Sendable {
    struct Limits: Sendable {
        var pendingRecords = 8192
        var lineBytes = 65_536
        var totalBytes: Int64 = 256 * 1024 * 1024
        var recordsPerStream = 100_000
        var reserveBytes: Int64 = 64 * 1024 * 1024
        var syncInterval: Double = 1
    }
    private let queue = DispatchQueue(label: "NineBotTrace.speed.stream-writer", qos: .utility)
    private let lock = NSLock()
    private var state = SpeedStreamMetrics()
    private var accepting = true
    private let directory: URL
    private let sessionID: UUID
    private let limits: Limits
    private var handles: [String: FileHandle] = [:] // writer queue only
    private var timer: DispatchSourceTimer?
    private var sealed: SpeedStreamManifest?
    private var lastSpaceCheckBytes: Int64 = 0

    init(root: URL, sessionID: UUID, limits: Limits = .init()) throws {
        guard limits.pendingRecords > 0, limits.lineBytes > 0, limits.totalBytes > 0,
              limits.recordsPerStream > 0, limits.reserveBytes >= 0, limits.syncInterval > 0,
              limits.syncInterval.isFinite else { throw EvidenceCatalog.Failure.invalidLimits }
        self.sessionID = sessionID; self.limits = limits
        let parent = try EvidenceCatalog.localPrivateDirectory(root, name: SpeedStreamArchive.folder)
        directory = parent.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw EvidenceCatalog.Failure.sourceChanged }
        try EvidenceFileIO.checkSpace(at: parent, bytes: 1_048_576, reserve: limits.reserveBytes)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            for name in SpeedStreamArchive.names.sorted() {
                let path = directory.appendingPathComponent(name + ".jsonl")
                guard FileManager.default.createFile(atPath: path.path, contents: Data()) else { throw EvidenceCatalog.Failure.ioFailure }
                handles[name] = try FileHandle(forWritingTo: path)
            }
        } catch {
            for h in handles.values { try? h.close() }; throw error
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + limits.syncInterval, repeating: limits.syncInterval)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            do { try self.synchronizeOnQueue() } catch { self.noteFailure("sync_failed") }
        }
        timer = t; t.resume()
    }
    deinit { timer?.cancel(); for h in handles.values { try? h.close() } }

    @discardableResult func append<T: Encodable & Sendable>(_ stream: String, _ value: T) -> Bool {
        lock.lock()
        guard accepting, SpeedStreamArchive.names.contains(stream), state.pending < limits.pendingRecords else {
            // Once sealed, late callbacks must not mutate the immutable manifest.
            if accepting { state.dropped += 1; state.lastError = SpeedStreamArchive.names.contains(stream) ? "writer_backpressure" : "unknown_stream" }
            lock.unlock(); return false
        }
        state.accepted += 1; state.pending += 1
        // Enqueue under the admission lock: finish's queue barrier cannot overtake us.
        queue.async { [self] in
            defer { lock.lock(); state.pending -= 1; lock.unlock() }
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                var bytes = try encoder.encode(value)
                guard bytes.first == 0x7b, bytes.last == 0x7d, bytes.count <= limits.lineBytes else { throw EvidenceCatalog.Failure.invalidJSON }
                bytes.append(0x0a)
                let before = metrics()
                guard before.bytes + Int64(bytes.count) <= limits.totalBytes,
                      (before.counts[stream] ?? 0) < limits.recordsPerStream else { throw EvidenceCatalog.Failure.tooLarge }
                if before.bytes - lastSpaceCheckBytes >= 1_048_576 {
                    try EvidenceFileIO.checkSpace(at: directory, bytes: 1_048_576, reserve: limits.reserveBytes)
                    lastSpaceCheckBytes = before.bytes
                }
                guard let handle = handles[stream] else { throw EvidenceCatalog.Failure.ioFailure }
                try handle.write(contentsOf: bytes)
                lock.lock(); state.written += 1; state.bytes += Int64(bytes.count); state.counts[stream, default: 0] += 1; lock.unlock()
            } catch { noteFailure("sample_write_failed") }
        }
        lock.unlock(); return true
    }

    func metrics() -> SpeedStreamMetrics { lock.lock(); defer { lock.unlock() }; return state }
    private func noteFailure(_ message: String) { lock.lock(); state.errors += 1; state.lastError = message; lock.unlock() }
    private func synchronizeOnQueue() throws {
        for h in handles.values { try h.synchronize() }
        lock.lock(); state.durable = state.written; state.durableCounts = state.counts
        state.lastFlushUptime = ProcessInfo.processInfo.systemUptime; lock.unlock()
    }
    func flush() throws { try queue.sync { try synchronizeOnQueue() } }

    /// Call on a worker, after producers stop. Idempotent, retaining sources on errors.
    func finish() throws -> SpeedStreamManifest {
        lock.lock(); accepting = false; lock.unlock()
        return try queue.sync {
            if let sealed { return sealed }
            timer?.cancel(); timer = nil
            try synchronizeOnQueue()
            let entries = try SpeedStreamArchive.entries(in: directory)
            let m = metrics()
            // A failed/partial write is detectable; never silently bless it as complete.
            var actual = m
            actual.written = entries.reduce(0) { $0 + $1.records }
            actual.bytes = entries.reduce(0) { $0 + $1.bytes }
            actual.counts = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.records) })
            actual.durable = actual.written; actual.durableCounts = actual.counts
            if actual.written != m.written || entries.contains(where: { $0.invalidLines > 0 || $0.trailingBytes > 0 }) {
                actual.errors += 1; actual.lastError = "stream_reconciliation_failed"
            }
            actual.accepted = max(actual.accepted, actual.written)
            let manifest = SpeedStreamManifest(sessionID: sessionID, entries: entries, metrics: actual, recovered: false,
                complete: actual.errors == 0 && actual.dropped == 0)
            guard manifest.valid else { throw EvidenceCatalog.Failure.invalidJSON }
            try SpeedStreamArchive.writeManifest(manifest, directory: directory)
            sealed = manifest
            lock.lock(); state = actual; lock.unlock()
            for h in handles.values { try? h.close() }; handles.removeAll()
            return manifest
        }
    }
}

enum SpeedStreamArchive {
    static let folder = "SpeedStreams-v2"
    static let names: Set<String> = ["VehicleSpeed", "VehicleBLEPackets", "VehicleAuxiliary", "BluetoothTiming", "RSSI",
        "GPS", "RawAccelerometer", "RawGyroscope", "DeviceMotion", "Barometer", "ClockSynchronization", "MotionPhases", "ExternalReferenceCSC", "SensorEvents"]

    private static func directory(sessionID: UUID, root: URL) throws -> URL {
        let parent = root.appendingPathComponent(folder, isDirectory: true)
        try EvidenceFileIO.validateDirectory(parent)
        let d = parent.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try EvidenceFileIO.validateDirectory(d); return d
    }
    static func exists(sessionID: UUID, root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(folder + "/" + sessionID.uuidString).path)
    }
    private static func uncommitted(root: URL) throws -> [UUID] {
        let parent = root.appendingPathComponent(folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: parent.path) else { return [] }
        try EvidenceFileIO.validateDirectory(parent)
        let items = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey,.isSymbolicLinkKey])
        guard items.count <= 4096 else { throw EvidenceCatalog.Failure.tooLarge }
        return try items.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { item in
            guard let id = UUID(uuidString:item.lastPathComponent), id.uuidString == item.lastPathComponent else { return nil }
            try EvidenceFileIO.validateDirectory(item)
            let final = root.appendingPathComponent("SessionDiagnostics-v1/speed-"+id.uuidString+".json")
            return FileManager.default.fileExists(atPath:final.path) ? nil : id
        }
    }
    static func hasUncommitted(root: URL) -> Bool { (try? uncommitted(root:root).isEmpty == false) ?? false }
    /// Covers interruption before the first summary checkpoint. Originals stay
    /// untouched and only complete, independently decoded records are recovered.
    static func prepareOrphanRecovery(root: URL) throws {
        guard !SpeedRecoveryJournal.hasPending(root:root), let id = try uncommitted(root:root).first else { return }
        let manifest = try recover(sessionID:id,root:root)
        let d = try directory(sessionID:id,root:root)
        func decodeLines<T: Decodable>(_ type: T.Type, _ stream: String, limit: Int) throws -> [T] {
            let file = d.appendingPathComponent(stream+".jsonl")
            guard FileManager.default.fileExists(atPath:file.path) else { return [] }
            let h = try EvidenceFileIO.openExternal(file); defer { try? h.close() }
            var values: [T] = [], pending = Data(), tooLong = false
            while let chunk = try h.read(upToCount:65_536), !chunk.isEmpty {
                for byte in chunk {
                    if byte == 10 {
                        if !tooLong, values.count < limit, let value = try? JSONDecoder().decode(T.self,from:pending) { values.append(value) }
                        pending.removeAll(keepingCapacity:true); tooLong = false
                    } else if pending.count < 65_536 { pending.append(byte) } else { tooLong = true }
                }
            }
            return values
        }
        let vehicle = try decodeLines(SpeedReadObservation.self,"VehicleSpeed",limit:24000)
        let auxiliary = try decodeLines(SpeedReadObservation.self,"VehicleAuxiliary",limit:24000)
        let rawReads = (vehicle+auxiliary).sorted { $0.id < $1.id }
        // An interrupted last request/unknown envelope may create a gap. Reindex
        // only this derived summary; streamed original request IDs stay unchanged.
        var reads: [SpeedReadObservation] = []
        for read in rawReads.prefix(24000) {
            guard read.queuedUptime.isFinite, read.queuedUptime >= 0, SpeedReplyPolicy.permitsRead(read.register),
                  read.value?.isFinite ?? true else { continue }
            var r = SpeedReadObservation(id:reads.count+1,stage:read.stage,targetHz:read.targetHz,register:read.register,queuedUptime:read.queuedUptime)
            r.firstSubmittedUptime=read.firstSubmittedUptime; r.submittedUptime=read.submittedUptime; r.chunks=read.chunks
            r.receivedUptime=read.receivedUptime; r.source=read.source; r.destination=read.destination; r.command=read.command
            r.raw=read.raw; r.value=read.value; r.result=read.result; r.linkID=read.linkID
            r.firstNotificationUptime=read.firstNotificationUptime; r.handledUptime=read.handledUptime
            r.writeAcknowledgedUptime=read.writeAcknowledgedUptime; r.wireCounter=read.wireCounter; reads.append(r)
        }
        let motion = try decodeLines(B82RideEvidence.Motion.self,"DeviceMotion",limit:40000).filter(\.valid)
        let gps = try decodeLines(SpeedGPSObservation.self,"GPS",limit:2000).map(\.location).filter(\.valid)
        let starts = reads.map(\.queuedUptime) + motion.map(\.receivedUptime) + gps.map(\.receivedUptime)
        let ends = reads.flatMap { [$0.queuedUptime,$0.firstSubmittedUptime,$0.submittedUptime,$0.receivedUptime,$0.handledUptime,$0.writeAcknowledgedUptime].compactMap{$0} } + motion.map(\.receivedUptime) + gps.map(\.receivedUptime)
        let start = starts.min() ?? 0, end = ends.filter(\.isFinite).max() ?? start
        let epochs = motion.map(\.receivedEpoch) + gps.map(\.receivedEpoch)
        let created = epochs.min() ?? Date().timeIntervalSince1970
        var report = SpeedBenchmarkEvidence(id:id,createdEpoch:created,startUptime:start)
        report.captureBuild="0.9.60-B88"; report.endEpoch=epochs.max() ?? created; report.endUptime=max(start,end)
        report.stopReason="recoveredStreamBeforeSummaryCheckpoint"; report.recoverySnapshot=true
        report.streams=manifest; report.reads=reads; report.motion=motion; report.locations=gps
        report.authVerified=reads.contains { $0.result == "accepted" && $0.register == SpeedReplyPolicy.speed }
        report.motionAvailable = !motion.isEmpty
        report.markers=[.init(uptime:start,kind:"recoveredOriginalStreams",detail:"Interrupted before summary checkpoint; stage/calibration completion unknown. Original IDs retained in JSONL.")]
        guard report.validClosed else {
            // Still retain/export raw streams if a partial request has inconsistent
            // timestamps. Do not normalize it into apparently valid measurement.
            report.reads=[]; report.authVerified=false
            guard report.validClosed else { throw EvidenceCatalog.Failure.invalidJSON }
            try SpeedRecoveryJournal.save(report,root:root); return
        }
        try SpeedRecoveryJournal.save(report,root:root)
    }
    static func entries(in directory: URL) throws -> [SpeedStreamEntry] {
        try EvidenceFileIO.validateDirectory(directory)
        var result: [SpeedStreamEntry] = []
        for name in names.sorted() {
            let file = directory.appendingPathComponent(name + ".jsonl")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let h = try EvidenceFileIO.openExternal(file); defer { try? h.close() }
            let snap = try EvidenceFileIO.snapshot(h)
            guard snap.bytes <= 256 * 1024 * 1024 else { throw EvidenceCatalog.Failure.tooLarge }
            var hash = SHA256(), remainder = Data(), count = 0, invalid = 0, overflow = false, lineBytes = 0
            while let chunk = try h.read(upToCount: 65_536), !chunk.isEmpty {
                hash.update(data: chunk)
                for byte in chunk {
                    if byte == 0x0a {
                        if overflow { invalid += 1 }
                        else if !remainder.isEmpty {
                            do { _ = try EvidenceCatalog.strictJSONObject(remainder); count += 1 } catch { invalid += 1 }
                        } else { invalid += 1 }
                        remainder.removeAll(keepingCapacity: true); overflow = false; lineBytes = 0
                    } else {
                        lineBytes += 1
                        if remainder.count < 65_536 { remainder.append(byte) } else { overflow = true }
                    }
                }
            }
            guard try EvidenceFileIO.snapshot(h).token == snap.token else { throw EvidenceCatalog.Failure.sourceChanged }
            result.append(.init(name: name, file: name + ".jsonl", records: count, bytes: snap.bytes,
                sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), invalidLines: invalid, trailingBytes: lineBytes))
        }
        return result
    }
    static func writeManifest(_ manifest: SpeedStreamManifest, directory: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest), url = directory.appendingPathComponent("Manifest.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let h = try EvidenceFileIO.openExternal(url); defer { try? h.close() }
            guard try h.read(upToCount: 1_048_577) == data else { throw EvidenceCatalog.Failure.sourceChanged }
            return
        }
        try data.write(to: url, options: .atomic)
        let h = try FileHandle(forWritingTo: url); defer { try? h.close() }; try h.synchronize()
    }
    static func load(sessionID: UUID, root: URL) throws -> SpeedStreamManifest {
        let d = try directory(sessionID: sessionID, root: root)
        let h = try EvidenceFileIO.openExternal(d.appendingPathComponent("Manifest.json")); defer { try? h.close() }
        guard let data = try h.read(upToCount: 1_048_577), data.count <= 1_048_576 else { throw EvidenceCatalog.Failure.tooLarge }
        let m = try JSONDecoder().decode(SpeedStreamManifest.self, from: data)
        guard m.sessionID == sessionID, m.valid, m.entries == (try entries(in: d)) else { throw EvidenceCatalog.Failure.sourceChanged }
        return m
    }
    /// Crash salvage preserves every original byte, including a truncated final line.
    /// Without a durable manifest, lost pre-crash queue depth is unknowable.
    static func recover(sessionID: UUID, root: URL) throws -> SpeedStreamManifest {
        let d = try directory(sessionID: sessionID, root: root)
        if FileManager.default.fileExists(atPath: d.appendingPathComponent("Manifest.json").path) { return try load(sessionID: sessionID, root: root) }
        let e = try entries(in: d)
        let count = e.reduce(0) { $0 + $1.records }
        var m = SpeedStreamMetrics(); m.accepted = count; m.written = count; m.durable = count
        m.bytes = e.reduce(0) { $0 + $1.bytes }; m.counts = Dictionary(uniqueKeysWithValues: e.map { ($0.name, $0.records) }); m.durableCounts = m.counts
        m.errors = max(1, e.reduce(0) { $0 + $1.invalidLines + ($1.trailingBytes > 0 ? 1 : 0) }); m.lastError = "recovered_after_interruption_unwritten_queue_unknown"
        let result = SpeedStreamManifest(sessionID: sessionID, entries: e, metrics: m, recovered: true, complete: false)
        guard result.valid else { throw EvidenceCatalog.Failure.invalidJSON }
        try writeManifest(result, directory: d); return result
    }
    static func exportRecords(sessionID: UUID, root: URL) throws -> [EvidenceCatalog.Record] {
        let manifest = try recover(sessionID: sessionID, root: root)
        let prefix = folder + "/" + sessionID.uuidString + "/"
        return try (manifest.entries.map(\.file) + ["Manifest.json"]).map { file in
            var record = try EvidenceCatalog.inspect(relativePath: prefix + file, root: root, limits: .init())
            guard EvidenceCatalog.isExportable(record) else { throw EvidenceCatalog.Failure.invalidSelection }
            record.category = "speedStream"; record.wizardSessionID = sessionID
            record.relatedOriginalPath = "SessionDiagnostics-v1/speed-" + sessionID.uuidString + ".json"
            record.incomplete = record.incomplete || !manifest.complete
            if let entry = manifest.entries.first(where: { $0.file == file }) {
                record.eventCount = entry.records; record.countBasis = "verified_complete_jsonl_records"
            }
            return record
        }
    }
}
