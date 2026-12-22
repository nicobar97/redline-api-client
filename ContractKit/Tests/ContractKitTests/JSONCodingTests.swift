import XCTest
@testable import ContractKit

final class JSONCodingTests: XCTestCase {
    func testKeyOrderPreserved() throws {
        let text = #"{"zebra":1,"alpha":2,"middle":{"z":0,"a":0}}"#
        let value = try JSONValue.parse(text)
        XCTAssertEqual(value.objectValue?.keys, ["zebra", "alpha", "middle"])
        XCTAssertEqual(value["middle"]?.objectValue?.keys, ["z", "a"])
        XCTAssertEqual(value.serialized(pretty: false), text)
    }

    func testNumberLexemesPreserved() throws {
        let text = #"{"a":1.0,"b":1e3,"c":9007199254740993,"d":-0.0,"e":2.50}"#
        let value = try JSONValue.parse(text)
        XCTAssertEqual(value.serialized(pretty: false), text)
        // Semantic comparison treats 1.0 == 1 but lexical identity does not.
        XCTAssertTrue(JSONValue.number("1.0").semanticallyEquals(.number("1")))
        XCTAssertFalse(JSONValue.number("1.0") == JSONValue.number("1"))
    }

    func testBigIntegerPrecisionSurvives() throws {
        let text = #"{"big":123456789012345678901234567890}"#
        let value = try JSONValue.parse(text)
        XCTAssertEqual(value.serialized(pretty: false), text)
    }

    func testUnicodeAndEscapes() throws {
        let text = #"{"emoji":"😀","quote":"a\"b","slash":"a\/b","ctrl":"\u0001","tab":"x\ty"}"#
        let value = try JSONValue.parse(text)
        XCTAssertEqual(value["emoji"]?.stringValue, "😀")
        XCTAssertEqual(value["quote"]?.stringValue, "a\"b")
        XCTAssertEqual(value["slash"]?.stringValue, "a/b")
        XCTAssertEqual(value["ctrl"]?.stringValue, "\u{01}")
        XCTAssertEqual(value["tab"]?.stringValue, "x\ty")
        // Re-parse of our own output is semantically identical.
        let reparsed = try JSONValue.parse(value.serialized())
        XCTAssertTrue(reparsed.semanticallyEquals(value))
    }

    func testSurrogatePairEscape() throws {
        let value = try JSONValue.parse(#"{"s":"😀"}"#)
        XCTAssertEqual(value["s"]?.stringValue, "😀")
    }

    func testRejectsMalformed() {
        for bad in ["{", "[1,]", "{\"a\":}", "01", "{\"a\":1,}", "tru", "{\"a\" 1}", "[1]x", "\"unterminated"] {
            XCTAssertThrowsError(try JSONValue.parse(bad), "should reject: \(bad)")
        }
    }

    func testDepthLimit() {
        let deep = String(repeating: "[", count: 600) + String(repeating: "]", count: 600)
        XCTAssertThrowsError(try JSONValue.parse(deep))
    }

    func testUnknownFieldsAndExtensionsSurviveRoundTrip() throws {
        let text = #"{"openapi":"3.1.0","x-vendor":{"nested":[1,2]},"futureField":{"a":true}}"#
        let value = try JSONValue.parse(text)
        let roundTripped = try JSONValue.parse(value.serialized())
        XCTAssertEqual(roundTripped, value) // lexical identity: nothing changed at all
    }

    func testYAMLRoundTripSemanticEquivalence() throws {
        let original = try YAMLBridge.parse(Fixtures.complexYAML)
        let yamlOut = try YAMLBridge.serialize(original)
        let reparsed = try YAMLBridge.parse(yamlOut)
        XCTAssertTrue(reparsed.semanticallyEquals(original),
                      "YAML -> JSONValue -> YAML must be semantically equivalent")
        // Key order survives too.
        XCTAssertEqual(original.objectValue?.keys, reparsed.objectValue?.keys)
    }

    func testYAMLScalarTyping() throws {
        let yaml = """
        int: 42
        float: 2.50
        leadingZero: 007
        hex: 0x1F
        boolTrue: true
        boolYes: yes
        quoted: "42"
        nullTilde: ~
        empty:
        str: hello world
        """
        let value = try YAMLBridge.parse(yaml)
        XCTAssertEqual(value["int"], .number("42"))
        XCTAssertEqual(value["float"], .number("2.50")) // lexeme kept
        XCTAssertEqual(value["leadingZero"], .number("7"))
        XCTAssertEqual(value["hex"], .number("31"))
        XCTAssertEqual(value["boolTrue"], .bool(true))
        XCTAssertEqual(value["boolYes"], .string("yes")) // YAML 1.2 core schema
        XCTAssertEqual(value["quoted"], .string("42"))
        XCTAssertEqual(value["nullTilde"], .null)
        XCTAssertEqual(value["empty"], .null)
        XCTAssertEqual(value["str"], .string("hello world"))
    }

    func testYAMLJSONCrossFormatEquivalence() throws {
        let yamlValue = try YAMLBridge.parse(Fixtures.complexYAML)
        let jsonText = yamlValue.serialized()
        let jsonValue = try JSONValue.parse(jsonText)
        XCTAssertTrue(jsonValue.semanticallyEquals(yamlValue))
    }
}