import Foundation
import Observation
import ContractKit

/// The app-side view model. All spec logic lives in ContractKit; this layer only
/// wires UI state to the engine and persists client data.
///
/// Product model: a **collection owns its source** (immutable snapshots + remote
/// URL + polling). Deleting a collection deletes its source. Each source has its
/// own Overlay, so customizations never leak between collections.
///
/// `@Observable` (not `ObservableObject`): SwiftUI tracks the properties each view
/// actually reads, so typing in one editor field no longer re-renders the sidebar,
/// the response pane and every sheet. Behavior is split by feature into
/// `AppModel+*.swift` extensions; all stored state lives here.
@MainActor
@Observable
final class AppModel {
    // MARK: Dependencies (injected; not observed)

    @ObservationIgnored let store: WorkspaceStore
    @ObservationIgnored let secrets: SecretStoring
    @ObservationIgnored let preferences: AppPreferences
    @ObservationIgnored let saveLocationPicker: SaveLocationPicking

    // MARK: Derived contract state (for the selected collection's source)

    var sources: [SourceStore.SourceRecord] = []
    var selectedSourceId: String?
    var overlay: OverlayDocument
    var projection: ApiProjection? {
        didSet { operationIndex = Dictionary(projection?.operations.map { ($0.id, $0) } ?? [],
                                             uniquingKeysWith: { first, _ in first }) }
    }
    /// `projection.operations` keyed by id: sidebar rows and selection look up
    /// operations here instead of scanning the array once per row per render.
    private(set) var operationIndex: [String: ApiOperation] = [:]
    var applicationReport: OverlayEngine.ApplicationReport?

    // MARK: Selection

    var clientData: ClientData { didSet { sidebarRowsRevision &+= 1 } }
    var selectedCollectionId: String?
    var selectedOperationId: String?
    var selectedDraftId: String? { didSet { if selectedDraftId != nil { selectedFolderId = nil } } }
    /// Identity of the open contract request (reference id) — runtime values and
    /// auth are per request, so duplicates behave independently.
    var selectedRequestId: String? { didSet { if selectedRequestId != nil { selectedFolderId = nil } } }
    /// The folder whose overview shows (in `selectedCollectionId`). Opening a
    /// request or draft, or selecting a collection, clears it.
    var selectedFolderId: String?
    /// A request whose editor should focus its URL field once shown (⌘T).
    var pendingURLFocus: String?

    // MARK: Open-request tabs

    /// Open tabs, the active one, the collection filter and the collection bar's
    /// order are saved to the workspace's `session.json` and restored at launch.
    var openTabs: [RequestTab] = [] { didSet { scheduleTabSessionSave() } }
    var activeTabId: String? { didSet { noteActiveTab(); scheduleTabSessionSave() } }
    /// The collection whose tabs the tab bar shows (nil: all). Set from the collection
    /// bar; follows the active tab when a request of another collection opens.
    var tabCollectionFilter: String? { didSet { scheduleTabSessionSave() } }
    /// The collection bar's order, set by dragging its chips (collection ids). Collections
    /// not in it follow, in sidebar order.
    var tabCollectionOrder: [String] = [] { didSet { scheduleTabSessionSave() } }
    /// Coalesces the session writes of one run-loop turn; off while restoring.
    @ObservationIgnored var tabSessionSaveScheduled = false
    @ObservationIgnored var isRestoringTabSession = false
    /// The tab last active in each collection, to return to it from the collection bar.
    @ObservationIgnored var lastActiveTabByCollection: [String: String] = [:]
    var pendingClose: PendingClose?
    /// Unsaved working copies of drafts that already live in a collection. Kept out
    /// of `clientData` so an unrelated `saveClientData()` never persists them.
    var draftEdits: [String: ClientData.DraftRequest] = [:] { didSet { syncDirtyKeys() } }

    // MARK: In-app edits (third layer: source → Overlay → edits until saved)

