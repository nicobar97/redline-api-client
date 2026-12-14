import XCTest
@testable import ContractKit

final class RefSchemaExampleTests: XCTestCase {
    /// A document with the shapes real specs use: bodies behind `$ref`, nested refs,
    /// a recursive node, allOf composition, and a discriminated oneOf.
    let document: JSONValue = [
        "openapi": "3.1.0",
        "components": [
            "schemas": [
                "Address": [
                    "type": "object",
                    "required": ["city"],
                    "properties": ["city": ["type": "string"], "zip": ["type": "string"]],
                ],
                "Account": [
                    "type": "object",
                    "required": ["name", "address"],
                    "properties": [
                        "id": ["type": "string", "format": "uuid", "readOnly": true],
                        "name": ["type": "string"],
                        "createdAt": ["type": "string", "format": "date-time"],
                        "status": ["type": "string", "enum": ["ENABLED", "DISABLED"]],
                        "limit": ["type": "integer", "minimum": 10],
                        "address": ["$ref": "#/components/schemas/Address"],
                        "tags": ["type": "array", "items": ["type": "string"]],
                        "password": ["type": "string", "writeOnly": true],
                    ],
                ],
                "Node": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string"],
                        "children": ["type": "array", "items": ["$ref": "#/components/schemas/Node"]],
                    ],
                ],
                "Named": ["type": "object", "properties": ["name": ["type": "string"]]],
                "Pet": [
                    "allOf": [
                        ["$ref": "#/components/schemas/Named"],
                        ["type": "object", "properties": ["age": ["type": "integer"]]],
                    ],
                ],
                "Card": ["title": "Card payment", "type": "object", "properties": ["pan": ["type": "string"]]],
                "Iban": ["type": "object", "properties": ["iban": ["type": "string"]]],
                "Payment": [
                    "type": "object",
                    "properties": ["amount": ["type": "integer"]],
                    "oneOf": [["$ref": "#/components/schemas/Card"], ["$ref": "#/components/schemas/Iban"]],
                    "discriminator": [
                        "propertyName": "kind",
                        "mapping": ["sepa": "#/components/schemas/Iban"],
                    ],
                ],
            ],
        ],
    ]

    var resolver: SchemaResolver { SchemaResolver(document: document) }
    func ref(_ name: String) -> JSONValue { ["$ref": .string("#/components/schemas/\(name)")] }

    func testFollowsRefsIncludingNestedOnes() {
        let value = SchemaExample.generate(ref("Account"), resolver: resolver)
        XCTAssertEqual(value["name"], "")
        XCTAssertEqual(value["address"]?["city"], "", "nested $ref is followed")
        XCTAssertEqual(value["status"], "ENABLED")
        XCTAssertEqual(value["limit"], .number("10"), "minimum makes the skeleton valid")
        XCTAssertEqual(value["createdAt"], "2026-01-01T00:00:00Z")
        XCTAssertEqual(value["tags"], [""])
    }

    func testWithoutResolverARefIsNotGuessedAsAString() {
        // The old generator turned every `$ref` body into "" — now an unresolvable
        // ref yields a string placeholder only because there is no type to go on.
        XCTAssertEqual(SchemaExample.generate(ref("Account")), "")
        XCTAssertNotEqual(SchemaExample.generate(ref("Account"), resolver: resolver), "")
    }

    func testRequestLeavesOutReadOnlyAndResponseLeavesOutWriteOnly() {
        let request = SchemaExample.generate(ref("Account"), resolver: resolver)
        XCTAssertNil(request["id"])
        XCTAssertNotNil(request["password"])
        let response = SchemaExample.generate(ref("Account"), resolver: resolver,
                                              options: .init(direction: .response))
        XCTAssertEqual(response["id"], "00000000-0000-0000-0000-000000000000")
        XCTAssertNil(response["password"])
    }

    func testRequiredOnly() {
        let value = SchemaExample.generate(ref("Account"), resolver: resolver, options: .init(requiredOnly: true))
        XCTAssertEqual(value.objectValue?.keys, ["name", "address"])
        XCTAssertEqual(value["address"]?.objectValue?.keys, ["city"])
    }

    func testRecursiveSchemaTerminates() {
        let value = SchemaExample.generate(ref("Node"), resolver: resolver)
        XCTAssertEqual(value["name"], "")
        XCTAssertEqual(value["children"], [[:]] as JSONValue, "the repeat stops as an empty object")
    }

    func testAllOfMergesThroughRefs() {
        let value = SchemaExample.generate(ref("Pet"), resolver: resolver)
        XCTAssertEqual(value.objectValue?.keys, ["name", "age"])
    }

    func testOneOfVariantSelectionMergesBaseProperties() {
        let first = SchemaExample.generate(ref("Payment"), resolver: resolver)
        XCTAssertEqual(first.objectValue?.keys, ["amount", "pan"])
        let second = SchemaExample.generate(ref("Payment"), resolver: resolver, options: .init(variant: 1))
        XCTAssertEqual(second.objectValue?.keys, ["amount", "iban"])
        let clamped = SchemaExample.generate(ref("Payment"), resolver: resolver, options: .init(variant: 9))
        XCTAssertEqual(clamped.objectValue?.keys, ["amount", "iban"])
    }

    func testVariantLabels() {
        let labels = SchemaVariants.variants(of: ref("Payment"), resolver: resolver).map(\.label)
        XCTAssertEqual(labels, ["Card payment", "sepa"], "title, then the discriminator mapping name")
        XCTAssertTrue(SchemaVariants.variants(of: ref("Account"), resolver: resolver).isEmpty)
    }

    func testOpenAPI31ExamplesAndTypeArrays() {
        XCTAssertEqual(SchemaExample.generate(["type": "string", "examples": ["first", "second"]]), "first")
        XCTAssertEqual(SchemaExample.generate(["type": ["null", "integer"]]), .number("0"))
    }

    func testFormEncoded() {
        let value: JSONValue = ["name": "a b&c", "tags": ["x", "y"], "n": 1, "empty": nil]
        XCTAssertEqual(SchemaExample.formEncoded(value), "name=a%20b%26c&tags=x&tags=y&n=1&empty=")
        XCTAssertNil(SchemaExample.formEncoded("text"))
    }

    func testWideSchemaIsBounded() {
        // 300 properties each referencing a 300-property object: the node budget caps it.
        var wide = JSONObject()
        for i in 0..<300 { wide.set("p\(i)", ["$ref": "#/components/schemas/Wide"]) }
        let doc: JSONValue = ["components": ["schemas": ["Wide": ["type": "object", "properties": .object(wide)]]]]
        let value = SchemaExample.generate(["$ref": "#/components/schemas/Wide"], resolver: SchemaResolver(document: doc))
        XCTAssertEqual(value.objectValue?.count, 300)
    }
}

