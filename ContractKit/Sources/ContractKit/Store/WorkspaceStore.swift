import Foundation

/// Client-side workspace data (brief §3.3). Deliberately separate from the Overlay:
/// organization, environments, UI state. Secrets are NOT stored here — the app layer
/// keeps them in the Keychain.
public struct ClientData: Codable, Equatable, Sendable {
    public var collections: [Collection]
    public var environments: [Environment]
    public var activeEnvironmentId: String?
    public var preferences: [String: String]

    public init(collections: [Collection] = [], environments: [Environment] = [],
                activeEnvironmentId: String? = nil, preferences: [String: String] = [:]) {
        self.collections = collections
        self.environments = environments
        self.activeEnvironmentId = activeEnvironmentId
        self.preferences = preferences
    }

    /// Tolerates a workspace written before one of these existed: a missing key must
    /// not make the whole file unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collections = try c.decodeIfPresent([Collection].self, forKey: .collections) ?? []
        environments = try c.decodeIfPresent([Environment].self, forKey: .environments) ?? []
        activeEnvironmentId = try c.decodeIfPresent(String.self, forKey: .activeEnvironmentId)
        preferences = try c.decodeIfPresent([String: String].self, forKey: .preferences) ?? [:]
    }

    public struct Collection: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var items: [Item]
        /// Collection-level variables (Postman-style), substituted as {{name}} at
        /// execution time. Client data — never part of the contract or Overlay.
        /// Precedence at runtime: explicit runtime value > environment > collection.
        public var variables: [String: String]
        /// Names whose values live in the Keychain (account: collection.<id>.<name>).
        public var secretVariableNames: [String]
        /// The collection's OpenAPI source (product rule: a source is an attribute of
        /// its collection; deleting the collection deletes the source). Collections
        /// created in the app own an empty workspace source (`WorkspaceSource`); nil
        /// only in legacy workspaces, which the app migrates on load.
        public var sourceId: String?
        /// Automatic remote polling interval in minutes; nil = manual sync only.
        public var pollIntervalMinutes: Int?
        public var lastPolledAt: Date?

        public init(id: String = UUID().uuidString, name: String, items: [Item] = [],
                    variables: [String: String] = [:], secretVariableNames: [String] = [],
                    sourceId: String? = nil, pollIntervalMinutes: Int? = nil, lastPolledAt: Date? = nil) {
            self.id = id; self.name = name; self.items = items
            self.variables = variables; self.secretVariableNames = secretVariableNames
            self.sourceId = sourceId
            self.pollIntervalMinutes = pollIntervalMinutes
            self.lastPolledAt = lastPolledAt
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, items, variables, secretVariableNames, sourceId, pollIntervalMinutes, lastPolledAt
        }

        /// Tolerates workspaces written before these fields existed.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
            variables = try c.decodeIfPresent([String: String].self, forKey: .variables) ?? [:]
            secretVariableNames = try c.decodeIfPresent([String].self, forKey: .secretVariableNames) ?? []
            sourceId = try c.decodeIfPresent(String.self, forKey: .sourceId)
            pollIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .pollIntervalMinutes)
            lastPolledAt = try c.decodeIfPresent(Date.self, forKey: .lastPolledAt)
        }

        public enum Item: Codable, Equatable, Sendable {
            case folder(Collection)
            case request(RequestReference)
            /// Free-form request owned by the workspace (Postman-style add/duplicate).
            /// Client data — never part of the contract or Overlay.
            case draft(DraftRequest)

            public var id: String {
                switch self {
                case .folder(let c): return c.id
                case .request(let r): return r.id
                case .draft(let d): return d.id
                }
            }
        }
    }

    /// An editable, workspace-owned request not tied to an OpenAPI operation.
    public struct DraftRequest: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var method: String
        public var url: String
        public var headers: [String: String]
        public var body: String?

        public init(id: String = UUID().uuidString, name: String, method: String = "GET",
                    url: String = "", headers: [String: String] = [:], body: String? = nil) {
            self.id = id; self.name = name; self.method = method
            self.url = url; self.headers = headers; self.body = body
        }
    }

    /// Collections reference operations; they never duplicate contract definitions
    /// (brief §6). Identity is explicit (id) plus reconciliation metadata.
    public struct RequestReference: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var sourceId: String
        public var method: String
        public var path: String
        public var operationId: String?
        public var displayName: String?
        /// Which of the operation's body media types this request sends; nil means the
        /// first one the contract lists.
        public var bodyMediaType: String?

        public init(id: String = UUID().uuidString, sourceId: String, method: String,
                    path: String, operationId: String? = nil, displayName: String? = nil,
                    bodyMediaType: String? = nil) {
            self.id = id; self.sourceId = sourceId; self.method = method
            self.path = path; self.operationId = operationId; self.displayName = displayName
            self.bodyMediaType = bodyMediaType
        }
    }

    public struct Environment: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        /// Non-secret variables only. Secret values live in the Keychain, keyed by
        /// environment id + variable name.
        public var variables: [String: String]
        public var secretVariableNames: [String]

        public init(id: String = UUID().uuidString, name: String,
                    variables: [String: String] = [:], secretVariableNames: [String] = []) {
            self.id = id; self.name = name; self.variables = variables
            self.secretVariableNames = secretVariableNames
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            variables = try c.decodeIfPresent([String: String].self, forKey: .variables) ?? [:]
            secretVariableNames = try c.decodeIfPresent([String].self, forKey: .secretVariableNames) ?? []
        }
    }
}

