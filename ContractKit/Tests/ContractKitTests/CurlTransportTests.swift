import XCTest
@testable import ContractKit

final class CurlTransportTests: XCTestCase {
    private func request(_ method: String, body: String?) -> URLRequest {
        var r = URLRequest(url: URL(string: "https://api.test/search?q=1")!)
        r.httpMethod = method
        r.httpBody = body.map { Data($0.utf8) }
        return r
    }

    func testOnlyGetWithABodyGoesThroughCurl() {
        XCTAssertTrue(CurlTransport.isNeeded(for: request("GET", body: #"{"a":1}"#)))
        XCTAssertTrue(CurlTransport.isNeeded(for: request("get", body: "x")))
        XCTAssertFalse(CurlTransport.isNeeded(for: request("GET", body: nil)))
        XCTAssertFalse(CurlTransport.isNeeded(for: request("GET", body: "")))
        XCTAssertFalse(CurlTransport.isNeeded(for: request("POST", body: "x")))
        XCTAssertFalse(CurlTransport.isNeeded(for: request("DELETE", body: "x")))
    }

    func testQuotingEscapesWhatCurlConfigInterprets() {
        XCTAssertEqual(CurlTransport.quoted(#"a"b\c"#), #""a\"b\\c""#)
        XCTAssertEqual(CurlTransport.quoted("line1\nline2\tx\r"), #""line1\nline2\tx\r""#)
        XCTAssertEqual(CurlTransport.quoted("Bearer {{token}} ünï"), #""Bearer {{token}} ünï""#)
    }

    func testConfigCarriesMethodURLHeadersAndBodyFile() {
        var r = request("GET", body: "{}")
        r.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 30
        let tmp = URL(fileURLWithPath: "/tmp/x")
        let config = CurlTransport.config(for: r, body: tmp.appendingPathComponent("body"),
                                          headers: tmp.appendingPathComponent("h"), output: tmp.appendingPathComponent("o"))
        let lines = config.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains(#"url = "https://api.test/search?q=1""#))
        XCTAssertTrue(lines.contains(#"request = "GET""#))
        XCTAssertTrue(lines.contains(#"data-binary = "@/tmp/x/body""#))
        XCTAssertTrue(lines.contains(#"header = "Authorization: Bearer secret""#))
        XCTAssertTrue(lines.contains(#"header = "Content-Type: application/json""#))
        XCTAssertFalse(lines.contains(#"header = "Content-Type:""#), "a declared Content-Type is kept")
        XCTAssertTrue(lines.contains("max-time = 30"))
        XCTAssertTrue(lines.contains("location") && lines.contains("compressed"))
    }

    func testNoDeclaredContentTypeSendsNone() {
        let tmp = URL(fileURLWithPath: "/tmp/x")
        let config = CurlTransport.config(for: request("GET", body: "{}"), body: tmp, headers: tmp, output: tmp)
        XCTAssertTrue(config.contains(#"header = "Content-Type:""#))
    }

    func testCertificateVerificationOffAddsInsecureOnlyThen() {
        let tmp = URL(fileURLWithPath: "/tmp/x")
        let on = CurlTransport.config(for: request("GET", body: "{}"), body: tmp, headers: tmp, output: tmp)
        let off = CurlTransport.config(for: request("GET", body: "{}"), body: tmp, headers: tmp, output: tmp,
                                       verifiesCertificates: false)
        XCTAssertFalse(on.split(separator: "\n").contains("insecure"))
        XCTAssertTrue(off.split(separator: "\n").contains("insecure"))
    }

    func testHeadersComeFromTheLastResponseBlock() {
        let dump = "HTTP/1.1 301 Moved Permanently\r\nLocation: https://b.test/\r\nX-First: 1\r\n\r\n"
            + "HTTP/1.1 100 Continue\r\n\r\n"
            + "HTTP/2 200\r\ncontent-type: application/json\r\nX-Last: two words\r\n\r\n"
        let headers = CurlTransport.lastHeaderBlock(dump)
        XCTAssertEqual(headers.map(\.name), ["content-type", "X-Last"])
        XCTAssertEqual(headers.last?.value, "two words")
        XCTAssertTrue(CurlTransport.lastHeaderBlock("").isEmpty)
    }

    func testErrorsInPlainWords() {
        XCTAssertEqual(CurlTransport.errorMessage(exit: 6, stderr: "curl: (6) Could not resolve host: nope.test\n"),
                       "Couldn't find the server: Could not resolve host: nope.test")
        XCTAssertEqual(CurlTransport.errorMessage(exit: 28, stderr: ""), "The request timed out (curl error 28)")
    }
}
