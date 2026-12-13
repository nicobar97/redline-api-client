import Foundation

/// Generates a request-body skeleton from an OpenAPI/JSON Schema so the editor can
/// prefill a useful starting point even when the spec provides no explicit example.
public enum SchemaExample {
    public static func generate(_ schema: JSONValue, depth: Int = 0) -> JSONValue {
        guard depth < 12 else { return .null }
        if let example = schema["example"] { return example }
        if let def = schema["default"] { return def }
        if let enumValues = schema["enum"]?.arrayValue, let first = enumValues.first { return first }
        for combiner in ["oneOf", "anyOf"] {
            if let options = schema[combiner]?.arrayValue, let first = options.first {
                return generate(first, depth: depth + 1)
            }
        }
        if let allOf = schema["allOf"]?.arrayValue {
            var merged = JSONObject()
            for sub in allOf {
                if case .object(let obj) = generate(sub, depth: depth + 1) {
                    for (key, value) in obj.entries { merged.set(key, value) }
                }
            }
            return .object(merged)
        }
        var type = schema["type"]?.stringValue
        if type == nil, schema["properties"] != nil { type = "object" }
        if type == nil { type = "string" }
        // OpenAPI 3.1 nullable type arrays: pick the first non-null type.
        if let types = schema["type"]?.arrayValue {
            type = types.compactMap(\.stringValue).first(where: { $0 != "null" }) ?? "null"
        }
        switch type {
        case "object":
            var obj = JSONObject()
            if let properties = schema["properties"]?.objectValue {
                for (key, value) in properties.entries {
                    obj.set(key, generate(value, depth: depth + 1))
                }
            }
            return .object(obj)
        case "array":
            return .array([generate(schema["items"] ?? .object(JSONObject()), depth: depth + 1)])
        case "integer", "number":
            return .number("0")
        case "boolean":
            return .bool(false)
        case "null":
            return .null
        default:
            return .string("")
        }
    }
}