import SwiftUI
import ContractKit

/// Collection overview: the source is an attribute of the collection, so its
/// contract info, base URL, remote sync and polling configuration live here.
struct CollectionOverviewView: View {
    @Environment(AppModel.self) private var model
    let collection: ClientData.Collection
    @State private var showVariables = false
    @State private var confirmDelete = false
    @State private var scroll = ScrollPosition(edge: .top)

    private var source: SourceStore.SourceRecord? {
        model.source(withId: collection.sourceId)
    }

    /// From the in-memory source record (this used to read the store on every render).
    private var snapshotInfo: SourceStore.SnapshotInfo? {
        source.flatMap { source in source.snapshots.first { $0.hash == source.currentSnapshot } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                HStack(spacing: DS.space3) {
                    Image(systemName: "shippingbox.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: DS.space1) {
                        Text(collection.name).font(.title.bold())
                        if let projection = model.projection {
                            Text("\(projection.title) · OpenAPI \(projection.openapiVersion) · \(projection.operations.count) operations")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if source == nil {
                            Text("Empty collection — no source attached")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.bottom, DS.space2)

                if let source {
                    VStack(alignment: .leading, spacing: DS.space2) {
                        Text("Source").sectionHeader()
                        VStack(alignment: .leading, spacing: DS.space2) {
                            if let remote = source.remoteURL {
                                row("Remote URL", MonoText(remote, secondary: true))
                            } else {
                                row("Origin", Text("Imported file / pasted document").font(.caption))
                            }
                            if let info = snapshotInfo {
                                row("Snapshot", MonoText(String(info.hash.prefix(16)) + "…", secondary: true))
                                row("Format", Text(info.format.rawValue.uppercased()).font(.caption))
                                row("History", Text("\(source.snapshots.count) snapshot(s)").font(.caption))
                                row("Last fetched", Text(info.fetchedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption))
                            }
                            HStack(spacing: DS.space2) {
                                if source.remoteURL != nil {
                                    Button {
                                        Task { await model.syncCollection(collection.id, interactive: true) }
                                    } label: {
                                        Label(model.isSyncing ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                                    }
                                    .disabled(model.isSyncing)
                                }
                                ExportMenu(model: model, sourceId: source.id)
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                            }
                        }
                        .contentCard()
                    }

                    VStack(alignment: .leading, spacing: DS.space2) {
                        Text("Base URL").sectionHeader()
                        // Fresh per collection, so a half-typed URL never carries over.
                        BaseURLEditor().id(collection.id)
                            .contentCard()
                    }

                    if source.remoteURL != nil {
                        VStack(alignment: .leading, spacing: DS.space2) {
                            Text("Automatic polling").sectionHeader()
                            VStack(alignment: .leading, spacing: DS.space2) {
                                Picker("Check for provider updates", selection: Binding(
                                    get: { collection.pollIntervalMinutes ?? 0 },
                                    set: { model.setPollInterval(collection.id, minutes: $0 == 0 ? nil : $0) }
                                )) {
                                    Text("Off (manual sync only)").tag(0)
                                    Text("Every 5 minutes").tag(5)
                                    Text("Every 15 minutes").tag(15)
                                    Text("Every hour").tag(60)
                                }
                                .pickerStyle(.radioGroup)
                                if let last = collection.lastPolledAt {
                                    Text("Last checked: \(last.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .contentCard()
                        }
                    }
                }

                VStack(alignment: .leading, spacing: DS.space2) {
                    Text("Authorization").sectionHeader()
                    AuthEditor(collectionId: collection.id)
                }

                VStack(alignment: .leading, spacing: DS.space2) {
                    Text("Variables").sectionHeader()
                    VStack(alignment: .leading, spacing: DS.space2) {
                        Text("\(collection.variables.count + collection.secretVariableNames.count) variable(s) — substitute with {{name}} at send time.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Edit Variables…") { showVariables = true }
                    }
                    .contentCard()
                }

                VStack(alignment: .leading, spacing: DS.space2) {
                    Text("Requests").sectionHeader()
                    Text("\(collection.items.requestCount) requests · \(collection.items.folderCount) folders")
                        .font(.caption).foregroundStyle(.secondary)
                        .contentCard()
                }

                VStack(alignment: .leading, spacing: DS.space2) {
                    Text("Danger zone").sectionHeader()
                    VStack(alignment: .leading, spacing: DS.space2) {
                        Text("Deleting this collection also deletes its source: snapshots, Overlay customizations and remote configuration.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Delete Collection…", role: .destructive) { confirmDelete = true }
                    }
                    .contentCard()
                }
            }
            .padding(DS.space5)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollPosition($scroll)
        // The view is reused across collections (see ContentView): start each one at
        // the top with its dialogs closed.
        .onChange(of: collection.id) { _, _ in
            scroll.scrollTo(edge: .top)
            showVariables = false
            confirmDelete = false
        }
        .sheet(isPresented: $showVariables) {
            CollectionVariablesSheet(collectionId: collection.id)
        }
        .confirmationDialog("Delete “\(collection.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Collection and Source", role: .destructive) {
                model.deleteCollection(collection.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func row(_ label: String, _ value: some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            value
            Spacer()
        }
    }

}

/// Base-URL editing the OpenAPI way: the override is an Overlay customization of the
/// contract's `servers`, so it survives sync and appears in customized exports.
struct BaseURLEditor: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    private var isCustomized: Bool { model.isBaseURLCustomized }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(spacing: DS.space2) {
                VariableTextField("https://api.example.com/v1", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == model.effectiveServerURL)
                if isCustomized {
                    Button("Reset") {
                        model.resetBaseURL()
                        draft = model.effectiveServerURL ?? ""
                    }
                    .help("Restore the provider's original servers")
                }
            }
            HStack(spacing: DS.space1) {
                Image(systemName: isCustomized ? "pencil.circle.fill" : "info.circle")
                Text(isCustomized
                     ? "Customized via Overlay — source untouched."
                     : "Relative URLs resolve against the source's remote URL.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .onAppear { draft = model.effectiveServerURL ?? "" }
        .onChange(of: model.effectiveServerURL) { _, new in draft = new ?? "" }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != model.effectiveServerURL else { return }
        model.setBaseURL(trimmed)
        draft = model.effectiveServerURL ?? draft
    }
}