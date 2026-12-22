import Network
import XCTest
@testable import ContractKit

/// A tiny HTTP server on localhost: answers from `routes`, records request heads.
final class LocalServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var log: [String] = []
    private let respond: @Sendable (String) -> String
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var heads: [String] { lock.withLock { log } }
    /// The `Cookie` header of each request, in order (nil: none sent).
    var cookies: [String?] {
        heads.map { head in
            let lines = head.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("cookie:") }
            return lines.isEmpty ? nil : lines.map { String($0.dropFirst(8)) }.joined(separator: " | ")
        }
    }

    init(_ respond: @escaping @Sendable (String) -> String) throws {
        self.respond = respond
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, "")
        }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
    }

    deinit { listener.cancel() }

    private func read(_ connection: NWConnection, _ soFar: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data else { connection.cancel(); return }
            let text = soFar + String(decoding: data, as: UTF8.self)
            guard let end = text.range(of: "\r\n\r\n") else { self.read(connection, text); return }
            let head = String(text[..<end.lowerBound])
            self.lock.withLock { self.log.append(head) }
            let path = String(head.split(separator: " ")[1])
            connection.send(content: Data(self.respond(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    static func reply(_ status: String = "200 OK", _ headers: [String] = [], body: String = "ok") -> String {
        (["HTTP/1.1 \(status)"] + headers + ["Content-Length: \(body.utf8.count)", "Connection: close", "", body])
            .joined(separator: "\r\n")
    }
}

final class CookieTests: XCTestCase {
    private func request(_ url: String, own: [CookiePair] = [], jar: CookieJar? = nil, body: String? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpBody = body.map { Data($0.utf8) }
        RequestCookies(own: own, jar: jar).apply(to: &r, variables: ["v": "42"])
        return r
    }

    func testHeaderParsing() {
        XCTAssertEqual(CookiePair.parse(" a=1;b=x=y ; ;junk; c="),
                       [.init(name: "a", value: "1"), .init(name: "b", value: "x=y"), .init(name: "c", value: "")])
    }

    func testPrecedenceAndVariables() throws {
        let jar = CookieJar()
        let url = URL(string: "https://x.test/")!
        jar.store(HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "a=jar, b=jar, c=jar, d=jar"], for: url), for: url)
        var r = URLRequest(url: url)
        r.setValue("d=typed", forHTTPHeaderField: "Cookie")
        RequestCookies(own: [.init(name: "c", value: "{{v}}")], jar: jar)
            .apply(to: &r, declared: [.init(name: "b", value: "declared"), .init(name: "c", value: "declared")], variables: ["v": "own"])
        XCTAssertEqual(r.value(forHTTPHeaderField: "Cookie"), "a=jar; b=declared; c=own; d=typed")
    }

    func testDeclaredCookieParametersAreSent() throws {
        let doc = try JSONValue.parse(#"{"openapi":"3.1.0","info":{"title":"t","version":"1"},"servers":[{"url":"https://x.test"}],"paths":{"/a":{"get":{"parameters":[{"name":"sid","in":"cookie","example":"ex"},{"name":"n","in":"cookie","schema":{"default":1}}],"responses":{}}}}}"#)
        let op = try Projector.project(doc).operations[0]
        XCTAssertEqual(try RequestBuilder.build(operation: op, inputs: RuntimeInputs()).value(forHTTPHeaderField: "Cookie"), "sid=ex; n=1")
        var inputs = RuntimeInputs()
        inputs.cookieParameters = ["sid": "mine"]
        XCTAssertEqual(try RequestBuilder.build(operation: op, inputs: inputs).value(forHTTPHeaderField: "Cookie"), "sid=mine; n=1")
    }

    func testLoginRedirectStoresTheCookieAndSendsItOn() async throws {
        let server = try LocalServer { path in
            path == "/login" ? LocalServer.reply("302 Found", ["Location: /home", "Set-Cookie: sid=abc; Path=/; HttpOnly", "Set-Cookie: t=1; Expires=Wed, 21 Oct 2037 07:28:00 GMT"])
                : path == "/logout" ? LocalServer.reply("200 OK", ["Set-Cookie: sid=; Max-Age=0; Path=/"]) : LocalServer.reply()
        }
        let base = "http://127.0.0.1:\(server.port)"
        let jar = CookieJar()
        let own = [CookiePair(name: "mine", value: "{{v}}")]
        let result = await RequestExecutor.execute(request(base + "/login", own: own, jar: jar), jar: jar)
        XCTAssertEqual(result.statusCode, 200)
        XCTAssertEqual(result.url, base + "/home", "the final URL, not the one sent")
        XCTAssertEqual(result.cookies.map(\.name), ["sid", "t"])
        XCTAssertEqual(server.cookies, ["mine=42", "sid=abc; t=1; mine=42"])

        _ = await RequestExecutor.execute(request(base + "/logout", jar: jar), jar: jar)
        XCTAssertEqual(server.cookies.last, "sid=abc; t=1")
        XCTAssertEqual(jar.cookies.map(\.name), ["t"], "Max-Age=0 deletes")
    }

    func testOwnCookiesDoNotFollowARedirectToAnotherHost() async throws {
        let other = try LocalServer { _ in LocalServer.reply() }
        let target = "http://localhost:\(other.port)/x"
        let server = try LocalServer { _ in LocalServer.reply("302 Found", ["Location: \(target)", "Set-Cookie: s=1"]) }
        let jar = CookieJar()
        let start = "http://127.0.0.1:\(server.port)/"
        let result = await RequestExecutor.execute(request(start, own: [.init(name: "secret", value: "1")], jar: jar), jar: jar)
        XCTAssertEqual(result.url, target)
        XCTAssertEqual(server.cookies, ["secret=1"])
        XCTAssertEqual(other.cookies, [nil])
    }

    func testWithoutAJarNothingIsKept() async throws {
        let server = try LocalServer { _ in LocalServer.reply("200 OK", ["Set-Cookie: s=1", "Cache-Control: max-age=600"]) }
        let url = "http://127.0.0.1:\(server.port)/"
        for _ in 0..<2 { _ = await RequestExecutor.execute(request(url, own: [.init(name: "a", value: "1")])) }
        XCTAssertEqual(server.cookies, ["a=1", "a=1"], "two sends reach the server (no cache), no cookie leaks in")
    }

    func testGetWithABodyKeepsCookiesToo() async throws {
        let server = try LocalServer { $0 == "/a" ? LocalServer.reply("302 Found", ["Location: /b", "Set-Cookie: one=1"])
            : LocalServer.reply("200 OK", ["Set-Cookie: two=2"]) }
        let jar = CookieJar()
        let base = "http://127.0.0.1:\(server.port)"
        let result = await RequestExecutor.execute(request(base + "/a", own: [.init(name: "o", value: "1")], jar: jar, body: "{}"), jar: jar)
        XCTAssertEqual(result.url, base + "/b")
        XCTAssertEqual(server.cookies.first, "o=1")
        XCTAssertEqual(Set(jar.cookies.map(\.name)), ["one", "two"])
    }

    func testArchiveRoundTripAndForeignDomainRefused() {
        let jar = CookieJar()
        let url = URL(string: "https://api.x.test/v1/")!
        let set = { (value: String) in jar.store(HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": value], for: url), for: url) }
        set("a=1; Domain=x.test; Path=/; Secure; HttpOnly")
        set("p=2; Path=/v1")
        set("evil=1; Domain=other.test")
        let copy = CookieJar(archive: jar.archived())
        XCTAssertEqual(copy.cookies.map(\.name).sorted(), ["a", "p"])
        XCTAssertEqual(copy.cookies(for: url).map(\.name), ["p", "a"])
        XCTAssertEqual(copy.cookies(for: URL(string: "http://www.x.test/")!).map(\.name), [], "Secure stays off HTTP")
        XCTAssertTrue(copy.cookies(for: URL(string: "https://www.x.test/")!).first?.isHTTPOnly == true)
        XCTAssertTrue(CookieJar(archive: "garbage").cookies.isEmpty)
    }

    func testConverterKeepsCookiesOutOfTheOperation() {
        let result = OperationDraftConverter.convert(name: "n", method: "GET", url: "https://x.test/a",
                                                     headers: ["cookie": "sid=1; b=2", "X-A": "1"], body: nil)
        XCTAssertEqual(result.cookies, [.init(name: "sid", value: "1"), .init(name: "b", value: "2")])
        XCTAssertFalse(JSONValue.object(result.operation).serialized().contains("sid"))
    }
}

final class RequestBuildingFixTests: XCTestCase {
    private func operation(_ extra: String = "", server: String = "https://x.test") throws -> ApiOperation {
        try Projector.project(try JSONValue.parse(#"{"openapi":"3.1.0","info":{"title":"t","version":"1"},"servers":[{"url":"\#(server)"}],"paths":{"/a":{"post":{\#(extra)"responses":{}}}}}"#)).operations[0]
    }

    func testVariablesResolveInOnePassWhateverTheOrder() {
        let vars = ["base": "https://{{host}}/v1", "host": "h.test", "loop": "{{loop}}x", "x": "1"]
        for _ in 0..<20 {
            XCTAssertEqual(RequestBuilder.substitute("{{base}}/{{ host }}/{{nope}}", variables: vars), "https://h.test/v1/h.test/{{nope}}")
        }
        XCTAssertEqual(RequestBuilder.substitute("{{loop}}", variables: vars), "{{loop}}x")
        XCTAssertEqual(RequestBuilder.substitute(#"{"o":{"id":{{x}}}} {{{x}}}"#, variables: vars), #"{"o":{"id":1}} {1}"#)
    }

    func testPlusInAQueryValueAndServerQueryAreKept() throws {
        var inputs = RuntimeInputs()
        inputs.queryParameters = ["at": "10:00+02:00"]
        let url = try RequestBuilder.build(operation: operation(), inputs: inputs).url!.absoluteString
        XCTAssertEqual(url, "https://x.test/a?at=10:00%2B02:00")
    }

    func testArrayValuesWithCommasStayWhole() throws {
        let op = try operation(#""parameters":[{"name":"q","in":"query","schema":{"type":"array"},"example":["a,b","c"]}],"#)
        let url = try RequestBuilder.build(operation: op, inputs: RuntimeInputs()).url!.absoluteString
        XCTAssertEqual(url, "https://x.test/a?q=a,b&q=c")
    }

    func testRemoveFalseIsTheDefaultAndKept() throws {
        let text = #"{"overlay":"1.2.0","info":{"title":"t","version":"1"},"actions":[{"target":"$.info","remove":false,"update":{"x":1}}]}"#
        let overlay = try OverlayDocument.parseJSON(text)
        let (document, _) = OverlayEngine.apply(overlay, to: ["info": ["title": "a"]])
        XCTAssertEqual(document["info"]?["x"], 1)
        XCTAssertTrue(overlay.serializedJSON().contains("\"remove\""))
        XCTAssertThrowsError(try OverlayDocument.parseJSON(text.replacingOccurrences(of: "false", with: "\"no\"")))
    }

    func testRepeatedQueryKeysAreSavedAndSentRepeated() throws {
        let op = try operation()
        var patch = OperationPatch()
        patch.addedParameters[.init(location: "query", name: "tag")] = "a,b"
        patch.repeatedQuery["tag"] = ["a", "b"]
        for created in [true, false] {
            var author = OverlayAuthor(document: .empty(title: "t"))
            let raw = op.raw.objectValue!
            if created { author.setCreatedOperation(raw, method: "POST", path: "/a") }
            author.apply(patch, method: "POST", path: "/a", effective: raw, source: created ? nil : raw)
            let source: JSONValue = ["openapi": "3.1.0", "info": ["title": "t", "version": "1"], "servers": [["url": "https://x.test"]],
                                     "paths": created ? [:] : ["/a": ["post": op.raw]]]
            let saved = try Projector.project(OverlayEngine.apply(author.document, to: source).document).operations[0]
            XCTAssertEqual(try RequestBuilder.build(operation: saved, inputs: RuntimeInputs()).url!.absoluteString, "https://x.test/a?tag=a&tag=b")
        }
    }

    func testEditedURLKeepsTheContractsHeaders() throws {
        let op = try operation(#""parameters":[{"name":"X-Tenant","in":"header","example":"acme"}],"#)
        let r = try RequestBuilder.complete(url: URL(string: "https://y.test/b")!, method: "POST", operation: op, inputs: RuntimeInputs(), auth: .none)
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Tenant"), "acme")
    }

    func testMultipartIsEncoded() throws {
        var inputs = RuntimeInputs()
        inputs.contentType = "multipart/form-data"
        inputs.body = #"{"a":"1","b":["x","y"]}"#
        let r = try RequestBuilder.build(operation: operation(), inputs: inputs)
        let type = try XCTUnwrap(r.value(forHTTPHeaderField: "Content-Type"))
        let boundary = try XCTUnwrap(type.components(separatedBy: "boundary=").last)
        let body = String(decoding: r.httpBody ?? Data(), as: UTF8.self)
        XCTAssertEqual(body.components(separatedBy: "--\(boundary)\r\n").count, 4)
        XCTAssertTrue(body.contains("name=\"a\"\r\n\r\n1\r\n") && body.hasSuffix("--\(boundary)--\r\n"))
    }
}
