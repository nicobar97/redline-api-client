import Foundation
import ContractKit

/// Overlay-backed editing (per-collection; brief §7/§8): every contract
/// customization compiles into Overlay actions on the collection's source.
extension AppModel {
    func commitOverlayEdit(_ mutate: (inout OverlayAuthor) -> Void) {
        guard let sourceId = selectedSourceId else {
            errorMessage = "Select a collection with a source first"
            return
        }
        commitOverlayEdit(sourceId: sourceId, mutate)
    }

    /// Source-scoped commit so saves work for any collection, not just the open one.
    /// Returns false (and reports) when the Overlay could not be written.
    @discardableResult
    func commitOverlayEdit(sourceId: String, _ mutate: (inout OverlayAuthor) -> Void) -> Bool {
        guard let current = readableOverlay(sourceId) else { return false }
        var author = OverlayAuthor(document: current)
        mutate(&author)
        do {
            try store.saveOverlay(author.document, sourceId: sourceId)
            if sourceId == selectedSourceId {
                overlay = author.document
                refreshEffective()
            }
            return true
        } catch {
            errorMessage = "Could not save customization: \(error)"
            return false
        }
    }

    /// A source's Overlay. One that can't be read is set aside (and reported) before an
    /// empty one is used: the next edit used to replace it, customizations and all. Nil
    /// when it can't be set aside, so nothing gets written over it.
    func readableOverlay(_ sourceId: String) -> OverlayDocument? {
        do {
            return try store.loadOverlay(sourceId: sourceId)
        } catch {
            do {
                let file = try store.moveOverlayAside(sourceId: sourceId)
                errorMessage = "This collection's customizations couldn't be read. The file was kept: \(file?.path ?? "")\n\n\(error)"
                return .emptyCustomizations
            } catch {
                errorMessage = "This collection's customizations can't be read or replaced: \(error)"
                return nil
            }
        }
    }

    /// The operation a request reference points at, projected from its own source.
    func operation(forRefId refId: String) -> ApiOperation? {
        guard let (_, ref) = clientData.collections.reference(withId: refId) else { return nil }
        if ref.sourceId == selectedSourceId {
            return operation(method: ref.method, path: ref.path)
        }
        guard let doc = effectiveDocument(sourceId: ref.sourceId),
              let projection = try? Projector.project(doc) else { return nil }
        return projection.operations.first { $0.method == ref.method.uppercased() && $0.path == ref.path }
    }

    /// True when the operation exists only via the Overlay (the provider source has no
    /// such method+path). This is the "not belonging to the main OpenAPI" case.
    func isCreatedOperation(_ op: ApiOperation, sourceId: String) -> Bool {
        !sourceDeclares(method: op.method, path: op.path, sourceId: sourceId)
    }

    func sourceDeclares(method: String, path: String, sourceId: String) -> Bool {
        snapshotValue(sourceId: sourceId)?.value(atKeyPath: OperationLocation.keyPath(method: method, path: path)) != nil
    }

    /// True when the provider's own document gives the operation a request body
    /// (so removing the body restores that one instead of leaving none).
    func sourceDeclaresBody(_ op: ApiOperation, sourceId: String) -> Bool {
        snapshotValue(sourceId: sourceId)?.value(atKeyPath: OperationLocation.keyPath(method: op.method, path: op.path) + ["requestBody"]) != nil
    }

    /// Restore an operation to the provider's original: drop every Overlay action
    /// under its target (description, summary, parameter examples, body) and drop
    /// unsaved edits. A workspace-created operation has no original and is kept —
    /// removing it is "Remove from Collection".
    func resetOperationCustomizations(_ op: ApiOperation, requestKey: String?) {
        commitOverlayEdit { author in
            author.removeActions(under: OverlayAuthor.operationTarget(method: op.method, path: op.path))
        }
        if let requestKey { discardEdits(for: requestKey) }
        statusMessage = "Restored the provider's original operation"
    }

    // MARK: Base URL (servers) — customized the OpenAPI way, via Overlay

    /// The effective first server URL, resolved for display (relative servers
    /// resolve against the source's remote URL).
    var effectiveServerURL: String? {
        guard let raw = projection?.servers.first?["url"]?.stringValue else { return nil }
        return RequestBuilder.resolveServerURL(raw, variables: activeVariables,
                                               relativeTo: currentSource?.remoteURL) ?? raw
    }

    var isBaseURLCustomized: Bool {
        overlay.actions.contains { action in
            action.target == "$.servers[0].url" || action.target == "$.servers"
                || (action.target == "$" && action.update?["servers"] != nil)
        }
    }

    /// Persist a base-URL override as an Overlay customization of `servers` —
    /// it survives sync, appears in customized exports, and never touches the source.
    func setBaseURL(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let hasServers = projection?.servers.isEmpty == false
        commitOverlayEdit { author in
            if hasServers {
                author.setUpdate(target: "$.servers[0].url", value: .string(trimmed),
                                 description: "Base URL override")
            } else {
                author.setUpdate(target: "$", value: ["servers": .array([["url": .string(trimmed)]])],
                                 description: "Base URL override (added servers)")
            }
        }
    }

