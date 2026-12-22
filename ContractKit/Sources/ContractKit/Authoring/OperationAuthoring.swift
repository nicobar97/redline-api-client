import Foundation

// MARK: - Workspace-created sources

/// A collection created in the app (not imported) still owns a real OpenAPI source:
/// a minimal, valid document with no operations. Every request in it is an
/// Overlay-created operation, so it is edited, saved, synced and exported exactly
/// like a request in an imported collection.
public enum WorkspaceSource {
    /// Marks a source document as created in the workspace (vs. imported).
    public static let marker = "x-redline-workspace"

    public static func emptyDocument(title: String) -> JSONValue {
        [
            "openapi": "3.1.0",
            "info": ["title": .string(title), "version": "1.0.0"],
            "paths": .object(JSONObject()),
            marker: true,
        ]
    }

    public static func emptyDocumentData(title: String) -> Data {
        Data(emptyDocument(title: title).serialized().utf8)
    }

    public static func isWorkspaceDocument(_ document: JSONValue) -> Bool {
        document[marker]?.boolValue == true
    }
}

// MARK: - URL splitting

/// A request URL split into server, contract path and query — tolerant of
/// `{{variable}}` placeholders, which `URLComponents` rejects.
public struct RequestURLParts: Equatable, Sendable {
    public var server: String?
    public var path: String
    public var query: [QueryItem]

    public struct QueryItem: Equatable, Sendable {
        public var name: String
        public var value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }

    public init(server: String?, path: String, query: [QueryItem]) {
        self.server = server
        self.path = path
        self.query = query
    }

    /// `https://api.example.com/v1/items?limit=10` → server `https://api.example.com`,
    /// path `/v1/items`, query `limit=10`. A leading `{{baseUrl}}` (or any segment
    /// before the first `/`) is treated as the server; a URL starting with `/` has none.
    public static func parse(_ url: String) -> RequestURLParts {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }

        var queryText = ""
        if let mark = text.firstIndex(of: "?") {
            queryText = String(text[text.index(after: mark)...])
            text = String(text[..<mark])
        }

        var server: String?
        var path = text
        if let scheme = text.range(of: "://") {
            let afterScheme = text[scheme.upperBound...]
            let slash = afterScheme.firstIndex(of: "/") ?? text.endIndex
            server = String(text[..<slash])
            path = String(text[slash...])
        } else if !text.hasPrefix("/") {
            let slash = text.firstIndex(of: "/") ?? text.endIndex
            let prefix = String(text[..<slash])
            server = prefix.isEmpty ? nil : prefix
            path = String(text[slash...])
        }
        if path.isEmpty { path = "/" }

        let query = queryText.split(separator: "&", omittingEmptySubsequences: true).map { pair -> QueryItem in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let decode = { (s: Substring) in
                String(s).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s)
            }
            return QueryItem(name: decode(parts[0]), value: parts.count > 1 ? decode(parts[1]) : "")
        }
        return RequestURLParts(server: server, path: path, query: query)
    }
}

// MARK: - Free-form request → OpenAPI operation

/// Converts a free-form request (pasted cURL, legacy workspace draft) into an
/// OpenAPI operation object, so it lives in the Overlay like any other request.
public enum OperationDraftConverter {
    public struct Result: Sendable {
        public var method: String
        public var path: String
        public var operation: JSONObject
        /// The `Authorization` header value, kept out of the operation: credentials
        /// belong in the Keychain, never in the Overlay (rule 8).
        public var authorization: String?
        /// The `Cookie` header's cookies: credentials too, kept out for the same reason.
        public var cookies: [CookiePair] = []
    }

