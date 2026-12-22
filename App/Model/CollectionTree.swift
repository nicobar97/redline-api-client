import Foundation
import ContractKit

typealias CollectionItem = ClientData.Collection.Item

/// Pure, recursive operations over a collection's item tree.
///
/// Folders are rebuilt with `case .folder(var c): c.items = …` so every other field
/// of the folder is carried over automatically. The previous helpers re-created
/// folders field by field, which would silently drop any field added to
/// `ClientData.Collection` later.
extension Array where Element == CollectionItem {
    // MARK: Transformations

    /// Applies `transform` to every folder's children, depth first.
    private func mapTree(_ transform: (CollectionItem) -> CollectionItem?) -> [CollectionItem] {
        compactMap { item in
            guard let mapped = transform(item) else { return nil }
            if case .folder(var folder) = mapped {
                folder.items = folder.items.mapTree(transform)
                return .folder(folder)
            }
            return mapped
        }
    }

    /// Removes the item with `id` (request, draft, or folder subtree) anywhere in the tree.
    func removing(_ id: String) -> [CollectionItem] {
        mapTree { $0.id == id ? nil : $0 }
    }

    /// Removes the item with `id` and returns it alongside the remaining tree.
    func extracting(_ id: String) -> (items: [CollectionItem], extracted: CollectionItem?) {
        let extracted = item(withId: id)
        return (removing(id), extracted)
    }

    /// Inserts `item` into folder `folderId` (before `beforeId` when given, else at the end).
    func inserting(_ item: CollectionItem, intoFolder folderId: String,
                   before beforeId: String? = nil) -> [CollectionItem] {
        mapTree { existing in
            guard case .folder(var folder) = existing, folder.id == folderId else { return existing }
            folder.items = folder.items.inserting(item, before: beforeId)
            return .folder(folder)
        }
    }

    /// Inserts at this level, before `beforeId` when it is present, else appends.
    func inserting(_ item: CollectionItem, before beforeId: String?) -> [CollectionItem] {
        var copy = self
        if let beforeId, let index = copy.firstIndex(where: { $0.id == beforeId }) {
            copy.insert(item, at: index)
        } else {
            copy.append(item)
        }
        return copy
    }

    func renamingFolder(_ folderId: String, to name: String) -> [CollectionItem] {
        mapTree { existing in
            guard case .folder(var folder) = existing, folder.id == folderId else { return existing }
            folder.name = name
            return .folder(folder)
        }
    }

    /// Points request reference `refId` at another path / method of the same source.
    func retargetingReference(_ refId: String, toPath path: String, method: String?) -> [CollectionItem] {
        mapTree { existing in
            guard case .request(var ref) = existing, ref.id == refId else { return existing }
            ref.path = path
            if let method { ref.method = method }
            return .request(ref)
        }
    }

    /// Changes one request reference in place.
    func updatingReference(_ id: String, _ mutate: (inout ClientData.RequestReference) -> Void) -> [CollectionItem] {
        mapTree { existing in
            guard case .request(var ref) = existing, ref.id == id else { return existing }
            mutate(&ref)
            return .request(ref)
        }
    }

    /// Every request reference in this tree.
    var references: [ClientData.RequestReference] {
        flatMap { item -> [ClientData.RequestReference] in
            switch item {
            case .request(let ref): return [ref]
            case .folder(let folder): return folder.items.references
            default: return []
            }
        }
    }

    func updatingDraft(_ id: String, _ mutate: (inout ClientData.DraftRequest) -> Void) -> [CollectionItem] {
        mapTree { existing in
            guard case .draft(var draft) = existing, draft.id == id else { return existing }
            mutate(&draft)
            return .draft(draft)
        }
    }

    // MARK: Queries

    func item(withId id: String) -> CollectionItem? {
        for item in self {
            if item.id == id { return item }
            if case .folder(let folder) = item, let found = folder.items.item(withId: id) { return found }
        }
        return nil
    }

    func reference(withId id: String) -> ClientData.RequestReference? {
        guard case .request(let ref)? = item(withId: id) else { return nil }
        return ref
    }

    func draft(withId id: String) -> ClientData.DraftRequest? {
        guard case .draft(let draft)? = item(withId: id) else { return nil }
        return draft
    }

    func folder(withId id: String) -> ClientData.Collection? {
        guard case .folder(let folder)? = item(withId: id) else { return nil }
        return folder
    }

