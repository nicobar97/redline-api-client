import SwiftUI
import ContractKit

/// The request body, built from the contract:
/// - the content type (when the spec offers several),
/// - the `oneOf`/`anyOf` variant to fill from,
/// - a Fill menu: the spec's named examples, all schema fields, or required fields only,
/// - a live check of the body against the schema (after `{{variable}}` substitution),
/// - the schema as a readable tree (raw JSON one click away).
/// Typed text is never replaced without confirmation.
struct RequestBodyTab: View {
    @Environment(AppModel.self) private var model
    let operation: ApiOperation
    let requestKey: String

    @State private var selectedMedia = ""
    @State private var variant = 0
    @State private var pendingFill: PendingFill?
    @State private var check: BodyCheck = .idle
    @State private var showRawSchema = false

    private var edits: AppModel.RequestEdits { model.edits(for: requestKey) }
    private var resolver: SchemaResolver? { model.projection?.resolver }
    private var mediaTypes: [String] { operation.requestBody?.content.map(\.mediaType) ?? [] }

    private var mediaType: String {
        if mediaTypes.contains(selectedMedia) { return selectedMedia }
        return model.bodyMediaType(for: operation, key: requestKey) ?? "application/json"
    }

    private var media: JSONValue? {
        operation.requestBody?.content.first { $0.mediaType == mediaType }?.value
    }

    private var schema: JSONValue? { media?["schema"] }
    private var committed: String { model.defaultBody(for: operation, mediaType: mediaType) ?? "" }
    private var isJSON: Bool { mediaType.lowercased().contains("json") }
    private var isForm: Bool { mediaType.lowercased().hasPrefix("application/x-www-form-urlencoded") }

