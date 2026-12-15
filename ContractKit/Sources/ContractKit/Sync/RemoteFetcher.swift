import Foundation

/// Remote OpenAPI fetching with conditional requests and SSRF guards (brief §9, §11).
///
/// Guards: http/https only, response size cap, timeout, redirect re-validation, and
/// DNS-resolved address checks against loopback/private/link-local ranges (opt-out
/// for intentional internal use).
public final class RemoteFetcher: NSObject, URLSessionTaskDelegate {
    public struct Policy: Sendable {
        public var maxBytes: Int = 25 * 1024 * 1024
        public var timeout: TimeInterval = 30
        public var allowPrivateNetworks: Bool = false
        public var allowInsecureHTTP: Bool = false
        public var maxRedirects: Int = 5
        public init() {}
    }

    public enum FetchResult: Sendable {
        case notModified
        case updated(data: Data, etag: String?, lastModified: String?)
    }

    public enum FetchError: Error, CustomStringConvertible {
        case invalidURL(String)
        case insecureHTTP
        case blockedAddress(String)
        case tooLarge(limit: Int)
        case httpStatus(Int)
        case tooManyRedirects
        case transport(String)

        public var description: String {
            switch self {
            case .invalidURL(let u): return "Invalid URL: \(u)"
            case .insecureHTTP: return "HTTP is disabled in Settings → Workspace"
            case .blockedAddress(let a): return "Blocked request to private/internal address (\(a)); enable 'Allow private and internal network addresses' in Settings → Workspace"
            case .tooLarge(let limit): return "Response exceeds size limit of \(limit) bytes"
            case .httpStatus(let s): return "HTTP \(s)"
            case .tooManyRedirects: return "Too many redirects"
            case .transport(let m): return "Network error: \(m)"
            }
        }
    }

    let policy: Policy
    private var redirectCount = 0

    public init(policy: Policy = Policy()) {
        self.policy = policy
        super.init()
    }

    public func fetch(urlString: String, etag: String?, lastModified: String?) async throws -> FetchResult {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            throw FetchError.invalidURL(urlString)
        }
        if scheme == "http" && !policy.allowInsecureHTTP { throw FetchError.insecureHTTP }
        try await validateAddress(of: url)

        var request = URLRequest(url: url, timeoutInterval: policy.timeout)
        request.setValue("application/json, application/yaml, text/yaml, */*", forHTTPHeaderField: "Accept")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        else if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }

        redirectCount = 0
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw FetchError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw FetchError.transport("non-HTTP response") }
        if http.statusCode == 304 { return .notModified }
        guard (200..<300).contains(http.statusCode) else { throw FetchError.httpStatus(http.statusCode) }

        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > policy.maxBytes { throw FetchError.tooLarge(limit: policy.maxBytes) }
        }
        return .updated(
            data: data,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
    }

    // MARK: Redirect validation

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        redirectCount += 1
        guard redirectCount <= policy.maxRedirects, let url = request.url else { return nil }
        do {
            try await validateAddress(of: url)
            return request
        } catch {
            return nil
        }
    }

    // MARK: SSRF address validation

    func validateAddress(of url: URL) async throws {
        guard let host = url.host else { throw FetchError.invalidURL(url.absoluteString) }
        if url.scheme?.lowercased() == "http" && !policy.allowInsecureHTTP {
            throw FetchError.insecureHTTP
        }
        guard !policy.allowPrivateNetworks else { return }
        if Self.isBlockedHostname(host) { throw FetchError.blockedAddress(host) }

        // Resolve and check every address (getaddrinfo). Note: this narrows, but does
        // not fully eliminate, DNS-rebinding races; a production build should pin the
        // validated address for the connection.
        // getaddrinfo blocks, for seconds when DNS is unreachable (offline, off VPN):
        // run it on a plain dispatch thread, never on a Swift concurrency thread.
        let resolved: Result<Void, Error> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Result { try Self.checkResolvedAddresses(of: host) })
            }
        }
        try resolved.get()
    }

    /// Resolves `host` and throws `blockedAddress` for any private/internal address.
    /// An unresolvable host passes: the transport then fails naturally.
    private static func checkResolvedAddresses(of host: String) throws {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0, let list = result else { return }
        defer { freeaddrinfo(list) }
        var cursor: UnsafeMutablePointer<addrinfo>? = list
        while let info = cursor {
            var blocked: String?
            if info.pointee.ai_family == AF_INET {
                info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { addr in
                    let a = addr.pointee.sin_addr.s_addr // network byte order
                    let b1 = UInt8(a & 0xFF), b2 = UInt8((a >> 8) & 0xFF)
                    if Self.isBlockedIPv4(b1, b2) { blocked = "\(b1).\(b2).x.x" }
                }
            } else if info.pointee.ai_family == AF_INET6 {
                info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { addr in
                    var bytes = [UInt8](repeating: 0, count: 16)
                    withUnsafeBytes(of: addr.pointee.sin6_addr) { raw in
                        for i in 0..<16 { bytes[i] = raw[i] }
                    }
                    if Self.isBlockedIPv6(bytes) { blocked = "IPv6 \(bytes.map { String(format: "%02x", $0) }.joined(separator: ":"))" }
                }
            }
            if let blocked { throw FetchError.blockedAddress(blocked) }
            cursor = info.pointee.ai_next
        }
    }

    static func isBlockedHostname(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h == "metadata.google.internal"
    }

    static func isBlockedIPv4(_ b1: UInt8, _ b2: UInt8) -> Bool {
        switch b1 {
        case 0, 10, 127: return true                       // this-network, private, loopback
        case 169: return b2 == 254                          // link-local (incl. cloud metadata)
        case 172: return (16...31).contains(b2)             // private
        case 192: return b2 == 168                          // private
        case 100: return (64...127).contains(b2)            // CGNAT
        default: return b1 >= 224                           // multicast + reserved
        }
    }

    static func isBlockedIPv6(_ b: [UInt8]) -> Bool {
        let allZero = b[0..<15].allSatisfy { $0 == 0 }
        if allZero && b[15] == 1 { return true }            // ::1 loopback
        if allZero && b[15] == 0 { return true }            // :: unspecified
        if (b[0] & 0xFE) == 0xFC { return true }            // fc00::/7 unique-local
        if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return true } // fe80::/10 link-local
        if b[0] == 0xFF { return true }                     // multicast
        // IPv4-mapped ::ffff:a.b.c.d
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF {
            return isBlockedIPv4(b[12], b[13])
        }
        return false
    }
}
