import SwiftUI
import ContractKit
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showFileImporter = false
    @State private var newCollectionName = ""
    @State private var showNewCollection = false
    @State private var addInput = ""
    @State private var showNewFolderSheet = false

    private var preferredCollectionId: String? {
        model.selectedCollectionId ?? model.clientData.collections.first?.id
    }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView { addMenu }
        } detail: {
            DetailColumn()
                .frame(minWidth: DS.detailMinWidth, maxWidth: .infinity)
        }
        .confirmationDialog(
            "Unsaved changes",
            isPresented: Binding(get: { model.pendingClose != nil },
                                 set: { if !$0 { model.pendingClose = nil } }),
            titleVisibility: .visible
        ) {
            Button("Save & Close") { model.resolvePendingClose(save: true) }
            Button("Close Without Saving", role: .destructive) { model.resolvePendingClose(save: false) }
            Button("Cancel", role: .cancel) { model.pendingClose = nil }
        } message: {
            Text("One or more requests have unsaved changes. Save them, or discard the edits.")
        }
        .toolbar { MainToolbar() }
        .overlay(alignment: .bottom) { StatusToast() }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [UTType.json, UTType.yaml, UTType.plainText],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { model.importFile(url: url) }
        }
        .sheet(item: $model.pendingCreation) { creation in
            RequestCreationSheet(creation: creation)
        }
        .sheet(isPresented: $showNewFolderSheet) {
            NewFolderSheet(preferredCollectionId: preferredCollectionId)
        }
        .sheet(isPresented: $model.showDiagnostics) { DiagnosticsSheet() }
        .sheet(isPresented: $model.showSyncReport) { SyncReportSheet() }
        .alert("New Collection", isPresented: $showNewCollection) {
            TextField("Name", text: $newCollectionName)
            Button("Create") {
                let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { model.addCollection(name: name) }
                newCollectionName = ""
            }
            Button("Cancel", role: .cancel) { newCollectionName = "" }
        }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil },
                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// The add/import popover content, shown from the sidebar's + button.
    private var addMenu: AddMenuPopover {
        AddMenuPopover(
            input: $addInput,
            onImportFile: {
                model.isAddMenuPresented = false
                showFileImporter = true
            },
            onImport: importUnified,
            onNewEmptyRequest: {
                model.isAddMenuPresented = false
                model.beginEmptyRequest()
            },
            onNewOperation: {
                model.isAddMenuPresented = false
                model.beginNewRequest(collectionId: preferredCollectionId)
            },
            onNewCollection: {
                model.isAddMenuPresented = false
                showNewCollection = true
            },
            onNewFolder: {
                model.isAddMenuPresented = false
                guard !model.clientData.collections.isEmpty else {
                    model.errorMessage = "Create a collection before adding a folder."
                    return
                }
                showNewFolderSheet = true
            }
        )
    }

    private func importUnified(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if value.lowercased().hasPrefix("curl ") || value.lowercased() == "curl" {
            do {
                model.isAddMenuPresented = false
                try model.importCurl(value)
                addInput = ""
            } catch {
                model.errorMessage = error.localizedDescription
            }
        } else if let url = URL(string: value),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, !value.contains(where: \.isWhitespace) {
            model.isAddMenuPresented = false
            addInput = ""
            Task { await model.importURL(value) }
        } else if model.importPastedText(value, displayName: "") {
            model.isAddMenuPresented = false
            addInput = ""
        }
    }
}

