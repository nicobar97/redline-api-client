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
    /// Bumped by every show and hide: a fade-out only orders the panel out if
    /// nothing has shown it since.
    private var generation = 0

    /// Moving straight from one previewed tab to the next shows the next at once,
    /// as tooltips do.
    var isWarm: Bool { owner != nil || Date().timeIntervalSince(hiddenAt) < 0.4 }

    /// Shows `content` under `anchor` (a rect in screen coordinates) in `window`.
    /// A fresh card fades in while sliding 4 pt down from the tab; a card already
    /// showing (or still fading out) glides to the new tab instead.
    func show<Content: View>(_ content: Content, below anchor: NSRect, in window: NSWindow, owner: String) {
        let panel = self.panel ?? makePanel()
        generation += 1
        host?.rootView = AnyView(content)
        let size = host?.fittingSize ?? NSSize(width: 300, height: 80)
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - size.height - 6)
        if let screen = window.screen?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
            if origin.y < screen.minY { origin.y = anchor.maxY + 6 }
        }
        let frame = NSRect(origin: origin, size: size)
        // Settings ▸ Appearance ▸ Animations sets the pace; "Off" shows it at once.
        // Reduce Motion keeps the fade but drops the slide and the glide.
        let speed = MotionSpeed.current
        let reduceMotion = MotionSpeed.systemReducesMotion
        let onScreen = panel.isVisible && parent === window
        if !onScreen {
            parent?.removeChildWindow(panel)
            panel.alphaValue = 0
            panel.setFrame(reduceMotion || speed == .off ? frame : frame.offsetBy(dx: 0, dy: 4),
                           display: true)
            window.addChildWindow(panel, ordered: .above)
            parent = window
            observeParent(window)
            panel.orderFront(nil)
        }
        self.owner = owner
        guard speed != .off else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            // Fast: 0.14 s in, 0.16 s glide; Faster: half that.
            context.duration = speed.duration * (onScreen ? 0.8 : 0.7)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            if onScreen && reduceMotion {
                panel.setFrame(frame, display: true)
            } else {
                panel.animator().setFrame(frame, display: true)
            }
            panel.animator().alphaValue = 1
        }
    }

    func hide(owner: String) {
        guard self.owner == owner else { return }
        hideNow()
    }

    /// Fades out. A `show` before the fade ends keeps the card and moves it.
    func hideNow(animated: Bool = true) {
        guard let panel, owner != nil else { return }
        owner = nil
        hiddenAt = Date()
        generation += 1
        let current = generation
        let finish = { [weak self] in
            guard let self, self.generation == current else { return }
            self.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.parent = nil
        }
        let speed = MotionSpeed.current
        guard animated, speed != .off else { finish(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = speed.duration / 2
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { finish() } })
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
            MainActor.assumeIsolated { self?.hideNow(animated: false) }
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
