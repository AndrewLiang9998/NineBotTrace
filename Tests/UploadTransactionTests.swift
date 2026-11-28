import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import TraceCore
final class UploadTransactionTests:XCTestCase {
    private func report()->Report {
        Report(schemaVersion:2,sessionID:UUID(),source:.systemWindow,durationMs:12000,selectedBLE:false,stop:.systemWindow,
               events:[Event(ms:0,kind:.marker,marker:.baseline)],purpose:.projection)
    }
    private let token="github_pat_TEST_ONLY_SYNTHETIC_123456"
    private func metadata(_ isPrivate:Bool=true)throws->Data {
        try JSONSerialization.data(withJSONObject:["id":UploadPolicy.repoID,"full_name":UploadPolicy.repo,"private":isPrivate])
    }
    private func response(_ request:URLRequest,_ status:Int)->HTTPURLResponse {
        HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:nil)!
    }
    func testMobileEligibleCreateAndNoOverwrite() async throws {
        for _ in 0..<100 {
            let r=report();let bytes=try r.json();var methods:[String]=[]
            try await UploadTransaction.run(r,token:token){req in
                XCTAssertEqual(req.url?.host,"api.github.com");XCTAssertTrue(req.allowsCellularAccess)
                let method=req.httpMethod ?? "GET";methods.append(method)
                if methods.count==1 {return (try self.metadata(),self.response(req,200))}
                XCTAssertEqual(req.url,UploadPolicy.destination(r))
                let body=try XCTUnwrap(JSONSerialization.jsonObject(with:try XCTUnwrap(req.httpBody)) as? [String:Any])
                XCTAssertNil(body["sha"]);XCTAssertEqual(body["branch"] as? String,"main")
                XCTAssertEqual(Data(base64Encoded:try XCTUnwrap(body["content"] as? String)),bytes)
                return (Data(),self.response(req,201))
            }
            XCTAssertEqual(methods,["GET","PUT"])
        }
    }
    func testLostResponseAndConflictReadback() async throws {
        for status in [nil,409,422] as [Int?] {
            let r=report();let bytes=try r.json();var methods:[String]=[]
            try await UploadTransaction.run(r,token:token){req in
                methods.append(req.httpMethod ?? "GET")
                if methods.count==1 {return (try self.metadata(),self.response(req,200))}
                if methods.count==2 {
                    if let status {return (Data(),self.response(req,status))}
                    throw URLError(.networkConnectionLost)
                }
                XCTAssertEqual(URLComponents(url:req.url!,resolvingAgainstBaseURL:false)?.queryItems,[URLQueryItem(name:"ref",value:"main")])
                return (bytes,self.response(req,200))
            }
            XCTAssertEqual(methods,["GET","PUT","GET"])
        }
    }
    func testRefusesPublicRepositoryAndConflictingContents() async throws {
        let r=report();var count=0
        do {
            try await UploadTransaction.run(r,token:token){req in
                count+=1;return (try self.metadata(false),self.response(req,200))
            }
            XCTFail("Public repository was accepted")
        } catch UploadTransaction.Failure.identity {}
        XCTAssertEqual(count,1)
        count=0
        do {
            try await UploadTransaction.run(r,token:token){req in
                count+=1
                if count==1 {return (try self.metadata(),self.response(req,200))}
                return (Data("different".utf8),self.response(req,count==2 ? 422:200))
            }
            XCTFail("Different content was accepted")
        } catch UploadTransaction.Failure.status(let n){XCTAssertEqual(n,422)}
        XCTAssertEqual(count,3)
    }
    func testOfflineAndMissingStorageClassification() async throws {
        var calls=0
        do {
            try await UploadTransaction.run(report(),token:token){_ in calls+=1;throw URLError(.notConnectedToInternet)}
            XCTFail("Offline upload succeeded")
        } catch let e as URLError {XCTAssertEqual(e.code,.notConnectedToInternet)}
        XCTAssertEqual(calls,1)
        XCTAssertTrue(LocalReadPolicy.isMissing(NSError(domain:NSPOSIXErrorDomain,code:2)))
        XCTAssertTrue(LocalReadPolicy.isMissing(NSError(domain:NSCocoaErrorDomain,code:260)))
        XCTAssertFalse(LocalReadPolicy.isMissing(NSError(domain:NSPOSIXErrorDomain,code:13)))
        XCTAssertFalse(LocalReadPolicy.isMissing(NSError(domain:NSCocoaErrorDomain,code:257)))
    }
}
