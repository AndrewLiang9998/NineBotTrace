import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Only local filesystem operations. Raw bytes never enter Report or UploadTransaction.
final class LocalCaptureStore:Sendable {
    enum Failure:Error {case invalidSource,tooLarge,empty,invalidSession,sourceChanged,insufficientSpace,invalidSDKData,duplicateEvidence}
    let root:URL
    init(root:URL){self.root=root}
    func directory(_ id:UUID)->URL {root.appendingPathComponent(id.uuidString,isDirectory:true)}
    func manifest(_ id:UUID)->URL {directory(id).appendingPathComponent("capture-local.json")}
    private func prepare(_ directory:URL)throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var url=root;var values=URLResourceValues();values.isExcludedFromBackup=true
        try url.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:directory.path)
        #endif
    }
    func save(_ session:CaptureSession)throws {
        guard session.validLocalRecord else { throw Failure.invalidSession }
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        let encoded = try encoder.encode(session)
        guard !encoded.isEmpty, encoded.count < 1_000_000 else { throw Failure.invalidSession }
        try prepare(directory(session.id))
        var options:Data.WritingOptions=[.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try encoded.write(to:manifest(session.id),options:options)
    }
    func load(_ id:UUID)throws->CaptureSession {
        let url=manifest(id)
        let metadata=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard metadata.isRegularFile==true,metadata.isSymbolicLink != true,
              let size=metadata.fileSize,(1..<1_000_000).contains(size) else{throw Failure.invalidSession}
        let input=try FileHandle(forReadingFrom:url);defer{try? input.close()}
        guard let data=try input.read(upToCount:1_000_000),data.count==size else{throw Failure.invalidSession}
        let value=try JSONDecoder().decode(CaptureSession.self,from:data)
        guard value.id==id,value.validLocalRecord else{throw Failure.invalidSession}
        return value
    }
    struct SessionInventory {
        let sessions: [CaptureSession]
        let unreadableCount: Int
    }
    // An unrelated damaged history file cannot prevent saving a fresh unique session.
    // Do not delete, rename or repair any unreadable entry in this read-only inventory.
    func sessionInventory() throws -> SessionInventory {
        guard FileManager.default.fileExists(atPath: root.path) else { return .init(sessions: [], unreadableCount: 0) }
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var valid: [CaptureSession] = []; var unreadable = 0
        for url in dirs {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { unreadable += 1; continue }
                let item = try load(id)
                valid.append(item)
            } catch { unreadable += 1 }
        }
        return .init(sessions: valid.sorted { $0.startedUnix > $1.startedUnix }, unreadableCount: unreadable)
    }
    // Stream-copy exact originals, bounded memory; incomplete temporary copies are discarded.
    // No automatic pruning. Every successful attachment gets a unique immutable name.
    func retain(_ source:URL,for id:UUID,maxBytes:Int64=2*1024*1024*1024)throws->RawCaptureReceipt {
        try Task.checkCancellation()
        let name=source.lastPathComponent.lowercased()
        let suffix:String
        if name.hasSuffix(".tar.gz"){suffix="tar.gz"}
        else if ["pklg","tar","logarchive","zip","json","nbtsdk"].contains(source.pathExtension.lowercased()){suffix=source.pathExtension.lowercased()}
        else{throw Failure.invalidSource}
        let values=try source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true else{throw Failure.invalidSource}
        guard let initialSize=values.fileSize,initialSize>=0 else{throw Failure.invalidSource}
        guard Int64(initialSize)<=maxBytes else{throw Failure.tooLarge}
        let dir=directory(id);try prepare(dir)
        // Capacity is only used locally, to avoid starting a copy that cannot fit.
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: dir.path)
        if let available = attributes?[.systemFreeSize] as? NSNumber, !WizardDiskBudget.canRetain(bytes: Int64(initialSize), available: available.int64Value) { throw Failure.insufficientSpace }
        let filename="original-\(UUID().uuidString).\(suffix)"
        let partial=dir.appendingPathComponent(filename+".partial")
        guard FileManager.default.createFile(atPath:partial.path,contents:nil) else{throw CocoaError(.fileWriteUnknown)}
        // All failure paths, not just cancellation, discard the incomplete copy.
        // A successful atomic move leaves no partial file; the source is untouched.
        defer { try? FileManager.default.removeItem(at:partial) }
        let input=try FileHandle(forReadingFrom:source);defer{try? input.close()}
        let output=try FileHandle(forWritingTo:partial);defer{try? output.close()}
        var digest=SHA256();var total:Int64=0
        while true {
            try Task.checkCancellation()
            guard let bytes=try input.read(upToCount:1024*1024),!bytes.isEmpty else {break}
            try Task.checkCancellation()
            total+=Int64(bytes.count);guard total<=maxBytes else{throw Failure.tooLarge}
            try output.write(contentsOf:bytes);digest.update(data:bytes)
        }
        try Task.checkCancellation()
        guard total>0 else{throw Failure.empty}
        let final=try URL(fileURLWithPath:source.path).resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
        guard total==Int64(initialSize),final.fileSize==values.fileSize,final.contentModificationDate==values.contentModificationDate else{throw Failure.sourceChanged}
        try output.synchronize();try output.close()
        try Task.checkCancellation()
        try FileManager.default.moveItem(at:partial,to:dir.appendingPathComponent(filename))
        return RawCaptureReceipt(filename:filename,bytes:total,sha256:digest.finalize().map{String(format:"%02x",$0)}.joined())
    }
    // Stream-verify a previously retained file before a user-directed local export.
    // SDK input is an unverified user-provided file, not an authenticated vendor
    // response. Parse only the exact retained bytes; reject invalid/duplicate
    // copies without deleting or changing the user's source file.
    func retainSDKEvidence(_ source: URL, for id: UUID, excludingHashes: Set<String> = [], allowedHashes: Set<String>? = nil, now: Double = Date().timeIntervalSince1970) throws -> WizardSDKEvidence {
        guard ["json", "nbtsdk"].contains(source.pathExtension.lowercased()) else { throw Failure.invalidSource }
        let receipt = try retain(source, for: id, maxBytes: 1_048_576)
        let retained = directory(id).appendingPathComponent(receipt.filename)
        var accepted = false
        defer { if !accepted { try? FileManager.default.removeItem(at: retained) } }
        try Task.checkCancellation()
        if excludingHashes.contains(receipt.sha256) { throw Failure.duplicateEvidence }
        if let allowedHashes, !allowedHashes.contains(receipt.sha256) { throw Failure.invalidSession }
        let handle = try FileHandle(forReadingFrom: retained); defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 1_048_577), data.count == Int(receipt.bytes),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == receipt.sha256,
              var parsed = WizardSDKEvidence.parse(data: data, filename: receipt.filename, sha256: receipt.sha256, now: now) else { throw Failure.invalidSDKData }
        parsed.originalReceipt = receipt
        guard parsed.isConsistent(requiringOriginal: true) else { throw Failure.invalidSDKData }
        try Task.checkCancellation()
        accepted = true
        return parsed
    }

    // Stream-verify a previously retained file before a user-directed local export.
    // This checks integrity only; it does not inspect or interpret original log contents.
    func verifiedOriginal(_ receipt: RawCaptureReceipt, for id: UUID) throws -> URL {
        try Task.checkCancellation()
        let name = receipt.filename
        guard WizardLocalFiles.isOriginalName(name), receipt.bytes > 0, receipt.bytes <= 2*1024*1024*1024,
              WizardLocalFiles.isSHA256(receipt.sha256) else { throw Failure.invalidSource }
        let url = directory(id).appendingPathComponent(name)
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
        let initial = try url.resourceValues(forKeys: keys)
        guard initial.isRegularFile == true, initial.isSymbolicLink != true,
              let size = initial.fileSize, Int64(size) == receipt.bytes else { throw Failure.invalidSource }
        let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
        var digest = SHA256(); var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 1024*1024), !chunk.isEmpty else {break}
            try Task.checkCancellation()
            total += Int64(chunk.count); guard total <= receipt.bytes else { throw Failure.sourceChanged }
            digest.update(data: chunk)
        }
        let final = try URL(fileURLWithPath: url.path).resourceValues(forKeys: keys)
        guard total == receipt.bytes, final.isRegularFile == true, final.isSymbolicLink != true,
              final.fileSize == initial.fileSize, final.contentModificationDate == initial.contentModificationDate,
              digest.finalize().map({ String(format: "%02x", $0) }).joined() == receipt.sha256 else { throw Failure.sourceChanged }
        try Task.checkCancellation()
        return url
    }

    // Specialist manual timeline: export only the persisted manifest and its
    // registered, locally verified originals. Never include orphan/partial files.
    func verifiedSessionFiles(_ session: CaptureSession) throws -> [URL] {
        guard session.ended, session.validLocalRecord, try load(session.id) == session else { throw Failure.invalidSession }
        let originals = try session.rawFiles.map { try verifiedOriginal($0, for: session.id) }
        try Task.checkCancellation()
        guard try load(session.id) == session else { throw Failure.sourceChanged }
        return [manifest(session.id)] + originals
    }

    // All files are already user-selected local originals. The manifest is
    // metadata-only and does not attest to the external provider's copy.
    func writeTransferEvidence(report: String, receipts: [RawCaptureReceipt], for id: UUID) throws -> (URL, URL) {
        try Task.checkCancellation()
        let data = Data(report.utf8)
        guard !data.isEmpty, data.count < 1_000_000 else { throw Failure.invalidSession }
        try prepare(directory(id))
        let summary = directory(id).appendingPathComponent("diagnostic-summary.json")
        let manifest = directory(id).appendingPathComponent("integrity-manifest.json")
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let entries = [WizardIntegrityManifest.Entry(fileID: summary.lastPathComponent, bytes: Int64(data.count), sha256: hash, verification: "verified_local")] + receipts.map {
            WizardIntegrityManifest.Entry(fileID: $0.filename, bytes: $0.bytes, sha256: $0.sha256, verification: "verified_local")
        }
        let listing = WizardIntegrityManifest(files: entries)
        guard listing.valid else { throw Failure.invalidSession }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        // A manifest is the completion marker for the local generated pair.
        // Invalidate an earlier marker before replacing the summary so a failed
        // or cancelled preparation never leaves an old manifest beside new data.
        if FileManager.default.fileExists(atPath: manifest.path) { try FileManager.default.removeItem(at: manifest) }
        do {
            try data.write(to: summary, options: options)
            try Task.checkCancellation()
            try encoder.encode(listing).write(to: manifest, options: options)
            return (summary, manifest)
        } catch {
            try? FileManager.default.removeItem(at: manifest)
            throw error
        }
    }

}