    /// Remove base-URL customizations, restoring the provider's servers.
    func resetBaseURL() {
        commitOverlayEdit { author in
            author.clearCustomizations(target: "$.servers[0].url")
            author.clearCustomizations(target: "$.servers")
            // If servers were added via a root update, drop just that key.
            author.removeUpdateKey("servers", target: "$")
        }
    }

    // MARK: Overlay action repair (Diagnostics ▸ Fix)

    func overlayAction(at index: Int) -> OverlayDocument.Action? {
        overlay.actions.indices.contains(index) ? overlay.actions[index] : nil
    }

    /// How many nodes a target matches in the current source (live retarget preview).
    func matchCount(forTarget target: String) -> Int {
        guard let sourceId = selectedSourceId,
              let value = snapshotValue(sourceId: sourceId),
              let query = try? JSONPathQuery.parse(target) else { return 0 }
        return query.evaluate(on: value).count
    }

    func deleteOverlayAction(at index: Int) {
        commitOverlayEdit { author in
            guard author.document.actions.indices.contains(index) else { return }
            author.document.actions.remove(at: index)
        }
        fixingAction = nil
        statusMessage = "Overlay action removed"
    }

    func retargetOverlayAction(at index: Int, to target: String) {
        commitOverlayEdit { author in
            guard author.document.actions.indices.contains(index) else { return }
            author.document.actions[index].target = target
        }
        statusMessage = "Overlay action retargeted"
    }

    func setOverlayActionUpdate(at index: Int, jsonText: String) -> Bool {
        guard let value = try? JSONValue.parse(jsonText) else { return false }
        commitOverlayEdit { author in
            guard author.document.actions.indices.contains(index) else { return }
            author.document.actions[index].update = value
        }
        statusMessage = "Overlay action updated"
        return true
    }

    // MARK: Creating / duplicating requests (written into the Overlay immediately)

    func beginNewRequest(collectionId: String?, folderId: String? = nil) {
        let requested = collectionId.flatMap { id in clientData.collections.first { $0.id == id } }
        guard let targetId = requested?.id ?? collectionForNewRequests(),
              let sourceId = ensureSource(forCollection: targetId) else { return }
        pendingCreation = RequestCreation(
            collectionId: targetId,
            folderId: targetId == requested?.id ? folderId : nil,
            method: "GET", path: uniquePath("/new-request", method: "GET", sourceId: sourceId),
            summary: "New request", copyOf: nil)
    }

    func beginDuplicate(op: ApiOperation, collectionId: String) {
        pendingCreation = RequestCreation(
            collectionId: collectionId, folderId: nil, method: op.method,
            path: clientData.collections.first { $0.id == collectionId }?.sourceId
                .map { uniquePath(op.path + "-copy", method: op.method, sourceId: $0) } ?? op.path + "-copy",
            summary: "Copy of \(op.summary ?? op.id)", copyOf: op)
    }

    /// Creates the operation in the OpenAPI Overlay (so it survives sync and appears
    /// in exports), then adds a request reference and opens it in the normal editor.
    func confirmCreation(_ creation: RequestCreation) {
        guard let collection = clientData.collections.first(where: { $0.id == creation.collectionId }),
              let sourceId = collection.sourceId else {
            errorMessage = "This collection has no OpenAPI source to add the request to"
            return
        }
        let path = creation.path.hasPrefix("/") ? creation.path : "/" + creation.path
        let method = creation.method.uppercased()
        // Never overwrite: a second GET /x would otherwise replace the first one.
        guard !operationExists(method: method, path: path, sourceId: sourceId) else {
            if creation.copyOf == nil, collection.items.reference(method: method, path: path) == nil {
                pendingCreation = nil
                reattach(method: method, path: path, collectionId: collection.id, folderId: creation.folderId)
            } else {
                errorMessage = "\(method) \(path) already exists in this collection. Choose another path."
            }
            return
        }
        let saved = commitOverlayEdit(sourceId: sourceId) { author in
            var opObject = creation.copyOf?.raw.objectValue ?? JSONObject()
            opObject.set("summary", .string(creation.summary))
            opObject.remove("operationId")
            if creation.copyOf == nil {
                opObject.set("responses", ["200": ["description": "OK"]])
            }
            author.setCreatedOperation(opObject, method: method, path: path)
        }
        guard saved else { return }
        let ref = ClientData.RequestReference(sourceId: sourceId, method: method, path: path,
                                              operationId: nil, displayName: creation.summary)
        updateCollection(collection.id) { collection in
            if let folderId = creation.folderId {
                collection.items = collection.items.inserting(.request(ref), intoFolder: folderId)
            } else {
                collection.items.append(.request(ref))
            }
        }
        pendingCreation = nil
        openRequest(ref, collectionId: collection.id)
        statusMessage = "Request added to the Overlay"
    }
}
