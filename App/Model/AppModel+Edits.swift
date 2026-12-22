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

    /// An edit to an operation's request that keeps the URL field and the Query
    /// section in step. Typing in the URL sets the query parameters it names (a
    /// declared one's value, or an added one), and drops added ones it no longer
    /// names. Editing the Query section, while the URL is edited, rewrites the
    /// URL's query string to match. Without a URL edit the URL is already built
    /// from the parameters.
    func mutateEdits(for key: String, operation op: ApiOperation, _ mutate: (inout RequestEdits) -> Void) {
        let before = edits(for: key)
        var edits = before
        mutate(&edits)
        if edits.url != before.url {
            if let url = edits.url {
                syncQuery(fromURL: url, previousURL: before.url ?? previewURL(for: op, key: key), op: op, key: key, into: &edits)
            }
        } else if let url = edits.url {
            let old = sectionQuery(before, op: op), new = sectionQuery(edits, op: op)
            if old != new { edits.url = Self.rewritingQuery(of: url, from: old, to: new) }
        }
        pendingEdits[key] = edits.isEmpty ? nil : edits
    }

    /// The query values the Query section shows, by name.
    private func sectionQuery(_ edits: RequestEdits, op: ApiOperation) -> [String: String] {
        var query: [String: String] = [:]
        for param in op.parameters where param.location == "query" && !edits.removedParameters.contains(param.id) {
            query[param.name] = edits.parameterValues["query:\(param.name)"]
                ?? param.example.flatMap(RequestBuilder.stringify) ?? ""
        }
        for (name, value) in edits.addedQuery { query[name] = value }
        return query
    }

    private func syncQuery(fromURL url: String, previousURL: String, op: ApiOperation, key: String,
                           into edits: inout RequestEdits) {
        let items = Self.joiningRepeated(RequestURLParts.parse(url).query)
        let runtimeQuery = runtime(for: op, key: key).queryParameters
        for item in items {
            let declared = op.parameters.first { $0.location == "query" && $0.name == item.name }
            let committed = declared?.example.flatMap(RequestBuilder.stringify)
            // The URL field shows {{variables}} resolved: a value that is still what
            // the parameter's raw text resolves to keeps the raw text (rule 8).
            let raw = edits.parameterValues["query:\(item.name)"] ?? edits.addedQuery[item.name]
                ?? runtimeQuery[item.name] ?? committed
            let value = raw.flatMap { RequestBuilder.substitute($0, variables: activeVariables) == item.value ? $0 : nil }
                ?? item.value
            if let declared {
                // What the URL shows when the parameter isn't edited: its example, else its default.
                let shown = committed ?? declared.schema?["default"].flatMap(RequestBuilder.stringify) ?? ""
                edits.parameterValues["query:\(item.name)"] = value == shown ? nil : value
            } else {
                edits.addedQuery[item.name] = value
            }
        }
        // Added parameters the URL named before and no longer does were removed in it.
        // Declared ones stay: they are the contract's, and keep their card.
        let named = Set(items.map(\.name))
        for item in RequestURLParts.parse(previousURL).query where !named.contains(item.name) {
            edits.addedQuery.removeValue(forKey: item.name)
        }
    }

    /// `url` with the query parameters that changed between `old` and `new`
    /// rewritten: a changed value replaced in place, a new one appended, a removed
    /// one dropped. Every other part of the text is kept as typed.
    static func rewritingQuery(of url: String, from old: [String: String], to new: [String: String]) -> String {
        let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
        guard !changed.isEmpty else { return url }
        var head = url, fragment = ""
        if let hash = head.firstIndex(of: "#") { fragment = String(head[hash...]); head = String(head[..<hash]) }
        var pairs: [String] = []
        if let mark = head.firstIndex(of: "?") {
            pairs = head[head.index(after: mark)...].split(separator: "&", omittingEmptySubsequences: false).map(String.init)
            head = String(head[..<mark])
        }
        func name(of pair: String) -> String {
            let raw = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
        }
        func encode(_ text: String) -> String {
            text.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "&", with: "%26")
                .replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "+", with: "%2B")
                .replacingOccurrences(of: " ", with: "%20")
        }
        var written = Set<String>()
        var result: [String] = []
        let repeated = Dictionary(grouping: pairs, by: name(of:)).filter { $0.value.count > 1 }
        func write(_ name: String, _ value: String) {
            let values = repeated[name] == nil ? [value] : value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            result += values.map { encode(name) + "=" + encode($0) }
        }
        for pair in pairs {
            let pairName = name(of: pair)
            guard changed.contains(pairName) else { result.append(pair); continue }
            guard let value = new[pairName], !written.contains(pairName) else { continue }
            write(pairName, value)
            written.insert(pairName)
        }
        for pairName in changed.sorted() where !written.contains(pairName) {
            if let value = new[pairName] { result.append(encode(pairName) + "=" + encode(value)) }
        }
        result.removeAll(where: \.isEmpty)
        return head + (result.isEmpty ? "" : "?" + result.joined(separator: "&")) + fragment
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
    func currentServerRaw(for op: ApiOperation, key: String? = nil) -> String? {
        switch edits(for: requestKey(key, op)).server {
        case .set(let url): return url
        case .useDocumentDefault: return projection?.servers.first?["url"]?.stringValue
        case nil: return runtime(for: op, key: key).serverURL ?? op.servers.first?["url"]?.stringValue
        }
    }

    /// Decompose an edited URL into contract path + query + server. `server` is nil
    /// when the URL still starts with the request's current server (raw or resolved),
    /// so `{{host}}` placeholders are never replaced by their resolved value. The
    /// server's base path (e.g. /api/v3) belongs to the server, not the contract path.
    /// A path that only differs by substituted parameter values keeps the template.
    func urlTarget(for op: ApiOperation, key: String? = nil, url: String) -> (path: String, query: [String: String], server: String?)? {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let raw = Self.trimmingSlashes(currentServerRaw(for: op, key: key) ?? "")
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
        let preview = previewURL(for: op, key: key, includeURLEdit: false)
        if let match = Self.serverPrefix(of: preview, candidates: [resolved, raw]) {
            path = URLTemplate.restoring(path, template: op.path,
                                         resolved: RequestURLParts.parse(String(preview.dropFirst(match.count))).path)
        }
        // A secret's value typed or left in the URL goes back to its {{name}}: what
        // this returns is saved in the Overlay (rule 8).
        let secrets = activeSecretVariables
        path = URLTemplate.namingSecrets(in: path, secrets: secrets)
        server = server.map { URLTemplate.namingSecrets(in: $0, secrets: secrets) }
        var query: [String: String] = [:]
        for item in Self.joiningRepeated(parts.query) { query[item.name] = item.value }
        return (path, query, server)
    }

    /// One item per name. A repeated key (`tag=a&tag=b`) has its values joined with
    /// commas, as its parameter's card shows them; the last one used to win.
    static func joiningRepeated(_ items: [RequestURLParts.QueryItem]) -> [RequestURLParts.QueryItem] {
        var result: [RequestURLParts.QueryItem] = []
        for item in items where !item.name.isEmpty {
            if let i = result.firstIndex(where: { $0.name == item.name }) {
                result[i].value += "," + item.value
            } else {
                result.append(item)
            }
        }
        return result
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

    /// The media type a request's body is sent as: the unsaved choice, else the saved
    /// one, else the contract's first.
    func bodyMediaType(for op: ApiOperation, key: String? = nil) -> String? {
        let key = requestKey(key, op)
        let content = op.requestBody?.content ?? []
        if let edited = edits(for: key).bodyMediaType { return edited }
        if let saved = clientData.collections.reference(withId: key)?.reference.bodyMediaType,
           content.contains(where: { $0.mediaType == saved }) { return saved }
        return content.first?.mediaType
    }

    /// Save one request's edits into the Overlay — the same path for imported and
    /// created requests. Header, query, server and body edits become an
    /// `OperationPatch`; URL/method changes can re-target or rename the operation.
    /// Conflict is detected ONLY when the target is another workspace-created
    /// operation; on conflict: warn and offer "Open request".
    ///
    /// Returns whether the edits are saved (true when there were none): a caller that
    /// closes the request next must not drop what couldn't be saved.
    @discardableResult
    func saveRequest(key: String, operation: ApiOperation?) -> Bool {
        if let draftId = RequestKey.draftId(key) {
            saveDraft(draftId)
            return true
        }
        guard let edits = pendingEdits[key] else { return true }
        guard var op = operation else {
            errorMessage = "Couldn't save: this request is no longer in the contract. Its edits are kept until you close it."
            return false
        }
        let sourceId = clientData.collections.reference(withId: key)?.reference.sourceId ?? selectedSourceId ?? ""

        // Phase 1: decompose the URL edit (server/query → Overlay; path/method → retarget).
        let urlParts = edits.url.flatMap { urlTarget(for: op, key: key, url: $0) }
        let targetMethod = edits.method ?? op.method
        let targetPath = urlParts?.path ?? op.path
        var patch = patch(from: edits, of: op, key: key)
        if let server = urlParts?.server, patch.server == nil {
            patch.server = .set(server)
        }
        // The URL bar shows values with {{variables}} resolved. A query value that is
        // still what its raw value resolves to keeps the raw text, so a resolved
        // secret is never written into the Overlay (rule 8).
        let runtimeQuery = runtime(for: op, key: key).queryParameters
        let secrets = activeSecretVariables
        for (name, value) in urlParts?.query ?? [:] {
            let declared = op.parameters.first { $0.location == "query" && $0.name == name }?.example.flatMap(RequestBuilder.stringify)
            let raw = edits.parameterValues["query:\(name)"] ?? edits.addedQuery[name] ?? runtimeQuery[name] ?? declared
            let toSave = raw.flatMap { RequestBuilder.substitute($0, variables: activeVariables) == value ? $0 : nil }
                ?? URLTemplate.namingSecrets(in: value, secrets: secrets)
            if toSave == declared { continue }
            patch.addedParameters[.init(location: "query", name: name)] = toSave
        }
        if let url = edits.url {
            patch.repeatedQuery = Dictionary(grouping: RequestURLParts.parse(url).query, by: \.name)
                .filter { $0.value.count > 1 }
                .mapValues { $0.map { URLTemplate.namingSecrets(in: $0.value, secrets: secrets) } }
        }

        // Phase 2: method/path change → move the request.
        if targetMethod != op.method || targetPath != op.path {
            if let conflict = workspaceConflict(atMethod: targetMethod, atPath: targetPath, excluding: op.id) {
                statusMessage = "Conflicts with \(conflict.id) — open it instead"
                return false
            }
            guard let moved = move(op, toMethod: targetMethod, path: targetPath, refId: key, sourceId: sourceId) else {
                return false
            }
            op = moved
        }

        // Phase 3: everything else, against the (possibly moved) operation.
        let effective = op.raw.objectValue ?? JSONObject()
        let source = snapshotValue(sourceId: sourceId)?
            .value(atKeyPath: OperationLocation.keyPath(method: op.method, path: op.path))?.objectValue
        // Shared (`$ref`) parameters and bodies are edited as the operation's own copy.
        let resolver = sourceId == selectedSourceId ? projection?.resolver
            : effectiveDocument(sourceId: sourceId).map { SchemaResolver(document: $0) }
        var kept: [String] = []
        let saved = commitOverlayEdit(sourceId: sourceId) { author in
            kept = author.apply(patch, method: op.method, path: op.path, effective: effective, source: source,
                                resolver: resolver).unremovableParameters.map(\.name)
        }
        guard saved else { return false }
        // Which of several body types to send isn't something the contract can say.
        if let media = edits.bodyMediaType { rememberBodyMediaType(media, refId: key, op: op) }
        pendingEdits.removeValue(forKey: key)
        if patch.server != nil { updateRuntime(for: op, key: key) { $0.serverURL = nil } }
        statusMessage = kept.isEmpty ? "Saved to Overlay"
            : "Saved, but \(kept.sorted().joined(separator: ", ")) can't be removed here: the contract declares it on the path, for all its operations"
        return true
    }

    private func rememberBodyMediaType(_ media: String, refId: String, op: ApiOperation) {
        let value = media == op.requestBody?.content.first?.mediaType ? nil : media
        guard let owner = clientData.collections.reference(withId: refId),
              owner.reference.bodyMediaType != value else { return }
        updateCollection(owner.collection.id) {
            $0.items = $0.items.updatingReference(refId) { $0.bodyMediaType = value }
        }
    }

    private func patch(from edits: RequestEdits, of op: ApiOperation, key: String) -> OperationPatch {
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
                let media = bodyMediaType(for: op, key: key) ?? "application/json"
                patch.body = (media, (try? JSONValue.parse(body)) ?? .string(body))
            }
        }
        return patch
    }

    /// Moves a request to another method/path: creates the target in the Overlay when
    /// the provider source lacks it, re-attaches the reference, and prunes the old
    /// Overlay footprint (unsaved edits carry forward in the patch). A target the
    /// provider declares keeps its own definition and takes what the user had saved on
    /// the old one, which used to be deleted. Nil when it couldn't be written.
    private func move(_ op: ApiOperation, toMethod method: String, path: String,
                      refId: String, sourceId: String) -> ApiOperation? {
        let oldWasCreated = isCreatedOperation(op, sourceId: sourceId)
        let provided = sourceDeclares(method: method, path: path, sourceId: sourceId)
        let target = provided ? operation(method: method, path: path) : nil
        let carried = target.map { customizations(of: op, sourceId: sourceId, onto: $0) }
        let targetSource = snapshotValue(sourceId: sourceId)?
            .value(atKeyPath: OperationLocation.keyPath(method: method, path: path))?.objectValue
        let saved = commitOverlayEdit(sourceId: sourceId) { author in
            if let target, let carried, !carried.isEmpty {
                author.apply(carried, method: method, path: path,
                             effective: target.raw.objectValue ?? JSONObject(), source: targetSource,
                             resolver: projection?.resolver)
            }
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
        guard saved else { return nil }

        for index in clientData.collections.indices {
            clientData.collections[index].items = clientData.collections[index].items
                .retargetingReference(refId, toPath: path, method: method)
        }
        saveClientData()

        refreshEffective()
        let moved = operation(method: method, path: path) ?? op
        if selectedRequestId == refId { selectedOperationId = moved.id }
        // In place, without activating it: the request saved may not be the open one.
        if let i = openTabs.firstIndex(where: { $0.id == refId }) {
            openTabs[i] = RequestTab(id: refId,
                                     kind: .operation(refId: refId, sourceId: sourceId, method: method, path: path),
                                     collectionId: openTabs[i].collectionId)
        }
        return moved
    }

    /// What the user saved on `op`, as a patch for `target`: for a created request all
    /// of its values, for a provider's only those that differ from the provider's own.
    private func customizations(of op: ApiOperation, sourceId: String, onto target: ApiOperation) -> OperationPatch {
        let original = snapshotValue(sourceId: sourceId)?
            .value(atKeyPath: OperationLocation.keyPath(method: op.method, path: op.path))
        let originalExamples = Dictionary((original?["parameters"]?.arrayValue ?? []).compactMap { param -> (String, JSONValue)? in
            guard let location = param["in"]?.stringValue, let name = param["name"]?.stringValue,
                  let example = param["example"] else { return nil }
            return ("\(location):\(name)", example)
        }, uniquingKeysWith: { first, _ in first })
        var patch = OperationPatch()
        for param in op.parameters where param.location != "path" {
            guard let example = param.example, example != originalExamples["\(param.location):\(param.name)"],
                  let text = RequestBuilder.stringify(example) else { continue }
            let key = OperationPatch.ParameterKey(location: param.location, name: param.name)
            if target.parameters.contains(where: { $0.location == param.location && $0.name == param.name }) {
                patch.parameterExamples[key] = text
            } else {
                patch.addedParameters[key] = text
                if key.location == "query", let values = example.arrayValue {
                    patch.repeatedQuery[key.name] = values.compactMap(RequestBuilder.stringify)
                }
            }
        }
        for media in op.requestBody?.content ?? [] {
            guard let example = media.value["example"],
                  example != original?["requestBody"]?["content"]?[media.mediaType]?["example"] else { continue }
            patch.body = (media.mediaType, example)
            break
        }
        return patch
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
                  let example = ExampleValue.of(resolver?.resolve(named) ?? named) {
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
        if case .string(let text) = value {
            // A JSON body with a bare {{variable}} (`{"id": {{id}}}`) isn't JSON until it
            // is sent, so it is saved as text. Shown and sent as that text: serialized,
            // it came back as one quoted string with every " escaped.
            let start = text.first { !$0.isWhitespace }
            if !mediaType.lowercased().contains("json") || start == "{" || start == "[" { return text }
        }
        return value.serialized()
    }
}

