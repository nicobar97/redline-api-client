import Foundation

/// A Postman Collection (v2.0 / v2.1) read into a neutral tree that the app turns
/// into a Redline collection: folders stay folders, each request becomes an
/// Overlay-created OpenAPI operation (via `OperationDraftConverter`).
///
/// Auth inheritance (request → folder → collection, `inherit` / `noauth`) is resolved
/// here, so every request carries the auth it would actually send.
public struct PostmanCollection: Sendable {
    public struct Variable: Equatable, Sendable {
        public var key: String
        public var value: String
        /// Postman's `secret` variable type — goes to the Keychain, never workspace files.
        public var isSecret: Bool
    }

    public struct Request: Sendable {
        public var name: String
        public var method: String
        /// The raw URL, `{{variables}}` and Postman `:param` segments intact.
        public var url: String
        /// Example values for `:param` path segments.
        public var pathVariables: [String: String]
        /// Enabled headers. A Content-Type implied by the body mode is added when absent.
        public var headers: [String: String]
        public var body: String?
        /// Effective auth after inheritance; nil means none.
        public var auth: AuthProfile?
        /// Postman's name for the request's auth when Redline can't send it (`digest`,
        /// `hawk`, an OAuth 2 setup without a token). `auth` is nil then.
        public var unsupportedAuth: String?
    }

    public indirect enum Item: Sendable {
        case folder(name: String, items: [Item])
        case request(Request)
    }

    public enum ParseError: Error, LocalizedError, Equatable {
        case notAPostmanCollection
        public var errorDescription: String? { "This is not a Postman collection (v2.0 or v2.1)." }
    }

    public var name: String
    /// Its variables, plus a secret one for each API key that Postman sends in the query
    /// string: requests carry `name={{apikey_name}}`, never the key itself.
    public var variables: [Variable]
    /// The collection-level auth (nil when none, or when it is a query-string API key,
    /// which is folded into each request's URL instead).
    public var auth: AuthProfile?
    public var items: [Item]

    /// True for a JSON document that is a Postman collection export.
    public static func isPostmanCollection(_ document: JSONValue) -> Bool {
        guard let info = document["info"], document["item"]?.arrayValue != nil else { return false }
        if let schema = info["schema"]?.stringValue, schema.contains("getpostman.com/json/collection") { return true }
        return info["_postman_id"] != nil
    }

    public static func parse(_ data: Data) throws -> PostmanCollection {
        guard let document = try? JSONValue.parse(data) else { throw ParseError.notAPostmanCollection }
        return try parse(document)
    }

    public static func parse(_ document: JSONValue) throws -> PostmanCollection {
        guard isPostmanCollection(document) else { throw ParseError.notAPostmanCollection }
        var variables: [Variable] = (document["variable"]?.arrayValue ?? []).compactMap { variable in
            guard let key = variable["key"]?.stringValue ?? variable["id"]?.stringValue, !key.isEmpty,
                  variable["disabled"]?.boolValue != true else { return nil }
            return Variable(key: key, value: text(variable["value"]) ?? "",
                            isSecret: variable["type"]?.stringValue == "secret")
        }
        let rootAuth = auth(document["auth"], inherited: .none)
        var collectionAuth: AuthProfile?
        if case .profile(let profile) = rootAuth { collectionAuth = profile }
        let items = items(document["item"]?.arrayValue ?? [], inheritedAuth: rootAuth, variables: &variables)
        return PostmanCollection(
            name: document["info"]?["name"]?.stringValue ?? "Postman Collection",
            variables: variables,
            auth: collectionAuth,
            items: items)
    }

    // MARK: Items

    /// Resolved auth while walking the tree. A query-string API key isn't an
    /// `AuthProfile`; it is added to the request's query instead of being dropped.
    private enum Auth {
        case none
        case profile(AuthProfile)
        case query(name: String, value: String)
        case unsupported(String)
    }

    private static func items(_ values: [JSONValue], inheritedAuth: Auth, variables: inout [Variable]) -> [Item] {
        values.compactMap { value in
            let name = value["name"]?.stringValue ?? "Untitled"
            if let children = value["item"]?.arrayValue {
                let folderAuth = auth(value["auth"], inherited: inheritedAuth)
                return .folder(name: name, items: items(children, inheritedAuth: folderAuth, variables: &variables))
            }
            guard let request = value["request"] else { return nil }
            return .request(self.request(request, name: name, inheritedAuth: inheritedAuth, variables: &variables))
        }
    }

