import XCTest
@testable import ContractKit

final class ProjectionTests: XCTestCase {
    func testProjectComplexFixture() throws {
        let projection = try Projector.project(try YAMLBridge.parse(Fixtures.complexYAML))
        XCTAssertEqual(projection.openapiVersion, "3.1.0")
        XCTAssertEqual(projection.title, "Payments API")
        XCTAssertEqual(projection.operations.count, 4)

        let create = projection.operations.first { $0.method == "POST" && $0.path == "/payments" }!
        XCTAssertEqual(create.operationId, "createPayment")
        XCTAssertEqual(create.parameters.count, 1)
        XCTAssertEqual(create.parameters[0].name, "Idempotency-Key")
        XCTAssertEqual(create.requestBody?.content.first?.mediaType, "application/json")
        XCTAssertEqual(create.responses.count, 2)
        XCTAssertEqual(create.servers.first?["url"]?.stringValue, "https://api.example.com/v2")

        // Path-level parameter merged into operation.
        let getOne = projection.operations.first { $0.method == "GET" && $0.path == "/payments/{paymentId}" }!
        XCTAssertEqual(getOne.parameters.map(\.name), ["paymentId"])
        XCTAssertTrue(getOne.parameters[0].required)

        // $ref parameter resolved.
        let list = projection.operations.first { $0.operationId == "listPayments" }!
        XCTAssertEqual(list.parameters.map(\.name), ["pageSize", "status"])
        XCTAssertEqual(list.parameters[0].schema?["default"], .number("25"))

        XCTAssertEqual(projection.schemas.count, 6)
        XCTAssertTrue(projection.externalRefs.isEmpty)
        XCTAssertTrue(projection.diagnostics.isEmpty)
    }

    func testProjectionPreservesUnknownFieldsInRaw() throws {
        let projection = try Projector.project(try YAMLBridge.parse(Fixtures.complexYAML))
        let create = projection.operations.first { $0.operationId == "createPayment" }!
        XCTAssertEqual(create.raw["x-rate-limit-tier"]?.stringValue, "standard")
        let payment = projection.schemas.first { $0.name == "Payment" }!.schema
        XCTAssertEqual(payment["x-audit-level"]?.stringValue, "high")
        XCTAssertNotNil(payment["discriminator"])
        XCTAssertNotNil(payment["oneOf"])
    }

    func testExternalRefsReportedNotFetched() throws {
        let doc: JSONValue = [
            "openapi": "3.1.0",
            "info": ["title": "T", "version": "1"],
            "paths": ["/x": ["get": ["responses": ["200": ["$ref": "https://other.example/common.yaml#/Resp"]]]]],
        ]
        let projection = try Projector.project(doc)
        XCTAssertEqual(projection.externalRefs, ["https://other.example/common.yaml#/Resp"])
    }

    func testRejectsNonOpenAPI() {
        XCTAssertThrowsError(try Projector.project(["swagger": "2.0"]))
        XCTAssertThrowsError(try Projector.project(["openapi": "4.0.0"]))
        XCTAssertThrowsError(try Projector.project(.string("nope")))
    }

    func testRefCycleDoesNotHang() throws {
        let doc: JSONValue = [
            "openapi": "3.1.0",
            "info": ["title": "T", "version": "1"],
            "paths": ["/x": ["get": ["requestBody": ["$ref": "#/components/requestBodies/B"]]]],
            "components": ["requestBodies": ["B": ["$ref": "#/components/requestBodies/B"]]],
        ]
        let projection = try Projector.project(doc)
        XCTAssertEqual(projection.operations.count, 1)
    }
}

