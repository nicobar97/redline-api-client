import SwiftUI
import ContractKit

/// Presenting the add/import popover (+ button, ⌘N, menu commands).
@MainActor
enum AddMenu {
    /// Ends editing in the focused field first, then opens the popover on the next
    /// run-loop turn. A focused `{{` field (the request URL) owns a suggestion
    /// window; presenting while it still held focus left the popover unopened or
    /// closed it right away.
    static func present(_ model: AppModel) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task { @MainActor in model.isAddMenuPresented = true }
    }
}

struct AddMenuPopover: View {
    @Environment(\.accent) private var accent
    @Binding var input: String
    let onImportFile: () -> Void
    let onImport: (String) -> Void
    let onNewEmptyRequest: () -> Void
    let onNewOperation: () -> Void
    let onNewCollection: () -> Void
    let onNewFolder: () -> Void
    /// The row the arrow keys (or the pointer) are on; Return runs it.
    @State private var highlighted: Int?
    @FocusState private var fieldFocused: Bool

    private struct Item {
        let title: String
        let systemImage: String
        let shortcut: String?
        let action: () -> Void
    }

    private var items: [Item] {
        [
            Item(title: "New Empty Request", systemImage: "plus.rectangle", shortcut: "⌘T", action: onNewEmptyRequest),
            Item(title: "New Request…", systemImage: "plus.rectangle.on.rectangle", shortcut: "⇧⌘N", action: onNewOperation),
            Item(title: "New Collection…", systemImage: "folder.badge.plus", shortcut: nil, action: onNewCollection),
            Item(title: "New Folder…", systemImage: "folder", shortcut: nil, action: onNewFolder),
            Item(title: "Import File (OpenAPI or Postman)…", systemImage: "square.and.arrow.down", shortcut: nil,
                 action: onImportFile),
        ]
    }

    var body: some View {
        let items = items
        VStack(alignment: .leading, spacing: DS.space3) {
            HStack(spacing: DS.space2) {
                Image(systemName: "text.insert")
                    .foregroundStyle(.secondary)
                // Vertical so pasted multi-line JSON/YAML keeps its line breaks.
                TextField("Paste OpenAPI, Postman, cURL, or URL", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .focused($fieldFocused)
                    .onSubmit { onImport(input) }
                    // A paste (many characters at once) of something importable is
                    // imported right away; typing never triggers it.
                    .onChange(of: input) { old, new in
                        guard new.count - old.count > 1, ImportInput.recognize(new) != nil else { return }
                        onImport(new)
                    }
                    // ↑ ↓ move through the actions below, as in a menu; Return runs
                    // the highlighted one (with none highlighted, it imports).
                    .onKeyPress(.downArrow) {
                        highlighted = min((highlighted ?? -1) + 1, items.count - 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard let current = highlighted else { return .ignored }
                        highlighted = current == 0 ? nil : current - 1
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard let index = highlighted else { return .ignored }
                        items[index].action()
                        return .handled
                    }
                Button { onImport(input) } label: {
                    Image(systemName: "arrow.down.circle.fill")
                }
                .buttonStyle(.plain)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Import pasted content")
            }
            .padding(DS.space3)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: DS.cornerMedium))

            Text("Imports as soon as you paste: OpenAPI or Postman creates a collection · cURL creates a request · a URL imports a collection")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    Button(action: item.action) {
                        HStack(spacing: DS.space2) {
                            Label(item.title, systemImage: item.systemImage)
                            Spacer(minLength: DS.space2)
                            if let shortcut = item.shortcut {
                                Text(shortcut)
                                    .font(.callout)
                                    .foregroundStyle(highlighted == index ? Color.white.opacity(0.85) : Color.secondary)
                            }
                        }
                        .foregroundStyle(highlighted == index ? Color.white : Color.primary)
                        .padding(.horizontal, DS.space2)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(highlighted == index ? accent : Color.clear,
                                    in: RoundedRectangle(cornerRadius: DS.cornerSmall))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside { highlighted = index } else if highlighted == index { highlighted = nil }
                    }
                }
            }
            .padding(.horizontal, -DS.space2)
        }
        .padding(DS.space4)
        .frame(width: 360)
        .onAppear { fieldFocused = true }
    }
}

struct NewFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var collectionId: String
    @State private var parentFolderId: String?

    init(preferredCollectionId: String?) {
        _collectionId = State(initialValue: preferredCollectionId ?? "")
    }

    private var folders: [FolderOption] {
        model.clientData.collections.first { $0.id == collectionId }?.items.folderOptions() ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            Text("New Folder").font(.headline)
            Form {
                TextField("Folder name", text: $name)
                Picker("Collection", selection: $collectionId) {
                    ForEach(model.clientData.collections) { collection in
                        Text(collection.name).tag(collection.id)
                    }
                }
                Picker("Parent folder", selection: $parentFolderId) {
                    Text("Collection root").tag(Optional<String>.none)
                    ForEach(folders, id: \.id) { folder in
                        Text(folder.name).tag(Optional(folder.id))
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    model.addFolder(named: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                    toCollection: collectionId, parentFolderId: parentFolderId)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || collectionId.isEmpty)
            }
        }
        .padding(DS.sheetPadding)
        .frame(width: 420)
        .onChange(of: collectionId) { _, _ in parentFolderId = nil }
    }
}
