import Foundation
import ContractKit

/// Remote sync and polling (the source is a collection attribute).
extension AppModel {
    static let pollCheckInterval: Duration = .seconds(60)

    /// Polls due collections every minute (and once at launch when enabled).
    ///
    /// A structured `Task` loop replaces the old `Timer`: it keeps running while a
    /// menu or modal panel is tracking (a default-mode `Timer` does not), holds the
    /// model weakly between ticks, and ends by itself when the model goes away.
    func startPolling() {
        pollTask?.cancel()
        let pollNow = preferences.pollOnLaunch
        pollTask = Task { [weak self] in
            if pollNow { await self?.pollDueCollections() }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollCheckInterval)
                guard !Task.isCancelled, let self else { return }
                await self.pollDueCollections()
            }
        }
    }

    func syncCurrentSource() async {
        guard let id = selectedCollectionId else {
            errorMessage = "Select a collection first"
            return
        }
        await syncCollection(id, interactive: true)
    }

    func syncCollection(_ collectionId: String, interactive: Bool) async {
        guard let collection = clientData.collections.first(where: { $0.id == collectionId }),
              let source = source(withId: collection.sourceId),
              let urlString = source.remoteURL else {
            if interactive { errorMessage = "This collection has no remote source to sync" }
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        pollAttemptAt[collectionId] = Date()
        do {
            let oldInfo = try store.sources.currentSnapshotInfo(source.id)
            let result = try await remoteFetcher.fetch(urlString: urlString, etag: oldInfo.etag,
                                                       lastModified: oldInfo.lastModified)
            updateCollection(collectionId) { $0.lastPolledAt = Date() }

            switch result {
            case .notModified:
                if interactive { statusMessage = "\(collection.name): remote unchanged (304)" }
            case .updated(let data, let etag, let lastModified):
                let update = try store.sources.storeSnapshot(sourceId: source.id, data: data,
                                                             etag: etag, lastModified: lastModified)
                let snapshot = update.snapshot
                reloadSources()
                // Not `isNew`: a provider going back to an earlier version is a change too.
                guard update.changedCurrent else {
                    if interactive { statusMessage = "\(collection.name): remote content identical to current snapshot" }
                    return
                }
                // Parsed only now that the content really changed (it used to parse the
                // old snapshot on the main actor before every fetch, even a failing one).
                // The new tree is cached: `refreshEffective` reuses it.
                let oldSource = try store.sources.snapshotValue(sourceId: source.id, hash: oldInfo.hash)
                let newSource = try cachedSnapshotValue(sourceId: source.id, hash: snapshot.hash)
                let sourceOverlay = collectionId == selectedCollectionId
                    ? overlay
                    : (readableOverlay(source.id) ?? .emptyCustomizations)
                let report = Reconciler.reconcile(overlay: sourceOverlay, oldSource: oldSource, newSource: newSource)
                // Surface the report when the user asked, or when customizations
                // need attention — never silently discard (brief §9).
                if interactive || !report.orphaned.isEmpty || !report.changed.isEmpty {
                    syncReport = report
                    showSyncReport = true
                }
                if collectionId == selectedCollectionId { refreshEffective() }
                statusMessage = "\(collection.name): new snapshot stored; customizations reconciled"
            }
        } catch {
            if interactive {
                errorMessage = "Sync failed: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
            } else {
                let message = "Polling \(collection.name) failed: \(error)"
                if statusMessage != message { statusMessage = message }
            }
        }
    }

    func setPollInterval(_ collectionId: String, minutes: Int?) {
        updateCollection(collectionId) { $0.pollIntervalMinutes = minutes }
        let name = clientData.collections.first { $0.id == collectionId }?.name ?? "Collection"
        statusMessage = minutes.map { "\(name): polling every \($0) min" } ?? "\(name): polling off"
    }

    func pollDueCollections() async {
        guard !isSyncing else { return }
        let now = Date()
        for collection in clientData.collections {
            guard let interval = collection.pollIntervalMinutes, interval > 0,
                  collection.sourceId != nil else { continue }
            // The later of the last success and the last attempt: a failing remote
            // waits a full interval too, instead of being retried every tick.
            let last = max(collection.lastPolledAt ?? .distantPast, pollAttemptAt[collection.id] ?? .distantPast)
            if now.timeIntervalSince(last) >= Double(interval * 60) {
                await syncCollection(collection.id, interactive: false)
            }
        }
    }
}