    var pendingEdits: [String: RequestEdits] = [:] { didSet { syncDirtyKeys() } }
    /// Request keys with unsaved edits. Views that only show the unsaved dot (sidebar
    /// rows, tabs) read this instead of the edits: observation tracks a dictionary
    /// as one value, so reading `pendingEdits` redrew every row on every keystroke,
    /// while this set changes only when a request turns dirty or clean.
    private(set) var dirtyKeys: Set<String> = []

    // MARK: Runtime (never written into the contract or Overlay)

    /// By request key, as edits and auth are: keyed by "METHOD /path", two collections
    /// with the same path (or two references to one operation) shared their values.
    var runtimeByRequest: [String: RuntimeInputs] = [:]
    var authByKey: [String: RequestAuth] = [:]
    /// Each collection's cookie jar, loaded from the Keychain on first use.
    @ObservationIgnored var cookieJars: [String: CookieJar] = [:]
    /// Bumped when a jar changes: the jar itself isn't observable.
    var cookieRevision = 0
    /// Executions are per request, so switching requests switches the response pane.
    var executionByRequest: [String: RequestRun] = [:]
    /// Request keys with a send in flight (per request: concurrent sends no longer
    /// clear each other's spinner).
    var executingKeys: Set<String> = []
    /// Last status per request key — shown as a dot in the sidebar.
    var lastStatusByRequest: [String: Int] = [:]

    // MARK: UI state

    var statusMessage: String?
    var errorMessage: String?
    var syncReport: Reconciler.ReconciliationReport?
    var isSyncing = false
    var showDiagnostics = false
    var showSyncReport = false
    var isAddMenuPresented = false
    var pendingCreation: RequestCreation?
    var fixingAction: OverlayActionTarget?
    var sidebarExpansion: [String: Bool] = [:] { didSet { sidebarRowsRevision &+= 1; scheduleTabSessionSave() } }
    /// Bumped to make the sidebar scroll to the selection (Reveal Active Request).
    var sidebarRevealTick = 0
    // Sidebar dialogs live at model level, OUTSIDE List rows (presenting them from
    // recycled rows re-fires them repeatedly).
    var uiDeleteCollectionId: String?
    var uiDeleteFolder: FolderRef?
    var uiNewFolder: NewFolderTarget?
    var uiVariables: VariablesTarget?
    var uiRename: RenameTarget?

    // MARK: Internal bookkeeping (not observed)

    /// Bumped when the collections or the sidebar's expansion change: the flattened
    /// sidebar rows are rebuilt only then (see `sidebarRows`), not on every
    /// selection, status or dirty-dot change.
    @ObservationIgnored var sidebarRowsRevision = 0
    @ObservationIgnored var sidebarRowsCache: (revision: Int, search: String, rows: [SidebarRow])?

    @ObservationIgnored var executionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var pollTask: Task<Void, Never>?
    /// When each collection was last polled, whatever the outcome. `lastPolledAt`
    /// only moves on a successful fetch, so an unreachable remote (offline, off
    /// VPN) used to be retried on every one-minute tick, all day long. In memory
    /// only: a failed attempt must not rewrite the workspace file.
    @ObservationIgnored var pollAttemptAt: [String: Date] = [:]
    /// Parsed source snapshots keyed by "<sourceId>@<hash>". Snapshots are
    /// immutable, so entries never go stale; they are dropped with their source.
    @ObservationIgnored var snapshotCache: [String: JSONValue] = [:]

    /// False when an unreadable `workspace.json` is still in place: it isn't replaced.
    @ObservationIgnored private var isWorkspaceWritable = true

