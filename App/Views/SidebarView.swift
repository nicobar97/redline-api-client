import SwiftUI
import ContractKit

/// Collection-first navigation (product rule): requests only exist inside
/// collections, and a collection owns its source. Each collection is a Liquid
/// Glass bubble; OpenAPI tags become folders inside it.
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
                    VStack(alignment: .leading, spacing: DS.space1) {
                        Text("No collections yet").font(.callout)
                        Text("Import a file, paste a document, or add a URL.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, DS.space1)
                }
            } header: {
                HStack {
                    Text("Collections")
                    Spacer()
                    Menu {
                        Button("New Request") {
                            model.addDraftRequest(collectionId: model.selectedCollectionId)
                        }
                        Button("New Collection…") { showNewCollection = true }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add request or collection")
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $searchText, placement: .sidebar, prompt: "Filter requests")
        .navigationSplitViewColumnWidth(min: 260, ideal: 310)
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
                case .draft(let d):
                    return (d.name.lowercased().contains(q) || d.url.lowercased().contains(q)
                            || d.method.lowercased().contains(q)) ? item : nil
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
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: DS.space2) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees((expanded || isSearching) ? 90 : 0))
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Expand \(collection.name)")

                    HStack(spacing: DS.space2) {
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
                    }
                    .contentShape(Rectangle())
                    .accessibilityLabel("Collection \(collection.name)")
                    .onTapGesture { model.selectCollection(collection.id) }
                    .contextMenu { collectionMenu }
                }

                if expanded || isSearching {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleItems, id: \.id) { item in
                            switch item {
                            case .folder(let folder):
                                FolderOutline(folder: folder, collectionId: collection.id, searchText: searchText)
                            case .request(let ref):
                                RequestRow(reference: ref, collectionId: collection.id)
                            case .draft(let draft):
                                DraftRow(draft: draft, collectionId: collection.id)
                            }
                        }
                    }
                    .padding(.leading, DS.space3)
                    .padding(.top, DS.space1)
                }
            }
            .padding(DS.space2)
            .glassPanel()
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: DS.space1, leading: DS.space2, bottom: DS.space1, trailing: DS.space2))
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

    @ViewBuilder private var collectionMenu: some View {
        Button("Show Overview") { model.selectCollection(collection.id) }
        Button("New Request") { model.addDraftRequest(collectionId: collection.id) }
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

struct FolderOutline: View {
    @EnvironmentObject var model: AppModel
    let folder: ClientData.Collection
    let collectionId: String
    let searchText: String
    @State private var expanded = true

    private var isSearching: Bool { !searchText.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DS.space2) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees((expanded || isSearching) ? 90 : 0))
                        .frame(width: 10, height: 10)
                }
                .buttonStyle(.plain)
                Image(systemName: "folder").foregroundStyle(.secondary).font(.caption)
                Text(folder.name).font(.callout).lineLimit(1)
                Spacer()
                Text("\(folder.items.count)").font(.caption2).foregroundStyle(.tertiary)
            }
            .accessibilityLabel("Folder \(folder.name)")
            if expanded || isSearching {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(folder.items, id: \.id) { item in
                        switch item {
                        case .folder(let sub):
                            FolderOutline(folder: sub, collectionId: collectionId, searchText: searchText)
                        case .request(let ref):
                            RequestRow(reference: ref, collectionId: collectionId)
                        case .draft(let draft):
                            DraftRow(draft: draft, collectionId: collectionId)
                        }
                    }
                }
                .padding(.leading, DS.space3)
            }
        }
    }
}

/// Workspace-owned draft request row.
struct DraftRow: View {
    @EnvironmentObject var model: AppModel
    let draft: ClientData.DraftRequest
    let collectionId: String

    private var isSelected: Bool { model.selectedDraftId == draft.id }

    var body: some View {
        Button {
            model.openDraft(draft.id, collectionId: collectionId)
        } label: {
            HStack(spacing: 7) {
                Text(draft.method.uppercased())
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(DS.methodColor(draft.method))
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(draft.name).font(.caption).lineLimit(1)
                    Text(draft.url).font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let status = model.lastStatusByOperation["draft:\(draft.id)"] {
                    Circle().fill(DS.statusColor(status)).frame(width: 6, height: 6)
                }
            }
            .padding(.vertical, 2).padding(.horizontal, DS.space1)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: DS.cornerSmall))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(draft.method.uppercased()) \(draft.name)")
        .contextMenu {
            Button("Open") { model.openDraft(draft.id, collectionId: collectionId) }
            Button("Duplicate") { model.duplicateDraft(draft.id, collectionId: collectionId) }
            Divider()
            Button("Delete", role: .destructive) { model.removeDraft(draft.id, collectionId: collectionId) }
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
                    .foregroundStyle(DS.methodColor(reference.method))
                    .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(reference.path)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                    if let summary = operation?.summary ?? reference.displayName {
                        Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if reference.sourceId == model.selectedSourceId,
                   let status = model.lastStatusByOperation["\(reference.method.uppercased()) \(reference.path)"] {
                    Circle()
                        .fill(DS.statusColor(status))
                        .frame(width: 6, height: 6)
                        .help("Last response: \(status == 0 ? "error" : "\(status)")")
                }
            }
            .padding(.vertical, 2).padding(.horizontal, DS.space1)
            .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: DS.cornerSmall))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(reference.method.uppercased()) \(reference.path)")
        .accessibilityHint(operation?.summary ?? reference.displayName ?? "")
        .contextMenu {
            Button("Open") { model.openRequest(reference, collectionId: collectionId) }
            Button("Duplicate as Editable Request") {
                if let op = operation {
                    model.duplicateAsDraft(from: op, collectionId: collectionId)
                }
            }
            if let op = operation {
                Button("Restore Customizations") {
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