import SwiftUI
import ContractKit

@main
struct RedlineApp: App {
    @StateObject private var model: AppModel
    @AppStorage("redline.appearance") private var appearance = AppAppearance.system.rawValue
    @AppStorage("redline.accent") private var accent = AppAccent.blue.rawValue

    init() {
        let model: AppModel
        do {
            model = try AppModel()
        } catch {
            fatalError("Could not open workspace: \(error)")
        }
        _model = StateObject(wrappedValue: model)
    }

    private var colorScheme: ColorScheme? { AppAppearance(rawValue: appearance)?.colorScheme }
    private var tint: Color { AppAccent(rawValue: accent)?.color ?? .blue }

    var body: some Scene {
        WindowGroup("Redline") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 650)
                .preferredColorScheme(colorScheme)
                .tint(tint)
        }
        Settings {
            SettingsView()
                .environmentObject(model)
                .preferredColorScheme(colorScheme)
                .tint(tint)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Redline") { showAboutPanel() }
            }
            CommandMenu("View") {
                Menu("Appearance") {
                    ForEach(AppAppearance.allCases) { mode in
                        Button {
                            appearance = mode.rawValue
                        } label: {
                            if appearance == mode.rawValue {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Text(mode.label)
                            }
                        }
                    }
                }
                Divider()
                Button("Expand All Collections") {
                    NotificationCenter.default.post(name: .expandAll, object: nil)
                }
                Button("Collapse All Collections") {
                    NotificationCenter.default.post(name: .collapseAll, object: nil)
                }
            }
            SidebarCommands()
            ToolbarCommands()
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") {
                    UserDefaults.standard.set(SettingsView.SettingsTab.shortcuts.rawValue, forKey: "redline.settingsTab")
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
                Button("Redline on GitHub") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/nicobar97/native-open-api-client")!)
                }
            }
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
                    model.beginNewRequest(collectionId: model.selectedCollectionId)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Save") { model.saveActiveRequest() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.activeIsDirty || model.activeURLConflict)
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
                ExportMenu(sourceId: model.currentSource?.id)
            }
        }
    }

    private func showAboutPanel() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Redline",
            .applicationVersion: version,
            .version: build,
            .credits: NSAttributedString(string: "An OpenAPI-first API client for macOS.\nThe provider's contract stays immutable; your redlines live in an OpenAPI Overlay."),
        ])
    }
}

extension Notification.Name {
    static let importFile = Notification.Name("Redline.importFile")
    static let importURL = Notification.Name("Redline.importURL")
    static let importPaste = Notification.Name("Redline.importPaste")
    static let expandAll = Notification.Name("Redline.expandAll")
    static let collapseAll = Notification.Name("Redline.collapseAll")
}
