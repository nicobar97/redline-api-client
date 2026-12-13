import Foundation
import Yams

/// YAML <-> JSONValue conversion.
///
/// The raw source bytes are always retained for original export (brief §4), so this
/// bridge only needs *semantic* fidelity: mapping order, scalar types, and structure.
/// YAML-only lexical details (comments, anchors, quoting style) are not carried into
/// the effective document — that is the documented semantic-equivalence contract.
public enum YAMLBridge {
    public enum BridgeError: Error, CustomStringConvertible {
        case parse(String)
        case unsupportedScalar(String)
        case multipleDocuments

        public var description: String {
            switch self {
            case .parse(let m): return "YAML parse error: \(m)"
            case .unsupportedScalar(let m): return "YAML scalar cannot be represented in JSON: \(m)"
            case .multipleDocuments: return "Expected a single YAML document"
            }
        }
    }

    /// Parse YAML text into the lossless JSON tree (YAML 1.2 core-schema scalar resolution).
    public static func parse(_ text: String) throws -> JSONValue {
        let node: Yams.Node
        do {
            guard let composed = try Yams.compose(yaml: text) else { return .null }
            node = composed
        } catch {
            throw BridgeError.parse(String(describing: error))
        }
        var anchors: [Yams.Anchor: Yams.Node] = [:]
        var resolving: Set<Yams.Anchor> = []
        return try convert(node, depth: 0, anchors: &anchors, resolving: &resolving)
    }

    private static func convert(_ node: Yams.Node, depth: Int,
                                anchors: inout [Yams.Anchor: Yams.Node],
                                resolving: inout Set<Yams.Anchor>) throws -> JSONValue {
        guard depth < 512 else { throw BridgeError.parse("nesting too deep") }
        if let anchor = node.anchor {
            anchors[anchor] = node
        }
        switch node {
        case .scalar(let scalar):
            return try convertScalar(scalar)
        case .mapping(let mapping):
            var obj = JSONObject()
            for (keyNode, valueNode) in mapping {
                guard case .scalar(let keyScalar) = keyNode else {
                    throw BridgeError.unsupportedScalar("non-scalar mapping key")
                }
                obj.set(keyScalar.string, try convert(valueNode, depth: depth + 1, anchors: &anchors, resolving: &resolving))
            }
            return .object(obj)
        case .sequence(let sequence):
            return .array(try sequence.map { try convert($0, depth: depth + 1, anchors: &anchors, resolving: &resolving) })
        case .alias(let alias):
            // Anchors are defined before use in YAML, so the map already holds it.
            guard let target = anchors[alias.anchor] else {
                throw BridgeError.unsupportedScalar("alias to unknown anchor '\(alias.anchor.rawValue)'")
            }
            guard !resolving.contains(alias.anchor) else {
                throw BridgeError.unsupportedScalar("recursive YAML anchors are not supported")
            }
            resolving.insert(alias.anchor)
            defer { resolving.remove(alias.anchor) }
            return try convert(target, depth: depth + 1, anchors: &anchors, resolving: &resolving)
        }
    }

    private static func convertScalar(_ scalar: Yams.Node.Scalar) throws -> JSONValue {
        let raw = scalar.string
        // Quoted / block scalars are always strings.
        guard scalar.style == .plain else { return .string(raw) }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        switch trimmed {
        case "", "~", "null", "Null", "NULL": return .null
        case "true", "True", "TRUE": return .bool(true)
        case "false", "False", "FALSE": return .bool(false)
        default: break
        }
        if let canonical = canonicalJSONNumber(trimmed) { return .number(canonical) }
        // YAML 1.1-style booleans (yes/no/on/off) are strings under the 1.2 core schema.
        // .inf/.nan have no JSON representation; keep them as strings rather than
        // emitting invalid JSON silently.
        return .string(raw)
    }

    /// Convert a YAML core-schema number lexeme to a valid JSON number lexeme.
    /// Handles sign, leading zeros, hex/octal (YAML 1.1 legacy), and floats.
    static func canonicalJSONNumber(_ text: String) -> String? {
        var s = Substring(text)
        var negative = false
        if s.hasPrefix("-") { negative = true; s = s.dropFirst() }
        else if s.hasPrefix("+") { s = s.dropFirst() }
        guard !s.isEmpty else { return nil }

        // YAML 1.1 legacy bases sometimes appear in real-world specs.
        if s.hasPrefix("0x") || s.hasPrefix("0X") {
            guard let v = UInt64(s.dropFirst(2), radix: 16) else { return nil }
            return (negative ? "-" : "") + String(v)
        }
        if s.hasPrefix("0o") || s.hasPrefix("0O") {
            guard let v = UInt64(s.dropFirst(2), radix: 8) else { return nil }
            return (negative ? "-" : "") + String(v)
        }

        // Plain decimal integer (JSON forbids leading zeros; normalize them).
        if s.allSatisfy({ $0.isASCII && $0.isNumber }) {
            let digits = String(s.drop(while: { $0 == "0" }))
            let body = digits.isEmpty ? "0" : digits
            return (negative && body != "0" ? "-" : "") + body
        }

        // Float: digits with '.' and/or exponent.
        let pattern = #"^[0-9]+(\.[0-9]*)?([eE][-+]?[0-9]+)?$|^\.[0-9]+([eE][-+]?[0-9]+)?$|^[0-9]+\.[0-9]*([eE][-+]?[0-9]+)?$"#
        guard s.range(of: pattern, options: .regularExpression) != nil, let d = Double(s) else { return nil }
        guard d.isFinite else { return nil }
        // Re-emit a canonical JSON lexeme (keeps full Double precision).
        var canonical = String(d)
        if canonical.hasPrefix("-") { canonical.removeFirst() }
        return (negative ? "-" : "") + canonical
    }

    /// Serialize the JSON tree as YAML (mapping order preserved).
    public static func serialize(_ value: JSONValue) throws -> String {
        let node = try toNode(value, depth: 0)
        do {
            return try Yams.serialize(node: node, sortKeys: false)
        } catch {
            throw BridgeError.parse(String(describing: error))
        }
    }

    private static func toNode(_ value: JSONValue, depth: Int) throws -> Yams.Node {
        guard depth < 512 else { throw BridgeError.parse("nesting too deep") }
        switch value {
        case .null: return Yams.Node("null", .implicit, .plain)
        case .bool(let b): return Yams.Node(b ? "true" : "false", .implicit, .plain)
        case .number(let raw): return Yams.Node(raw, .implicit, .plain)
        case .string(let s):
            // Double-quoted style is safe for every string (no accidental re-typing).
            return Yams.Node(s, .implicit, .doubleQuoted)
        case .array(let items):
            return Yams.Node(try items.map { try toNode($0, depth: depth + 1) }, .implicit, .block)
        case .object(let obj):
            var pairs: [(Yams.Node, Yams.Node)] = []
            for entry in obj.entries {
                pairs.append((Yams.Node(entry.key, .implicit, .plain), try toNode(entry.value, depth: depth + 1)))
            }
            return Yams.Node(pairs, .implicit, .block)
        }
    }
}