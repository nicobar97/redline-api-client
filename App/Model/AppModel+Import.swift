import Foundation
import ContractKit

/// Import: every import (file, paste, URL) creates a dedicated collection owning the source.
extension AppModel {
    var remoteFetcher: RemoteFetcher {
        var policy = RemoteFetcher.Policy()
        policy.allowInsecureHTTP = preferences.allowsInsecureHTTP
        policy.allowPrivateNetworks = preferences.allowsPrivateNetworks
        return RemoteFetcher(policy: policy)
    }

    func importFile(url: URL) {
        do {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            if importPostmanIfRecognized(data) { return }
            let record = try store.sources.addSource(displayName: url.deletingPathExtension().lastPathComponent, data: data)
            finishImport(record, message: "Imported \(record.displayName) into a new collection")
        } catch {
            errorMessage = "Import failed: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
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
        if importPostmanIfRecognized(data) { return errorMessage == nil }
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
            let customName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = customName.isEmpty ? (value["info"]?["title"]?.stringValue ?? "Pasted API") : customName
            let record = try store.sources.addSource(displayName: name, data: data)
            finishImport(record, message: "Imported \(record.displayName) from pasted text into a new collection")
            return true
        } catch {
            errorMessage = "Could not parse pasted document: \(error)"
            return false
        }
    }

    func importURL(_ urlString: String) async {
        do {
            guard case .updated(let data, let etag, let lastModified) =
                    try await remoteFetcher.fetch(urlString: urlString, etag: nil, lastModified: nil) else {
                errorMessage = "Unexpected 304 for a first import"
                return
            }
            if importPostmanIfRecognized(data) { return }
            let name = URL(string: urlString)?.host ?? urlString
            let record = try store.sources.addSource(displayName: name, data: data, remoteURL: urlString,
                                                     etag: etag, lastModified: lastModified, origin: .remote)
            finishImport(record, message: "Imported \(record.displayName) from remote into a new collection")
        } catch {
            errorMessage = "Remote import failed: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))"
        }
    }

    private func finishImport(_ record: SourceStore.SourceRecord, message: String) {
        reloadSources()
        let collectionId = createCollectionForImport(record)
        selectCollection(collectionId)
        statusMessage = message
    }

    /// OpenAPI tags become folders; operations land in their first tag's folder,
    /// untagged ones at the collection root. Requests are references — the contract
    /// is never duplicated. Returns the new collection's id.
    @discardableResult
    func createCollectionForImport(_ record: SourceStore.SourceRecord) -> String {
        var title = record.displayName
        var rootItems: [CollectionItem] = []
        var tagFolders: [String: [CollectionItem]] = [:]
        var tagOrder: [String] = []
        var parents: [String: String] = [:]

        if let value = try? store.sources.snapshotValue(sourceId: record.id, hash: record.currentSnapshot),
           let projection = try? Projector.project(value) {
            title = projection.title.isEmpty ? record.displayName : projection.title
            parents = Self.tagParents(value)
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

        var items = Self.tagFolders(order: tagOrder, requests: tagFolders, parents: parents)
        items.append(contentsOf: rootItems)
        let collection = ClientData.Collection(name: title, items: items, sourceId: record.id)
        clientData.collections.append(collection)
        saveClientData()
        return collection.id
    }

    /// OpenAPI 3.2 tag `parent`s, by tag name. A parent that isn't a declared tag,
    /// or a cycle, is ignored (the tag stays top level).
    static func tagParents(_ document: JSONValue) -> [String: String] {
        var parents: [String: String] = [:]
        let declared = document["tags"]?.arrayValue ?? []
        let names = Set(declared.compactMap { $0["name"]?.stringValue })
        for tag in declared {
            if let name = tag["name"]?.stringValue, let parent = tag["parent"]?.stringValue,
               parent != name, names.contains(parent) {
                parents[name] = parent
            }
        }
        for name in Array(parents.keys) {
            var seen: Set<String> = [name]
            var cursor = parents[name]
            while let current = cursor {
                if seen.contains(current) { parents[name] = nil; break }
                seen.insert(current)
                cursor = parents[current]
            }
        }
        return parents
    }

    /// Tags become folders; a tag with a `parent` becomes a subfolder of the
    /// parent's folder (created even when the parent tags no operation itself).
    /// Subfolders come before a folder's own requests, as everywhere else.
    static func tagFolders(order: [String], requests: [String: [CollectionItem]],
                           parents: [String: String]) -> [CollectionItem] {
        var children: [String: [String]] = [:]
        var topLevel: [String] = []
        var placed = Set<String>()
        func place(_ tag: String) {
            guard placed.insert(tag).inserted else { return }
            if let parent = parents[tag] {
                place(parent)
                children[parent, default: []].append(tag)
            } else {
                topLevel.append(tag)
            }
        }
        order.forEach(place)
        func folder(_ tag: String) -> CollectionItem {
            .folder(ClientData.Collection(name: tag, items: (children[tag] ?? []).map(folder) + (requests[tag] ?? [])))
        }
        return topLevel.map(folder)
    }
}
