import XCTest
@testable import ContractKit

final class OperationAuthoringTests: XCTestCase {
    private func effective(_ source: JSONValue, _ author: OverlayAuthor) -> (JSONValue, OverlayEngine.ApplicationReport) {
        OverlayEngine.apply(author.document, to: source)
    }

    private func op(_ doc: JSONValue, _ method: String, _ path: String) throws -> ApiOperation {
        let projection = try Projector.project(doc)
        return try XCTUnwrap(projection.operations.first { $0.method.lowercased() == method.lowercased() && $0.path == path })
    }

    private var emptyAuthor: OverlayAuthor {
        OverlayAuthor(document: OverlayDocument(info: .init(title: "t", version: "1"), actions: []))
    }

    // MARK: URL splitting

    func testParsesVariableHostAndQuery() {
        let parts = RequestURLParts.parse("{{baseUrl}}/v1/items/{id}?limit=10&q=a%20b#frag")
        XCTAssertEqual(parts.server, "{{baseUrl}}")
        XCTAssertEqual(parts.path, "/v1/items/{id}")
        XCTAssertEqual(parts.query, [.init(name: "limit", value: "10"), .init(name: "q", value: "a b")])
    }

    func testParsesSchemeHostAndBareHost() {
        XCTAssertEqual(RequestURLParts.parse("https://{{host}}/x").server, "https://{{host}}")
        XCTAssertEqual(RequestURLParts.parse("https://{{host}}/x").path, "/x")
        XCTAssertEqual(RequestURLParts.parse("api.example.com").path, "/")
        XCTAssertEqual(RequestURLParts.parse("api.example.com").server, "api.example.com")
        XCTAssertNil(RequestURLParts.parse("/only/path").server)
    }

    // MARK: Path syntax

    func testDoubleBracesAreNotPathParameters() {
        XCTAssertEqual(PathSyntax.braceParameterNames(in: "/{{tenant}}/items/{id}"), ["id"])
        XCTAssertEqual(PathSyntax.replacingBraceParameter("tenant", with: "X", in: "/{{tenant}}/{tenant}"), "/{{tenant}}/X")
    }

    // MARK: Workspace-created operations