final class SchemaValidatorTests: XCTestCase {
    let resolver = SchemaResolver(document: RefSchemaExampleTests().document)
    func ref(_ name: String) -> JSONValue { ["$ref": .string("#/components/schemas/\(name)")] }
    func issues(_ value: JSONValue, _ schema: JSONValue) -> [String] {
        SchemaValidator.validate(value, against: schema, resolver: resolver).map { "\($0.path): \($0.message)" }
    }

    func testGeneratedSkeletonIsValid() {
        let skeleton = SchemaExample.generate(ref("Account"), resolver: resolver)
        XCTAssertEqual(issues(skeleton, ref("Account")), [])
    }

    func testRequiredTypeEnumAndBounds() {
        let value: JSONValue = ["name": 3, "status": "MAYBE", "limit": 2, "address": ["zip": "1"]]
        XCTAssertEqual(issues(value, ref("Account")), [
            "$.name: expected string, got integer",
            "$.status: must be one of \"ENABLED\", \"DISABLED\"",
            "$.limit: must be ≥ 10",
            "$.address: missing required property \"city\"",
        ])
    }

    func testReadOnlyPropertyInARequest() {
        let value: JSONValue = ["id": "x", "name": "a", "address": ["city": "b"]]
        XCTAssertEqual(issues(value, ref("Account")), ["$.id: is read-only; the server ignores or rejects it in a request"])
    }

    func testAdditionalPropertiesFalse() {
        let schema: JSONValue = ["type": "object", "properties": ["a": ["type": "string"]], "additionalProperties": false]
        XCTAssertEqual(issues(["a": "x", "b": 1], schema), ["$.b: is not a known property"])
    }

    func testOneOf() {
        let schema: JSONValue = ["oneOf": [["type": "string"], ["type": "integer"]]]
        XCTAssertEqual(issues("x", schema), [])
        XCTAssertEqual(issues(true, schema), ["$: doesn't match any of the allowed shapes (oneOf)"])
        let overlapping: JSONValue = ["oneOf": [["type": "number"], ["type": "integer"]]]
        XCTAssertEqual(issues(3, overlapping), ["$: matches 2 shapes; oneOf allows exactly one"])
    }

    func testNullableAndArrays() {
        XCTAssertEqual(issues(nil, ["type": "string", "nullable": true]), [])
        XCTAssertEqual(issues(["a", 1], ["type": "array", "items": ["type": "string"], "maxItems": 1]), [
            "$: allows at most 1 item(s)",
            "$[1]: expected string, got integer",
        ])
    }

    func testRecursiveValueTerminates() {
        let value: JSONValue = ["name": "a", "children": [["name": "b", "children": [["name": 1]]]]]
        XCTAssertEqual(issues(value, ref("Node")), ["$.children[0].children[0].name: expected string, got integer"])
        // A schema that references itself without descending still terminates.
        let selfRef = SchemaResolver(document: ["components": ["schemas": ["A": ["allOf": [["$ref": "#/components/schemas/A"]]]]]])
        XCTAssertEqual(SchemaValidator.validate(1, against: ["$ref": "#/components/schemas/A"], resolver: selfRef), [])
    }
}

final class ParameterHintsTests: XCTestCase {
    func param(_ schema: JSONValue, location: String = "query", raw: JSONValue = [:],
               example: JSONValue? = nil, examples: JSONValue? = nil) -> ApiParameter {
        ApiParameter(name: "p", location: location, required: false, description: nil,
                     schema: schema, example: example, examples: examples, raw: raw)
    }

