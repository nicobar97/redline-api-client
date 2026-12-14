import SwiftUI
import ContractKit

/// One contract parameter: its value field, the values the spec suggests (enum,
/// default, examples, true/false), a readable schema line, and a hint when the typed
/// value doesn't fit. Edits stay in memory (third layer) until ⌘S writes them to the
/// Overlay as `example`; "Use Spec Value" restores the provider's value.
struct ParameterCard: View {
    @Environment(AppModel.self) private var model
    let operation: ApiOperation
    let param: ApiParameter

    private var requestKey: String { model.currentRequestKey ?? operation.id }
    private var paramKey: String { "\(param.location):\(param.name)" }
    private var committed: String { param.example.flatMap(RequestBuilder.stringify) ?? "" }
    private var resolver: SchemaResolver? { model.projection?.resolver }

    private var value: Binding<String> {
        Binding {
            model.edits(for: requestKey).parameterValues[paramKey] ?? committed
        } set: { newValue in
            model.mutateEdits(for: requestKey, operation: operation) {
                $0.parameterValues[paramKey] = newValue == committed ? nil : newValue
            }
        }
    }

    var body: some View {
        let current = value.wrappedValue
        let suggestions = ParameterHints.suggestions(for: param, resolver: resolver)
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                MonoText(param.name, size: 12).fontWeight(.semibold)
                Badge(param.location, .secondary)
                if param.required { Badge("required", .red) }
                if param.raw["deprecated"]?.boolValue == true { Badge("deprecated", .orange) }
                Spacer()
                if current != committed { Badge("unsaved") }
            }
            if let description = param.description, !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.space2) {
                VariableTextField(placeholder, text: value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                if !suggestions.isEmpty || current != committed {
                    suggestionMenu(suggestions, current: current)
                }
            }
            footer(current)
        }
        .contentCard()
    }

    private func suggestionMenu(_ suggestions: [ParameterSuggestion], current: String) -> some View {
        Menu {
            ForEach(suggestions, id: \.value) { suggestion in
                Button {
                    value.wrappedValue = suggestion.value
                } label: {
                    if suggestion.value == current {
                        Label(title(suggestion), systemImage: "checkmark")
                    } else {
                        Text(title(suggestion))
                    }
                }
            }
            if current != committed {
                if !suggestions.isEmpty { Divider() }
                Button("Use Spec Value") { value.wrappedValue = committed }
            }
        } label: {
            Image(systemName: "chevron.up.chevron.down")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(suggestions.isEmpty ? "Restore the spec's value" : "Values from the spec")
        .accessibilityLabel("Suggested values for \(param.name)")
    }

    private func title(_ suggestion: ParameterSuggestion) -> String {
        switch suggestion.source {
        case .enum, .boolean: return suggestion.value
        case .default: return "\(suggestion.value)  (default)"
        case .example: return suggestion.label.map { "\(suggestion.value)  (\($0))" } ?? "\(suggestion.value)  (example)"
        }
    }

    @ViewBuilder private func footer(_ current: String) -> some View {
        let summary = ParameterHints.summary(of: param, resolver: resolver)
        let problem = ParameterHints.problem(with: current, for: param, resolver: resolver)
        if summary != nil || problem != nil || (param.required && current.isEmpty) {
            HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                if let summary {
                    Text(summary)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.space2)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if param.required && current.isEmpty {
                    Label("Required", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var placeholder: String {
        if let def = param.schema?["default"].flatMap(RequestBuilder.stringify) { return "default: \(def)" }
        if let first = ParameterHints.suggestions(for: param, resolver: resolver).first { return "e.g. \(first.value)" }
        return param.required ? "required" : "optional"
    }
}
