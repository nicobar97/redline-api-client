import Foundation

/// Runtime values for one execution. These take precedence over examples/defaults
/// and are NEVER written into the contract or Overlay (brief §7).
public struct RuntimeInputs: Sendable {
    public var serverURL: String?
    public var pathParameters: [String: String]
    public var queryParameters: [String: String]
    public var headers: [String: String]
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
    public var url: String
    public var error: String?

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
            if let example = param.example.flatMap(stringify) ?? param.schema?["default"].flatMap(stringify),
               !example.isEmpty {
                queryItems += queryParameterItems(name: param.name, value: substitute(example, variables: inputs.variables),
                                                  param: param)
            }
        }
        if !queryItems.isEmpty { components?.queryItems = queryItems }
        guard let url = components?.url else { throw BuildError.invalidURL(base + path) }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = OperationLocation.wireMethod(operation.method)

        // Headers: contract parameter examples/defaults, then runtime overrides.
        for param in operation.parameters where param.location == "header" {
            if let value = param.example.flatMap(stringify) ?? param.schema?["default"].flatMap(stringify) {
                request.setValue(substitute(value, variables: inputs.variables), forHTTPHeaderField: param.name)
            }
        }
        if let contentType = inputs.contentType ?? operation.requestBody?.content.first?.mediaType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in inputs.headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(substitute(value, variables: inputs.variables), forHTTPHeaderField: name)
        }

        if let body = inputs.body, !body.isEmpty {
            request.httpBody = Data(substitute(body, variables: inputs.variables).utf8)
        }
        // Last: an AWS signature covers the method, URL, headers and body.
        try applyAuth(auth, to: &request, variables: inputs.variables)
        return request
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

    /// {{name}} substitution; unknown variables are left intact (visible, not silent).
    public static func substitute(_ text: String, variables: [String: String]) -> String {
        var result = text
        for (name, value) in variables {
            result = result.replacingOccurrences(of: "{{\(name)}}", with: value)
        }
        return result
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
        if value.hasPrefix("["), let parsed = try? JSONValue.parse(Data(value.utf8)),
           let joined = stringify(parsed) {
            values = joined.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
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
    /// `verifiesCertificates: false` accepts a server certificate that doesn't pass
    /// the system's checks (self-signed, an internal CA this Mac doesn't trust, a
    /// name that doesn't match). Only for the user's own servers: Settings ▸ Workspace.
    public static func execute(_ request: URLRequest, session: URLSession = .shared,
                               allowInsecureHTTP: Bool = true,
                               verifiesCertificates: Bool = true) async -> ExecutionResult {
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
            return await CurlTransport.execute(request, verifiesCertificates: verifiesCertificates)
        }
        do {
            let (data, response) = verifiesCertificates
                ? try await session.data(for: request)
                : try await session.data(for: request, delegate: TrustingDelegate())
            let http = response as? HTTPURLResponse
            var headers: [(name: String, value: String)] = []
            if let http {
                for (key, value) in http.allHeaderFields {
                    headers.append((name: String(describing: key), value: String(describing: value)))
                }
                headers.sort { $0.name.lowercased() < $1.name.lowercased() }
            }
            return ExecutionResult(
                statusCode: http?.statusCode ?? 0,
                headers: headers,
                body: data,
                duration: Date().timeIntervalSince(start),
                url: request.url?.absoluteString ?? "",
                error: nil
            )
        } catch {
            return ExecutionResult(
                statusCode: 0, headers: [], body: Data(),
                duration: Date().timeIntervalSince(start),
                url: request.url?.absoluteString ?? "",
                error: error.localizedDescription
            )
        }
    }
}

/// Accepts any server certificate for one task (certificate verification off).
private final class TrustingDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
