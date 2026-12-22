import XCTest
@testable import ContractKit

/// Bugs found in the December 2026 engine audit, one test per wrong result.
final class PersistenceRegressionTests: XCTestCase {
    private func contract(_ version: String) -> Data {
        Data(#"{"openapi":"3.0.0","info":{"title":"A","version":"\#(version)"},"paths":{}}"#.utf8)
    }

    func testWorkspaceWithMissingKeysStillLoads() throws {
        let directory = makeTempDirectory()
        let store = try WorkspaceStore(directory: directory)
        let file = directory.appendingPathComponent("workspace.json")
        try Data(#"{"collections":[{"id":"c","name":"Mine"}],"environments":[{"id":"e","name":"Prod"}]}"#.utf8).write(to: file)
        let data = try store.loadClientData()
        XCTAssertEqual(data.collections.map(\.name), ["Mine"])
        XCTAssertEqual(data.environments, [.init(id: "e", name: "Prod")])
        XCTAssertEqual(data.preferences, [:])
    }

    func testOneCorruptSourceDoesNotHideTheOthers() throws {
        let store = try SourceStore(directory: makeTempDirectory())
        let good = try store.addSource(displayName: "Good", data: contract("1"))
        let bad = try store.addSource(displayName: "Bad", data: contract("2"))
        try Data("{".utf8).write(to: store.directory.appendingPathComponent("\(bad.id)/source.json"))
        XCTAssertEqual(try store.listSources().map(\.id), [good.id])
    }

    func testUnreadableFilesAreListedAndCanBeMovedAside() throws {
        let directory = makeTempDirectory()
        let store = try WorkspaceStore(directory: directory)
        let record = try store.sources.addSource(displayName: "A", data: contract("1"))
        XCTAssertEqual(store.sources.unreadableSources(), [])
        XCTAssertNil(try store.moveClientDataAside())
        XCTAssertNil(try store.moveOverlayAside(sourceId: record.id))

        let garbage = Data("{ not json".utf8)
        let sourceFolder = store.sources.directory.appendingPathComponent(record.id)
        for _ in 0..<2 {
            try garbage.write(to: directory.appendingPathComponent("workspace.json"))
            try garbage.write(to: sourceFolder.appendingPathComponent("overlay.json"))
            for url in [try store.moveClientDataAside(), try store.moveOverlayAside(sourceId: record.id)] {
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(url)), garbage)
            }
        }
        XCTAssertEqual(try store.loadClientData(), ClientData())
        XCTAssertTrue(try store.loadOverlay(sourceId: record.id).actions.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("workspace.unreadable-") }.count, 2)

        try garbage.write(to: sourceFolder.appendingPathComponent("source.json"))
        XCTAssertEqual(store.sources.unreadableSources().map(\.id), [record.id])
    }

    func testGoingBackToAnEarlierVersionIsAChange() throws {
        let store = try SourceStore(directory: makeTempDirectory())
        let record = try store.addSource(displayName: "A", data: contract("1"))
        let update = try store.storeSnapshot(sourceId: record.id, data: contract("2"))
        XCTAssertTrue(update.isNew && update.changedCurrent)
        let same = try store.storeSnapshot(sourceId: record.id, data: contract("2"), etag: "e")
        XCTAssertFalse(same.isNew || same.changedCurrent)
        XCTAssertEqual(same.snapshot.etag, "e")
        let back = try store.storeSnapshot(sourceId: record.id, data: contract("1"))
        XCTAssertFalse(back.isNew)
        XCTAssertTrue(back.changedCurrent)
        XCTAssertEqual(back.snapshot.hash, record.currentSnapshot)
    }

    func testOnlyAnOpenAPI3DocumentBecomesASnapshot() throws {
        let store = try SourceStore(directory: makeTempDirectory())
        let id = try store.addSource(displayName: "A", data: contract("1")).id
        let record = try store.record(id)
        let html = "<!DOCTYPE html>\n<html><head><title>Sign in</title></head>\n<body><h1>Log in</h1></body></html>"
        for body in [#"{"error":"maintenance"}"#, html, #"{"swagger":"2.0","paths":{}}"#, "openapi: 3.1\npaths: {}"] {
            XCTAssertThrowsError(try store.addSnapshot(sourceId: record.id, data: Data(body.utf8)), body) { error in
                XCTAssertTrue(error.localizedDescription.contains("OpenAPI 3"), error.localizedDescription)
            }
            XCTAssertThrowsError(try store.addSource(displayName: "B", data: Data(body.utf8)))
        }
        XCTAssertEqual(try store.record(record.id), record)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path), [record.id])
    }
}

