#if DEBUG
import Foundation
import Testing
@testable import AcmeBank

/// The demo's request signer against AWS's published Signature Version 4 test suite (the
/// `aws4_testsuite` cases: `post-vanilla`, `post-x-www-form-urlencoded` and
/// `post-sts-header-before`), with the suite's example credentials, Region, service and date.
@Suite("SigV4")
struct SigV4Tests {
    private let date = Date(timeIntervalSince1970: 1_440_938_160)   // 2015-08-30T12:36:00Z
    private let accessKeyID = "AKIDEXAMPLE"
    private let secretAccessKey = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
    private let host = ["host": "example.amazonaws.com"]

    private func sign(_ headers: [String: String], body: String = "", sessionToken: String = "") -> [String: String] {
        SigV4.sign(method: "POST", path: "/", headers: headers, body: Data(body.utf8), region: "us-east-1",
                   service: "service", accessKeyID: accessKeyID, secretAccessKey: secretAccessKey,
                   sessionToken: sessionToken, date: date)
    }

    @Test("post-vanilla")
    func postVanilla() {
        let h = sign(host)
        #expect(h["x-amz-date"] == "20150830T123600Z")
        #expect(h["authorization"] == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5da7c1a2acd57cee7505fc6676e4e544621c30862966e37dddb68e92efbe5d6b")
    }

    @Test("post-x-www-form-urlencoded: a body and a content type")
    func postWithBody() {
        let h = sign(host.merging(["content-type": "application/x-www-form-urlencoded"]) { a, _ in a }, body: "Param1=value1")
        #expect(h["authorization"] == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=content-type;host;x-amz-date, Signature=ff11897932ad3f4e8b18135d722051e5ac45fc38421b1da7b9d196a0fe09473a")
    }

    @Test("post-sts-header-before: the session token is signed")
    func postWithSessionToken() {
        let token = "AQoDYXdzEPT//////////wEXAMPLEtc764bNrC9SAPBSM22wDOk4x4HIZ8j4FZTwdQWLWsKWHGBuFqwAeMicRXmxfpSPfIeoIYRqTflfKD8YUuwthAx7mSEI/qkPpKPi/kMcGdQrmGdeehM4IC1NtBmUpp2wUE8phUZampKsburEDy0KPkyQDYwT7WZ0wq5VSXDvp75YU9HFvlRd8Tx6q6fE8YQcHNVXAkiY9q6d+xo0rKwT38xVqr7ZD0u0iPPkUL64lIZbqBAz+scqKmlzm8FDrypNC9Yjc8fPOLn9FX9KSYvKTr4rvx3iSIlTJabIQwj2ICCR/oLxBA=="
        let h = sign(host, sessionToken: token)
        #expect(h["x-amz-security-token"] == token)
        #expect(h["authorization"] == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date;x-amz-security-token, Signature=85d96828115b5dc0cfc3bd16ad9e210dd772bbebba041836c64533a82be05ead")
    }
}
#endif
