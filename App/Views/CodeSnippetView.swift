import SwiftUI
import ContractKit

/// The request editor's Code button (`</>`): opens the open request as code —
/// cURL, HTTPie, raw HTTP, JavaScript, Python, Swift or Go — as Send would
/// issue it now. The conversion is `CodeSnippetGenerator` (ContractKit).
struct CodeSnippetButton: View {
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label("Code", systemImage: "chevron.left.forwardslash.chevron.right")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help("Show this request as code: cURL, HTTPie, JavaScript, Python, Swift, Go…")
        .accessibilityLabel("Code")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            CodeSnippetPanel()
        }
    }
}

private struct CodeSnippetPanel: View {
    @Environment(AppModel.self) private var model
    @Preference(PreferenceKey.codeLanguage) private var languageId = CodeSnippetGenerator.Language.curl.rawValue
    @State private var includeAuth = true
    @State private var code: Result<String, Error>?
    @State private var lineCount = 1

    private var language: CodeSnippetGenerator.Language {
        CodeSnippetGenerator.Language(rawValue: languageId) ?? .curl
    }

    var body: some View {
        let auth = model.currentAuth
        let hasAuth = if case .none = auth { model.currentHasCookies } else { true }
        let isAWS = if case .awsSignature = auth { true } else { false }
        VStack(alignment: .leading, spacing: DS.space3) {
            HStack(spacing: DS.space3) {
                Text("Code").font(.headline)
                Spacer()
                Picker("Language", selection: $languageId) {
                    ForEach(CodeSnippetGenerator.Language.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }

            Group {
                switch code {
                case .success(let text):
                    ScrollView([.vertical, .horizontal]) {
                        HStack(alignment: .top, spacing: 0) {
                            Text((1...lineCount).map(String.init).joined(separator: "\n"))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.space2)
                                .accessibilityHidden(true)
                            Text(text)
                                .textSelection(.enabled)
                                .fixedSize()
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .padding(DS.space3)
                    }
                case .failure(let error):
                    Label((error as? LocalizedError)?.errorDescription ?? String(describing: error),
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(DS.space3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                case nil:
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 560, height: 300)
            .groupedBox()

            HStack(alignment: .firstTextBaseline, spacing: DS.space3) {
                VStack(alignment: .leading, spacing: DS.space1) {
                    if hasAuth {
                        Toggle("Include authorization and cookies", isOn: $includeAuth)
                            .toggleStyle(.checkbox)
                    }
                    Text(footnote(hasAuth: hasAuth, isAWS: isAWS))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.space3)
                Button {
                    if case .success(let text) = code {
                        Pasteboard.copy(text)
                        model.statusMessage = "\(language.title) code copied"
                    }
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .glassButton(prominent: true)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled({ if case .success = code { return false } else { return true } }())
            }
        }
        .padding(DS.space4)
        .frame(width: 592)
        // Built once per choice from the request as it is now, never in `body`.
        .task(id: CodeKey(language: languageId, includeAuth: includeAuth)) { generate() }
    }

    private func generate() {
        do {
            guard let request = try model.currentSnippetRequest(includeAuth: includeAuth) else {
                code = .failure(CodeError.nothingOpen)
                return
            }
            let text = CodeSnippetGenerator.generate(request, language: language)
            lineCount = LineNumbers.count(text)
            code = .success(text)
        } catch {
            code = .failure(error)
        }
    }

    private func footnote(hasAuth: Bool, isAWS: Bool) -> String {
        var text = "As Send would issue it now: variables filled in"
        if hasAuth {
            text += includeAuth ? ", with your credentials. Share it with care." : ", without authorization or cookies."
        } else {
            text += "."
        }
        if isAWS && includeAuth { text += " The AWS signature expires after about 15 minutes." }
        return text
    }

    private struct CodeKey: Equatable {
        let language: String
        let includeAuth: Bool
    }

    private enum CodeError: LocalizedError {
        case nothingOpen
        var errorDescription: String? { "Open a request to see it as code." }
    }
}
