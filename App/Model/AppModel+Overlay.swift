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
    func commitOverlayEdit(sourceId: String, _ mutate: (inout OverlayAuthor) -> Void) {
        var author = OverlayAuthor(document: (try? store.loadOverlay(sourceId: sourceId)) ?? .emptyCustomizations)
        mutate(&author)
        do {
            try store.saveOverlay(author.document, sourceId: sourceId)
            if sourceId == selectedSourceId {
                overlay = author.document
                refreshEffective()
            }
        } catch {
            errorMessage = "Could not save customization: \(error)"
        }
    }

    /// The operation a request reference points at, projected from its own source.
    func operation(forRefId refId: String) -> ApiOperation? {
        guard let (_, ref) = clientData.collections.reference(withId: refId) else { return nil }
        if ref.sourceId == selectedSourceId {
            return operation(method: ref.method, path: ref.path)
        }
        guard let (doc, _) = try? store.effectiveDocument(sourceId: ref.sourceId),
              let projection = try? Projector.project(doc) else { return nil }
        return projection.operations.first { $0.method == ref.method.uppercased() && $0.path == ref.path }
    }

    /// True when the operation exists only via the Overlay (the provider source has no
    /// such method+path). This is the "not belonging to the main OpenAPI" case.
    func isCreatedOperation(_ op: ApiOperation, sourceId: String) -> Bool {
        !sourceDeclares(method: op.method, path: op.path, sourceId: sourceId)
    }

    func sourceDeclares(method: String, path: String, sourceId: String) -> Bool {
        snapshotValue(sourceId: sourceId)?.value(atKeyPath: ["paths", path, method.lowercased()]) != nil
    }

    /// Restore an operation to the provider's original: drop every Overlay action
    /// under its target (description, summary, parameter examples, body), remove it
    /// from the `$.paths` merge if the workspace created it, and drop unsaved edits.
    func resetOperationCustomizations(_ op: ApiOperation, requestKey: String?) {
        commitOverlayEdit { author in
            author.removeActions(under: OverlayAuthor.operationTarget(method: op.method, path: op.path))
            author.removeCreatedOperation(method: op.method, path: op.path)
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
        guard let target = (requested?.sourceId != nil ? requested : nil)
                ?? clientData.collections.first(where: { $0.sourceId != nil }) else {
            errorMessage = "Import an OpenAPI document before adding an operation to the Overlay."
            return
        }
        pendingCreation = RequestCreation(
            collectionId: target.id,
            folderId: target.id == requested?.id ? folderId : nil,
            method: "GET", path: "/new-request", summary: "New request", copyOf: nil)
    }

    func beginDuplicate(op: ApiOperation, collectionId: String) {
        pendingCreation = RequestCreation(
            collectionId: collectionId, folderId: nil, method: op.method,
            path: op.path + "-copy", summary: "Copy of \(op.summary ?? op.id)", copyOf: op)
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
        commitOverlayEdit(sourceId: sourceId) { author in
            var opObject = creation.copyOf?.raw.objectValue ?? JSONObject()
            opObject.set("summary", .string(creation.summary))
            if creation.copyOf == nil {
                opObject.set("responses", ["200": ["description": "OK"]])
            }
            author.addCreatedOperation(opObject, method: method, path: path,
                                       description: "Created request \(method) \(path)")
        }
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

// MARK: - OverlayAuthor helpers used by the app's editing flows

extension OverlayAuthor {
    /// Workspace-created operations are merged into `$.paths`: Overlay `update` only
    /// merges into MATCHED nodes, so targeting the absent operation directly would
    /// be a silent no-op (orphan). `$.paths` exists, and object merge adds the entry.
    mutating func addCreatedOperation(_ operation: JSONObject, method: String, path: String, description: String) {
        var op = operation
        op.set("operationId", .string("redline-\(UUID().uuidString.prefix(8))"))
        op.set("x-redline-created", .bool(true))
        setUpdate(target: "$.paths",
                  value: .object(JSONObject([(path, .object(JSONObject([(method.lowercased(), .object(op))])))])),
                  description: description)
    }

    /// Prunes one workspace-created method/path from the `$.paths` merge action,
    /// dropping empty path items and the action itself when it becomes empty.
    mutating func removeCreatedOperation(method: String, path: String) {
        guard let i = document.actions.firstIndex(where: { $0.target == "$.paths" }),
              var paths = document.actions[i].update?.objectValue,
              var pathItem = paths[path]?.objectValue else { return }
        pathItem.remove(method.lowercased())
        if pathItem.isEmpty { paths.remove(path) } else { paths.set(path, .object(pathItem)) }
        if paths.isEmpty {
            document.actions.remove(at: i)
        } else {
            document.actions[i].update = .object(paths)
        }
    }

    /// Removes every action whose target is `target` or below it.
    mutating func removeActions(under target: String) {
        document.actions.removeAll { $0.target.hasPrefix(target) }
    }

    /// Removes one key from the object `update` of the action at `target`,
    /// dropping the action when nothing is left.
    mutating func removeUpdateKey(_ key: String, target: String) {
        guard let i = document.actions.firstIndex(where: { $0.target == target }),
              var update = document.actions[i].update?.objectValue else { return }
        update.remove(key)
        if update.isEmpty {
            document.actions.remove(at: i)
        } else {
            document.actions[i].update = .object(update)
        }
    }
}
