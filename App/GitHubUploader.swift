import Foundation
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
}
enum GitHubUploader {
    enum Failure:Error { case token,identity,response,limit,status(Int) }
    static func upload(_ report:Report, token:String) async throws {
        guard UploadPolicy.validToken(token) else { throw Failure.token }
        let data=try report.json(); guard data.count<=2_000_000 else { throw Failure.limit }
        let c=URLSessionConfiguration.ephemeral
        c.urlCache=nil; c.httpCookieStorage=nil; c.urlCredentialStorage=nil
        c.timeoutIntervalForRequest=25; c.timeoutIntervalForResource=60
        let session=URLSession(configuration:c,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        func request(_ url:URL)->URLRequest {
            var r=URLRequest(url:url); r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")
            r.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
            r.setValue("2022-11-28",forHTTPHeaderField:"X-GitHub-Api-Version")
            return r
        }
        let (meta,res)=try await session.data(for:request(UploadPolicy.root))
        guard let http=res as? HTTPURLResponse else { throw Failure.response }
        guard http.statusCode==200 else { throw Failure.status(http.statusCode) }
        guard UploadPolicy.accepts(try JSONDecoder().decode(UploadPolicy.Identity.self,from:meta)) else { throw Failure.identity }
        var put=request(UploadPolicy.destination(report)); put.httpMethod="PUT"
        put.setValue("application/json",forHTTPHeaderField:"Content-Type")
        // Unique filename; deliberately no sha, so an existing report is never overwritten.
        put.httpBody=try JSONSerialization.data(withJSONObject:["message":"Add user-approved sanitized trace","content":data.base64EncodedString(),"branch":"main"])
        let (_,result)=try await session.data(for:put)
        guard let response=result as? HTTPURLResponse else { throw Failure.response }
        if response.statusCode==201 { return }
        // Retrying an upload with an unknown previous result must not overwrite.
        // Only count the retry as successful if the private file is exactly identical.
        if response.statusCode==422 || response.statusCode==409 {
            let (bytes,check)=try await session.data(for:request(UploadPolicy.destination(report)))
            if let h=check as? HTTPURLResponse,h.statusCode==200,
               let object=try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
               object["encoding"] as? String == "base64",let encoded=object["content"] as? String,
               Data(base64Encoded:encoded,options:.ignoreUnknownCharacters)==data { return }
        }
        throw Failure.status(response.statusCode)
    }
}
