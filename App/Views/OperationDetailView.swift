import SwiftUI
import ContractKit

struct OperationDetailView: View {
    @EnvironmentObject var model: AppModel
    let operation: ApiOperation
    @State private var tab = EditorTab.documentation
    @State private var descriptionDraft = ""
    @State private var summaryDraft = ""

    enum EditorTab: String, CaseIterable, Identifiable {
        case documentation = "Docs"
        case parameters = "Params"
        case body = "Body"
        case headers = "Headers"
        case auth = "Auth"
        case responses = "Responses"
        var id: String { rawValue }
    }

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 0) {
                header
                serverRow
                Divider()
                Picker("", selection: $tab) {
                    ForEach(EditorTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)

                ScrollView {
                    Group {
                        switch tab {
                        case .documentation: documentationTab
                        case .parameters: parametersTab
                        case .body: bodyTab
                        case .headers: headersTab
                        case .auth: authTab
                        case .responses: responsesTab
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minHeight: 320)

            ResponseView()
                .frame(minHeight: 160)
        }
        .onAppear { syncDrafts() }
        .onChange(of: operation.id) { _, _ in syncDrafts() }
        .onChange(of: operation.description) { _, _ in syncDrafts() }
        .onChange(of: operation.summary) { _, _ in syncDrafts() }
    }

    private func syncDrafts() {
        descriptionDraft = operation.description ?? ""
        summaryDraft = operation.summary ?? ""
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(operation.method)
                .font(.system(.headline, design: .monospaced).weight(.bold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(methodColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(methodColor)
            Text(operation.path)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
            if operation.deprecated {
                Text("DEPRECATED").font(.caption2.bold()).foregroundStyle(.orange)
            }
            Spacer()
            if model.isExecuting {
                ProgressView().controlSize(.small)
            }
            Button {
                model.send(operation)
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
    }

    /// Per-request runtime server override (client state — never the contract).
    /// Empty = use the effective contract server shown as the placeholder.
    private var serverRow: some View {
        HStack(spacing: 8) {
            Text("Server")
                .font(.caption).foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            TextField(model.effectiveServerURL ?? "https://api.example.com", text: serverBinding)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
            Menu {
                ForEach(Array(operation.servers.enumerated()), id: \.offset) { _, server in
                    if let url = server["url"]?.stringValue {
                        Button(url) {
                            model.updateRuntime(for: operation) { $0.serverURL = url }
                        }
                    }
                }
                Divider()
                Button("Use Contract Default") {
                    model.updateRuntime(for: operation) { $0.serverURL = nil }
                }
            } label: {
                Image(systemName: "chevron.down.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose a declared server or clear the override")
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var serverBinding: Binding<String> {
        Binding {
            model.runtime(for: operation).serverURL ?? ""
        } set: { newValue in
            model.updateRuntime(for: operation) {
                $0.serverURL = newValue.trimmingCharacters(in: .whitespaces).isEmpty ? nil : newValue
            }
        }
    }

    var methodColor: Color {
        switch operation.method {
        case "GET": return .blue
        case "POST": return .green
        case "PUT", "PATCH": return .orange
        case "DELETE": return .red
        default: return .secondary
        }
    }

    // MARK: Docs — edits here write Overlay actions (contract customizations)

    private var documentationTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            customizationBanner
            GroupBox("Summary") {
                TextField("Operation summary", text: $summaryDraft)
                    .textFieldStyle(.plain)
                    .onSubmit { model.setOperationSummary(operation, summaryDraft) }
                Text("Enter saves an Overlay update. The source snapshot is never modified.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            GroupBox("Description") {
                TextEditor(text: $descriptionDraft)
                    .font(.body)
                    .frame(minHeight: 100)
                HStack {
                    Text("Markdown supported by the provider's contract.")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save to Overlay") { model.setOperationDescription(operation, descriptionDraft) }
                        .disabled(descriptionDraft == (operation.description ?? ""))
                }
            }
            if let opId = operation.operationId {
                LabeledContent("operationId", value: opId).font(.system(.caption, design: .monospaced))
            }
            if !operation.tags.isEmpty {
                LabeledContent("Tags", value: operation.tags.joined(separator: ", "))
            }
            GroupBox("Effective operation (derived, read-only)") {
                ScrollView {
                    Text(operation.raw.serialized())
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
    }

    private var customizationBanner: some View {
        let target = OverlayAuthor.operationTarget(method: operation.method, path: operation.path)
        let customized = model.overlay.actions.contains { $0.target.hasPrefix(target) }
        return HStack(spacing: 6) {
            Image(systemName: customized ? "pencil.circle.fill" : "doc.circle")
            Text(customized ? "This operation has workspace customizations (Overlay)."
                          : "Showing the provider's original contract.")
            Spacer()
            if customized {
                Button("Reset") { model.resetCustomization(target: target) }
                    .font(.caption)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Params — runtime values vs contract examples, kept distinct

    /// Path variables present in the path ({name} or :name) but not declared in the
    /// spec's parameters list — still editable at runtime.
    private var undeclaredPathNames: [String] {
        let declared = Set(operation.parameters.filter { $0.location == "path" }.map(\.name))
        return PathSyntax.parameterNames(in: operation.path).filter { !declared.contains($0) }
    }

    private var parametersTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Runtime values accept {{variable}} from the collection and environment. Path parameters work as {name} (OpenAPI) or :name (Postman style).")
                .font(.caption).foregroundStyle(.secondary)
            if operation.parameters.isEmpty && undeclaredPathNames.isEmpty {
                Text("No parameters defined.").foregroundStyle(.secondary)
            }
            ForEach(undeclaredPathNames, id: \.self) { name in
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(name).font(.system(.body, design: .monospaced).bold())
                            Text("path").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                            Text("not declared in spec").font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                        }
                        HStack {
                            Text("Runtime value:").font(.caption).frame(width: 96, alignment: .leading)
                            TextField("value or {{variable}}", text: Binding {
                                model.runtime(for: operation).pathParameters[name] ?? ""
                            } set: { newValue in
                                model.updateRuntime(for: operation) { $0.pathParameters[name] = newValue }
                            })
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        }
                    }
                } label: { EmptyView() }
            }
            ForEach(operation.parameters) { param in
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(param.name).font(.system(.body, design: .monospaced).bold())
                            Text(param.location).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                            if param.required { Text("required").font(.caption2).foregroundStyle(.red) }
                            Spacer()
                        }
                        if let desc = param.description {
                            Text(desc).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("Runtime value:").font(.caption).frame(width: 96, alignment: .leading)
                            TextField(runtimePlaceholder(param), text: runtimeBinding(param))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.caption, design: .monospaced))
                        }
                        HStack {
                            Text("Contract example:").font(.caption).frame(width: 96, alignment: .leading)
                            TextField("example (saved to Overlay)", text: exampleBinding(param))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.caption, design: .monospaced))
                            Button("Save") {
                                let text = exampleBinding(param).wrappedValue
                                if !text.isEmpty {
                                    model.setParameterExample(operation, parameter: param, example: text)
                                }
                            }
                            .font(.caption)
                        }
                        if let schema = param.schema {
                            Text(schema.serialized(pretty: false))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                } label: { EmptyView() }
            }
        }
    }

    private func runtimePlaceholder(_ param: ApiParameter) -> String {
        if let example = param.example { return "e.g. \(example.serialized(pretty: false))" }
        if let def = param.schema?["default"] { return "default: \(def.serialized(pretty: false))" }
        return param.location == "path" ? "required" : "optional"
    }

    private func runtimeBinding(_ param: ApiParameter) -> Binding<String> {
        Binding {
            let inputs = model.runtime(for: operation)
            switch param.location {
            case "path": return inputs.pathParameters[param.name] ?? ""
            case "query": return inputs.queryParameters[param.name] ?? ""
            case "header": return inputs.headers[param.name] ?? ""
            default: return ""
            }
        } set: { newValue in
            model.updateRuntime(for: operation) { inputs in
                switch param.location {
                case "path": inputs.pathParameters[param.name] = newValue
                case "query": inputs.queryParameters[param.name] = newValue
                case "header": inputs.headers[param.name] = newValue
                default: break
                }
            }
        }
    }

    @State private var exampleDrafts: [String: String] = [:]

    private func exampleBinding(_ param: ApiParameter) -> Binding<String> {
        Binding {
            exampleDrafts[param.id] ?? param.example?.stringValue ?? ""
        } set: { exampleDrafts[param.id] = $0 }
    }

    // MARK: Body

    private var bodyTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let body = operation.requestBody {
                if let desc = body.description { Text(desc).font(.caption).foregroundStyle(.secondary) }
                if let media = body.content.first {
                    LabeledContent("Content type", value: media.mediaType).font(.caption)
                    if let schema = media.value["schema"] {
                        GroupBox("Schema (effective)") {
                            ScrollView {
                                Text(schema.serialized())
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 160)
                        }
                    }
                    GroupBox("Request body (runtime — never saved to the contract)") {
                        TextEditor(text: bodyBinding)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 140)
                        HStack {
                            if let example = media.value["example"] {
                                Button("Use contract example") {
                                    model.updateRuntime(for: operation) { $0.body = example.serialized() }
                                }
                                .font(.caption)
                            }
                            Spacer()
                            Button("Save as contract example (Overlay)") {
                                model.setRequestBodyExample(operation, mediaType: media.mediaType,
                                                            exampleText: model.runtime(for: operation).body ?? "")
                            }
                            .font(.caption)
                            .disabled((model.runtime(for: operation).body ?? "").isEmpty)
                        }
                    }
                }
            } else {
                Text("This operation has no request body.").foregroundStyle(.secondary)
            }
        }
    }

    private var bodyBinding: Binding<String> {
        Binding {
            model.runtime(for: operation).body ?? ""
        } set: { newValue in
            model.updateRuntime(for: operation) { $0.body = newValue }
        }
    }

    // MARK: Headers

    private var headersTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Runtime headers sent with the request. Contract header parameters appear under Params.")
                .font(.caption).foregroundStyle(.secondary)
            HeaderListEditor(headers: extraHeadersBinding)
        }
    }

    private var extraHeadersBinding: Binding<[(String, String)]> {
        Binding {
            model.runtime(for: operation).headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        } set: { pairs in
            model.updateRuntime(for: operation) { inputs in
                inputs.headers = Dictionary(pairs, uniquingKeysWith: { _, last in last })
            }
        }
    }

    // MARK: Auth

    private var authTab: some View {
        AuthEditor(operation: operation)
    }

    // MARK: Responses (contract view; execution results live in ResponseView)

    private var responsesTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(operation.responses) { response in
                GroupBox("\(response.statusCode) — \(response.description ?? "")") {
                    if let media = response.content.first {
                        Text(media.mediaType).font(.caption2).foregroundStyle(.secondary)
                        if let schema = media.value["schema"] {
                            ScrollView {
                                Text(schema.serialized())
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 180)
                        }
                    } else {
                        Text("No content defined.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct HeaderListEditor: View {
    @Binding var headers: [(String, String)]
    @State private var newName = ""
    @State private var newValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(headers.enumerated()), id: \.offset) { index, pair in
                HStack {
                    Text(pair.0).font(.system(.caption, design: .monospaced)).frame(width: 180, alignment: .leading)
                    TextField("value", text: Binding {
                        headers[index].1
                    } set: { headers[index].1 = $0 })
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    Button { headers.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain)
                }
            }
            HStack {
                TextField("Header name", text: $newName)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                TextField("Value", text: $newValue)
                    .textFieldStyle(.roundedBorder)
                Button {
                    guard !newName.isEmpty else { return }
                    headers.append((newName, newValue))
                    newName = ""; newValue = ""
                } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.plain)
            }
            .font(.caption)
        }
    }
}

