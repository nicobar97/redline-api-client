import SwiftUI
import ContractKit

/// Native Settings window (⌘,). Environments are client data; secret values go to
/// the Keychain, never into workspace files.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            EnvironmentsSettings()
                .tabItem { Label("Environments", systemImage: "slider.horizontal.3") }
            WorkspaceSettings()
                .tabItem { Label("Workspace", systemImage: "folder") }
        }
        .frame(width: 560, height: 400)
        .environmentObject(model)
    }
}

struct EnvironmentsSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var newEnvName = ""
    @State private var newVarName = ""
    @State private var newVarValue = ""
    @State private var newVarSecret = false

    var selectedEnv: ClientData.Environment? {
        model.clientData.environments.first { $0.id == selection }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(model.clientData.environments) { env in
                        Text(env.name).tag(env.id)
                    }
                }
                Divider()
                HStack {
                    TextField("New environment", text: $newEnvName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addEnvironment)
                    Button(action: addEnvironment) { Image(systemName: "plus") }
                        .disabled(newEnvName.isEmpty)
                }
                .padding(8)
            }
            .frame(width: 180)

            Divider()

            if let env = selectedEnv, let index = model.clientData.environments.firstIndex(where: { $0.id == env.id }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(env.name).font(.headline)
                        Spacer()
                        Button(model.clientData.activeEnvironmentId == env.id ? "Active" : "Set Active") {
                            model.clientData.activeEnvironmentId = env.id
                            model.saveClientData()
                        }
                        .disabled(model.clientData.activeEnvironmentId == env.id)
                    }
                    List {
                        ForEach(env.variables.sorted(by: { $0.key < $1.key }), id: \.key) { name, value in
                            variableRow(name: name, value: value, secret: false, envIndex: index)
                        }
                        ForEach(env.secretVariableNames, id: \.self) { name in
                            variableRow(name: name, value: KeychainStore.read(account: "\(env.id).\(name)") ?? "", secret: true, envIndex: index)
                        }
                    }
                    HStack {
                        TextField("Name", text: $newVarName).frame(width: 120)
                        TextField("Value", text: $newVarValue)
                        Toggle("Secret", isOn: $newVarSecret).toggleStyle(.checkbox)
                        Button("Add", action: addVariable)
                            .disabled(newVarName.isEmpty || selectedEnv == nil)
                    }
                    .textFieldStyle(.roundedBorder)
                    Text("Secret values are stored in the macOS Keychain. Use {{name}} in URLs, headers, bodies and auth fields.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
            } else {
                VStack {
                    Text("Select or create an environment").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func variableRow(name: String, value: String, secret: Bool, envIndex: Int) -> some View {
        HStack {
            Image(systemName: secret ? "lock.fill" : "textformat")
                .foregroundStyle(.secondary).font(.caption)
            Text(name).font(.system(.caption, design: .monospaced)).frame(width: 120, alignment: .leading)
            Text(secret ? String(repeating: "•", count: min(value.count, 12)) : value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                if secret {
                    KeychainStore.delete(account: "\(model.clientData.environments[envIndex].id).\(name)")
                    model.clientData.environments[envIndex].secretVariableNames.removeAll { $0 == name }
                } else {
                    model.clientData.environments[envIndex].variables.removeValue(forKey: name)
                }
                model.saveClientData()
            } label: { Image(systemName: "trash") }
            .buttonStyle(.plain).font(.caption)
        }
    }

    private func addEnvironment() {
        guard !newEnvName.isEmpty else { return }
        let env = ClientData.Environment(name: newEnvName)
        model.clientData.environments.append(env)
        model.saveClientData()
        selection = env.id
        newEnvName = ""
    }

    private func addVariable() {
        guard let env = selectedEnv,
              let index = model.clientData.environments.firstIndex(where: { $0.id == env.id }) else { return }
        if newVarSecret {
            KeychainStore.save(newVarValue, account: "\(env.id).\(newVarName)")
            if !model.clientData.environments[index].secretVariableNames.contains(newVarName) {
                model.clientData.environments[index].secretVariableNames.append(newVarName)
            }
        } else {
            model.clientData.environments[index].variables[newVarName] = newVarValue
        }
        model.saveClientData()
        newVarName = ""; newVarValue = ""; newVarSecret = false
    }
}

struct WorkspaceSettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Storage") {
                LabeledContent("Workspace directory") {
                    Text(model.store.directory.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.store.directory])
                }
            }
            Section("Overlay") {
                LabeledContent("Specification version", value: model.overlay.overlay)
                LabeledContent("Actions", value: "\(model.overlay.actions.count)")
                LabeledContent("Orphaned actions", value: "\(model.applicationReport?.orphanedActions.count ?? 0)")
            }
            Section("About") {
                Text("Redline — an OpenAPI-first API client. The provider's specification stays immutable; your customizations live in a per-collection OpenAPI Overlay 1.2.0 document that survives API evolution.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}