    /// `pathVariables` gives example values for Postman-style `:name` segments, which
    /// become OpenAPI `{name}` path parameters.
    public static func convert(name: String, method: String, url: String,
                               headers: [String: String], body: String?,
                               pathVariables: [String: String] = [:]) -> Result {
        var parts = RequestURLParts.parse(url)
        var operation = JSONObject()
        operation.set("summary", .string(name))
        if let server = parts.server {
            operation.set("servers", [["url": .string(server)]])
        }

        var parameters: [JSONValue] = []
        var segments = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in segments.indices where segments[i].hasPrefix(":") && segments[i].count > 1 {
            let name = String(segments[i].dropFirst())
            segments[i] = "{\(name)}"
            var param = parameter(name: name, location: "path", example: pathVariables[name] ?? "").objectValue!
            param.set("required", true)
            if (pathVariables[name] ?? "").isEmpty { param.remove("example") }
            parameters.append(.object(param))
        }
        parts.path = segments.joined(separator: "/")
        // A parameter is unique by name in OpenAPI, so a repeated key (`tag=a&tag=b`) is
        // one array parameter, which is sent as repeated keys again.
        let values = Dictionary(grouping: parts.query, by: \.name)
        var seen = Set<String>()
        for item in parts.query where seen.insert(item.name).inserted {
            var param = parameter(name: item.name, location: "query", example: item.value)
            if let repeated = values[item.name], repeated.count > 1 {
                param = repeating(param, values: repeated.map(\.value))
            }
            parameters.append(param)
        }
        var authorization: String?
        var contentType: String?
        var cookies: [CookiePair] = []
        for (name, value) in headers.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            switch name.lowercased() {
            case "authorization": authorization = value
            case "content-type": contentType = value
            case "cookie": cookies = CookiePair.merging(CookiePair.parse(value))
            default: parameters.append(parameter(name: name, location: "header", example: value))
            }
        }
        if !parameters.isEmpty { operation.set("parameters", .array(parameters)) }

        if let body, !body.isEmpty {
            let media = contentType?.split(separator: ";").first.map { String($0).trimmingCharacters(in: .whitespaces) }
                ?? "application/json"
            let example = (try? JSONValue.parse(Data(body.utf8))) ?? .string(body)
            operation.set("requestBody", ["content": .object(JSONObject([(key: media, value: ["example": example] as JSONValue)]))])
        }
        operation.set("responses", ["200": ["description": "OK"]])
        return Result(method: method.uppercased(), path: parts.path, operation: operation,
                      authorization: authorization, cookies: cookies)
    }

    /// `parameter` holding several values, sent as repeated keys.
    static func repeating(_ parameter: JSONValue, values: [String]) -> JSONValue {
        guard var object = parameter.objectValue else { return parameter }
        object.set("schema", ["type": "array", "items": ["type": "string"]])
        object.set("example", .array(values.map { .string($0) }))
        return .object(object)
    }

    public static func parameter(name: String, location: String, example: String) -> JSONValue {
        ["name": .string(name), "in": .string(location), "schema": ["type": "string"], "example": .string(example)]
    }
}

// MARK: - Editing operations through the Overlay

/// A structured set of edits to one operation, compiled into Overlay actions by
/// `OverlayAuthor.apply(_:method:path:effective:)`.
public struct OperationPatch: Equatable, Sendable {
    public enum ServerChange: Equatable, Sendable {
        case set(String)
        /// Drop the request's own server so the document's servers apply again.
        case useDocumentDefault
    }

    public struct ParameterKey: Hashable, Sendable {
        public var location: String
        public var name: String
        public init(location: String, name: String) { self.location = location; self.name = name }
    }

    public var summary: String?
    public var description: String?
    public var server: ServerChange?
    /// New example per parameter; an empty string clears the customization.
    public var parameterExamples: [ParameterKey: String] = [:]
    /// Parameters to add (name → example), per location. Names that already exist
    /// on the operation update that parameter's example instead of duplicating it.
    public var addedParameters: [ParameterKey: String] = [:]
    public var removedParameters: Set<ParameterKey> = []
    /// Values of the query keys in `addedParameters` that repeat (`tag=a&tag=b`): saved
    /// as an array parameter, so they are sent as repeated keys again.
    public var repeatedQuery: [String: [String]] = [:]
    /// Request body example for a media type.
    public var body: (mediaType: String, example: JSONValue)? {
        get { bodyMediaType.flatMap { media in bodyExample.map { (media, $0) } } }
        set { bodyMediaType = newValue?.mediaType; bodyExample = newValue?.example }
    }
    private var bodyMediaType: String?
    private var bodyExample: JSONValue?
    /// Unset the body: a body this request owns (created operation, or one the
    /// Overlay added) goes away; on a body the provider declares, only the Overlay's
    /// changes go, so the contract's own body comes back. Wins over `body`.
    public var removesBody = false

    public init() {}

    public var isEmpty: Bool { self == OperationPatch() }
}

