import SwiftUI
import AppKit
import ContractKit

@main
struct RedlineApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: AppModel
    @Preference(PreferenceKey.appearance) private var appearance = AppAppearance.system.rawValue
    @Preference(PreferenceKey.accent) private var accent = AppAccent.standard.rawValue

    init() {
        PlainTextInput.apply()
        do {
            let model = try AppModel.openDefaultWorkspace()
            _model = State(initialValue: model)
            AppDelegate.model = model
        } catch {
            fatalError("Could not open workspace: \(error)")
        }
        // Start Sparkle at launch so scheduled update checks run without first
        // visiting Settings (it was previously created lazily on button press).
        _ = RedlineUpdater.shared
    }

    private var colorScheme: ColorScheme? { AppAppearance(rawValue: appearance)?.colorScheme }
    private var tint: Color { AppAccent(rawValue: accent)?.color ?? AppAccent.standard.color }

    var body: some Scene {
        WindowGroup("Redline") {
            ContentView()
                .environment(model)
                .background(CloseTabShortcut(model: model).frame(width: 0, height: 0))
                .preferredColorScheme(colorScheme)
                .appAccent(tint)
        }
        // The minimum comes from the content (sidebar + detail column floor), so
        // the window can never get narrower than what it shows.
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
        Settings {
            SettingsView()
                .environment(model)
                .preferredColorScheme(colorScheme)
                .appAccent(tint)
        }
        .commands { RedlineCommands(model: model, appearance: $appearance) }
    }
}

/// Asks before quitting with unsaved requests: they live in memory only, and quitting
/// (or an update relaunching the app) dropped them without a word.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        model.persistPendingAuth()
        let unsaved = model.openTabs.map(\.id).filter(model.isDirty)
        guard !unsaved.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = unsaved.count == 1
            ? "Save the changes to 1 request before quitting?"
            : "Save the changes to \(unsaved.count) requests before quitting?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save All")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return model.saveAll(unsaved) ? .terminateNow : .terminateCancel
        case .alertThirdButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }
}

/// Menu-bar commands. They act on the model directly instead of broadcasting
/// `NotificationCenter` events that only a mounted view could observe.
///
/// This body reads no model state: every item whose enabled state depends on the
/// model is its own view below, so a change re-renders only that item. When the
/// body read `activeURLConflict` (pending edits) and `isSyncing`, every keystroke
/// in the editor and every poll rebuilt the whole main menu.
private struct RedlineCommands: Commands {
    let model: AppModel
    @Binding var appearance: String

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Redline") { AboutPanel.show() }
            Button("Check for Updates…") { RedlineUpdater.shared.checkForUpdates() }
        }
        CommandGroup(after: .sidebar) {
            Menu("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button("Expand All Collections") { model.setAllExpanded(true) }
            Button("Collapse All Collections") { model.setAllExpanded(false) }
            Button("Collapse All Except Active") { model.collapseAllExceptActive() }
            Button("Reveal Active Request in Sidebar") { model.revealActiveInSidebar() }
                .keyboardShortcut("j", modifiers: [.command, .shift])
        }
        ToolbarCommands()
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") {
                UserDefaults.standard.set(SettingsView.SettingsTab.shortcuts.rawValue, forKey: PreferenceKey.settingsTab)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            Link("Redline on GitHub", destination: AppLinks.repository)
        }
        CommandMenu("Request") {
            SendCommand(model: model)
            Button("New Request") { model.beginNewRequest(collectionId: model.selectedCollectionId) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Empty Request") { model.beginEmptyRequest() }
                .keyboardShortcut("t", modifiers: .command)
            SaveCommand(model: model)
            Divider()
            CloseTabCommands(model: model)
        }
        CommandGroup(replacing: .newItem) {
            Button("Add or Import…") { AddMenu.present(model) }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(after: .newItem) {
            // All three entry points open the unified add/import popover.
            Button("Import OpenAPI File…") { AddMenu.present(model) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Paste OpenAPI…") { AddMenu.present(model) }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("Import from URL…") { AddMenu.present(model) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Divider()
            SyncCommand(model: model)
            Divider()
            ExportCommand(model: model)
        }
    }
}

private struct SendCommand: View {
    let model: AppModel
    var body: some View {
        Button("Send") { model.sendCurrent() }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!model.canSendCurrent)
    }
}

private struct SaveCommand: View {
    let model: AppModel
    var body: some View {
        Button("Save") { model.saveActiveRequest() }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!model.activeIsDirty || model.activeURLConflict)
    }
}

private struct CloseTabCommands: View {
    let model: AppModel
    var body: some View {
        Button("Close Tab") {
            if let id = model.activeTabId { model.requestCloseTab(id) }
        }
        .disabled(model.activeTabId == nil)
        Button("Close All Tabs") { model.requestCloseAll() }
            .disabled(model.openTabs.isEmpty)
    }
}

private struct SyncCommand: View {
    let model: AppModel
    var body: some View {
        Button("Sync Remote Source") {
            Task { await model.syncCurrentSource() }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(model.currentSource?.remoteURL == nil || model.isSyncing)
    }
}

private struct ExportCommand: View {
    let model: AppModel
    var body: some View {
        ExportMenu(model: model, sourceId: model.currentSource?.id)
    }
}

enum AppLinks {
    static let repository = URL(string: "https://github.com/nicobar97/redline-api-client")!
    static let overlaySpecification = URL(string: "https://spec.openapis.org/overlay/latest.html")!
}

enum AppVersion {
    static var marketing: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1" }
}

private enum AboutPanel {
    @MainActor static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Redline",
            .applicationVersion: AppVersion.marketing,
            .version: AppVersion.build,
            .credits: NSAttributedString(string: "An OpenAPI-first API client for macOS.\nThe provider's contract stays immutable; your redlines live in an OpenAPI Overlay."),
        ])
    }
}

/// ⌘W closes the active request tab instead of the window — but only for key
/// events aimed at the window hosting this view. (It used to compare against
/// whatever window was key, so ⌘W in Settings closed a request tab.)
private struct CloseTabShortcut: NSViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install(hostedIn: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    @MainActor
    final class Coordinator {
        private let model: AppModel
        private weak var hostView: NSView?
        private var monitor: Any?

        init(model: AppModel) { self.model = model }

        func install(hostedIn view: NSView) {
            hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let isCommandW = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                    && event.charactersIgnoringModifiers == "w"
                guard isCommandW else { return event }
                let windowNumber = event.windowNumber
                // Local monitors are delivered on the main thread.
                let handled = MainActor.assumeIsolated { self?.closeActiveTab(inWindowNumber: windowNumber) ?? false }
                return handled ? nil : event
            }
        }

        /// Closes the active tab when the shortcut targets this view's window.
        private func closeActiveTab(inWindowNumber windowNumber: Int) -> Bool {
            guard let window = hostView?.window, window.windowNumber == windowNumber,
                  let tabId = model.activeTabId else { return false }
            model.requestCloseTab(tabId)
            return true
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
