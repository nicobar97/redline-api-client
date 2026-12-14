import SwiftUI
import AppKit
import ContractKit

/// Native Settings window: toolbar tabs, one grouped Form per tab, instant apply.
struct SettingsView: View {
    @AppStorage("redline.settingsTab") private var tab = SettingsTab.appearance.rawValue

    enum SettingsTab: String, CaseIterable {
        case appearance, environments, importExport, workspace, shortcuts, updates, about
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Text("Settings")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                List(selection: $tab) {
                Label("Appearance", systemImage: "paintpalette")
                    .tag(SettingsTab.appearance.rawValue)
                Label("Environments", systemImage: "slider.horizontal.3")
                    .tag(SettingsTab.environments.rawValue)
                Label("Import & Export", systemImage: "arrow.up.arrow.down.square")
                    .tag(SettingsTab.importExport.rawValue)
                Label("Workspace", systemImage: "folder")
                    .tag(SettingsTab.workspace.rawValue)
                Label("Shortcuts", systemImage: "keyboard")
                    .tag(SettingsTab.shortcuts.rawValue)
                Label("Updates", systemImage: "arrow.down.circle")
                    .tag(SettingsTab.updates.rawValue)
                Label("About", systemImage: "info.circle")
                    .tag(SettingsTab.about.rawValue)
                }
                .listStyle(.sidebar)
            }
            .frame(width: 190)
            Divider()
            Group {
                switch SettingsTab(rawValue: tab) ?? .appearance {
                case .appearance: AppearanceSettings()
                case .environments: EnvironmentsSettings()
                case .importExport: ImportExportSettings()
                case .workspace: WorkspaceSettings()
                case .shortcuts: ShortcutsSettings()
                case .updates: UpdateSettings()
                case .about: AboutSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 540)
        .background(SettingsWindowTitle(title: "Settings"))
        .noInitialFocus()
    }
}

private struct SettingsWindowTitle: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> SettingsTitleView {
        let view = SettingsTitleView()
        view.title = title
        return view
    }

    func updateNSView(_ view: SettingsTitleView, context: Context) { view.title = title }
}

