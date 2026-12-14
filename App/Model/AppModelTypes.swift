import Foundation
import ContractKit

/// Request-state keys. Contract requests are keyed by their reference id (or the
/// operation id when no reference is open); drafts by `draft:<id>`.
enum RequestKey {
    static let draftPrefix = "draft:"

    static func draft(_ id: String) -> String { draftPrefix + id }

    /// The draft id when `key` is a draft key.
    static func draftId(_ key: String) -> String? {
        key.hasPrefix(draftPrefix) ? String(key.dropFirst(draftPrefix.count)) : nil
    }
}

extension AppModel {
    struct RequestTab: Identifiable, Equatable {
        enum Kind: Equatable {
            case operation(refId: String, sourceId: String, method: String, path: String)
            case draft(String)
        }
        let id: String
        let kind: Kind
        let collectionId: String

        /// The operation id ("METHOD /path") a contract tab points at.
        var operationId: String? {
            guard case .operation(_, _, let method, let path) = kind else { return nil }
            return "\(method) \(path)"
        }

        var isDraft: Bool {
            if case .draft = kind { return true }
            return false
        }
    }

    enum PendingClose: Equatable {
        case single(String)
        case others(String)
        case all
        /// Every tab of one collection.
        case collection(String)
    }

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
        /// Server for this request (saved as the operation's own `servers`).
        var server: OperationPatch.ServerChange?
        /// Declared parameters to remove, as "<in>:<name>".
        var removedParameters: Set<String> = []

        var isEmpty: Bool { self == RequestEdits() }
    }

    struct RequestCreation: Identifiable {
        let id = UUID()
        var collectionId: String
        var folderId: String?
        var method: String
        var path: String
        var summary: String
        var copyOf: ApiOperation?
    }

    /// One send of one request. The id gives the response pane a cheap identity to
    /// key its (expensive) rendering on.
    struct RequestRun: Identifiable {
        let id = UUID()
        let result: ExecutionResult
        /// What was sent; nil when the request couldn't be built (`result.error`).
        var request: SentRequest? = nil
    }

    struct FolderRef: Equatable { let collectionId: String; let folderId: String; let name: String }
    struct NewFolderTarget: Equatable { let collectionId: String; let folderId: String? }
    struct VariablesTarget: Identifiable, Equatable { let id: String }
    struct OverlayActionTarget: Identifiable, Equatable { let id: Int }

    enum RenameTarget: Equatable {
        case collection(String)
        case folder(collectionId: String, folderId: String)
    }

    enum ExportArtifact: String, CaseIterable, Identifiable {
        case original = "Original OpenAPI"
        case overlay = "Overlay only"
        case effective = "Effective (Overlay applied)"
        var id: String { rawValue }
    }
}

/// Canonical HTTP methods offered by method pickers.
enum HTTPMethod {
    static let all = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "QUERY"]

    /// The menu's methods plus `current` when it is a custom one (an imported
    /// OpenAPI 3.2 `additionalOperations` method such as COPY), so it can be picked back.
    static func options(including current: String) -> [String] {
        all.contains(current.uppercased()) ? all : all + [current]
    }
}
