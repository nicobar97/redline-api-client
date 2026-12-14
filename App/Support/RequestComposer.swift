import Foundation
import ContractKit

/// Builds `URLRequest`s for the two request shapes that bypass the contract
/// builder: a contract request whose URL was edited by hand, and a free-form
/// workspace draft. Auth always goes through `RequestBuilder.applyAuth`, so all
/// three send paths (contract, edited URL, draft) agree on credentials.
enum RequestComposer {
    enum ComposeError: LocalizedError {
        case invalidURL(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL(let url): return "Invalid URL: \(url)"
            }
        }
    }

    static let timeout: TimeInterval = 60

    /// Contract request with a hand-edited URL: the URL wins, everything else
    /// (headers, body, content type, auth) comes from the effective inputs.
    static func editedURLRequest(url editedURL: String, method: String, inputs: RuntimeInputs,
                                 auth: AuthProfile) throws -> URLRequest {
        let substituted = RequestBuilder.substitute(editedURL, variables: inputs.variables)
        guard let url = URL(string: substituted), url.scheme != nil else {
            throw ComposeError.invalidURL(substituted)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method.uppercased()
        if let contentType = inputs.contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in inputs.headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(RequestBuilder.substitute(value, variables: inputs.variables), forHTTPHeaderField: name)
        }
        if let body = inputs.body, !body.isEmpty {
            request.httpBody = Data(RequestBuilder.substitute(body, variables: inputs.variables).utf8)
        }
        try RequestBuilder.applyAuth(auth, to: &request, variables: inputs.variables)
        return request
    }

    /// Workspace draft: method, URL, headers and body are all client data.
    static func draftRequest(_ draft: ClientData.DraftRequest, variables: [String: String],
                             auth: AuthProfile) throws -> URLRequest {
        let urlString = RequestBuilder.substitute(draft.url, variables: variables)
        guard let url = URL(string: urlString), url.scheme != nil, url.host != nil else {
            throw ComposeError.invalidURL(urlString)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = draft.method.uppercased()
        for (name, value) in draft.headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(RequestBuilder.substitute(value, variables: variables), forHTTPHeaderField: name)
        }
        if let body = draft.body, !body.isEmpty {
            request.httpBody = Data(RequestBuilder.substitute(body, variables: variables).utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        try RequestBuilder.applyAuth(auth, to: &request, variables: variables)
        return request
    }
}

/// Renders a request as a copy-pasteable POSIX-shell `curl` command.
enum CurlFormatter {
    static func command(method: String, url: String, headers: [String: String], body: String?) -> String {
        var parts = ["curl -X \(method.uppercased()) \(quoted(url))"]
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            parts.append("-H \(quoted("\(name): \(value)"))")
        }
        if let body, !body.isEmpty {
            parts.append("--data \(quoted(body))")
        }
        return parts.joined(separator: " \\\n  ")
    }

    /// Single-quotes a shell word; embedded single quotes become `'\''`.
    /// (Previously only the body was escaped, so a `'` in a URL or header broke the command.)
    static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
