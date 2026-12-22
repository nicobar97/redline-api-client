import Foundation

/// A request to turn into code: what an HTTP client would send.
public struct SnippetRequest: Equatable, Sendable {
    public var method: String
    public var url: String
    /// In the order to emit them (callers sort; duplicates are kept).
    public var headers: [Header]
    public var body: String?

    public struct Header: Equatable, Sendable {
        public var name: String
        public var value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }

    public init(method: String, url: String, headers: [Header], body: String?) {
        self.method = method.uppercased()
        self.url = url
        self.headers = headers
        self.body = (body?.isEmpty ?? true) ? nil : body
    }

    /// A `URLRequest` as built for sending (headers sorted by name; a body that
    /// isn't UTF-8 is left out).
    public init(_ request: URLRequest) {
        let headers = (request.allHTTPHeaderFields ?? [:])
            .map { Header(name: $0.key, value: $0.value) }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
        self.init(method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "",
                  headers: headers, body: request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
    }
}

/// Turns a request into ready-to-run code for common tools and languages, in
/// the manner of API clients' "code snippet" panels. Pure: no I/O, no app state.
public enum CodeSnippetGenerator {
    public enum Language: String, CaseIterable, Identifiable, Sendable {
        case curl, httpie, http, javascript, python, swift, go

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .curl: "cURL"
            case .httpie: "HTTPie"
            case .http: "HTTP"
            case .javascript: "JavaScript (fetch)"
            case .python: "Python (requests)"
            case .swift: "Swift (URLSession)"
            case .go: "Go (net/http)"
            }
        }
    }

    public static func generate(_ request: SnippetRequest, language: Language) -> String {
        switch language {
        case .curl: curl(request)
        case .httpie: httpie(request)
        case .http: http(request)
        case .javascript: javascript(request)
        case .python: python(request)
        case .swift: swift(request)
        case .go: go(request)
        }
    }

    // MARK: Shell

    /// `curl -X METHOD 'url' \` with one `-H` per header and `--data-raw` for the body.
    static func curl(_ r: SnippetRequest) -> String {
        // `-X HEAD` makes curl wait for a body that never comes.
        let method = r.method == "HEAD" && r.body == nil ? "--head" : "-X \(r.method)"
        var parts = ["curl \(method) \(shellQuoted(r.url))"]
        for header in r.headers { parts.append("-H \(shellQuoted("\(header.name): \(header.value)"))") }
        // `--data` would read a body that starts with `@` from a file.
        if let body = r.body { parts.append("--data-raw \(shellQuoted(body))") }
        return parts.joined(separator: " \\\n  ")
    }

    /// HTTPie 3: `http --raw 'body' METHOD 'url' 'Name:Value'`.
    static func httpie(_ r: SnippetRequest) -> String {
        var parts = ["http"]
        if let body = r.body { parts.append("--raw \(shellQuoted(body))") }
        parts.append("\(r.method) \(shellQuoted(r.url))")
        for header in r.headers { parts.append(shellQuoted("\(header.name):\(header.value)")) }
        return parts.joined(separator: " \\\n  ")
    }

    /// Single-quotes a shell word; embedded single quotes become `'\''`.
    public static func shellQuoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: HTTP message

    /// The HTTP/1.1 request message: request line, Host, headers, body.
    static func http(_ r: SnippetRequest) -> String {
        let components = URLComponents(string: r.url)
        var target = components?.percentEncodedPath ?? "/"
        if target.isEmpty { target = "/" }
        if let query = components?.percentEncodedQuery { target += "?" + query }
        var lines = ["\(r.method) \(target) HTTP/1.1"]
        if let host = components?.host, !r.headers.contains(where: { $0.name.lowercased() == "host" }) {
            lines.append("Host: \(host)\(components?.port.map { ":\($0)" } ?? "")")
        }
        for header in r.headers { lines.append("\(header.name): \(header.value)") }
        var message = lines.joined(separator: "\n")
        if let body = r.body { message += "\n\n" + body }
        return message
    }

    // MARK: JavaScript

    static func javascript(_ r: SnippetRequest) -> String {
        var options = ["  method: \(quoted(r.method)),"]
        if !r.headers.isEmpty {
            options.append("  headers: {")
            for header in r.headers { options.append("    \(quoted(header.name)): \(quoted(header.value)),") }
            options.append("  },")
        }
        if let body = r.body { options.append("  body: \(quoted(body)),") }
        return """
        const response = await fetch(\(quoted(r.url)), {
        \(options.joined(separator: "\n"))
        });

        console.log(response.status);
        console.log(await response.text());
        """
    }

    // MARK: Python

    static func python(_ r: SnippetRequest) -> String {
        var arguments = ["    \(quoted(r.method)),", "    \(quoted(r.url)),"]
        if !r.headers.isEmpty {
            arguments.append("    headers={")
            for header in r.headers { arguments.append("        \(quoted(header.name)): \(quoted(header.value)),") }
            arguments.append("    },")
        }
        if let body = r.body { arguments.append("    data=\(quoted(body)),") }
        return """
        import requests

        response = requests.request(
        \(arguments.joined(separator: "\n"))
        )

        print(response.status_code)
        print(response.text)
        """
    }

    // MARK: Swift

    static func swift(_ r: SnippetRequest) -> String {
        var lines = [
            "import Foundation",
            "",
            "var request = URLRequest(url: URL(string: \(quoted(r.url, style: .swift)))!)",
            "request.httpMethod = \(quoted(r.method, style: .swift))",
        ]
        for header in r.headers {
            lines.append("request.setValue(\(quoted(header.value, style: .swift)), forHTTPHeaderField: \(quoted(header.name, style: .swift)))")
        }
        if let body = r.body { lines.append("request.httpBody = Data(\(quoted(body, style: .swift)).utf8)") }
        lines += [
            "",
            "let (data, response) = try await URLSession.shared.data(for: request)",
            "print((response as? HTTPURLResponse)?.statusCode ?? 0)",
            "print(String(decoding: data, as: UTF8.self))",
        ]
        return lines.joined(separator: "\n")
    }

    // MARK: Go

    static func go(_ r: SnippetRequest) -> String {
        var imports = ["\"fmt\"", "\"io\"", "\"net/http\""]
        if r.body != nil { imports.append("\"strings\"") }
        var body = ""
        if let text = r.body {
            body = "\tbody := strings.NewReader(\(quoted(text)))\n"
        }
        let headers = r.headers.map { "\treq.Header.Set(\(quoted($0.name)), \(quoted($0.value)))" }
        return """
        package main

        import (
        \(imports.map { "\t" + $0 }.joined(separator: "\n"))
        )

        func main() {
        \(body)\treq, err := http.NewRequest(\(quoted(r.method)), \(quoted(r.url)), \(r.body == nil ? "nil" : "body"))
        \tif err != nil {
        \t\tpanic(err)
        \t}
        \(headers.isEmpty ? "" : headers.joined(separator: "\n") + "\n")
        \tres, err := http.DefaultClient.Do(req)
        \tif err != nil {
        \t\tpanic(err)
        \t}
        \tdefer res.Body.Close()

        \tdata, _ := io.ReadAll(res.Body)
        \tfmt.Println(res.Status)
        \tfmt.Println(string(data))
        }
        """
    }

    // MARK: String literals

    enum QuoteStyle { case cLike, swift }

    /// A double-quoted string literal: `\` `"` and control characters escaped.
    /// The C-like form (`\n`, `\uXXXX`) is valid in JavaScript, Python and Go;
    /// Swift writes `\u{XX}`.
    static func quoted(_ text: String, style: QuoteStyle = .cLike) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029:
                switch style {
                case .cLike: out += String(format: "\\u%04X", scalar.value)
                case .swift: out += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
                }
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
