import SwiftUI
import AppKit
import ContractKit

/// Paste-mode import: raw OpenAPI JSON/YAML text, validated live before storage.
struct PasteImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Binding var isPresented: Bool
    @State private var text = ""
    @State private var name = ""
    @State private var validationMessage = ""
    @State private var validationOK = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste OpenAPI Document").font(.headline)
            Text("JSON or YAML — detected automatically. The text is stored byte-for-byte as an immutable source snapshot; your customizations go into the Overlay, never the source.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                TextField("Name (optional — defaults to info.title)", text: $name)
                    .textFieldStyle(.roundedBorder)
                Button {
                    if let clipboard = NSPasteboard.general.string(forType: .string) {
                        text = clipboard
                    }
                } label: {
                    Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                }
            }

            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 280)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .overlay(alignment: .topTrailing) {
                    if text.isEmpty {
                        Text("openapi: 3.1.0\ninfo:\n  title: …")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(10)
                            .allowsHitTesting(false)
                    }
                }

            HStack(spacing: 6) {
                if !validationMessage.isEmpty {
                    Image(systemName: validationOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(validationOK ? Color.green : Color.orange)
                    Text(validationMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Import") {
                    if model.importPastedText(text, displayName: name) {
                        isPresented = false
                        text = ""
                        name = ""
                        validationMessage = ""
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
        .task(id: text) {
            // Debounce: validate 300 ms after the last edit; .task(id:) cancels the
            // previous run automatically when the text changes again.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            validate()
        }
    }

    private func validate() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            validationMessage = ""
            validationOK = false
            return
        }
        let data = Data(trimmed.utf8)
        let format = SourceStore.Format.detect(from: data)
        do {
            let value: JSONValue
            switch format {
            case .json: value = try JSONValue.parse(data)
            case .yaml: value = try YAMLBridge.parse(trimmed)
            }
            let formatName = format == .json ? "JSON" : "YAML"
            if let version = value["openapi"]?.stringValue {
                if version.hasPrefix("3.") {
                    let title = value["info"]?["title"]?.stringValue
                    validationMessage = "\(formatName) · OpenAPI \(version)" + (title.map { " · \($0)" } ?? "")
                    validationOK = true
                } else {
                    validationMessage = "\(formatName) parsed, but OpenAPI version '\(version)' is not supported (3.0.x / 3.1.x)"
                    validationOK = false
                }
            } else {
                validationMessage = "\(formatName) parsed, but no 'openapi' version field found"
                validationOK = false
            }
        } catch {
            validationOK = false
            validationMessage = String(describing: error)
        }
    }
}