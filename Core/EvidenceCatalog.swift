import Foundation
import CoreFoundation

/// Declared generator identity, not a cryptographic signature or proof of authorship.
struct TraceProjectIdentity: Codable, Sendable, Equatable {
    let project: String
    let maintainer: String
    let repository: String
    let version: String
    let build: String
    static let current = TraceProjectIdentity(project: "NineBotTrace", maintainer: "AndrewLiang9998",
        repository: "https://github.com/AndrewLiang9998/NineBotTrace", version: "0.9.80", build: "108")
    var displayVersion: String { version + " / B" + build }
    var citation: String { project + " · " + maintainer + " · " + displayVersion + " · " + repository }
}

// Read-only inventory layered above the independent collectors. A parsed count is
// a count of retained records, never all radio packets or a physical-key verdict.
enum EvidenceCatalog {
    struct Limits: Sendable {
        var maxFileBytes: Int64 = 2 * 1024 * 1024 * 1024
        var maxExportBytes: Int64 = 4 * 1024 * 1024 * 1024
        var reserveBytes: Int64 = 64 * 1024 * 1024
        var maxRecords = 4096
        var maxDirectoryEntries = 16384
        var maxDepth = 8
        var maxJSONBytes = 8 * 1024 * 1024
        var maxJSONLBytes: Int64 = 128 * 1024 * 1024
        var maxJSONLLines = 100_000
        var maxLineBytes = 1024 * 1024
        var maxInventoryParseBytes: Int64 = 256 * 1024 * 1024
        var valid: Bool {
            maxFileBytes > 0 && maxFileBytes <= 8 * 1024 * 1024 * 1024 &&
            maxExportBytes > 0 && maxExportBytes <= 32 * 1024 * 1024 * 1024 &&
            reserveBytes >= 0 && reserveBytes <= 32 * 1024 * 1024 * 1024 &&
            (1...100_000).contains(maxRecords) && (1...1_000_000).contains(maxDirectoryEntries) &&
            (1...32).contains(maxDepth) && (1...64 * 1024 * 1024).contains(maxJSONBytes) &&
            maxJSONLBytes > 0 && maxJSONLBytes <= 1024 * 1024 * 1024 &&
            (1...1_000_000).contains(maxJSONLLines) && (1...8 * 1024 * 1024).contains(maxLineBytes) &&
            maxInventoryParseBytes > 0 && maxInventoryParseBytes <= 2 * 1024 * 1024 * 1024
        }
    }

    struct Record: Identifiable, Codable, Sendable, Equatable {
        var id: String { relativePath }
        var source: String
        var category: String
        var relativePath: String
        var name: String
        var bytes: Int64
        var modifiedEpoch: Double?
        var startEpoch: Double?
        var endEpoch: Double?
        var parseStatus: String
        var incomplete: Bool
        var eventCount: Int?
        var omittedEvents: Int?
        var notes: [String]
        var countBasis: String?
        // Local identity only; omitted from bundle entries. Rechecked before export.
        var snapshotToken: String?
        var relatedOriginalPath: String? = nil
        var wizardSessionID: UUID? = nil
        // Internal selection metadata. Bundle entries contain only original
        // files; this binds a B88 summary to its required sealed raw streams.
        var speedStreamManifest: SpeedStreamManifest? = nil
        var expectedSHA256: String? = nil
    }

    struct Inventory: Sendable {
        var records: [Record]
        var scannedFiles: Int
        var omittedRecords: Int
        var unreadableFiles: Int
        var warnings: [String]
    }

    enum Failure: Error, LocalizedError {
        case invalidLimits, unsafePath, invalidSource, tooLarge, insufficientSpace
        case sourceChanged, integrityMismatch, invalidSelection, invalidJSON, ioFailure
        var errorDescription: String? {
            switch self {
            case .invalidLimits: return "证据处理限额无效。"
            case .unsafePath: return "路径包含越界、符号链接或非普通文件，已停止。"
            case .invalidSource: return "此文件类型或文件状态不支持保留。"
            case .tooLarge: return "文件或导出总量超过限额，未产生部分导出。"
            case .insufficientSpace: return "可用空间不足，未开始复制。"
            case .sourceChanged: return "文件在盘点或复制期间改变，请停止相关采集并刷新后重试。"
            case .integrityMismatch: return "原件与已封存清单稳定不符；保留原件供复核。"
            case .invalidSelection: return "请选择有效且未重复的证据记录。"
            case .invalidJSON: return "JSON 无效、重复字段、非有限数值或结构超过限额。"
            case .ioFailure: return "读取或保存证据失败。"
            }
        }
    }

    static let speedJSONBytes = 48 * 1024 * 1024
    static let speedJSONNodes = 2_000_000
    static func isSpeedEvidencePath(_ path: String) -> Bool {
        let prefix = "SessionDiagnostics-v1/speed-"
        guard path.hasPrefix(prefix), path.hasSuffix(".json") else { return false }
        return UUID(uuidString: String(path.dropFirst(prefix.count).dropLast(5))) != nil
    }
    static func speedSession(relativePath: String) -> UUID? {
        if isSpeedEvidencePath(relativePath) {
            return UUID(uuidString: String(relativePath.dropFirst("SessionDiagnostics-v1/speed-".count).dropLast(5)))
        }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "SpeedStreams-v2",
              parts[2] == "Manifest.json" || SpeedStreamArchive.parseFilename(String(parts[2])) != nil else { return nil }
        return UUID(uuidString: String(parts[1]))
    }
    static func jsonBudget(relativePath: String, limits: Limits) -> Int {
        isSpeedEvidencePath(relativePath) && limits.maxJSONBytes == Limits().maxJSONBytes ? speedJSONBytes : limits.maxJSONBytes
    }
    static let sourceDirectories = ["WizardDiagnostics", "ReturnKeyLab-v2", "GATTObservations", "NineBotTraceGATT",
        "NineBotTrace-LocalCaptures", "NineBotTrace", "RadioSurvey-v1", "ProjectionSurvey-v1", "EvidenceImports-v1", "SessionDiagnostics-v1", "SpeedStreams-v2"]

