import Foundation
#if SWIFT_PACKAGE
import ArchiveReader
#endif
enum ArchiveImport {
    enum Failure:Error { case unsupported, invalid, limit, noSupportedLog }
    private final class Context {
        let wallStart:Double; let duration:Int
        var validFiles=0
        var unsupportedFiles=0
        var coverage=ParseCoverage()
        var links:[PacketLogger.Link]=[]
        var parser: PacketLogger.Stream?
        var memberCount = 0
        var memberBytes = 0
        var memberInvalid = false
        var callbackFailure: Error?
        init(wallStart:Double,duration:Int) { self.wallStart=wallStart;self.duration=duration }
    }
    struct Result {
        let links: [PacketLogger.Link]
        let parsed: Int
        let unsupported: Int
        let coverage:ParseCoverage
    }
    static func read(_ url:URL,wallStart:Double,durationMs:Int)throws->[PacketLogger.Link] {
        try detailed(url,wallStart:wallStart,durationMs:durationMs).links
    }
    static func detailed(_ url:URL,wallStart:Double,durationMs:Int)throws->Result {
        try Task.checkCancellation()
        let ext=url.pathExtension.lowercased()
        if ext=="pklg" {
            guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size>0,size<=PacketLogger.maxBytes else {throw Failure.limit}
            let p=try PacketLogger.detailed(url,wallStart:wallStart,durationMs:durationMs)
            return Result(links:p.links,parsed:1,unsupported:0,coverage:p.coverage)
        }
        guard ext=="tar" || ext=="gz" || ext=="zip" else { throw Failure.unsupported }
        guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              size>0,size<=512*1024*1024 else { throw Failure.limit }
        let context=Context(wallStart:wallStart,duration:durationMs)
        let opaque=Unmanaged.passUnretained(context).toOpaque()
        let visitor = ext == "zip" ? nbt_stream_zip_pklg_cancel : nbt_stream_pklg_cancel
        let result=url.path.withCString { path in
            visitor(path, { phase, bytes, count, opaque in
                guard let opaque else { return -1 }
                let c=Unmanaged<Context>.fromOpaque(opaque).takeUnretainedValue()
                do {
                    try Task.checkCancellation()
                    switch phase {
                    case 0:
                        c.memberCount += 1; c.memberBytes = 0; c.memberInvalid = false
                        // Preserve the existing eight-member / 32 MiB metadata limits.
                        guard c.memberCount <= 8, c.parser == nil else { throw Failure.limit }
                        c.parser = try PacketLogger.Stream(wallStart: c.wallStart, durationMs: c.duration)
                    case 1:
                        guard let bytes, count <= PacketLogger.maxBytes - c.memberBytes else { throw Failure.limit }
                        c.memberBytes += count
                        if !c.memberInvalid, let parser = c.parser {
                            do { try parser.append(UnsafeBufferPointer(start: bytes, count: count)) }
                            catch is CancellationError { throw CancellationError() }
                            catch { c.memberInvalid = true; c.parser = nil }
                        }
                    case 2:
                        defer { c.parser = nil }
                        guard !c.memberInvalid, let parser = c.parser else { c.unsupportedFiles += 1; return 0 }
                        let parsed: PacketLogger.Parsed
                        do { parsed = try parser.finish() }
                        catch is CancellationError { throw CancellationError() }
                        catch { c.unsupportedFiles += 1; return 0 }
                        guard c.links.count + parsed.links.count <= 32 else { throw Failure.limit }
                        c.coverage.merge(parsed.coverage); c.validFiles += 1
                        for candidate in parsed.links {
                            c.links.append(PacketLogger.Link(id:c.links.count+1,events:candidate.events,omitted:candidate.omitted))
                        }
                    default: throw Failure.invalid
                    }
                    return 0
                } catch { c.callbackFailure = error; return -1 }
            },opaque,{ _ in Task.isCancelled ? 1 : 0 },nil)
        }
        try Task.checkCancellation()
        if let failure = context.callbackFailure { throw failure }
        guard result==0, context.parser == nil else { throw Failure.invalid }
        guard context.validFiles>0 else { throw Failure.noSupportedLog }
        return Result(links:context.links,parsed:context.validFiles,unsupported:context.unsupportedFiles,coverage:context.coverage)
    }
}

