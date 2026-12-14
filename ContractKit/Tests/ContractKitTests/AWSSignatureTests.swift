import XCTest
@testable import ContractKit

final class AWSSignatureTests: XCTestCase {
    /// AWS's Signature V4 test suite credentials and time (20150830T123600Z).
    private let credentials = AWSSignatureCredentials(accessKey: "AKIDEXAMPLE",
                                                      secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
                                                      region: "us-east-1", service: "service")
    private let date = Date(timeIntervalSince1970: 1_440_938_160)

    private func signed(_ url: String, method: String = "GET", headers: [String: String] = [:],
                        body: String? = nil, credentials: AWSSignatureCredentials? = nil) throws -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body.map { Data($0.utf8) }
        try RequestBuilder.applyAuth(.awsSignature(credentials ?? self.credentials), to: &request,
                                     variables: [:], date: date)
        return request
    }

    func testGetVanillaMatchesTheAWSTestSuite() throws {
        let request = try signed("https://example.amazonaws.com/")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Amz-Date"), "20150830T123600Z")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                       "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Amz-Content-Sha256"), "only S3 gets the payload header")
    }

    func testIAMListUsersMatchesTheAWSDocsExample() throws {
        let request = try signed("https://iam.amazonaws.com/?Action=ListUsers&Version=2010-05-08",
                                 headers: ["Content-Type": "application/x-www-form-urlencoded; charset=utf-8"],
                                 credentials: .init(accessKey: "AKIDEXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                       "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/iam/aws4_request, SignedHeaders=content-type;host;x-amz-date, Signature=5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7")
    }

    func testClientHeadersAreLeftOutOfTheSignature() throws {
        let request = try signed("https://example.amazonaws.com/",
                                 headers: ["User-Agent": "Redline", "Expect": "100-continue", "X-Custom": "a   b"])
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(auth.contains("SignedHeaders=host;x-amz-date;x-custom,"), auth)
    }

    func testCanonicalQueryIsEncodedAndSorted() {
        let url = URL(string: "https://h.example/?b=2&a=z&a=y&sp=a%20b&star=*&tilde=~")!
        XCTAssertEqual(AWSSignatureV4.canonicalQuery(url), "a=y&a=z&b=2&sp=a%20b&star=%2A&tilde=~")
    }

    func testPathIsDoubleEncodedExceptForS3() {
        let url = URL(string: "https://h.example/a%20b/c")!
        XCTAssertEqual(AWSSignatureV4.canonicalURI(url, service: "execute-api"), "/a%2520b/c")
        XCTAssertEqual(AWSSignatureV4.canonicalURI(url, service: "s3"), "/a%20b/c")
        XCTAssertEqual(AWSSignatureV4.canonicalURI(URL(string: "https://h.example")!, service: "s3"), "/")
        // A character the URL carries raw is encoded once, like the AWS SDKs and
        // the API Gateway check (not decoded and encoded twice).
        XCTAssertEqual(AWSSignatureV4.canonicalURI(URL(string: "https://h.example/a:b")!, service: "execute-api"), "/a%3Ab")
    }

    func testSessionTokenAndS3PayloadHashAreSigned() throws {
        var creds = credentials
        creds.sessionToken = "TOKEN"
        creds.service = "s3"
        let request = try signed("https://bucket.s3.amazonaws.com/key", method: "PUT", body: "hello", credentials: creds)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Amz-Security-Token"), "TOKEN")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Amz-Content-Sha256"),
                       "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(auth.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date;x-amz-security-token"), auth)
    }

    func testRegionAndServiceComeFromTheHostWhenBlank() {
        XCTAssertTrue(AWSSignatureV4.inferScope(fromHost: "abc123.execute-api.eu-west-1.amazonaws.com")! == ("eu-west-1", "execute-api"))
        XCTAssertTrue(AWSSignatureV4.inferScope(fromHost: "dynamodb.us-west-2.amazonaws.com")! == ("us-west-2", "dynamodb"))
        XCTAssertTrue(AWSSignatureV4.inferScope(fromHost: "my-bucket.s3.eu-central-1.amazonaws.com")! == ("eu-central-1", "s3"))
        XCTAssertTrue(AWSSignatureV4.inferScope(fromHost: "sts.amazonaws.com")! == ("us-east-1", "sts"))
        XCTAssertNil(AWSSignatureV4.inferScope(fromHost: "api.example.com"))
    }

    func testMissingPiecesAreReadableErrors() {
        XCTAssertThrowsError(try signed("https://example.amazonaws.com/", credentials: .init(region: "us-east-1", service: "s"))) {
            XCTAssertEqual($0 as? AWSSignatureV4.SignError, .missingCredentials)
        }
        XCTAssertThrowsError(try signed("https://api.example.com/", credentials: .init(accessKey: "a", secretKey: "b"))) {
            XCTAssertEqual($0 as? AWSSignatureV4.SignError, .missingRegionOrService(host: "api.example.com"))
        }
    }

    func testVariablesAreSubstitutedAndResigningReplaces() throws {
        var request = URLRequest(url: URL(string: "https://example.amazonaws.com/")!)
        let vars = ["ak": "AKIDEXAMPLE", "sk": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "r": "us-east-1"]
        let templated = AWSSignatureCredentials(accessKey: "{{ak}}", secretKey: "{{sk}}", region: "{{r}}", service: "service")
        try RequestBuilder.applyAuth(.awsSignature(templated), to: &request, variables: vars, date: date)
        try RequestBuilder.applyAuth(.awsSignature(templated), to: &request, variables: vars, date: date)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")!.hasSuffix("Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"))
    }

    func testBuiltRequestSignsTheBody() throws {
        let op = ApiOperation(method: "POST", path: "/items", operationId: nil, summary: nil, description: nil,
                              tags: [], deprecated: false, parameters: [], requestBody: nil, responses: [],
                              servers: [], raw: [:])
        var inputs = RuntimeInputs()
        inputs.serverURL = "https://example.amazonaws.com"
        inputs.body = "{}"
        let request = try RequestBuilder.build(operation: op, inputs: inputs, auth: .awsSignature(credentials))
        XCTAssertEqual(request.httpBody, Data("{}".utf8))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
    }
}
