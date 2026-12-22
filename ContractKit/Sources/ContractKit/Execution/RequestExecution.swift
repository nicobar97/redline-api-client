import CryptoKit
import Foundation

/// Runtime values for one execution. These take precedence over examples/defaults
/// and are NEVER written into the contract or Overlay (brief §7).
public struct RuntimeInputs: Sendable {
    public var serverURL: String?
    public var pathParameters: [String: String]
    public var queryParameters: [String: String]
    public var headers: [String: String]
    /// Values for the contract's `in: cookie` parameters.
    public var cookieParameters: [String: String] = [:]
    /// The request's own cookies and its collection's jar.
    public var cookies = RequestCookies()
    public var body: String?
    public var contentType: String?
    /// Environment variables substituted for {{name}} at execution time.
    public var variables: [String: String]
    /// The URL the source document was retrieved from. Relative `servers` entries
    /// (e.g. "/api/v3") resolve against it per RFC 3986 / OpenAPI semantics.
    public var sourceRetrievalURL: String?

    public init(serverURL: String? = nil, pathParameters: [String: String] = [:],
                queryParameters: [String: String] = [:], headers: [String: String] = [:],
                body: String? = nil, contentType: String? = nil, variables: [String: String] = [:],
                sourceRetrievalURL: String? = nil) {
        self.serverURL = serverURL
        self.pathParameters = pathParameters
        self.queryParameters = queryParameters
        self.headers = headers
        self.body = body
        self.contentType = contentType
        self.variables = variables
        self.sourceRetrievalURL = sourceRetrievalURL
    }
}

public enum AuthProfile: Sendable {
    case none
    case bearer(token: String)
    case basic(username: String, password: String)
    case apiKey(header: String, value: String)
    /// AWS Signature Version 4: signs the finished request.
    case awsSignature(AWSSignatureCredentials)
}

public struct ExecutionResult: Sendable {
    public var statusCode: Int
    public var headers: [(name: String, value: String)]
    public var body: Data
    public var duration: TimeInterval
    /// Where the response came from: the final URL after redirects.
    public var url: String
    public var error: String?
    /// Cookies set by the response and by any redirect on the way to it.
    public var cookies: [ReceivedCookie] = []

    public init(statusCode: Int, headers: [(name: String, value: String)], body: Data,
                duration: TimeInterval, url: String, error: String? = nil) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.duration = duration
        self.url = url
        self.error = error
    }

    public var bodyText: String {
        String(data: body, encoding: .utf8) ?? "<\(body.count) bytes of binary data>"
    }
}

public enum RequestBuilder {
    public enum BuildError: Error, CustomStringConvertible {
        case noServer
        case unresolvedServer(String)
        case missingPathVariable(String)
        case invalidURL(String)

        public var description: String {
            switch self {
            case .noServer: return "No server URL available (document has no servers and none was provided)"
            case .unresolvedServer(let s):
                return "Server URL '\(s)' is relative and the source has no remote URL to resolve against. Set a base URL in the collection overview or the request's Server field."
            case .missingPathVariable(let n): return "Missing value for path parameter '\(n)'"
            case .invalidURL(let u): return "Constructed URL is invalid: \(u)"
            }
        }
    }

    /// Resolve a server URL: absolute URLs pass through (after {{var}} substitution);
    /// relative URLs resolve against the document's retrieval URL (RFC 3986).
    public static func resolveServerURL(_ server: String, variables: [String: String],
                                       relativeTo retrievalURL: String?) -> String? {
        let text = substitute(server, variables: variables)
        if let url = URL(string: text), url.scheme != nil, url.host != nil {
            return text
        }
        // Protocol-relative (//host/path) or path-relative: resolve against retrieval URL.
        if let retrievalURL, let baseURL = URL(string: retrievalURL),
           let resolved = URL(string: text, relativeTo: baseURL)?.absoluteURL {
            return resolved.absoluteString
        }
        return nil
    }