    func testCreatedOperationInEmptySourceAppliesCleanAndBuilds() throws {
        let source = WorkspaceSource.emptyDocument(title: "My Requests")
        XCTAssertTrue(WorkspaceSource.isWorkspaceDocument(source))
        let converted = OperationDraftConverter.convert(
            name: "Profile", method: "get", url: "https://{{host}}/v1/profile?expand=all",
            headers: ["Authorization": "Bearer {{token}}", "X-Trace": "abc", "Content-Type": "application/json"],
            body: nil)
        XCTAssertEqual(converted.authorization, "Bearer {{token}}")
        var author = emptyAuthor
        author.setCreatedOperation(converted.operation, method: converted.method, path: converted.path)

        let (doc, report) = effective(source, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        let operation = try op(doc, "GET", "/v1/profile")
        XCTAssertEqual(operation.summary, "Profile")
        XCTAssertEqual(Set(operation.parameters.map(\.id)), ["query:expand", "header:X-Trace"])
        XCTAssertNil(operation.parameters.first { $0.name.lowercased() == "authorization" })

        let request = try RequestBuilder.build(operation: operation, inputs: .init(variables: ["host": "api.test"]))
        XCTAssertEqual(request.url?.absoluteString, "https://api.test/v1/profile?expand=all")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Trace"), "abc")
    }

    func testSecondCreatedOperationOnSamePathKeepsTheFirst() throws {
        var author = emptyAuthor
        author.setCreatedOperation(["summary": "A", "responses": [:]], method: "get", path: "/a")
        author.setCreatedOperation(["summary": "B", "responses": [:]], method: "post", path: "/a")
        author.setCreatedOperation(["summary": "C", "responses": [:]], method: "get", path: "/c")
        XCTAssertEqual(author.document.actions.count, 2, "one action per path")
        let (doc, report) = effective(WorkspaceSource.emptyDocument(title: "t"), author)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(try Projector.project(doc).operations.count, 3)

        author.removeCreatedOperation(method: "get", path: "/a")
        author.removeCreatedOperation(method: "post", path: "/a")
        author.removeCreatedOperation(method: "get", path: "/c")
        XCTAssertTrue(author.document.actions.isEmpty)
    }

    func testPatchingCreatedOperationReplacesValuesWithoutDuplicates() throws {
        var author = emptyAuthor
        author.setCreatedOperation(["summary": "A", "responses": [:]], method: "get", path: "/a")
        var patch = OperationPatch()
        patch.server = .set("https://one.test")
        patch.addedParameters[.init(location: "header", name: "X-Key")] = "1"
        patch.body = ("application/json", ["a": 1])

        for _ in 0..<2 {
            let (doc, _) = effective(WorkspaceSource.emptyDocument(title: "t"), author)
            author.apply(patch, method: "get", path: "/a", effective: try op(doc, "get", "/a").raw.objectValue!, source: nil)
            patch.server = .set("https://two.test")
            patch.addedParameters[.init(location: "header", name: "X-Key")] = "2"
        }
        let (doc, report) = effective(WorkspaceSource.emptyDocument(title: "t"), author)
        XCTAssertTrue(report.isClean)
        let operation = try op(doc, "get", "/a")
        XCTAssertEqual(operation.servers.count, 1)
        XCTAssertEqual(operation.servers.first?["url"]?.stringValue, "https://two.test")
        XCTAssertEqual(operation.parameters.filter { $0.name == "X-Key" }.map(\.example), ["2"])
    }

    // MARK: Provider operations

    private let providerSource: JSONValue = [
        "openapi": "3.1.0",
        "info": ["title": "P", "version": "1"],
        "servers": [["url": "https://prod.test"]],
        "paths": [
            "/bare": ["get": ["responses": ["200": ["description": "ok"]]]],
            "/full": ["post": [
                "servers": [["url": "https://op.test"]],
                "parameters": [["name": "q", "in": "query", "schema": ["type": "string"], "example": "x"]],
                "requestBody": ["content": ["application/json": ["example": ["old": true, "keep": 1]]]],
                "responses": ["200": ["description": "ok"]],
            ]],
        ],
    ]

    private func sourceOp(_ method: String, _ path: String) -> JSONObject? {
        providerSource.value(atKeyPath: ["paths", path, method])?.objectValue
    }

    func testSchemaOnlyBodySavedTwiceStaysClean() throws {
        let source: JSONValue = [
            "openapi": "3.1.0", "info": ["title": "P", "version": "1"],
            "paths": ["/s": ["post": [
                "requestBody": ["content": ["application/json": ["schema": ["type": "object"]]]],
                "responses": ["200": ["description": "ok"]],
            ]]],
        ]
        var author = emptyAuthor
        for value in ["one", "two"] {
            let (doc, _) = OverlayEngine.apply(author.document, to: source)
            var patch = OperationPatch()
            patch.body = ("application/json", ["v": .string(value)])
            author.apply(patch, method: "post", path: "/s", effective: try op(doc, "post", "/s").raw.objectValue!,
                         source: source.value(atKeyPath: ["paths", "/s", "post"])?.objectValue)
        }
        let (doc, report) = OverlayEngine.apply(author.document, to: source)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        XCTAssertEqual(try op(doc, "post", "/s").requestBody?.content.first?.value["example"], ["v": "two"])
        XCTAssertNotNil(try op(doc, "post", "/s").requestBody?.content.first?.value["schema"])
    }

    func testEditingThenRemovingAnAddedProviderHeaderLeavesNoTrace() throws {
        var author = emptyAuthor
        let key = OperationPatch.ParameterKey(location: "header", name: "X-A")
        for step in 0..<3 {
            let (doc, _) = effective(providerSource, author)
            var patch = OperationPatch()
            switch step {
            case 0: patch.addedParameters[key] = "1"
            case 1: patch.parameterExamples[key] = "2"
            default: patch.removedParameters = [key]
            }
            author.apply(patch, method: "get", path: "/bare", effective: try op(doc, "get", "/bare").raw.objectValue!,
                         source: sourceOp("get", "/bare"))
            if step == 1 {
                let (afterEdit, report) = effective(providerSource, author)
                XCTAssertTrue(report.isClean)
                XCTAssertEqual(try op(afterEdit, "get", "/bare").parameters.first?.example, "2")
            }
        }
        XCTAssertTrue(author.document.actions.isEmpty, "\(author.document.actions)")
    }

    func testAddingHeaderToOperationWithoutParametersDoesNotOrphan() throws {
        var author = emptyAuthor
        for _ in 0..<2 {
            let (doc, _) = effective(providerSource, author)
            var patch = OperationPatch()
            patch.addedParameters[.init(location: "header", name: "X-Tenant")] = "acme"
            patch.server = .set("https://staging.test")
            patch.body = ("application/json", ["hello": "world"])
            author.apply(patch, method: "get", path: "/bare", effective: try op(doc, "get", "/bare").raw.objectValue!,
                         source: sourceOp("get", "/bare"))
        }
        let (doc, report) = effective(providerSource, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        let operation = try op(doc, "get", "/bare")
        XCTAssertEqual(operation.parameters.map(\.id), ["header:X-Tenant"])
        XCTAssertEqual(operation.servers.map { $0["url"]?.stringValue }, ["https://staging.test"])
        XCTAssertEqual(operation.requestBody?.content.first?.value["example"], ["hello": "world"])
    }

    func testEditingExistingProviderMembersReplacesInPlace() throws {
        var author = emptyAuthor
        for value in ["first", "second"] {
            let (doc, _) = effective(providerSource, author)
            var patch = OperationPatch()
            patch.server = .set("https://\(value).test")
            patch.addedParameters[.init(location: "query", name: "q")] = value
            patch.addedParameters[.init(location: "header", name: "X-New")] = value
            patch.body = ("application/json", ["new": .string(value)])
            author.apply(patch, method: "post", path: "/full", effective: try op(doc, "post", "/full").raw.objectValue!,
                         source: sourceOp("post", "/full"))
        }
        let (doc, report) = effective(providerSource, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        let operation = try op(doc, "post", "/full")
        XCTAssertEqual(operation.servers.map { $0["url"]?.stringValue }, ["https://second.test"])
        XCTAssertEqual(operation.parameters.map(\.id), ["query:q", "header:X-New"])
        XCTAssertEqual(operation.parameters.first?.example, "second")
        XCTAssertEqual(operation.parameters.last?.example, "second")
        XCTAssertEqual(operation.requestBody?.content.first?.value["example"], ["new": "second"])
    }

    func testRemovingProviderHeaderUsesRemoval() throws {
        var author = emptyAuthor
        var patch = OperationPatch()
        patch.removedParameters = [.init(location: "query", name: "q")]
        let (before, _) = effective(providerSource, author)
        author.apply(patch, method: "post", path: "/full", effective: try op(before, "post", "/full").raw.objectValue!,
                         source: sourceOp("post", "/full"))
        let (doc, report) = effective(providerSource, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        XCTAssertTrue(try op(doc, "post", "/full").parameters.isEmpty)
    }

    // MARK: Removing a body

    func testRemovingABodyAddedToAProviderGetLeavesNoTrace() throws {
        var author = emptyAuthor
        let (before, _) = effective(providerSource, author)
        var add = OperationPatch()
        add.body = ("application/json", ["q": "hello"])
        author.apply(add, method: "get", path: "/bare", effective: try op(before, "get", "/bare").raw.objectValue!,
                     source: sourceOp("get", "/bare"))
        let (withBody, _) = effective(providerSource, author)
        XCTAssertEqual(try op(withBody, "get", "/bare").requestBody?.content.first?.value["example"], ["q": "hello"])

        var remove = OperationPatch()
        remove.removesBody = true
        author.apply(remove, method: "get", path: "/bare", effective: try op(withBody, "get", "/bare").raw.objectValue!,
                     source: sourceOp("get", "/bare"))
        let (doc, report) = effective(providerSource, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        XCTAssertNil(try op(doc, "get", "/bare").requestBody)
        XCTAssertTrue(author.document.actions.isEmpty, "\(author.document.actions)")
    }

    func testRemovingKeepsOtherEditsOnTheOperation() throws {
        var author = emptyAuthor
        let (before, _) = effective(providerSource, author)
        var add = OperationPatch()
        add.server = .set("https://staging.test")
        add.body = ("application/json", ["q": "hello"])
        author.apply(add, method: "get", path: "/bare", effective: try op(before, "get", "/bare").raw.objectValue!,
                     source: sourceOp("get", "/bare"))
        let (withBody, _) = effective(providerSource, author)
        var remove = OperationPatch()
        remove.removesBody = true
        author.apply(remove, method: "get", path: "/bare", effective: try op(withBody, "get", "/bare").raw.objectValue!,
                     source: sourceOp("get", "/bare"))
        let (doc, report) = effective(providerSource, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        let operation = try op(doc, "get", "/bare")
        XCTAssertNil(operation.requestBody)
        XCTAssertEqual(operation.servers.map { $0["url"]?.stringValue }, ["https://staging.test"])
    }

    func testRemovingAProviderBodyRestoresTheContractsOwn() throws {
        var author = emptyAuthor
        let (original, _) = effective(providerSource, author)
        let contractBody = try op(original, "post", "/full").raw["requestBody"]
        var edit = OperationPatch()
        edit.body = ("application/json", ["mine": true])
        author.apply(edit, method: "post", path: "/full", effective: try op(original, "post", "/full").raw.objectValue!,
                     source: sourceOp("post", "/full"))
        let (edited, _) = effective(providerSource, author)
        var remove = OperationPatch()
        remove.removesBody = true
        author.apply(remove, method: "post", path: "/full", effective: try op(edited, "post", "/full").raw.objectValue!,
                     source: sourceOp("post", "/full"))
        let (doc, report) = effective(providerSource, author)
        XCTAssertTrue(report.isClean, "\(report.orphanedActions) \(report.failedActions)")
        XCTAssertNotNil(contractBody)
        XCTAssertEqual(try op(doc, "post", "/full").raw["requestBody"], contractBody)
        XCTAssertTrue(author.document.actions.isEmpty, "\(author.document.actions)")
    }

    func testRemovingTheBodyOfACreatedOperation() throws {
        let source = WorkspaceSource.emptyDocument(title: "Mine")
        let converted = OperationDraftConverter.convert(name: "Search", method: "get", url: "https://api.test/search",
                                                        headers: [:], body: #"{"q":"x"}"#)
        var author = emptyAuthor
        author.setCreatedOperation(converted.operation, method: converted.method, path: converted.path)
        let (withBody, _) = effective(source, author)
        XCTAssertNotNil(try op(withBody, "get", "/search").requestBody)
        var remove = OperationPatch()
        remove.removesBody = true
        author.apply(remove, method: "get", path: "/search", effective: try op(withBody, "get", "/search").raw.objectValue!, source: nil)
        let (doc, report) = effective(source, author)
        XCTAssertTrue(report.isClean)
        XCTAssertNil(try op(doc, "get", "/search").requestBody)
    }
}