extension OverlayAuthor {
    // MARK: Workspace-created operations

    /// Workspace-created operations are merged into `$.paths`: Overlay `update` only
    /// merges into MATCHED nodes, so targeting the absent operation directly would be
    /// a silent no-op (orphan). `$.paths` exists, and object merge adds the entry.
    static let pathsTarget = "$.paths"

    /// The created operation object for method + path, if this Overlay owns one.
    public func createdOperation(method: String, path: String) -> JSONObject? {
        let keys = [path] + OperationLocation.pathItemKeys(method: method)
        return createdPathActions(path).lazy
            .compactMap { document.actions[$0].update?.value(atKeyPath: keys)?.objectValue }.first
    }

    /// The `$.paths` updates that hold `path`.
    private func createdPathActions(_ path: String) -> [Int] {
        document.actions.indices.filter { i in
            let action = document.actions[i]
            return action.target == Self.pathsTarget && !action.isRemoval && action.update?[path] != nil
        }
    }

    /// Creates — or wholesale replaces — a workspace-owned operation.
    ///
    /// Each created path has its own `$.paths` action: an action applies as a whole or
    /// not at all, so when the provider adds the same operation with a shape that can't
    /// be merged, only that request is affected.
    public mutating func setCreatedOperation(_ operation: JSONObject, method: String, path: String,
                                             description: String? = nil) {
        var op = operation
        if op["operationId"] == nil { op.set("operationId", .string("redline-\(UUID().uuidString.prefix(8).lowercased())")) }
        op.set("x-redline-created", .bool(true))
        splitCreatedPaths()
        if let i = createdPathActions(path).first, var paths = document.actions[i].update?.objectValue {
            var pathItem = paths[path]?.objectValue ?? JSONObject()
            Self.setOperation(op, method: method, in: &pathItem)
            paths.set(path, .object(pathItem))
            document.actions[i].update = .object(paths)
        } else {
            var pathItem = JSONObject()
            Self.setOperation(op, method: method, in: &pathItem)
            document.actions.append(OverlayDocument.Action(
                target: Self.pathsTarget, description: description ?? "Created in Redline: \(path)",
                update: .object(JSONObject([(path, .object(pathItem))]))))
        }
    }

    /// Overlays saved by earlier versions hold every created request in one action.
    /// One action per path, in the same place, applies the same way.
    private mutating func splitCreatedPaths() {
        func isShared(_ action: OverlayDocument.Action) -> Bool {
            action.target == Self.pathsTarget && !action.isRemoval && action.description == "Requests created in Redline"
                && action.extraFields.isEmpty && (action.update?.objectValue?.count ?? 0) > 1
        }
        guard document.actions.contains(where: isShared) else { return }
        document.actions = document.actions.flatMap { action -> [OverlayDocument.Action] in
            guard isShared(action), let paths = action.update?.objectValue else { return [action] }
            return paths.entries.map { path, item in
                .init(target: Self.pathsTarget, description: "Created in Redline: \(path)",
                      update: .object(JSONObject([(path, item)])))
            }
        }
    }

    /// Prunes one workspace-created method/path, dropping empty path items and the
    /// `$.paths` action itself when it becomes empty.
    public mutating func removeCreatedOperation(method: String, path: String) {
        for i in createdPathActions(path).reversed() {
            guard var paths = document.actions[i].update?.objectValue,
                  var pathItem = paths[path]?.objectValue else { continue }
            Self.removeOperation(method: method, from: &pathItem)
            if pathItem.isEmpty { paths.remove(path) } else { paths.set(path, .object(pathItem)) }
            if paths.isEmpty {
                document.actions.remove(at: i)
            } else {
                document.actions[i].update = .object(paths)
            }
        }
    }

    /// Standard methods are path-item fields; any other goes under
    /// `additionalOperations` (OpenAPI 3.2), keeping its capitalization.
    static func setOperation(_ op: JSONObject, method: String, in pathItem: inout JSONObject) {
        guard !OperationLocation.isStandard(method) else {
            pathItem.set(method.lowercased(), .object(op)); return
        }
        var extra = pathItem[OperationLocation.additionalOperationsKey]?.objectValue ?? JSONObject()
        extra.set(method, .object(op))
        pathItem.set(OperationLocation.additionalOperationsKey, .object(extra))
    }

