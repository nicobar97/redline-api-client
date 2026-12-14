import SwiftUI
import ContractKit

/// A text field that autocompletes `{{variables}}`: typing `{{` anywhere opens the
/// completion list (environment + collection variables), filtered as you type.
struct VariableTextField: View {
    private let placeholder: String
    @Binding private var text: String

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .variableCompletion(text: $text)
    }
}

/// The body editor, with the same `{{` completion list at the caret.
struct VariableTextEditor: View {
    @Binding var text: String
    var minHeight: CGFloat = 140

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .writingToolsBehavior(.disabled)
            .autocorrectionDisabled()
            .frame(minHeight: minHeight)
            .variableCompletion(text: $text)
    }
}