    init(store: WorkspaceStore,
         secrets: SecretStoring = CachedSecretStore(backing: KeychainStore()),
         preferences: AppPreferences = AppPreferences(),
         saveLocationPicker: SaveLocationPicking = SavePanelPicker()) {
        self.store = store
        self.secrets = secrets
        self.preferences = preferences
        self.saveLocationPicker = saveLocationPicker
        self.overlay = .emptyCustomizations
        var damage: String?
        do {
            self.clientData = try store.loadClientData()
        } catch {
            // Saving an empty workspace over a file that can't be read would destroy
            // it: it is set aside, and collections are rebuilt from their sources.
            self.clientData = ClientData()
            do {
                let file = try store.moveClientDataAside()
                damage = "The workspace file couldn't be read, so it was kept as \(file?.lastPathComponent ?? "a copy") and the collections were rebuilt from their contracts. Folders, environments and variables are in that file, in \(store.directory.path).\n\n\(error)"
            } catch let moveError {
                self.isWorkspaceWritable = false
                damage = "The workspace file couldn't be read or set aside, so nothing will be saved in this session. It is in \(store.directory.path).\n\n\(moveError)"
            }
        }
        self.sources = (try? store.sources.listSources()) ?? []
        let unreadable = store.sources.unreadableSources()
        if damage == nil, !unreadable.isEmpty {
            damage = "\(unreadable.count) collection source\(unreadable.count == 1 ? "" : "s") couldn't be read. The files are untouched:\n"
                + unreadable.map { "\($0.url.path): \($0.reason)" }.joined(separator: "\n")
        }
        migrateSourceCollectionLinks()
        migrateToUnifiedRequests()
        if let first = clientData.collections.first {
            selectCollection(first.id)
        }
        restoreTabSession()
        if let damage { errorMessage = damage }
        startPolling()
    }

    /// Opens (migrating if needed) the default on-disk workspace.
    static func openDefaultWorkspace() throws -> AppModel {
        WorkspaceStore.migrateLegacyWorkspaceIfNeeded()
        let root = WorkspaceStore.defaultRoot().appendingPathComponent("Default", isDirectory: true)
        let store = try WorkspaceStore(directory: root)
        store.migrateLegacyOverlayIfNeeded()
        return AppModel(store: store)
    }

    // MARK: Selection

    var currentCollection: ClientData.Collection? {
        clientData.collections.first { $0.id == selectedCollectionId }
    }

    /// Opens a folder's overview: its collection is selected (source, overlay,
    /// projection) and the folder shown instead of the collection's home.
    func selectFolder(_ folderId: String, collectionId: String) {
        if selectedCollectionId != collectionId || selectedRequestId != nil || selectedDraftId != nil
            || selectedOperationId != nil {
            selectCollection(collectionId)
        }
        activeTabId = nil
        selectedFolderId = folderId
    }

    /// The selected folder and the folders above it, outermost first.
    var currentFolderPath: [ClientData.Collection]? {
        guard let selectedFolderId else { return nil }
        return currentCollection?.items.folderPath(to: selectedFolderId)
    }

    var currentSource: SourceStore.SourceRecord? {
        source(withId: selectedSourceId)
    }

    func source(withId id: String?) -> SourceStore.SourceRecord? {
        guard let id else { return nil }
        return sources.first { $0.id == id }
    }

    var selectedOperation: ApiOperation? {
        selectedOperationId.flatMap { operationIndex[$0] }
    }

    /// Recomputes `dirtyKeys`, assigning only on a real change so its readers
    /// aren't invalidated by edits to a request that was already dirty.
    private func syncDirtyKeys() {
        var keys = Set(pendingEdits.keys)
        for draftId in draftEdits.keys { keys.insert(RequestKey.draft(draftId)) }
        if keys != dirtyKeys { dirtyKeys = keys }
    }

    /// The projected operation for a method + path in the selected source.
    func operation(method: String, path: String) -> ApiOperation? {
        operationIndex["\(method.uppercased()) \(path)"]
    }

    /// Key for per-request runtime state: the open reference, else the draft.
    var currentRequestKey: String? {
        if let draft = selectedDraftId { return RequestKey.draft(draft) }
        return selectedRequestId ?? selectedOperationId
    }

    var currentExecution: RequestRun? {
        currentRequestKey.flatMap { executionByRequest[$0] }
    }

    var isExecutingCurrent: Bool {
        currentRequestKey.map(executingKeys.contains) ?? false
    }

    func selectCollection(_ id: String) {
        selectedCollectionId = id
        selectedFolderId = nil
        selectedOperationId = nil
        selectedDraftId = nil
        selectedRequestId = nil
        activeTabId = nil
        let sourceId = currentCollection?.sourceId
        selectedSourceId = sourceId
        overlay = sourceId.flatMap(readableOverlay) ?? .emptyCustomizations
        refreshEffective()
    }