    static func removeOperation(method: String, from pathItem: inout JSONObject) {
        guard !OperationLocation.isStandard(method) else { pathItem.remove(method.lowercased()); return }
        guard var extra = pathItem[OperationLocation.additionalOperationsKey]?.objectValue else { return }
        extra.remove(method)
        if extra.isEmpty { pathItem.remove(OperationLocation.additionalOperationsKey) }
        else { pathItem.set(OperationLocation.additionalOperationsKey, .object(extra)) }
    }

    /// Removes every action whose target is `target` or below it.
    public mutating func removeActions(under target: String) {
        document.actions.removeAll { $0.target.hasPrefix(target) }
    }

    /// Removes one key from the object `update` of the action at `target`,
    /// dropping the action when nothing is left.
    public mutating func removeUpdateKey(_ key: String, target: String) {
        guard let i = document.actions.firstIndex(where: { $0.target == target && !$0.isRemoval }),
              var update = document.actions[i].update?.objectValue else { return }
        update.remove(key)
        if update.isEmpty {
            document.actions.remove(at: i)
        } else {
            document.actions[i].update = .object(update)
        }
    }

    // MARK: Applying a patch

    /// Compiles `patch` into the Overlay.
    ///
    /// - Workspace-created operations are owned outright: the patch rewrites the
    ///   operation object inside the `$.paths` action, so values are replaced, never
    ///   merged or concatenated.
    /// - Provider operations get targeted actions that never orphan: missing members
    ///   (`parameters`, `servers`, `requestBody`) are added through an update on the
    ///   operation itself, existing ones are changed in place, and examples are
    ///   replaced (removal then update) instead of object-merged.
    ///
    /// `effective` is the operation as it currently appears with this Overlay applied;
    /// `source` is the same operation in the provider snapshot (nil when it doesn't
    /// exist there). Which actions are emitted is decided from `source`, so a second
    /// save never targets something only the first save created.
    ///
    /// `resolver` reads the effective document. Without it, parameters and bodies the
    /// operation shares with others (a `$ref`, or declared on the path) can't be edited.
    @discardableResult
    public mutating func apply(_ patch: OperationPatch, method: String, path: String,
                               effective: JSONObject, source: JSONObject?,
                               resolver: SchemaResolver? = nil) -> PatchResult {
        guard !patch.isEmpty else { return PatchResult() }
        let shared = SharedParts(resolver: resolver, path: path)
        if var owned = createdOperation(method: method, path: path) {
            Self.patch(&owned, with: patch, shared: shared)
            setCreatedOperation(owned, method: method, path: path)
        } else {
            applyToProviderOperation(patch, method: method, path: path, effective: effective,
                                     source: source ?? JSONObject(), shared: shared)
        }
        // A parameter declared on the path applies to all of its operations, and OpenAPI
        // has no way to leave it out of one.
        let unremovable = patch.removedParameters.filter { shared.pathParameter($0) != nil }
        return PatchResult(unremovableParameters: unremovable.sorted { ($0.location, $0.name) < ($1.location, $1.name) })
    }

    /// What a patch could not do.
    public struct PatchResult: Equatable, Sendable {
        /// Parameters the patch removes but the path declares for all of its operations:
        /// they stay (an operation-level edit of one is dropped).
        public var unremovableParameters: [OperationPatch.ParameterKey] = []
    }

    /// The definitions an operation uses without holding them itself.
    struct SharedParts {
        var resolver: SchemaResolver?
        var path: String

        /// The parameter `value` refers to; `value` itself when it isn't a `$ref`.
        func resolved(_ value: JSONValue) -> JSONValue { resolver?.resolve(value) ?? value }

        func pathParameter(_ key: OperationPatch.ParameterKey) -> JSONObject? {
            resolver?.document["paths"]?[path]?["parameters"]?.arrayValue?.lazy.map(resolved)
                .first { OverlayAuthor.parameterKey($0) == key }?.objectValue
        }

        /// The full request body behind a `$ref`; nil when `body` isn't one, or it leads nowhere.
        func referencedBody(_ body: JSONValue?) -> JSONObject? {
            guard let body, body["$ref"] != nil, let object = resolved(body).objectValue, object["$ref"] == nil else { return nil }
            return object
        }
    }

