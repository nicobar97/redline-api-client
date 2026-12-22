import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ContractKit

/// Editable variable table shared by collection variables and environments.
///
/// - Inline: rename, edit the value, toggle secret, reveal a secret, delete.
/// - Copy: a value, a `{{name}}` reference, the selected rows (⌘C) or all of them.
/// - Paste (⌘V or the button): `KEY=VALUE` lines (dotenv, `export`, `KEY: VALUE`,
///   tab-separated from a spreadsheet), a JSON object, or a Postman environment /
///   variable list. Existing names are updated (keeping their secret flag).
struct VariablesEditor: View {
    let items: [VariableItem]
    let onSet: (_ name: String, _ value: String, _ secret: Bool) -> Void
    let onRemove: (_ name: String) -> Void

    @State private var selection = Set<String>()
    @State private var newName = ""
    @State private var newValue = ""
    @State private var newSecret = false
    @State private var pasteNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(spacing: DS.space2) {
                Text("\(items.count) variable\(items.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                if let pasteNote {
                    Text(pasteNote).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    paste(NSPasteboard.general.string(forType: .string) ?? "")
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .help("Add or update variables from the clipboard: KEY=VALUE lines, JSON, or a Postman environment")
                Menu {
                    Button("Copy as KEY=VALUE") { Pasteboard.copy(VariableClipboard.dotenv(items)) }
                    Button("Copy as JSON") { Pasteboard.copy(VariableClipboard.json(items)) }
                } label: {
                    Label("Copy All", systemImage: "doc.on.doc")
                }
                .fixedSize()
                .disabled(items.isEmpty)
                .help("Copies values, secrets included")
            }
            .controlSize(.small)

            List(selection: $selection) {
                ForEach(items) { item in
                    VariableRowView(item: item, isTaken: { name in items.contains { $0.name == name } },
                                    onSet: onSet, onRemove: onRemove)
                        .tag(item.name)
                        .contextMenu { rowMenu(item) }
                }
                if items.isEmpty {
                    Text("No variables yet. Add one below, or paste KEY=VALUE lines (⌘V).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 180)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            .onCopyCommand {
                let picked = items.filter { selection.contains($0.name) }
                guard !picked.isEmpty else { return [] }
                return [NSItemProvider(object: VariableClipboard.dotenv(picked) as NSString)]
            }
            .onPasteCommand(of: [.plainText, .utf8PlainText]) { providers in
                for provider in providers {
                    _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                        guard let text = object as? String else { return }
                        Task { @MainActor in paste(text) }
                    }
                }
            }
            .onDeleteCommand {
                for name in selection { onRemove(name) }
                selection.removeAll()
            }

            HStack(spacing: DS.space2) {
                TextField("Name", text: $newName)
                    .frame(width: 150)
                    .onSubmit(add)
                TextField("Value", text: $newValue)
                    .onSubmit(add)
                Toggle("Secret", isOn: $newSecret).toggleStyle(.checkbox)
                Button("Add", action: add)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
        }
    }

    @ViewBuilder
    private func rowMenu(_ item: VariableItem) -> some View {
        Button("Copy Value") { Pasteboard.copy(item.value) }
        Button("Copy as {{\(item.name)}}") { Pasteboard.copy("{{\(item.name)}}") }
        Button("Copy as KEY=VALUE") {
            let picked = selection.contains(item.name) ? items.filter { selection.contains($0.name) } : [item]
            Pasteboard.copy(VariableClipboard.dotenv(picked))
        }
        Divider()
        Button(item.isSecret ? "Make Plain" : "Make Secret") { onSet(item.name, item.value, !item.isSecret) }
        Divider()
        Button("Delete", role: .destructive) { onRemove(item.name) }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        onSet(name, newValue, newSecret)
        newName = ""; newValue = ""; newSecret = false
    }

    private func paste(_ text: String) {
        let parsed = VariableClipboard.parse(text)
        guard !parsed.isEmpty else {
            pasteNote = "Nothing to paste — use KEY=VALUE lines or JSON"
            return
        }
        let existing = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        var added = 0, updated = 0
        for variable in parsed {
            if let current = existing[variable.name] {
                onSet(variable.name, variable.value, variable.isSecret ?? current.isSecret)
                updated += 1
            } else {
                onSet(variable.name, variable.value, variable.isSecret ?? false)
                added += 1
            }
        }
        pasteNote = "Pasted: \(added) added, \(updated) updated"
    }
}

/// One editable row. Name and value edits commit on Return or when the field loses
/// focus, so typing doesn't rewrite the workspace / Keychain on every keystroke.
private struct VariableRowView: View {
    @Environment(\.accent) private var accent
    let item: VariableItem
    /// Whether another variable already has a name: renaming onto it would replace it.
    let isTaken: (_ name: String) -> Bool
    let onSet: (_ name: String, _ value: String, _ secret: Bool) -> Void
    let onRemove: (_ name: String) -> Void

    @State private var name = ""
    @State private var value = ""
    @State private var revealed = false
    @State private var removed = false
    @FocusState private var focus: Field?
    private enum Field { case name, value }

    var body: some View {
        HStack(spacing: DS.space2) {
            Button {
                onSet(item.name, item.value, !item.isSecret)
            } label: {
                Image(systemName: item.isSecret ? "lock.fill" : "lock.open")
                    .foregroundStyle(item.isSecret ? accent : .secondary)
            }
            .buttonStyle(.borderless)
            .help(item.isSecret ? "Secret (Keychain) — click to make plain" : "Plain — click to store in the Keychain")

            TextField("name", text: $name)
                .focused($focus, equals: .name)
                .onSubmit(commit)
                .font(.system(.caption, design: .monospaced).bold())
                .frame(width: 150)

            Group {
                if item.isSecret && !revealed {
                    SecureField("value", text: $value)
                } else {
                    TextField("value", text: $value)
                }
            }
            .focused($focus, equals: .value)
            .onSubmit(commit)
            .font(.system(.caption, design: .monospaced))

            if item.isSecret {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(revealed ? "Hide value" : "Show value")
            }
            Button { Pasteboard.copy("{{\(item.name)}}") } label: {
                Image(systemName: "curlybraces")
            }
            .buttonStyle(.borderless)
            .help("Copy {{\(item.name)}}")
            Button { Pasteboard.copy(item.value) } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy value")
            Button {
                removed = true
                onRemove(item.name)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove variable")
        }
        .textFieldStyle(.plain)
        .font(.caption)
        .padding(.vertical, DS.space0)
        .onAppear { name = item.name; value = item.value }
        .onChange(of: item) { _, newItem in
            if focus == nil { name = newItem.name; value = newItem.value }
        }
        .onChange(of: focus) { old, new in
            if old != nil && new == nil { commit() }
        }
        // Closing the sheet or switching environment while typing keeps the edit.
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard !removed else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed == item.name || !isTaken(trimmed) else {
            name = item.name
            if value != item.value { onSet(item.name, value, item.isSecret) }
            return
        }
        if trimmed != item.name {
            onRemove(item.name)
            onSet(trimmed, value, item.isSecret)
        } else if value != item.value {
            onSet(item.name, value, item.isSecret)
        }
    }
}
