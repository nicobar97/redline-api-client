import AppKit

/// Asks the user where to write a file. The model depends on this abstraction
/// instead of presenting `NSSavePanel` itself (UI stays out of the model).
protocol SaveLocationPicking {
    @MainActor func chooseDestination(suggestedName: String) -> URL?
}

struct SavePanelPicker: SaveLocationPicking {
    @MainActor func chooseDestination(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