    func clearSelection() {
        selectedCollectionId = nil
        selectedFolderId = nil
        selectedSourceId = nil
        selectedOperationId = nil
        selectedDraftId = nil
        selectedRequestId = nil
        projection = nil
        applicationReport = nil
        overlay = .emptyCustomizations
    }

    // MARK: Derived pipeline: snapshot + overlay → effective → projection

    func refreshEffective() {
        guard let sourceId = selectedSourceId else {
            projection = nil
            applicationReport = nil
            return
        }
        do {
            // Apply to the cached parsed snapshot (immutable, so never stale) instead of
            // re-reading and re-parsing it on every collection switch and save. The
            // store path stays as the fallback so a read/parse failure still surfaces.
            let (document, report) = try snapshotValue(sourceId: sourceId)
                .map { OverlayEngine.apply(overlay, to: $0) }
                ?? store.effectiveDocument(sourceId: sourceId, overlay: overlay)
            applicationReport = report
            projection = try Projector.project(document)
            if let selected = selectedOperationId, operationIndex[selected] == nil {
                selectedOperationId = nil
            }
        } catch {
            projection = nil
            errorMessage = "Could not build effective document: \(error)"
        }
    }

    /// A source's contract with its Overlay applied. The open one is at hand; another
    /// applies its Overlay to the cached snapshot instead of parsing the file again,
    /// which ⌘T and a cURL import did twice.
    func effectiveDocument(sourceId: String) -> JSONValue? {
        if sourceId == selectedSourceId, let projection { return projection.document }
        guard let source = snapshotValue(sourceId: sourceId),
              let overlay = try? store.loadOverlay(sourceId: sourceId) else { return nil }
        return OverlayEngine.apply(overlay, to: source).document
    }

    /// The current snapshot of a source, parsed once and cached.
    func snapshotValue(sourceId: String) -> JSONValue? {
        guard let hash = source(withId: sourceId)?.currentSnapshot else { return nil }
        return try? cachedSnapshotValue(sourceId: sourceId, hash: hash)
    }

    /// One snapshot of a source, parsed once and cached (snapshots are immutable).
    func cachedSnapshotValue(sourceId: String, hash: String) throws -> JSONValue {
        let key = "\(sourceId)@\(hash)"
        if let cached = snapshotCache[key] { return cached }
        let value = try store.sources.snapshotValue(sourceId: sourceId, hash: hash)
        snapshotCache[key] = value
        return value
    }

    func reloadSources() {
        sources = (try? store.sources.listSources()) ?? []
        // Only current snapshots stay parsed: history is kept on disk forever, and
        // holding every superseded tree in memory grew with each remote update.
        let live = Set(sources.map { "\($0.id)@\($0.currentSnapshot)" })
        snapshotCache = snapshotCache.filter { live.contains($0.key) }
    }

    // MARK: Persistence

    func saveClientData() {
        guard isWorkspaceWritable else { return }
        do { try store.saveClientData(clientData) }
        catch { errorMessage = "Could not save workspace data: \(error)" }
    }

    /// Mutates one collection in place and persists. No-op for unknown ids.
    func updateCollection(_ id: String, _ mutate: (inout ClientData.Collection) -> Void) {
        guard let index = clientData.collections.firstIndex(where: { $0.id == id }) else { return }
        mutate(&clientData.collections[index])
        saveClientData()
    }

    // MARK: Diagnostics summary

    var diagnosticCount: Int {
        (applicationReport?.orphanedActions.count ?? 0)
        + (applicationReport?.failedActions.count ?? 0)
        + (projection?.diagnostics.count ?? 0)
        + (projection?.externalRefs.count ?? 0)
    }

    // MARK: Legacy migration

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
            createCollectionForImport(source)
            linked.insert(source.id)
        }
        saveClientData()
    }
}

extension OverlayDocument {
    static var emptyCustomizations: OverlayDocument { .empty(title: "Collection customizations") }
}
