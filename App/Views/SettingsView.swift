import SwiftUI
import AppKit
import ContractKit

/// Native Settings window, laid out like System Settings: a glass sidebar of sections,
/// each with its icon on a colored tile, and one grouped Form per section, applied
/// instantly. The window title follows the section.
struct SettingsView: View {
    @AppStorage(PreferenceKey.settingsTab) private var tab = SettingsTab.appearance.rawValue

    enum SettingsTab: String, CaseIterable, Identifiable {
        case appearance, environments, importExport, workspace, shortcuts, updates, about
        var id: String { rawValue }

        var title: String {
            switch self {
            case .appearance: return "Appearance"
            case .environments: return "Environments"
            case .importExport: return "Import & Export"
            case .workspace: return "Workspace"
            case .shortcuts: return "Shortcuts"
            case .updates: return "Updates"
            case .about: return "About"
            }
        }

        var symbol: String {
            switch self {
            case .appearance: return "paintpalette.fill"
            case .environments: return "slider.horizontal.3"
            case .importExport: return "arrow.up.arrow.down"
            case .workspace: return "folder.fill"
            case .shortcuts: return "keyboard.fill"
            case .updates: return "arrow.down"
            case .about: return "info"
            }
        }

        /// One color per section, as System Settings does.
        var color: Color {
            switch self {
            case .appearance: return .indigo
            case .environments: return .green
            case .importExport: return .orange
            case .workspace: return .blue
            case .shortcuts: return .gray
            case .updates: return .red
            case .about: return .gray
            }
        }
    }

    private var current: SettingsTab { SettingsTab(rawValue: tab) ?? .appearance }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<String?>(get: { tab }, set: { if let new = $0 { tab = new } })) {
                ForEach(SettingsTab.allCases) { section in
                    Label {
                        Text(section.title)
                    } icon: {
                        SettingsIcon(symbol: section.symbol, color: section.color)
                    }
                    .tag(section.rawValue)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 210, max: 260)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch current {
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
            .navigationTitle(current.title)
        }
        .frame(minWidth: 760, minHeight: 540)
        .noInitialFocus()
    }
}

/// A section icon as in System Settings: a white symbol on a colored rounded tile.
private struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Updates

struct UpdateSettings: View {
    @State private var releases = GitHubReleaseCatalog()

    var body: some View {
        @Bindable var releases = releases
        Form {
            Section {
                LabeledContent("Installed version", value: AppVersion.marketing)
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
    @AppStorage(PreferenceKey.appearance) private var appearance = AppAppearance.system.rawValue
    @AppStorage(PreferenceKey.accent) private var accent = AppAccent.standard.rawValue
    @AppStorage(PreferenceKey.prettyResponses) private var pretty = true
    @AppStorage(PreferenceKey.collectionBar) private var collectionBar = CollectionBarMode.multiple.rawValue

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
                Picker("Collection bar", selection: $collectionBar) {
                    ForEach(CollectionBarMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text("A bar above the request tabs with All and each collection that has open requests. Pick a collection to see only its tabs.")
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
    @Environment(AppModel.self) private var model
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
                Button("Import, Paste or Add URL…") { AddMenu.present(model) }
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
    @Environment(AppModel.self) private var model
    @AppStorage(PreferenceKey.pollOnLaunch) private var pollOnLaunch = true
    @AppStorage(PreferenceKey.allowInsecureHTTP) private var allowInsecureHTTP = true
    @AppStorage(PreferenceKey.allowPrivateNetworks) private var allowPrivateNetworks = true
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
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: AppVersion.marketing)
                LabeledContent("Build", value: AppVersion.build)
                LabeledContent("Engine", value: "ContractKit")
                LabeledContent("OpenAPI", value: "3.0 / 3.1")
                LabeledContent("Overlay specification", value: OverlayDocument.supportedVersion)
            }
            Section {
                Text("Redline is an OpenAPI-first API client. The provider's specification stays immutable; your customizations live in a per-collection OpenAPI Overlay that survives API evolution.")
                    .font(.callout)
                Button("Copy Version") {
                    Pasteboard.copy("Redline \(AppVersion.marketing) (\(AppVersion.build))")
                    model.statusMessage = "Version copied"
                }
                Link("Redline on GitHub", destination: AppLinks.repository)
                Link("OpenAPI Overlay Specification", destination: AppLinks.overlaySpecification)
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
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var newEnvName = ""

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

            if let env = selectedEnv {
                VStack(alignment: .leading, spacing: DS.space3) {
                    HStack {
                        Text(env.name).font(.headline)
                        Spacer()
                        Button(model.clientData.activeEnvironmentId == env.id ? "Active" : "Set Active") {
                            model.setActiveEnvironment(env.id)
                        }
                        .disabled(model.clientData.activeEnvironmentId == env.id)
                    }
                    VariablesEditor(
                        items: items(env),
                        onSet: { name, value, secret in
                            model.setEnvironmentVariable(env.id, name: name, value: value, secret: secret)
                        },
                        onRemove: { name in model.removeEnvironmentVariable(env.id, name: name) })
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
        .frame(width: 720, height: 440)
    }

    private func items(_ env: ClientData.Environment) -> [VariableItem] {
        let resolved = model.environmentVariables(env)
        return (env.variables.map { VariableItem(name: $0.key, value: $0.value, isSecret: false) }
            + env.secretVariableNames.map { VariableItem(name: $0, value: resolved[$0] ?? "", isSecret: true) })
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func addEnvironment() {
        let name = newEnvName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        selection = model.addEnvironment(named: name)
        newEnvName = ""
    }
}
