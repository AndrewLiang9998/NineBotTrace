import Foundation
import CryptoKit
#if SWIFT_PACKAGE
import ArchiveReader
#endif

enum RawCaptureFailure:Error,LocalizedError {
    case invalidFile,changedOriginal,unsupported,archive(Int32),noLogs,invalidBundle,tooLarge
    var errorDescription:String? {
        switch self {
        case .unsupported:return "此原件暂不能在手机提取。请选择 sysdiagnose.tar.gz、.tar 或 .pklg；原件已保留。"
        case .archive(let code):return "蓝牙日志解包未完成（\(code)）。原件保留；请确认文件完整，或重新生成 sysdiagnose。"
        case .noLogs:return "包内没有 .pklg。请确认 Apple Bluetooth 日志 Profile 已启用，再采集并生成新的 sysdiagnose。"
        case .changedOriginal:return "本机原件与保存时的 SHA-256 不一致；停止上传，请重新导入原件。"
        case .tooLarge:return "文件超过当前处理范围（单个蓝牙日志 256 MiB、归档展开 4 GiB）。原件保留。"
        default:return "本机采集文件不完整或校验失败；原件保留，请重新准备上传。"
        }
    }
}
enum RawDigest {
    static func sha256(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    static func blob(_ data:Data)->String {
        var hash=Insecure.SHA1();hash.update(data:Data("blob \(data.count)\0".utf8));hash.update(data:data)
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }
    static func json<T:Encodable>(_ value:T)throws->Data {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.prettyPrinted,.withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    static func file(_ url:URL)throws->(Int64,String) {
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile==true,values.isSymbolicLink != true else{throw RawCaptureFailure.invalidFile}
        let h=try FileHandle(forReadingFrom:url);defer{try? h.close()}
        var hash=SHA256(),total:Int64=0
        while let d=try h.read(upToCount:1024*1024),!d.isEmpty {
            try Task.checkCancellation();total+=Int64(d.count)
            guard total<=2*1024*1024*1024 else{throw RawCaptureFailure.tooLarge}
            hash.update(data:d)
        }
        return (total,hash.finalize().map{String(format:"%02x",$0)}.joined())
    }
}
struct RawChunk:Codable,Equatable {
    let path:String
    let bytes:Int
    let sha256:String
    let encodedSHA256:String
}
struct RawLog:Codable {
    let name:String
    let sourceSHA256:String
    let bytes:Int64
    let sha256:String
    let chunks:[RawChunk]
}
struct RawCaptureManifest:Codable {
    let schemaVersion:Int
    let sessionID:UUID
    let kind:CaptureKind
    let context:CaptureContext
    let startedUnix:Double
    let marks:[CaptureMark]
    let clockValid:Bool
    let encoding:String
    let evidence:String
    let files:[RawLog]
}
struct PreparedRawCapture:Sendable {
    let folder:URL
    let manifestData:Data
    var digest:String {RawDigest.sha256(manifestData)}
    var manifest:RawCaptureManifest {get throws {try JSONDecoder().decode(RawCaptureManifest.self,from:manifestData)}}
    var remotePath:String {get throws {"raw-captures/\(try manifest.sessionID.uuidString)/\(digest)"}}
    func chunk(_ item:RawChunk)throws->Data {
        guard item.path.range(of:"^log-[0-9]{3}-part-[0-9]{5}\\.b64$",options:.regularExpression) != nil else{throw RawCaptureFailure.invalidBundle}
        let url=folder.appendingPathComponent(item.path)
        let attr=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard attr.isRegularFile==true,attr.isSymbolicLink != true,(attr.fileSize ?? Int.max)<=800_000 else{throw RawCaptureFailure.invalidBundle}
        let data=try Data(contentsOf:url)
        guard RawDigest.sha256(data)==item.encodedSHA256,
              let decoded=Data(base64Encoded:data),decoded.count==item.bytes,
              RawDigest.sha256(decoded)==item.sha256 else{throw RawCaptureFailure.invalidBundle}
        return data
    }
}
// Only local preparation. Preserve exact PacketLogger bytes, including unknown records,
// all directions, timestamps and application ciphertext; no parser/window filtering.
enum RawCaptureBuilder {
    static let chunkBytes=512*1024
    static func prepare(session:CaptureSession,folder:URL)throws->PreparedRawCapture {
        guard session.ended,!session.rawFiles.isEmpty else{throw RawCaptureFailure.noLogs}
        let key=RawDigest.sha256(try RawDigest.json(session))
        let pointer=folder.appendingPathComponent("raw-prepared-"+key+".json")
        if FileManager.default.fileExists(atPath:pointer.path) {
            let record=try JSONDecoder().decode(Cache.self,from:Data(contentsOf:pointer))
            guard record.folder.range(of:"^raw-upload-[A-Fa-f0-9-]{36}$",options:.regularExpression) != nil else{throw RawCaptureFailure.invalidBundle}
            let directory=folder.appendingPathComponent(record.folder)
            let data=try Data(contentsOf:directory.appendingPathComponent("manifest.json"))
            guard RawDigest.sha256(data)==record.digest else{throw RawCaptureFailure.invalidBundle}
            let result=PreparedRawCapture(folder:directory,manifestData:data)
            for item in try result.manifest.files.flatMap(\.chunks){_ = try result.chunk(item);try Task.checkCancellation()}
            return result
        }
        let draft=folder.appendingPathComponent("raw-upload-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:draft,withIntermediateDirectories:false)
        var exclude=draft;var values=URLResourceValues();values.isExcludedFromBackup=true;try exclude.setResourceValues(values)
        let writer=Writer(folder:draft)
        for original in session.rawFiles {
            try Task.checkCancellation()
            guard original.filename.range(of:"^original-[A-Fa-f0-9-]{36}\\.(pklg|tar|tar\\.gz)$",options:.regularExpression) != nil else{throw RawCaptureFailure.unsupported}
            let source=folder.appendingPathComponent(original.filename)
            let (count,digest)=try RawDigest.file(source)
            guard count==original.bytes,digest==original.sha256 else{throw RawCaptureFailure.changedOriginal}
            writer.sourceSHA256=digest
            if original.filename.hasSuffix(".pklg") {
                guard count>0,count<=256*1024*1024 else{throw RawCaptureFailure.tooLarge}
                try writer.begin()
                let handle=try FileHandle(forReadingFrom:source);defer{try? handle.close()}
                while let bytes=try handle.read(upToCount:65536),!bytes.isEmpty{try writer.append(bytes)}
                try writer.end()
            } else {
                let opaque=Unmanaged.passUnretained(writer).toOpaque()
                let result=source.path.withCString{nbt_stream_pklg($0,{phase,bytes,count,context in
                    guard let context else{return -1}
                    let target=Unmanaged<Writer>.fromOpaque(context).takeUnretainedValue()
                    do {
                        try Task.checkCancellation()
                        switch phase {
                        case 0:try target.begin()
                        case 1:if let bytes{try target.append(Data(bytes:bytes,count:count))}
                        case 2:try target.end()
                        default:throw RawCaptureFailure.invalidBundle
                        }
                        return 0
                    } catch {target.failure=error;return -1}
                },opaque)}
                if let failure=writer.failure{throw failure}
                guard result==0 else{throw RawCaptureFailure.archive(result)}
            }
        }
        guard !writer.logs.isEmpty else{throw RawCaptureFailure.noLogs}
        let manifest=RawCaptureManifest(schemaVersion:1,sessionID:session.id,kind:session.kind,context:session.context,
            startedUnix:session.startedUnix,marks:session.marks,clockValid:session.clockValid,
            encoding:"base64-chunks-v1",evidence:"Exact imported Bluetooth logs plus operator annotations; no verified vehicle identity or proof of complete authentication capture.",
            files:writer.logs)
        let data=try RawDigest.json(manifest)
        try data.write(to:draft.appendingPathComponent("manifest.json"),options:.atomic)
        try RawDigest.json(Cache(folder:draft.lastPathComponent,digest:RawDigest.sha256(data))).write(to:pointer,options:.atomic)
        return PreparedRawCapture(folder:draft,manifestData:data)
    }
    private struct Cache:Codable {let folder:String;let digest:String}
    private final class Writer {
        let folder:URL
        var sourceSHA256="",logs:[RawLog]=[],failure:Error?
        var pending=Data(),hash=SHA256(),total:Int64=0,chunks:[RawChunk]=[]
        init(folder:URL){self.folder=folder}
        func begin()throws {
            guard logs.count<256 else{throw RawCaptureFailure.tooLarge}
            pending=Data();hash=SHA256();total=0;chunks=[]
        }
        func append(_ bytes:Data)throws {
            try Task.checkCancellation()
            total+=Int64(bytes.count);guard total<=256*1024*1024 else{throw RawCaptureFailure.tooLarge}
            hash.update(data:bytes);pending.append(bytes)
            while pending.count>=chunkBytes {
                try flush(Data(pending.prefix(chunkBytes)));pending.removeFirst(chunkBytes)
            }
        }
        func flush(_ bytes:Data)throws {
            let path=String(format:"log-%03d-part-%05d.b64",logs.count,chunks.count)
            let encoded=bytes.base64EncodedData()
            try encoded.write(to:folder.appendingPathComponent(path),options:.atomic)
            chunks.append(RawChunk(path:path,bytes:bytes.count,sha256:RawDigest.sha256(bytes),encodedSHA256:RawDigest.sha256(encoded)))
        }
        func end()throws {
            guard total>0 else{throw RawCaptureFailure.invalidFile}
            if !pending.isEmpty{try flush(pending);pending=Data()}
            logs.append(RawLog(name:String(format:"bluetooth-%03d.pklg",logs.count),sourceSHA256:sourceSHA256,
                bytes:total,sha256:hash.finalize().map{String(format:"%02x",$0)}.joined(),chunks:chunks))
        }
    }
}