// Container integrity only: no member bytes, member names, protocol interpretation,
// identity or decrypted data are returned. Legacy specialist tools are unchanged.
enum WizardArchiveInspector {
    static func inspect(_ url: URL, receiptBytes: Int64) throws -> WizardLogCheck {
        try Task.checkCancellation()
        let name = url.lastPathComponent.lowercased()
        let format: WizardArchiveFormat
        let code: Int32
        if name.hasSuffix(".tar.gz") { format = .tarGzip; code = 2 }
        else if name.hasSuffix(".tar") { format = .tar; code = 1 }
        else if name.hasSuffix(".zip") { format = .zip; code = 3 }
        else { return .init(structure: .notInspected, records: nil, fileBytes: receiptBytes) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let before = try url.resourceValues(forKeys: keys)
        guard before.isRegularFile == true, before.isSymbolicLink != true,
              let size = before.fileSize, Int64(size) == receiptBytes, size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        var members: UInt32 = 0
        let result = url.path.withCString { path in
            nbt_validate_container(path, code, &members, { _ in Task.isCancelled ? 1 : 0 }, nil)
        }
        try Task.checkCancellation()
        let after = try URL(fileURLWithPath: url.path).resourceValues(forKeys: keys)
        let unchanged = before.fileSize == after.fileSize && before.contentModificationDate == after.contentModificationDate && after.isRegularFile == true && after.isSymbolicLink != true
        let structure: WizardLogStructure
        if !unchanged { structure = .corrupt }
        else { switch result { case 0: structure = .archiveChecked; case -2: structure = .corrupt; case -3: structure = .limited; default: structure = .readFailed } }
        return .init(structure: structure, records: nil, fileBytes: receiptBytes, archiveFormat: format, archiveMembers: Int(members))
    }
}

// Main wizard: after an independently checked archive, stream only supported
// PacketLogger members; no archive extraction, names, key or payload export.
enum WizardArchiveHIDInspector {
    private final class Context {
        var summary = ArchiveHIDSummary()
        let window: WizardLogWindowSpec?
        init(window: WizardLogWindowSpec?) { self.window = window }
        var parser: PacketLogger.Stream?
        var count = 0
        var bytes = 0
        var failure: Error?
    }
    static func inspect(_ url: URL, window: WizardLogWindowSpec? = nil) throws -> ArchiveHIDSummary {
        let before = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
        guard before.isRegularFile == true, before.isSymbolicLink != true, let size = before.fileSize, size > 0, size <= 512*1024*1024 else { throw ArchiveImport.Failure.limit }
        let c = Context(window: window)
        let visitor = url.pathExtension.lowercased() == "zip" ? nbt_stream_zip_pklg_cancel : nbt_stream_pklg_cancel
        let result = url.path.withCString { path in
            visitor(path, { phase, bytes, count, opaque in
                guard let opaque else { return -1 }
                let ctx = Unmanaged<Context>.fromOpaque(opaque).takeUnretainedValue()
                do {
                    try Task.checkCancellation()
                    switch phase {
                    case 0:
                        ctx.count += 1; ctx.bytes = 0
                        guard ctx.count <= 8 else { throw ArchiveImport.Failure.limit }
                        // Window outside normal wall-clock dates: only full-file HID counts are used.
                        ctx.parser = try PacketLogger.Stream(wallStart: -1, durationMs: 1, window: ctx.window)
                    case 1:
                        guard let bytes, count <= PacketLogger.maxBytes - ctx.bytes else { throw ArchiveImport.Failure.limit }
                        ctx.bytes += count
                        if let parser = ctx.parser {
                            do { try parser.append(UnsafeBufferPointer(start:bytes,count:count)) }
                            catch is CancellationError { throw CancellationError() }
                            catch { ctx.parser = nil }
                        }
                    case 2:
                        defer { ctx.parser = nil }
                        if let parser = ctx.parser {
                            do { let parsed = try parser.finish(); ctx.summary.members.append(.init(records:parsed.totalRecords,hid:parsed.classicHID,sessionChecks:parsed.sessionChecks,protocolEvidence:parsed.protocolEvidence)) }
                            catch is CancellationError { throw CancellationError() }
                            catch { ctx.summary.unreadable += 1 }
                        } else { ctx.summary.unreadable += 1 }
                    default: throw ArchiveImport.Failure.invalid
                    }
                    return 0
                } catch { ctx.failure = error; return -1 }
            },Unmanaged.passUnretained(c).toOpaque(),{ _ in Task.isCancelled ? 1 : 0 },nil)
        }
        try Task.checkCancellation()
        if let failure = c.failure { throw failure }
        let after = try URL(fileURLWithPath:url.path).resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey])
        guard result == 0, c.parser == nil, c.summary.consistent, c.summary.members.count + c.summary.unreadable == c.count,
              after.isRegularFile == true, after.isSymbolicLink != true, after.fileSize == before.fileSize, after.contentModificationDate == before.contentModificationDate else { throw ArchiveImport.Failure.invalid }
        return c.summary
    }
}
