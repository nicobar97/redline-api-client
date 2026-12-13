import SwiftUI
import ContractKit

/// The request editor: request line + live URL preview, categorized tabs,
/// response below. Contract edits compile to Overlay actions; runtime values
/// stay client state.
struct OperationDetailView: View {
    @EnvironmentObject var model: AppModel
    let operation: ApiOperation
    @State private var tab = EditorTab.documentation
    @State private var showServerPopover = false
    @State private var selectedMedia = ""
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
            MethodPill(method: edits.method ?? operation.method)
            Text(displayPath)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if hasAuth {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Authentication configured")
            }
            if model.activeIsDirty {
                Badge("unsaved", .accentColor)
                Button {
                    model.saveActiveRequest()
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(urlConflictOp != nil)
                .help(urlConflictOp != nil
                      ? "Target belongs to another workspace-created request — open it instead"
                      : "Save edits to the OpenAPI Overlay (⌘S)")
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
            Button("Duplicate") {
                if let collectionId = model.selectedCollectionId {
                    model.beginDuplicate(op: operation, collectionId: collectionId)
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
            Menu {
                ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"], id: \.self) { method in
                    Button(method) {
                        mutateEdits { $0.method = method == operation.method ? nil : method }
                    }
                }
            } label: {
                MethodPill(method: edits.method ?? operation.method, compact: true)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("HTTP method — saving retargets the request via the Overlay")
            TextField("https://…", text: urlBinding)
                .textFieldStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Editable URL — saving retargets the request via the Overlay")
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
            if let existing = urlConflictOp {
                Badge("workspace→workspace", .orange)
                Button("Open \(existing.id)") {
                    model.openOperation(existing, collectionId: model.selectedCollectionId ?? "")
                }
                .font(.caption)
                .help("This path belongs to another workspace-created operation — open it instead")
            }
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
                TextField("Operation summary", text: summaryBinding)
                    .textFieldStyle(.plain)
                    .contentCard()
            }
            VStack(alignment: .leading, spacing: DS.space2) {
                Text("Description").sectionHeader()
                VStack(alignment: .leading, spacing: DS.space2) {
                    TextEditor(text: descriptionBinding)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .writingToolsBehavior(.disabled)
                        .frame(minHeight: 96)
                    HStack {
                        Spacer()
                        Text("Edits stay in the app until you save (⌘S).")
                            .font(.caption2).foregroundStyle(.tertiary)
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
            let addedQuery = edits.addedQuery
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
                                mutateEdits { $0.addedQuery.removeValue(forKey: name) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove parameter")
                        }
                        HStack(spacing: DS.space2) {
                            Text("Value").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                            TextField("value or {{variable}}", text: addedQueryBinding(name))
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
                    mutateEdits { $0.addedQuery[name] = newQueryValue }
                    newQueryName = ""
                    newQueryValue = ""
                }
                .disabled(newQueryName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .contentCard()
        }
    }

    private func parameterCard(_ param: ApiParameter) -> some View {
        ParameterCard(operation: operation, param: param)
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

    // MARK: Edit bindings (in-memory until saved)

    private var requestKey: String { model.currentRequestKey ?? operation.id }
    private var edits: AppModel.RequestEdits { model.edits(for: requestKey) }

    private func mutateEdits(_ mutate: @escaping (inout AppModel.RequestEdits) -> Void) {
        model.mutateEdits(for: requestKey, mutate)
    }

    private var committedBody: String {
        if let example = operation.requestBody?.content.first(where: { $0.mediaType == currentMediaType })?.value["example"] {
            return example.serialized()
        }
        if let schema = currentMediaSchema {
            return SchemaExample.generate(schema).serialized()
        }
        return ""
    }

    private var descriptionBinding: Binding<String> {
        Binding {
            edits.description ?? operation.description ?? ""
        } set: { newValue in
            mutateEdits { $0.description = newValue == (operation.description ?? "") ? nil : newValue }
        }
    }

    private var summaryBinding: Binding<String> {
        Binding {
            edits.summary ?? operation.summary ?? ""
        } set: { newValue in
            mutateEdits { $0.summary = newValue == (operation.summary ?? "") ? nil : newValue }
        }
    }

    private var bodyBinding: Binding<String> {
        Binding {
            edits.body ?? committedBody
        } set: { newValue in
            mutateEdits { $0.body = newValue == committedBody ? nil : newValue }
        }
    }

    /// Top-bar path mirrors the URL edit live, just as the pill mirrors the method edit.
    private var displayPath: String {
        if let edited = edits.url, let target = model.urlTarget(for: operation, url: edited) {
            return target.path
        }
        return operation.path
    }

    private var urlConflictOp: ApiOperation? {
        guard edits.url != nil || edits.method != nil else { return nil }
        return model.workspaceConflict(atMethod: edits.method ?? operation.method,
                                       atPath: displayPath, excluding: operation.id)
    }

    private var urlBinding: Binding<String> {
        Binding {
            model.previewURL(for: operation)
        } set: { newValue in
            let base = model.previewURL(for: operation, includeURLEdit: false)
            mutateEdits { $0.url = newValue == base ? nil : newValue }
        }
    }

    private func addedQueryBinding(_ name: String) -> Binding<String> {
        Binding {
            edits.addedQuery[name] ?? ""
        } set: { newValue in
            mutateEdits { $0.addedQuery[name] = newValue.isEmpty ? nil : newValue }
        }
    }

    // MARK: Body

    private var mediaTypes: [String] {
        operation.requestBody?.content.map(\.mediaType) ?? []
    }

    private var currentMediaType: String {
        if mediaTypes.contains(selectedMedia) { return selectedMedia }
        return edits.bodyMediaType ?? mediaTypes.first ?? "application/json"
    }

    private var currentMediaSchema: JSONValue? {
        operation.requestBody?.content.first(where: { $0.mediaType == currentMediaType })?.value["schema"]
    }

    private var bodyTab: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            if let body = operation.requestBody {
                if let desc = body.description {
                    Text(desc).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: DS.space2) {
                    Text("Content type").font(.caption).foregroundStyle(.secondary)
                    if mediaTypes.count > 1 {
                        Picker("", selection: Binding(get: { currentMediaType }, set: { newValue in
                            selectedMedia = newValue
                            mutateEdits { $0.bodyMediaType = newValue }
                        })) {
                            ForEach(mediaTypes, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    } else {
                        MonoText(currentMediaType, secondary: true)
                    }
                    if body.required { Badge("required", .red) }
                    Spacer()
                    Button("Insert skeleton") {
                        if let schema = currentMediaSchema {
                            let skeleton = SchemaExample.generate(schema).serialized()
                            mutateEdits { $0.body = skeleton; $0.bodyMediaType = currentMediaType }
                        }
                    }
                    .font(.caption)
                    .help("Prefill a JSON skeleton generated from the schema")
                }
                if let schema = currentMediaSchema {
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
                    Text("Raw body text for \(currentMediaType). Saved as the example in the Overlay (⌘S).")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .contentCard()
            } else {
                Text("This operation has no request body.").font(.callout).foregroundStyle(.secondary)
            }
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
            edits.addedHeaders.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        } set: { pairs in
            mutateEdits { $0.addedHeaders = Dictionary(pairs, uniquingKeysWith: { _, last in last }) }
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
/// One Value field per parameter, prefilled from the effective example.
/// Edits stay in memory (third layer) until ⌘S / Save writes them to the Overlay
/// as `example`. Clearing the field restores the provider's value on save.
private struct ParameterCard: View {
    @EnvironmentObject var model: AppModel
    let operation: ApiOperation
    let param: ApiParameter

    private var requestKey: String { model.currentRequestKey ?? operation.id }
    private var paramKey: String { "\(param.location):\(param.name)" }
    private var committed: String { param.example?.stringValue ?? "" }

    private var value: Binding<String> {
        Binding {
            model.edits(for: requestKey).parameterValues[paramKey] ?? committed
        } set: { newValue in
            model.mutateEdits(for: requestKey) {
                $0.parameterValues[paramKey] = newValue == committed ? nil : newValue
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(spacing: DS.space2) {
                MonoText(param.name, size: 12).fontWeight(.semibold)
                Badge(param.location, .secondary)
                if param.required { Badge("required", .red) }
                if value.wrappedValue != committed { Badge("unsaved", .accentColor) }
                Spacer()
            }
            if let desc = param.description {
                Text(desc).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: DS.space2) {
                Text("Value").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                TextField(placeholder, text: value)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
            }
            if let schema = param.schema {
                MonoText(schema.serialized(pretty: false), size: 10, secondary: true)
            }
        }
        .contentCard()
    }

    private var placeholder: String {
        if let def = param.schema?["default"] { return "default: \(def.serialized(pretty: false))" }
        return param.location == "path" ? "required" : "optional"
    }
}
