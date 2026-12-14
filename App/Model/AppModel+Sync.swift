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
        do {
            let oldInfo = try store.sources.currentSnapshotInfo(source.id)
            let oldSource = try store.sources.snapshotValue(sourceId: source.id, hash: oldInfo.hash)
            let result = try await remoteFetcher.fetch(urlString: urlString, etag: oldInfo.etag,
                                                       lastModified: oldInfo.lastModified)
            updateCollection(collectionId) { $0.lastPolledAt = Date() }

            switch result {
            case .notModified:
                if interactive { statusMessage = "\(collection.name): remote unchanged (304)" }
            case .updated(let data, let etag, let lastModified):
                let (snapshot, isNew) = try store.sources.addSnapshot(sourceId: source.id, data: data,
                                                                      etag: etag, lastModified: lastModified)
                reloadSources()
                guard isNew else {
                    if interactive { statusMessage = "\(collection.name): remote content identical to current snapshot" }
                    return
                }
                let newSource = try store.sources.snapshotValue(sourceId: source.id, hash: snapshot.hash)
                let sourceOverlay = collectionId == selectedCollectionId
                    ? overlay
                    : ((try? store.loadOverlay(sourceId: source.id)) ?? .emptyCustomizations)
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
                errorMessage = "Sync failed: \(error)"
            } else {
                statusMessage = "Polling \(collection.name) failed: \(error)"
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
            let last = collection.lastPolledAt ?? .distantPast
            if now.timeIntervalSince(last) >= Double(interval * 60) {
                await syncCollection(collection.id, interactive: false)
            }
        }
    }
}
