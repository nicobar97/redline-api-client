import Foundation
import ContractKit

/// In-app edits: the third layer (source → Overlay → edits until saved).
extension AppModel {
    func edits(for key: String) -> RequestEdits {
        pendingEdits[key] ?? RequestEdits()
    }

    func mutateEdits(for key: String, _ mutate: (inout RequestEdits) -> Void) {
        var edits = edits(for: key)
        mutate(&edits)
        pendingEdits[key] = edits.isEmpty ? nil : edits
    }

    /// Drops unsaved edits for a request key: Overlay edits, and for drafts the
    /// working copy (persisted drafts revert; transient drafts are discarded).
    func discardEdits(for key: String) {
        pendingEdits.removeValue(forKey: key)
        if let draftId = RequestKey.draftId(key) {
            draftEdits.removeValue(forKey: draftId)
            transientDrafts.removeValue(forKey: draftId)
        }
    }

    var activeURLConflict: Bool {
        guard let op = selectedOperation else { return false }
        let edits = edits(for: currentRequestKey ?? op.id)
        guard edits.url != nil || edits.method != nil else { return false }
        return urlWorkspaceConflict(for: op, url: edits.url ?? "", method: edits.method) != nil
    }

    /// Decompose an edited URL into contract path + query + server. The server's base
    /// path (e.g. /api/v3) belongs to the server, NOT the contract path — stripping it
    /// avoids doubled-prefix paths (404) when saving.
    func urlTarget(for op: ApiOperation, url: String) -> (path: String, query: [String: String], server: String?)? {
        guard let comps = URLComponents(string: url) else { return nil }
        let basePath = URLComponents(string: effectiveServerURL ?? "")?.path ?? ""
        var path = comps.path.isEmpty ? "/" : comps.path
        var serverBase = ""
        if !basePath.isEmpty, path.hasPrefix(basePath) {
            serverBase = basePath
            path = String(path.dropFirst(basePath.count))
            if path.isEmpty { path = "/" }
        }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
        var server: String?
        if let scheme = comps.scheme, let host = comps.host {
            server = scheme + "://" + host + (comps.port.map { ":\($0)" } ?? "") + serverBase
        }
        return (path, query, server)
    }

    /// Conflict ONLY when the target is another workspace-created operation (not in the
    /// provider source). Editing against a provider operation is always allowed.
    func urlWorkspaceConflict(for op: ApiOperation, url: String, method: String? = nil) -> ApiOperation? {
        let path = url.isEmpty ? op.path : (urlTarget(for: op, url: url)?.path ?? op.path)
        return workspaceConflict(atMethod: method ?? op.method, atPath: path, excluding: op.id)
    }

    func workspaceConflict(atMethod method: String, atPath path: String, excluding id: String) -> ApiOperation? {
        guard let existing = operation(method: method, path: path), existing.id != id,
              let sourceId = selectedSourceId,
              isCreatedOperation(existing, sourceId: sourceId) else { return nil }
        return existing
    }

    func saveActiveRequest() {
        guard let key = currentRequestKey else { return }
        if RequestKey.draftId(key) != nil {
            save(key: key)
        } else {
            saveRequest(key: key, operation: selectedOperation)
        }
    }

    /// Save one request's edits into the Overlay. URL/method changes can create, re-target,
    /// or rename an operation. Conflict is detected ONLY when both source and target are
    /// workspace-created; editing against a provider operation is always allowed (you're
    /// editing your own overlay copy). On conflict: warn and offer "Open request".
    func saveRequest(key: String, operation: ApiOperation?) {
        if let draftId = RequestKey.draftId(key) {
            saveDraft(draftId)
            return
        }
        guard var op = operation, let edits = pendingEdits[key] else { return }
        let sourceId = clientData.collections.reference(withId: key)?.reference.sourceId ?? selectedSourceId ?? ""

        // Phase 1: decompose the URL edit (server/query → runtime; path/method → retarget).
        let urlParts = edits.url.flatMap { urlTarget(for: op, url: $0) }
        let targetMethod = edits.method ?? op.method
        let targetPath = urlParts?.path ?? op.path
        if let query = urlParts?.query, !query.isEmpty {
            updateRuntime(for: op) { $0.queryParameters.merge(query) { _, new in new } }
        }
        if let server = urlParts?.server, server != effectiveServerURL {
            updateRuntime(for: op) { $0.serverURL = server }
        }

        // Phase 2: method/path change → move the request.
        if targetMethod != op.method || targetPath != op.path {
            if let conflict = workspaceConflict(atMethod: targetMethod, atPath: targetPath, excluding: op.id) {
                statusMessage = "Conflicts with \(conflict.id) — open it instead"
                return
            }
            op = move(op, toMethod: targetMethod, path: targetPath, refId: key, sourceId: sourceId)
        }

        // Phase 3: params, description, summary, body.
        writeEdits(edits, of: op, sourceId: sourceId)
        pendingEdits.removeValue(forKey: key)
        statusMessage = "Saved to Overlay"
    }

