import Foundation

/// Generates a request-body skeleton from an OpenAPI/JSON Schema so the editor can
/// prefill a useful starting point even when the spec provides no explicit example.
///
/// Local `$ref`s are followed through a `SchemaResolver` (real specs put almost every
/// body behind `#/components/schemas/…`); recursive schemas stop at the first repeat,
/// and a node budget bounds wide or deep graphs.
public enum SchemaExample {
    public struct Options: Sendable {
        /// Which branch of the top-level `oneOf`/`anyOf` to generate (see
        /// `SchemaVariants.variants`). Nested combiners use their first branch.
        public var variant: Int
        /// Only properties listed in `required`.
        public var requiredOnly: Bool
        public var direction: SchemaDirection

        public init(variant: Int = 0, requiredOnly: Bool = false, direction: SchemaDirection = .request) {
            self.variant = variant
            self.requiredOnly = requiredOnly
            self.direction = direction
        }
    }

    public static func generate(_ schema: JSONValue, resolver: SchemaResolver? = nil,
                                options: Options = Options()) -> JSONValue {
        var generator = Generator(refs: CachingResolver(resolver), options: options)
        return generator.value(schema, depth: 0, trail: [])
    }

    /// `value` as an `application/x-www-form-urlencoded` body: top-level object
    /// members as `key=value` pairs, arrays as repeated keys, nested objects as JSON
    /// text. Nil when `value` is not an object.
    public static func formEncoded(_ value: JSONValue) -> String? {
        guard let object = value.objectValue else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        var pairs: [String] = []
        for (key, member) in object.entries {
            let values: [JSONValue] = member.arrayValue ?? [member]
            for item in values {
                let text = RequestBuilder.stringify(item) ?? (item.isNull ? "" : item.serialized(pretty: false))
                pairs.append("\(encode(key))=\(encode(text))")
            }
        }
        return pairs.joined(separator: "&")
    }

    /// Kept for call sites without a document: no `$ref` resolution.
    public static func generate(_ schema: JSONValue, depth: Int) -> JSONValue {
        generate(schema)
    }

    struct Generator {
        var refs: CachingResolver
        let options: Options
        var budget = 5_000
        var variantUsed = false

        mutating func value(_ raw: JSONValue, depth: Int, trail: [String]) -> JSONValue {
            budget -= 1
            guard budget > 0, depth < 32 else { return .null }
            var trail = trail
            if let ref = raw["$ref"]?.stringValue {
                // Recursive schema (a tree node containing nodes): stop at the repeat.
                if trail.contains(ref) { return placeholderForCycle(refs.resolve(raw)) }
                trail.append(ref)
            }
            let schema = refs.resolve(raw)
            guard schema.objectValue != nil else { return .null }

            if let example = schema["example"] { return example }
            if let first = schema["examples"]?.arrayValue?.first { return first }  // OAS 3.1 / JSON Schema
            if let def = schema["default"] { return def }
            if let constant = schema["const"] { return constant }
            if let first = schema["enum"]?.arrayValue?.first { return first }

            for combiner in ["oneOf", "anyOf"] {
                if let branches = schema[combiner]?.arrayValue, !branches.isEmpty {
                    let index = chooseBranch(count: branches.count)
                    let chosen = value(branches[index], depth: depth + 1, trail: trail)
                    // A base object schema next to the combiner: merge both. A branch that
                    // only narrows it (`{required: [a]}`) has no value of its own.
                    if type(of: schema) == "object", case .object(var base) = objectValue(schema, depth: depth, trail: trail) {
                        guard case .object(let extra) = chosen else { return .object(base) }
                        for (key, value) in extra.entries { base.set(key, value) }
                        return .object(base)
                    }
                    return chosen
                }
            }
            if let members = schema["allOf"]?.arrayValue {
                var merged = JSONObject()
                var scalar: JSONValue?
                for member in members {
                    switch value(member, depth: depth + 1, trail: trail) {
                    case .object(let object): for (key, value) in object.entries { merged.set(key, value) }
                    case .null: break
                    case let other: scalar = scalar ?? other
                    }
                }
                if schema["properties"] != nil, case .object(let own) = objectValue(schema, depth: depth, trail: trail) {
                    for (key, value) in own.entries { merged.set(key, value) }
                }
                return merged.isEmpty ? (scalar ?? .object(merged)) : .object(merged)
            }

            switch type(of: schema) {
            case "object": return objectValue(schema, depth: depth, trail: trail)
            case "array":
                let item = value(schema["items"] ?? .object(JSONObject()), depth: depth + 1, trail: trail)
                return .array(item.isNull && schema["items"] == nil ? [] : [item])
            case "integer": return .number(bound(schema) ?? "0")
            case "number": return .number(bound(schema) ?? "0")
            case "boolean": return .bool(false)
            case "null": return .null
            default: return .string(placeholder(format: schema["format"]?.stringValue))
            }
        }

        mutating func objectValue(_ schema: JSONValue, depth: Int, trail: [String]) -> JSONValue {
            var object = JSONObject()
            let required = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            for (key, property) in schema["properties"]?.objectValue?.entries ?? [] {
                if options.requiredOnly && !required.contains(key) { continue }
                let resolved = refs.resolve(property)
                if options.direction.excludes(resolved) { continue }
                object.set(key, value(property, depth: depth + 1, trail: trail))
            }
            return .object(object)
        }

        mutating func chooseBranch(count: Int) -> Int {
            guard !variantUsed else { return 0 }
            variantUsed = true
            return min(max(options.variant, 0), count - 1)
        }

        func type(of schema: JSONValue) -> String {
            // OpenAPI 3.1 type arrays: the first non-null type.
            if let types = schema["type"]?.arrayValue {
                return types.compactMap(\.stringValue).first { $0 != "null" } ?? "null"
            }
            if let type = schema["type"]?.stringValue { return type }
            if schema["properties"] != nil { return "object" }
            if schema["items"] != nil { return "array" }
            return "string"
        }

        func placeholderForCycle(_ schema: JSONValue) -> JSONValue {
            switch type(of: schema) {
            case "array": return .array([])
            case "object": return .object(JSONObject())
            default: return .null
            }
        }

        /// The smallest allowed value when the schema sets one, so the skeleton is valid.
        func bound(_ schema: JSONValue) -> String? {
            if let min = schema["minimum"], case .number(let lexeme) = min { return lexeme }
            // The next whole number. Decimal: bounds can lie past what Int holds.
            guard case .number(let lexeme)? = schema["exclusiveMinimum"], var bound = Decimal(string: lexeme) else { return nil }
            var floor = Decimal()
            NSDecimalRound(&floor, &bound, 0, .down)
            return "\(floor + 1)"
        }

        func placeholder(format: String?) -> String {
            switch format {
            case "date-time": return "2026-01-01T00:00:00Z"
            case "date": return "2026-01-01"
            case "time": return "00:00:00Z"
            case "uuid": return "00000000-0000-0000-0000-000000000000"
            case "email": return "user@example.com"
            case "uri", "url": return "https://example.com"
            case "hostname": return "example.com"
            case "ipv4": return "192.0.2.1"
            case "ipv6": return "2001:db8::1"
            case "byte": return "ZXhhbXBsZQ=="
            default: return ""
            }
        }
    }
}
