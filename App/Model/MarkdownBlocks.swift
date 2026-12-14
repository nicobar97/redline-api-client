import Foundation

/// The block structure of a CommonMark description (`info.description`, tag
/// descriptions), enough to show it the way documentation sites do. Inline
/// syntax (bold, italic, code, links) is left to `AttributedString(markdown:)`.
/// Pure and cached: views never parse in `body`.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullets([String])
    case numbered(start: Int, items: [String])
    case quote(String)
    /// Fenced code, and pipe tables (shown as-is, monospaced).
    case code(String)
    case rule

    @MainActor private static var cache: [String: [MarkdownBlock]] = [:]

    /// Parsed once per distinct text.
    @MainActor static func cachedParse(_ text: String) -> [MarkdownBlock] {
        if let blocks = cache[text] { return blocks }
        let blocks = parse(text)
        if cache.count > 256 { cache.removeAll() }
        cache[text] = blocks
        return blocks
    }

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var list: (ordered: Bool, start: Int, items: [String])?
        var quote: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        func flushList() {
            if let l = list {
                blocks.append(l.ordered ? .numbered(start: l.start, items: l.items) : .bullets(l.items))
            }
            list = nil
        }
        func flushQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: " "))) }
            quote = []
        }
        func flushAll() { flushParagraph(); flushList(); flushQuote() }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            i += 1

            if line.isEmpty { flushAll(); continue }

            // Fenced code: ``` or ~~~ until the matching fence (or the end).
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flushAll()
                let fence = String(line.prefix(3))
                var code: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i]); i += 1
                }
                i += 1 // closing fence
                blocks.append(.code(code.joined(separator: "\n")))
                continue
            }
            // ATX heading: # … ######
            if let level = headingLevel(line) {
                flushAll()
                let text = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(level: level, text: text.trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
                continue
            }
            // Thematic break: ---, ***, ___ (a lone --- under text is a setext heading).
            if isRule(line) {
                if line.hasPrefix("-") || line.hasPrefix("="), list == nil, quote.isEmpty, !paragraph.isEmpty {
                    let text = paragraph.joined(separator: " ")
                    paragraph = []
                    blocks.append(.heading(level: line.hasPrefix("=") ? 1 : 2, text: text))
                } else {
                    flushAll()
                    blocks.append(.rule)
                }
                continue
            }
            // Pipe table: consecutive lines starting with |.
            if line.hasPrefix("|") {
                flushAll()
                var rows = [line]
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(lines[i].trimmingCharacters(in: .whitespaces)); i += 1
                }
                blocks.append(.code(rows.joined(separator: "\n")))
                continue
            }
            if line.hasPrefix(">") {
                flushParagraph(); flushList()
                quote.append(line.drop(while: { $0 == ">" }).trimmingCharacters(in: .whitespaces))
                continue
            }
            if let item = bulletItem(line) {
                flushParagraph(); flushQuote()
                if list?.ordered == true { flushList() }
                if list == nil { list = (false, 1, []) }
                list?.items.append(item)
                continue
            }
            if let (number, item) = numberedItem(line) {
                flushParagraph(); flushQuote()
                if list?.ordered == false { flushList() }
                if list == nil { list = (true, number, []) }
                list?.items.append(item)
                continue
            }
            // A continuation line of a list item or quote (indented, no blank line).
            if var l = list, raw.hasPrefix(" ") || raw.hasPrefix("\t"), !l.items.isEmpty {
                l.items[l.items.count - 1] += " " + line
                list = l
                continue
            }
            if !quote.isEmpty { quote.append(line); continue }
            flushList()
            paragraph.append(line)
        }
        flushAll()
        return blocks
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " ? hashes : nil
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_=".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func bulletItem(_ line: String) -> String? {
        guard let first = line.first, "-*+".contains(first), line.dropFirst().first == " " else { return nil }
        return line.dropFirst(2).trimmingCharacters(in: .whitespaces)
    }

    private static func numberedItem(_ line: String) -> (Int, String)? {
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 9, let number = Int(digits) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")", rest.dropFirst().first == " " else { return nil }
        return (number, rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }
}