    static func scan(applicationSupport: URL, limits: Limits = .init()) throws -> Inventory {
        guard limits.valid else { throw Failure.invalidLimits }
        try Task.checkCancellation()
        let fm = FileManager.default
        guard fm.fileExists(atPath: applicationSupport.path) else {
            return Inventory(records: [], scannedFiles: 0, omittedRecords: 0, unreadableFiles: 0, warnings: [])
        }
        let root = try EvidenceFileIO.canonicalDirectory(applicationSupport)
        var result = Inventory(records: [], scannedFiles: 0, omittedRecords: 0, unreadableFiles: 0, warnings: [])
        var enumerated = 0
        var parsingBudget = limits.maxInventoryParseBytes
        var parseLimitReported = false
        var stopped = false
        for source in sourceDirectories {
            if stopped { break }
            let directory = root.appendingPathComponent(source, isDirectory: true)
            if (try? fm.destinationOfSymbolicLink(atPath: directory.path)) != nil {
                result.unreadableFiles += 1; result.warnings.append("Rejected source directory symbolic link: \(source)"); continue
            }
            guard fm.fileExists(atPath: directory.path) else { continue }
            do { try EvidenceFileIO.validateDirectory(directory) } catch {
                result.unreadableFiles += 1; result.warnings.append("Rejected source directory: \(source)"); continue
            }
            guard let listing = fm.enumerator(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles], errorHandler: { _, _ in
                    result.unreadableFiles += 1
                    if result.warnings.count < 128 { result.warnings.append("Directory entry unreadable in: \(source)") }
                    return true
                }) else {
                result.unreadableFiles += 1; result.warnings.append("Cannot enumerate: \(source)"); continue
            }
            while let url = listing.nextObject() as? URL {
                try Task.checkCancellation()
                enumerated += 1
                if enumerated > limits.maxDirectoryEntries || result.records.count >= limits.maxRecords {
                    result.omittedRecords += 1
                    result.warnings.append("Inventory limit reached; omittedRecords is a lower bound, remaining count unknown.")
                    stopped = true; break
                }
                let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
                let candidatePath = url.path.hasPrefix(rootPrefix) ? url.path : url.standardizedFileURL.resolvingSymlinksInPath().path
                guard candidatePath.hasPrefix(rootPrefix) else {
                    result.unreadableFiles += 1; result.warnings.append("Skipped out-of-root entry in: \(source)"); continue
                }
                let relative = String(candidatePath.dropFirst(rootPrefix.count))
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                    if values.isSymbolicLink == true {
                        listing.skipDescendants(); result.unreadableFiles += 1
                        result.warnings.append("Skipped symbolic link: \(relative)"); continue
                    }
                    if relative.split(separator: "/").count > limits.maxDepth {
                        listing.skipDescendants(); result.omittedRecords += 1
                        result.warnings.append("Depth limit: \(relative); descendant count unknown."); continue
                    }
                    if values.isDirectory == true { continue }
                    guard values.isRegularFile == true else {
                        result.unreadableFiles += 1; continue
                    }
                    result.scannedFiles += 1
                    let lower = url.lastPathComponent.lowercased()
                    let size = try EvidenceFileIO.snapshotRelative(relative, root: root).bytes
                    let anticipated: Int64
                    if lower.hasSuffix(".jsonl") || lower.hasSuffix(".jsonl.tmp") { anticipated = min(size, limits.maxJSONLBytes) }
                    else if lower.hasSuffix(".json") || lower.hasSuffix(".nbtsdk") { anticipated = size <= jsonBudget(relativePath: relative, limits: limits) ? size : 0 }
                    else { anticipated = 0 }
                    let allowParsing = anticipated <= parsingBudget
                    if allowParsing { parsingBudget -= anticipated }
                    else if !parseLimitReported {
                        result.warnings.append("Inventory parsing byte budget reached; remaining originals listed with unknown counts.")
                        parseLimitReported = true
                    }
                    var record = try inspect(relativePath: relative, root: root, limits: limits, allowParsing: allowParsing)
                    if let displayName = importDisplayName(for: record, root: root) { record.name = displayName }
                    result.records.append(record)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    result.unreadableFiles += 1
                    // Damaged entries remain visible rather than disappearing from history.
                    result.records.append(Record(source: source, category: "unknown", relativePath: relative,
                        name: url.lastPathComponent, bytes: -1, parseStatus: "unreadable", incomplete: true,
                        notes: ["File metadata or content could not be read."]))
                }
            }
        }
        result.records.sort { ($0.modifiedEpoch ?? 0, $0.relativePath) > ($1.modifiedEpoch ?? 0, $1.relativePath) }
        if result.warnings.count > 128 {
            let dropped = result.warnings.count - 128
            result.warnings = Array(result.warnings.prefix(128)) + ["\(dropped) additional inventory warnings omitted."]
        }
        return result
    }

    static func isExportable(_ record: Record) -> Bool {
        record.bytes >= 0 && record.bytes <= Limits().maxFileBytes && record.snapshotToken != nil && !["changed", "unreadable"].contains(record.parseStatus)
    }

    // The pointer and import/checksum sidecars are recovery/metadata files, not
    // independent sessions. Explicit manual selection remains possible.
    static func isAuxiliary(_ record: Record) -> Bool {
        record.relativePath == "WizardDiagnostics/current.json" || record.category == "integrity" || record.name == "integrity-manifest.json" || record.relativePath.hasSuffix(".import.json") || record.relativePath.hasSuffix(".sha256.json")
    }
    static func visibleRecords(_ records: [Record]) -> [Record] {
        records.filter { record in
            guard record.relativePath == "WizardDiagnostics/current.json", let id = record.wizardSessionID else { return true }
            // Never hide a recovery pointer unless a usable corresponding archive exists.
            return !records.contains { $0.relativePath == "WizardDiagnostics/" + id.uuidString + ".json" && $0.wizardSessionID == id && $0.parseStatus == "parsedMetadata" && isExportable($0) }
        }
    }
    static func wizardExportRecords(session: UUID, records: [Record]) -> [Record] {
        let path = "WizardDiagnostics/" + session.uuidString + ".json"
        let prefix = "WizardDiagnostics/Originals/" + session.uuidString + "/"
        let canonical = records.first { $0.relativePath == path && $0.wizardSessionID == session && $0.parseStatus == "parsedMetadata" && isExportable($0) }
        let pointer = records.first { $0.relativePath == "WizardDiagnostics/current.json" && $0.wizardSessionID == session && $0.parseStatus == "parsedMetadata" && isExportable($0) }
        guard let primary = canonical ?? pointer else { return [] }
        let originals = records.filter { $0.relativePath.hasPrefix(prefix) }
        // Fail closed if a related file changed, is unreadable or exceeds bounds.
        guard originals.allSatisfy(isExportable) else { return [] }
        let ridePath = "SessionDiagnostics-v1/ride-" + session.uuidString + ".json"
        let ride = records.filter { $0.relativePath == ridePath }
        guard ride.allSatisfy({ $0.category == "rideTelemetry" && $0.wizardSessionID == session && $0.parseStatus == "parsedMetadata" && isExportable($0) }) else { return [] }
        return [primary] + (originals + ride).sorted { $0.relativePath < $1.relativePath }
    }
    static func latestExportRecords(_ records: [Record]) -> [Record] {
        let eligible = visibleRecords(records).filter { isExportable($0) && (!isAuxiliary($0) || ($0.relativePath == "WizardDiagnostics/current.json" && $0.wizardSessionID != nil && $0.parseStatus == "parsedMetadata")) && !$0.relativePath.hasPrefix("WizardDiagnostics/Originals/") }
        guard let latest = eligible.max(by: {
            ($0.modifiedEpoch ?? $0.startEpoch ?? 0, $0.relativePath) < ($1.modifiedEpoch ?? $1.startEpoch ?? 0, $1.relativePath)
        }) else { return [] }
        if ["wizard", "rideTelemetry"].contains(latest.category), let id = latest.wizardSessionID { return wizardExportRecords(session: id, records: records) }
        if let id = speedSession(relativePath: latest.relativePath) { return speedExportRecords(session: id, records: records) }
        // Import and GATT sidecars are automatically included by EvidenceCatalog.export.
        if let linked = latest.relatedOriginalPath {
            guard let original = records.first(where: { $0.relativePath == linked && isExportable($0) }) else { return [] }
            return [latest, original]
        }
        return [latest]
    }

    static func speedExportRecords(session: UUID, records: [Record]) -> [Record] {
        let path = "SessionDiagnostics-v1/speed-" + session.uuidString + ".json"
        guard let primary = records.first(where: { $0.relativePath == path && isExportable($0) }) else { return [] }
        let companions = records.filter { $0.source == "SpeedStreams-v2" && speedSession(relativePath: $0.relativePath) == session }
        guard companions.allSatisfy(isExportable) else { return [] }
        return [primary] + companions.sorted { $0.relativePath < $1.relativePath }
    }

    static func safeDisplayName(_ original: String) -> String? {
        guard original.utf8.count <= 4096, !original.contains("/"), !original.contains("\\") else { return nil }
        let cleaned = String(String.UnicodeScalarView(original.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        let name = String(cleaned.prefix(255))
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
    }

    private static func importDisplayName(for record: Record, root: URL) -> String? {
        guard record.source == "EvidenceImports-v1", !record.relativePath.hasSuffix(".import.json") else { return nil }
        do {
            let relative = record.relativePath + ".import.json"
            let input = try EvidenceFileIO.openRelative(relative, root: root)
            defer { try? input.close() }
            let before = try EvidenceFileIO.snapshot(input)
            guard before.bytes > 0, before.bytes <= 16 * 1024 else { return nil }
            let data = try input.read(upToCount: 16 * 1024 + 1) ?? Data()
            guard data.count == before.bytes, try EvidenceFileIO.snapshot(input).token == before.token,
                  try EvidenceFileIO.snapshotRelative(relative, root: root).token == before.token else { return nil }
            let receipt = try strictJSONObject(data)
            guard receipt["schema"] as? String == "EvidenceImport-v1",
                  receipt["relativePath"] as? String == record.relativePath,
                  nonnegativeInteger(receipt["bytes"]) == Int(record.bytes),
                  let original = receipt["originalName"] as? String,
                  let hash = receipt["sha256"] as? String, hash.count == 64,
                  hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            return safeDisplayName(original)
        } catch { return nil } // Display metadata never changes path or evidence classification.
    }

    static func inspect(relativePath: String, root: URL, limits: Limits, allowParsing: Bool = true) throws -> Record {
        let input = try EvidenceFileIO.openRelative(relativePath, root: root)
        defer { try? input.close() }
        let initial = try EvidenceFileIO.snapshot(input)
        let source = relativePath.split(separator: "/").first.map(String.init) ?? "unknown"
        let name = URL(fileURLWithPath: relativePath).lastPathComponent
        var record = Record(source: source, category: "externalOriginal", relativePath: relativePath,
            name: name, bytes: initial.bytes, modifiedEpoch: initial.modifiedEpoch,
            parseStatus: "originalOnly", incomplete: false, notes: ["Only retained original bytes; communication content not parsed."],
            snapshotToken: initial.token)
        let lower = name.lowercased()
        if source == "SpeedStreams-v2", let id = speedSession(relativePath: relativePath) {
            record.category = "speedStream"; record.wizardSessionID = id
            record.relatedOriginalPath = "SessionDiagnostics-v1/speed-" + id.uuidString + ".json"
        }
        if source == "NineBotTraceGATT" && lower.hasSuffix(".jsonl") {
            record.category = "legacyGATT"
            record.notes = ["Legacy B58 kind/payload(base64) original; modern GATT semantics do not apply."]
        }
        if lower.hasSuffix(".partial") || lower.hasSuffix(".tmp") || lower.hasSuffix(".partial.jsonl") {
            record.incomplete = true; record.notes.append("Unfinished file suffix.")
        }
        if initial.bytes > limits.maxFileBytes {
            record.parseStatus = "limited"; record.incomplete = true
            record.notes.append("Exceeds per-file export/import limit.")
            return record
        }
        if !allowParsing {
            record.parseStatus = "limited"; record.incomplete = true
            record.notes = ["Inventory parsing budget reached; original retained with unknown event count."]
            return record
        }
        do {
            if lower.hasSuffix(".jsonl") || lower.hasSuffix(".jsonl.tmp") {
                record.category = source == "NineBotTraceGATT" ? "legacyGATT" :
                    source == "GATTObservations" || lower.hasPrefix("ninebot-gatt-") ? "gatt" :
                    source == "SpeedStreams-v2" && record.wizardSessionID != nil ? "speedStream" : "jsonl"
                try inspectLines(input, record: &record, limits: limits)
            } else if lower.hasSuffix(".json") || lower.hasSuffix(".nbtsdk") {
                let budget = jsonBudget(relativePath: relativePath, limits: limits)
                guard initial.bytes <= Int64(budget) else {
                    record.parseStatus = "limited"; record.incomplete = true
                    record.notes = ["JSON parsing byte limit reached; original retained without parsing."]
                    return record
                }
                let data = try input.read(upToCount: budget + 1) ?? Data()
                guard data.count == initial.bytes else { throw Failure.sourceChanged }
                try inspectJSON(strictJSONObject(data, speedBudget: isSpeedEvidencePath(relativePath)), record: &record)
            }
            guard try EvidenceFileIO.snapshot(input).token == initial.token,
                  try EvidenceFileIO.snapshotRelative(relativePath, root: root).token == initial.token else {
                throw Failure.sourceChanged
            }
        } catch is CancellationError { throw CancellationError() }
        catch Failure.sourceChanged {
            record.parseStatus = "changed"; record.incomplete = true; record.eventCount = nil
            record.countBasis = nil; record.notes = ["Changed during inventory; refresh before export."]
        } catch {
            record.parseStatus = "invalid"; record.incomplete = true; record.eventCount = nil
            record.countBasis = nil; record.notes = ["Malformed or unsupported structure; original remains unchanged."]
        }
        return record
    }

    private static func inspectJSON(_ object: [String: Any], record: inout Record) throws {
        let schema = object["schema"] as? String
        if record.category == "speedStream", record.name == "Manifest.json" {
            let data = try JSONSerialization.data(withJSONObject: object)
            let manifest = try JSONDecoder().decode(SpeedStreamManifest.self, from: data)
            guard manifest.valid, manifest.sessionID == record.wizardSessionID else { throw Failure.invalidJSON }
            record.parseStatus = "parsedMetadata"; record.incomplete = !manifest.complete
            record.eventCount = manifest.metrics.durable; record.countBasis = "manifestDeclaredDurableRecords"
            record.notes = ["Stream hashes and actual record counts are verified again when exporting this session."]
            return
        }
        if record.source == "SessionDiagnostics-v1", schema == "SpeedBenchmark-v1" {
            let data = try JSONSerialization.data(withJSONObject: object)
            let speed = try JSONDecoder().decode(SpeedBenchmarkEvidence.self, from: data)
            guard speed.validClosed, record.name == "speed-" + speed.id.uuidString + ".json" else { throw Failure.invalidJSON }
            record.category = "speedBenchmark"; record.wizardSessionID = speed.id
            record.speedStreamManifest = speed.streams
            record.startEpoch = speed.createdEpoch; record.endEpoch = speed.endEpoch
            record.eventCount = speed.reads.count + speed.locations.count + speed.motion.count
            record.omittedEvents = speed.omittedReads + speed.omittedMotion + speed.omittedLocations + speed.omittedMarkers + (speed.omittedUnmatched ?? 0)
            record.incomplete = speed.incomplete; record.parseStatus = "parsedMetadata"
            record.notes = ["Standalone authorized read-only vehicle speed/power and phone sensor timestamps. No vehicle internal clock or NineBotPlay rendering timing."]
            return
        }
        if record.source == "SessionDiagnostics-v1", schema == "RideTelemetry-v1" {
            let data = try JSONSerialization.data(withJSONObject: object)
            let ride = try JSONDecoder().decode(B82RideEvidence.self, from: data)
            guard ride.validClosed, record.name == "ride-" + ride.id.uuidString + ".json" else { throw Failure.invalidJSON }
            record.category = "rideTelemetry"; record.wizardSessionID = ride.id
            record.startEpoch = ride.createdEpoch; record.endEpoch = ride.endEpoch
            record.eventCount = ride.locations.count + ride.motion.count
            record.omittedEvents = ride.omittedLocations + ride.omittedMotion
            record.incomplete = ride.locationErrorCount > 0 || ride.motionErrorCount > 0 || ride.locations.isEmpty || ride.motion.isEmpty || record.omittedEvents != 0 || ride.stopReason == "background" || ride.stopReason == "viewLeft"
            record.parseStatus = "parsedMetadata"
            record.notes = ["Phone GNSS and motion only; not authenticated vehicle speed. No coordinates."]
            return
        }
        if record.source == "SessionDiagnostics-v1", let schema,
           ["GuidedBatch-v1", "NetworkCheck-v1", "PKLGAnalysis-v1"].contains(schema) {
            guard let created = finiteNumber(object["createdEpoch"]), created >= 0 else { throw Failure.invalidJSON }
            record.startEpoch = created
            record.category = schema == "GuidedBatch-v1" ? "batchChecklist" : schema == "NetworkCheck-v1" ? "networkCheck" : "pklgAnalysis"
            if schema == "PKLGAnalysis-v1", let path = object["originalRelativePath"] as? String {
                let parts = path.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count == 3, parts[0] == "EvidenceImports-v1", UUID(uuidString: String(parts[1])) != nil, parts[2] == "original.pklg" { record.relatedOriginalPath = path }
            }
            record.parseStatus = "parsedMetadata"
            record.notes = ["Local diagnostic result or manual checklist; not a physical-key or packet-coverage confirmation."]
            return
        }
        let known = ["ReturnKeyLab-v2", "RadioSurvey-v1", "ProjectionSurvey-v1"]
        if let schema, known.contains(schema) {
            let sampleKey = schema == "RadioSurvey-v1" ? "samples" : "events"
            guard let samples = object[sampleKey] as? [[String: Any]],
                  let status = object["status"] as? String,
                  let created = finiteNumber(object["createdEpoch"]), created >= 0,
                  let total = nonnegativeInteger(object[schema == "RadioSurvey-v1" ? "totalTargetCallbacks" : "totalEvents"]),
                  let dropped = nonnegativeInteger(object[schema == "RadioSurvey-v1" ? "droppedSamples" : "droppedEvents"]),
                  total == samples.count + dropped else { throw Failure.invalidJSON }
            let states = schema == "ReturnKeyLab-v2" ? ["recording", "closed", "recoveredInterrupted"] :
                schema == "RadioSurvey-v1" ? ["recording", "closed"] : ["recording", "finished", "interrupted"]
            guard states.contains(status) else { throw Failure.invalidJSON }
            record.category = schema == "ReturnKeyLab-v2" ? "returnLab" : schema == "RadioSurvey-v1" ? "radioSurvey" : "projectionSurvey"
            record.startEpoch = created
            record.endEpoch = finiteNumber(object["endedEpoch"])
            record.eventCount = samples.count; record.omittedEvents = dropped
            record.countBasis = "retainedRecords"
            record.parseStatus = "parsedMetadata"; record.notes = ["Counts retained records only; schema metadata is not a physical-key or device-identity verification."]
            record.incomplete = record.incomplete || !["closed", "finished"].contains(status) || dropped > 0
            for field in ["droppedCoverage", "droppedMarkers", "clockDiscontinuities", "truncatedPayloadBytes",
                          "truncatedTextCharacters", "omittedFieldNames", "omittedServiceDataEntries", "omittedServiceDataBytes", "omittedUUIDs", "unsupportedFieldCount", "malformedFieldCount"] {
                if let value = object[field] {
                    guard let count = nonnegativeInteger(value) else { throw Failure.invalidJSON }
                    if count > 0 { record.incomplete = true; record.notes.append("\(field)=\(count)") }
                }
            }
            if schema == "RadioSurvey-v1" {
                if let retained = object["retainedSamples"], nonnegativeInteger(retained) != samples.count { throw Failure.invalidJSON }
                record.notes.append("OS-dropped advertisements and RF coverage are unknown.")
            }
            return
        }
        if let timeline = object["timeline"] as? [[String: Any]],
            (record.source == "WizardDiagnostics" || (object["tool"] as? String)?.contains("OneButtonWizard") == true) {
            record.category = "wizard"; record.parseStatus = "parsedMetadata"
            if let id = object["id"] as? String { record.wizardSessionID = UUID(uuidString: id) }
            record.eventCount = timeline.count; record.countBasis = "retainedTimelineRecords"
            record.startEpoch = finiteNumber(object["startedWall"])
            record.omittedEvents = nonnegativeInteger(object["omittedEvents"])
            record.incomplete = record.incomplete || (record.omittedEvents ?? 0) > 0 || object["clockValid"] as? Bool == false
            if let step = nonnegativeInteger(object["step"]), step != 5 { record.incomplete = true }
            record.notes = ["Timeline entries counted; independent input/media/BLE arrays remain in the original report."]
            if object["returnKeyContext"] != nil || (object["operationEvidence"] as? [String: Any])?["returnKeyContext"] != nil ||
               (object["captureBuild"] as? String)?.contains("B68") == true {
                record.notes.append("B68 legacy fields retained unchanged; return-key semantics not validated.")
            }
            return
        }
        if record.name == "capture-local.json", let marks = object["marks"] as? [[String: Any]] {
            record.category = "localCapture"; record.parseStatus = "parsedMetadata"
            record.eventCount = marks.count; record.countBasis = "retainedMarks"
            record.startEpoch = finiteNumber(object["startedUnix"])
            record.incomplete = record.incomplete || object["ended"] as? Bool != true || object["clockValid"] as? Bool == false
            record.notes = ["Manual capture marks; marks do not confirm physical input or protocol capture."]
        } else if record.name == "local-session.json" || record.source == "NineBotTrace" {
            record.category = "trace"; record.parseStatus = "parsedMetadata"
            record.notes = ["Legacy session metadata read; event semantics and capture completeness not inferred."]
        } else if record.name.hasSuffix(".sha256.json") || record.name == "integrity-manifest.json" || object["schema"] as? String == "EvidenceImport-v1" {
            record.category = "integrity"; record.parseStatus = "parsedMetadata"
            record.notes = ["Integrity metadata only; this inventory does not verify its referenced bytes."]
        } else {
            record.parseStatus = "originalOnly"
            record.notes = ["Valid JSON with an unsupported schema; only original retained. No event count inferred."]
        }
    }

    private static func inspectLines(_ input: FileHandle, record: inout Record, limits: Limits) throws {
        var pending = Data(); var consumed: Int64 = 0; var lines = 0; var physicalLines = 0; var events = 0
        var invalid = 0; var limited = false; var sawStart = false; var sawEnd = false
        var endComplete = false; var expectedLines: Int?; var notifications: Int?
        func consume(_ line: Data) {
            physicalLines += 1
            guard !line.allSatisfy({ [9, 10, 13, 32].contains($0) }) else { return }
            lines += 1
            do {
                let obj = try strictJSONObject(line)
                if record.category == "gatt" {
                    let kind = obj["type"] as? String
                    if kind == "notification" { events += 1 }
                    if kind == "session_start" {
                        if sawStart { invalid += 1 }; sawStart = true
                        record.startEpoch = finiteNumber(obj["epochSeconds"])
                    }
                    if kind == "session_end" {
                        if sawEnd { invalid += 1 }; sawEnd = true
                        endComplete = obj["complete"] as? Bool == true && nonnegativeInteger(obj["writeErrors"]) == 0
                        expectedLines = nonnegativeInteger(obj["expectedLines"])
                        notifications = nonnegativeInteger(obj["totalNotifications"])
                        if let elapsed = finiteNumber(obj["elapsedSeconds"]), elapsed >= 0, let start = record.startEpoch {
                            record.endEpoch = start + elapsed
                        }
                    } else if sawEnd { invalid += 1 }
                } else { events += 1 }
            } catch { invalid += 1 }
        }
        while true {
            try Task.checkCancellation()
            let chunk = try input.read(upToCount: min(64 * 1024, Int(max(1, limits.maxJSONLBytes - consumed + 1)))) ?? Data()
            if chunk.isEmpty { break }
            consumed += Int64(chunk.count)
            if consumed > limits.maxJSONLBytes { limited = true; break }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                let length = pending.distance(from: pending.startIndex, to: newline)
                if length > limits.maxLineBytes || physicalLines >= limits.maxJSONLLines { limited = true; break }
                consume(Data(pending[..<newline])); pending.removeSubrange(...newline)
            }
            if limited || pending.count > limits.maxLineBytes { limited = true; break }
        }
        if !limited && !pending.isEmpty {
            if physicalLines >= limits.maxJSONLLines { limited = true } else { consume(pending) }
        }
        record.parseStatus = limited ? "limited" : invalid > 0 ? "invalid" : "parsedMetadata"
        record.eventCount = invalid == 0 ? events : nil
        record.countBasis = invalid == 0 ? (limited ? "parsedPrefixRecords" : "retainedRecords") : nil
        record.incomplete = record.incomplete || limited || invalid > 0
        record.notes = ["Bounded JSONL inventory; cryptographic sidecars and experiment windows require the offline analyzer."]
        if invalid > 0 { record.notes.append("Malformed or inconsistent records: \(invalid).") }
        if limited { record.notes.append("Parsing limit reached; count covers only parsed prefix, original is unchanged.") }
        if record.category == "gatt" {
            record.incomplete = record.incomplete || !sawStart || !sawEnd || !endComplete || expectedLines != lines || notifications != events
        } else if record.category == "legacyGATT" {
            if invalid == 0 { record.countBasis = limited ? "parsedPrefixLegacyJSONLRecords" : "retainedLegacyJSONLRecords" }
            record.notes = ["Legacy B58 kind/payload(base64) JSONL; only JSON record syntax counted. Original bytes retained unchanged.",
                "Modern GATT type/hex/base64, window and sidecar semantics do not apply. Protocol completeness, device identity and physical-key mapping remain unverified."]
            if record.relativePath.lowercased().hasSuffix(".partial.jsonl") { record.notes.append("Legacy partial file: final rename was not completed.") }
            if invalid > 0 { record.notes.append("Malformed legacy JSON records: \(invalid).") }
            if limited { record.notes.append("Parsing limit reached; count covers only the parsed prefix.") }
        }
    }

    static func finiteNumber(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func nonnegativeInteger(_ value: Any?) -> Int? {
        guard let n = finiteNumber(value), n >= 0, n <= 9_007_199_254_740_991, n.rounded(.towardZero) == n else { return nil }
        return Int(n)
    }

    // JSONSerialization alone accepts duplicate keys. Reject those, excessive
    // nesting, and non-finite/overflow numeric values before using metadata.
    static func strictJSONObject(_ data: Data, speedBudget: Bool = false) throws -> [String: Any] {
        let bytes = [UInt8](data)
        struct Frame { var object: Bool; var expectingKey: Bool; var keys = Set<String>() }
        var stack: [Frame] = []; var i = 0
        while i < bytes.count {
            switch bytes[i] {
            case 34:
                let begin = i; i += 1
                while i < bytes.count {
                    if bytes[i] == 92 { i += 2; continue }
                    if bytes[i] == 34 { break }; i += 1
                }
                guard i < bytes.count else { throw Failure.invalidJSON }
                if !stack.isEmpty && stack[stack.count - 1].object && stack[stack.count - 1].expectingKey {
                    guard let key = try JSONSerialization.jsonObject(with: Data(bytes[begin...i]), options: [.fragmentsAllowed]) as? String,
                          stack[stack.count - 1].keys.insert(key).inserted else { throw Failure.invalidJSON }
                    stack[stack.count - 1].expectingKey = false
                }
            case 123, 91:
                guard stack.count < 64 else { throw Failure.invalidJSON }
                stack.append(Frame(object: bytes[i] == 123, expectingKey: bytes[i] == 123))
            case 125, 93:
                guard !stack.isEmpty else { throw Failure.invalidJSON }; stack.removeLast()
            case 44:
                if !stack.isEmpty && stack[stack.count - 1].object { stack[stack.count - 1].expectingKey = true }
            default: break
            }
            i += 1
        }
        guard stack.isEmpty, let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.invalidJSON }
        var visited = 0
        func validate(_ value: Any) throws {
            visited += 1; guard visited <= (speedBudget && result["schema"] as? String == "SpeedBenchmark-v1" ? speedJSONNodes : 200_000) else { throw Failure.invalidJSON }
            if let number = value as? NSNumber, !number.doubleValue.isFinite { throw Failure.invalidJSON }
            if let dictionary = value as? [String: Any] { for item in dictionary.values { try validate(item) } }
            else if let array = value as? [Any] { for item in array { try validate(item) } }
        }
        try validate(result)
        return result
    }
}


