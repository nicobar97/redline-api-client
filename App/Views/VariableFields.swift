import SwiftUI
import ContractKit

/// A text field that autocompletes `{{variables}}`: typing `{{` opens the native
/// suggestion list with the variables in scope (environment + collection), filtered
/// as you type; picking one completes `{{name}}`.
struct VariableTextField: View {
    @Environment(AppModel.self) private var model
    private let placeholder: String
    @Binding private var text: String

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textInputSuggestions {
                if let partial = VariableCompletion.partial(in: text) {
                    ForEach(VariableCompletion.matches(model.variableSuggestions, prefix: partial.prefix)) { suggestion in
                        VariableSuggestionRow(suggestion: suggestion)
                            .textInputCompletion(VariableCompletion.complete(text, with: suggestion.name)?.text ?? text)
                    }
                }
            }
    }
}

/// A body editor with `{{` autocomplete: while the caret follows an unclosed `{{`,
/// matching variables appear under the editor; clicking one inserts it at the caret.
/// (`TextEditor` has no suggestion list, so this is an inline strip instead.)
struct VariableTextEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    var minHeight: CGFloat = 140
    @State private var selection: TextSelection?

    private var caret: String.Index? {
        guard case .selection(let range)? = selection?.indices, range.isEmpty,
              range.upperBound <= text.endIndex else { return nil }
        return range.upperBound
    }

    private var matches: [VariableSuggestion] {
        guard let caret, let partial = VariableCompletion.partial(in: text, caret: caret) else { return [] }
        return VariableCompletion.matches(model.variableSuggestions, prefix: partial.prefix)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            TextEditor(text: $text, selection: $selection)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .writingToolsBehavior(.disabled)
                .frame(minHeight: minHeight)
            if !matches.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DS.space1) {
                        Image(systemName: "curlybraces").font(.caption).foregroundStyle(.secondary)
                        ForEach(matches.prefix(12)) { suggestion in
                            Button("{{\(suggestion.name)}}") { insert(suggestion) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .font(.system(.caption, design: .monospaced))
                                .help(suggestion.isSecret ? "Secret (\(suggestion.scope.rawValue))"
                                                          : "\(suggestion.preview) (\(suggestion.scope.rawValue))")
                        }
                    }
                }
            }
        }
    }

    private func insert(_ suggestion: VariableSuggestion) {
        guard let result = VariableCompletion.complete(text, with: suggestion.name, caret: caret) else { return }
        text = result.text
        selection = TextSelection(insertionPoint: result.caret)
    }
}

private struct VariableSuggestionRow: View {
    let suggestion: VariableSuggestion

    var body: some View {
        HStack(spacing: DS.space2) {
            Image(systemName: suggestion.isSecret ? "lock.fill" : "curlybraces")
                .foregroundStyle(.secondary)
            Text(suggestion.name).font(.system(.body, design: .monospaced))
            Spacer(minLength: DS.space3)
            Text(suggestion.isSecret ? suggestion.scope.rawValue : suggestion.preview)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