    func reference(method: String, path: String) -> ClientData.RequestReference? {
        for item in self {
            switch item {
            case .request(let ref) where ref.method.uppercased() == method.uppercased() && ref.path == path:
                return ref
            case .folder(let folder):
                if let found = folder.items.reference(method: method, path: path) { return found }
            default:
                continue
            }
        }
        return nil
    }

    /// Ids of every request reference and draft in the tree (folders excluded).
    var requestIds: [String] {
        flatMap { item -> [String] in
            switch item {
            case .request(let ref): return [ref.id]
            case .draft(let draft): return [draft.id]
            case .folder(let folder): return folder.items.requestIds
            }
        }
    }

    /// Requests and drafts anywhere in this tree (folders not counted).
    var requestCount: Int {
        reduce(0) { count, item in
            if case .folder(let folder) = item { return count + folder.items.requestCount }
            return count + 1
        }
    }

    /// The folders from this level down to the folder `id`, outermost first.
    func folderPath(to id: String) -> [ClientData.Collection]? {
        for case .folder(let folder) in self {
            if folder.id == id { return [folder] }
            if let below = folder.items.folderPath(to: id) { return [folder] + below }
        }
        return nil
    }

    var folderCount: Int {
        reduce(0) { count, item in
            guard case .folder(let folder) = item else { return count }
            return count + 1 + folder.items.folderCount
        }
    }

    /// Indented folder list for pickers ("Collection root" is added by the caller).
    func folderOptions(depth: Int = 0) -> [FolderOption] {
        flatMap { item -> [FolderOption] in
            guard case .folder(let folder) = item else { return [] }
            return [FolderOption(id: folder.id, name: String(repeating: "  ", count: depth) + folder.name)]
                + folder.items.folderOptions(depth: depth + 1)
        }
    }

    /// Sidebar filter: keeps matching requests/drafts and the folders that contain them.
    func filtered(by query: String) -> [CollectionItem] {
        let query = query.lowercased()
        return compactMap { item in
            switch item {
            case .request(let ref):
                let haystack = [ref.path, ref.method, ref.displayName ?? "", ref.operationId ?? ""]
                return haystack.contains { $0.lowercased().contains(query) } ? item : nil
            case .draft(let draft):
                return [draft.name, draft.url, draft.method].contains { $0.lowercased().contains(query) } ? item : nil
            case .folder(var folder):
                folder.items = folder.items.filtered(by: query)
                return folder.items.isEmpty ? nil : .folder(folder)
            }
        }
    }
}

struct FolderOption: Identifiable, Hashable {
    let id: String
    let name: String
}

extension Array where Element == ClientData.Collection {
    func draft(withId id: String) -> ClientData.DraftRequest? {
        lazy.compactMap { $0.items.draft(withId: id) }.first
    }

    /// The collection and reference for a request reference id, searching every collection.
    func reference(withId id: String) -> (collection: ClientData.Collection, reference: ClientData.RequestReference)? {
        for collection in self {
            if let ref = collection.items.reference(withId: id) { return (collection, ref) }
        }
        return nil
    }

    func collection(containing itemId: String) -> ClientData.Collection? {
        first { $0.items.item(withId: itemId) != nil }
    }
}

// MARK: - Sidebar rows

/// One row of the sidebar `List`. The tree is flattened into these so the List
/// gets a single `ForEach` with one view per element: it can then work out its
/// rows without building every nested subtree, and diff a change row by row.
struct SidebarRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case collection(ClientData.Collection)
        case folder(id: String, name: String, count: Int)
        case request(ClientData.RequestReference)
        case draft(ClientData.DraftRequest)
    }

    let kind: Kind
    let collectionId: String
    /// The folder holding a request or draft (nil at the collection root).
    let parentFolderId: String?
    /// Nesting level: 0 for collections, 1 for their direct children.
    let depth: Int
    /// For collections and folders: whether their children are shown.
    let isExpanded: Bool
    /// For collections and folders: requests, drafts and folders anywhere below.
    let descendants: Int
    /// For collections: requests and drafts anywhere below (the header's badge).
    var requests = 0

    /// The row's List selection tag. The List selects by the `ForEach` id, so
    /// this must equal the tag each row sets (`SidebarTag`, `RequestKey`,
    /// the reference id); otherwise a click selects nothing.
    var id: String {
        switch kind {
        case .collection(let collection): "collection:" + collection.id
        case .folder(let id, _, _): "folder:" + id
        case .request(let ref): ref.id
        case .draft(let draft): "draft:" + draft.id
        }
    }

    // A collection header carries the collection without its items: equality
    // then compares only what the header shows, not the whole subtree.
    static func header(_ collection: ClientData.Collection, isExpanded: Bool, descendants: Int,
                       requests: Int) -> SidebarRow {
        var header = collection
        header.items = []
        return SidebarRow(kind: .collection(header), collectionId: collection.id, parentFolderId: nil,
                          depth: 0, isExpanded: isExpanded, descendants: descendants, requests: requests)
    }
}

