import Foundation
import ContractKit

/// Open-request tabs: opening, activation, titles, and closing with unsaved-edit prompts.
extension AppModel {
    /// Open an operation even if no request reference points at it yet: find or
    /// create a reference in the collection, then open it.
    func openOperation(_ op: ApiOperation, collectionId: String) {
        let items = clientData.collections.first { $0.id == collectionId }?.items ?? []
        if let ref = items.reference(method: op.method, path: op.path) {
            openRequest(ref, collectionId: collectionId)
            return
        }
        let ref = ClientData.RequestReference(sourceId: selectedSourceId ?? "",
                                              method: op.method, path: op.path,
                                              operationId: op.operationId, displayName: op.summary)
        updateCollection(collectionId) { $0.items.append(.request(ref)) }
        openRequest(ref, collectionId: collectionId)
    }

    func openRequest(_ ref: ClientData.RequestReference, collectionId: String? = nil) {
        let owner = collectionId ?? clientData.collections.first(where: { $0.sourceId == ref.sourceId })?.id
        if let owner, owner != selectedCollectionId {
            selectCollection(owner)
        }
        selectedDraftId = nil
        selectedRequestId = ref.id
        selectedOperationId = "\(ref.method.uppercased()) \(ref.path)"
        ensureTab(RequestTab(id: ref.id,
                             kind: .operation(refId: ref.id, sourceId: ref.sourceId,
                                              method: ref.method.uppercased(), path: ref.path),
                             collectionId: owner ?? ""))
    }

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
            let owner = clientData.collections.first { $0.id == tab.collectionId && $0.items.reference(withId: refId) != nil }
                ?? clientData.collections.first { $0.sourceId == sourceId && $0.items.reference(withId: refId) != nil }
            if let owner, let ref = owner.items.reference(withId: refId) {
                openRequest(ref, collectionId: owner.id)
            }
        case .draft(let id):
            openDraft(id, collectionId: tab.collectionId)
        }
    }

    func tabTitle(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(let refId, _, _, let path):
            let ref = clientData.collections.first { $0.id == tab.collectionId }?.items.reference(withId: refId)
            return ref?.displayName ?? ref?.path ?? path
        case .draft(let id):
            return workingDraft(id)?.name ?? "Draft"
        }
    }

    /// What a tab shows: the request's path (the summary is in its tooltip), or a
    /// draft's name.
    func tabLabel(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(let refId, _, _, let path):
            return clientData.collections.first { $0.id == tab.collectionId }?.items.reference(withId: refId)?.path ?? path
        case .draft(let id):
            return workingDraft(id)?.name ?? "Draft"
        }
    }

    func tabMethod(_ tab: RequestTab) -> String {
        switch tab.kind {
        case .operation(_, _, let method, _): return method
        case .draft(let id): return workingDraft(id)?.method ?? "GET"
        }
    }

    // MARK: Dirty state

    func isDirty(_ key: String) -> Bool {
        dirtyKeys.contains(key)
    }

    var activeIsDirty: Bool {
        currentRequestKey.map(isDirty) ?? false
    }

    /// Saves whatever the request behind `key` holds: Overlay edits or a draft.
    /// Returns whether nothing is left unsaved.
    @discardableResult
    func save(key: String) -> Bool {
        if let draftId = RequestKey.draftId(key) {
            saveDraft(draftId)
            return true
        }
        return saveRequest(key: key, operation: operation(forRefId: key))
    }

    /// Saves several requests, stopping at the first that can't be saved: that one is
    /// left open and active, with its edits. Each is opened first, since a save resolves
    /// variables, servers and conflicts against the open collection.
    func saveAll(_ keys: [String]) -> Bool {
        for key in keys where isDirty(key) {
            if let tab = openTabs.first(where: { $0.id == key }) { activateTab(tab) }
            guard save(key: key) else { return false }
        }
        return true
    }

    // MARK: Closing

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
        if others.contains(where: isDirty) {
            pendingClose = .others(id)
        } else {
            performClose(others)
        }
    }

    func requestCloseTabs(inCollection collectionId: String) {
        let ids = openTabs.filter { $0.collectionId == collectionId }.map(\.id)
        if ids.contains(where: isDirty) {
            pendingClose = .collection(collectionId)
        } else {
            performClose(ids)
        }
    }

    func requestCloseAll() {
        let all = openTabs.map(\.id)
        if all.contains(where: isDirty) {
            pendingClose = .all
        } else {
            performClose(all)
        }
    }

    func resolvePendingClose(save shouldSave: Bool) {
        guard let pending = pendingClose else { return }
        pendingClose = nil
        let ids: [String]
        switch pending {
        case .single(let id): ids = [id]
        case .others(let id): ids = openTabs.map(\.id).filter { $0 != id }
        case .all: ids = openTabs.map(\.id)
        case .collection(let id): ids = openTabs.filter { $0.collectionId == id }.map(\.id)
        }
        if shouldSave {
            let active = openTabs.first { $0.id == activeTabId }
            // Closing now would drop the edits that couldn't be saved.
            guard saveAll(ids) else { return }
            if let active, activeTabId != active.id { activateTab(active) }
        } else {
            // Discard only the closing tabs' in-memory edits; other dirty tabs keep theirs.
            for id in ids { discardEdits(for: id) }
        }
        performClose(ids)
    }

    /// Closes tabs and releases what only the open tab needs: unsaved edits, the last
    /// response (bodies can be large) and in-flight sends. Runtime values and auth are
    /// request settings, not tab state: they survive closing and reopening.
    func performClose(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let closing = Set(ids)
        let closingActive = activeTabId.map(closing.contains) ?? false
        // The next tab comes from what the bar shows: the filtered collection's tabs
        // while it still has some, so closing never jumps to another collection.
        let shownBefore = visibleTabs(filtered: tabCollectionFilter != nil)
        let closedIndex = shownBefore.firstIndex { $0.id == activeTabId } ?? 0
        let remaining = openTabs.filter { !closing.contains($0.id) }
        openTabs = remaining
        let shownAfter = shownBefore.filter { !closing.contains($0.id) }
        let candidates = shownAfter.isEmpty ? remaining : shownAfter

        for id in ids {
            discardEdits(for: id)
            cancelExecution(for: id)
            executionByRequest.removeValue(forKey: id)
            if let draftId = RequestKey.draftId(id), selectedDraftId == draftId { selectedDraftId = nil }
        }

        guard closingActive else { return }
        if remaining.isEmpty {
            activeTabId = nil
            selectedOperationId = nil
            selectedDraftId = nil
            selectedRequestId = nil
        } else {
            activateTab(candidates[min(closedIndex, candidates.count - 1)])
        }
    }

    // MARK: Collection bar

    /// Collections with open tabs, with how many tabs each has: in the order the user
    /// dragged them to, then the others in sidebar order.
    var tabCollections: [(collection: ClientData.Collection, count: Int)] {
        var counts: [String: Int] = [:]
        for tab in openTabs { counts[tab.collectionId, default: 0] += 1 }
        let shown = clientData.collections.compactMap { collection in
            counts[collection.id].map { (collection: collection, count: $0) }
        }
        let rank = Dictionary(tabCollectionOrder.enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
        return shown.enumerated()
            .sorted { a, b in
                let ra = rank[a.element.collection.id] ?? Int.max
                let rb = rank[b.element.collection.id] ?? Int.max
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// Drag to reorder: moves tab `id` to the place of tab `targetId`. In a filtered
    /// bar only the two tabs' collection is shown, and the others keep their order.
    func moveTab(_ id: String, onto targetId: String) {
        guard id != targetId,
              let from = openTabs.firstIndex(where: { $0.id == id }),
              let to = openTabs.firstIndex(where: { $0.id == targetId }) else { return }
        openTabs.insert(openTabs.remove(at: from), at: to)
    }

    /// Drag to reorder the collection bar: moves collection `id` to `targetId`'s place.
    /// Collections without open tabs keep their remembered place after the shown ones.
    func moveTabCollection(_ id: String, onto targetId: String) {
        var ids = tabCollections.map(\.collection.id)
        guard id != targetId, let from = ids.firstIndex(of: id),
              let to = ids.firstIndex(of: targetId) else { return }
        ids.insert(ids.remove(at: from), at: to)
        tabCollectionOrder = ids + tabCollectionOrder.filter { !ids.contains($0) }
    }

    /// The tabs the tab bar shows: all, or the filtered collection's while it has
    /// some (`filtered` is false when the collection bar is hidden).
    func visibleTabs(filtered: Bool) -> [RequestTab] {
        guard filtered, let filter = tabCollectionFilter,
              openTabs.contains(where: { $0.collectionId == filter }) else { return openTabs }
        return openTabs.filter { $0.collectionId == filter }
    }

    /// From the collection bar: show `collectionId`'s tabs (nil: all) and, when the
    /// active tab is elsewhere, return to the tab last used in that collection.
    func showTabs(ofCollection collectionId: String?) {
        tabCollectionFilter = collectionId
        guard let collectionId,
              openTabs.first(where: { $0.id == activeTabId })?.collectionId != collectionId else { return }
        let target = lastActiveTabByCollection[collectionId].flatMap { id in openTabs.first { $0.id == id } }
            ?? openTabs.first { $0.collectionId == collectionId }
        if let target { activateTab(target) }
    }

    /// Remembers the active tab per collection, and keeps it visible: opening a
    /// request of another collection (from the sidebar, say) moves the filter there.
    func noteActiveTab() {
        guard let id = activeTabId, let tab = openTabs.first(where: { $0.id == id }) else { return }
        lastActiveTabByCollection[tab.collectionId] = id
        if let filter = tabCollectionFilter, filter != tab.collectionId {
            tabCollectionFilter = tab.collectionId
        }
    }

    /// Closes (without prompting) any open tab showing one of `itemIds` — used when
    /// the reference or draft itself is being deleted, so its edits have nowhere to go.
    func closeTabs(forItems itemIds: [String]) {
        let items = Set(itemIds)
        performClose(openTabs.filter { items.contains(RequestKey.draftId($0.id) ?? $0.id) }.map(\.id))
    }

    /// Drops everything kept for references/drafts that no longer exist, including
    /// their credentials in the Keychain, which used to stay there forever.
    func forgetRequestState(_ itemIds: [String]) {
        var accounts = Set<String>()
        for id in itemIds {
            for key in [id, RequestKey.draft(id)] {
                accounts.formUnion([SecretAccount.auth(key), SecretAccount.cookies(key)])
                authByKey.removeValue(forKey: key)
                runtimeByRequest.removeValue(forKey: key)
                lastStatusByRequest.removeValue(forKey: key)
                discardEdits(for: key)
            }
            if selectedRequestId == id { selectedRequestId = nil; selectedOperationId = nil }
        }
        secrets.delete(accounts: accounts)
    }
}

// MARK: - Session: tabs survive quitting and relaunching

/// What `session.json` holds: UI state only, never contract or Overlay data. Tabs
/// are saved by identity (reference or draft id) and rebuilt from the collections
/// at launch, so a request that was removed or retargeted meanwhile is dropped or
/// shown as it is now.
struct TabSession: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var id: String
        var collectionId: String
    }
    var tabs: [Tab] = []
    var activeTabId: String?
    var collectionFilter: String?
    var collectionOrder: [String] = []
    /// Which sidebar collections/folders are open (absent in older sessions).
    var sidebarExpansion: [String: Bool]?
}

