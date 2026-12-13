import XCTest
@testable import ContractKit

final class OverlayEngineTests: XCTestCase {
    var source: JSONValue {
        try! YAMLBridge.parse(Fixtures.complexYAML)
    }

    func overlay(_ actions: [OverlayDocument.Action]) -> OverlayDocument {
        OverlayDocument(info: .init(title: "Test", version: "1.0.0"), actions: actions)
    }

    // MARK: Update semantics

    func testUpdateDescriptionMergesRecursively() throws {
        let o = overlay([.init(target: "$.paths['/payments'].post",
                               update: ["description": "Creates a new payment.", "x-client-example": ["amount": 100]])])
        let (doc, report) = OverlayEngine.apply(o, to: source)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "description"])?.stringValue, "Creates a new payment.")
        // Existing members untouched.
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "operationId"])?.stringValue, "createPayment")
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "x-client-example", "amount"]), .number("100"))
        // Source is a value type; the original is untouched by construction.
        XCTAssertNil(source.value(atKeyPath: ["paths", "/payments", "post", "description"]))
    }

    func testUpdateAddsNewMembersAndReplacesPrimitives() throws {
        let o = overlay([.init(target: "$.info", update: ["x-new": true, "title": "Renamed"])])
        let (doc, _) = OverlayEngine.apply(o, to: source)
        XCTAssertEqual(doc["info"]?["title"]?.stringValue, "Renamed")
        XCTAssertEqual(doc["info"]?["x-new"], .bool(true))
        XCTAssertEqual(doc["info"]?["version"]?.stringValue, "2.4.1") // untouched
    }

    func testUpdateArraysConcatenate() throws {
        let o = overlay([.init(target: "$.paths['/payments'].post.tags", update: ["favorites"])])
        let (doc, report) = OverlayEngine.apply(o, to: source)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "tags"])?.arrayValue?.compactMap(\.stringValue),
                       ["payments", "favorites"])
    }

    func testIncompatibleUpdateIsError() throws {
        // Object target, scalar update → spec error.
        let o = overlay([.init(target: "$.info", update: "not an object")])
        let (_, report) = OverlayEngine.apply(o, to: source)
        XCTAssertTrue(report.hasErrors)
        XCTAssertEqual(report.actions[0].outcome, .failed("Overlay update at $['info']: cannot merge string into object (spec: incompatible combination)"))
    }

    func testSettingNullIsNotRemoval() throws {
        let o = overlay([.init(target: "$.paths['/payments/{paymentId}'].delete", update: ["deprecated": nil])])
        let (doc, report) = OverlayEngine.apply(o, to: source)
        XCTAssertTrue(report.isClean)
        let op = doc.value(atKeyPath: ["paths", "/payments/{paymentId}", "delete"])!
        XCTAssertTrue(op.objectValue!.contains("deprecated"))
        XCTAssertEqual(op["deprecated"], .null)
    }

    // MARK: Remove semantics

    func testRemoveProperty() throws {
        let o = overlay([.init(target: "$.paths['/payments/{paymentId}'].delete.deprecated", remove: true)])
        let (doc, report) = OverlayEngine.apply(o, to: source)
        XCTAssertTrue(report.isClean)
        let op = doc.value(atKeyPath: ["paths", "/payments/{paymentId}", "delete"])!
        XCTAssertFalse(op.objectValue!.contains("deprecated"))
        // Original source still contains it.
        XCTAssertEqual(source.value(atKeyPath: ["paths", "/payments/{paymentId}", "delete", "deprecated"]), .bool(true))
    }

    func testRemoveEntireOperation() throws {
        let o = overlay([.init(target: "$.paths['/payments/{paymentId}'].delete", remove: true)])
        let (doc, _) = OverlayEngine.apply(o, to: source)
        XCTAssertNil(doc.value(atKeyPath: ["paths", "/payments/{paymentId}", "delete"]))
        XCTAssertNotNil(doc.value(atKeyPath: ["paths", "/payments/{paymentId}", "get"]))
    }

    func testRemoveMultipleArrayElementsHandlesIndexShift() throws {
        let src: JSONValue = ["items": [0, 1, 2, 3, 4]]
        let o = overlay([.init(target: "$.items[1,3]", remove: true)])
        let (doc, report) = OverlayEngine.apply(o, to: src)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(doc["items"]?.arrayValue, [.number("0"), .number("2"), .number("4")])
    }

    func testRemoveWildcardAndDescendantOverlap() throws {
        let src: JSONValue = ["a": ["b": ["c": 1]], "d": 2]
        let o = overlay([.init(target: "$..*", remove: true)])
        let (doc, _) = OverlayEngine.apply(o, to: src)
        // Everything under root removed; root object remains (possibly empty).
        XCTAssertEqual(doc.objectValue?.count, 0)
    }

    // MARK: Copy

    func testCopyFromDocument() throws {
        let o = overlay([.init(target: "$.paths['/payments'].get",
                               copy: "$.paths['/payments'].post.x-rate-limit-tier-wrapper")])
        // First add a wrapper via update, then copy it in a second action (order matters).
        let o2 = overlay([
            .init(target: "$.paths['/payments'].post", update: ["x-copy-src": ["copied": true]]),
            .init(target: "$.paths['/payments'].get", copy: "$.paths['/payments'].post.x-copy-src"),
        ])
        let (doc, report) = OverlayEngine.apply(o2, to: source)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "get", "copied"]), .bool(true))
        _ = o
    }

    // MARK: Ordering, orphans, diagnostics

    func testActionsApplyInOrder() throws {
        let o = overlay([
            .init(target: "$.info", update: ["title": "First"]),
            .init(target: "$.info", update: ["title": "Second"]),
        ])
        let (doc, _) = OverlayEngine.apply(o, to: source)
        XCTAssertEqual(doc["info"]?["title"]?.stringValue, "Second")
    }

    func testOrphanedActionIsReportedNotSilent() throws {
        let o = overlay([.init(target: "$.paths['/nonexistent'].get", update: ["description": "ghost"])])
        let (doc, report) = OverlayEngine.apply(o, to: source)
        // Spec: application succeeds; our diagnostics must flag it.
        XCTAssertEqual(report.orphanedActions.count, 1)
        XCTAssertEqual(report.orphanedActions[0].actionIndex, 0)
        XCTAssertFalse(report.isClean)
        XCTAssertFalse(report.hasErrors) // orphan is a warning, not an error
        XCTAssertTrue(doc.semanticallyEquals(source))
    }

    func testUnsupportedTargetIsDiagnostic() throws {
        let o = overlay([.init(target: "$..book[?match(@.title, 'x')]", update: ["a": 1])])
        let (_, report) = OverlayEngine.apply(o, to: source)
        XCTAssertEqual(report.actions[0].outcome, .unsupported("function 'match()' (RFC 9535 match/search are not implemented yet)"))
        XCTAssertTrue(report.hasErrors)
    }

    func testRemoveTrueOverridesUpdate() throws {
        var action = OverlayDocument.Action(target: "$.info.title", update: "ignored")
        action.remove = true
        let (doc, report) = OverlayEngine.apply(overlay([action]), to: source)
        XCTAssertTrue(report.isClean)
        XCTAssertNil(doc["info"]?["title"])
    }

    func testDeterministicReapplication() throws {
        let o = overlay([
            .init(target: "$.paths['/payments'].post", update: ["description": "d1"]),
            .init(target: "$.components.schemas['Money'].properties.amount", update: ["x-note": "minor units"]),
            .init(target: "$.paths['/payments/{paymentId}'].delete.deprecated", remove: true),
        ])
        let (a, _) = OverlayEngine.apply(o, to: source)
        let (b, _) = OverlayEngine.apply(o, to: source)
        XCTAssertEqual(a, b) // lexical identity: same source + same overlay → same bytes
    }

    // MARK: Document parsing/validation

    func testParseYAMLOverlayFromBrief() throws {
        let yaml = """
        overlay: 1.2.0
        info:
          title: My Payments API customizations
          version: 1.0.0
        extends: https://api.example.com/openapi.yaml
        actions:
          - target: "$.paths['/payments'].post"
            update:
              description: Creates a new payment.
              x-client-example:
                amount: 100
                currency: EUR
        """
        let o = try OverlayDocument.parseYAML(yaml)
        XCTAssertEqual(o.overlay, "1.2.0")
        XCTAssertEqual(o.extends, "https://api.example.com/openapi.yaml")
        XCTAssertEqual(o.actions.count, 1)
        let (doc, report) = OverlayEngine.apply(o, to: source)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "x-client-example", "currency"])?.stringValue, "EUR")
    }

    func testValidationRejectsUpdateAndCopyTogether() {
        let o = overlay([.init(target: "$.info", update: ["a": 1], copy: "$.info")])
        XCTAssertThrowsError(try o.validate())
    }

    func testOverlayRoundTripPreservesUnknownFields() throws {
        let yaml = """
        overlay: 1.2.0
        info:
          title: T
          version: 1.0.0
          x-info-extra: kept
        x-top-extra: kept
        actions:
          - target: $.info
            description: d
            x-action-extra: kept
            update:
              title: New
        """
        let o = try OverlayDocument.parseYAML(yaml)
        let reparsed = try OverlayDocument.parseYAML(o.serializedYAML())
        XCTAssertEqual(o, reparsed)
        XCTAssertEqual(reparsed.extraFields["x-top-extra"]?.stringValue, "kept")
        XCTAssertEqual(reparsed.info.extraFields["x-info-extra"]?.stringValue, "kept")
        XCTAssertEqual(reparsed.actions[0].extraFields["x-action-extra"]?.stringValue, "kept")
    }

    // MARK: Authoring

    func testAuthorUpsertsSingleActionPerTarget() throws {
        var author = OverlayAuthor(document: .empty(title: "T"))
        let target = OverlayAuthor.operationTarget(method: "post", path: "/payments")
        author.setUpdate(target: target, value: ["description": "v1"])
        author.setUpdate(target: target, value: ["summary": "s"])
        author.setUpdate(target: target, value: ["description": "v2"])
        XCTAssertEqual(author.document.actions.count, 1)
        let (doc, _) = OverlayEngine.apply(author.document, to: source)
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "description"])?.stringValue, "v2")
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "summary"])?.stringValue, "s")
    }

    func testAuthorParameterTargetMatchesByNameNotIndex() throws {
        let target = OverlayAuthor.parameterTarget(method: "post", path: "/payments", parameterName: "Idempotency-Key", location: "header")
        var author = OverlayAuthor(document: .empty(title: "T"))
        author.setUpdate(target: target, value: ["example": "abc-123"])
        let (doc, report) = OverlayEngine.apply(author.document, to: source)
        XCTAssertTrue(report.isClean, "report: \(report)")
        let params = doc.value(atKeyPath: ["paths", "/payments", "post", "parameters"])!.arrayValue!
        XCTAssertEqual(params[0]["example"]?.stringValue, "abc-123")
    }
}
final class OverlayCreationTests: XCTestCase {
    func testCreatingOperationViaPathsMergeIsNotOrphaned() throws {
        let source = try YAMLBridge.parse(Fixtures.complexYAML)
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.paths", description: "Created request GET /new-request", update: [
                "/new-request": ["get": ["summary": "Created", "responses": ["200": ["description": "OK"]]]],
            ]),
        ])
        let (doc, report) = OverlayEngine.apply(overlay, to: source)
        XCTAssertTrue(report.isClean, "creation must match $.paths, not be orphaned: \(report)")
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/new-request", "get", "summary"])?.stringValue, "Created")
        let projection = try Projector.project(doc)
        XCTAssertTrue(projection.operations.contains { $0.path == "/new-request" && $0.method == "GET" })
    }

    func testTargetingAbsentOperationIsOrphaned() throws {
        let source = try YAMLBridge.parse(Fixtures.complexYAML)
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.paths['/new-request'].get", update: ["summary": "Created"]),
        ])
        let (_, report) = OverlayEngine.apply(overlay, to: source)
        XCTAssertEqual(report.orphanedActions.count, 1)
    }
}
