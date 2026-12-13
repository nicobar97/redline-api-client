import SwiftUI
import ContractKit

/// Postman-style collection variables. Values substitute into {{name}} at execution
/// time (runtime > environment > collection). Secrets live in the Keychain.
struct CollectionVariablesSheet: View {
    @EnvironmentObject var model: AppModel
    let collectionId: String
    @Binding var isPresented: Bool

    @State private var newName = ""
    @State private var newValue = ""
    @State private var newSecret = false

    private var collection: ClientData.Collection? {
        model.clientData.collections.first { $0.id == collectionId }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Variables — \(collection?.name ?? "Collection")").font(.headline)
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            Text("Use {{name}} in server URLs, path/query values, headers and bodies. Path parameters also accept :name (Postman style). Precedence: runtime value > environment > collection. Secret values are stored in the macOS Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                if let collection {
                    ForEach(collection.variables.sorted(by: { $0.key < $1.key }), id: \.key) { name, value in
                        variableRow(name: name, value: value, secret: false)
                    }
                    ForEach(collection.secretVariableNames.sorted(), id: \.self) { name in
                        variableRow(name: name,
                                    value: KeychainStore.read(account: "collection.\(collectionId).\(name)") ?? "",
                                    secret: true)
                    }
                    if collection.variables.isEmpty && collection.secretVariableNames.isEmpty {
                        Text("No variables yet. Add one below — e.g. baseUrl = https://api.example.com")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 180)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))

            HStack {
                TextField("Name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .font(.system(.body, design: .monospaced))
                TextField("Value", text: $newValue)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                Toggle("Secret", isOn: $newSecret)
                    .toggleStyle(.checkbox)
                Button("Add", action: addVariable)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    @ViewBuilder
    private func variableRow(name: String, value: String, secret: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: secret ? "lock.fill" : "textformat")
                .foregroundStyle(.secondary).font(.caption)
            Text(name)
                .font(.system(.caption, design: .monospaced).bold())
                .frame(width: 140, alignment: .leading)
            Text(secret ? String(repeating: "•", count: min(max(value.count, 6), 14)) : value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .textSelection(.enabled)
            Spacer()
            Button {
                model.removeCollectionVariable(collectionId, name: name)
            } label: { Image(systemName: "trash") }
                .buttonStyle(.plain)
                .font(.caption)
                .help("Remove variable")
        }
        .padding(.vertical, 2)
    }

    private func addVariable() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        model.setCollectionVariable(collectionId, name: name, value: newValue, secret: newSecret)
        newName = ""; newValue = ""; newSecret = false
    }
}