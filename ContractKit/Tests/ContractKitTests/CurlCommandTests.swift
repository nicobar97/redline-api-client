import XCTest
@testable import ContractKit

final class CurlCommandTests: XCTestCase {
    private func parse(_ s: String) throws -> ClientData.DraftRequest { try CurlRequestParser.parse(s) }

    func testCookieOptionInEveryForm() throws {
        for command in ["curl -b 'a=1; b=2' https://x.test/p", "curl --cookie 'a=1; b=2' https://x.test/p",
                        "curl -ba=1 -b b=2 https://x.test/p", "curl -H 'Cookie: a=1' -b 'b=2' https://x.test/p"] {
            XCTAssertEqual(try parse(command).headers["Cookie"], "a=1; b=2", command)
        }
        XCTAssertEqual(try parse("curl -b 'a=1' -b 'a=2' https://x.test").headers["Cookie"], "a=2")
        XCTAssertEqual(try parse("curl -b 't=ab==' https://x.test").headers["Cookie"], "t=ab==")
        XCTAssertThrowsError(try parse("curl -b cookies.txt https://x.test")) {
            XCTAssertEqual($0 as? CurlRequestParser.ParseError, .fileNotSupported("-b"))
        }
    }

    func testLineContinuations() throws {
        let r = try parse("curl \\\n'https://x.test/a' \\\n-H 'X-A: 1' \\\r\n  --data-raw '{\"a\":1}'")
        XCTAssertEqual(r.url, "https://x.test/a")
        XCTAssertEqual(r.headers["X-A"], "1")
        XCTAssertEqual(r.body, "{\"a\":1}")
        XCTAssertEqual(r.method, "POST")
    }

    func testQuoting() throws {
        XCTAssertEqual(try parse(#"curl https://x.test -d "{\"a\":\"l\n\"}""#).body, #"{"a":"l\n"}"#)
        XCTAssertEqual(try parse(#"curl https://x.test --data-raw $'{"a":"it\'s \u00e9\u0021 \ud83d\ude00"}'"#).body,
                       #"{"a":"it's é! 😀"}"#)
        XCTAssertEqual(try parse(#"curl https://x.test -d 'it'\''s'"#).body, "it's")
        let empty = try parse("curl --data-raw '' https://x.test/z")
        XCTAssertEqual(empty.url, "https://x.test/z")
        XCTAssertEqual(empty.method, "POST")
        XCTAssertThrowsError(try parse("curl 'https://x.test"))
    }

    func testDataJoinsGoesToTheQueryAndIsLabelled() throws {
        let form = try parse("curl https://x.test -d a=1 -d b=2 --data-urlencode 'c=x y&z'")
        XCTAssertEqual(form.body, "a=1&b=2&c=x%20y%26z")
        XCTAssertEqual(form.headers["Content-Type"], "application/x-www-form-urlencoded")
        let get = try parse("curl -G 'https://x.test/s?q=0#f' -d a=1 --data-urlencode 'b=x y'")
        XCTAssertEqual(get.url, "https://x.test/s?q=0&a=1&b=x%20y#f")
        XCTAssertNil(get.body)
        XCTAssertEqual(get.method, "GET")
        XCTAssertEqual(try parse("curl https://x.test -d '{\"a\":1}'").headers["Content-Type"], "application/json")
        let json = try parse("curl --json '{\"a\":1}' https://x.test")
        XCTAssertEqual(json.headers["Accept"], "application/json")
        let multipart = try parse("curl -F a=1 -F 'b=two words' https://x.test")
        XCTAssertEqual(multipart.headers["Content-Type"], "multipart/form-data")
        XCTAssertEqual(try JSONValue.parse(multipart.body ?? ""), ["a": "1", "b": "two words"])
    }

    func testCombinedAttachedAndIgnoredOptions() throws {
        let r = try parse("curl -sSL -XPUT -o out.json --max-time 5 -A agent -u me:pw x.test/a")
        XCTAssertEqual(r.method, "PUT")
        XCTAssertEqual(r.url, "http://x.test/a")
        XCTAssertEqual(r.headers["User-Agent"], "agent")
        XCTAssertEqual(r.headers["Authorization"], "Basic " + Data("me:pw".utf8).base64EncodedString())
        XCTAssertThrowsError(try parse("curl --frobnicate https://x.test"))
        XCTAssertThrowsError(try parse("curl -d @body.json https://x.test"))
        XCTAssertThrowsError(try parse("curl ftp://x.test"))
        XCTAssertEqual(try parse("curl '{{host}}/v1/a'").url, "{{host}}/v1/a")
    }
}
