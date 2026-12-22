import Foundation
import ContractKit

/// Runtime values, variables, auth and sending. Session/client data only — never
/// written into the contract or the Overlay.
extension AppModel {
    // MARK: Runtime inputs (undeclared path vars, server override)

    /// The key a request's state is kept under. `key` names the request; without it,
    /// the open one is meant. Pass it whenever the request may not be the open one.
    func requestKey(_ key: String?, _ op: ApiOperation) -> String {
        key ?? currentRequestKey ?? op.id
    }

    func runtime(for op: ApiOperation, key: String? = nil) -> RuntimeInputs {
        runtimeByRequest[requestKey(key, op)] ?? RuntimeInputs()
    }

    func updateRuntime(for op: ApiOperation, key: String? = nil, _ mutate: (inout RuntimeInputs) -> Void) {
        var inputs = runtime(for: op, key: key)
        mutate(&inputs)
        runtimeByRequest[requestKey(key, op)] = inputs
    }

    // MARK: Auth

    /// Auth lives at two levels, both persisted in the Keychain (rule 8):
    /// - the collection's auth, applied to every request that inherits it;
    /// - a request's own setting: `.inherit` (the default) or `.custom`, which
    ///   overrides the collection — `.custom(.none)` is an explicit "No auth".
    ///
    /// Request settings are keyed by the reference id. `legacyKey` is the operation
    /// id older versions keyed a remembered bearer token by.
    func requestAuth(forKey key: String, legacyKey: String? = nil) -> RequestAuth {
        if let auth = authByKey[key] { return auth }
        if let stored = StoredAuth.decode(secrets.read(account: SecretAccount.auth(key))) { return stored }
        if let legacyKey, legacyKey != key,
           let stored = StoredAuth.decode(secrets.read(account: SecretAccount.auth(legacyKey))) {
            return stored
        }
        return .inherit
    }

    /// The auth Send uses for a request: its override, else its collection's.
    func auth(forKey key: String, legacyKey: String? = nil) -> AuthProfile {
        switch requestAuth(forKey: key, legacyKey: legacyKey) {
        case .custom(let profile): return profile
        case .inherit: return collectionId(forRequestKey: key).map(collectionAuth) ?? .none
        }
    }

    func collectionAuth(_ collectionId: String) -> AuthProfile {
        if case .custom(let profile) = requestAuth(forKey: AuthKey.collection(collectionId)) { return profile }
        return .none
    }

    /// The collection a request (reference or legacy draft) lives in.
    func collectionId(forRequestKey key: String) -> String? {
        clientData.collections.collection(containing: RequestKey.draftId(key) ?? key)?.id
    }

    /// Updates the in-memory setting; `persist` writes it to the Keychain (the editor
    /// debounces that so typing doesn't write once per keystroke).
    func setAuth(forKey key: String, _ auth: RequestAuth, persist: Bool = true) {
        authByKey[key] = auth
        if persist { persistAuth(forKey: key) }
    }

    /// A concrete profile for a request (cURL/Postman import): an override.
    func setAuth(forKey key: String, _ profile: AuthProfile) {
        setAuth(forKey: key, .custom(profile))
    }

    func setCollectionAuth(_ collectionId: String, _ profile: AuthProfile, persist: Bool = true) {
        setAuth(forKey: AuthKey.collection(collectionId), .custom(profile), persist: persist)
    }

    /// Writes what the auth editor's typing delay hasn't written yet (at quit).
    func persistPendingAuth() {
        for key in authByKey.keys { persistAuth(forKey: key) }
    }

    func persistAuth(forKey key: String) {
        guard let auth = authByKey[key] else { return }
        secrets.save(StoredAuth.encode(auth), account: SecretAccount.auth(key))
    }

    // MARK: Variables

    var activeEnvironment: ClientData.Environment? {
        clientData.environments.first { $0.id == clientData.activeEnvironmentId }
    }

    func setActiveEnvironment(_ id: String?) {
        clientData.activeEnvironmentId = id
        saveClientData()
    }

    var activeEnvironmentVariables: [String: String] {
        guard let env = activeEnvironment else { return [:] }
        return environmentVariables(env)
    }

    func environmentVariables(_ env: ClientData.Environment) -> [String: String] {
        var vars = env.variables
        for name in env.secretVariableNames {
            if let secret = secrets.read(account: SecretAccount.environment(env.id, name)) { vars[name] = secret }
        }
        return vars
    }

