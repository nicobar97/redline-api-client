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

/// Native sidebar: a flat `List` of tagged rows (native selection, keyboard nav,
/// resize). Collections/folders expand via chevron buttons; every row is its own
/// List row so selection never tints a subtree. All dialogs live here, outside
/// the recycled rows.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @Binding var showNewCollection: Bool
    @Binding var newCollectionName: String
    @State private var searchText = ""
    @State private var expanded: [String: Bool] = [:]
    @State private var renameText = ""
    @State private var newFolderName = ""

    private var selection: Binding<String?> {
        Binding {
            if let draft = model.selectedDraftId { return "draft:\(draft)" }
            if let ref = model.selectedRequestId { return ref }
            return model.selectedCollectionId.map { "collection:\($0)" }
        } set: { newValue in
            guard let newValue else { return }
            if newValue.hasPrefix("collection:") {
                model.selectCollection(String(newValue.dropFirst(11)))
            } else if newValue.hasPrefix("draft:") {
                let id = String(newValue.dropFirst(6))
                if let owner = model.clientData.collections.first(where: { Self.containsDraft(id, in: $0.items) }) {
                    model.openDraft(id, collectionId: owner.id)
                }
            } else {
                for collection in model.clientData.collections {
                    if let ref = AppModel.findReferenceById(newValue, in: collection.items) {
                        model.openRequest(ref, collectionId: collection.id)
                        break
                    }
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

    private func folderName(collectionId: String, folderId: String) -> String? {
        guard let collection = model.clientData.collections.first(where: { $0.id == collectionId }) else { return nil }
        return Self.findFolder(folderId, in: collection.items)?.name
    }

    static func findFolder(_ id: String, in items: [ClientData.Collection.Item]) -> ClientData.Collection? {
        for item in items {
            if case .folder(let c) = item {
                if c.id == id { return c }
                if let found = findFolder(id, in: c.items) { return found }
            }
        }
        return nil
    }

    private func expansion(_ id: String) -> Binding<Bool> {
        Binding { expanded[id] ?? true } set: { expanded[id] = $0 }
    }

    static func setSubtree(_ map: inout [String: Bool], _ id: String,
                           items: [ClientData.Collection.Item], _ value: Bool) {
        map[id] = value
        for item in items {
            if case .folder(let f) = item { setSubtree(&map, f.id, items: f.items, value) }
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
                    CollectionRows(collection: collection, searchText: searchText,
                                   expanded: expansion(collection.id), expandedMap: $expanded)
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
                        Button("New Request") { model.beginNewRequest(collectionId: model.selectedCollectionId) }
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
        .onReceive(NotificationCenter.default.publisher(for: .expandAll)) { _ in setAll(true) }
        .onReceive(NotificationCenter.default.publisher(for: .collapseAll)) { _ in setAll(false) }
        .onChange(of: model.uiRename) { _, target in
            switch target {
            case .collection(let id):
                renameText = model.clientData.collections.first(where: { $0.id == id })?.name ?? ""
            case .folder(let collectionId, let folderId):
                renameText = folderName(collectionId: collectionId, folderId: folderId) ?? ""
            case nil:
                break
            }
        }
        // Dialogs live outside the List rows so they never re-fire on row recycling.
        .alert("Rename", isPresented: Binding(get: { model.uiRename != nil },
                                             set: { if !$0 { model.uiRename = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let target = model.uiRename {
                    switch target {
                    case .collection(let id): model.renameCollection(id, to: renameText)
                    case .folder(let collectionId, let folderId):
                        model.renameFolder(collectionId: collectionId, folderId: folderId, to: renameText)
                    }
                }
                model.uiRename = nil
            }
            Button("Cancel", role: .cancel) { model.uiRename = nil }
        }
        .alert("New Folder", isPresented: Binding(get: { model.uiNewFolder != nil },
                                                 set: { if !$0 { model.uiNewFolder = nil } })) {
            TextField("Name", text: $newFolderName)
            Button("Create") {
                if let target = model.uiNewFolder, !newFolderName.isEmpty {
                    model.addFolder(named: newFolderName, toCollection: target.collectionId, parentFolderId: target.folderId)
                }
                newFolderName = ""
                model.uiNewFolder = nil
            }
            Button("Cancel", role: .cancel) { newFolderName = ""; model.uiNewFolder = nil }
        }
        .confirmationDialog(
            "Delete “\(model.clientData.collections.first(where: { $0.id == model.uiDeleteCollectionId })?.name ?? "")”?",
            isPresented: Binding(get: { model.uiDeleteCollectionId != nil },
                                 set: { if !$0 { model.uiDeleteCollectionId = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Collection and Source", role: .destructive) {
                if let id = model.uiDeleteCollectionId { model.deleteCollection(id) }
                model.uiDeleteCollectionId = nil
            }
            Button("Cancel", role: .cancel) { model.uiDeleteCollectionId = nil }
        } message: {
            Text("This also deletes the collection's OpenAPI source: snapshots, Overlay customizations and remote configuration. Cannot be undone.")
        }
        .confirmationDialog(
            "Delete folder “\(model.uiDeleteFolder?.name ?? "")”?",
            isPresented: Binding(get: { model.uiDeleteFolder != nil },
                                 set: { if !$0 { model.uiDeleteFolder = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let ref = model.uiDeleteFolder {
                    model.deleteFolder(collectionId: ref.collectionId, folderId: ref.folderId)
                }
                model.uiDeleteFolder = nil
            }
            Button("Cancel", role: .cancel) { model.uiDeleteFolder = nil }
        } message: {
            Text("Requests inside are references only — the OpenAPI contract is not affected.")
        }
        .sheet(isPresented: Binding(get: { model.uiVariablesCollectionId != nil },
                                    set: { if !$0 { model.uiVariablesCollectionId = nil } })) {
            if let id = model.uiVariablesCollectionId {
                CollectionVariablesSheet(collectionId: id, isPresented: Binding(
                    get: { model.uiVariablesCollectionId != nil },
                    set: { if !$0 { model.uiVariablesCollectionId = nil } }))
            }
        }
    }
}

/// A collection header row plus its expanded child rows — each a separate List row.
private struct CollectionRows: View {
    @EnvironmentObject var model: AppModel
    let collection: ClientData.Collection
    let searchText: String
    @Binding var expanded: Bool
    @Binding var expandedMap: [String: Bool]
    @State private var dropTargeted = false

    private var isSearching: Bool { !searchText.isEmpty }
    private var source: SourceStore.SourceRecord? {
        collection.sourceId.flatMap { id in model.sources.first { $0.id == id } }
    }

    private var visibleItems: [ClientData.Collection.Item] {
        guard isSearching else { return collection.items }
        return SidebarView.filterItems(collection.items, query: searchText.lowercased())
    }

    var body: some View {
        Group {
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
                Image(systemName: "shippingbox")
                    .foregroundStyle(.secondary)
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
            .contentShape(Rectangle())
            .tag("collection:\(collection.id)")
            .accessibilityLabel("Collection \(collection.name)")
            .dropDestination(for: SidebarDragPayload.self) { items, _ in
                for payload in items {
                    model.move(payload, toCollection: collection.id, folderId: nil, beforeItemId: nil)
                }
                return true
            } isTargeted: { dropTargeted = $0 }
            .overlay(alignment: .bottom) {
                if dropTargeted { Capsule().fill(Color.accentColor).frame(height: 2) }
            }
            .contextMenu {
                Button("Show Overview") { model.selectCollection(collection.id) }
                Button("Expand All") { SidebarView.setSubtree(&expandedMap, collection.id, items: collection.items, true) }
                Button("Collapse All") { SidebarView.setSubtree(&expandedMap, collection.id, items: collection.items, false) }
                Divider()
                Button("New Request") { model.beginNewRequest(collectionId: collection.id) }
                Button("New Folder…") { model.uiNewFolder = .init(collectionId: collection.id, folderId: nil) }
                Button("Rename…") {
                    model.uiRename = .collection(collection.id)
                }
                if source?.remoteURL != nil {
                    Divider()
                    Button("Sync Now") { Task { await model.syncCollection(collection.id, interactive: true) } }
                    Menu("Polling") {
                        Button("Off") { model.setPollInterval(collection.id, minutes: nil) }
                        Divider()
                        Button("Every 5 minutes") { model.setPollInterval(collection.id, minutes: 5) }
                        Button("Every 15 minutes") { model.setPollInterval(collection.id, minutes: 15) }
                        Button("Every hour") { model.setPollInterval(collection.id, minutes: 60) }
                    }
                }
                Divider()
                Button("Edit Variables…") { model.uiVariablesCollectionId = collection.id }
                Divider()
                Button("Delete Collection…", role: .destructive) { model.uiDeleteCollectionId = collection.id }
            }

            if expanded || isSearching {
                ForEach(visibleItems, id: \.id) { item in
                    ItemRow(item: item, collectionId: collection.id, parentFolderId: nil,
                            depth: 1, searchText: searchText, expandedMap: $expandedMap)
                }
            }
        }
    }
}

/// One item (folder subtree, request, or draft) as flat List rows.
private struct ItemRow: View {
    @EnvironmentObject var model: AppModel
    let item: ClientData.Collection.Item
    let collectionId: String
    let parentFolderId: String?
    let depth: Int
    let searchText: String
    @Binding var expandedMap: [String: Bool]

    private var isSearching: Bool { !searchText.isEmpty }

    var body: some View {
        switch item {
        case .folder(let folder):
            FolderRows(folder: folder, collectionId: collectionId, depth: depth,
                       searchText: searchText, expandedMap: $expandedMap)
        case .request(let ref):
            RequestRow(reference: ref, collectionId: collectionId, parentFolderId: parentFolderId)
                .padding(.leading, CGFloat(depth) * DS.space3)
        case .draft(let draft):
            DraftRow(draft: draft, collectionId: collectionId, parentFolderId: parentFolderId)
                .padding(.leading, CGFloat(depth) * DS.space3)
        }
    }
}

private struct FolderRows: View {
    @EnvironmentObject var model: AppModel
    let folder: ClientData.Collection
    let collectionId: String
    let depth: Int
    let searchText: String
    @Binding var expandedMap: [String: Bool]
    @State private var dropTargeted = false

    private var isSearching: Bool { !searchText.isEmpty }
    private var expanded: Bool { expandedMap[folder.id] ?? true }
    private var visibleItems: [ClientData.Collection.Item] {
        guard isSearching else { return folder.items }
        return SidebarView.filterItems(folder.items, query: searchText.lowercased())
    }

    var body: some View {
        Group {
            HStack(spacing: DS.space2) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expandedMap[folder.id] = !expanded }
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
            .padding(.vertical, 1)
            .padding(.leading, CGFloat(depth) * DS.space3)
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
                if dropTargeted { Capsule().fill(Color.accentColor).frame(height: 2) }
            }
            .contextMenu {
                Button("Expand All") { SidebarView.setSubtree(&expandedMap, folder.id, items: folder.items, true) }
                Button("Collapse All") { SidebarView.setSubtree(&expandedMap, folder.id, items: folder.items, false) }
                Divider()
                Button("New Request Here") { model.beginNewRequest(collectionId: collectionId, folderId: folder.id) }
                Button("New Subfolder…") { model.uiNewFolder = .init(collectionId: collectionId, folderId: folder.id) }
                Button("Rename…") { model.uiRename = .folder(collectionId: collectionId, folderId: folder.id) }
                Divider()
                Button("Delete Folder…", role: .destructive) {
                    model.uiDeleteFolder = .init(collectionId: collectionId, folderId: folder.id, name: folder.name)
                }
            }

            if expanded || isSearching {
                ForEach(visibleItems, id: \.id) { child in
                    ItemRow(item: child, collectionId: collectionId, parentFolderId: folder.id,
                            depth: depth + 1, searchText: searchText, expandedMap: $expandedMap)
                }
            }
        }
    }
}

extension SidebarView {
    static func filterItems(_ items: [ClientData.Collection.Item], query: String) -> [ClientData.Collection.Item] {
        func matches(_ ref: ClientData.RequestReference) -> Bool {
            ref.path.lowercased().contains(query) || ref.method.lowercased().contains(query)
            || (ref.displayName?.lowercased().contains(query) ?? false)
            || (ref.operationId?.lowercased().contains(query) ?? false)
        }
        return items.compactMap { item in
            switch item {
            case .request(let r): return matches(r) ? item : nil
            case .draft(let d):
                return (d.name.lowercased().contains(query) || d.url.lowercased().contains(query)
                        || d.method.lowercased().contains(query)) ? item : nil
            case .folder(let c):
                let children = filterItems(c.items, query: query)
                return children.isEmpty ? nil : .folder(ClientData.Collection(id: c.id, name: c.name, items: children))
            }
        }
    }
}

/// Workspace-owned draft request row (legacy drafts).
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
                        Circle().fill(Color.accentColor).frame(width: 5, height: 5).help("Unsaved changes")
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
            if dropTargeted { Capsule().fill(Color.accentColor).frame(height: 2) }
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

/// Contract request row: native selection, drag & drop, context menu, status dot.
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
            if model.isDirty(reference.id) {
                Circle().fill(Color.accentColor).frame(width: 5, height: 5).help("Unsaved changes")
            }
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
        .tag(reference.id)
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
            if dropTargeted { Capsule().fill(Color.accentColor).frame(height: 2) }
        }
        .contextMenu {
            Button("Duplicate") {
                if let op = operation { model.beginDuplicate(op: op, collectionId: collectionId) }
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