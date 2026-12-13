import SwiftUI
import ContractKit

/// Create or duplicate a request. The operation is written into the collection's
/// OpenAPI Overlay immediately; the request then opens in the normal editor where
/// further edits stay in memory until saved.
struct RequestCreationSheet: View {
    @EnvironmentObject var model: AppModel
    @State var creation: AppModel.RequestCreation

    private let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    private var folders: [(id: String, name: String)] {
        guard let collection = model.clientData.collections.first(where: { $0.id == creation.collectionId }) else { return [] }
        return folderOptions(collection.items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            Text(creation.copyOf == nil ? "New Request" : "Duplicate Request")
                .font(.headline)
            Text("Added to the collection's OpenAPI Overlay — it survives provider sync and appears in exports.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                Picker("Method", selection: $creation.method) {
                    ForEach(methods, id: \.self) { Text($0).tag($0) }
                }
                TextField("/path/{param}", text: $creation.path)
                    .font(.system(.body, design: .monospaced))
                TextField("Summary", text: $creation.summary)
                Picker("Collection", selection: $creation.collectionId) {
                    ForEach(model.clientData.collections.filter { $0.sourceId != nil }) { collection in
                        Text(collection.name).tag(collection.id)
                    }
                }
                Picker("Folder", selection: $creation.folderId) {
                    Text("Collection root").tag(Optional<String>.none)
                    ForEach(folders, id: \.id) { folder in
                        Text(folder.name).tag(Optional(folder.id))
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: creation.collectionId) { _, _ in creation.folderId = nil }

            HStack {
                Spacer()
                Button("Cancel") { model.pendingCreation = nil }
                    .keyboardShortcut(.cancelAction)
                Button(creation.copyOf == nil ? "Create" : "Duplicate") {
                    model.confirmCreation(creation)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(creation.path.trimmingCharacters(in: .whitespaces).isEmpty
                          || model.clientData.collections.first(where: { $0.id == creation.collectionId })?.sourceId == nil)
            }
        }
        .padding(DS.space4)
        .frame(width: 480)
        .noInitialFocus()
    }

    private func folderOptions(_ items: [ClientData.Collection.Item], depth: Int = 0) -> [(id: String, name: String)] {
        items.flatMap { item -> [(id: String, name: String)] in
            guard case .folder(let folder) = item else { return [] }
            return [(folder.id, String(repeating: "  ", count: depth) + folder.name)]
                + folderOptions(folder.items, depth: depth + 1)
        }
    }
}
