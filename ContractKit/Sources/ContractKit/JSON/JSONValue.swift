import Foundation

/// A lossless JSON tree.
///
/// Design goals (brief §2, §4):
/// - Object key order is preserved.
/// - Numbers keep their original lexical form (`1.0` stays `1.0`, big integers keep
///   full precision) — no floating-point round-trips.
/// - Unknown fields and `x-*` extensions are ordinary members; nothing is dropped.
///
/// This type is the *only* representation used for contract documents. The domain
/// projection is derived from it and must never be serialized back (brief §13).
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    /// Raw JSON number lexeme, e.g. "1.0", "1e3", "9007199254740993".
    case number(String)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    // MARK: Convenience accessors

    public var isNull: Bool { if case .null = self { return true }; return false }

    public var stringValue: String? {
        if case .string(let s) = self { return s }; return nil
    }
    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }; return nil
    }
    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }; return nil
    }
    public var objectValue: JSONObject? {
        if case .object(let o) = self { return o }; return nil
    }
    /// Numeric value as Double (lossy — for runtime math only, never for serialization).
    public var doubleValue: Double? {
        if case .number(let raw) = self { return Double(raw) }; return nil
    }
    public var intValue: Int? {
        if case .number(let raw) = self { return Int(raw) }; return nil
    }

    public subscript(key: String) -> JSONValue? {
        guard case .object(let o) = self else { return nil }
        return o[key]
    }

    public subscript(index: Int) -> JSONValue? {
        guard case .array(let a) = self, a.indices.contains(index) else { return nil }
        return a[index]
    }

    /// Follow a sequence of object keys / array indices.
    public func value(atKeyPath path: [String]) -> JSONValue? {
        var current = self
        for key in path {
            guard let next = current[key] else { return nil }
            current = next
        }
        return current
    }

    // MARK: Semantic comparison

    /// Equality that ignores number lexeme differences (`1.0` == `1`) but keeps
    /// everything else structural. Used by round-trip tests; lexical `==` remains
    /// the lossless identity.
    public func semanticallyEquals(_ other: JSONValue) -> Bool {
        switch (self, other) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        case (.number(let a), .number(let b)):
            if a == b { return true }
            if let da = Decimal(string: a), let db = Decimal(string: b) { return da == db }
            return false
        case (.array(let a), .array(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.semanticallyEquals($1) }
        case (.object(let a), .object(let b)):
            guard a.count == b.count else { return false }
            // Key order is not semantic; membership and values are.
            for (key, value) in a.entries {
                guard let otherValue = b[key], value.semanticallyEquals(otherValue) else { return false }
            }
            return true
        default: return false
        }
    }
}

/// An insertion-ordered string-keyed map of JSON values.
public struct JSONObject: Equatable, Sendable {
    public private(set) var entries: [(key: String, value: JSONValue)]

    // Tuples don't conform to Equatable, so synthesis can't cover `entries`.
    public static func == (lhs: JSONObject, rhs: JSONObject) -> Bool {
        guard lhs.entries.count == rhs.entries.count else { return false }
        for (a, b) in zip(lhs.entries, rhs.entries) {
            guard a.key == b.key, a.value == b.value else { return false }
        }
        return true
    }

    public init() { entries = [] }
    public init(_ entries: [(key: String, value: JSONValue)]) {
        self.entries = []
        for (k, v) in entries { set(k, v) }
    }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var keys: [String] { entries.map(\.key) }

    public subscript(key: String) -> JSONValue? {
        get { entries.first(where: { $0.key == key })?.value }
        set {
            if let newValue { set(key, newValue) } else { remove(key) }
        }
    }

    /// Replace in place (preserving position) or append.
    public mutating func set(_ key: String, _ value: JSONValue) {
        if let i = entries.firstIndex(where: { $0.key == key }) {
            entries[i] = (key, value)
        } else {
            entries.append((key, value))
        }
    }

    /// Changes the value of `key` in place, without copying it. False when absent.
    @discardableResult
    mutating func modify(_ key: String, _ change: (inout JSONValue) -> Void) -> Bool {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return false }
        change(&entries[i].value)
        return true
    }

    /// Adds a member known to be absent, without searching for it again.
    mutating func append(_ key: String, _ value: JSONValue) { entries.append((key, value)) }

    @discardableResult
    public mutating func remove(_ key: String) -> JSONValue? {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return nil }
        return entries.remove(at: i).value
    }

    public func contains(_ key: String) -> Bool { entries.contains { $0.key == key } }

    /// Shallow merge: members of `other` overwrite/add; order of existing keys kept.
    public func merging(_ other: JSONObject) -> JSONObject {
        var result = self
        for (k, v) in other.entries { result.set(k, v) }
        return result
    }
}

// MARK: - Literal conveniences (authoring overlays, fixtures, tests)

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}
extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .number(String(value)) }
}
extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(String(value)) }
}
extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}
extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}
extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}
extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(JSONObject(elements))
    }
}
extension JSONObject: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self.init(elements.map { (key: $0.0, value: $0.1) })
    }
}
