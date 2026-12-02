import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

extension EvidenceCatalog {
    struct Manifest: Codable, Sendable {
        struct Entry: Codable, Sendable {
            var relativePath: String
            var originalRelativePath: String
            var source: String
            var category: String
            var bytes: Int64
            var sha256: String
            var modifiedEpoch: Double?
            var startEpoch: Double?
            var endEpoch: Double?
            var parseStatus: String
            var incomplete: Bool
            var eventCount: Int?
            var omittedEvents: Int?
            var countBasis: String?
            var notes: [String]
        }
        var schema = "EvidenceBundle-v1"
        var createdEpoch: Double
        var entries: [Entry]
        var inventoryKnownRecords: Int
        var omittedRecords: Int
        var omittedRecordsIsLowerBound: Bool
        var warnings: [String]
        var physicalKeyConfirmed = false
        var associationPolicy = "independent_sources_no_automatic_device_or_session_association"
        var integrityScope = "local_snapshot_sha256"
        // Optional to decode historical bundles without attributing them retroactively.
        var generator: TraceProjectIdentity? = nil
    }

    struct BundleResult: Sendable {
        var directory: URL
        var manifestURL: URL
        var files: [URL]
        var manifest: Manifest
        // UI packages this directory with NSFileCoordinator(.forUploading).
        // Share the resulting copied ZIP, not a flat array of these files.
    }

    struct ImportReceipt: Codable, Sendable {
        var schema = "EvidenceImport-v1"
        var importedEpoch: Double
        var originalName: String
        var originalNameWasTruncated: Bool
        var relativePath: String
        var bytes: Int64
        var sha256: String
        var parsePolicy = "retain_original_no_nested_extraction"
    }

