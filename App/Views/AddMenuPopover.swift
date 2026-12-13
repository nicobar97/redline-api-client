import SwiftUI
import ContractKit

struct AddMenuPopover: View {
    @Binding var input: String
    let onImportFile: () -> Void
    let onImport: (String) -> Void
    let onNewEmptyRequest: () -> Void
    let onNewOperation: () -> Void
    let onNewCollection: () -> Void
    let onNewFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "text.insert")
                    .foregroundStyle(.secondary)
                TextField("Paste OpenAPI, cURL, or URL", text: $input)
                    .textFieldStyle(.plain)
                    .onSubmit { onImport(input) }
                Button { onImport(input) } label: {
                    Image(systemName: "arrow.down.circle.fill")
                }
                .buttonStyle(.plain)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Import pasted content")
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))

            Text("OpenAPI creates a collection · cURL creates a request · URL imports a collection")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            Menu {
                Button("Empty Request") { onNewEmptyRequest() }
                Button("OpenAPI Operation…") { onNewOperation() }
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
                Label("Import OpenAPI File…", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 360)
    }
}

struct SaveDraftSheet: View {
    @EnvironmentObject private var model: AppModel
    let draft: ClientData.DraftRequest
    @State private var collectionId: String
    @State private var folderId: String?

    init(draft: ClientData.DraftRequest, preferredCollectionId: String?) {
        self.draft = draft
        _collectionId = State(initialValue: preferredCollectionId ?? "")
    }

    private var folders: [(id: String, name: String)] {
        guard let collection = model.clientData.collections.first(where: { $0.id == collectionId }) else { return [] }
        return folderOptions(collection.items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Request").font(.headline)
            Text("Choose where “\(draft.name)” belongs.")
                .foregroundStyle(.secondary)
            if model.clientData.collections.isEmpty {
                Text("Create a collection before saving this request.")
                    .foregroundStyle(.secondary)
                Button("Create My Requests Collection") {
                    model.addCollection(name: "My Requests")
                    collectionId = model.selectedCollectionId ?? ""
                }
            } else {
                Form {
                    Picker("Collection", selection: $collectionId) {
                        ForEach(model.clientData.collections) { collection in
                            Text(collection.name).tag(collection.id)
                        }
                    }
                    Picker("Folder", selection: $folderId) {
                        Text("Collection root").tag(Optional<String>.none)
                        ForEach(folders, id: \.id) { folder in
                            Text(folder.name).tag(Optional(folder.id))
                        }
                    }
                }
                .formStyle(.grouped)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.draftSaveRequestedId = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.saveTransientDraft(draft.id, toCollection: collectionId, folderId: folderId)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.clientData.collections.contains(where: { $0.id == collectionId }))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onChange(of: collectionId) { _, _ in folderId = nil }
    }

    private func folderOptions(_ items: [ClientData.Collection.Item], depth: Int = 0) -> [(id: String, name: String)] {
        items.flatMap { item -> [(id: String, name: String)] in
            guard case .folder(let folder) = item else { return [] }
            return [(folder.id, String(repeating: "  ", count: depth) + folder.name)]
                + folderOptions(folder.items, depth: depth + 1)
        }
    }
}

struct NewFolderSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var collectionId: String
    @State private var parentFolderId: String?

    init(preferredCollectionId: String?) {
        _collectionId = State(initialValue: preferredCollectionId ?? "")
    }

    private var folders: [(id: String, name: String)] {
        guard let collection = model.clientData.collections.first(where: { $0.id == collectionId }) else { return [] }
        return folderOptions(collection.items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
        .padding(20)
        .frame(width: 420)
        .onChange(of: collectionId) { _, _ in parentFolderId = nil }
    }

    private func folderOptions(_ items: [ClientData.Collection.Item], depth: Int = 0) -> [(id: String, name: String)] {
        items.flatMap { item -> [(id: String, name: String)] in
            guard case .folder(let folder) = item else { return [] }
            return [(folder.id, String(repeating: "  ", count: depth) + folder.name)]
                + folderOptions(folder.items, depth: depth + 1)
        }
    }
}
