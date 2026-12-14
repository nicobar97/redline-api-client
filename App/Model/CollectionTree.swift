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

    var requestCount: Int { requestIds.count }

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