    private static func request(_ value: JSONValue, name: String, inheritedAuth: Auth,
                                variables: inout [Variable]) -> Request {
        // v2 allows a bare URL string as the whole request.
        if let url = value.stringValue {
            return applying(inheritedAuth, to: Request(name: name, method: "GET", url: url, pathVariables: [:],
                                                       headers: [:], body: nil, auth: nil), variables: &variables)
        }
        var headers: [String: String] = [:]
        for header in value["header"]?.arrayValue ?? [] where header["disabled"]?.boolValue != true {
            guard let key = header["key"]?.stringValue, !key.isEmpty else { continue }
            headers[key] = text(header["value"]) ?? ""
        }
        let (url, pathVariables) = self.url(value["url"])
        let (body, impliedContentType) = self.body(value["body"])
        if let impliedContentType, !headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
            headers["Content-Type"] = impliedContentType
        }
        let request = Request(name: name,
                              method: (value["method"]?.stringValue ?? "GET").uppercased(),
                              url: url, pathVariables: pathVariables, headers: headers, body: body, auth: nil)
        return applying(auth(value["auth"], inherited: inheritedAuth), to: request, variables: &variables)
    }

    private static func applying(_ auth: Auth, to request: Request, variables: inout [Variable]) -> Request {
        var request = request
        switch auth {
        case .none: break
        case .profile(let profile): request.auth = profile
        case .query(let name, let value):
            let separator = request.url.contains("?") ? "&" : "?"
            request.url += separator + name + "=" + queryReference(name: name, value: value, variables: &variables)
        case .unsupported(let type): request.unsupportedAuth = type
        }
        return request
    }

    /// A credential must not be written into the Overlay, where the URL ends up: it
    /// becomes a secret variable. A value that already is a `{{reference}}` stays.
    private static func queryReference(name: String, value: String, variables: inout [Variable]) -> String {
        guard !value.isEmpty, !value.contains("{{") else { return value }
        let base = "apikey_" + String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        var key = base
        var number = 2
        while let existing = variables.first(where: { $0.key == key }) {
            if existing.isSecret, existing.value == value { return "{{\(key)}}" }
            key = "\(base)_\(number)"
            number += 1
        }
        variables.append(Variable(key: key, value: value, isSecret: true))
        return "{{\(key)}}"
    }

    // MARK: URL

    private static func url(_ value: JSONValue?) -> (String, [String: String]) {
        guard let value else { return ("", [:]) }
        if let raw = value.stringValue { return (raw, [:]) }
        var pathVariables: [String: String] = [:]
        for variable in value["variable"]?.arrayValue ?? [] {
            if let key = variable["key"]?.stringValue { pathVariables[key] = text(variable["value"]) ?? "" }
        }
        let enabledQuery = (value["query"]?.arrayValue ?? []).filter { $0["disabled"]?.boolValue != true }
        // `raw` is what Postman shows and sends; rebuild it only when it is missing,
        // and drop disabled query items Postman keeps out of `raw` anyway.
        if let raw = value["raw"]?.stringValue, !raw.isEmpty {
            return (raw, pathVariables)
        }
        var url = ""
        if let proto = value["protocol"]?.stringValue { url += proto + "://" }
        url += joined(value["host"], separator: ".")
        if let port = value["port"]?.stringValue { url += ":" + port }
        let path = joined(value["path"], separator: "/")
        if !path.isEmpty { url += "/" + path }
        let query = enabledQuery.compactMap { item -> String? in
            guard let key = item["key"]?.stringValue else { return nil }
            return key + "=" + (text(item["value"]) ?? "")
        }
        if !query.isEmpty { url += "?" + query.joined(separator: "&") }
        return (url, pathVariables)
    }

    private static func joined(_ value: JSONValue?, separator: String) -> String {
        if let s = value?.stringValue { return s }
        return (value?.arrayValue ?? []).compactMap { $0.stringValue ?? $0["value"]?.stringValue }.joined(separator: separator)
    }

    // MARK: Body

    private static func body(_ value: JSONValue?) -> (String?, String?) {
        guard let value, value["disabled"]?.boolValue != true else { return (nil, nil) }
        switch value["mode"]?.stringValue {
        case "raw":
            guard let raw = value["raw"]?.stringValue, !raw.isEmpty else { return (nil, nil) }
            let language = value["options"]?["raw"]?["language"]?.stringValue
            let type: String
            switch language {
            case "json": type = "application/json"
            case "xml": type = "application/xml"
            case "html": type = "text/html"
            case "javascript": type = "application/javascript"
            case "text": type = "text/plain"
            default: type = (try? JSONValue.parse(raw)) != nil ? "application/json" : "text/plain"
            }
            return (raw, type)
        case "urlencoded":
            let pairs = fields(value["urlencoded"]).map { formEncoded($0) + "=" + formEncoded($1) }
            return pairs.isEmpty ? (nil, nil) : (pairs.joined(separator: "&"), "application/x-www-form-urlencoded")
        case "formdata":
            // Text fields only; file parts can't be carried as an example.
            var object = JSONObject()
            for (key, val) in fields(value["formdata"], textOnly: true) { object.set(key, .string(val)) }
            return object.isEmpty ? (nil, nil) : (JSONValue.object(object).serialized(), "multipart/form-data")
        case "graphql":
            var object = JSONObject()
            object.set("query", .string(value["graphql"]?["query"]?.stringValue ?? ""))
            if let variables = value["graphql"]?["variables"]?.stringValue, !variables.isEmpty {
                object.set("variables", (try? JSONValue.parse(variables)) ?? .string(variables))
            }
            return (JSONValue.object(object).serialized(), "application/json")
        default:
            return (nil, nil)
        }
    }

    /// Percent-encodes form text, leaving `{{variables}}` readable for substitution.
    private static func formEncoded(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        func encoded(_ part: Substring) -> String {
            part.addingPercentEncoding(withAllowedCharacters: allowed) ?? String(part)
        }
        var result = ""
        var rest = text[...]
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            result += encoded(rest[..<open.lowerBound]) + rest[open.lowerBound..<close.upperBound]
            rest = rest[close.upperBound...]
        }
        return result + encoded(rest)
    }

    private static func fields(_ value: JSONValue?, textOnly: Bool = false) -> [(String, String)] {
        (value?.arrayValue ?? []).compactMap { field in
            guard field["disabled"]?.boolValue != true, let key = field["key"]?.stringValue,
                  !(textOnly && field["type"]?.stringValue == "file") else { return nil }
            return (key, text(field["value"]) ?? "")
        }
    }

    // MARK: Auth

    /// nil `value` (or `inherit`) inherits; `noauth` clears.
    private static func auth(_ value: JSONValue?, inherited: Auth) -> Auth {
        guard let value, let type = value["type"]?.stringValue, type != "inherit" else { return inherited }
        func field(_ key: String) -> String {
            // v2.1: [{key, value}] under the type name; v2.0: an object.
            if let list = value[type]?.arrayValue {
                return list.first { $0["key"]?.stringValue == key }.flatMap { text($0["value"]) } ?? ""
            }
            return text(value[type]?[key]) ?? ""
        }
        switch type {
        case "noauth": return .none
        case "bearer": return .profile(.bearer(token: field("token")))
        case "basic": return .profile(.basic(username: field("username"), password: field("password")))
        case "apikey":
            let name = field("key").isEmpty ? "X-API-Key" : field("key")
            return field("in") == "query" ? .query(name: name, value: field("value"))
                                          : .profile(.apiKey(header: name, value: field("value")))
        case "awsv4":
            return .profile(.awsSignature(.init(accessKey: field("accessKey"), secretKey: field("secretKey"),
                                                sessionToken: field("sessionToken"), region: field("region"),
                                                service: field("service"))))
        case "oauth2" where !field("accessToken").isEmpty && field("addTokenTo") != "queryParams":
            return .profile(.bearer(token: field("accessToken")))
        default:
            // Never the parent's: that would send another credential than Postman does.
            return .unsupported(type)
        }
    }

    /// Scalar JSON as text (Postman values are usually strings but may be numbers/bools).
    private static func text(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let s)?: return s
        case .number(let n)?: return n
        case .bool(let b)?: return b ? "true" : "false"
        default: return nil
        }
    }
}
