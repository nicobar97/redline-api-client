import SwiftUI
import AppKit
import ContractKit

/// The Settings window (⌘,): the standard macOS preferences layout, a `TabView`
/// whose tabs sit in the window's toolbar, one grouped Form per pane, every change
/// applied instantly. The window title follows the pane, as the system does.
struct SettingsView: View {
    @Preference(PreferenceKey.settingsTab) private var tab = SettingsTab.appearance.rawValue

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
            case .appearance: return "paintpalette"
            case .environments: return "slider.horizontal.3"
            case .importExport: return "arrow.up.arrow.down.square"
            case .workspace: return "folder"
            case .shortcuts: return "keyboard"
            case .updates: return "arrow.down.circle"
            case .about: return "info.circle"
            }
        }
    }

    /// One size for every pane, so switching tabs never resizes the window.
    static let paneSize = CGSize(width: 720, height: 540)

    var body: some View {
        TabView(selection: $tab) {
            ForEach(SettingsTab.allCases) { section in
                pane(section)
                    .frame(width: Self.paneSize.width, height: Self.paneSize.height)
                    .tabItem { Label(section.title, systemImage: section.symbol) }
                    .tag(section.rawValue)
            }
        }
        .noInitialFocus()
    }

    @ViewBuilder
    private func pane(_ section: SettingsTab) -> some View {
        switch section {
        case .appearance: AppearanceSettings()
        case .environments: EnvironmentsSettings()
        case .importExport: ImportExportSettings()
        case .workspace: WorkspaceSettings()
        case .shortcuts: ShortcutsSettings()
        case .updates: UpdateSettings()
        case .about: AboutSettings()
        }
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
    @Preference(PreferenceKey.appearance) private var appearance = AppAppearance.system.rawValue
    @Preference(PreferenceKey.accent) private var accent = AppAccent.standard.rawValue
    @Preference(PreferenceKey.prettyResponses) private var pretty = true
    @Preference(PreferenceKey.collectionBar) private var collectionBar = CollectionBarMode.multiple.rawValue
    @Preference(PreferenceKey.tabPreview) private var tabPreview = true
    @Preference(PreferenceKey.motion) private var motion = MotionSpeed.standard.rawValue
    @Preference(PreferenceKey.tabPreviewDelay) private var tabPreviewDelay = TabPreviewDelay.standard.rawValue
    @Preference(PreferenceKey.sidebarAutoScroll) private var sidebarAutoScroll = false

    private var barMode: CollectionBarMode { CollectionBarMode(rawValue: collectionBar) ?? .multiple }

    private var motionExplanation: String {
        let pace = switch MotionSpeed(rawValue: motion) ?? .standard {
        case .off: "Tabs, the preview card and responses change instantly."
        case .faster: "Tabs, the preview card and responses animate in 0.1 s."
        case .fast: "Tabs, the preview card and responses animate in 0.2 s."
        }
        return pace + " With Reduce Motion on (System Settings ▸ Accessibility), nothing slides or moves."
    }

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
                AccentSketch()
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
                            .scaleEffect(accent == option.rawValue ? 1.15 : 1)
                            .help(option.label)
                        }
                    }
                    .motion(value: accent)
                }
            } footer: {
                Text("Applies to controls, selection and highlights across the app.")
            }
            Section {
                Toggle("Scroll to the active request automatically", isOn: $sidebarAutoScroll)
            } header: {
                Text("Sidebar")
            } footer: {
                Text("When a request gains focus from the tab bar, the sidebar opens its collection and folders and scrolls to it. Off by default: the sidebar stays as you left it. The target button under the sidebar (⇧⌘J) reveals the active request on demand.")
            }
            Section {
                MotionSketch(speed: MotionSpeed(rawValue: motion) ?? .standard)
                LabeledContent("Animations") {
                    Picker("Animations", selection: $motion) {
                        ForEach(MotionSpeed.allCases) { speed in
                            Text(speed.label).tag(speed.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            } header: {
                Text("Motion")
            } footer: {
                Text(motionExplanation)
            }
            Section {
                TabsSketch(collectionBar: barMode, preview: tabPreview)
                LabeledContent("Collection bar") {
                    Picker("Collection bar", selection: $collectionBar) {
                        ForEach(CollectionBarMode.allCases) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                Toggle("Preview on hover", isOn: $tabPreview)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                LabeledContent("Preview delay") {
                    Picker("Preview delay", selection: $tabPreviewDelay) {
                        ForEach(TabPreviewDelay.allCases) { delay in
                            Text(delay.label).tag(delay.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                .disabled(!tabPreview)
            } header: {
                Text("Tabs")
            } footer: {
                Text(barMode.explanation + (barMode == .off ? "" : " Pick a collection there to see only its tabs.")
                     + (tabPreview ? " Rest the pointer on a tab to see its full path and summary." : ""))
            }
            Section {
                Toggle("Pretty-print JSON responses", isOn: $pretty)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            } header: {
                Text("Responses")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520)
    }
}

/// A small drawing of the tab area that follows the Tabs settings: the collection
/// bar (when it would show), the request tabs, and the hover preview.
private struct TabsSketch: View {
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Preference(PreferenceKey.motion) private var motion = MotionSpeed.standard.rawValue
    let collectionBar: CollectionBarMode
    let preview: Bool
    /// Advances every beat: the active tab and collection change, and the pointer
    /// (with the preview card, when on) moves to the next tab.
    @State private var step = 0
    @Namespace private var glide

    private let tabs = [("GET", "/payments"), ("POST", "/payments"), ("GET", "/pets/{id}")]
    private var activeTab: Int { step % 3 }
    private var hovered: Int { (step + 1) % 3 }
    private var activeCollection: Int { (step / 3) % 3 }
    private var speed: MotionSpeed { MotionSpeed(rawValue: motion) ?? .standard }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if collectionBar != .off {
                HStack(spacing: 4) {
                    pill("All", active: activeCollection == 0)
                    pill("Payments", active: activeCollection == 1)
                    pill("Pets", active: activeCollection == 2)
                    if collectionBar == .multiple {
                        Text("2 collections open")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 4)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            HStack(spacing: 4) {
                ForEach(tabs.indices, id: \.self) { index in
                    tab(tabs[index].0, tabs[index].1, active: index == activeTab)
                        .overlay(alignment: .bottomTrailing) {
                            if index == hovered {
                                Image(systemName: "cursorarrow")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.primary)
                                    .offset(x: -6, y: 9)
                                    .matchedGeometryEffect(id: "pointer", in: glide)
                                    .opacity(preview ? 1 : 0.35)
                            }
                        }
                }
            }
            // The request editor below, with the preview card floating over it.
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    line(width: 200)
                    line(width: 260)
                    line(width: 140)
                }
                .padding(.top, 8)
                previewCard
                    .padding(.leading, 18)
                    .offset(x: CGFloat(hovered) * 100)
                    .opacity(preview ? 1 : 0)
                    .scaleEffect(preview ? 1 : 0.92, anchor: .topLeading)
            }
        }
        .padding(10)
        .frame(width: 330, height: 104, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .motion(value: collectionBar)
        .motion(value: preview)
        .accessibilityHidden(true)
        // Loops at the chosen Animations speed (instant steps when off).
        .task(id: speed) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1100))
                guard !Task.isCancelled else { return }
                withAnimation(speed.animation(reduceMotion: reduceMotion)) { step += 1 }
            }
        }
    }

    private func line(width: CGFloat) -> some View {
        Capsule().fill(Color.primary.opacity(0.06)).frame(width: width, height: 5)
    }

    private func pill(_ title: String, active: Bool) -> some View {
        Text(title)
            .font(.system(size: 9, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? accent : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background {
                Capsule().fill(Color.primary.opacity(0.05))
                if active {
                    Capsule().fill(accent.opacity(0.16)).matchedGeometryEffect(id: "collection", in: glide)
                }
            }
    }

    private func tab(_ method: String, _ path: String, active: Bool) -> some View {
        HStack(spacing: 3) {
            Text(method)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(DS.methodColor(method))
            Text(path)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(active ? .primary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .frame(width: 96, alignment: .leading)
        .background {
            Capsule().fill(Color.primary.opacity(0.04))
            if active {
                Capsule().fill(Color.primary.opacity(0.1)).matchedGeometryEffect(id: "tab", in: glide)
            }
        }
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("POST")
                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(DS.methodColor("POST"), in: Capsule())
                Text("/payments")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
            }
            Text("Create a payment")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .padding(7)
        .frame(width: 150, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}

/// A looping drawing of the tab bar that plays at the chosen Animations speed: the
/// pointer moves from tab to tab with the preview card gliding under it, and a tab
/// opens and closes. With "Off" (or Reduce Motion) the same steps happen instantly.
private struct MotionSketch: View {
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let speed: MotionSpeed
    @State private var step = 0
    @Namespace private var selection

    private let tabs = [("GET", "/payments"), ("POST", "/payments"), ("GET", "/pets/{id}")]
    private var hovered: Int { step % 3 }
    private var showsNewTab: Bool { (step / 3) % 2 == 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(tabs.indices, id: \.self) { index in
                    tab(tabs[index].0, tabs[index].1, active: index == 0)
                        .overlay(alignment: .bottomTrailing) {
                            if index == hovered {
                                Image(systemName: "cursorarrow")
                                    .font(.system(size: 11))
                                    .offset(x: -6, y: 9)
                                    .matchedGeometryEffect(id: "pointer", in: selection)
                            }
                        }
                }
                if showsNewTab {
                    tab("PUT", "/pets", active: false, width: 52)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    line(width: 200)
                    line(width: 260)
                }
                .padding(.top, 8)
                card(tabs[hovered])
                    .offset(x: CGFloat(hovered) * 76 + 18)
            }
        }
        .padding(10)
        .frame(width: 330, height: 92, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .overlay(alignment: .bottomTrailing) {
            Text(speed == .off ? "Off" : "\(speed.duration.formatted()) s")
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(accent.opacity(0.14), in: Capsule())
                .contentTransition(.numericText())
                .motion(value: speed)
                .padding(8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
        // Restarts when the speed changes, so the new pace shows straight away.
        .task(id: speed) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                withAnimation(speed.animation(reduceMotion: reduceMotion)) { step += 1 }
            }
        }
    }

    private func line(width: CGFloat) -> some View {
        Capsule().fill(Color.primary.opacity(0.06)).frame(width: width, height: 5)
    }

    private func tab(_ method: String, _ path: String, active: Bool, width: CGFloat = 72) -> some View {
        HStack(spacing: 3) {
            Text(method)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(DS.methodColor(method))
            Text(path)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(active ? .primary : .secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .frame(width: width, alignment: .leading)
        .background(Color.primary.opacity(active ? 0.1 : 0.04), in: Capsule())
    }

    private func card(_ tab: (String, String)) -> some View {
        HStack(spacing: 4) {
            Text(tab.0)
                .font(.system(size: 7, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(DS.methodColor(tab.0), in: Capsule())
            Text(tab.1)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
        }
        .padding(6)
        .frame(width: 110, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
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
    @Preference(PreferenceKey.pollOnLaunch) private var pollOnLaunch = true
    @Preference(PreferenceKey.allowInsecureHTTP) private var allowInsecureHTTP = true
    @Preference(PreferenceKey.allowPrivateNetworks) private var allowPrivateNetworks = true
    @Preference(PreferenceKey.verifyCertificates) private var verifyCertificates = true
    @Preference(PreferenceKey.automaticCookies) private var automaticCookies = true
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
                Toggle("Verify server certificates", isOn: $verifyCertificates)
            } header: {
                Text("API Networking")
            } footer: {
                Text("HTTP sends API traffic without encryption. Private network access allows imports and syncs from company or home network servers. Turn these off if your workspace should only use HTTPS and public hosts.")
                + Text(verifyCertificates
                       ? " Certificate verification is on: an HTTPS server must have a certificate this Mac trusts."
                       : " Certificate verification is off: requests accept any server certificate, so a server can't be proved to be the real one. Turn it off only for your own servers, such as ones signed by a company certificate authority this Mac doesn't trust.")
            }
            Section {
                Toggle("Store and send cookies", isOn: $automaticCookies)
            } header: {
                Text("Cookies")
            } footer: {
                Text("Each collection keeps the cookies its servers set, in the Keychain, and sends them back to the addresses they belong to. Cookies you add to a request yourself are always sent.")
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
                LabeledContent("OpenAPI", value: "3.0 / 3.1 / 3.2")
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

// MARK: - Environments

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
                    // Fresh fields per environment: reused, a half-edited value was
                    // committed to whichever one was selected next.
                    .id(env.id)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

// MARK: - Accent sketch

/// A tiny drawing of the app in the chosen accent: a selected sidebar row, the active
/// tab, a prominent button, a switch and a progress bar. It loops at the Animations
/// speed (the selection and tab glide, the switch flips), and the colors cross-fade
/// when another accent is picked.
private struct AccentSketch: View {
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Preference(PreferenceKey.motion) private var motion = MotionSpeed.standard.rawValue
    @State private var step = 0
    @Namespace private var glide

    private let rows = [("GET", "/payments"), ("POST", "/payments"), ("GET", "/pets/{id}")]
    private var speed: MotionSpeed { MotionSpeed(rawValue: motion) ?? .standard }
    private var selected: Int { step % 3 }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(rows.indices, id: \.self) { index in
                    HStack(spacing: 4) {
                        Text(rows[index].0)
                            .font(.system(size: 7, weight: .bold, design: .monospaced))
                            .foregroundStyle(index == selected ? Color.white : DS.methodColor(rows[index].0))
                        Text(rows[index].1)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(index == selected ? Color.white : .secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background {
                        if index == selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(accent.opacity(0.85))
                                .matchedGeometryEffect(id: "row", in: glide)
                        }
                    }
                }
            }
            .frame(width: 118)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(rows.indices, id: \.self) { index in
                        Text("\(index + 1)")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(index == selected ? accent : .secondary)
                            .frame(width: 22, height: 14)
                            .background {
                                Capsule().fill(Color.primary.opacity(0.05))
                                if index == selected {
                                    Capsule().fill(accent.opacity(0.22)).matchedGeometryEffect(id: "tab", in: glide)
                                }
                            }
                    }
                }
                HStack(spacing: 8) {
                    Text("Send")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 16)
                        .background(accent, in: Capsule())
                    let on = step % 2 == 0
                    ZStack(alignment: on ? .trailing : .leading) {
                        Capsule().fill(on ? accent : Color.primary.opacity(0.18))
                        Circle().fill(.white).padding(2)
                    }
                    .frame(width: 26, height: 14)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(accent)
                            .frame(width: proxy.size.width * CGFloat(selected + 1) / 3)
                    }
                }
                .frame(width: 120, height: 4)
            }
        }
        .padding(10)
        .frame(width: 330, height: 84, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        // The accent change itself cross-fades.
        .motion(value: accent)
        .accessibilityHidden(true)
        .task(id: speed) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1100))
                guard !Task.isCancelled else { return }
                withAnimation(speed.animation(reduceMotion: reduceMotion)) { step += 1 }
            }
        }
    }
}