struct AuthEditor: View {
    @EnvironmentObject var model: AppModel
    let operation: ApiOperation
    @State private var kind = "none"
    @State private var token = ""
    @State private var username = ""
    @State private var password = ""
    @State private var apiKeyHeader = ""
    @State private var apiKeyValue = ""
    @State private var persistToken = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Authentication is client state — it is never written into the OpenAPI contract or Overlay. Secrets can be stored in the Keychain.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Type", selection: $kind) {
                Text("None").tag("none")
                Text("Bearer token").tag("bearer")
                Text("Basic").tag("basic")
                Text("API key (header)").tag("apiKey")
            }
            .pickerStyle(.segmented)
            .onChange(of: kind) { _, _ in apply() }

            switch kind {
            case "bearer":
                SecureField("Token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: token) { _, _ in apply() }
                Toggle("Remember token in Keychain", isOn: $persistToken)
                    .onChange(of: persistToken) { _, on in
                        if on { KeychainStore.save(token, account: keychainAccount) }
                        else { KeychainStore.delete(account: keychainAccount) }
                    }
            case "basic":
                TextField("Username", text: $username).textFieldStyle(.roundedBorder)
                    .onChange(of: username) { _, _ in apply() }
                SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                    .onChange(of: password) { _, _ in apply() }
            case "apiKey":
                TextField("Header name (e.g. X-API-Key)", text: $apiKeyHeader).textFieldStyle(.roundedBorder)
                    .onChange(of: apiKeyHeader) { _, _ in apply() }
                SecureField("Value", text: $apiKeyValue).textFieldStyle(.roundedBorder)
                    .onChange(of: apiKeyValue) { _, _ in apply() }
            default: EmptyView()
            }
        }
        .onAppear {
            if let saved = KeychainStore.read(account: keychainAccount), !saved.isEmpty {
                token = saved
                persistToken = true
                kind = "bearer"
                apply()
            }
        }
    }

    private var keychainAccount: String { "auth.\(operation.id)" }

    private func apply() {
        switch kind {
        case "bearer":
            model.setAuth(for: operation, .bearer(token: token))
            if persistToken { KeychainStore.save(token, account: keychainAccount) }
        case "basic": model.setAuth(for: operation, .basic(username: username, password: password))
        case "apiKey": model.setAuth(for: operation, .apiKey(header: apiKeyHeader, value: apiKeyValue))
        default: model.setAuth(for: operation, .none)
        }
    }
}