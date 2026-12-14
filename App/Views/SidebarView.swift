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

/// The sidebar column: its toolbar (+), the search field and its width. It reads
/// nothing from the model, so the list's frequent re-renders (any collection
/// change) don't re-evaluate the toolbar, which made its glass items flicker.
struct SidebarView<AddMenu: View>: View {
    @ViewBuilder let addMenu: () -> AddMenu
    @State private var searchText = ""

    var body: some View {
        SidebarList(searchText: searchText)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    AddMenuButton(content: addMenu)
                }
            }
            .searchable(text: $searchText, placement: .sidebar, prompt: "Filter requests")
            .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 480)
    }
}

/// Native sidebar: a flat `List` of tagged rows (native selection, keyboard nav,
/// resize). Collections/folders expand via chevron buttons; every row is its own
/// List row so selection never tints a subtree. All dialogs live here, outside
/// the recycled rows.
private struct SidebarList: View {
    @Environment(AppModel.self) private var model
    let searchText: String
    @State private var renameText = ""
    @State private var newFolderName = ""

    private var selection: Binding<String?> {
        Binding {
            if let draft = model.selectedDraftId { return RequestKey.draft(draft) }
            if let ref = model.selectedRequestId { return ref }
            return model.selectedCollectionId.map(SidebarTag.collection)
        } set: { newValue in
            guard let newValue else { return }
            if let collectionId = SidebarTag.collectionId(newValue) {
                model.selectCollection(collectionId)
            } else if let draftId = RequestKey.draftId(newValue) {
                if let owner = model.clientData.collections.collection(containing: draftId) {
                    model.openDraft(draftId, collectionId: owner.id)
                }
            } else if let (collection, ref) = model.clientData.collections.reference(withId: newValue) {
                model.openRequest(ref, collectionId: collection.id)
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        List(selection: selection) {
            Section {
                ForEach(model.clientData.collections) { collection in
                    CollectionRows(collection: collection, searchText: searchText)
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
                Text("Collections")
                    // SwiftUI's List is an AppKit outline view on macOS: turn off its
                    // highlight so the selected row shows the glass bubble instead.
                    .background(NativeHighlightRemover())
                    .contextMenu {
                        Button("Expand All") { model.setAllExpanded(true) }
                        Button("Collapse All") { model.setAllExpanded(false) }
                    }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: model.uiRename) { _, target in
            switch target {
            case .collection(let id):
                renameText = model.clientData.collections.first(where: { $0.id == id })?.name ?? ""
            case .folder(let collectionId, let folderId):
                renameText = model.folderName(collectionId: collectionId, folderId: folderId) ?? ""
            case nil:
                break
            }
        }
        // Dialogs live outside the List rows so they never re-fire on row recycling.
        .alert("Rename", isPresented: Binding(get: { model.uiRename != nil },
                                             set: { if !$0 { model.uiRename = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { model.uiRename = nil }
        }
        .alert("New Folder", isPresented: Binding(get: { model.uiNewFolder != nil },
                                                 set: { if !$0 { model.uiNewFolder = nil } })) {
            TextField("Name", text: $newFolderName)
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                if let target = model.uiNewFolder, !name.isEmpty {
                    model.addFolder(named: name, toCollection: target.collectionId, parentFolderId: target.folderId)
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
        .sheet(item: $model.uiVariables) { target in
            CollectionVariablesSheet(collectionId: target.id)
        }
    }

    private func commitRename() {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let target = model.uiRename, !name.isEmpty {
            switch target {
            case .collection(let id): model.renameCollection(id, to: name)
            case .folder(let collectionId, let folderId):
                model.renameFolder(collectionId: collectionId, folderId: folderId, to: name)
            }
        }
        model.uiRename = nil
    }
}

/// The sidebar's + button. Clicking it while the popover is open closes it: the
/// popover's own outside-click dismissal runs first (mouse down), so a click right
/// after that dismissal must not reopen it.
private struct AddMenuButton<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let content: () -> Content
    @State private var dismissedAt = Date.distantPast

    var body: some View {
        @Bindable var model = model
        Button {
            if model.isAddMenuPresented {
                model.isAddMenuPresented = false
            } else if Date.now.timeIntervalSince(dismissedAt) > 0.3 {
                AddMenu.present(model)
            }
        } label: {
            Image(systemName: "plus")
        }
        .labelStyle(.iconOnly)
        .help("Add or import (⌘N)")
        .accessibilityLabel("Add or import")
        .popover(isPresented: $model.isAddMenuPresented, arrowEdge: .top, content: content)
        .onChange(of: model.isAddMenuPresented) { _, presented in
            if !presented { dismissedAt = .now }
        }
    }
}

private extension View {
    /// Double-click toggles a collection/folder row, like Finder's outline view.
    /// Simultaneous, so the single click still reaches List selection.
    func toggleExpansionOnDoubleClick(_ toggle: @escaping () -> Void) -> some View {
        simultaneousGesture(TapGesture(count: 2).onEnded(toggle))
    }
}

/// List selection tags for collection header rows.
private enum SidebarTag {
    private static let prefix = "collection:"
    static func collection(_ id: String) -> String { prefix + id }
    static func collectionId(_ tag: String) -> String? {
        tag.hasPrefix(prefix) ? String(tag.dropFirst(prefix.count)) : nil
    }
}

/// Chevron that toggles a sidebar node's expansion.
private struct DisclosureChevron: View {
    let isExpanded: Bool
    let size: CGFloat
    let label: String
    let toggle: () -> Void

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { toggle() }
        } label: {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse \(label)" : "Expand \(label)")
    }
}

/// Accepts sidebar drops and draws the insertion indicator while targeted.
private struct SidebarDropTarget: ViewModifier {
    @Environment(\.accent) private var accent
    @Environment(AppModel.self) private var model
    let collectionId: String
    let folderId: String?
    let beforeItemId: String?
    let indicatorEdge: VerticalAlignment
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: SidebarDragPayload.self) { payloads, _ in
                for payload in payloads {
                    model.move(payload, toCollection: collectionId, folderId: folderId, beforeItemId: beforeItemId)
                }
                return true
            } isTargeted: { isTargeted = $0 }
            .overlay(alignment: Alignment(horizontal: .center, vertical: indicatorEdge)) {
                if isTargeted { Capsule().fill(accent).frame(height: 2) }
            }
    }
}

private extension View {
    /// Drop *into* a container (indicator below) or *before* a row (indicator above).
    func sidebarDropTarget(collectionId: String, folderId: String?, beforeItemId: String? = nil) -> some View {
        modifier(SidebarDropTarget(collectionId: collectionId, folderId: folderId, beforeItemId: beforeItemId,
                                   indicatorEdge: beforeItemId == nil ? .bottom : .top))
    }
}

/// A collection header row plus its expanded child rows — each a separate List row.
private struct CollectionRows: View {
    @Environment(AppModel.self) private var model
    let collection: ClientData.Collection
    let searchText: String

    private var isSearching: Bool { !searchText.isEmpty }
    private var isExpanded: Bool { model.isExpanded(collection.id) || isSearching }
    private var source: SourceStore.SourceRecord? { model.source(withId: collection.sourceId) }

    var body: some View {
        Group {
            HStack(spacing: DS.space2) {
                DisclosureChevron(isExpanded: isExpanded, size: 12, label: collection.name) {
                    model.setExpanded(collection.id, !model.isExpanded(collection.id))
                }
                CollectionIconTile()
                Text(collection.name).fontWeight(.medium).lineLimit(1)
                if source?.remoteURL != nil {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.caption2).foregroundStyle(.secondary)
                        .help("Remote source — syncable")
                }
                if let minutes = collection.pollIntervalMinutes {
                    Image(systemName: "clock.arrow.2.circlepath")
                        .font(.caption2).foregroundStyle(.secondary)
                        .help("Polling every \(minutes) min")
                }
                Spacer()
            }
            .padding(.vertical, DS.space1)
            .contentShape(Rectangle())
            .toggleExpansionOnDoubleClick { model.setExpanded(collection.id, !model.isExpanded(collection.id)) }
            .tag(SidebarTag.collection(collection.id))
            .listRowBackground(SelectionBubble(selected: model.selectedDraftId == nil && model.selectedRequestId == nil
                                               && model.selectedCollectionId == collection.id))
            .accessibilityLabel("Collection \(collection.name)")
            .sidebarDropTarget(collectionId: collection.id, folderId: nil)
            .contextMenu { contextMenu }

            if isExpanded {
                ItemRows(items: isSearching ? collection.items.filtered(by: searchText) : collection.items,
                         collectionId: collection.id, parentFolderId: nil, depth: 1, searchText: searchText)
            }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button("Show Overview") { model.selectCollection(collection.id) }
        Button("Expand All") { model.setSubtreeExpanded(collection.id, items: collection.items, true) }
        Button("Collapse All") { model.setSubtreeExpanded(collection.id, items: collection.items, false) }
        Divider()
        Button("New Request") { model.beginNewRequest(collectionId: collection.id) }
        Button("New Folder…") { model.uiNewFolder = .init(collectionId: collection.id, folderId: nil) }
        Button("Rename…") { model.uiRename = .collection(collection.id) }
        if source?.remoteURL != nil {
            Divider()
            Button("Sync Now") { Task { await model.syncCollection(collection.id, interactive: true) } }
            PollingMenu(collectionId: collection.id)
        }
        Divider()
        Button("Edit Variables…") { model.uiVariables = .init(id: collection.id) }
        Divider()
        Button("Delete Collection…", role: .destructive) { model.uiDeleteCollectionId = collection.id }
    }
}

private struct PollingMenu: View {
    @Environment(AppModel.self) private var model
    let collectionId: String

    var body: some View {
        Menu("Polling") {
            Button("Off") { model.setPollInterval(collectionId, minutes: nil) }
            Divider()
            Button("Every 5 minutes") { model.setPollInterval(collectionId, minutes: 5) }
            Button("Every 15 minutes") { model.setPollInterval(collectionId, minutes: 15) }
            Button("Every hour") { model.setPollInterval(collectionId, minutes: 60) }
        }
    }
}

/// The rows for one level of items (folder subtrees, requests, drafts).
private struct ItemRows: View {
    let items: [CollectionItem]
    let collectionId: String
    let parentFolderId: String?
    let depth: Int
    let searchText: String

    var body: some View {
        ForEach(items, id: \.id) { item in
            switch item {
            case .folder(let folder):
                FolderRows(folder: folder, collectionId: collectionId, depth: depth, searchText: searchText)
            case .request(let ref):
                RequestRow(reference: ref, collectionId: collectionId, parentFolderId: parentFolderId)
                    .padding(.leading, CGFloat(depth) * DS.space3)
            case .draft(let draft):
                DraftRow(draft: draft, collectionId: collectionId, parentFolderId: parentFolderId)
                    .padding(.leading, CGFloat(depth) * DS.space3)
            }
        }
    }
}

private struct FolderRows: View {
    @Environment(AppModel.self) private var model
    let folder: ClientData.Collection
    let collectionId: String
    let depth: Int
    let searchText: String

    private var isExpanded: Bool { model.isExpanded(folder.id) || !searchText.isEmpty }

    var body: some View {
        Group {
            HStack(spacing: DS.space2) {
                DisclosureChevron(isExpanded: isExpanded, size: 10, label: folder.name) {
                    model.setExpanded(folder.id, !model.isExpanded(folder.id))
                }
                Image(systemName: "folder").foregroundStyle(.secondary).font(.caption)
                Text(folder.name).font(.callout).lineLimit(1)
                Spacer()
                CountBubble(count: folder.items.count)
            }
            .padding(.vertical, 1)
            .padding(.leading, CGFloat(depth) * DS.space3)
            .contentShape(Rectangle())
            .toggleExpansionOnDoubleClick { model.setExpanded(folder.id, !model.isExpanded(folder.id)) }
            .accessibilityLabel("Folder \(folder.name)")
            .draggable(SidebarDragPayload(kind: .folder, collectionId: collectionId, itemId: folder.id))
            .sidebarDropTarget(collectionId: collectionId, folderId: folder.id)
            .contextMenu {
                Button("Expand All") { model.setSubtreeExpanded(folder.id, items: folder.items, true) }
                Button("Collapse All") { model.setSubtreeExpanded(folder.id, items: folder.items, false) }
                Divider()
                Button("New Request Here") { model.beginNewRequest(collectionId: collectionId, folderId: folder.id) }
                Button("New Subfolder…") { model.uiNewFolder = .init(collectionId: collectionId, folderId: folder.id) }
                Button("Rename…") { model.uiRename = .folder(collectionId: collectionId, folderId: folder.id) }
                Divider()
                Button("Delete Folder…", role: .destructive) {
                    model.uiDeleteFolder = .init(collectionId: collectionId, folderId: folder.id, name: folder.name)
                }
            }

            if isExpanded {
                ItemRows(items: folder.items, collectionId: collectionId, parentFolderId: folder.id,
                         depth: depth + 1, searchText: searchText)
            }
        }
    }
}

/// The collection's icon on a small accent-tinted tile (white on a selected row).
private struct CollectionIconTile: View {
    @Environment(\.accent) private var accent
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(selected ? Color.white : accent)
            .frame(width: 20, height: 20)
            .background(selected ? Color.white.opacity(0.22) : accent.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: DS.cornerSmall))
    }
}

/// The selected row's background: a Liquid Glass bubble tinted with the accent
/// (a soft accent fill before macOS 26). Unselected rows draw nothing.
private struct SelectionBubble: View {
    @Environment(\.accent) private var accent
    let selected: Bool

    var body: some View {
        if selected {
            let shape = RoundedRectangle(cornerRadius: DS.cornerMedium)
            Group {
                if #available(macOS 26.0, *) {
                    shape.fill(Color.clear)
                        .glassEffect(.regular.tint(accent.opacity(0.4)), in: shape)
                } else {
                    shape.fill(accent.opacity(0.25))
                }
            }
            .padding(.horizontal, DS.space2)
            .padding(.vertical, 1)
        }
    }
}

/// Switches off the AppKit selection highlight of the outline view behind SwiftUI's
/// sidebar `List`, so `SelectionBubble` is the only selection drawn. Selection,
/// keyboard navigation, type-select and accessibility are untouched: only the
/// drawing changes. If no outline view is found (a future SwiftUI), the native
/// highlight simply stays.
private struct NativeHighlightRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.apply() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            DispatchQueue.main.async { [weak self] in
                var view = self?.superview
                while let current = view, !(current is NSTableView) { view = current.superview }
                if let table = view as? NSTableView, table.selectionHighlightStyle != .none {
                    table.selectionHighlightStyle = .none
                }
            }
        }
    }
}