    /// Moves a request to another method/path: creates the target in the Overlay when
    /// the provider source lacks it, re-attaches the reference, and prunes the old
    /// Overlay footprint (unsaved edits carry forward via `writeEdits`).
    private func move(_ op: ApiOperation, toMethod method: String, path: String,
                      refId: String, sourceId: String) -> ApiOperation {
        let oldWasCreated = isCreatedOperation(op, sourceId: sourceId)
        if !sourceDeclares(method: method, path: path, sourceId: sourceId) {
            commitOverlayEdit(sourceId: sourceId) { author in
                author.addCreatedOperation(op.raw.objectValue ?? JSONObject(), method: method, path: path,
                                           description: "Moved \(op.id) → \(method) \(path)")
            }
        }

        for index in clientData.collections.indices {
            clientData.collections[index].items = clientData.collections[index].items
                .retargetingReference(refId, toPath: path, method: method)
        }
        saveClientData()

        commitOverlayEdit(sourceId: sourceId) { author in
            if oldWasCreated {
                author.removeCreatedOperation(method: op.method, path: op.path)
            } else {
                author.removeActions(under: OverlayAuthor.operationTarget(method: op.method, path: op.path))
            }
        }

        refreshEffective()
        let moved = operation(method: method, path: path) ?? op
        selectedOperationId = moved.id
        if let tab = openTabs.first(where: { $0.id == refId }) {
            ensureTab(RequestTab(id: tab.id,
                                 kind: .operation(refId: refId, sourceId: sourceId, method: method, path: path),
                                 collectionId: tab.collectionId))
        }
        return moved
    }

    private func writeEdits(_ edits: RequestEdits, of op: ApiOperation, sourceId: String) {
        let target = OverlayAuthor.operationTarget(method: op.method, path: op.path)
        commitOverlayEdit(sourceId: sourceId) { author in
            var update = JSONObject()
            if let description = edits.description { update.set("description", .string(description)) }
            if let summary = edits.summary { update.set("summary", .string(summary)) }
            if !update.isEmpty {
                author.setUpdate(target: target, value: .object(update), description: "Edited \(op.id)")
            }
            for (paramKey, value) in edits.parameterValues {
                let parts = paramKey.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let paramTarget = OverlayAuthor.parameterTarget(method: op.method, path: op.path,
                                                                parameterName: parts[1], location: parts[0])
                if value.isEmpty {
                    // Clearing restores the provider's example.
                    author.removeUpdateKey("example", target: paramTarget)
                } else {
                    author.setUpdate(target: paramTarget, value: ["example": .string(value)],
                                     description: "Example for \(paramKey) of \(op.id)")
                }
            }
            // New query/header parameters append via Overlay array concatenation.
            for (location, added) in [("query", edits.addedQuery), ("header", edits.addedHeaders)] where !added.isEmpty {
                let params: [JSONValue] = added.sorted { $0.key < $1.key }.map { name, value in
                    ["name": .string(name), "in": .string(location), "schema": ["type": "string"], "example": .string(value)]
                }
                author.setUpdate(target: target + ".parameters", value: .array(params),
                                 description: "Added \(location) parameters to \(op.id)")
            }
            if let body = edits.body {
                let media = edits.bodyMediaType ?? op.requestBody?.content.first?.mediaType ?? "application/json"
                let exampleValue = (try? JSONValue.parse(body)) ?? .string(body)
                author.setUpdate(target: target + "['requestBody']['content']['\(media)']",
                                 value: ["example": exampleValue], description: "Body example for \(op.id)")
            }
        }
    }
}
