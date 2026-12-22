import Foundation

// Schema tooling for the request editor: resolving local `$ref`s on demand,
// listing `oneOf`/`anyOf` variants, validating a value, and parameter value hints.
// Everything is read-only over the effective document; nothing here rewrites the
// contract.

/// Follows local `$ref`s (`#/…`) against a document, one node at a time. The
/// projection resolves only the top of each schema, so nested references
/// (properties, items, combiners) are followed lazily, by whoever walks the schema.
public struct SchemaResolver: Sendable {
    public let document: JSONValue

    public init(document: JSONValue) {
        self.document = document
    }

    /// The schema behind `schema`'s `$ref` chain, with `$ref` siblings overriding the
    /// target (OAS 3.1). Unresolvable, external or cyclic refs come back unchanged.
    public func resolve(_ schema: JSONValue) -> JSONValue {
        var ignored: [String] = []
        return RefResolver(document: document).resolve(schema, externalRefs: &ignored, trail: [])
    }

    /// The last component of a local `$ref` (`#/components/schemas/Pet` → `Pet`).
    public static func refName(_ schema: JSONValue) -> String? {
        guard let ref = schema["$ref"]?.stringValue, ref.hasPrefix("#") else { return nil }
        return (ref.removingPercentEncoding ?? ref).split(separator: "/").last.map { $0.replacingOccurrences(of: "~1", with: "/")
                                                      .replacingOccurrences(of: "~0", with: "~") }
    }
}

/// `resolve` for one walk over a schema, following each plain `$ref` only once: every
/// lookup scans the document's components, and a body can repeat a type thousands of times.
struct CachingResolver {
    let resolver: SchemaResolver?
    private var resolved: [String: JSONValue] = [:]

    init(_ resolver: SchemaResolver?) { self.resolver = resolver }

    mutating func resolve(_ schema: JSONValue) -> JSONValue {
        guard let resolver, let object = schema.objectValue, let ref = object["$ref"]?.stringValue else { return schema }
        guard object.count == 1 else { return resolver.resolve(schema) }
        if let known = resolved[ref] { return known }
        let value = resolver.resolve(schema)
        resolved[ref] = value
        return value
    }
}

/// Which side of the wire a schema is used for: request bodies leave out `readOnly`
/// properties, responses leave out `writeOnly` ones.
public enum SchemaDirection: Sendable {
    case request, response

    func excludes(_ schema: JSONValue) -> Bool {
        switch self {
        case .request: return schema["readOnly"]?.boolValue == true
        case .response: return schema["writeOnly"]?.boolValue == true
        }
    }
}

// MARK: - Variants

/// One choice of a schema's top-level `oneOf` / `anyOf`.
public struct SchemaVariant: Equatable, Sendable {
    public var index: Int
    public var label: String
}

public enum SchemaVariants {
    /// The variants of the first `oneOf`/`anyOf` at the top of `schema`: on the schema
    /// itself (after following refs) or inside one of its top-level `allOf` members.
    /// This is the combiner `SchemaExample.Options.variant` chooses for.
    public static func variants(of schema: JSONValue, resolver: SchemaResolver? = nil) -> [SchemaVariant] {
        guard let (options, owner) = topCombiner(schema, resolver: resolver) else { return [] }
        let mapping = owner["discriminator"]?["mapping"]?.objectValue
        return options.enumerated().map { index, option in
            let resolved = resolver?.resolve(option) ?? option
            let ref = option["$ref"]?.stringValue
            let mapped = ref.flatMap { ref in mapping?.entries.first { $0.value.stringValue == ref }?.key }
            let label = mapped
                ?? resolved["title"]?.stringValue
                ?? SchemaResolver.refName(option)
                ?? resolved["type"]?.stringValue.map { "\($0) (option \(index + 1))" }
                ?? "Option \(index + 1)"
            return SchemaVariant(index: index, label: label)
        }
    }

