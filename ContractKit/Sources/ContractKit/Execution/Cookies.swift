import Foundation

/// One `name=value` pair of a `Cookie` header. Values are kept exactly as written:
/// cookies have no standard encoding, so decoding one would change what is sent.
public struct CookiePair: Equatable, Hashable, Codable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) { self.name = name; self.value = value }

    /// The pairs of a `Cookie` header value (`a=1; b=2`). Parts without a name are dropped.
    public static func parse(_ header: String) -> [CookiePair] {
        header.split(separator: ";").compactMap { part in
            guard let equals = part.firstIndex(of: "=") else { return nil }
            let name = part[..<equals].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : CookiePair(name: name, value: value)
        }
    }

    public static func header(_ pairs: [CookiePair]) -> String {
        pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// One pair per name, in first-seen order; the last value given for a name wins.
    public static func merging(_ pairs: [CookiePair]) -> [CookiePair] {
        var result: [CookiePair] = []
        for pair in pairs {
            if let i = result.firstIndex(where: { $0.name == pair.name }) { result[i] = pair } else { result.append(pair) }
        }
        return result
    }
}

/// The cookies servers set for one collection: stored from `Set-Cookie`, sent back
/// to matching requests. Domain, path, `Secure` and expiry matching is Foundation's
/// (`HTTPCookieStorage`), in a private in-memory storage: nothing is shared with
/// other collections or written to disk here. `archived()` / `init(archive:)` let the
/// app keep the jar in the Keychain, since cookies are credentials.
public final class CookieJar: @unchecked Sendable {
    // HTTPCookieStorage is thread-safe. `HTTPCookieStorage()` isn't usable on its
    // own; an ephemeral configuration's storage is a private, working one.
    private let storage: HTTPCookieStorage

    public init() {
        storage = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
    }

    public convenience init(archive: String) {
        self.init()
        let entries = (try? JSONDecoder().decode([Entry].self, from: Data(archive.utf8))) ?? []
        for cookie in entries.compactMap(\.cookie) { storage.setCookie(cookie) }
    }

    /// Every live cookie, by domain, then path, then name.
    public var cookies: [HTTPCookie] {
        (storage.cookies ?? []).filter { ($0.expiresDate ?? .distantFuture) > Date() }
            .sorted { ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name) }
    }

    /// The cookies a request to `url` carries, longest path first (RFC 6265 §5.4).
    public func cookies(for url: URL) -> [HTTPCookie] {
        (storage.cookies(for: url) ?? []).filter { ($0.expiresDate ?? .distantFuture) > Date() }
            .sorted { $0.path.count == $1.path.count ? $0.name < $1.name : $0.path.count > $1.path.count }
    }

    func pairs(for url: URL?) -> [CookiePair] {
        guard let url else { return [] }
        // Same name on two paths: the most specific one is sent, as listed first.
        var seen = Set<String>()
        return cookies(for: url).filter { seen.insert($0.name).inserted }
            .map { CookiePair(name: $0.name, value: $0.value) }
    }

    /// The cookies a response sets. An already expired one is a deletion.
    static func cookies(in response: HTTPURLResponse) -> [HTTPCookie] {
        guard let url = response.url else { return [] }
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields { fields[String(describing: key)] = String(describing: value) }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
    }

    /// Stores what a response from `url` set (an expired cookie deletes the stored one).
    func store(_ cookies: [HTTPCookie], for url: URL) {
        for cookie in cookies {
            // A server may only set cookies for its own host or a parent domain.
            guard Self.domain(cookie.domain, covers: url.host ?? "") else { continue }
            // `HTTPCookieStorage` keeps the stored cookie when an expired one is set.
            if let expires = cookie.expiresDate, expires <= Date() {
                for stored in storage.cookies ?? []
                where stored.name == cookie.name && stored.domain == cookie.domain && stored.path == cookie.path {
                    storage.deleteCookie(stored)
                }
            } else {
                storage.setCookie(cookie)
            }
        }
    }

    public func remove(_ cookie: HTTPCookie) { storage.deleteCookie(cookie) }

    public func removeAll() { for cookie in storage.cookies ?? [] { storage.deleteCookie(cookie) } }

    static func domain(_ domain: String, covers host: String) -> Bool {
        let domain = domain.lowercased(), host = host.lowercased()
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return host == bare || host.hasSuffix("." + bare)
    }

    // MARK: Archive

    /// The jar as JSON text, for the Keychain. Session cookies (no expiry) are kept
    /// too: quitting the app shouldn't sign the user out of the API being tested.
    public func archived() -> String {
        let data = (try? JSONEncoder().encode(cookies.map(Entry.init))) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private struct Entry: Codable {
        var name, value, domain, path: String
        var expires: Date?
        var secure, httpOnly: Bool

        init(_ cookie: HTTPCookie) {
            name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
            expires = cookie.expiresDate; secure = cookie.isSecure; httpOnly = cookie.isHTTPOnly
        }

        var cookie: HTTPCookie? {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
            if let expires { properties[.expires] = expires }
            if secure { properties[.secure] = "TRUE" }
            if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            return HTTPCookie(properties: properties)
        }
    }
}

/// Where a request's cookies come from.
public struct RequestCookies: Sendable {
    /// Set on the request itself; they win over the jar's.
    public var own: [CookiePair]
    /// What servers set before; nil when automatic cookies are off.
    public var jar: CookieJar?

    public init(own: [CookiePair] = [], jar: CookieJar? = nil) { self.own = own; self.jar = jar }

    /// Writes the one `Cookie` header: the jar's cookies for the URL, overridden by
    /// name by the contract's cookie parameters (`declared`), then by the request's
    /// own cookies, then by a `Cookie` header typed in Headers. Call before
    /// `applyAuth`: an AWS signature covers this header.
    public func apply(to request: inout URLRequest, declared: [CookiePair] = [], variables: [String: String]) {
        let typed = CookiePair.parse(request.value(forHTTPHeaderField: "Cookie") ?? "")
        let mine = (declared + own).map {
            CookiePair(name: $0.name, value: RequestBuilder.substitute($0.value, variables: variables))
        }
        let all = CookiePair.merging((jar?.pairs(for: request.url) ?? []) + mine + typed)
        request.setValue(all.isEmpty ? nil : CookiePair.header(all), forHTTPHeaderField: "Cookie")
    }
}

/// A cookie a response set, for display.
public struct ReceivedCookie: Equatable, Sendable {
    public var name, value, domain, path: String
    public var expires: Date?
    public var isSecure, isHTTPOnly: Bool

    init(_ cookie: HTTPCookie) {
        name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
        expires = cookie.expiresDate; isSecure = cookie.isSecure; isHTTPOnly = cookie.isHTTPOnly
    }
}
