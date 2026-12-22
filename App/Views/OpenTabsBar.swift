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
        let tabs = model.visibleTabs(filtered: filtered)
        HStack(spacing: DS.space2) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassGroup {
                        HStack(spacing: DS.space1) {
                            ForEach(tabs) { tab in
                                TabChip(tab: tab)
                                    .sharedTabWidth(count: tabs.count, min: 140, max: 280)
                                    .reorderable(id: tab.id, dragging: $dragging) { model.moveTab($0, onto: $1) }
                                    .id(tab.id)
                                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                            }
                        }
                        // Opening and closing tabs scale them in and out while the
                        // others make room (at the Animations speed in Settings).
                        .motion(value: tabs.map(\.id))
                        // Room for the glass edge and shadow inside the clip.
                        .padding(.horizontal, DS.space1)
                        .padding(.vertical, 3)
                    }
                }
                .onChange(of: model.activeTabId) { _, id in
                    guard let id else { return }
                    withMotion { proxy.scrollTo(id) }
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
    @Preference(PreferenceKey.tabPreview) private var previewEnabled = true
    @Preference(PreferenceKey.tabPreviewDelay) private var previewDelay = TabPreviewDelay.standard.rawValue
    @Environment(\.accent) private var accent
    @State private var hovering = false
    /// Set by a click: no preview for this tab until the pointer leaves it, so
    /// clicking through tabs never brings one up.
    @State private var clicked = false
    @State private var anchor = ScreenAnchor()
    /// Set when the tab list changes or the window becomes key again: `onHover`
    /// doesn't re-fire then, so the hover state is re-derived from the pointer.
    @State private var recheck = false
    @State private var epoch = 0

    private struct HoverKey: Equatable { var hovering: Bool; var epoch: Int }

    private var pointerInside: Bool {
        anchor.screenRect?.contains(NSEvent.mouseLocation) ?? false
    }

    private var isActive: Bool { model.activeTabId == tab.id }
    /// Operation tabs with unsaved Overlay edits count too (previously only drafts did).
    private var isDirty: Bool { model.isDirty(tab.id) }

    var body: some View {
        let method = model.tabMethod(tab)
        HStack(spacing: DS.space2) {
            Button {
                select()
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
                    if isDirty { UnsavedDot().transition(.scale.combined(with: .opacity)) }
                }
                .motion(value: isDirty)
            }
            .buttonStyle(.plain)
            // With the preview off, the tooltip is what shows the full path.
            .help(previewEnabled ? "" : "\(method) \(model.tabLabel(tab))"
                  + (model.tabTitle(tab) == model.tabLabel(tab) ? "" : " · \(model.tabTitle(tab))"))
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
        .onTapGesture { select() }
        // Hover a moment for a preview card: the full path and summary, readable
        // even when the tab is narrow. On/off and the delay are in Settings. It is
        // a mouse-transparent panel, not a popover, so it never takes a click.
        .background(ScreenAnchorReader(anchor: anchor))
        .onHover { inside in
            hovering = inside
            if !inside { clicked = false; hidePreview() }
        }
        .task(id: HoverKey(hovering: hovering, epoch: epoch)) {
            if recheck {
                recheck = false
                // Let the tabs finish sliding, then trust the pointer, not onHover.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                if pointerInside != hovering { hovering = pointerInside; return }
            }
            guard hovering, previewEnabled, !clicked else { return }
            if !TabPreviewPanel.shared.isWarm {
                try? await Task.sleep(for: .milliseconds(TabPreviewDelay(rawValue: previewDelay)?.rawValue
                                                         ?? TabPreviewDelay.standard.rawValue))
            }
            guard !Task.isCancelled, hovering, previewEnabled, !clicked else { return }
            // A lost exit event leaves `hovering` stuck on: never show for a pointer elsewhere.
            guard pointerInside else { hovering = false; return }
            showPreview()
        }
        .onChange(of: previewEnabled) { _, on in if !on { hidePreview() } }
        // Dragging reorders the tabs: the card would hang over the moving chips.
        // `hovering` stays as is (the pointer may still be on this tab); it is re-checked.
        .onChange(of: model.openTabs.map(\.id)) { _, _ in hidePreview(); recheck = true; epoch += 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow) === anchor.view?.window else { return }
            recheck = true; epoch += 1
        }
        .onDisappear { hidePreview() }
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

    private func showPreview() {
        guard let rect = anchor.screenRect, let window = anchor.view?.window else { return }
        TabPreviewPanel.shared.show(TabPreview(tab: tab).environment(model).appAccent(accent),
                                    below: rect, in: window, owner: tab.id)
    }

    private func hidePreview() { TabPreviewPanel.shared.hide(owner: tab.id) }

    private func select() {
        clicked = true
        hidePreview()
        model.activateTab(tab)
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
            if model.isDirty(tab.id) {
                Label("Unsaved changes", systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
        }
        .padding(DS.space3)
        .frame(width: 300, alignment: .leading)
    }

    /// A draft's URL, or an operation's unsaved URL edit: what Send would call.
    private var draftURL: String? {
        if case .draft(let id) = tab.kind { return model.workingDraft(id)?.url }
        return model.edits(for: tab.id).url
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
        withMotion { move(dragging, targetId) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
