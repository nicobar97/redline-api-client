import SwiftUI
import ContractKit

/// Scrollable bar of open requests above the editor. Tabs close individually,
/// via context menu (Close / Close Others / Close All), or the trailing menu.
/// Tabs with unsaved edits prompt before closing.
struct OpenTabsBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: DS.space2) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassGroup {
                        HStack(spacing: DS.space1) {
                            ForEach(model.openTabs) { tab in
                                TabChip(tab: tab).id(tab.id)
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
                    Text(model.tabTitle(tab))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 200)
                    if isDirty { UnsavedDot() }
                }
            }
            .buttonStyle(.plain)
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
        .onTapGesture { model.activateTab(tab) }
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