/// Workspace-owned draft request row.
private struct DraftRow: View {
    @Environment(AppModel.self) private var model
    let draft: ClientData.DraftRequest
    let collectionId: String
    let parentFolderId: String?

    private var key: String { RequestKey.draft(draft.id) }
    /// Show the working copy so the row tracks unsaved renames and URL edits.
    private var shown: ClientData.DraftRequest { model.draftEdits[draft.id] ?? draft }

    var body: some View {
        HStack(spacing: DS.space2) {
            MethodBubble(method: shown.method)
                .frame(width: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DS.space1) {
                    Image(systemName: "square.and.pencil").font(.caption2).foregroundStyle(.secondary)
                    Text(shown.name).font(.caption).lineLimit(1)
                    if model.isDirty(key) { UnsavedDot(size: 5) }
                }
                Text(shown.url).font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let status = model.lastStatusByOperation[key] {
                StatusDot(status: status)
            }
        }
        .padding(.vertical, DS.space0)
        .contentShape(Rectangle())
        .tag(key)
        .listRowBackground(SelectionBubble(selected: model.selectedDraftId == draft.id))
        .accessibilityLabel("\(shown.method.uppercased()) \(shown.name)")
        .draggable(SidebarDragPayload(kind: .draft, collectionId: collectionId, itemId: draft.id))
        .sidebarDropTarget(collectionId: collectionId, folderId: parentFolderId, beforeItemId: draft.id)
        .contextMenu {
            Button("Duplicate") { model.duplicateDraft(draft.id, collectionId: collectionId) }
            if model.isDirty(key) {
                Button("Save") { model.saveDraft(draft.id) }
            }
            Divider()
            Button("Delete", role: .destructive) { model.removeDraft(draft.id, collectionId: collectionId) }
        }
    }
}

