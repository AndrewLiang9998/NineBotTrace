import Foundation

enum RawUploadFailure:Error,LocalizedError {
    case status(Int),conflict,response,rateLimited(Date)
    var errorDescription:String? {
        switch self {
        case .status(let status):return "GitHub 返回 \(status)。401/403 请检查令牌；404 请检查仓库授权。已上传分块保留，可继续。"
        case .conflict:return "同名远端文件内容不同，未覆盖。请保留本机原件供检查。"
        case .response:return "GitHub 回执校验失败，未标记完成。重试会先核对远端已有内容。"
        case .rateLimited(let date):return "GitHub 暂时限流，请在 \(date.formatted()) 后继续。"
        }
    }
}
enum RawUploadTransaction {
    typealias Transport=UploadTransaction.Transport
    static func run(_ bundle:PreparedRawCapture,token:String,
                    progress:(Int,Int) async ->Void,
                    pause:() async throws ->Void = {try await Task.sleep(nanoseconds:1_100_000_000)},
                    transport:Transport) async throws ->String {
        guard UploadPolicy.validToken(token) else{throw UploadTransaction.Failure.token}
        let manifest=try bundle.manifest
        guard manifest.schemaVersion==1,manifest.encoding=="base64-chunks-v1",!manifest.files.isEmpty else{throw RawCaptureFailure.invalidBundle}
        func request(_ url:URL)->URLRequest {
            var r=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:60)
            r.allowsCellularAccess=true
            r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
            r.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            r.setValue("2022-11-28",forHTTPHeaderField:"X-GitHub-Api-Version")
            return r
        }
        func checked(_ r:URLRequest) async throws->(Data,HTTPURLResponse) {
            try Task.checkCancellation()
            let result=try await transport(r),http=result.1
            if http.statusCode==429 || http.statusCode==403 {
                let retry=http.value(forHTTPHeaderField:"Retry-After").flatMap(Double.init)
                let reset=http.value(forHTTPHeaderField:"X-RateLimit-Reset").flatMap(Double.init)
                if http.statusCode==429 || retry != nil || http.value(forHTTPHeaderField:"X-RateLimit-Remaining")=="0" {
                    throw RawUploadFailure.rateLimited(Date(timeIntervalSince1970:max(Date().timeIntervalSince1970+max(60,retry ?? 60),reset ?? 0)))
                }
                // A 403 can also be a secondary limit; require a cooldown before manual retry.
                throw RawUploadFailure.rateLimited(Date(timeIntervalSinceNow:60))
            }
            return result
        }
        func identity() async throws {
            let (data,http)=try await checked(request(UploadPolicy.root))
            guard http.statusCode==200 else{throw RawUploadFailure.status(http.statusCode)}
            guard UploadPolicy.accepts(try JSONDecoder().decode(UploadPolicy.Identity.self,from:data)) else{throw UploadTransaction.Failure.identity}
        }
        try await identity()
        let root=try bundle.remotePath
        func putExact(_ path:String,_ bytes:Data) async throws {
            let destination=UploadPolicy.root.appendingPathComponent("contents/"+root+"/"+path)
            var parts=URLComponents(url:destination,resolvingAgainstBaseURL:false)!
            parts.queryItems=[URLQueryItem(name:"ref",value:"main")]
            func lookup() async throws->Bool {
                var get=request(parts.url!);get.setValue("application/vnd.github.raw+json",forHTTPHeaderField:"Accept")
                let (existing,http)=try await checked(get)
                if http.statusCode==404{return false}
                guard http.statusCode==200 else{throw RawUploadFailure.status(http.statusCode)}
                guard existing==bytes else{throw RawUploadFailure.conflict}
                return true
            }
            if try await lookup(){return}
            try await pause();try Task.checkCancellation()
            var put=request(destination);put.httpMethod="PUT"
            put.setValue("application/json",forHTTPHeaderField:"Content-Type")
            put.httpBody=try JSONSerialization.data(withJSONObject:[
                "message":"Add user-approved raw Bluetooth capture part","branch":"main","content":bytes.base64EncodedString()])
            let result:(Data,HTTPURLResponse)
            do {result=try await checked(put)}
            catch let error as URLError {
                try Task.checkCancellation()
                if [.networkConnectionLost,.timedOut,.notConnectedToInternet,.cannotConnectToHost].contains(error.code),
                   try await lookup(){return}
                throw error
            }
            if result.1.statusCode==201 {
                struct Reply:Decodable {struct Content:Decodable {let sha:String};let content:Content}
                guard let reply=try? JSONDecoder().decode(Reply.self,from:result.0),reply.content.sha==RawDigest.blob(bytes) else{throw RawUploadFailure.response}
                return
            }
            if result.1.statusCode==409 || result.1.statusCode==422 {
                if try await lookup(){return}
            }
            throw RawUploadFailure.status(result.1.statusCode)
        }
        let chunks=manifest.files.flatMap(\.chunks),total=chunks.count+1
        guard Set(chunks.map(\.path)).count==chunks.count else{throw RawCaptureFailure.invalidBundle}
        // Validate all local blocks before sending any bytes. Recheck each block at dispatch.
        for item in chunks {_ = try bundle.chunk(item);try Task.checkCancellation()}
        await progress(0,total)
        for (index,item) in chunks.enumerated() {
            try await putExact(item.path,bundle.chunk(item))
            await progress(index+1,total)
        }
        try await identity()
        // Publication marker is last: a directory without manifest.json is incomplete.
        try await putExact("manifest.json",bundle.manifestData)
        var final=request(UploadPolicy.root.appendingPathComponent("contents/"+root+"/manifest.json?ref=main"))
        // Build query separately to avoid escaping '?' into a filename.
        var url=URLComponents(url:UploadPolicy.root.appendingPathComponent("contents/"+root+"/manifest.json"),resolvingAgainstBaseURL:false)!
        url.queryItems=[URLQueryItem(name:"ref",value:"main")];final.url=url.url
        final.setValue("application/vnd.github.raw+json",forHTTPHeaderField:"Accept")
        let (readback,http)=try await checked(final)
        guard http.statusCode==200,readback==bundle.manifestData else{throw RawUploadFailure.response}
        await progress(total,total)
        return "https://github.com/"+UploadPolicy.repo+"/tree/main/"+root
    }
}