final class AuthoringRegressionTests: XCTestCase {
    private let source: JSONValue = [
        "openapi": "3.0.3", "info": ["title": "A", "version": "1"],
        "paths": [
            "/a": [
                "parameters": [["name": "level", "in": "query", "schema": ["type": "string"]]],
                "get": ["parameters": [
                    ["$ref": "#/components/parameters/Limit"],
                    ["name": "ids", "in": "query", "schema": ["type": "array"], "example": [1, 2]],
                    ["name": "bar", "in": "query", "example": "provider"],
                ]],
                "post": ["requestBody": ["$ref": "#/components/requestBodies/B"]],
            ],
        ],
        "components": [
            "parameters": ["Limit": ["name": "limit", "in": "query", "description": "Page size", "schema": ["type": "integer"]]],
            "requestBodies": ["B": ["required": true, "content": [
                "application/json": ["schema": ["type": "object"]], "application/xml": ["schema": ["type": "string"]]]]],
        ],
    ]

    /// Applies `patches` one save at a time, as the editor does.
    private func save(_ patches: [OperationPatch], method: String = "get", path: String = "/a",
                      author: OverlayAuthor = OverlayAuthor(document: .empty(title: "t")))
        throws -> (operation: ApiOperation, report: OverlayEngine.ApplicationReport, author: OverlayAuthor) {
        var author = author
        for patch in patches {
            let (document, _) = OverlayEngine.apply(author.document, to: source)
            author.apply(patch, method: method, path: path, effective: try operation(document, method, path).raw.objectValue!,
                         source: source.value(atKeyPath: ["paths", path, method])?.objectValue,
                         resolver: SchemaResolver(document: document))
        }
        let (document, report) = OverlayEngine.apply(author.document, to: source)
        return (try operation(document, method, path), report, author)
    }

    private func operation(_ document: JSONValue, _ method: String, _ path: String) throws -> ApiOperation {
        try XCTUnwrap(Projector.project(document).operations.first { $0.method == method.uppercased() && $0.path == path })
    }

    private func example(_ name: String, _ value: String) -> OperationPatch {
        var patch = OperationPatch()
        patch.parameterExamples[.init(location: "query", name: name)] = value
        return patch
    }

    private func adding(_ name: String, _ value: String) -> OperationPatch {
        var patch = OperationPatch()
        patch.addedParameters[.init(location: "query", name: name)] = value
        return patch
    }

    private func removing(_ name: String) -> OperationPatch {
        var patch = OperationPatch()
        patch.removedParameters = [.init(location: "query", name: name)]
        return patch
    }

