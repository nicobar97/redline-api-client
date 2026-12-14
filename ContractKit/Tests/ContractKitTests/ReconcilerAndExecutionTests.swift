import XCTest
@testable import ContractKit

final class ReconcilerTests: XCTestCase {
    var old: JSONValue { try! YAMLBridge.parse(Fixtures.complexYAML) }

    func mutated(_ mutate: (inout JSONValue) -> Void) -> JSONValue {
        var doc = old
        mutate(&doc)
        return doc
    }

    func testUnchangedSource() throws {
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.paths['/payments'].post", update: ["description": "mine"]),
        ])
        let report = Reconciler.reconcile(overlay: overlay, oldSource: old, newSource: old)
        XCTAssertTrue(report.diff.isEmpty)
        XCTAssertEqual(report.actions[0].status, .intact)
    }

    func testAddedAndRemovedOperations() throws {
        let new = mutated { doc in
            doc.setValue(at: [.key("paths"), .key("/refunds")],
                         to: ["post": ["operationId": "createRefund", "responses": ["201": ["description": "ok"]]]])
            doc.removeValue(at: [.key("paths"), .key("/payments"), .key("get")])
        }
        let diff = Reconciler.diff(old: old, new: new)
        XCTAssertEqual(diff.addedOperations, [.init(method: "post", path: "/refunds")])
        XCTAssertEqual(diff.removedOperations, [.init(method: "get", path: "/payments")])
    }

    func testChangedOperationDetected() throws {
        let new = mutated { doc in
            doc.setValue(at: [.key("paths"), .key("/payments"), .key("post"), .key("summary")], to: "Create payment v2")
        }
        let diff = Reconciler.diff(old: old, new: new)
        XCTAssertEqual(diff.changedOperations, [.init(method: "post", path: "/payments")])
    }

    func testOrphanedActionWhenOperationDeleted() throws {
        let new = mutated { doc in
            doc.removeValue(at: [.key("paths"), .key("/payments"), .key("post")])
        }
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.paths['/payments'].post", update: ["description": "mine"]),
            .init(target: "$.paths['/payments'].get", update: ["summary": "still here"]),
        ])
        let report = Reconciler.reconcile(overlay: overlay, oldSource: old, newSource: new)
        XCTAssertEqual(report.orphaned.count, 1)
        XCTAssertEqual(report.actions[0].identity, .operation(method: "post", path: "/payments"))
        if case .orphaned(let reason) = report.actions[0].status {
            XCTAssertTrue(reason.contains("removed"))
        } else { XCTFail("expected orphaned") }
        XCTAssertEqual(report.actions[1].status, .intact)
    }

    func testChangedTargetFlagsConflictReview() throws {
        let new = mutated { doc in
            doc.setValue(at: [.key("paths"), .key("/payments"), .key("post"), .key("description")], to: "Provider description")
        }
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.paths['/payments'].post", update: ["description": "mine"]),
        ])
        let report = Reconciler.reconcile(overlay: overlay, oldSource: old, newSource: new)
        XCTAssertEqual(report.actions[0].status, .targetChanged)
        // Customization is preserved (still applies), never silently dropped.
        let (effective, applyReport) = OverlayEngine.apply(overlay, to: new)
        XCTAssertTrue(applyReport.isClean)
        XCTAssertEqual(effective.value(atKeyPath: ["paths", "/payments", "post", "description"])?.stringValue, "mine")
    }

    func testRenameSuggestionNotAutoApplied() throws {
        let new = mutated { doc in
            // Provider renames /payments POST → /v3/payments POST, same operationId.
            let op = doc.value(atKeyPath: ["paths", "/payments", "post"])!
            doc.removeValue(at: [.key("paths"), .key("/payments"), .key("post")])
            doc.setValue(at: [.key("paths"), .key("/v3/payments")], to: .object(JSONObject()))
            doc.setValue(at: [.key("paths"), .key("/v3/payments"), .key("post")], to: op)
        }
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.paths['/payments'].post", update: ["description": "mine"]),
        ])
        let report = Reconciler.reconcile(overlay: overlay, oldSource: old, newSource: new)
        XCTAssertEqual(report.orphaned.count, 1)
        XCTAssertEqual(report.actions[0].renameSuggestions.count, 1)
        XCTAssertEqual(report.actions[0].renameSuggestions[0].to, .init(method: "post", path: "/v3/payments"))
        // The overlay itself is untouched — no silent retargeting.
        XCTAssertEqual(overlay.actions[0].target, "$.paths['/payments'].post")
    }

    func testIdentityExtraction() {
        XCTAssertEqual(Reconciler.identity(ofTarget: "$.paths['/payments'].post.description"),
                       .operation(method: "post", path: "/payments"))
        XCTAssertEqual(Reconciler.identity(ofTarget: "$.components.schemas['Payment'].properties.id"),
                       .schema(name: "Payment"))
        XCTAssertEqual(Reconciler.identity(ofTarget: "$.paths['/payments'].post.parameters[?@.name == 'key' && @.in == 'header']"),
                       .parameter(method: "post", path: "/payments", location: "header", name: "key"))
        XCTAssertEqual(Reconciler.identity(ofTarget: "$..summary"), .unknown(target: "$..summary"))
    }

    func testSchemaRemovalOrphansSchemaAction() throws {
        let new = mutated { doc in
            doc.removeValue(at: [.key("components"), .key("schemas"), .key("BankPayment")])
        }
        let overlay = OverlayDocument(info: .init(title: "T", version: "1"), actions: [
            .init(target: "$.components.schemas['BankPayment']", update: ["description": "mine"]),
        ])
        let report = Reconciler.reconcile(overlay: overlay, oldSource: old, newSource: new)
        XCTAssertEqual(report.orphaned.count, 1)
        XCTAssertEqual(report.diff.removedSchemas, ["BankPayment"])
    }
}

