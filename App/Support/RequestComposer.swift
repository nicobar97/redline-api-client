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
    /// (the contract's saved headers and cookies, body, content type, auth) is the same
    /// as for an unedited one.
    static func editedURLRequest(url editedURL: String, method: String, operation: ApiOperation, inputs: RuntimeInputs,
                                 auth: AuthProfile) throws -> URLRequest {
        let substituted = RequestBuilder.substitute(editedURL, variables: inputs.variables)
        guard let url = URL(string: substituted), url.scheme != nil else {
            throw ComposeError.invalidURL(substituted)
        }
        return try RequestBuilder.complete(url: url, method: method, operation: operation, inputs: inputs, auth: auth)
    }

    /// Workspace draft: method, URL, headers and body are all client data.
    static func draftRequest(_ draft: ClientData.DraftRequest, variables: [String: String],
                             auth: AuthProfile, cookies: RequestCookies = RequestCookies()) throws -> URLRequest {
        let urlString = RequestBuilder.substitute(draft.url, variables: variables)
        guard let url = URL(string: urlString), url.scheme != nil, url.host != nil else {
            throw ComposeError.invalidURL(urlString)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = OperationLocation.wireMethod(draft.method)
        for (name, value) in draft.headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(RequestBuilder.substitute(value, variables: variables), forHTTPHeaderField: name)
        }
        if draft.body?.isEmpty == false, request.value(forHTTPHeaderField: "Content-Type") == nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        cookies.apply(to: &request, variables: variables)
        RequestBuilder.setBody(draft.body, on: &request, variables: variables)
        try RequestBuilder.applyAuth(auth, to: &request, variables: variables)
        return request
    }
}

/// Renders a request as a copy-pasteable POSIX-shell `curl` command. The
/// conversion itself is `CodeSnippetGenerator` (ContractKit), which the Code
/// panel uses for every language; this keeps the dictionary-based call sites.
enum CurlFormatter {
    static func command(method: String, url: String, headers: [String: String], body: String?) -> String {
        let request = SnippetRequest(
            method: method, url: url,
            headers: headers.sorted(by: { $0.key < $1.key }).map { SnippetRequest.Header(name: $0.key, value: $0.value) },
            body: body)
        return CodeSnippetGenerator.generate(request, language: .curl)
    }

    /// Single-quotes a shell word; embedded single quotes become `'\''`.
    static func quoted(_ word: String) -> String {
        CodeSnippetGenerator.shellQuoted(word)
    }
}