    private func examples(_ operation: ApiOperation) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: operation.parameters.compactMap { p in p.example.map { (p.name, $0) } })
    }

    func testProviderArrayExampleIsReplaced() throws {
        let saved = try save([example("ids", "3,4"), example("ids", "5")])
        XCTAssertTrue(saved.report.isClean, "\(saved.report)")
        XCTAssertEqual(examples(saved.operation)["ids"], "5")
        let cleared = try save([example("ids", "3,4"), example("ids", "")])
        XCTAssertEqual(examples(cleared.operation)["ids"], [1, 2])
        XCTAssertTrue(cleared.author.document.actions.isEmpty)
    }

    func testReferencedAndPathLevelParametersAreEditable() throws {
        let saved = try save([example("limit", "5"), example("level", "x"), example("limit", "6")])
        XCTAssertTrue(saved.report.isClean, "\(saved.report)")
        XCTAssertEqual(examples(saved.operation)["limit"], "6")
        XCTAssertEqual(examples(saved.operation)["level"], "x")
        let limit = saved.operation.parameters.filter { $0.name == "limit" }
        XCTAssertEqual(limit.map(\.description), ["Page size"], "the contract's definition is kept, once")
        XCTAssertEqual(saved.operation.raw["parameters"]?.arrayValue?.count, 4, "ids, bar, limit, level; no leftover $ref")

        let cleared = try save([example("limit", ""), example("level", "")], author: saved.author)
        XCTAssertTrue(cleared.author.document.actions.isEmpty, "\(cleared.author.document.actions)")
    }

    func testReferencedParameterCanBeRemoved() throws {
        let saved = try save([example("limit", "5"), removing("limit")])
        XCTAssertTrue(saved.report.isClean, "\(saved.report)")
        XCTAssertFalse(saved.operation.parameters.contains { $0.name == "limit" })
        let back = try save([adding("limit", "7")], author: saved.author)
        XCTAssertEqual(examples(back.operation)["limit"], "7")
        XCTAssertEqual(back.operation.parameters.first { $0.name == "limit" }?.description, "Page size")
    }

    func testReferencedParameterOfACreatedOperationIsEditable() throws {
        var author = OverlayAuthor(document: .empty(title: "t"))
        author.setCreatedOperation(source.value(atKeyPath: ["paths", "/a", "get"])!.objectValue!, method: "GET", path: "/copy")
        let saved = try save([example("limit", "5")], path: "/copy", author: author)
        XCTAssertEqual(examples(saved.operation)["limit"], "5")
        XCTAssertEqual(saved.operation.parameters.count, 3)
        XCTAssertFalse(try save([removing("limit")], path: "/copy", author: author).operation.parameters.contains { $0.name == "limit" })
    }

    func testReAddedParameterComesBack() throws {
        let saved = try save([adding("foo", "1"), removing("bar"), adding("bar", "2")])
        XCTAssertTrue(saved.report.isClean, "\(saved.report)")
        XCTAssertEqual(examples(saved.operation)["bar"], "2")
        XCTAssertEqual(examples(saved.operation)["foo"], "1")
        XCTAssertEqual(saved.operation.parameters.filter { $0.name == "bar" }.count, 1)
    }

    func testPathLevelParameterThatCannotBeRemovedIsReported() throws {
        for path in ["/a", "/b"] {
            var author = OverlayAuthor(document: .empty(title: "t"))
            if path == "/b" { author.setCreatedOperation(["summary": "Mine"], method: "GET", path: "/b") }
            var document = source
            document.setValue(at: [.key("paths"), .key("/b")], to: ["parameters": source["paths"]!["/a"]!["parameters"]!])
            let result = author.apply(removing("level"), method: "GET", path: path,
                                      effective: JSONObject(), source: document.value(atKeyPath: ["paths", path, "get"])?.objectValue,
                                      resolver: SchemaResolver(document: document))
            XCTAssertEqual(result.unremovableParameters, [.init(location: "query", name: "level")], path)
            XCTAssertTrue(OverlayEngine.apply(author.document, to: document).report.isClean)
        }
        var author = OverlayAuthor(document: .empty(title: "t"))
        XCTAssertEqual(author.apply(removing("bar"), method: "GET", path: "/a", effective: JSONObject(), source: nil), .init())
    }

    func testReferencedBodyKeepsItsSchemas() throws {
        var first = OperationPatch(), second = OperationPatch()
        first.body = ("application/json", ["x": 1])
        second.body = ("application/json", ["y": 2])
        let saved = try save([first, second], method: "post")
        XCTAssertTrue(saved.report.isClean, "\(saved.report)")
        let body = try XCTUnwrap(saved.operation.requestBody)
        XCTAssertEqual(body.content.map(\.mediaType), ["application/json", "application/xml"])
        XCTAssertEqual(body.content[0].value, ["schema": ["type": "object"], "example": ["y": 2]])
        XCTAssertTrue(body.required)
        XCTAssertNil(body.raw["$ref"])

        var remove = OperationPatch()
        remove.removesBody = true
        XCTAssertTrue(try save([remove], method: "post", author: saved.author).author.document.actions.isEmpty)
    }

    func testReferencedBodyOfACreatedOperationKeepsItsSchemas() throws {
        var author = OverlayAuthor(document: .empty(title: "t"))
        author.setCreatedOperation(source.value(atKeyPath: ["paths", "/a", "post"])!.objectValue!, method: "POST", path: "/copy")
        var patch = OperationPatch()
        patch.body = ("application/json", ["x": 1])
        let saved = try save([patch], method: "post", path: "/copy", author: author)
        XCTAssertEqual(saved.operation.requestBody?.content.first?.value, ["schema": ["type": "object"], "example": ["x": 1]])
    }

    func testOneConflictDoesNotTakeDownTheOtherCreatedRequests() throws {
        var author = OverlayAuthor(document: .empty(title: "t"))
        author.setCreatedOperation(["requestBody": ["content": ["application/json": ["example": ["n": 1]]]]], method: "POST", path: "/orders")
        author.setCreatedOperation(["summary": "Other"], method: "GET", path: "/other")
        let provider: JSONValue = ["openapi": "3.0.0", "info": ["title": "A", "version": "2"], "paths": [
            "/orders": ["post": ["requestBody": ["content": ["application/json": ["example": "text"]]]]]]]
        let (document, report) = OverlayEngine.apply(author.document, to: provider)
        XCTAssertEqual(report.failedActions.count, 1)
        XCTAssertEqual(try Projector.project(document).operations.map(\.id), ["POST /orders", "GET /other"])
    }

    /// Overlays saved before each created path got its own action.
    func testSingleActionOverlayStillWorks() throws {
        var document = OverlayDocument.empty(title: "t")
        document.actions = [.init(target: "$.paths", description: "Requests created in Redline", update: [
            "/x": ["get": ["summary": "X"]], "/y": ["get": ["summary": "Y"], "post": ["summary": "P"]]])]
        var author = OverlayAuthor(document: document)
        XCTAssertEqual(author.createdOperation(method: "POST", path: "/y")?["summary"], "P")
        var patch = OperationPatch()
        patch.summary = "Y2"
        author.apply(patch, method: "get", path: "/y", effective: JSONObject(), source: nil)
        author.setCreatedOperation(["summary": "Z"], method: "GET", path: "/z")
        author.removeCreatedOperation(method: "get", path: "/x")
        let (effective, report) = OverlayEngine.apply(author.document, to: WorkspaceSource.emptyDocument(title: "t"))
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(try Projector.project(effective).operations.map(\.summary), ["Y2", "P", "Z"])
        XCTAssertNil(author.createdOperation(method: "GET", path: "/x"))
    }

    func testRepeatedQueryKeysAreAllSent() throws {
        let converted = OperationDraftConverter.convert(name: "Q", method: "GET", url: "https://x.test/q?tag=a&one=1&tag=b",
                                                        headers: [:], body: nil)
        let document: JSONValue = ["openapi": "3.1.0", "info": ["title": "t", "version": "1"],
                                   "paths": ["/q": ["get": .object(converted.operation)]]]
        let request = try RequestBuilder.build(operation: try operation(document, "get", "/q"), inputs: .init())
        XCTAssertEqual(request.url?.query, "tag=a&tag=b&one=1")
        XCTAssertEqual(converted.operation["parameters"]?.arrayValue?.count, 2)
    }
}

