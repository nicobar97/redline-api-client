import Foundation

/// The internal domain projection (brief §3.5). Derived from the *effective* document
/// for UI, navigation, validation and execution. NEVER used to reconstruct or export
/// the OpenAPI document.
public struct ApiProjection: Sendable {
    public var openapiVersion: String
    public var info: JSONValue
    public var servers: [JSONValue]
    public var operations: [ApiOperation]
    public var schemas: [(name: String, schema: JSONValue)]
    /// `$ref`s pointing outside the document — surfaced, not silently dropped.
    public var externalRefs: [String]
    /// Structural problems found while projecting (not a full spec validation).
    public var diagnostics: [String]
    /// The effective document the projection was built from: lets the editor follow
    /// nested `$ref`s on demand (`resolver`). Copy-on-write, so no extra memory.
    public var document: JSONValue

    public var resolver: SchemaResolver { SchemaResolver(document: document) }

    public var title: String { info["title"]?.stringValue ?? "Untitled API" }
    public var version: String { info["version"]?.stringValue ?? "" }
}

public struct ApiOperation: Identifiable, Sendable {
    public var id: String { "\(method.uppercased()) \(path)" }
    public var method: String
    public var path: String
    public var operationId: String?
    public var summary: String?
    public var description: String?
    public var tags: [String]
    public var deprecated: Bool
    public var parameters: [ApiParameter]
    public var requestBody: ApiRequestBody?
    public var responses: [ApiResponse]
    public var servers: [JSONValue]
    /// The full effective operation object, including unknown fields and extensions.
    public var raw: JSONValue
}

public struct ApiParameter: Identifiable, Sendable {
    public var id: String { "\(location):\(name)" }
    public var name: String
    /// query | header | path | cookie
    public var location: String
    public var required: Bool
    public var description: String?
    public var schema: JSONValue?
    public var example: JSONValue?
    public var examples: JSONValue?
    public var raw: JSONValue
}

public struct ApiRequestBody: Sendable {
    public var description: String?
    public var required: Bool
    /// media type -> media type object (schema, example, examples, encoding…)
    public var content: [(mediaType: String, value: JSONValue)]
    public var raw: JSONValue
}

public struct ApiResponse: Identifiable, Sendable {
    public var id: String { statusCode }
    public var statusCode: String
    public var description: String?
    public var content: [(mediaType: String, value: JSONValue)]
    public var headers: JSONValue?
    public var raw: JSONValue
}

public enum ProjectionError: Error, CustomStringConvertible {
    case notAnObject
    case missingOpenAPIVersion
    case unsupportedVersion(String)

    public var description: String {
        switch self {
        case .notAnObject: return "Document root is not an object"
        case .missingOpenAPIVersion: return "Document has no 'openapi' version field — is this an OpenAPI 3.x document?"
        case .unsupportedVersion(let v): return "Unsupported OpenAPI version '\(v)' (3.0.x / 3.1.x supported)"
        }
    }
}

public enum Projector {
    static let httpMethods: Set<String> = ["get", "put", "post", "delete", "options", "head", "patch", "trace"]

    public static func project(_ effective: JSONValue) throws -> ApiProjection {
        guard let root = effective.objectValue else { throw ProjectionError.notAnObject }
        guard let version = root["openapi"]?.stringValue else { throw ProjectionError.missingOpenAPIVersion }
        guard version.hasPrefix("3.0") || version.hasPrefix("3.1") else {
            throw ProjectionError.unsupportedVersion(version)
        }

        var diagnostics: [String] = []
        var externalRefs: [String] = []
        let resolver = RefResolver(document: effective)

        var operations: [ApiOperation] = []
        if let paths = root["paths"]?.objectValue {
            for (path, pathItemValue) in paths.entries {
                guard pathItemValue.objectValue != nil else {
                    diagnostics.append("paths['\(path)'] is not an object; skipped")
                    continue
                }
                let resolvedPathItem = resolver.resolve(pathItemValue, externalRefs: &externalRefs, trail: [])
                guard let pathItem = resolvedPathItem.objectValue else { continue }
                let pathLevelParams = pathItem["parameters"]?.arrayValue ?? []

                for (method, opValue) in pathItem.entries where httpMethods.contains(method) {
                    let resolvedOp = resolver.resolve(opValue, externalRefs: &externalRefs, trail: [])
                    guard let opObj = resolvedOp.objectValue else {
                        diagnostics.append("Operation \(method.uppercased()) \(path) is not an object; skipped")
                        continue
                    }
                    operations.append(makeOperation(
                        method: method, path: path, op: opObj,
                        pathLevelParameters: pathLevelParams,
                        pathItemServers: pathItem["servers"]?.arrayValue,
                        rootServers: root["servers"]?.arrayValue ?? [],
                        resolver: resolver, externalRefs: &externalRefs
                    ))
                }
            }
        } else if root["webhooks"] == nil {
            diagnostics.append("Document has no 'paths' object")
        }

        var schemas: [(name: String, schema: JSONValue)] = []
        if let components = root["components"]?.objectValue,
           let schemaMap = components["schemas"]?.objectValue {
            for (name, schema) in schemaMap.entries {
                schemas.append((name, schema))
            }
        }

        return ApiProjection(
            openapiVersion: version,
            info: root["info"] ?? .object(JSONObject()),
            servers: root["servers"]?.arrayValue ?? [],
            operations: operations,
            schemas: schemas,
            externalRefs: Array(Set(externalRefs)).sorted(),
            diagnostics: diagnostics,
            document: effective
        )
    }