extension Array where Element == CollectionItem {
    /// Requests, drafts and folders anywhere in this tree.
    var descendantCount: Int {
        reduce(0) { count, item in
            if case .folder(let folder) = item { return count + 1 + folder.items.descendantCount }
            return count + 1
        }
    }
}

extension Array where Element == ClientData.Collection {
    /// The expansion ids above the row with List tag `tag`, outermost first: the
    /// collection, then each folder down to the row's parent. For a collection or
    /// folder tag, the containers above it (not itself). Nil when not in the tree.
    func sidebarAncestors(of tag: String) -> [String]? {
        func search(_ items: [CollectionItem], path: [String]) -> [String]? {
            for item in items {
                switch item {
                case .folder(let folder):
                    if "folder:" + folder.id == tag { return path }
                    if let found = search(folder.items, path: path + [folder.id]) { return found }
                case .request(let ref):
                    if ref.id == tag { return path }
                case .draft(let draft):
                    if "draft:" + draft.id == tag { return path }
                }
            }
            return nil
        }
        for collection in self {
            if "collection:" + collection.id == tag { return [] }
            if let found = search(collection.items, path: [collection.id]) { return found }
        }
        return nil
    }

    /// The row to scroll to so the selection `tag` is in view: the row itself,
    /// or, when a collapsed collection or folder hides it, the nearest shown
    /// ancestor (the expansion state is not changed here). Nil when not in the tree.
    func sidebarScrollTarget(for tag: String, searchText: String, rows: [SidebarRow],
                             isExpanded: (String) -> Bool) -> String? {
        guard let ancestors = sidebarAncestors(of: tag) else { return nil }
        // Hidden by the search filter: nothing to scroll to.
        let shown = Set(rows.lazy.map(\.id))
        if shown.contains(tag) { return tag }
        let searching = !searchText.isEmpty
        // The first closed container, outermost first, hides everything below it.
        for (index, id) in ancestors.enumerated() where !searching && !isExpanded(id) {
            let rowId = index == 0 ? "collection:" + id : "folder:" + id
            return shown.contains(rowId) ? rowId : nil
        }
        return nil
    }

    /// The sidebar's rows, top to bottom. While searching, items are filtered
    /// (`filtered(by:)`) and every collection and folder is open.
    func sidebarRows(searchText: String, isExpanded: (String) -> Bool) -> [SidebarRow] {
        let searching = !searchText.isEmpty
        var rows: [SidebarRow] = []

        func append(_ items: [CollectionItem], collectionId: String, parentFolderId: String?, depth: Int) {
            for item in items {
                switch item {
                case .folder(let folder):
                    let open = searching || isExpanded(folder.id)
                    rows.append(SidebarRow(kind: .folder(id: folder.id, name: folder.name, count: folder.items.count),
                                           collectionId: collectionId, parentFolderId: parentFolderId,
                                           depth: depth, isExpanded: open,
                                           descendants: folder.items.descendantCount))
                    if open {
                        append(folder.items, collectionId: collectionId, parentFolderId: folder.id, depth: depth + 1)
                    }
                case .request(let ref):
                    rows.append(SidebarRow(kind: .request(ref), collectionId: collectionId,
                                           parentFolderId: parentFolderId, depth: depth,
                                           isExpanded: false, descendants: 0))
                case .draft(let draft):
                    rows.append(SidebarRow(kind: .draft(draft), collectionId: collectionId,
                                           parentFolderId: parentFolderId, depth: depth,
                                           isExpanded: false, descendants: 0))
                }
            }
        }

        for collection in self {
            let open = searching || isExpanded(collection.id)
            let items = searching ? collection.items.filtered(by: searchText) : collection.items
            rows.append(.header(collection, isExpanded: open, descendants: items.descendantCount,
                                requests: items.requestCount))
            if open {
                append(items, collectionId: collection.id, parentFolderId: nil, depth: 1)
            }
        }
        return rows
    }
}
