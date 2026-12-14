import Foundation
import SwiftUI
import ContractKit

/// The app-side view model. All spec logic lives in ContractKit; this layer only
/// wires UI state to the engine and persists client data.
///
/// Product model: a **collection owns its source** (immutable snapshots + remote
/// URL + polling). Deleting a collection deletes its source. Each source has its
/// own Overlay, so customizations never leak between collections.
@MainActor
final class AppModel: ObservableObject {
    let store: WorkspaceStore

    // Derived contract state (for the selected collection's source)
    @Published var sources: [SourceStore.SourceRecord] = []
    @Published var selectedSourceId: String?
    @Published var overlay: OverlayDocument
    @Published var projection: ApiProjection?
    @Published var applicationReport: OverlayEngine.ApplicationReport?
    @Published var selectedOperationId: String?
    @Published var selectedDraftId: String?

    // Open-request tab bar
    @Published var openTabs: [RequestTab] = []
    @Published var activeTabId: String?
    @Published var dirtyDraftIds: Set<String> = []
    @Published var transientDrafts: [String: ClientData.DraftRequest] = [:]
    @Published var draftSaveRequestedId: String?
    @Published var pendingCloseAfterTransientSave: [String]?
    @Published var pendingClose: PendingClose?

    enum PendingClose: Equatable {
        case single(String)
        case others(String)
        case all
    }

    struct RequestTab: Identifiable, Equatable {
        enum Kind: Equatable {
            case operation(refId: String, sourceId: String, method: String, path: String)
            case draft(String)
        }
        let id: String
        let kind: Kind
        let collectionId: String
    }

    /// Key for per-request runtime state: the open reference, else the draft.
    var currentRequestKey: String? {
        if let draft = selectedDraftId { return "draft:\(draft)" }
        return selectedRequestId ?? selectedOperationId
    }

    var currentExecution: ExecutionResult? {
        guard let key = currentRequestKey else { return nil }
        return executionByRequest[key]
    }

    // Client data
    @Published var clientData: ClientData
    @Published var selectedCollectionId: String?

    // Runtime (never written into the contract or Overlay)
    @Published var runtimeByOperation: [String: RuntimeInputs] = [:]
    @Published var authByOperation: [String: AuthProfile] = [:]
    /// Executions are per request, so switching requests switches the response pane.
    @Published var executionByRequest: [String: ExecutionResult] = [:]
    @Published var isExecuting = false
    /// Identity of the open contract request (reference id) — runtime values and
    /// auth are per request, so duplicates behave independently.
    @Published var selectedRequestId: String?
    /// Last status per operation — shown as a dot in the sidebar.
    @Published var lastStatusByOperation: [String: Int] = [:]

    // UI state
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var syncReport: Reconciler.ReconciliationReport?
    @Published var isSyncing = false
    @Published var showDiagnostics = false
    @Published var showSyncReport = false

    private var pollTimer: Timer?

    private var allowsInsecureHTTP: Bool {
        UserDefaults.standard.object(forKey: "redline.allowInsecureHTTP") == nil
            || UserDefaults.standard.bool(forKey: "redline.allowInsecureHTTP")
    }

    private var allowsPrivateNetworks: Bool {
        UserDefaults.standard.object(forKey: "redline.allowPrivateNetworks") == nil
            || UserDefaults.standard.bool(forKey: "redline.allowPrivateNetworks")
    }

    private var remoteFetcher: RemoteFetcher {
        var policy = RemoteFetcher.Policy()
        policy.allowInsecureHTTP = allowsInsecureHTTP
        policy.allowPrivateNetworks = allowsPrivateNetworks
        return RemoteFetcher(policy: policy)
    }

