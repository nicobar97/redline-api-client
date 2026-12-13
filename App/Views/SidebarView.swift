import SwiftUI
import ContractKit

/// Collection-first navigation (product rule): requests only exist inside
/// collections, and a collection owns its source — there is no standalone sources
/// list. Importing creates a collection whose folders mirror the OpenAPI tags.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @Binding var showNewCollection: Bool
    @Binding var newCollectionName: String
    @State private var searchText = ""

    var body: some View {
        List {
            Section {
                ForEach(model.clientData.collections) { collection in
                    CollectionOutline(collection: collection, searchText: searchText)
                }
                if model.clientData.collections.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No collections yet").font(.callout)
                        Text("Import a file, paste a document (⌘⇧V), or add a URL. Each import becomes a collection; OpenAPI tags become folders.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                HStack {
                    Text("Collections")
                    Spacer()
                    Button { showNewCollection = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.plain)
                        .help("New empty collection")
                }
            }
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: "Filter requests")
        .navigationSplitViewColumnWidth(min: 250, ideal: 300)
    }
}

func methodColor(_ method: String) -> Color {
    switch method.uppercased() {
    case "GET": return .blue
    case "POST": return .green
    case "PUT", "PATCH": return .orange
    case "DELETE": return .red
    default: return .secondary
    }
}

struct CollectionOutline: View {
    @EnvironmentObject var model: AppModel
    let collection: ClientData.Collection
    let searchText: String
    @State private var expanded = true
    @State private var newFolderName = ""
    @State private var showNewFolder = false
    @State private var showVariables = false
    @State private var confirmDelete = false

    private var isSearching: Bool { !searchText.isEmpty }
    private var isSelected: Bool { model.selectedCollectionId == collection.id }
    private var source: SourceStore.SourceRecord? {
        collection.sourceId.flatMap { id in model.sources.first { $0.id == id } }
    }

    /// Filtered tree: keep folders that contain matching requests.
    private var visibleItems: [ClientData.Collection.Item] {
        guard isSearching else { return collection.items }
        let q = searchText.lowercased()
        func matches(_ ref: ClientData.RequestReference) -> Bool {
            ref.path.lowercased().contains(q) || ref.method.lowercased().contains(q)
            || (ref.displayName?.lowercased().contains(q) ?? false)
            || (ref.operationId?.lowercased().contains(q) ?? false)
        }
        func filter(_ items: [ClientData.Collection.Item]) -> [ClientData.Collection.Item] {
            items.compactMap { item in
                switch item {
                case .request(let r): return matches(r) ? item : nil
                case .folder(let c):
                    let children = filter(c.items)
                    return children.isEmpty ? nil : .folder(ClientData.Collection(id: c.id, name: c.name, items: children))
                }
            }
        }
        return filter(collection.items)
    }

    var body: some View {
        if !isSearching || !visibleItems.isEmpty {
            DisclosureGroup(isExpanded: isSearching ? .constant(true) : $expanded) {
                ForEach(visibleItems, id: \.id) { item in
                    switch item {
                    case .folder(let folder):
                        FolderOutline(folder: folder, collectionId: collection.id, searchText: searchText)
                    case .request(let ref):
                        RequestRow(reference: ref, collectionId: collection.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    Text(collection.name)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .lineLimit(1)
                    if source?.remoteURL != nil {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.caption2).foregroundStyle(.secondary)
                            .help("Remote source — syncable")
                    }
                    if collection.pollIntervalMinutes != nil {
                        Image(systemName: "clock.arrow.2.circlepath")
                            .font(.caption2).foregroundStyle(.secondary)
                            .help("Polling every \(collection.pollIntervalMinutes ?? 0) min")
                    }
                    Spacer()
                    Button { showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                        .buttonStyle(.plain).font(.caption)
                        .help("New folder")
                }
                .contentShape(Rectangle())
                .onTapGesture { model.selectCollection(collection.id) }
                .contextMenu {
                    Button("Show Overview") { model.selectCollection(collection.id) }
                    if source?.remoteURL != nil {
                        Button("Sync Now") {
                            Task { await model.syncCollection(collection.id, interactive: true) }
                        }
                        Menu("Polling") {
                            Button("Off") { model.setPollInterval(collection.id, minutes: nil) }
                            Divider()
                            Button("Every 5 minutes") { model.setPollInterval(collection.id, minutes: 5) }
                            Button("Every 15 minutes") { model.setPollInterval(collection.id, minutes: 15) }
                            Button("Every hour") { model.setPollInterval(collection.id, minutes: 60) }
                        }
                    }
                    Divider()
                    Button("Edit Variables…") { showVariables = true }
                    Button("New Folder…") { showNewFolder = true }
                    Divider()
                    Button("Delete Collection…", role: .destructive) { confirmDelete = true }
                }
            }
            .sheet(isPresented: $showVariables) {
                CollectionVariablesSheet(collectionId: collection.id, isPresented: $showVariables)
            }
            .alert("New Folder", isPresented: $showNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") {
                    if !newFolderName.isEmpty {
                        model.addFolder(named: newFolderName, toCollection: collection.id)
                    }
                    newFolderName = ""
                }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            }
            .confirmationDialog(
                "Delete “\(collection.name)”?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete Collection and Source", role: .destructive) {
                    model.deleteCollection(collection.id)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(source != nil
                     ? "This also deletes the collection's OpenAPI source: all snapshots, its Overlay customizations, and remote sync configuration. This cannot be undone."
                     : "This collection is empty and has no source.")
            }
        }
    }
}

struct FolderOutline: View {
    @EnvironmentObject var model: AppModel
    let folder: ClientData.Collection
    let collectionId: String
    let searchText: String
    @State private var expanded = true

    private var isSearching: Bool { !searchText.isEmpty }

    var body: some View {
        DisclosureGroup(isExpanded: isSearching ? .constant(true) : $expanded) {
            ForEach(folder.items, id: \.id) { item in
                switch item {
                case .folder(let sub):
                    FolderOutline(folder: sub, collectionId: collectionId, searchText: searchText)
                case .request(let ref):
                    RequestRow(reference: ref, collectionId: collectionId)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(.secondary).font(.caption)
                Text(folder.name).font(.callout).lineLimit(1)
                Spacer()
                Text("\(folder.items.count)").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}

struct RequestRow: View {
    @EnvironmentObject var model: AppModel
    let reference: ClientData.RequestReference
    let collectionId: String

    private var operation: ApiOperation? {
        guard reference.sourceId == model.selectedSourceId else { return nil }
        return model.projection?.operations.first {
            $0.method == reference.method.uppercased() && $0.path == reference.path
        }
    }

    private var isSelected: Bool {
        reference.sourceId == model.selectedSourceId
        && model.selectedOperationId == "\(reference.method.uppercased()) \(reference.path)"
    }

    var body: some View {
        Button {
            model.openRequest(reference, collectionId: collectionId)
        } label: {
            HStack(spacing: 7) {
                Text(reference.method.uppercased())
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(methodColor(reference.method))
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(reference.path)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                    if let summary = operation?.summary ?? reference.displayName {
                        Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if operation?.deprecated == true {
                    Image(systemName: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange)
                }
                Spacer()
            }
            .padding(.vertical, 2).padding(.horizontal, 4)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open") { model.openRequest(reference, collectionId: collectionId) }
            if let op = operation {
                Button("Reset Customizations") {
                    model.resetCustomization(target: OverlayAuthor.operationTarget(method: op.method, path: op.path))
                }
            }
            Divider()
            Button("Remove from Collection", role: .destructive) {
                model.removeRequest(reference.id, fromCollection: collectionId)
            }
        }
    }
}