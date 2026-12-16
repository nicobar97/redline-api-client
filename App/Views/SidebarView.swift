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
    /// The List's AppKit table, for exact scrolling (see `reveal`).
    @State private var table = SidebarTable()

    private var selection: Binding<String?> {
        Binding {
            if let draft = model.selectedDraftId { return RequestKey.draft(draft) }
            if let ref = model.selectedRequestId { return ref }
            if let folder = model.selectedFolderId { return SidebarTag.folder(folder) }
            return model.selectedCollectionId.map(SidebarTag.collection)
        } set: { newValue in
            guard let newValue else { return }
            if let collectionId = SidebarTag.collectionId(newValue) {
                model.selectCollection(collectionId)
            } else if let folderId = SidebarTag.folderId(newValue) {
                if let owner = model.clientData.collections.collection(containing: folderId) {
                    model.selectFolder(folderId, collectionId: owner.id)
                }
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
        ScrollViewReader { proxy in
            List(selection: selection) {
                Section {
                    SidebarRows(searchText: searchText)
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
                        .background(NativeHighlightRemover { table.view = $0 })
                        .contextMenu {
                            Button("Expand All") { model.setAllExpanded(true) }
                            Button("Collapse All") { model.setAllExpanded(false) }
                            Button("Collapse Other Collections") { model.collapseOtherCollections() }
                            Button("Collapse All Except Active") { model.collapseAllExceptActive() }
                            Button("Reveal Active Request") { model.revealActiveInSidebar() }
                        }
                }
            }
            .listStyle(.sidebar)
            // Selecting from elsewhere (the tab bar, a breadcrumb, a shortcut) scrolls
            // the sidebar just enough to show the selection, with a little margin.
            // A row that's already visible doesn't move.
            .onChange(of: selection.wrappedValue) { _, tag in
                guard let tag else { return }
                // Focus from elsewhere (tab bar, breadcrumb, shortcut) opens the folders
                // above the row first; a row clicked in the sidebar is already shown.
                // Revealing on every focus change (open the folders, scroll) is opt-in:
                // Settings ▸ Appearance ▸ Sidebar. Off, the list never moves by itself.
                guard model.sidebarAutoScroll else { return }
                if searchText.isEmpty { model.revealInSidebar(tag) }
                guard let target = model.clientData.collections.sidebarScrollTarget(
                        for: tag, searchText: searchText, rows: model.sidebarRows(searchText: searchText),
                        isExpanded: model.isExpanded) else { return }
                // After this update, so the table has every row the List now shows.
                DispatchQueue.main.async { reveal(target, proxy: proxy, animated: true) }
            }
            .onChange(of: model.sidebarRevealTick) { _, _ in
                guard let tag = model.selectedSidebarTag,
                      let target = model.clientData.collections.sidebarScrollTarget(
                        for: tag, searchText: searchText, rows: model.sidebarRows(searchText: searchText),
                        isExpanded: model.isExpanded) else { return }
                DispatchQueue.main.async { reveal(target, proxy: proxy, animated: true) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { SidebarUtilityBar() }
        }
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

    /// Scrolls the AppKit table itself: SwiftUI's `scrollTo` places rows that
    /// were never drawn by estimated heights, so a long jump (top to the very
    /// bottom) stopped short of the row. The table's own row rects are exact;
    /// once the animation ends the position is checked again, in case rows that
    /// came into view changed height.
    private func reveal(_ target: String, proxy: ScrollViewProxy, animated: Bool) {
        let rows = model.sidebarRows(searchText: searchText)
        guard let index = rows.firstIndex(where: { $0.id == target }) else { return }
        // The table has the section header (and nothing else) before the rows.
        guard let tableView = table.view, let scrollView = tableView.enclosingScrollView,
              case let extra = tableView.numberOfRows - rows.count, (0...2).contains(extra) else {
            withMotion { proxy.scrollTo(target, anchor: nil) }
            return
        }
        let clip = scrollView.contentView
        guard let y = SidebarScrollGeometry.originY(
            row: tableView.rect(ofRow: index + extra), bounds: clip.bounds,
            topInset: scrollView.contentInsets.top, bottomInset: scrollView.contentInsets.bottom,
            documentHeight: scrollView.documentView?.frame.height ?? tableView.frame.height) else { return }
        let origin = NSPoint(x: clip.bounds.minX, y: y)
        let speed = MotionSpeed.current
        guard animated, speed != .off, !MotionSpeed.systemReducesMotion else {
            clip.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(clip)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = speed.duration * 1.5
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(origin)
        } completionHandler: {
            scrollView.reflectScrolledClipView(clip)
            reveal(target, proxy: proxy, animated: false)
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
    private static let folderPrefix = "folder:"
    static func collection(_ id: String) -> String { prefix + id }
    static func collectionId(_ tag: String) -> String? {
        tag.hasPrefix(prefix) ? String(tag.dropFirst(prefix.count)) : nil
    }
    static func folder(_ id: String) -> String { folderPrefix + id }
    static func folderId(_ tag: String) -> String? {
        tag.hasPrefix(folderPrefix) ? String(tag.dropFirst(folderPrefix.count)) : nil
    }
}

/// Liquid Glass bubble with a chevron that toggles a sidebar node's expansion.
/// The chevron turns on its own animation, so it answers the click at once even
/// when the rows below open without one (see `toggleExpansion`). White on a
/// selected row.
private struct DisclosureChevron: View {
    let isExpanded: Bool
    let size: CGFloat
    let label: String
    let toggle: () -> Void
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "chevron.right")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(prominence == .increased ? Color.white : Color.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .animation(MotionSpeed.current.animation(reduceMotion: MotionSpeed.systemReducesMotion),
                           value: isExpanded)
                .frame(width: size, height: size)
                .glassEffect(.regular.interactive(), in: .circle)
                // A little more to hit than the bubble itself.
                .padding(2)
                .contentShape(Circle())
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

/// Every sidebar row, from the flattened tree (`sidebarRows`), in one `ForEach`.
///
/// This view is the only one that reads the model's selection, dirty keys, last
/// statuses and projection; the rows get plain values. A click, a Send or a save
/// then re-renders this list's descriptions and only the rows whose values
/// changed (the old and new selection), instead of every row reading the model
/// and re-running its drag, drop and menu modifiers.
private struct SidebarRows: View {
    @Environment(AppModel.self) private var model
    /// Read once here for every row's selection bubble: each bubble used to hold
    /// its own `@AppStorage` (a UserDefaults observer) and environment read, set up
    /// again for every row the List realized while scrolling.
    @AppStorage(PreferenceKey.motion) private var motion = MotionSpeed.standard.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let searchText: String

    var body: some View {
        let rows = model.sidebarRows(searchText: searchText)
        let selected = selectedTag
        let bubble = (MotionSpeed(rawValue: motion) ?? .standard).animation(reduceMotion: reduceMotion)
        ForEach(rows) { row in
            switch row.kind {
            case .collection(let collection):
                CollectionHeaderRow(collection: collection, isExpanded: row.isExpanded,
                                    descendants: row.descendants, requests: row.requests,
                                    hasRemote: model.source(withId: collection.sourceId)?.remoteURL != nil)
                    .equatable()
                    .sidebarRow(tag: SidebarTag.collection(collection.id),
                                selected: selected == SidebarTag.collection(collection.id), animation: bubble)
            case .folder(let id, let name, let count):
                FolderRow(folderId: id, name: name, count: count, collectionId: row.collectionId,
                          depth: row.depth, isExpanded: row.isExpanded, descendants: row.descendants)
                    .equatable()
                    .sidebarRow(tag: SidebarTag.folder(id), selected: selected == SidebarTag.folder(id), animation: bubble)
            case .request(let ref):
                let inOpenSource = ref.sourceId == model.selectedSourceId
                let operation = inOpenSource ? model.operation(method: ref.method, path: ref.path) : nil
                RequestRow(reference: ref, collectionId: row.collectionId, parentFolderId: row.parentFolderId,
                           depth: row.depth,
                           summary: operation?.summary ?? ref.displayName,
                           hasOperation: operation != nil,
                           isDirty: model.isDirty(ref.id),
                           status: inOpenSource
                               ? model.lastStatusByOperation["\(ref.method.uppercased()) \(ref.path)"] : nil)
                    .equatable()
                    .sidebarRow(tag: ref.id, selected: selected == ref.id, animation: bubble)
            case .draft(let draft):
                let key = RequestKey.draft(draft.id)
                DraftRow(draft: draft, collectionId: row.collectionId, parentFolderId: row.parentFolderId,
                         depth: row.depth, isDirty: model.isDirty(key),
                         status: model.lastStatusByOperation[key])
                    .sidebarRow(tag: key, selected: selected == key, animation: bubble)
            }
        }
    }

    /// The selected row's tag, as the List selection binding reports it.
    private var selectedTag: String? {
        if let draft = model.selectedDraftId { return RequestKey.draft(draft) }
        if let ref = model.selectedRequestId { return ref }
        if let folder = model.selectedFolderId { return SidebarTag.folder(folder) }
        return model.selectedCollectionId.map(SidebarTag.collection)
    }
}

private extension View {
    /// A sidebar List row's selection tag and glass selection bubble. Set on the
    /// row itself in `SidebarRows`, outside `.equatable()`: inside it the List
    /// doesn't see them (no bubble), and a selection change then re-renders only
    /// this modifier, not the row.
    func sidebarRow(tag: String, selected: Bool, animation: Animation?) -> some View {
        self.tag(tag)
            .listRowBackground(SelectionBubble(selected: selected, animation: animation))
    }
}

/// Opens or closes a collection or folder, animated at the Animations speed
/// (chevron, double-click and the rows alike).
private func toggleExpansion(descendants: Int, _ toggle: () -> Void) {
    // Animating the insertion or removal of hundreds of rows stalls the click; the
    // chevron animates by itself and the rows just appear.
    if descendants > 60 { toggle() } else { withMotion(toggle) }
}

/// A collection's header row.
private struct CollectionHeaderRow: View, Equatable {
    @Environment(AppModel.self) private var model
    /// The collection without its items (see `SidebarRow.header`).
    let collection: ClientData.Collection
    let isExpanded: Bool
    let descendants: Int
    let requests: Int
    let hasRemote: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.collection == b.collection && a.isExpanded == b.isExpanded && a.descendants == b.descendants
            && a.requests == b.requests && a.hasRemote == b.hasRemote
    }

    var body: some View {
        HStack(spacing: DS.space2) {
            DisclosureChevron(isExpanded: isExpanded, size: 18, label: collection.name) { toggle() }
            HStack(spacing: DS.space2) {
                CollectionIconTile()
                Text(collection.name).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: DS.space1)
                GlassGroup(spacing: 4) {
                    HStack(spacing: 4) {
                        if hasRemote {
                            GlassBadge(symbol: "antenna.radiowaves.left.and.right", tint: .blue)
                                .help("Remote OpenAPI source: syncable")
                        }
                        if let minutes = collection.pollIntervalMinutes {
                            GlassBadge(symbol: "arrow.triangle.2.circlepath", text: Self.intervalLabel(minutes),
                                       tint: .green)
                                .help("Auto-sync every \(minutes) min")
                        }
                        if !collection.secretVariableNames.isEmpty {
                            GlassBadge(symbol: "lock.fill", tint: .orange)
                                .help("\(collection.secretVariableNames.count) secret variable(s) in the Keychain")
                        }
                        if !collection.variables.isEmpty {
                            GlassBadge(symbol: "curlybraces", text: "\(collection.variables.count)", tint: .purple)
                                .help("\(collection.variables.count) collection variable(s)")
                        }
                        if requests > 0 { CountBubble(count: requests) }
                    }
                }
            }
            // Double-click toggles, but not on the chevron (its two clicks would
            // toggle three times).
            .contentShape(Rectangle())
            .toggleExpansionOnDoubleClick { toggle() }
        }
        .padding(.vertical, DS.space1)
        .contentShape(Rectangle())
        .accessibilityLabel("Collection \(collection.name), \(requests) requests")
        .sidebarDropTarget(collectionId: collection.id, folderId: nil)
        .contextMenu { contextMenu }
    }

    /// "5m", "15m", "1h".
    private static func intervalLabel(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
    }

    private func toggle() {
        toggleExpansion(descendants: descendants) {
            model.setExpanded(collection.id, !model.isExpanded(collection.id))
        }
    }

    /// The collection's items, looked up when a menu item runs (the row has none).
    private var items: [CollectionItem] {
        model.clientData.collections.first { $0.id == collection.id }?.items ?? []
    }

    @ViewBuilder private var contextMenu: some View {
        Button("Show Overview") { model.selectCollection(collection.id) }
        Button("Expand All in Collection") { model.setSubtreeExpanded(collection.id, items: items, true) }
        Button("Collapse All in Collection") { model.setSubtreeExpanded(collection.id, items: items, false) }
        Button("Collapse Other Collections") {
            model.selectCollection(collection.id)
            model.collapseOtherCollections()
        }
        Divider()
        Button("New Request") { model.beginNewRequest(collectionId: collection.id) }
        Button("New Folder…") { model.uiNewFolder = .init(collectionId: collection.id, folderId: nil) }
        Button("Rename…") { model.uiRename = .collection(collection.id) }
        if hasRemote {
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

private struct FolderRow: View, Equatable {
    @Environment(AppModel.self) private var model
    let folderId: String
    let name: String
    let count: Int
    let collectionId: String
    let depth: Int
    let isExpanded: Bool
    let descendants: Int

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.folderId == b.folderId && a.name == b.name && a.count == b.count && a.collectionId == b.collectionId
            && a.depth == b.depth && a.isExpanded == b.isExpanded && a.descendants == b.descendants
    }

    var body: some View {
        HStack(spacing: DS.space2) {
            DisclosureChevron(isExpanded: isExpanded, size: 16, label: name) { toggle() }
            HStack(spacing: DS.space2) {
                Image(systemName: "folder").foregroundStyle(.secondary).font(.caption)
                Text(name).font(.callout).lineLimit(1)
                Spacer()
                CountBubble(count: count)
            }
            .contentShape(Rectangle())
            .toggleExpansionOnDoubleClick { toggle() }
        }
        .padding(.vertical, 1)
        .padding(.leading, CGFloat(depth) * DS.space3)
        .contentShape(Rectangle())
        .accessibilityLabel("Folder \(name)")
        .draggable(SidebarDragPayload(kind: .folder, collectionId: collectionId, itemId: folderId))
        .sidebarDropTarget(collectionId: collectionId, folderId: folderId)
        .contextMenu {
            Button("Show Overview") { model.selectFolder(folderId, collectionId: collectionId) }
            Button("Expand All") { model.setSubtreeExpanded(folderId, items: items, true) }
            Button("Collapse All") { model.setSubtreeExpanded(folderId, items: items, false) }
            Divider()
            Button("New Request Here") { model.beginNewRequest(collectionId: collectionId, folderId: folderId) }
            Button("New Subfolder…") { model.uiNewFolder = .init(collectionId: collectionId, folderId: folderId) }
            Button("Rename…") { model.uiRename = .folder(collectionId: collectionId, folderId: folderId) }
            Divider()
            Button("Delete Folder…", role: .destructive) {
                model.uiDeleteFolder = .init(collectionId: collectionId, folderId: folderId, name: name)
            }
        }
    }

    private func toggle() {
        toggleExpansion(descendants: descendants) {
            model.setExpanded(folderId, !model.isExpanded(folderId))
        }
    }

    /// The folder's items, looked up when a menu item runs.
    private var items: [CollectionItem] {
        model.clientData.collections.first { $0.id == collectionId }?
            .items.folder(withId: folderId)?.items ?? []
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
/// Unselected rows draw nothing.
private struct SelectionBubble: View {
    @Environment(\.accent) private var accent
    let selected: Bool
    /// The Animations speed, from `SidebarRows` (nil: off or Reduce Motion).
    let animation: Animation?

    var body: some View {
        // A container that stays, so the bubble fades in on the newly selected row
        // and out on the old one (at the Animations speed in Settings).
        ZStack {
            if selected {
                let shape = RoundedRectangle(cornerRadius: DS.cornerMedium)
                Group {
                    shape.fill(Color.clear)
                        .glassEffect(.regular.tint(accent.opacity(0.4)), in: shape)
                
                }
                .padding(.horizontal, DS.space2)
                .padding(.vertical, 1)
                .transition(.opacity)
            }
        }
        .animation(animation, value: selected)
    }
}

/// Switches off the AppKit selection highlight of the outline view behind SwiftUI's
/// sidebar `List`, so `SelectionBubble` is the only selection drawn. Selection,
/// keyboard navigation, type-select and accessibility are untouched: only the
/// drawing changes. If no outline view is found (a future SwiftUI), the native
/// highlight simply stays.
private struct NativeHighlightRemover: NSViewRepresentable {
    /// Hands over the List's table (the sidebar scrolls it directly).
    var found: (NSTableView) -> Void = { _ in }

    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {
        view.found = found
        view.apply()
    }

    final class Finder: NSView {
        var found: (NSTableView) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// The table found last time. Header updates call `apply` on every sidebar
        /// render; while this view still sits in that table, the walk up the view
        /// tree and the async hop are skipped.
        private weak var table: NSTableView?

        func apply() {
            if let table, isDescendant(of: table) {
                if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                found(table)
                return
            }
            DispatchQueue.main.async { [weak self] in
                var view = self?.superview
                while let current = view, !(current is NSTableView) { view = current.superview }
                guard let table = view as? NSTableView else { return }
                if table.selectionHighlightStyle != .none {
                    table.selectionHighlightStyle = .none
                }
                self?.table = table
                self?.found(table)
            }
        }
    }
}

/// A weak handle on the sidebar List's AppKit table.
private final class SidebarTable {
    weak var view: NSTableView?
}

/// Workspace-owned draft request row.
private struct DraftRow: View {
    @Environment(AppModel.self) private var model
    let draft: ClientData.DraftRequest
    let collectionId: String
    let parentFolderId: String?
    let depth: Int
    let isDirty: Bool
    let status: Int?

    /// Show the working copy so the row tracks unsaved renames and URL edits.
    /// (Drafts are rare since the migration, so this per-row read stays.)
    private var shown: ClientData.DraftRequest { model.draftEdits[draft.id] ?? draft }

    var body: some View {
        let shown = shown
        HStack(spacing: DS.space2) {
            MethodBubble(method: shown.method)
                .frame(width: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DS.space1) {
                    Image(systemName: "square.and.pencil").font(.caption2).foregroundStyle(.secondary)
                    Text(shown.name).font(.caption).lineLimit(1)
                    if isDirty { UnsavedDot(size: 5) }
                }
                Text(shown.url).font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let status { StatusDot(status: status) }
        }
        .padding(.vertical, DS.space0)
        .padding(.leading, CGFloat(depth) * DS.space3)
        .contentShape(Rectangle())
        .accessibilityLabel("\(shown.method.uppercased()) \(shown.name)")
        .draggable(SidebarDragPayload(kind: .draft, collectionId: collectionId, itemId: draft.id))
        .sidebarDropTarget(collectionId: collectionId, folderId: parentFolderId, beforeItemId: draft.id)
        .contextMenu {
            Button("Duplicate") { model.duplicateDraft(draft.id, collectionId: collectionId) }
            if isDirty {
                Button("Save") { model.saveDraft(draft.id) }
            }
            Divider()
            Button("Delete", role: .destructive) { model.removeDraft(draft.id, collectionId: collectionId) }
        }
    }
}

/// Contract request row: native selection, drag & drop, context menu, status dot.
/// Everything it shows comes in as values (see `SidebarRows`).
private struct RequestRow: View, Equatable {
    @Environment(AppModel.self) private var model
    let reference: ClientData.RequestReference
    let collectionId: String
    let parentFolderId: String?
    let depth: Int
    let summary: String?
    /// Whether the request's operation is in the open source (menu items need it).
    let hasOperation: Bool
    let isDirty: Bool
    let status: Int?

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.reference == b.reference && a.collectionId == b.collectionId && a.parentFolderId == b.parentFolderId
            && a.depth == b.depth && a.summary == b.summary && a.hasOperation == b.hasOperation
            && a.isDirty == b.isDirty && a.status == b.status
    }

    var body: some View {
        HStack(spacing: DS.space2) {
            MethodBubble(method: reference.method)
                .frame(width: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(reference.path)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                if let summary {
                    Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if isDirty { UnsavedDot(size: 5) }
            if let status { StatusDot(status: status) }
        }
        .padding(.vertical, DS.space0)
        .padding(.leading, CGFloat(depth) * DS.space3)
        .contentShape(Rectangle())
        .accessibilityLabel("\(reference.method.uppercased()) \(reference.path)")
        .accessibilityHint(summary ?? "")
        .draggable(SidebarDragPayload(kind: .request, collectionId: collectionId, itemId: reference.id))
        .sidebarDropTarget(collectionId: collectionId, folderId: parentFolderId, beforeItemId: reference.id)
        .contextMenu {
            if hasOperation {
                Button("Duplicate") {
                    if let operation { model.beginDuplicate(op: operation, collectionId: collectionId) }
                }
                Button("Copy URL") {
                    guard let operation else { return }
                    Pasteboard.copy(model.previewURL(for: operation))
                    model.statusMessage = "URL copied"
                }
                Button("Restore Customizations") {
                    if let operation { model.resetOperationCustomizations(operation, requestKey: reference.id) }
                }
            }
            Divider()
            Button("Remove from Collection", role: .destructive) {
                model.removeRequest(reference.id, fromCollection: collectionId)
            }
        }
    }

    /// The projected operation, looked up when a menu item runs.
    private var operation: ApiOperation? {
        guard reference.sourceId == model.selectedSourceId else { return nil }
        return model.operation(method: reference.method, path: reference.path)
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

/// Expand / collapse utilities pinned under the list. A view of its own that reads
/// no model state, so list updates never re-render it.
private struct SidebarUtilityBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.space1) {
            barButton("chevron.down.2", "Expand All Collections") { model.setAllExpanded(true) }
            barButton("chevron.up.2", "Collapse All Collections") { model.setAllExpanded(false) }
            barButton("arrow.down.right.and.arrow.up.left", "Collapse All Except Active") {
                model.collapseAllExceptActive()
            }
            barButton("scope", "Reveal Active Request") { model.revealActiveInSidebar() }
            Spacer()
        }
        .padding(.horizontal, DS.space3)
        .padding(.vertical, DS.space1)
        .background(.bar)
    }

    private func barButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(help)
            .accessibilityLabel(help)
    }
}