/// A workspace on disk:
/// ```
/// <workspace>/workspace.json            — client data (collections own their sources)
/// <workspace>/sources/<id>/overlay.json — per-source Overlay (collection customizations)
/// <workspace>/sources/<id>/snapshots/…  — immutable snapshots
/// ```
public final class WorkspaceStore {
    public let directory: URL
    public let sources: SourceStore

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.sources = try SourceStore(directory: directory.appendingPathComponent("sources", isDirectory: true))
    }

    /// Default location: ~/Library/Application Support/Redline/Workspaces/<name>
    public static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Redline/Workspaces", isDirectory: true)
    }

    /// One-time migration from the pre-rename storage location. Moves the whole
    /// workspace directory; never overwrites an existing Redline workspace.
    public static func migrateLegacyWorkspaceIfNeeded() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = base.appendingPathComponent("ContractWorkspace/Workspaces/Default", isDirectory: true)
        let new = defaultRoot().appendingPathComponent("Default", isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        try? fm.createDirectory(at: defaultRoot(), withIntermediateDirectories: true)
        try? fm.moveItem(at: old, to: new)
    }

    // MARK: Client data

    public func loadClientData() throws -> ClientData {
        let url = directory.appendingPathComponent("workspace.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return ClientData() }
        return try JSONDecoder.contractDecoder.decode(ClientData.self, from: Data(contentsOf: url))
    }

    public func saveClientData(_ data: ClientData) throws {
        let url = directory.appendingPathComponent("workspace.json")
        try JSONEncoder.contractEncoder.encode(data).write(to: url, options: .atomic)
    }

    // MARK: Overlay (per-source: each collection owns its customizations)

    func overlayURL(sourceId: String) -> URL {
        directory.appendingPathComponent("sources").appendingPathComponent(sourceId)
            .appendingPathComponent("overlay.json")
    }

    public func loadOverlay(sourceId: String) throws -> OverlayDocument {
        let url = overlayURL(sourceId: sourceId)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return OverlayDocument.empty(title: "Collection customizations")
        }
        return try OverlayDocument.parse(try JSONValue.parse(Data(contentsOf: url)))
    }

    public func saveOverlay(_ overlay: OverlayDocument, sourceId: String) throws {
        try overlay.validate()
        let url = overlayURL(sourceId: sourceId)
        try overlay.serializedJSON().data(using: .utf8)!.write(to: url, options: .atomic)
    }

    // MARK: Unreadable files

    /// Renames a `workspace.json` that can't be read to `workspace.unreadable-<date>.json`,
    /// so that saving can't overwrite it. Returns the new URL, nil when there is no file.
    @discardableResult
    public func moveClientDataAside() throws -> URL? {
        try moveAside(directory.appendingPathComponent("workspace.json"))
    }

    /// The same for a source's `overlay.json`.
    @discardableResult
    public func moveOverlayAside(sourceId: String) throws -> URL? {
        try moveAside(overlayURL(sourceId: sourceId))
    }

    private func moveAside(_ url: URL) throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let base = "\(url.deletingPathExtension().lastPathComponent).unreadable-\(stamp)"
        let folder = url.deletingLastPathComponent()
        var target = folder.appendingPathComponent("\(base).json")
        var copy = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(base)-\(copy).json")
            copy += 1
        }
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    /// One-time migration: a pre-existing workspace-level overlay.json belonged to
    /// the workspace's first source; move it there so customizations are not lost.
    public func migrateLegacyOverlayIfNeeded() {
        let fm = FileManager.default
        let legacy = directory.appendingPathComponent("overlay.json")
        guard fm.fileExists(atPath: legacy.path) else { return }
        if let firstSource = try? sources.listSources().first {
            let target = overlayURL(sourceId: firstSource.id)
            if !fm.fileExists(atPath: target.path) {
                try? fm.moveItem(at: legacy, to: target)
            }
        }
        // If there is no source (or the target exists), the legacy file is kept as-is.
    }

    // MARK: Effective document

    /// Rebuild the effective document from a snapshot + its source's Overlay.
    /// Derived data — never persisted as canonical state (brief §3.4).
    public func effectiveDocument(sourceId: String, snapshotHash: String? = nil,
                                  overlay: OverlayDocument? = nil) throws -> (document: JSONValue, report: OverlayEngine.ApplicationReport) {
        let record = try sources.record(sourceId)
        let hash = snapshotHash ?? record.currentSnapshot
        let source = try sources.snapshotValue(sourceId: sourceId, hash: hash)
        let overlay = try overlay ?? loadOverlay(sourceId: sourceId)
        return OverlayEngine.apply(overlay, to: source)
    }
}