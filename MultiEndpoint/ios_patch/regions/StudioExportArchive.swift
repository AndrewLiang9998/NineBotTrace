// A durable, explicitly cleared local export. Do not delete it when a share
// sheet disappears: file providers may still need the URL, and users may retry.
private enum StudioExportArchive {
    static func destination(root: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let checkedRoot = try EvidenceFileIO.canonicalDirectory(root)
        var dir = checkedRoot.appendingPathComponent("PreparedExports-v1", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        try EvidenceFileIO.validateDirectory(dir)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        return dir.appendingPathComponent("NineBotTrace-Evidence.zip")
    }
    static func prepare(records: [EvidenceCatalog.Record], root: URL) throws -> URL {
        let destination = try destination(root: root)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw TraceStoredZIP.Failure.exists }
        let bundle = try EvidenceCatalog.export(records: records, applicationSupport: root)
        defer { try? FileManager.default.removeItem(at: bundle.directory) }
        var entries = bundle.manifest.entries.map { entry in
            TraceStoredZIP.Entry(relativePath: entry.relativePath,
                                 source: bundle.directory.appendingPathComponent(entry.relativePath),
                                 bytes: entry.bytes, sha256: entry.sha256)
        }
        let size = try bundle.manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size > 0 else { throw TraceStoredZIP.Failure.invalidEntry }
        entries.append(.init(relativePath: "evidence-manifest.json", source: bundle.manifestURL, bytes: Int64(size), sha256: nil))
        let required = try TraceStoredZIP.predictedSize(entries) + 64 * 1024 * 1024
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: destination.deletingLastPathComponent().path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.uint64Value < required {
            throw EvidenceCatalog.Failure.insufficientSpace
        }
        try TraceStoredZIP.write(entries, to: destination, requireManifest: true)
        // From here on, even cancellation must leave the committed file available.
        return destination
    }
}
