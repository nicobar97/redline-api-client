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
        parameters += parts.query.map { parameter(name: $0.name, location: "query", example: $0.value) }
        var authorization: String?
        var contentType: String?
        for (name, value) in headers.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            switch name.lowercased() {
            case "authorization": authorization = value
            case "content-type": contentType = value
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
        return Result(method: method.uppercased(), path: parts.path, operation: operation, authorization: authorization)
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
        document.actions.first { $0.target == Self.pathsTarget }?
            .update?[path]?.value(atKeyPath: OperationLocation.pathItemKeys(method: method))?.objectValue
    }

    /// Creates — or wholesale replaces — a workspace-owned operation.
    public mutating func setCreatedOperation(_ operation: JSONObject, method: String, path: String,
                                             description: String? = nil) {
        var op = operation
        if op["operationId"] == nil { op.set("operationId", .string("redline-\(UUID().uuidString.prefix(8).lowercased())")) }
        op.set("x-redline-created", .bool(true))
        if let i = document.actions.firstIndex(where: { $0.target == Self.pathsTarget && !$0.isRemoval && $0.copy == nil }),
           var paths = document.actions[i].update?.objectValue {
            var pathItem = paths[path]?.objectValue ?? JSONObject()
            Self.setOperation(op, method: method, in: &pathItem)
            paths.set(path, .object(pathItem))
            document.actions[i].update = .object(paths)
        } else {
            // One action holds every created operation, so it gets a stable label.
            var pathItem = JSONObject()
            Self.setOperation(op, method: method, in: &pathItem)
            document.actions.append(OverlayDocument.Action(
                target: Self.pathsTarget, description: description ?? "Requests created in Redline",
                update: .object(JSONObject([(path, .object(pathItem))]))))
        }
    }

    /// Prunes one workspace-created method/path, dropping empty path items and the
    /// `$.paths` action itself when it becomes empty.
    public mutating func removeCreatedOperation(method: String, path: String) {
        guard let i = document.actions.firstIndex(where: { $0.target == Self.pathsTarget }),
              var paths = document.actions[i].update?.objectValue,
              var pathItem = paths[path]?.objectValue else { return }
        Self.removeOperation(method: method, from: &pathItem)
        if pathItem.isEmpty { paths.remove(path) } else { paths.set(path, .object(pathItem)) }
        if paths.isEmpty {
            document.actions.remove(at: i)
        } else {
            document.actions[i].update = .object(paths)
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
    public mutating func apply(_ patch: OperationPatch, method: String, path: String,
                               effective: JSONObject, source: JSONObject?) {
        guard !patch.isEmpty else { return }
        if var owned = createdOperation(method: method, path: path) {
            Self.patch(&owned, with: patch)
            setCreatedOperation(owned, method: method, path: path)
        } else {
            applyToProviderOperation(patch, method: method, path: path, effective: effective, source: source ?? JSONObject())
        }
    }

    /// In-place edit of an operation object we own.
    static func patch(_ op: inout JSONObject, with patch: OperationPatch) {
        if let summary = patch.summary { op.set("summary", .string(summary)) }
        if let description = patch.description { op.set("description", .string(description)) }
        switch patch.server {
        case .set(let url): op.set("servers", [["url": .string(url)]])
        case .useDocumentDefault: op.remove("servers")
        case nil: break
        }

        var parameters = op["parameters"]?.arrayValue ?? []
        func index(of key: OperationPatch.ParameterKey) -> Int? {
            parameters.firstIndex { $0["name"]?.stringValue == key.name && $0["in"]?.stringValue == key.location }
        }
        func setExample(_ value: String, at i: Int) {
            guard var param = parameters[i].objectValue else { return }
            if value.isEmpty { param.remove("example") } else { param.set("example", .string(value)) }
            parameters[i] = .object(param)
        }
        for (key, value) in patch.parameterExamples {
            if let i = index(of: key) { setExample(value, at: i) }
        }
        for (key, value) in patch.addedParameters.sorted(by: { ($0.key.location, $0.key.name) < ($1.key.location, $1.key.name) }) {
            if let i = index(of: key) {
                setExample(value, at: i)
            } else {
                parameters.append(OperationDraftConverter.parameter(name: key.name, location: key.location, example: value))
            }
        }
        parameters.removeAll { param in
            patch.removedParameters.contains(.init(location: param["in"]?.stringValue ?? "",
                                                   name: param["name"]?.stringValue ?? ""))
        }
        if parameters.isEmpty { op.remove("parameters") } else { op.set("parameters", .array(parameters)) }

        if patch.removesBody {
            op.remove("requestBody")
        } else if let (media, example) = patch.body {
            var requestBody = op["requestBody"]?.objectValue ?? JSONObject()
            var content = requestBody["content"]?.objectValue ?? JSONObject()
            var mediaObject = content[media]?.objectValue ?? JSONObject()
            mediaObject.set("example", example)
            content.set(media, .object(mediaObject))
            requestBody.set("content", .object(content))
            op.set("requestBody", .object(requestBody))
        }
    }

    private mutating func applyToProviderOperation(_ patch: OperationPatch, method: String, path: String,
                                                   effective: JSONObject, source: JSONObject) {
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
        // them; provider ones through a name+in filter (a `$ref`/path-level parameter
        // doesn't match it and shows up as orphaned in Diagnostics, never silently lost).
        let present = Set((effective["parameters"]?.arrayValue ?? []).compactMap(Self.parameterKey))
        var examples = patch.parameterExamples
        var added: [JSONValue] = []
        for (key, value) in patch.addedParameters.sorted(by: { ($0.key.location, $0.key.name) < ($1.key.location, $1.key.name) }) {
            if present.contains(key) {
                examples[key] = value
            } else {
                added.append(OperationDraftConverter.parameter(name: key.name, location: key.location, example: value))
            }
        }
        for (key, value) in examples {
            if editAddedParameter(key, method: method, path: path, setExample: value) { continue }
            let paramTarget = Self.parameterTarget(method: method, path: path, parameterName: key.name, location: key.location)
            if value.isEmpty {
                removeUpdateKey("example", target: paramTarget)
            } else {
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
            if editAddedParameter(key, method: method, path: path, setExample: nil) { continue }
            let paramTarget = Self.parameterTarget(method: method, path: path, parameterName: key.name, location: key.location)
            document.actions.removeAll { $0.target == paramTarget }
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
            if let sourceMedia = source["requestBody"]?["content"]?[media] {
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