    static func topCombiner(_ schema: JSONValue, resolver: SchemaResolver?) -> (options: [JSONValue], owner: JSONValue)? {
        let resolved = resolver?.resolve(schema) ?? schema
        for key in ["oneOf", "anyOf"] {
            if let options = resolved[key]?.arrayValue, !options.isEmpty { return (options, resolved) }
        }
        for member in resolved["allOf"]?.arrayValue ?? [] {
            let m = resolver?.resolve(member) ?? member
            for key in ["oneOf", "anyOf"] {
                if let options = m[key]?.arrayValue, !options.isEmpty { return (options, m) }
            }
        }
        return nil
    }
}

// MARK: - Validation

/// A problem found while checking a value against a schema. `path` is a JSONPath-like
/// location (`$`, `$.items[0].name`).
public struct SchemaIssue: Equatable, Sendable {
    public var path: String
    public var message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

/// A practical subset of JSON Schema / OpenAPI 3.0–3.1 validation, for editing feedback
/// (not a conformance suite): type (incl. `nullable` and type arrays), enum, const,
/// required, properties, additionalProperties: false, items, min/max items, string
/// length and pattern, numeric bounds (3.0 boolean and 3.1 numeric exclusives), allOf /
/// anyOf / oneOf, and `readOnly` properties sent in a request.
public enum SchemaValidator {
    public static func validate(_ value: JSONValue, against schema: JSONValue,
                                resolver: SchemaResolver? = nil,
                                direction: SchemaDirection = .request) -> [SchemaIssue] {
        var walker = Walker(refs: CachingResolver(resolver), direction: direction)
        walker.check(value, schema, path: "$", trail: [])
        return walker.issues
    }

    struct Walker {
        var refs: CachingResolver
        let direction: SchemaDirection
        var issues: [SchemaIssue] = []
        var budget = 20_000
        /// Out of budget: part of the value was left unchecked.
        var isIncomplete = false

        mutating func check(_ value: JSONValue, _ raw: JSONValue, path: String, trail: [String]) {
            budget -= 1
            guard budget > 0 else { isIncomplete = true; return }
            // `trail` holds the refs followed for this same value: a repeat means a
            // schema that references itself without descending (A: allOf [A]). It is
            // reset for child values, so recursive schemas validate values of any depth.
            var trail = trail
            if let ref = raw["$ref"]?.stringValue {
                if trail.contains(ref) { return }
                trail.append(ref)
            }
            let schema = refs.resolve(raw)
            guard schema.objectValue != nil else { return }        // `true`/`{}`-like schemas accept anything

            if let allOf = schema["allOf"]?.arrayValue {
                for member in allOf { check(value, member, path: path, trail: trail) }
            }
            if let anyOf = schema["anyOf"]?.arrayValue, !anyOf.isEmpty {
                // Stops at the first match, or at the first branch too large to check.
                if !anyOf.contains(where: { matches(value, $0, trail: trail) != false }) {
                    issues.append(SchemaIssue(path: path, message: "doesn't match any of the allowed shapes (anyOf)"))
                }
            }
            if let oneOf = schema["oneOf"]?.arrayValue, !oneOf.isEmpty {
                let results = oneOf.map { matches(value, $0, trail: trail) }
                let count = results.filter { $0 == true }.count
                if results.contains(nil) {
                    // Too large to check in full: no verdict rather than a false one.
                } else if count == 0 {
                    issues.append(SchemaIssue(path: path, message: "doesn't match any of the allowed shapes (oneOf)"))
                } else if count > 1 {
                    issues.append(SchemaIssue(path: path, message: "matches \(count) shapes; oneOf allows exactly one"))
                }
            }

            if !typeMatches(value, schema) {
                issues.append(SchemaIssue(path: path, message: "expected \(typeLabel(schema)), got \(kind(value))"))
                return
            }
            if let options = schema["enum"]?.arrayValue, !options.contains(where: { $0.semanticallyEquals(value) }) {
                let shown = options.prefix(6).map { $0.serialized(pretty: false) }.joined(separator: ", ")
                issues.append(SchemaIssue(path: path, message: "must be one of \(shown)\(options.count > 6 ? ", …" : "")"))
            }
            if let constant = schema["const"], !constant.semanticallyEquals(value) {
                issues.append(SchemaIssue(path: path, message: "must be \(constant.serialized(pretty: false))"))
            }

            switch value {
            case .object(let object):
                checkObject(object, schema, path: path, trail: trail)
            case .array(let items):
                if let min = schema["minItems"]?.intValue, items.count < min {
                    issues.append(SchemaIssue(path: path, message: "needs at least \(min) item(s)"))
                }
                if let max = schema["maxItems"]?.intValue, items.count > max {
                    issues.append(SchemaIssue(path: path, message: "allows at most \(max) item(s)"))
                }
                if let itemSchema = schema["items"] {
                    for (index, item) in items.enumerated() {
                        check(item, itemSchema, path: "\(path)[\(index)]", trail: [])
                    }
                }
            case .string(let string):
                if let min = schema["minLength"]?.intValue, string.count < min {
                    issues.append(SchemaIssue(path: path, message: "must be at least \(min) character(s)"))
                }
                if let max = schema["maxLength"]?.intValue, string.count > max {
                    issues.append(SchemaIssue(path: path, message: "must be at most \(max) character(s)"))
                }
                if let pattern = schema["pattern"]?.stringValue,
                   let regex = try? NSRegularExpression(pattern: pattern),
                   regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) == nil {
                    issues.append(SchemaIssue(path: path, message: "doesn't match the pattern \(pattern)"))
                }
            case .number:
                checkNumber(value.doubleValue ?? 0, schema, path: path)
            default:
                break
            }
        }

