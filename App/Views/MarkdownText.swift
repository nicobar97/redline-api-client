import SwiftUI

/// A CommonMark description (an API's or a tag's), shown the way documentation
/// sites show it: headings, paragraphs, lists, quotes, code and rules, with
/// bold, italic, code and links inline. Links open in the browser.
///
/// With `collapsedHeight`, a long text shows its start, fading out, with
/// Show More / Show Less; a short one shows whole with no button.
struct MarkdownText: View {
    @Environment(\.accent) private var accent
    let source: String
    var collapsedHeight: CGFloat? = nil
    /// Off where a click means something else (the Docs tab opens the editor).
    var selectable = true
    /// Body text in the primary color (the request's own docs) instead of secondary.
    var prominent = false

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        let blocks = MarkdownBlock.cachedParse(source)
        let overflows = collapsedHeight.map { fullHeight > $0 + 1 } ?? false
        let clipped = overflows && !expanded
        VStack(alignment: .leading, spacing: DS.space1) {
            content(blocks)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                .frame(maxHeight: clipped ? collapsedHeight : nil, alignment: .top)
                .clipped()
                .mask {
                    if clipped {
                        LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    } else {
                        Rectangle()
                    }
                }
            if overflows {
                Button(expanded ? "Show Less" : "Show More") { withMotion { expanded.toggle() } }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
        .tint(accent)
        .onChange(of: source) { _, _ in expanded = false }
    }

    private func content(_ blocks: [MarkdownBlock]) -> some View {
        VStack(alignment: .leading, spacing: DS.space2) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .font(prominent ? .body : .callout)
        .foregroundStyle(prominent ? .primary : .secondary)
        .modifier(Selectable(enabled: selectable))
    }

    private struct Selectable: ViewModifier {
        let enabled: Bool
        func body(content: Content) -> some View {
            if enabled { content.textSelection(.enabled) } else { content }
        }
    }

    @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text))
                .font(level <= 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.top, DS.space1)
        case .paragraph(let text):
            Text(inline(text))
        case .bullets(let items):
            VStack(alignment: .leading, spacing: DS.space1) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    listRow(marker: "•", item)
                }
            }
        case .numbered(let start, let items):
            VStack(alignment: .leading, spacing: DS.space1) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    listRow(marker: "\(start + index).", item)
                }
            }
        case .quote(let text):
            Text(inline(text))
                .padding(.leading, DS.space3)
                .overlay(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(width: 3)
                }
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.primary)
                    .padding(DS.space2)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: DS.cornerSmall))
        case .rule:
            Divider()
        }
    }

    private func listRow(marker: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.space2) {
            Text(marker).monospacedDigit()
            Text(inline(text))
        }
    }

    /// Bold, italic, code, strikethrough and links; plain text when it doesn't parse.
    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