    /// Collection variables (including Keychain-backed secrets).
    func collectionVariables(_ collectionId: String) -> [String: String] {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }) else { return [:] }
        var vars = collection.variables
        for name in collection.secretVariableNames {
            if let secret = secrets.read(account: SecretAccount.collection(collectionId, name)) { vars[name] = secret }
        }
        return vars
    }

    /// Postman-like precedence: collection < environment. Runtime values are merged
    /// on top of this at send time.
    var activeVariables: [String: String] {
        var vars = selectedCollectionId.map(collectionVariables) ?? [:]
        vars.merge(activeEnvironmentVariables) { _, environment in environment }
        return vars
    }

    /// The values of the secret variables in use, by name.
    var activeSecretVariables: [String: String] {
        let names = Set((currentCollection?.secretVariableNames ?? []) + (activeEnvironment?.secretVariableNames ?? []))
        return activeVariables.filter { names.contains($0.key) }
    }

    func setCollectionVariable(_ collectionId: String, name: String, value: String, secret: Bool) {
        let account = SecretAccount.collection(collectionId, name)
        updateCollection(collectionId) { collection in
            if secret {
                secrets.save(value, account: account)
                collection.variables.removeValue(forKey: name)
                if !collection.secretVariableNames.contains(name) { collection.secretVariableNames.append(name) }
            } else {
                secrets.delete(account: account)
                collection.secretVariableNames.removeAll { $0 == name }
                collection.variables[name] = value
            }
        }
    }

    func removeCollectionVariable(_ collectionId: String, name: String) {
        secrets.delete(account: SecretAccount.collection(collectionId, name))
        updateCollection(collectionId) { collection in
            collection.variables.removeValue(forKey: name)
            collection.secretVariableNames.removeAll { $0 == name }
        }
    }

    @discardableResult
    func addEnvironment(named name: String) -> String {
        let env = ClientData.Environment(name: name)
        clientData.environments.append(env)
        saveClientData()
        return env.id
    }

    func setEnvironmentVariable(_ environmentId: String, name: String, value: String, secret: Bool) {
        guard let i = clientData.environments.firstIndex(where: { $0.id == environmentId }) else { return }
        let account = SecretAccount.environment(environmentId, name)
        if secret {
            secrets.save(value, account: account)
            clientData.environments[i].variables.removeValue(forKey: name)
            if !clientData.environments[i].secretVariableNames.contains(name) {
                clientData.environments[i].secretVariableNames.append(name)
            }
        } else {
            secrets.delete(account: account)
            clientData.environments[i].secretVariableNames.removeAll { $0 == name }
            clientData.environments[i].variables[name] = value
        }
        saveClientData()
    }

    func removeEnvironmentVariable(_ environmentId: String, name: String) {
        guard let i = clientData.environments.firstIndex(where: { $0.id == environmentId }) else { return }
        secrets.delete(account: SecretAccount.environment(environmentId, name))
        clientData.environments[i].variables.removeValue(forKey: name)
        clientData.environments[i].secretVariableNames.removeAll { $0 == name }
        saveClientData()
    }

    // MARK: Effective inputs & preview

    /// The operation as Send sees it: unsaved parameter removals already applied.
    func sendableOperation(_ op: ApiOperation, key: String? = nil) -> ApiOperation {
        let removed = edits(for: requestKey(key, op)).removedParameters
        guard !removed.isEmpty else { return op }
        var copy = op
        copy.parameters.removeAll { removed.contains($0.id) }
        return copy
    }

    /// Session runtime values + unsaved edits (edits win for declared parameters).
    func effectiveInputs(for op: ApiOperation, key: String? = nil) -> RuntimeInputs {
        let key = requestKey(key, op)
        var inputs = runtime(for: op, key: key)
        let edits = edits(for: key)
        if edits.server != nil { inputs.serverURL = currentServerRaw(for: op, key: key) }
        for (paramKey, value) in edits.parameterValues {
            let parts = paramKey.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, !value.isEmpty else { continue }
            switch parts[0] {
            case "path": inputs.pathParameters[parts[1]] = value
            case "query": inputs.queryParameters[parts[1]] = value
            case "header": inputs.headers[parts[1]] = value
            case "cookie": inputs.cookieParameters[parts[1]] = value
            default: break
            }
        }
        for (name, value) in edits.addedQuery { inputs.queryParameters[name] = value }
        for (name, value) in edits.addedHeaders { inputs.headers[name] = value }
        let media = bodyMediaType(for: op, key: key)
        if let body = edits.body {
            // A cleared body sends none, rather than falling back to the contract's.
            inputs.body = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : body
        } else if inputs.body == nil {
            inputs.body = media.flatMap { defaultBody(for: op, mediaType: $0) }
        }
        if let media { inputs.contentType = media }
        inputs.variables = activeVariables.merging(inputs.variables) { _, runtime in runtime }
        inputs.sourceRetrievalURL = currentSource?.remoteURL
        return inputs
    }

    /// Lenient live preview of the URL that Send will produce (unresolved path
    /// tokens stay visible instead of throwing).
    func previewURL(for op: ApiOperation, key: String? = nil, includeURLEdit: Bool = true) -> String {
        let key = requestKey(key, op)
        if includeURLEdit, let edited = edits(for: key).url {
            return RequestBuilder.substitute(edited, variables: activeVariables)
        }
        let op = sendableOperation(op, key: key)
        let inputs = effectiveInputs(for: op, key: key)
        let serverRaw = inputs.serverURL ?? op.servers.first?["url"]?.stringValue ?? ""
        var base = RequestBuilder.resolveServerURL(serverRaw, variables: inputs.variables,
                                                  relativeTo: inputs.sourceRetrievalURL) ?? serverRaw
        while base.hasSuffix("/") { base.removeLast() }

        var path = op.path
        for param in op.parameters where param.location == "path" {
            if let value = inputs.pathParameters[param.name] ?? param.example?.scalarText
                ?? param.schema?["default"]?.scalarText ?? inputs.variables[param.name] {
                let substituted = RequestBuilder.substitute(value, variables: inputs.variables)
                let encoded = substituted.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? substituted
                path = path.replacingOccurrences(of: "{\(param.name)}", with: encoded)
                path = PathSyntax.replacingColonParameter(param.name, with: encoded, in: path)
            }
        }
        path = RequestBuilder.substitute(path, variables: inputs.variables)

        // The items Send builds, so an array parameter shows as the keys it repeats.
        let query = RequestBuilder.queryItems(for: op, inputs: inputs).map { "\($0.name)=\($0.value ?? "")" }
        return base + path + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
    }

    /// cURL for the request as Send would issue it, without its auth and cookies. Built
    /// by the same builder: it used to leave `{{variables}}` in the headers and body,
    /// and leave out the headers the contract declares.
    func cURL(for op: ApiOperation) throws -> String {
        let request = try requestBuilder(for: op, key: requestKey(nil, op), auth: .none, sendsCookies: false)()
        return CodeSnippetGenerator.generate(SnippetRequest(request), language: .curl)
    }

    // MARK: Sending

    /// Sends whatever is open: the current draft, else the selected operation.
    func sendCurrent() {
        if let draft = currentDraft {
            sendDraft(draft)
        } else if let op = selectedOperation {
            send(op)
        }
    }

    var canSendCurrent: Bool { currentDraft != nil || selectedOperation != nil }

    func send(_ op: ApiOperation) {
        let key = currentRequestKey ?? op.id
        execute(key: key,
                build: requestBuilder(for: op, key: key, auth: auth(forKey: key, legacyKey: op.id)))
    }

    /// Builds the request Send issues for `op`, from its edits and inputs as they
    /// are now (captured here, so a send isn't affected by later typing).
    private func requestBuilder(for op: ApiOperation, key: String, auth: AuthProfile,
                                sendsCookies: Bool = true) -> () throws -> URLRequest {
        let edits = edits(for: key)
        var inputs = effectiveInputs(for: op, key: key)
        if sendsCookies { inputs.cookies = cookies(forKey: key) }
        let method = edits.method ?? op.method
        let op = sendableOperation(op, key: key)
        return { [inputs] in
            // The method is set before the request is built, not after: auth is the
            // builder's last step, and an AWS signature covers the method.
            if let editedURL = edits.url {
                return try RequestComposer.editedURLRequest(url: editedURL, method: method, operation: op,
                                                            inputs: inputs, auth: auth)
            }
            var op = op
            op.method = method
            return try RequestBuilder.build(operation: op, inputs: inputs, auth: auth)
        }
    }

    // MARK: Code snippets

    /// The auth Send would use for what's open (none when nothing is open).
    var currentAuth: AuthProfile {
        if let draft = currentDraft { return auth(forKey: RequestKey.draft(draft.id)) }
        guard let op = selectedOperation else { return .none }
        return auth(forKey: currentRequestKey ?? op.id, legacyKey: op.id)
    }

    /// Whether Send adds the open request's own or stored cookies.
    var currentHasCookies: Bool {
        guard let key = currentRequestKey else { return false }
        let cookies = cookies(forKey: key)
        return !cookies.own.isEmpty || cookies.jar?.cookies.isEmpty == false
    }

    /// What's open as Send would issue it now (variables filled in, auth and cookies
    /// applied unless `includeAuth` is false), for the Code panel. Nil when nothing is open.
    func currentSnippetRequest(includeAuth: Bool) throws -> SnippetRequest? {
        let auth = includeAuth ? currentAuth : .none
        if let draft = currentDraft {
            return SnippetRequest(try RequestComposer.draftRequest(draft, variables: activeVariables, auth: auth,
                                                                   cookies: includeAuth ? cookies(forKey: RequestKey.draft(draft.id)) : .init()))
        }
        guard let op = selectedOperation else { return nil }
        return SnippetRequest(try requestBuilder(for: op, key: currentRequestKey ?? op.id, auth: auth,
                                                 sendsCookies: includeAuth)())
    }

    func sendDraft(_ draft: ClientData.DraftRequest) {
        let key = RequestKey.draft(draft.id)
        let variables = activeVariables
        let auth = auth(forKey: key)
        let cookies = cookies(forKey: key)
        execute(key: key) {
            try RequestComposer.draftRequest(draft, variables: variables, auth: auth, cookies: cookies)
        }
    }

    func cancelExecution(for key: String) {
        executionTasks.removeValue(forKey: key)?.cancel()
        executingKeys.remove(key)
    }

    /// Runs one send for `key`. A newer send for the same request cancels the older
    /// one; the task holds the model weakly and is dropped when it finishes.
    private func execute(key: String, build: () throws -> URLRequest) {
        cancelExecution(for: key)
        let request: URLRequest
        do {
            request = try build()
        } catch {
            finishExecution(key: key,
                            result: ExecutionResult(statusCode: 0, headers: [], body: Data(), duration: 0,
                                                    url: "", error: (error as? LocalizedError)?.errorDescription ?? String(describing: error)))
            return
        }
        // Recorded for the response's Request tab: the request as built, sent now.
        let sent = SentRequest(request)
        let allowInsecureHTTP = preferences.allowsInsecureHTTP
        let verifiesCertificates = preferences.verifiesCertificates
        let owner = collectionId(forRequestKey: key)
        let jar = cookies(forKey: key).jar
        executingKeys.insert(key)
        executionTasks[key] = Task { [weak self] in
            let result = await RequestExecutor.execute(request, allowInsecureHTTP: allowInsecureHTTP,
                                                       verifiesCertificates: verifiesCertificates, jar: jar)
            guard !Task.isCancelled else { return }
            if let owner, jar != nil, !result.cookies.isEmpty { self?.cookieJarChanged(owner) }
            self?.finishExecution(key: key, result: result, request: sent)
        }
    }

    private func finishExecution(key: String, result: ExecutionResult,
                                 request: SentRequest? = nil) {
        executionTasks.removeValue(forKey: key)
        executingKeys.remove(key)
        executionByRequest[key] = RequestRun(result: result, request: request)
        lastStatusByRequest[key] = result.statusCode
    }
}

