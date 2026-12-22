import Foundation

/// Sends the one kind of request URLSession refuses: a GET with a body. On Apple
/// platforms URLSession fails it with `NSURLErrorDataLengthExceedsMaximum` (-1103),
/// whether the body is `httpBody` or a stream, although HTTP allows it and some APIs
/// (search endpoints, Elasticsearch) expect it. The system's `/usr/bin/curl` sends it.
///
/// Nothing sensitive goes on curl's command line, which any process can read: the
/// URL, headers and options go in a config file and the body in another, in a
/// folder only this user can read, deleted with the response files when the
/// request ends.
///
/// Unlike URLSession, curl ignores the system proxy settings.
enum CurlTransport {
    static let executable = URL(fileURLWithPath: "/usr/bin/curl")

    /// True for the requests URLSession can't send.
    static func isNeeded(for request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET").uppercased() == "GET" && !(request.httpBody?.isEmpty ?? true)
    }

    static func execute(_ request: URLRequest, verifiesCertificates: Bool = true,
                        jar: CookieJar? = nil) async -> ExecutionResult {
        let start = Date()
        let url = request.url?.absoluteString ?? ""
        func failure(_ message: String) -> ExecutionResult {
            ExecutionResult(statusCode: 0, headers: [], body: Data(),
                            duration: Date().timeIntervalSince(start), url: url, error: message)
        }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return failure("Sending a GET with a body needs /usr/bin/curl, which wasn't found.")
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("redline-curl-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return failure("Couldn't prepare the request: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: work) }
        let bodyFile = work.appendingPathComponent("body")
        let headersFile = work.appendingPathComponent("headers")
        let outputFile = work.appendingPathComponent("output")
        let configFile = work.appendingPathComponent("config")
        let config = Self.config(for: request, body: bodyFile, headers: headersFile, output: outputFile, verifiesCertificates: verifiesCertificates)
        guard fm.createFile(atPath: bodyFile.path, contents: request.httpBody ?? Data(),
                            attributes: [.posixPermissions: 0o600]),
              fm.createFile(atPath: configFile.path, contents: Data(config.utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            return failure("Couldn't prepare the request.")
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["--disable", "--config", configFile.path]
        let stdout = Pipe(), stderr = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        let exit: Int32
        do {
            exit = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                    process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                    do {
                        try process.run()
                    } catch {
                        process.terminationHandler = nil
                        continuation.resume(throwing: error)
                    }
                }
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
        } catch {
            return failure("Couldn't run curl: \(error.localizedDescription)")
        }
        if Task.isCancelled { return failure("Cancelled") }

        let written = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard exit == 0 else { return failure(Self.errorMessage(exit: exit, stderr: message)) }

        let headerText = (try? String(contentsOf: headersFile, encoding: .utf8))
            ?? String(decoding: (try? Data(contentsOf: headersFile)) ?? Data(), as: UTF8.self)
        let (cookies, finalURL) = Self.followed(headerText, from: request.url, jar: jar)
        var result = ExecutionResult(
            statusCode: Int(written.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0,
            headers: Self.lastHeaderBlock(headerText),
            body: (try? Data(contentsOf: outputFile)) ?? Data(),
            duration: Date().timeIntervalSince(start),
            url: finalURL ?? url,
            error: nil
        )
        result.cookies = cookies
        return result
    }

    // MARK: Pieces (internal for tests)

    /// curl's config for the request: one option per line, values quoted.
    static func config(for request: URLRequest, body: URL, headers: URL, output: URL,
                       verifiesCertificates: Bool = true) -> String {
        var lines = [
            "silent", "show-error", "location", "compressed",
            "url = \(quoted(request.url?.absoluteString ?? ""))",
            "request = \(quoted((request.httpMethod ?? "GET").uppercased()))",
            "data-binary = \(quoted("@" + body.path))",
            "dump-header = \(quoted(headers.path))",
            "output = \(quoted(output.path))",
            "write-out = \(quoted("%{http_code}"))",
            "max-time = \(Int(max(request.timeoutInterval, 1)))",
        ]
        if !verifiesCertificates { lines.append("insecure") }
        let fields = request.allHTTPHeaderFields ?? [:]
        for (name, value) in fields.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            lines.append("header = \(quoted("\(name): \(value)"))")
        }
        // curl adds its own Content-Type for data; without one declared, send none
        // rather than application/x-www-form-urlencoded.
        if !fields.keys.contains(where: { $0.lowercased() == "content-type" }) {
            lines.append("header = \(quoted("Content-Type:"))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A quoted config value: backslash, quote and control characters escaped.
    static func quoted(_ value: String) -> String {
        var out = "\""
        for ch in value {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    /// The final response's headers. Redirects and `100 Continue` each add a block
    /// to the dump; only the last one belongs to the response shown.
    static func lastHeaderBlock(_ dump: String) -> [(name: String, value: String)] {
        (headerBlocks(dump).last ?? []).sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Every response in the dump, in order.
    private static func headerBlocks(_ dump: String) -> [[(name: String, value: String)]] {
        dump.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("HTTP/") }
            .map { block in
                block.split(separator: "\n").dropFirst().compactMap { line in
                    guard let colon = line.firstIndex(of: ":") else { return nil }
                    let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    return name.isEmpty ? nil : (name: name, value: value)
                }
            }
    }

    /// Walks the responses from `url`, following each `Location`: stores the cookies
    /// each one set in `jar`, and returns them with the last URL.
    static func followed(_ dump: String, from url: URL?, jar: CookieJar?) -> ([ReceivedCookie], String?) {
        guard var current = url else { return ([], nil) }
        var received: [ReceivedCookie] = []
        let blocks = headerBlocks(dump)
        for (index, block) in blocks.enumerated() {
            for header in block where header.name.lowercased() == "set-cookie" {
                let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header.value], for: current)
                jar?.store(cookies, for: current)
                received += cookies.map(ReceivedCookie.init)
            }
            if index < blocks.count - 1,
               let location = block.first(where: { $0.name.lowercased() == "location" })?.value,
               let next = URL(string: location, relativeTo: current)?.absoluteURL {
                current = next
            }
        }
        return (received, current.absoluteString)
    }

    /// curl's error, without its `curl: (n)` prefix; common failures in plain words.
    static func errorMessage(exit: Int32, stderr: String) -> String {
        let detail = stderr
            .split(separator: "\n").last.map(String.init)?
            .replacingOccurrences(of: #"^curl: \(\d+\) "#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces) ?? ""
        let summary: String
        switch exit {
        case 6: summary = "Couldn't find the server"
        case 7: summary = "Couldn't connect to the server"
        case 28: summary = "The request timed out"
        case 35, 60: summary = "A secure connection couldn't be made"
        case 47: summary = "Too many redirects"
        default: summary = "The request failed"
        }
        return detail.isEmpty ? "\(summary) (curl error \(exit))" : "\(summary): \(detail)"
    }
}