private final class SettingsTitleView: NSView {
    var title = "Settings" {
        didSet { updateWindowTitle() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateWindowTitle()
    }

    private func updateWindowTitle() {
        guard let window, window.title != title else { return }
        window.title = title
    }
}

// MARK: - Updates

struct UpdateSettings: View {
    @StateObject private var releases = GitHubReleaseCatalog()

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Installed version", value: version)
                Button("Check for Updates…") {
                    RedlineUpdater.shared.checkForUpdates()
                }
            } footer: {
                Text("Checks the signed release feed. Sparkle downloads and installs a newer version, then relaunches Redline.")
            }
            Section {
                Picker("Release version", selection: $releases.selectedTag) {
                    ForEach(releases.availableReleases) { release in
                        Text(release.versionLabel).tag(Optional(release.tagName))
                    }
                }
                .disabled(releases.availableReleases.isEmpty || releases.isBusy)
                Button("Refresh Release List") {
                    Task { await releases.refresh() }
                }
                .disabled(releases.isBusy)
                Button("Install Selected Version…") {
                    Task { await releases.downloadAndOpenSelectedRelease() }
                }
                .disabled(releases.selectedRelease == nil || releases.isBusy)

                if releases.isBusy {
                    ProgressView(releases.statusMessage ?? "Loading releases…")
                        .controlSize(.small)
                } else if let status = releases.statusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let error = releases.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Choose a release")
            } footer: {
                Text("Downloads and opens the selected release DMG, including the version already installed. In the mounted disk image, drag Redline to Applications and choose Replace. Use Check for Updates for automatic installation and restart.")
                    .font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
        .task { await releases.refresh() }
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @AppStorage("redline.appearance") private var appearance = AppAppearance.system.rawValue
    @AppStorage("redline.accent") private var accent = AppAccent.blue.rawValue
    @AppStorage("redline.prettyResponses") private var pretty = true

    var body: some View {
        Form {
            Section {
                Picker("Theme", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text("System follows your Mac's appearance.")
            }
            Section {
                LabeledContent("Accent color") {
                    HStack(spacing: DS.space2) {
                        ForEach(AppAccent.allCases) { option in
                            Button {
                                accent = option.rawValue
                            } label: {
                                Circle()
                                    .fill(option.color)
                                    .frame(width: 16, height: 16)
                                    .overlay(
                                        Circle().stroke(Color.primary.opacity(accent == option.rawValue ? 0.85 : 0), lineWidth: 2)
                                            .padding(-3)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(option.label)
                        }
                    }
                }
            } footer: {
                Text("Applies to controls, selection and highlights across the app.")
            }
            Section {
                Toggle("Pretty-print JSON responses", isOn: $pretty)
                    .controlSize(.mini)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
    }
}

// MARK: - Import & Export

struct ImportExportSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var collectionId = ""

    private var sourceId: String? {
        model.clientData.collections.first(where: { $0.id == collectionId })?.sourceId
    }

    var body: some View {
        Form {
            Section {
                Picker("Collection", selection: $collectionId) {
                    ForEach(model.clientData.collections) { collection in
                        Text(collection.name).tag(collection.id)
                    }
                }
            } footer: {
                Text("Downloads apply to the selected collection's source.")
            }
            Section {
                Text("Download").font(.headline)
                ForEach(AppModel.ExportArtifact.allCases) { artifact in
                    LabeledContent(artifact.rawValue) {
                        HStack(spacing: DS.space2) {
                            Button("JSON") {
                                if let sourceId { model.exportArtifact(artifact, format: .json, sourceId: sourceId) }
                            }
                            Button("YAML") {
                                if let sourceId { model.exportArtifact(artifact, format: .yaml, sourceId: sourceId) }
                            }
                        }
                        .disabled(sourceId == nil)
                    }
                }
            } footer: {
                Text("Original in the source's own format is byte-for-byte; the other format is a semantic conversion. Overlay only exports your customization layer.")
            }
            Section {
                Text("Import").font(.headline)
                Button("Import OpenAPI File…") { NotificationCenter.default.post(name: .importFile, object: nil) }
                Button("Paste OpenAPI…") { NotificationCenter.default.post(name: .importPaste, object: nil) }
                Button("Import from URL…") { NotificationCenter.default.post(name: .importURL, object: nil) }
            } footer: {
                Text("Import dialogs open in the main window.")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
        .onAppear {
            if collectionId.isEmpty || !model.clientData.collections.contains(where: { $0.id == collectionId }) {
                collectionId = model.selectedCollectionId ?? model.clientData.collections.first?.id ?? ""
            }
        }
    }
}

// MARK: - Workspace

struct WorkspaceSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("redline.pollOnLaunch") private var pollOnLaunch = true
    @AppStorage("redline.allowInsecureHTTP") private var allowInsecureHTTP = true
    @AppStorage("redline.allowPrivateNetworks") private var allowPrivateNetworks = true
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Workspace folder") {
                    Text(model.store.directory.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.store.directory])
                }
            } footer: {
                Text("Sources, immutable snapshots and per-collection Overlays live here.")
            }
            Section {
                LabeledContent("Collections", value: "\(model.clientData.collections.count)")
                LabeledContent("Sources", value: "\(model.sources.count)")
                LabeledContent("Open tabs", value: "\(model.openTabs.count)")
            }
            Section {
                Toggle("Check for provider updates on launch", isOn: $pollOnLaunch)
                    .controlSize(.mini)
            } footer: {
                Text("Respects each collection's polling interval.")
            }
            Section {
                Toggle("Allow HTTP connections", isOn: $allowInsecureHTTP)
                Toggle("Allow private and internal network addresses", isOn: $allowPrivateNetworks)
            } header: {
                Text("API Networking")
            } footer: {
                Text("HTTP sends API traffic without encryption. Private network access allows imports and syncs from company or home network servers. Turn these off if your workspace should only use HTTPS and public hosts.")
            }
            Section {
                Button("Reset Workspace…", role: .destructive) { confirmReset = true }
            } footer: {
                Text("Deletes every collection and its source, including customizations. Cannot be undone.")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
        .confirmationDialog("Reset the workspace?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Delete Everything", role: .destructive) { model.resetWorkspace() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All collections, sources, snapshots and Overlay customizations will be deleted.")
        }
    }
}

// MARK: - Shortcuts

struct ShortcutsSettings: View {
    var body: some View {
        Form {
            Section("Requests") {
                shortcut("Send request", "⌘↩")
                shortcut("Save edits to Overlay", "⌘S")
                shortcut("Add or import", "⌘N")
                shortcut("New OpenAPI operation", "⌘⇧N")
                shortcut("New empty request", "⌘T")
                shortcut("Close tab", "⌘W")
            }
            Section("Sync") {
                shortcut("Sync remote source", "⌘⇧R")
            }
            Section("Window") {
                shortcut("Settings", "⌘,")
                shortcut("Filter sidebar", "Click search, then type")
                shortcut("Move through requests", "↑ / ↓")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
    }

    private func shortcut(_ name: String, _ keys: String) -> some View {
        LabeledContent(name) {
            Text(keys)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - About

struct AboutSettings: View {
    @EnvironmentObject var model: AppModel

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: version)
                LabeledContent("Build", value: build)
                LabeledContent("Engine", value: "ContractKit")
                LabeledContent("OpenAPI", value: "3.0 / 3.1")
                LabeledContent("Overlay specification", value: OverlayDocument.supportedVersion)
            }
            Section {
                Text("Redline is an OpenAPI-first API client. The provider's specification stays immutable; your customizations live in a per-collection OpenAPI Overlay that survives API evolution.")
                    .font(.callout)
                Button("Copy Version") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("Redline \(version) (\(build))", forType: .string)
                    model.statusMessage = "Version copied"
                }
                Button("Redline on GitHub") {
                        NSWorkspace.shared.open(URL(string: "https://github.com/nicobar97/redline-api-client")!)
                }
                Button("OpenAPI Overlay Specification") {
                    NSWorkspace.shared.open(URL(string: "https://spec.openapis.org/overlay/latest.html")!)
                }
            } footer: {
                Text("Built native for macOS with SwiftUI and Liquid Glass.")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
    }
}

// MARK: - Environments (unchanged behavior, restyled container)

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
                .padding(DS.space2)
            }
            .frame(width: 180)

            Divider()

            if let env = selectedEnv, let index = model.clientData.environments.firstIndex(where: { $0.id == env.id }) {
                VStack(alignment: .leading, spacing: DS.space3) {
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
                            variableRow(name: name,
                                        value: KeychainStore.read(account: "\(env.id).\(name)") ?? "",
                                        secret: true, envIndex: index)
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
                .padding(DS.space3)
            } else {
                VStack {
                    Text("Select or create an environment").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 560, height: 380)
    }

    @ViewBuilder
    private func variableRow(name: String, value: String, secret: Bool, envIndex: Int) -> some View {
        HStack {
            Image(systemName: secret ? "lock.fill" : "textformat")
                .foregroundStyle(.secondary).font(.caption)
            Text(name).font(.system(.caption, design: .monospaced)).frame(width: 120, alignment: .leading)
            Text(secret ? String(repeating: "•", count: min(max(value.count, 6), 14)) : value)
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
