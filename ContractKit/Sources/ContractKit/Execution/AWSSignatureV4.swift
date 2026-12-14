import Foundation
import CryptoKit

/// Credentials for AWS Signature Version 4. Every field may hold `{{variables}}`;
/// they are substituted when the request is signed.
public struct AWSSignatureCredentials: Sendable, Equatable {
    public var accessKey: String
    public var secretKey: String
    /// Temporary credentials (STS, SSO) also need their session token.
    public var sessionToken: String
    /// Empty: taken from an `amazonaws.com` host when it names one.
    public var region: String
    /// Empty: taken from an `amazonaws.com` host when it names one.
    public var service: String

    public init(accessKey: String = "", secretKey: String = "", sessionToken: String = "",
                region: String = "", service: String = "") {
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.sessionToken = sessionToken
        self.region = region
        self.service = service
    }
}

/// AWS Signature Version 4 (`AWS4-HMAC-SHA256`), signed in the `Authorization` header.
///
/// It signs the finished request: method, URL, every header set so far and the
/// body. So it must run after all of them are final; `RequestBuilder.applyAuth` is
/// the last step of every request path for that reason.
public enum AWSSignatureV4 {
    public enum SignError: Error, LocalizedError, Equatable {
        case missingCredentials
        case missingRegionOrService(host: String)
        case invalidURL

        public var errorDescription: String? {
            switch self {
            case .missingCredentials:
                return "AWS Signature needs an access key and a secret key (Auth tab)."
            case .missingRegionOrService(let host):
                return "AWS Signature needs a region and a service: set them in the Auth tab (\(host) doesn't name them)."
            case .invalidURL:
                return "AWS Signature: the request URL has no host."
            }
        }
    }

    static let algorithm = "AWS4-HMAC-SHA256"
    /// Headers a client or proxy may add or change on the way; left out of the
    /// signature, as the AWS SDKs do.
    static let unsignedHeaders: Set<String> = ["authorization", "user-agent", "expect", "x-amzn-trace-id"]

    /// Signs `request` in place: sets `X-Amz-Date`, `X-Amz-Security-Token` (with a
    /// session token), `X-Amz-Content-Sha256` (S3 only, which requires it) and
    /// `Authorization`. Signing again replaces the previous signature.
    public static func sign(_ request: inout URLRequest, credentials raw: AWSSignatureCredentials,
                            variables: [String: String] = [:], date: Date = Date()) throws {
        let sub = { (text: String) in
            RequestBuilder.substitute(text, variables: variables).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let accessKey = sub(raw.accessKey), secretKey = sub(raw.secretKey), token = sub(raw.sessionToken)
        guard !accessKey.isEmpty, !secretKey.isEmpty else { throw SignError.missingCredentials }
        guard let url = request.url, let host = url.host, !host.isEmpty else { throw SignError.invalidURL }
        let inferred = inferScope(fromHost: host)
        let region = sub(raw.region).isEmpty ? inferred?.region ?? "" : sub(raw.region)
        let service = sub(raw.service).isEmpty ? inferred?.service ?? "" : sub(raw.service)
        guard !region.isEmpty, !service.isEmpty else { throw SignError.missingRegionOrService(host: host) }

        let amzDate = timestamp(date)
        let day = String(amzDate.prefix(8))
        let body = request.httpBody ?? Data()
        let payloadHash = hex(SHA256.hash(data: body))

        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(amzDate, forHTTPHeaderField: "X-Amz-Date")
        request.setValue(token.isEmpty ? nil : token, forHTTPHeaderField: "X-Amz-Security-Token")
        request.setValue(service == "s3" ? payloadHash : nil, forHTTPHeaderField: "X-Amz-Content-Sha256")

        var headers: [String: String] = [:]
        for (name, value) in request.allHTTPHeaderFields ?? [:] where !unsignedHeaders.contains(name.lowercased()) {
            headers[name.lowercased()] = canonicalHeaderValue(value)
        }
        headers["host"] = hostHeader(url)
        let signedHeaders = headers.keys.sorted()
        let canonicalRequest = [
            (request.httpMethod ?? "GET").uppercased(),
            canonicalURI(url, service: service),
            canonicalQuery(url),
            signedHeaders.map { "\($0):\(headers[$0]!)\n" }.joined(),
            signedHeaders.joined(separator: ";"),
            payloadHash,
        ].joined(separator: "\n")

        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let stringToSign = [algorithm, amzDate, scope,
                            hex(SHA256.hash(data: Data(canonicalRequest.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data("AWS4\(secretKey)".utf8))
        for part in [day, region, service, "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key))
        request.setValue("\(algorithm) Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders.joined(separator: ";")), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
    }

    /// Region and service an AWS endpoint names: `<service>.<region>.amazonaws.com`,
    /// with anything before them (an API id, a bucket) ignored, and global
    /// endpoints such as `iam.amazonaws.com` in `us-east-1`.
    public static func inferScope(fromHost host: String) -> (region: String, service: String)? {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        if labels.last == "cn" { labels.removeLast() }
        guard labels.count >= 3, labels.suffix(2) == ["amazonaws", "com"] else { return nil }
        labels.removeLast(2)
        if let index = labels.lastIndex(where: isRegion) {
            guard index > 0 else { return nil }
            var service = labels[index - 1]
            // Dual-stack and FIPS endpoints put a marker before the region.
            if ["dualstack", "fips"].contains(service), index > 1 { service = labels[index - 2] }
            if service.hasPrefix("s3-") || service == "s3" { service = "s3" }
            return (labels[index], service)
        }
        guard let last = labels.last else { return nil }
        return ("us-east-1", last.hasPrefix("s3") ? "s3" : last)
    }

    private static func isRegion(_ label: String) -> Bool {
        label.range(of: #"^[a-z]{2}(-gov|-iso[a-z]?)?-[a-z]+-\d+$"#, options: .regularExpression) != nil
    }

    // MARK: Canonical form

    /// RFC 3986 unreserved characters are the only ones left unencoded.
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    /// The path as sent (already percent-encoded), each segment encoded once more,
    /// as the AWS SDKs do: `a%20b` signs as `a%2520b`, `a:b` as `a%3Ab`. S3 signs
    /// the path itself: each segment decoded, then encoded once.
    static func canonicalURI(_ url: URL, service: String) -> String {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        guard !path.isEmpty else { return "/" }
        return path.split(separator: "/", omittingEmptySubsequences: false).map { segment in
            let sent = String(segment)
            return service == "s3" ? encode(sent.removingPercentEncoding ?? sent) : encode(sent)
        }.joined(separator: "/")
    }

    /// Names and values encoded, sorted by name then value.
    static func canonicalQuery(_ url: URL) -> String {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
              !query.isEmpty else { return "" }
        let pairs = query.split(separator: "&").map { pair -> (String, String) in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let decode = { (s: String) in s.removingPercentEncoding ?? s }
            return (encode(decode(parts[0])), encode(decode(parts.count > 1 ? parts[1] : "")))
        }
        return pairs.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    private static func canonicalHeaderValue(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// What the HTTP client sends as `Host`: the port only when it isn't the default.
    private static func hostHeader(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        guard let port = url.port else { return host }
        let defaultPort = url.scheme?.lowercased() == "http" ? 80 : 443
        return port == defaultPort ? host : "\(host):\(port)"
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
