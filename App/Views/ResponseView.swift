import SwiftUI
import ContractKit

/// Execution results — independent of the contract editor (brief §7).
/// The header is a functional glass bar; the body is content on the window background.
struct ResponseView: View {
    @EnvironmentObject var model: AppModel
    @State private var showHeaders = false
    @AppStorage("redline.prettyResponses") private var pretty = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let result = model.currentExecution {
                if let error = result.error {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(.horizontal, DS.gutter)
                        .padding(.top, DS.space2)
                }
                if showHeaders {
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
                ScrollView {
                    Text(SyntaxHighlighter.highlight(displayBody(result), language: displayLanguage(result)))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.gutter)
                }
            } else {
                Spacer()
                HStack {
                    Spacer()
                    VStack(spacing: DS.space2) {
                        Image(systemName: "arrow.down.doc")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("Send a request to see the response")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Spacer()
            }
        }
        .background(.background)
    }

    private var header: some View {
        HStack(spacing: DS.space3) {
            Text("Response").font(.headline)
            if let result = model.currentExecution {
                Badge(result.statusCode == 0 ? "ERROR" : "\(result.statusCode)",
                      DS.statusColor(result.statusCode), prominent: true)
                Text(String(format: "%.0f ms", result.duration * 1000))
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(result.body.count) bytes")
                    .font(.caption).foregroundStyle(.secondary)
                Text(displayLanguage(result).rawValue)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, DS.space2).padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    pretty.toggle()
                } label: {
                    Image(systemName: pretty ? "curlybraces" : "text.alignleft")
                }
                .buttonStyle(.borderless)
                .help(pretty ? "Show raw body" : "Pretty-print JSON")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result.bodyText, forType: .string)
                    model.statusMessage = "Response body copied"
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy body")
                Button(showHeaders ? "Hide Headers" : "Headers") { showHeaders.toggle() }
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

    private func prettyBody(_ result: ExecutionResult) -> String {
        if let json = try? JSONValue.parse(result.body) {
            return json.serialized()
        }
        return result.bodyText
    }

    private func displayBody(_ result: ExecutionResult) -> String {
        pretty ? prettyBody(result) : result.bodyText
    }

    private func displayLanguage(_ result: ExecutionResult) -> SyntaxLanguage {
        if pretty, (try? JSONValue.parse(result.body)) != nil { return .json }
        let contentType = result.headers.first(where: { $0.name.lowercased() == "content-type" })?.value
        return SyntaxLanguage.detect(contentType: contentType, text: displayBody(result))
    }
}