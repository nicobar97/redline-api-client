import XCTest
@testable import ContractKit

final class PathSyntaxTests: XCTestCase {
    func testBraceNames() {
        XCTAssertEqual(PathSyntax.braceParameterNames(in: "/a/{id}/b/{name}"), ["id", "name"])
        XCTAssertEqual(PathSyntax.braceParameterNames(in: "/static/path"), [])
    }

    func testColonNames() {
        XCTAssertEqual(PathSyntax.colonParameterNames(in: "/users/:userId/posts/:postId"), ["userId", "postId"])
        XCTAssertEqual(PathSyntax.colonParameterNames(in: "/users/:id"), ["id"])
        // A colon mid-segment is not a Postman path param.
        XCTAssertEqual(PathSyntax.colonParameterNames(in: "/a/b:c"), [])
        XCTAssertEqual(PathSyntax.colonParameterNames(in: "/static"), [])
    }

    func testCombinedNames() {
        XCTAssertEqual(PathSyntax.parameterNames(in: "/a/{id}/b/:name"), ["id", "name"])
        XCTAssertEqual(PathSyntax.parameterNames(in: "/a/{id}/:id"), ["id"]) // dedup
    }

    func testColonReplacementRespectsBoundaries() {
        XCTAssertEqual(PathSyntax.replacingColonParameter("id", with: "7", in: "/a/:id/:idLong"),
                       "/a/7/:idLong")
    }
}

final class CollectionParameterizationTests: XCTestCase {
    private func project(_ doc: JSONValue) throws -> ApiProjection {
        try Projector.project(doc)
    }

    private func operation(path: String, parameters: [JSONValue] = []) throws -> ApiOperation {
        let doc: JSONValue = [
            "openapi": "3.1.0",
            "info": ["title": "T", "version": "1"],
            "servers": [["url": "https://api.example.com"]],
            "paths": [path: ["get": ["parameters": .array(parameters), "responses": ["200": ["description": "ok"]]]]],
        ]
        return try project(doc).operations[0]
    }

    func testColonPathParamFromRuntime() throws {
        let op = try operation(path: "/users/:userId")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(pathParameters: ["userId": "42"]))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/users/42")
    }

    func testColonPathParamFromVariable() throws {
        let op = try operation(path: "/users/:userId")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(variables: ["userId": "7"]))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/users/7")
    }

    func testDeclaredParamWorksInBothSyntaxes() throws {
        let param: JSONValue = ["name": "id", "in": "path", "required": true, "schema": ["type": "string"]]
        let brace = try operation(path: "/x/{id}", parameters: [param])
        let colon = try operation(path: "/x/:id", parameters: [param])
        let inputs = RuntimeInputs(pathParameters: ["id": "9"])
        XCTAssertEqual(try RequestBuilder.build(operation: brace, inputs: inputs).url?.absoluteString,
                       "https://api.example.com/x/9")
        XCTAssertEqual(try RequestBuilder.build(operation: colon, inputs: inputs).url?.absoluteString,
                       "https://api.example.com/x/9")
    }

    func testUndeclaredBraceParamFromRuntime() throws {
        let op = try operation(path: "/x/{id}")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(pathParameters: ["id": "5"]))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/x/5")
    }

    func testMissingPathParamStillThrows() throws {
        let op = try operation(path: "/users/:userId")
        XCTAssertThrowsError(try RequestBuilder.build(operation: op, inputs: RuntimeInputs()))
    }

    func testVariablesSubstituteInQueryAndServer() throws {
        let op = try operation(path: "/search")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            serverURL: "{{baseUrl}}",
            queryParameters: ["q": "{{term}}"],
            variables: ["baseUrl": "https://api.example.com", "term": "payments"]
        ))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/search?q=payments")
    }

    func testPathParamValueCanItselfBeAVariable() throws {
        let op = try operation(path: "/users/:userId")
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            pathParameters: ["userId": "{{currentUserId}}"],
            variables: ["currentUserId": "me"]
        ))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/users/me")
    }

    func testCollectionVariablesPersistAndLegacyDecodes() throws {
        // Legacy workspace.json (no variables fields) must still decode.
        let legacy = """
        {"collections":[{"id":"c1","name":"Payments","items":[]}],"environments":[],"preferences":{}}
        """
        let decoded = try JSONDecoder.contractDecoder.decode(ClientData.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.collections[0].variables, [:])
        XCTAssertEqual(decoded.collections[0].secretVariableNames, [])

        // New fields round-trip.
        var data = decoded
        data.collections[0].variables = ["baseUrl": "https://api.example.com"]
        data.collections[0].secretVariableNames = ["token"]
        let redecoded = try JSONDecoder.contractDecoder.decode(ClientData.self, from: JSONEncoder.contractEncoder.encode(data))
        XCTAssertEqual(redecoded, data)
    }
}