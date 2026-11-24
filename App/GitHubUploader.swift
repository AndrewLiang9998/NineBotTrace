import Foundation
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
}
enum GitHubUploader {
    typealias Failure=UploadTransaction.Failure
    static func configuration()->URLSessionConfiguration {
        let c=URLSessionConfiguration.ephemeral
        c.urlCache=nil;c.httpCookieStorage=nil;c.urlCredentialStorage=nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.allowsCellularAccess=true
        c.allowsExpensiveNetworkAccess=true
        c.allowsConstrainedNetworkAccess=true
        c.waitsForConnectivity=true
        c.timeoutIntervalForRequest=25;c.timeoutIntervalForResource=45
        return c
    }
    static func upload(_ report:Report, token:String) async throws {
        let session=URLSession(configuration:configuration(),delegate:NoRedirect(),delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        try await UploadTransaction.run(report,token:token) {request in
            let (bytes,response)=try await session.data(for:request)
            guard let http=response as? HTTPURLResponse else {throw Failure.response}
            return (bytes,http)
        }
    }
}
