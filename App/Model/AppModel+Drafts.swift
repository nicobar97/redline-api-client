import Foundation
import ContractKit

/// Requests created from scratch (⌘T, pasted cURL) are OpenAPI operations in the
/// collection's source Overlay — the same thing an imported request is — so they open
/// in the same editor and save headers, server, body and auth the same way.
///
/// `ClientData.DraftRequest` remains only for legacy drafts the migration could not
/// convert (a method + path collision); those still open in the draft editor.
extension AppModel {
    // MARK: Creating requests

    /// ⌘T: a new GET request in the selected collection (or "My Requests").
    func beginEmptyRequest() {
        guard let collectionId = collectionForNewRequests(),
              let sourceId = ensureSource(forCollection: collectionId) else { return }
        let path = uniquePath("/new-request", method: "GET", sourceId: sourceId)
        let converted = OperationDraftConverter.convert(name: "New Request", method: "GET", url: path,
                                                        headers: [:], body: nil)
        guard let ref = addCreatedRequest(converted, name: "New Request", sourceId: sourceId) else { return }
        updateCollection(collectionId) { $0.items.append(.request(ref)) }
        openRequest(ref, collectionId: collectionId)
        // The URL field takes focus, so typing or ⌘V (a URL or a whole cURL
        // command) goes straight in.
        pendingURLFocus = ref.id
    }

    /// A pasted cURL command becomes an Overlay operation, opened in the editor.
    func importCurl(_ command: String) throws {
        let draft = try CurlRequestParser.parse(command)
        guard let collectionId = collectionForNewRequests(),
              let sourceId = ensureSource(forCollection: collectionId) else { return }
        let converted = OperationDraftConverter.convert(name: draft.name, method: draft.method, url: draft.url,
                                                        headers: draft.headers, body: draft.body)
        if operationExists(method: converted.method, path: converted.path, sourceId: sourceId) {
            let collection = clientData.collections.first { $0.id == collectionId }
            if let ref = collection?.items.reference(method: converted.method, path: converted.path) {
                openRequest(ref, collectionId: collectionId)
                errorMessage = "\(converted.method) \(converted.path) already exists in this collection."
            } else {
                reattach(method: converted.method, path: converted.path, collectionId: collectionId)
            }
            return
        }
        guard let ref = addCreatedRequest(converted, name: draft.name, sourceId: sourceId) else { return }
        updateCollection(collectionId) { $0.items.append(.request(ref)) }
        openRequest(ref, collectionId: collectionId)
        statusMessage = "cURL imported as \(converted.method) \(converted.path)"
    }

    /// Adds back a request that was removed from its collection while its operation stayed
    /// in the contract ("already exists" used to be the only answer), and opens it.
    func reattach(method: String, path: String, collectionId: String, folderId: String? = nil) {
        guard let sourceId = clientData.collections.first(where: { $0.id == collectionId })?.sourceId else { return }
        if selectedCollectionId != collectionId { selectCollection(collectionId) }
        let op = operation(method: method, path: path)
        let ref = ClientData.RequestReference(sourceId: sourceId, method: method, path: path,
                                              operationId: op?.operationId, displayName: op?.summary)
        updateCollection(collectionId) { collection in
            if let folderId {
                collection.items = collection.items.inserting(.request(ref), intoFolder: folderId)
            } else {
                collection.items.append(.request(ref))
            }
        }
        openRequest(ref, collectionId: collectionId)
        statusMessage = "\(method) \(path) is in the contract: added back to the collection as it is there"
    }

    /// A cURL command pasted into a request's URL field: its method, URL, headers
    /// and body become that request's unsaved edits, as if typed (⌘S saves them,
    /// and closing without saving discards them). Headers the request declares
    /// take the pasted values; the others are added; declared ones the command
    /// doesn't name stay. An Authorization header becomes the request's auth and
    /// `-b` cookies its own cookies, in the Keychain, as a cURL import does
    /// (credentials never go in the Overlay).
    func applyCurl(_ command: String, toRequest key: String, operation op: ApiOperation) throws {
        let parsed = try CurlRequestParser.parse(command)
        var authorization: String?
        var contentType: String?
        var headers: [String: String] = [:]
        for (name, value) in parsed.headers {
            switch name.lowercased() {
            case "authorization": authorization = value
            case "cookie": addOwnCookies(CookiePair.parse(value), forKey: key)
            case "content-type": contentType = value
            default: headers[name] = value
            }
        }
        mutateEdits(for: key, operation: op) { edits in
            let method = parsed.method.uppercased()
            edits.method = method == op.method.uppercased() ? nil : method
            edits.url = parsed.url
            for param in op.parameters where param.location == "header" {
                guard let name = headers.keys.first(where: { $0.lowercased() == param.name.lowercased() }),
                      let value = headers.removeValue(forKey: name) else { continue }
                edits.removedParameters.remove(param.id)
                edits.parameterValues[param.id] = value
            }
            edits.addedHeaders.merge(headers) { _, pasted in pasted }
            if let body = parsed.body, !body.isEmpty {
                edits.body = body
                edits.bodyMediaType = contentType?.split(separator: ";").first
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                    ?? ((try? JSONValue.parse(body)) != nil ? "application/json" : "text/plain")
            }
        }
        if let authorization {
            setAuth(forKey: key, AuthProfile(authorizationHeader: authorization))
        }
        statusMessage = "cURL pasted: \(parsed.method.uppercased()) request filled in (⌘S to save)"
    }