final class RequestExecutionTests: XCTestCase {
    func operation() throws -> ApiOperation {
        let projection = try Projector.project(try YAMLBridge.parse(Fixtures.complexYAML))
        return projection.operations.first { $0.operationId == "getPayment" }!
    }

    func testBuildsWithPathParamsAndServer() throws {
        let op = try operation()
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            pathParameters: ["paymentId": "abc-123"]
        ))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v2/payments/abc-123")
        XCTAssertEqual(request.httpMethod, "GET")
    }

    func testMissingPathVariableThrows() throws {
        let op = try operation()
        XCTAssertThrowsError(try RequestBuilder.build(operation: op, inputs: RuntimeInputs()))
    }

    func testRuntimeOverridesExampleAndDefault() throws {
        let projection = try Projector.project(try YAMLBridge.parse(Fixtures.complexYAML))
        let list = projection.operations.first { $0.operationId == "listPayments" }!
        // pageSize has schema default 25; runtime value must win.
        let request = try RequestBuilder.build(operation: list, inputs: RuntimeInputs(queryParameters: ["pageSize": "5"]))
        XCTAssertTrue(request.url!.query!.contains("pageSize=5"))
        XCTAssertFalse(request.url!.query!.contains("pageSize=25"))
        // Without runtime value, default is used.
        let request2 = try RequestBuilder.build(operation: list, inputs: RuntimeInputs())
        XCTAssertTrue(request2.url!.query!.contains("pageSize=25"))
    }

    func testVariableSubstitution() throws {
        let op = try operation()
        let request = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(
            serverURL: "{{host}}/v2",
            pathParameters: ["paymentId": "{{id}}"],
            variables: ["host": "https://api.example.com", "id": "xyz"]
        ))
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v2/payments/xyz")
    }

    func testAuthHeaders() throws {
        let op = try operation()
        let bearer = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(pathParameters: ["paymentId": "1"]),
                                              auth: .bearer(token: "tok"))
        XCTAssertEqual(bearer.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let basic = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(pathParameters: ["paymentId": "1"]),
                                             auth: .basic(username: "u", password: "p"))
        XCTAssertEqual(basic.value(forHTTPHeaderField: "Authorization"), "Basic \(Data("u:p".utf8).base64EncodedString())")
        let apiKey = try RequestBuilder.build(operation: op, inputs: RuntimeInputs(pathParameters: ["paymentId": "1"]),
                                              auth: .apiKey(header: "X-Key", value: "k"))
        XCTAssertEqual(apiKey.value(forHTTPHeaderField: "X-Key"), "k")
    }

    func testBodyAndContentType() throws {
        let projection = try Projector.project(try YAMLBridge.parse(Fixtures.complexYAML))
        let create = projection.operations.first { $0.operationId == "createPayment" }!
        let request = try RequestBuilder.build(operation: create, inputs: RuntimeInputs(
            body: #"{"amount":100,"currency":"EUR"}"#
        ))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(String(data: request.httpBody!, encoding: .utf8), #"{"amount":100,"currency":"EUR"}"#)
    }

    func testUnknownVariablesLeftVisible() {
        XCTAssertEqual(RequestBuilder.substitute("{{known}}/{{unknown}}", variables: ["known": "a"]), "a/{{unknown}}")
    }

    func testApplyAuthSubstitutesVariablesForEveryProfile() throws {
        let vars = ["tok": "abc", "user": "u", "pass": "p", "key": "k1"]
        var request = URLRequest(url: URL(string: "https://example.com")!)

        try RequestBuilder.applyAuth(.bearer(token: "{{tok}}"), to: &request, variables: vars)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer abc")

        try RequestBuilder.applyAuth(.basic(username: "{{user}}", password: "{{pass}}"), to: &request, variables: vars)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                       "Basic \(Data("u:p".utf8).base64EncodedString())")

        try RequestBuilder.applyAuth(.apiKey(header: "X-API-Key", value: "{{key}}"), to: &request, variables: vars)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "k1")

        // The header name can come from a (non-secret) variable too.
        try RequestBuilder.applyAuth(.apiKey(header: "{{keyHeader}}", value: "{{key}}"), to: &request,
                                 variables: vars.merging(["keyHeader": "X-Tenant-Key"]) { a, _ in a })
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Tenant-Key"), "k1")
    }

    func testApplyAuthIgnoresAPIKeyWithoutHeaderName() throws {
        var request = URLRequest(url: URL(string: "https://example.com")!)
        try RequestBuilder.applyAuth(.apiKey(header: "", value: "secret"), to: &request, variables: [:])
        XCTAssertNil(request.allHTTPHeaderFields?.values.first { $0 == "secret" })
    }
}