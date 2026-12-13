import SwiftUI
import ContractKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showFileImporter = false
    @State private var showURLImporter = false
    @State private var showPasteImporter = false
    @State private var remoteURLText = ""
    @State private var newCollectionName = ""
    @State private var showNewCollection = false

    var body: some View {
        NavigationSplitView {
            SidebarView(showNewCollection: $showNewCollection, newCollectionName: $newCollectionName)
        } detail: {
            VStack(spacing: 0) {
                if !model.openTabs.isEmpty {
                    OpenTabsBar()
                }
                detailContent
            }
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
            Text("One or more drafts have unsaved changes. Save them to the collection, or discard the edits.")
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { showFileImporter = true } label: { Label("Import File", systemImage: "square.and.arrow.down") }
                    .help("Import OpenAPI file (⌘⇧I)")
                Button { showPasteImporter = true } label: { Label("Paste OpenAPI", systemImage: "doc.on.clipboard") }
                    .help("Paste OpenAPI JSON/YAML (⌘⇧V)")
                Button { showURLImporter = true } label: { Label("Import URL", systemImage: "link") }
                    .help("Import from remote URL (⌘⇧U)")
            }
            ToolbarItemGroup {
                Menu {
                    Button("No Environment") {
                        model.clientData.activeEnvironmentId = nil
                        model.saveClientData()
                    }
                    if !model.clientData.environments.isEmpty { Divider() }
                    ForEach(model.clientData.environments) { env in
                        Button {
                            model.clientData.activeEnvironmentId = env.id
                            model.saveClientData()
                        } label: {
                            if model.clientData.activeEnvironmentId == env.id {
                                Label(env.name, systemImage: "checkmark")
                            } else {
                                Text(env.name)
                            }
                        }
                    }
                    Divider()
                    SettingsLink { Text("Manage Environments…") }
                } label: {
                    Label("Environment", systemImage: "slider.horizontal.3")
                }
                .help("Active environment for {{variables}}")

                Button {
                    Task { await model.syncCurrentSource() }
                } label: {
                    // Spinner lives inside the button so it stays within the glass toolbar.
                    if model.isSyncing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(model.currentSource?.remoteURL == nil || model.isSyncing)
                .help("Sync remote source (⌘⇧R)")

                Button {
                    model.showDiagnostics = true
                } label: {
                    Label("Diagnostics", systemImage: model.diagnosticCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal")
                        .overlay(alignment: .topTrailing) {
                            if model.diagnosticCount > 0 {
                                Text("\(model.diagnosticCount)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(4)
                                    .background(.red, in: Circle())
                                    .offset(x: 8, y: -8)
                            }
                        }
                }
                .tint(model.diagnosticCount > 0 ? .orange : nil)
                .help("Overlay and projection diagnostics")

                ExportMenu(sourceId: model.selectedSourceId)
            }
        }
        .navigationTitle(model.currentCollection?.name ?? "Redline")
        .navigationSubtitle(model.projection.map { "\($0.operations.count) operations · OpenAPI \($0.openapiVersion)" } ?? "OpenAPI-first API client")
        .overlay(alignment: .bottom) { statusBar }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [UTType.json, UTType.yaml, UTType.plainText],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { model.importFile(url: url) }
        }
        .sheet(isPresented: $showURLImporter) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Import from remote URL").font(.headline)
                TextField("https://api.example.com/openapi.yaml", text: $remoteURLText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 420)
                Text("Fetched with SSRF guards, size limits and timeouts. The document is stored as an immutable snapshot.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { showURLImporter = false }
                    Button("Import") {
                        showURLImporter = false
                        let url = remoteURLText
                        Task { await model.importURL(url) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(remoteURLText.isEmpty)
                }
            }
            .padding(20)
        }
        .sheet(isPresented: $showPasteImporter) { PasteImportSheet(isPresented: $showPasteImporter) }
        .sheet(item: $model.pendingCreation) { creation in
            RequestCreationSheet(creation: creation)
        }
        .sheet(isPresented: Binding(get: { model.fixingActionIndex != nil },
                                    set: { if !$0 { model.fixingActionIndex = nil } })) {
            if let index = model.fixingActionIndex {
                OverlayActionFixSheet(index: index)
            }
        }
        .sheet(isPresented: $model.showDiagnostics) { DiagnosticsSheet() }
        .sheet(isPresented: $model.showSyncReport) { SyncReportSheet() }
        .alert("New Collection", isPresented: $showNewCollection) {
            TextField("Name", text: $newCollectionName)
            Button("Create") {
                if !newCollectionName.isEmpty { model.addCollection(name: newCollectionName) }
                newCollectionName = ""
            }
            Button("Cancel", role: .cancel) { newCollectionName = "" }
        }
        .onReceive(NotificationCenter.default.publisher(for: .importFile)) { _ in showFileImporter = true }
        .onReceive(NotificationCenter.default.publisher(for: .importURL)) { _ in showURLImporter = true }
        .onReceive(NotificationCenter.default.publisher(for: .importPaste)) { _ in showPasteImporter = true }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil },
                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder private var detailContent: some View {
        if let draft = model.currentDraft {
            DraftEditorView(draft: draft)
        } else if let op = model.selectedOperation {
            OperationDetailView(operation: op)
        } else if let collection = model.currentCollection {
            CollectionOverviewView(collection: collection)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Import an OpenAPI document to begin").font(.title3)
                HStack {
                    Button("Import File…") { showFileImporter = true }
                    Button("Paste OpenAPI…") { showPasteImporter = true }
                    Button("Import from URL…") { showURLImporter = true }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Floating Liquid Glass toast, bottom center.
    @ViewBuilder private var statusBar: some View {
        if let message = model.statusMessage {
            HStack(spacing: DS.space2) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                Text(message).font(.callout)
                Button { model.statusMessage = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, DS.space4)
            .padding(.vertical, DS.space2)
            .glassPanel()
            .padding(.bottom, DS.space4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: message) {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if model.statusMessage == message { model.statusMessage = nil }
            }
        }
    }
}