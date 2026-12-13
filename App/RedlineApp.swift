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
                .background(WindowShortcutMonitor(model: model).frame(width: 0, height: 0))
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
            ToolbarCommands()
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") {
                    UserDefaults.standard.set(SettingsView.SettingsTab.shortcuts.rawValue, forKey: "redline.settingsTab")
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
                Button("Redline on GitHub") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/nicobar97/redline-api-client")!)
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
                Button("New Empty Request") { model.beginEmptyRequest() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("Save") { model.saveActiveRequest() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.activeIsDirty || model.activeURLConflict)
                Divider()
                Button("Close Tab") {
                    if let id = model.activeTabId { _ = model.requestCloseTab(id) }
                }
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
            CommandGroup(replacing: .newItem) {
                Button("Add or Import…") {
                    NotificationCenter.default.post(name: .showAddMenu, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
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

private struct WindowShortcutMonitor: NSViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.model = model
        context.coordinator.installIfNeeded()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        var model: AppModel
        private var monitor: Any?

        init(model: AppModel) { self.model = model }

        func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 13,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
                      let self,
                      let window = NSApp.keyWindow,
                      window.windowNumber == event.windowNumber,
                      let tabId = self.model.activeTabId else { return event }
                _ = self.model.requestCloseTab(tabId)
                return nil
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

extension Notification.Name {
    static let showAddMenu = Notification.Name("Redline.showAddMenu")
    static let importFile = Notification.Name("Redline.importFile")
    static let importURL = Notification.Name("Redline.importURL")
    static let importPaste = Notification.Name("Redline.importPaste")
    static let expandAll = Notification.Name("Redline.expandAll")
    static let collapseAll = Notification.Name("Redline.collapseAll")
}
