import Foundation
import ContractKit

/// Postman import: a Postman collection becomes a Redline collection with its own
/// empty OpenAPI source. Folders stay folders and every request becomes an
/// Overlay-created operation, so it opens in the same editor as an OpenAPI request.
///
/// - Postman's collection auth becomes the collection's auth; a request only gets its
///   own override when its effective auth differs (folder auth, `noauth`, its own).
/// - Collection variables become collection variables; `secret` ones go to the Keychain.
/// - A request whose method + path is already taken in the collection (Postman allows
///   several, OpenAPI doesn't) is kept as a draft and reported — never dropped.
extension AppModel {
    @discardableResult
    func importPostman(_ postman: PostmanCollection) -> String? {
        guard let sourceId = createWorkspaceSource(named: postman.name) else { return nil }
        var author = OverlayAuthor(document: .emptyCustomizations)
        var taken = Set<String>()
        var auths: [(key: String, auth: AuthProfile)] = []
        var cookies: [(key: String, cookies: [CookiePair])] = []
        let inherited = StoredAuth.encode(.custom(postman.auth ?? .none))
        var created = 0
        var kept: [String] = []
        var unsupported: [String] = []

        func convert(_ items: [PostmanCollection.Item]) -> [CollectionItem] {
            items.map { item in
                switch item {
                case .folder(let name, let children):
                    return .folder(ClientData.Collection(name: name, items: convert(children)))
                case .request(let request):
                    if let kind = request.unsupportedAuth { unsupported.append("\(request.name) (\(kind))") }
                    let converted = OperationDraftConverter.convert(
                        name: request.name, method: request.method, url: request.url,
                        headers: request.headers, body: request.body, pathVariables: request.pathVariables)
                    // nil: same as the collection's → the request just inherits it.
                    let effective = request.auth ?? converted.authorization.map(AuthProfile.init(authorizationHeader:)) ?? .none
                    let auth: AuthProfile? = StoredAuth.encode(.custom(effective)) == inherited ? nil : effective
                    guard taken.insert("\(converted.method) \(converted.path)").inserted else {
                        let draft = ClientData.DraftRequest(name: request.name, method: request.method, url: request.url,
                                                            headers: request.headers.filter { $0.key.lowercased() != "cookie" },
                                                            body: request.body)
                        cookies.append((RequestKey.draft(draft.id), converted.cookies))
                        if let auth { auths.append((RequestKey.draft(draft.id), auth)) }
                        kept.append(request.name)
                        return .draft(draft)
                    }
                    author.setCreatedOperation(converted.operation, method: converted.method, path: converted.path)
                    let ref = ClientData.RequestReference(sourceId: sourceId, method: converted.method,
                                                          path: converted.path, displayName: request.name)
                    if let auth { auths.append((ref.id, auth)) }
                    cookies.append((ref.id, converted.cookies))
                    created += 1
                    return .request(ref)
                }
            }
        }

        let items = convert(postman.items)
        do {
            try store.saveOverlay(author.document, sourceId: sourceId)
        } catch {
            try? store.sources.deleteSource(sourceId)
            reloadSources()
            errorMessage = "Could not import the Postman collection: \(error)"
            return nil
        }

        var collection = ClientData.Collection(name: postman.name, items: items, sourceId: sourceId)
        for variable in postman.variables {
            if variable.isSecret {
                secrets.save(variable.value, account: SecretAccount.collection(collection.id, variable.key))
                collection.secretVariableNames.append(variable.key)
            } else {
                collection.variables[variable.key] = variable.value
            }
        }
        clientData.collections.append(collection)
        saveClientData()
        if let collectionAuth = postman.auth { setCollectionAuth(collection.id, collectionAuth) }
        for (key, auth) in auths { setAuth(forKey: key, auth) }
        for (key, own) in cookies { addOwnCookies(own, forKey: key) }
        selectCollection(collection.id)

        var message = "Imported \(created) request\(created == 1 ? "" : "s") from Postman into \(postman.name)"
        if !kept.isEmpty {
            message += " · \(kept.count) kept as draft\(kept.count == 1 ? "" : "s") (same method and path as another request)"
        }
        statusMessage = message
        if !unsupported.isEmpty {
            let shown = unsupported.prefix(10).joined(separator: "\n")
            let more = unsupported.count > 10 ? "\nand \(unsupported.count - 10) more" : ""
            errorMessage = "Imported, but these requests use a kind of auth Redline doesn't have, so they are sent without any. Set it in their Auth tab:\n\(shown)\(more)"
        }
        return collection.id
    }

    /// Imports `data` when it is a Postman collection. Returns false (doing nothing)
    /// for anything else, so callers fall through to OpenAPI import.
    func importPostmanIfRecognized(_ data: Data) -> Bool {
        guard let document = try? JSONValue.parse(data), PostmanCollection.isPostmanCollection(document) else {
            return false
        }
        do {
            importPostman(try PostmanCollection.parse(document))
        } catch {
            errorMessage = error.localizedDescription
        }
        return true
    }
}
