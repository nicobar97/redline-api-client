import Foundation

/// Reads a `curl` command line, as copied from a terminal, API docs or a browser's
/// "Copy as cURL", into a request.
///
/// Options that change the request are applied; ones that only change how curl runs
/// or prints (`-s`, `-v`, `-o file`, `--max-time 5`) are accepted and ignored. An
/// option that isn't known is an explicit error, never silently dropped.
public enum CurlRequestParser {
    public enum ParseError: LocalizedError, Equatable {
        case invalidCommand
        case missingValue(String)
        case missingURL
        case invalidURL
        case unsupportedOption(String)
        case fileNotSupported(String)

        public var errorDescription: String? {
            switch self {
            case .invalidCommand: return "Paste a cURL command beginning with curl."
            case .missingValue(let option): return "The cURL option \(option) needs a value."
            case .missingURL: return "The cURL command does not include a URL."
            case .invalidURL: return "The cURL URL must use http or https."
            case .unsupportedOption(let option): return "The cURL option \(option) is not supported yet."
            case .fileNotSupported(let option):
                return "The cURL option \(option) reads from a file, which can't be imported. Put the value in the command instead."
            }
        }
    }

    public static func parse(_ source: String) throws -> ClientData.DraftRequest {
        let tokens = try tokenize(source)
        guard tokens.first?.lowercased() == "curl" else { throw ParseError.invalidCommand }
        var command = Command()
        var index = 1
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            func value(attached: String? = nil) throws -> String {
                if let attached { return attached }
                guard index < tokens.count else { throw ParseError.missingValue(token) }
                defer { index += 1 }
                return tokens[index]
            }
            if token.hasPrefix("--") {
                try command.apply(try option(long: token), as: token) { try value() }
            } else if token.hasPrefix("-"), token.count > 1 {
                // Short options combine (`-sSL`) and take their value attached (`-XPOST`).
                var rest = token.dropFirst()
                while let letter = rest.popFirst() {
                    let short = "-\(letter)"
                    guard let option = shortOptions[letter] else { throw ParseError.unsupportedOption(short) }
                    let attached = rest.isEmpty ? nil : String(rest)
                    if option.takesValue { rest = "" }
                    try command.apply(option, as: short) { try value(attached: attached) }
                }
            } else if command.url == nil {
                command.url = token
            }
        }
        return try command.request()
    }

    // MARK: Options

    private enum Option {
        case method, header, cookie, user, url, get, head
        case data, dataRaw, dataBinary, dataURLEncode, json, form, formString
        case userAgent, referer, bearer
        case ignoredFlag, ignoredValue

        var takesValue: Bool {
            switch self {
            case .get, .head, .ignoredFlag: return false
            default: return true
            }
        }
    }

    private static let shortOptions: [Character: Option] = [
        "X": .method, "H": .header, "b": .cookie, "u": .user, "G": .get, "I": .head,
        "d": .data, "F": .form, "A": .userAgent, "e": .referer,
        "L": .ignoredFlag, "s": .ignoredFlag, "S": .ignoredFlag, "k": .ignoredFlag, "i": .ignoredFlag,
        "v": .ignoredFlag, "f": .ignoredFlag, "g": .ignoredFlag, "N": .ignoredFlag, "#": .ignoredFlag,
        "O": .ignoredFlag, "J": .ignoredFlag, "j": .ignoredFlag, "n": .ignoredFlag, "q": .ignoredFlag,
        "0": .ignoredFlag, "1": .ignoredFlag, "4": .ignoredFlag, "6": .ignoredFlag,
        "o": .ignoredValue, "m": .ignoredValue, "w": .ignoredValue, "c": .ignoredValue, "D": .ignoredValue,
    ]

    private static let longOptions: [String: Option] = [
        "request": .method, "header": .header, "cookie": .cookie, "user": .user, "url": .url,
        "get": .get, "head": .head, "data": .data, "data-ascii": .data, "data-raw": .dataRaw,
        "data-binary": .dataBinary, "data-urlencode": .dataURLEncode, "json": .json,
        "form": .form, "form-string": .formString, "user-agent": .userAgent, "referer": .referer,
        "oauth2-bearer": .bearer,
        "location": .ignoredFlag, "location-trusted": .ignoredFlag, "silent": .ignoredFlag,
        "show-error": .ignoredFlag, "insecure": .ignoredFlag, "include": .ignoredFlag, "verbose": .ignoredFlag,
        "compressed": .ignoredFlag, "fail": .ignoredFlag, "fail-with-body": .ignoredFlag, "globoff": .ignoredFlag,
        "no-buffer": .ignoredFlag, "progress-bar": .ignoredFlag, "no-progress-meter": .ignoredFlag,
        "remote-name": .ignoredFlag, "junk-session-cookies": .ignoredFlag, "basic": .ignoredFlag,
        "http1.0": .ignoredFlag, "http1.1": .ignoredFlag, "http2": .ignoredFlag,
        "http2-prior-knowledge": .ignoredFlag, "http3": .ignoredFlag, "ipv4": .ignoredFlag, "ipv6": .ignoredFlag,
        "tlsv1.2": .ignoredFlag, "tlsv1.3": .ignoredFlag, "ssl-no-revoke": .ignoredFlag, "path-as-is": .ignoredFlag,
        "output": .ignoredValue, "max-time": .ignoredValue, "connect-timeout": .ignoredValue,
        "write-out": .ignoredValue, "cookie-jar": .ignoredValue, "dump-header": .ignoredValue,
        "retry": .ignoredValue, "retry-delay": .ignoredValue, "retry-max-time": .ignoredValue,
        "max-redirs": .ignoredValue,
    ]

    private static func option(long token: String) throws -> Option {
        guard let option = longOptions[String(token.dropFirst(2))] else { throw ParseError.unsupportedOption(token) }
        return option
    }

    // MARK: Building the request

    private struct Command {
        var url: String?
        var method: String?
        var headers: [String: String] = [:]
        var cookies: [String] = []
        /// `-d` pieces, joined with `&` as curl does.
        var data: [String] = []
        var isJSON = false
        var form = JSONObject()
        var forceGet = false
        var head = false

        mutating func apply(_ option: Option, as name: String, value: () throws -> String) throws {
            switch option {
            case .method: method = try value().uppercased()
            case .url: url = try value()
            case .get: forceGet = true
            case .head: head = true
            case .header: try addHeader(try value())
            case .cookie:
                let text = try value()
                // Without a `=`, curl reads the value as a cookie file's name.
                guard text.isEmpty || text.contains("=") else { throw ParseError.fileNotSupported(name) }
                cookies.append(text)
            case .user: setHeader("Authorization", "Basic \(Data(try value().utf8).base64EncodedString())")
            case .bearer: setHeader("Authorization", "Bearer \(try value())")
            case .userAgent: setHeader("User-Agent", try value())
            case .referer: setHeader("Referer", try value())
            case .data:
                // `-d @file` strips newlines from the file; inline text is kept as is.
                data.append(try inline(try value(), name))
            case .dataBinary: data.append(try inline(try value(), name))
            case .dataRaw: data.append(try value())
            case .dataURLEncode: data.append(try Self.urlEncoded(try value(), name))
            case .json:
                data.append(try inline(try value(), name))
                isJSON = true
            case .form, .formString:
                let field = try value()
                guard let equals = field.firstIndex(of: "=") else { throw ParseError.missingValue(name) }
                let text = String(field[field.index(after: equals)...])
                if option == .form, text.hasPrefix("@") || text.hasPrefix("<") { throw ParseError.fileNotSupported(name) }
                form.set(String(field[..<equals]), .string(text))
            case .ignoredFlag: break
            case .ignoredValue: _ = try value()
            }
        }

        private func inline(_ text: String, _ name: String) throws -> String {
            if text.hasPrefix("@") { throw ParseError.fileNotSupported(name) }
            return text
        }

        /// `content`, `=content` and `name=content`: the content is encoded, the name isn't.
        private static func urlEncoded(_ text: String, _ name: String) throws -> String {
            guard let equals = text.firstIndex(of: "=") else {
                if text.contains("@") { throw ParseError.fileNotSupported(name) }
                return FormEncoding.encode(text)
            }
            let content = FormEncoding.encode(String(text[text.index(after: equals)...]))
            return equals == text.startIndex ? content : text[..<equals] + "=" + content
        }

        private mutating func addHeader(_ raw: String) throws {
            if raw.hasPrefix("@") { throw ParseError.fileNotSupported("-H") }
            guard let colon = raw.firstIndex(of: ":") else {
                // `Name;` sends the header with an empty value.
                if raw.hasSuffix(";") { setHeader(String(raw.dropLast()), ""); return }
                throw ParseError.missingValue("-H")
            }
            let name = String(raw[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            // `Name:` with no value tells curl not to send that header.
            if value.isEmpty { return }
            if name.lowercased() == "cookie" { cookies.append(value) } else { setHeader(name, value) }
        }

        private mutating func setHeader(_ name: String, _ value: String) {
            for key in headers.keys where key.lowercased() == name.lowercased() { headers.removeValue(forKey: key) }
            headers[name] = value
        }

        private func hasHeader(_ name: String) -> Bool { headers.keys.contains { $0.lowercased() == name } }

        func request() throws -> ClientData.DraftRequest {
            guard var urlString = url else { throw ParseError.missingURL }
            var copy = self
            // curl assumes http:// for a bare host.
            if !urlString.contains("://"), !urlString.hasPrefix("{{") { urlString = "http://" + urlString }
            if !urlString.hasPrefix("{{") {
                guard let scheme = urlString.range(of: "://").map({ urlString[..<$0.lowerBound].lowercased() }),
                      ["http", "https"].contains(scheme),
                      RequestURLParts.parse(urlString).server.map({ $0.count > scheme.count + 3 }) == true
                else { throw ParseError.invalidURL }
            }
            var body: String? = data.isEmpty ? nil : data.joined(separator: isJSON ? "" : "&")
            if forceGet, let query = body {
                let fragment = urlString.firstIndex(of: "#").map { String(urlString[$0...]) } ?? ""
                urlString.removeLast(fragment.count)
                if !query.isEmpty { urlString += (urlString.contains("?") ? "&" : "?") + query }
                urlString += fragment
                body = nil
            }
            if !form.isEmpty {
                // Kept as a JSON object of fields; Send encodes it as multipart.
                body = JSONValue.object(form).serialized()
                copy.setHeader("Content-Type", "multipart/form-data")
            } else if body != nil, !hasHeader("content-type") {
                copy.setHeader("Content-Type", Self.contentType(of: body ?? "", isJSON: isJSON))
            }
            if isJSON, !hasHeader("accept") { copy.setHeader("Accept", "application/json") }
            let pairs = cookies.flatMap(CookiePair.parse)
            if !pairs.isEmpty { copy.setHeader("Cookie", CookiePair.header(CookiePair.merging(pairs))) }

            let path = RequestURLParts.parse(urlString).path
            let lastSegment = path.split(separator: "/").last.map(String.init)
            return ClientData.DraftRequest(
                name: lastSegment ?? URL(string: urlString)?.host ?? "New Request",
                method: method ?? (head ? "HEAD" : (forceGet || (body == nil) ? "GET" : "POST")),
                url: urlString, headers: copy.headers, body: body)
        }

        /// curl labels `-d` data a form unless told otherwise. A command that forgot
        /// the header but plainly sends JSON is read as JSON.
        private static func contentType(of body: String, isJSON: Bool) -> String {
            if isJSON { return "application/json" }
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            let looksJSON = (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) && (try? JSONValue.parse(trimmed)) != nil
            return looksJSON ? "application/json" : "application/x-www-form-urlencoded"
        }
    }

    // MARK: Shell words

    /// Splits a POSIX shell command into words: single quotes are literal, double
    /// quotes keep a backslash unless it escapes `$`, `` ` ``, `"`, `\` or a line
    /// break, `$'…'` (what browsers copy) decodes C escapes, and a backslash before
    /// a line break continues the line. Quoted empty words are kept.
    static func tokenize(_ source: String) throws -> [String] {
        // CRLF is one Character in Swift: normalize so line continuations match.
        let chars = Array(source.replacingOccurrences(of: "\r\n", with: "\n"))
        var tokens: [String] = []
        var current: String?
        var i = 0
        func append(_ character: Character) { current = (current ?? "") + String(character) }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\\":
                guard i + 1 < chars.count else { throw ParseError.invalidCommand }
                if chars[i + 1] != "\n" { append(chars[i + 1]) }
                i += 2
            case "'":
                current = current ?? ""
                i += 1
                while i < chars.count, chars[i] != "'" { append(chars[i]); i += 1 }
                guard i < chars.count else { throw ParseError.invalidCommand }
                i += 1
            case "\"":
                current = current ?? ""
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count {
                        let next = chars[i + 1]
                        if next == "\n" { i += 2; continue }
                        if "$`\"\\".contains(next) { append(next); i += 2; continue }
                    }
                    append(chars[i]); i += 1
                }
                guard i < chars.count else { throw ParseError.invalidCommand }
                i += 1
            case "$" where i + 1 < chars.count && chars[i + 1] == "'":
                let (text, end) = try ansiQuoted(chars, from: i + 2)
                current = (current ?? "") + text
                i = end
            case _ where c.isWhitespace:
                if let word = current { tokens.append(word); current = nil }
                i += 1
            default:
                append(c); i += 1
            }
        }
        if let word = current { tokens.append(word) }
        return tokens
    }

    /// The inside of `$'…'`, starting after the quote; returns the index past the end.
    private static func ansiQuoted(_ chars: [Character], from start: Int) throws -> (String, Int) {
        var bytes: [UInt8] = []
        var units: [UInt16] = []
        // \uXXXX may be a surrogate pair split over two escapes.
        func flushUnits() { bytes += Array(String(decoding: units, as: UTF16.self).utf8); units = [] }
        var i = start
        func digits(_ limit: Int, _ radix: Int) -> UInt32? {
            var text = ""
            while text.count < limit, i < chars.count, chars[i].isASCII,
                  chars[i].hexDigitValue.map({ $0 < radix }) == true { text.append(chars[i]); i += 1 }
            return UInt32(text, radix: radix)
        }
        while i < chars.count {
            let c = chars[i]
            i += 1
            if c == "'" { flushUnits(); return (String(decoding: bytes, as: UTF8.self), i) }
            guard c == "\\" else { flushUnits(); bytes += Array(String(c).utf8); continue }
            guard i < chars.count else { break }
            let escape = chars[i]
            i += 1
            if escape == "u" {
                guard let code = digits(4, 16) else { throw ParseError.invalidCommand }
                units.append(UInt16(code)); continue
            }
            flushUnits()
            switch escape {
            case "n": bytes.append(0x0A)
            case "r": bytes.append(0x0D)
            case "t": bytes.append(0x09)
            case "a": bytes.append(0x07)
            case "b": bytes.append(0x08)
            case "f": bytes.append(0x0C)
            case "v": bytes.append(0x0B)
            case "e", "E": bytes.append(0x1B)
            case "x":
                guard let code = digits(2, 16) else { throw ParseError.invalidCommand }
                bytes.append(UInt8(code))
            case "U":
                guard let code = digits(8, 16), let scalar = Unicode.Scalar(code) else { throw ParseError.invalidCommand }
                bytes += Array(String(Character(scalar)).utf8)
            case "0"..."7":
                i -= 1
                if let code = digits(3, 8) { bytes.append(UInt8(truncatingIfNeeded: code)) }
            case "\\", "'", "\"", "?": bytes += Array(String(escape).utf8)
            default: bytes += Array("\\\(escape)".utf8)
            }
        }
        throw ParseError.invalidCommand
    }
}

/// `application/x-www-form-urlencoded` percent-encoding (RFC 3986 unreserved kept).
enum FormEncoding {
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}
