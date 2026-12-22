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
            // libyaml reads a byte order mark in the text as content.
            let content = text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
            guard let composed = try Yams.compose(yaml: content) else { return .null }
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
                let value = try convert(valueNode, depth: depth + 1, anchors: &anchors, resolving: &resolving)
                // `<<: *base` merges the base's members; the mapping's own win, and so
                // does the earlier base of a list. Quoted, "<<" is an ordinary key.
                if keyScalar.string == "<<", keyScalar.style == .plain, let bases = mergeBases(value) {
                    for base in bases {
                        for (key, member) in base.entries where !obj.contains(key) { obj.set(key, member) }
                    }
                } else {
                    obj.set(keyScalar.string, value)
                }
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

    /// The mappings a `<<` value merges in, or nil when it isn't one (or a list of them).
    private static func mergeBases(_ value: JSONValue) -> [JSONObject]? {
        if let base = value.objectValue { return [base] }
        guard let list = value.arrayValue else { return nil }
        let bases = list.compactMap(\.objectValue)
        return bases.count == list.count ? bases : nil
    }

    private static func convertScalar(_ scalar: Yams.Node.Scalar) throws -> JSONValue {
        let raw = scalar.string
        // An explicit tag decides the type; an unknown one (`!custom`) doesn't.
        switch scalar.tag.description {
        case "!", "tag:yaml.org,2002:str": return .string(raw)
        case "tag:yaml.org,2002:null", "tag:yaml.org,2002:bool", "tag:yaml.org,2002:int", "tag:yaml.org,2002:float":
            return resolvePlain(raw)
        default: break
        }
        // Quoted / block scalars are always strings.
        return scalar.style == .plain ? resolvePlain(raw) : .string(raw)
    }

    /// Core-schema resolution of an untagged plain scalar.
    private static func resolvePlain(_ raw: String) -> JSONValue {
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

    /// The JSON number lexeme for a YAML core-schema number, or nil. Digits are kept as
    /// written (`1.10` stays `1.10`): only what JSON forbids is changed, i.e. a `+`,
    /// leading zeros, a missing digit around the point, and hex/octal.
    static func canonicalJSONNumber(_ text: String) -> String? {
        var s = Substring(text)
        var sign = ""
        if s.hasPrefix("-") { sign = "-"; s = s.dropFirst() }
        else if s.hasPrefix("+") { s = s.dropFirst() }

        // YAML 1.1 legacy bases sometimes appear in real-world specs.
        if s.hasPrefix("0x") || s.hasPrefix("0X") { return UInt64(s.dropFirst(2), radix: 16).map { sign + String($0) } }
        if s.hasPrefix("0o") || s.hasPrefix("0O") { return UInt64(s.dropFirst(2), radix: 8).map { sign + String($0) } }

        func takeDigits() -> Substring {
            let digits = s.prefix { $0.isASCII && $0.isNumber }
            s = s.dropFirst(digits.count)
            return digits
        }
        let whole = takeDigits()
        var lexeme = String(whole.drop { $0 == "0" })
        if lexeme.isEmpty { lexeme = "0" }
        var fraction: Substring = ""
        if s.hasPrefix(".") {
            s = s.dropFirst()
            fraction = takeDigits()
            lexeme += "." + (fraction.isEmpty ? "0" : fraction)
        }
        guard !whole.isEmpty || !fraction.isEmpty else { return nil }
        if let e = s.first, e == "e" || e == "E" {
            s = s.dropFirst()
            lexeme.append(e)
            if let exponentSign = s.first, exponentSign == "-" || exponentSign == "+" {
                s = s.dropFirst()
                lexeme.append(exponentSign)
            }
            let exponent = takeDigits()
            guard !exponent.isEmpty else { return nil }
            lexeme += exponent
        }
        // An exponent past Double's range is more likely an id (`12e4567`) than a number.
        guard s.isEmpty, Double(lexeme)?.isFinite == true else { return nil }
        return sign + lexeme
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
                // Unquoted, a literal "<<" would read back as a merge.
                let key = Yams.Node(entry.key, .implicit, entry.key == "<<" ? .doubleQuoted : .plain)
                pairs.append((key, try toNode(entry.value, depth: depth + 1)))
            }
            return Yams.Node(pairs, .implicit, .block)
        }
    }
}