    /// In-place edit of an operation object we own.
    static func patch(_ op: inout JSONObject, with patch: OperationPatch, shared: SharedParts) {
        if let summary = patch.summary { op.set("summary", .string(summary)) }
        if let description = patch.description { op.set("description", .string(description)) }
        switch patch.server {
        case .set(let url): op.set("servers", [["url": .string(url)]])
        case .useDocumentDefault: op.remove("servers")
        case nil: break
        }

        var parameters = op["parameters"]?.arrayValue ?? []
        func index(of key: OperationPatch.ParameterKey) -> Int? {
            parameters.firstIndex { parameterKey(shared.resolved($0)) == key }
        }
        // A `$ref` is replaced by the parameter it refers to: the example is this request's.
        func setExample(_ value: String, at i: Int) {
            guard var param = shared.resolved(parameters[i]).objectValue else { return }
            if value.isEmpty { param.remove("example") } else { param.set("example", .string(value)) }
            parameters[i] = .object(param)
        }
        for (key, value) in patch.parameterExamples {
            if let i = index(of: key) {
                setExample(value, at: i)
            } else if !value.isEmpty, var param = shared.pathParameter(key) {
                param.set("example", .string(value))
                parameters.append(.object(param))
            }
        }
        for (key, value) in patch.addedParameters.sorted(by: { ($0.key.location, $0.key.name) < ($1.key.location, $1.key.name) }) {
            if let i = index(of: key) {
                setExample(value, at: i)
            } else if var param = shared.pathParameter(key) {
                param.set("example", .string(value))
                parameters.append(.object(param))
            } else {
                parameters.append(OperationDraftConverter.parameter(name: key.name, location: key.location, example: value))
            }
            if key.location == "query", let values = patch.repeatedQuery[key.name], let i = index(of: key) {
                parameters[i] = OperationDraftConverter.repeating(shared.resolved(parameters[i]), values: values)
            }
        }
        parameters.removeAll { param in
            parameterKey(shared.resolved(param)).map(patch.removedParameters.contains) ?? false
        }
        if parameters.isEmpty { op.remove("parameters") } else { op.set("parameters", .array(parameters)) }

        if patch.removesBody {
            op.remove("requestBody")
        } else if let (media, example) = patch.body {
            var requestBody = shared.referencedBody(op["requestBody"]) ?? op["requestBody"]?.objectValue ?? JSONObject()
            var content = requestBody["content"]?.objectValue ?? JSONObject()
            var mediaObject = content[media]?.objectValue ?? JSONObject()
            mediaObject.set("example", example)
            content.set(media, .object(mediaObject))
            requestBody.set("content", .object(content))
            op.set("requestBody", .object(requestBody))
        }
    }