final class ExportAndStoreTests: XCTestCase {
    func testOriginalExportIsByteForByte() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let raw = Fixtures.data("complex-api", ext: "yaml")
        let record = try store.sources.addSource(displayName: "Payments", data: raw)
        let exported = try Exporter.exportOriginal(store: store, sourceId: record.id)
        XCTAssertEqual(exported, raw) // exact bytes, comments and all
    }

    func testSnapshotsAreImmutableAndDeduplicated() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let raw = Fixtures.data("complex-api", ext: "yaml")
        let record = try store.sources.addSource(displayName: "Payments", data: raw)

        // Same content again → no new snapshot.
        let (same, isNew) = try store.sources.addSnapshot(sourceId: record.id, data: raw)
        XCTAssertFalse(isNew)
        XCTAssertEqual(same.hash, record.currentSnapshot)
        XCTAssertEqual(try store.sources.record(record.id).snapshots.count, 1)

        // Changed content → new snapshot, old file untouched.
        var modified = try YAMLBridge.parse(Fixtures.complexYAML)
        modified.setValue(at: [.key("info"), .key("version")], to: .string("2.5.0"))
        let newData = Data(try YAMLBridge.serialize(modified).utf8)
        let (new, isNew2) = try store.sources.addSnapshot(sourceId: record.id, data: newData)
        XCTAssertTrue(isNew2)
        XCTAssertNotEqual(new.hash, same.hash)

        let history = try store.sources.record(record.id)
        XCTAssertEqual(history.snapshots.count, 2)
        XCTAssertEqual(history.currentSnapshot, new.hash)
        // Historical snapshot still returns the ORIGINAL bytes.
        XCTAssertEqual(try store.sources.rawSnapshot(sourceId: record.id, hash: same.hash), raw)
    }

    func testCustomizedExportAppliesOverlayAndKeepsSource() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let raw = Fixtures.data("complex-api", ext: "yaml")
        let record = try store.sources.addSource(displayName: "Payments", data: raw)

        var author = OverlayAuthor(document: try store.loadOverlay(sourceId: record.id))
        author.setUpdate(target: OverlayAuthor.operationTarget(method: "post", path: "/payments"),
                         value: ["description": "Creates a payment.", "x-client-note": "mine"])
        author.setRemoval(target: OverlayAuthor.operationTarget(method: "delete", path: "/payments/{paymentId}") + ".deprecated")
        try store.saveOverlay(author.document, sourceId: record.id)

        let exported = try Exporter.exportCustomized(store: store, sourceId: record.id, format: .json)
        let doc = try JSONValue.parse(exported)
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "description"])?.stringValue, "Creates a payment.")
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "x-client-note"])?.stringValue, "mine")
        XCTAssertFalse(doc.value(atKeyPath: ["paths", "/payments/{paymentId}", "delete"])!.objectValue!.contains("deprecated"))

        // Unknown properties, extensions and refs survive.
        XCTAssertEqual(doc["info"]?["x-internal-team"]?.stringValue, "payments-platform")
        XCTAssertNotNil(doc.value(atKeyPath: ["components", "schemas", "Payment", "oneOf"]))
        XCTAssertNotNil(doc.value(atKeyPath: ["components", "schemas", "Error", "x-future-property"]))
        XCTAssertEqual(doc.value(atKeyPath: ["paths", "/payments", "post", "requestBody", "content", "application/json", "schema", "$ref"])?.stringValue,
                       "#/components/schemas/PaymentRequest")

        // Source snapshot unchanged.
        XCTAssertEqual(try Exporter.exportOriginal(store: store, sourceId: record.id), raw)

        // YAML export also works and is semantically identical to JSON export.
        let yamlExport = try Exporter.exportCustomized(store: store, sourceId: record.id, format: .yaml)
        XCTAssertTrue(try YAMLBridge.parse(String(decoding: yamlExport, as: UTF8.self)).semanticallyEquals(doc))
    }

    func testEffectiveDocumentIsDeterministic() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let record = try store.sources.addSource(displayName: "P", data: Fixtures.data("complex-api", ext: "yaml"))
        var author = OverlayAuthor(document: try store.loadOverlay(sourceId: record.id))
        author.setUpdate(target: "$.info", value: ["x-workspace": "team-a"])
        try store.saveOverlay(author.document, sourceId: record.id)
        let (a, ra) = try store.effectiveDocument(sourceId: record.id)
        let (b, rb) = try store.effectiveDocument(sourceId: record.id)
        XCTAssertEqual(a, b)
        XCTAssertEqual(ra, rb)
    }

    func testExportRefusesWhenOverlayHasErrors() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let record = try store.sources.addSource(displayName: "P", data: Fixtures.data("complex-api", ext: "yaml"))
        let bad = OverlayDocument(info: .init(title: "T", version: "1"),
                                  actions: [.init(target: "$.info", update: "scalar into object")])
        try store.saveOverlay(bad, sourceId: record.id)
        XCTAssertThrowsError(try Exporter.exportCustomized(store: store, sourceId: record.id))
    }

    func testPerSourceOverlayIsolation() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let raw = Fixtures.data("complex-api", ext: "yaml")
        let a = try store.sources.addSource(displayName: "A", data: raw)
        let b = try store.sources.addSource(displayName: "B", data: raw)

        var author = OverlayAuthor(document: try store.loadOverlay(sourceId: a.id))
        author.setUpdate(target: "$.info", value: ["x-owner": "collection-A"])
        try store.saveOverlay(author.document, sourceId: a.id)

        // B has no overlay — A's customization must not leak into B.
        let (docA, _) = try store.effectiveDocument(sourceId: a.id)
        let (docB, reportB) = try store.effectiveDocument(sourceId: b.id)
        XCTAssertEqual(docA["info"]?["x-owner"]?.stringValue, "collection-A")
        XCTAssertNil(docB["info"]?["x-owner"])
        XCTAssertTrue(reportB.isClean)
        XCTAssertTrue(try store.loadOverlay(sourceId: b.id).actions.isEmpty)
    }

    func testDeleteSourceRemovesSnapshotsAndOverlay() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let record = try store.sources.addSource(displayName: "Doomed", data: Fixtures.data("complex-api", ext: "yaml"))
        var author = OverlayAuthor(document: try store.loadOverlay(sourceId: record.id))
        author.setUpdate(target: "$.info", value: ["x-note": "gone soon"])
        try store.saveOverlay(author.document, sourceId: record.id)

        try store.sources.deleteSource(record.id)
        XCTAssertFalse(try store.sources.listSources().contains { $0.id == record.id })
        XCTAssertThrowsError(try store.sources.record(record.id))
        XCTAssertThrowsError(try store.effectiveDocument(sourceId: record.id))
    }

    func testCollectionSourceLinkAndPollingPersist() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        var data = ClientData()
        data.collections = [ClientData.Collection(name: "Payments", sourceId: "src-1",
                                                  pollIntervalMinutes: 15, lastPolledAt: Date(timeIntervalSince1970: 1000))]
        try store.saveClientData(data)
        let loaded = try store.loadClientData()
        XCTAssertEqual(loaded.collections[0].sourceId, "src-1")
        XCTAssertEqual(loaded.collections[0].pollIntervalMinutes, 15)
        XCTAssertEqual(loaded.collections[0].lastPolledAt, Date(timeIntervalSince1970: 1000))
    }

    func testClientDataPersistence() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        var data = ClientData()
        let opRef = ClientData.RequestReference(sourceId: "s1", method: "POST", path: "/payments", operationId: "createPayment")
        data.collections = [ClientData.Collection(name: "Payments", items: [
            .folder(ClientData.Collection(name: "Transactions", items: [.request(opRef)])),
        ])]
        data.environments = [ClientData.Environment(name: "Prod", variables: ["host": "api.example.com"], secretVariableNames: ["token"])]
        try store.saveClientData(data)
        XCTAssertEqual(try store.loadClientData(), data)
    }

    func testRequestReferenceBodyMediaTypeRoundTrip() throws {
        typealias Reference = ClientData.RequestReference
        let old = try JSONDecoder().decode(Reference.self, from: Data(#"{"id":"r","sourceId":"s","method":"POST","path":"/a"}"#.utf8))
        XCTAssertEqual(old, Reference(id: "r", sourceId: "s", method: "POST", path: "/a"))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("bodyMediaType"))
        let chosen = Reference(id: "r", sourceId: "s", method: "POST", path: "/a", bodyMediaType: "application/xml")
        XCTAssertEqual(try JSONDecoder().decode(Reference.self, from: JSONEncoder().encode(chosen)), chosen)
    }
}
final class ExportMatrixTests: XCTestCase {
    func testThreeArtifactsInBothFormats() throws {
        let store = try WorkspaceStore(directory: makeTempDirectory())
        let raw = Fixtures.data("complex-api", ext: "yaml")
        let record = try store.sources.addSource(displayName: "Payments", data: raw)
        var author = OverlayAuthor(document: try store.loadOverlay(sourceId: record.id))
        author.setUpdate(target: "$.info", value: ["x-mine": "yes"])
        try store.saveOverlay(author.document, sourceId: record.id)

        // Original: YAML == raw bytes; JSON == semantic conversion.
        let origYAML = try Exporter.exportOriginal(store: store, sourceId: record.id, format: .yaml)
        XCTAssertEqual(origYAML, raw)
        let origJSON = try Exporter.exportOriginal(store: store, sourceId: record.id, format: .json)
        let origJSONValue = try JSONValue.parse(origJSON)
        XCTAssertNil(origJSONValue["info"]?["x-mine"]) // original has NO overlay
        XCTAssertEqual(origJSONValue["info"]?["title"]?.stringValue, "Payments API")

        // Overlay only: contains the customization, not the contract.
        for format in [SourceStore.Format.json, .yaml] {
            let overlayData = try Exporter.exportOverlay(store: store, sourceId: record.id, format: format)
            let overlayValue: JSONValue = format == .json
                ? try JSONValue.parse(overlayData)
                : try YAMLBridge.parse(String(decoding: overlayData, as: UTF8.self))
            let overlay = try OverlayDocument.parse(overlayValue)
            XCTAssertEqual(overlay.actions.count, 1)
            XCTAssertEqual(overlay.overlay, OverlayDocument.supportedVersion)
        }

        // Effective: overlay applied, in both formats, semantically equal.
        let effJSON = try Exporter.exportCustomized(store: store, sourceId: record.id, format: .json)
        let effYAML = try Exporter.exportCustomized(store: store, sourceId: record.id, format: .yaml)
        let effJSONValue = try JSONValue.parse(effJSON)
        let effYAMLValue = try YAMLBridge.parse(String(decoding: effYAML, as: UTF8.self))
        XCTAssertEqual(effJSONValue["info"]?["x-mine"]?.stringValue, "yes")
        XCTAssertTrue(effJSONValue.semanticallyEquals(effYAMLValue))
    }
}

final class SchemaExampleTests: XCTestCase {
    func testSkeletonFromSchema() throws {
        let schema: JSONValue = [
            "type": "object",
            "properties": [
                "name": ["type": "string"],
                "age": ["type": "integer"],
                "active": ["type": "boolean"],
                "tags": ["type": "array", "items": ["type": "string"]],
                "nested": ["type": "object", "properties": ["x": ["type": "number"]]],
            ],
        ]
        let skeleton = SchemaExample.generate(schema)
        XCTAssertEqual(skeleton["name"], .string(""))
        XCTAssertEqual(skeleton["age"], .number("0"))
        XCTAssertEqual(skeleton["active"], .bool(false))
        XCTAssertEqual(skeleton["tags"]?.arrayValue?.count, 1)
        XCTAssertEqual(skeleton["nested"]?["x"], .number("0"))
    }

    func testExamplePreferredOverSkeleton() throws {
        let schema: JSONValue = ["type": "object", "example": ["a": 1], "properties": ["b": ["type": "string"]]]
        XCTAssertEqual(SchemaExample.generate(schema)["a"], .number("1"))
    }
}
