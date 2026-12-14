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
        }
    }

    var activeURLConflict: Bool {
        guard let op = selectedOperation else { return false }
        let edits = edits(for: currentRequestKey ?? op.id)
        guard edits.url != nil || edits.method != nil else { return false }
        return urlWorkspaceConflict(for: op, url: edits.url ?? "", method: edits.method) != nil
    }

    /// The server URL a request currently uses, unresolved: the unsaved server edit,
    /// then a session override, then the operation's own (or inherited) server.
    func currentServerRaw(for op: ApiOperation) -> String? {
        switch edits(for: currentRequestKey ?? op.id).server {
        case .set(let url): return url
        case .useDocumentDefault: return projection?.servers.first?["url"]?.stringValue
        case nil: return runtime(for: op).serverURL ?? op.servers.first?["url"]?.stringValue
        }
    }

    /// Decompose an edited URL into contract path + query + server. `server` is nil
    /// when the URL still starts with the request's current server (raw or resolved),
    /// so `{{host}}` placeholders are never replaced by their resolved value. The
    /// server's base path (e.g. /api/v3) belongs to the server, not the contract path.
    /// A path that only differs by substituted parameter values keeps the template.
    func urlTarget(for op: ApiOperation, url: String) -> (path: String, query: [String: String], server: String?)? {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let raw = Self.trimmingSlashes(currentServerRaw(for: op) ?? "")
        let resolved = Self.trimmingSlashes(RequestBuilder.resolveServerURL(raw, variables: activeVariables,
                                                                            relativeTo: currentSource?.remoteURL) ?? raw)
        var server: String?
        var rest: String
        if let match = Self.serverPrefix(of: text, candidates: [resolved, raw]) {
            rest = String(text.dropFirst(match.count))
        } else {
            let parts = RequestURLParts.parse(text)
            server = parts.server
            rest = String(text.dropFirst(parts.server?.count ?? 0))
            let basePath = URLComponents(string: resolved)?.path ?? ""
            if let host = server, basePath.count > 1, rest.hasPrefix(basePath) {
                server = host + basePath
                rest = String(rest.dropFirst(basePath.count))
            }
        }
        let parts = RequestURLParts.parse(rest.hasPrefix("/") || rest.hasPrefix("?") ? rest : "/" + rest)
        var path = parts.path
        let preview = previewURL(for: op, includeURLEdit: false)
        if let match = Self.serverPrefix(of: preview, candidates: [resolved, raw]),
           RequestURLParts.parse(String(preview.dropFirst(match.count))).path == path {
            path = op.path
        }
        var query: [String: String] = [:]
        for item in parts.query { query[item.name] = item.value }
        return (path, query, server)
    }

    private static func trimmingSlashes(_ s: String) -> String {
        var s = s.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// The longest candidate `text` starts with at a URL boundary.
    private static func serverPrefix(of text: String, candidates: [String]) -> String? {
        candidates.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.first { candidate in
            guard text.hasPrefix(candidate) else { return false }
            let next = text.dropFirst(candidate.count).first
            return next == nil || next == "/" || next == "?" || next == "#"
        }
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

    /// Save one request's edits into the Overlay — the same path for imported and
    /// created requests. Header, query, server and body edits become an
    /// `OperationPatch`; URL/method changes can re-target or rename the operation.
    /// Conflict is detected ONLY when the target is another workspace-created
    /// operation; on conflict: warn and offer "Open request".
    func saveRequest(key: String, operation: ApiOperation?) {
        if let draftId = RequestKey.draftId(key) {
            saveDraft(draftId)
            return
        }
        guard var op = operation, let edits = pendingEdits[key] else { return }
        let sourceId = clientData.collections.reference(withId: key)?.reference.sourceId ?? selectedSourceId ?? ""

        // Phase 1: decompose the URL edit (server/query → Overlay; path/method → retarget).
        let urlParts = edits.url.flatMap { urlTarget(for: op, url: $0) }
        let targetMethod = edits.method ?? op.method
        let targetPath = urlParts?.path ?? op.path
        var patch = patch(from: edits, of: op)
        if let server = urlParts?.server, patch.server == nil {
            patch.server = .set(server)
        }
        // The URL bar shows values with {{variables}} resolved. A query value that is
        // still what its raw value resolves to keeps the raw text, so a resolved
        // secret is never written into the Overlay (rule 8).
        let runtimeQuery = runtime(for: op).queryParameters
        for (name, value) in urlParts?.query ?? [:] {
            let declared = op.parameters.first { $0.location == "query" && $0.name == name }?.example?.stringValue
            let raw = edits.parameterValues["query:\(name)"] ?? edits.addedQuery[name] ?? runtimeQuery[name] ?? declared
            let toSave = raw.flatMap { RequestBuilder.substitute($0, variables: activeVariables) == value ? $0 : nil } ?? value
            if toSave == declared { continue }
            patch.addedParameters[.init(location: "query", name: name)] = toSave
        }

        // Phase 2: method/path change → move the request.
        if targetMethod != op.method || targetPath != op.path {
            if let conflict = workspaceConflict(atMethod: targetMethod, atPath: targetPath, excluding: op.id) {
                statusMessage = "Conflicts with \(conflict.id) — open it instead"
                return
            }
            op = move(op, toMethod: targetMethod, path: targetPath, refId: key, sourceId: sourceId)
        }

        // Phase 3: everything else, against the (possibly moved) operation.
        let effective = op.raw.objectValue ?? JSONObject()
        let source = snapshotValue(sourceId: sourceId)?
            .value(atKeyPath: ["paths", op.path, op.method.lowercased()])?.objectValue
        let saved = commitOverlayEdit(sourceId: sourceId) { author in
            author.apply(patch, method: op.method, path: op.path, effective: effective, source: source)
        }
        guard saved else { return }
        pendingEdits.removeValue(forKey: key)
        if patch.server != nil { updateRuntime(for: op) { $0.serverURL = nil } }
        statusMessage = "Saved to Overlay"
    }

    private func patch(from edits: RequestEdits, of op: ApiOperation) -> OperationPatch {
        var patch = OperationPatch()
        patch.summary = edits.summary
        patch.description = edits.description
        patch.server = edits.server
        for (paramKey, value) in edits.parameterValues {
            let parts = paramKey.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            patch.parameterExamples[.init(location: parts[0], name: parts[1])] = value
        }
        for (name, value) in edits.addedQuery { patch.addedParameters[.init(location: "query", name: name)] = value }
        for (name, value) in edits.addedHeaders { patch.addedParameters[.init(location: "header", name: name)] = value }
        for paramKey in edits.removedParameters {
            let parts = paramKey.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            patch.removedParameters.insert(.init(location: parts[0], name: parts[1]))
        }
        if let body = edits.body {
            if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A cleared body unsets it (the contract's own body, if any, comes back).
                patch.removesBody = true
            } else {
                let media = edits.bodyMediaType ?? op.requestBody?.content.first?.mediaType ?? "application/json"
                patch.body = (media, (try? JSONValue.parse(body)) ?? .string(body))
            }
        }
        return patch
    }

    /// Moves a request to another method/path: creates the target in the Overlay when
    /// the provider source lacks it, re-attaches the reference, and prunes the old
    /// Overlay footprint (unsaved edits carry forward in the patch).
    private func move(_ op: ApiOperation, toMethod method: String, path: String,
                      refId: String, sourceId: String) -> ApiOperation {
        let oldWasCreated = isCreatedOperation(op, sourceId: sourceId)
        let saved = commitOverlayEdit(sourceId: sourceId) { author in
            if !sourceDeclares(method: method, path: path, sourceId: sourceId) {
                var moved = author.createdOperation(method: op.method, path: op.path) ?? op.raw.objectValue ?? JSONObject()
                if !oldWasCreated { moved.remove("operationId") } // provider ids must stay unique
                author.setCreatedOperation(moved, method: method, path: path)
            }
            if oldWasCreated {
                author.removeCreatedOperation(method: op.method, path: op.path)
            } else {
                author.removeActions(under: OverlayAuthor.operationTarget(method: op.method, path: op.path))
            }
        }
        guard saved else { return op }

        for index in clientData.collections.indices {
            clientData.collections[index].items = clientData.collections[index].items
                .retargetingReference(refId, toPath: path, method: method)
        }
        saveClientData()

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
}

// MARK: - Request bodies from the contract

extension AppModel {
    /// The body a request starts with (and sends while untouched) for a media type:
    /// the media type's `example`, else its first named `examples` value, else a
    /// skeleton generated from the schema. Encoded for the media type
    /// (form-urlencoded as `key=value&…`, everything else as JSON / text).
    func defaultBody(for op: ApiOperation, mediaType: String) -> String? {
        guard let media = op.requestBody?.content.first(where: { $0.mediaType == mediaType })?.value else { return nil }
        let resolver = projection?.resolver
        let value: JSONValue
        if let example = media["example"] {
            value = example
        } else if let named = media["examples"]?.objectValue?.entries.first?.value,
                  let example = (resolver?.resolve(named) ?? named)["value"] {
            value = example
        } else if let schema = media["schema"] {
            value = SchemaExample.generate(schema, resolver: resolver)
        } else {
            return nil
        }
        return Self.encodeBody(value, mediaType: mediaType)
    }

    static func encodeBody(_ value: JSONValue, mediaType: String) -> String {
        if mediaType.lowercased().hasPrefix("application/x-www-form-urlencoded"),
           let form = SchemaExample.formEncoded(value) {
            return form
        }
        if case .string(let text) = value, !mediaType.lowercased().contains("json") { return text }
        return value.serialized()
    }
}