    private mutating func applyToProviderOperation(_ patch: OperationPatch, method: String, path: String,
                                                   effective: JSONObject, source: JSONObject, shared: SharedParts) {
        let target = Self.operationTarget(method: method, path: path)
        let label = "\(method.uppercased()) \(path)"

        var update = JSONObject()
        if let summary = patch.summary { update.set("summary", .string(summary)) }
        if let description = patch.description { update.set("description", .string(description)) }
        if !update.isEmpty { setUpdate(target: target, value: .object(update), description: "Edited \(label)") }

        // Servers: never array-merge (that would concatenate a second entry).
        switch patch.server {
        case .set(let url):
            if source["servers"]?.arrayValue?.isEmpty == false {
                setUpdate(target: target + ".servers[0].url", value: .string(url), description: "Server for \(label)")
            } else {
                replaceUpdateKey("servers", with: [["url": .string(url)]], target: target, description: "Server for \(label)")
            }
        case .useDocumentDefault:
            removeUpdateKey("servers", target: target)
            clearCustomizations(target: target + ".servers[0].url")
        case nil:
            break
        }

        // Parameters. Ones this Overlay added are edited inside the action that added
        // them. A provider one is edited through a name+in filter; one the operation only
        // refers to, or gets from its path, is copied into the operation first, because
        // that filter doesn't match it and the shared definition serves other operations.
        let present = Set((effective["parameters"]?.arrayValue ?? []).compactMap(Self.parameterKey))
        let sourceParameters = source["parameters"]?.arrayValue ?? []
        var added: [JSONValue] = []
        let edits = patch.parameterExamples.map { (key: $0.key, value: $0.value, isAddition: false) }
            + patch.addedParameters.map { (key: $0.key, value: $0.value, isAddition: true) }
        for (key, value, isAddition) in edits.sorted(by: { ($0.key.location, $0.key.name) < ($1.key.location, $1.key.name) }) {
            let paramTarget = Self.parameterTarget(method: method, path: path, parameterName: key.name, location: key.location)
            let own = sourceParameters.first { Self.parameterKey($0) == key }
            let reference = sourceParameters.first { $0["$ref"] != nil && Self.parameterKey(shared.resolved($0)) == key }

            if own == nil, var param = reference.flatMap({ shared.resolved($0).objectValue }) ?? shared.pathParameter(key) {
                let referenceTarget = reference.flatMap { Self.referenceTarget($0, under: target) }
                if value.isEmpty {
                    _ = editAddedParameter(key, method: method, path: path, setExample: nil)
                    if let referenceTarget { clearCustomizations(target: referenceTarget) }
                } else {
                    if let referenceTarget { setRemoval(target: referenceTarget, description: "Own \(key.location) \(key.name) for \(label)") }
                    if editAddedParameter(key, method: method, path: path, setExample: value) { continue }
                    param.set("example", .string(value))
                    added.append(.object(param))
                }
                continue
            }
            // Adding back a provider parameter: undo its removal, wherever that is.
            if isAddition, own != nil { document.actions.removeAll { $0.target == paramTarget && $0.isRemoval } }
            if editAddedParameter(key, method: method, path: path, setExample: value) { continue }
            if isAddition, own == nil, !present.contains(key) {
                let param = OperationDraftConverter.parameter(name: key.name, location: key.location, example: value)
                let repeated = key.location == "query" ? patch.repeatedQuery[key.name] : nil
                added.append(repeated.map { OperationDraftConverter.repeating(param, values: $0) } ?? param)
                continue
            }
            let exampleTarget = paramTarget + ".example"
            if value.isEmpty {
                removeUpdateKey("example", target: paramTarget)
                clearCustomizations(target: exampleTarget)
            } else {
                // Text can't be merged into an array or object example: that one goes first.
                if own?["example"]?.arrayValue != nil || own?["example"]?.objectValue != nil,
                   !document.actions.contains(where: { $0.target == exampleTarget && $0.isRemoval }) {
                    let i = document.actions.firstIndex { $0.target == paramTarget } ?? document.actions.endIndex
                    document.actions.insert(.init(target: exampleTarget, remove: true), at: i)
                }
                setUpdate(target: paramTarget, value: ["example": .string(value)],
                          description: "Example for \(key.location) \(key.name) of \(label)")
            }
        }
        if !added.isEmpty {
            if source["parameters"] != nil {
                setUpdate(target: target + ".parameters", value: .array(added), description: "Added parameters to \(label)")
            } else {
                setUpdate(target: target, value: ["parameters": .array(added)], description: "Added parameters to \(label)")
            }
        }
        for key in patch.removedParameters {
            let wasAdded = editAddedParameter(key, method: method, path: path, setExample: nil)
            if let reference = sourceParameters.first(where: { $0["$ref"] != nil && Self.parameterKey(shared.resolved($0)) == key }),
               let referenceTarget = Self.referenceTarget(reference, under: target) {
                setRemoval(target: referenceTarget, description: "Removed \(key.location) \(key.name) from \(label)")
                continue
            }
            if wasAdded || shared.pathParameter(key) != nil { continue }
            let paramTarget = Self.parameterTarget(method: method, path: path, parameterName: key.name, location: key.location)
            document.actions.removeAll { $0.target == paramTarget || $0.target == paramTarget + ".example" }
            setRemoval(target: paramTarget, description: "Removed \(key.location) \(key.name) from \(label)")
        }

        // Body removal: drop what the Overlay did to the body, never the provider's.
        if patch.removesBody {
            removeActions(under: target + "['requestBody']")
            removeUpdateKey("requestBody", target: target)
        } else if let (media, example) = patch.body {
            // Body: replace the example, never object-merge it into the previous one.
            let bodyUpdate: JSONValue = ["example": example]
            let contentTarget = target + "['requestBody']['content']"
            let mediaTarget = contentTarget + "['\(Self.escape(media))']"
            if var body = shared.referencedBody(source["requestBody"]) {
                // A body shared through a `$ref`: this operation gets its own copy, schemas
                // and other media types included, with its examples (saved earlier, or new).
                var content = body["content"]?.objectValue ?? JSONObject()
                func setExample(_ value: JSONValue, for media: String) {
                    var mediaObject = shared.resolved(content[media] ?? [:]).objectValue ?? JSONObject()
                    mediaObject.set("example", value)
                    content.set(media, .object(mediaObject))
                }
                for (media, value) in effective["requestBody"]?["content"]?.objectValue?.entries ?? [] {
                    if let saved = value["example"] { setExample(saved, for: media) }
                }
                setExample(example, for: media)
                body.set("content", .object(content))
                setRemoval(target: target + "['requestBody']['$ref']", description: "Own request body for \(label)")
                replaceUpdateKey("requestBody", with: .object(body), target: target, description: "Body example for \(label)")
            } else if let sourceMedia = source["requestBody"]?["content"]?[media] {
                document.actions.removeAll { $0.target == mediaTarget || $0.target == mediaTarget + ".example" }
                if sourceMedia["example"] != nil {
                    document.actions.append(.init(target: mediaTarget + ".example", remove: true))
                }
                document.actions.append(.init(target: mediaTarget, description: "Body example for \(label)", update: bodyUpdate))
            } else if source["requestBody"]?["content"] != nil {
                replaceUpdateKey(media, with: bodyUpdate, target: contentTarget, description: "Body example for \(label)")
            } else {
                replaceUpdateKey("requestBody", with: ["content": .object(JSONObject([(key: media, value: bodyUpdate)]))],
                                 target: target, description: "Body example for \(label)")
            }
        }
    }

