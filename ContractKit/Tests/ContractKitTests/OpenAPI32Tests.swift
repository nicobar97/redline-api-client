import XCTest
@testable import ContractKit

/// OpenAPI 3.2: the `query` method, `additionalOperations`, `$ref` media types,
/// `dataValue` examples and `querystring` parameters.
final class OpenAPI32Tests: XCTestCase {
    let document = """
    openapi: 3.2.0
    info: { title: Files, version: "1" }
    servers: [{ url: "https://api.example.com" }]
    paths:
      /files:
        get:
          operationId: listFiles
          responses: { "200": { description: ok } }
        query:
          operationId: searchFiles
          requestBody:
            content:
              application/json: { $ref: "#/components/mediaTypes/Search" }
          responses: { "200": { description: ok } }
        additionalOperations:
          COPY:
            operationId: copyFiles
            responses: { "201": { description: copied } }
          POST:
            operationId: shadowed
            responses: { "200": { description: ignored } }
      /search:
        get:
          parameters:
            - name: filter
              in: querystring
              content: { application/x-www-form-urlencoded: { schema: { type: object } } }
          responses: { "200": { description: ok } }
    components:
      mediaTypes:
        Search:
          schema: { type: object }
          examples:
            simple: { dataValue: { name: report } }
    """

    var source: JSONValue { try! YAMLBridge.parse(document) }

    func testProjects32WithQueryAndCustomMethods() throws {
        let projection = try Projector.project(source)
        XCTAssertEqual(projection.openapiVersion, "3.2.0")
        let ids = projection.operations.map(\.id)
        XCTAssertEqual(ids, ["GET /files", "QUERY /files", "COPY /files", "GET /search"])
        let copy = try XCTUnwrap(projection.operations.first { $0.operationId == "copyFiles" })
        XCTAssertEqual(copy.method, "COPY")
        XCTAssertFalse(projection.operations.contains { $0.operationId == "shadowed" })
        XCTAssertTrue(projection.diagnostics.contains { $0.contains("additionalOperations['POST']") })
        // Only 3.0 / 3.1 documents get the "needs 3.2" diagnostic.
        XCTAssertFalse(projection.diagnostics.contains { $0.contains("needs OpenAPI 3.2") })
    }

