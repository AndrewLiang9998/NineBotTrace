import Foundation
import Security
// One-time user import, stored only in this iPhone's non-synchronizing Keychain.
// No credential is compiled into the executable or included in diagnostic files.
enum PersonalUploadCredential {
    private static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.ninebottrace.github-upload",
         kSecAttrAccount as String:UploadPolicy.repo,kSecAttrSynchronizable as String:false]
    }
    static var value:String {
        if !UploadPolicy.maintainerUploadEnabled || CommandLine.arguments.contains("--ui-testing"){return ""}
        var search=query;search[kSecReturnData as String]=true;search[kSecMatchLimit as String]=kSecMatchLimitOne
        var result:CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary,&result)==errSecSuccess,
              let data=result as? Data,let token=String(data:data,encoding:.utf8),UploadPolicy.validToken(token) else{return ""}
        return token
    }
    static func save(_ token:String)throws {
        guard UploadPolicy.maintainerUploadEnabled, UploadPolicy.validToken(token) else{throw UploadTransaction.Failure.token}
        let attributes:[String:Any]=[kSecValueData as String:Data(token.utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status=SecItemUpdate(query as CFDictionary,attributes as CFDictionary)
        if status==errSecItemNotFound {
            var add=query;attributes.forEach{add[$0.key]=$0.value};status=SecItemAdd(add as CFDictionary,nil)
        }
        guard status==errSecSuccess else{throw NSError(domain:"Keychain",code:Int(status))}
    }
    static func importFile(_ url:URL)throws->String {
        guard UploadPolicy.maintainerUploadEnabled else { throw UploadTransaction.Failure.identity }
        let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}}
        var coordinationError:NSError?,outcome:Result<String,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordinationError){source in
            outcome=Result {
                let values=try source.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
                guard values.isRegularFile==true,values.isSymbolicLink != true,(values.fileSize ?? Int.max)<4096 else{throw UploadTransaction.Failure.token}
                let data=try Data(contentsOf:source)
                guard let object=try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
                      (object["repositoryID"] as? NSNumber)?.int64Value==UploadPolicy.repoID,
                      let token=object["token"] as? String,UploadPolicy.validToken(token) else{throw UploadTransaction.Failure.token}
                try save(token);return token
            }
        }
        if let coordinationError{throw coordinationError}
        guard let outcome else{throw UploadTransaction.Failure.token}
        return try outcome.get()
    }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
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
        guard UploadPolicy.maintainerUploadEnabled else { throw Failure.identity }
        let session=URLSession(configuration:configuration(),delegate:NoRedirect(),delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        try await UploadTransaction.run(report,token:token) {request in
            let (bytes,response)=try await session.data(for:request)
            guard let http=response as? HTTPURLResponse else {throw Failure.response}
            return (bytes,http)
        }
    }
}
