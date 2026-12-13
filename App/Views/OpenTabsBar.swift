import SwiftUI
import ContractKit

/// Scrollable bar of open requests above the editor. Tabs close individually,
/// via context menu (Close / Close Others / Close All), or the trailing menu.
/// Unsaved drafts prompt before closing.
struct OpenTabsBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: DS.space2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.space1) {
                    ForEach(model.openTabs) { tab in
                        TabChip(tab: tab)
                    }
                }
                .padding(.horizontal, DS.space1)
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
        .padding(.vertical, DS.space2)
        .glassPanel(cornerRadius: 0, interactive: false)
    }
}

private struct TabChip: View {
    @EnvironmentObject var model: AppModel
    let tab: AppModel.RequestTab

    private var isActive: Bool { model.activeTabId == tab.id }
    private var isDirty: Bool { model.dirtyDraftIds.contains(tab.id) }
    private var isDraft: Bool {
        if case .draft = tab.kind { return true }
        return false
    }

    var body: some View {
        HStack(spacing: DS.space2) {
            Button {
                model.activateTab(tab)
            } label: {
                HStack(spacing: DS.space2) {
                    if isDraft {
                        Image(systemName: "square.and.pencil")
                            .font(.caption2)
                            .foregroundStyle(DS.methodColor(model.tabMethod(tab)))
                    } else {
                        Text(model.tabMethod(tab))
                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                            .foregroundStyle(DS.methodColor(model.tabMethod(tab)))
                    }
                    Text(model.tabTitle(tab))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 200)
                    if isDirty {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .help("Unsaved changes")
                    }
                }
            }
            .buttonStyle(.plain)
            Button {
                _ = model.requestCloseTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close tab")
        }
        .padding(.horizontal, DS.space2)
        .padding(.vertical, DS.space1)
        .background(isActive ? Color.accentColor.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: DS.cornerSmall))
        .contentShape(RoundedRectangle(cornerRadius: DS.cornerSmall))
        .contextMenu {
            Button("Close") { _ = model.requestCloseTab(tab.id) }
            Button("Close Others") { model.requestCloseOthers(tab.id) }
            Button("Close All") { model.requestCloseAll() }
            if isDirty {
                Divider()
                Button("Save") {
                    if case .draft(let id) = tab.kind { model.saveDraft(id) }
                }
            }
        }
    }
}