    func testMediaTypeRefIsResolvedAndDataValueRead() throws {
        let projection = try Projector.project(source)
        let query = try XCTUnwrap(projection.operations.first { $0.method == "QUERY" })
        let media = try XCTUnwrap(query.requestBody?.content.first?.value)
        XCTAssertEqual(media["schema"]?["type"], "object")
        let example = try XCTUnwrap(media["examples"]?["simple"])
        XCTAssertEqual(ExampleValue.of(example)?["name"], "report")
        XCTAssertEqual(ExampleValue.of(["serializedValue": #"{"a":1}"#])?["a"], 1)
        XCTAssertEqual(ExampleValue.of(["serializedValue": "a=1&b=2"]), "a=1&b=2")
    }

    func testQuerystringParameterIsReported() throws {
        let projection = try Projector.project(source)
        XCTAssertTrue(projection.diagnostics.contains { $0.contains("GET /search") && $0.contains("'filter'") })
    }

    func testOlderDocumentsStillProjectQueryButSayItNeeds32() throws {
        var doc = source
        doc.setValue(at: [.key("openapi")], to: "3.1.0")
        let projection = try Projector.project(doc)
        XCTAssertTrue(projection.operations.contains { $0.id == "QUERY /files" })
        XCTAssertTrue(projection.diagnostics.contains { $0.contains("QUERY /files needs OpenAPI 3.2") })
        XCTAssertTrue(projection.diagnostics.contains { $0.contains("COPY /files needs OpenAPI 3.2") })
        doc.setValue(at: [.key("openapi")], to: "3.3.0")
        XCTAssertThrowsError(try Projector.project(doc))
    }

    func testOperationLocation() {
        XCTAssertEqual(OperationLocation.keyPath(method: "QUERY", path: "/f"), ["paths", "/f", "query"])
        XCTAssertEqual(OperationLocation.keyPath(method: "COPY", path: "/f"),
                       ["paths", "/f", "additionalOperations", "COPY"])
        XCTAssertEqual(OperationLocation.wireMethod("get"), "GET")
        XCTAssertEqual(OperationLocation.wireMethod("PropFind"), "PropFind")
        XCTAssertEqual(OverlayAuthor.operationTarget(method: "COPY", path: "/files"),
                       "$.paths['/files'].additionalOperations['COPY']")
        XCTAssertEqual(OverlayAuthor.operationTarget(method: "QUERY", path: "/files"), "$.paths['/files'].query")
    }

    func testOverlayOnCustomOperationAppliesAndReconcilesIntact() throws {
        var author = OverlayAuthor(document: OverlayDocument(info: .init(title: "T", version: "1"), actions: []))
        author.setUpdate(target: OverlayAuthor.operationPropertyTarget(method: "COPY", path: "/files", property: []),
                         value: ["summary": "Copy files"])
        let (effective, report) = OverlayEngine.apply(author.document, to: source)
        XCTAssertTrue(report.orphanedActions.isEmpty)
        let copy = try XCTUnwrap(try Projector.project(effective).operations.first { $0.method == "COPY" })
        XCTAssertEqual(copy.summary, "Copy files")

        let reconciliation = Reconciler.reconcile(overlay: author.document, oldSource: source, newSource: source)
        XCTAssertEqual(reconciliation.actions.first?.status, .intact)
        XCTAssertEqual(reconciliation.actions.first?.identity, .operation(method: "COPY", path: "/files"))
        XCTAssertEqual(Reconciler.identity(ofTarget: "$.paths['/files'].additionalOperations['COPY'].parameters[?@.name == 'x' && @.in == 'query']"),
                       .parameter(method: "COPY", path: "/files", location: "query", name: "x"))
    }

    func testRemovedCustomOperationIsDiffed() {
        var new = source
        new.removeValue(at: [.key("paths"), .key("/files"), .key("additionalOperations"), .key("COPY")])
        XCTAssertEqual(Reconciler.diff(old: source, new: new).removedOperations, [.init(method: "COPY", path: "/files")])
    }

    func testCreatedCustomOperationNestsUnderAdditionalOperations() throws {
        var author = OverlayAuthor(document: OverlayDocument(info: .init(title: "T", version: "1"), actions: []))
        author.setCreatedOperation(["summary": "Lock"], method: "LOCK", path: "/files")
        author.setCreatedOperation(["summary": "Search"], method: "QUERY", path: "/files")
        XCTAssertEqual(author.createdOperation(method: "LOCK", path: "/files")?["summary"], "Lock")
        let (effective, _) = OverlayEngine.apply(author.document, to: source)
        XCTAssertEqual(effective.value(atKeyPath: ["paths", "/files", "additionalOperations", "LOCK", "summary"]), "Lock")
        // The source's own custom operations survive the merge.
        XCTAssertNotNil(effective.value(atKeyPath: ["paths", "/files", "additionalOperations", "COPY"]))
        XCTAssertNil(effective.value(atKeyPath: ["paths", "/files", "lock"]))

        author.removeCreatedOperation(method: "LOCK", path: "/files")
        XCTAssertNil(author.createdOperation(method: "LOCK", path: "/files"))
        XCTAssertNotNil(author.createdOperation(method: "QUERY", path: "/files"))
    }

    func testBuildSendsWireMethod() throws {
        let projection = try Projector.project(source)
        let copy = try XCTUnwrap(projection.operations.first { $0.method == "COPY" })
        XCTAssertEqual(try RequestBuilder.build(operation: copy, inputs: RuntimeInputs()).httpMethod, "COPY")
        let query = try XCTUnwrap(projection.operations.first { $0.method == "QUERY" })
        var inputs = RuntimeInputs()
        inputs.body = #"{"name":"report"}"#
        let request = try RequestBuilder.build(operation: query, inputs: inputs)
        XCTAssertEqual(request.httpMethod, "QUERY")
        XCTAssertEqual(request.httpBody, Data(#"{"name":"report"}"#.utf8))
    }
}