private extension JSONValue {
    /// Scalar values as they appear in a URL; nil for objects, arrays and null.
    var scalarText: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }
}

/// A request's auth setting: inherit the collection's, or its own override.
enum RequestAuth {
    case inherit
    case custom(AuthProfile)
}

/// Keys for auth settings that aren't a request reference.
enum AuthKey {
    static func collection(_ id: String) -> String { "collection:\(id)" }
}

/// Keychain encoding of an auth setting. Older versions stored a bare bearer token
/// string under the same account; that still decodes as a bearer override. "No auth"
/// and "inherit" are stored explicitly, so neither is undone by the legacy fallback.
enum StoredAuth {
    static func encode(_ auth: RequestAuth) -> String {
        let object: JSONValue
        switch auth {
        case .inherit: object = ["type": "inherit"]
        case .custom(.none): object = ["type": "none"]
        case .custom(.bearer(let token)): object = ["type": "bearer", "token": .string(token)]
        case .custom(.basic(let username, let password)):
            object = ["type": "basic", "username": .string(username), "password": .string(password)]
        case .custom(.apiKey(let header, let value)):
            object = ["type": "apiKey", "header": .string(header), "value": .string(value)]
        case .custom(.awsSignature(let aws)):
            object = ["type": "awsSignature", "accessKey": .string(aws.accessKey), "secretKey": .string(aws.secretKey),
                      "sessionToken": .string(aws.sessionToken), "region": .string(aws.region),
                      "service": .string(aws.service)]
        }
        return object.serialized(pretty: false)
    }

    static func decode(_ stored: String?) -> RequestAuth? {
        guard let stored, !stored.isEmpty else { return nil }
        guard stored.hasPrefix("{"), let value = try? JSONValue.parse(stored),
              let type = value["type"]?.stringValue else {
            return .custom(.bearer(token: stored))
        }
        let field = { (name: String) in value[name]?.stringValue ?? "" }
        switch type {
        case "inherit": return .inherit
        case "none": return .custom(AuthProfile.none)
        case "bearer": return .custom(.bearer(token: field("token")))
        case "basic": return .custom(.basic(username: field("username"), password: field("password")))
        case "apiKey": return .custom(.apiKey(header: field("header"), value: field("value")))
        case "awsSignature":
            return .custom(.awsSignature(.init(accessKey: field("accessKey"), secretKey: field("secretKey"),
                                               sessionToken: field("sessionToken"), region: field("region"),
                                               service: field("service"))))
        default: return nil
        }
    }
}
