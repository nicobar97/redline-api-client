import SwiftUI
import ContractKit

/// The unambiguous export matrix: three artifacts × two formats.
/// Original in the source's own format is byte-for-byte; the other format is a
/// semantic conversion. Overlay-only exports just the customization layer.
struct ExportMenu: View {
    /// Passed explicitly: this menu is also used from `Commands`, which has no
    /// view environment to read the model from.
    let model: AppModel
    let sourceId: String?

    var body: some View {
        Menu {
            ForEach(AppModel.ExportArtifact.allCases) { artifact in
                Menu(artifact.rawValue) {
                    Button("JSON") {
                        if let sourceId { model.exportArtifact(artifact, format: .json, sourceId: sourceId) }
                    }
                    Button("YAML") {
                        if let sourceId { model.exportArtifact(artifact, format: .yaml, sourceId: sourceId) }
                    }
                }
            }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .disabled(sourceId == nil)
        .help("Original OpenAPI, Overlay only, or Effective (Overlay applied) — as JSON or YAML")
    }
}