    /// Build a URLRequest from the effective contract + runtime inputs.
    /// Precedence: runtime value > example > schema default (brief §7).
    public static func build(operation: ApiOperation, inputs: RuntimeInputs, auth: AuthProfile = .none) throws -> URLRequest {
        let server = inputs.serverURL
            ?? operation.servers.first?["url"]?.stringValue
        guard let server, !server.isEmpty else { throw BuildError.noServer }
        guard var base = resolveServerURL(server, variables: inputs.variables,
                                          relativeTo: inputs.sourceRetrievalURL) else {
            throw BuildError.unresolvedServer(server)
        }
        while base.hasSuffix("/") { base.removeLast() }

        // Path parameters: runtime > example > default > {{variable}}.
        // Both OpenAPI {name} and Postman-style :name syntaxes are supported.
        var path = operation.path
        for param in operation.parameters where param.location == "path" {
            let value = inputs.pathParameters[param.name]
                ?? param.example.flatMap(stringify)
                ?? param.schema?["default"].flatMap(stringify)
                ?? inputs.variables[param.name]
            guard let value, !value.isEmpty else { throw BuildError.missingPathVariable(param.name) }
            let substituted = substitute(value, variables: inputs.variables)
            let encoded = substituted.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? substituted
            path = PathSyntax.replacingBraceParameter(param.name, with: encoded, in: path)
            path = PathSyntax.replacingColonParameter(param.name, with: encoded, in: path)
        }
        // Undeclared {name} tokens (not in the spec's parameters list): runtime or variable.
        for name in PathSyntax.braceParameterNames(in: path) {
            guard let value = inputs.pathParameters[name] ?? inputs.variables[name], !value.isEmpty else {
                throw BuildError.missingPathVariable(name)
            }
            let substituted = substitute(value, variables: inputs.variables)
            let encoded = substituted.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? substituted
            path = PathSyntax.replacingBraceParameter(name, with: encoded, in: path)
        }
        // Postman-style :name tokens.
        for name in PathSyntax.colonParameterNames(in: path) {
            guard let value = inputs.pathParameters[name] ?? inputs.variables[name], !value.isEmpty else {
                throw BuildError.missingPathVariable(name)
            }
            let substituted = substitute(value, variables: inputs.variables)
            let encoded = substituted.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? substituted
            path = PathSyntax.replacingColonParameter(name, with: encoded, in: path)
        }
        path = substitute(path, variables: inputs.variables)

        var components = URLComponents(string: base + path)
        let queryItems = queryItems(for: operation, inputs: inputs)
        if !queryItems.isEmpty {
            // Added to a query the server URL already has. `URLComponents` leaves `+`
            // as is, which servers read as a space: `+02:00` or `a+b@c.d` arrived wrong.
            let existing = components?.queryItems ?? []
            components?.queryItems = existing + queryItems
            let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components?.percentEncodedQuery = query
        }
        guard let url = components?.url else { throw BuildError.invalidURL(base + path) }

        return try complete(url: url, method: operation.method, operation: operation, inputs: inputs, auth: auth)
    }

    /// The query a request sends, values as text (not percent-encoded): what `build`
    /// uses, and what a preview of the URL shows.
    public static func queryItems(for operation: ApiOperation, inputs: RuntimeInputs) -> [URLQueryItem] {
        // Query: runtime values first, then contract examples/defaults for params not set.
        var queryItems: [URLQueryItem] = []
        var handled = Set<String>()
        let queryParams = Dictionary(operation.parameters.filter { $0.location == "query" }.map { ($0.name, $0) },
                                     uniquingKeysWith: { first, _ in first })
        for (name, raw) in inputs.queryParameters.sorted(by: { $0.key < $1.key }) where !raw.isEmpty {
            queryItems += queryParameterItems(name: name, value: substitute(raw, variables: inputs.variables),
                                              param: queryParams[name])
            handled.insert(name)
        }
        for param in operation.parameters where param.location == "query" && !handled.contains(param.name) {
            // An array stays JSON here: joined with commas, a value containing one was
            // split again below into two.
            let declared = param.example ?? param.schema?["default"]
            if let example = declared.flatMap({ $0.arrayValue == nil ? stringify($0) : $0.serialized(pretty: false) }),
               !example.isEmpty {
                queryItems += queryParameterItems(name: param.name, value: substitute(example, variables: inputs.variables),
                                                  param: param)
            }
        }
        return queryItems
    }