extension AppModel {
    var tabSessionURL: URL { store.directory.appendingPathComponent("session.json") }

    var tabSession: TabSession {
        TabSession(tabs: openTabs.map { .init(id: $0.id, collectionId: $0.collectionId) },
                   activeTabId: activeTabId,
                   collectionFilter: tabCollectionFilter,
                   collectionOrder: tabCollectionOrder,
                   sidebarExpansion: sidebarExpansion)
    }

    /// Saves at the end of the current run-loop turn, once however many tab
    /// properties changed in it.
    func scheduleTabSessionSave() {
        guard !isRestoringTabSession, !tabSessionSaveScheduled else { return }
        tabSessionSaveScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.tabSessionSaveScheduled = false
            self.saveTabSession()
        }
    }

    func saveTabSession() {
        guard let data = try? JSONEncoder().encode(tabSession) else { return }
        try? data.write(to: tabSessionURL, options: .atomic)
    }

    /// Reopens the tabs of the last session, in order, and returns to the active one.
    /// Tabs whose request or draft no longer exists are skipped.
    func restoreTabSession() {
        guard let data = try? Data(contentsOf: tabSessionURL),
              let session = try? JSONDecoder().decode(TabSession.self, from: data) else { return }
        isRestoringTabSession = true
        defer { isRestoringTabSession = false }
        if let saved = session.sidebarExpansion {
            let known = containerIds
            sidebarExpansion = saved.filter { known.contains($0.key) }
        }
        var tabs: [RequestTab] = []
        for saved in session.tabs where !tabs.contains(where: { $0.id == saved.id }) {
            guard let collection = clientData.collections.first(where: { $0.id == saved.collectionId }) else { continue }
            if let draftId = RequestKey.draftId(saved.id) {
                guard collection.items.draft(withId: draftId) != nil else { continue }
                tabs.append(RequestTab(id: saved.id, kind: .draft(draftId), collectionId: collection.id))
            } else if let ref = collection.items.reference(withId: saved.id) {
                tabs.append(RequestTab(id: ref.id,
                                       kind: .operation(refId: ref.id, sourceId: ref.sourceId,
                                                        method: ref.method.uppercased(), path: ref.path),
                                       collectionId: collection.id))
            }
        }
        openTabs = tabs
        let collectionIds = Set(clientData.collections.map(\.id))
        tabCollectionOrder = session.collectionOrder.filter(collectionIds.contains)
        if let active = tabs.first(where: { $0.id == session.activeTabId }) {
            activateTab(active)
        }
        tabCollectionFilter = session.collectionFilter.flatMap { id in
            tabs.contains { $0.collectionId == id } ? id : nil
        }
    }
}

