import Foundation
import ContractKit

/// A variable that `{{name}}` can refer to right now, for autocomplete.
struct VariableSuggestion: Identifiable, Equatable {
    enum Scope: String { case environment, collection }
    var id: String { name }
    let name: String
    let scope: Scope
    let isSecret: Bool
    /// The value as shown in a suggestion: secrets masked.
    let preview: String
}

/// `{{` autocomplete: finds the half-typed `{{name` before the caret and completes it.
enum VariableCompletion {
    /// The partial name after an unclosed `{{` that ends at `caret` (end of text when
    /// nil): "" right after typing `{{`, "ba" for `{{ba`. Nil when not completing.
    static func partial(in text: String, caret: String.Index? = nil) -> (prefix: String, range: Range<String.Index>)? {
        let end = caret ?? text.endIndex
        let before = text[..<end]
        guard let open = before.range(of: "{{", options: .backwards) else { return nil }
        let typed = before[open.upperBound...]
        guard typed.allSatisfy(isNameCharacter) else { return nil }
        return (String(typed), open.upperBound..<end)
    }

    /// `text` with the partial at `caret` replaced by `name}}`, and the caret after it.
    static func complete(_ text: String, with name: String, caret: String.Index? = nil) -> (text: String, caret: String.Index)? {
        guard let partial = partial(in: text, caret: caret) else { return nil }
        var result = text
        let afterPartial = result[partial.range.upperBound...]
        // Don't double the closing braces if the user already typed them.
        let insertion = afterPartial.hasPrefix("}}") ? name : name + "}}"
        result.replaceSubrange(partial.range, with: insertion)
        let offset = text.distance(from: text.startIndex, to: partial.range.lowerBound) + name.count + 2
        return (result, result.index(result.startIndex, offsetBy: min(offset, result.count)))
    }

    static func matches(_ suggestions: [VariableSuggestion], prefix: String) -> [VariableSuggestion] {
        let lowered = prefix.lowercased()
        return suggestions.filter { lowered.isEmpty || $0.name.lowercased().hasPrefix(lowered) }
            + suggestions.filter { !lowered.isEmpty && !$0.name.lowercased().hasPrefix(lowered)
                && $0.name.lowercased().contains(lowered) }
    }

    private static func isNameCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "-" || c == "."
    }
}

extension AppModel {
    /// Variables in scope for the selected collection: environment values win over
    /// collection ones with the same name (the substitution precedence).
    var variableSuggestions: [VariableSuggestion] {
        var byName: [String: VariableSuggestion] = [:]
        if let collection = currentCollection {
            for (name, value) in collection.variables {
                byName[name] = .init(name: name, scope: .collection, isSecret: false, preview: value)
            }
            for name in collection.secretVariableNames {
                byName[name] = .init(name: name, scope: .collection, isSecret: true, preview: "••••••")
            }
        }
        if let env = activeEnvironment {
            for (name, value) in env.variables {
                byName[name] = .init(name: name, scope: .environment, isSecret: false, preview: value)
            }
            for name in env.secretVariableNames {
                byName[name] = .init(name: name, scope: .environment, isSecret: true, preview: "••••••")
            }
        }
        return byName.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