final class ReconcilerRegressionTests: XCTestCase {
    private let old: JSONValue = ["info": ["title": "A"], "paths": ["/a": ["get": ["operationId": "a", "parameters": [["name": "q", "in": "query"]]]]]]

    private func statuses(_ author: OverlayAuthor, new: JSONValue) -> [Reconciler.ActionStatus] {
        Reconciler.reconcile(overlay: author.document, oldSource: old, newSource: new).actions.map(\.status)
    }

    func testUnrelatedProviderChangesLeaveActionsIntact() {
        var author = OverlayAuthor(document: .empty(title: "t"))
        author.setCreatedOperation(["summary": "Mine"], method: "GET", path: "/mine")
        author.setUpdate(target: "$", value: ["servers": [["url": "https://one.test"]]])
        author.setUpdate(target: "$.servers[0].url", value: "https://two.test")
        author.setUpdate(target: "$.paths['/a'].get", value: ["summary": "S"])
        var new = old
        new.setValue(at: [.key("paths"), .key("/a"), .key("get"), .key("description")], to: "provider text")
        new.setValue(at: [.key("paths"), .key("/new")], to: ["get": [:]])
        XCTAssertEqual(statuses(author, new: new), [.intact, .intact, .intact, .intact])

        new.setValue(at: [.key("paths"), .key("/mine")], to: ["get": ["summary": "Theirs"]])
        new.setValue(at: [.key("servers")], to: [["url": "https://provider.test"]])
        new.setValue(at: [.key("paths"), .key("/a"), .key("get"), .key("summary")], to: "provider summary")
        XCTAssertEqual(statuses(author, new: new), [.targetChanged, .targetChanged, .targetChanged, .targetChanged])
    }

