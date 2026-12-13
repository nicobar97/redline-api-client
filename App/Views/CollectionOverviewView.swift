import SwiftUI
import ContractKit

/// Collection overview: the source is an attribute of the collection, so its
/// contract info, remote sync state and polling configuration live here.
struct CollectionOverviewView: View {
    @EnvironmentObject var model: AppModel
    let collection: ClientData.Collection

    private var source: SourceStore.SourceRecord? {
        collection.sourceId.flatMap { id in model.sources.first { $0.id == id } }
    }

    private var snapshotInfo: SourceStore.SnapshotInfo? {
        guard let source else { return nil }
        return try? model.store.sources.currentSnapshotInfo(source.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: "shippingbox.fill")
                        .font(.largeTitle)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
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

                if let source {
                    GroupBox("Source") {
                        VStack(alignment: .leading, spacing: 8) {
                            if let remote = source.remoteURL {
                                LabeledContent("Remote URL") {
                                    Text(remote)
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            } else {
                                LabeledContent("Origin", value: "Imported file / pasted document")
                            }
                            if let info = snapshotInfo {
                                LabeledContent("Snapshot") {
                                    Text(String(info.hash.prefix(16)) + "…")
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                                LabeledContent("Format", value: info.format.rawValue.uppercased())
                                LabeledContent("Snapshots stored", value: "\(source.snapshots.count)")
                                LabeledContent("Last fetched", value: info.fetchedAt.formatted(date: .abbreviated, time: .shortened))
                            }
                            HStack {
                                if source.remoteURL != nil {
                                    Button {
                                        Task { await model.syncCollection(collection.id, interactive: true) }
                                    } label: {
                                        Label(model.isSyncing ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                                    }
                                    .disabled(model.isSyncing)
                                }
                                Menu {
                                    Button("Original Source (byte-for-byte)…") { model.exportOriginal() }
                                    Button("Effective Document (JSON)…") { model.exportCustomized(format: .json) }
                                    Button("Effective Document (YAML)…") { model.exportCustomized(format: .yaml) }
                                } label: {
                                    Label("Export", systemImage: "square.and.arrow.up")
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    GroupBox("Base URL (servers)") {
                        BaseURLEditor()
                    }

                    if source.remoteURL != nil {
                        GroupBox("Automatic polling") {
                            VStack(alignment: .leading, spacing: 8) {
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
                                Text("Updates are stored as new immutable snapshots. Your customizations are reconciled and any conflicts or orphaned actions are reported — nothing is silently discarded.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                        }
                    }
                }

                GroupBox("Requests") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(requestCount(in: collection.items)) request(s) in \(folderCount(in: collection.items)) folder(s). OpenAPI tags became folders at import; requests reference operations and never duplicate the contract.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Select a request in the sidebar to open the editor.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func requestCount(in items: [ClientData.Collection.Item]) -> Int {
        items.reduce(0) { count, item in
            switch item {
            case .request: return count + 1
            case .folder(let c): return count + requestCount(in: c.items)
            }
        }
    }

    private func folderCount(in items: [ClientData.Collection.Item]) -> Int {
        items.reduce(0) { count, item in
            switch item {
            case .request: return count
            case .folder(let c): return count + 1 + folderCount(in: c.items)
            }
        }
    }
}

/// Base-URL editing the OpenAPI way: the override is an Overlay customization of the
/// contract's `servers`, so it survives sync and appears in customized exports.
struct BaseURLEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var draft = ""

    private var isCustomized: Bool {
        model.overlay.actions.contains { action in
            action.target == "$.servers[0].url" || action.target == "$.servers"
            || (action.target == "$" && action.update?["servers"] != nil)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("https://api.example.com/v1", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(save)
                Button("Save to Overlay", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == model.effectiveServerURL)
                if isCustomized {
                    Button("Reset") {
                        model.resetBaseURL()
                        draft = model.effectiveServerURL ?? ""
                    }
                    .help("Restore the provider's original servers")
                }
            }
            HStack(spacing: 4) {
                Image(systemName: isCustomized ? "pencil.circle.fill" : "info.circle")
                Text(isCustomized
                     ? "Base URL is customized via the Overlay — the provider's source is untouched."
                     : "Relative server URLs (e.g. /api/v3) resolve against the source's remote URL. Saving an override writes an Overlay action on servers.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(4)
        .onAppear { draft = model.effectiveServerURL ?? "" }
        .onChange(of: model.effectiveServerURL) { _, new in draft = new ?? "" }
    }

    private func save() {
        model.setBaseURL(draft)
        draft = model.effectiveServerURL ?? draft
    }
}