        mutating func checkObject(_ object: JSONObject, _ schema: JSONValue, path: String, trail: [String]) {
            let properties = schema["properties"]?.objectValue
            for name in schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] where !object.contains(name) {
                // A required readOnly property is not expected in a request (and vice versa).
                if let property = properties?[name], direction.excludes(refs.resolve(property)) { continue }
                issues.append(SchemaIssue(path: path, message: "missing required property \"\(name)\""))
            }
            for (key, child) in object.entries {
                let childPath = Self.childPath(path, key)
                if let property = properties?[key] {
                    let resolved = refs.resolve(property)
                    if direction == .request, resolved["readOnly"]?.boolValue == true {
                        issues.append(SchemaIssue(path: childPath, message: "is read-only; the server ignores or rejects it in a request"))
                    }
                    check(child, property, path: childPath, trail: [])
                } else if let additional = schema["additionalProperties"] {
                    if additional.boolValue == false {
                        issues.append(SchemaIssue(path: childPath, message: "is not a known property"))
                    } else if additional.objectValue != nil {
                        check(child, additional, path: childPath, trail: [])
                    }
                }
            }
        }

        mutating func checkNumber(_ number: Double, _ schema: JSONValue, path: String) {
            if let min = schema["minimum"]?.doubleValue {
                let exclusive = schema["exclusiveMinimum"]?.boolValue == true
                if exclusive ? number <= min : number < min {
                    issues.append(SchemaIssue(path: path, message: "must be \(exclusive ? ">" : "≥") \(Self.format(min))"))
                }
            }
            if let min = schema["exclusiveMinimum"]?.doubleValue, number <= min {
                issues.append(SchemaIssue(path: path, message: "must be > \(Self.format(min))"))
            }
            if let max = schema["maximum"]?.doubleValue {
                let exclusive = schema["exclusiveMaximum"]?.boolValue == true
                if exclusive ? number >= max : number > max {
                    issues.append(SchemaIssue(path: path, message: "must be \(exclusive ? "<" : "≤") \(Self.format(max))"))
                }
            }
            if let max = schema["exclusiveMaximum"]?.doubleValue, number >= max {
                issues.append(SchemaIssue(path: path, message: "must be < \(Self.format(max))"))
            }
            if let multiple = schema["multipleOf"]?.doubleValue, multiple > 0 {
                let ratio = number / multiple
                if abs(ratio - ratio.rounded()) > 1e-9 {
                    issues.append(SchemaIssue(path: path, message: "must be a multiple of \(Self.format(multiple))"))
                }
            }
        }

