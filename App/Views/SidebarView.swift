import SwiftUI
import UniformTypeIdentifiers
import ContractKit

/// Payload for sidebar drag & drop (requests, drafts, folders between containers).
struct SidebarDragPayload: Codable, Transferable {
    enum Kind: String, Codable { case request, draft, folder }
    var kind: Kind
    var collectionId: String
    var itemId: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// Native sidebar: `List` + `DisclosureGroup` (native chevrons, sizing, selection and
/// keyboard navigation). Collections own sources; tags become folders; requests and
/// drafts are draggable rows with rich context menus.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @Binding var showNewCollection: Bool
    @Binding var newCollectionName: String
    @State private var searchText = ""
    @State private var expanded: [String: Bool] = [:]
    @State private var renameTarget: RenameTarget?
    @State private var renameText = ""
    @State private var folderToDelete: FolderRef?

    enum RenameTarget: Equatable {
        case collection(String)
        case folder(collectionId: String, folderId: String)
    }

    struct FolderRef: Equatable {
        let collectionId: String
        let folderId: String
        let name: String
    }

    private var selection: Binding<String?> {
        Binding {
            if let draft = model.selectedDraftId { return "draft:\(draft)" }
            return model.selectedOperationId
        } set: { newValue in
            guard let newValue else { return }
            if newValue.hasPrefix("draft:") {
                let id = String(newValue.dropFirst(6))
                if let owner = model.clientData.collections.first(where: {
                    Self.containsDraft(id, in: $0.items)
                }) {
                    model.openDraft(id, collectionId: owner.id)
                }
            } else if let op = model.projection?.operations.first(where: { $0.id == newValue }),
                      let owner = model.clientData.collections.first(where: { $0.sourceId == model.selectedSourceId }) {
                if let ref = AppModel.findReference(method: op.method, path: op.path, in: owner.items) {
                    model.openRequest(ref, collectionId: owner.id)
                }
            }
        }
    }

    static func containsDraft(_ id: String, in items: [ClientData.Collection.Item]) -> Bool {
        items.contains { item in
            switch item {
            case .draft(let d): return d.id == id
            case .folder(let c): return containsDraft(id, in: c.items)
            case .request: return false
            }
        }
    }

    private func expansion(_ id: String) -> Binding<Bool> {
        Binding {
            expanded[id] ?? true
        } set: { newValue in
            expanded[id] = newValue
        }
    }

    /// Apply expansion to a whole subtree (collection or folder).
    static func setSubtree(_ map: inout [String: Bool], _ id: String,
                           items: [ClientData.Collection.Item], _ value: Bool) {
        map[id] = value
        for item in items {
            if case .folder(let f) = item {
                setSubtree(&map, f.id, items: f.items, value)
            }
        }
    }

    private func setAll(_ value: Bool) {
        for collection in model.clientData.collections {
            Self.setSubtree(&expanded, collection.id, items: collection.items, value)
        }
    }