/// The detail column: open tabs + the selected item's editor. Its own view so a
/// selection change re-evaluates only this column, not the window-level body
/// (split view, toolbar, title, every sheet and alert).
private struct DetailColumn: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PreferenceKey.collectionBar) private var collectionBar = CollectionBarMode.multiple.rawValue

    var body: some View {
        let mode = CollectionBarMode(rawValue: collectionBar) ?? .multiple
        let showsCollectionBar = !model.openTabs.isEmpty
            && mode.showsBar(collectionCount: model.tabCollections.count)
        VStack(spacing: 0) {
            if showsCollectionBar {
                CollectionTabsBar()
            }
            if !model.openTabs.isEmpty {
                OpenTabsBar(filtered: showsCollectionBar)
            }
            detailContent
        }
        // Here, not on the window's root: this column already re-renders with the
        // selection, and the root (which also builds the toolbar) then doesn't.
        .navigationTitle(model.currentCollection?.name ?? "Redline")
        .navigationSubtitle(model.projection.map { "\($0.operations.count) operations · OpenAPI \($0.openapiVersion)" } ?? "OpenAPI-first API client")
        // Without the bar there's nothing to pick a collection with: show all tabs.
        .onChange(of: showsCollectionBar) { _, shows in
            if !shows { model.tabCollectionFilter = nil }
        }
    }

    /// Drafts are identified by their item, so switching gives them fresh `@State`.
    /// The request editor and the collection overview are NOT re-identified:
    /// rebuilding their AppKit-backed controls cost ~100 ms per switch, so they reuse
    /// their views and reset their own per-item state instead.
    @ViewBuilder private var detailContent: some View {
        if let draft = model.currentDraft {
            DraftEditorView(draft: draft)
                .id(RequestKey.draft(draft.id))
        } else if let op = model.selectedOperation {
            OperationDetailView(operation: op)
        } else if let collection = model.currentCollection, let path = model.currentFolderPath {
            FolderOverviewView(collection: collection, path: path)
        } else if let collection = model.currentCollection {
            CollectionOverviewView(collection: collection)
        } else {
            ContentUnavailableView {
                Label("No Collection", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("Import an OpenAPI document to begin.")
            } actions: {
                Button("Add or Import…") { AddMenu.present(model) }
            }
        }
    }
}

/// Main-window toolbar: environment switcher, sync, diagnostics, export.
///
/// Its body reads nothing from the model: each item is its own view that reads only
/// what it shows. A model read here would re-evaluate the whole toolbar on every
/// change to it (`clientData` changes on each poll, tab move or rename), and
/// AppKit re-lays out the glass items each time, which shows as a flicker.
private struct MainToolbar: ToolbarContent {
    /// The environment's name for the toolbar, at most 24 characters.
    static func shortName(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "No Environment" }
        return name.count > 24 ? String(name.prefix(23)) + "…" : name
    }

    var body: some ToolbarContent {
        ToolbarItemGroup {
            EnvironmentToolbarMenu()
            SyncToolbarButton()
            DiagnosticsToolbarButton()
            ExportToolbarMenu()
        }
    }
}

private struct EnvironmentToolbarMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button("No Environment") { model.setActiveEnvironment(nil) }
            if !model.clientData.environments.isEmpty { Divider() }
            Picker("Environment", selection: Binding(
                get: { model.clientData.activeEnvironmentId },
                set: { model.setActiveEnvironment($0) })) {
                ForEach(model.clientData.environments) { env in
                    Text(env.name).tag(Optional(env.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            SettingsLink { Text("Manage Environments…") }
        } label: {
            // The name is shown, so the item's glass capsule grows or shrinks
            // with it. Very long names are cut; the tooltip has the full one.
            Label(MainToolbar.shortName(model.activeEnvironment?.name), systemImage: "slider.horizontal.3")
                .labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help("Active environment for {{variables}}: \(model.activeEnvironment?.name ?? "none")")
    }
}

private struct SyncToolbarButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            Task { await model.syncCurrentSource() }
        } label: {
            // Always the same label, its icon spinning while a sync runs: swapping in
            // a ProgressView resized the item (and the glass group) on every poll.
            Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                .symbolEffect(.rotate, options: .repeating, isActive: model.isSyncing)
        }
        .disabled(model.currentSource?.remoteURL == nil || model.isSyncing)
        .help("Sync remote source (⌘⇧R)")
    }
}

private struct DiagnosticsToolbarButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.showDiagnostics = true
        } label: {
            Label("Diagnostics", systemImage: model.diagnosticCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal")
                .overlay(alignment: .topTrailing) {
                    if model.diagnosticCount > 0 {
                        Text("\(model.diagnosticCount)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(DS.space1)
                            .background(.red, in: Circle())
                            .offset(x: 8, y: -8)
                    }
                }
        }
        .tint(model.diagnosticCount > 0 ? .orange : nil)
        .help("Overlay and projection diagnostics")
    }
}

private struct ExportToolbarMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ExportMenu(model: model, sourceId: model.selectedSourceId)
    }
}

/// Floating Liquid Glass toast, bottom center. Its own view so status changes
/// re-render only the toast.
private struct StatusToast: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The container stays so the toast's own insertion and removal animate.
        VStack {
            if let message = model.statusMessage { toast(message) }
        }
        .motion(value: model.statusMessage)
    }

    private func toast(_ message: String) -> some View {
        HStack(spacing: DS.space2) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
            Text(message).font(.callout)
            Button { model.statusMessage = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, DS.space4)
        .padding(.vertical, DS.space2)
        .glassPanel()
        .padding(.bottom, DS.space4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: message) {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, model.statusMessage == message { model.statusMessage = nil }
        }
    }
}
