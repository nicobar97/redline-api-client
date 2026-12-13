import XCTest
@testable import ContractKit

final class ServerResolutionTests: XCTestCase {
    private func operation(serverURL: String) throws -> ApiOperation {
        let doc: JSONValue = [
            "openapi": "3.0.4",
            "info": ["title": "T", "version": "1"],
            "servers": [["url": .string(serverURL)]],
            "paths": ["/pet/findByStatus": ["get": ["responses": ["200": ["description": "ok"]]]]],
        ]
        return try Projector.project(doc).operations[0]
    }

    func testRelativeServerResolvesAgainstRetrievalURL() throws {
        // The real-world petstore case: servers[0].url == "/api/v3".
        let op = try operation(serverURL: "/api/v3")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            queryParameters: ["status": "available"],
            sourceRetrievalURL: "https://petstore3.swagger.io/api/v3/openapi.json"
        ))
        XCTAssertEqual(request.url?.absoluteString,
                       "https://petstore3.swagger.io/api/v3/pet/findByStatus?status=available")
    }

    func testRelativeServerWithoutRetrievalURLThrowsClearError() throws {
        let op = try operation(serverURL: "/api/v3")
        XCTAssertThrowsError(try RequestBuilder.build(operation: op, inputs: RuntimeInputs())) { error in
            guard case RequestBuilder.BuildError.unresolvedServer = error else {
                return XCTFail("expected unresolvedServer, got \(error)")
            }
            XCTAssertTrue(String(describing: error).contains("base URL"))
        }
    }

    func testAbsoluteServerPassesThrough() throws {
        let op = try operation(serverURL: "https://api.example.com/v2")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs())
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v2/pet/findByStatus")
    }

    func testProtocolRelativeServerResolves() throws {
        let op = try operation(serverURL: "//cdn.example.com/v1")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            sourceRetrievalURL: "https://example.com/spec.json"
        ))
        XCTAssertEqual(request.url?.absoluteString, "https://cdn.example.com/v1/pet/findByStatus")
    }

    func testRuntimeServerOverrideWins() throws {
        let op = try operation(serverURL: "https://contract.example.com")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            serverURL: "http://localhost:8080"
        ))
        XCTAssertEqual(request.url?.absoluteString, "http://localhost:8080/pet/findByStatus")
    }

    func testServerVariablesSubstituted() throws {
        let op = try operation(serverURL: "{{host}}/v1")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            variables: ["host": "https://api.example.com"]
        ))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v1/pet/findByStatus")
    }

    func testBaseURLOverrideViaOverlay() throws {
        let source: JSONValue = [
            "openapi": "3.0.4",
            "info": ["title": "T", "version": "1"],
            "servers": [["url": "/api/v3"]],
            "paths": ["/x": ["get": ["responses": ["200": ["description": "ok"]]]]],
        ]
        var author = OverlayAuthor(document: .empty(title: "T"))
        author.setUpdate(target: "$.servers[0].url", value: .string("https://staging.example.com/api/v3"),
                         description: "Base URL override")
        let (effective, report) = OverlayEngine.apply(author.document, to: source)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(effective["servers"]?[0]?["url"]?.stringValue, "https://staging.example.com/api/v3")
        // Source untouched.
        XCTAssertEqual(source["servers"]?[0]?["url"]?.stringValue, "/api/v3")

        let op = try Projector.project(effective).operations[0]
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs())
        XCTAssertEqual(request.url?.absoluteString, "https://staging.example.com/api/v3/x")
    }
}