import SwiftUI
import ContractKit

/// Create or duplicate a request. The operation is written into the collection's
/// OpenAPI Overlay immediately; the request then opens in the normal editor where
/// further edits stay in memory until saved.
struct RequestCreationSheet: View {
    @EnvironmentObject var model: AppModel
    @State var creation: AppModel.RequestCreation

    private let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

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
                    ForEach(model.clientData.collections) { collection in
                        Text(collection.name).tag(collection.id)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { model.pendingCreation = nil }
                    .keyboardShortcut(.cancelAction)
                Button(creation.copyOf == nil ? "Create" : "Duplicate") {
                    model.confirmCreation(creation)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(creation.path.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(DS.space4)
        .frame(width: 480)
        .noInitialFocus()
    }
}