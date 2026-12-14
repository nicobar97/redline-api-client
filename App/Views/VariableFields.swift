import SwiftUI
import ContractKit

/// A text field that autocompletes `{{variables}}`: typing `{{` anywhere opens the
/// completion list (environment + collection variables), filtered as you type.
struct VariableTextField: View {
    private let placeholder: String
    @Binding private var text: String
    private let isFocused: FocusState<Bool>.Binding?

    init(_ placeholder: String, text: Binding<String>, isFocused: FocusState<Bool>.Binding? = nil) {
        self.placeholder = placeholder
        _text = text
        self.isFocused = isFocused
    }

    var body: some View {
        if let isFocused {
            TextField(placeholder, text: $text)
                .focused(isFocused)
                .variableCompletion(text: $text)
        } else {
            TextField(placeholder, text: $text)
                .variableCompletion(text: $text)
        }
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

/// A credential field (token, password, API key value). A secret typed or pasted
/// in stays masked (the eye shows it); a `{{variable}}` reference is shown as
/// typed, since it names the secret rather than being it. The `{{ }}` menu picks a
/// variable, the Keychain-stored secret ones first; Send resolves it, so the
/// credential lives once, in the collection's or environment's variables.
struct SecretField: View {
    @Environment(AppModel.self) private var model
    private let placeholder: String
    @Binding private var text: String
    @State private var revealed = false

    init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        _text = text
    }

    var body: some View {
        let reference = Self.isVariableReference(text)
        HStack(spacing: DS.space1) {
            Group {
                if reference || revealed {
                    VariableTextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                        .variableCompletion(text: $text)
                }
            }
            .textFieldStyle(.roundedBorder)
            if !reference, !text.isEmpty {
                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(revealed ? "Hide" : "Show")
                .accessibilityLabel(revealed ? "Hide \(placeholder)" : "Show \(placeholder)")
            }
            variableMenu
        }
    }

    private var variableMenu: some View {
        let suggestions = model.variableSuggestions
        let secret = suggestions.filter(\.isSecret)
        let plain = suggestions.filter { !$0.isSecret }
        return Menu {
            if suggestions.isEmpty {
                Text("No variables yet: add one in the collection's Variables tab")
            }
            if !secret.isEmpty {
                Section("Secret") {
                    ForEach(secret) { item in
                        Button("\(item.name) · \(item.scope.rawValue)", systemImage: "lock.fill") { use(item) }
                    }
                }
            }
            if !plain.isEmpty {
                Section("Variables") {
                    ForEach(plain) { item in
                        Button("\(item.name) · \(item.scope.rawValue)", systemImage: "curlybraces") { use(item) }
                    }
                }
            }
        } label: {
            Image(systemName: "curlybraces")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Use a variable, such as a secret collection variable")
        .accessibilityLabel("Use a variable for \(placeholder)")
    }

    private func use(_ item: VariableSuggestion) {
        text = "{{\(item.name)}}"
        revealed = false
    }

    /// The whole value is one `{{name}}`, nothing else.
    static func isVariableReference(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{{"), trimmed.hasSuffix("}}"), trimmed.count > 4 else { return false }
        let name = trimmed.dropFirst(2).dropLast(2)
        return !name.contains("{") && !name.contains("}") && !name.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