    private var text: Binding<String> {
        Binding {
            edits.body ?? committed
        } set: { newValue in
            model.mutateEdits(for: requestKey) { $0.body = newValue == committed ? nil : newValue }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.sectionSpacing) {
            if let description = operation.requestBody?.description, !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            toolbar
            if operation.requestBody == nil {
                Text("No request body yet — type one to add it to this request.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if edits.body?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                Text(providerDeclaresBody
                     ? "No body will be sent. Saving (⌘S) restores the contract's own body."
                     : "No body will be sent. Saving (⌘S) removes the body from this request.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: DS.space2) {
                VariableTextEditor(text: text)
                HStack(alignment: .firstTextBaseline) {
                    checkView
                    Spacer(minLength: DS.space2)
                    Text("Saved as the example (⌘S)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .contentCard()
            if let schema {
                schemaSection(schema)
            }
        }
        .task(id: CheckKey(text: text.wrappedValue, mediaType: mediaType)) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            check = runCheck(text.wrappedValue)
        }
        .confirmationDialog("Replace the body you typed?", isPresented: Binding(
            get: { pendingFill != nil }, set: { if !$0 { pendingFill = nil } }
        ), titleVisibility: .visible) {
            Button("Replace", role: .destructive) {
                if let pendingFill { apply(pendingFill.text, variant: pendingFill.variant) }
                pendingFill = nil
            }
            Button("Cancel", role: .cancel) { pendingFill = nil }
        } message: {
            Text("Your edits to this body haven't been saved.")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: DS.space3) {
            if mediaTypes.count > 1 {
                Picker("Content type", selection: Binding(get: { mediaType }, set: { newValue in
                    selectedMedia = newValue
                    model.mutateEdits(for: requestKey) { $0.bodyMediaType = newValue }
                })) {
                    ForEach(mediaTypes, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
            } else {
                LabeledContent("Content type") {
                    MonoText(mediaType, secondary: true)
                }
                .fixedSize()
            }
            if operation.requestBody?.required == true { Badge("required", .red) }
            Spacer()
            let variants = schema.map { SchemaVariants.variants(of: $0, resolver: resolver) } ?? []
            if variants.count > 1 {
                // The picker moves only once the body is replaced: cancelling the
                // confirmation keeps the picker on the shape the body still has.
                Picker("Variant", selection: Binding(get: { variant }, set: { newValue in
                    fill(schemaBody(requiredOnly: false, variant: newValue), variant: newValue)
                })) {
                    ForEach(variants, id: \.index) { Text($0.label).tag($0.index) }
                }
                .fixedSize()
                .help("The schema allows several shapes (oneOf/anyOf): fill the body with one of them")
            }
            if canRemoveBody {
                Button("Remove Body", systemImage: "trash") { text.wrappedValue = "" }
                    .help(providerDeclaresBody ? "Send no body; saving restores the contract's body"
                                               : "Remove the body from this request (save with ⌘S)")
            }
            if hasFillOptions { fillMenu }
        }
        .font(.callout)
    }

    private var fillMenu: some View {
        Menu("Fill") {
            let examples = namedExamples
            if !examples.isEmpty {
                Section("Examples") {
                    ForEach(examples, id: \.name) { example in
                        Button(example.name) { fill(AppModel.encodeBody(example.value, mediaType: mediaType)) }
                    }
                }
            }
            if schema != nil {
                Section("From schema") {
                    Button("All Fields") { fill(schemaBody(requiredOnly: false, variant: variant)) }
                    Button("Required Fields Only") { fill(schemaBody(requiredOnly: true, variant: variant)) }
                }
            }
            if edits.body != nil {
                Divider()
                Button("Reset to Spec Body") { apply(committed, variant: 0) }
            }
            if isJSON, bodyParsed {
                Divider()
                Button("Format JSON") { formatJSON() }
            }
        }
        .fixedSize()
        .help("Fill the body from the spec's examples or schema")
    }

    private var providerDeclaresBody: Bool {
        model.selectedSourceId.map { model.sourceDeclaresBody(operation, sourceId: $0) } ?? false
    }

    /// A body is there to remove: typed, saved, or the contract's.
    private var canRemoveBody: Bool {
        !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasFillOptions: Bool {
        schema != nil || !namedExamples.isEmpty || edits.body != nil
    }

    private var namedExamples: [(name: String, value: JSONValue)] {
        var result: [(String, JSONValue)] = []
        if let example = media?["example"] { result.append(("Example", example)) }
        for (key, raw) in media?["examples"]?.objectValue?.entries ?? [] {
            let example = resolver?.resolve(raw) ?? raw
            if let value = ExampleValue.of(example) {
                result.append((example["summary"]?.stringValue ?? key, value))
            }
        }
        return result
    }

    private func schemaBody(requiredOnly: Bool, variant: Int) -> String {
        guard let schema else { return "" }
        let value = SchemaExample.generate(schema, resolver: resolver,
                                           options: .init(variant: variant, requiredOnly: requiredOnly))
        return AppModel.encodeBody(value, mediaType: mediaType)
    }

    struct PendingFill {
        var text: String
        /// The variant to select once the text is applied.
        var variant: Int?
    }

    /// True when the last check could parse the body (whether or not it fits the schema).
    private var bodyParsed: Bool {
        switch check {
        case .valid, .issues: return true
        default: return false
        }
    }

    /// Fills the editor, asking first when that would replace unsaved typing.
    private func fill(_ newText: String, variant newVariant: Int? = nil) {
        if edits.body != nil && edits.body != newText {
            pendingFill = PendingFill(text: newText, variant: newVariant)
        } else {
            apply(newText, variant: newVariant)
        }
    }

    private func apply(_ newText: String, variant newVariant: Int? = nil) {
        if let newVariant { variant = newVariant }
        model.mutateEdits(for: requestKey) {
            $0.body = newText == committed ? nil : newText
            $0.bodyMediaType = mediaType
        }
    }

    private func formatJSON() {
        guard let value = try? JSONValue.parse(Data(text.wrappedValue.utf8)) else { return }
        text.wrappedValue = value.serialized()
    }

    // MARK: Check

    enum BodyCheck: Equatable {
        case idle, empty, valid, notChecked(String), invalidJSON(String), issues([SchemaIssue])
    }

    struct CheckKey: Equatable {
        var text: String
        var mediaType: String
    }

    private func runCheck(_ body: String) -> BodyCheck {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return operation.requestBody?.required == true ? .issues([.init(path: "$", message: "the body is required")]) : .empty }
        let substituted = RequestBuilder.substitute(body, variables: model.activeVariables)
        if isForm {
            guard let schema else { return .notChecked("No schema for this content type") }
            var object = JSONObject()
            for pair in substituted.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
                if let key = parts.first { object.set(key, .string(parts.count > 1 ? parts[1] : "")) }
            }
            // Form values are all text: only check which fields are present.
            let issues = SchemaValidator.validate(.object(object), against: schema, resolver: resolver)
                .filter { $0.message.hasPrefix("missing required") || $0.message == "is not a known property" }
            return issues.isEmpty ? .valid : .issues(issues)
        }
        guard isJSON else { return .notChecked("Sent as typed (\(mediaType))") }
        let value: JSONValue
        do {
            value = try JSONValue.parse(Data(substituted.utf8))
        } catch {
            return .invalidJSON("\(error)")
        }
        guard let schema else { return .valid }
        let issues = SchemaValidator.validate(value, against: schema, resolver: resolver)
        return issues.isEmpty ? .valid : .issues(issues)
    }

    @ViewBuilder private var checkView: some View {
        switch check {
        case .idle, .empty:
            EmptyView()
        case .valid:
            Label(schema == nil ? "Valid JSON" : "Matches the schema", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .notChecked(let reason):
            Label(reason, systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .invalidJSON(let message):
            Label("Not valid JSON: \(message)", systemImage: "xmark.octagon.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        case .issues(let issues):
            VStack(alignment: .leading, spacing: DS.space1) {
                Label(issues.count == 1 ? "1 problem with the schema" : "\(issues.count) problems with the schema",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(Array(issues.prefix(8).enumerated()), id: \.offset) { _, issue in
                    HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                        Text(issue.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(issue.message).font(.caption)
                    }
                }
                if issues.count > 8 {
                    Text("and \(issues.count - 8) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
        }
    }

    // MARK: Schema

    private func schemaSection(_ schema: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack {
                Text("Schema").sectionHeader()
                if let name = SchemaResolver.refName(schema) {
                    MonoText(name, secondary: true)
                }
                Spacer()
                Toggle("Raw JSON", isOn: $showRawSchema)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
            }
            Group {
                if showRawSchema {
                    ScrollView {
                        Text(SyntaxHighlighter.highlight((resolver?.resolve(schema) ?? schema).serialized(), language: .json))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260)
                } else {
                    SchemaTree(schema: schema, resolver: resolver, variant: variant)
                }
            }
            .contentCard()
        }
    }
}

// MARK: - Schema tree

/// A schema as a property list: name, type, required, constraints and description,
/// with nested objects expandable. Built lazily, so recursive schemas stay finite.
struct SchemaTree: View {
    let schema: JSONValue
    let resolver: SchemaResolver?
    /// For a top-level `oneOf`/`anyOf`: the branch whose fields to list.
    var variant = 0

    var body: some View {
        let properties = SchemaShape.properties(of: schema, resolver: resolver, variant: variant)
        if properties.isEmpty {
            Text(SchemaShape.typeLabel(schema, resolver: resolver))
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(properties.enumerated()), id: \.element.name) { index, property in
                    if index > 0 { Divider() }
                    SchemaPropertyRow(property: property, resolver: resolver, depth: 0)
                }
            }
        }
    }
}

private struct SchemaPropertyRow: View {
    let property: SchemaShape.Property
    let resolver: SchemaResolver?
    let depth: Int
    @State private var expanded = false

    var body: some View {
        let children = depth < 8 ? SchemaShape.children(of: property.schema, resolver: resolver) : []
        VStack(alignment: .leading, spacing: DS.space1) {
            HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
                if children.isEmpty {
                    Color.clear.frame(width: 12, height: 1)
                } else {
                    Button { expanded.toggle() } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .frame(width: 12)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(expanded ? "Collapse \(property.name)" : "Expand \(property.name)")
                }
                Text(property.name)
                    .font(.callout.monospaced().weight(.medium))
                if property.required {
                    Text("required").font(.caption2).foregroundStyle(.red)
                }
                if property.readOnly {
                    Text("read-only").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.space2)
                Text(SchemaShape.typeLabel(property.schema, resolver: resolver))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let detail = SchemaShape.detail(of: property.schema, resolver: resolver) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12 + DS.space2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(children, id: \.name) { child in
                        SchemaPropertyRow(property: child, resolver: resolver, depth: depth + 1)
                    }
                }
                .padding(.leading, DS.space4)
            }
        }
        .padding(.vertical, DS.space1 + 2)
        .textSelection(.enabled)
    }
}

/// Read-only helpers describing a schema for display.
enum SchemaShape {
    struct Property {
        var name: String
        var schema: JSONValue
        var required: Bool
        var readOnly: Bool
    }

    /// The properties of an object schema, including those merged in by `allOf` and,
    /// for a `oneOf`/`anyOf`, those of branch `variant`. `depth` bounds self-referencing
    /// `allOf` chains.
    static func properties(of schema: JSONValue, resolver: SchemaResolver?, variant: Int = 0, depth: Int = 0) -> [Property] {
        guard depth < 16 else { return [] }
        let resolved = resolver?.resolve(schema) ?? schema
        var result: [Property] = []
        for key in ["oneOf", "anyOf"] {
            if let options = resolved[key]?.arrayValue, !options.isEmpty {
                let branch = options[min(max(variant, 0), options.count - 1)]
                result += properties(of: branch, resolver: resolver, depth: depth + 1)
                break
            }
        }
        var required = Set(resolved["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        for member in resolved["allOf"]?.arrayValue ?? [] {
            let m = resolver?.resolve(member) ?? member
            required.formUnion(m["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            for property in properties(of: m, resolver: resolver, depth: depth + 1) {
                result.removeAll { $0.name == property.name }
                result.append(property)
            }
        }
        for (name, raw) in resolved["properties"]?.objectValue?.entries ?? [] {
            let property = resolver?.resolve(raw) ?? raw
            result.removeAll { $0.name == name }
            result.append(Property(name: name, schema: raw, required: required.contains(name),
                                   readOnly: property["readOnly"]?.boolValue == true))
        }
        return result.map { var p = $0; p.required = p.required || required.contains(p.name); return p }
    }

    /// Nested properties worth expanding: an object's, or an array's object items'.
    static func children(of schema: JSONValue, resolver: SchemaResolver?) -> [Property] {
        let resolved = resolver?.resolve(schema) ?? schema
        if let items = resolved["items"] { return properties(of: items, resolver: resolver) }
        return properties(of: resolved, resolver: resolver)
    }

    static func typeLabel(_ schema: JSONValue, resolver: SchemaResolver?) -> String {
        let name = SchemaResolver.refName(schema)
        let resolved = resolver?.resolve(schema) ?? schema
        for key in ["oneOf", "anyOf"] {
            if let options = resolved[key]?.arrayValue, !options.isEmpty {
                return "\(key == "oneOf" ? "one of" : "any of") " + options.prefix(3).map { typeLabel($0, resolver: resolver) }
                    .joined(separator: " | ") + (options.count > 3 ? " | …" : "")
            }
        }
        if resolved["type"] == nil, let constant = resolved["const"] {
            return "= " + constant.serialized(pretty: false)
        }
        var type = resolved["type"]?.stringValue
            ?? resolved["type"]?.arrayValue?.compactMap(\.stringValue).joined(separator: " | ")
            ?? (resolved["properties"] != nil || resolved["allOf"] != nil ? "object"
                : resolved["enum"] != nil ? "enum" : "any")
        if type == "array" {
            type = "array of " + (resolved["items"].map { typeLabel($0, resolver: resolver) } ?? "any")
        } else if type == "object", let name {
            type = name
        }
        if let format = resolved["format"]?.stringValue { type += " · \(format)" }
        if resolved["nullable"]?.boolValue == true { type += "?" }
        return type
    }

    /// Description, allowed values and bounds, in one line.
    static func detail(of schema: JSONValue, resolver: SchemaResolver?) -> String? {
        let resolved = resolver?.resolve(schema) ?? schema
        var parts: [String] = []
        if let description = resolved["description"]?.stringValue, !description.isEmpty { parts.append(description) }
        if let options = resolved["enum"]?.arrayValue {
            parts.append("One of: " + options.prefix(10).map { $0.serialized(pretty: false) }.joined(separator: ", ")
                         + (options.count > 10 ? ", …" : ""))
        }
        if let def = resolved["default"] { parts.append("Default \(def.serialized(pretty: false))") }
        let bounds = [("minimum", "≥"), ("maximum", "≤"), ("minLength", "min length"), ("maxLength", "max length"),
                      ("minItems", "min items"), ("maxItems", "max items")]
            .compactMap { key, label in resolved[key].map { "\(label) \($0.serialized(pretty: false))" } }
        parts += bounds
        if let pattern = resolved["pattern"]?.stringValue { parts.append("pattern \(pattern)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