// Guided batch is a user-directed checklist, not a hardware verdict or automatic
// device/session association. Snapshot identity distinguishes new/changed local
// files from unchanged history, even when the wall clock moves backwards.
enum StudioBatchStep: String, Codable, CaseIterable, Identifiable, Sendable {
    case full, buttons, returnLab, radio, gatt, projection, legacyCapture, network, logs, pklg
    var id: String { rawValue }
}
enum StudioBatchGoal: String, Codable, CaseIterable, Identifiable, Sendable {
    case keys, projection, complete
    var id: String { rawValue }
    var steps: [StudioBatchStep] {
        switch self {
        case .keys: return [.buttons, .returnLab, .radio, .gatt, .logs, .pklg]
        case .projection: return [.projection, .legacyCapture, .radio, .gatt, .network, .logs, .pklg]
        case .complete: return [.full, .returnLab, .radio, .gatt, .legacyCapture, .network, .logs, .pklg]
        }
    }
}
enum StudioBatchOutcome: String, Codable, Sendable { case operated, noResult, skipped }
struct StudioBatchPlan: Codable, Sendable {
    let id: UUID
    let goal: StudioBatchGoal
    let startedEpoch: Double
    private(set) var baseline: [String: String]
    private(set) var outcomes: [StudioBatchStep: StudioBatchOutcome] = [:]
    private(set) var reportID = UUID()
    private(set) var updatedEpoch: Double
    init(goal: StudioBatchGoal, records: [EvidenceCatalog.Record], now: Double = Date().timeIntervalSince1970) {
        id = UUID(); self.goal = goal; startedEpoch = now; updatedEpoch = now
        baseline = Dictionary(records.map { ($0.id, $0.snapshotToken ?? "unreadable") }, uniquingKeysWith: { first, _ in first })
    }
    var current: StudioBatchStep? { goal.steps.first { outcomes[$0] == nil } }
    var handled: Int { goal.steps.filter { outcomes[$0] != nil }.count }
    var skipped: Int { outcomes.values.filter { $0 == .skipped }.count }
    var valid: Bool {
        startedEpoch.isFinite && updatedEpoch.isFinite && startedEpoch >= 0 && updatedEpoch >= 0 &&
        baseline.count <= EvidenceCatalog.Limits().maxRecords && Set(outcomes.keys).isSubset(of: Set(goal.steps)) &&
        baseline.allSatisfy { $0.key.utf8.count <= 4096 && $0.value.utf8.count <= 4096 }
    }
    func includes(_ record: EvidenceCatalog.Record) -> Bool {
        guard let token = record.snapshotToken else { return baseline[record.id] == nil }
        return baseline[record.id] != token
    }
    func candidates(in records: [EvidenceCatalog.Record]) -> [EvidenceCatalog.Record] {
        let changed = records.filter(includes)
        let originals = Set(changed.filter { $0.category == "pklgAnalysis" }.compactMap(\.relatedOriginalPath))
        return records.filter { includes($0) || originals.contains($0.relativePath) || ($0.relativePath.hasSuffix(".import.json") && originals.contains(String($0.relativePath.dropLast(".import.json".count)))) }
    }
    // This is a local inventory association, not a physical input verdict or a checksum.
    func stepCandidates(for step: StudioBatchStep, in records: [EvidenceCatalog.Record]) -> [EvidenceCatalog.Record] {
        guard goal.steps.contains(step) else { return [] }
        return records.filter { record in
            guard includes(record), record.bytes > 0, record.snapshotToken != nil,
                  !["changed", "unreadable", "invalid", "limited"].contains(record.parseStatus) else { return false }
            switch step {
            case .full, .buttons: return record.category == "wizard"
            case .returnLab: return record.category == "returnLab"
            case .radio: return record.category == "radioSurvey"
            case .gatt: return record.category == "gatt"
            case .projection: return record.category == "projectionSurvey"
            case .legacyCapture: return record.category == "localCapture"
            case .network: return record.category == "networkCheck"
            case .logs: return record.source == "EvidenceImports-v1" && record.relativePath.split(separator: "/").count == 3 && record.name.hasPrefix("original.") && !record.name.hasSuffix(".import.json")
            case .pklg: return record.category == "pklgAnalysis"
            }
        }
    }
    mutating func set(_ outcome: StudioBatchOutcome?, for step: StudioBatchStep, now: Double = Date().timeIntervalSince1970) {
        guard goal.steps.contains(step), outcomes[step] != outcome, now.isFinite, now >= 0 else { return }
        outcomes[step] = outcome; reportID = UUID(); updatedEpoch = now
    }
    var summary: StudioBatchChecklist {
        .init(createdEpoch: updatedEpoch, batchID: id, goal: goal.rawValue, startedEpoch: startedEpoch,
              steps: goal.steps.map { .init(task: $0.rawValue, userOutcome: outcomes[$0]?.rawValue ?? "pending") })
    }
}
struct StudioBatchChecklist: Encodable, Sendable {
    struct Step: Codable, Sendable { let task: String; let userOutcome: String }
    let schema = "GuidedBatch-v1"
    let createdEpoch: Double
    let batchID: UUID
    let goal: String
    let startedEpoch: Double
    let steps: [Step]
    let physicalKeyConfirmed = false
    let associationPolicy = "manual_checklist_local_snapshot_candidates_not_device_or_session_proof"
}

