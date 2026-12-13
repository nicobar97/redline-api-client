import XCTest
@testable import ContractKit

final class JSONPathTests: XCTestCase {
    let doc: JSONValue = [
        "paths": [
            "/payments": [
                "post": ["summary": "Create", "parameters": [
                    ["name": "limit", "in": "query"],
                    ["name": "key", "in": "header"],
                ]],
                "get": ["summary": "List"],
            ],
            "/refunds": ["post": ["summary": "Refund"]],
        ],
        "components": ["schemas": ["Payment": ["type": "object"], "Error": ["type": "object"]]],
        "nums": [0, 1, 2, 3, 4, 5],
    ]

    func addresses(_ query: String) throws -> [String] {
        try JSONPathQuery.parse(query).evaluate(on: doc).map { formatAddress($0.address) }
    }

    func testNamedChild() throws {
        XCTAssertEqual(try addresses("$.paths['/payments'].post.summary"), ["$['paths']['/payments']['post']['summary']"])
        XCTAssertEqual(try addresses("$.paths[\"/payments\"].get.summary"), ["$['paths']['/payments']['get']['summary']"])
    }

    func testWildcard() throws {
        XCTAssertEqual(try addresses("$.paths['/payments'].*.summary").count, 2)
        XCTAssertEqual(try addresses("$.components.schemas.*").count, 2)
    }

    func testIndexAndNegativeIndex() throws {
        XCTAssertEqual(try addresses("$.nums[2]"), ["$['nums'][2]"])
        XCTAssertEqual(try addresses("$.nums[-1]"), ["$['nums'][5]"])
        XCTAssertEqual(try addresses("$.nums[99]"), [])
    }

    func testSlice() throws {
        XCTAssertEqual(try addresses("$.nums[1:4]"), ["$['nums'][1]", "$['nums'][2]", "$['nums'][3]"])
        XCTAssertEqual(try addresses("$.nums[:2]"), ["$['nums'][0]", "$['nums'][1]"])
        XCTAssertEqual(try addresses("$.nums[::2]"), ["$['nums'][0]", "$['nums'][2]", "$['nums'][4]"])
        XCTAssertEqual(try addresses("$.nums[::-1]").count, 6)
        XCTAssertEqual(try addresses("$.nums[4:1:-1]"), ["$['nums'][4]", "$['nums'][3]", "$['nums'][2]"])
    }

    func testUnion() throws {
        XCTAssertEqual(try addresses("$.nums[0,2,4]").count, 3)
        XCTAssertEqual(try addresses("$.paths['/payments','/refunds']").count, 2)
    }

    func testRecursiveDescent() throws {
        let summaries = try addresses("$..summary")
        XCTAssertEqual(summaries.count, 3)
        XCTAssertEqual(try addresses("$..['type']").count, 2)
    }

    func testFilterEqualityAndLogic() throws {
        let q = "$.paths['/payments'].post.parameters[?@.name == 'limit' && @.in == 'query']"
        XCTAssertEqual(try addresses(q), ["$['paths']['/payments']['post']['parameters'][0]"])
        let q2 = "$.paths['/payments'].post.parameters[?@.in == 'header' || @.name == 'limit']"
        XCTAssertEqual(try addresses(q2).count, 2)
        let q3 = "$.paths['/payments'].post.parameters[?@.missing]"
        XCTAssertEqual(try addresses(q3), [])
    }

    func testFilterComparisons() throws {
        XCTAssertEqual(try addresses("$.nums[?@ > 3]").count, 2)
        XCTAssertEqual(try addresses("$.nums[?@ >= 3 && @ < 5]").count, 2)
        XCTAssertEqual(try addresses("$.nums[?@ != 2]").count, 5)
    }

    func testFilterFunctions() throws {
        XCTAssertEqual(try addresses("$.paths['/payments'].post.parameters[?length(@.name) == 5]").count, 1) // limit
        // Both parameter objects have exactly two members (name, in).
        XCTAssertEqual(try addresses("$..parameters[?count(@.*) == 2]").count, 2)
    }

    func testFilterRootReference() throws {
        let d: JSONValue = ["threshold": 3, "nums": [1, 2, 3, 4]]
        let q = try JSONPathQuery.parse("$.nums[?@ > $.threshold]")
        XCTAssertEqual(q.evaluate(on: d).map { formatAddress($0.address) }, ["$['nums'][3]"])
    }

    func testUnsupportedFunctionIsDiagnosticNotSilent() {
        XCTAssertThrowsError(try JSONPathQuery.parse("$.items[?match(@.name, 'x.*')]")) { error in
            guard case JSONPathError.unsupported = error else { return XCTFail("expected unsupported, got \(error)") }
        }
    }

    func testSyntaxErrors() {
        for bad in ["paths.get", "$.", "$[", "$['a'", "$.nums[?@ ==]", "$..", "$[1:2:0:3]"] {
            XCTAssertThrowsError(try JSONPathQuery.parse(bad), "should reject: \(bad)")
        }
    }

    func testMutationByAddress() throws {
        var d = doc
        let address: JSONAddress = [.key("paths"), .key("/payments"), .key("post"), .key("summary")]
        XCTAssertEqual(d.value(at: address)?.stringValue, "Create")
        XCTAssertTrue(d.setValue(at: address, to: .string("Created!")))
        XCTAssertEqual(d.value(at: address)?.stringValue, "Created!")
        XCTAssertTrue(d.removeValue(at: address))
        XCTAssertNil(d.value(at: address))
        XCTAssertFalse(d.removeValue(at: address)) // already gone
    }

    func testArrayElementRemoval() throws {
        var d: JSONValue = ["a": [10, 20, 30]]
        XCTAssertTrue(d.removeValue(at: [.key("a"), .index(1)]))
        XCTAssertEqual(d["a"]?.arrayValue?.count, 2)
        XCTAssertEqual(d["a"]?[1], .number("30"))
    }

    func testEscapedNamesInTargets() throws {
        let d: JSONValue = ["paths": ["/a'b": ["get": ["x": 1]]]]
        let q = try JSONPathQuery.parse("$.paths['/a\\'b'].get.x")
        XCTAssertEqual(q.evaluate(on: d).count, 1)
    }
}