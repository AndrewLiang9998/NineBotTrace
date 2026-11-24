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
        let ext=url.pathExtension.lowercased()
        if ext=="pklg" {
            guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size>0,size<=PacketLogger.maxBytes else {throw Failure.limit}
            let handle=try FileHandle(forReadingFrom:url); defer { try? handle.close() }
            let data=try handle.read(upToCount:PacketLogger.maxBytes+1) ?? Data()
            let p=try PacketLogger.detailed(data,wallStart:wallStart,durationMs:durationMs)
            return Result(links:p.links,parsed:1,unsupported:0,coverage:p.coverage)
        }
        guard ext=="tar" || ext=="gz" else { throw Failure.unsupported }
        guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              size>0,size<=512*1024*1024 else { throw Failure.limit }
        let context=Context(wallStart:wallStart,duration:durationMs)
        let opaque=Unmanaged.passUnretained(context).toOpaque()
        let result=url.path.withCString { path in
            nbt_visit_pklg(path,{ bytes,count,opaque in
                guard let bytes,let opaque else { return -1 }
                let c=Unmanaged<Context>.fromOpaque(opaque).takeUnretainedValue()
                guard let parsed=try? PacketLogger.detailed(Data(bytes:bytes,count:count),wallStart:c.wallStart,durationMs:c.duration) else { c.unsupportedFiles+=1; return 0 }
                let candidates=parsed.links
                c.coverage.merge(parsed.coverage);c.validFiles+=1
                guard c.links.count+candidates.count<=32 else { return -1 }
                for candidate in candidates {
                    // Each candidate stays separate, even for overlapping source logs.
                    c.links.append(PacketLogger.Link(id:c.links.count+1,events:candidate.events,omitted:candidate.omitted))
                }
                return 0
            },opaque)
        }
        guard result==0 else { throw Failure.invalid }
        guard context.validFiles>0 else { throw Failure.noSupportedLog }
        return Result(links:context.links,parsed:context.validFiles,unsupported:context.unsupportedFiles,coverage:context.coverage)
    }
}
