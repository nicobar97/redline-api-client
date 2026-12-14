import SwiftUI
import UniformTypeIdentifiers
import ContractKit

/// Scrollable bar of open requests above the editor. Tabs close individually,
/// via context menu (Close / Close Others / Close All), or the trailing menu.
/// Tabs with unsaved edits prompt before closing. Drag a tab to reorder.
struct OpenTabsBar: View {
    @Environment(AppModel.self) private var model
    @State private var dragging: String?
    /// Show only the collection picked in the collection bar (when it's visible).
    var filtered = false

    var body: some View {
        HStack(spacing: DS.space2) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassGroup {
                        HStack(spacing: DS.space1) {
                            let tabs = model.visibleTabs(filtered: filtered)
                            ForEach(tabs) { tab in
                                TabChip(tab: tab)
                                    .sharedTabWidth(count: tabs.count, min: 140, max: 280)
                                    .reorderable(id: tab.id, dragging: $dragging) { model.moveTab($0, onto: $1) }
                                    .id(tab.id)
                            }
                        }
                        // Room for the glass edge and shadow inside the clip.
                        .padding(.horizontal, DS.space1)
                        .padding(.vertical, 3)
                    }
                }
                .onChange(of: model.activeTabId) { _, id in
                    guard let id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(id) }
                }
            }
            Menu {
                Button("Close All") { model.requestCloseAll() }
                Button("Close Others") {
                    if let active = model.activeTabId { model.requestCloseOthers(active) }
                }
                .disabled(model.activeTabId == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Tab actions")
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, DS.space1)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct TabChip: View {
    @Environment(AppModel.self) private var model
    let tab: AppModel.RequestTab
    @State private var hovering = false
    @State private var showsPreview = false

    private var isActive: Bool { model.activeTabId == tab.id }
    /// Operation tabs with unsaved Overlay edits count too (previously only drafts did).
    private var isDirty: Bool { model.isDirty(tab.id) }

    var body: some View {
        let method = model.tabMethod(tab)
        HStack(spacing: DS.space2) {
            Button {
                model.activateTab(tab)
            } label: {
                HStack(spacing: DS.space2) {
                    if tab.isDraft {
                        Image(systemName: "square.and.pencil")
                            .font(.caption2)
                            .foregroundStyle(DS.methodColor(method))
                    } else {
                        Text(method)
                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                            .foregroundStyle(DS.methodColor(method))
                    }
                    Text(model.tabLabel(tab))
                        .font(.system(.caption, design: tab.isDraft ? .default : .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isDirty { UnsavedDot() }
                }
            }
            .buttonStyle(.plain)
            .help("\(method) \(model.tabLabel(tab))" + (model.tabTitle(tab) == model.tabLabel(tab) ? "" : " · \(model.tabTitle(tab))"))
            Button {
                model.requestCloseTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close tab")
            .accessibilityLabel("Close \(model.tabTitle(tab))")
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        .padding(.horizontal, DS.space3)
        .padding(.vertical, 5)
        .tabBubble(active: isActive)
        .contentShape(Capsule())
        // The whole bubble selects the tab, not just its label; the close button
        // inside still wins for its own area.
        .onTapGesture { showsPreview = false; model.activateTab(tab) }
        // Hover a moment for a preview card: the full path, summary, collection and
        // last response, readable even when the tab is narrow.
        .onHover { hovering = $0; if !$0 { showsPreview = false } }
        .task(id: hovering) {
            guard hovering else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled, hovering { showsPreview = true }
        }
        .popover(isPresented: $showsPreview, arrowEdge: .bottom) {
            TabPreview(tab: tab)
        }
        // Dragging reorders the tabs: the card would hang over the moving chips.
        .onChange(of: model.openTabs.map(\.id)) { _, _ in showsPreview = false; hovering = false }
        .contextMenu {
            Button("Close") { model.requestCloseTab(tab.id) }
            Button("Close Others") { model.requestCloseOthers(tab.id) }
            Button("Close All") { model.requestCloseAll() }
            if isDirty {
                Divider()
                Button("Save") { model.save(key: tab.id) }
            }
        }
    }
}

/// The card shown while hovering a request tab. Read only on hover, so the tab bar
/// itself never observes responses or edits.
private struct TabPreview: View {
    @Environment(AppModel.self) private var model
    let tab: AppModel.RequestTab

    var body: some View {
        let method = model.tabMethod(tab)
        let label = model.tabLabel(tab)
        let title = model.tabTitle(tab)
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                MethodPill(method: method, compact: true)
                Text(label)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if title != label {
                Text(title)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = draftURL {
                Text(url)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Divider()
            if let collection {
                Label(collection, systemImage: "shippingbox")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let run = model.executionByRequest[tab.id] {
                lastResponse(run)
            } else {
                Label("Not sent yet", systemImage: "paperplane")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if model.isDirty(tab.id) {
                Label("Unsaved changes", systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
        }
        .padding(DS.space3)
        .frame(width: 300, alignment: .leading)
    }

    private var collection: String? {
        model.clientData.collections.first { $0.id == tab.collectionId }?.name
    }

    /// A draft's URL, or an operation's unsaved URL edit: what Send would call.
    private var draftURL: String? {
        if case .draft(let id) = tab.kind { return model.workingDraft(id)?.url }
        return model.edits(for: tab.id).url
    }

    @ViewBuilder
    private func lastResponse(_ run: AppModel.RequestRun) -> some View {
        let result = run.result
        HStack(spacing: DS.space2) {
            if let error = result.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else {
                Badge("\(result.statusCode)", DS.statusColor(result.statusCode))
                Text("\(Int(result.duration * 1000)) ms · \(ByteCountFormatter.string(fromByteCount: Int64(result.body.count), countStyle: .file))")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(run.finishedAt, format: .relative(presentation: .named))
                .foregroundStyle(.tertiary)
        }
        .font(.caption)
    }
}

/// Above the request tabs: "All", then each collection with open tabs. Picking one
/// shows only its tabs and returns to the one last used there. When it shows is a
/// setting (Settings ▸ Appearance ▸ Collection bar). Drag a collection to reorder;
/// right-click to close its tabs.
struct CollectionTabsBar: View {
    @Environment(AppModel.self) private var model
    @State private var dragging: String?

    var body: some View {
        let collections = model.tabCollections
        // A filter whose collection has no tabs left shows everything.
        let active = model.tabCollectionFilter.flatMap { id in
            collections.contains { $0.collection.id == id } ? id : nil
        }
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup {
                HStack(spacing: DS.space1) {
                    CollectionChip(title: "All", systemImage: "square.stack",
                                   count: model.openTabs.count, isActive: active == nil) {
                        model.showTabs(ofCollection: nil)
                    }
                    .sharedTabWidth(count: collections.count + 1, min: 120, max: 320)
                    .contextMenu {
                        Button(model.openTabs.count == 1 ? "Close Tab" : "Close All \(model.openTabs.count) Tabs") {
                            model.requestCloseAll()
                        }
                    }
                    ForEach(collections, id: \.collection.id) { item in
                        CollectionChip(title: item.collection.name, systemImage: "shippingbox.fill",
                                       count: item.count, isActive: active == item.collection.id) {
                            model.showTabs(ofCollection: item.collection.id)
                        }
                        .sharedTabWidth(count: collections.count + 1, min: 120, max: 320)
                        .help(item.collection.name)
                        .contextMenu {
                            Button(item.count == 1 ? "Close Tab" : "Close All \(item.count) Tabs") {
                                model.requestCloseTabs(inCollection: item.collection.id)
                            }
                            Divider()
                            Button("Show Overview") { model.selectCollection(item.collection.id) }
                        }
                        .reorderable(id: item.collection.id, dragging: $dragging) {
                            model.moveTabCollection($0, onto: $1)
                        }
                    }
                }
                // Room for the glass edge and shadow inside the clip.
                .padding(.horizontal, DS.space1)
                .padding(.vertical, 3)
            }
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, DS.space1)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct CollectionChip: View {
    @Environment(\.accent) private var accent
    let title: String
    let systemImage: String
    let count: Int
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: DS.space2) {
            Image(systemName: systemImage)
                .font(.caption2)
                .foregroundStyle(isActive ? accent : Color.secondary)
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            CountBubble(count: count)
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        .padding(.horizontal, DS.space3)
        .padding(.vertical, 5)
        .tabBubble(active: isActive)
        .contentShape(Capsule())
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Show this collection's tabs")
    }
}

extension View {
    /// Safari-style tab width: the bar's visible width shared by `count` tabs,
    /// between `min` (past which the bar scrolls) and `max`.
    func sharedTabWidth(count: Int, min minimum: CGFloat, max maximum: CGFloat) -> some View {
        containerRelativeFrame(.horizontal) { length, _ in
            let gaps = DS.space1 * CGFloat(Swift.max(count - 1, 0)) + DS.space1 * 2
            let share = (length - gaps) / CGFloat(Swift.max(count, 1))
            return Swift.min(Swift.max(share, minimum), maximum)
        }
    }
}

// MARK: - Drag to reorder

extension UTType {
    /// A tab or collection chip dragged within its own bar (declared in Info.plist).
    static let redlineTab = UTType(exportedAs: "dev.redline.app.tab")
}

extension View {
    /// Drag to reorder a chip within its bar, Safari-style: the other chips make room
    /// as it passes over them. `dragging` is the bar's own state, so a chip only moves
    /// among its siblings; the payload is private to the app, so dropping a tab on a
    /// text field inserts nothing.
    func reorderable(id: String, dragging: Binding<String?>,
                     move: @escaping (_ id: String, _ targetId: String) -> Void) -> some View {
        onDrag {
            dragging.wrappedValue = id
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.redlineTab.identifier,
                                                visibility: .ownProcess) { done in
                done(Data(id.utf8), nil)
                return nil
            }
            return provider
        }
        .onDrop(of: [.redlineTab], delegate: ReorderDrop(targetId: id, dragging: dragging, move: move))
    }
}

private struct ReorderDrop: DropDelegate {
    let targetId: String
    @Binding var dragging: String?
    let move: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != targetId else { return }
        withAnimation(.snappy(duration: 0.2)) { move(dragging, targetId) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