    static func retainExternal(from source: URL, applicationSupport: URL,
                               limits: Limits = .init()) throws -> Record {
        guard limits.valid else { throw Failure.invalidLimits }
        try Task.checkCancellation()
        let suffix = source.lastPathComponent.lowercased().hasSuffix(".tar.gz") ? "tar.gz" : source.pathExtension.lowercased()
        guard ["pklg", "tar.gz", "tar", "gz", "zip", "json", "jsonl", "nbtsdk", "pcap", "pcapng", "logarchive", "txt", "csv", "log"].contains(suffix) else { throw Failure.invalidSource }
        let input = try EvidenceFileIO.openExternal(source)
        defer { try? input.close() }
        let snapshot = try EvidenceFileIO.snapshot(input)
        guard snapshot.bytes > 0 else { throw Failure.invalidSource }
        guard snapshot.bytes <= limits.maxFileBytes else { throw Failure.tooLarge }
        try FileManager.default.createDirectory(at: applicationSupport, withIntermediateDirectories: true)
        let root = try EvidenceFileIO.canonicalDirectory(applicationSupport)
        let imports = root.appendingPathComponent("EvidenceImports-v1", isDirectory: true)
        if FileManager.default.fileExists(atPath: imports.path) { try EvidenceFileIO.validateDirectory(imports) }
        else { try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: false) }
        try EvidenceFileIO.checkSpace(at: imports, bytes: snapshot.bytes + 16_384, reserve: limits.reserveBytes)
        let identifier = UUID().uuidString
        let working = imports.appendingPathComponent(".import-\(identifier)", isDirectory: true)
        let final = imports.appendingPathComponent(identifier, isDirectory: true)
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: working) } }
        let filename = "original.\(suffix)"
        let destination = working.appendingPathComponent(filename)
        let hash = try EvidenceFileIO.copy(input, expected: snapshot, to: destination, maxBytes: limits.maxFileBytes)
        let currentInput = try EvidenceFileIO.openExternal(source)
        defer { try? currentInput.close() }
        guard try EvidenceFileIO.snapshot(currentInput).token == snapshot.token else { throw Failure.sourceChanged }
        let relative = "EvidenceImports-v1/\(identifier)/\(filename)"
        let originalName = String(source.lastPathComponent.prefix(255))
        let receipt = ImportReceipt(importedEpoch: Date().timeIntervalSince1970,
            originalName: originalName, originalNameWasTruncated: originalName != source.lastPathComponent,
            relativePath: relative, bytes: snapshot.bytes, sha256: hash)
        try writeJSON(receipt, to: working.appendingPathComponent(filename + ".import.json"))
        let retained = try EvidenceFileIO.openExternal(destination)
        defer { try? retained.close() }
        let retainedSnapshot = try EvidenceFileIO.snapshot(retained)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: working, to: final)
        committed = true
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: final.path)
        #endif
        var backupURL = final; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? backupURL.setResourceValues(values)
        // After the atomic commit, cancellation cannot turn a successful retained
        // original into a reported failure. The next read-only inventory parses
        // recognized formats; this receipt describes the committed bytes only.
        return Record(source: "EvidenceImports-v1", category: "externalOriginal", relativePath: relative,
            name: safeDisplayName(originalName) ?? filename, bytes: retainedSnapshot.bytes, modifiedEpoch: retainedSnapshot.modifiedEpoch,
            parseStatus: "originalOnly", incomplete: false,
            notes: ["Original bytes retained; refresh the inventory for supported format metadata."],
            snapshotToken: retainedSnapshot.token)
    }

    static func export(records: [Record], applicationSupport: URL,
                       temporaryRoot: URL = FileManager.default.temporaryDirectory,
                       limits: Limits = .init(), progress: ((Int, Int) -> Void)? = nil) throws -> BundleResult {
        guard limits.valid else { throw Failure.invalidLimits }
        try Task.checkCancellation()
        guard !records.isEmpty, records.count <= limits.maxRecords,
              Set(records.map(\.relativePath)).count == records.count else { throw Failure.invalidSelection }
        let root = try EvidenceFileIO.canonicalDirectory(applicationSupport)
        let inventory = try scan(applicationSupport: root, limits: limits)
        var selected = Dictionary(uniqueKeysWithValues: records.map { ($0.relativePath, $0) })
        var warnings = inventory.warnings
        var expandedSpeedSessions = Set<UUID>()
        for record in records {
            guard record.parseStatus != "unreadable", record.parseStatus != "changed",
                  record.bytes >= 0, record.snapshotToken != nil,
                  try EvidenceFileIO.snapshotRelative(record.relativePath, root: root).token == record.snapshotToken else { throw Failure.sourceChanged }
            // Any member selects the whole speed session. A final summary is
            // bound to its sealed raw manifest; orphan originals remain
            // exportable with an explicit missing-summary warning.
            if let id = speedSession(relativePath: record.relativePath), expandedSpeedSessions.insert(id).inserted {
                let summaryPath = "SessionDiagnostics-v1/speed-" + id.uuidString + ".json"
                let retainedExpectation = selected[summaryPath]?.speedStreamManifest
                let hasSummary = FileManager.default.fileExists(atPath: root.appendingPathComponent(summaryPath).path)
                let fresh = hasSummary ? try inspect(relativePath: summaryPath, root: root, limits: limits) : nil
                if let fresh {
                    guard isExportable(fresh) else { throw Failure.invalidSelection }
                    if let prior = selected[summaryPath], prior.snapshotToken != fresh.snapshotToken { throw Failure.sourceChanged }
                    selected[summaryPath] = fresh
                }
                let expected = fresh?.speedStreamManifest ?? retainedExpectation
                if expected != nil || SpeedStreamArchive.exists(sessionID: id, root: root) {
                    // exportRecords verifies the complete raw set and binds every
                    // copied original to its independently checked SHA-256.
                    for var companion in try SpeedStreamArchive.exportRecords(sessionID: id, root: root, expectedManifest: expected) {
                        if let earlier = selected[companion.relativePath], earlier.snapshotToken != companion.snapshotToken {
                            throw Failure.sourceChanged
                        }
                        if !hasSummary { companion.incomplete = true; companion.notes.append("Final speed summary is missing; retained stream originals only.") }
                        selected[companion.relativePath] = companion
                    }
                    if !hasSummary { warnings.append("Missing final speed summary for \(id.uuidString); original stream group exported as incomplete.") }
                }
            }
            for suffix in [record.category == "gatt" && record.relativePath.hasSuffix(".jsonl") ? ".sha256.json" : nil,
                           record.source == "EvidenceImports-v1" && !record.relativePath.hasSuffix(".import.json") ? ".import.json" : nil].compactMap({ $0 }) {
                let relative = record.relativePath + suffix
                if let companion = inventory.records.first(where: { $0.relativePath == relative }),
                   companion.parseStatus != "unreadable", companion.parseStatus != "changed",
                   companion.bytes >= 0, companion.snapshotToken != nil {
                    selected[relative] = companion
                } else {
                    // A capped inventory must not turn an existing sidecar into a false absence;
                    // if a companion sidecar is unreadable or damaged, warn instead of blocking the primary file.
                    let url = root.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: url.path) {
                        if let fresh = try? inspect(relativePath: relative, root: root, limits: limits),
                           fresh.parseStatus != "unreadable", fresh.parseStatus != "changed",
                           fresh.bytes >= 0, fresh.snapshotToken != nil {
                            selected[relative] = fresh
                        } else {
                            warnings.append("Related metadata unreadable and omitted: \(relative)")
                        }
                    } else { warnings.append("Related metadata not present: \(relative)") }
                }
            }
        }
        guard selected.count <= limits.maxRecords else { throw Failure.tooLarge }
        let portablePaths = selected.keys.map { $0.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
        guard Set(portablePaths).count == selected.count else { throw Failure.invalidSelection }
        var total: Int64 = 0
        for record in selected.values {
            guard record.bytes >= 0, record.bytes <= limits.maxFileBytes else { throw Failure.tooLarge }
            let sum = total.addingReportingOverflow(record.bytes)
            guard !sum.overflow, sum.partialValue <= limits.maxExportBytes else { throw Failure.tooLarge }
            total = sum.partialValue
        }
        let tmp = try EvidenceFileIO.canonicalDirectory(temporaryRoot)
        let indexBudget = Int64(selected.count) * 16_384 + 64 * 1024
        try EvidenceFileIO.checkSpace(at: tmp, bytes: total + indexBudget, reserve: limits.reserveBytes)
        let directory = tmp.appendingPathComponent("NineBotTrace-Evidence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: directory) } }
        var entries: [Manifest.Entry] = []; var files: [URL] = []
        progress?(0, selected.count)
        for (index, record) in selected.values.sorted(by: { $0.relativePath < $1.relativePath }).enumerated() {
            try Task.checkCancellation()
            let input = try EvidenceFileIO.openRelative(record.relativePath, root: root)
            defer { try? input.close() }
            let snapshot = try EvidenceFileIO.snapshot(input)
            guard record.snapshotToken == snapshot.token, record.bytes == snapshot.bytes else { throw Failure.sourceChanged }
            let relative = "evidence/" + record.relativePath
            let destination = directory.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let hash = try EvidenceFileIO.copy(input, expected: snapshot, to: destination, maxBytes: limits.maxFileBytes)
            guard record.expectedSHA256 == nil || record.expectedSHA256 == hash else { throw Failure.sourceChanged }
            guard try EvidenceFileIO.snapshotRelative(record.relativePath, root: root).token == snapshot.token else { throw Failure.sourceChanged }
            files.append(destination)
            entries.append(Manifest.Entry(relativePath: relative, originalRelativePath: record.relativePath,
                source: record.source, category: record.category, bytes: snapshot.bytes, sha256: hash,
                modifiedEpoch: record.modifiedEpoch, startEpoch: record.startEpoch, endEpoch: record.endEpoch,
                parseStatus: record.parseStatus, incomplete: record.incomplete,
                eventCount: record.eventCount, omittedEvents: record.omittedEvents,
                countBasis: record.countBasis, notes: record.notes))
            progress?(index + 1, selected.count)
        }
        let knownOmitted = inventory.records.filter { selected[$0.relativePath] == nil }.count
        warnings.append("Exported sources are independent. Nearby timestamps do not identify a shared device or session.")
        warnings.append("Unsupported archives are preserved as originals; no nested extraction or RF-coverage claim.")
        if warnings.count > 256 {
            let dropped = warnings.count - 255
            warnings = Array(warnings.prefix(255)) + ["\(dropped) additional export warnings omitted."]
        }
        let manifest = Manifest(createdEpoch: Date().timeIntervalSince1970, entries: entries,
            inventoryKnownRecords: inventory.records.count,
            omittedRecords: knownOmitted + inventory.omittedRecords,
            omittedRecordsIsLowerBound: inventory.omittedRecords > 0 || inventory.unreadableFiles > 0,
            warnings: warnings, generator: TraceProjectIdentity.current)
        let manifestURL = directory.appendingPathComponent("evidence-manifest.json")
        try writeJSON(manifest, to: manifestURL, maxBytes: 8 * 1024 * 1024)
        files.append(manifestURL)
        try Task.checkCancellation()
        finished = true
        return BundleResult(directory: directory, manifestURL: manifestURL, files: files, manifest: manifest)
    }

    // This directory is part of the evidence inventory, but the internal
    // checklist baseline is not. No raw log or endpoint is uploaded here.
    static func storeDiagnostic<T: Encodable>(_ value: T, id: UUID, kind: String, applicationSupport: URL) throws {
        guard ["batch", "network", "pklg", "ride", "speed"].contains(kind) else { throw Failure.invalidSource }
        try Task.checkCancellation()
        let directory = try localPrivateDirectory(applicationSupport, name: "SessionDiagnostics-v1")
        let url = directory.appendingPathComponent(kind + "-" + id.uuidString + ".json")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard data.count <= (kind == "speed" ? speedJSONBytes : Limits().maxJSONBytes) else { throw Failure.tooLarge }
        if FileManager.default.fileExists(atPath: url.path) {
            let file = try EvidenceFileIO.openExternal(url); defer { try? file.close() }
            let snapshot = try EvidenceFileIO.snapshot(file)
            guard snapshot.bytes == data.count, try file.read(upToCount: data.count + 1) == data else { throw Failure.sourceChanged }
            try protectLocalEvidence(url)
            return // retry of the exact already committed result
        }
        try EvidenceFileIO.checkSpace(at: directory, bytes: Int64(data.count), reserve: Limits().reserveBytes)
        try Task.checkCancellation()
        #if os(iOS)
        try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to:url,options:.atomic)
        #endif
        try protectLocalEvidence(url)
    }
    // Set and read back the protection class before writing a sensitive raw
    // stream or ZIP. Only an iOS device has the data-protection key hierarchy.
    static func protectLocalEvidence(_ url:URL) throws {
        #if os(iOS) && !targetEnvironment(simulator)
        let expected = FileProtectionType.completeUntilFirstUserAuthentication
        let fm = FileManager.default
        try fm.setAttributes([.protectionKey:expected],ofItemAtPath:url.path)
        let actual = try fm.attributesOfItem(atPath:url.path)[.protectionKey]
        guard (actual as? FileProtectionType) == expected || (actual as? String) == expected.rawValue else {
            throw Failure.ioFailure
        }
        #endif
    }
    static func localPrivateDirectory(_ applicationSupport: URL, name: String) throws -> URL {
        guard ["SessionDiagnostics-v1", "BatchWorkflow-v1", "SpeedRecovery-v1", "SpeedStreams-v2", "SpeedRecoveryQuarantine-v1"].contains(name) else { throw Failure.unsafePath }
        let fm = FileManager.default
        try fm.createDirectory(at: applicationSupport, withIntermediateDirectories: true)
        let root = try EvidenceFileIO.canonicalDirectory(applicationSupport)
        var directory = root.appendingPathComponent(name, isDirectory: true)
        if !fm.fileExists(atPath: directory.path) { try fm.createDirectory(at: directory, withIntermediateDirectories: false) }
        try EvidenceFileIO.validateDirectory(directory)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        #endif
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }
    static func loadBatchPlan(applicationSupport: URL) throws -> StudioBatchPlan? {
        let file = try localPrivateDirectory(applicationSupport, name: "BatchWorkflow-v1").appendingPathComponent("current.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let handle = try EvidenceFileIO.openExternal(file); defer { try? handle.close() }
        let snapshot = try EvidenceFileIO.snapshot(handle)
        guard snapshot.bytes > 0, snapshot.bytes <= Int64(Limits().maxJSONBytes),
              let data = try handle.read(upToCount: Int(snapshot.bytes) + 1), data.count == snapshot.bytes else { throw Failure.invalidJSON }
        let plan = try JSONDecoder().decode(StudioBatchPlan.self, from: data)
        guard plan.valid else { throw Failure.invalidJSON }
        return plan
    }
    static func saveBatchPlan(_ plan: StudioBatchPlan, applicationSupport: URL) throws {
        guard plan.valid else { throw Failure.invalidJSON }
        let file = try localPrivateDirectory(applicationSupport, name: "BatchWorkflow-v1").appendingPathComponent("current.json")
        try writeJSON(plan, to: file)
    }

    private static func writeJSON<T: Encodable>(_ value: T, to url: URL, maxBytes: Int = 8 * 1024 * 1024) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        try data.write(to: url, options: [.atomic])
    }
}