    func testParameterActionGetsTheRenameSuggestion() {
        var author = OverlayAuthor(document: .empty(title: "t"))
        author.setUpdate(target: OverlayAuthor.parameterTarget(method: "GET", path: "/a", parameterName: "q", location: "query"),
                         value: ["example": "1"])
        var new = old
        new.setValue(at: [.key("paths")], to: ["/b": old["paths"]!["/a"]!])
        let report = Reconciler.reconcile(overlay: author.document, oldSource: old, newSource: new)
        XCTAssertEqual(report.actions[0].renameSuggestions.map(\.to), [.init(method: "get", path: "/b")])
    }
}

final class DocumentRegressionTests: XCTestCase {
    private func contract(_ operation: JSONValue, components: JSONValue = [:]) -> JSONValue {
        ["openapi": "3.0.0", "info": ["title": "A", "version": "1"], "paths": ["/a": ["get": operation]], "components": components]
    }

    func testYAMLKeepsNumberLexemes() throws {
        let value = try YAMLBridge.parse("a: 1.10\nb: 123456789012345678.25\nc: 1e3\nd: 0.00000001\ne: -0.50\nf: +1.50\ng: 1.\nh: .5\ni: 01.5\nj: -.5e2\nk: 1e999\nl: 1.2.3")
        XCTAssertEqual(value, ["a": .number("1.10"), "b": .number("123456789012345678.25"), "c": .number("1e3"),
                               "d": .number("0.00000001"), "e": .number("-0.50"), "f": .number("1.50"), "g": .number("1.0"),
                               "h": .number("0.5"), "i": .number("1.5"), "j": .number("-0.5e2"), "k": "1e999", "l": "1.2.3"])
        XCTAssertEqual(try YAMLBridge.parse(YAMLBridge.serialize(value)), value)
    }

    func testUnquotedVersionIsShown() throws {
        XCTAssertEqual(try Projector.project(YAMLBridge.parse("openapi: 3.0.0\ninfo:\n  title: 42\n  version: 1.10\npaths: {}")).version, "1.10")
    }

    func testYAMLMergeKeys() throws {
        let value = try YAMLBridge.parse("""
        base: &base {a: 1, b: 1}
        more: &more {b: 2, c: 2}
        one:
          b: mine
          <<: *base
        many:
          <<: [*base, *more]
          c: mine
        quoted:
          "<<": text
        """)
        XCTAssertEqual(value["one"], ["b": "mine", "a": 1])
        XCTAssertEqual(value["many"], ["a": 1, "b": 1, "c": "mine"])
        XCTAssertEqual(value["quoted"], ["<<": "text"])
        let literal: JSONValue = ["x": ["<<": ["a": 1]]]
        XCTAssertEqual(try YAMLBridge.parse(YAMLBridge.serialize(literal)), literal, "a real \"<<\" member survives a YAML round trip")
    }

    func testYAMLExplicitTags() throws {
        XCTAssertEqual(try YAMLBridge.parse("a: !!str 123\nb: !!str true\nc: ! 12\nd: !!int \"3\"\ne: !!bool \"true\"\nf: !custom 5"),
                       ["a": "123", "b": "true", "c": "12", "d": 3, "e": true, "f": 5])
    }

    func testYAMLWithByteOrderMark() throws {
        XCTAssertEqual(try YAMLBridge.parse("\u{FEFF}openapi: 3.0.0\na: 1"), ["openapi": "3.0.0", "a": 1])
    }

    func testPercentEncodedReferencesResolveAndBrokenOnesAreReported() throws {
        let projection = try Projector.project(contract(
            ["parameters": [["$ref": "#/components/parameters/Page%3CUser%3E"]],
             "responses": ["200": ["$ref": "#/components/responses/Missing"], "400": ["$ref": "other.yaml#/X"]]],
            components: ["parameters": ["Page<User>": ["name": "q", "in": "query"]]]))
        XCTAssertEqual(projection.operations[0].parameters.map(\.name), ["q"])
        XCTAssertEqual(projection.externalRefs, ["other.yaml#/X"])
        XCTAssertEqual(projection.diagnostics.filter { $0.contains("#/components/responses/Missing") }.count, 1)
        XCTAssertEqual(SchemaResolver.refName(["$ref": "#/components/schemas/Page%3CUser%3E"]), "Page<User>")
    }