    /// Writes the converted operation into the source's Overlay and stores any
    /// Authorization header and cookies as the request's own (Keychain). Returns the reference
    /// to insert; the caller decides where it goes in the tree.
    func addCreatedRequest(_ converted: OperationDraftConverter.Result, name: String,
                           sourceId: String, refId: String = UUID().uuidString) -> ClientData.RequestReference? {
        guard commitOverlayEdit(sourceId: sourceId, { author in
            author.setCreatedOperation(converted.operation, method: converted.method, path: converted.path)
        }) else { return nil }
        if let authorization = converted.authorization {
            setAuth(forKey: refId, AuthProfile(authorizationHeader: authorization))
        }
        addOwnCookies(converted.cookies, forKey: refId)
        return ClientData.RequestReference(id: refId, sourceId: sourceId, method: converted.method,
                                           path: converted.path, displayName: name)
    }

    /// The collection new requests go into: the selected one, else the first, else a
    /// new "My Requests" collection.
    func collectionForNewRequests() -> String? {
        if let id = selectedCollectionId, clientData.collections.contains(where: { $0.id == id }) { return id }
        if let first = clientData.collections.first { return first.id }
        return addCollection(name: "My Requests")
    }

    /// Every collection owns a source; a legacy sourceless one gets an empty source.
    func ensureSource(forCollection collectionId: String) -> String? {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }) else { return nil }
        if let sourceId = collection.sourceId { return sourceId }
        guard let sourceId = createWorkspaceSource(named: collection.name) else { return nil }
        updateCollection(collectionId) { $0.sourceId = sourceId }
        if selectedCollectionId == collectionId { selectCollection(collectionId) }
        return sourceId
    }

    func operationExists(method: String, path: String, sourceId: String) -> Bool {
        guard let doc = effectiveDocument(sourceId: sourceId) else { return false }
        return doc.value(atKeyPath: OperationLocation.keyPath(method: method, path: path)) != nil
    }

    /// `/new-request`, `/new-request-2`, … — the first that is free for `method`.
    func uniquePath(_ base: String, method: String, sourceId: String) -> String {
        guard let doc = effectiveDocument(sourceId: sourceId) else { return base }
        var candidate = base
        var n = 2
        while doc.value(atKeyPath: OperationLocation.keyPath(method: method, path: candidate)) != nil {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }

    // MARK: Legacy drafts (only those the migration could not convert)

    /// The draft as the editor should show it: working copy first, then the saved one.
    func workingDraft(_ id: String) -> ClientData.DraftRequest? {
        draftEdits[id] ?? clientData.collections.draft(withId: id)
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

    func updateDraft(_ id: String, _ mutate: (inout ClientData.DraftRequest) -> Void) {
        guard let saved = clientData.collections.draft(withId: id) else { return }
        var working = draftEdits[id] ?? saved
        mutate(&working)
        draftEdits[id] = working == saved ? nil : working
    }

    func saveDraft(_ id: String) {
        guard let working = draftEdits.removeValue(forKey: id) else { return }
        for index in clientData.collections.indices {
            clientData.collections[index].items = clientData.collections[index].items.updatingDraft(id) { $0 = working }
        }
        saveClientData()
        statusMessage = "Draft saved"
    }

    func duplicateDraft(_ id: String, collectionId: String) {
        guard let original = workingDraft(id) else { return }
        var copy = original
        copy.id = UUID().uuidString
        copy.name = "Copy of \(original.name)"
        updateCollection(collectionId) { $0.items.append(.draft(copy)) }
        setAuth(forKey: RequestKey.draft(copy.id), requestAuth(forKey: RequestKey.draft(id)))
        setOwnCookies(ownCookies(forKey: RequestKey.draft(id)), forKey: RequestKey.draft(copy.id))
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

extension AuthProfile {
    /// Auth from a raw `Authorization` header value (cURL import, legacy drafts).
    init(authorizationHeader value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        let scheme = parts.first?.lowercased() ?? ""
        let credential = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        if scheme == "bearer", !credential.isEmpty {
            self = .bearer(token: credential)
        } else if scheme == "basic", let data = Data(base64Encoded: credential),
                  let decoded = String(data: data, encoding: .utf8), let colon = decoded.firstIndex(of: ":") {
            self = .basic(username: String(decoded[..<colon]), password: String(decoded[decoded.index(after: colon)...]))
        } else {
            self = .apiKey(header: "Authorization", value: trimmed)
        }
    }
}