    /// Targets the `$ref` entry `parameter` of the operation at `target`.
    private static func referenceTarget(_ parameter: JSONValue, under target: String) -> String? {
        parameter["$ref"]?.stringValue.map { "\(target).parameters[?@['$ref'] == '\(escape($0))']" }
    }

    static func parameterKey(_ param: JSONValue) -> OperationPatch.ParameterKey? {
        guard let name = param["name"]?.stringValue, let location = param["in"]?.stringValue else { return nil }
        return .init(location: location, name: name)
    }

    /// Finds `key` among the parameters this Overlay added to the operation (an
    /// operation update's `parameters`, or a `.parameters` array update) and sets its
    /// example — or removes it when `setExample` is nil. False when not found.
    private mutating func editAddedParameter(_ key: OperationPatch.ParameterKey, method: String, path: String,
                                             setExample value: String?) -> Bool {
        let target = Self.operationTarget(method: method, path: path)
        for i in document.actions.indices where !document.actions[i].isRemoval {
            let action = document.actions[i]
            let inOperationUpdate = action.target == target
            guard inOperationUpdate || action.target == target + ".parameters",
                  var params = (inOperationUpdate ? action.update?["parameters"] : action.update)?.arrayValue,
                  let j = params.firstIndex(where: { Self.parameterKey($0) == key }) else { continue }
            if let value, var param = params[j].objectValue {
                if value.isEmpty { param.remove("example") } else { param.set("example", .string(value)) }
                params[j] = .object(param)
            } else {
                params.remove(at: j)
            }
            if inOperationUpdate {
                if params.isEmpty {
                    removeUpdateKey("parameters", target: target)
                } else {
                    replaceUpdateKey("parameters", with: .array(params), target: target, description: "")
                }
            } else if params.isEmpty {
                document.actions.remove(at: i)
            } else {
                document.actions[i].update = .array(params)
            }
            return true
        }
        return false
    }

    /// Sets `key` in the update of the action at `target`, replacing (not merging)
    /// any previous value for that key.
    private mutating func replaceUpdateKey(_ key: String, with value: JSONValue, target: String, description: String) {
        if let i = document.actions.firstIndex(where: { $0.target == target && !$0.isRemoval && $0.copy == nil }),
           var update = document.actions[i].update?.objectValue {
            update.set(key, value)
            document.actions[i].update = .object(update)
        } else {
            document.actions.append(.init(target: target, description: description,
                                          update: .object(JSONObject([(key, value)]))))
        }
    }
}
