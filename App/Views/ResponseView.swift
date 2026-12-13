import SwiftUI
import ContractKit

/// Execution results — independent of the contract editor (brief §7).
struct ResponseView: View {
    @EnvironmentObject var model: AppModel
    @State private var showHeaders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Text("Response").font(.headline)
                if let result = model.lastExecution {
                    statusBadge(result.statusCode)
                    Text(String(format: "%.0f ms", result.duration * 1000))
                        .font(.caption).foregroundStyle(.secondary)
                    Text("\(result.body.count) bytes").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(showHeaders ? "Hide Headers" : "Headers") { showHeaders.toggle() }
                        .font(.caption)
                } else {
                    Spacer()
                    Text("Send a request to see results here").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            if let result = model.lastExecution {
                if let error = result.error {
                    Text(error).foregroundStyle(.red).padding(.horizontal, 12)
                }
                if showHeaders {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(result.headers.enumerated()), id: \.offset) { _, header in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(header.name).font(.system(.caption, design: .monospaced).bold())
                                    Text(header.value).font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                    }
                    .frame(maxHeight: 120)
                }
                ScrollView {
                    Text(prettyBody(result))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            } else {
                Spacer()
            }
        }
        .background(.background)
    }

    private func statusBadge(_ code: Int) -> some View {
        let color: Color = (200..<300).contains(code) ? .green : (code == 0 ? .gray : .red)
        return Text(code == 0 ? "ERROR" : "\(code)")
            .font(.caption.bold())
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private func prettyBody(_ result: ExecutionResult) -> String {
        if let json = try? JSONValue.parse(result.body) {
            return json.serialized()
        }
        return result.bodyText
    }
}