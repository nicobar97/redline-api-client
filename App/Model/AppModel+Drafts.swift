import Foundation
import ContractKit

/// Draft requests: workspace-owned, Postman-style free-form requests (client data only).
///
/// A draft is either *transient* (not yet saved into a collection) or *persisted*.
/// Edits to a persisted draft go into a working copy (`draftEdits`) until saved, so
/// closing without saving reverts exactly that draft and nothing else.
extension AppModel {
    /// The draft as the editor should show it: working copy first, then the saved one.
    func workingDraft(_ id: String) -> ClientData.DraftRequest? {
        transientDrafts[id] ?? draftEdits[id] ?? clientData.collections.draft(withId: id)
    }

    var currentDraft: ClientData.DraftRequest? {
        selectedDraftId.flatMap(workingDraft)
    }

    func openDraft(_ id: String, collectionId: String) {
        if !collectionId.isEmpty, collectionId != selectedCollectionId { selectCollection(collectionId) }
        selectedOperationId = nil
        selectedRequestId = nil
        selectedDraftId = id
        ensureTab(RequestTab(id: RequestKey.draft(id), kind: .draft(id), collectionId: collectionId))
    }

    func beginEmptyRequest() {
        openTransientDraft(ClientData.DraftRequest(name: "New Request"))
    }

    func openTransientDraft(_ draft: ClientData.DraftRequest) {
        transientDrafts[draft.id] = draft
        selectedOperationId = nil
        selectedRequestId = nil
        selectedDraftId = draft.id
        ensureTab(RequestTab(id: RequestKey.draft(draft.id), kind: .draft(draft.id),
                             collectionId: selectedCollectionId ?? ""))
    }

    func updateDraft(_ id: String, _ mutate: (inout ClientData.DraftRequest) -> Void) {
        if var draft = transientDrafts[id] {
            mutate(&draft)
            transientDrafts[id] = draft
            return
        }
        guard let saved = clientData.collections.draft(withId: id) else { return }
        var working = draftEdits[id] ?? saved
        mutate(&working)
        draftEdits[id] = working == saved ? nil : working
    }

    func saveDraft(_ id: String) {
        if transientDrafts[id] != nil {
            draftSaveRequest = DraftSaveRequest(id: id)
            return
        }
        guard let working = draftEdits.removeValue(forKey: id) else { return }
        for index in clientData.collections.indices {
            clientData.collections[index].items = clientData.collections[index].items.updatingDraft(id) { $0 = working }
        }
        saveClientData()
        statusMessage = "Draft saved"
    }

    func saveTransientDraft(_ id: String, toCollection collectionId: String, folderId: String?) {
        guard let draft = transientDrafts.removeValue(forKey: id),
              clientData.collections.contains(where: { $0.id == collectionId }) else { return }
        updateCollection(collectionId) { collection in
            if let folderId {
                collection.items = collection.items.inserting(.draft(draft), intoFolder: folderId)
            } else {
                collection.items.append(.draft(draft))
            }
        }
        draftSaveRequest = nil
        selectCollection(collectionId)
        selectedDraftId = id
        ensureTab(RequestTab(id: RequestKey.draft(id), kind: .draft(id), collectionId: collectionId))
        statusMessage = "Request saved to collection"
        if let closing = pendingCloseAfterTransientSave {
            pendingCloseAfterTransientSave = nil
            performClose(closing)
        }
    }

    func cancelTransientDraftSave() {
        draftSaveRequest = nil
        pendingCloseAfterTransientSave = nil
    }

    func duplicateDraft(_ id: String, collectionId: String) {
        guard let original = workingDraft(id) else { return }
        var copy = original
        copy.id = UUID().uuidString
        copy.name = "Copy of \(original.name)"
        updateCollection(collectionId) { $0.items.append(.draft(copy)) }
        openDraft(copy.id, collectionId: collectionId)
    }

    func removeDraft(_ id: String, collectionId: String) {
        updateCollection(collectionId) { $0.items = $0.items.removing(id) }
        closeTabs(forItems: [id])
        draftEdits.removeValue(forKey: id)
        forgetRequestState([id])
        if selectedDraftId == id { selectedDraftId = nil }
    }
}
