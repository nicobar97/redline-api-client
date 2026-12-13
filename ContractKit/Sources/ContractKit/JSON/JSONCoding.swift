import Foundation

public enum JSONCodingError: Error, Equatable, CustomStringConvertible {
    case invalidUTF8
    case syntax(String, position: Int)
    case depthLimitExceeded

    public var description: String {
        switch self {
        case .invalidUTF8: return "Data is not valid UTF-8 JSON text"
        case .syntax(let msg, let pos): return "JSON syntax error at offset \(pos): \(msg)"
        case .depthLimitExceeded: return "JSON nesting exceeds the supported depth limit"
        }
    }
}

extension JSONValue {
    /// Parse JSON text preserving key order and number lexemes.
    public static func parse(_ text: String) throws -> JSONValue {
        var parser = JSONParser(scalars: Array(text.unicodeScalars))
        let value = try parser.parseDocument()
        return value
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        guard let text = String(data: data, encoding: .utf8) else { throw JSONCodingError.invalidUTF8 }
        return try parse(text)
    }

    /// Serialize. `pretty` uses 2-space indentation. Key order and number lexemes
    /// are emitted exactly as stored.
    public func serialized(pretty: Bool = true) -> String {
        var out = ""
        write(to: &out, pretty: pretty, depth: 0)
        return out
    }

    public func serializedData(pretty: Bool = true) -> Data {
        Data(serialized(pretty: pretty).utf8)
    }