        /// Whether `value` satisfies `schema`, without recording issues. Nil when the
        /// budget ran out before a problem was found.
        mutating func matches(_ value: JSONValue, _ schema: JSONValue, trail: [String]) -> Bool? {
            var probe = Walker(refs: refs, direction: direction, budget: budget / 4)
            probe.check(value, schema, path: "$", trail: trail)
            budget -= max(0, budget / 4 - probe.budget)
            refs = probe.refs
            if !probe.issues.isEmpty { return false }
            return probe.isIncomplete ? nil : true
        }

        func typeMatches(_ value: JSONValue, _ schema: JSONValue) -> Bool {
            var types: [String]
            if let list = schema["type"]?.arrayValue {
                types = list.compactMap(\.stringValue)
            } else if let single = schema["type"]?.stringValue {
                types = [single]
            } else {
                return true
            }
            if schema["nullable"]?.boolValue == true { types.append("null") }
            return types.contains { type in
                switch (type, value) {
                case ("null", .null), ("boolean", .bool), ("string", .string),
                     ("array", .array), ("object", .object), ("number", .number): return true
                case ("integer", .number(let lexeme)):
                    if let d = Double(lexeme) { return d.rounded() == d }
                    return false
                default: return false
                }
            }
        }

        func typeLabel(_ schema: JSONValue) -> String {
            if let list = schema["type"]?.arrayValue { return list.compactMap(\.stringValue).joined(separator: " or ") }
            let base = schema["type"]?.stringValue ?? "value"
            return schema["nullable"]?.boolValue == true ? "\(base) or null" : base
        }

        func kind(_ value: JSONValue) -> String {
            switch value {
            case .null: return "null"
            case .bool: return "boolean"
            case .number(let lexeme): return (Double(lexeme).map { $0.rounded() == $0 } ?? false) ? "integer" : "number"
            case .string: return "string"
            case .array: return "array"
            case .object: return "object"
            }
        }

        static func childPath(_ path: String, _ key: String) -> String {
            let simple = key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && !key.isEmpty
            return simple ? "\(path).\(key)" : "\(path)['\(key)']"
        }

        static func format(_ number: Double) -> String {
            number.rounded() == number && abs(number) < 1e15 ? String(Int(number)) : String(number)
        }
    }
}

// MARK: - Parameter hints

/// A value the editor can offer for a parameter, with where it came from.
public struct ParameterSuggestion: Equatable, Sendable {
    public enum Source: String, Sendable { case `enum`, `default`, example, boolean }
    public var value: String
    public var source: Source
    /// For named `examples`: the example's key or summary.
    public var label: String?
}

public enum ParameterHints {
    /// Values worth offering for `param`, most specific first, without duplicates:
    /// enum values (also of array items), the default, `example`, named `examples`,
    /// and `true`/`false` for booleans.
    public static func suggestions(for param: ApiParameter, resolver: SchemaResolver? = nil) -> [ParameterSuggestion] {
        var result: [ParameterSuggestion] = []
        var seen = Set<String>()
        func add(_ value: JSONValue?, _ source: ParameterSuggestion.Source, label: String? = nil) {
            guard let value, let text = RequestBuilder.stringify(value), !text.isEmpty,
                  seen.insert(text).inserted else { return }
            result.append(ParameterSuggestion(value: text, source: source, label: label))
        }
        let schema = param.schema.map { resolver?.resolve($0) ?? $0 }
        let items = schema?["items"].map { resolver?.resolve($0) ?? $0 }
        for value in schema?["enum"]?.arrayValue ?? items?["enum"]?.arrayValue ?? [] { add(value, .enum) }
        add(schema?["default"], .default)
        add(param.example, .example)
        for (key, example) in param.examples?.objectValue?.entries ?? [] {
            let resolved = resolver?.resolve(example) ?? example
            add(resolved["value"], .example, label: resolved["summary"]?.stringValue ?? key)
        }
        if schema?["type"]?.stringValue == "boolean" {
            add(.bool(true), .boolean)
            add(.bool(false), .boolean)
        }
        return result
    }

