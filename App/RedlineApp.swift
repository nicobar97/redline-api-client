import SwiftUI
import ContractKit

@main
struct RedlineApp: App {
    @StateObject private var model: AppModel

    init() {
        let model: AppModel
        do {
            model = try AppModel()
        } catch {
            fatalError("Could not open workspace: \(error)")
        }
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        WindowGroup("Redline") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 650)
        }
        Settings {
            SettingsView()
                .environmentObject(model)
        }
        .commands {
            CommandMenu("Request") {
                Button("Send") {
                    if let draft = model.currentDraft {
                        model.sendDraft(draft)
                    } else {
                        model.sendSelected()
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.selectedOperation == nil && model.currentDraft == nil)
                Button("New Request") {
                    model.addDraftRequest(collectionId: model.selectedCollectionId)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Save Draft") { model.saveActiveDraft() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.activeDraftIsDirty)
                Divider()
                Button("Close Tab") {
                    if let id = model.activeTabId { _ = model.requestCloseTab(id) }
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(model.activeTabId == nil)
                Button("Close All Tabs") { model.requestCloseAll() }
                    .disabled(model.openTabs.isEmpty)
            }
            CommandGroup(after: .newItem) {
                Button("Import OpenAPI File…") { NotificationCenter.default.post(name: .importFile, object: nil) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Paste OpenAPI…") { NotificationCenter.default.post(name: .importPaste, object: nil) }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Import from URL…") { NotificationCenter.default.post(name: .importURL, object: nil) }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                Divider()
                Button("Sync Remote Source") {
                    Task { await model.syncCurrentSource() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Export Original Source…") { model.exportOriginal() }
                Button("Export Effective (JSON)…") { model.exportCustomized(format: .json) }
                Button("Export Effective (YAML)…") { model.exportCustomized(format: .yaml) }
                Button("Export Overlay (YAML)…") { exportOverlay() }
            }
        }
    }

    private func exportOverlay() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "overlay.yaml"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(model.overlay.serializedYAML().utf8).write(to: url)
            model.statusMessage = "Overlay exported"
        } catch {
            model.errorMessage = "Overlay export failed: \(error)"
        }
    }
}

extension Notification.Name {
    static let importFile = Notification.Name("Redline.importFile")
    static let importURL = Notification.Name("Redline.importURL")
    static let importPaste = Notification.Name("Redline.importPaste")
}