    private func write(to out: inout String, pretty: Bool, depth: Int) {
        let indent = pretty ? String(repeating: "  ", count: depth) : ""
        let childIndent = pretty ? String(repeating: "  ", count: depth + 1) : ""
        let newline = pretty ? "\n" : ""
        let space = pretty ? " " : ""
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let raw): out += raw
        case .string(let s): JSONValue.writeEscaped(s, to: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "[" + newline
            for (i, item) in items.enumerated() {
                out += childIndent
                item.write(to: &out, pretty: pretty, depth: depth + 1)
                if i < items.count - 1 { out += "," }
                out += newline
            }
            out += indent + "]"
        case .object(let obj):
            if obj.isEmpty { out += "{}"; return }
            out += "{" + newline
            for (i, entry) in obj.entries.enumerated() {
                out += childIndent
                JSONValue.writeEscaped(entry.key, to: &out)
                out += ":" + space
                entry.value.write(to: &out, pretty: pretty, depth: depth + 1)
                if i < obj.count - 1 { out += "," }
                out += newline
            }
            out += indent + "}"
        }
    }

    private static func writeEscaped(_ s: String, to out: inout String) {
        out += "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}

// MARK: - Parser

private struct JSONParser {
    let scalars: [Unicode.Scalar]
    var pos = 0
    var depth = 0
    static let maxDepth = 512

    init(scalars: [Unicode.Scalar]) { self.scalars = scalars }

    mutating func parseDocument() throws -> JSONValue {
        skipWhitespace()
        let value = try parseValue()
        skipWhitespace()
        guard pos == scalars.count else { throw error("trailing content after top-level value") }
        return value
    }

    mutating func parseValue() throws -> JSONValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw JSONCodingError.depthLimitExceeded }
        guard pos < scalars.count else { throw error("unexpected end of input") }
        switch scalars[pos] {
        case "{": return try parseObject()
        case "[": return try parseArray()
        case "\"": return .string(try parseString())
        case "t": try expect("true"); return .bool(true)
        case "f": try expect("false"); return .bool(false)
        case "n": try expect("null"); return .null
        case "-", "0"..."9": return .number(try parseNumber())
        default: throw error("unexpected character '\(scalars[pos])'")
        }
    }

    mutating func parseObject() throws -> JSONValue {
        pos += 1 // {
        var obj = JSONObject()
        skipWhitespace()
        if peek() == "}" { pos += 1; return .object(obj) }
        while true {
            skipWhitespace()
            guard peek() == "\"" else { throw error("expected object key string") }
            let key = try parseString()
            skipWhitespace()
            guard peek() == ":" else { throw error("expected ':' after object key") }
            pos += 1
            skipWhitespace()
            let value = try parseValue()
            obj.set(key, value) // duplicate keys: last wins, position of first kept
            skipWhitespace()
            switch peek() {
            case ",": pos += 1
            case "}": pos += 1; return .object(obj)
            default: throw error("expected ',' or '}' in object")
            }
        }
    }

    mutating func parseArray() throws -> JSONValue {
        pos += 1 // [
        var items: [JSONValue] = []
        skipWhitespace()
        if peek() == "]" { pos += 1; return .array(items) }
        while true {
            skipWhitespace()
            items.append(try parseValue())
            skipWhitespace()
            switch peek() {
            case ",": pos += 1
            case "]": pos += 1; return .array(items)
            default: throw error("expected ',' or ']' in array")
            }
        }
    }

    mutating func parseString() throws -> String {
        pos += 1 // opening quote
        var result = ""
        while pos < scalars.count {
            let s = scalars[pos]
            pos += 1
            switch s {
            case "\"": return result
            case "\\":
                guard pos < scalars.count else { throw error("unterminated escape") }
                let esc = scalars[pos]; pos += 1
                switch esc {
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "/": result.append("/")
                case "b": result.append("\u{08}")
                case "f": result.append("\u{0C}")
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "u":
                    let hi = try parseHex4()
                    if (0xD800...0xDBFF).contains(hi) {
                        guard pos + 1 < scalars.count, scalars[pos] == "\\", scalars[pos + 1] == "u" else {
                            throw error("expected low surrogate after high surrogate")
                        }
                        pos += 2
                        let lo = try parseHex4()
                        guard (0xDC00...0xDFFF).contains(lo) else { throw error("invalid low surrogate") }
                        let combined = 0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00)
                        guard let scalar = Unicode.Scalar(combined) else { throw error("invalid surrogate pair") }
                        result.unicodeScalars.append(scalar)
                    } else if (0xDC00...0xDFFF).contains(hi) {
                        throw error("unexpected low surrogate")
                    } else {
                        guard let scalar = Unicode.Scalar(hi) else { throw error("invalid \\u escape") }
                        result.unicodeScalars.append(scalar)
                    }
                default: throw error("invalid escape '\\\(esc)'")
                }
            default:
                if s.value < 0x20 { throw error("unescaped control character in string") }
                result.unicodeScalars.append(s)
            }
        }
        throw error("unterminated string")
    }

    mutating func parseHex4() throws -> Int {
        guard pos + 4 <= scalars.count else { throw error("truncated \\u escape") }
        var value = 0
        for _ in 0..<4 {
            let s = scalars[pos]; pos += 1
            guard let digit = hexDigit(s) else { throw error("invalid hex digit in \\u escape") }
            value = value * 16 + digit
        }
        return value
    }

    func hexDigit(_ s: Unicode.Scalar) -> Int? {
        switch s {
        case "0"..."9": return Int(s.value - 48)
        case "a"..."f": return Int(s.value - 87)
        case "A"..."F": return Int(s.value - 55)
        default: return nil
        }
    }

    mutating func parseNumber() throws -> String {
        let start = pos
        if peek() == "-" { pos += 1 }
        // int part
        if peek() == "0" {
            pos += 1
        } else {
            guard isDigit(peek()) else { throw error("expected digit") }
            while isDigit(peek()) { pos += 1 }
        }
        // frac
        if peek() == "." {
            pos += 1
            guard isDigit(peek()) else { throw error("expected digit after '.'") }
            while isDigit(peek()) { pos += 1 }
        }
        // exp
        if peek() == "e" || peek() == "E" {
            pos += 1
            if peek() == "+" || peek() == "-" { pos += 1 }
            guard isDigit(peek()) else { throw error("expected digit in exponent") }
            while isDigit(peek()) { pos += 1 }
        }
        return String(String.UnicodeScalarView(scalars[start..<pos]))
    }

    mutating func expect(_ word: String) throws {
        for expected in word.unicodeScalars {
            guard pos < scalars.count, scalars[pos] == expected else { throw error("expected '\(word)'") }
            pos += 1
        }
    }

    func peek() -> Unicode.Scalar? { pos < scalars.count ? scalars[pos] : nil }
    func isDigit(_ s: Unicode.Scalar?) -> Bool { s.map { ("0"..."9").contains($0) } ?? false }

    mutating func skipWhitespace() {
        while pos < scalars.count {
            let s = scalars[pos]
            if s == " " || s == "\t" || s == "\n" || s == "\r" { pos += 1 } else { break }
        }
    }

    func error(_ message: String) -> JSONCodingError { .syntax(message, position: pos) }
}