import Foundation

/// The two export modes (brief §4):
/// 1. Original — raw stored snapshot bytes, byte-for-byte unchanged.
/// 2. Customized — Overlay applied to the selected snapshot, serialized.
///
/// The domain projection is never involved.
public enum Exporter {
    public enum ExportError: Error, CustomStringConvertible {
        case overlayHasErrors([OverlayEngine.ActionReport])

        public var description: String {
            switch self {
            case .overlayHasErrors(let reports):
                let details = reports.map { "action \($0.actionIndex) (\($0.target)): \($0.outcome)" }.joined(separator: "; ")
                return "Cannot export customized document: Overlay has failed actions — \(details)"
            }
        }
    }

    public static func exportOriginal(store: WorkspaceStore, sourceId: String, snapshotHash: String? = nil) throws -> Data {
        let record = try store.sources.record(sourceId)
        return try store.sources.rawSnapshot(sourceId: sourceId, hash: snapshotHash ?? record.currentSnapshot)
    }

    public static func exportCustomized(store: WorkspaceStore, sourceId: String,
                                        snapshotHash: String? = nil,
                                        format: SourceStore.Format = .json,
                                        allowOrphanedActions: Bool = true) throws -> Data {
        let (document, report) = try store.effectiveDocument(sourceId: sourceId, snapshotHash: snapshotHash)
        if report.hasErrors { throw ExportError.overlayHasErrors(report.failedActions) }
        // Orphaned actions are spec-legal no-ops; export proceeds but the caller
        // should surface the diagnostics (they are in the report).
        switch format {
        case .json: return document.serializedData()
        case .yaml: return Data(try YAMLBridge.serialize(document).utf8)
        }
    }
}