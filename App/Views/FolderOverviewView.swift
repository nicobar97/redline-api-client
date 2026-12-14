import SwiftUI
import ContractKit

/// A folder's home, opened by selecting the folder in the sidebar: in the manner
/// of the collection's Overview (header, quick actions, tiles at a glance, the
/// requests by subfolder), without the collection's tabs (source, auth,
/// variables and export belong to the collection).
struct FolderOverviewView: View {
    @Environment(\.accent) private var accent
    @Environment(AppModel.self) private var model
    let collection: ClientData.Collection
    /// The folders from the collection down to this one, outermost first.
    let path: [ClientData.Collection]
    @State private var expanded: Set<String> = [EndpointsSummary.looseGroupId]
    @State private var showAll = false
    @State private var scroll = ScrollPosition(edge: .top)

    private static let contentWidth: CGFloat = 760

    private var folder: ClientData.Collection { path[path.count - 1] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.space5) {
                header
                FolderSummary(folder: folder, sourceId: collection.sourceId)
                EndpointsSummary(items: folder.items, collectionId: collection.id, folderId: folder.id,
                                 expanded: $expanded, showAll: $showAll)
            }
            .padding(.horizontal, DS.space5)
            .padding(.vertical, DS.space4)
            .frame(maxWidth: Self.contentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($scroll)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Reused across folders (see ContentView): each starts at the top with
        // its own requests open and its subfolders closed.
        .onChange(of: folder.id) { _, _ in
            scroll.scrollTo(edge: .top)
            expanded = [EndpointsSummary.looseGroupId]
            showAll = false
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.space4) {
            HStack(alignment: .center, spacing: DS.space3) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.cornerMedium))
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    breadcrumb
                }
                Spacer(minLength: 0)
            }
            if let description = tagDescription {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            quickActions
        }
    }

    /// Where the folder sits: the collection, then each folder above it. Each
    /// part opens its own overview.
    private var breadcrumb: some View {
        HStack(spacing: DS.space1) {
            crumb(collection.name, systemImage: "shippingbox") { model.selectCollection(collection.id) }
            ForEach(path.dropLast(), id: \.id) { parent in
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                crumb(parent.name, systemImage: nil) {
                    model.selectFolder(parent.id, collectionId: collection.id)
                }
            }
        }
        .lineLimit(1)
    }

    private func crumb(_ title: String, systemImage: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let systemImage { Image(systemName: systemImage).font(.caption) }
                Text(title)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show \(title)")
    }

    /// On import, OpenAPI tags become folders (nested ones for 3.2 tag parents):
    /// show the tag's description.
    private var tagDescription: String? {
        guard let tags = model.projection?.document["tags"]?.arrayValue else { return nil }
        let tag = tags.first { $0["name"]?.stringValue == folder.name }
        guard let text = tag?["description"]?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    private var quickActions: some View {
        HStack(spacing: DS.space2) {
            Button {
                model.beginNewRequest(collectionId: collection.id, folderId: folder.id)
            } label: {
                Label("New Request Here", systemImage: "plus")
            }
            .glassButton(prominent: true)
            Button {
                model.uiNewFolder = .init(collectionId: collection.id, folderId: folder.id)
            } label: {
                Label("New Subfolder", systemImage: "folder.badge.plus")
            }
            .glassButton()
            Button {
                model.uiRename = .folder(collectionId: collection.id, folderId: folder.id)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .glassButton()
            Spacer(minLength: 0)
        }
        .controlSize(.large)
    }
}

// MARK: - Summary

/// Four tiles: requests, subfolders, unsaved changes, last responses.
private struct FolderSummary: View {
    @Environment(AppModel.self) private var model
    let folder: ClientData.Collection
    let sourceId: String?

    /// The folder's requests (anywhere below it) with their keys.
    private struct Entry {
        let key: String
        let statusKey: String?
    }

    private var entries: [Entry] {
        func walk(_ items: [ClientData.Collection.Item]) -> [Entry] {
            items.flatMap { item -> [Entry] in
                switch item {
                case .request(let ref):
                    // Statuses are kept for the open source only (as in the sidebar).
                    let status = ref.sourceId == model.selectedSourceId
                        ? "\(ref.method.uppercased()) \(ref.path)" : nil
                    return [Entry(key: ref.id, statusKey: status)]
                case .draft(let draft):
                    let key = RequestKey.draft(draft.id)
                    return [Entry(key: key, statusKey: key)]
                case .folder(let sub):
                    return walk(sub.items)
                }
            }
        }
        return walk(folder.items)
    }

    var body: some View {
        let entries = entries
        let direct = folder.items.filter { if case .folder = $0 { return false } else { return true } }.count
        let subfolders = folder.items.folderCount
        let unsaved = entries.filter { model.isDirty($0.key) }.count
        let statuses = entries.compactMap { $0.statusKey.flatMap { model.lastStatusByOperation[$0] } }
        let failed = statuses.filter { !(200..<400).contains($0) }.count

        HStack(alignment: .top, spacing: 0) {
            HealthTile(title: "Requests", systemImage: "point.3.connected.trianglepath.dotted",
                       value: "\(entries.count)",
                       detail: requestDetail(total: entries.count, direct: direct))
            Divider()
            HealthTile(title: "Subfolders", systemImage: "folder",
                       value: subfolders == 0 ? "None" : "\(subfolders)",
                       detail: subfolders == 0 ? "Requests only" : "Folders inside, at any depth")
            Divider()
            HealthTile(title: "Unsaved", systemImage: unsaved == 0 ? "checkmark.circle" : "pencil.circle",
                       value: unsaved == 0 ? "None" : "\(unsaved)",
                       detail: unsaved == 0 ? "Everything saved" : "Requests with unsaved changes",
                       tint: unsaved == 0 ? .secondary : .orange)
            Divider()
            HealthTile(title: "Responses", systemImage: failed == 0 ? "checkmark.seal" : "exclamationmark.triangle",
                       value: statuses.isEmpty ? "—" : "\(statuses.count)",
                       detail: responseDetail(sent: statuses.count, failed: failed),
                       tint: statuses.isEmpty ? .secondary : (failed == 0 ? .green : .orange))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, DS.space3)
        .frame(maxWidth: .infinity)
        .groupedBox()
    }

    private func requestDetail(total: Int, direct: Int) -> String {
        if total == 0 { return "Empty folder" }
        if direct == total { return "All directly in this folder" }
        return "\(direct) here · \(total - direct) in subfolders"
    }

    private func responseDetail(sent: Int, failed: Int) -> String {
        if sent == 0 { return "Nothing sent yet" }
        if failed == 0 { return "All succeeded last time" }
        return "\(sent - failed) succeeded · \(failed) failed"
    }
}
