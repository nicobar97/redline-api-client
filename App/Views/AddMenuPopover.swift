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
    @Binding var input: String
    let onImportFile: () -> Void
    let onImport: (String) -> Void
    let onNewEmptyRequest: () -> Void
    let onNewOperation: () -> Void
    let onNewCollection: () -> Void
    let onNewFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            HStack(spacing: DS.space2) {
                Image(systemName: "text.insert")
                    .foregroundStyle(.secondary)
                // Vertical so pasted multi-line JSON/YAML keeps its line breaks.
                TextField("Paste OpenAPI, Postman, cURL, or URL", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .onSubmit { onImport(input) }
                    // A paste (many characters at once) of something importable is
                    // imported right away; typing never triggers it.
                    .onChange(of: input) { old, new in
                        guard new.count - old.count > 1, ImportInput.recognize(new) != nil else { return }
                        onImport(new)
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

            Menu {
                Button("Empty Request") { onNewEmptyRequest() }
                Button("Request…") { onNewOperation() }
            } label: {
                Label("New Request", systemImage: "plus.rectangle.on.rectangle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)

            Button(action: onNewCollection) {
                Label("New Collection…", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button(action: onNewFolder) {
                Label("New Folder…", systemImage: "folder")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button(action: onImportFile) {
                Label("Import File (OpenAPI or Postman)…", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(DS.space4)
        .frame(width: 360)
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
