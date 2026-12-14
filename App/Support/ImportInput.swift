import Foundation
import ContractKit

/// What a piece of pasted text is, when it is something Redline can import as-is.
/// Used to import immediately on paste; nil means "not (yet) importable" and the
/// user can still press Return to get the specific error.
enum ImportInput: Equatable {
    case curl
    case url
    case postman
    case openAPI

    static func recognize(_ text: String) -> ImportInput? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("curl ") {
            return (try? CurlRequestParser.parse(value)) != nil ? .curl : nil
        }
        if !value.contains(where: \.isWhitespace), let url = URL(string: value),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.contains(".") == true
            || url.host == "localhost" {
            return .url
        }
        let document: JSONValue?
        switch SourceStore.Format.detect(from: Data(value.utf8)) {
        case .json: document = try? JSONValue.parse(value)
        case .yaml: document = try? YAMLBridge.parse(value)
        }
        guard let document else { return nil }
        if PostmanCollection.isPostmanCollection(document) { return .postman }
        if document["openapi"]?.stringValue?.hasPrefix("3.") == true { return .openAPI }
        return nil
    }
}