    var body: some View {
        List(selection: selection) {
            Section {
                ForEach(model.clientData.collections) { collection in
                    CollectionSection(collection: collection, searchText: searchText,
                                      expandedMap: $expanded,
                                      renameTarget: $renameTarget, renameText: $renameText,
                                      folderToDelete: $folderToDelete)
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
                            model.beginNewRequest(collectionId: model.selectedCollectionId)
                        }
                        Button("New Collection…") { showNewCollection = true }
                        Divider()
                        Button("Expand All") { setAll(true) }
                        Button("Collapse All") { setAll(false) }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add request or collection")
                }
                .contextMenu {
                    Button("Expand All") { setAll(true) }
                    Button("Collapse All") { setAll(false) }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $searchText, placement: .sidebar, prompt: "Filter requests")
        .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 480)
        .alert("Rename", isPresented: Binding(get: { renameTarget != nil },
                                             set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let target = renameTarget {
                    switch target {
                    case .collection(let id):
                        model.renameCollection(id, to: renameText)
                    case .folder(let collectionId, let folderId):
                        model.renameFolder(collectionId: collectionId, folderId: folderId, to: renameText)
                    }
                }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
        .confirmationDialog(
            "Delete folder “\(folderToDelete?.name ?? "")”?",
            isPresented: Binding(get: { folderToDelete != nil },
                                 set: { if !$0 { folderToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let ref = folderToDelete {
                    model.deleteFolder(collectionId: ref.collectionId, folderId: ref.folderId)
                }
                folderToDelete = nil
            }
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: {
            Text("Requests inside are references only — the OpenAPI contract is not affected.")
        }
    }
}

/// One collection: native DisclosureGroup with a drop target on its header.
private struct CollectionSection: View {
    @EnvironmentObject var model: AppModel
    let collection: ClientData.Collection
    let searchText: String
    @Binding var expandedMap: [String: Bool]
    @Binding var renameTarget: SidebarView.RenameTarget?
    @Binding var renameText: String
    @Binding var folderToDelete: SidebarView.FolderRef?
    @State private var dropTargeted = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var showVariables = false
    @State private var confirmDelete = false

    private var isSearching: Bool { !searchText.isEmpty }
    private var source: SourceStore.SourceRecord? {
        collection.sourceId.flatMap { id in model.sources.first { $0.id == id } }
    }

    /// Header highlight is manual so selecting a collection never highlights its
    /// child rows (native DisclosureGroup selection would tint the whole subtree).
    private var isHeaderSelected: Bool {
        model.selectedCollectionId == collection.id
        && model.selectedOperationId == nil
        && model.selectedDraftId == nil
    }

    private var expansionBinding: Binding<Bool> {
        Binding {
            expandedMap[collection.id] ?? true
        } set: { newValue in
            expandedMap[collection.id] = newValue
        }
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
            DisclosureGroup(isExpanded: isSearching ? .constant(true) : expansionBinding) {
                ForEach(visibleItems, id: \.id) { item in
                    switch item {
                    case .folder(let folder):
                        FolderSection(folder: folder, collectionId: collection.id, parentFolderId: nil,
                                      searchText: searchText, expandedMap: $expandedMap,
                                      renameTarget: $renameTarget,
                                      renameText: $renameText, folderToDelete: $folderToDelete)
                    case .request(let ref):
                        RequestRow(reference: ref, collectionId: collection.id, parentFolderId: nil)
                    case .draft(let draft):
                        DraftRow(draft: draft, collectionId: collection.id, parentFolderId: nil)
                    }
                }
            } label: {
                HStack(spacing: DS.space2) {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(model.selectedCollectionId == collection.id ? Color.accentColor : Color.secondary)
                    Text(collection.name).lineLimit(1)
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
                .padding(.vertical, DS.space1)
                .padding(.horizontal, DS.space1)
                .background(isHeaderSelected ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: RoundedRectangle(cornerRadius: DS.cornerSmall))
                .contentShape(Rectangle())
                .accessibilityLabel("Collection \(collection.name)")
                .onTapGesture { model.selectCollection(collection.id) }
                .dropDestination(for: SidebarDragPayload.self) { items, _ in
                    for payload in items {
                        model.move(payload, toCollection: collection.id, folderId: nil, beforeItemId: nil)
                    }
                    return true
                } isTargeted: { dropTargeted = $0 }
                .overlay(alignment: .bottom) {
                    if dropTargeted {
                        Capsule().fill(Color.accentColor).frame(height: 2)
                    }
                }
                .contextMenu {
                    Button("Show Overview") { model.selectCollection(collection.id) }
                    Button("Expand All") {
                        SidebarView.setSubtree(&expandedMap, collection.id, items: collection.items, true)
                    }
                    Button("Collapse All") {
                        SidebarView.setSubtree(&expandedMap, collection.id, items: collection.items, false)
                    }
                    Divider()
                    Button("New Request") { model.beginNewRequest(collectionId: collection.id) }
                    Button("New Folder…") { showNewFolder = true }
                    Button("Rename…") {
                        renameText = collection.name
                        renameTarget = .collection(collection.id)
                    }
                    if source?.remoteURL != nil {
                        Divider()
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
            .confirmationDialog("Delete “\(collection.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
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

/// Nested folder: native DisclosureGroup, draggable, drop target, full context menu.
private struct FolderSection: View {
    @EnvironmentObject var model: AppModel
    let folder: ClientData.Collection
    let collectionId: String
    let parentFolderId: String?
    let searchText: String
    @Binding var expandedMap: [String: Bool]
    @Binding var renameTarget: SidebarView.RenameTarget?
    @Binding var renameText: String
    @Binding var folderToDelete: SidebarView.FolderRef?
    @State private var dropTargeted = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    private var isSearching: Bool { !searchText.isEmpty }

    private var expansionBinding: Binding<Bool> {
        Binding {
            expandedMap[folder.id] ?? true
        } set: { newValue in
            expandedMap[folder.id] = newValue
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: isSearching ? .constant(true) : expansionBinding) {
            ForEach(folder.items, id: \.id) { item in
                switch item {
                case .folder(let sub):
                    FolderSection(folder: sub, collectionId: collectionId, parentFolderId: folder.id,
                                  searchText: searchText, expandedMap: $expandedMap,
                                  renameTarget: $renameTarget,
                                  renameText: $renameText, folderToDelete: $folderToDelete)
                case .request(let ref):
                    RequestRow(reference: ref, collectionId: collectionId, parentFolderId: folder.id)
                case .draft(let draft):
                    DraftRow(draft: draft, collectionId: collectionId, parentFolderId: folder.id)
                }
            }
        } label: {
            HStack(spacing: DS.space2) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(folder.name).lineLimit(1)
                Spacer()
                Text("\(folder.items.count)").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .accessibilityLabel("Folder \(folder.name)")
            .draggable(SidebarDragPayload(kind: .folder, collectionId: collectionId, itemId: folder.id))
            .dropDestination(for: SidebarDragPayload.self) { items, _ in
                for payload in items {
                    model.move(payload, toCollection: collectionId, folderId: folder.id, beforeItemId: nil)
                }
                return true
            } isTargeted: { dropTargeted = $0 }
            .overlay(alignment: .bottom) {
                if dropTargeted {
                    Capsule().fill(Color.accentColor).frame(height: 2)
                }
            }
            .contextMenu {
                Button("Expand All") {
                    SidebarView.setSubtree(&expandedMap, folder.id, items: folder.items, true)
                }
                Button("Collapse All") {
                    SidebarView.setSubtree(&expandedMap, folder.id, items: folder.items, false)
                }
                Divider()
                Button("New Request Here") {
                    model.beginNewRequest(collectionId: collectionId, folderId: folder.id)
                }
                Button("New Subfolder…") { showNewFolder = true }
                Button("Rename…") {
                    renameText = folder.name
                    renameTarget = .folder(collectionId: collectionId, folderId: folder.id)
                }
                Divider()
                Button("Delete Folder…", role: .destructive) {
                    folderToDelete = SidebarView.FolderRef(collectionId: collectionId, folderId: folder.id, name: folder.name)
                }
            }
        }
        .alert("New Subfolder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") {
                if !newFolderName.isEmpty {
                    model.addFolder(named: newFolderName, toCollection: collectionId, parentFolderId: folder.id)
                }
                newFolderName = ""
            }
            Button("Cancel", role: .cancel) { newFolderName = "" }
        }
    }
}

/// Workspace-owned draft request row: draggable, selectable, context menu.
private struct DraftRow: View {
    @EnvironmentObject var model: AppModel
    let draft: ClientData.DraftRequest
    let collectionId: String
    let parentFolderId: String?
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 7) {
            Text(draft.method.uppercased())
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .foregroundStyle(DS.methodColor(draft.method))
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DS.space1) {
                    Image(systemName: "square.and.pencil").font(.caption2).foregroundStyle(.secondary)
                    Text(draft.name).font(.caption).lineLimit(1)
                    if model.dirtyDraftIds.contains("draft:\(draft.id)") {
                        Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                            .help("Unsaved changes")
                    }
                }
                Text(draft.url).font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let status = model.lastStatusByOperation["draft:\(draft.id)"] {
                Circle().fill(DS.statusColor(status)).frame(width: 6, height: 6)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .tag("draft:\(draft.id)")
        .accessibilityLabel("\(draft.method.uppercased()) \(draft.name)")
        .draggable(SidebarDragPayload(kind: .draft, collectionId: collectionId, itemId: draft.id))
        .dropDestination(for: SidebarDragPayload.self) { items, _ in
            for payload in items {
                model.move(payload, toCollection: collectionId, folderId: parentFolderId, beforeItemId: draft.id)
            }
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay(alignment: .top) {
            if dropTargeted {
                Capsule().fill(Color.accentColor).frame(height: 2)
            }
        }
        .contextMenu {
            Button("Duplicate") { model.duplicateDraft(draft.id, collectionId: collectionId) }
            if model.dirtyDraftIds.contains("draft:\(draft.id)") {
                Button("Save") { model.saveDraft(draft.id) }
            }
            Divider()
            Button("Delete", role: .destructive) { model.removeDraft(draft.id, collectionId: collectionId) }
        }
    }
}

/// Contract request row: draggable, selectable, context menu.
private struct RequestRow: View {
    @EnvironmentObject var model: AppModel
    let reference: ClientData.RequestReference
    let collectionId: String
    let parentFolderId: String?
    @State private var dropTargeted = false

    private var operation: ApiOperation? {
        guard reference.sourceId == model.selectedSourceId else { return nil }
        return model.projection?.operations.first {
            $0.method == reference.method.uppercased() && $0.path == reference.path
        }
    }

    var body: some View {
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
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .tag("\(reference.method.uppercased()) \(reference.path)")
        .accessibilityLabel("\(reference.method.uppercased()) \(reference.path)")
        .accessibilityHint(operation?.summary ?? reference.displayName ?? "")
        .draggable(SidebarDragPayload(kind: .request, collectionId: collectionId, itemId: reference.id))
        .dropDestination(for: SidebarDragPayload.self) { items, _ in
            for payload in items {
                model.move(payload, toCollection: collectionId, folderId: parentFolderId, beforeItemId: reference.id)
            }
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay(alignment: .top) {
            if dropTargeted {
                Capsule().fill(Color.accentColor).frame(height: 2)
            }
        }
        .contextMenu {
            Button("Duplicate") {
                if let op = operation {
                    model.beginDuplicate(op: op, collectionId: collectionId)
                }
            }
            Button("Copy URL") {
                if let op = operation {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.previewURL(for: op), forType: .string)
                    model.statusMessage = "URL copied"
                }
            }
            if let op = operation {
                Button("Restore Customizations") {
                    model.resetOperationCustomizations(op, requestKey: reference.id)
                }
            }
            Divider()
            Button("Remove from Collection", role: .destructive) {
                model.removeRequest(reference.id, fromCollection: collectionId)
            }
        }
    }
}