    /// Everything after the URL (headers, cookies, body, auth) for a contract request,
    /// whether its URL was built from the contract or edited by hand.
    public static func complete(url: URL, method: String, operation: ApiOperation, inputs: RuntimeInputs,
                                auth: AuthProfile) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = OperationLocation.wireMethod(method)

        // Headers: contract parameter examples/defaults, then runtime overrides.
        for param in operation.parameters where param.location == "header" {
            if let value = declaredValue(param) {
                request.setValue(substitute(value, variables: inputs.variables), forHTTPHeaderField: param.name)
            }
        }
        if let contentType = inputs.contentType ?? operation.requestBody?.content.first?.mediaType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in inputs.headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(substitute(value, variables: inputs.variables), forHTTPHeaderField: name)
        }
        let cookies = operation.parameters.filter { $0.location == "cookie" }.compactMap { param in
            (inputs.cookieParameters[param.name] ?? declaredValue(param))
                .flatMap { $0.isEmpty ? nil : CookiePair(name: param.name, value: $0) }
        }
        inputs.cookies.apply(to: &request, declared: cookies, variables: inputs.variables)
        setBody(inputs.body, on: &request, variables: inputs.variables)
        // Last: an AWS signature covers the method, URL, headers and body.
        try applyAuth(auth, to: &request, variables: inputs.variables)
        return request
    }

    private static func declaredValue(_ param: ApiParameter) -> String? {
        param.example.flatMap(stringify) ?? param.schema?["default"].flatMap(stringify)
    }

    /// Sets the body after `{{variable}}` substitution. A `multipart/form-data` body is
    /// edited as a JSON object of fields and encoded here, with its boundary; it used
    /// to be sent as that JSON text, which no server can read as a form.
    public static func setBody(_ body: String?, on request: inout URLRequest, variables: [String: String]) {
        guard let body, !body.isEmpty else { return }
        let text = substitute(body, variables: variables)
        if let type = request.value(forHTTPHeaderField: "Content-Type"),
           type.lowercased().hasPrefix("multipart/form-data"), !type.lowercased().contains("boundary="),
           let fields = (try? JSONValue.parse(text))?.objectValue {
            // Derived from the content, so the same body always builds the same request.
            let digest = SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            let boundary = "Redline-\(digest)"
            var out = ""
            for (name, value) in fields.entries {
                for item in value.arrayValue ?? [value] {
                    let quoted = name.replacingOccurrences(of: "\"", with: "%22")
                        .replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
                    let content = stringify(item) ?? (item.isNull ? "" : item.serialized(pretty: false))
                    out += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted)\"\r\n\r\n\(content)\r\n"
                }
            }
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data((out + "--\(boundary)--\r\n").utf8)
        } else {
            request.httpBody = Data(text.utf8)
        }
    }

    /// Single source of truth for auth headers: every request path (contract
    /// operations, edited URLs, workspace drafts) applies credentials here, with
    /// `{{variable}}` substitution on every credential field. Call it last, once the
    /// method, URL, headers and body are final: an AWS signature covers all of them.
    public static func applyAuth(_ auth: AuthProfile, to request: inout URLRequest,
                                 variables: [String: String], date: Date = Date()) throws {
        switch auth {
        case .none: break
        case .bearer(let token):
            request.setValue("Bearer \(substitute(token, variables: variables))", forHTTPHeaderField: "Authorization")
        case .basic(let username, let password):
            let raw = "\(substitute(username, variables: variables)):\(substitute(password, variables: variables))"
            request.setValue("Basic \(Data(raw.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        case .apiKey(let header, let value):
            let name = substitute(header, variables: variables).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            request.setValue(substitute(value, variables: variables), forHTTPHeaderField: name)
        case .awsSignature(let credentials):
            try AWSSignatureV4.sign(&request, credentials: credentials, variables: variables, date: date)
        }
    }

    /// `{{name}}` substitution; unknown variables are left intact (visible, not silent).
    /// A value may use other variables: those are filled in too, except a variable that
    /// refers back to itself. One pass over the text. (It used to replace variable by
    /// variable in dictionary order, so a nested one resolved or not by chance.)
    public static func substitute(_ text: String, variables: [String: String]) -> String {
        guard !variables.isEmpty, text.contains("{{") else { return text }
        return substitute(text, variables: variables, resolving: [])
    }

    private static func substitute(_ text: String, variables: [String: String], resolving: Set<String>) -> String {
        var result = ""
        var rest = text[...]
        while let close = rest.range(of: "}}") {
            // The nearest opening braces: in `{"id":{{{x}}}` only `{{x}}` is a variable.
            guard let open = rest[..<close.lowerBound].range(of: "{{", options: .backwards) else {
                result += rest[..<close.upperBound]
                rest = rest[close.upperBound...]
                continue
            }
            let raw = String(rest[open.upperBound..<close.lowerBound])
            let name = variables[raw] != nil ? raw : raw.trimmingCharacters(in: .whitespaces)
            result += rest[..<open.lowerBound]
            if let value = variables[name], !resolving.contains(name) {
                result += value.contains("{{")
                    ? substitute(value, variables: variables, resolving: resolving.union([name])) : value
            } else {
                result += rest[open.lowerBound..<close.upperBound]
            }
            rest = rest[close.upperBound...]
        }
        return result + rest
    }

    /// A parameter value as text. Arrays of scalars become comma-separated (the
    /// `simple` / non-exploded `form` style); `queryParameterItems` splits them again
    /// for exploded query arrays. Objects have no single text form.
    public static func stringify(_ value: JSONValue) -> String? {
        switch value {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        case .array(let items):
            let parts = items.compactMap { item -> String? in
                if case .array = item { return nil }
                return stringify(item)
            }
            return parts.count == items.count ? parts.joined(separator: ",") : nil
        default: return nil
        }
    }

    /// Query items for one parameter value. Array parameters (`type: array`) are
    /// serialized per `style`/`explode`: `form` + explode (the default) repeats the
    /// name (`id=1&id=2`), `form` without explode joins with commas, and
    /// `spaceDelimited` / `pipeDelimited` join with a space / `|`. The value is read as a
    /// JSON array (`["a","b"]`) or as comma-separated text (`a,b`). Everything else is
    /// sent as typed.
    static func queryParameterItems(name: String, value: String, param: ApiParameter?) -> [URLQueryItem] {
        guard let param, param.schema?["type"]?.stringValue == "array" else {
            return [URLQueryItem(name: name, value: value)]
        }
        let values: [String]
        if value.hasPrefix("["), let items = (try? JSONValue.parse(Data(value.utf8)))?.arrayValue,
           items.allSatisfy({ stringify($0) != nil }) {
            values = items.compactMap(stringify)
        } else {
            values = value.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        switch ParameterStyle(param) {
        case .form(explode: true): return values.map { URLQueryItem(name: name, value: $0) }
        case .spaceDelimited: return [URLQueryItem(name: name, value: values.joined(separator: " "))]
        case .pipeDelimited: return [URLQueryItem(name: name, value: values.joined(separator: "|"))]
        default: return [URLQueryItem(name: name, value: values.joined(separator: ","))]
        }
    }
}

public enum RequestExecutor {
    /// Requests have their own session, not `URLSession.shared`: no response cache (a
    /// repeated GET must reach the server) and no hidden cookie storage shared by every
    /// collection. Cookies are Redline's own (`CookieJar`).
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    /// `verifiesCertificates: false` accepts a server certificate that doesn't pass
    /// the system's checks (self-signed, an internal CA this Mac doesn't trust, a
    /// name that doesn't match). Only for the user's own servers: Settings ▸ Workspace.
    /// `jar` receives the cookies the response, and any redirect before it, sets.
    public static func execute(_ request: URLRequest, session: URLSession? = nil,
                               allowInsecureHTTP: Bool = true,
                               verifiesCertificates: Bool = true, jar: CookieJar? = nil) async -> ExecutionResult {
        let start = Date()
        if request.url?.scheme?.lowercased() == "http" && !allowInsecureHTTP {
            return ExecutionResult(
                statusCode: 0, headers: [], body: Data(),
                duration: Date().timeIntervalSince(start),
                url: request.url?.absoluteString ?? "",
                error: "HTTP is disabled in Settings → Workspace"
            )
        }
        // URLSession refuses a GET with a body; curl sends it.
        if CurlTransport.isNeeded(for: request) {
            return await CurlTransport.execute(request, verifiesCertificates: verifiesCertificates, jar: jar)
        }
        var request = request
        request.httpShouldHandleCookies = false
        let delegate = SendDelegate(request: request, jar: jar, verifiesCertificates: verifiesCertificates)
        do {
            let (data, response) = try await (session ?? Self.session).data(for: request, delegate: delegate)
            let http = response as? HTTPURLResponse
            var headers: [(name: String, value: String)] = []
            if let http {
                delegate.receive(http)
                for (key, value) in http.allHeaderFields {
                    headers.append((name: String(describing: key), value: String(describing: value)))
                }
                headers.sort { $0.name.lowercased() < $1.name.lowercased() }
            }
            var result = ExecutionResult(
                statusCode: http?.statusCode ?? 0,
                headers: headers,
                body: data,
                duration: Date().timeIntervalSince(start),
                url: (response.url ?? request.url)?.absoluteString ?? "",
                error: nil
            )
            result.cookies = delegate.cookies
            return result
        } catch {
            var result = ExecutionResult(
                statusCode: 0, headers: [], body: Data(),
                duration: Date().timeIntervalSince(start),
                url: request.url?.absoluteString ?? "",
                error: error.localizedDescription
            )
            result.cookies = delegate.cookies
            return result
        }
    }
}

/// One send's delegate: keeps the cookies set along redirects, gives each redirected
/// request the cookies that belong to its URL, and, when certificate verification is
/// off, accepts any server certificate.
private final class SendDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let origin: URL?
    /// Cookies the user set on the request, as opposed to the jar's.
    private let own: [CookiePair]
    private let jar: CookieJar?
    private let verifiesCertificates: Bool
    private let lock = NSLock()
    private var received: [ReceivedCookie] = []

    init(request: URLRequest, jar: CookieJar?, verifiesCertificates: Bool) {
        origin = request.url
        let stored = Set(jar?.pairs(for: request.url) ?? [])
        own = CookiePair.parse(request.value(forHTTPHeaderField: "Cookie") ?? "").filter { !stored.contains($0) }
        self.jar = jar
        self.verifiesCertificates = verifiesCertificates
    }

    var cookies: [ReceivedCookie] { lock.withLock { received } }

    func receive(_ response: HTTPURLResponse) {
        let set = CookieJar.cookies(in: response)
        if let url = response.url { jar?.store(set, for: url) }
        lock.withLock { received += set.map(ReceivedCookie.init) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest) async -> URLRequest? {
        receive(response)
        var request = newRequest
        request.httpShouldHandleCookies = false
        // The user's own cookies were meant for the address they typed: they never
        // follow a redirect to another host, nor from HTTPS down to HTTP.
        let sameHost = request.url?.host?.lowercased() == origin?.host?.lowercased()
        let downgraded = origin?.scheme?.lowercased() == "https" && request.url?.scheme?.lowercased() != "https"
        let pairs = CookiePair.merging((jar?.pairs(for: request.url) ?? []) + (sameHost && !downgraded ? own : []))
        request.setValue(pairs.isEmpty ? nil : CookiePair.header(pairs), forHTTPHeaderField: "Cookie")
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard !verifiesCertificates,
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
