// Foundation-only ZIP STORE encoder. Uses bounded memory and does not ask
// NSFileCoordinator to create an opaque temporary archive.
struct TraceStoredZIP {
    struct Entry {
        let relativePath: String
        let source: URL
        let bytes: Int64
        let sha256: String?
    }
    enum Failure: LocalizedError {
        case invalidEntry, archiveTooLarge, sourceChanged, invalidArchive, exists, manifestMismatch, hashUnavailable
        var errorDescription: String? {
            switch self {
            case .invalidEntry: return "导出文件路径或大小无效。"
            case .archiveTooLarge: return "单个证据包超过 ZIP 大小上限，请分批导出。"
            case .sourceChanged: return "导出副本在打包时发生变化，请重新生成。"
            case .invalidArchive: return "ZIP 写入或结构校验失败，请重试。"
            case .exists: return "已有导出副本，请先保存或清除它。"
            case .manifestMismatch: return "证据清单与原件的 SHA-256 或长度不一致。"
            case .hashUnavailable: return "当前环境无法执行 SHA-256 证据校验。"
            }
        }
    }
    private struct Central {
        let name: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
    }
    private static let maxZip = UInt64(UInt32.max) - 1
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xEDB88320 : value >> 1 }
        return value
    }
    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
    private static func validName(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return !value.isEmpty && !value.contains("\\") && !value.contains(":") &&
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." } && value.utf8.count <= Int(UInt16.max)
    }
    static func predictedSize(_ entries: [Entry]) throws -> UInt64 {
        guard !entries.isEmpty, entries.count < Int(UInt16.max) else { throw Failure.invalidEntry }
        var size: UInt64 = 22
        var names = Set<String>()
        for entry in entries {
            guard validName(entry.relativePath), entry.bytes >= 0,
                  names.insert(entry.relativePath.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.invalidEntry }
            guard UInt64(entry.bytes) <= maxZip else { throw Failure.archiveTooLarge }
            size += UInt64(entry.bytes) + 76 + 2 * UInt64(entry.relativePath.utf8.count)
            guard size <= maxZip else { throw Failure.archiveTooLarge }
        }
        return size
    }
    // A cheap structural readiness check, not a replacement for SHA/CRC audit.
    static func isReady(_ url: URL) -> Bool {
        do {
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true, let n = v.fileSize, n >= 22 else { return false }
            let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
            guard try h.read(upToCount: 4) == Data([0x50,0x4b,0x03,0x04]) else { return false }
            try h.seek(toOffset: UInt64(n - 22))
            guard let tail = try h.read(upToCount: 22), tail.count == 22,
                  tail.prefix(4) == Data([0x50,0x4b,0x05,0x06]) else { return false }
            func u16(_ i: Int) -> UInt64 { UInt64(tail[i]) | UInt64(tail[i+1]) << 8 }
            func u32(_ i: Int) -> UInt64 { u16(i) | u16(i+2) << 16 }
            return u16(4) == 0 && u16(6) == 0 && u16(8) == u16(10) && u16(10) > 0 &&
                u16(20) == 0 && u32(12) > 0 && u32(16) + u32(12) + 22 == UInt64(n)
        } catch { return false }
    }
    // Check our bounded, STORE-only ZIP format end to end. Run off the UI actor.
    struct VerifiedEntry: Equatable {
        let bytes: UInt64
        let sha256: String
    }
    private struct EvidenceIndex: Decodable {
        struct Item: Decodable {
            let relativePath: String
            let originalRelativePath: String
            let bytes: UInt64
            let sha256: String
        }
        let schema: String
        let entries: [Item]
    }
    static func verifyManifest(_ data: Data, originals: [String: VerifiedEntry]) throws {
        guard data.count <= 8 * 1024 * 1024,
              let manifest = try? JSONDecoder().decode(EvidenceIndex.self, from: data),
              manifest.schema == "EvidenceBundle-v1", !manifest.entries.isEmpty,
              manifest.entries.count == originals.count else { throw Failure.manifestMismatch }
        var names = Set<String>()
        for entry in manifest.entries {
            let name = entry.relativePath
            guard validName(entry.originalRelativePath), name == "evidence/" + entry.originalRelativePath,
                  names.insert(name).inserted, let actual = originals[name],
                  entry.sha256.utf8.count == 64,
                  entry.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  actual == VerifiedEntry(bytes: entry.bytes, sha256: entry.sha256) else { throw Failure.manifestMismatch }
        }
    }
    static func verifyContents(_ url: URL, requireManifest: Bool = false) throws {
        #if !canImport(CryptoKit)
        if requireManifest { throw Failure.hashUnavailable }
        #endif
        guard isReady(url) else { throw Failure.invalidArchive }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let count = values.fileSize, count >= 22 else { throw Failure.invalidArchive }
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        func read(_ at: UInt64, _ length: Int) throws -> Data {
            guard length >= 0, at <= UInt64(count), UInt64(length) <= UInt64(count) - at else { throw Failure.invalidArchive }
            try file.seek(toOffset: at)
            guard let data = try file.read(upToCount: length), data.count == length else { throw Failure.invalidArchive }
            return data
        }
        func u16(_ d: Data, _ i: Int) -> UInt64 { UInt64(d[i]) | UInt64(d[i+1]) << 8 }
        func u32(_ d: Data, _ i: Int) -> UInt64 { u16(d, i) | u16(d, i+2) << 16 }
        let tail = try read(UInt64(count - 22), 22)
        let limit = UInt64(count - 22), start = u32(tail, 16), centralLength = u32(tail, 12)
        guard start + centralLength == limit, u16(tail, 10) > 0 else { throw Failure.invalidArchive }
        var cursor = start, nextLocal: UInt64 = 0, names = Set<String>()
        var verifiedOriginals: [String: VerifiedEntry] = [:]
        var manifestData: Data?
        for _ in 0..<Int(u16(tail, 10)) {
            try Task.checkCancellation()
            guard cursor <= limit, limit - cursor >= 46 else { throw Failure.invalidArchive }
            let c = try read(cursor, 46)
            guard u32(c, 0) == 0x02014b50, u16(c, 8) == 0x0800, u16(c, 10) == 0,
                  u16(c, 30) == 0, u16(c, 32) == 0, u16(c, 34) == 0,
                  u32(c, 20) == u32(c, 24) else { throw Failure.invalidArchive }
            let nameLength = Int(u16(c, 28)), size = u32(c, 24), offset = u32(c, 42)
            guard nameLength > 0, UInt64(nameLength) <= limit - cursor - 46, offset == nextLocal,
                  offset <= start, start - offset >= 30 else { throw Failure.invalidArchive }
            let name = try read(cursor + 46, nameLength)
            guard let path = String(data: name, encoding: .utf8), validName(path),
                  names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.invalidArchive }
            let local = try read(offset, 30)
            guard u32(local, 0) == 0x04034b50, u16(local, 6) == 0x0800, u16(local, 8) == 0,
                  u32(local, 14) == u32(c, 16), u32(local, 18) == size, u32(local, 22) == size,
                  u16(local, 26) == UInt64(nameLength), u16(local, 28) == 0 else { throw Failure.invalidArchive }
            let dataOffset = offset + 30 + UInt64(nameLength)
            guard dataOffset <= start, size <= start - dataOffset,
                  try read(offset + 30, nameLength) == name else { throw Failure.invalidArchive }
            var pos = dataOffset, remaining = size, crc = UInt32.max
            let isManifest = path == "evidence-manifest.json"
            if requireManifest && isManifest {
                guard size > 0, size <= 8 * 1024 * 1024 else { throw Failure.manifestMismatch }
                manifestData = Data()
            }
            #if canImport(CryptoKit)
            var hash = SHA256()
            #endif
            while remaining > 0 {
                try Task.checkCancellation()
                let n = Int(min(remaining, 1024 * 1024)), bytes = try read(pos, n)
                crc = bytes.withUnsafeBytes { raw in
                    var value = crc
                    for byte in raw { value = (value >> 8) ^ crcTable[Int((value ^ UInt32(byte)) & 0xff)] }
                    return value
                }
                if requireManifest {
                    if isManifest { manifestData?.append(bytes) }
                    #if canImport(CryptoKit)
                    if !isManifest { hash.update(data: bytes) }
                    #endif
                }
                pos += UInt64(n); remaining -= UInt64(n)
            }
            guard UInt64(crc ^ UInt32.max) == u32(c, 16) else { throw Failure.invalidArchive }
            #if canImport(CryptoKit)
            if requireManifest && !isManifest {
                verifiedOriginals[path] = VerifiedEntry(bytes: size, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
            }
            #endif
            nextLocal = dataOffset + size; cursor += 46 + UInt64(nameLength)
        }
        guard cursor == limit, nextLocal == start else { throw Failure.invalidArchive }
        if requireManifest {
            guard let manifestData else { throw Failure.manifestMismatch }
            try verifyManifest(manifestData, originals: verifiedOriginals)
        }
        let after = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard after.fileSize == values.fileSize, after.contentModificationDate == values.contentModificationDate else { throw Failure.sourceChanged }
    }
    static func write(_ entries: [Entry], to destination: URL, requireManifest: Bool = false, progress: ((Int, Int) -> Void)? = nil) throws {
        let expected = try predictedSize(entries)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw Failure.exists }
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".partial-" + UUID().uuidString)
        guard fm.createFile(atPath: partial.path, contents: nil) else { throw Failure.invalidArchive }
        var committed = false
        defer { if !committed { try? fm.removeItem(at: partial) } }
        let output = try FileHandle(forWritingTo: partial)
        defer { try? output.close() }
        var central = [Central]()
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let values = try entry.source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let actual = values.fileSize, Int64(actual) == entry.bytes else { throw Failure.sourceChanged }
            let name = Data(entry.relativePath.utf8), offset = UInt32(try output.offset())
            let size = UInt32(entry.bytes)
            var local = Data()
            append(UInt32(0x04034b50), to: &local); append(UInt16(20), to: &local)
            append(UInt16(0x0800), to: &local); append(UInt16(0), to: &local)
            append(UInt16(0), to: &local); append(UInt16(33), to: &local)
            append(UInt32(0), to: &local); append(size, to: &local); append(size, to: &local)
            append(UInt16(name.count), to: &local); append(UInt16(0), to: &local); local.append(name)
            try output.write(contentsOf: local)
            let input = try FileHandle(forReadingFrom: entry.source)
            var bytes: Int64 = 0, crc = UInt32.max
            #if canImport(CryptoKit)
            var hash = SHA256()
            #endif
            do {
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    bytes += Int64(chunk.count)
                    guard bytes <= entry.bytes else { throw Failure.sourceChanged }
                    crc = chunk.withUnsafeBytes { raw in
                        var c = crc
                        for byte in raw { c = (c >> 8) ^ crcTable[Int((c ^ UInt32(byte)) & 0xff)] }
                        return c
                    }
                    #if canImport(CryptoKit)
                    hash.update(data: chunk)
                    #endif
                    try output.write(contentsOf: chunk)
                }
            }
            guard bytes == entry.bytes else { throw Failure.sourceChanged }
            #if canImport(CryptoKit)
            if let expectedHash = entry.sha256 {
                guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expectedHash.lowercased() else { throw Failure.sourceChanged }
            }
            #endif
            crc ^= UInt32.max
            let end = try output.offset()
            try output.seek(toOffset: UInt64(offset) + 14)
            var checksum = Data(); append(crc, to: &checksum); try output.write(contentsOf: checksum)
            try output.seek(toOffset: end)
            central.append(Central(name: name, crc: crc, size: size, offset: offset))
            progress?(index + 1, entries.count)
        }
        let centralStart = UInt32(try output.offset())
        for item in central {
            try Task.checkCancellation()
            var data = Data()
            append(UInt32(0x02014b50), to: &data); append(UInt16(20), to: &data); append(UInt16(20), to: &data)
            append(UInt16(0x0800), to: &data); append(UInt16(0), to: &data)
            append(UInt16(0), to: &data); append(UInt16(33), to: &data)
            append(item.crc, to: &data); append(item.size, to: &data); append(item.size, to: &data)
            append(UInt16(item.name.count), to: &data)
            for _ in 0..<4 { append(UInt16(0), to: &data) }
            append(UInt32(0), to: &data); append(item.offset, to: &data); data.append(item.name)
            try output.write(contentsOf: data)
        }
        let centralSize = UInt32(try output.offset()) - centralStart
        var end = Data(); append(UInt32(0x06054b50), to: &end)
        append(UInt16(0), to: &end); append(UInt16(0), to: &end)
        append(UInt16(central.count), to: &end); append(UInt16(central.count), to: &end)
        append(centralSize, to: &end); append(centralStart, to: &end); append(UInt16(0), to: &end)
        try output.write(contentsOf: end)
        guard try output.offset() == expected else { throw Failure.invalidArchive }
        try output.synchronize(); try output.close()
        try verifyContents(partial, requireManifest: requireManifest)
        try Task.checkCancellation()
        // Same-directory move commits only the finished archive. Never overwrite.
        try fm.moveItem(at: partial, to: destination)
        committed = true
    }
}
