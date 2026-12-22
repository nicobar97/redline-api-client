import XCTest
@testable import ContractKit

final class PostmanCollectionTests: XCTestCase {
    private let collection = """
    {
      "info": {"_postman_id": "x", "name": "Shop API",
               "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"},
      "auth": {"type": "bearer", "bearer": [{"key": "token", "value": "{{token}}", "type": "string"}]},
      "variable": [
        {"key": "baseUrl", "value": "https://api.shop.test"},
        {"key": "token", "value": "s3cr3t", "type": "secret"},
        {"key": "off", "value": "x", "disabled": true}
      ],
      "item": [
        {"name": "Users", "item": [
          {"name": "Get user", "request": {
            "method": "GET",
            "header": [{"key": "X-Trace", "value": "1"}, {"key": "X-Off", "value": "1", "disabled": true}],
            "url": {"raw": "{{baseUrl}}/users/:id?expand=all", "host": ["{{baseUrl}}"], "path": ["users", ":id"],
                    "query": [{"key": "expand", "value": "all"}], "variable": [{"key": "id", "value": "42"}]}
          }},
          {"name": "Create user", "request": {
            "method": "post",
            "body": {"mode": "raw", "raw": "{\\"name\\":\\"Ada\\"}", "options": {"raw": {"language": "json"}}},
            "url": "{{baseUrl}}/users"
          }}
        ]},
        {"name": "Public", "auth": {"type": "noauth"}, "item": [
          {"name": "Health", "request": {"method": "GET", "url": "{{baseUrl}}/health"}},
          {"name": "Login", "request": {
            "method": "POST",
            "auth": {"type": "basic", "basic": [{"key": "username", "value": "u"}, {"key": "password", "value": "p"}]},
            "body": {"mode": "urlencoded", "urlencoded": [{"key": "a", "value": "1 2"}, {"key": "b", "value": "x", "disabled": true}]},
            "url": {"protocol": "https", "host": ["auth", "shop", "test"], "path": ["login"]}
          }}
        ]},
        {"name": "Keyed", "request": {
          "method": "GET",
          "auth": {"type": "apikey", "apikey": [{"key": "key", "value": "k"}, {"key": "value", "value": "{{apiKey}}"}, {"key": "in", "value": "query"}]},
          "url": "{{baseUrl}}/search?q=1"
        }}
      ]
    }
    """

    private func parsed() throws -> PostmanCollection {
        try PostmanCollection.parse(Data(collection.utf8))
    }

    private func requests(_ items: [PostmanCollection.Item]) -> [PostmanCollection.Request] {
        items.flatMap { item -> [PostmanCollection.Request] in
            switch item {
            case .folder(_, let children): return requests(children)
            case .request(let r): return [r]
            }
        }
    }

    func testDetectsPostmanButNotOpenAPI() throws {
        XCTAssertTrue(PostmanCollection.isPostmanCollection(try JSONValue.parse(collection)))
        XCTAssertFalse(PostmanCollection.isPostmanCollection(["openapi": "3.1.0", "info": ["title": "x"], "paths": [:]]))
        XCTAssertThrowsError(try PostmanCollection.parse(Data("{\"openapi\":\"3.1.0\"}".utf8)))
    }

    func testParsesStructureVariablesAndAuthInheritance() throws {
        let c = try parsed()
        XCTAssertEqual(c.name, "Shop API")
        XCTAssertEqual(c.variables.map(\.key), ["baseUrl", "token"])
        XCTAssertEqual(c.variables.map(\.isSecret), [false, true])
        guard case .folder(let name, let children) = c.items[0] else { return XCTFail("folder") }
        XCTAssertEqual(name, "Users")
        XCTAssertEqual(children.count, 2)

        let all = requests(c.items)
        XCTAssertEqual(all.map(\.name), ["Get user", "Create user", "Health", "Login", "Keyed"])
        let get = all[0]
        XCTAssertEqual(get.url, "{{baseUrl}}/users/:id?expand=all")
        XCTAssertEqual(get.pathVariables, ["id": "42"])
        XCTAssertEqual(get.headers, ["X-Trace": "1"])
        guard case .bearer(let token)? = get.auth else { return XCTFail("inherited bearer") }
        XCTAssertEqual(token, "{{token}}")

        XCTAssertEqual(all[1].method, "POST")
        XCTAssertEqual(all[1].headers["Content-Type"], "application/json")
        XCTAssertNil(all[2].auth, "noauth folder clears inherited auth")
        guard case .basic(let u, let p)? = all[3].auth else { return XCTFail("basic") }
        XCTAssertEqual([u, p], ["u", "p"])
        XCTAssertEqual(all[3].url, "https://auth.shop.test/login")
        XCTAssertEqual(all[3].body, "a=1%202")
        XCTAssertEqual(all[3].headers["Content-Type"], "application/x-www-form-urlencoded")
        XCTAssertEqual(all[4].url, "{{baseUrl}}/search?q=1&k={{apiKey}}", "query API key kept in the URL")
    }