/// Contract request row: native selection, drag & drop, context menu, status dot.
private struct RequestRow: View {
    @Environment(AppModel.self) private var model
    let reference: ClientData.RequestReference
    let collectionId: String
    let parentFolderId: String?

    private var isInOpenSource: Bool { reference.sourceId == model.selectedSourceId }

    private var operation: ApiOperation? {
        isInOpenSource ? model.operation(method: reference.method, path: reference.path) : nil
    }

    var body: some View {
        let operation = operation
        HStack(spacing: DS.space2) {
            MethodBubble(method: reference.method)
                .frame(width: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(reference.path)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                if let summary = operation?.summary ?? reference.displayName {
                    Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if model.isDirty(reference.id) { UnsavedDot(size: 5) }
            if isInOpenSource,
               let status = model.lastStatusByOperation["\(reference.method.uppercased()) \(reference.path)"] {
                StatusDot(status: status)
            }
        }
        .padding(.vertical, DS.space0)
        .contentShape(Rectangle())
        .tag(reference.id)
        .listRowBackground(SelectionBubble(selected: model.selectedDraftId == nil && model.selectedRequestId == reference.id))
        .accessibilityLabel("\(reference.method.uppercased()) \(reference.path)")
        .accessibilityHint(operation?.summary ?? reference.displayName ?? "")
        .draggable(SidebarDragPayload(kind: .request, collectionId: collectionId, itemId: reference.id))
        .sidebarDropTarget(collectionId: collectionId, folderId: parentFolderId, beforeItemId: reference.id)
        .contextMenu {
            if let operation {
                Button("Duplicate") { model.beginDuplicate(op: operation, collectionId: collectionId) }
                Button("Copy URL") {
                    Pasteboard.copy(model.previewURL(for: operation))
                    model.statusMessage = "URL copied"
                }
                Button("Restore Customizations") {
                    model.resetOperationCustomizations(operation, requestKey: reference.id)
                }
            }
            Divider()
            Button("Remove from Collection", role: .destructive) {
                model.removeRequest(reference.id, fromCollection: collectionId)
            }
        }
    }
}

private struct StatusDot: View {
    let status: Int

    var body: some View {
        Circle()
            .fill(DS.statusColor(status))
            .frame(width: 6, height: 6)
            .help("Last response: \(status == 0 ? "error" : "\(status)")")
    }
}