// File descriptor traversal prevents symlink substitution in any relative path
// component. stat is checked on the opened source before/after streaming, and the
// pathname is opened again so renames/replacements do not masquerade as snapshots.
enum EvidenceFileIO {
    struct Snapshot {
        let bytes: Int64
        let modifiedEpoch: Double
        let token: String
    }

    static func validateDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw EvidenceCatalog.Failure.unsafePath }
    }

    static func canonicalDirectory(_ url: URL) throws -> URL {
        guard url.isFileURL else { throw EvidenceCatalog.Failure.unsafePath }
        try validateDirectory(url)
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        try validateDirectory(root)
        return root
    }

    static func components(_ relative: String, allowPreparedCopy: Bool = false) throws -> [String] {
        guard !relative.isEmpty, relative.utf8.count <= 4096, !relative.hasPrefix("/"),
              !relative.contains("\\"), !relative.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw EvidenceCatalog.Failure.unsafePath }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 32, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              (EvidenceCatalog.sourceDirectories.contains(parts[0]) || (allowPreparedCopy && EvidenceCatalog.isPreparedCopyPath(relative))) else { throw EvidenceCatalog.Failure.unsafePath }
        return parts
    }

    static func openRelative(_ relative: String, root: URL) throws -> FileHandle {
        let parts = try components(relative)
        var parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
        defer { _ = close(parent) }
        for part in parts.dropLast() {
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
            _ = close(parent); parent = next
        }
        let descriptor = openat(parent, parts.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { _ = try snapshot(handle); return handle } catch { try? handle.close(); throw error }
    }

    // Descriptor-relative deletion: no symlink traversal and no recursive removal.
    private static func withRelativeParent<T>(_ relative: String, root: URL, allowPreparedCopy: Bool = false, _ body: (Int32, String) throws -> T) throws -> T {
        let parts = try components(relative, allowPreparedCopy: allowPreparedCopy)
        guard parts.count >= 2 else { throw EvidenceCatalog.Failure.unsafePath }
        var parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
        defer { _ = close(parent) }
        for part in parts.dropLast() {
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
            _ = close(parent); parent = next
        }
        return try body(parent, parts.last!)
    }
    static func managementSnapshot(_ relative: String, root: URL) throws -> Snapshot {
        try withRelativeParent(relative, root: root, allowPreparedCopy: true) { parent, name in
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            return try snapshot(handle)
        }
    }
    static func unlinkConfirmed(_ relative: String, root: URL, expected: String) throws {
        try withRelativeParent(relative, root: root, allowPreparedCopy: true) { parent, name in
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw EvidenceCatalog.Failure.sourceChanged }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            guard try snapshot(handle).token == expected else { throw EvidenceCatalog.Failure.sourceChanged }
            var opened = stat(), named = stat()
            guard fstat(fd, &opened) == 0, fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  named.st_dev == opened.st_dev, named.st_ino == opened.st_ino,
                  named.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw EvidenceCatalog.Failure.sourceChanged }
            guard unlinkat(parent, name, 0) == 0 else { throw EvidenceCatalog.Failure.ioFailure }
        }
    }
    static func removeEmptyRelativeDirectory(_ relative: String, root: URL) throws {
        try withRelativeParent(relative, root: root) { parent, name in
            var named = stat()
            guard fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  named.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw EvidenceCatalog.Failure.unsafePath }
            // AT_REMOVEDIR only succeeds when empty; unlisted files are never removed.
            guard unlinkat(parent, name, AT_REMOVEDIR) == 0 else { throw EvidenceCatalog.Failure.ioFailure }
        }
    }

    static func openExternal(_ url: URL) throws -> FileHandle {
        guard url.isFileURL else { throw EvidenceCatalog.Failure.invalidSource }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { _ = try snapshot(handle); return handle } catch { try? handle.close(); throw error }
    }

    static func snapshot(_ handle: FileHandle) throws -> Snapshot {
        var value = stat()
        guard fstat(handle.fileDescriptor, &value) == 0,
              value.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), value.st_size >= 0 else { throw EvidenceCatalog.Failure.unsafePath }
        #if canImport(Darwin)
        let modified = value.st_mtimespec; let changed = value.st_ctimespec
        #else
        let modified = value.st_mtim; let changed = value.st_ctim
        #endif
        let token = "\(value.st_dev):\(value.st_ino):\(value.st_size):\(modified.tv_sec):\(modified.tv_nsec):\(changed.tv_sec):\(changed.tv_nsec)"
        return Snapshot(bytes: Int64(value.st_size), modifiedEpoch: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9, token: token)
    }

    static func snapshotRelative(_ relative: String, root: URL) throws -> Snapshot {
        let handle = try openRelative(relative, root: root); defer { try? handle.close() }; return try snapshot(handle)
    }

    static func checkSpace(at directory: URL, bytes: Int64, reserve: Int64) throws {
        guard bytes >= 0, reserve >= 0 else { throw EvidenceCatalog.Failure.invalidLimits }
        let sum = bytes.addingReportingOverflow(reserve)
        guard !sum.overflow else { throw EvidenceCatalog.Failure.tooLarge }
        let info = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let free = info[.systemFreeSize] as? NSNumber, free.int64Value >= sum.partialValue else { throw EvidenceCatalog.Failure.insufficientSpace }
    }

    static func copy(_ input: FileHandle, expected: Snapshot, to destination: URL, maxBytes: Int64) throws -> String {
        let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw EvidenceCatalog.Failure.ioFailure }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }
        var digest = SHA256(); var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let data = try input.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            total += Int64(data.count)
            guard total <= maxBytes, total <= expected.bytes else { throw EvidenceCatalog.Failure.sourceChanged }
            try output.write(contentsOf: data); digest.update(data: data)
        }
        try output.synchronize()
        guard total == expected.bytes, try snapshot(input).token == expected.token else { throw EvidenceCatalog.Failure.sourceChanged }
        let result = digest.finalize().map { String(format: "%02x", $0) }.joined()
        // Re-read the destination to check written bytes rather than merely the input buffer.
        let check = try openExternal(destination); defer { try? check.close() }
        var verify = SHA256(); var verified: Int64 = 0
        while true {
            try Task.checkCancellation()
            let data = try check.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            verified += Int64(data.count); guard verified <= expected.bytes else { throw EvidenceCatalog.Failure.ioFailure }
            verify.update(data: data)
        }
        guard verified == expected.bytes, verify.finalize().map({ String(format: "%02x", $0) }).joined() == result else { throw EvidenceCatalog.Failure.ioFailure }
        return result
    }
}


