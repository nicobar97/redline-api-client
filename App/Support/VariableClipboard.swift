import Foundation
import ContractKit

/// One variable as the editor shows it (secret values already read from the Keychain).
struct VariableItem: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var value: String
    var isSecret: Bool
}

/// Text formats for copying and pasting variables.
enum VariableClipboard {
    struct Parsed: Equatable {
        var name: String
        var value: String
        /// nil when the format doesn't say (keep an existing variable's flag).
        var isSecret: Bool?
    }

    static func dotenv(_ items: [VariableItem]) -> String {
        items.map { "\($0.name)=\(quoted($0.value))" }.joined(separator: "\n")
    }

    static func json(_ items: [VariableItem]) -> String {
        JSONValue.object(JSONObject(items.map { (key: $0.name, value: JSONValue.string($0.value)) })).serialized()
    }

    static func parse(_ text: String) -> [Parsed] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["), let json = try? JSONValue.parse(trimmed) {
            return parseJSON(json)
        }
        return trimmed.split(whereSeparator: \.isNewline).compactMap { parseLine(String($0)) }
    }

    /// `{"k": "v"}`, a Postman environment `{"values": [...]}` or a variable list `[{key, value}]`.
    private static func parseJSON(_ json: JSONValue) -> [Parsed] {
        if let list = json["values"]?.arrayValue ?? json["variable"]?.arrayValue ?? json.arrayValue {
            return list.compactMap { entry in
                guard let key = entry["key"]?.stringValue, !key.isEmpty,
                      entry["enabled"]?.boolValue != false, entry["disabled"]?.boolValue != true else { return nil }
                let type = entry["type"]?.stringValue
                return Parsed(name: key, value: scalar(entry["value"]) ?? "",
                              isSecret: type == nil ? nil : type == "secret")
            }
        }
        return json.objectValue?.entries.compactMap { key, value in
            scalar(value).map { Parsed(name: key, value: $0, isSecret: nil) }
        } ?? []
    }

    private static func parseLine(_ raw: String) -> Parsed? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { return nil }
        if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
        // The earliest separator wins: `url: https://a?b=c` splits at ":", `K=https://…` at "=".
        let separators: [Character] = ["=", "\t", ":"]
        guard let index = separators.compactMap({ line.firstIndex(of: $0) }).min() else { return nil }
        let name = line[..<index].trimmingCharacters(in: .whitespaces)
        let value = line[line.index(after: index)...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains(" ") else { return nil }
        return Parsed(name: name, value: unquoted(value), isSecret: nil)
    }

    private static func scalar(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let s)?: return s
        case .number(let n)?: return n
        case .bool(let b)?: return b ? "true" : "false"
        case .null?: return ""
        default: return nil
        }
    }

    private static func quoted(_ value: String) -> String {
        value.contains(where: { $0.isWhitespace || $0 == "#" || $0 == "\"" })
            ? "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            : value
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else {
            return value
        }
        let inner = String(value.dropFirst().dropLast())
        return first == "\"" ? inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") : inner
    }
}