// Explicit local deletion, separate from the export selection. Never delete a
// directory recursively: a confirmed group contains only inventoried originals.
extension EvidenceCatalog {
    struct DeletionGroup: Identifiable, Equatable, Sendable {
        let id: String
        let records: [Record]
        let protectedReason: String?
        var representative: Record {
            records.first { $0.category == "speedBenchmark" || $0.category == "wizard" || $0.category == "localCapture" }
                ?? records.first { !EvidenceCatalog.isAuxiliary($0) } ?? records[0]
        }
        var bytes: Int64 { records.reduce(0) { $0 + max(0, $1.bytes) } }
    }
    struct DeletionResult: Sendable {
        var deletedFiles = 0
        var deletedBytes: Int64 = 0
        var deletedGroups = 0
        var failures: [String] = []
    }
    static var managementLimits: Limits {
        var limits = Limits(); limits.maxRecords = 100_000; limits.maxDirectoryEntries = 1_000_000
        return limits
    }
    // Only generated ZIP names are added for management. The export catalogue
    // still excludes PreparedExports-v1, so archives cannot recursively export themselves.
    static func isPreparedCopyPath(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "PreparedExports-v1" else { return false }
        let name = String(parts[1])
        if name == "NineBotTrace-Evidence.zip" || name == "NineBotTrace-Evidence.zip.rebuild-needed" { return true }
        if name.hasPrefix("NineBotTrace-"), name.hasSuffix(".zip"),
           let id = UUID(uuidString: String(name.dropFirst("NineBotTrace-".count).dropLast(4))) { return name == "NineBotTrace-" + id.uuidString + ".zip" }
        return false
    }
    static func managementInventory(applicationSupport: URL) throws -> Inventory {
        var inventory = try scan(applicationSupport: applicationSupport, limits: managementLimits)
        guard FileManager.default.fileExists(atPath: applicationSupport.path) else { return inventory }
        let root = try EvidenceFileIO.canonicalDirectory(applicationSupport)
        let directory = root.appendingPathComponent("PreparedExports-v1", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return inventory }
        do {
            try EvidenceFileIO.validateDirectory(directory)
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            for name in files {
                try Task.checkCancellation()
                let path = "PreparedExports-v1/" + name
                guard isPreparedCopyPath(path) else { continue }
                if inventory.records.count >= managementLimits.maxRecords { inventory.omittedRecords += 1; break }
                do {
                    let snap = try EvidenceFileIO.managementSnapshot(path, root: root)
                    inventory.records.append(Record(source: "PreparedExports-v1", category: "preparedCopy", relativePath: path, name: name,
                        bytes: snap.bytes, modifiedEpoch: snap.modifiedEpoch, parseStatus: "originalOnly", incomplete: false,
                        notes: ["Generated ZIP copy; not an independent capture."], snapshotToken: snap.token))
                } catch { inventory.unreadableFiles += 1; inventory.records.append(Record(source: "PreparedExports-v1", category: "preparedCopy", relativePath: path, name: name, bytes: -1, parseStatus: "unreadable", incomplete: true, notes: ["Generated ZIP copy could not be read."])) }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { inventory.unreadableFiles += 1; inventory.warnings.append("Prepared ZIP directory unavailable; copies retained.") }
        return inventory
    }
    private static func deletionGroupID(_ record: Record) -> String {
        let path = record.relativePath, parts = path.split(separator: "/").map(String.init)
        if path == "PreparedExports-v1/NineBotTrace-Evidence.zip.rebuild-needed" { return "PreparedExports-v1/NineBotTrace-Evidence.zip" }
        if let id = speedSession(relativePath: path) { return "speed:" + id.uuidString }
        if parts.count >= 3, parts[0] == "SpeedStreams-v2", let id = UUID(uuidString: parts[1]) { return "speed:" + id.uuidString }
        if parts.first == "WizardDiagnostics" {
            if parts.count == 2, let id = UUID(uuidString: String(parts[1].dropLast(5))), parts[1].hasSuffix(".json") { return "wizard:" + id.uuidString }
            if path == "WizardDiagnostics/current.json", let id = record.wizardSessionID { return "wizard:" + id.uuidString }
            if parts.count >= 4, parts[1] == "Originals", let id = UUID(uuidString: parts[2]) { return "wizard:" + id.uuidString }
        }
        if path.hasPrefix("SessionDiagnostics-v1/ride-"), path.hasSuffix(".json"),
           let id = UUID(uuidString: String(path.dropFirst("SessionDiagnostics-v1/ride-".count).dropLast(5))) { return "wizard:" + id.uuidString }
        if parts.count >= 3, ["NineBotTrace-LocalCaptures", "EvidenceImports-v1"].contains(parts[0]), UUID(uuidString: parts[1]) != nil {
            return parts[0] + "/" + parts[1]
        }
        if path.hasSuffix(".sha256.json") { return String(path.dropLast(".sha256.json".count)) }
        if path.hasSuffix(".import.json") { return String(path.dropLast(".import.json".count)) }
        return path
    }
    static func deletionGroups(_ inventory: Inventory, root: URL, pendingSpeedIDs: Set<UUID> = [], protectedCopy: String? = nil) -> [DeletionGroup] {
        let current = inventory.records.first { $0.relativePath == "WizardDiagnostics/current.json" }
        let fm = FileManager.default
        let recovery = root.appendingPathComponent("SpeedRecovery-v1", isDirectory: true)
        let legacyRecovery = fm.fileExists(atPath: recovery.appendingPathComponent("current.json").path)
        // A corrupt or inaccessible index remains fail-closed.
        let legacyID = legacyRecovery ? (try? SpeedRecoveryJournal.legacy(root: root))?.id : nil
        let unknownLegacy = legacyRecovery && legacyID == nil
        let groups = Dictionary(grouping: inventory.records, by: deletionGroupID)
        return groups.map { key, records in
            let sorted = records.sorted { $0.relativePath < $1.relativePath }
            var reason: String?
            if inventory.omittedRecords > 0 { reason = "盘点未完整，请先刷新或在电脑备份处理。" }
            else if sorted.contains(where: { $0.snapshotToken == nil || $0.bytes < 0 || ["changed", "unreadable"].contains($0.parseStatus) }) { reason = "存在不可核验文件，请刷新后重试。" }
            else if sorted.contains(where: { $0.relativePath == protectedCopy }) { reason = "当前测速页正在使用的 ZIP；新建一轮或重启 App 后可删除。" }
            else if sorted.contains(where: { $0.relativePath == "WizardDiagnostics/current.json" || $0.relativePath.hasPrefix("WizardDiagnostics/Recovery/") }) || (key.hasPrefix("wizard:") && current != nil && current?.wizardSessionID == nil) { reason = "当前轮次或恢复索引受保护；先结束并新建一轮。" }
            else if key.hasPrefix("speed:"), let id = UUID(uuidString: String(key.dropFirst(6))),
                    pendingSpeedIDs.contains(id) || unknownLegacy || legacyID == id || fm.fileExists(atPath: recovery.appendingPathComponent(id.uuidString + ".json").path) { reason = "待恢复或待导出的测速原件，先完成恢复。" }
            else if sorted.contains(where: { record in
                let name = record.relativePath.lowercased()
                return (name.hasSuffix(".tmp") || name.hasSuffix(".partial") || name.hasSuffix(".partial.jsonl")) && (record.modifiedEpoch ?? .infinity) > Date().timeIntervalSince1970 - 86400
            }) { reason = "可能仍在写入的临时文件，24 小时内受保护。" }
            else if sorted.contains(where: { $0.category == "localCapture" && $0.incomplete }) { reason = "未完成或异常的旧版采集，请先结束该轮。" }
            return DeletionGroup(id: key, records: sorted, protectedReason: reason)
        }.sorted { ($0.records.map { $0.modifiedEpoch ?? 0 }.max() ?? 0, $0.id) > ($1.records.map { $0.modifiedEpoch ?? 0 }.max() ?? 0, $1.id) }
    }
    static func deleteConfirmed(_ confirmed: [DeletionGroup], applicationSupport: URL, pendingSpeedIDs: Set<UUID> = [], protectedCopy: String? = nil) throws -> DeletionResult {
        guard !confirmed.isEmpty, Set(confirmed.map(\.id)).count == confirmed.count, confirmed.allSatisfy({ $0.protectedReason == nil }) else { throw Failure.invalidSelection }
        let root = try EvidenceFileIO.canonicalDirectory(applicationSupport)
        let inventory = try managementInventory(applicationSupport: root)
        let current = Dictionary(uniqueKeysWithValues: deletionGroups(inventory, root: root, pendingSpeedIDs: pendingSpeedIDs, protectedCopy: protectedCopy).map { ($0.id, $0) })
        var result = DeletionResult()
        // All selected groups must still match the exact confirmed membership and
        // identity before the first unlink. A new companion is never silently removed.
        for group in confirmed {
            guard let fresh = current[group.id], fresh.protectedReason == nil,
                  fresh.records.map(\.relativePath) == group.records.map(\.relativePath),
                  fresh.records.map(\.snapshotToken) == group.records.map(\.snapshotToken) else { throw Failure.sourceChanged }
            for record in group.records {
                guard let token = record.snapshotToken, try EvidenceFileIO.managementSnapshot(record.relativePath, root: root).token == token else { throw Failure.sourceChanged }
            }
        }
        // If the fixed prepared archive was selected, delete it before any
        // originals. Failure here leaves the remaining selection intact.
        let fixedCopyID = "PreparedExports-v1/NineBotTrace-Evidence.zip"
        let orderedGroups = confirmed.filter { $0.id == fixedCopyID } + confirmed.filter { $0.id != fixedCopyID }
        for group in orderedGroups {
            var directories = Set<String>()
            do {
                // Remove reports/manifests first: an interrupted deletion must not
                // leave a valid-looking report claiming missing raw stream bytes.
                let ordered = group.records.sorted { a, b in
                    func priority(_ r: Record) -> Int { isAuxiliary(r) || r.category == "speedBenchmark" || r.category == "wizard" || r.category == "localCapture" || r.name == "Manifest.json" ? 0 : 1 }
                    return (priority(a), a.relativePath) < (priority(b), b.relativePath)
                }
                for record in ordered {
                    try EvidenceFileIO.unlinkConfirmed(record.relativePath, root: root, expected: record.snapshotToken!)
                    result.deletedFiles += 1; result.deletedBytes += max(0, record.bytes)
                    let parts = try EvidenceFileIO.components(record.relativePath, allowPreparedCopy: true)
                    if parts.count > 2 { for count in 2..<parts.count { directories.insert(parts.prefix(count).joined(separator: "/")) } }
                }
                result.deletedGroups += 1
            } catch {
                result.failures.append(group.representative.name + "：" + error.localizedDescription)
                if group.id == fixedCopyID { break } // no original deletion before clearing the selected fixed ZIP
            }
            for directory in directories.sorted(by: { $0.count > $1.count }) { try? EvidenceFileIO.removeEmptyRelativeDirectory(directory, root: root) }
        }
        return result
    }
}
