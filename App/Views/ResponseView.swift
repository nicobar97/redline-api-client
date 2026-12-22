import SwiftUI
import ContractKit

/// Execution results — independent of the contract editor (brief §7).
///
/// A glass bar in two rows. The first switches between the Response (the
/// default, and where every new send lands) and the Request as it was sent,
/// with the exchange's status, time and size on the right. The second belongs
/// to that side: the response's Body | Headers tabs, or when the request was
/// sent, each with its actions. The content sits on the window background.
struct ResponseView: View {
    @Environment(AppModel.self) private var model
    @Preference(PreferenceKey.prettyResponses) private var pretty = true
    @Preference(PreferenceKey.responseWrap) private var wrap = false
    @State private var side = Side.response
    @State private var tab = ResponseTab.body
    @State private var revealSecrets = false
    @State private var rendered: RenderedResponse?
    @State private var renderedRequest: RenderedResponse?

    enum Side: String, CaseIterable, Identifiable {
        case response = "Response"
        case request = "Request"
        var id: String { rawValue }
    }

    enum ResponseTab: String, CaseIterable, Identifiable {
        case body = "Body"
        case headers = "Headers"
        case cookies = "Cookies"
        var id: String { rawValue }
    }

    var body: some View {
        let run = model.currentExecution
        let sending = model.isExecutingCurrent
        VStack(alignment: .leading, spacing: 0) {
            header(run)
            Group {
                if let run {
                    switch (side, tab) {
                    case (.request, _): requestTab(run)
                    case (.response, .body): bodyTab(run)
                    case (.response, .headers): headersTab(run.result)
                    case (.response, .cookies): cookiesTab(run.result)
                    }
                } else if sending {
                    SendingView { cancel() }
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // A new send over an old response: keep it visible, dimmed, until the
            // new one arrives.
            .opacity(sending && run != nil ? 0.45 : 1)
            .overlay(alignment: .top) {
                if sending, run != nil {
                    SendingView(compact: true) { cancel() }
                        .padding(.top, DS.space3)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .motion(value: sending)
        }
        .background(.background)
        // Secret values show for one response at a time, never carried to the next,
        // and a new response always opens on the Response side.
        .onChange(of: run?.id) { _, _ in
            revealSecrets = false
            side = .response
        }
        // Parse, pretty-print and highlight once per (response, mode), off the main
        // thread. This used to run in `body`: JSON was parsed up to three times and
        // the whole body re-highlighted on every model change, i.e. every keystroke.
        .task(id: RenderKey(runId: run?.id, pretty: pretty)) {
            guard let run else { rendered = nil; renderedRequest = nil; return }
            let pretty = pretty
            let runId = run.id
            let result = run.result
            let sent = run.request
            let (response, request) = await Task.detached(priority: .userInitiated) {
                let response = RenderedResponse(runId: runId, data: result.body,
                                                contentType: result.header("content-type"), pretty: pretty)
                var request: RenderedResponse?
                if let sent, case .text(let text) = sent.body {
                    request = RenderedResponse(runId: runId, data: Data(text.utf8),
                                               contentType: sent.header("content-type"), pretty: pretty)
                }
                return (response, request)
            }.value
            if !Task.isCancelled {
                rendered = response
                renderedRequest = request
            }
        }
    }

    private func cancel() {
        if let key = model.currentRequestKey { model.cancelExecution(for: key) }
    }

    // MARK: Bar

    private func header(_ run: AppModel.RequestRun?) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            // The same two rows before the first send, so the panel doesn't change
            // shape when a response arrives.
            HStack(spacing: DS.space3) {
                GlassTabBar(selection: $side, tabs: Side.allCases) { $0.rawValue }
                    .controlSize(.small)
                Spacer(minLength: DS.space2)
                if let run {
                    summary(run)
                } else if model.isExecutingCurrent {
                    Text("Sending…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Not sent yet").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: DS.space3) {
                switch side {
                case .response:
                    SubTabBar(selection: $tab, tabs: ResponseTab.allCases) { tab in
                        if let run, tab == .headers, !run.result.headers.isEmpty {
                            return "Headers \(run.result.headers.count)"
                        }
                        if let run, tab == .cookies, !run.result.cookies.isEmpty {
                            return "Cookies \(run.result.cookies.count)"
                        }
                        return tab.rawValue
                    }
                case .request:
                    // Before any send, row 1 already says "Not sent yet".
                    if let run {
                        Text(run.request.map { "Sent \($0.sentAt.formatted(date: .omitted, time: .standard))" }
                             ?? "Not sent")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: DS.space2)
                if let run { actions(run) }
            }
            .frame(minHeight: 22)
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, DS.space2)
        .glassPanel(cornerRadius: 0)
    }

    /// Status pill ("200 OK"), time and size, as API clients show them.
    private func summary(_ run: AppModel.RequestRun) -> some View {
        let result = run.result
        return HStack(spacing: DS.space2) {
            Badge(statusText(result), DS.statusColor(result.statusCode), prominent: true)
                .contentTransition(.numericText())
                .motion(value: result.statusCode)
                .help(result.statusCode == 0 ? "No response: see the error" : "HTTP status")
            Text(HTTPStatus.duration(result.duration))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .motion(value: result.duration)
                .help(run.request.map { "Sent at \($0.sentAt.formatted(date: .omitted, time: .standard))" } ?? "Time")
            Text(Int64(result.body.count), format: .byteCount(style: .file))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .help("Body size")
        }
        .fixedSize()
    }

    private func statusText(_ result: ExecutionResult) -> String {
        guard result.statusCode != 0 else { return "ERROR" }
        return HTTPStatus.phrase(result.statusCode).map { "\(result.statusCode) \($0)" } ?? "\(result.statusCode)"
    }

    /// The current tab's actions.
    @ViewBuilder private func actions(_ run: AppModel.RequestRun) -> some View {
        HStack(spacing: DS.space2) {
            switch (side, tab) {
            case (.response, .body):
                if let language = rendered?.language, !run.result.body.isEmpty {
                    LanguagePill(language: language)
                }
                iconButton(pretty ? "curlybraces" : "text.alignleft",
                           pretty ? "Show raw body" : "Pretty-print JSON") { pretty.toggle() }
                iconButton(wrap ? "arrow.left.and.right.text.vertical" : "text.justify.left",
                           wrap ? "Don't wrap lines (shows line numbers)" : "Wrap long lines (hides line numbers)") {
                    wrap.toggle()
                }
                iconButton("doc.on.doc", "Copy body") {
                    Pasteboard.copy(run.result.bodyText)
                    model.statusMessage = "Response body copied"
                }
                .disabled(run.result.body.isEmpty)
                iconButton("square.and.arrow.down", "Save body to a file…") { saveBody(run.result) }
                    .disabled(run.result.body.isEmpty)
            case (.response, .headers):
                iconButton("doc.on.doc", "Copy all headers") {
                    Pasteboard.copy(run.result.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n"))
                    model.statusMessage = "Response headers copied"
                }
                .disabled(run.result.headers.isEmpty)
            case (.response, .cookies):
                iconButton("doc.on.doc", "Copy as a Cookie header value") {
                    Pasteboard.copy(CookiePair.header(run.result.cookies.map { CookiePair(name: $0.name, value: $0.value) }))
                    model.statusMessage = "Cookies copied"
                }
                .disabled(run.result.cookies.isEmpty)
            case (.request, _):
                if let sent = run.request {
                    iconButton(revealSecrets ? "eye.slash" : "eye",
                               revealSecrets ? "Hide secret values" : "Show secret values") {
                        revealSecrets.toggle()
                    }
                    iconButton("terminal", "Copy as cURL (with the real values)") {
                        Pasteboard.copy(sent.curl)
                        model.statusMessage = "cURL copied"
                    }
                    iconButton("link", "Copy URL") {
                        Pasteboard.copy(sent.url)
                        model.statusMessage = "URL copied"
                    }
                }
            }
        }
        .fixedSize()
    }

    private func iconButton(_ systemImage: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: systemImage) }
            .buttonStyle(.borderless)
            .help(help)
            .accessibilityLabel(help)
    }

    private func saveBody(_ result: ExecutionResult) {
        let ext = switch rendered?.language {
        case .json: "json"
        case .yaml: "yaml"
        case .xml: "xml"
        default: "txt"
        }
        guard let url = model.saveLocationPicker.chooseDestination(suggestedName: "response.\(ext)") else { return }
        do {
            try result.body.write(to: url)
            model.statusMessage = "Saved \(url.lastPathComponent)"
        } catch {
            model.errorMessage = "Couldn't save the body: \(error.localizedDescription)"
        }
    }

    // MARK: Empty

    /// Before the first send: what each tab will show, and a way to send.
    @ViewBuilder private var emptyState: some View {
        let (title, image, text) = switch (side, tab) {
        case (.response, .body):
            ("No Response Yet", "paperplane",
             "Send the request (⌘↩) to see the response body here.")
        case (.response, .headers):
            ("No Headers Yet", "list.bullet.rectangle",
             "The response's headers show here once you send the request.")
        case (.response, .cookies):
            ("No Cookies Yet", "list.bullet.rectangle",
             "Cookies the response sets show here once you send the request.")
        case (.request, _):
            ("Not Sent Yet", "arrow.up.forward.square",
             "Once you send, this shows exactly what went out: method, URL, query, headers and body, after variables and auth.")
        }
        ContentUnavailableView {
            Label(title, systemImage: image)
        } description: {
            Text(text)
        } actions: {
            Button("Send") { model.sendCurrent() }
                .glassButton(prominent: true)
                .disabled(!model.canSendCurrent)
        }
        // The content area aligns top-leading (for code); the empty state centers.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .motion(value: side)
        .motion(value: tab)
    }

    // MARK: Body

    @ViewBuilder private func bodyTab(_ run: AppModel.RequestRun) -> some View {
        let result = run.result
        VStack(alignment: .leading, spacing: 0) {
            if let error = result.error {
                ErrorBanner(message: error, sent: run.request != nil)
            }
            if result.body.isEmpty {
                if result.error == nil {
                    Text("The response has no body.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(DS.gutter)
                }
            } else if let rendered, rendered.runId == run.id {
                if rendered.breaksLongLines {
                    Text("Very long lines are broken to show them. Copy Body and Save keep the original.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, DS.gutter).padding(.vertical, DS.space1)
                }
                CodeView(rendered: rendered, wrap: wrap)
                    .transition(.opacity)
            } else {
                ProgressView().controlSize(.small).padding(DS.gutter)
                    .transition(.opacity)
            }
        }
        // The body fades in when it has rendered, instead of popping.
        .motion(value: rendered?.runId)
    }

    // MARK: Headers

    @ViewBuilder private func headersTab(_ result: ExecutionResult) -> some View {
        if result.headers.isEmpty {
            Text(result.statusCode == 0 ? "No response, so no headers." : "The response has no headers.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(DS.gutter)
        } else {
            ScrollView {
                HeaderTable(headers: result.headers, masked: false)
                    .padding(.horizontal, DS.gutter)
                    .padding(.vertical, DS.space3)
            }
        }
    }

    // MARK: Cookies

    @ViewBuilder private func cookiesTab(_ result: ExecutionResult) -> some View {
        if result.cookies.isEmpty {
            Text(result.statusCode == 0 ? "No response, so no cookies." : "The response sets no cookies.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(DS.gutter)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.space2) {
                    HeaderTable(headers: result.cookies.map { ($0.name, Self.describe($0)) }, masked: false)
                    Text("Including any set by a redirect on the way. Stored ones are listed in the request's Headers tab.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, DS.gutter)
                .padding(.vertical, DS.space3)
            }
        }
    }

    private static func describe(_ cookie: ReceivedCookie) -> String {
        var parts = [cookie.value, "\(cookie.domain)\(cookie.path)",
                     cookie.expires.map { "expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "session"]
        if cookie.isSecure { parts.append("Secure") }
        if cookie.isHTTPOnly { parts.append("HttpOnly") }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Request

    @ViewBuilder private func requestTab(_ run: AppModel.RequestRun) -> some View {
        if let sent = run.request {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.space4) {
                    SentRequestLine(sent: sent, finalURL: run.result.url, duration: run.result.duration,
                                    masked: !revealSecrets)
                    let query = sent.queryItems
                    if !query.isEmpty {
                        section("Query Parameters") {
                            HeaderTable(headers: query.map { (name: $0.name, value: $0.value ?? "") },
                                        masked: !revealSecrets)
                        }
                    }
                    section("Headers",
                            footer: "As Redline built them. The system adds Host and Content-Length, and User-Agent and Accept-Encoding when they aren't set.") {
                        if sent.headers.isEmpty {
                            Text("No headers.").font(.callout).foregroundStyle(.secondary)
                        } else {
                            HeaderTable(headers: sent.headers, masked: !revealSecrets)
                        }
                    }
                    section("Body") {
                        switch sent.body {
                        case .none:
                            Text("No body.").font(.callout).foregroundStyle(.secondary)
                        case .binary(let size):
                            Text("Binary body, \(Int64(size).formatted(.byteCount(style: .file))).")
                                .font(.callout).foregroundStyle(.secondary)
                        case .text:
                            if let renderedRequest, renderedRequest.runId == run.id {
                                CodeView(rendered: renderedRequest, wrap: wrap)
                                    .frame(height: min(420, CGFloat(renderedRequest.lineCount) * CodeTextView.lineHeight + 2 * DS.gutter + 16))
                                    .groupedBox()
                            } else {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                }
                .padding(.horizontal, DS.gutter)
                .padding(.vertical, DS.space3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView {
                Label("Not Sent", systemImage: "exclamationmark.triangle")
            } description: {
                Text(run.result.error ?? "The request couldn't be built.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func section<Content: View>(_ title: String, footer: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            Text(title).sectionHeader()
            content()
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private struct RenderKey: Equatable {
        let runId: UUID?
        let pretty: Bool
    }
}

// MARK: - Parts

/// The sending state: alone when there's no earlier response, or as a small
/// card over the previous one. Cancel stops the send.
private struct SendingView: View {
    var compact = false
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: DS.space3) {
            ProgressView().controlSize(.small)
            Text("Sending…").font(.callout)
            Button("Cancel", action: cancel)
                .controlSize(.small)
        }
        .padding(.horizontal, DS.space4)
        .padding(.vertical, DS.space2)
        .modifier(SendingBackground(compact: compact))
    }
}

private struct SendingBackground: ViewModifier {
    let compact: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if compact {
            content.glassPanel()
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// No response: the error, readable and selectable.
private struct ErrorBanner: View {
    let message: String
    /// Whether the request was built and sent (else it failed before sending).
    let sent: Bool

    var body: some View {
        HStack(alignment: .top, spacing: DS.space3) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: DS.space1) {
                Text(sent ? "No response" : "The request couldn't be sent")
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if sent {
                    Text("The Request tab shows what was sent.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(DS.space3)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.cornerMedium))
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.space3)
    }
}

private struct LanguagePill: View {
    let language: SyntaxLanguage

    var body: some View {
        Text(language.rawValue)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, DS.space2).padding(.vertical, DS.space0)
            .foregroundStyle(.secondary)
            .glassPill(.gray, opacity: 0.18)
    }
}

/// Method and URL as sent, with the final URL when a redirect changed it.
private struct SentRequestLine: View {
    let sent: SentRequest
    let finalURL: String
    let duration: TimeInterval
    let masked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                Text(sent.method)
                    .font(.system(.callout, design: .monospaced).weight(.bold))
                    .foregroundStyle(DS.methodColor(sent.method))
                Text(masked ? SensitiveValue.maskingQuery(of: sent.url) : sent.url)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !finalURL.isEmpty, finalURL != sent.url {
                HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                    Label("Redirected to", systemImage: "arrow.turn.down.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(masked ? SensitiveValue.maskingQuery(of: finalURL) : finalURL)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            Text("Sent \(sent.sentAt.formatted(date: .abbreviated, time: .standard)) · \(HTTPStatus.duration(duration))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Name/value rows (headers, query parameters): aligned, selectable, with a
/// copy menu; credential values masked when asked.
private struct HeaderTable: View {
    let headers: [(name: String, value: String)]
    let masked: Bool

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: DS.space4, verticalSpacing: 0) {
            ForEach(Array(headers.enumerated()), id: \.offset) { index, header in
                let hidden = masked && SensitiveValue.isSensitive(header.name)
                GridRow(alignment: .firstTextBaseline) {
                    Text(header.name)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .gridColumnAlignment(.leading)
                    Text(hidden ? SensitiveValue.mask : header.value)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(hidden ? "Hidden: use the eye button to show it" : "")
                }
                .padding(.vertical, 5)
                .padding(.horizontal, DS.space2)
                .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.035) : .clear)
                .contextMenu {
                    Button("Copy Value") { Pasteboard.copy(header.value) }
                    Button("Copy Name") { Pasteboard.copy(header.name) }
                    Button("Copy “Name: Value”") { Pasteboard.copy("\(header.name): \(header.value)") }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.cornerSmall))
    }
}

/// A highlighted body with line numbers, as code editors show it. Line numbers
/// need unwrapped lines to stay aligned, so with Wrap on they hide and the text wraps.
private struct CodeView: View {
    let rendered: RenderedResponse
    let wrap: Bool

    var body: some View {
        CodeTextView(rendered: rendered, wrap: wrap)
    }
}

/// A body ready to display: decoded, optionally pretty-printed, syntax-
/// highlighted, with its line-number gutter. Pure value; built off the main thread.
struct RenderedResponse: Sendable {
    let runId: UUID
    let language: SyntaxLanguage
    let text: String
    let tokens: [SyntaxHighlighter.Token]
    let lineCount: Int
    /// Whether very long lines were broken to show them (`Copy body` and Save aren't).
    let breaksLongLines: Bool

    init(runId: UUID, data: Data, contentType: String?, pretty: Bool) {
        self.runId = runId
        let json = pretty ? try? JSONValue.parse(data) : nil
        let full = json?.serialized() ?? (String(data: data, encoding: .utf8) ?? "<\(data.count) bytes of binary data>")
        language = json != nil ? .json : SyntaxLanguage.detect(contentType: contentType, text: full)
        let text = Self.breakingLongLines(full)
        self.text = text
        breaksLongLines = text.utf16.count != full.utf16.count
        tokens = SyntaxHighlighter.tokens(text, language: language)
        lineCount = LineNumbers.count(text)
    }
}

extension RenderedResponse {
    /// AppKit lays a line out as a whole: a minified body of a few megabytes, one line,
    /// hung the window. Lines over 20,000 characters are shown in pieces of 1,000.
    static func breakingLongLines(_ text: String, over limit: Int = 20_000, every length: Int = 1_000) -> String {
        var run = 0, longest = 0
        for byte in text.utf8 { if byte == 0x0A { run = 0 } else { run += 1; longest = max(longest, run) } }
        guard longest > limit else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard line.utf8.count > limit else { return String(line) }
            var pieces: [Substring] = [], rest = line
            while !rest.isEmpty {
                let piece = rest.prefix(length)
                pieces.append(piece)
                rest = rest[piece.endIndex...]
            }
            return pieces.joined(separator: "\n")
        }.joined(separator: "\n")
    }
}

extension ExecutionResult {
    /// A response header's value, by case-insensitive name.
    func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name }?.value
    }
}

extension SentRequest {
    /// A request header's value, by case-insensitive name.
    func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name }?.value
    }
}
