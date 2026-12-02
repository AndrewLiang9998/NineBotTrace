import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Immutable write-ahead provenance in the existing hashed SensorEvents stream.
struct SpeedSessionMetadata: Codable, Sendable, Equatable {
    var event = "sessionMetadata-v1"
    let sessionID: UUID
    let captureBuild: String
    let createdEpoch: Double
    let startUptime: Double
    let mode: String
    var valid: Bool {
        event == "sessionMetadata-v1" && SpeedCaptureSchema.validBuild(captureBuild) &&
        createdEpoch.isFinite && createdEpoch >= 0 && startUptime.isFinite && startUptime >= 0 &&
        ["connectionOnly", "speed"].contains(mode)
    }
}

struct SpeedSessionLifecycle: Codable, Sendable {
    let sessionID: UUID
    let event: String
    let mode: String?
    let uptime: Double
    static let events: Set<String> = ["session_started","connection_verified","capture_mode_changed","speed_capture_started","capture_interrupted","session_finalized"]
    var valid: Bool { Self.events.contains(event) && uptime.isFinite && uptime >= 0 &&
        (mode == nil || mode == "connectionOnly" || mode == "speed") }
}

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
    var peakPending: Int? = nil
    var maxFlushMS: Double? = nil
    var lastDurableProgressUptime: Double?
    var oldestUndurableUptime: Double?
    var oldestPendingAgeMS: Double?
    var pendingByteUpperBound: Int?
    var encodedPendingBytes: Int?
    var peakEncodedPendingBytes: Int?
    var queueWaitP95MS: Double?
    var queueWaitP99MS: Double?
    func captureHealthy(now: Double = ProcessInfo.processInfo.systemUptime, maxAge: Double = 3) -> Bool {
        guard let last = lastFlushUptime, now >= last, now - last <= maxAge,
              durable > 0, errors == 0, dropped == 0,
              (oldestPendingAgeMS ?? 0) <= maxAge * 1000 else { return false }
        if let oldest = oldestUndurableUptime { return now >= oldest && now - oldest <= maxAge }
        return true
    }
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
        let segmented = schema == "SpeedStreams-v3"
        guard (segmented || schema == "SpeedStreams-v2"), SpeedStreamArchive.validLayout(entries, segmented: segmented),
              entries.allSatisfy({ SpeedStreamArchive.names.contains($0.name) &&
                  (0...1_000_000).contains($0.records) && (0...256*1024*1024).contains($0.bytes) &&
                  $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) &&
                  (0...1_000_000).contains($0.invalidLines) && (0...256*1024*1024).contains($0.trailingBytes) }),
              [metrics.accepted,metrics.written,metrics.durable,metrics.dropped,metrics.errors,metrics.pending].allSatisfy({ (0...100_000_000).contains($0) }),
              metrics.pending == 0, metrics.durable <= metrics.written, metrics.written <= metrics.accepted,
              metrics.bytes >= 0, metrics.bytes <= (segmented ? SpeedStreamArchive.maxArchiveBytes : 256*1024*1024),
              metrics.lastFlushUptime.map({ $0.isFinite && $0 >= 0 }) ?? true,
              metrics.peakPending.map({ (0...100_000_000).contains($0) }) ?? true,
              [metrics.oldestPendingAgeMS,metrics.queueWaitP95MS,metrics.queueWaitP99MS,metrics.lastDurableProgressUptime,metrics.oldestUndurableUptime].allSatisfy({ $0.map { $0.isFinite && $0 >= 0 } ?? true }),
              [metrics.pendingByteUpperBound,metrics.encodedPendingBytes,metrics.peakEncodedPendingBytes].allSatisfy({ $0.map { $0 >= 0 } ?? true }),
              metrics.maxFlushMS.map({ $0.isFinite && $0 >= 0 }) ?? true else { return false }
        let counts = SpeedStreamArchive.counts(entries)
        guard metrics.counts == counts, Set(metrics.durableCounts.keys) == Set(counts.keys),
              metrics.durableCounts.allSatisfy({ $0.value >= 0 && $0.value <= (counts[$0.key] ?? -1) }),
              metrics.durableCounts.values.reduce(0,+) == metrics.durable,
              metrics.written == entries.reduce(0, { $0 + $1.records }),
              metrics.bytes == entries.reduce(0, { $0 + $1.bytes }) else { return false }
        return !complete || (Set(entries.map(\.name)) == SpeedStreamArchive.names && !recovered &&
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
        var totalBytes: Int64 = SpeedStreamArchive.maxArchiveBytes
        var recordsPerStream = 8_000_000
        var segmentRecords = 32_768
        var segmentBytes = 8 * 1024 * 1024
        var pendingBytes = 256 * 1024 * 1024
        var reserveBytes: Int64 = 64 * 1024 * 1024
        var syncInterval: Double = 1
    }
    private let encodingQueue = DispatchQueue(label: "NineBotTrace.speed.stream-encode", qos: .utility)
    private let queue = DispatchQueue(label: "NineBotTrace.speed.stream-writer", qos: .utility)
    private let lock = NSLock()
    private var state = SpeedStreamMetrics()
    private var accepting = true
    private let directory: URL
    private let sessionID: UUID
    private let limits: Limits
    private var handles: [String: FileHandle] = [:] // writer queue only
    private var dirtyStreams: Set<String> = []
    private var timer: DispatchSourceTimer?
    private var sealed: SpeedStreamManifest?
    private var lastSpaceCheckBytes: Int64 = 0
    private var part: [String: Int] = [:], partRows: [String: Int] = [:], partBytes: [String: Int] = [:]
    private var filesCreated = SpeedStreamArchive.names.count
    // Only bounded Encodable Trace models are queued. Reserve their permitted encoded
    // upper bound without encoding or blocking on disk on a BLE callback thread.
    private var firstUnwritten = 1, enqueueTimes: [Int: Double] = [:]
    private var waitHistogram = Array(repeating: 0, count: 18)
    private var dequeued = 0
    private var flushRequested = false

    init(root: URL, sessionID: UUID, limits: Limits = .init(), metadata: SpeedSessionMetadata? = nil) throws {
        guard metadata.map({ $0.valid && $0.sessionID == sessionID }) ?? true else { throw EvidenceCatalog.Failure.invalidJSON }
        guard limits.pendingRecords > 0, limits.lineBytes > 0, limits.totalBytes > 0,
              limits.recordsPerStream > 0, (1...65536).contains(limits.lineBytes),
              limits.totalBytes <= SpeedStreamArchive.maxArchiveBytes, limits.pendingBytes > limits.lineBytes,
              (1...100_000).contains(limits.segmentRecords), (1...128*1024*1024).contains(limits.segmentBytes),
              limits.reserveBytes >= 0, limits.syncInterval > 0,
              limits.syncInterval.isFinite else { throw EvidenceCatalog.Failure.invalidLimits }
        self.sessionID = sessionID; self.limits = limits
        let parent = try EvidenceCatalog.localPrivateDirectory(root, name: SpeedStreamArchive.folder)
        directory = parent.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw EvidenceCatalog.Failure.sourceChanged }
        try EvidenceFileIO.checkSpace(at: parent, bytes: 1_048_576, reserve: limits.reserveBytes)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try EvidenceCatalog.protectLocalEvidence(directory)
        do {
            for name in SpeedStreamArchive.names.sorted() {
                let path = directory.appendingPathComponent(name + ".jsonl")
                guard FileManager.default.createFile(atPath: path.path, contents: Data()) else { throw EvidenceCatalog.Failure.ioFailure }
                try EvidenceCatalog.protectLocalEvidence(path)
                handles[name] = try FileHandle(forWritingTo: path)
            }
        } catch {
            for h in handles.values { try? h.close() }; throw error
        }
        if let metadata {
            // Commit provenance before returning a recorder to any BLE producer.
            guard append("SensorEvents", metadata) else { throw EvidenceCatalog.Failure.ioFailure }
            try flush()
            guard metrics().durableCounts["SensorEvents"] == 1 else { throw EvidenceCatalog.Failure.ioFailure }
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
        guard accepting, SpeedStreamArchive.names.contains(stream), state.pending < limits.pendingRecords, state.pending < limits.pendingBytes / (limits.lineBytes + 1) else {
            // Once sealed, late callbacks must not mutate the immutable manifest.
            if accepting { state.dropped += 1; state.lastError = SpeedStreamArchive.names.contains(stream) ? "writer_backpressure" : "unknown_stream" }
            lock.unlock(); return false
        }
        state.accepted += 1; state.pending += 1
        state.peakPending = max(state.peakPending ?? 0,state.pending)
        let sequence = state.accepted, enqueued = ProcessInfo.processInfo.systemUptime
        enqueueTimes[sequence] = enqueued
        // Admission and sequence assignment share a lock. Both subsequent queues
        // are serial, so a flush barrier observes admitted records in order.
        encodingQueue.async { [self] in
            let data = try? encodedLine(value, sequence:sequence)
            lock.lock()
            state.encodedPendingBytes = (state.encodedPendingBytes ?? 0) + (data?.count ?? 0)
            state.peakEncodedPendingBytes = max(state.peakEncodedPendingBytes ?? 0, state.encodedPendingBytes ?? 0)
            lock.unlock()
            queue.async { [self] in
                let waitMS = max(0, (ProcessInfo.processInfo.systemUptime - enqueued) * 1000)
                lock.lock()
                waitHistogram[min(waitHistogram.count-1, Int(ceil(log2(max(1,waitMS)))))] += 1
                dequeued += 1
                lock.unlock()
                defer {
                    lock.lock(); state.pending -= 1
                    state.encodedPendingBytes = (state.encodedPendingBytes ?? 0) - (data?.count ?? 0)
                    enqueueTimes.removeValue(forKey:sequence); firstUnwritten = sequence + 1; lock.unlock()
                }
                guard let data else { noteFailure("sample_encode_failed"); return }
                do { try write(data, to:stream) }
                catch { noteFailure("sample_write_failed") }
            }
        }
        lock.unlock(); return true
    }
    private func encodedLine<T:Encodable>(_ value:T, sequence:Int) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let object = try encoder.encode(value)
        guard object.first == 0x7b, object.last == 0x7d, object.count <= limits.lineBytes else { throw EvidenceCatalog.Failure.invalidJSON }
        var bytes = Data("{\"_traceSequence\":\(sequence)".utf8)
        if object.count > 2 { bytes.append(44) }
        bytes.append(contentsOf:object.dropFirst())
        guard bytes.count <= limits.lineBytes else { throw EvidenceCatalog.Failure.tooLarge }
        bytes.append(10)
        return bytes
    }
    private func write(_ bytes:Data, to stream:String) throws {
        lock.lock(); let writtenBytes = state.bytes, count = state.counts[stream] ?? 0; lock.unlock()
        guard writtenBytes + Int64(bytes.count) <= limits.totalBytes, count < limits.recordsPerStream else { throw EvidenceCatalog.Failure.tooLarge }
        if writtenBytes - lastSpaceCheckBytes >= 1_048_576 {
            try EvidenceFileIO.checkSpace(at: directory, bytes: 1_048_576, reserve: limits.reserveBytes)
            lastSpaceCheckBytes = writtenBytes
        }
        if (partRows[stream] ?? 0) > 0 &&
            ((partRows[stream] ?? 0) >= limits.segmentRecords || (partBytes[stream] ?? 0) + bytes.count > limits.segmentBytes) {
            try rotate(stream)
        }
        guard let handle = handles[stream] else { throw EvidenceCatalog.Failure.ioFailure }
        dirtyStreams.insert(stream)
        try handle.write(contentsOf:bytes)
        partRows[stream,default:0] += 1; partBytes[stream,default:0] += bytes.count
        lock.lock()
        if state.written == state.durable { state.oldestUndurableUptime = ProcessInfo.processInfo.systemUptime }
        state.written += 1; state.bytes += Int64(bytes.count); state.counts[stream,default:0] += 1; lock.unlock()
    }

    private func rotate(_ stream: String) throws {
        guard filesCreated < SpeedStreamArchive.maxSegments, let old = handles[stream] else { throw EvidenceCatalog.Failure.tooLarge }
        let next = (part[stream] ?? 0) + 1
        let path = directory.appendingPathComponent(SpeedStreamArchive.filename(stream, next))
        try EvidenceFileIO.checkSpace(at: directory, bytes: Int64(limits.segmentBytes), reserve: limits.reserveBytes)
        try old.synchronize()
        // withoutOverwriting preserves an unexpected existing file on interruption.
        try Data().write(to: path, options: .withoutOverwriting)
        try EvidenceCatalog.protectLocalEvidence(path)
        let handle = try FileHandle(forWritingTo: path)
        handles[stream] = handle; part[stream] = next; partRows[stream] = 0; partBytes[stream] = 0; filesCreated += 1
        try old.close()
    }
    @discardableResult func lifecycle(_ event: String, mode: String? = nil, uptime: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        let row = SpeedSessionLifecycle(sessionID: sessionID, event: event, mode: mode, uptime: uptime)
        return row.valid && append("SensorEvents", row)
    }
    func metrics() -> SpeedStreamMetrics {
        lock.lock(); defer { lock.unlock() }
        var m = state
        m.oldestPendingAgeMS = enqueueTimes[firstUnwritten].map { max(0, 1000 * (ProcessInfo.processInfo.systemUptime - $0)) } ?? 0
        m.pendingByteUpperBound = state.pending * (limits.lineBytes + 1)
        // Upper endpoints of power-of-two millisecond buckets; the overflow bucket is unknown.
        func percentile(_ p: Double) -> Double? {
            guard dequeued > 0 else { return nil }
            let target = Int(ceil(Double(dequeued) * p)); var n = 0
            for (bucket, count) in waitHistogram.enumerated() {
                n += count
                if n >= target { return bucket == waitHistogram.count - 1 ? nil : pow(2.0, Double(bucket)) }
            }
            return nil
        }
        m.queueWaitP95MS = percentile(0.95); m.queueWaitP99MS = percentile(0.99)
        return m
    }
    func requestFlush() {
        lock.lock()
        guard accepting, !flushRequested else { lock.unlock(); return }
        flushRequested = true
        encodingQueue.async { [self] in
            queue.async { [self] in
                do { try synchronizeOnQueue() } catch { noteFailure("sync_failed") }
                lock.lock(); flushRequested = false; lock.unlock()
            }
        }
        lock.unlock()
    }
    private func noteFailure(_ message: String) { lock.lock(); state.errors += 1; state.lastError = message; lock.unlock() }
    private func synchronizeOnQueue() throws {
        let started=ProcessInfo.processInfo.systemUptime
        for stream in dirtyStreams {
            guard let handle = handles[stream] else { throw EvidenceCatalog.Failure.ioFailure }
            try handle.synchronize()
        }
        dirtyStreams.removeAll(keepingCapacity:true)
        lock.lock()
        if state.durable < state.written { state.lastDurableProgressUptime = ProcessInfo.processInfo.systemUptime }
        state.maxFlushMS = max(state.maxFlushMS ?? 0, (ProcessInfo.processInfo.systemUptime - started) * 1000)
        state.durable = state.written; state.durableCounts = state.counts; state.oldestUndurableUptime = nil
        state.lastFlushUptime = ProcessInfo.processInfo.systemUptime; lock.unlock()
    }
    func flush() throws {
        try encodingQueue.sync { try queue.sync { try synchronizeOnQueue() } }
    }

    /// Call on a worker, after producers stop. Idempotent, retaining sources on errors.
    func finish() throws -> SpeedStreamManifest {
        lock.lock(); accepting = false; lock.unlock()
        encodingQueue.sync {}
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
            actual.counts = SpeedStreamArchive.counts(entries)
            actual.durable = actual.written; actual.durableCounts = actual.counts
            if actual.written != m.written || entries.contains(where: { $0.invalidLines > 0 || $0.trailingBytes > 0 }) {
                actual.errors += 1; actual.lastError = "stream_reconciliation_failed"
            }
            actual.accepted = max(actual.accepted, actual.written)
            let manifest = SpeedStreamManifest(schema: SpeedStreamArchive.schema(for: entries), sessionID: sessionID, entries: entries, metrics: actual, recovered: false,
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

    static let maxArchiveBytes: Int64 = 1024 * 1024 * 1024
    static let maxSegments = 1024
    static func filename(_ name: String, _ index: Int) -> String {
        index == 0 ? name + ".jsonl" : name + String(format: ".part%06d.jsonl", index)
    }
    static func parseFilename(_ file: String) -> (name: String, index: Int)? {
        let parts = file.components(separatedBy: ".")
        guard let name = parts.first, names.contains(name), parts.last == "jsonl" else { return nil }
        if parts.count == 2 { return (name, 0) }
        guard parts.count == 3, parts[1].count == 10, parts[1].hasPrefix("part"),
              let index = Int(parts[1].dropFirst(4)), index > 0, index < maxSegments, filename(name,index) == file else { return nil }
        return (name, index)
    }
    static func counts(_ entries: [SpeedStreamEntry]) -> [String: Int] {
        entries.reduce(into: [:]) { $0[$1.name, default: 0] += $1.records }
    }
    static func schema(for entries: [SpeedStreamEntry]) -> String {
        entries.contains { $0.file != filename($0.name, 0) } ? "SpeedStreams-v3" : "SpeedStreams-v2"
    }
    static func validLayout(_ entries: [SpeedStreamEntry], segmented: Bool) -> Bool {
        guard entries.count <= (segmented ? maxSegments : names.count) else { return false }
        var indices: [String: Set<Int>] = [:]
        for e in entries {
            guard let f = parseFilename(e.file), f.name == e.name, segmented || f.index == 0,
                  indices[e.name, default: []].insert(f.index).inserted else { return false }
        }
        return indices.values.allSatisfy { $0 == Set(0..<$0.count) }
    }

    private static func directory(sessionID: UUID, root: URL) throws -> URL {
        let parent = root.appendingPathComponent(folder, isDirectory: true)
        try EvidenceFileIO.validateDirectory(parent)
        let d = parent.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try EvidenceFileIO.validateDirectory(d); return d
    }
    static func exists(sessionID: UUID, root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(folder + "/" + sessionID.uuidString).path)
    }
    private static func discovered(root: URL) throws -> [UUID] {
        let parent = root.appendingPathComponent(folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: parent.path) else { return [] }
        try EvidenceFileIO.validateDirectory(parent)
        let items = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey,.isSymbolicLinkKey])
        guard items.count <= 4096 else { throw EvidenceCatalog.Failure.tooLarge }
        return items.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { item in
            guard let id = UUID(uuidString:item.lastPathComponent), id.uuidString == item.lastPathComponent else { return nil }
            // Validate each individual source during recovery, not while enumerating.
            let isolated = root.appendingPathComponent("SpeedRecoveryQuarantine-v1/"+id.uuidString+".json")
            return FileManager.default.fileExists(atPath:isolated.path) ? nil : id
        }
    }
    private static func finalURL(_ id: UUID, root: URL) -> URL {
        root.appendingPathComponent("SessionDiagnostics-v1/speed-" + id.uuidString + ".json")
    }
    // Once a full hash check succeeds, repeated connects need only compare stable
    // device/inode/change-time tokens. This in-process hint never survives relaunch.
    private static let verifiedLock = NSLock()
    private static var verifiedTokens: [String: [String]] = [:]
    private static func signature(_ id: UUID, root: URL, streamDirectory: URL) throws -> [String] {
        let summary = try EvidenceFileIO.snapshotRelative("SessionDiagnostics-v1/speed-" + id.uuidString + ".json", root:root)
        let manifest = try EvidenceFileIO.snapshotRelative(folder + "/" + id.uuidString + "/Manifest.json", root:root)
        return [summary.token, manifest.token] + (try sources(in:streamDirectory)).map { $0.file + "|" + $0.snapshot.token }
    }
    /// Only a complete, previously sealed raw set with its original session
    /// metadata can replace the in-memory report as the source for later export.
    static func verifyRawHandoff(_ report:SpeedBenchmarkEvidence, root:URL) throws -> String {
        guard let expected = report.streams, expected.sessionID == report.id, expected.valid,
              expected.complete, !expected.recovered, expected.metrics.errors == 0, expected.metrics.dropped == 0,
              expected.entries.contains(where: { $0.file == "SensorEvents.jsonl" && $0.records > 0 }) else {
            throw EvidenceCatalog.Failure.invalidSelection
        }
        let relative = folder + "/" + report.id.uuidString + "/SensorEvents.jsonl"
        let handle = try EvidenceFileIO.openRelative(relative,root:root)
        defer { try? handle.close() }
        let before = try EvidenceFileIO.snapshot(handle)
        guard let prefix = try handle.read(upToCount:65_537), let end = prefix.firstIndex(of:10),
              let metadata = try? JSONDecoder().decode(SpeedSessionMetadata.self,from:Data(prefix[..<end])),
              metadata.valid, metadata.sessionID == report.id, metadata.createdEpoch == report.createdEpoch,
              metadata.startUptime == report.startUptime, metadata.captureBuild == report.captureBuild else {
            throw EvidenceCatalog.Failure.invalidJSON
        }
        let seal = try readManifestSnapshot(sessionID:report.id,root:root)
        guard seal.manifest == expected, try load(sessionID:report.id,root:root) == expected,
              try EvidenceFileIO.snapshotRelative(relative,root:root).token == before.token else {
            throw EvidenceCatalog.Failure.sourceChanged
        }
        return SHA256.hash(data:seal.bytes).map { String(format:"%02x",$0) }.joined()
    }

    static func queuedExportRecord(_ id:UUID,root:URL,expectedSeal:String?) throws -> EvidenceCatalog.Record {
        let pinned:(manifest:SpeedStreamManifest,token:String)?
        if let expectedSeal {
            let seal = try readManifestSnapshot(sessionID:id,root:root)
            guard seal.manifest.complete, !seal.manifest.recovered,
                  SHA256.hash(data:seal.bytes).map({ String(format:"%02x",$0) }).joined() == expectedSeal else {
                throw EvidenceCatalog.Failure.sourceChanged
            }
            pinned = (seal.manifest,seal.snapshot.token)
        } else { pinned = nil }
        if try !validFinal(id,root:root) {
            guard expectedSeal != nil else { throw EvidenceCatalog.Failure.invalidSelection }

            _ = recoverInactive(root:root,candidates:[id])
            guard try validFinal(id,root:root) else { throw EvidenceCatalog.Failure.invalidSelection }
        }
        let record = try EvidenceCatalog.inspect(relativePath:"SessionDiagnostics-v1/speed-" + id.uuidString + ".json",root:root,limits:.init())
        guard record.parseStatus == "parsedMetadata", EvidenceCatalog.isExportable(record) else { throw EvidenceCatalog.Failure.invalidSelection }
        if let pinned {
            let relative = folder + "/" + id.uuidString + "/Manifest.json"
            guard record.speedStreamManifest == pinned.manifest,
                  try EvidenceFileIO.snapshotRelative(relative,root:root).token == pinned.token else {
                throw EvidenceCatalog.Failure.sourceChanged
            }
        }
        return record
    }
    static func validFinal(_ id: UUID, root: URL) throws -> Bool {
        let file = finalURL(id, root: root)
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let streamDirectory: URL?
        var initial: [String] = []
        if exists(sessionID:id,root:root) {
            let d = try directory(sessionID:id,root:root)
            guard FileManager.default.fileExists(atPath:d.appendingPathComponent("Manifest.json").path) else { return false }
            initial = try signature(id,root:root,streamDirectory:d)
            verifiedLock.lock(); let known = verifiedTokens[file.path] == initial; verifiedLock.unlock()
            if known { return true }
            streamDirectory = d
        } else { streamDirectory = nil }
        let value: SpeedBenchmarkEvidence
        do { value = try SpeedRecoveryJournal.read(file) }
        catch { if isCorrupt(error) { return false }; throw error }
        guard value.id == id else { return false }
        guard let streamDirectory else { return value.streams == nil }
        let manifest = try load(sessionID:id,root:root)
        guard value.streams == manifest else { return false }
        guard try signature(id,root:root,streamDirectory:streamDirectory) == initial else { throw EvidenceCatalog.Failure.sourceChanged }
        verifiedLock.lock()
        if verifiedTokens.count >= 32, let key = verifiedTokens.keys.first { verifiedTokens.removeValue(forKey:key) }
        verifiedTokens[file.path] = initial; verifiedLock.unlock()
        return true
    }
    static func uncommitted(root: URL) throws -> [UUID] {
        try discovered(root: root).filter { (try? validFinal($0, root: root)) != true }
    }
    static func hasUncommitted(root: URL) -> Bool { (try? uncommitted(root:root).isEmpty == false) ?? true }
    /// Covers interruption before the first summary checkpoint. Originals stay
    /// untouched and only complete, independently decoded records are recovered.
    static func recoveryCandidates(root: URL) throws -> [UUID] {
        Array(Set(try discovered(root:root)+SpeedRecoveryJournal.ids(root:root))).sorted { $0.uuidString < $1.uuidString }
    }
    struct RecoveryResult: Sendable { var recovered=0; var deferred=0; var quarantined=0 }
    // Caller takes a snapshot BEFORE opening the new session. No active session
    // can be recovered/sealed by this worker, even if a new BLE connection starts.
    private static let recoveryLock = NSLock()
    static func recoverInactive(root: URL, candidates: [UUID]) -> RecoveryResult {
        recoveryLock.lock(); defer { recoveryLock.unlock() }
        var result=RecoveryResult();var candidates=candidates
        do { if let old=try SpeedRecoveryJournal.legacy(root:root),!candidates.contains(old.id) { candidates.append(old.id) } }
        catch {
            if isCorrupt(error) { do {try SpeedRecoveryJournal.quarantineCorrupt(root:root);result.quarantined+=1} catch {result.deferred+=1} }
            else {result.deferred+=1}
        }
        for id in candidates {
            if Task.isCancelled { break }
            let final=root.appendingPathComponent("SessionDiagnostics-v1/speed-"+id.uuidString+".json")
            let q=root.appendingPathComponent("SpeedRecoveryQuarantine-v1/"+id.uuidString+".json")
            guard !FileManager.default.fileExists(atPath:q.path) else {continue}
            do {
                let hadFinal = FileManager.default.fileExists(atPath: final.path)
                let token = hadFinal ? try EvidenceFileIO.snapshotRelative("SessionDiagnostics-v1/speed-" + id.uuidString + ".json", root: root).token : nil
                if hadFinal, try validFinal(id, root: root) { continue }
                let report: SpeedBenchmarkEvidence?
                if exists(sessionID:id,root:root) {report=try rebuildOrphan(id:id,root:root)}
                else {report=try SpeedRecoveryJournal.checkpoint(id:id,root:root)}
                if let report {
                    if report.streams != nil && !exists(sessionID:id,root:root) { result.deferred += 1; continue }
                    if let token {
                        guard try EvidenceFileIO.snapshotRelative("SessionDiagnostics-v1/speed-" + id.uuidString + ".json", root: root).token == token else { throw EvidenceCatalog.Failure.sourceChanged }
                        let q = try EvidenceCatalog.localPrivateDirectory(root, name: "SpeedRecoveryQuarantine-v1")
                        let original = q.appendingPathComponent("summary-" + id.uuidString + "-" + UUID().uuidString + ".json")
                        try FileManager.default.moveItem(at: final, to: original)
                    }
                    try EvidenceCatalog.storeDiagnostic(report,id:id,kind:"speed",applicationSupport:root)
                    result.recovered+=1
                } else { result.deferred += 1 }
                // Keep original checkpoint until verified export; finalized reports
                // are excluded from future recovery scans.
            } catch {
                if isCorrupt(error) {
                    do {try quarantineSession(id:id,root:root,error:error);result.quarantined+=1}
                    catch {result.deferred+=1}
                } else {result.deferred+=1}
            }
        }
        return result
    }
    // Legacy recovery tool: returns one independently reconstructed report.
    static func prepareOrphanRecovery(root: URL) throws {
        if SpeedRecoveryJournal.hasPending(root:root) {
            do { if try SpeedRecoveryJournal.recover(root:root) != nil { return } }
            catch { guard isCorrupt(error) else { throw error };try SpeedRecoveryJournal.quarantineCorrupt(root:root,id:try SpeedRecoveryJournal.ids(root:root).first) }
        }
        for id in try uncommitted(root:root) {
            do {try SpeedRecoveryJournal.save(rebuildOrphan(id:id,root:root),root:root);return}
            catch {guard isCorrupt(error) else {throw error};try quarantineSession(id:id,root:root,error:error)}
        }
    }
    private static func quarantineSession(id:UUID,root:URL,error:Error) throws {
        let q=try EvidenceCatalog.localPrivateDirectory(root,name:"SpeedRecoveryQuarantine-v1")
        let note=["sessionID":id.uuidString,"reason":"\(error is DecodingError ? "invalidJSON" : String(describing:error));rawOriginalRetained"]
        try JSONEncoder().encode(note).write(to:q.appendingPathComponent(id.uuidString+".json"),options:.atomic)
    }
    private static func isCorrupt(_ error: Error) -> Bool {
        if error is DecodingError { return true }
        if let failure=error as? EvidenceCatalog.Failure { switch failure {case .invalidJSON,.integrityMismatch:return true;default:break} }
        return false
    }
    static func quarantineCount(root: URL) -> Int {
        let q = root.appendingPathComponent("SpeedRecoveryQuarantine-v1")
        return (try? FileManager.default.contentsOfDirectory(atPath:q.path).filter { $0.hasSuffix(".json") }.count) ?? 0
    }
    private static func rebuildOrphan(id: UUID, root: URL) throws -> SpeedBenchmarkEvidence {
        let manifest = try recover(sessionID:id,root:root)
        let d = try directory(sessionID:id,root:root)
        var fullStart:Double?, fullEnd:Double?, fullEpochStart:Double?, fullEpochEnd:Double?
        func observe(_ times:[Double],epochs:[Double]=[]) {
            for t in times where t.isFinite && t>=0 && t<=1e10 { fullStart=min(fullStart ?? t,t);fullEnd=max(fullEnd ?? t,t) }
            for e in epochs where e.isFinite && e>=0 && e<=1e11 {fullEpochStart=min(fullEpochStart ?? e,e);fullEpochEnd=max(fullEpochEnd ?? e,e)}
        }
        func decodeLines<T: Decodable>(_ type: T.Type, _ stream: String, limit: Int, visit: (T)->Void) throws -> [T] {
            var values: [T] = []
            let decoder = JSONDecoder()
            for entry in manifest.entries.filter({ $0.name == stream }).sorted(by: { (parseFilename($0.file)?.index ?? 0) < (parseFilename($1.file)?.index ?? 0) }) {
                let file = d.appendingPathComponent(entry.file)
                let h = try EvidenceFileIO.openExternal(file); defer { try? h.close() }
                let before = try EvidenceFileIO.snapshot(h)
                guard before.bytes == entry.bytes else { throw EvidenceCatalog.Failure.sourceChanged }
                var hash = SHA256()
                _ = try scanLines(h, size: before.bytes, chunk: { hash.update(data: $0) }) { line in
                    if let line, let value = try? decoder.decode(T.self,from:line) {
                        visit(value); if values.count < limit { values.append(value) }
                    }
                }
                let digest = hash.finalize().map { String(format:"%02x", $0) }.joined()
                guard digest == entry.sha256, try EvidenceFileIO.snapshot(h).token == before.token else { throw EvidenceCatalog.Failure.sourceChanged }
            }
            return values
        }
        let metadata = try decodeLines(SpeedSessionMetadata.self,"SensorEvents",limit:2, visit:{ _ in }).filter { $0.valid && $0.sessionID == id }.first
        var mode = metadata?.mode, sawConnectionProof = false
        _ = try decodeLines(SpeedSessionLifecycle.self, "SensorEvents", limit: 0) { row in
            guard row.valid, row.sessionID == id else { return }
            observe([row.uptime])
            if row.event == "connection_verified" { sawConnectionProof = true }
            if ["capture_mode_changed","speed_capture_started"].contains(row.event), row.mode == "speed" { mode = "speed" }
        }
        struct CallbackTime: Decodable { let receivedUptime: Double?; let receivedEpoch: Double?; let sampleUptime: Double?; let uptime: Double? }
        for stream in ["RawAccelerometer","RawGyroscope","Barometer","ClockSynchronization","ExternalReferenceCSC","MotionPhases","RSSI","VehicleBLEPackets"] {
            _ = try decodeLines(CallbackTime.self,stream,limit:0) { row in
                observe([row.receivedUptime ?? row.uptime ?? row.sampleUptime].compactMap { $0 },epochs:[row.receivedEpoch].compactMap { $0 })
            }
        }
        // Aggregate the actual set across all raw segments. A single known profile is
        // usable; mixed or unknown profile IDs never get promoted into the recovered summary.
        var observedProfiles = Set<String>()
        func observeRead(_ r: SpeedReadObservation) {
            if let name = r.profileID { observedProfiles.insert(name) }
            observe([r.queuedUptime,r.firstSubmittedUptime,r.submittedUptime,r.receivedUptime,r.handledUptime,r.writeAcknowledgedUptime].compactMap { $0 })
        }
        let vehicle = try decodeLines(SpeedReadObservation.self,"VehicleSpeed",limit:24000,visit:observeRead)
        let auxiliary = try decodeLines(SpeedReadObservation.self,"VehicleAuxiliary",limit:24000,visit:observeRead)
        let observedProfile = observedProfiles.count == 1 ? observedProfiles.first : nil
        let consistentProfile = observedProfiles.isEmpty || (observedProfile.map {
            [SpeedVehicleProfile.mmax2.id, SpeedVehicleProfile.legacyUART.id].contains($0)
        } ?? false)
        let rawReads = (vehicle+auxiliary).sorted { $0.id < $1.id }
        // An interrupted last request/unknown envelope may create a gap. Reindex
        // only this derived summary; streamed original request IDs stay unchanged.
        let profile = observedProfile == SpeedVehicleProfile.mmax2.id ? SpeedVehicleProfile.mmax2 : .legacyUART
        var reads: [SpeedReadObservation] = []
        for read in rawReads.prefix(24000) {
            guard consistentProfile, read.profileID == observedProfile,
                  read.queuedUptime.isFinite, read.queuedUptime >= 0, profile.permitsRead(read.register),
                  read.value?.isFinite ?? true else { continue }
            var r = SpeedReadObservation(id:reads.count+1,stage:read.stage,targetHz:read.targetHz,register:read.register,queuedUptime:read.queuedUptime)
            r.firstSubmittedUptime=read.firstSubmittedUptime; r.submittedUptime=read.submittedUptime; r.chunks=read.chunks
            r.receivedUptime=read.receivedUptime; r.source=read.source; r.destination=read.destination; r.command=read.command
            r.raw=read.raw; r.value=read.value; r.result=read.result; r.linkID=read.linkID
            r.firstNotificationUptime=read.firstNotificationUptime; r.handledUptime=read.handledUptime
            r.profileID=read.profileID; r.unit=read.unit; r.wireGeneration=read.wireGeneration
            r.writeAcknowledgedUptime=read.writeAcknowledgedUptime; r.wireCounter=read.wireCounter; r.stageRunID=read.stageRunID; r.associationConfidence=read.associationConfidence; reads.append(r)
        }
        let motion = try decodeLines(B82RideEvidence.Motion.self,"DeviceMotion",limit:40000,visit:{if $0.valid {observe([$0.receivedUptime],epochs:[$0.receivedEpoch])}}).filter(\.valid)
        let gps = try decodeLines(SpeedGPSObservation.self,"GPS",limit:2000,visit:{if $0.location.valid {observe([$0.location.receivedUptime],epochs:[$0.location.receivedEpoch])}}).map(\.location).filter(\.valid)
        let timing = try decodeLines(SpeedBLETimingEvidence.self,"BluetoothTiming",limit:2000,visit:{observe([$0.uptime])}).filter { $0.uptime.isFinite && $0.uptime >= 0 }
        let starts = reads.map(\.queuedUptime) + motion.map(\.receivedUptime) + gps.map(\.receivedUptime) + timing.map(\.uptime)
        let ends = reads.flatMap { [$0.queuedUptime,$0.firstSubmittedUptime,$0.submittedUptime,$0.receivedUptime,$0.handledUptime,$0.writeAcknowledgedUptime].compactMap{$0} } + motion.map(\.receivedUptime) + gps.map(\.receivedUptime) + timing.map(\.uptime)
        let start = metadata?.startUptime ?? fullStart ?? starts.min() ?? 0, end = max(start, fullEnd ?? ends.filter(\.isFinite).max() ?? start)
        let epochs = motion.map(\.receivedEpoch) + gps.map(\.receivedEpoch)
        let created = metadata?.createdEpoch ?? fullEpochStart ?? epochs.min() ?? Date().timeIntervalSince1970
        var report = SpeedBenchmarkEvidence(id:id,createdEpoch:created,startUptime:start)
        report.vehicleProfileID = consistentProfile ? observedProfile : nil
        report.captureBuild=metadata?.captureBuild; report.captureMode=mode; report.endEpoch=max(created,fullEpochEnd ?? epochs.max() ?? (created + end-start)); report.endUptime=max(start,end)
        report.stopReason="recoveredStreamBeforeSummaryCheckpoint"; report.recoverySnapshot=true
        report.streams=manifest; report.reads=reads; report.motion=motion; report.locations=gps
        report.recoveredRawCounts=manifest.metrics.counts
        report.recoveredSummaryScope="boundedDecodedPreview; full decoded time bounds and original record counts in sealed manifest; run completion/accuracy unknown; recompute from NDJSON"
        report.omittedReads=max(0,(manifest.metrics.counts["VehicleSpeed"] ?? 0)+(manifest.metrics.counts["VehicleAuxiliary"] ?? 0)-reads.count)
        report.omittedMotion=max(0,(manifest.metrics.counts["DeviceMotion"] ?? 0)-motion.count)
        report.omittedLocations=max(0,(manifest.metrics.counts["GPS"] ?? 0)-gps.count)
        // Do not claim recovered authentication merely from an accepted label.
        report.authVerified = sawConnectionProof
        report.recoveredAuthEvidence = sawConnectionProof ? "localConnectionVerifiedEvent" : "unknownNoDurableEvent"
        report.motionAvailable = !motion.isEmpty
        report.markers=[.init(uptime:start,kind:"recoveredOriginalStreams",detail:"Interrupted before summary checkpoint; stage/calibration completion unknown. Original IDs retained in JSONL. Build unknown for legacy sessions without provenance.")]
        for event in timing.filter({ $0.uptime >= start && $0.uptime <= end }).prefix(999) {
            report.markers.append(.init(uptime:event.uptime,kind:event.event,detail:event.detail ?? "recoveredTimingMetadata"))
        }
        guard report.validClosed else {
            // Still retain/export raw streams if a partial request has inconsistent
            // timestamps. Do not normalize it into apparently valid measurement.
            report.omittedReads += report.reads.count; report.reads=[]
            guard report.validClosed else { throw EvidenceCatalog.Failure.invalidJSON }
            return report
        }
        return report
    }
    private struct Source {
        let name: String
        let file: String
        let index: Int
        let snapshot: EvidenceFileIO.Snapshot
    }
    private static func sources(in directory: URL) throws -> [Source] {
        try EvidenceFileIO.validateDirectory(directory)
        let filenames = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard filenames.count <= maxSegments + 16 else { throw EvidenceCatalog.Failure.tooLarge }
        var result: [Source] = []
        var total: Int64 = 0
        var segmented = false
        for file in filenames where file.hasSuffix(".jsonl") {
            guard let part = parseFilename(file) else { throw EvidenceCatalog.Failure.invalidJSON }
            let h = try EvidenceFileIO.openExternal(directory.appendingPathComponent(file)); defer { try? h.close() }
            let snap = try EvidenceFileIO.snapshot(h)
            guard snap.bytes >= 0, snap.bytes <= 256*1024*1024, total <= maxArchiveBytes - snap.bytes else { throw EvidenceCatalog.Failure.tooLarge }
            total += snap.bytes; segmented = segmented || part.index != 0
            result.append(.init(name: part.name, file: file, index: part.index, snapshot: snap))
        }
        guard result.count <= maxSegments, segmented || total <= 256*1024*1024 else { throw EvidenceCatalog.Failure.tooLarge }
        result.sort { ($0.name,$0.index) < ($1.name,$1.index) }
        for parts in Dictionary(grouping: result, by: { $0.name }).values {
            guard parts.enumerated().allSatisfy({ $0.offset == $0.element.index }) else { throw EvidenceCatalog.Failure.invalidJSON }
        }
        return result
    }
    // Stream bounded lines. The closure receives nil for an oversized complete line.
    private static func scanLines(_ h: FileHandle, size: Int64, chunk: (Data)->Void, line: (Data?) throws -> Void) throws -> Int {
        var remainder = Data(), count = 0, read: Int64 = 0
        while let data = try h.read(upToCount:65_536), !data.isEmpty {
            try Task.checkCancellation(); read += Int64(data.count)
            guard read <= size else { throw EvidenceCatalog.Failure.sourceChanged }
            chunk(data)
            var start = data.startIndex
            while start < data.endIndex {
                let end = data[start...].firstIndex(of:10) ?? data.endIndex
                count += end - start
                if count <= 65_536 { remainder.append(data[start..<end]) }
                guard end < data.endIndex else { break }
                try line(count <= 65_536 ? remainder : nil)
                count = 0; remainder.removeAll(keepingCapacity: true); start = end + 1
            }
        }
        guard read == size else { throw EvidenceCatalog.Failure.sourceChanged }
        return count
    }
    static func entries(in directory: URL) throws -> [SpeedStreamEntry] {
        try Task.checkCancellation()
        let sources = try sources(in: directory)
        var result: [SpeedStreamEntry] = []
        let segmented = sources.contains { $0.index > 0 }
        var sequences: [Int: UInt64] = [:]
        var lastByStream: [String: Int] = [:]
        for source in sources {
            try Task.checkCancellation()
            let h = try EvidenceFileIO.openExternal(directory.appendingPathComponent(source.file)); defer { try? h.close() }
            guard try EvidenceFileIO.snapshot(h).token == source.snapshot.token else { throw EvidenceCatalog.Failure.sourceChanged }
            var hash = SHA256(), count = 0, invalid = 0
            let trailing = try scanLines(h, size: source.snapshot.bytes, chunk: { hash.update(data: $0) }) { line in
                guard let line, let object = try? EvidenceCatalog.strictJSONObject(line) else { invalid += 1; return }
                if segmented {
                    guard let sequence = EvidenceCatalog.nonnegativeInteger(object["_traceSequence"]),
                          sequence > (lastByStream[source.name] ?? 0), sequence <= 100_000_000
                    else { invalid += 1; return }
                    let word = sequence / 64, bit = UInt64(1) << (sequence % 64)
                    guard sequences[word, default: 0] & bit == 0 else { invalid += 1; return }
                    sequences[word, default: 0] |= bit
                    lastByStream[source.name] = sequence
                }
                count += 1
            }
            guard try EvidenceFileIO.snapshot(h).token == source.snapshot.token else { throw EvidenceCatalog.Failure.sourceChanged }
            result.append(.init(name:source.name, file:source.file, records:count, bytes:source.snapshot.bytes,
                sha256:hash.finalize().map { String(format:"%02x",$0) }.joined(), invalidLines:invalid, trailingBytes:trailing))
        }
        let after = try self.sources(in: directory)
        guard after.map({ $0.file }) == sources.map({ $0.file }), after.map({ $0.snapshot.token }) == sources.map({ $0.snapshot.token }) else { throw EvidenceCatalog.Failure.sourceChanged }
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
        #if os(iOS)
        try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to:url,options:.atomic)
        #endif
        try EvidenceCatalog.protectLocalEvidence(url)
        let h = try FileHandle(forWritingTo: url); defer { try? h.close() }; try h.synchronize()
    }
    private static func readManifestSnapshot(sessionID: UUID, root: URL) throws -> (manifest: SpeedStreamManifest, bytes: Data, snapshot: EvidenceFileIO.Snapshot) {
        try Task.checkCancellation()
        let relative = folder + "/" + sessionID.uuidString + "/Manifest.json"
        let h = try EvidenceFileIO.openRelative(relative, root: root); defer { try? h.close() }
        let before = try EvidenceFileIO.snapshot(h)
        guard before.bytes <= 1_048_576 else { throw EvidenceCatalog.Failure.tooLarge }
        let data = try h.read(upToCount: 1_048_577) ?? Data()
        guard data.count == before.bytes, try EvidenceFileIO.snapshot(h).token == before.token,
              try EvidenceFileIO.snapshotRelative(relative, root: root).token == before.token else { throw EvidenceCatalog.Failure.sourceChanged }
        do { _ = try EvidenceCatalog.strictJSONObject(data) } catch { throw EvidenceCatalog.Failure.invalidJSON }
        let manifest = try JSONDecoder().decode(SpeedStreamManifest.self, from: data)
        guard manifest.sessionID == sessionID, manifest.valid else { throw EvidenceCatalog.Failure.invalidJSON }
        return (manifest, data, before)
    }
    static func load(sessionID: UUID, root: URL) throws -> SpeedStreamManifest {
        let d = try directory(sessionID: sessionID, root: root)
        let sealed = try readManifestSnapshot(sessionID: sessionID, root: root)
        let observed=try entries(in:d)
        let relative=folder+"/"+sessionID.uuidString+"/Manifest.json"
        guard try EvidenceFileIO.snapshotRelative(relative,root:root).token == sealed.snapshot.token else {throw EvidenceCatalog.Failure.sourceChanged}
        if sealed.manifest.entries != observed {
            let confirmed=try entries(in:d)
            guard confirmed==observed,try EvidenceFileIO.snapshotRelative(relative,root:root).token==sealed.snapshot.token else {throw EvidenceCatalog.Failure.sourceChanged}
            throw EvidenceCatalog.Failure.integrityMismatch
        }
        return sealed.manifest
    }
    /// Crash salvage preserves every original byte, including a truncated final line.
    /// Without a durable manifest, lost pre-crash queue depth is unknowable.
    static func recover(sessionID: UUID, root: URL) throws -> SpeedStreamManifest {
        let d = try directory(sessionID: sessionID, root: root)
        if FileManager.default.fileExists(atPath: d.appendingPathComponent("Manifest.json").path) { return try load(sessionID: sessionID, root: root) }
        let e = try entries(in: d)
        let count = e.reduce(0) { $0 + $1.records }
        var m = SpeedStreamMetrics(); m.accepted = count; m.written = count; m.durable = count
        m.bytes = e.reduce(0) { $0 + $1.bytes }; m.counts = counts(e); m.durableCounts = m.counts
        m.errors = max(1, e.reduce(0) { $0 + $1.invalidLines + ($1.trailingBytes > 0 ? 1 : 0) }); m.lastError = "recovered_after_interruption_unwritten_queue_unknown"
        let result = SpeedStreamManifest(schema: schema(for: e), sessionID: sessionID, entries: e, metrics: m, recovered: true, complete: false)
        guard result.valid else { throw EvidenceCatalog.Failure.invalidJSON }
        try writeManifest(result, directory: d); return result
    }
    static func exportRecords(sessionID: UUID, root: URL, expectedManifest: SpeedStreamManifest? = nil) throws -> [EvidenceCatalog.Record] {
        let manifest = try recover(sessionID: sessionID, root: root)
        guard expectedManifest == nil || manifest == expectedManifest else { throw EvidenceCatalog.Failure.sourceChanged }
        let prefix = folder + "/" + sessionID.uuidString + "/"
        let sealed = try readManifestSnapshot(sessionID: sessionID, root: root)
        guard sealed.manifest == manifest else { throw EvidenceCatalog.Failure.sourceChanged }
        let manifestHash = SHA256.hash(data: sealed.bytes).map { String(format: "%02x", $0) }.joined()
        let byFile = Dictionary(uniqueKeysWithValues:manifest.entries.map { ($0.file,$0) })
        let records = try (manifest.entries.map(\.file) + ["Manifest.json"]).map { file in
            try Task.checkCancellation()
            let entry = byFile[file]
            let verifiedLines = entry.map { $0.invalidLines == 0 && $0.trailingBytes == 0 } ?? false
            var record = try EvidenceCatalog.inspect(relativePath:prefix+file,root:root,limits:.init(),allowParsing:!verifiedLines)
            if verifiedLines {
                record.parseStatus = "parsedMetadata"; record.incomplete = false
                record.notes = ["Complete JSONL rows and SHA-256 checked against the sealed stream manifest."]
            }
            guard EvidenceCatalog.isExportable(record) else { throw EvidenceCatalog.Failure.invalidSelection }
            record.category = "speedStream"; record.wizardSessionID = sessionID
            record.relatedOriginalPath = "SessionDiagnostics-v1/speed-" + sessionID.uuidString + ".json"
            record.incomplete = record.incomplete || !manifest.complete
            if let entry {
                guard record.bytes == entry.bytes else { throw EvidenceCatalog.Failure.sourceChanged }
                // The final copy must match the sealed bytes, even if a new
                // stable snapshot appeared after load's hash verification.
                record.expectedSHA256 = entry.sha256
                record.eventCount = entry.records; record.countBasis = "verified_complete_jsonl_records"
            } else {
                guard record.snapshotToken == sealed.snapshot.token, record.bytes == sealed.bytes.count else { throw EvidenceCatalog.Failure.sourceChanged }
                record.expectedSHA256 = manifestHash
            }
            return record
        }
        guard try EvidenceFileIO.snapshotRelative(prefix + "Manifest.json", root: root).token == sealed.snapshot.token else { throw EvidenceCatalog.Failure.sourceChanged }
        return records
    }
}
