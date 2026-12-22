import SwiftUI
import ContractKit

/// The collection's home, in tabs at the very top (as in the request editor):
/// - Overview: name, contract, quick actions (New Request, Sync, Environment),
///   health at a glance and the endpoints by folder;
/// - Source: the source, base URL, automatic sync, and deleting the collection;
/// - Authorization: the auth requests inherit;
/// - Variables: the collection's `{{variables}}`, edited in place;
/// - Export: every export with what it contains, as JSON or YAML.
/// The source is an attribute of the collection, so its settings live here too.
struct CollectionOverviewView: View {
    @Environment(\.accent) private var accent
    @Environment(AppModel.self) private var model
    let collection: ClientData.Collection
    @State private var tab = HomeTab.overview
    @State private var confirmDelete = false
    @State private var expandedFolders: Set<String> = []
    @State private var showAllFolders = false
    @State private var scroll = ScrollPosition(edge: .top)

    enum HomeTab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case source = "Source"
        case authorization = "Authorization"
        case variables = "Variables"
        case export = "Export"
        var id: String { rawValue }
    }

    /// Content column width: readable lines on a wide window.
    private static let contentWidth: CGFloat = 760

    private var source: SourceStore.SourceRecord? {
        model.source(withId: collection.sourceId)
    }

    /// From the in-memory source record (this used to read the store on every render).
    private var snapshotInfo: SourceStore.SnapshotInfo? {
        source.flatMap { source in source.snapshots.first { $0.hash == source.currentSnapshot } }
    }

    var body: some View {
        VStack(spacing: 0) {
            GlassTabBar(selection: $tab, tabs: HomeTab.allCases, title: \.rawValue)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DS.gutter)
            .padding(.vertical, DS.space2)

            Divider()

            Group {
                switch tab {
                case .overview:
                    scrolling {
                        header
                        HealthSummary(collection: collection, source: source, snapshotInfo: snapshotInfo)
                        EndpointsSummary(items: collection.items, collectionId: collection.id,
                                         expanded: $expandedFolders, showAll: $showAllFolders)
                    }
                case .source:
                    scrolling { sourceTab }
                case .authorization:
                    scrolling {
                        AuthEditor(collectionId: collection.id)
                    }
                case .variables:
                    variablesTab
                case .export:
                    scrolling { exportTab }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The view is reused across collections (see ContentView): start each one on
        // Overview, at the top, with its dialogs closed and its folders collapsed.
        .onChange(of: collection.id) { _, _ in
            tab = .overview
            scroll.scrollTo(edge: .top)
            confirmDelete = false
            expandedFolders = []
            showAllFolders = false
        }
        .onChange(of: tab) { _, _ in scroll.scrollTo(edge: .top) }
        .confirmationDialog("Delete “\(collection.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Collection and Source", role: .destructive) {
                model.deleteCollection(collection.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }

    /// A tab's content: a scrolling column of sections.
    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.space5, content: content)
                .padding(.horizontal, DS.space5)
                .padding(.vertical, DS.space4)
                .frame(maxWidth: Self.contentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .scrollPosition($scroll)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.space4) {
            HStack(alignment: .center, spacing: DS.space3) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.cornerMedium))
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.name)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if let description = model.projection?.document["info"]?["description"]?.stringValue,
               !description.isEmpty {
                // OpenAPI descriptions are CommonMark: headings, lists, links…
                MarkdownText(source: description, collapsedHeight: 72)
            }
            quickActions
        }
    }

    private var subtitle: String {
        guard let projection = model.projection else {
            return source == nil ? "Empty collection: no source attached" : "Loading…"
        }
        // Imports are named after `info.title`: don't repeat it under the name.
        var parts = projection.title == collection.name ? [] : [projection.title]
        if let version = projection.document["info"]?["version"]?.stringValue, !version.isEmpty {
            parts.append("v\(version)")
        }
        parts.append("OpenAPI \(projection.openapiVersion)")
        return parts.joined(separator: " · ")
    }

    private var quickActions: some View {
        HStack(spacing: DS.space2) {
            Button {
                model.beginNewRequest(collectionId: collection.id)
            } label: {
                Label("New Request", systemImage: "plus")
            }
            .glassButton(prominent: true)
            if source?.remoteURL != nil {
                Button {
                    Task { await model.syncCollection(collection.id, interactive: true) }
                } label: {
                    Label(model.isSyncing ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .glassButton()
                .disabled(model.isSyncing)
            }
            environmentMenu
            Spacer(minLength: 0)
        }
        .controlSize(.large)
    }

    private var environmentMenu: some View {
        Menu {
            Picker("Environment", selection: Binding(
                get: { model.clientData.activeEnvironmentId },
                set: { model.setActiveEnvironment($0) })) {
                Text("No Environment").tag(String?.none)
                ForEach(model.clientData.environments) { env in
                    Text(env.name).tag(Optional(env.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            SettingsLink { Text("Manage Environments…") }
        } label: {
            Label(model.activeEnvironment?.name ?? "No Environment", systemImage: "slider.horizontal.3")
        }
        .menuStyle(.button)
        .glassButton()
        .fixedSize()
        .help("Active environment for {{variables}}")
    }

    // MARK: Tabs

    @ViewBuilder private var sourceTab: some View {
        if let source {
            GroupedSection("Source") {
                if let remote = source.remoteURL {
                    SettingsRow("Remote URL") { MonoText(remote, secondary: true).lineLimit(1).truncationMode(.middle) }
                } else {
                    SettingsRow("Origin") { Text("Imported file or pasted document").foregroundStyle(.secondary) }
                }
                if let info = snapshotInfo {
                    Divider()
                    SettingsRow("Snapshot") {
                        MonoText(String(info.hash.prefix(12)), secondary: true)
                            .help(info.hash)
                    }
                    Divider()
                    SettingsRow("Format") { Text(info.format.rawValue.uppercased()).foregroundStyle(.secondary) }
                    Divider()
                    SettingsRow("History") {
                        Text(source.snapshots.count == 1 ? "1 snapshot" : "\(source.snapshots.count) snapshots")
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    SettingsRow("Fetched") {
                        Text(info.fetchedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                }
            }

            GroupedSection("Base URL") {
                // Fresh per collection, so a half-typed URL never carries over.
                BaseURLEditor().id(collection.id)
                    .padding(.vertical, DS.space2)
            }

            if source.remoteURL != nil {
                GroupedSection("Automatic Sync",
                               footer: "Checks the remote URL for a new version of the contract. Your customizations are reconciled, never discarded.") {
                    SettingsRow("Check for updates") {
                        Picker("Check for updates", selection: Binding(
                            get: { collection.pollIntervalMinutes ?? 0 },
                            set: { model.setPollInterval(collection.id, minutes: $0 == 0 ? nil : $0) }
                        )) {
                            Text("Manually").tag(0)
                            Text("Every 5 minutes").tag(5)
                            Text("Every 15 minutes").tag(15)
                            Text("Every hour").tag(60)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    if let last = collection.lastPolledAt {
                        Divider()
                        SettingsRow("Last checked") {
                            Text(last.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        if source == nil {
            Text("This collection has no OpenAPI source yet. One is created with its first request.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        GroupedSection("Danger Zone",
                       footer: "Deleting this collection also deletes its source: snapshots, Overlay customizations and remote configuration.") {
            SettingsRow("Delete this collection") {
                Button("Delete Collection…", role: .destructive) { confirmDelete = true }
            }
        }
    }

    @ViewBuilder private var exportTab: some View {
        if let source {
            let ownFormat = snapshotInfo?.format.rawValue.lowercased()
            GroupedSection("Export", footer: "Exports are written where you choose. Nothing in the collection changes.") {
                ExportRow(artifact: .effective, systemImage: "doc.badge.gearshape",
                          title: "Effective OpenAPI",
                          detail: "The provider's contract with your customizations applied: what requests in this collection are built from.",
                          sourceId: source.id)
                Divider()
                ExportRow(artifact: .original, systemImage: "doc",
                          title: "Original OpenAPI",
                          detail: ownFormat.map { "The provider's document as imported. As \($0.uppercased()) it's the original bytes; the other format is a conversion." }
                            ?? "The provider's document as imported.",
                          sourceId: source.id)
                Divider()
                ExportRow(artifact: .overlay, systemImage: "square.3.layers.3d",
                          title: "Overlay",
                          detail: model.overlay.actions.isEmpty
                            ? "Your customizations as an OpenAPI Overlay 1.2.0 document. There are none yet."
                            : "Your \(model.overlay.actions.count) customization(s) as an OpenAPI Overlay 1.2.0 document, to apply to the provider's contract elsewhere.",
                          sourceId: source.id)
            }
        } else {
            Text("This collection has no OpenAPI source yet, so there is nothing to export.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// Not scrolling: the editor's list fills the tab and scrolls itself.
    private var variablesTab: some View {
        VStack(alignment: .leading, spacing: DS.space3) {
            Text("Use {{name}} in URLs, headers, bodies and auth; type {{ to pick one. A value from the active environment overrides the collection's. Secrets are stored in the Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CollectionVariablesEditor(collectionId: collection.id)
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, DS.space5)
        .padding(.vertical, DS.space4)
        .frame(maxWidth: Self.contentWidth, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Export

private struct ExportRow: View {
    @Environment(\.accent) private var accent
    @Environment(AppModel.self) private var model
    let artifact: AppModel.ExportArtifact
    let systemImage: String
    let title: String
    let detail: String
    let sourceId: String

    var body: some View {
        HStack(alignment: .center, spacing: DS.space3) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: DS.space0) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.space3)
            Button("JSON") { model.exportArtifact(artifact, format: .json, sourceId: sourceId) }
            Button("YAML") { model.exportArtifact(artifact, format: .yaml, sourceId: sourceId) }
        }
        .padding(.vertical, DS.space3)
    }
}

// MARK: - Health

/// Four tiles: endpoints, customizations, problems, freshness.
private struct HealthSummary: View {
    @Environment(AppModel.self) private var model
    let collection: ClientData.Collection
    let source: SourceStore.SourceRecord?
    let snapshotInfo: SourceStore.SnapshotInfo?

    var body: some View {
        let report = model.applicationReport
        let orphaned = report?.orphanedActions.count ?? 0
        let failed = report?.failedActions.count ?? 0
        let problems = model.diagnosticCount
        let actions = model.overlay.actions.count
        HStack(alignment: .top, spacing: 0) {
            HealthTile(title: "Endpoints", systemImage: "point.3.connected.trianglepath.dotted",
                       value: "\(model.projection?.operations.count ?? 0)",
                       detail: "\(collection.items.requestCount) in the sidebar")
            Divider()
            HealthTile(title: "Customizations", systemImage: "pencil.and.outline",
                       value: "\(actions)",
                       detail: actions == 0 ? "Matches the provider" : "Overlay actions")
            Divider()
            Button {
                model.showDiagnostics = true
            } label: {
                HealthTile(title: "Problems", systemImage: problems == 0 ? "checkmark.seal" : "exclamationmark.triangle",
                           value: problems == 0 ? "None" : "\(problems)",
                           detail: problemDetail(orphaned: orphaned, failed: failed, problems: problems),
                           tint: problems == 0 ? .green : .orange)
            }
            .buttonStyle(.plain)
            .help("Show diagnostics")
            Divider()
            HealthTile(title: source?.remoteURL != nil ? "Last Sync" : "Imported", systemImage: "clock",
                       value: freshnessValue,
                       detail: freshnessDetail)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, DS.space3)
        .frame(maxWidth: .infinity)
        .groupedBox()
    }

    private func problemDetail(orphaned: Int, failed: Int, problems: Int) -> String {
        if problems == 0 { return "Everything applies" }
        var parts: [String] = []
        if orphaned > 0 { parts.append("\(orphaned) orphaned") }
        if failed > 0 { parts.append("\(failed) failed") }
        let other = problems - orphaned - failed
        if other > 0 { parts.append("\(other) in the contract") }
        return parts.joined(separator: " · ")
    }

    private var lastDate: Date? {
        if source?.remoteURL != nil { return collection.lastPolledAt ?? snapshotInfo?.fetchedAt }
        return snapshotInfo?.fetchedAt
    }

    private var freshnessValue: String {
        guard let date = lastDate else { return "—" }
        return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    private var freshnessDetail: String {
        guard source?.remoteURL != nil else { return source == nil ? "No source" : "Local document" }
        switch collection.pollIntervalMinutes {
        case nil: return "Manual sync"
        case 60?: return "Checks every hour"
        case let minutes?: return "Checks every \(minutes) min"
        }
    }
}

struct HealthTile: View {
    let title: String
    let systemImage: String
    let value: String
    let detail: String
    var tint: Color = .secondary

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space1) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(tint)
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, DS.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Endpoints

/// The requests of a collection or folder by top-level folder (one folder per
/// OpenAPI tag on import): counts per method, expandable to the list; a click
/// opens the request. In a folder, the requests directly in it come first.
struct EndpointsSummary: View {
    @Environment(AppModel.self) private var model
    let items: [ClientData.Collection.Item]
    let collectionId: String
    /// Set for a folder's overview: new requests go there, its own requests lead.
    var folderId: String? = nil
    @Binding var expanded: Set<String>
    @Binding var showAll: Bool

    /// The group holding the requests that sit directly at this level.
    static let looseGroupId = "__root__"

    /// Folders listed before "Show All": the sidebar holds the full tree, and each
    /// row costs about a millisecond on every collection switch.
    private static let collapsedLimit = 8

    private struct Group: Identifiable {
        var id: String
        var name: String
        var items: [ClientData.Collection.Item]
    }

    private var groups: [Group] {
        var result: [Group] = []
        var loose: [ClientData.Collection.Item] = []
        for item in items {
            if case .folder(let folder) = item {
                result.append(Group(id: folder.id, name: folder.name, items: Self.flatten(folder.items)))
            } else {
                loose.append(item)
            }
        }
        if !loose.isEmpty {
            if folderId != nil {
                result.insert(Group(id: Self.looseGroupId, name: result.isEmpty ? "Requests" : "In This Folder",
                                    items: loose), at: 0)
            } else {
                result.append(Group(id: Self.looseGroupId, name: result.isEmpty ? "Requests" : "Other Requests",
                                    items: loose))
            }
        }
        return result
    }

    private static func flatten(_ items: [ClientData.Collection.Item]) -> [ClientData.Collection.Item] {
        items.flatMap { item -> [ClientData.Collection.Item] in
            if case .folder(let folder) = item { return flatten(folder.items) }
            return [item]
        }
    }

    var body: some View {
        let groups = groups
        GroupedSection("Endpoints") {
            if groups.isEmpty {
                HStack {
                    Text("No requests yet.").foregroundStyle(.secondary)
                    Spacer()
                    Button("New Request") { model.beginNewRequest(collectionId: collectionId, folderId: folderId) }
                }
                .padding(.vertical, DS.space2)
            }
            let shown = showAll ? groups : Array(groups.prefix(Self.collapsedLimit))
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider() }
                groupRow(group)
                if expanded.contains(group.id) {
                    ForEach(group.items, id: \.id) { item in
                        Divider().padding(.leading, DS.space5)
                        EndpointRow(item: item, collectionId: collectionId)
                    }
                }
            }
            if groups.count > Self.collapsedLimit {
                Divider()
                Button(showAll ? "Show Fewer" : "Show All \(groups.count) Folders") { showAll.toggle() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .padding(.vertical, DS.space2)
            }
        }
    }

    private func groupRow(_ group: Group) -> some View {
        let isExpanded = expanded.contains(group.id)
        return Button {
            if isExpanded { expanded.remove(group.id) } else { expanded.insert(group.id) }
        } label: {
            HStack(spacing: DS.space2) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                Image(systemName: group.id == Self.looseGroupId ? "tray" : "folder")
                    .foregroundStyle(.secondary)
                Text(group.name).lineLimit(1)
                Spacer(minLength: DS.space2)
                MethodCounts(items: group.items)
                Text("\(group.items.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24, alignment: .trailing)
            }
            .padding(.vertical, DS.space2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(group.name), \(group.items.count) requests")
        .accessibilityHint(isExpanded ? "Collapse" : "Expand")
    }
}

private struct MethodCounts: View {
    let items: [ClientData.Collection.Item]

    var body: some View {
        let order = ["GET", "POST", "PUT", "PATCH", "DELETE"]
        var counts: [String: Int] = [:]
        for item in items {
            let method: String
            switch item {
            case .request(let ref): method = ref.method.uppercased()
            case .draft(let draft): method = draft.method.uppercased()
            case .folder: continue
            }
            counts[method, default: 0] += 1
        }
        let methods = order.filter { counts[$0] != nil } + counts.keys.filter { !order.contains($0) }.sorted()
        return HStack(spacing: DS.space1) {
            ForEach(methods, id: \.self) { method in
                Text("\(method) \(counts[method] ?? 0)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DS.methodColor(method))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .glassPill(DS.methodColor(method), opacity: 0.25)
            }
        }
    }
}

private struct EndpointRow: View {
    @Environment(AppModel.self) private var model
    let item: ClientData.Collection.Item
    let collectionId: String

    var body: some View {
        Button(action: open) {
            HStack(spacing: DS.space2) {
                Text(method)
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(DS.methodColor(method))
                    .frame(width: 52, alignment: .leading)
                Text(path)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let summary {
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: DS.space2)
                Image(systemName: "arrow.up.forward.app")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5)
            .padding(.leading, DS.space5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(method) \(path)")
    }

    private var method: String {
        switch item {
        case .request(let ref): return ref.method.uppercased()
        case .draft(let draft): return draft.method.uppercased()
        case .folder: return ""
        }
    }

    private var path: String {
        switch item {
        case .request(let ref): return ref.path
        case .draft(let draft): return draft.url
        case .folder(let folder): return folder.name
        }
    }

    private var summary: String? {
        switch item {
        case .request(let ref):
            return model.operation(method: ref.method, path: ref.path)?.summary ?? ref.displayName
        case .draft(let draft): return draft.name
        case .folder: return nil
        }
    }

    private func open() {
        switch item {
        case .request(let ref): model.openRequest(ref, collectionId: collectionId)
        case .draft(let draft): model.openDraft(draft.id, collectionId: collectionId)
        case .folder: break
        }
    }
}

// MARK: - Grouped layout

/// A titled, rounded group of rows, in the manner of a grouped macOS form.
struct GroupedSection<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            Text(title).sectionHeader()
            VStack(alignment: .leading, spacing: 0, content: content)
                .padding(.horizontal, DS.space3)
                .padding(.vertical, DS.space1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .groupedBox()
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A label on the left, its value or controls trailing, as in a grouped form row.
struct SettingsRow<Value: View>: View {
    let label: String
    @ViewBuilder let value: () -> Value

    init(_ label: String, @ViewBuilder value: @escaping () -> Value) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.space3) {
            Text(label)
            Spacer(minLength: DS.space3)
            HStack(spacing: DS.space2, content: value)
        }
        .padding(.vertical, DS.space2)
        .frame(minHeight: 28)
    }
}

/// Base-URL editing the OpenAPI way: the override is an Overlay customization of the
/// contract's `servers`, so it survives sync and appears in customized exports.
struct BaseURLEditor: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    private var isCustomized: Bool { model.isBaseURLCustomized }

    /// With its `{{variables}}` as written: showing (then saving) their values would
    /// put a secret one in the Overlay.
    private var current: String? {
        let raw = model.projection?.servers.first?["url"]?.stringValue
        return raw?.contains("{{") == true ? raw : model.effectiveServerURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            HStack(spacing: DS.space2) {
                VariableTextField("https://api.example.com/v1", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || draft == current)
                if isCustomized {
                    Button("Reset") {
                        model.resetBaseURL()
                        draft = current ?? ""
                    }
                    .help("Restore the provider's original servers")
                }
            }
            HStack(spacing: DS.space1) {
                Image(systemName: isCustomized ? "pencil.circle.fill" : "info.circle")
                Text(isCustomized
                     ? "Customized via Overlay — source untouched."
                     : "Relative URLs resolve against the source's remote URL.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .onAppear { draft = current ?? "" }
        .onChange(of: current) { _, new in draft = new ?? "" }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != current else { return }
        model.setBaseURL(trimmed)
        draft = current ?? draft
    }
}