    func testEnumDefaultExampleAndBooleanSuggestions() {
        let enumParam = param(["type": "string", "default": "SIMPLE", "enum": ["SIMPLE", "FULL"]])
        XCTAssertEqual(ParameterHints.suggestions(for: enumParam).map(\.value), ["SIMPLE", "FULL"])
        let named = param(["type": "string"], example: "x",
                          examples: ["first": ["summary": "First one", "value": "a"], "second": ["value": "b"]])
        XCTAssertEqual(ParameterHints.suggestions(for: named).map(\.value), ["x", "a", "b"])
        XCTAssertEqual(ParameterHints.suggestions(for: named)[1].label, "First one")
        XCTAssertEqual(ParameterHints.suggestions(for: param(["type": "boolean"])).map(\.value), ["true", "false"])
        let arrayEnum = param(["type": "array", "items": ["type": "string", "enum": ["A", "B"]]])
        XCTAssertEqual(ParameterHints.suggestions(for: arrayEnum).map(\.value), ["A", "B"])
    }

    func testProblemWithTypedValue() {
        let enumParam = param(["type": "string", "enum": ["SIMPLE", "FULL"]])
        XCTAssertNil(ParameterHints.problem(with: "FULL", for: enumParam))
        XCTAssertEqual(ParameterHints.problem(with: "full", for: enumParam), "must be one of \"SIMPLE\", \"FULL\"")
        XCTAssertNil(ParameterHints.problem(with: "{{mode}}", for: enumParam), "variables are checked after substitution")
        XCTAssertEqual(ParameterHints.problem(with: "1.5", for: param(["type": "integer"])), "expected an integer")
        XCTAssertEqual(ParameterHints.problem(with: "0", for: param(["type": "integer", "minimum": 1])), "must be ≥ 1")
        XCTAssertEqual(ParameterHints.problem(with: "yes", for: param(["type": "boolean"])), "expected true or false")
        let arrayEnum = param(["type": "array", "items": ["type": "string", "enum": ["A", "B"]]])
        XCTAssertNil(ParameterHints.problem(with: "A, B", for: arrayEnum))
        XCTAssertEqual(ParameterHints.problem(with: "A,C", for: arrayEnum), "C: must be one of \"A\", \"B\"")
    }

    func testSummary() {
        XCTAssertEqual(ParameterHints.summary(of: param(["type": "integer", "minimum": 1, "maximum": 100])), "integer · 1…100")
        XCTAssertEqual(ParameterHints.summary(of: param(["type": "string", "format": "date-time"])), "string · date-time")
        XCTAssertEqual(ParameterHints.summary(of: param(["type": "array", "items": ["type": "string"]])),
                       "array of string · repeated (name=a&name=b)")
        XCTAssertEqual(ParameterHints.summary(of: param(["type": "array", "items": ["type": "string"]],
                                                        raw: ["explode": false])),
                       "array of string · comma-separated")
        XCTAssertEqual(ParameterHints.summary(of: param(["type": "string", "enum": ["a", "b", "c"]])),
                       "string · one of 3 values")
        XCTAssertEqual(ParameterHints.summary(of: param(["type": "array", "items": ["type": "string", "enum": ["a", "b"]]])),
                       "array of string · repeated (name=a&name=b) · one of 2 values")
    }
}

final class ArrayParameterSerializationTests: XCTestCase {
    func operation(_ paramRaw: JSONValue, example: JSONValue? = nil) -> ApiOperation {
        let param = ApiParameter(name: "status", location: "query", required: false, description: nil,
                                 schema: ["type": "array", "items": ["type": "string"]],
                                 example: example, examples: nil, raw: paramRaw)
        return ApiOperation(method: "GET", path: "/accounts", operationId: nil, summary: nil, description: nil,
                            tags: [], deprecated: false, parameters: [param], requestBody: nil, responses: [],
                            servers: [["url": "https://api.example.com"]], raw: [:])
    }

    func query(_ op: ApiOperation, _ value: String?) throws -> String? {
        var inputs = RuntimeInputs()
        if let value { inputs.queryParameters["status"] = value }
        return try RequestBuilder.build(operation: op, inputs: inputs).url?.query
    }

    func testExplodedFormIsTheDefault() throws {
        XCTAssertEqual(try query(operation([:]), "A, B"), "status=A&status=B")
        XCTAssertEqual(try query(operation([:]), "[\"A\",\"B\"]"), "status=A&status=B")
    }

    func testNonExplodedAndDelimitedStyles() throws {
        XCTAssertEqual(try query(operation(["explode": false]), "A,B"), "status=A,B")
        XCTAssertEqual(try query(operation(["style": "pipeDelimited"]), "A,B"), "status=A%7CB")
        XCTAssertEqual(try query(operation(["style": "spaceDelimited"]), "A,B"), "status=A%20B")
    }

    func testArrayExampleIsSentInsteadOfDropped() throws {
        XCTAssertEqual(try query(operation([:], example: ["A", "B"]), nil), "status=A&status=B")
    }
}
