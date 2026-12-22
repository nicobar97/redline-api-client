import SwiftUI
import ContractKit

/// Postman-style collection variables. Values substitute into {{name}} at execution
/// time (runtime > environment > collection). Secrets live in the Keychain.
struct CollectionVariablesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let collectionId: String

    private var collection: ClientData.Collection? {
        model.clientData.collections.first { $0.id == collectionId }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            HStack {
                Text("Variables — \(collection?.name ?? "Collection")").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            Text("Use {{name}} in URLs, headers, bodies and auth — type {{ to autocomplete. Secrets are stored in the Keychain. Select rows and ⌘C / ⌘V to copy them between collections and environments.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            CollectionVariablesEditor(collectionId: collectionId)
        }
        .padding(DS.sheetPadding)
        .frame(width: 720)
    }
}

/// A collection's variables, editable in place (the home's Variables tab and the
/// sidebar's Edit Variables sheet).
struct CollectionVariablesEditor: View {
    @Environment(AppModel.self) private var model
    let collectionId: String

    var body: some View {
        VariablesEditor(
            items: items,
            onSet: { name, value, secret in
                model.setCollectionVariable(collectionId, name: name, value: value, secret: secret)
            },
            onRemove: { name in model.removeCollectionVariable(collectionId, name: name) })
        .id(collectionId)
    }

    private var items: [VariableItem] {
        guard let collection = model.clientData.collections.first(where: { $0.id == collectionId }) else { return [] }
        let resolved = model.collectionVariables(collectionId)
        return (collection.variables.map { VariableItem(name: $0.key, value: $0.value, isSecret: false) }
            + collection.secretVariableNames.map { VariableItem(name: $0, value: resolved[$0] ?? "", isSecret: true) })
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
