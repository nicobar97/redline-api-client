import AppKit
import SwiftUI

/// A response body in an `NSTextView`: it lays out what is on screen, where SwiftUI's
/// `Text` laid out the whole body first and froze the window on a few megabytes.
/// Read-only, selectable, with Find (⌘F). Line numbers show when lines don't wrap.
struct CodeTextView: NSViewRepresentable {
    let rendered: RenderedResponse
    let wrap: Bool

    static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let lineHeight = ceil(font.ascender - font.descender + font.leading) + 1

    func makeNSView(context: Context) -> CodeContainerView { CodeContainerView() }

    func updateNSView(_ view: CodeContainerView, context: Context) {
        let content = Content(runId: rendered.runId, length: rendered.text.utf16.count, lines: rendered.lineCount,
                              language: rendered.language)
        if context.coordinator.content != content {
            context.coordinator.content = content
            view.show(rendered.text, tokens: rendered.tokens, lineCount: rendered.lineCount)
        }
        view.setWrap(wrap)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var content: Content? }

    /// Identifies what is shown: raw and pretty versions of one response differ in size.
    struct Content: Equatable {
        let runId: UUID
        let length: Int
        let lines: Int
        let language: SyntaxLanguage
    }

    fileprivate static let attributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        return [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }()
}

final class CodeContainerView: NSView {
    private let scroll = NSScrollView()
    private let text: NSTextView
    private let gutter = LineNumberView()
    private var wraps: Bool?
    private var tokens: [SyntaxHighlighter.Token] = []

    override init(frame: NSRect) {
        // TextKit 1, for its lazy layout of long texts.
        text = NSTextView(usingTextLayoutManager: false)
        super.init(frame: frame)
        text.isEditable = false
        text.isRichText = false
        text.drawsBackground = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.textContainerInset = NSSize(width: 6, height: 10)
        text.layoutManager?.allowsNonContiguousLayout = true
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.setAccessibilityLabel("Body")
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        gutter.clip = scroll.contentView
        addSubview(gutter)
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    @objc private func scrolled() {
        gutter.needsDisplay = true
        colorVisibleText()
    }

    /// Colors what is on screen, over plain text. With every color stored in the text,
    /// replacing one large body with another moved hundreds of thousands of attribute
    /// runs one at a time, and hung the window for most of a minute.
    private func colorVisibleText() {
        guard let layout = text.layoutManager, let container = text.textContainer, !tokens.isEmpty else { return }
        let visible = scroll.contentView.bounds.offsetBy(dx: 0, dy: -text.textContainerOrigin.y).insetBy(dx: 0, dy: -200)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let shown = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Tokens are sorted by where they start; step back over ones that began earlier.
        var low = 0, high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if tokens[middle].range.location < shown.location { low = middle + 1 } else { high = middle }
        }
        for token in tokens[max(0, low - 50)...].prefix(while: { $0.range.location < NSMaxRange(shown) }) {
            layout.addTemporaryAttribute(.foregroundColor, value: SyntaxHighlighter.color(token.kind),
                                         forCharacterRange: token.range)
        }
    }

    func show(_ content: String, tokens: [SyntaxHighlighter.Token], lineCount: Int) {
        self.tokens = tokens
        text.textStorage?.setAttributedString(NSAttributedString(string: content, attributes: CodeTextView.attributes))
        text.scroll(.zero)
        gutter.lineCount = lineCount
        needsLayout = true
    }

    func setWrap(_ wrap: Bool) {
        guard wraps != wrap, let container = text.textContainer else { return }
        wraps = wrap
        let unlimited = CGFloat.greatestFiniteMagnitude
        container.widthTracksTextView = wrap
        text.isHorizontallyResizable = !wrap
        text.autoresizingMask = wrap ? [.width] : []
        scroll.hasHorizontalScroller = !wrap
        container.size = NSSize(width: wrap ? max(scroll.contentSize.width, 100) : unlimited, height: unlimited)
        if wrap { text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height)) }
        gutter.isHidden = wrap
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = gutter.isHidden ? 0 : gutter.width
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scroll.frame = NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height)
        text.minSize = scroll.contentSize
        if wraps == true { text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height)) }
        gutter.needsDisplay = true
        colorVisibleText()
    }
}

/// Draws the visible line numbers: every line has the same height when lines don't wrap.
private final class LineNumberView: NSView {
    weak var clip: NSClipView?
    var lineCount = 1

    override var isFlipped: Bool { true }

    private let attributes: [NSAttributedString.Key: Any] = [
        .font: CodeTextView.font, .foregroundColor: NSColor.tertiaryLabelColor,
    ]

    var width: CGFloat {
        ceil((String(lineCount) as NSString).size(withAttributes: attributes).width) + 20
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let clip else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        let height = CodeTextView.lineHeight, top = 10 - clip.bounds.minY
        let first = max(0, Int((-top / height).rounded(.down)))
        let last = min(lineCount - 1, Int(((bounds.height - top) / height).rounded(.up)))
        guard first <= last else { return }
        for line in first...last {
            let number = String(line + 1) as NSString
            let size = number.size(withAttributes: attributes)
            number.draw(at: NSPoint(x: bounds.width - 10 - size.width, y: top + CGFloat(line) * height), withAttributes: attributes)
        }
    }
}
