import Foundation
import ContractKit

/// One-time, idempotent migration to "every request is an OpenAPI operation":
/// collections created in the app get an empty OpenAPI source, and legacy drafts
/// become Overlay-created operations at the same position, reusing their id (so
/// open-tab identity and Keychain auth follow them).
///
/// Never discards data: `workspace.json` is backed up first, and a draft whose
/// method + path already exists in its collection stays a draft (and is reported).
extension AppModel {
    func migrateToUnifiedRequests() {
        let needsSource = clientData.collections.contains { $0.sourceId == nil }
        let hasDrafts = clientData.collections.contains { !$0.items.draftIds.isEmpty }
        guard needsSource || hasDrafts else { return }
        guard backUpClientData(suffix: "pre-unified-requests") else { return }

        var kept: [String] = []
        for index in clientData.collections.indices {
            if clientData.collections[index].sourceId == nil {
                guard let sourceId = createWorkspaceSource(named: clientData.collections[index].name) else { continue }
                clientData.collections[index].sourceId = sourceId
            }
            guard let sourceId = clientData.collections[index].sourceId else { continue }
            clientData.collections[index].items = convertingDrafts(in: clientData.collections[index].items,
                                                                   sourceId: sourceId, kept: &kept)
        }
        saveClientData()
        if !kept.isEmpty {
            statusMessage = "Kept \(kept.count) draft(s) unconverted (same method and path as another request): "
                + kept.joined(separator: ", ")
        }
    }

    private func convertingDrafts(in items: [CollectionItem], sourceId: String, kept: inout [String]) -> [CollectionItem] {
        items.map { item in
            switch item {
            case .folder(var folder):
                folder.items = convertingDrafts(in: folder.items, sourceId: sourceId, kept: &kept)
                return .folder(folder)
            case .draft(let draft):
                let converted = OperationDraftConverter.convert(name: draft.name, method: draft.method, url: draft.url,
                                                                headers: draft.headers, body: draft.body)
                // An earlier run wrote the operation but not workspace.json: adopt it.
                if isUnreferencedCreatedOperation(method: converted.method, path: converted.path, sourceId: sourceId) {
                    copyDraftAuth(draftId: draft.id)
                    return .request(ClientData.RequestReference(id: draft.id, sourceId: sourceId, method: converted.method,
                                                                path: converted.path, displayName: draft.name))
                }
                guard !operationExists(method: converted.method, path: converted.path, sourceId: sourceId),
                      let ref = addCreatedRequest(converted, name: draft.name, sourceId: sourceId, refId: draft.id) else {
                    kept.append(draft.name)
                    return item
                }
                copyDraftAuth(draftId: draft.id)
                return .request(ref)
            default:
                return item
            }
        }
    }

    /// Auth set on the draft's Auth tab applied on top of its headers, so it wins
    /// over an Authorization header the converter carried over. Copied, not moved:
    /// the legacy entry stays so restoring the workspace backup is a full rollback.
    private func copyDraftAuth(draftId: String) {
        let legacy = SecretAccount.auth(RequestKey.draft(draftId))
        guard let stored = secrets.read(account: legacy), !stored.isEmpty else { return }
        secrets.save(stored, account: SecretAccount.auth(draftId))
        authByKey.removeValue(forKey: draftId)
    }

    private func isUnreferencedCreatedOperation(method: String, path: String, sourceId: String) -> Bool {
        let overlay = OverlayAuthor(document: (try? store.loadOverlay(sourceId: sourceId)) ?? .emptyCustomizations)
        guard overlay.createdOperation(method: method, path: path) != nil else { return false }
        return !clientData.collections.contains { collection in
            collection.sourceId == sourceId && collection.items.reference(method: method, path: path) != nil
        }
    }

    /// Copies `workspace.json` aside once per migration kind (never overwrites).
    /// Returns false when a backup was needed but could not be written: the
    /// migration then doesn't run.
    private func backUpClientData(suffix: String) -> Bool {
        let file = store.directory.appendingPathComponent("workspace.json")
        let backup = store.directory.appendingPathComponent("workspace.\(suffix).json")
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path), !fm.fileExists(atPath: backup.path) else { return true }
        do {
            try fm.copyItem(at: file, to: backup)
            return true
        } catch {
            errorMessage = "Could not back up the workspace before migrating: \(error)"
            return false
        }
    }
}

extension Array where Element == CollectionItem {
    /// Ids of every draft in this tree.
    var draftIds: [String] {
        flatMap { item -> [String] in
            switch item {
            case .draft(let draft): return [draft.id]
            case .folder(let folder): return folder.items.draftIds
            default: return []
            }
        }
    }
}
