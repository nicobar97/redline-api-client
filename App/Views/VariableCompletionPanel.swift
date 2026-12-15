import AppKit
import SwiftUI

/// `{{` autocomplete for any text field or text editor: a floating list of the
/// matching variables, placed under the caret, navigated with ↑/↓ (or the mouse),
/// inserted with Return/Tab or a click, dismissed with Esc.
///
/// The caret and its screen position come from the focused text view (the field
/// editor of a `TextField`, or the `NSTextView` of a `TextEditor`), so completion
/// works anywhere in the text, not only at the end.
extension View {
    func variableCompletion(text: Binding<String>) -> some View {
        modifier(VariableCompletionModifier(text: text))
    }
}

private struct VariableCompletionModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: text) { _, _ in update() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { CompletionPanel.shared.hide(owner: owner) }
            }
            .onDisappear { CompletionPanel.shared.hide(owner: owner) }
    }

    private func update() {
        guard focused, let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
              textView.string == text, let window = textView.window else {
            CompletionPanel.shared.hide(owner: owner)
            return
        }
        let location = min(textView.selectedRange().location, (text as NSString).length)
        let caret = String.Index(utf16Offset: location, in: text)
        guard let partial = VariableCompletion.partial(in: text, caret: caret) else {
            CompletionPanel.shared.hide(owner: owner)
            return
        }
        let all = model.variableSuggestions
        let items = VariableCompletion.matches(all, prefix: partial.prefix)
        // No variables at all: open anyway, with a hint on where to add them (silence
        // looked like a bug). Variables that just don't match: stay out of the way.
        guard !items.isEmpty || all.isEmpty else {
            CompletionPanel.shared.hide(owner: owner)
            return
        }
        let caretRect = textView.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        let snapshot = text
        CompletionPanel.shared.show(items: items, below: caretRect, in: window, owner: owner, accent: accent) { suggestion in
            guard let result = VariableCompletion.complete(snapshot, with: suggestion.name, caret: caret) else { return }
            text = result.text
            let newCaret = result.caret.utf16Offset(in: result.text)
            // After SwiftUI has pushed the new text into the field: caret after `}}`.
            DispatchQueue.main.async {
                if textView.string == result.text {
                    textView.setSelectedRange(NSRange(location: newCaret, length: 0))
                }
            }
        }
    }
}

// MARK: - Panel

/// The one completion list in the app (like the system's own completion window).
@MainActor
final class CompletionPanel {
    static let shared = CompletionPanel()

    @Observable
    final class State {
        var items: [VariableSuggestion] = []
        var selected = 0
        /// The app accent, passed in: the panel's own window doesn't inherit the
        /// environment of the field it completes.
        var accent = AppAccent.standard.color
        var pick: (VariableSuggestion) -> Void = { _ in }
    }

    private let state = State()
    private var panel: NSPanel?
    private weak var parent: NSWindow?
    private var owner: UUID?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    var isVisible: Bool { panel?.isVisible == true }

    func show(items: [VariableSuggestion], below caret: NSRect, in window: NSWindow, owner: UUID,
              accent: Color, pick: @escaping (VariableSuggestion) -> Void) {
        let previous = state.items.map(\.name)
        state.items = items
        state.accent = accent
        state.pick = { [weak self] suggestion in
            pick(suggestion)
            self?.hideNow()
        }
        if previous != items.map(\.name) || self.owner != owner { state.selected = 0 }
        state.selected = max(0, min(state.selected, items.count - 1))
        self.owner = owner

        let panel = self.panel ?? makePanel()
        let size = NSSize(width: 340, height: items.isEmpty ? 92 : min(CGFloat(items.count) * 26 + 36, 260))
        var origin = NSPoint(x: caret.minX - 12, y: caret.minY - size.height - 4)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = caret.maxY + 4 }      // no room below: open above
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if parent !== window {
            parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
            parent = window
            observeParent(window)
        }
        panel.orderFront(nil)
        installMonitors()
    }

    func hide(owner: UUID) {
        guard self.owner == owner else { return }
        hideNow()
    }

    /// Also runs when the panel is already hidden: `hidesOnDeactivate` hides it
    /// when the app goes to the background, and an early return here left the key
    /// and mouse monitors installed (filtering every event) and the panel attached
    /// to its parent window.
    private func hideNow() {
        guard let panel else { return }
        if panel.isVisible || parent != nil {
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        parent = nil
        owner = nil
        removeMonitors()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true

        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = DS.cornerMedium
        effect.layer?.masksToBounds = true
        let host = FirstMouseHostingView(rootView: CompletionList(state: state))
        host.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        self.panel = panel
        return panel
    }

    /// While the list is showing, ↑/↓, Return/Tab and Esc drive it; ←/→ and clicks in
    /// the window close it (the caret moved). Everything else goes to the text field.
    private func installMonitors() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self.parent else { return event }
            let count = self.state.items.count
            // The no-variables hint: only Esc is the list's; every other key is the field's.
            if count == 0 {
                if event.keyCode == 53 { self.hideNow(); return nil }
                return event
            }
            switch event.keyCode {
            case 125: self.state.selected = (self.state.selected + 1) % max(count, 1); return nil        // ↓
            case 126: self.state.selected = (self.state.selected - 1 + count) % max(count, 1); return nil // ↑
            case 36, 76, 48:                                                                                // ↩ ⌤ ⇥
                if self.state.items.indices.contains(self.state.selected) {
                    self.state.pick(self.state.items[self.state.selected])
                }
                return nil
            case 53: self.hideNow(); return nil                                                             // esc
            case 123, 124: self.hideNow(); return event                                                     // ← →
            default: return event
            }
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window === self.parent { self.hideNow() }
            return event
        }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        keyMonitor = nil
        mouseMonitor = nil
    }

    private func observeParent(_ window: NSWindow) {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideNow() }
        }
    }
}

/// Clicks land on the first click even though the panel never becomes key.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct CompletionList: View {
    let state: CompletionPanel.State

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(state.items.enumerated()), id: \.element.id) { index, item in
                            row(item, selected: index == state.selected)
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture { state.pick(item) }
                                .onHover { if $0 { state.selected = index } }
                        }
                    }
                    .padding(DS.space1)
                }
                .onChange(of: state.selected) { _, index in
                    guard state.items.indices.contains(index) else { return }
                    proxy.scrollTo(state.items[index].id)
                }
            }
            .overlay {
                if state.items.isEmpty {
                    VStack(alignment: .leading, spacing: DS.space1) {
                        Label("No variables yet", systemImage: "curlybraces")
                            .font(.callout.weight(.semibold))
                        Text("Add them in the collection's Variables tab, or in an environment (Settings ▸ Environments).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DS.space3)
                }
            }
            Divider()
            Text(state.items.isEmpty ? "esc close" : "↑↓ choose · ↩ insert · esc close")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.space3)
                .padding(.vertical, DS.space1)
        }
    }

    private func row(_ item: VariableSuggestion, selected: Bool) -> some View {
        HStack(spacing: DS.space2) {
            Image(systemName: item.isSecret ? "lock.fill" : "curlybraces")
                .font(.caption)
                .frame(width: 14)
                .foregroundStyle(selected ? .white : .secondary)
            Text(item.name)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(selected ? .white : .primary)
            Spacer(minLength: DS.space3)
            Text(item.isSecret ? item.scope.rawValue : item.preview)
                .font(.caption)
                .foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, DS.space2)
        .frame(height: 26)
        .background(selected ? state.accent : .clear, in: RoundedRectangle(cornerRadius: DS.cornerSmall))
    }
}
