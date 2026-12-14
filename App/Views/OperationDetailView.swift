import SwiftUI
import ContractKit

/// The request editor: request line + live URL preview, categorized tabs,
/// response below. Contract edits compile to Overlay actions; runtime values
/// stay client state.
struct OperationDetailView: View {
    @Environment(AppModel.self) private var model
    let operation: ApiOperation
    @State private var tab = EditorTab.documentation
    @State private var showServerPopover = false
    @State private var selectedMedia = ""
    @State private var serverDraft = ""
    @State private var newQueryName = ""
    @State private var newQueryValue = ""
    @State private var scroll = ScrollPosition(edge: .top)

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
                // A fresh header per request: the URL field can never keep request A's
                // text (or its field editor) while its binding already points at B.
                .id(requestKey)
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
                    // Field-level state inside the tabs (half-typed header, auth form,
                    // body caret) starts fresh for each request.
                    .id(requestKey)
                }
                .scrollPosition($scroll)
            }
            .frame(minHeight: 320)

            ResponseView()
                .frame(minHeight: 160)
        }
        // The editor is reused across requests (the chrome is costly to rebuild), so
        // its own per-request state resets here when the request changes.
        .onChange(of: requestKey) { _, _ in
            scroll.scrollTo(edge: .top)
            tab = .documentation
            showServerPopover = false
            selectedMedia = ""
            serverDraft = ""
            newQueryName = ""
            newQueryValue = ""
        }
    }

    private var hasAuth: Bool {
        if case .none = model.auth(forKey: requestKey, legacyKey: operation.id) { return false }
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
            if model.isExecutingCurrent {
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
            Button("Copy URL", action: copyURL)
            Button("Copy as cURL") {
                Pasteboard.copy(model.cURL(for: operation))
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
                ForEach(HTTPMethod.all, id: \.self) { method in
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
            VariableTextField("https://…", text: urlBinding)
                .textFieldStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Editable URL — saving retargets the request via the Overlay")
            Button(action: copyURL) {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Copy URL")
            .accessibilityLabel("Copy URL")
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
                ForEach(serverChoices, id: \.self) { url in
                    Button {
                        setServer(url)
                    } label: {
                        if url == model.currentServerRaw(for: operation) {
                            Label(url, systemImage: "checkmark")
                        } else {
                            Text(url)
                        }
                    }
                }
                Divider()
                Button("Custom Server…") {
                    serverDraft = model.currentServerRaw(for: operation) ?? ""
                    showServerPopover = true
                }
                if operation.raw["servers"] != nil, !(model.projection?.servers.isEmpty ?? true) {
                    Button("Use Collection Default") {
                        mutateEdits { $0.server = .useDocumentDefault }
                    }
                }
            } label: {
                Image(systemName: "server.rack")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Server for this request — saved with it (⌘S)")
            .popover(isPresented: $showServerPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: DS.space2) {
                    Text("Server override").font(.caption.weight(.semibold))
                    VariableTextField("https://api.example.com", text: $serverDraft)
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

    private func copyURL() {
        Pasteboard.copy(model.previewURL(for: operation))
        model.statusMessage = "URL copied"
    }

    private func applyServer() {
        let trimmed = serverDraft.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { setServer(trimmed) }
        showServerPopover = false
    }

    /// The request's own servers first, then the collection's.
    private var serverChoices: [String] {
        var seen = Set<String>()
        return (operation.servers + (model.projection?.servers ?? []))
            .compactMap { $0["url"]?.stringValue }
            .filter { seen.insert($0).inserted }
    }

    private func setServer(_ url: String) {
        let saved = operation.servers.first?["url"]?.stringValue
        mutateEdits { $0.server = url == saved ? nil : .set(url) }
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
                            VariableTextField("value or {{variable}}", text: addedQueryBinding(name))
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
                VariableTextField("value or {{variable}}", text: $newQueryValue)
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
                VariableTextField("value or {{variable}}", text: Binding {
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

    private func mutateEdits(_ mutate: (inout AppModel.RequestEdits) -> Void) {
        model.mutateEdits(for: requestKey, mutate)
    }

    private var committedBody: String {
        if let example = operation.requestBody?.content.first(where: { $0.mediaType == currentMediaType })?.value["example"] {
            return example.serialized()
        }
        if let schema = currentMediaSchema {
            return SchemaExample.generate(schema, resolver: model.projection?.resolver).serialized()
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
                            let skeleton = SchemaExample.generate(schema, resolver: model.projection?.resolver).serialized()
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
                bodyEditor
            } else {
                HStack(spacing: DS.space2) {
                    Text("Content type").font(.caption).foregroundStyle(.secondary)
                    MonoText(currentMediaType, secondary: true)
                    Spacer()
                }
                Text("No request body yet — type one to add it to this request.")
                    .font(.caption).foregroundStyle(.secondary)
                bodyEditor
            }
        }
    }

    private var bodyEditor: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            VariableTextEditor(text: bodyBinding)
            Text("Raw body text for \(currentMediaType). Saved as the example in the Overlay (⌘S).")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .contentCard()
    }

    // MARK: Headers

    private var headersTab: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            HeaderListEditor(headers: headersBinding)
            Text("Headers are saved with the request (⌘S). Set credentials in Auth — they go to the Keychain.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var declaredHeaders: [ApiParameter] {
        operation.parameters.filter { $0.location == "header" }
    }

    /// Declared header parameters and added headers as one editable list: editing a
    /// declared header changes its example, removing it removes the parameter.
    private var headersBinding: Binding<[String: String]> {
        Binding {
            var headers = edits.addedHeaders
            for param in declaredHeaders where !edits.removedParameters.contains(param.id) {
                headers[param.name] = edits.parameterValues[param.id] ?? param.example?.stringValue ?? ""
            }
            return headers
        } set: { headers in
            mutateEdits { edits in
                let declaredNames = Set(declaredHeaders.map(\.name))
                for param in declaredHeaders {
                    if let value = headers[param.name] {
                        edits.removedParameters.remove(param.id)
                        edits.parameterValues[param.id] = value == (param.example?.stringValue ?? "") ? nil : value
                    } else {
                        edits.removedParameters.insert(param.id)
                        edits.parameterValues.removeValue(forKey: param.id)
                    }
                }
                edits.addedHeaders = headers.filter { !declaredNames.contains($0.key) }
            }
        }
    }

    // MARK: Auth

    private var authTab: some View {
        AuthEditor(authKey: requestKey, legacyKey: operation.id)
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

/// One Value field per parameter, prefilled from the effective example.
/// Edits stay in memory (third layer) until ⌘S / Save writes them to the Overlay
/// as `example`. Clearing the field restores the provider's value on save.
private struct ParameterCard: View {
    @Environment(AppModel.self) private var model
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
                VariableTextField(placeholder, text: value)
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
