import SwiftUI
import ContractKit

/// Execution results — independent of the contract editor (brief §7).
/// The header is a functional glass bar; the body is content on the window background.
struct ResponseView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PreferenceKey.prettyResponses) private var pretty = true
    @State private var showHeaders = false
    @State private var rendered: RenderedResponse?

    var body: some View {
        let run = model.currentExecution
        VStack(alignment: .leading, spacing: 0) {
            header(run?.result)
            if let result = run?.result {
                if let error = result.error {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .padding(.horizontal, DS.gutter)
                        .padding(.top, DS.space2)
                }
                if showHeaders {
                    headerList(result)
                        .transition(.opacity)
                }
                ScrollView {
                    if let rendered, rendered.runId == run?.id {
                        Text(rendered.highlighted)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DS.gutter)
                            .transition(.opacity)
                    } else {
                        ProgressView().controlSize(.small).padding(DS.gutter)
                            .transition(.opacity)
                    }
                }
                // The body fades in when it has rendered, instead of popping.
                .motion(value: rendered?.runId)
            } else {
                ContentUnavailableView("Send a request to see the response",
                                       systemImage: "arrow.down.doc")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.background)
        // Parse, pretty-print and highlight once per (response, mode), off the main
        // thread. This used to run in `body`: JSON was parsed up to three times and
        // the whole body re-highlighted on every model change, i.e. every keystroke.
        .task(id: RenderKey(runId: run?.id, pretty: pretty)) {
            guard let run else { rendered = nil; return }
            let pretty = pretty
            let runId = run.id
            let result = run.result
            let output = await Task.detached(priority: .userInitiated) {
                RenderedResponse(runId: runId, result: result, pretty: pretty)
            }.value
            if !Task.isCancelled { rendered = output }
        }
    }

    private func header(_ result: ExecutionResult?) -> some View {
        HStack(spacing: DS.space3) {
            Text("Response").font(.headline)
            if let result {
                Badge(result.statusCode == 0 ? "ERROR" : "\(result.statusCode)",
                      DS.statusColor(result.statusCode), prominent: true)
                    .contentTransition(.numericText())
                    .motion(value: result.statusCode)
                Text("\((result.duration * 1000).formatted(.number.precision(.fractionLength(0)))) ms")
                    .font(.caption).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .motion(value: result.duration)
                Text(Int64(result.body.count), format: .byteCount(style: .file))
                    .font(.caption).foregroundStyle(.secondary)
                if let language = rendered?.language {
                    Text(language.rawValue)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, DS.space2).padding(.vertical, DS.space0)
                        .foregroundStyle(.secondary)
                        .glassPill(.gray, opacity: 0.18)
                }
                Spacer()
                Button {
                    pretty.toggle()
                } label: {
                    Image(systemName: pretty ? "curlybraces" : "text.alignleft")
                }
                .buttonStyle(.borderless)
                .help(pretty ? "Show raw body" : "Pretty-print JSON")
                .accessibilityLabel(pretty ? "Show raw body" : "Pretty-print JSON")
                Button {
                    Pasteboard.copy(result.bodyText)
                    model.statusMessage = "Response body copied"
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy body")
                .accessibilityLabel("Copy body")
                Button(showHeaders ? "Hide Headers" : "Headers") { withMotion { showHeaders.toggle() } }
                    .font(.caption)
                    .buttonStyle(.borderless)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, DS.space2)
        .glassPanel(cornerRadius: 0)
    }

    private func headerList(_ result: ExecutionResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.space1) {
                ForEach(Array(result.headers.enumerated()), id: \.offset) { _, header in
                    HStack(alignment: .top, spacing: DS.space2) {
                        MonoText(header.name, size: 10).fontWeight(.semibold)
                        MonoText(header.value, size: 10, secondary: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.gutter)
            .padding(.vertical, DS.space2)
        }
        .frame(maxHeight: 120)
    }

    private struct RenderKey: Equatable {
        let runId: UUID?
        let pretty: Bool
    }
}

/// A response body ready to display: decoded, optionally pretty-printed, and
/// syntax-highlighted. Pure value; built off the main thread.
struct RenderedResponse: Sendable {
    let runId: UUID
    let language: SyntaxLanguage
    let highlighted: AttributedString

    init(runId: UUID, result: ExecutionResult, pretty: Bool) {
        self.runId = runId
        let json = pretty ? try? JSONValue.parse(result.body) : nil
        let text = json?.serialized() ?? result.bodyText
        let contentType = result.headers.first { $0.name.lowercased() == "content-type" }?.value
        language = json != nil ? .json : SyntaxLanguage.detect(contentType: contentType, text: text)
        highlighted = SyntaxHighlighter.highlight(text, language: language)
    }
}