// A rolling crash-recovery copy is not a final diagnostic, and is deliberately
// outside the evidence inventory. Final reports are immutable. Only remove a
// checkpoint after its final original has been persisted AND the ZIP verified.
enum SpeedRecoveryJournal {
    private static let folder = "SpeedRecovery-v1"
    private static func directory(root: URL) throws -> URL { try EvidenceCatalog.localPrivateDirectory(root,name:folder) }
    private static func file(id: UUID, root: URL) throws -> URL { try directory(root:root).appendingPathComponent(id.uuidString+".json") }
    static func legacyFile(root: URL) throws -> URL { try directory(root:root).appendingPathComponent("current.json") }
    static func ids(root: URL) throws -> [UUID] {
        let d = root.appendingPathComponent(folder)
        guard FileManager.default.fileExists(atPath:d.path) else { return [] }
        try EvidenceFileIO.validateDirectory(d)
        let items = try FileManager.default.contentsOfDirectory(atPath:d.path)
        guard items.count <= 4096 else { throw EvidenceCatalog.Failure.tooLarge }
        return items.compactMap { name in
            guard name.hasSuffix(".json"), let id=UUID(uuidString:String(name.dropLast(5))), name == id.uuidString+".json" else { return nil }
            return id
        }.sorted { $0.uuidString < $1.uuidString }
    }
    static func hasPending(root: URL) -> Bool {
        FileManager.default.fileExists(atPath:root.appendingPathComponent(folder+"/current.json").path) || ((try? ids(root:root).isEmpty == false) ?? true)
    }
    static func read(_ url: URL) throws -> SpeedBenchmarkEvidence {
        let input = try EvidenceFileIO.openExternal(url); defer { try? input.close() }
        let snap = try EvidenceFileIO.snapshot(input)
        guard snap.bytes > 0, snap.bytes <= EvidenceCatalog.speedJSONBytes,
              let bytes = try input.read(upToCount:Int(snap.bytes)+1), bytes.count == snap.bytes else { throw EvidenceCatalog.Failure.invalidJSON }
        guard try EvidenceFileIO.snapshot(input).token == snap.token else { throw EvidenceCatalog.Failure.sourceChanged }
        do { _ = try EvidenceCatalog.strictJSONObject(bytes, speedBudget:true) }
        catch { throw EvidenceCatalog.Failure.invalidJSON }
        let value = try JSONDecoder().decode(SpeedBenchmarkEvidence.self,from:bytes)
        guard value.validClosed else { throw EvidenceCatalog.Failure.invalidJSON }; return value
    }
    static func save(_ snapshot: SpeedBenchmarkEvidence, root: URL) throws {
        guard snapshot.recoverySnapshot == true, snapshot.validClosed else { throw EvidenceCatalog.Failure.invalidJSON }
        let url = try file(id:snapshot.id,root:root)
        if FileManager.default.fileExists(atPath:url.path) {
            let prior=try read(url)
            guard prior.id==snapshot.id, (prior.endUptime ?? 0) <= (snapshot.endUptime ?? 0) else { throw EvidenceCatalog.Failure.sourceChanged }
        }
        let encoder=JSONEncoder(); encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        let bytes=try encoder.encode(snapshot)
        guard bytes.count<=EvidenceCatalog.speedJSONBytes else { throw EvidenceCatalog.Failure.tooLarge }
        try EvidenceFileIO.checkSpace(at:url.deletingLastPathComponent(),bytes:Int64(bytes.count),reserve:EvidenceCatalog.Limits().reserveBytes)
        try bytes.write(to:url,options:.atomic)
    }
    static func legacy(root: URL) throws -> SpeedBenchmarkEvidence? {
        let url=try legacyFile(root:root)
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let report=try read(url); guard report.recoverySnapshot==true else { throw EvidenceCatalog.Failure.invalidJSON }; return report
    }
    static func quarantineCorrupt(root: URL, id: UUID? = nil) throws {
        let source = try id.map { try file(id:$0,root:root) } ?? legacyFile(root:root)
        let q=try EvidenceCatalog.localPrivateDirectory(root,name:"SpeedRecoveryQuarantine-v1")
        if FileManager.default.fileExists(atPath:source.path) { try FileManager.default.moveItem(at:source,to:q.appendingPathComponent("checkpoint-"+UUID().uuidString+".json")) }
    }
    static func checkpoint(id: UUID, root: URL) throws -> SpeedBenchmarkEvidence? {
        let url=try file(id:id,root:root)
        if FileManager.default.fileExists(atPath:url.path) {
            let value=try read(url);guard value.id==id,value.recoverySnapshot==true else { throw EvidenceCatalog.Failure.invalidJSON };return value
        }
        return try legacy(root:root).flatMap { $0.id==id ? $0 : nil }
    }
    static func recover(id: UUID, root: URL) throws -> SpeedBenchmarkEvidence? {
        let final=root.appendingPathComponent("SessionDiagnostics-v1/speed-"+id.uuidString+".json")
        if FileManager.default.fileExists(atPath:final.path) {
            if try !SpeedStreamArchive.validFinal(id,root:root) {
                let result = SpeedStreamArchive.recoverInactive(root:root,candidates:[id])
                guard result.recovered == 1, try SpeedStreamArchive.validFinal(id,root:root) else { throw EvidenceCatalog.Failure.sourceChanged }
            }
            return try read(final)
        }
        return try checkpoint(id:id,root:root)
    }
    // Compatibility with old tools; new callers always select a session ID.
    static func recover(root: URL) throws -> SpeedBenchmarkEvidence? {
        if let first=try ids(root:root).first { return try recover(id:first,root:root) }
        if let old=try legacy(root:root) { return try recover(id:old.id,root:root) };return nil
    }
    static func removeCommitted(id: UUID, root: URL) throws {
        let url=try file(id:id,root:root), final=root.appendingPathComponent("SessionDiagnostics-v1/speed-"+id.uuidString+".json")
        if FileManager.default.fileExists(atPath:url.path) {
            let pending=try read(url), committed=try read(final)
            guard pending.id==id,committed.id==id else { throw EvidenceCatalog.Failure.sourceChanged }
            try FileManager.default.removeItem(at:url)
        }
        // Never let a corrupt/unrelated legacy checkpoint block a healthy session.
        if let legacy=try? legacy(root:root),legacy.id==id {
            let committed=try read(final);guard committed.id==id else { throw EvidenceCatalog.Failure.sourceChanged }
            try FileManager.default.removeItem(at:legacyFile(root:root))
        }
    }
}
