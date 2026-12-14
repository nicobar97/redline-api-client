import Foundation
import ContractKit

/// Open-request tabs: opening, activation, titles, and closing with unsaved-edit prompts.
extension AppModel {
    /// Open an operation even if no request reference points at it yet: find or
    /// create a reference in the collection, then open it.
    func openOperation(_ op: ApiOperation, collectionId: String) {
        let items = clientData.collections.first { $0.id == collectionId }?.items ?? []
        if let ref = items.reference(method: op.method, path: op.path) {
            openRequest(ref, collectionId: collectionId)
            return
        }
        let ref = ClientData.RequestReference(sourceId: selectedSourceId ?? "",
                                              method: op.method, path: op.path,
                                              operationId: op.operationId, displayName: op.summary)
        updateCollection(collectionId) { $0.items.append(.request(ref)) }
        openRequest(ref, collectionId: collectionId)
    }

    func openRequest(_ ref: ClientData.RequestReference, collectionId: String? = nil) {
        let owner = collectionId ?? clientData.collections.first(where: { $0.sourceId == ref.sourceId })?.id
        if let owner, owner != selectedCollectionId {
            selectCollection(owner)
        }
        selectedDraftId = nil
        selectedRequestId = ref.id
        selectedOperationId = "\(ref.method.uppercased()) \(ref.path)"
        ensureTab(RequestTab(id: ref.id,
                             kind: .operation(refId: ref.id, sourceId: ref.sourceId,
                                              method: ref.method.uppercased(), path: ref.path),
                             collectionId: owner ?? ""))
    }

    func ensureTab(_ tab: RequestTab) {
        if let i = openTabs.firstIndex(where: { $0.id == tab.id }) {
            openTabs[i] = tab // refresh kind/title after retargets
        } else {
            openTabs.append(tab)
        }
        activeTabId = tab.id
    }

    func activateTab(_ tab: RequestTab) {
        switch tab.kind {
        case .operation(let refId, let sourceId, _, _):
            let owner = clientData.collections.first { $0.id == tab.collectionId && $0.items.reference(withId: refId) != nil }
                ?? clientData.collections.first { $0.sourceId == sourceId && $0.items.reference(withId: refId) != nil }
            if let owner, let ref = owner.items.reference(withId: refId) {
                openRequest(ref, collectionId: owner.id)
            }
        case .draft(let id):
            openDraft(id, collectionId: tab.collectionId)
        }
    }

    func tabTitle(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(let refId, _, _, let path):
            let ref = clientData.collections.first { $0.id == tab.collectionId }?.items.reference(withId: refId)
            return ref?.displayName ?? ref?.path ?? path
        case .draft(let id):
            return workingDraft(id)?.name ?? "Draft"
        }
    }

    func tabMethod(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(_, _, let method, _): return method
        case .draft(let id): return workingDraft(id)?.method ?? "GET"
        }
    }

    // MARK: Dirty state

    func isDirty(_ key: String) -> Bool {
        if pendingEdits[key] != nil { return true }
        guard let draftId = RequestKey.draftId(key) else { return false }
        return transientDrafts[draftId] != nil || draftEdits[draftId] != nil
    }

    var activeIsDirty: Bool {
        currentRequestKey.map(isDirty) ?? false
    }

    /// Saves whatever the request behind `key` holds: Overlay edits or a draft.
    func save(key: String) {
        if let draftId = RequestKey.draftId(key) {
            saveDraft(draftId)
        } else {
            saveRequest(key: key, operation: operation(forRefId: key))
        }
    }

    // MARK: Closing

    /// Returns false when a confirmation is required (unsaved edits).
    @discardableResult
    func requestCloseTab(_ id: String) -> Bool {
        if isDirty(id) {
            pendingClose = .single(id)
            return false
        }
        performClose([id])
        return true
    }

    func requestCloseOthers(_ id: String) {
        let others = openTabs.map(\.id).filter { $0 != id }
        if others.contains(where: isDirty) {
            pendingClose = .others(id)
        } else {
            performClose(others)
        }
    }

    func requestCloseAll() {
        let all = openTabs.map(\.id)
        if all.contains(where: isDirty) {
            pendingClose = .all
        } else {
            performClose(all)
        }
    }

    func resolvePendingClose(save shouldSave: Bool) {
        guard let pending = pendingClose else { return }
        pendingClose = nil
        let ids: [String]
        switch pending {
        case .single(let id): ids = [id]
        case .others(let id): ids = openTabs.map(\.id).filter { $0 != id }
        case .all: ids = openTabs.map(\.id)
        }
        if shouldSave {
            // A transient draft needs a destination first: save everything else, ask
            // where the draft goes, and finish closing once it is saved.
            if let transientKey = ids.first(where: { RequestKey.draftId($0).map { transientDrafts[$0] != nil } ?? false }) {
                for id in ids where id != transientKey { save(key: id) }
                pendingCloseAfterTransientSave = ids
                draftSaveRequest = RequestKey.draftId(transientKey).map(DraftSaveRequest.init)
                return
            }
            for id in ids { save(key: id) }
        } else {
            // Discard only the closing tabs' in-memory edits; other dirty tabs keep theirs.
            for id in ids { discardEdits(for: id) }
        }
        performClose(ids)
    }

    /// Closes tabs and releases everything held for them: unsaved edits, the last
    /// response (bodies can be large), in-flight sends, and session runtime/auth
    /// values once no other open tab uses the same operation.
    func performClose(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let closing = Set(ids)
        let closingActive = activeTabId.map(closing.contains) ?? false
        let closedIndex = openTabs.firstIndex { $0.id == activeTabId } ?? 0
        let closedTabs = openTabs.filter { closing.contains($0.id) }
        let remaining = openTabs.filter { !closing.contains($0.id) }
        openTabs = remaining

        for id in ids {
            discardEdits(for: id)
            cancelExecution(for: id)
            executionByRequest.removeValue(forKey: id)
            if let draftId = RequestKey.draftId(id) {
                if draftSaveRequest?.id == draftId { draftSaveRequest = nil }
                if selectedDraftId == draftId { selectedDraftId = nil }
                authByKey.removeValue(forKey: id)
            }
        }
        let stillOpenOperations = Set(remaining.compactMap(\.operationId))
        for operationId in closedTabs.compactMap(\.operationId) where !stillOpenOperations.contains(operationId) {
            runtimeByOperation.removeValue(forKey: operationId)
            authByKey.removeValue(forKey: operationId)
        }

        guard closingActive else { return }
        if remaining.isEmpty {
            activeTabId = nil
            selectedOperationId = nil
            selectedDraftId = nil
            selectedRequestId = nil
        } else {
            activateTab(remaining[min(closedIndex, remaining.count - 1)])
        }
    }

    /// Closes (without prompting) any open tab showing one of `itemIds` — used when
    /// the reference or draft itself is being deleted, so its edits have nowhere to go.
    func closeTabs(forItems itemIds: [String]) {
        let items = Set(itemIds)
        performClose(openTabs.filter { items.contains(RequestKey.draftId($0.id) ?? $0.id) }.map(\.id))
    }

    /// Drops per-request bookkeeping for references/drafts that no longer exist.
    func forgetRequestState(_ itemIds: [String]) {
        for id in itemIds {
            lastStatusByOperation.removeValue(forKey: RequestKey.draft(id))
            if selectedRequestId == id { selectedRequestId = nil; selectedOperationId = nil }
        }
    }
}
