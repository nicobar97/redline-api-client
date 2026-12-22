import Foundation
import Testing
@testable import ContractKit

@Suite("Code snippets")
struct CodeSnippetTests {
    private let post = SnippetRequest(
        method: "post", url: "https://api.example.com/v1/pets?limit=5",
        headers: [.init(name: "Authorization", value: "Bearer abc"),
                  .init(name: "Content-Type", value: "application/json")],
        body: "{\"name\":\"Rex\",\"note\":\"it's \\\"good\\\"\"}")
    private let get = SnippetRequest(method: "GET", url: "https://api.example.com/v1/pets", headers: [], body: nil)

    @Test func curlMatchesTheExistingFormat() {
        #expect(CodeSnippetGenerator.generate(post, language: .curl) == """
        curl -X POST 'https://api.example.com/v1/pets?limit=5' \\
          -H 'Authorization: Bearer abc' \\
          -H 'Content-Type: application/json' \\
          --data-raw '{"name":"Rex","note":"it'\\''s \\"good\\""}'
        """)
        #expect(CodeSnippetGenerator.generate(get, language: .curl) == "curl -X GET 'https://api.example.com/v1/pets'")
    }

    @Test func httpie() {
        #expect(CodeSnippetGenerator.generate(get, language: .httpie) == "http \\\n  GET 'https://api.example.com/v1/pets'")
        let code = CodeSnippetGenerator.generate(post, language: .httpie)
        #expect(code.hasPrefix("http \\\n  --raw '{\"name\""))
        #expect(code.contains("'Content-Type:application/json'"))
    }

    @Test func httpMessage() {
        #expect(CodeSnippetGenerator.generate(post, language: .http) == """
        POST /v1/pets?limit=5 HTTP/1.1
        Host: api.example.com
        Authorization: Bearer abc
        Content-Type: application/json

        {"name":"Rex","note":"it's \\"good\\""}
        """)
        let port = SnippetRequest(method: "GET", url: "http://localhost:8080", headers: [], body: nil)
        #expect(CodeSnippetGenerator.generate(port, language: .http) == "GET / HTTP/1.1\nHost: localhost:8080")
    }

    @Test func javascript() {
        #expect(CodeSnippetGenerator.generate(post, language: .javascript) == """
        const response = await fetch("https://api.example.com/v1/pets?limit=5", {
          method: "POST",
          headers: {
            "Authorization": "Bearer abc",
            "Content-Type": "application/json",
          },
          body: "{\\"name\\":\\"Rex\\",\\"note\\":\\"it's \\\\\\"good\\\\\\"\\"}",
        });

        console.log(response.status);
        console.log(await response.text());
        """)
    }

    @Test func python() {
        let code = CodeSnippetGenerator.generate(post, language: .python)
        #expect(code.hasPrefix("import requests\n\nresponse = requests.request(\n    \"POST\",\n    \"https://api.example.com/v1/pets?limit=5\",\n    headers={\n"))
        #expect(code.contains("        \"Authorization\": \"Bearer abc\",\n"))
        #expect(code.contains("    data=\"{\\\"name\\\""))
        #expect(code.hasSuffix(")\n\nprint(response.status_code)\nprint(response.text)"))
        #expect(!CodeSnippetGenerator.generate(get, language: .python).contains("headers="))
    }

    @Test func swift() {
        let code = CodeSnippetGenerator.generate(post, language: .swift)
        #expect(code.contains("var request = URLRequest(url: URL(string: \"https://api.example.com/v1/pets?limit=5\")!)"))
        #expect(code.contains("request.httpMethod = \"POST\""))
        #expect(code.contains("request.setValue(\"Bearer abc\", forHTTPHeaderField: \"Authorization\")"))
        #expect(code.contains("request.httpBody = Data(\"{\\\"name\\\""))
        #expect(!CodeSnippetGenerator.generate(get, language: .swift).contains("httpBody"))
    }

    @Test func go() {
        let code = CodeSnippetGenerator.generate(post, language: .go)
        #expect(code.contains("\t\"strings\"\n)"))
        #expect(code.contains("\tbody := strings.NewReader(\"{\\\"name\\\""))
        #expect(code.contains("\treq, err := http.NewRequest(\"POST\", \"https://api.example.com/v1/pets?limit=5\", body)"))
        #expect(code.contains("\treq.Header.Set(\"Authorization\", \"Bearer abc\")\n"))
        #expect(code.contains("\treq.Header.Set(\"Content-Type\", \"application/json\")\n\n\tres, err"))
        let plain = CodeSnippetGenerator.generate(get, language: .go)
        #expect(plain.contains("http.NewRequest(\"GET\", \"https://api.example.com/v1/pets\", nil)"))
        #expect(!plain.contains("strings"))
        #expect(plain.contains("\t}\n\n\tres, err"))
    }

    @Test func stringLiteralsEscapeControlCharacters() {
        #expect(CodeSnippetGenerator.quoted("a\"b\\c\nd\te\u{1}") == "\"a\\\"b\\\\c\\nd\\te\\u0001\"")
        #expect(CodeSnippetGenerator.quoted("x\u{1}", style: .swift) == "\"x\\u{1}\"")
        #expect(CodeSnippetGenerator.quoted("é😀") == "\"é😀\"")
    }

    @Test func fromURLRequest() {
        var request = URLRequest(url: URL(string: "https://x.test/a")!)
        request.httpMethod = "put"
        request.setValue("b", forHTTPHeaderField: "Zed")
        request.setValue("a", forHTTPHeaderField: "accept")
        request.httpBody = Data("hi".utf8)
        let snippet = SnippetRequest(request)
        #expect(snippet.method == "PUT")
        #expect(snippet.headers.map(\.name) == ["Accept", "Zed"])  // URLRequest canonicalizes names
        #expect(snippet.body == "hi")
        #expect(SnippetRequest(method: "get", url: "u", headers: [], body: "").body == nil)
    }
}
