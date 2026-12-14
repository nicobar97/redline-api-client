import Foundation
import ContractKit

/// Export: three artifacts × two formats, for menus and Settings.
extension AppModel {
    func exportArtifact(_ artifact: ExportArtifact, format: SourceStore.Format, sourceId: String) {
        guard let source = source(withId: sourceId) else { return }
        switch artifact {
        case .original: exportOriginal(source, format: format)
        case .overlay: exportOverlay(sourceId: sourceId, format: format)
        case .effective: exportEffective(source, format: format)
        }
    }

    private func exportOriginal(_ source: SourceStore.SourceRecord, format: SourceStore.Format) {
        let storedFormat = source.snapshots.first { $0.hash == source.currentSnapshot }?.format
        write(suggestedName: "\(source.displayName)-original.\(format.fileExtension)") {
            try Exporter.exportOriginal(store: store, sourceId: source.id, format: format)
        } success: {
            format == storedFormat
                ? "Original source exported (byte-for-byte)"
                : "Original source exported as \(format.rawValue.uppercased()) (semantic conversion)"
        }
    }

    private func exportEffective(_ source: SourceStore.SourceRecord, format: SourceStore.Format) {
        write(suggestedName: "\(source.displayName)-effective.\(format.fileExtension)") {
            try Exporter.exportCustomized(store: store, sourceId: source.id, format: format)
        } success: {
            // The report must describe the exported source, which may not be the open one.
            let report = source.id == selectedSourceId
                ? applicationReport
                : (try? store.effectiveDocument(sourceId: source.id))?.1
            let orphans = report?.orphanedActions.count ?? 0
            return orphans > 0
                ? "Effective document exported — warning: \(orphans) orphaned customization(s), see Diagnostics"
                : "Effective document exported"
        }
    }

    private func exportOverlay(sourceId: String, format: SourceStore.Format) {
        guard let overlay = try? store.loadOverlay(sourceId: sourceId) else { return }
        write(suggestedName: "overlay.\(format.fileExtension)") {
            let text = format == .yaml ? try overlay.serializedYAML() : overlay.serializedJSON()
            return Data(text.utf8)
        } success: {
            "Overlay exported"
        }
    }

    /// Asks for a destination, writes the produced bytes, and reports the outcome.
    private func write(suggestedName: String, produce: () throws -> Data, success: () -> String) {
        guard let url = saveLocationPicker.chooseDestination(suggestedName: suggestedName) else { return }
        do {
            try produce().write(to: url, options: .atomic)
            statusMessage = success()
        } catch {
            errorMessage = "Export failed: \(error)"
        }
    }
}