    /// Why `value` (as typed in the editor) doesn't fit `param`'s schema, or nil. Text
    /// with `{{variables}}` isn't checked: it is only known after substitution. Array
    /// parameters check each comma-separated part against the item schema.
    public static func problem(with value: String, for param: ApiParameter, resolver: SchemaResolver? = nil) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("{{"), let raw = param.schema else { return nil }
        let schema = resolver?.resolve(raw) ?? raw
        if schema["type"]?.stringValue == "array" {
            let items = schema["items"].map { resolver?.resolve($0) ?? $0 } ?? [:]
            for part in trimmed.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if let problem = scalarProblem(part, items) { return "\(part): \(problem)" }
            }
            return nil
        }
        return scalarProblem(trimmed, schema)
    }

    static func scalarProblem(_ text: String, _ schema: JSONValue) -> String? {
        let value: JSONValue
        switch schema["type"]?.stringValue {
        case "integer":
            guard Int(text) != nil else { return "expected an integer" }
            value = .number(text)
        case "number":
            guard Double(text) != nil else { return "expected a number" }
            value = .number(text)
        case "boolean":
            guard text == "true" || text == "false" else { return "expected true or false" }
            value = .bool(text == "true")
        default:
            value = .string(text)
        }
        return SchemaValidator.validate(value, against: schema).first?.message
    }

    /// A one-line description of a parameter schema, e.g. `string · date-time`,
    /// `integer · 1…100`, `array of string · comma-separated`.
    public static func summary(of param: ApiParameter, resolver: SchemaResolver? = nil) -> String? {
        guard let raw = param.schema else { return nil }
        let schema = resolver?.resolve(raw) ?? raw
        var parts: [String] = []
        let type = schema["type"]?.stringValue ?? schema["type"]?.arrayValue?.compactMap(\.stringValue).joined(separator: " | ")
        if type == "array" {
            let items = schema["items"].map { resolver?.resolve($0) ?? $0 }
            parts.append("array of \(items?["type"]?.stringValue ?? "values")")
            if param.location == "query" {
                switch ParameterStyle(param) {
                case .form(explode: true): parts.append("repeated (name=a&name=b)")
                case .form(explode: false): parts.append("comma-separated")
                case .spaceDelimited: parts.append("space-separated")
                case .pipeDelimited: parts.append("pipe-separated")
                default: break
                }
            } else {
                parts.append("comma-separated")
            }
        } else if let type {
            parts.append(type)
        }
        if let format = schema["format"]?.stringValue { parts.append(format) }
        let min = schema["minimum"]?.serialized(pretty: false) ?? schema["minLength"].map { "\($0.serialized(pretty: false)) chars" }
        let max = schema["maximum"]?.serialized(pretty: false) ?? schema["maxLength"].map { "\($0.serialized(pretty: false)) chars" }
        switch (min, max) {
        case let (min?, max?): parts.append("\(min)…\(max)")
        case let (min?, nil): parts.append("≥ \(min)")
        case let (nil, max?): parts.append("≤ \(max)")
        default: break
        }
        if let pattern = schema["pattern"]?.stringValue { parts.append("pattern \(pattern)") }
        let itemSchema = schema["items"].map { resolver?.resolve($0) ?? $0 }
        if let options = (schema["enum"] ?? itemSchema?["enum"])?.arrayValue, !options.isEmpty {
            parts.append(options.count == 1 ? "1 value" : "one of \(options.count) values")
        }
        if schema["deprecated"]?.boolValue == true || param.raw["deprecated"]?.boolValue == true { parts.append("deprecated") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// How a parameter value is serialized (OpenAPI `style` / `explode`).
enum ParameterStyle: Equatable {
    case simple
    case form(explode: Bool)
    case spaceDelimited
    case pipeDelimited
    case deepObject

    init(_ param: ApiParameter) {
        let style = param.raw["style"]?.stringValue
        let explode = param.raw["explode"]?.boolValue
        switch style ?? (param.location == "query" || param.location == "cookie" ? "form" : "simple") {
        case "form": self = .form(explode: explode ?? true)
        case "spaceDelimited": self = .spaceDelimited
        case "pipeDelimited": self = .pipeDelimited
        case "deepObject": self = .deepObject
        default: self = .simple
        }
    }
}
