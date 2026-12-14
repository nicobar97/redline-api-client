import SwiftUI
import AppKit

/// The request-tab hover preview: a glass card in its own small window under the
/// tab. The window ignores the mouse, so it can never take a click from the tabs.
/// (A popover did: while one was open, the next click only closed it.)
@MainActor
final class TabPreviewPanel {
    static let shared = TabPreviewPanel()

    private var panel: NSPanel?
    private var host: NSHostingView<AnyView>?
    private weak var parent: NSWindow?
    private var resignObserver: NSObjectProtocol?
    private(set) var owner: String?
    private var hiddenAt = Date.distantPast

    /// Moving straight from one previewed tab to the next shows the next at once,
    /// as tooltips do.
    var isWarm: Bool { owner != nil || Date().timeIntervalSince(hiddenAt) < 0.4 }

    /// Shows `content` under `anchor` (a rect in screen coordinates) in `window`.
    func show<Content: View>(_ content: Content, below anchor: NSRect, in window: NSWindow, owner: String) {
        let panel = self.panel ?? makePanel()
        host?.rootView = AnyView(content)
        let size = host?.fittingSize ?? NSSize(width: 300, height: 80)
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - size.height - 6)
        if let screen = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
            if origin.y < screen.minY { origin.y = anchor.maxY + 6 }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if parent !== window {
            parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
            parent = window
            observeParent(window)
        }
        self.owner = owner
        panel.orderFront(nil)
    }

    func hide(owner: String) {
        guard self.owner == owner else { return }
        hideNow()
    }

    func hideNow() {
        guard let panel, owner != nil else { return }
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        parent = nil
        owner = nil
        hiddenAt = Date()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.level = .floating
        panel.animationBehavior = .none

        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let background: NSView
        if #available(macOS 26.0, *) {
            host.autoresizingMask = [.width, .height]
            let glass = NSGlassEffectView()
            glass.cornerRadius = DS.cornerMedium + 4
            glass.contentView = host
            background = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = DS.cornerMedium
            effect.layer?.masksToBounds = true
            host.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                host.topAnchor.constraint(equalTo: effect.topAnchor),
                host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            background = effect
        }
        panel.contentView = background
        self.panel = panel
        self.host = host
        return panel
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

/// Holds the AppKit view behind a SwiftUI view, to find where it is on screen.
final class ScreenAnchor {
    weak var view: NSView?

    var screenRect: NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

struct ScreenAnchorReader: NSViewRepresentable {
    let anchor: ScreenAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}
