import Foundation
import ContractKit

/// Collections, folders and references: client data, never Overlay.
extension AppModel {
    /// A collection created in the app still owns a real (empty) OpenAPI source, so
    /// its requests are Overlay operations edited with the same editor as imports.
    @discardableResult
    func addCollection(name: String) -> String? {
        guard let sourceId = createWorkspaceSource(named: name) else { return nil }
        let collection = ClientData.Collection(name: name, sourceId: sourceId)
        clientData.collections.append(collection)
        saveClientData()
        selectCollection(collection.id)
        return collection.id
    }

    /// Writes an empty OpenAPI document as a new source.
    func createWorkspaceSource(named name: String) -> String? {
        do {
            let record = try store.sources.addSource(displayName: name,
                                                     data: WorkspaceSource.emptyDocumentData(title: name))
            reloadSources()
            return record.id
        } catch {
            errorMessage = "Could not create the collection's source: \(error)"
            return nil
        }
    }

    func renameCollection(_ id: String, to name: String) {
        updateCollection(id) { $0.name = name }
    }

    /// Deleting a collection deletes its source (snapshots, overlay, remote config).
    func deleteCollection(_ collectionId: String) {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }) else { return }
        forgetSecrets(ofCollection: collection)
        authByKey.removeValue(forKey: AuthKey.collection(collectionId))
        if let sourceId = collection.sourceId {
            do {
                try store.sources.deleteSource(sourceId)
            } catch {
                errorMessage = "Could not delete source: \(error)"
            }
            reloadSources()
        }
        clientData.collections.removeAll { $0.id == collectionId }
        saveClientData()
        closeTabs(forItems: collection.items.requestIds)
        forgetRequestState(collection.items.requestIds)
        if selectedCollectionId == collectionId { clearSelection() }
    }

    /// Deletes a collection's own credentials: its auth, secret variables and cookies.
    private func forgetSecrets(ofCollection collection: ClientData.Collection) {
        var accounts: Set = [SecretAccount.auth(AuthKey.collection(collection.id)), SecretAccount.cookieJar(collection.id)]
        for name in collection.secretVariableNames { accounts.insert(SecretAccount.collection(collection.id, name)) }
        secrets.delete(accounts: accounts)
        cookieJars.removeValue(forKey: collection.id)
    }

    func addFolder(named name: String, toCollection collectionId: String, parentFolderId: String? = nil) {
        let folder = CollectionItem.folder(ClientData.Collection(name: name))
        updateCollection(collectionId) { collection in
            if let parentFolderId {
                collection.items = collection.items.inserting(folder, intoFolder: parentFolderId)
            } else {
                collection.items.append(folder)
            }
        }
    }

    func renameFolder(collectionId: String, folderId: String, to name: String) {
        updateCollection(collectionId) { $0.items = $0.items.renamingFolder(folderId, to: name) }
    }

    /// Deletes a folder and the references inside it (contract data is untouched).
    func deleteFolder(collectionId: String, folderId: String) {
        let contained = clientData.collections.first { $0.id == collectionId }?
            .items.folder(withId: folderId)?.items.requestIds ?? []
        updateCollection(collectionId) { $0.items = $0.items.removing(folderId) }
        closeTabs(forItems: contained)
        forgetRequestState(contained)
        // Its overview (or a subfolder's) was showing: go back to the collection's.
        if selectedFolderId != nil, currentFolderPath == nil { selectedFolderId = nil }
    }

    func folderName(collectionId: String, folderId: String) -> String? {
        clientData.collections.first { $0.id == collectionId }?.items.folder(withId: folderId)?.name
    }

    /// Removing a request removes the *reference* only — the contract is untouched.
    func removeRequest(_ requestId: String, fromCollection collectionId: String) {
        updateCollection(collectionId) { $0.items = $0.items.removing(requestId) }
        closeTabs(forItems: [requestId])
        forgetRequestState([requestId])
    }

    func removeOperationFromCollection(_ op: ApiOperation, collectionId: String) {
        let items = clientData.collections.first { $0.id == collectionId }?.items ?? []
        // The open one, when several references point at this operation.
        guard let ref = selectedRequestId.flatMap(items.reference(withId:))
                ?? items.reference(method: op.method, path: op.path) else { return }
        removeRequest(ref.id, fromCollection: collectionId)
    }

    // MARK: Drag & drop moving of requests/drafts/folders between containers

    func move(_ payload: SidebarDragPayload, toCollection collectionId: String,
              folderId: String?, beforeItemId: String?) {
        // Dropping onto itself (or into a folder it contains) is a no-op: extraction
        // would remove the destination along with the dragged subtree.
        guard payload.itemId != folderId, payload.itemId != beforeItemId,
              clientData.collections.contains(where: { $0.id == collectionId }) else { return }
        if let folderId, case .folder(let dragged)? = clientData.collections.lazy
            .compactMap({ $0.items.item(withId: payload.itemId) }).first,
           dragged.items.item(withId: folderId) != nil {
            return
        }
        guard prepareMove(of: payload.itemId, toCollection: collectionId) else { return }
        var extracted: CollectionItem?
        for index in clientData.collections.indices {
            let (items, found) = clientData.collections[index].items.extracting(payload.itemId)
            if let found {
                clientData.collections[index].items = items
                extracted = found
            }
        }
        guard let item = extracted,
              let index = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        if let folderId {
            clientData.collections[index].items = clientData.collections[index].items
                .inserting(item, intoFolder: folderId, before: beforeItemId)
        } else {
            clientData.collections[index].items = clientData.collections[index].items
                .inserting(item, before: beforeItemId)
        }
        saveClientData()
        retagOpenTabs(movedItem: item, toCollection: collectionId)
    }

    /// A request belongs to its collection's contract. Dropped on another collection,
    /// one created in the app moves with it, into the other's Overlay. A provider's
    /// can't: it is refused, rather than left pointing at a contract its new collection
    /// doesn't have (it could no longer be opened there). All or nothing for a folder.
    private func prepareMove(of itemId: String, toCollection collectionId: String) -> Bool {
        guard let owner = clientData.collections.collection(containing: itemId), owner.id != collectionId,
              let item = owner.items.item(withId: itemId) else { return true }
        let references = [item].references
        guard !references.isEmpty else { return true }
        guard let targetId = ensureSource(forCollection: collectionId) else { return false }
        var moves: [(ref: ClientData.RequestReference, operation: JSONObject)] = []
        for ref in references where ref.sourceId != targetId {
            let author = OverlayAuthor(document: readableOverlay(ref.sourceId) ?? .emptyCustomizations)
            guard !sourceDeclares(method: ref.method, path: ref.path, sourceId: ref.sourceId),
                  author.createdOperation(method: ref.method, path: ref.path) != nil,
                  let raw = operation(forRefId: ref.id)?.raw, let object = raw.objectValue,
                  !raw.serialized(pretty: false).contains("\"$ref\"") else {
                errorMessage = "\(ref.method.uppercased()) \(ref.path) is part of \(owner.name)'s contract, so it can't move to another collection. Import the contract there instead."
                return false
            }
            guard !operationExists(method: ref.method, path: ref.path, sourceId: targetId),
                  !moves.contains(where: { $0.ref.method == ref.method && $0.ref.path == ref.path }) else {
                errorMessage = "\(ref.method.uppercased()) \(ref.path) already exists in that collection."
                return false
            }
            moves.append((ref, object))
        }
        guard !moves.isEmpty else { return true }
        guard commitOverlayEdit(sourceId: targetId, { author in
            for move in moves { author.setCreatedOperation(move.operation, method: move.ref.method, path: move.ref.path) }
        }) else { return false }
        for sourceId in Set(moves.map(\.ref.sourceId)) {
            commitOverlayEdit(sourceId: sourceId) { author in
                for move in moves where move.ref.sourceId == sourceId {
                    author.removeCreatedOperation(method: move.ref.method, path: move.ref.path)
                }
            }
        }
        for index in clientData.collections.indices {
            for move in moves {
                clientData.collections[index].items = clientData.collections[index].items
                    .updatingReference(move.ref.id) { $0.sourceId = targetId }
            }
        }
        return true
    }

    /// Open tabs remember their owning collection; keep that in sync after a move.
    private func retagOpenTabs(movedItem: CollectionItem, toCollection collectionId: String) {
        let ids: Set<String>
        if case .folder(let folder) = movedItem {
            ids = Set(folder.items.requestIds)
        } else {
            ids = [movedItem.id]
        }
        openTabs = openTabs.map { tab in
            let itemId = RequestKey.draftId(tab.id) ?? tab.id
            guard ids.contains(itemId) else { return tab }
            guard case .operation(let refId, _, let method, let path) = tab.kind,
                  let ref = clientData.collections.reference(withId: refId)?.reference else {
                return RequestTab(id: tab.id, kind: tab.kind, collectionId: collectionId)
            }
            return RequestTab(id: tab.id, kind: .operation(refId: refId, sourceId: ref.sourceId, method: method, path: path),
                              collectionId: collectionId)
        }
        // The open request moved: its new collection becomes the open one.
        if let active = openTabs.first(where: { $0.id == activeTabId }), active.collectionId != selectedCollectionId {
            activateTab(active)
        }
    }

    // MARK: Sidebar expansion (model-owned so menu commands can drive it)

    func isExpanded(_ id: String) -> Bool { sidebarExpansion[id] ?? true }

    func setExpanded(_ id: String, _ value: Bool) { sidebarExpansion[id] = value }

    /// Sets `id` and every folder below it.
    func setSubtreeExpanded(_ id: String, items: [CollectionItem], _ value: Bool) {
        sidebarExpansion[id] = value
        for case .folder(let folder) in items {
            setSubtreeExpanded(folder.id, items: folder.items, value)
        }
    }

    func setAllExpanded(_ value: Bool) {
        withMotion {
            for collection in clientData.collections {
                setSubtreeExpanded(collection.id, items: collection.items, value)
            }
        }
    }

    /// The sidebar's flattened rows, rebuilt only when the collections, the
    /// expansion or the filter changed. Still reads `clientData` and the expansion,
    /// so a view calling this re-renders when they change.
    func sidebarRows(searchText: String) -> [SidebarRow] {
        _ = clientData.collections.count
        _ = sidebarExpansion.count
        if let cache = sidebarRowsCache, cache.revision == sidebarRowsRevision, cache.search == searchText {
            return cache.rows
        }
        let rows = clientData.collections.sidebarRows(searchText: searchText, isExpanded: isExpanded)
        sidebarRowsCache = (sidebarRowsRevision, searchText, rows)
        return rows
    }

    /// Whether a request that gains focus elsewhere (tab bar, shortcut) is revealed
    /// in the sidebar: its collection and folders open and the list scrolls to it.
    /// One switch, off by default: the sidebar stays as the user left it, and the
    /// target button reveals on demand.
    var sidebarAutoScroll: Bool {
        UserDefaults.standard.bool(forKey: PreferenceKey.sidebarAutoScroll)
    }

    /// The List tag of the current selection, as the sidebar reports it.
    var selectedSidebarTag: String? {
        if let draft = selectedDraftId { return RequestKey.draft(draft) }
        if let ref = selectedRequestId { return ref }
        if let folder = selectedFolderId { return "folder:" + folder }
        return selectedCollectionId.map { "collection:" + $0 }
    }

    /// Opens every collapsed collection and folder above the row `tag`, so it is
    /// shown. Returns whether anything changed.
    @discardableResult
    func revealInSidebar(_ tag: String) -> Bool {
        guard let ancestors = clientData.collections.sidebarAncestors(of: tag) else { return false }
        let closed = ancestors.filter { !isExpanded($0) }
        guard !closed.isEmpty else { return false }
        withMotion { for id in closed { sidebarExpansion[id] = true } }
        return true
    }

    /// Closes every collection but the selected one (its folders keep their state).
    func collapseOtherCollections() {
        let keep = selectedCollectionId
        withMotion {
            for collection in clientData.collections where collection.id != keep {
                sidebarExpansion[collection.id] = false
            }
        }
    }

    /// Closes everything except the path to the selected row.
    func collapseAllExceptActive() {
        withMotion {
            for collection in clientData.collections {
                setSubtreeExpanded(collection.id, items: collection.items, false)
            }
        }
        if let tag = selectedSidebarTag { revealInSidebar(tag) }
    }

    /// Asks the sidebar to scroll to the selection (opening what hides it).
    func revealActiveInSidebar() {
        if let tag = selectedSidebarTag { revealInSidebar(tag) }
        sidebarRevealTick += 1
    }

    /// Ids of every collection and folder, to drop expansion state of deleted ones.
    var containerIds: Set<String> {
        var ids = Set<String>()
        func walk(_ items: [CollectionItem]) {
            for case .folder(let folder) in items { ids.insert(folder.id); walk(folder.items) }
        }
        for collection in clientData.collections { ids.insert(collection.id); walk(collection.items) }
        return ids
    }

    // MARK: Workspace

    /// Destructive: removes every collection and its source. Confirmed by the caller.
    func resetWorkspace() {
        for case let sourceId? in clientData.collections.map(\.sourceId) {
            try? store.sources.deleteSource(sourceId)
        }
        let removed = clientData.collections
        clientData.collections = []
        saveClientData()
        reloadSources()
        for task in executionTasks.values { task.cancel() }
        executionTasks = [:]
        executingKeys = []
        openTabs = []
        activeTabId = nil
        pendingClose = nil
        draftEdits = [:]
        pendingEdits = [:]
        for collection in removed {
            forgetSecrets(ofCollection: collection)
            forgetRequestState(collection.items.requestIds)
        }
        runtimeByRequest = [:]
        authByKey = [:]
        executionByRequest = [:]
        lastStatusByRequest = [:]
        sidebarExpansion = [:]
        clearSelection()
        statusMessage = "Workspace reset"
    }
}
