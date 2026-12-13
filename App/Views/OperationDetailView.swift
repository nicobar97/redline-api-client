import SwiftUI
import ContractKit

/// The request editor: request line + live URL preview, categorized tabs,
/// response below. Contract edits compile to Overlay actions; runtime values
/// stay client state.
struct OperationDetailView: View {
    @EnvironmentObject var model: AppModel
    let operation: ApiOperation
    @State private var tab = EditorTab.documentation
    @State private var descriptionDraft = ""
    @State private var summaryDraft = ""
    @State private var exampleDrafts: [String: String] = [:]
    @State private var showServerPopover = false
    @State private var serverDraft = ""
    @State private var newQueryName = ""
    @State private var newQueryValue = ""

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
                VStack(spacing: 0) {
                    requestLine
                    urlLine
                }
                .glassPanel(cornerRadius: 0, interactive: false)
                Divider()
                Picker("", selection: $tab) {
                    ForEach(EditorTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, DS.gutter)
                .padding(.vertical, DS.space2)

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
                    .padding(.horizontal, DS.gutter)
                    .padding(.bottom, DS.space5)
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

    private var isCustomized: Bool {
        let target = OverlayAuthor.operationTarget(method: operation.method, path: operation.path)
        return model.overlay.actions.contains { $0.target.hasPrefix(target) }
    }

    private var hasAuth: Bool {
        if case .none = model.auth(for: operation) { return false }
        return true
    }

    // MARK: Request line

    private var requestLine: some View {
        HStack(spacing: DS.space3) {
            Badge(operation.method, DS.methodColor(operation.method), prominent: true)
            Text(operation.path)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if isCustomized {
                Button {
                    model.resetCustomization(target: OverlayAuthor.operationTarget(method: operation.method, path: operation.path))
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Deviates from the provider's source — restore the original operation")
            }
            if hasAuth {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Authentication configured")
            }
            if model.isExecuting {
                ProgressView().controlSize(.small)
            }
            editBar
            Button {
                model.send(operation)
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .buttonStyle(.borderedProminent)
            .help("Send request (⌘↩)")
        }
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.space3)
        .padding(.bottom, DS.space2)
    }

    /// Request action bar: duplicate, copy, remove.
    private var editBar: some View {
        Menu {
            Button("Duplicate as Editable Request") {
                if let collectionId = model.selectedCollectionId {
                    model.duplicateAsDraft(from: operation, collectionId: collectionId)
                }
            }
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.previewURL(for: operation), forType: .string)
                model.statusMessage = "URL copied"
            }
            Button("Copy as cURL") {
                let inputs = model.runtime(for: operation)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(
                    model.cURL(method: operation.method, url: model.previewURL(for: operation),
                               headers: inputs.headers, body: inputs.body),
                    forType: .string)
                model.statusMessage = "cURL copied"
            }
            Divider()
            Button("Remove from Collection", role: .destructive) {
                if let collectionId = model.selectedCollectionId {
                    model.removeOperationFromCollection(operation, collectionId: collectionId)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Request actions")
    }

    private var urlLine: some View {
        HStack(spacing: DS.space2) {
            Image(systemName: "globe")
                .font(.caption)
                .foregroundStyle(.secondary)
            MonoText(model.previewURL(for: operation), size: 11, secondary: true)
                .lineLimit(1)
                .truncationMode(.middle)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.previewURL(for: operation), forType: .string)
                model.statusMessage = "URL copied"
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Copy URL")
            Spacer()
            Menu {
                ForEach(Array(operation.servers.enumerated()), id: \.offset) { _, server in
                    if let url = server["url"]?.stringValue {
                        Button(url) {
                            model.updateRuntime(for: operation) { $0.serverURL = url }
                        }
                    }
                }
                Divider()
                Button("Custom Server…") {
                    serverDraft = model.runtime(for: operation).serverURL ?? ""
                    showServerPopover = true
                }
                Button("Use Contract Default") {
                    model.updateRuntime(for: operation) { $0.serverURL = nil }
                }
            } label: {
                Image(systemName: "server.rack")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Server for this request")
            .popover(isPresented: $showServerPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: DS.space2) {
                    Text("Server override").font(.caption.weight(.semibold))
                    TextField("https://api.example.com", text: $serverDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 300)
                        .onSubmit(applyServer)
                    HStack {
                        Spacer()
                        Button("Apply", action: applyServer)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(DS.space3)
            }
        }
        .padding(.horizontal, DS.gutter)
        .padding(.bottom, DS.space2)
    }

    private func applyServer() {
        let trimmed = serverDraft.trimmingCharacters(in: .whitespaces)
        model.updateRuntime(for: operation) { $0.serverURL = trimmed.isEmpty ? nil : trimmed }
        showServerPopover = false
    }

    // MARK: Docs

    private var documentationTab: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            VStack(alignment: .leading, spacing: DS.space2) {
                Text("Summary").sectionHeader()
                TextField("Operation summary", text: $summaryDraft)
                    .textFieldStyle(.plain)
                    .contentCard()
                    .onSubmit { model.setOperationSummary(operation, summaryDraft) }
            }
            VStack(alignment: .leading, spacing: DS.space2) {
                Text("Description").sectionHeader()
                VStack(alignment: .leading, spacing: DS.space2) {
                    TextEditor(text: $descriptionDraft)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .writingToolsBehavior(.disabled)
                        .frame(minHeight: 96)
                    HStack {
                        if isCustomized {
                            Button("Restore") {
                                model.resetCustomization(target: OverlayAuthor.operationTarget(method: operation.method, path: operation.path))
                            }
                            .font(.caption)
                            .help("Restore the provider's original description")
                        }
                        Spacer()
                        Button("Save") { model.setOperationDescription(operation, descriptionDraft) }
                            .disabled(descriptionDraft == (operation.description ?? ""))
                    }
                }
                .contentCard()
            }
            HStack(spacing: DS.space4) {
                if let opId = operation.operationId {
                    HStack(spacing: DS.space1) {
                        Text("operationId").font(.caption).foregroundStyle(.secondary)
                        MonoText(opId, secondary: true)
                    }
                }
                if !operation.tags.isEmpty {
                    HStack(spacing: DS.space1) {
                        Text("tags").font(.caption).foregroundStyle(.secondary)
                        MonoText(operation.tags.joined(separator: ", "), secondary: true)
                    }
                }
            }
            DisclosureGroup("Raw effective operation") {
                ScrollView {
                    Text(SyntaxHighlighter.highlight(operation.raw.serialized(), language: .json))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
            }
            .font(.caption)
        }
    }

    // MARK: Params

    private var undeclaredPathNames: [String] {
        let declared = Set(operation.parameters.filter { $0.location == "path" }.map(\.name))
        return PathSyntax.parameterNames(in: operation.path).filter { !declared.contains($0) }
    }

    private var parametersTab: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            let pathParams = operation.parameters.filter { $0.location == "path" }
            let queryParams = operation.parameters.filter { $0.location == "query" }
            let headerParams = operation.parameters.filter { $0.location == "header" }

            if !pathParams.isEmpty || !undeclaredPathNames.isEmpty {
                Text("Path").sectionHeader()
                ForEach(pathParams) { parameterCard($0) }
                ForEach(undeclaredPathNames, id: \.self) { name in
                    undeclaredPathCard(name)
                }
            }
            let addedQuery = model.runtime(for: operation).queryParameters
                .filter { !Set(queryParams.map(\.name)).contains($0.key) }
                .sorted { $0.key < $1.key }
            if !queryParams.isEmpty || !addedQuery.isEmpty {
                Text("Query").sectionHeader()
                ForEach(queryParams) { parameterCard($0) }
                ForEach(addedQuery, id: \.key) { name, value in
                    VStack(alignment: .leading, spacing: DS.space2) {
                        HStack(spacing: DS.space2) {
                            MonoText(name, size: 12).fontWeight(.semibold)
                            Badge("query", .secondary)
                            Badge("added", .accentColor)
                            Spacer()
                            Button {
                                model.updateRuntime(for: operation) { $0.queryParameters.removeValue(forKey: name) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove parameter")
                        }
                        HStack(spacing: DS.space2) {
                            Text("Value").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                            TextField("value or {{variable}}", text: Binding {
                                model.runtime(for: operation).queryParameters[name] ?? ""
                            } set: { newValue in
                                model.updateRuntime(for: operation) { $0.queryParameters[name] = newValue }
                            })
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                        }
                    }
                    .contentCard()
                }
            }
            if !headerParams.isEmpty {
                Text("Headers").sectionHeader()
                ForEach(headerParams) { parameterCard($0) }
            }
            if operation.parameters.isEmpty && undeclaredPathNames.isEmpty {
                Text("No parameters defined.").font(.callout).foregroundStyle(.secondary)
            }

            Text("Add query parameter").sectionHeader()
            HStack(spacing: DS.space2) {
                TextField("name", text: $newQueryName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 160)
                TextField("value or {{variable}}", text: $newQueryValue)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                Button("Add") {
                    let name = newQueryName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    model.updateRuntime(for: operation) { $0.queryParameters[name] = newQueryValue }
                    newQueryName = ""
                    newQueryValue = ""
                }
                .disabled(newQueryName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .contentCard()
        }
    }

    private func parameterCard(_ param: ApiParameter) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(spacing: DS.space2) {
                MonoText(param.name, size: 12).fontWeight(.semibold)
                Badge(param.location, .secondary)
                if param.required { Badge("required", .red) }
                Spacer()
            }
            if let desc = param.description {
                Text(desc).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: DS.space2) {
                Text("Value").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                TextField(runtimePlaceholder(param), text: runtimeBinding(param))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
            }
            HStack(spacing: DS.space2) {
                Text("Example").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                TextField("example", text: exampleBinding(param))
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
                MonoText(schema.serialized(pretty: false), size: 10, secondary: true)
            }
        }
        .contentCard()
    }

    private func undeclaredPathCard(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(spacing: DS.space2) {
                MonoText(name, size: 12).fontWeight(.semibold)
                Badge("path", .secondary)
                Badge("not in spec", .orange)
                Spacer()
            }
            HStack(spacing: DS.space2) {
                Text("Value").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                TextField("value or {{variable}}", text: Binding {
                    model.runtime(for: operation).pathParameters[name] ?? ""
                } set: { newValue in
                    model.updateRuntime(for: operation) { $0.pathParameters[name] = newValue }
                })
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
            }
        }
        .contentCard()
    }

    private func runtimePlaceholder(_ param: ApiParameter) -> String {
        if let example = param.example { return example.serialized(pretty: false) }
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

    private func exampleBinding(_ param: ApiParameter) -> Binding<String> {
        Binding {
            exampleDrafts[param.id] ?? param.example?.stringValue ?? ""
        } set: { exampleDrafts[param.id] = $0 }
    }

    // MARK: Body

    private var bodyTab: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            if let body = operation.requestBody {
                if let desc = body.description {
                    Text(desc).font(.caption).foregroundStyle(.secondary)
                }
                if let media = body.content.first {
                    HStack(spacing: DS.space2) {
                        Text("Content type").font(.caption).foregroundStyle(.secondary)
                        MonoText(media.mediaType, secondary: true)
                        if body.required { Badge("required", .red) }
                    }
                    if let schema = media.value["schema"] {
                        DisclosureGroup("Schema") {
                            ScrollView {
                                MonoText(schema.serialized())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 180)
                        }
                        .font(.caption)
                    }
                    VStack(alignment: .leading, spacing: DS.space2) {
                        TextEditor(text: bodyBinding)
                            .font(.system(.body, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .writingToolsBehavior(.disabled)
                            .frame(minHeight: 140)
                        HStack {
                            if media.value["example"] != nil {
                                Button("Use example") {
                                    model.updateRuntime(for: operation) { $0.body = media.value["example"]?.serialized() }
                                }
                                .font(.caption)
                            }
                            Spacer()
                            Button("Save as example") {
                                model.setRequestBodyExample(operation, mediaType: media.mediaType,
                                                            exampleText: model.runtime(for: operation).body ?? "")
                            }
                            .font(.caption)
                            .disabled((model.runtime(for: operation).body ?? "").isEmpty)
                        }
                    }
                    .contentCard()
                }
            } else {
                Text("This operation has no request body.").font(.callout).foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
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
        AuthEditor(authKey: operation.id)
    }

    // MARK: Responses (contract)

    private var responsesTab: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            ForEach(operation.responses) { response in
                VStack(alignment: .leading, spacing: DS.space2) {
                    HStack(spacing: DS.space2) {
                        Badge(response.statusCode, DS.statusColor(Int(response.statusCode) ?? 0), prominent: true)
                        Text(response.description ?? "").font(.callout)
                        Spacer()
                    }
                    if let media = response.content.first {
                        MonoText(media.mediaType, size: 10, secondary: true)
                        if let schema = media.value["schema"] {
                            ScrollView {
                                MonoText(schema.serialized())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 180)
                        }
                    }
                }
                .contentCard()
            }
        }
    }
}

struct HeaderListEditor: View {
    @Binding var headers: [(String, String)]
    @State private var newName = ""
    @State private var newValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            ForEach(Array(headers.enumerated()), id: \.offset) { index, pair in
                HStack(spacing: DS.space2) {
                    MonoText(pair.0, size: 11).frame(width: 180, alignment: .leading)
                    TextField("value", text: Binding {
                        headers[index].1
                    } set: { headers[index].1 = $0 })
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    Button { headers.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            HStack(spacing: DS.space2) {
                TextField("Header name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 180)
                TextField("Value", text: $newValue)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                Button {
                    guard !newName.isEmpty else { return }
                    headers.append((newName, newValue))
                    newName = ""; newValue = ""
                } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
            }
        }
        .contentCard()
    }
}

struct AuthEditor: View {
    @EnvironmentObject var model: AppModel
    let authKey: String
    @State private var kind = "none"
    @State private var token = ""
    @State private var username = ""
    @State private var password = ""
    @State private var apiKeyHeader = ""
    @State private var apiKeyValue = ""
    @State private var persistToken = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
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
                Toggle("Remember in Keychain", isOn: $persistToken)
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
            Text("Secrets are stored in the Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .contentCard()
        .onAppear {
            if let saved = KeychainStore.read(account: keychainAccount), !saved.isEmpty {
                token = saved
                persistToken = true
                kind = "bearer"
                apply()
            }
        }
    }

    private var keychainAccount: String { "auth.\(authKey)" }

    private func apply() {
        switch kind {
        case "bearer":
            model.setAuth(forKey: authKey, .bearer(token: token))
            if persistToken { KeychainStore.save(token, account: keychainAccount) }
        case "basic": model.setAuth(forKey: authKey, .basic(username: username, password: password))
        case "apiKey": model.setAuth(forKey: authKey, .apiKey(header: apiKeyHeader, value: apiKeyValue))
        default: model.setAuth(forKey: authKey, .none)
        }
    }
}