    init() throws {
        WorkspaceStore.migrateLegacyWorkspaceIfNeeded()
        let root = WorkspaceStore.defaultRoot().appendingPathComponent("Default", isDirectory: true)
        self.store = try WorkspaceStore(directory: root)
        store.migrateLegacyOverlayIfNeeded()
        self.overlay = OverlayDocument.empty(title: "Collection customizations")
        self.clientData = (try? store.loadClientData()) ?? ClientData()
        self.sources = (try? store.sources.listSources()) ?? []
        migrateSourceCollectionLinks()
        if let first = clientData.collections.first {
            selectCollection(first.id)
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pollDueCollections() }
        }
        let pollOnLaunch = UserDefaults.standard.object(forKey: "redline.pollOnLaunch") == nil
            || UserDefaults.standard.bool(forKey: "redline.pollOnLaunch")
        if pollOnLaunch {
            Task { await pollDueCollections() }
        }
    }

    deinit {
        pollTimer?.invalidate()
    }

    /// Legacy workspaces had standalone sources and collections without links.
    /// Link them (by name where possible), and give any unowned source a collection.
    private func migrateSourceCollectionLinks() {
        var linked = Set(clientData.collections.compactMap(\.sourceId))
        for i in clientData.collections.indices where clientData.collections[i].sourceId == nil {
            let name = clientData.collections[i].name
            let match = sources.first { !linked.contains($0.id) && $0.displayName == name }
                ?? sources.first { !linked.contains($0.id) }
            if let match {
                clientData.collections[i].sourceId = match.id
                linked.insert(match.id)
            }
        }
        for source in sources where !linked.contains(source.id) {
            let id = createCollectionForImport(source)
            linked.insert(source.id)
            _ = id
        }
        saveClientData()
    }

    // MARK: Selection

    var currentCollection: ClientData.Collection? {
        clientData.collections.first { $0.id == selectedCollectionId }
    }

    var currentSource: SourceStore.SourceRecord? {
        sources.first { $0.id == selectedSourceId }
    }

    var selectedOperation: ApiOperation? {
        projection?.operations.first { $0.id == selectedOperationId }
    }

    func selectCollection(_ id: String) {
        selectedCollectionId = id
        selectedOperationId = nil
        selectedDraftId = nil
        selectedRequestId = nil
        activeTabId = nil
        let sourceId = currentCollection?.sourceId
        selectedSourceId = sourceId
        overlay = sourceId.flatMap { try? store.loadOverlay(sourceId: $0) }
            ?? OverlayDocument.empty(title: "Collection customizations")
        refreshEffective()
    }

    // MARK: Derived pipeline: snapshot + overlay → effective → projection

    func refreshEffective() {
        guard let sourceId = selectedSourceId else {
            projection = nil
            applicationReport = nil
            return
        }
        do {
            let (document, report) = try store.effectiveDocument(sourceId: sourceId, overlay: overlay)
            applicationReport = report
            projection = try Projector.project(document)
            if let selected = selectedOperationId,
               !(projection?.operations.contains { $0.id == selected } ?? false) {
                selectedOperationId = nil
            }
        } catch {
            projection = nil
            errorMessage = "Could not build effective document: \(error)"
        }
    }

    // MARK: Import (every import creates a dedicated collection owning the source)

    func importFile(url: URL) {
        do {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let record = try store.sources.addSource(displayName: url.deletingPathExtension().lastPathComponent, data: data)
            sources = try store.sources.listSources()
            let collectionId = createCollectionForImport(record)
            selectCollection(collectionId)
            statusMessage = "Imported \(record.displayName) into a new collection"
        } catch {
            errorMessage = "Import failed: \(error)"
        }
    }

    /// Paste mode: import raw JSON/YAML text. Validated before storage; the exact
    /// pasted bytes become the immutable snapshot (losslessness, brief §4).
    @discardableResult
    func importPastedText(_ text: String, displayName: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Nothing to import — paste an OpenAPI document first"
            return false
        }
        let data = Data(trimmed.utf8)
        do {
            let value: JSONValue
            switch SourceStore.Format.detect(from: data) {
            case .json: value = try JSONValue.parse(data)
            case .yaml: value = try YAMLBridge.parse(trimmed)
            }
            guard let version = value["openapi"]?.stringValue, version.hasPrefix("3.") else {
                errorMessage = "Document parsed, but has no OpenAPI 3.x 'openapi' version field"
                return false
            }
            let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (value["info"]?["title"]?.stringValue ?? "Pasted API")
                : displayName
            let record = try store.sources.addSource(displayName: name, data: data)
            sources = try store.sources.listSources()
            let collectionId = createCollectionForImport(record)
            selectCollection(collectionId)
            statusMessage = "Imported \(record.displayName) from pasted text into a new collection"
            return true
        } catch {
            errorMessage = "Could not parse pasted document: \(error)"
            return false
        }
    }

    func importURL(_ urlString: String) async {
        do {
            let fetcher = remoteFetcher
            guard case .updated(let data, let etag, let lastModified) =
                    try await fetcher.fetch(urlString: urlString, etag: nil, lastModified: nil) else {
                errorMessage = "Unexpected 304 for a first import"
                return
            }
            let name = URL(string: urlString)?.host ?? urlString
            let record = try store.sources.addSource(displayName: name, data: data, remoteURL: urlString,
                                                     etag: etag, lastModified: lastModified, origin: .remote)
            sources = try store.sources.listSources()
            let collectionId = createCollectionForImport(record)
            selectCollection(collectionId)
            statusMessage = "Imported \(record.displayName) from remote into a new collection"
        } catch {
            errorMessage = "Remote import failed: \(error)"
        }
    }

    /// OpenAPI tags become folders; operations land in their first tag's folder,
    /// untagged ones at the collection root. Requests are references — the contract
    /// is never duplicated. Returns the new collection's id.
    @discardableResult
    private func createCollectionForImport(_ record: SourceStore.SourceRecord) -> String {
        var title = record.displayName
        var rootItems: [ClientData.Collection.Item] = []
        var tagFolders: [String: [ClientData.Collection.Item]] = [:]
        var tagOrder: [String] = []

        if let value = try? store.sources.snapshotValue(sourceId: record.id, hash: record.currentSnapshot),
           let projection = try? Projector.project(value) {
            title = projection.title.isEmpty ? record.displayName : projection.title
            for op in projection.operations {
                let ref = ClientData.RequestReference(
                    sourceId: record.id, method: op.method, path: op.path,
                    operationId: op.operationId, displayName: op.summary
                )
                if let tag = op.tags.first {
                    if tagFolders[tag] == nil { tagOrder.append(tag) }
                    tagFolders[tag, default: []].append(.request(ref))
                } else {
                    rootItems.append(.request(ref))
                }
            }
        }

        var items: [ClientData.Collection.Item] = tagOrder.map { tag in
            .folder(ClientData.Collection(name: tag, items: tagFolders[tag] ?? []))
        }
        items.append(contentsOf: rootItems)
        let collection = ClientData.Collection(name: title, items: items, sourceId: record.id)
        clientData.collections.append(collection)
        saveClientData()
        return collection.id
    }

    // MARK: Overlay-backed editing (per-collection; brief §7/§8)

    private func commitOverlayEdit(_ mutate: (inout OverlayAuthor) -> Void) {
        guard let sourceId = selectedSourceId else {
            errorMessage = "Select a collection with a source first"
            return
        }
        commitOverlayEdit(sourceId: sourceId, mutate)
    }

    /// Source-scoped commit so saves work for any collection, not just the open one.
    private func commitOverlayEdit(sourceId: String, _ mutate: (inout OverlayAuthor) -> Void) {
        var author = OverlayAuthor(document: (try? store.loadOverlay(sourceId: sourceId))
                                   ?? OverlayDocument.empty(title: "Collection customizations"))
        mutate(&author)
        do {
            try store.saveOverlay(author.document, sourceId: sourceId)
            if sourceId == selectedSourceId {
                overlay = author.document
                refreshEffective()
            }
        } catch {
            errorMessage = "Could not save customization: \(error)"
        }
    }

    /// The operation a request reference points at, projected from its own source.
    func operation(forRefId refId: String) -> ApiOperation? {
        for collection in clientData.collections {
            if let ref = Self.findReferenceById(refId, in: collection.items) {
                guard let (doc, _) = try? store.effectiveDocument(sourceId: ref.sourceId),
                      let projection = try? Projector.project(doc) else { return nil }
                return projection.operations.first {
                    $0.method == ref.method.uppercased() && $0.path == ref.path
                }
            }
        }
        return nil
    }

    func setOperationDescription(_ op: ApiOperation, _ text: String) {
        commitOverlayEdit { author in
            let target = OverlayAuthor.operationTarget(method: op.method, path: op.path)
            author.setUpdate(target: target, value: ["description": .string(text)],
                             description: "Edited description of \(op.id)")
        }
    }

    func setOperationSummary(_ op: ApiOperation, _ text: String) {
        commitOverlayEdit { author in
            let target = OverlayAuthor.operationTarget(method: op.method, path: op.path)
            author.setUpdate(target: target, value: ["summary": .string(text)],
                             description: "Edited summary of \(op.id)")
        }
    }

    func setParameterExample(_ op: ApiOperation, parameter: ApiParameter, example: String) {
        commitOverlayEdit { author in
            let target = OverlayAuthor.parameterTarget(method: op.method, path: op.path,
                                                       parameterName: parameter.name, location: parameter.location)
            author.setUpdate(target: target, value: ["example": .string(example)],
                             description: "Example for \(parameter.id) of \(op.id)")
        }
    }

    func setRequestBodyExample(_ op: ApiOperation, mediaType: String, exampleText: String) {
        guard let exampleValue = try? JSONValue.parse(exampleText) else {
            errorMessage = "Example must be valid JSON"
            return
        }
        commitOverlayEdit { author in
            let target = OverlayAuthor.operationTarget(method: op.method, path: op.path)
                + "['requestBody']['content']['\(mediaType)']"
            author.setUpdate(target: target, value: ["example": exampleValue],
                             description: "Body example for \(op.id)")
        }
    }

    func resetCustomization(target: String) {
        commitOverlayEdit { author in author.clearCustomizations(target: target) }
    }

    /// Restore an operation to the provider's original: drop every Overlay action
    /// under its target (description, summary, parameter examples, body) and any
    /// unsaved in-app edits for the open request.
    /// Remove a workspace-created path/method from the Overlay's $.paths merge action
    /// (used when retargeting away from a created operation, so it moves rather than
    /// leaving a dead entry). Source operations are never touched.
    func pruneCreatedOperation(sourceId: String, method: String, path: String) {
        commitOverlayEdit(sourceId: sourceId) { author in
            guard let i = author.document.actions.firstIndex(where: { $0.target == "$.paths" }),
                  var paths = author.document.actions[i].update?.objectValue,
                  var pathItem = paths[path]?.objectValue else { return }
            pathItem.remove(method.lowercased())
            if pathItem.isEmpty { paths.remove(path) } else { paths.set(path, .object(pathItem)) }
            if paths.isEmpty { author.document.actions.remove(at: i) }
            else { author.document.actions[i].update = .object(paths) }
        }
    }

    /// True when the operation exists only via the Overlay (the provider source has no
    /// such method+path). This is the "not belonging to the main OpenAPI" case.
    func isCreatedOperation(_ op: ApiOperation, sourceId: String) -> Bool {
        let hash = sources.first(where: { $0.id == sourceId })?.currentSnapshot ?? ""
        guard let source = try? store.sources.snapshotValue(sourceId: sourceId, hash: hash) else { return true }
        return source.value(atKeyPath: ["paths", op.path, op.method.lowercased()]) == nil
    }

    func resetOperationCustomizations(_ op: ApiOperation, requestKey: String?) {
        let target = OverlayAuthor.operationTarget(method: op.method, path: op.path)
        commitOverlayEdit { author in
            author.document.actions.removeAll { $0.target.hasPrefix(target) }
            // Workspace-created operations live in a $.paths merge action: prune just
            // this path/method from it so Restore also removes created requests.
            if let i = author.document.actions.firstIndex(where: { $0.target == "$.paths" }),
               var paths = author.document.actions[i].update?.objectValue,
               var pathItem = paths[op.path]?.objectValue {
                pathItem.remove(op.method.lowercased())
                if pathItem.isEmpty {
                    paths.remove(op.path)
                } else {
                    paths.set(op.path, .object(pathItem))
                }
                if paths.isEmpty {
                    author.document.actions.remove(at: i)
                } else {
                    author.document.actions[i].update = .object(paths)
                }
            }
        }
        if let requestKey { discardEdits(for: requestKey) }
        statusMessage = "Restored the provider's original operation"
    }

    // MARK: Base URL (servers) — customized the OpenAPI way, via Overlay

    /// The effective first server URL, resolved for display (relative servers
    /// resolve against the source's remote URL).
    var effectiveServerURL: String? {
        guard let raw = projection?.servers.first?["url"]?.stringValue else { return nil }
        return RequestBuilder.resolveServerURL(raw, variables: activeVariables,
                                               relativeTo: currentSource?.remoteURL) ?? raw
    }

    /// Persist a base-URL override as an Overlay customization of `servers` —
    /// it survives sync, appears in customized exports, and never touches the source.
    func setBaseURL(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        commitOverlayEdit { author in
            if projection?.servers.isEmpty == false {
                author.setUpdate(target: "$.servers[0].url", value: .string(trimmed),
                                 description: "Base URL override")
            } else {
                author.setUpdate(target: "$", value: ["servers": .array([["url": .string(trimmed)]])],
                                 description: "Base URL override (added servers)")
            }
        }
    }

    /// Remove base-URL customizations, restoring the provider's servers.
    func resetBaseURL() {
        commitOverlayEdit { author in
            author.clearCustomizations(target: "$.servers[0].url")
            author.clearCustomizations(target: "$.servers")
            // If servers were added via a root update, drop just that key.
            if let i = author.document.actions.firstIndex(where: { $0.target == "$" }),
               var update = author.document.actions[i].update?.objectValue {
                update.remove("servers")
                if update.isEmpty {
                    author.document.actions.remove(at: i)
                } else {
                    author.document.actions[i].update = .object(update)
                }
            }
        }
    }

    // MARK: In-app edits (third layer: source → Overlay → edits until saved)

    /// Unsaved, in-memory edits for one request. Nothing touches the Overlay until
    /// the user saves (⌘S / Save). Parameter values save as `example` in the Overlay.
    struct RequestEdits: Equatable {
        /// key: "<in>:<name>"
        var parameterValues: [String: String] = [:]
        var addedQuery: [String: String] = [:]
        var addedHeaders: [String: String] = [:]
        var description: String?
        var summary: String?
        var body: String?
        /// Full-URL edit. Saving retargets/creates the operation via the Overlay;
        /// blocked when it collides with another existing operation.
        var url: String?
        /// HTTP method edit (same retarget rules as the URL).
        var method: String?
        /// Which request-body media type the body edit targets.
        var bodyMediaType: String?
    }

    /// Decompose an edited URL into contract path + query + server. The server's base
    /// path (e.g. /api/v3) belongs to the server, NOT the contract path — stripping it
    /// avoids doubled-prefix paths (404) when saving.
    func urlTarget(for op: ApiOperation, url: String) -> (path: String, query: [String: String], server: String?)? {
        guard let comps = URLComponents(string: url) else { return nil }
        let basePath = URLComponents(string: effectiveServerURL ?? "")?.path ?? ""
        var path = comps.path.isEmpty ? "/" : comps.path
        var serverBase = ""
        if !basePath.isEmpty, path.hasPrefix(basePath) {
            serverBase = basePath
            path = String(path.dropFirst(basePath.count))
            if path.isEmpty { path = "/" }
        }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
        var server: String? = nil
        if let scheme = comps.scheme, let host = comps.host {
            server = scheme + "://" + host + (comps.port.map { ":\($0)" } ?? "") + serverBase
        }
        return (path, query, server)
    }

    /// Conflict ONLY when the target is another workspace-created operation (not in the
    /// provider source). Editing against a provider operation is always allowed.
    func urlWorkspaceConflict(for op: ApiOperation, url: String, method: String? = nil) -> ApiOperation? {
        let path = url.isEmpty ? op.path : (urlTarget(for: op, url: url)?.path ?? op.path)
        return workspaceConflict(atMethod: method ?? op.method, atPath: path, excluding: op.id)
    }

    func workspaceConflict(atMethod method: String, atPath path: String, excluding id: String) -> ApiOperation? {
        guard let existing = projection?.operations.first(where: {
            $0.method == method && $0.path == path && $0.id != id
        }) else { return nil }
        let sourceId = selectedSourceId ?? ""
        guard isCreatedOperation(existing, sourceId: sourceId) else { return nil }
        return existing
    }

    @Published var pendingEdits: [String: RequestEdits] = [:]

    func edits(for key: String) -> RequestEdits {
        pendingEdits[key] ?? RequestEdits()
    }

    func mutateEdits(for key: String, _ mutate: (inout RequestEdits) -> Void) {
        var e = edits(for: key)
        mutate(&e)
        if e == RequestEdits() {
            pendingEdits.removeValue(forKey: key)
        } else {
            pendingEdits[key] = e
        }
    }

    func isDirty(_ key: String) -> Bool {
        pendingEdits[key] != nil || dirtyDraftIds.contains(key)
    }

    var activeIsDirty: Bool {
        guard let key = currentRequestKey else { return false }
        return isDirty(key)
    }

    var activeURLConflict: Bool {
        guard let op = selectedOperation else { return false }
        let e = edits(for: currentRequestKey ?? op.id)
        guard let url = e.url else { return false }
        return urlWorkspaceConflict(for: op, url: url, method: e.method) != nil
    }

    func discardEdits(for key: String) {
        pendingEdits.removeValue(forKey: key)
        dirtyDraftIds.remove(key)
    }

    /// Save one request's edits into the Overlay. URL/method changes can create, re-target,
    /// or rename an operation. Conflict is detected ONLY when both source and target are
    /// workspace-created; editing against a provider operation is always allowed (you're
    /// editing your own overlay copy). On conflict: warn and offer "Open request".
    func saveRequest(key: String, operation: ApiOperation?) {
        if key.hasPrefix("draft:") {
            saveDraft(String(key.dropFirst(6)))
            return
        }
        guard var op = operation, let e = pendingEdits[key] else { return }
        let sourceId = clientData.collections.lazy
            .compactMap { Self.findReferenceById(key, in: $0.items) }.first?.sourceId
            ?? selectedSourceId ?? ""

        // ---- Phase 1: decompose the URL edit (server/query → runtime; path/method → retarget) ----
        let urlParts = e.url.flatMap { urlTarget(for: op, url: $0) }
        let targetMethod = e.method ?? op.method
        let targetPath = urlParts?.path ?? op.path
        if let query = urlParts?.query, !query.isEmpty {
            updateRuntime(for: op) { $0.queryParameters.merge(query) { _, new in new } }
        }
        if let server = urlParts?.server, server != effectiveServerURL {
            updateRuntime(for: op) { $0.serverURL = server }
        }

        // ---- Phase 2: method/path change → move the request ----
        // Rules: editing a workspace-created op is free; editing against a provider op is
        // free (you edit your own overlay copy). Conflict ONLY when the target is another
        // workspace-created op. Moving prunes the old overlay footprint and writes the new.
        if targetMethod != op.method || targetPath != op.path {
            let oldMethod = op.method
            let oldPath = op.path
            let oldWasCreated = isCreatedOperation(op, sourceId: sourceId)
            let srcHash = sources.first(where: { $0.id == sourceId })?.currentSnapshot ?? ""
            let sourceValue = try? store.sources.snapshotValue(sourceId: sourceId, hash: srcHash)
            let targetInSource = sourceValue?.value(atKeyPath: ["paths", targetPath, targetMethod.lowercased()]) != nil

            if let conflict = workspaceConflict(atMethod: targetMethod, atPath: targetPath, excluding: op.id) {
                statusMessage = "Conflicts with \(conflict.id) — open it instead"
                return
            }

            // Target not in the provider source → create it in the Overlay (carry current op).
            if !targetInSource {
                commitOverlayEdit(sourceId: sourceId) { author in
                    var copy = op.raw.objectValue ?? JSONObject()
                    copy.set("operationId", .string("redline-\(UUID().uuidString.prefix(8))"))
                    copy.set("x-redline-created", .bool(true))
                    author.setUpdate(target: "$.paths", value: .object(JSONObject([
                        (targetPath, .object(JSONObject([(targetMethod.lowercased(), .object(copy))]))),
                    ])), description: "Moved \(op.id) → \(targetMethod) \(targetPath)")
                }
            }

            // Re-attach the request reference to the target.
            for ci in clientData.collections.indices {
                clientData.collections[ci].items = Self.retargeting(key, in: clientData.collections[ci].items,
                                                                   toPath: targetPath, toMethod: targetMethod)
            }
            saveClientData()

            // Prune the OLD overlay footprint (edits carry forward via Phase 3).
            if oldWasCreated {
                pruneCreatedOperation(sourceId: sourceId, method: oldMethod, path: oldPath)
            } else {
                commitOverlayEdit(sourceId: sourceId) { author in
                    let oldTarget = OverlayAuthor.operationTarget(method: oldMethod, path: oldPath)
                    author.document.actions.removeAll { $0.target.hasPrefix(oldTarget) }
                }
            }

            refreshEffective()
            if let updated = projection?.operations.first(where: { $0.method == targetMethod && $0.path == targetPath }) {
                op = updated
            }
            selectedOperationId = op.id
        }

        // ---- Phase 3: params, desc, summary, body ----
        let target = OverlayAuthor.operationTarget(method: op.method, path: op.path)
        commitOverlayEdit(sourceId: sourceId) { author in
            var update = JSONObject()
            if let description = e.description { update.set("description", .string(description)) }
            if let summary = e.summary { update.set("summary", .string(summary)) }
            if !update.isEmpty {
                author.setUpdate(target: target, value: .object(update), description: "Edited \(op.id)")
            }
            for (paramKey, value) in e.parameterValues {
                let parts = paramKey.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let paramTarget = OverlayAuthor.parameterTarget(method: op.method, path: op.path,
                                                                parameterName: parts[1], location: parts[0])
                if value.isEmpty {
                    // Clearing restores the provider's example.
                    if let i = author.document.actions.firstIndex(where: { $0.target == paramTarget }),
                       var upd = author.document.actions[i].update?.objectValue {
                        upd.remove("example")
                        if upd.isEmpty { author.document.actions.remove(at: i) }
                        else { author.document.actions[i].update = .object(upd) }
                    }
                } else {
                    author.setUpdate(target: paramTarget, value: ["example": .string(value)],
                                     description: "Example for \(paramKey) of \(op.id)")
                }
            }
            // New query/header parameters append via Overlay array concatenation.
            if !e.addedQuery.isEmpty {
                let params: [JSONValue] = e.addedQuery.sorted { $0.key < $1.key }.map { name, value in
                    ["name": .string(name), "in": "query", "schema": ["type": "string"], "example": .string(value)]
                }
                author.setUpdate(target: target + ".parameters", value: .array(params),
                                 description: "Added query parameters to \(op.id)")
            }
            if !e.addedHeaders.isEmpty {
                let params: [JSONValue] = e.addedHeaders.sorted { $0.key < $1.key }.map { name, value in
                    ["name": .string(name), "in": "header", "schema": ["type": "string"], "example": .string(value)]
                }
                author.setUpdate(target: target + ".parameters", value: .array(params),
                                 description: "Added header parameters to \(op.id)")
            }
            if let body = e.body {
                let media = e.bodyMediaType ?? op.requestBody?.content.first?.mediaType ?? "application/json"
                let exampleValue = (try? JSONValue.parse(body)) ?? .string(body)
                author.setUpdate(target: target + "['requestBody']['content']['\(media)']",
                                 value: ["example": exampleValue], description: "Body example for \(op.id)")
            }
        }
        pendingEdits.removeValue(forKey: key)
        statusMessage = "Saved to Overlay"
    }

    func saveActiveRequest() {
        guard let key = currentRequestKey else { return }
        saveRequest(key: key, operation: selectedOperation)
    }

    // MARK: Runtime & execution (session-only: undeclared path vars, server override)

    func runtime(for op: ApiOperation) -> RuntimeInputs {
        runtimeByOperation[op.id] ?? RuntimeInputs()
    }

    func updateRuntime(for op: ApiOperation, _ mutate: (inout RuntimeInputs) -> Void) {
        var inputs = runtime(for: op)
        mutate(&inputs)
        runtimeByOperation[op.id] = inputs
    }

    func auth(for op: ApiOperation) -> AuthProfile {
        auth(forKey: op.id)
    }

    func setAuth(for op: ApiOperation, _ auth: AuthProfile) {
        setAuth(forKey: op.id, auth)
    }

    func auth(forKey key: String) -> AuthProfile {
        authByOperation[key] ?? .none
    }

    func setAuth(forKey key: String, _ auth: AuthProfile) {
        authByOperation[key] = auth
    }

    var activeEnvironmentVariables: [String: String] {
        guard let id = clientData.activeEnvironmentId,
              let env = clientData.environments.first(where: { $0.id == id }) else { return [:] }
        var vars = env.variables
        for name in env.secretVariableNames {
            if let secret = KeychainStore.read(account: "\(env.id).\(name)") { vars[name] = secret }
        }
        return vars
    }

    /// Collection variables (including Keychain-backed secrets).
    func collectionVariables(_ collectionId: String) -> [String: String] {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }) else { return [:] }
        var vars = collection.variables
        for name in collection.secretVariableNames {
            if let secret = KeychainStore.read(account: "collection.\(collectionId).\(name)") { vars[name] = secret }
        }
        return vars
    }

    /// Postman-like precedence: collection < environment. Runtime values are merged
    /// on top of this at send time.
    var activeVariables: [String: String] {
        var vars = selectedCollectionId.map(collectionVariables) ?? [:]
        vars.merge(activeEnvironmentVariables) { _, environment in environment }
        return vars
    }

    func setCollectionVariable(_ collectionId: String, name: String, value: String, secret: Bool) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        if secret {
            KeychainStore.save(value, account: "collection.\(collectionId).\(name)")
            clientData.collections[i].variables.removeValue(forKey: name)
            if !clientData.collections[i].secretVariableNames.contains(name) {
                clientData.collections[i].secretVariableNames.append(name)
            }
        } else {
            KeychainStore.delete(account: "collection.\(collectionId).\(name)")
            clientData.collections[i].secretVariableNames.removeAll { $0 == name }
            clientData.collections[i].variables[name] = value
        }
        saveClientData()
    }

    func removeCollectionVariable(_ collectionId: String, name: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        KeychainStore.delete(account: "collection.\(collectionId).\(name)")
        clientData.collections[i].variables.removeValue(forKey: name)
        clientData.collections[i].secretVariableNames.removeAll { $0 == name }
        saveClientData()
    }

    func sendSelected() {
        guard let op = selectedOperation else { return }
        send(op)
    }

    /// Session runtime values + unsaved edits (edits win for declared parameters).
    func effectiveInputs(for op: ApiOperation) -> RuntimeInputs {
        var inputs = runtime(for: op)
        let e = edits(for: currentRequestKey ?? op.id)
        for (paramKey, value) in e.parameterValues {
            let parts = paramKey.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, !value.isEmpty else { continue }
            switch parts[0] {
            case "path": inputs.pathParameters[parts[1]] = value
            case "query": inputs.queryParameters[parts[1]] = value
            case "header": inputs.headers[parts[1]] = value
            default: break
            }
        }
        for (name, value) in e.addedQuery { inputs.queryParameters[name] = value }
        for (name, value) in e.addedHeaders { inputs.headers[name] = value }
        let media = e.bodyMediaType ?? op.requestBody?.content.first?.mediaType
        if let body = e.body {
            inputs.body = body
        } else if inputs.body == nil {
            let mediaValue = op.requestBody?.content.first(where: { $0.mediaType == media })?.value
            if let example = mediaValue?["example"] {
                inputs.body = example.serialized()
            } else if let schema = mediaValue?["schema"] {
                inputs.body = SchemaExample.generate(schema).serialized()
            }
        }
        if let media { inputs.contentType = media }
        inputs.variables = activeVariables.merging(inputs.variables) { _, runtime in runtime }
        inputs.sourceRetrievalURL = currentSource?.remoteURL
        return inputs
    }

    func send(_ op: ApiOperation) {
        isExecuting = true
        let key = currentRequestKey ?? op.id
        let inputs = effectiveInputs(for: op)
        let authProfile = auth(for: op)
        Task {
            do {
                let request: URLRequest
                if let editedURL = self.edits(for: key).url,
                   let comps = URLComponents(string: RequestBuilder.substitute(editedURL, variables: inputs.variables)),
                   let url = comps.url {
                    var r = URLRequest(url: url, timeoutInterval: 60)
                    r.httpMethod = op.method
                    for (name, value) in inputs.headers { r.setValue(value, forHTTPHeaderField: name) }
                    if let body = inputs.body { r.httpBody = Data(body.utf8) }
                    switch authProfile {
                    case .none: break
                    case .bearer(let token): r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    case .basic(let u, let p):
                        r.setValue("Basic \(Data("\(u):\(p)".utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
                    case .apiKey(let header, let value): r.setValue(value, forHTTPHeaderField: header)
                    }
                    request = r
                } else {
                    request = try RequestBuilder.build(operation: op, inputs: inputs, auth: authProfile)
                }
                var finalRequest = request
                finalRequest.httpMethod = self.edits(for: key).method ?? op.method
                let result = await RequestExecutor.execute(finalRequest, allowInsecureHTTP: allowsInsecureHTTP)
                self.executionByRequest[key] = result
                self.lastStatusByOperation[op.id] = result.statusCode
            } catch {
                self.executionByRequest[key] = ExecutionResult(statusCode: 0, headers: [], body: Data(),
                                                               duration: 0, url: "", error: String(describing: error))
                self.lastStatusByOperation[op.id] = 0
            }
            self.isExecuting = false
        }
    }

    /// Lenient live preview of the URL that Send will produce (unresolved path
    /// tokens stay visible instead of throwing).
    func previewURL(for op: ApiOperation, includeURLEdit: Bool = true) -> String {
        if includeURLEdit, let edited = edits(for: currentRequestKey ?? op.id).url {
            return RequestBuilder.substitute(edited, variables: activeVariables)
        }
        let inputs = effectiveInputs(for: op)
        let serverRaw = inputs.serverURL ?? op.servers.first?["url"]?.stringValue ?? ""
        var base = RequestBuilder.resolveServerURL(serverRaw, variables: inputs.variables,
                                                  relativeTo: inputs.sourceRetrievalURL) ?? serverRaw
        while base.hasSuffix("/") { base.removeLast() }

        func scalar(_ v: JSONValue?) -> String? {
            switch v {
            case .string(let s): return s
            case .number(let n): return n
            case .bool(let b): return b ? "true" : "false"
            default: return nil
            }
        }

        var path = op.path
        for param in op.parameters where param.location == "path" {
            if let value = inputs.pathParameters[param.name] ?? scalar(param.example)
                ?? scalar(param.schema?["default"]) ?? inputs.variables[param.name] {
                let substituted = RequestBuilder.substitute(value, variables: inputs.variables)
                let encoded = substituted.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? substituted
                path = path.replacingOccurrences(of: "{\(param.name)}", with: encoded)
                path = PathSyntax.replacingColonParameter(param.name, with: encoded, in: path)
            }
        }
        path = RequestBuilder.substitute(path, variables: inputs.variables)

        var query: [String] = []
        var handled = Set<String>()
        for (name, raw) in inputs.queryParameters.sorted(by: { $0.key < $1.key }) where !raw.isEmpty {
            query.append("\(name)=\(RequestBuilder.substitute(raw, variables: inputs.variables))")
            handled.insert(name)
        }
        for param in op.parameters where param.location == "query" && !handled.contains(param.name) {
            if let example = scalar(param.example) ?? scalar(param.schema?["default"]), !example.isEmpty {
                query.append("\(param.name)=\(RequestBuilder.substitute(example, variables: inputs.variables))")
            }
        }
        return base + path + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
    }

    // MARK: Sync & polling (source is a collection attribute)

    func syncCurrentSource() async {
        guard let id = selectedCollectionId else {
            errorMessage = "Select a collection first"
            return
        }
        await syncCollection(id, interactive: true)
    }

    func syncCollection(_ collectionId: String, interactive: Bool) async {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }),
              let sourceId = collection.sourceId,
              let source = sources.first(where: { $0.id == sourceId }),
              let urlString = source.remoteURL else {
            if interactive { errorMessage = "This collection has no remote source to sync" }
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let oldInfo = try store.sources.currentSnapshotInfo(source.id)
            let oldSource = try store.sources.snapshotValue(sourceId: source.id, hash: oldInfo.hash)
            let fetcher = remoteFetcher
            let result = try await fetcher.fetch(urlString: urlString, etag: oldInfo.etag, lastModified: oldInfo.lastModified)

            if let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) {
                clientData.collections[i].lastPolledAt = Date()
                saveClientData()
            }

            switch result {
            case .notModified:
                if interactive { statusMessage = "\(collection.name): remote unchanged (304)" }
            case .updated(let data, let etag, let lastModified):
                let (snapshot, isNew) = try store.sources.addSnapshot(sourceId: source.id, data: data,
                                                                      etag: etag, lastModified: lastModified)
                sources = try store.sources.listSources()
                if isNew {
                    let newSource = try store.sources.snapshotValue(sourceId: source.id, hash: snapshot.hash)
                    let sourceOverlay = collectionId == selectedCollectionId
                        ? overlay
                        : ((try? store.loadOverlay(sourceId: source.id)) ?? overlay)
                    let report = Reconciler.reconcile(overlay: sourceOverlay, oldSource: oldSource, newSource: newSource)
                    // Surface the report when the user asked, or when customizations
                    // need attention — never silently discard (brief §9).
                    if interactive || !report.orphaned.isEmpty || !report.changed.isEmpty {
                        syncReport = report
                        showSyncReport = true
                    }
                    if collectionId == selectedCollectionId { refreshEffective() }
                    statusMessage = "\(collection.name): new snapshot stored; customizations reconciled"
                } else if interactive {
                    statusMessage = "\(collection.name): remote content identical to current snapshot"
                }
            }
        } catch {
            if interactive {
                errorMessage = "Sync failed: \(error)"
            } else {
                statusMessage = "Polling \(collection.name) failed: \(error)"
            }
        }
    }

    func setPollInterval(_ collectionId: String, minutes: Int?) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        clientData.collections[i].pollIntervalMinutes = minutes
        saveClientData()
        statusMessage = minutes.map { "\(clientData.collections[i].name): polling every \($0) min" }
            ?? "\(clientData.collections[i].name): polling off"
    }

    private func pollDueCollections() async {
        guard !isSyncing else { return }
        let now = Date()
        for collection in clientData.collections {
            guard let interval = collection.pollIntervalMinutes, interval > 0,
                  collection.sourceId != nil else { continue }
            let last = collection.lastPolledAt ?? .distantPast
            if now.timeIntervalSince(last) >= Double(interval * 60) {
                await syncCollection(collection.id, interactive: false)
            }
        }
    }

    // MARK: Export (collection-scoped; wrappers act on the current collection)

    func exportOriginal() {
        if let source = currentSource { exportOriginal(sourceId: source.id) }
    }

    func exportOriginal(sourceId: String, format: SourceStore.Format? = nil) {
        guard let source = sources.first(where: { $0.id == sourceId }) else { return }
        let info = try? store.sources.currentSnapshotInfo(source.id)
        let wanted = format ?? info?.format ?? .json
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(source.displayName)-original.\(wanted.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Exporter.exportOriginal(store: store, sourceId: source.id, format: format)
            try data.write(to: url)
            statusMessage = wanted == info?.format
                ? "Original source exported (byte-for-byte)"
                : "Original source exported as \(wanted.rawValue.uppercased()) (semantic conversion)"
        } catch {
            errorMessage = "Export failed: \(error)"
        }
    }

    func exportCustomized(format: SourceStore.Format) {
        if let source = currentSource { exportCustomized(sourceId: source.id, format: format) }
    }

    func exportCustomized(sourceId: String, format: SourceStore.Format) {
        guard let source = sources.first(where: { $0.id == sourceId }) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(source.displayName)-effective.\(format.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Exporter.exportCustomized(store: store, sourceId: source.id, format: format)
            try data.write(to: url)
            let orphans = applicationReport?.orphanedActions.count ?? 0
            statusMessage = orphans > 0
                ? "Effective document exported — warning: \(orphans) orphaned customization(s), see Diagnostics"
                : "Effective document exported"
        } catch {
            errorMessage = "Export failed: \(error)"
        }
    }

    func exportOverlay(sourceId: String, format: SourceStore.Format = .yaml) {
        guard let overlay = try? store.loadOverlay(sourceId: sourceId) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "overlay.\(format.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = format == .yaml ? try overlay.serializedYAML() : overlay.serializedJSON()
            try Data(text.utf8).write(to: url)
            statusMessage = "Overlay exported"
        } catch {
            errorMessage = "Overlay export failed: \(error)"
        }
    }

    /// The three artifacts × two formats, for menus and Settings.
    func exportArtifact(_ artifact: ExportArtifact, format: SourceStore.Format, sourceId: String) {
        switch artifact {
        case .original: exportOriginal(sourceId: sourceId, format: format)
        case .overlay: exportOverlay(sourceId: sourceId, format: format)
        case .effective: exportCustomized(sourceId: sourceId, format: format)
        }
    }

    enum ExportArtifact: String, CaseIterable, Identifiable {
        case original = "Original OpenAPI"
        case overlay = "Overlay only"
        case effective = "Effective (Overlay applied)"
        var id: String { rawValue }
    }

    /// Destructive: removes every collection and its source. Confirmed by the caller.
    func resetWorkspace() {
        for collection in clientData.collections {
            if let sourceId = collection.sourceId {
                try? store.sources.deleteSource(sourceId)
            }
        }
        clientData.collections = []
        saveClientData()
        sources = (try? store.sources.listSources()) ?? []
        openTabs = []
        activeTabId = nil
        selectedCollectionId = nil
        selectedSourceId = nil
        selectedOperationId = nil
        selectedDraftId = nil
        projection = nil
        applicationReport = nil
        overlay = OverlayDocument.empty(title: "Collection customizations")
        statusMessage = "Workspace reset"
    }

    // MARK: Collections (client data, never Overlay)

    func saveClientData() {
        do { try store.saveClientData(clientData) }
        catch { errorMessage = "Could not save workspace data: \(error)" }
    }

    func addCollection(name: String) {
        let collection = ClientData.Collection(name: name)
        clientData.collections.append(collection)
        saveClientData()
        selectCollection(collection.id)
    }

    func addFolder(named name: String, toCollection collectionId: String, parentFolderId: String? = nil) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let folder = ClientData.Collection(name: name)
        if let parentFolderId {
            clientData.collections[i].items = Self.inserting(.folder(folder), into: clientData.collections[i].items, parentFolderId: parentFolderId)
        } else {
            clientData.collections[i].items.append(.folder(folder))
        }
        saveClientData()
    }

    static func inserting(_ item: ClientData.Collection.Item, into items: [ClientData.Collection.Item],
                          parentFolderId: String) -> [ClientData.Collection.Item] {
        items.map { existing in
            if case .folder(var c) = existing, c.id == parentFolderId {
                c.items.append(item)
                return .folder(c)
            }
            if case .folder(let c) = existing {
                return .folder(ClientData.Collection(id: c.id, name: c.name,
                                                     items: inserting(item, into: c.items, parentFolderId: parentFolderId),
                                                     variables: c.variables, secretVariableNames: c.secretVariableNames,
                                                     sourceId: c.sourceId, pollIntervalMinutes: c.pollIntervalMinutes,
                                                     lastPolledAt: c.lastPolledAt))
            }
            return existing
        }
    }

    func renameCollection(_ id: String, to name: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == id }) else { return }
        clientData.collections[i].name = name
        saveClientData()
    }

    func renameFolder(collectionId: String, folderId: String, to name: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        clientData.collections[i].items = Self.renaming(folderId, in: clientData.collections[i].items, to: name)
        saveClientData()
    }

    static func renaming(_ folderId: String, in items: [ClientData.Collection.Item], to name: String) -> [ClientData.Collection.Item] {
        items.map { item in
            if case .folder(var c) = item, c.id == folderId {
                c.name = name
                return .folder(c)
            }
            if case .folder(let c) = item {
                return .folder(ClientData.Collection(id: c.id, name: c.name,
                                                     items: renaming(folderId, in: c.items, to: name),
                                                     variables: c.variables, secretVariableNames: c.secretVariableNames,
                                                     sourceId: c.sourceId, pollIntervalMinutes: c.pollIntervalMinutes,
                                                     lastPolledAt: c.lastPolledAt))
            }
            return item
        }
    }

    /// Deletes a folder and the references inside it (contract data is untouched).
    func deleteFolder(collectionId: String, folderId: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        clientData.collections[i].items = Self.removing(folderId, from: clientData.collections[i].items)
        saveClientData()
    }

    // MARK: Drag & drop moving of requests/drafts/folders between containers

    func move(_ payload: SidebarDragPayload, toCollection collectionId: String,
              folderId: String?, beforeItemId: String?) {
        guard payload.collectionId != collectionId || payload.itemId != folderId else { return }
        // Extract the item from its current location.
        var extracted: ClientData.Collection.Item?
        clientData.collections = clientData.collections.map { collection in
            var c = collection
            let (items, found) = Self.extracting(payload.itemId, from: c.items)
            c.items = items
            if let found { extracted = found }
            return c
        }
        guard let item = extracted else { return }
        // Prevent dropping a folder into itself/descendants: extraction already removed
        // it, so inserting into its own (now gone) subtree is impossible.
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        if let folderId {
            clientData.collections[i].items = Self.inserting(item, into: clientData.collections[i].items, parentFolderId: folderId, beforeItemId: beforeItemId)
        } else if let beforeItemId,
                  let idx = clientData.collections[i].items.firstIndex(where: { $0.id == beforeItemId }) {
            clientData.collections[i].items.insert(item, at: idx)
        } else {
            clientData.collections[i].items.append(item)
        }
        saveClientData()
    }

    static func extracting(_ itemId: String, from items: [ClientData.Collection.Item]) -> ([ClientData.Collection.Item], ClientData.Collection.Item?) {
        var found: ClientData.Collection.Item?
        var result: [ClientData.Collection.Item] = []
        for item in items {
            if item.id == itemId {
                found = item
                continue
            }
            if case .folder(let c) = item {
                let (children, childFound) = extracting(itemId, from: c.items)
                if let childFound { found = childFound }
                result.append(.folder(ClientData.Collection(id: c.id, name: c.name, items: children,
                                                            variables: c.variables, secretVariableNames: c.secretVariableNames,
                                                            sourceId: c.sourceId, pollIntervalMinutes: c.pollIntervalMinutes,
                                                            lastPolledAt: c.lastPolledAt)))
            } else {
                result.append(item)
            }
        }
        return (result, found)
    }

    static func inserting(_ item: ClientData.Collection.Item, into items: [ClientData.Collection.Item],
                          parentFolderId: String, beforeItemId: String?) -> [ClientData.Collection.Item] {
        items.map { existing in
            if case .folder(var c) = existing, c.id == parentFolderId {
                if let beforeItemId, let idx = c.items.firstIndex(where: { $0.id == beforeItemId }) {
                    c.items.insert(item, at: idx)
                } else {
                    c.items.append(item)
                }
                return .folder(c)
            }
            if case .folder(let c) = existing {
                return .folder(ClientData.Collection(id: c.id, name: c.name,
                                                     items: inserting(item, into: c.items, parentFolderId: parentFolderId, beforeItemId: beforeItemId),
                                                     variables: c.variables, secretVariableNames: c.secretVariableNames,
                                                     sourceId: c.sourceId, pollIntervalMinutes: c.pollIntervalMinutes,
                                                     lastPolledAt: c.lastPolledAt))
            }
            return existing
        }
    }

    /// Open an operation even if no request reference points at it yet: find or
    /// create a reference in the collection, then open it.
    func openOperation(_ op: ApiOperation, collectionId: String) {
        if let ref = Self.findReference(method: op.method, path: op.path,
                                        in: clientData.collections.first(where: { $0.id == collectionId })?.items ?? []) {
            openRequest(ref, collectionId: collectionId)
            return
        }
        let ref = ClientData.RequestReference(sourceId: selectedSourceId ?? "",
                                              method: op.method, path: op.path,
                                              operationId: op.operationId, displayName: op.summary)
        if let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) {
            clientData.collections[i].items.append(.request(ref))
            saveClientData()
        }
        openRequest(ref, collectionId: collectionId)
    }

    func openRequest(_ ref: ClientData.RequestReference, collectionId: String? = nil) {
        if let collectionId, collectionId != selectedCollectionId {
            selectCollection(collectionId)
        } else if ref.sourceId != selectedSourceId,
                  let owner = clientData.collections.first(where: { $0.sourceId == ref.sourceId }) {
            selectCollection(owner.id)
        }
        selectedDraftId = nil
        selectedRequestId = ref.id
        selectedOperationId = "\(ref.method.uppercased()) \(ref.path)"
        let owner = collectionId ?? clientData.collections.first(where: { $0.sourceId == ref.sourceId })?.id ?? ""
        ensureTab(RequestTab(id: ref.id,
                             kind: .operation(refId: ref.id, sourceId: ref.sourceId,
                                              method: ref.method.uppercased(), path: ref.path),
                             collectionId: owner))
    }

    static func retargeting(_ refId: String, in items: [ClientData.Collection.Item],
                            toPath path: String, toMethod method: String? = nil) -> [ClientData.Collection.Item] {
        items.map { item in
            switch item {
            case .request(var r):
                if r.id == refId {
                    r.path = path
                    if let method { r.method = method }
                }
                return .request(r)
            case .folder(let c):
                return .folder(ClientData.Collection(id: c.id, name: c.name,
                                                     items: retargeting(refId, in: c.items, toPath: path, toMethod: method),
                                                     variables: c.variables, secretVariableNames: c.secretVariableNames,
                                                     sourceId: c.sourceId, pollIntervalMinutes: c.pollIntervalMinutes,
                                                     lastPolledAt: c.lastPolledAt))
            case .draft: return item
            }
        }
    }

    static func findReferenceById(_ id: String, in items: [ClientData.Collection.Item]) -> ClientData.RequestReference? {
        for item in items {
            switch item {
            case .request(let r): if r.id == id { return r }
            case .folder(let c): if let found = findReferenceById(id, in: c.items) { return found }
            case .draft: break
            }
        }
        return nil
    }

    // MARK: Open-request tabs

    func ensureTab(_ tab: RequestTab) {
        if let i = openTabs.firstIndex(where: { $0.id == tab.id }) {
            openTabs[i] = tab // refresh kind/title after retargets
        } else {
            openTabs.append(tab)
        }
        activeTabId = tab.id
    }

    func activateTab(_ tab: RequestTab) {
        switch tab.kind {
        case .operation(let refId, let sourceId, _, _):
            if let owner = clientData.collections.first(where: { $0.id == tab.collectionId }),
               let ref = Self.findReferenceById(refId, in: owner.items) {
                openRequest(ref, collectionId: owner.id)
            } else if let owner = clientData.collections.first(where: { $0.sourceId == sourceId }),
                      let ref = Self.findReferenceById(refId, in: owner.items) {
                openRequest(ref, collectionId: owner.id)
            }
        case .draft(let id):
            openDraft(id, collectionId: tab.collectionId)
        }
    }

    func tabTitle(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(let refId, _, _, let path):
            if let owner = clientData.collections.first(where: { $0.id == tab.collectionId }),
               let ref = Self.findReferenceById(refId, in: owner.items) {
                return ref.displayName ?? ref.path
            }
            return path
        case .draft(let id): return transientDrafts[id]?.name ?? Self.findDraft(id, in: clientData.collections)?.name ?? "Draft"
        }
    }

    func tabMethod(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(_, _, let method, _): return method
        case .draft(let id): return transientDrafts[id]?.method ?? Self.findDraft(id, in: clientData.collections)?.method ?? "GET"
        }
    }

    /// Returns false when a confirmation is required (unsaved edits).
    @discardableResult
    func requestCloseTab(_ id: String) -> Bool {
        if isDirty(id) {
            pendingClose = .single(id)
            return false
        }
        performClose([id])
        return true
    }

    func requestCloseOthers(_ id: String) {
        let others = openTabs.map(\.id).filter { $0 != id }
        if others.contains(where: { isDirty($0) }) {
            pendingClose = .others(id)
        } else {
            performClose(others)
        }
    }

    func requestCloseAll() {
        if openTabs.contains(where: { isDirty($0.id) }) {
            pendingClose = .all
        } else {
            performClose(openTabs.map(\.id))
        }
    }

    func resolvePendingClose(save: Bool) {
        guard let pending = pendingClose else { return }
        pendingClose = nil
        let ids: [String]
        switch pending {
        case .single(let id): ids = [id]
        case .others(let id): ids = openTabs.map(\.id).filter { $0 != id }
        case .all: ids = openTabs.map(\.id)
        }
        if save {
            if let transientID = ids.first(where: { $0.hasPrefix("draft:") && transientDrafts[String($0.dropFirst(6))] != nil }) {
                for id in ids where id != transientID && !id.hasPrefix("draft:") {
                    saveRequest(key: id, operation: operation(forRefId: id))
                }
                pendingCloseAfterTransientSave = ids
                draftSaveRequestedId = String(transientID.dropFirst(6))
                return
            }
            for id in ids {
                if id.hasPrefix("draft:") {
                    saveDraft(String(id.dropFirst(6)))
                } else {
                    saveRequest(key: id, operation: operation(forRefId: id))
                }
            }
            saveClientData()
            dirtyDraftIds.removeAll()
        } else {
            // Discard in-memory edits; drafts revert to persisted client data.
            if ids.contains(where: { $0.hasPrefix("draft:") }),
               let persisted = try? store.loadClientData() {
                clientData = persisted
            }
            for id in ids { discardEdits(for: id) }
        }
        performClose(ids)
    }

    func performClose(_ ids: [String]) {
        let closingActive = ids.contains(activeTabId ?? "")
        let remaining = openTabs.filter { !ids.contains($0.id) }
        let closedIndex = openTabs.firstIndex(where: { $0.id == activeTabId }) ?? 0
        openTabs = remaining
        for id in ids where id.hasPrefix("draft:") {
            dirtyDraftIds.remove(id)
            let draftId = String(id.dropFirst(6))
            transientDrafts.removeValue(forKey: draftId)
            if draftSaveRequestedId == draftId { draftSaveRequestedId = nil }
            if selectedDraftId == draftId { selectedDraftId = nil }
        }
        if closingActive {
            if !remaining.isEmpty {
                activateTab(remaining[min(closedIndex, remaining.count - 1)])
            } else {
                activeTabId = nil
                selectedOperationId = nil
                selectedDraftId = nil
            }
        }
    }

    func saveDraft(_ id: String) {
        if transientDrafts[id] != nil {
            draftSaveRequestedId = id
            return
        }
        saveClientData()
        dirtyDraftIds.remove("draft:\(id)")
        statusMessage = "Draft saved"
    }

    func saveActiveDraft() {
        guard let draft = currentDraft else { return }
        saveDraft(draft.id)
    }

    var activeDraftIsDirty: Bool {
        guard let draft = currentDraft else { return false }
        return dirtyDraftIds.contains("draft:\(draft.id)")
    }

    // MARK: Draft requests (workspace-owned, Postman-style add/duplicate)

    var currentDraft: ClientData.DraftRequest? {
        guard let id = selectedDraftId else { return nil }
        return transientDrafts[id] ?? Self.findDraft(id, in: clientData.collections)
    }

    static func findDraft(_ id: String, in collections: [ClientData.Collection]) -> ClientData.DraftRequest? {
        for collection in collections {
            if let found = findDraft(id, in: collection.items) { return found }
        }
        return nil
    }

    static func findDraft(_ id: String, in items: [ClientData.Collection.Item]) -> ClientData.DraftRequest? {
        for item in items {
            switch item {
            case .draft(let d): if d.id == id { return d }
            case .folder(let c): if let found = findDraft(id, in: c.items) { return found }
            case .request: break
            }
        }
        return nil
    }

    func openDraft(_ id: String, collectionId: String) {
        if !collectionId.isEmpty, collectionId != selectedCollectionId { selectCollection(collectionId) }
        selectedOperationId = nil
        selectedRequestId = nil
        selectedDraftId = id
        ensureTab(RequestTab(id: "draft:\(id)", kind: .draft(id), collectionId: collectionId))
    }

    func beginEmptyRequest() {
        let draft = ClientData.DraftRequest(name: "New Request")
        openTransientDraft(draft)
    }

    func openTransientDraft(_ draft: ClientData.DraftRequest) {
        let collectionId = selectedCollectionId ?? ""
        transientDrafts[draft.id] = draft
        dirtyDraftIds.insert("draft:\(draft.id)")
        selectedOperationId = nil
        selectedRequestId = nil
        selectedDraftId = draft.id
        ensureTab(RequestTab(id: "draft:\(draft.id)", kind: .draft(draft.id), collectionId: collectionId))
    }

    func saveTransientDraft(_ id: String, toCollection collectionId: String, folderId: String?) {
        guard let draft = transientDrafts[id],
              let index = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        if let folderId {
            clientData.collections[index].items = Self.inserting(.draft(draft), into: clientData.collections[index].items, parentFolderId: folderId)
        } else {
            clientData.collections[index].items.append(.draft(draft))
        }
        transientDrafts.removeValue(forKey: id)
        draftSaveRequestedId = nil
        dirtyDraftIds.remove("draft:\(id)")
        saveClientData()
        selectCollection(collectionId)
        selectedDraftId = id
        ensureTab(RequestTab(id: "draft:\(id)", kind: .draft(id), collectionId: collectionId))
        statusMessage = "Request saved to collection"
        if let closing = pendingCloseAfterTransientSave {
            pendingCloseAfterTransientSave = nil
            performClose(closing)
        }
    }

    func cancelTransientDraftSave() {
        draftSaveRequestedId = nil
        pendingCloseAfterTransientSave = nil
    }

    func updateDraft(_ id: String, _ mutate: (inout ClientData.DraftRequest) -> Void) {
        if var draft = transientDrafts[id] {
            mutate(&draft)
            transientDrafts[id] = draft
        } else {
            clientData.collections = Self.mappingDraft(id, in: clientData.collections, mutate: mutate)
        }
        dirtyDraftIds.insert("draft:\(id)")
    }

    // MARK: Creating / duplicating requests (written into the Overlay immediately)

    struct RequestCreation: Identifiable {
        let id = UUID()
        var collectionId: String
        var folderId: String?
        var method: String
        var path: String
        var summary: String
        var copyOf: ApiOperation?
    }

    @Published var pendingCreation: RequestCreation?

    // Sidebar UI state, held at model level so dialogs live OUTSIDE List rows
    // (presenting them from recycled rows re-fires them repeatedly).
    struct FolderRef: Equatable { let collectionId: String; let folderId: String; let name: String }
    struct NewFolderTarget: Equatable { let collectionId: String; let folderId: String? }
    enum RenameTarget: Equatable {
        case collection(String)
        case folder(collectionId: String, folderId: String)
    }
    // Overlay action repair (Diagnostics ▸ Fix)
    @Published var fixingActionIndex: Int?

    func overlayAction(at index: Int) -> OverlayDocument.Action? {
        guard overlay.actions.indices.contains(index) else { return nil }
        return overlay.actions[index]
    }

    /// How many nodes a target matches in the current source (live retarget preview).
    func matchCount(forTarget target: String) -> Int {
        guard let source = currentSource,
              let value = try? store.sources.snapshotValue(sourceId: source.id, hash: source.currentSnapshot),
              let query = try? JSONPathQuery.parse(target) else { return 0 }
        return query.evaluate(on: value).count
    }

    func deleteOverlayAction(at index: Int) {
        commitOverlayEdit { author in
            guard author.document.actions.indices.contains(index) else { return }
            author.document.actions.remove(at: index)
        }
        fixingActionIndex = nil
        statusMessage = "Overlay action removed"
    }

    func retargetOverlayAction(at index: Int, to target: String) {
        commitOverlayEdit { author in
            guard author.document.actions.indices.contains(index) else { return }
            author.document.actions[index].target = target
        }
        statusMessage = "Overlay action retargeted"
    }

    func setOverlayActionUpdate(at index: Int, jsonText: String) -> Bool {
        guard let value = try? JSONValue.parse(jsonText) else { return false }
        commitOverlayEdit { author in
            guard author.document.actions.indices.contains(index) else { return }
            author.document.actions[index].update = value
        }
        statusMessage = "Overlay action updated"
        return true
    }

    @Published var uiDeleteCollectionId: String?
    @Published var uiDeleteFolder: FolderRef?
    @Published var uiNewFolder: NewFolderTarget?
    @Published var uiVariablesCollectionId: String?
    @Published var uiRename: RenameTarget?

    func beginNewRequest(collectionId: String?, folderId: String? = nil) {
        let requested = collectionId.flatMap { id in clientData.collections.first(where: { $0.id == id }) }
        let target = requested.flatMap { $0.sourceId == nil ? nil : $0 }
            ?? clientData.collections.first(where: { $0.sourceId != nil })
        guard let target else {
            errorMessage = "Import an OpenAPI document before adding an operation to the Overlay."
            return
        }
        pendingCreation = RequestCreation(
            collectionId: target.id,
            folderId: target.id == requested?.id ? folderId : nil,
            method: "GET", path: "/new-request", summary: "New request", copyOf: nil)
    }

    func beginDuplicate(op: ApiOperation, collectionId: String) {
        pendingCreation = RequestCreation(
            collectionId: collectionId, folderId: nil, method: op.method,
            path: op.path + "-copy", summary: "Copy of \(op.summary ?? op.id)", copyOf: op)
    }

    /// Creates the operation in the OpenAPI Overlay (so it survives sync and appears
    /// in exports), then adds a request reference and opens it in the normal editor.
    func confirmCreation(_ creation: RequestCreation) {
        var targetId = creation.collectionId
        if !clientData.collections.contains(where: { $0.id == targetId }) {
            let collection = ClientData.Collection(name: "My Requests")
            clientData.collections.append(collection)
            targetId = collection.id
        }
        guard let collection = clientData.collections.first(where: { $0.id == targetId }),
              let sourceId = collection.sourceId else {
            errorMessage = "This collection has no OpenAPI source to add the request to"
            return
        }
        let path = creation.path.hasPrefix("/") ? creation.path : "/" + creation.path
        let method = creation.method.uppercased()
        commitOverlayEdit(sourceId: sourceId) { author in
            var opObject = creation.copyOf?.raw.objectValue ?? JSONObject()
            opObject.set("summary", .string(creation.summary))
            opObject.set("operationId", .string("redline-\(UUID().uuidString.prefix(8))"))
            opObject.set("x-redline-created", .bool(true))
            if creation.copyOf == nil {
                opObject.set("responses", ["200": ["description": "OK"]])
            }
            // Overlay `update` only merges into MATCHED nodes: targeting the absent
            // operation would be a silent no-op (orphan). Merge into $.paths instead,
            // which exists — object merge adds the new path/operation.
            author.setUpdate(target: "$.paths",
                             value: .object(JSONObject([
                                (path, .object(JSONObject([(method.lowercased(), .object(opObject))]))),
                             ])),
                             description: "Created request \(method) \(path)")
        }
        let ref = ClientData.RequestReference(sourceId: sourceId, method: method, path: path,
                                              operationId: nil, displayName: creation.summary)
        if let i = clientData.collections.firstIndex(where: { $0.id == targetId }) {
            if let folderId = creation.folderId {
                clientData.collections[i].items = Self.inserting(.request(ref), into: clientData.collections[i].items, parentFolderId: folderId)
            } else {
                clientData.collections[i].items.append(.request(ref))
            }
        }
        saveClientData()
        pendingCreation = nil
        openRequest(ref, collectionId: targetId)
        statusMessage = "Request added to the Overlay"
    }

    /// Draft edits are in-memory until saved (⌘S / Save button) so closing an
    /// unsaved draft can warn, Postman-style.
    static func mappingDraft(_ id: String, in collections: [ClientData.Collection],
                             mutate: (inout ClientData.DraftRequest) -> Void) -> [ClientData.Collection] {
        collections.map { collection in
            var c = collection
            c.items = mappingDraft(id, in: c.items, mutate: mutate)
            return c
        }
    }

    static func mappingDraft(_ id: String, in items: [ClientData.Collection.Item],
                             mutate: (inout ClientData.DraftRequest) -> Void) -> [ClientData.Collection.Item] {
        items.map { item in
            switch item {
            case .draft(var d):
                if d.id == id { mutate(&d) }
                return .draft(d)
            case .folder(let c):
                return .folder(ClientData.Collection(id: c.id, name: c.name, items: mappingDraft(id, in: c.items, mutate: mutate),
                                                     variables: c.variables, secretVariableNames: c.secretVariableNames,
                                                     sourceId: c.sourceId, pollIntervalMinutes: c.pollIntervalMinutes,
                                                     lastPolledAt: c.lastPolledAt))
            case .request: return item
            }
        }
    }

    func duplicateDraft(_ id: String, collectionId: String) {
        guard let original = Self.findDraft(id, in: clientData.collections) else { return }
        var copy = original
        copy.id = UUID().uuidString
        copy.name = "Copy of \(original.name)"
        if let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) {
            clientData.collections[i].items.append(.draft(copy))
        }
        saveClientData()
        openDraft(copy.id, collectionId: collectionId)
    }

    func removeDraft(_ id: String, collectionId: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        clientData.collections[i].items = Self.removing(id, from: clientData.collections[i].items)
        if selectedDraftId == id { selectedDraftId = nil }
        saveClientData()
        performClose(["draft:\(id)"])
    }

    func removeOperationFromCollection(_ op: ApiOperation, collectionId: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        let refId = Self.findReference(method: op.method, path: op.path, in: clientData.collections[i].items)?.id
        if let refId {
            clientData.collections[i].items = Self.removing(refId, from: clientData.collections[i].items)
        }
        if selectedOperationId == op.id { selectedOperationId = nil }
        saveClientData()
    }

    static func findReference(method: String, path: String, in items: [ClientData.Collection.Item]) -> ClientData.RequestReference? {
        for item in items {
            switch item {
            case .request(let r):
                if r.method.uppercased() == method.uppercased() && r.path == path { return r }
            case .folder(let c):
                if let found = findReference(method: method, path: path, in: c.items) { return found }
            case .draft: break
            }
        }
        return nil
    }

    func sendDraft(_ draft: ClientData.DraftRequest) {
        isExecuting = true
        let variables = activeVariables
        let urlString = RequestBuilder.substitute(draft.url, variables: variables)
        let authProfile = auth(forKey: "draft:\(draft.id)")
        let key = "draft:\(draft.id)"
        Task {
            var result: ExecutionResult
            if let url = URL(string: urlString), url.scheme != nil, url.host != nil {
                var request = URLRequest(url: url, timeoutInterval: 60)
                request.httpMethod = draft.method.uppercased()
                for (name, value) in draft.headers.sorted(by: { $0.key < $1.key }) {
                    request.setValue(RequestBuilder.substitute(value, variables: variables), forHTTPHeaderField: name)
                }
                if let body = draft.body, !body.isEmpty {
                    request.httpBody = Data(RequestBuilder.substitute(body, variables: variables).utf8)
                    if request.value(forHTTPHeaderField: "Content-Type") == nil {
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                }
                switch authProfile {
                case .none: break
                case .bearer(let token):
                    request.setValue("Bearer \(RequestBuilder.substitute(token, variables: variables))", forHTTPHeaderField: "Authorization")
                case .basic(let u, let p):
                    let raw = "\(RequestBuilder.substitute(u, variables: variables)):\(RequestBuilder.substitute(p, variables: variables))"
                    request.setValue("Basic \(Data(raw.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
                case .apiKey(let header, let value):
                    request.setValue(RequestBuilder.substitute(value, variables: variables), forHTTPHeaderField: header)
                }
                result = await RequestExecutor.execute(request, allowInsecureHTTP: allowsInsecureHTTP)
            } else {
                result = ExecutionResult(statusCode: 0, headers: [], body: Data(), duration: 0,
                                         url: urlString, error: "Invalid URL: \(urlString)")
            }
            self.executionByRequest["draft:\(draft.id)"] = result
            self.lastStatusByOperation[key] = result.statusCode
            self.isExecuting = false
        }
    }

    func cURL(method: String, url: String, headers: [String: String], body: String?) -> String {
        var parts = ["curl -X \(method.uppercased()) '\(url)'"]
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            parts.append("-H '\(name): \(value)'")
        }
        if let body, !body.isEmpty {
            parts.append("--data '\(body.replacingOccurrences(of: "'", with: "'\\''"))'")
        }
        return parts.joined(separator: " \\\n  ")
    }

    /// Removing a request removes the *reference* only — the contract is untouched.
    func removeRequest(_ requestId: String, fromCollection collectionId: String) {
        guard let i = clientData.collections.firstIndex(where: { $0.id == collectionId }) else { return }
        clientData.collections[i].items = Self.removing(requestId, from: clientData.collections[i].items)
        saveClientData()
    }

    private static func removing(_ requestId: String, from items: [ClientData.Collection.Item]) -> [ClientData.Collection.Item] {
        items.compactMap { item in
            switch item {
            case .request(let r):
                return r.id == requestId ? nil : item
            case .draft(let d):
                return d.id == requestId ? nil : item
            case .folder(var c):
                c.items = removing(requestId, from: c.items)
                return .folder(c)
            }
        }
    }

    /// Deleting a collection deletes its source (snapshots, overlay, remote config).
    func deleteCollection(_ collectionId: String) {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }) else { return }
        if let sourceId = collection.sourceId {
            do {
                try store.sources.deleteSource(sourceId)
                sources = (try? store.sources.listSources()) ?? []
            } catch {
                errorMessage = "Could not delete source: \(error)"
            }
        }
        clientData.collections.removeAll { $0.id == collectionId }
        saveClientData()
        performClose(openTabs.filter { $0.collectionId == collectionId }.map(\.id))
        if selectedCollectionId == collectionId {
            selectedCollectionId = nil
            selectedSourceId = nil
            selectedOperationId = nil
            projection = nil
            applicationReport = nil
            overlay = OverlayDocument.empty(title: "Collection customizations")
        }
    }

    // MARK: Diagnostics summary

    var diagnosticCount: Int {
        (applicationReport?.orphanedActions.count ?? 0)
        + (applicationReport?.failedActions.count ?? 0)
        + (projection?.diagnostics.count ?? 0)
        + (projection?.externalRefs.count ?? 0)
    }
}