    func testCombinerThatOnlyNarrowsKeepsTheObjectSkeleton() {
        let properties: JSONValue = ["a": ["type": "string"], "b": ["type": "integer"]]
        XCTAssertEqual(SchemaExample.generate(["type": "object", "properties": properties, "anyOf": [["required": ["a"]], ["required": ["b"]]]]),
                       ["a": "", "b": 0])
        XCTAssertEqual(SchemaExample.generate(["type": "object", "oneOf": [["required": ["a"]]]]), [:])
    }

    func testLargeOneOfBodyHasNoFalseIssues() {
        func shape(_ name: String) -> JSONValue { ["type": "object", "required": [.string(name)], "properties": [name: ["type": "string"]]] }
        let schema: JSONValue = ["type": "array", "items": ["oneOf": [shape("cat"), shape("dog")]]]
        XCTAssertEqual(SchemaValidator.validate(.array(Array(repeating: ["cat": "x"], count: 6000)), against: schema), [])
    }

    func testCurlSnippetForHeadAndForABodyStartingWithAt() {
        let head = SnippetRequest(method: "HEAD", url: "https://x.test", headers: [], body: nil)
        XCTAssertEqual(CodeSnippetGenerator.generate(head, language: .curl), "curl --head 'https://x.test'")
        let post = SnippetRequest(method: "POST", url: "https://x.test", headers: [], body: "@file")
        XCTAssertEqual(CodeSnippetGenerator.generate(post, language: .curl), "curl -X POST 'https://x.test' \\\n  --data-raw '@file'")
    }

    func testFilterComparisonsFollowTheRFC() throws {
        func count(_ query: String, _ document: JSONValue) throws -> Int { try JSONPathQuery.parse(query).evaluate(on: document).count }
        XCTAssertEqual(try count("$[?@.a <= null]", [["a": nil]]), 1)
        XCTAssertEqual(try count("$[?@.a >= true]", [["a": true]]), 1)
        XCTAssertEqual(try count("$[?@.x <= @.y]", [[:]]), 1, "nothing equals nothing")
        XCTAssertEqual(try count("$[?@.a < null]", [["a": nil]]), 0)
        XCTAssertEqual(try count("$[?@.a == @.b]", [["a": ["x": 1, "y": 2], "b": ["y": 2.0, "x": 1]]]), 1)
        XCTAssertEqual(try count("$[?length(@) == 2]", ["e\u{301}"]), 1, "length counts Unicode scalars")
    }

    func testCopyThatFindsNothingIsReported() throws {
        let overlay = try OverlayDocument.parseJSON(#"{"overlay":"1.2.0","info":{"title":"t","version":"1"},"actions":[{"target":"$.a","copy":"$.nope"}]}"#)
        XCTAssertEqual(OverlayEngine.apply(overlay, to: ["a": [:]]).report.orphanedActions.count, 1)
    }
}

/// These two used to trap, taking the whole app down.
final class CrashRegressionTests: XCTestCase {
    func testHugeExclusiveMinimum() {
        XCTAssertEqual(SchemaExample.generate(["type": "integer", "exclusiveMinimum": .number("9223372036854775807")]), .number("9223372036854775808"))
        XCTAssertEqual(SchemaExample.generate(["type": "integer", "exclusiveMinimum": .number("1e19")]), .number("10000000000000000001"))
        XCTAssertEqual(SchemaExample.generate(["type": "integer", "exclusiveMinimum": 0]), 1)
        XCTAssertEqual(SchemaExample.generate(["type": "number", "exclusiveMinimum": .number("-5.5")]), .number("-5"))
    }

    func testHugeSliceStep() throws {
        XCTAssertEqual(try JSONPathQuery.parse("$[1::9223372036854775807]").evaluate(on: [1, 2, 3]).map(\.value), [2])
        XCTAssertEqual(try JSONPathQuery.parse("$[1::-9223372036854775808]").evaluate(on: [1, 2, 3]).map(\.value), [2])
    }
}
