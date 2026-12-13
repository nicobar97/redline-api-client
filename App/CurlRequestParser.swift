import Foundation
import ContractKit

enum CurlRequestParser {
    enum ParseError: LocalizedError {
        case invalidCommand
        case missingValue(String)
        case missingURL
        case invalidURL
        case unsupportedOption(String)

        var errorDescription: String? {
            switch self {
            case .invalidCommand: return "Paste a cURL command beginning with curl."
            case .missingValue(let option): return "The cURL option \(option) needs a value."
            case .missingURL: return "The cURL command does not include a URL."
            case .invalidURL: return "The cURL URL must use http or https."
            case .unsupportedOption(let option): return "The cURL option \(option) is not supported yet."
            }
        }
    }

    static func parse(_ source: String) throws -> ClientData.DraftRequest {
        let tokens = try tokenize(source)
        guard tokens.first?.lowercased() == "curl" else { throw ParseError.invalidCommand }

        var method: String?
        var urlString: String?
        var headers: [String: String] = [:]
        var body: String?
        var basicAuth: String?
        var forceGet = false
        var head = false
        var index = 1

        func value(after option: String) throws -> String {
            guard index + 1 < tokens.count else { throw ParseError.missingValue(option) }
            index += 1
            return tokens[index]
        }

        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case "-X", "--request": method = try value(after: token)
            case "-H", "--header":
                let raw = try value(after: token)
                guard let colon = raw.firstIndex(of: ":") else { throw ParseError.missingValue(token) }
                let name = String(raw[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[name] = value
            case "-d", "--data", "--data-raw", "--data-binary", "--data-urlencode":
                body = try value(after: token)
            case "-u", "--user": basicAuth = try value(after: token)
            case "-G", "--get": forceGet = true
            case "-I", "--head": head = true
            case "--url": urlString = try value(after: token)
            case "--compressed", "-L", "--location", "-s", "--silent", "-S", "--show-error",
                 "-k", "--insecure", "-i", "--include", "-v", "--verbose":
                break
            default:
                if token.hasPrefix("-") {
                    throw ParseError.unsupportedOption(token)
                }
                if urlString == nil { urlString = token }
            }
            index += 1
        }

        guard let urlString else { throw ParseError.missingURL }
        guard let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw ParseError.invalidURL
        }
        if let basicAuth {
            headers["Authorization"] = "Basic \(Data(basicAuth.utf8).base64EncodedString())"
        }
        let finalMethod = method?.uppercased() ?? (head ? "HEAD" : (body == nil ? "GET" : "POST"))
        return ClientData.DraftRequest(
            name: url.path.isEmpty || url.path == "/" ? url.host ?? "New Request" : url.lastPathComponent,
            method: forceGet ? "GET" : finalMethod,
            url: urlString,
            headers: headers,
            body: body
        )
    }

    private static func tokenize(_ source: String) throws -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for character in source {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
            } else if let activeQuote = quote {
                if character == activeQuote { quote = nil } else { current.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        guard quote == nil, !escaped else { throw ParseError.invalidCommand }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
