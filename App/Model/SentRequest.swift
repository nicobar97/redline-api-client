import Foundation

/// What a send put on the wire, as Redline built it: taken from the final
/// `URLRequest` (after variables, auth and signing), shown in the response's
/// Request tab. In memory only, never saved: it holds credentials.
struct SentRequest: Equatable {
    let method: String
    let url: String
    /// Sorted by name (a `URLRequest` keeps them in a dictionary).
    let headers: [(name: String, value: String)]
    let body: Body
    let sentAt: Date

    enum Body: Equatable {
        case none
        case text(String)
        /// Not valid UTF-8: shown as its size only.
        case binary(Int)
    }

    init(_ request: URLRequest, sentAt: Date = Date()) {
        method = (request.httpMethod ?? "GET").uppercased()
        url = request.url?.absoluteString ?? ""
        headers = (request.allHTTPHeaderFields ?? [:])
            .map { (name: $0.key, value: $0.value) }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
        if let data = request.httpBody, !data.isEmpty {
            body = String(data: data, encoding: .utf8).map(Body.text) ?? .binary(data.count)
        } else {
            body = .none
        }
        self.sentAt = sentAt
    }

    static func == (a: SentRequest, b: SentRequest) -> Bool {
        a.method == b.method && a.url == b.url && a.body == b.body && a.sentAt == b.sentAt
            && a.headers.map(\.name) == b.headers.map(\.name) && a.headers.map(\.value) == b.headers.map(\.value)
    }

    /// The URL's query items, in order, for the Request tab's parameter list.
    var queryItems: [URLQueryItem] {
        URLComponents(string: url)?.queryItems ?? []
    }

    /// The request as a `curl` command, with the real values (for copying).
    var curl: String {
        var unique: [String: String] = [:]
        for header in headers { unique[header.name] = header.value }
        let text: String? = if case .text(let text) = body { text } else { nil }
        return CurlFormatter.command(method: method, url: url, headers: unique, body: text)
    }
}

/// Which header and query names carry credentials, so the Request tab hides
/// their values until asked (copying still gives the real ones).
enum SensitiveValue {
    static let mask = "••••••••"

    private static let exactNames: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie", "x-amz-security-token",
    ]
    private static let fragments = ["token", "secret", "password", "passwd", "apikey", "api-key", "api_key",
                                    "access-key", "access_key", "session", "signature", "auth"]

    static func isSensitive(_ name: String) -> Bool {
        let name = name.lowercased()
        return exactNames.contains(name) || fragments.contains { name.contains($0) }
    }

    /// The URL with the values of sensitive query items masked.
    static func maskingQuery(of url: String) -> String {
        guard var components = URLComponents(string: url), let query = components.percentEncodedQuery,
              let items = components.queryItems, items.contains(where: { isSensitive($0.name) })
        else { return url }
        // For display only: the mask isn't valid in a URL, so the parts are joined
        // as text, each pair kept as it was sent unless its value is hidden.
        let pairs = query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            let decoded = name.removingPercentEncoding ?? name
            guard parts.count == 2, isSensitive(decoded) else { return String(pair) }
            return "\(name)=\(mask)"
        }
        let fragment = components.percentEncodedFragment
        components.percentEncodedQuery = nil
        components.percentEncodedFragment = nil
        let base = components.string ?? url
        return base + "?" + pairs.joined(separator: "&") + (fragment.map { "#" + $0 } ?? "")
    }
}

/// HTTP status reason phrases (RFC 9110 and common extensions). Foundation's
/// `HTTPURLResponse.localizedString` gives lowercase text ("no error" for 200).
enum HTTPStatus {
    static func phrase(_ code: Int) -> String? {
        switch code {
        case 100: "Continue"
        case 101: "Switching Protocols"
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 203: "Non-Authoritative Information"
        case 204: "No Content"
        case 205: "Reset Content"
        case 206: "Partial Content"
        case 207: "Multi-Status"
        case 300: "Multiple Choices"
        case 301: "Moved Permanently"
        case 302: "Found"
        case 303: "See Other"
        case 304: "Not Modified"
        case 307: "Temporary Redirect"
        case 308: "Permanent Redirect"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 402: "Payment Required"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 407: "Proxy Authentication Required"
        case 408: "Request Timeout"
        case 409: "Conflict"
        case 410: "Gone"
        case 411: "Length Required"
        case 412: "Precondition Failed"
        case 413: "Content Too Large"
        case 414: "URI Too Long"
        case 415: "Unsupported Media Type"
        case 416: "Range Not Satisfiable"
        case 417: "Expectation Failed"
        case 418: "I'm a Teapot"
        case 421: "Misdirected Request"
        case 422: "Unprocessable Content"
        case 423: "Locked"
        case 424: "Failed Dependency"
        case 425: "Too Early"
        case 426: "Upgrade Required"
        case 428: "Precondition Required"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 451: "Unavailable For Legal Reasons"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        case 504: "Gateway Timeout"
        case 505: "HTTP Version Not Supported"
        case 507: "Insufficient Storage"
        case 508: "Loop Detected"
        case 511: "Network Authentication Required"
        default: nil
        }
    }

    /// Duration as API clients show it: "142 ms", "1.24 s".
    static func duration(_ seconds: TimeInterval) -> String {
        let ms = seconds * 1000
        if ms < 1000 { return "\(Int(ms.rounded())) ms" }
        return String(format: "%.2f s", seconds)
    }
}

/// The 1-based line numbers for a body, one per line as `Text` draws it.
/// Counts `\n` code units: Swift treats `\r\n` as one Character, so a
/// Character-based split would merge lines of a CRLF body.
enum LineNumbers {
    static func count(_ text: String) -> Int {
        text.utf8.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    static func gutter(_ text: String) -> String {
        (1...count(text)).map(String.init).joined(separator: "\n")
    }
}