    func testRequestsConvertToCleanOperations() throws {
        let all = requests(try parsed().items)
        var author = OverlayAuthor(document: OverlayDocument(info: .init(title: "t", version: "1"), actions: []))
        for r in all {
            let converted = OperationDraftConverter.convert(name: r.name, method: r.method, url: r.url,
                                                            headers: r.headers, body: r.body, pathVariables: r.pathVariables)
            author.setCreatedOperation(converted.operation, method: converted.method, path: converted.path)
        }
        let (doc, report) = OverlayEngine.apply(author.document, to: WorkspaceSource.emptyDocument(title: "Shop API"))
        XCTAssertTrue(report.isClean)
        let ops = try Projector.project(doc).operations
        XCTAssertEqual(Set(ops.map(\.id)), ["GET /users/{id}", "POST /users", "GET /health", "POST /login", "GET /search"])
        let get = try XCTUnwrap(ops.first { $0.id == "GET /users/{id}" })
        XCTAssertEqual(get.parameters.first { $0.id == "path:id" }?.example, "42")
        let request = try RequestBuilder.build(operation: get, inputs: .init(variables: ["baseUrl": "https://api.shop.test"]))
        XCTAssertEqual(request.url?.absoluteString, "https://api.shop.test/users/42?expand=all")
    }

    // MARK: Requests that used to be sent wrong

    private func single(_ request: String, auth: String = "null") throws -> (PostmanCollection, PostmanCollection.Request) {
        let c = try PostmanCollection.parse(Data("""
        {"info": {"name": "P", "_postman_id": "x"}, "auth": \(auth), "variable": [{"key": "apikey_key", "value": "taken"}],
         "item": [{"name": "R", "request": \(request)}]}
        """.utf8))
        return (c, try XCTUnwrap(requests(c.items).first))
    }

    func testUrlencodedBodyKeepsVariablesAndEscapesSeparators() throws {
        let (_, r) = try single("""
        {"method": "POST", "url": "https://x.test", "body": {"mode": "urlencoded", "urlencoded": [
          {"key": "client", "value": "{{clientId}}"}, {"key": "p", "value": "a&b=c+d {{x y}}!"}]}}
        """)
        XCTAssertEqual(r.body, "client={{clientId}}&p=a%26b%3Dc%2Bd%20{{x y}}!")
    }

    func testUnsupportedAuthDoesNotSendTheCollectionsCredentials() throws {
        let parent = #"{"type": "bearer", "bearer": [{"key": "token", "value": "COLLECTION"}]}"#
        let (_, digest) = try single(#"{"url": "https://x.test", "auth": {"type": "digest", "digest": []}}"#, auth: parent)
        XCTAssertNil(digest.auth)
        XCTAssertEqual(digest.unsupportedAuth, "digest")
        let (_, oauth) = try single(#"{"url": "https://x.test", "auth": {"type": "oauth2", "oauth2": [{"key": "accessToken", "value": "MINE"}]}}"#, auth: parent)
        guard case .bearer("MINE")? = oauth.auth else { return XCTFail("\(String(describing: oauth.auth))") }
    }

    func testLiteralQueryApiKeyBecomesASecretVariable() throws {
        let auth = #"{"type": "apikey", "apikey": {"key": "key", "value": "S3CR&T", "in": "query"}}"#
        let (c, r) = try single(#"{"url": "https://x.test/a?b=1"}"#, auth: auth)
        XCTAssertEqual(r.url, "https://x.test/a?b=1&key={{apikey_key_2}}", "the name avoids the collection's own variables")
        XCTAssertEqual(c.variables.last, .init(key: "apikey_key_2", value: "S3CR&T", isSecret: true))
        XCTAssertEqual(c.variables.count, 2)
    }
}
