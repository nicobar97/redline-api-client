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
            if let op = model.selectedOperation {
                OperationDetailView(operation: op)
            } else if let collection = model.currentCollection {
                CollectionOverviewView(collection: collection)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("Import an OpenAPI document to begin").font(.title3)
                    Text("The source stays immutable. Your customizations live in an Overlay.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Import File…") { showFileImporter = true }
                        Button("Paste OpenAPI…") { showPasteImporter = true }
                        Button("Import from URL…") { showURLImporter = true }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { showFileImporter = true } label: { Label("Import File", systemImage: "square.and.arrow.down") }
                Button { showPasteImporter = true } label: { Label("Paste OpenAPI", systemImage: "doc.on.clipboard") }
                Button { showURLImporter = true } label: { Label("Import URL", systemImage: "link") }
            }
            ToolbarItemGroup {
                if model.isSyncing { ProgressView().controlSize(.small) }
                Button {
                    Task { await model.syncCurrentSource() }
                } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                .disabled(model.currentSource?.remoteURL == nil || model.isSyncing)

                Button {
                    model.showDiagnostics = true
                } label: {
                    Label("Diagnostics", systemImage: model.diagnosticCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal")
                }
                .tint(model.diagnosticCount > 0 ? .orange : nil)

                Menu {
                    Button("Original Source (byte-for-byte)…") { model.exportOriginal() }
                    Button("Effective Document (JSON)…") { model.exportCustomized(format: .json) }
                    Button("Effective Document (YAML)…") { model.exportCustomized(format: .yaml) }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(model.selectedSourceId == nil)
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

    @ViewBuilder private var statusBar: some View {
        if let message = model.statusMessage {
            HStack {
                Text(message).font(.callout)
                Spacer()
                Button { model.statusMessage = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial)
            .task(id: message) {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if model.statusMessage == message { model.statusMessage = nil }
            }
        }
    }
}