import Foundation
import CryptoKit

// Only local filesystem operations. Raw bytes never enter Report or UploadTransaction.
final class LocalCaptureStore:Sendable {
    enum Failure:Error {case invalidSource,tooLarge,empty,invalidSession}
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
        try prepare(directory(session.id))
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        var options:Data.WritingOptions=[.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try encoder.encode(session).write(to:manifest(session.id),options:options)
    }
    func load(_ id:UUID)throws->CaptureSession {
        let url=manifest(id)
        guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)<1_000_000 else{throw Failure.invalidSession}
        let value=try JSONDecoder().decode(CaptureSession.self,from:Data(contentsOf:url))
        guard value.schemaVersion==1,value.id==id,!value.marks.isEmpty,value.marks.count<100 else{throw Failure.invalidSession}
        return value
    }
    func sessions()throws->[CaptureSession] {
        guard FileManager.default.fileExists(atPath:root.path) else{return []}
        let dirs=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
        return try dirs.compactMap { url -> CaptureSession? in
            guard let id=UUID(uuidString:url.lastPathComponent) else{return nil}
            return try load(id)
        }.sorted{$0.startedUnix>$1.startedUnix}
    }
    // Stream-copy exact originals, bounded memory; partial files stay local on failure.
    // No automatic pruning. Every successful attachment gets a unique immutable name.
    func retain(_ source:URL,for id:UUID,maxBytes:Int64=2*1024*1024*1024)throws->RawCaptureReceipt {
        let name=source.lastPathComponent.lowercased()
        let suffix:String
        if name.hasSuffix(".tar.gz"){suffix="tar.gz"}
        else if ["pklg","tar","logarchive","zip"].contains(source.pathExtension.lowercased()){suffix=source.pathExtension.lowercased()}
        else{throw Failure.invalidSource}
        let values=try source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true else{throw Failure.invalidSource}
        guard Int64(values.fileSize ?? 0)<=maxBytes else{throw Failure.tooLarge}
        let dir=directory(id);try prepare(dir)
        let filename="original-\(UUID().uuidString).\(suffix)"
        let partial=dir.appendingPathComponent(filename+".partial")
        guard FileManager.default.createFile(atPath:partial.path,contents:nil) else{throw CocoaError(.fileWriteUnknown)}
        let input=try FileHandle(forReadingFrom:source);defer{try? input.close()}
        let output=try FileHandle(forWritingTo:partial);defer{try? output.close()}
        var digest=SHA256();var total:Int64=0
        while let bytes=try input.read(upToCount:1024*1024),!bytes.isEmpty {
            total+=Int64(bytes.count);guard total<=maxBytes else{throw Failure.tooLarge}
            try output.write(contentsOf:bytes);digest.update(data:bytes)
        }
        guard total>0 else{throw Failure.empty}
        try output.synchronize();try output.close()
        try FileManager.default.moveItem(at:partial,to:dir.appendingPathComponent(filename))
        return RawCaptureReceipt(filename:filename,bytes:total,sha256:digest.finalize().map{String(format:"%02x",$0)}.joined())
    }
}
