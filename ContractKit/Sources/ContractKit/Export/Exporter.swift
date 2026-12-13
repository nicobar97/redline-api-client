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

    /// Original source. When `format` is nil or matches the stored format, returns the
    /// raw stored bytes byte-for-byte. Converting to the other format is a semantic
    /// conversion (structure/values preserved, lexical formatting not).
    public static func exportOriginal(store: WorkspaceStore, sourceId: String, snapshotHash: String? = nil,
                                      format: SourceStore.Format? = nil) throws -> Data {
        let record = try store.sources.record(sourceId)
        let hash = snapshotHash ?? record.currentSnapshot
        guard let info = record.snapshots.first(where: { $0.hash == hash }) else {
            throw SourceStore.StoreError.unknownSnapshot(hash)
        }
        let wanted = format ?? info.format
        if wanted == info.format {
            return try store.sources.rawSnapshot(sourceId: sourceId, hash: hash)
        }
        let value = try store.sources.snapshotValue(sourceId: sourceId, hash: hash)
        switch wanted {
        case .json: return value.serializedData()
        case .yaml: return Data(try YAMLBridge.serialize(value).utf8)
        }
    }

    /// The Overlay document alone (the workspace's customization layer).
    public static func exportOverlay(store: WorkspaceStore, sourceId: String,
                                     format: SourceStore.Format = .yaml) throws -> Data {
        let overlay = try store.loadOverlay(sourceId: sourceId)
        switch format {
        case .json: return overlay.serializedJSON().data(using: .utf8)!
        case .yaml: return Data(try overlay.serializedYAML().utf8)
        }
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