    static func makeOperation(method: String, path: String, op: JSONObject,
                              pathLevelParameters: [JSONValue],
                              pathItemServers: [JSONValue]?,
                              rootServers: [JSONValue],
                              resolver: RefResolver,
                              externalRefs: inout [String]) -> ApiOperation {
        // Operation-level parameters override path-level ones with the same name+in.
        var params: [ApiParameter] = []
        let opParams = op["parameters"]?.arrayValue ?? []
        let combined = pathLevelParameters + opParams
        var seen = Set<String>()
        for paramValue in combined.reversed() {
            let resolved = resolver.resolve(paramValue, externalRefs: &externalRefs, trail: [])
            guard let p = resolved.objectValue,
                  let name = p["name"]?.stringValue,
                  let location = p["in"]?.stringValue else { continue }
            let key = "\(location):\(name)"
            if seen.contains(key) { continue }
            seen.insert(key)
            params.append(ApiParameter(
                name: name,
                location: location,
                required: p["required"]?.boolValue ?? (location == "path"),
                description: p["description"]?.stringValue,
                schema: p["schema"].map { resolver.resolve($0, externalRefs: &externalRefs, trail: []) },
                example: p["example"],
                examples: p["examples"],
                raw: resolved
            ))
        }
        params.reverse()

        var requestBody: ApiRequestBody? = nil
        if let body = op["requestBody"] {
            let resolved = resolver.resolve(body, externalRefs: &externalRefs, trail: [])
            if let b = resolved.objectValue {
                requestBody = ApiRequestBody(
                    description: b["description"]?.stringValue,
                    required: b["required"]?.boolValue ?? false,
                    content: (b["content"]?.objectValue?.entries ?? []).map { ($0.key, $0.value) },
                    raw: resolved
                )
            }
        }

        var responses: [ApiResponse] = []
        if let responseMap = op["responses"]?.objectValue {
            for (code, responseValue) in responseMap.entries {
                let resolved = resolver.resolve(responseValue, externalRefs: &externalRefs, trail: [])
                guard let r = resolved.objectValue else { continue }
                responses.append(ApiResponse(
                    statusCode: code,
                    description: r["description"]?.stringValue,
                    content: (r["content"]?.objectValue?.entries ?? []).map { ($0.key, $0.value) },
                    headers: r["headers"],
                    raw: resolved
                ))
            }
        }

        return ApiOperation(
            method: method.uppercased(),
            path: path,
            operationId: op["operationId"]?.stringValue,
            summary: op["summary"]?.stringValue,
            description: op["description"]?.stringValue,
            tags: op["tags"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            deprecated: op["deprecated"]?.boolValue ?? false,
            parameters: params,
            requestBody: requestBody,
            responses: responses,
            servers: op["servers"]?.arrayValue ?? pathItemServers ?? rootServers,
            raw: .object(op)
        )
    }
}

/// Resolves local `$ref`s (JSON Pointer within the document). External refs are
/// recorded, never fetched implicitly (brief §11 security; fetching is an explicit,
/// guarded operation).
struct RefResolver {
    let document: JSONValue
    static let maxDepth = 64

    func resolve(_ value: JSONValue, externalRefs: inout [String], trail: [String]) -> JSONValue {
        guard trail.count < Self.maxDepth else { return value }
        guard let obj = value.objectValue, let ref = obj["$ref"]?.stringValue else { return value }
        if ref.hasPrefix("#") {
            let pointer = String(ref.dropFirst())
            if trail.contains(ref) { return value } // cycle: leave the $ref node as-is
            guard let target = resolvePointer(pointer) else { return value }
            var resolved = resolve(target, externalRefs: &externalRefs, trail: trail + [ref])
            // OAS 3.1: siblings of $ref (e.g. summary/description) override the target.
            if var resolvedObj = resolved.objectValue {
                for (k, v) in obj.entries where k != "$ref" { resolvedObj.set(k, v) }
                resolved = .object(resolvedObj)
            }
            return resolved
        } else {
            externalRefs.append(ref)
            return value
        }
    }

    func resolvePointer(_ pointer: String) -> JSONValue? {
        if pointer.isEmpty || pointer == "/" { return document }
        guard pointer.hasPrefix("/") else { return nil }
        var current = document
        for rawToken in pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let token = rawToken.replacingOccurrences(of: "~1", with: "/")
                              .replacingOccurrences(of: "~0", with: "~")
            if let index = Int(token), case .array(let items) = current {
                guard items.indices.contains(index) else { return nil }
                current = items[index]
            } else if case .object(let obj) = current, let next = obj[token] {
                current = next
            } else {
                return nil
            }
        }
        return current
    }
}